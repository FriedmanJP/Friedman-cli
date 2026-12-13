# [Runtime Architecture](@id internals-architecture)

`Friedman-cli` separates sub-10 ms metadata/protocol handling from resident multi-threaded numerical compute through a two-binary architecture: a pure-C99 frontend (`bin/frdc`) paired with a concurrent Julia runtime (`bin/frdc-engine`).

```text
  Agent / Shell / MCP Client
             │
             ▼
  ┌──────────────────────────────────────────────────────────┐
  │ bin/frdc (Pure C99, ~333 KiB, yyjson + miniz_tinfl)      │
  │  • Fast path (~5.4 ms): --version, --help, schema, BM25  │
  │  • MCP discovery (<2 ms): initialize, tools/list, search │
  │  • Reads share/frdc/cli_cache.bin (FRDCACHE v3, ~100 KiB)│
  └──────────────────────────┬───────────────────────────────┘
                             │ FRDIPC v2 (16-byte BE framing)
                             │ POSIX UDS (flock) / Win32 Named Pipe
                             ▼
  ┌──────────────────────────────────────────────────────────┐
  │ bin/frdc-engine (Resident Concurrent Julia 1.13+ Engine) │
  │  • :interactive pool (2T): PING, CANCEL, SHUTDOWN, RSS   │
  │  • :default pool (<T>): ExecutionContext + DAG + MCP     │
  │  • Thread-budget scheduler (_IN_PARALLEL_REGION, BLAS=1) │
  │  • Base.Lockable SHA-256 singleflight LRU cache (512 MiB)│
  └──────────────────────────────────────────────────────────┘
```

---

## [`FRDCACHE v3` Binary Catalog Format](@id frdcache-v3)

