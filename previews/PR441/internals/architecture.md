---
page_id: architecture
tier: optional
pillars: [control, core]
live_cmd: "frdc daemon status"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/internals/architecture.md"
---

# Runtime Architecture

`Friedman-cli` separates sub-10 ms metadata/protocol handling and OS-level memory governance from resident multi-threaded numerical compute via a zero-GC C99 frontend and supervisor (`bin/frdc` / `bin/frdc __overwatch`) orchestrating an elastic pool of concurrent Julia workers (`bin/frdc-engine __worker`). For the complete `FRDC_*` environment variable inventory, see [Error Codes & Environment Variables](https://api.friedman.jp/Friedman-cli/stable/reference/errors-and-env.md).

```text
  Agent / Shell / MCP Client
             │
             ▼
  ┌──────────────────────────────────────────────────────────────────┐
  │ bin/frdc (Pure C99, yyjson + miniz_tinfl)                        │
  │  • Fast path: <1ms --version/daemon.*/MCP; <10ms schema/skill    │
  │  • MCP Proxy v2: 128 slots, resources, progress, cancel, 64 KiB  │
  │  • Reads share/frdc/cli_cache.bin (FRDCACHE v3) + frdc_search.sqlite│
  └──────────────────────────────┬───────────────────────────────────┘
                                 │ FRDIPC v3 (24B BE; v2 16B compat)
                                 │ POSIX UDS / Win32 IOCP Named Pipe
                                 ▼
  ┌──────────────────────────────────────────────────────────────────┐
  │ bin/frdc __overwatch (Zero-GC C99 Supervisor & Broker)           │
  │  • Profiles: tiny|small|medium|large; 5-tier T0–T4 real-RSS gov  │
  │  • 4-lane DRR queues (L0–L3), AIMD limiter, JumpHash/LRU router  │
  │  • Async Job Manager + NDJSON WAL (journal.wal, zero-poll wait)  │
  │  • OS backends: Linux epoll / macOS kqueue / Windows IOCP        │
  └──────────────────────────────┬───────────────────────────────────┘
                                 │ Private 0600 / Owner-SID Pipes
                                 ▼
  ┌──────────────────────────────────────────────────────────────────┐
  │ Elastic Pool: bin/frdc-engine __worker (Julia 1.13+)             │
  │  • OPENBLAS_NUM_THREADS=1, JULIA_OBJCACHE=0, interactive+default │
  │  • Base.ScopedValues ExecutionContext + SOLO_PARALLEL hint       │
  │  • SHA-256 Handle Cache + ComputeDedup + CompiledEconomy IR LRU  │
  │  • Striped RWLock + OS sidecar flock/LockFileEx + atomic rename  │
  └──────────────────────────────────────────────────────────────────┘
```

## `FRDCACHE v3` Binary Catalog Format

`tools/gen_fastpath_pack.jl` serializes the live `Friedman` registry (**461** operations with per-op `cost_class`, `base_mem_mb`, and `pure_compute` metadata, 12 pillars, Draft 2020-12 JSON Schemas, pre-built `7` MCP control + `11` pillar router tool specs, `mcp_instructions` (`<= 350 tok` bootstrap card), `mcp_resources` (4 Documenter-lowered `frdc://docs/*` Markdown docs), and `skill_bundle` (all 5 `skills/friedman-cli/` files)) into canonical JSON, compresses it with RFC-1950 zlib (`Zlib_jll` level 6), and writes `share/frdc/cli_cache.bin` with a **48-byte little-endian header**:

| Offset | Size | Type | Field | Description |
|:---|:---|:---|:---|:---|
| `0` | `8` | `char[8]` | `magic` | Exact ASCII `"FRDCACHE"` (no NUL terminator) |
| `8` | `4` | `uint32_t` | `version` | Format version (`3`) |
| `12` | `4` | `uint32_t` | `flags` | Bit `0` (`0x01`): RFC-1950 zlib compressed; `0`: raw UTF-8 JSON |
| `16` | `4` | `uint32_t` | `crc32` | IEEE 802.3 CRC-32 (`0xEDB88320`) over `comp_len` payload bytes |
| `20` | `4` | `uint32_t` | `raw_len` | Uncompressed UTF-8 JSON byte length (`<= 64 MiB`) |
| `24` | `4` | `uint32_t` | `comp_len` | Stored payload byte length following byte `47` |
| `28` | `8` | `uint64_t` | `source_stamp` | `0` for reproducible release packs; mtime stamp for dev builds |
| `36` | `4` | `uint32_t` | `op_count` | Registered operation count (`461`) |
| `40` | `4` | `uint32_t` | `pillar_count` | Registered pillar count (`12`) |
| `44` | `4` | `uint32_t` | `reserved` | Must be `0` |

`packaging/thin_wrapper/frdc_thin.c` loads `FRDCACHE v3` **lazily**: `--version`, `daemon.*`, `job.*`, and daemon-routed compute skip `frdc_pack_load()` entirely (`< 1 ms`), while `schema`, `--help`, `skill`, and `serve --mcp` validate exact file size (`48 + comp_len`), `magic`, `version == 3`, `reserved == 0`, and CRC-32 before decompressing with `miniz_tinfl` and parsing with `yyjson` (`~6 ms`, `< 10 ms` cold CLI). Corrupt packs fail cleanly with exit `6` (`env/*`) and zero UB (verified under ASan + UBSan). All discovery search (`frdc schema --search`, virtual-ID alias self-healing, and MCP `frdc_discover`/`frdc_schema`) runs through one **SQLite+FTS5 C ABI engine** (`packaging/thin_wrapper/search_sqlite.c` + amalgamated `sqlite3.c`): statically linked into `bin/frdc` and compiled into `lib/libfrdc_sqlite.{so,dylib,dll}` for Julia's zero-SQL bridge (`src/engine/sqlite_bridge.jl`), querying the deterministic catalog `share/frdc/frdc_search.sqlite` (generated by `tools/gen_search_db.jl` from `schema/search_catalog.toml` and `tools/catalog_harvest.jl`; configurable via `FRDC_SEARCH_DB`, `FRDC_SQLITE_LIB`, and opt-in `FRDC_SEARCH_LOG`). The embedded `mcp_instructions`, `mcp_resources`, and `skill_bundle` sections allow `mcp_proxy.c` (`initialize`, `resources/list`, `resources/templates/list`, `resources/read` for both `frdc://docs/*` and pillar-masked `frdc://schema/{op_id}`) to answer in `< 2 ms` in-process and `frdc_thin.c` (`frdc skill print|install`) to serve offline docs and Agent Skills in `< 10 ms` cold CLI with zero Julia startup and zero repo checkout; pure-Julia `src/engine/embedded_docs.jl` mirrors the same contract (reading repo files when present, or falling back to `FRDCACHE v3` in standalone sysimages). Plot capability introspection (`src/plotting/plot_adapter.jl`) uses SSOT AST synthesis across all **`309`** `MEM.plot_result` dispatches (`101` view-accepting, including delegating methods `BVARPosterior`, `BayesianDSGE`, `ConstrainedOPPResult`).

## Zero-GC C99 Overwatch Supervisor (`__overwatch`)

By default, `bin/frdc` auto-starts `<self_frdc> __overwatch --socket <sock> --engine <engine>` (`packaging/thin_wrapper/overwatch_core.c`, `overwatch_jobs.c`, `frdc_hw_detect.h`), detaching both Overwatch and spawned workers from transient caller CWDs (`chdir("/")` on POSIX; `%LOCALAPPDATA%`/`%WINDIR%` on Windows) so deleting the boot directory never disrupts later requests. `frdc daemon status` emits structured multi-table views (`summary`, `workers`, `queues`, `scheduler`, plus `cache`/`compute_dedup` when present) in both C99 and Julia. Passing `--no-overwatch` (C99-only flag) or setting `FRDC_OVERWATCH=0` bypasses Overwatch and talks directly to a single-process `frdc-engine daemon`.

### Hardware-Adaptive Pool Sizing (`frdc_hw_detect.h`)

`frdc_hw_detect` probes physical/P-cores, OS affinity masks, container cgroup/Job-Object CPU and RAM caps, and NUMA topology to compute `frdc_pool_plan_t` (precedence: CLI flags > `FRDC_*` env vars > auto-detection). Worker pool count is configured at runtime via the **`FRDC_WORKERS`** environment variable, clamped to `[1, 16]` by the compile-time C macro `#define FRDC_OW_MAX_WORKERS 16` (`packaging/thin_wrapper/frdc_hw_detect.h:40` — not an env var):

| Profile | Auto Trigger | Worker Pool & Thread Budget |
|:---|:---|:---|
| `tiny` | `eff_ram_mb <= 4096` or `c_cores <= 2` | `w_min = 1, w_max = 1`, `t_def <= c_cores`, `t_int = 1`, `OPENBLAS_NUM_THREADS=1`, `JULIA_OBJCACHE=0` |
| `small` | `eff_ram_mb <= 10240` | `w_min = 1`, RAM/CPU-bounded `w_max` (`<= 2` when forced), `t_def <= 4`, `t_int = 1` |
| `medium` | `eff_ram_mb <= 49152` | Asymmetric elastic pool on 4–7C / 11–25 GiB (`w_min = 1, w_max = 2`; worker 0 `4+1` threads, worker 1 `2+1`); else `w_min = min(2, w_max)` |
| `large` | `eff_ram_mb > 49152` | Multi-worker pool sized via `FRDC_WORKERS` (clamped by compile-time C `#define FRDC_OW_MAX_WORKERS 16`), `w_min >= 2`, `t_def <= 4` (`<= 8` on `>= 64C / >= 192 GiB`), optional `FRDC_NUMA_PIN` |

Every pooled worker pins `OPENBLAS_NUM_THREADS=1` (preventing BLAS oversubscription) and `JULIA_OBJCACHE=0` (avoiding shared object-cache lock corruption if hard-killed under `T4` OOM protection). Elastic scale-up triggers on queue wait `> 20 ms` or L1 queueing behind L3; extra idle workers scale down after `120 s` (`OW_SCALEDOWN_IDLE_MS`), while whole-broker idle auto-shutdown defaults to `1800 s` (`FRDC_IDLE_SECONDS`).

### 4-Lane DRR Queueing, AIMD Limiter & 5-Tier RSS Governance

- **4-Lane Classification**: O(1) lookup against `FRDCACHE v3` (`cost_class`, `base_mem_mb`) plus parametric escalations (`n_draws > 15000`, `smc`/`smc2`/`hmc`/`nuts`/`ssj`/`vfi`, `bootstrap >= 1000`, `DAG > 12` nodes):
  - **L0 (`< 0.5 ms` in-broker)**: `MSG_HELLO`, `MSG_PING`, `MSG_SHUTDOWN`, `MSG_CANCEL_REQ`, `MSG_JOB_QUERY`.
  - **L1 (fast)**, **L2 (standard)**, **L3 (heavy)**: Per-`agent_id` Deficit Round-Robin (DRR) queues with quanta `4 / 10 / 30`, anti-starvation aging (`5 s` L2 / `15 s` L3), lane caps `128 / 256 / 128` (`512` total, `64 MiB` pending buffer -> `env/queue-full`), and a `40%` per-agent shared cap under contention (`env/agent-quota-exceeded`).
- **AIMD Limiter & Affinity Routing**: Maintains `S_eff = max(1, floor(S_aimd * phi_mem))`, backing off `0.70x` (`10 s` cooldown) on heartbeat RTT `> 25 ms` or `T4` kills and recovering `+1` per `5 s` clean window. Routes via a 512-entry LRU artifact-affinity map (updated from `MSG_EXEC_DONE` `"artifacts"`), bounded-load JumpHash, and Power-of-Two-Choices (P2C), attaching `FLAG_SOLO_PARALLEL` when a worker runs a lone request.
- **5-Tier Hysteretic Real-RSS State Machine (`250 ms` tick, `3 s` dwell; immediate `T4` at `>= 100%`)**:
  - **`T0` (`< 70%`, `phi=1.0`)**: Full admission across all lanes.
  - **`T1` (`>= 70%`, `phi=0.75`)**: Sends `MSG_WORKER_CONTROL(trim_cache, incremental)` (`10 s` cooldown).
  - **`T2` (`>= 80%`, `phi=0.50`)**: Full cache trim + GC (`15 s` cooldown); sheds L2/L3 admissions (`env/memory-pressure`).
  - **`T3` (`>= 88%`)**: Drains heaviest worker (`30 s` grace), pre-spawns clean replacement, sheds heavy admissions.
  - **`T4` (`>= 95%`)**: Kills heaviest worker process group (`kill(-pgid, SIGKILL)` / `TerminateProcess`), returns `env/oom-killed` to the offending L3 call, auto-requeues innocent L1/L2 siblings once, and respawns with `200 / 1000 / 5000 ms` backoff.
- **Async Job Manager & NDJSON WAL (`overwatch_jobs.c`)**: Tracks up to `1024` jobs in RAM, appends async-only transitions to `journal.wal` and atomic `results/<job_id>.json` (`<= 256 MiB` / `1 h` LRU prune; `256 KiB` inline cap), serves zero-polling `job wait --all|--any`, enforces per-`agent_id` wall/RAM budgets (`env/budget-exceeded`), and replays `journal.wal` in `< 5 ms` on restart (marking orphaned `queued`/`running` jobs `env/broker-restarted`).

### Cross-Platform OS Backends (`frdc_overwatch.h`)

| Platform | File | Event Loop, Memory Probe & Isolation |
|:---|:---|:---|
| **Linux** | `sys_linux.c` | `epoll_create1(EPOLL_CLOEXEC)`, signal self-pipe, staged `0600` UDS + `rename` + inode-guarded `unlink`, cgroup v2 (`cpu.max`, `memory.max`, `memory.current`) + legacy fallback, `/proc/<pid>/smaps_rollup` RSS, `/proc/pressure/memory` PSI, `fork` + `PR_SET_PDEATHSIG` + `setpgid` + NUMA `sched_setaffinity`, `pidfd_open` |
| **macOS** | `sys_macos.c` | `kqueue` + `EVFILT_SIGNAL` + `EVFILT_PROC(NOTE_EXIT)`, staged `0600` UDS + `rename` + inode-guarded `unlink`, `sysctlbyname` (`hw.perflevel0.physicalcpu`, `hw.memsize`, `kern.memorystatus_vm_pressure_level`) + Mach VM, `proc_pid_rusage(RUSAGE_INFO_V4)` `ri_phys_footprint`, pure `posix_spawn` (`POSIX_SPAWN_SETPGROUP`, zero `fork()`) |
| **Windows** | `sys_win32.c` | Full IOCP + 16 overlapped owner-SID `CreateNamedPipeW(PIPE_UNLIMITED_INSTANCES)` acceptors, `SetConsoleCtrlHandler` -> IOCP, `GetLogicalProcessorInformationEx` + `GlobalMemoryStatusEx` + `QueryInformationJobObject`, `K32GetProcessMemoryInfo`, `LowMemoryResourceNotification`, `CreateJobObjectW(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)`, `CreateProcessW` + `RegisterWaitForSingleObject` |

## `FRDIPC v3` & `v2` Framing Protocol

Communication across `bin/frdc`, `bin/frdc __overwatch`, and `bin/frdc-engine` uses big-endian binary frames up to `64 MiB` UTF-8 JSON payloads (`64 KiB` chunked reads). Both **24-byte `FRDIPC v3`** (Overwatch & pooled workers) and **16-byte `FRDIPC v2`** (single-daemon compat) share magic `0x46524432` (`"FRD2"`):

| Offset | Size | Type | `FRDIPC v3` (24 B) | `FRDIPC v2` (16 B) |
|:---|:---|:---|:---|:---|
| `0` | `4` | `uint32_t` | `magic` = `0x46524432` (`"FRD2"`) | Identical |
| `4` | `1` | `uint8_t` | `version` = `3` | `version` = `2` |
| `5` | `1` | `uint8_t` | `msg_type` (`0x01`..`0x12`) | `msg_type` (`0x01`..`0x08`) |
| `6` | `2` | `uint16_t` | `flags` (`0x0001`..`0x0400`) | `flags` (`0x0000`) |
| `8` | `8` | `uint64_t` | `stream_id` (64-bit stream ID) | `req_id` (`uint32_t`, bytes `8..11`) |
| `16` | `4` | `uint32_t` | `deadline_ms` (sync-to-async budget) | *(absent)* |
| `20` | `4` | `uint32_t` | `payload_len` (`<= 67,108,864`) | `payload_len` (`uint32_t`, bytes `12..15`) |

| Opcode | Name | Handler | Purpose |
|:---|:---|:---|:---|
| `0x01` / `0x02` | `MSG_PING` / `MSG_PONG` | L0 / interactive | Health, worker RSS, scheduler & cache telemetry |
| `0x03` / `0x04` | `MSG_EXEC_REQ` / `MSG_EXEC_DONE` | default | CLI invocation (`argv`, `cwd`, `data_root`, `agent_id`, budgets) -> Envelope v2 + `"artifacts"` |
| `0x05` | `MSG_CANCEL_REQ` | L0 / interactive | Cooperative cancellation for 64-bit `stream_id` |
| `0x06` / `0x07` | `MSG_MCP_CALL` / `MSG_MCP_RESULT` | default | Multiplexed MCP JSON-RPC `tools/call` -> tool response |
| `0x08` | `MSG_SHUTDOWN` | L0 / interactive | Graceful drain (`2 s` grace) and socket unlink |
| `0x09` / `0x0A` | `MSG_HELLO` / `MSG_HELLO_ACK` | L0 | Handshake advertising v3, `overwatch`, and `pack_crc32` |
| `0x0B` | `MSG_JOB_ACCEPTED` | L0 | Detached or `--wait-ms`-promoted async job receipt |
| `0x0C` / `0x0D` | `MSG_JOB_QUERY` / `MSG_JOB_STATE` | L0 | Async job `submit`/`status`/`wait`/`result`/`cancel`/`list` |
| `0x0E` | `MSG_PROGRESS` | default -> L0 | Incremental progress relayed to MCP `notifications/progress` |
| `0x0F` | `MSG_REJECTED` | L0 | Structured admission/budget rejection (prevents cold-fallback OOM spirals) |
| `0x10`..`0x12` | `MSG_WORKER_{HELLO,HEARTBEAT,CONTROL}` | interactive | Worker registration, `2 s` RTT/RSS probe, `trim_cache`/`drain`/`warm_cache` |

**Frame Flags**: `FLAG_ASYNC_ALLOWED` (`0x0001`), `FLAG_DETACHED` (`0x0002`), `FLAG_STREAM_PROGRESS` (`0x0004`), `FLAG_LANE_MASK` (`0x0030`), `FLAG_PRIO_MASK` (`0x00C0`), `FLAG_NO_COALESCE` (`0x0100`), `FLAG_INTERNAL_WORKER` (`0x0200`), `FLAG_SOLO_PARALLEL` (`0x0400`).

## Zero-Global-State Concurrency, Caches & Atomic JLD2 I/O

- **`ExecutionContext` (`src/engine/context.jl`)**: Bound dynamically via `Base.ScopedValues.@with ACTIVE_CTX => ctx`. Isolates task-local `Random.Xoshiro(seed)` (zero `Random.seed!`), thread-safe `_ContextLogger` into `ctx.stderr_io` (zero `redirect_stdout`), `cwd`, `data_root`, `CancellationToken`, `ObjectArena`, `max_output_bytes`, `unsafe_allow_heavy`, `agent_id`, and 12-bit `pillar_mask`.
- **Thread-Budget Scheduler & Lazy `Distributed` Burst (`scheduler.jl`, `distributed_burst.jl`)**: `BLAS.set_num_threads(1)` runs once via `Base.OncePerProcess`. Pooled workers boot with `JULIA_NUM_THREADS=<t_def>,<t_int>` separating interactive control frames from default compute. `with_compute_slot` coordinates `MacroEconometricModels._IN_PARALLEL_REGION` using `FLAG_SOLO_PARALLEL` so lone requests unlock inner multithreading while overlapping requests prevent oversubscription. `Distributed` is banned from `Project.toml` `[deps]` and stays unloaded under `--parallel auto|threads`; `--parallel distributed` checks RAM (`>= 32 GiB` or `FRDC_WORKER_MEM_BUDGET_MB >= 750 * dist_workers`) and dynamically loads `Distributed` + `MacroEconometricModelsDistributedExt`.
- **Three Bounded Caches + Pre-Flight Guardrails**:
  - `GLOBAL_CACHE` (`src/engine/cache.jl`): `Base.Lockable` SHA-256 handle LRU (`FRDC_CACHE_MAX_MB`) with singleflight `_InFlightLoad(Base.Event())` outside the lock.
  - `GLOBAL_COMPUTE_DEDUP` (`compute_dedup.jl`): `128 MiB` / `60 s` TTL semantic singleflight memo ring for `pure_compute` ops.
  - `GLOBAL_COMPILED_CACHE` (`compiled_cache.jl`): 64-entry `CompiledEconomy` LRU keyed by parameter-invariant IR topology SHA-256 + `MEMS_VERSION`.
  - Pre-flight guardrails (`guardrails.jl`): `< 0.5 ms` memory estimator emitting `usage/resource-limit-exceeded` + RFC 6902 clamps unless `--unsafe-allow-heavy` is set.
- **Zero-Race Atomic JLD2 v2 I/O (`file_locks.jl`, `jld2_store.jl`, `bundle_batch.jl`)**: 256-stripe writer-preferring `_StripeRWLock` + cross-process OS sidecar locks (`flock` / `LockFileEx` stored strictly in user runtime/temp directories), `@static if Sys.iswindows()`-guarded Win32 `ccall`s, atomic staged `rename(2)` / `MoveFileExW`, and single-lock `save_bundle_batch!`.

## Cross-Platform Builds, Packaging & `GPL-3.0-only` Compliance

- **Zero-Dep Native Pkgimage Workload (`src/precompile.jl`)**: Uses Julia `1.13+` `ccall(:jl_tag_newly_inferred_enable, Cvoid, ())` (`FRDC_PRECOMPILE_WORKLOAD=1` default, zero extra `[deps]`) to pre-bake CLI parsing, schema validation, Envelope v2/JSON3/`Tables.jl` rendering, JLD2 v2 handle I/O, decoupled Cholesky `irf` & linear 1-eq `gensys` solve, zero-`eval` DSL, DAG `ObjectArena`, `IPCFrame` v2/v3, and MCP stdio framing into the shared mmap'd `Friedman` pkgimage (`_pc_reset_state!` clears all caches/counters at exit).
- **Dev Wrapper & Strict C99 Verification**: `julia --project tools/build_thin_wrapper.jl --output-dir build/dev-wrapper [--strict --sanitize]` compiles `bin/frdc` (`-O1` under `--sanitize`, `-O2` default) + `share/frdc/cli_cache.bin` + a `bin/frdc-engine` Julia shim (also usable for local source/macOS builds; pre-built release archives are not distributed for macOS).
- **Standalone Release Bundles (`build_release.jl`, repo root)**: Compiles `PackageCompiler.create_app()` (`-O1 --strip-metadata`, `compress_sysimage = true`, `include_lazy_artifacts = false`, `include_transitive_dependencies = false`, bundling `cli_cache.bin`, `frdc_search.sqlite`, `libfrdc_sqlite.*`, and all `22` MEMs TOMLs) across **4 release targets**:
  - **Linux `x86_64`** (`frdc-v<ver>-linux-x86_64.tar.gz`, GitHub Releases)
  - **Linux `ARM64`** (`frdc-v<ver>-linux-arm64.tar.gz`, GitHub Releases)
  - **Windows `x64`** (Microsoft Store MSIX **only** via `windows-latest`; zero public GitHub Release Windows binaries)
  - **Windows `ARM64`** (Microsoft Store MSIX **only** via `windows-11-arm`: native `0xAA64` `bin\frdc.exe` compiled with `llvm-mingw` + Prism-emulated `x64` `bin\frdc-engine.exe` & `lib\libfrdc_sqlite.dll`; zero public GitHub Release Windows binaries)
- **Embedded C Driver (`packaging/c_driver/frdc_driver.c`)**: Before `jl_init()`, configures container/P-core-aware `JULIA_NUM_THREADS` + `OPENBLAS_NUM_THREADS=1`, exports relocated `MEMS_DATA_DIR` / `MEMS_ASSETS_DIR` (zero-depot offline datasets, citations, and headless plotting), and enables local-FS-verified `JULIA_OBJCACHE=1` for non-pooled direct runs (failing open to `0` on network mounts, MSIX read-only installs, and pooled Overwatch workers).
- **`GPL-3.0-only` & Zero-MKL Audit**: `LocalPreferences.toml` pins `[FFTW] provider = "fftw"`. `build_release.jl` enforces the GPL-incompatible JLL denylist (banning Intel MKL, `Ipopt`, `PATHSolver`, `MUMPS`, `HSL`, `ASL`, etc.), stages `LICENSE`, `SOURCE_OFFER.txt`, `THIRD_PARTY_LICENSES.md`, `DATA_LICENSES.md`, and `sbom-licenses.json`, and runs an `EMPTY_DEPOT` relocated smoke suite.
