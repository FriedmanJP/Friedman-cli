---
page_id: frdc_ref_errors_env
tier: core
pillars: [core, control]
live_cmd: "frdc schema --op daemon.status"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/reference/errors-and-env.md"
---

# Error Codes & Environment Variables

Auto-generated from live `Friedman` v2.1.2 (`src/` + `packaging/` + scripts via `docs/generate_reference.jl`). Enumerates all **183** canonical error codes across **6** exit-code namespaces (`0..6`, `130`) and all **38** `FRDC_*` environment variables.

## Deterministic Exit Code Classes

| Exit | Namespace | Semantics |
| :--- | :--- | :--- |
| `0` | — | Success (`status="ok"`; check `columns.status` + `warnings[]` on `sweep`) |
| `1` | `internal/*` (`2`) | Unexpected runtime or internal invariant error (`retryable=false`, `fixable_by_args=false`) |
| `2` | `usage/*` (`81`) | CLI grammar, unknown op/param, invalid choice/type, pillar/path denial, DSL sandbox, guardrails (`retryable=false`, `fixable_by_args=true`) |
| `3` | `data/*` (`31`) | Missing file, CSV/JSON parse failure, corrupt/missing JLD2 handle, `DataValidationError`, `SerializationError` (`retryable=false`; most `fixable_by_args=true`) |
| `4` | `spec/*` (`19`) | Invalid model specification, wrong handle type, non-plottable object, `SpecificationError`, dimension mismatch (`retryable=false`, `fixable_by_args=true`) |
| `5` | `model/*` (`7`) | Numerical convergence, identification rank, singularity, DSGE solve, stochastic singularity, domain errors (`retryable=false`, `fixable_by_args=true`) |
| `6` | `env/*` (`43`) | Daemon/Overwatch IPC, job queue, cancellation, budget exceeded, missing optional dep, distributed unsupported (transient `retryable=true`) |
| `130` | — | C99 `SIGINT` / signal termination (Envelope v2 `env/cancelled` uses exit `6`) |

## Canonical Error Codes (183 Codes)

Every error envelope carries `error.code`, `error.exit_code`, `error.retryable` (transient `env/*` only), `error.fixable_by_args`, `error.fix_hint`, and optional RFC 6902 `error.suggested_patch` (`add`/`remove`/`replace`/`move`).

### `internal/*` (exit `1`, 2 codes)

`internal/arena-refcount`, `internal/unexpected`

### `usage/*` (exit `2`, 81 codes)

`usage/ambiguous-view`, `usage/conflicting-options`, `usage/dag-cycle`, `usage/dag-duplicate-id`, `usage/dag-ref`, `usage/dsl-eval-error`, `usage/dsl-sandbox-denied`, `usage/dsl-syntax-error`, `usage/empty-dsl`, `usage/invalid-backend`, `usage/invalid-blocks`, `usage/invalid-boolean`, `usage/invalid-bounds`, `usage/invalid-bundle-spec`, `usage/invalid-calibration`, `usage/invalid-choice`, `usage/invalid-constraint`, `usage/invalid-dag`, `usage/invalid-equation`, `usage/invalid-estimator-option`, `usage/invalid-expression`, `usage/invalid-format`, `usage/invalid-frequency`, `usage/invalid-handle`, `usage/invalid-handle-key`, `usage/invalid-info`, `usage/invalid-info-type`, `usage/invalid-input`, `usage/invalid-integer`, `usage/invalid-json`, `usage/invalid-length`, `usage/invalid-matrix`, `usage/invalid-mode`, `usage/invalid-number`, `usage/invalid-observables`, `usage/invalid-observation`, `usage/invalid-param`, `usage/invalid-parameter`, `usage/invalid-path`, `usage/invalid-pillar`, `usage/invalid-preset-kind`, `usage/invalid-preset-override`, `usage/invalid-prior`, `usage/invalid-prior-dist`, `usage/invalid-query`, `usage/invalid-schema`, `usage/invalid-schema-query`, `usage/invalid-shock`, `usage/invalid-solver-option`, `usage/invalid-steady-state`, `usage/invalid-theme`, `usage/invalid-type`, `usage/invalid-variable`, `usage/job-not-found`, `usage/mcp-flat-cap`, `usage/missing-command`, `usage/missing-field`, `usage/missing-required`, `usage/missing-required-param`, `usage/missing-value`, `usage/out-of-range`, `usage/path-denied`, `usage/pillar-denied`, `usage/resource-limit-exceeded`, `usage/short-flag-unsupported`, `usage/unexpected-positional`, `usage/unknown-column`, `usage/unknown-command`, `usage/unknown-estimator`, `usage/unknown-filter`, `usage/unknown-flag`, `usage/unknown-op`, `usage/unknown-param`, `usage/unknown-preset`, `usage/unknown-solver`, `usage/unknown-target`, `usage/unknown-tool`, `usage/unknown-view`, `usage/unsupported-option`, `usage/unsupported-plot-format`, `usage/unsupported-plot-option`

