#!/usr/bin/env python3
"""Portable standalone end-to-end release smoke suite for Friedman-cli (frdc).

Pure Python 3 stdlib (zero external dependencies), cross-platform across Linux,
Windows, and macOS. Validates a built standalone `frdc` bundle under a clean,
zero-Julia PATH with isolated socket, state dir, and FRDC_DATA_ROOT.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

_CANARY = "FRDC_CANARY_9f3c7a_NEVER_LEAK"
_CLIP_BYTES = 3000
_WIN_ENV_KEYS = (
    "SYSTEMROOT", "WINDIR", "LOCALAPPDATA", "APPDATA", "USERPROFILE",
    "TEMP", "TMP", "USERNAME", "COMSPEC", "NUMBER_OF_PROCESSORS",
    "PROCESSOR_ARCHITECTURE", "HOMEDRIVE", "HOMEPATH",
)
_SKILL_FILES = (
    "friedman-cli/SKILL.md",
    "friedman-cli/references/recipes.md",
    "friedman-cli/references/structural-dsl.md",
    "friedman-cli/references/error-recovery.md",
    "friedman-cli/references/overwatch-env.md",
)


def _default_bin_path() -> str:
    return str(Path("build") / "frdc" / "bin" / ("frdc.exe" if os.name == "nt" else "frdc"))


def _clip(text: str, limit: int = _CLIP_BYTES) -> str:
    s = text.strip()
    return s if len(s) <= limit else "...\n" + s[-limit:]


def _fail(msg: str) -> None:
    print(f"FAIL: {msg}", file=sys.stderr)
    raise SystemExit(1)


def _assert(cond: bool, msg: str) -> None:
    if not cond:
        _fail(msg)


def _isolated_socket_path() -> str:
    tag = uuid.uuid4().hex[:8]
    return f"\\\\.\\pipe\\frdc-smoke-{tag}" if os.name == "nt" else f"/tmp/frdc-s-{tag}.sock"


def _make_clean_env(
    safe_root: Path, empty_depot: Path, tmp_home: Path, tmp_dir: Path,
    state_dir: Path, sock_path: str, skip_overwatch: bool, dev_mode: bool = False,
) -> Dict[str, str]:
    env: Dict[str, str] = {}
    if dev_mode:
        env.update(os.environ)
        env["TMPDIR"] = str(tmp_dir)
    elif os.name == "nt":
        for k in _WIN_ENV_KEYS:
            if os.environ.get(k):
                env[k] = os.environ[k]
        sysroot = env.get("SYSTEMROOT", r"C:\Windows")
        env["PATH"] = f"{sysroot}\\System32;{sysroot};{sysroot}\\System32\\Wbem"
        env["JULIA_DEPOT_PATH"] = str(empty_depot)
        env["JULIA_PKG_OFFLINE"] = "true"
    else:
        env.update(PATH="/usr/bin:/bin", HOME=str(tmp_home), TMPDIR=str(tmp_dir),
                   USER=os.environ.get("USER", "smoke"), LANG="C",
                   JULIA_DEPOT_PATH=str(empty_depot), JULIA_PKG_OFFLINE="true")
    env.update(
        FRDC_DATA_ROOT=str(safe_root),
        FRDC_SOCKET=sock_path,
        FRDC_STATE_DIR=str(state_dir),
        FRDC_DAEMON_START_TIMEOUT_MS="60000",
        FRDC_OVERWATCH="0" if skip_overwatch else "1",
    )
    return env


def _run_cmd(
    bin_path: str, args: Sequence[str], env: Dict[str, str], cwd: Path,
    *, expect_rc: int = 0, stdin_text: Optional[str] = None, timeout_s: float = 120.0,
) -> Tuple[int, str, str]:
    cmd = [bin_path, *args]
    proc = subprocess.run(
        cmd, input=stdin_text, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, encoding="utf-8", errors="replace", env=env, cwd=str(cwd), timeout=timeout_s,
    )
    out, err = proc.stdout or "", proc.stderr or ""
    if proc.returncode != expect_rc:
        _fail(f"{' '.join(cmd)} exited {proc.returncode} (expected {expect_rc})\nSTDOUT:\n{_clip(out)}\nSTDERR:\n{_clip(err)}")
    return proc.returncode, out, err


def _parse_envelope(stdout: str, label: str, expected_status: str = "ok") -> Dict[str, Any]:
    try:
        obj = json.loads(stdout)
    except json.JSONDecodeError as exc:
        _fail(f"{label}: invalid JSON stdout ({exc}): {_clip(stdout, 500)}")
    _assert(isinstance(obj, dict) and obj.get("schema_version") == 2, f"{label}: invalid Envelope v2")
    _assert(obj.get("status") == expected_status,
            f"{label}: status={obj.get('status')!r} != {expected_status!r}; payload={_clip(stdout, 500)}")
    return obj


def _table_kv(table: Dict[str, Any]) -> Dict[str, Any]:
    cols = table.get("columns", {})
    return {str(k): v for k, v in zip(cols.get("key", []), cols.get("value", []))}


def _rmtree_retry(path: Path) -> None:
    for attempt in range(5):
        try:
            if path.exists():
                shutil.rmtree(path)
            return
        except OSError:
            if attempt == 4:
                raise
            time.sleep(0.25)


def _check_fast_path(
    bin_path: str, base_env: Dict[str, str], safe_root: Path,
    work_cwd: Path, sock_path: str, timeout_s: float, require_okf: bool = False,
) -> None:
    fast_env = {**base_env, "FRDC_DAEMON": "0", "FRDC_NO_AUTOSTART": "1"}

    _, out, _ = _run_cmd(bin_path, ["--version"], fast_env, work_cwd, timeout_s=timeout_s)
    _assert(_parse_envelope(out, "--version").get("op") == "version", "--version wrong op")

    _, out, _ = _run_cmd(bin_path, ["schema"], fast_env, work_cwd, timeout_s=timeout_s)
    sch0 = json.loads(out)
    _assert(sch0.get("depth") == 0 and len(sch0.get("pillars", [])) >= 11 and int(sch0.get("total_ops", 0)) >= 400,
            f"unexpected depth-0 schema: {_clip(out, 300)}")

    _, out, _ = _run_cmd(bin_path, ["schema", "--search", "local projection"], fast_env, work_cwd, timeout_s=timeout_s)
    sch_s = json.loads(out)
    matches = sch_s.get("matches", [])
    _assert(sch_s.get("depth") == "search" and sch_s.get("query") == "local projection"
            and len(matches) >= 3 and any("lp" in str(m.get("op", "")) for m in matches),
            f"schema --search 'local projection' failed: {_clip(out, 300)}")

    # Tier-1/2 SQLite+FTS5 strict-alias discovery
    for query, expected_op in (
        ("did", "estimate.regression.did"),
        ("lp", "estimate.multivariate.lp"),
        ("fe", "estimate.regression.panel-reg"),
    ):
        _, out, _ = _run_cmd(bin_path, ["schema", "--search", query], fast_env, work_cwd, timeout_s=timeout_s)
        sr = json.loads(out)
        s_matches = sr.get("matches", [])
        _assert(
            sr.get("depth") == "search"
            and sr.get("query") == query
            and len(s_matches) >= 1
            and s_matches[0].get("op") == expected_op,
            f"schema --search {query!r} expected top match {expected_op!r}: {_clip(out, 300)}",
        )

    # Virtual-ID RFC 6902 self-healing
    for virtual_id, target_op in (
        ("estimate.regression.ols", "estimate.regression.reg"),
        ("test.dm", "test.diebold-mariano"),
    ):
        _, out, _ = _run_cmd(
            bin_path, ["schema", "--op", virtual_id], fast_env, work_cwd, expect_rc=2, timeout_s=timeout_s,
        )
        err_obj = _parse_envelope(out, f"schema --op {virtual_id}", expected_status="error").get("error") or {}
        patches = err_obj.get("suggested_patch") or []
        _assert(
            err_obj.get("code") == "usage/unknown-op"
            and err_obj.get("exit_code") == 2
            and err_obj.get("retryable") is False
            and err_obj.get("fixable_by_args") is True
            and any(
                isinstance(p, dict) and p.get("op") == "replace" and p.get("path") == "/op" and p.get("value") == target_op
                for p in patches
            ),
            f"schema --op {virtual_id} unexpected error policy or RFC 6902 patch -> {target_op}: {_clip(out, 400)}",
        )

    if require_okf:
        _, out, _ = _run_cmd(bin_path, ["schema", "--search", "leontief ghosh", "--okf"], fast_env, work_cwd, timeout_s=timeout_s)
        _assert("io/classical" in json.dumps(json.loads(out).get("okf_matches", [])),
                f"schema --search 'leontief ghosh' --okf missing io/classical: {_clip(out, 300)}")
        _, out, _ = _run_cmd(bin_path, ["schema", "--concept", "io/classical"], fast_env, work_cwd, timeout_s=timeout_s)
        _assert("LeontiefModel" in out, f"schema --concept io/classical missing LeontiefModel: {_clip(out, 300)}")

    _, out, _ = _run_cmd(
        bin_path, ["--format", "text", "skill", "print", "--file", "structural-dsl"],
        fast_env, work_cwd, timeout_s=timeout_s,
    )
    _assert("--economy prob.jld2" in out and "--handle prob.jld2" not in out,
            "skill print structural-dsl failed --economy prob.jld2 parity")

    skill_dir = safe_root / "skills"
    _, out, _ = _run_cmd(bin_path, ["skill", "install", "--target", str(skill_dir)], fast_env, work_cwd, timeout_s=timeout_s)
    _parse_envelope(out, "skill install")
    for rel in _SKILL_FILES:
        fp = skill_dir / rel
        _assert(fp.is_file() and fp.stat().st_size > 0, f"skill install missing {rel}")

    _, out, _ = _run_cmd(bin_path, ["skill", "install", "--target", str(skill_dir)], fast_env, work_cwd, expect_rc=3, timeout_s=timeout_s)
    err_dup = _parse_envelope(out, "skill install duplicate", expected_status="error").get("error") or {}
    _assert(
        err_dup.get("code") == "data/already-exists"
        and err_dup.get("exit_code") == 3
        and err_dup.get("retryable") is False
        and err_dup.get("fixable_by_args") is True,
        f"skill install duplicate unexpected error={err_dup}",
    )

    if os.name != "nt":
        _assert(not os.path.exists(sock_path), "fast-path unexpectedly created daemon socket")
    print("[ok] Phase 1: zero-Julia C99 fast path & offline skill bundle")


def _check_deleted_boot_cwd(
    bin_path: str, daemon_env: Dict[str, str], safe_root: Path, work_cwd: Path, timeout_s: float,
) -> None:
    boot_cwd = safe_root / "ephemeral_boot_cwd"
    boot_cwd.mkdir(parents=True, exist_ok=True)
    _, out, _ = _run_cmd(bin_path, ["data", "example", "--dataset", "denmark"], daemon_env, boot_cwd, timeout_s=timeout_s)
    _assert(_parse_envelope(out, "boot data.example")["tables"][0]["nrows_total"] == 55, "denmark nrows != 55")

    _rmtree_retry(boot_cwd)
    _assert(not boot_cwd.exists(), f"failed to delete ephemeral boot CWD: {boot_cwd}")

    _, out, _ = _run_cmd(
        bin_path, ["data", "example", "--dataset", "denmark", "--save", "den.jld2"],
        daemon_env, work_cwd, timeout_s=timeout_s,
    )
    _parse_envelope(out, "post-rmdir data.example")
    _assert((work_cwd / "den.jld2").is_file(), "den.jld2 not saved after deleting boot CWD")
    print("[ok] Phase 2: deleted-boot-CWD daemon/Overwatch resilience")


def _check_confinement(
    bin_path: str, daemon_env: Dict[str, str], outside_file: Path, work_cwd: Path, timeout_s: float,
) -> None:
    for label, args in (
        ("run @outside", ["run", f"@{outside_file}"]),
        ("--params @outside", ["data", "example", "--params", f"@{outside_file}"]),
    ):
        _, out, err = _run_cmd(bin_path, args, daemon_env, work_cwd, expect_rc=2, timeout_s=timeout_s)
        err_obj = _parse_envelope(out, label, expected_status="error").get("error") or {}
        _assert(
            err_obj.get("code") == "usage/path-denied"
            and err_obj.get("exit_code") == 2
            and err_obj.get("retryable") is False
            and err_obj.get("fixable_by_args") is True,
            f"{label}: unexpected error={err_obj}",
        )
        _assert(_CANARY not in out and _CANARY not in err, f"{label}: leaked outside secret canary!")
    print("[ok] Phase 3: FRDC_DATA_ROOT confinement (run @outside & --params @outside)")


def _check_compute_and_dag(
    bin_path: str, daemon_env: Dict[str, str], work_cwd: Path, timeout_s: float,
) -> None:
    _, out, _ = _run_cmd(
        bin_path,
        ["estimate", "multivariate", "var", "--data", ":denmark", "--cols", "LRM,LRY,IBO,IDE", "--lags", "2", "--save", "ws.jld2#var2"],
        daemon_env, work_cwd, timeout_s=timeout_s,
    )
    _parse_envelope(out, "estimate.multivariate.var")
    _assert((work_cwd / "ws.jld2").is_file(), "ws.jld2 not created")

    _, out, _ = _run_cmd(
        bin_path,
        ["--horizons", "0,1,4,8,12", "irf", "--handle", "ws.jld2#var2", "--horizons", "20", "--method", "cholesky", "--save", "ws.jld2#irf"],
        daemon_env, work_cwd, timeout_s=timeout_s,
    )
    h_vals = set(_parse_envelope(out, "irf")["tables"][0]["columns"]["horizon"])
    _assert(12 in h_vals and h_vals.issubset({0, 1, 4, 8, 12}), f"unexpected IRF horizons: {h_vals}")

    _, out, _ = _run_cmd(
        bin_path, ["structural", "preset", "--name", "woodford_2003", "--save", "wf.jld2"],
        daemon_env, work_cwd, timeout_s=timeout_s,
    )
    _parse_envelope(out, "structural.preset woodford_2003")

    _, out, _ = _run_cmd(
        bin_path, ["handle", "show", "--handle", "wf.jld2", "--view", "parameters"],
        daemon_env, work_cwd, timeout_s=timeout_s,
    )
    env_p = _parse_envelope(out, "handle.show --view parameters")
    _assert(env_p["tables"][0]["name"] == "parameters" and env_p["tables"][0]["nrows_total"] >= 1,
            "woodford_2003 parameters view empty or missing")

    dag_501 = {
        "schema_version": 2,
        "nodes": [{"id": f"n{i}", "op": "data.example", "params": {"dataset": "denmark"}} for i in range(1, 502)],
    }
    dag_path = work_cwd / "dag501.json"
    dag_path.write_text(json.dumps(dag_501), encoding="utf-8")
    _, out, _ = _run_cmd(bin_path, ["run", f"@{dag_path.name}"], daemon_env, work_cwd, expect_rc=2, timeout_s=timeout_s)
    err_501 = _parse_envelope(out, "501-node DAG", expected_status="error").get("error") or {}
    _assert(
        err_501.get("code") == "usage/resource-limit-exceeded"
        and err_501.get("exit_code") == 2
        and err_501.get("retryable") is False
        and err_501.get("fixable_by_args") is True,
        f"501-node DAG unexpected error={err_501}",
    )
    print("[ok] Phase 4: multi-pillar compute (VAR/IRF/woodford_2003/501-node DAG)")


def _check_plotting_and_report(
    bin_path: str, daemon_env: Dict[str, str], work_cwd: Path, timeout_s: float,
) -> None:
    for fname in ("irf.svg", "irf.png", "irf.pdf", "irf.html"):
        _, out, _ = _run_cmd(bin_path, ["plot", "--handle", "ws.jld2#irf", "--out", fname], daemon_env, work_cwd, timeout_s=timeout_s)
        _parse_envelope(out, f"plot {fname}")
        raw = (work_cwd / fname).read_bytes()
        _assert(len(raw) > 32, f"plot artifact {fname} too small ({len(raw)} B)")
        if fname.endswith(".svg"):
            head = raw.decode("utf-8", errors="replace").lstrip()
            _assert(head.startswith("<svg") or head.startswith("<?xml"), f"invalid SVG magic in {fname}")
        elif fname.endswith(".png"):
            _assert(raw.startswith(b"\x89PNG\r\n\x1a\n"), f"invalid PNG magic in {fname}")
        elif fname.endswith(".pdf"):
            _assert(raw.startswith(b"%PDF-"), f"invalid PDF magic in {fname}")
        else:
            txt = raw.decode("utf-8", errors="replace").lower()
            _assert("<html" in txt or "<!doctype html" in txt, f"invalid HTML content in {fname}")

    _, out, _ = _run_cmd(
        bin_path, ["--format", "latex", "report", "--handle", "ws.jld2#var2"],
        daemon_env, work_cwd, timeout_s=timeout_s,
    )
    _assert(any(t in out for t in ("\\begin{tabular}", "\\begin{table}", "\\toprule", "\\begin{")),
            f"unexpected LaTeX report: {_clip(out, 300)}")
    print("[ok] Phase 5: headless 4-format plotting (SVG/PNG/PDF/HTML) & LaTeX report")


def _check_daemon_and_jobs(
    bin_path: str, daemon_env: Dict[str, str], sock_path: str,
    work_cwd: Path, skip_overwatch: bool, timeout_s: float,
) -> None:
    _, out, _ = _run_cmd(bin_path, ["daemon", "status", "--socket", sock_path], daemon_env, work_cwd, timeout_s=timeout_s)
    env_st = _parse_envelope(out, "daemon status")
    _assert("Dict(" not in out and "Vector{Any}(" not in out, "daemon status leaked stringified Dict/Vector")
    tables = env_st.get("tables", [])
    _assert(len(tables) >= 2 and tables[0].get("name") == "summary", f"unexpected status tables: {[t.get('name') for t in tables]}")
    summary_kv = _table_kv(tables[0])
    _assert(summary_kv.get("running") is True, f"daemon status running != true: {summary_kv}")

    if not skip_overwatch:
        tnames = {t.get("name") for t in tables}
        if summary_kv.get("overwatch") is True:
            _assert({"summary", "workers", "queues", "scheduler"}.issubset(tnames), f"missing Overwatch tables: {tnames}")

        _, out, _ = _run_cmd(
            bin_path, ["job", "submit", "--op", "data.example", "--params", '{"dataset":"denmark"}'],
            daemon_env, work_cwd, timeout_s=timeout_s,
        )
        t_sub = _parse_envelope(out, "job submit")["tables"][0]
        sub_cols = t_sub["columns"]
        job_id = str(sub_cols["job_id"][0]) if "job_id" in sub_cols else str(_table_kv(t_sub).get("job_id", ""))
        _assert(job_id.startswith("job_"), f"invalid job_id from job submit: {job_id!r}")

        _, out, _ = _run_cmd(
            bin_path, ["job", "wait", job_id, "--all", "--timeout-ms", "30000", "--emit-result"],
            daemon_env, work_cwd, timeout_s=timeout_s,
        )
        w_cols = _parse_envelope(out, "job wait")["tables"][0]["columns"]
        _assert(w_cols.get("state") == ["succeeded"] and w_cols.get("exit_code") == [0],
                f"unexpected job wait cols: {w_cols}")
    print("[ok] Phase 6: structured daemon.status & async job.submit/job.wait")


def _check_mcp_and_spill(
    bin_path: str, daemon_env: Dict[str, str], safe_root: Path, work_cwd: Path,
    timeout_s: float, require_okf: bool = False,
) -> None:
    mcp_env = {**daemon_env, "FRDC_MAX_OUTPUT_BYTES": "1024"}
    reqs = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize",
         "params": {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "smoke-e2e", "version": "1.0"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "resources/read", "params": {"uri": "frdc://docs/quickref"}},
        {"jsonrpc": "2.0", "id": 3, "method": "resources/read", "params": {"uri": "frdc://schema/estimate.multivariate.var"}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call",
         "params": {"name": "frdc_data", "arguments": {"op": "data.example", "params": {"dataset": "denmark"}}}},
    ]
    if require_okf:
        reqs.append({"jsonrpc": "2.0", "id": 5, "method": "resources/read", "params": {"uri": "frdc://okf/io/classical"}})
    _, out, _ = _run_cmd(
        bin_path, ["serve", "--mcp", "--mode", "all"], mcp_env, work_cwd,
        stdin_text="\n".join(json.dumps(r) for r in reqs) + "\n", timeout_s=timeout_s,
    )
    by_id = {m["id"]: m for ln in out.splitlines() if ln.strip() for m in (json.loads(ln),) if isinstance(m.get("id"), int)}
    expected_ids = (1, 2, 3, 4, 5) if require_okf else (1, 2, 3, 4)
    for rid in expected_ids:
        _assert(rid in by_id, f"MCP response missing id={rid}")

    r1 = by_id[1].get("result", {})
    _assert(r1.get("protocolVersion") == "2024-11-05" and bool(str(r1.get("instructions", "")).strip()), "MCP initialize invalid")

    c2 = by_id[2].get("result", {}).get("contents", [{}])[0]
    txt2 = c2.get("text", "")
    _assert(c2.get("mimeType") == "text/markdown" and "Invocation Grammar" in txt2 and "(@id" not in txt2 and "(@ref" not in txt2,
            "MCP quickref resource invalid")

    c3 = by_id[3].get("result", {}).get("contents", [{}])[0]
    sch_var = json.loads(c3.get("text", "{}"))
    _assert(c3.get("mimeType") == "application/json" and sch_var.get("op") == "estimate.multivariate.var" and "json_schema" in sch_var,
            "MCP schema resource invalid")

    r4 = by_id[4].get("result", {})
    _assert(r4.get("isError") is False, f"MCP tools/call failed: {r4}")
    env_call = _parse_envelope(r4["content"][0]["text"], "MCP tools/call data.example")
    spills = [a for a in env_call.get("artifacts", []) if a.get("kind") == "spill"]
    _assert(len(spills) >= 1, f"expected MCP auto-spill artifact under FRDC_MAX_OUTPUT_BYTES=1024; got {env_call.get('artifacts')}")
    spill_path = Path(spills[0]["path"])
    spill_resolved = (spill_path if spill_path.is_absolute() else work_cwd / spill_path).resolve()
    _assert(spill_resolved.is_file() and spill_resolved.stat().st_size > 0, f"spill file missing: {spill_resolved}")
    _assert(str(spill_resolved).startswith(str(safe_root.resolve())), f"spill file escaped FRDC_DATA_ROOT: {spill_resolved}")
    if require_okf:
        c5 = by_id[5].get("result", {}).get("contents", [{}])[0]
        _assert(c5.get("mimeType") == "text/markdown" and "LeontiefModel" in c5.get("text", ""),
                f"MCP OKF resource frdc://okf/io/classical invalid: {_clip(json.dumps(c5), 300)}")
    print("[ok] Phase 7: MCP JSON-RPC 2.0 resources/read, tools/call & auto-spill")


def main() -> int:
    ap = argparse.ArgumentParser(description="Portable standalone E2E smoke test for Friedman-cli (frdc)")
    ap.add_argument("--bin", default=_default_bin_path(), help="Path to built frdc binary")
    ap.add_argument("--skip-overwatch", action="store_true", help="Disable Overwatch and skip async job.* checks")
    ap.add_argument("--dev-mode", action="store_true", help="Keep PATH/JULIA_DEPOT_PATH for dev thin-wrapper compute phases (Phase 1 stays zero-Julia)")
    ap.add_argument("--timeout-s", type=float, default=120.0, help="Per-command timeout in seconds")
    ap.add_argument("--require-okf", action="store_true", help="Require bundled OKF v0.3 concepts in CLI search and MCP resources/read")
    args = ap.parse_args()

    bin_path = os.path.abspath(args.bin)
    _assert(os.path.isfile(bin_path), f"frdc binary not found: {bin_path}")

    sock_path = _isolated_socket_path()
    base_tmp = Path(tempfile.mkdtemp(prefix="frdc-e2e-"))
    safe_root, outside_dir, empty_depot = base_tmp / "safe_root", base_tmp / "outside", base_tmp / "depot"
    work_cwd, tmp_home, tmp_dir, state_dir = safe_root / "work", base_tmp / "home", base_tmp / "tmp", base_tmp / "state"
    for d in (work_cwd, outside_dir, empty_depot, tmp_home, tmp_dir, state_dir):
        d.mkdir(parents=True, exist_ok=True)
    outside_file = outside_dir / "secret.json"
    outside_file.write_text(json.dumps({"canary": _CANARY}) + "\n", encoding="utf-8")

    strict_env = _make_clean_env(safe_root, empty_depot, tmp_home, tmp_dir, state_dir, sock_path, args.skip_overwatch, dev_mode=False)
    base_env = _make_clean_env(safe_root, empty_depot, tmp_home, tmp_dir, state_dir, sock_path, args.skip_overwatch, dev_mode=args.dev_mode)
    daemon_env = {**base_env, "FRDC_DAEMON": "1", "FRDC_NO_AUTOSTART": "0"}
    try:
        _check_fast_path(bin_path, strict_env, safe_root, work_cwd, sock_path, args.timeout_s, require_okf=args.require_okf)
        _check_deleted_boot_cwd(bin_path, daemon_env, safe_root, work_cwd, args.timeout_s)
        _check_confinement(bin_path, daemon_env, outside_file, work_cwd, args.timeout_s)
        _check_compute_and_dag(bin_path, daemon_env, work_cwd, args.timeout_s)
        _check_plotting_and_report(bin_path, daemon_env, work_cwd, args.timeout_s)
        _check_daemon_and_jobs(bin_path, daemon_env, sock_path, work_cwd, args.skip_overwatch, args.timeout_s)
        _check_mcp_and_spill(bin_path, daemon_env, safe_root, work_cwd, args.timeout_s, require_okf=args.require_okf)
    finally:
        stop_env = {**base_env, "FRDC_NO_AUTOSTART": "1"}
        try:
            subprocess.run([bin_path, "daemon", "stop", "--socket", sock_path],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=stop_env, timeout=20.0)
        except Exception:
            pass
        if os.name != "nt" and os.path.exists(sock_path):
            try:
                os.unlink(sock_path)
            except OSError:
                pass
        try:
            _rmtree_retry(base_tmp)
        except Exception:
            pass

    print("smoke_release_e2e: ALL 7 PHASES PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
