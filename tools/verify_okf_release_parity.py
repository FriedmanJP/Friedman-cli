#!/usr/bin/env python3
"""Verify release parity between Friedman-cli Project.toml and an OKF v0.3 bundle."""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tomllib
from datetime import datetime
from pathlib import Path
from typing import Any

_SKIP_FILES = frozenset({"index.md", "log.md", "readme.md"})
_SKIP_DIRS = frozenset({"scripts", "site", ".git", ".github"})
_FM_CLOSE_RE = re.compile(r"^---\s*$", re.MULTILINE)
_KV_RE = re.compile(r"^([A-Za-z0-9_-]+):\s*(.*)$")


def _unquote(raw: str) -> str:
    s = raw.strip()
    if len(s) >= 2 and s[0] == s[-1] and s[0] in ("'", '"'):
        return s[1:-1].replace('\\"', '"').replace("\\\\", "\\") if s[0] == '"' else s[1:-1].replace("''", "'")
    return s


def _split_commas(raw: str) -> list[str]:
    parts, buf, quote, esc = [], [], None, False
    for ch in raw:
        if quote:
            buf.append(ch)
            if not esc and ch == quote:
                quote = None
            esc = not esc and ch == "\\" and quote == '"'
        elif ch in ("'", '"'):
            quote = ch
            buf.append(ch)
        elif ch == ",":
            parts.append("".join(buf))
            buf.clear()
        else:
            buf.append(ch)
    if buf or raw.endswith(","):
        parts.append("".join(buf))
    return parts


def _parse_flow_dict(raw: str) -> dict[str, str]:
    inner = raw.strip()[1:-1].strip()
    return {k.strip(): _unquote(v) for p in (_split_commas(inner) if inner else []) if ":" in p for k, v in [p.split(":", 1)]}


def _parse_flow_list(raw: str) -> list[str]:
    inner = raw.strip()[1:-1].strip()
    return [_unquote(p) for p in _split_commas(inner) if p.strip()] if inner else []


def _parse_frontmatter(path: Path) -> dict[str, Any]:
    text = path.read_text(encoding="utf-8").lstrip("\ufeff").replace("\r\n", "\n")
    if not text.startswith("---\n") or (close_m := _FM_CLOSE_RE.search(text[4:])) is None:
        return {}
    meta: dict[str, Any] = {}
    section: str | None = None
    for line in text[4:4 + close_m.start()].split("\n"):
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if section is not None and s.startswith("- "):
            ri = s[2:].strip()
            item: Any = _parse_flow_dict(ri) if ri.startswith("{") and ri.endswith("}") else ({mi.group(1): _unquote(mi.group(2))} if (mi := _KV_RE.match(ri)) else _unquote(ri))
            if not isinstance(meta.get(section), list):
                meta[section] = []
            meta[section].append(item)
            continue
        if section is not None and line[0] in (" ", "\t") and (ms := _KV_RE.match(s)):
            cur = meta.get(section)
            if isinstance(cur, list) and cur and isinstance(cur[-1], dict):
                cur[-1][ms.group(1)] = _unquote(ms.group(2))
            else:
                meta[section] = cur if isinstance(cur, dict) else {}
                meta[section][ms.group(1)] = _unquote(ms.group(2))
            continue
        section = None
        if not (m := _KV_RE.match(line)):
            continue
        key, val = m.group(1), m.group(2).strip()
        if not val:
            section, meta[key] = key, ([] if key == "verified" else {})
        elif val.startswith("{") and val.endswith("}"):
            meta[key] = _parse_flow_dict(val)
        elif val.startswith("[") and val.endswith("]"):
            meta[key] = _parse_flow_list(val)
        else:
            meta[key] = _unquote(val)
    return meta


