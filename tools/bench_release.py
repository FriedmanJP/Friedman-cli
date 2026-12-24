#!/usr/bin/env python3
"""Release latency benchmark harness for Friedman-cli (frdc) v2.1.0.

Measures four agent-critical latency budgets against a built standalone `frdc`
binary (zero external Python dependencies):

    1. --version                        (cold C99 fast path,    budget 30 ms)
    2. schema --search huggett          (cold C99 SQLite+FTS5,   budget 35 ms)
    3. serve --mcp --mode all           (cold C99 MCP list,      budget 30 ms)
    4. data example --dataset denmark   (warm FRDIPC daemon,     budget 150 ms)

Outputs a Markdown summary table to stdout (and appends to $GITHUB_STEP_SUMMARY
when set), optionally writes a structured JSON report via --json-out, and exits
non-zero on budget breach when --enforce is passed. Any command failure exits
non-zero unconditionally.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import statistics
import subprocess
import sys
import time
import uuid
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple


_STDERR_LIMIT = 4000

_MCP_BENCH_STDIN = (
    '{"jsonrpc":"2.0","id":1,"method":"initialize",'
    '"params":{"protocolVersion":"2024-11-05",'
    '"clientInfo":{"name":"bench","version":"2.1.0"},"capabilities":{}}}\n'
    '{"jsonrpc":"2.0","method":"notifications/initialized"}\n'
    '{"jsonrpc":"2.0","id":2,"method":"tools/list"}\n'
)


def _default_bin_path() -> str:
    ext = ".exe" if os.name == "nt" else ""
    return str(Path("build") / "frdc" / "bin" / f"frdc{ext}")


def _clip(text: str, limit: int = _STDERR_LIMIT) -> str:
    text = text.strip()
    if len(text) <= limit:
        return text
    return "...\n" + text[-limit:]


def _fail_broken(cmd: List[str], returncode: int, stdout: str, stderr: str) -> None:
    detail = _clip(stderr) or _clip(stdout) or "(no stdout or stderr)"
    sys.exit(f"FAIL: {' '.join(cmd)} exited {returncode} -- broken, not slow\n{detail}")


def _validate_version(stdout: str, _stderr: str) -> None:
    obj = json.loads(stdout)
    if obj.get("status") != "ok" or obj.get("op") != "version":
        sys.exit(f"FAIL: unexpected --version envelope: {_clip(stdout, 500)}")


def _validate_schema_search(stdout: str, _stderr: str) -> None:
    obj = json.loads(stdout)
    if obj.get("depth") != "search" or obj.get("query") != "huggett":
        sys.exit(f"FAIL: unexpected schema --search response: {_clip(stdout, 500)}")


def _validate_mcp_all(stdout: str, _stderr: str) -> None:
    lines = [ln.strip() for ln in stdout.splitlines() if ln.strip()]
    if len(lines) != 2:
        sys.exit(f"FAIL: serve --mcp expected 2 response lines, got {len(lines)}")
    init_resp = json.loads(lines[0])
    list_resp = json.loads(lines[1])
    if init_resp.get("id") != 1 or init_resp.get("result", {}).get("protocolVersion") != "2024-11-05":
        sys.exit(f"FAIL: unexpected MCP initialize response: {_clip(lines[0], 500)}")
    tools = list_resp.get("result", {}).get("tools", [])
    if len(tools) != 18:
        sys.exit(f"FAIL: expected 18 MCP tools in --mode all, got {len(tools)}")


def _validate_data_example(stdout: str, _stderr: str) -> None:
    obj = json.loads(stdout)
    if obj.get("status") != "ok" or obj.get("op") != "data.example":
        sys.exit(f"FAIL: unexpected data example envelope: {_clip(stdout, 500)}")


def _run_once(
    cmd: List[str],
    env: Dict[str, str],
    stdin_text: Optional[str] = None,
    validator: Optional[Callable[[str, str], None]] = None,
    timeout_s: float = 60.0,
) -> float:
    t0 = time.perf_counter()
    proc = subprocess.run(
        cmd,
        input=stdin_text,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        env=env,
        timeout=timeout_s,
    )
    dt_ms = (time.perf_counter() - t0) * 1000.0
    if proc.returncode != 0:
        _fail_broken(cmd, proc.returncode, proc.stdout or "", proc.stderr or "")
    if validator is not None:
        validator(proc.stdout or "", proc.stderr or "")
    return dt_ms


def _run_case(
    cmd: List[str],
    runs: int,
    env: Dict[str, str],
    stdin_text: Optional[str] = None,
    validator: Optional[Callable[[str, str], None]] = None,
) -> List[float]:
    return [_run_once(cmd, env, stdin_text=stdin_text, validator=validator) for _ in range(runs)]


def _isolated_socket_path() -> str:
    tag = uuid.uuid4().hex[:8]
    if os.name == "nt":
        return f"\\\\.\\pipe\\frdc-bench-{tag}"
    return f"/tmp/frdc-b-{tag}.sock"


def _run_warm_daemon_case(bin_path: str, runs: int, base_env: Dict[str, str]) -> List[float]:
    sock = _isolated_socket_path()
    daemon_env = dict(base_env)
    daemon_env["FRDC_DAEMON"] = "1"
    daemon_env["FRDC_NO_AUTOSTART"] = "0"
    daemon_env["FRDC_SOCKET"] = sock
    daemon_env["FRDC_DAEMON_START_TIMEOUT_MS"] = "60000"

    cmd = [bin_path, "--log-level", "error", "data", "example", "--dataset", "denmark"]
    try:
        # Unmeasured warm-up: auto-starts isolated resident daemon and warms execution path.
        _run_once(cmd, daemon_env, validator=_validate_data_example, timeout_s=120.0)
        return _run_case(cmd, runs, daemon_env, validator=_validate_data_example)
    finally:
        stop_env = dict(base_env)
        stop_env["FRDC_SOCKET"] = sock
        stop_env["FRDC_NO_AUTOSTART"] = "1"
        try:
            subprocess.run(
                [bin_path, "daemon", "stop", "--socket", sock],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                env=stop_env,
                timeout=15.0,
            )
        except Exception:
            pass
        if os.name != "nt":
            try:
                if os.path.exists(sock):
                    os.unlink(sock)
            except OSError:
                pass


def main() -> int:
    ap = argparse.ArgumentParser(description="Friedman-cli v2.1.0 release latency benchmark harness")
    ap.add_argument("--bin", default=_default_bin_path(), help="Path to built frdc binary")
    ap.add_argument("--runs", type=int, default=5, help="Timed runs per case (default: 5)")
    ap.add_argument("--budget-version-ms", type=float, default=30.0)
    ap.add_argument("--budget-schema-ms", type=float, default=35.0)
    ap.add_argument("--budget-mcp-ms", type=float, default=30.0)
    ap.add_argument("--budget-daemon-ms", type=float, default=150.0)
    ap.add_argument("--json-out", default=None, help="Optional path to write JSON benchmark report")
    ap.add_argument("--enforce", action="store_true", help="Exit non-zero if any latency budget is breached")
    args = ap.parse_args()

    if args.runs < 1:
        sys.exit("FAIL: --runs must be >= 1")

    bin_path = os.path.normpath(args.bin)
    if not os.path.isfile(bin_path):
        sys.exit(f"FAIL: binary not found: {bin_path}")

    base_env = dict(os.environ)
    fast_env = dict(base_env)
    fast_env["FRDC_NO_AUTOSTART"] = "1"
    fast_env["FRDC_DAEMON"] = "0"

    fast_specs: List[Tuple[str, List[str], Optional[str], Callable[[str, str], None], float]] = [
        ("--version", [bin_path, "--version"], None, _validate_version, args.budget_version_ms),
        (
            "schema --search huggett",
            [bin_path, "schema", "--search", "huggett"],
            None,
            _validate_schema_search,
            args.budget_schema_ms,
        ),
        (
            "serve --mcp --mode all",
            [bin_path, "serve", "--mcp", "--mode", "all"],
            _MCP_BENCH_STDIN,
            _validate_mcp_all,
            args.budget_mcp_ms,
        ),
    ]

    results = []
    breached: List[str] = []

    for label, cmd, stdin_text, validator, budget in fast_specs:
        # One untimed warm-up to settle OS dynamic loader / page cache, then N timed cold spawns.
        _run_once(cmd, fast_env, stdin_text=stdin_text, validator=validator)
        times = _run_case(cmd, args.runs, fast_env, stdin_text=stdin_text, validator=validator)
        best = min(times)
        med = statistics.median(times)
        passed = best <= budget
        if not passed:
            breached.append(label)
        results.append({
            "name": label,
            "best_ms": round(best, 2),
            "median_ms": round(med, 2),
            "budget_ms": budget,
            "passed": passed,
            "runs_ms": [round(t, 2) for t in times],
        })

    daemon_times = _run_warm_daemon_case(bin_path, args.runs, base_env)
    daemon_best = min(daemon_times)
    daemon_med = statistics.median(daemon_times)
    daemon_passed = daemon_best <= args.budget_daemon_ms
    daemon_label = "warm daemon: data example --dataset denmark"
    if not daemon_passed:
        breached.append(daemon_label)
    results.append({
        "name": daemon_label,
        "best_ms": round(daemon_best, 2),
        "median_ms": round(daemon_med, 2),
        "budget_ms": args.budget_daemon_ms,
        "passed": daemon_passed,
        "runs_ms": [round(t, 2) for t in daemon_times],
    })

    lines = [
        "| case | best (ms) | median (ms) | budget (ms) | status | runs (ms) |",
        "|------|-----------|-------------|-------------|--------|-----------|",
    ]
    for r in results:
        status = "ok" if r["passed"] else "**OVER**"
        runs_str = ", ".join(f"{t:.1f}" for t in r["runs_ms"])
        lines.append(
            f"| {r['name']} | {r['best_ms']:.1f} | {r['median_ms']:.1f} | "
            f"{r['budget_ms']:.0f} | {status} | {runs_str} |"
        )
    table = "\n".join(lines)
    print(table)

    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as fh:
            fh.write("## Friedman-cli v2.1.0 Latency Benchmarks\n\n" + table + "\n\n")

    if args.json_out:
        out_path = Path(args.json_out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        report = {
            "schema_version": 2,
            "platform": f"{platform.system().lower()}-{platform.machine().lower()}",
            "binary": os.path.abspath(bin_path),
            "runs": args.runs,
            "passed": len(breached) == 0,
            "breached": breached,
            "cases": results,
        }
        out_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    if breached:
        msg = f"latency budget breached: {', '.join(breached)}"
        if args.enforce:
            print(f"FAIL: {msg}", file=sys.stderr)
            return 1
        print(f"WARN: {msg} (report-only mode)", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