### `data/*` (exit `3`, 31 codes)

`data/already-exists`, `data/bundle-key-required`, `data/corrupt-handle`, `data/duplicate-panel-key`, `data/empty-csv`, `data/empty-json`, `data/empty-subset`, `data/empty-table`, `data/file-exists`, `data/file-not-found`, `data/insufficient-columns`, `data/insufficient-obs`, `data/integrity-failed`, `data/invalid-json-table`, `data/invalid-matrix`, `data/io-error`, `data/key-exists`, `data/key-not-found`, `data/malformed-csv`, `data/missing-column`, `data/no-numeric-columns`, `data/non-numeric-column`, `data/not-a-bundle`, `data/not-found`, `data/not-serializable`, `data/serialization`, `data/unknown-ref`, `data/unsupported-format`, `data/validation`, `data/version-mismatch`, `data/wrong-kind`

### `spec/*` (exit `4`, 19 codes)

`spec/dimension-mismatch`, `spec/duplicate-op`, `spec/duplicate-param`, `spec/empty-dsl`, `spec/invalid`, `spec/invalid-block`, `spec/invalid-equation`, `spec/invalid-expression`, `spec/invalid-info`, `spec/invalid-info-target`, `spec/invalid-observation`, `spec/invalid-op`, `spec/invalid-prior`, `spec/invalid-priors`, `spec/missing-variables`, `spec/no-ri-channel`, `spec/not-plottable`, `spec/unsupported-model`, `spec/wrong-handle-type`

### `model/*` (exit `5`, 7 codes)

`model/convergence`, `model/domain`, `model/dsge-solve`, `model/identification`, `model/macro-error`, `model/singular`, `model/stochastic-singularity`

### `env/*` (exit `6`, 43 codes)

`env/agent-quota-exceeded`, `env/broker-restarted`, `env/budget-exceeded`, `env/cancelled`, `env/daemon-already-running`, `env/daemon-disconnected`, `env/daemon-empty-response`, `env/daemon-eof`, `env/daemon-stopping`, `env/daemon-unavailable`, `env/distributed-unsupported`, `env/engine-unavailable`, `env/ipc-bad-magic`, `env/ipc-bad-version`, `env/ipc-payload-too-large`, `env/ipc-truncated`, `env/job-failed`, `env/job-not-ready`, `env/memory-pressure`, `env/missing-binary`, `env/missing-optional-dep`, `env/oom-killed`, `env/overwatch-required`, `env/permission-denied`, `env/queue-full`, `env/search-db-missing`, `env/search-engine-error`, `env/sqlite-bind-failed`, `env/sqlite-bind-type`, `env/sqlite-closed`, `env/sqlite-exec-failed`, `env/sqlite-lib-missing`, `env/sqlite-open-failed`, `env/sqlite-prepare-failed`, `env/sqlite-reset-failed`, `env/sqlite-step-failed`, `env/sqlite-symbol-missing`, `env/timeout`, `env/unsupported-platform`, `env/worker-connect-failed`, `env/worker-crashed`, `env/worker-draining`, `env/worker-no-pipe`

## Environment Variables (38 `FRDC_*` Variables)