`tools/gen_fastpath_pack.jl` serializes the live `Friedman` operation registry (all 393 operations, 12 pillar entries, Draft 2020-12 JSON Schemas, and pre-built MCP control + pillar tool definitions) into a deterministic canonical JSON document, compresses it with RFC-1950 zlib (level 6 via Julia's bundled `Zlib_jll` at `~9.6×` compression -> **`~100 KiB`**), and writes `share/frdc/cli_cache.bin` with a fixed **48-byte little-endian header**:

| Byte Offset | Size | Type | Field | Description |
|---:|---:|---|---|---|
| `0` | `8` | `char[8]` | `magic` | Exact ASCII `"FRDCACHE"` (no NUL terminator) |
| `8` | `4` | `uint32_t` | `version` | Format version (`3`) |
| `12` | `4` | `uint32_t` | `flags` | Bit `0` (`0x01`): RFC-1950 zlib compressed payload; `0`: raw UTF-8 JSON |
| `16` | `4` | `uint32_t` | `crc32` | IEEE 802.3 CRC-32 (`0xEDB88320`) over the `comp_len` stored payload bytes |
| `20` | `4` | `uint32_t` | `raw_len` | Uncompressed UTF-8 JSON byte length (`<= 64 MiB`) |
| `24` | `4` | `uint32_t` | `comp_len` | Stored payload byte length immediately following byte `47` |
| `28` | `8` | `uint64_t` | `source_stamp` | `0` for reproducible release packs; mtime stamp for development builds |
| `36` | `4` | `uint32_t` | `op_count` | Number of operations in JSON `"ops"` (`393`) |
| `40` | `4` | `uint32_t` | `pillar_count` | Number of pillars in JSON `"pillars"` (`12`) |
| `44` | `4` | `uint32_t` | `reserved` | Must be `0` |

On startup, `packaging/thin_wrapper/frdc_thin.c` verifies exact file length (`48 + comp_len`), `magic`, `version == 3`, `reserved == 0`, and IEEE 802.3 CRC-32 before decompressing with embedded `miniz_tinfl` and parsing with `yyjson`. Corrupt or truncated packs fail cleanly with exit `6` (`env/*`) and zero undefined behavior (verified under ASan + UBSan). BM25 search in C99 uses a pure-C99 `ln()` approximation (zero `-lm` link dependency on glibc) matching `src/registry/registry.jl` scoring weights.

---

## [`FRDIPC v2` Binary Framing & Cross-Platform Transport](@id frdipc-v2)

Communication between `bin/frdc` (`packaging/thin_wrapper/daemon_client.c`, `mcp_proxy.c`) and `bin/frdc-engine` (`src/engine/ipc.jl`, `src/engine/daemon.jl`) uses a **16-byte big-endian (network byte order) header** followed by up to `64 MiB` of UTF-8 JSON payload:

| Byte Offset | Size | Type | Field | Description |
|---:|---:|---|---|---|
| `0` | `4` | `uint32_t` | `magic` | `0x46524432` (`"FRD2"`) |
| `4` | `1` | `uint8_t` | `version` | Protocol version (`2`) |
| `5` | `1` | `uint8_t` | `msg_type` | Frame opcode (`0x01`..`0x08`) |
| `6` | `2` | `uint16_t` | `flags` | Bitmask flags (`0x0000` default) |
| `8` | `4` | `uint32_t` | `req_id` | Request correlation identifier for multiplexing and cancellation |
| `12` | `4` | `uint32_t` | `payload_len` | Payload byte length (`<= 67,108,864`) |

### Message Opcodes

| Opcode | Name | Threadpool | Direction & Purpose |
|---|---|---|---|
| `0x01` | `MSG_PING` | `:interactive` | Client -> Engine health, PID, RSS, scheduler, and cache telemetry probe |
| `0x02` | `MSG_PONG` | `:interactive` | Engine -> Client response to `PING`, `CANCEL_REQ`, or `SHUTDOWN` |
| `0x03` | `MSG_EXEC_REQ` | `:default` | Client -> Engine CLI invocation (`argv`, `cwd`, `data_root`, optional `stdin`) |
| `0x04` | `MSG_EXEC_DONE` | `:default` | Engine -> Client CLI result (`exit_code`, `output`, `stderr`, `elapsed_ms`) |
| `0x05` | `MSG_CANCEL_REQ` | `:interactive` | Client -> Engine cooperative cancellation targeting in-flight `req_id` |
| `0x06` | `MSG_MCP_CALL` | `:default` | Client -> Engine multiplexed MCP JSON-RPC `tools/call` envelope |
| `0x07` | `MSG_MCP_RESULT` | `:default` | Engine -> Client JSON-RPC `2.0` MCP tool response |
| `0x08` | `MSG_SHUTDOWN` | `:interactive` | Client -> Engine graceful daemon drain and shutdown |

### Platform Transport & Autostart Synchronization

- **POSIX (`AF_UNIX` `SOCK_STREAM`)**:
  - Socket path resolves via `--socket` -> `FRDC_SOCKET` -> `${TMPDIR:-/tmp}/frdc-v2-<user>.sock`, automatically falling back to `/tmp/frdc-v2-<user12>.sock` if length exceeds `100` bytes (strictly respecting the 104-byte `sockaddr_un.sun_path` limit). Listener permissions are tightened to `0600`.
  - Race-free single-winner autostart acquires `flock(LOCK_EX)` on `<socket>.lock` (`0600`), double-checks `connect()`, detaches via `fork()` + `setsid()` + `execl(engine_path, ..., "daemon", "start", "--socket", sock_path)`, and polls until ready (`FRDC_DAEMON_START_TIMEOUT_MS`, default `15000 ms`). Uses `SO_NOSIGPIPE` / `MSG_NOSIGNAL` to avoid `SIGPIPE` kills.
- **Windows (Overlapped Named Pipes)**:
  - Pipe path is `\\.\pipe\frdc-v2-<user>` opened with `CreateFileW(..., FILE_FLAG_OVERLAPPED)` and `WaitNamedPipeW` retry on `ERROR_PIPE_BUSY`; all reads and writes use `OVERLAPPED` I/O with per-call wait events (`GetOverlappedResult`).
  - Autostart serialization creates an owner-only SDDL DACL mutex `Local\frdc-v2-autostart-<user>` (`ConvertSidToStringSidW` -> `D:(A;;GA;;;SID)` + `CreateMutexW`) and spawns `frdc-engine.exe` with `DETACHED_PROCESS | CREATE_NO_WINDOW`.
- **Two-Stage Memory & Idle Watchdog**: Runs on `:interactive` inside `serve_daemon`:
  - At `soft_rss_mb` (default `1536 MiB`), evicts `GLOBAL_CACHE` down to `64 MiB` and triggers incremental GC (`GC.gc(false)`).
  - At `hard_rss_mb` (default `2048 MiB`), runs full GC (`GC.gc(true)`) and gracefully recycles the listener if RSS stays above threshold.
  - Exits cleanly when idle for `idle_seconds` (default `1800 s`) with `active_compute == 0`.

---

## [Zero-Global-State Concurrency & Thread-Budget Scheduler](@id concurrency-engine)

### `Base.ScopedValues` `ExecutionContext` (`src/engine/context.jl`)

Every request (CLI, DAG node, daemon frame, or MCP call) executes inside an immutable `ExecutionContext` bound dynamically via `Base.ScopedValues.@with ACTIVE_CTX => ctx`:

- **Isolated RNG**: Task-local `Random.Xoshiro(seed)` passed explicitly to upstream `rng = ctx.rng` (zero `Random.seed!`).
- **Isolated Logging & Stdio**: `MEM.with_log_level(ctx.log_level)` paired with `_ContextLogger` routing log messages directly into `ctx.stderr_io` (zero `redirect_stdout` / `redirect_stderr`).
- **Isolated Environment & Confinement**: Immutable `cwd`, `data_root`, `env` snapshot, `CancellationToken`, `ObjectArena`, wire options, and 12-bit `pillar_mask`.

### Thread-Budget Scheduler (`src/engine/scheduler.jl`)

- **Single-Threaded BLAS**: `LinearAlgebra.BLAS.set_num_threads(1)` runs strictly once per process via `Base.OncePerProcess`, preventing OpenBLAS oversubscription during concurrent Julia tasks.
- **Dedicated `:interactive` vs `:default` Pools**: Standalone `frdc-engine` boots with `JULIA_NUM_THREADS=<T>,2` (`2` `:interactive` threads for instant `PING`/`CANCEL`/`SHUTDOWN` and RSS monitoring, `<T>` `:default` threads for compute).
- **Dynamic `_IN_PARALLEL_REGION` Coordination**: `with_compute_slot` atomically tracks `active_compute` inside `Base.Lockable(SchedulerState, ReentrantLock())` and binds `MacroEconometricModels._IN_PARALLEL_REGION => (active >= 2)` via `Base.ScopedValues.@with`. A lone compute request unlocks full inner multi-threading inside `MacroEconometricModels`, whereas 2 or more concurrent requests suppress nested inner fan-out automatically.

---

## [SHA-256 Singleflight Cache & Atomic JLD2 v2 I/O](@id singleflight-cache)

### `ContentAddressableCache` (`src/engine/cache.jl`)

`GLOBAL_CACHE` (`512 MiB` default budget) wraps a doubly-linked LRU `CacheState` in `Base.Lockable{CacheState,ReentrantLock}`:

- **Content + Stat Keying**: Disk handles key on `"jld2:<payload_sha256>:<inode>:<size>:<mtime>:<ctime>"`, ensuring same-size rapid overwrites invalidate immediately while repeated reads hit RAM in O(1).
- **Singleflight Coalescing**: Concurrent cache misses on the same key register one `_InFlightLoad(Base.Event(), ...)` entry; followers `wait(flight.done)` while only the owner executes `loader()` **outside** the cache lock.
- **Multi-Level Concurrency Safety (`src/storage/jld2_store.jl`)**:
  - Level-1 `_STAT_INFO_CACHE` caches `(dest, stat_fp) -> model_info` so hot concurrent reads bypass HDF5/JLD2 completely.
  - `_JLD2_IO_LOCK` serializes underlying `JLD2.jldopen` / `save_model` / `load_model` I/O safely across tasks.
  - Per-path `_PATH_LOCKS` + atomic temp-file staging + `_atomic_mv_retry` (bounded backoff for Windows sharing transient `IOError`s) guarantee crash-safe commits.
  - Workspace bundle updates (`workspace.jld2#key`) copy sibling `entries/<slot>/{header,payload}` groups verbatim without deserializing sibling Julia structs.

---

## [Standalone Packaging & Relocated Assets](@id standalone-packaging)

Standalone bundles are compiled with `build_release.jl` (`PackageCompiler.create_app()`, `-O1 --strip-metadata`, `compress_sysimage = true`, `include_lazy_artifacts = false`, `include_transitive_dependencies = false`) for **3 release targets**:

- **Linux `x86_64`** (`frdc-v<ver>-linux-x86_64.tar.gz`)
- **Linux `ARM64`** (`frdc-v<ver>-linux-arm64.tar.gz`)
- **Windows `x86_64`** (`frdc-v<ver>-windows-x86_64.zip` + sideload & Microsoft Store `.msix`)

### Embedded C Driver (`packaging/c_driver/frdc_driver.c`)

Before calling `jl_init()`, `frdc-engine` executes four deterministic startup steps in C99:

1. **Container- & P-Core-Aware Threading**: Computes `auto` thread budget `min(physical/P-cores, cgroup v1/v2 quota, 4)` (honoring `--threads`, `FRDC_THREADS`, or `JULIA_NUM_THREADS`), sets `JULIA_NUM_THREADS=<T>,2`, and pins `OPENBLAS_NUM_THREADS=1`.
2. **Relocated `MEMS_DATA_DIR` & `MEMS_ASSETS_DIR`**: When `<root>/share/mems/data` and `<root>/share/mems/assets` exist inside the bundle (and are not overridden by the caller), exports `MEMS_DATA_DIR` and `MEMS_ASSETS_DIR` so relocated offline installs with an empty `JULIA_DEPOT_PATH` load all 13 bundled datasets, `critical_values.toml`, and `references.toml` citations, and render headless `.svg`/`.png`/`.pdf`/`.html` plots using bundled `resvg_jll`, `svg2pdf_jll`, and `DejaVuSans` fonts.
3. **Local-FS-Guarded Object Cache**: Derives a deterministic stamp from `cli_cache.bin`'s CRC-32 + sysimage file size (`objcache-j<maj>_<min>-<crc>-<sz>`), creates a per-user cache directory (`LOCALAPPDATA`, `XDG_CACHE_HOME`, or `FRDC_CACHE_DIR`), proves local filesystem storage (`statfs` / `GetDriveTypeW`, rejecting NFS/SMB/CIFS/FUSE/UNC) and write+unlink permission, prunes stale stamps, and enables `JULIA_OBJCACHE=1`. Fails open silently to `JULIA_OBJCACHE=0` with zero stderr on read-only installs (such as MSIX `WindowsApps`), network filesystems, or when `FRDC_OBJCACHE=0` / `JULIA_OBJCACHE=0` is set.
4. **GPL-3.0-only Compliance Verification**: `build_release.jl` enforces `LocalPreferences.toml` (`[FFTW] provider = "fftw"`), audits bundled artifacts against the GPL-incompatible JLL denylist, stages `LICENSE`, `SOURCE_OFFER.txt`, `THIRD_PARTY_LICENSES.md`, `sbom-licenses.json`, and `DATA_LICENSES.md`, and executes a relocated `EMPTY_DEPOT` offline smoke check across `--version`, `schema`, `serve --mcp`, dataset loading, estimation, IRF, bibliographic `report refs`, and all four plot formats.
