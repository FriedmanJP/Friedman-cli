# [Runtime Architecture](@id internals-architecture)

`Friedman-cli` separates sub-10 ms metadata/protocol handling and OS-level memory governance from resident multi-threaded numerical compute through a zero-GC C99 frontend and supervisor (`bin/frdc` / `bin/frdc __overwatch`) orchestrating an elastic pool of concurrent Julia workers (`bin/frdc-engine __worker`).

```text
  Agent / Shell / MCP Client
             │
             ▼
  ┌──────────────────────────────────────────────────────────────────┐
  │ bin/frdc (Pure C99, yyjson + miniz_tinfl)                        │
  │  • Fast path (~5.4 ms): --version, --help, schema, BM25          │
  │  • Multiplexed MCP Proxy v2: 128 slots, progress, cancel, 64 KiB │
  │  • Reads share/frdc/cli_cache.bin (FRDCACHE v3, ~100 KiB)        │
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
  │  • OPENBLAS_NUM_THREADS=1, JULIA_OBJCACHE=0, :interactive+:def   │
  │  • Base.ScopedValues ExecutionContext + SOLO_PARALLEL hint       │
  │  • SHA-256 Handle Cache + ComputeDedup + CompiledEconomy IR LRU  │
  │  • Striped RWLock + OS sidecar flock/LockFileEx + atomic rename  │
  └──────────────────────────────────────────────────────────────────┘
```

---

## [`FRDCACHE v3` Binary Catalog Format](@id frdcache-v3)