| Variable | Scope | Default | Description |
| :--- | :--- | :--- | :--- |
| `FRDC_ACTIVE_OBJCACHE_DIR` | Internal | `driver-set` | Active per-build LMDB objcache dir exported by standalone frdc_driver.c |
| `FRDC_AGENT_ID` | Runtime | `"default"` | Caller agent ID for spill dir isolation (.frdc-spill/<agent>/) and DRR |
| `FRDC_BLAS_THREADS` | Overwatch | `1` | OPENBLAS_NUM_THREADS per Overwatch worker (1..64; 1 prevents oversubscription) |
| `FRDC_BUILD_GIT_SHA` | Build | `git rev-parse HEAD` | Override git commit SHA stamped into share/frdc/build_info.json during standalone builds |
| `FRDC_CACHE_DIR` | Runtime | `OS cache dir` | Override local per-user directory for standalone JULIA_OBJCACHE |
| `FRDC_CACHE_MAX_MB` | Overwatch | `worker/8 (96..2048)` | Per-worker JLD2 handle cache soft ceiling in MiB (0..65536) |
| `FRDC_CACHE_PACK` | Runtime | `share/frdc/cli_cache.bin` | Override path to FRDCACHE v3 metadata pack for C99 thin wrapper |
| `FRDC_COMPRESS_SYSIMAGE` | Build | `true` | Enable standalone sysimage compression in build_release.jl |
| `FRDC_CPU_TARGET` | Build | `target default` | Override Julia --cpu-target during standalone sysimage compilation |
| `FRDC_DAEMON` | Runtime | `1` | Set 0/false to bypass resident Overwatch/daemon IPC and exec engine directly |
| `FRDC_DAEMON_START_TIMEOUT_MS` | Runtime | `15000` | Max ms C99 client waits for autostarted Overwatch/daemon socket (100..120000) |
| `FRDC_DATA_ROOT` | Runtime | `unset` | Confines all file, handle, plot, and script paths inside this root dir |
| `FRDC_ENGINE` | Runtime | `sibling frdc-engine` | Override path to Julia engine executable invoked by C99 wrapper |
| `FRDC_FORMAT` | Runtime | `json` | Default output format override (json\|ndjson\|csv\|text\|latex\|html); explicit CLI flag wins |
| `FRDC_GC_THREADS` | Overwatch | `profile-based` | Override JULIA_NUM_GC_THREADS (M or M,S) for Overwatch workers |
| `FRDC_IDLE_SECONDS` | Overwatch | `1800` | Idle auto-shutdown TTL in seconds for Overwatch/daemon (0 disables) |
| `FRDC_JULIA` | Runtime | `julia` | Julia binary path used by bin/frdc dev shim and Windows source-mode workers |
| `FRDC_MAX_OUTPUT_BYTES` | MCP | `65536` | Default byte threshold for automatic MCP output spill (0 disables; CLI unlimited) |
| `FRDC_MCP_CANCEL_ON_EOF` | MCP | `0` | Set 1/true to cancel in-flight MCP worker calls when client stdin closes |
| `FRDC_MEMORY_LIMIT_MB` | Overwatch | `auto-detected` | Override total Overwatch worker-pool RAM budget in MiB (min 1024) |
| `FRDC_NO_AUTOSTART` | Runtime | `0` | Set 1/true to prevent C99 wrapper from auto-spawning Overwatch/daemon |
| `FRDC_NUMA_PIN` | Overwatch | `auto` | Enable/disable NUMA node pinning across workers (1/0; auto when numa>=2, w>=2) |
| `FRDC_OBJCACHE` | Runtime | `1` | Set 0/false to disable standalone LMDB JULIA_OBJCACHE with zero disk writes |
| `FRDC_OKF_DIR` | Build | `unset` | Optional OKF (0.3) bundle directory ingested into okf_concepts/okf_fts by gen_search_db.jl |
| `FRDC_OVERWATCH` | Runtime | `1` | Set 0/false to fall back from Overwatch pool to single-process daemon |
| `FRDC_OVERWATCH_DEBUG` | Overwatch | `0` | Set 1 to emit verbose Overwatch broker diagnostics to stderr (Linux/macOS) |
| `FRDC_OVERWATCH_MANAGED` | Internal | `broker-set` | Set to 1 by Overwatch on workers so frdc_driver.c defers thread/heap tuning |
| `FRDC_PRECOMPILE_WORKLOAD` | Build | `1` | Set 0/false to skip Friedman pkgimage precompile workload during Pkg.precompile() |
| `FRDC_PROFILE` | Overwatch | `auto` | Force hardware sizing profile: tiny, small, medium, or large |
| `FRDC_SEARCH_DB` | Runtime | `share/frdc/frdc_search.sqlite` | Override path to SQLite+FTS5 search catalog (frdc_search.sqlite) |
| `FRDC_SEARCH_LOG` | Runtime | `unset` | Opt-in local NDJSON file path logging search/suggest queries (off when unset) |
| `FRDC_SOCKET` | Runtime | `OS runtime dir` | Override Unix socket or Windows Named Pipe endpoint for Overwatch/daemon IPC |
| `FRDC_SQLITE_LIB` | Runtime | `lib/libfrdc_sqlite.*` | Override path to shared libfrdc_sqlite library loaded by Julia bridge |
| `FRDC_STATE_DIR` | Overwatch | `OS state dir` | Override directory for Overwatch async job NDJSON WAL and result JSONs |
| `FRDC_THREADS` | Runtime | `auto (<=4/8)` | Override default Julia threads per worker (Overwatch and standalone driver) |
| `FRDC_WORKERS` | Overwatch | `auto (1..16)` | Fixed Overwatch worker count override (clamped to 1..16) |
| `FRDC_WORKER_MEM_BUDGET_MB` | Overwatch | `auto-derived` | Per-worker RAM budget in MiB governing guardrails and distributed burst gate |
| `FRDC_WORKER_PIPE` | Internal | `broker-set` | Internal IPC pipe/socket path passed from Overwatch to frdc __worker |
