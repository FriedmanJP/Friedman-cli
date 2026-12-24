#!/usr/bin/env python3
"""Zero-Julia native Windows ARM64 C99 thin-wrapper builder for Friedman-cli.

Compiles vendored SQLite 3.x (cached per target triple without -Werror) and
all first-party C99 thin-wrapper sources (strict -std=c99 -Wall -Wextra -Werror)
via llvm-mingw (aarch64-w64-mingw32-clang), replaces <app-dir>/bin/frdc.exe
atomically after verifying PE IMAGE_FILE_HEADER.Machine == 0xAA64, and leaves
x64 bin/frdc-engine.exe and lib/libfrdc_sqlite.dll untouched.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import shutil
import struct
import subprocess
import sys
import tomllib
from pathlib import Path
from typing import Dict, List, Optional, Tuple

PE_MACHINE_ARM64 = 0xAA64

# Kept in exact parity with tools/build_thin_wrapper.jl (_WRAPPER_SOURCES + sys_win32.c).
WRAPPER_SOURCES: Tuple[str, ...] = (
    "frdc_thin.c",
    "daemon_client.c",
    "mcp_proxy.c",
    "overwatch_core.c",
    "overwatch_jobs.c",
    "search_sqlite.c",
    "sys_win32.c",
    "yyjson.c",
)

# Kept in exact parity with tools/build_thin_wrapper.jl (_SQLITE_DEFINES).
SQLITE_DEFINES: Tuple[str, ...] = (
    "-DSQLITE_ENABLE_FTS5",
    "-DSQLITE_OMIT_LOAD_EXTENSION",
    "-DSQLITE_OMIT_DEPRECATED",
    "-DSQLITE_OMIT_PROGRESS_CALLBACK",
    "-DSQLITE_OMIT_SHARED_CACHE",
    "-DSQLITE_DEFAULT_MEMSTATUS=0",
    "-DSQLITE_DQS=0",
    "-DSQLITE_LIKE_DOESNT_MATCH_BLOBS",
    "-DSQLITE_THREADSAFE=1",
)


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _read_build_versions(repo_root: Path) -> Tuple[str, str, str]:
    proj_path = repo_root / "Project.toml"
    proj: Dict[str, object] = {}
    if proj_path.is_file():
        with proj_path.open("rb") as fh:
            proj = tomllib.load(fh)
    cli_ver = str(proj.get("version", "2.1.0"))

    mems_ver = ""
    mf_path = repo_root / "Manifest.toml"
    if mf_path.is_file():
        with mf_path.open("rb") as fh:
            mf = tomllib.load(fh)
        deps = mf.get("deps", {})
        if isinstance(deps, dict):
            entries = deps.get("MacroEconometricModels")
            if isinstance(entries, list) and entries and isinstance(entries[0], dict):
                v = entries[0].get("version")
                if v is not None:
                    mems_ver = str(v)
    if not mems_ver:
        compat = proj.get("compat", {})
        raw = str(compat.get("MacroEconometricModels", "=2.2.0")) if isinstance(compat, dict) else "=2.2.0"
        mems_ver = raw.lstrip("=~^ >") or "2.2.0"

    ver_file = repo_root / "VERSION"
    jl_ver = ver_file.read_text(encoding="utf-8").strip() if ver_file.is_file() else "1.13"
    if not jl_ver:
        jl_ver = "1.13"
    return cli_ver, mems_ver, jl_ver


def _resolve_cc(cc_arg: str) -> str:
    cand = cc_arg.strip()
    if not cand:
        sys.exit("ERROR: --cc must be non-empty")
    p = Path(cand)
    if p.is_file():
        return str(p.resolve())
    found = shutil.which(cand)
    if found:
        return found
    sys.exit(f"ERROR: ARM64 C compiler not found: {cand}")


def _compiler_triple(compiler: str) -> str:
    try:
        raw = subprocess.check_output(
            [compiler, "-dumpmachine"], text=True, stderr=subprocess.DEVNULL
        ).strip()
    except (OSError, subprocess.CalledProcessError):
        raw = "aarch64-w64-mingw32"
    sanitized = re.sub(r"[^A-Za-z0-9._-]", "_", raw)
    return sanitized or "aarch64-w64-mingw32"


def read_pe_machine(path: Path) -> int:
    data_size = path.stat().st_size
    if data_size < 64:
        raise ValueError(f"{path} is too small ({data_size} bytes) to be a PE binary")
    with path.open("rb") as fh:
        dos = fh.read(64)
        mz = struct.unpack_from("<H", dos, 0)[0]
        if mz != 0x5A4D:
            raise ValueError(f"{path} missing MZ header (got 0x{mz:04X})")
        pe_off = struct.unpack_from("<I", dos, 0x3C)[0]
        if pe_off + 6 > data_size:
            raise ValueError(f"{path} has truncated PE header offset {pe_off}")
        fh.seek(pe_off)
        pe_sig, machine = struct.unpack("<IH", fh.read(6))
        if pe_sig != 0x00004550:
            raise ValueError(f"{path} missing PE signature (got 0x{pe_sig:08X})")
        return int(machine)


def _ensure_sqlite_obj(compiler: str, triple: str, wrapper_dir: Path, cache_dir: Path) -> Path:
    cache_dir.mkdir(parents=True, exist_ok=True)
    sqlite_c = wrapper_dir / "sqlite3.c"
    sqlite_h = wrapper_dir / "sqlite3.h"
    if not (sqlite_c.is_file() and sqlite_h.is_file()):
        sys.exit(f"ERROR: Missing vendored SQLite amalgamation at {wrapper_dir}/sqlite3.{{c,h}}")

    obj_path = cache_dir / "sqlite3.o"
    stamp_path = cache_dir / "sqlite3.stamp"
    flags = ["-c", "-O2", f"-I{wrapper_dir}", *SQLITE_DEFINES]

    stamp_payload = (
        "\n".join(
            [
                f"compiler={compiler}",
                f"triple={triple}",
                f"flags={' '.join(flags)}",
                f"sqlite3.c={_sha256_file(sqlite_c)}",
                f"sqlite3.h={_sha256_file(sqlite_h)}",
            ]
        )
        + "\n"
    )
    expected_stamp = hashlib.sha256(stamp_payload.encode("utf-8")).hexdigest()

    if obj_path.is_file() and stamp_path.is_file():
        if stamp_path.read_text(encoding="utf-8").strip() == expected_stamp:
            print(f"Reusing cached sqlite3.o: {obj_path}")
            return obj_path

    tmp_obj = obj_path.with_suffix(".o.tmp")
    cmd = [compiler, *flags, str(sqlite_c), "-o", str(tmp_obj)]
    print(f"Compiling vendored SQLite amalgamation (no -Werror): {' '.join(cmd)}")
    try:
        subprocess.run(cmd, check=True)
        os.replace(tmp_obj, obj_path)
        stamp_path.write_text(expected_stamp + "\n", encoding="utf-8")
    except BaseException:
        if tmp_obj.exists():
            tmp_obj.unlink(missing_ok=True)
        raise
    return obj_path


def _snapshot_file(path: Path) -> Optional[Tuple[int, int]]:
    if not path.is_file():
        return None
    st = path.stat()
    return (st.st_size, st.st_mtime_ns)


def build_arm64_wrapper(
    app_dir: Path,
    cc_arg: str,
    repo_root: Path,
    obj_cache_dir: Optional[Path] = None,
) -> Path:
    wrapper_dir = repo_root / "packaging" / "thin_wrapper"
    bin_dir = app_dir / "bin"
    bin_dir.mkdir(parents=True, exist_ok=True)

    engine_path = bin_dir / "frdc-engine.exe"
    sqlite_dll_path = app_dir / "lib" / "libfrdc_sqlite.dll"
    engine_before = _snapshot_file(engine_path)
    sqlite_dll_before = _snapshot_file(sqlite_dll_path)

    cli_ver, mems_ver, jl_ver = _read_build_versions(repo_root)
    compiler = _resolve_cc(cc_arg)
    triple = _compiler_triple(compiler)
    eff_cache = (
        obj_cache_dir.resolve()
        if obj_cache_dir is not None
        else (repo_root / "build" / "objcache" / "aarch64-w64-mingw32").resolve()
    )

    sqlite_obj = _ensure_sqlite_obj(compiler, triple, wrapper_dir, eff_cache)

    srcs: List[str] = []
    for name in WRAPPER_SOURCES:
        p = wrapper_dir / name
        if not p.is_file():
            sys.exit(f"ERROR: Missing C99 thin-wrapper source file: {p}")
        srcs.append(str(p))

    out_exe = bin_dir / "frdc.exe"
    tmp_exe = bin_dir / "frdc.exe.tmp"
    flags = [
        "-std=c99",
        "-O2",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-municode",
        f"-I{wrapper_dir}",
        f'-DFRDC_CLI_VERSION="{cli_ver}"',
        f'-DFRDC_MEMS_VERSION="{mems_ver}"',
        f'-DFRDC_JULIA_VERSION="{jl_ver}"',
    ]
    cmd = [compiler, *flags, *srcs, str(sqlite_obj), "-o", str(tmp_exe), "-ladvapi32"]
    print(f"Compiling native Windows ARM64 C99 thin wrapper: {' '.join(cmd)}")
    try:
        subprocess.run(cmd, check=True)
        machine = read_pe_machine(tmp_exe)
        if machine != PE_MACHINE_ARM64:
            sys.exit(
                f"ERROR: Built wrapper PE Machine mismatch: expected 0x{PE_MACHINE_ARM64:04X} (ARM64), "
                f"got 0x{machine:04X}"
            )
        os.replace(tmp_exe, out_exe)
    except BaseException:
        if tmp_exe.exists():
            tmp_exe.unlink(missing_ok=True)
        raise

    if _snapshot_file(engine_path) != engine_before:
        sys.exit(f"ERROR: Unexpected mutation to {engine_path}")
    if _snapshot_file(sqlite_dll_path) != sqlite_dll_before:
        sys.exit(f"ERROR: Unexpected mutation to {sqlite_dll_path}")

    size_kib = out_exe.stat().st_size / 1024.0
    print(
        f"Built native ARM64 Friedman-cli {cli_ver} wrapper "
        f"(MEMs {mems_ver}, Julia {jl_ver}, target {triple}, PE Machine=0x{PE_MACHINE_ARM64:04X}):"
    )
    print(f"  Wrapper: {out_exe} ({size_kib:.1f} KiB)")
    print(f"  ObjDir:  {eff_cache}")
    return out_exe


def main() -> int:
    repo_default = Path(__file__).resolve().parent.parent
    ap = argparse.ArgumentParser(
        description="Build native Windows ARM64 (0xAA64) bin/frdc.exe without Julia."
    )
    ap.add_argument(
        "--app-dir",
        default=str(repo_default / "build" / "frdc"),
        help="Target standalone app directory containing x64 bin/frdc-engine.exe",
    )
    ap.add_argument(
        "--cc",
        default="aarch64-w64-mingw32-clang",
        help="ARM64 MinGW C compiler path or name (default: aarch64-w64-mingw32-clang)",
    )
    ap.add_argument(
        "--obj-cache-dir",
        default=None,
        help="Object cache directory (default: build/objcache/aarch64-w64-mingw32)",
    )
    ap.add_argument(
        "--repo-root",
        default=str(repo_default),
        help="Repository root directory",
    )
    args = ap.parse_args()

    build_arm64_wrapper(
        app_dir=Path(args.app_dir).resolve(),
        cc_arg=args.cc,
        repo_root=Path(args.repo_root).resolve(),
        obj_cache_dir=Path(args.obj_cache_dir) if args.obj_cache_dir else None,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
