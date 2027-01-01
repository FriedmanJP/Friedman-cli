# Overwatch Pool, Async WAL & Environment Variables (`frdc` v2.1.2)

Operational reference for the C99 Overwatch supervisor (`frdc __overwatch`), `FRDIPC v3` worker pool, `--parallel distributed` guardrails, async `job.*` WAL, SQLite+FTS5 discovery (`frdc_search.sqlite` + `libfrdc_sqlite`), and all **32 user-configurable `FRDC_*` env vars**.

## 1. Overwatch Supervisor: Profiles, 5-Tier RSS, DRR & AIMD

- **Transport, CWD Isolation & Structured Status**: Multiplexes CLI compute, async jobs, and MCP calls over 24-byte big-endian `FRDIPC v3` frames (64-bit `stream_id`, `<= 64 MiB` payload, backward-compatible with `v2`) using native `epoll` (Linux), `kqueue` (macOS), and `IOCP` (Windows). Overwatch and spawned workers detach from transient caller CWDs on startup (`/` on POSIX; `%LOCALAPPDATA%`/`%WINDIR%` on Windows), and `frdc daemon status` emits structured multi-table views (`summary`, `workers`, `queues`, `scheduler`, plus `cache`/`compute_dedup` when present — zero stringified `Dict(...)`).
- **Hardware-adaptive profiles** (auto-detected from host/cgroup RAM and CPU cores; override via `FRDC_PROFILE`):
  - `tiny` (`<= 4 GiB` or `<= 2` cores -> 1 worker), `small` (`<= 10 GiB`), `medium` (`<= 48 GiB`, asymmetric `4+2` threads for 4–7 cores & 11–25 GiB), `large` (`> 48 GiB`, up to `16` workers with automatic NUMA pinning when `numa_nodes >= 2 && w_max >= 2`).
  - Pool budget: `80% - 128 MiB` in containers, `min(50%, RAM - 2 GiB)` for `<= 32 GiB` hosts, `70%` for `> 32 GiB` hosts. Pooled workers enforce `OPENBLAS_NUM_THREADS=1` and `JULIA_OBJCACHE=0`.
- **3-Lane DRR queue + AIMD concurrency**:
  - `L1` (`fast`, cap `128`, quantum `4`), `L2` (`standard`, cap `256`, quantum `10`, aging `5 s`), `L3` (`heavy`, cap `128`, quantum `30`, aging `15 s`); total queue cap `512`, **40% per-agent quota** (`env/agent-quota-exceeded`). AIMD adapts in-flight concurrency dynamically with 512-entry LRU artifact affinity.
- **5-Tier hysteretic real-RSS governance** (`3 s` dwell hysteresis; immediate `T4` at `>= 100%`):

| Tier | Pool RSS | Multiplier | Action / Fault Behavior |
|:---|:---|:---|:---|
| `T0` | `< 70%` | `1.00` | Normal admission across `L1`–`L3` |
| `T1` | `>= 70%` | `0.75` | Incremental worker cache trim (`-> 64 MiB`) |
| `T2` | `>= 80%` | `0.50` | Full GC + cache trim (`-> 0`); sheds new `L2`/`L3` with `env/memory-pressure` (exit `6`) |
| `T3` | `>= 88%` | `0.50` | Drain and recycle heaviest worker (`30 s` grace) |
| `T4` | `>= 95%` | `0.00` | Emergency OOM victim kill (`env/oom-killed`, exit `6`); auto-requeues innocent `L1`/`L2` |

## 2. Pre-Flight Guardrails & `--parallel distributed` 32 GiB Gate

- **Pre-flight memory guardrail** (`< 0.5 ms`): Unless `--unsafe-allow-heavy` is set, rejects ops whose estimated RAM exceeds `max(128, floor(0.5 * (worker_budget - 650 - cache_mb)))` or hard bounds (`horizons <= 10k`, `n_draws/burnin <= 1M`, `n_boot <= 100k`, `n_b <= 2k`, `n_a/n_grid/n_k <= 10k`, `n_particles * n_smc <= 5M`, `DAG nodes <= 500`) with `usage/resource-limit-exceeded` (exit `2`) + RFC 6902 `suggested_patch`.
- **`--parallel auto|threads|distributed` & `--dist-workers N`** (`structural.estimate`, `structural.asset-pricing`, `structural.sovereign-moments`):
  - `auto` / `threads` **never** load `Distributed` stdlib (zero dependency overhead).
  - `distributed` requires `1 <= dist_workers <= max(1, Sys.CPU_THREADS - 1)`, AND either explicit `FRDC_WORKER_MEM_BUDGET_MB >= dist_workers * 750` **or** host RAM `>= 32768 MiB` (`32 GiB`) with per-worker budget `>= dist_workers * 750` (unless `--unsafe-allow-heavy`), plus `MacroEconometricModelsDistributedExt` (`env/distributed-unsupported`, exit `6` if absent).

## 3. Async `job.*` WAL Rules

- **Operations**: `job.submit`, `job.status`, `job.wait` (`--all` / `--any` / `--emit-result`), `job.result`, `job.cancel`, `job.list`.
- **Sync-to-async promotion**: `--async` detaches immediately; `--async-fallback --wait-ms 5000` returns inline if fast, or promotes to a `job_id` when the wait threshold expires.
- **Overwatch requirement**: Async `job.*` requires Overwatch (`FRDC_OVERWATCH=1`, default). Standalone Julia daemons (`--no-overwatch`) reject `job.*` with `env/overwatch-required` (exit `6`).
- **WAL & retention**: Async-only NDJSON `journal.wal` under `FRDC_STATE_DIR` (`1024`-job table, `256 KiB` single-job inline cap, `8 MiB` total inline cap, `256 MiB` / `1 h` spilled result retention). In-flight jobs interrupted by a broker crash replay to terminal `env/broker-restarted` (exit `6`).
- **Per-agent budgets**: Enforce cumulative limits via `--budget-wall-ms` and `--budget-ram-mb` (`env/budget-exceeded`, exit `6`).