def _parse_iso_dt(raw: Any) -> datetime | None:
    if not isinstance(raw, str) or not raw.strip():
        return None
    try:
        dt = datetime.fromisoformat(raw.strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    return dt if dt.tzinfo is not None else None


def _check_fresh(meta: dict[str, Any], label: str) -> str | None:
    gen = meta.get("generated")
    gen_dt = _parse_iso_dt(gen.get("at") if isinstance(gen, dict) else None)
    if gen_dt is None:
        return f"{label}: missing or invalid generated.at"
    verified = meta.get("verified")
    if not isinstance(verified, list) or not verified:
        return f"{label}: missing verified entries (unverified I204 concept)"
    if not any((dt := _parse_iso_dt(v.get("at"))) is not None and dt >= gen_dt for v in verified if isinstance(v, dict)):
        return f"{label}: no verified[].at >= generated.at (unverified I204 concept)"
    return None


def _fail(msg: str) -> int:
    print(f"ERROR: {msg}", file=sys.stderr)
    return 1


def _verify(args: argparse.Namespace) -> int:
    proj_path = Path(args.project_toml)
    if not proj_path.is_file():
        return _fail(f"Project.toml not found: {proj_path}")
    with proj_path.open("rb") as fh:
        proj = tomllib.load(fh)
    proj_ver = str(proj.get("version", "")).strip()
    mems_ver = str(proj.get("compat", {}).get("MacroEconometricModels", "")).lstrip("= ").strip()
    if not proj_ver or not mems_ver:
        return _fail("Project.toml missing version or compat.MacroEconometricModels")
    expected_ver = args.expected_version.lstrip("vV").strip() if args.expected_version is not None else None
    if expected_ver is not None and (not expected_ver or proj_ver != expected_ver):
        return _fail(f"Project.toml version {proj_ver} != expected version {args.expected_version!r}")
    target_ver, okf_dir = expected_ver or proj_ver, Path(args.okf_dir)
    if not okf_dir.is_dir():
        return _fail(f"OKF bundle directory not found: {okf_dir}")
    ver_rx = re.compile(rf"\bv{re.escape(target_ver)}\b")
    mems_rx = re.compile(rf"MacroEconometricModels(?:\.jl)?\s+v{re.escape(mems_ver)}\b")

    if not (index_path := okf_dir / "index.md").is_file():
        return _fail("OKF bundle missing root index.md")
    idx_meta = _parse_frontmatter(index_path)
    if str(idx_meta.get("okf_version", "")) != "0.3":
        return _fail(f"index.md okf_version must be '0.3', got {idx_meta.get('okf_version')!r}")
    if args.strict and not ver_rx.search(str(idx_meta.get("description", ""))):
        return _fail(f"index.md description does not mention v{target_ver}")

    if not (overview_path := okf_dir / "overview.md").is_file():
        return _fail("OKF bundle missing overview.md")
    ov_meta = _parse_frontmatter(overview_path)
    if str(ov_meta.get("type", "")) != "Package":
        return _fail(f"overview.md type must be 'Package', got {ov_meta.get('type')!r}")
    if args.strict:
        ov_desc = str(ov_meta.get("description", ""))
        if not ver_rx.search(ov_desc):
            return _fail(f"overview.md description does not mention v{target_ver}")
        if not mems_rx.search(ov_desc):
            return _fail(f"overview.md description does not mention MacroEconometricModels(.jl) v{mems_ver}")
        if err := _check_fresh(ov_meta, "overview.md"):
            return _fail(err)

    feature_count = 0
    for root, dirs, files in os.walk(okf_dir):
        dirs[:] = sorted(d for d in dirs if d.lower() not in _SKIP_DIRS and not d.startswith("."))
        for fname in sorted(files):
            if not fname.lower().endswith(".md") or fname.lower() in _SKIP_FILES:
                continue
            fpath = Path(root) / fname
            rel, meta = fpath.relative_to(okf_dir).as_posix(), _parse_frontmatter(fpath)
            if meta.get("type") != "Feature" or meta.get("status") == "deprecated":
                continue
            for field in ("title", "description", "resource"):
                if not isinstance(meta.get(field), str) or not meta[field].strip():
                    return _fail(f"{rel}: missing required non-empty '{field}'")
            if args.strict and (err := _check_fresh(meta, rel)):
                return _fail(err)
            feature_count += 1

    if feature_count < args.min_features:
        return _fail(f"Feature count {feature_count} < required minimum {args.min_features}")
    validate_script = okf_dir / "scripts" / "validate_okf.py"
    if args.strict and validate_script.is_file():
        try:
            import yaml  # noqa: F401
        except ImportError:
            pass
        else:
            proc = subprocess.run([sys.executable, str(validate_script), str(okf_dir), "--strict"],
                                  capture_output=True, text=True, encoding="utf-8", errors="replace")
            if proc.returncode != 0:
                return _fail(f"scripts/validate_okf.py --strict failed (rc={proc.returncode}): {(proc.stderr or proc.stdout).strip()}")
    print(json.dumps({"status": "ok", "frdc_version": target_ver, "mems_version": mems_ver,
                      "feature_count": feature_count, "strict": bool(args.strict)}))
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Verify Friedman-cli / OKF v0.3 release parity")
    ap.add_argument("--project-toml", default="Project.toml", help="Path to Project.toml")
    ap.add_argument("--okf-dir", required=True, help="Path to Friedman-cli-OKF bundle directory")
    ap.add_argument("--expected-version", default=None, help="Expected release version (optional leading v)")
    ap.add_argument("--min-features", type=int, default=50, help="Minimum active Feature concept count")
    ap.add_argument("--strict", action="store_true", help="Enforce version mentions, freshness, and validate_okf.py")
    return _verify(ap.parse_args())


if __name__ == "__main__":
    sys.exit(main())