`tools/gen_fastpath_pack.jl` serializes the live `Friedman` operation registry (all **401** operations with per-op `cost_class`, `base_mem_mb`, and `pure_compute` metadata, 12 pillar entries, Draft 2020-12 JSON Schemas, and pre-built `7` MCP control + `11` pillar tool definitions) into a deterministic canonical JSON document, compresses it with RFC-1950 zlib (level 6 via Julia's bundled `Zlib_jll` -> **`~100 KiB`**), and writes `share/frdc/cli_cache.bin` with a fixed **48-byte little-endian header**:

| Byte Offset | Size | Type | Field | Description |
|---:|---:|---|---|---|
| `0` | `8` | `char[8]` | `magic` | Exact ASCII `"FRDCACHE"` (no NUL terminator) |
| `8` | `4` | `uint32_t` | `version` | Format version (`3`) |
| `12` | `4` | `uint32_t` | `flags` | Bit `0` (`0x01`): RFC-1950 zlib compressed payload; `0`: raw UTF-8 JSON |
| `16` | `4` | `uint32_t` | `crc32` | IEEE 802.3 CRC-32 (`0xEDB88320`) over the `comp_len` stored payload bytes |
| `20` | `4` | `uint32_t` | `raw_len` | Uncompressed UTF-8 JSON byte length (`<= 64 MiB`) |
| `24` | `4` | `uint32_t` | `comp_len` | Stored payload byte length immediately following byte `47` |
| `28` | `8` | `uint64_t` | `source_stamp` | `0` for reproducible release packs; mtime stamp for development builds |
| `36` | `4` | `uint32_t` | `op_count` | Number of operations in JSON `"ops"` (`401`) |
| `40` | `4` | `uint32_t` | `pillar_count` | Number of pillars in JSON `"pillars"` (`12`) |
| `44` | `4` | `uint32_t` | `reserved` | Must be `0` |

On startup, `packaging/thin_wrapper/frdc_thin.c` verifies exact file length (`48 + comp_len`), `magic`, `version == 3`, `reserved == 0`, and IEEE 802.3 CRC-32 before decompressing with embedded `miniz_tinfl` and parsing with `yyjson`. Corrupt or truncated packs fail cleanly with exit `6` (`env/*`) and zero undefined behavior (verified under ASan + UBSan). BM25 search in C99 uses a pure-C99 `ln()` approximation matching `src/registry/registry.jl` scoring weights.

---

## [Zero-GC C99 Overwatch Supervisor (`__overwatch`)](@id overwatch-supervisor)

By default, `bin/frdc` auto-starts `<self_frdc> __overwatch --socket <sock> --engine <engine>` (`packaging/thin_wrapper/overwatch_core.c`, `overwatch_jobs.c`, `frdc_hw_detect.h`). Passing `--no-overwatch` or setting `FRDC_OVERWATCH=0` bypasses the supervisor and talks directly to a single-process `frdc-engine daemon`.

### Hardware-Adaptive Pool Sizing (`frdc_hw_detect.h`)

`frdc_hw_detect` probes physical/performance cores, OS affinity masks, container cgroup/Job-Object CPU and RAM limits, and NUMA topology, then computes a deterministic `frdc_pool_plan_t` (precedence: CLI flags > `FRDC_*` environment variables > auto-detection):

| Profile | Auto Trigger | Worker Pool Sizing & Thread Budget |
|---|---|---|
| `tiny` | `eff_ram_mb <= 4096` or `c_cores <= 2` | `w_min = 1, w_max = 1`, `t_def <= c_cores`, `t_int = 1`, `OPENBLAS_NUM_THREADS=1`, `JULIA_OBJCACHE=0` |
| `small` | `eff_ram_mb <= 10240` | `w_min = 1`, bounded `w_max` by RAM/CPU (`<= 2` when forced), `t_def <= 4`, `t_int = 1` |
| `medium` | `eff_ram_mb <= 49152` | Asymmetric Elastic Pool on 4–7C / 12–24 GiB (`w_min = 1, w_max = 2`; worker 0 `4+1` threads, worker 1 `2+1` threads); otherwise `w_min = min(2, w_max)` |
| `large` | `eff_ram_mb > 49152` | Multi-worker pool up to `FRDC_OW_MAX_WORKERS` (`16`), `w_min >= 2`, `t_def <= 4` (`<= 8` on `>= 64C / >= 192 GiB` servers with MEMs `2.1.1` scratch-pool gating), optional NUMA pinning (`FRDC_NUMA_PIN`) |

Every pooled worker enforces `OPENBLAS_NUM_THREADS=1` (preventing OpenBLAS oversubscription across threads/workers) and `JULIA_OBJCACHE=0` (avoiding shared object-cache lock corruption if a worker is hard-killed under `T4` OOM protection). Elastic scale-up triggers when queue wait exceeds `20 ms` or L1 traffic queues behind L3; idle workers scale back down after `120 s`.

### 4-Lane Anti-HoL DRR Queueing, Adaptive Limiter & Affinity Routing

- **4-Lane Classification**: O(1) lookup against the `FRDCACHE v3` op table (`cost_class`, `base_mem_mb`) plus parametric escalations (`n_draws > 15000`, `smc`/`smc2`/`hmc`/`nuts`/`ssj`/`vfi`, `bootstrap >= 1000`, `DAG > 12` nodes):
  - **L0 (`< 0.5 ms` in-broker)**: `MSG_HELLO`, `MSG_PING`, `MSG_SHUTDOWN`, `MSG_CANCEL_REQ`, `MSG_JOB_QUERY` (`submit`/`status`/`wait`/`result`/`cancel`/`list`).
  - **L1 (fast)**, **L2 (standard)**, **L3 (heavy)**: Per-`agent_id` Deficit Round-Robin (DRR) queues with quanta `4 / 10 / 30`, work-conserving `ceil(0.75 * cap)` sharing, anti-starvation aging (`5 s` L2 / `15 s` L3), lane caps `128 / 256 / 128` (`64 MiB` pending buffer cap -> `env/queue-full`), and a `40%` per-agent shared cap under contention (`env/agent-quota-exceeded`).
- **Adaptive AIMD Concurrency Limiter & Routing**: Maintains `S_eff = max(1, floor(S_aimd * phi_mem))`, backing off `0.70×` (`10 s` cooldown) on heartbeat RTT `> 25 ms` or `T4` kills and recovering `+1` per `5 s` clean window. Requests route via a 512-entry LRU artifact-affinity directory (updated from `MSG_EXEC_DONE` `"artifacts"` paths), bounded-load JumpHash (1 secondary replica), and Power-of-Two-Choices (P2C) load selection, attaching `FLAG_SOLO_PARALLEL` whenever a worker has no competing in-flight task.
- **5-Tier Hysteretic Real-RSS Governance (`250 ms` tick, `3 s` dwell)**:
  - **`T0` (Normal)**: Full admission across all lanes.
  - **`T1` (Soft Trim)**: Sends `MSG_WORKER_CONTROL(trim_cache, incremental)` (`10 s` cooldown).
  - **`T2` (Pressure)**: Sends full cache trim + GC (`15 s` cooldown) and sheds new L2/L3 admissions with `env/memory-pressure`.
  - **`T3` (Drain & Recycle)**: Marks highest-RSS worker draining (`30 s` grace), pre-spawns a clean replacement, and sheds heavy admissions.
  - **`T4` (Emergency Victim Kill)**: Terminates the heaviest worker process group (`kill(-pgid, SIGKILL)` / `TerminateProcess`), returns `env/oom-killed` to the offending L3 request, auto-requeues innocent L1/L2 siblings once, and respawns with `200 / 1000 / 5000 ms` backoff.
- **Async Job Manager & NDJSON WAL (`overwatch_jobs.c`)**: Tracks up to `1024` active/recent jobs in memory, writes async-only transitions to `journal.wal` and terminal envelopes atomically to `results/<job_id>.json` (`<= 256 MiB` / `1 h` LRU prune), serves `frdc job wait --all|--any` via zero-polling waiter lists, enforces per-`agent_id` wall/RAM budgets (`env/budget-exceeded`), and replays `journal.wal` in `< 5 ms` on restart (marking orphaned `queued`/`running` jobs `env/broker-restarted`).

### Cross-Platform OS Backends (`frdc_overwatch.h`)

| Platform | Implementation | Event Loop, Memory Probe & Process Isolation |
|---|---|---|
| **Linux** | `sys_linux.c` | `epoll_create1(EPOLL_CLOEXEC)`, signal self-pipe (`SIGINT`/`SIGTERM`/`SIGCHLD`), staged `0600` UDS + `rename` + inode-guarded `unlink`, cgroup v2 (`cpu.max`, `memory.max`, `memory.current`, `memory.stat`) + legacy cgroup fallback, `/proc/<pid>/statm` + `/proc/<pid>/smaps_rollup` RSS, `/proc/pressure/memory` PSI, `fork` + `PR_SET_PDEATHSIG` + `setpgid` + optional NUMA `sched_setaffinity`, `pidfd_open` with `waitpid` fallback |
| **macOS** | `sys_macos.c` | `kqueue` + `EVFILT_SIGNAL` + `EVFILT_PROC(NOTE_EXIT)`, staged `0600` UDS + `rename` + inode-guarded `unlink`, `sysctlbyname` (`hw.perflevel0.physicalcpu`, `hw.memsize`, `kern.memorystatus_vm_pressure_level`) + Mach VM stats, `proc_pid_rusage(RUSAGE_INFO_V4)` `ri_phys_footprint`, pure `posix_spawn` (`POSIX_SPAWN_SETPGROUP`, zero `fork()`) |
| **Windows** | `sys_win32.c` | Full IOCP + 16 pre-posted overlapped owner-SID `CreateNamedPipeW(PIPE_UNLIMITED_INSTANCES)` acceptors, `SetConsoleCtrlHandler` -> IOCP, `GetLogicalProcessorInformationEx` + `GlobalMemoryStatusEx` + `QueryInformationJobObject`, `K32GetProcessMemoryInfo` (`PrivateUsage` -> `WorkingSetSize`), `LowMemoryResourceNotification`, `CreateJobObjectW(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)`, `CreateProcessW` + `RegisterWaitForSingleObject` -> IOCP |

---

## [`FRDIPC v3` & `v2` Dual-Version Framing & Cross-Platform Transport](@id frdipc-v2)

Communication across `bin/frdc` (`daemon_client.c`, `mcp_proxy.c`), `bin/frdc __overwatch` (`overwatch_core.c`), and `bin/frdc-engine` (`src/engine/ipc.jl`, `src/engine/worker.jl`, `src/engine/daemon.jl`) uses big-endian (network byte order) binary framing with up to `64 MiB` UTF-8 JSON payloads (`1 MiB` chunked reads in `64 KiB` slices). Both **24-byte `FRDIPC v3`** (default for Overwatch and pooled workers) and **16-byte `FRDIPC v2`** (legacy single-daemon compatibility) share the `"FRD2"` magic (`0x46524432`):

| Byte Offset | Size | Type | Field (`FRDIPC v3`, 24 B) | `FRDIPC v2` (16 B) Equivalent |
|---:|---:|---|---|---|
| `0` | `4` | `uint32_t` | `magic` = `0x46524432` (`"FRD2"`) | Identical |
| `4` | `1` | `uint8_t` | `version` = `3` | `version` = `2` |
| `5` | `1` | `uint8_t` | `msg_type` (`0x01`..`0x12`) | `msg_type` (`0x01`..`0x08`) |
| `6` | `2` | `uint16_t` | `flags` (`0x0001`..`0x0400`) | `flags` (`0x0000` default) |
| `8` | `8` | `uint64_t` | `stream_id` (64-bit multiplexed stream ID) | `req_id` (`uint32_t`, bytes `8..11`) |
| `16` | `4` | `uint32_t` | `deadline_ms` (sync-to-async / timeout budget) | *(absent)* |
| `20` | `4` | `uint32_t` | `payload_len` (`<= 67,108,864`) | `payload_len` (`uint32_t`, bytes `12..15`) |

### Message Opcodes & Flags

| Opcode | Name | Pool / Handler | Purpose |
|---|---|---|---|
| `0x01` / `0x02` | `MSG_PING` / `MSG_PONG` | L0 / `:interactive` | Health, pool telemetry, worker RSS, scheduler & cache stats; reply to `CANCEL_REQ`/`SHUTDOWN` |
| `0x03` / `0x04` | `MSG_EXEC_REQ` / `MSG_EXEC_DONE` | `:default` | CLI invocation (`argv`, `cwd`, `data_root`, `agent_id`, budgets) -> Envelope v2 result + `"artifacts"` paths |
| `0x05` | `MSG_CANCEL_REQ` | L0 / `:interactive` | Cooperative cancellation targeting 64-bit `stream_id` (or v2 `req_id`) |
| `0x06` / `0x07` | `MSG_MCP_CALL` / `MSG_MCP_RESULT` | `:default` | Multiplexed MCP JSON-RPC `tools/call` envelope -> JSON-RPC `2.0` tool response |
| `0x08` | `MSG_SHUTDOWN` | L0 / `:interactive` | Graceful pool drain (`2 s` grace) and clean socket unlink |
| `0x09` / `0x0A` | `MSG_HELLO` / `MSG_HELLO_ACK` | L0 | Client handshake advertising protocol v3, `overwatch` capability, and `pack_crc32` |
| `0x0B` | `MSG_JOB_ACCEPTED` | L0 | Immediate detached or `--wait-ms` promoted async job receipt (`job_id`, `state`, `next_action`) |
| `0x0C` / `0x0D` | `MSG_JOB_QUERY` / `MSG_JOB_STATE` | L0 | Async job `submit`, `status`, `wait`, `result`, `cancel`, and `list` control plane |
| `0x0E` | `MSG_PROGRESS` | `:default` -> L0 | Incremental progress frame relayed to MCP `notifications/progress` |
| `0x0F` | `MSG_REJECTED` | L0 | Structured admission/budget rejection (`env/queue-full`, `env/agent-quota-exceeded`, `env/memory-pressure`, `env/budget-exceeded`) — clients render Envelope v2 error directly with zero cold-fallback OOM spiral |
| `0x10` | `MSG_WORKER_HELLO` | Broker <-> Worker | Worker registration (`pid`, threads, BLAS threads, RSS, `frdc_version`) |
| `0x11` | `MSG_WORKER_HEARTBEAT` | `:interactive` | Periodic `2 s` RTT probe and real-RSS / cache / scheduler telemetry |
| `0x12` | `MSG_WORKER_CONTROL` | `:interactive` | Broker commands (`trim_cache`, `drain`, `warm_cache`) |

**Frame Flags**: `FLAG_ASYNC_ALLOWED` (`0x0001`), `FLAG_DETACHED` (`0x0002`), `FLAG_STREAM_PROGRESS` (`0x0004`), `FLAG_LANE_MASK` (`0x0030`), `FLAG_PRIO_MASK` (`0x00C0`), `FLAG_NO_COALESCE` (`0x0100`), `FLAG_INTERNAL_WORKER` (`0x0200`), `FLAG_SOLO_PARALLEL` (`0x0400`).

---

## [Zero-Global-State Concurrency & Thread-Budget Scheduler](@id concurrency-engine)

### `Base.ScopedValues` `ExecutionContext` (`src/engine/context.jl`)

Every request (CLI, DAG node, sweep point, worker frame, or MCP call) executes inside an immutable `ExecutionContext` bound dynamically via `Base.ScopedValues.@with ACTIVE_CTX => ctx`:

- **Isolated RNG**: Task-local `Random.Xoshiro(seed)` passed explicitly to upstream `rng = ctx.rng` (zero `Random.seed!`).
- **Isolated Logging & Stdio**: `MEM.with_log_level(ctx.log_level)` paired with thread-safe `_ContextLogger` routing log messages directly into `ctx.stderr_io` (zero `redirect_stdout` / `redirect_stderr`).
- **Isolated Governance Fields**: Immutable `cwd`, `data_root`, `env` snapshot, `CancellationToken`, `ObjectArena`, wire options, `max_output_bytes`, `unsafe_allow_heavy`, `agent_id`, `progress_cb`, and 12-bit `pillar_mask`.

### Thread-Budget Scheduler & Optional `Distributed` Burst (`src/engine/scheduler.jl`, `src/engine/distributed_burst.jl`)

- **Single-Threaded BLAS**: `LinearAlgebra.BLAS.set_num_threads(1)` runs strictly once per process via `Base.OncePerProcess`.
- **Dedicated `:interactive` vs `:default` Pools**: Pooled workers boot with `JULIA_NUM_THREADS=<t_def>,<t_int>` (`:interactive` handles `HEARTBEAT`, `CANCEL`, `WORKER_CONTROL`, and `SHUTDOWN` with sub-millisecond responsiveness while `:default` executes compute).
- **Dynamic `_IN_PARALLEL_REGION` & `SOLO_PARALLEL` Coordination**: `with_compute_slot` tracks `active_compute` inside `Base.Lockable(SchedulerState, ReentrantLock())` and honors `_SOLO_PARALLEL_HINT` (`FLAG_SOLO_PARALLEL`): when a worker runs a lone request, `MacroEconometricModels._IN_PARALLEL_REGION => false` unlocks full inner multi-threading; when overlapping requests share a worker, `_IN_PARALLEL_REGION => true` prevents nested oversubscription.
- **Zero-Overhead Lazy `Distributed` Burst**: `Distributed` is strictly banned from `Project.toml` `[deps]` (enforced by Law C3 lint). Under `--parallel auto|threads`, `distributed_loaded()` stays `false`; `--parallel distributed` verifies `check_distributed_budget`, loads `Distributed` lazily via `Base.require`, checks `MacroEconometricModelsDistributedExt`, and spawns `frdc-engine __dist-worker` processes when supported.

---

## [Caches, Pre-Flight Guardrails & Zero-Race Atomic JLD2 v2 I/O](@id singleflight-cache)

- **SHA-256 Handle Cache (`src/engine/cache.jl`)**: `GLOBAL_CACHE` (`Base.Lockable` doubly-linked LRU, worker-budget-scaled via `FRDC_CACHE_MAX_MB`) keys loaded handles on pure content digests (`jld2:<digest>`), decoupling unchanged sibling bundle entries on upsert while coalescing concurrent misses via singleflight `_InFlightLoad(Base.Event())` outside the lock.
- **Semantic Compute Singleflight & Memo Ring (`src/engine/compute_dedup.jl`)**: `GLOBAL_COMPUTE_DEDUP` (`128 MiB`, `60 s` TTL) deduplicates identical concurrent/repeated `pure_compute` operations keyed by canonical op ID, parameter/input SHA-256 digests, and seed.
- **`CompiledEconomy` IR Cache (`src/structural/compiled_cache.jl`)**: `GLOBAL_COMPILED_CACHE` (`Base.Lockable` 64-entry LRU) caches compiled structural `CompiledEconomy` kernels by parameter-invariant IR topology SHA-256 + `MEMS_VERSION`.
- **Pre-Flight Memory Guardrails (`src/engine/guardrails.jl`)**: Runs in `< 0.5 ms` before admission, modeling fixed op cost (`base_mem_mb`), thread-local scratch pools, draws, bootstraps, horizons, particle×SMC products, and HA/sovereign grids against `max_op_memory_mb`; rejects breaches with `usage/resource-limit-exceeded` (exit `2`) and exact RFC 6902 `suggested_patch` clamps unless `--unsafe-allow-heavy` is set.
- **Zero-Race Atomic JLD2 Storage (`src/storage/file_locks.jl`, `jld2_store.jl`, `bundle_batch.jl`)**:
  - 256-stripe writer-preferring in-process `_StripeRWLock` paired with cross-process OS sidecar locks (`flock` on POSIX, `LockFileEx` on Windows) stored strictly in user runtime/temp directories (never polluting workspace folders or read-only mounts).
  - All `stdcall` Win32 `ccall`s are strictly guarded under `@static if Sys.iswindows()` (enforced by Law C3 lint to prevent AArch64 LLVM AOT codegen faults).
  - Atomic temp-file staging + OS-native `rename(2)` / `MoveFileExW` (`MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH`) and single-lock multi-entry `save_bundle_batch!` eliminate partial-write corruption under concurrent readers/writers.

---

## [Standalone Packaging & Relocated Assets](@id standalone-packaging)

Standalone bundles are compiled with `build_release.jl` (`PackageCompiler.create_app()`, `-O1 --strip-metadata`, `compress_sysimage = true`, `include_lazy_artifacts = false`, `include_transitive_dependencies = false`) for **3 release targets**:

- **Linux `x86_64`** (`frdc-v<ver>-linux-x86_64.tar.gz`)
- **Linux `ARM64`** (`frdc-v<ver>-linux-arm64.tar.gz`)
- **Windows `x86_64`** (`frdc-v<ver>-windows-x86_64.zip` + sideload & Microsoft Store `.msix`)

### Embedded C Driver (`packaging/c_driver/frdc_driver.c`)

Before calling `jl_init()`, `frdc-engine` executes four deterministic startup steps in C99:

1. **Container- & P-Core-Aware Threading**: Computes `auto` thread budget `min(physical/P-cores, cgroup quota, 4)` (honoring `--threads`, `FRDC_THREADS`, or `JULIA_NUM_THREADS`), sets `JULIA_NUM_THREADS=<T>,2` (or Overwatch's per-worker `<t_def>,<t_int>`), and pins `OPENBLAS_NUM_THREADS=1`.
2. **Relocated `MEMS_DATA_DIR` & `MEMS_ASSETS_DIR`**: When `<root>/share/mems/data` and `<root>/share/mems/assets` exist inside the bundle (and are not overridden by the caller), exports `MEMS_DATA_DIR` and `MEMS_ASSETS_DIR` so relocated offline installs with an empty `JULIA_DEPOT_PATH` load all 13 bundled datasets, `critical_values.toml`, and `references.toml` citations, and render headless `.svg`/`.png`/`.pdf`/`.html` plots using bundled `resvg_jll`, `svg2pdf_jll`, and `DejaVuSans` fonts.
3. **Local-FS-Guarded Object Cache**: For direct non-pooled CLI invocations, derives a deterministic stamp from `cli_cache.bin`'s CRC-32 + sysimage file size (`objcache-j<maj>_<min>-<crc>-<sz>`), proves local filesystem storage (`statfs` / `GetDriveTypeW`, rejecting NFS/SMB/CIFS/FUSE/UNC) and write+unlink permission, and enables `JULIA_OBJCACHE=1`. Pooled Overwatch workers explicitly set `JULIA_OBJCACHE=0`, and read-only installs (such as MSIX `WindowsApps`) or network mounts fail open silently to `JULIA_OBJCACHE=0`.
4. **GPL-3.0-only Compliance Verification**: `build_release.jl` enforces `LocalPreferences.toml` (`[FFTW] provider = "fftw"`), audits bundled artifacts against the GPL-incompatible JLL denylist, stages `LICENSE`, `SOURCE_OFFER.txt`, `THIRD_PARTY_LICENSES.md`, `sbom-licenses.json`, and `DATA_LICENSES.md`, and executes a relocated `EMPTY_DEPOT` offline smoke check across `--version`, `schema`, `serve --mcp`, dataset loading, estimation, IRF, bibliographic `report refs`, and all four plot formats.