## 4. Complete User `FRDC_*` Environment Variables (32 Runtime & Build Vars)

| Variable | Default / Range | Purpose |
|:---|:---|:---|
| `FRDC_DATA_ROOT` | Unset (unconfined) | Confine all file reads, `--params @file` (resolved relative to caller CWD), writes, spills, plots, and DAG `@file` paths (`realpath`) |
| `FRDC_AGENT_ID` | `"default"` | Caller agent ID for 40% queue quota, budgets, and `.frdc-spill/<agent_id>/` |
| `FRDC_MAX_OUTPUT_BYTES` | CLI unlimited / MCP `65536` | Max inline JSON bytes before auto-spill (`0` disables spill) |
| `FRDC_WORKER_MEM_BUDGET_MB` | Auto from pool | Per-worker RAM budget in MiB for guardrails and `--parallel distributed` |
| `FRDC_MCP_CANCEL_ON_EOF` | `0` (keep running) | Truthy cancels in-flight MCP calls when stdio EOF arrives |
| `FRDC_OVERWATCH` | `1` (enabled) | Set `0`/`false`/`off`/`no` to disable Overwatch (same as C99 `--no-overwatch`) |
| `FRDC_OVERWATCH_DEBUG` | Unset | Non-empty keeps Overwatch daemon stderr attached for debugging (Linux/macOS) |
| `FRDC_PROFILE` | Auto | Force Overwatch sizing profile: `tiny`, `small`, `medium`, or `large` |
| `FRDC_WORKERS` | Auto (`1..16`) | Override fixed worker pool count (`w_min = w_max`, clamped to `1..16`) |
| `FRDC_THREADS` | Auto (`1..64`) | Override default Julia compute threads per worker |
| `FRDC_GC_THREADS` | Auto (`mark[,sweep]`) | Override Julia GC mark/sweep threads per worker |
| `FRDC_MEMORY_LIMIT_MB` | Auto (`>= 1024`) | Override total Overwatch pool memory limit in MiB |
| `FRDC_CACHE_MAX_MB` | Auto (`0..65536`) | Per-worker handle/dedup cache cap in MiB |
| `FRDC_BLAS_THREADS` | `1` (`1..64`) | OpenBLAS thread count per worker (keep `1` to avoid oversubscription) |
| `FRDC_NUMA_PIN` | Auto (`0`/`1`) | Pin workers to NUMA nodes (auto-enabled on multi-node hosts with `>= 2` workers) |
| `FRDC_IDLE_SECONDS` | `1800` (`>= 0`) | Overwatch idle shutdown TTL in seconds (`0` disables idle exit) |
| `FRDC_STATE_DIR` | Platform temp/runtime dir | Directory for async job `journal.wal` and spilled job results |
| `FRDC_SOCKET` | Platform default socket/pipe | Custom Unix socket path or Windows named pipe (`\\.\pipe\frdc-v2-<user>`) |
| `FRDC_DAEMON` | `1` (enabled) | Set `0`/`false`/`off`/`no` to bypass resident daemon (same as `--no-daemon`) |
| `FRDC_NO_AUTOSTART` | `0` | Truthy disables automatic daemon/Overwatch startup on client connect |
| `FRDC_DAEMON_START_TIMEOUT_MS` | `15000` (`100..120000`) | Max wait for daemon/Overwatch readiness in milliseconds |
| `FRDC_ENGINE` | Sibling `frdc-engine` | Explicit path override to the `frdc-engine` executable |
| `FRDC_CACHE_PACK` | Sibling `cli_cache.bin` | Explicit path override to the `FRDCACHE v3` catalog file |
| `FRDC_SEARCH_DB` | `share/frdc/frdc_search.sqlite` | Override path to SQLite+FTS5 search catalog (`frdc_search.sqlite`) |
| `FRDC_SQLITE_LIB` | `lib/libfrdc_sqlite.*` | Override path to shared `libfrdc_sqlite` loaded by Julia bridge |
| `FRDC_SEARCH_LOG` | Unset (off) | Opt-in local NDJSON file path logging search/suggest queries |
| `FRDC_FORMAT` | `json` | Default output format (`json\|ndjson\|csv\|text\|latex\|html`); explicit CLI flag wins |
| `FRDC_OKF_DIR` | Unset | Optional OKF (0.3) bundle directory ingested into `okf_concepts`/`okf_fts` by `tools/gen_search_db.jl` |
| `FRDC_JULIA` | `julia` | Julia executable path used by source shim `./bin/frdc` and thin-wrapper builder |
| `FRDC_OBJCACHE` | `1` (standalone only) | Set `0` to disable standalone `frdc-engine` on-disk object cache (pooled workers always disable it) |
| `FRDC_CACHE_DIR` | Default cache dir | Override standalone `frdc-engine` on-disk object cache directory |
| `FRDC_PRECOMPILE_WORKLOAD` | `1` (pkgimage build) | Set `0`/`false` to skip `Friedman` native pkgimage precompile workload during `Pkg.precompile()` |
