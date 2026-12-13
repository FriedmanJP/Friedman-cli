# [DAG Pipelines & MCP](@id dag-and-mcp)

`Friedman-cli` provides three first-class orchestration interfaces designed to eliminate multi-turn shell round trips and context bloat: single-shot parallel JSON DAG execution (`frdc run`), durable async job management and native parameter sweeps (`frdc job`, `frdc sweep`), and a multiplexed pillar-scoped MCP server (`frdc serve --mcp`).

---

## [Single-Shot Parallel DAG Execution (`frdc run`)](@id dag-execution)

Instead of spawning N sequential CLI calls and writing temporary `.jld2` files between steps, an agent submits an entire empirical or structural workflow as one **DAG v2** JSON specification (`schema/dag-v2.json`):

```bash
frdc run @pipeline.json           # Load DAG specification from file
frdc run --spec '{...}'           # Inline JSON DAG specification
cat pipeline.json | frdc run -    # Read DAG specification from stdin
```

### DAG v2 Schema Structure

| Top-Level Field | Type | Default | Description |
|---|---|---|---|
| `schema_version` | `2` *(const)* | *(required)* | Normative DAG schema version |
| `seed` | `integer \| null` | `42` | Root deterministic RNG seed; each node derives `Xoshiro(hash(seed, hash(node_id)))` |
| `on_error` | `"fail_fast" \| "continue_independent"` | `"fail_fast"` | Cross-branch error propagation policy (overridable via `--on-error`) |
| `defaults` | `DagDefaults` | *(optional)* | Default `table_layout`, `detail`, `wire_precision`, and `format` inherited by nodes |
| `nodes` | `DagNode[]` | *(required, >= 1)* | Ordered list of pipeline steps |

Each entry in `nodes` declares:

| Node Field | Required | Description |
|---|---|---|
| `id` | Yes | Unique step ID (`^[A-Za-z][A-Za-z0-9_.-]*$`), referenced downstream as `"$id"` or `"$id.field"` |
| `op` | Yes | Canonical dot-ID of any enabled operation (e.g. `"estimate.multivariate.var"`, `"irf"`) |
| `params` | No (`{}`) | Operation parameter map; string values starting with `"$"` resolve zero-copy from the `ObjectArena` |
| `depends_on` | No (`[]`) | Explicit ordering edges in addition to implicit `"$step"` parameter references |
| `persist` | No (`null`) | Explicit checkpoint path (`file.jld2` or `workspace.jld2#key`); never writes temp files implicitly |
| `report` | No (`null`) | `true`, `"text"\|"latex"\|"html"`, or `{backend, conf_level, repro, max_rows}` |
| `plot` | No (`null`) | Output path string or `{out, theme, var, shock, vars, var_labels, view, width, height, dpi, title}` |
| `emit` | No (`true`) | `false` to omit intermediate tables, or `{view, select, horizons, shocks, vars, max_rows, detail, table_layout}` |

### Execution Guarantees

1. **Static Pre-Flight Validation (`validate_dag`)**: Before executing a single operation, the engine validates JSON structure, unique node IDs (`usage/dag-duplicate-id`), operation existence (`usage/unknown-op`), active 12-bit pillar permissions (`usage/pillar-denied`), `$step` target existence (`usage/dag-ref`), persist-path confinement (`usage/path-denied`), and acyclicity via Kahn's topological sort (`usage/dag-cycle`).
2. **Topological Parallel Wave Fan-Out**: Kahn's algorithm partitions nodes into ordered waves of mutually independent steps. When a wave has 2 or more runnable nodes, `execute_dag` dispatches them concurrently via `Threads.@spawn` under the thread-budget scheduler (`with_compute_slot`).
3. **Zero-Copy Reference-Counted `ObjectArena`**: Each node's result object is inserted into the request's `ObjectArena` with initial reference count equal to its exact downstream consumer count (`consumer_count`). Downstream nodes resolve `$step` (and nested `$step.field`) directly in memory with zero serialization; as each consumer wave completes (or skips), `arena_release!` decrements the counter and evicts unreferenced objects immediately to bound peak RAM.
4. **Bit-Identical Deterministic Seeding**: Every node receives a fresh child `ExecutionContext` seeded with `Random.Xoshiro(hash(dag_seed, hash(node_id)))`. Because RNG streams are keyed by `(dag_seed, node_id)` rather than execution order, 1-thread and multi-thread runs produce bit-exact results.
5. **Configurable Error Policies**:
   - `fail_fast`: The first failing node triggers a shared `CancellationToken`; remaining unstarted nodes are recorded as `"status": "skipped"` and the envelope returns `"status": "error"` (or `"partial"` if earlier waves succeeded).
   - `continue_independent`: Only transitive dependents of a failed node are marked `"skipped"`; unrelated branches complete normally, returning `"status": "partial"` with per-node tables, artifacts, and structured errors under `nodes`.

### Concrete Multi-Wave DAG Example

```json
{
  "schema_version": 2,
  "seed": 42,
  "on_error": "continue_independent",
  "defaults": {
    "table_layout": "columnar",
    "wire_precision": "exact"
  },
  "nodes": [
    {
      "id": "denmark",
      "op": "data.example",
      "params": { "dataset": "denmark" },
      "emit": false
    },
    {
      "id": "fit",
      "op": "estimate.multivariate.var",
      "params": { "data": "$denmark", "lags": 2 },
      "persist": "workspace.jld2#var2",
      "report": { "backend": "text", "repro": true },
      "emit": false
    },
    {
      "id": "irf_chol",
      "op": "irf",
      "params": { "handle": "$fit", "horizons": 12, "method": "cholesky" },
      "plot": { "out": "irf.svg", "theme": "default" },
      "emit": { "horizons": [0, 1, 4, 8, 12] }
    },
    {
      "id": "fevd_gen",
      "op": "fevd",
      "params": { "handle": "$fit", "horizons": 12, "generalized": true },
      "emit": { "horizons": [1, 4, 12] }
    },
    {
      "id": "fc",
      "op": "forecast.run",
      "params": { "handle": "$fit", "horizons": 8 },
      "report": "latex"
    }
  ]
}
```

Wave 1 runs `denmark`; Wave 2 runs `fit` and releases `$denmark` from the arena; Wave 3 fans out `irf_chol`, `fevd_gen`, and `fc` concurrently and releases `$fit` once all three finish. The Envelope v2 response sets `mode = "dag"`, `op = "run"`, `meta.waves = 3`, `meta.nodes_total = 5`, `reports["fit:text"]`, `reports["fc:latex"]`, `artifacts` (containing `workspace.jld2#var2` and `irf.svg`), and per-step records under `nodes`.

---

## [Async Jobs & Native Parameter Sweeps (`frdc job`, `frdc sweep`)](@id async-jobs-and-sweeps)

### Durable Async Job Lifecycle (`frdc job`)

Long-running MCMC, SMC, HANK, or sweep workloads execute asynchronously under Overwatch with zero polling and an async-only NDJSON write-ahead log (synchronous L1/L2 calls incur zero WAL disk I/O):

| Command | L0 Action | Behavior |
|---|---|---|
| `frdc job submit` | `submit` | Enqueue a detached async job into Overwatch's DRR queue; returns time-ordered `job_<hex_ms>_<hex_seq>`, `state`, `lane`, `queue_position`, and `next_action` |
| `frdc job status` | `status` | Inspect job metadata (`state`: `queued\|running\|succeeded\|failed\|cancelled`, timestamps, `exit_code`, `error_code`) in `< 1 ms` |
| `frdc job wait` | `wait` | Zero-polling event-driven wait across one or more `job_ids` with `--all` or `--any`, `--timeout-ms` (default `30000`), and optional `--emit-result` |
| `frdc job result` | `result` | Fetch completed Envelope v2 payload from memory or atomic `results/<job_id>.json` (`env/job-not-ready` if still running) |
| `frdc job cancel` | `cancel` | Cancel queued or running job (forwards `MSG_CANCEL_REQ` to the owning worker), append to WAL, and wake parked waiters immediately |
| `frdc job list` | `list` | List recent jobs (up to `1024` tracked) filtered by optional `--status`, `--agent-id`, and `--limit` |

- **Sync-to-Async Promotion (`--wait-ms` + `--async-fallback`)**: Any CLI command can pass `--wait-ms 5000 --async-fallback` (`FLAG_ASYNC_ALLOWED` + `deadline_ms`). Fast calls return inline Envelope v2 directly; if the request is still queued or running when `deadline_ms` elapses, Overwatch promotes it seamlessly to a detached async job, logs it to `journal.wal`, and returns `job_id` + `next_action` without interrupting the worker. Passing `--async` (`FLAG_DETACHED`) submits asynchronously immediately.
- **Durable NDJSON WAL & Crash Recovery**: Overwatch stores `journal.wal` and atomic `results/<job_id>.json` files (LRU-pruned to `<= 256 MiB` or `1 h`) under `FRDC_STATE_DIR` -> `$XDG_STATE_HOME/frdc/jobs` -> `$HOME/.local/state/frdc/jobs` (Windows `%LOCALAPPDATA%\frdc\jobs`). On restart, Overwatch replays `journal.wal` in `< 5 ms` and reconciles any orphaned `queued` or `running` job from a prior crashed broker to `state = "failed"`, `error_code = "env/broker-restarted"`.

### Native Parameter Sweeps (`frdc sweep`)

`frdc sweep` evaluates multi-point grids in a single call and returns one compact columnar summary table instead of N separate envelopes:

```bash
# General econometric op sweep (e.g. VAR lag selection grid)
frdc sweep --op estimate.multivariate.var \
  --base-params '{"data":":denmark"}' \
  --grid '{"lags":[1,2,3]}'

# Structural DSGE homotopy sweep reusing CompiledEconomy IR and committing one atomic bundle
frdc sweep --preset caldara_ez_rbc \
  --grid '{"beta":{"min":0.985,"max":0.995,"steps":4}}' \
  --grid-mode cartesian --homotopy true \
  --save-bundle sweep_out.jld2
```

- **Grid Generators (`--grid-mode`)**: `cartesian` (with boustrophedon snake ordering when `--homotopy true`), `zip`, or deterministic low-discrepancy `sobol` seeded by `--seed`. Numeric ranges also accept `{"min": a, "max": b, "steps": n}` objects.
- **Zero Redundant Compilation & Atomic Storage**: Structural sweeps compile the economy IR once through `GLOBAL_COMPILED_CACHE` and chain previous steady states as `initial_guess` when `--homotopy true`. General op sweeps load shared datasets once into `ObjectArena`. Passing `--save-bundle out.jld2` persists every point result under one exclusive file lock and one atomic rename via `save_bundle_batch!`.
- **Sharding & Bounds**: Honors `--max-points` (default `512`), `--shard auto|local|broker`, `--metrics` scalar dot-path extraction, pre-flight memory guardrails, and live `MSG_PROGRESS` streaming.

---

## [Composable Pillar-Scoped MCP Server (`frdc serve --mcp`)](@id mcp-server)

`frdc serve --mcp` implements the Model Context Protocol (`protocolVersion: "2024-11-05"`) over newline-delimited JSON-RPC `2.0` on stdio.

### Orthogonal Composition: `--mode` × `--pillars` × `--ops`

Tool exposure is controlled independently by topology (`--mode`) and domain visibility (the 12-bit `--pillars` bitmask; see [11-Pillar + Control Map](@ref pillar-map)). Seven control tools (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_schema`, `frdc_job`, `frdc_sweep`) keep discovery, DAGs, handles, async jobs, and sweeps first-class across every topology:

| `--mode` | `--pillars` | Exposed Tools | Catalog Composition |
|---|---|---:|---|
| `all` *(default)* | `all` *(default)* | **`18`** | `7` control (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_schema`, `frdc_job`, `frdc_sweep`) + `11` pillar routers (`frdc_core` .. `frdc_plotting`) |
| `all` | `structural` | **`6`** | `5` core control (`frdc_discover`, `frdc_run_dag`, `frdc_handle`, `frdc_job`, `frdc_sweep`) + `frdc_structural` |
| `all` | `multivariate,structural` | **`7`** | `5` core control + `frdc_multivariate` + `frdc_structural` |
| `minimal` | `all` or subset | **`6`** | `frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_job`, `frdc_sweep` (domain calls still enforced by `pillar_mask`) |
| `flat` | scoped subset / `--ops` | **`<= 64`** | `5` core control (`frdc_discover`, `frdc_run_dag`, `frdc_handle`, `frdc_job`, `frdc_sweep`) + direct non-`:control` `frdc_<op_id>` leaf tools (dots/hyphens replaced with `_`; e.g. `--pillars structural` exposes **`39`** = `5 + 34` tools). Exceeding `64` tools returns JSON-RPC `-32602` (`usage/mcp-flat-cap`) |

The `--ops` filter (used with `--mode flat`) accepts comma-separated exact IDs, dot prefixes (`estimate.multivariate`), or trailing wildcards (`structural.*`). Any attempt to invoke an operation outside the active 12-bit `--pillars` mask fails deterministically with `usage/pillar-denied` (exit `2`) in `frdc_exec`, pillar routers, `frdc_sweep`, and nested `frdc_run_dag` nodes.

### Multiplexed MCP Proxy v2 (`< 2 ms` Discovery, 128 Slots, Progress & `64 KiB` Auto-Spill)

In standalone builds, `bin/frdc serve --mcp` runs the native non-blocking C99 Multiplexed MCP Proxy v2 (`packaging/thin_wrapper/mcp_proxy.c`) backed directly by `FRDCACHE v3` and Overwatch `FRDIPC v3`:

1. **Zero-Julia Control Plane (`< 2 ms`)**: `initialize`, `notifications/initialized`, `ping`, `tools/list`, and `tools/call` for `frdc_discover` or `frdc_schema` (including full 3-depth lookup and BM25 search) execute entirely inside C99 with zero Julia startup.
2. **128-Slot Non-Blocking Multiplexing**: Up to **`128`** concurrent in-flight JSON-RPC `tools/call` requests stream concurrently over `FRDIPC v3` (`MSG_MCP_CALL` -> `MSG_MCP_RESULT`) to Overwatch (or fall back automatically to a lazy `frdc-engine serve --mcp` child when `--no-daemon` is set), allowing fast calls to return out-of-order ahead of heavy MCMC/DSGE jobs.
3. **Live Progress & Cancellation**:
   - `notifications/cancelled` with `params.requestId` forwards `MSG_CANCEL_REQ` immediately over `FRDIPC v3` for the matching slot's 64-bit `stream_id`, triggering cooperative cancellation on the worker's `CancellationToken`.
   - When a client passes `_meta.progressToken`, worker `MSG_PROGRESS` frames relay back as MCP `notifications/progress` notifications (throttled `>= 250 ms` per slot to avoid stdout flooding).
4. **Automatic `64 KiB` Context-Window Protection**: MCP compute calls default to `max_output_bytes = 65536` (`64 KiB`, overridable per call; `0` disables). Oversized tables spill atomically to `.frdc-spill/<agent_id>/` JLD2 handles while returning a compact summary table and spill artifact reference.

### Client Configuration Examples

Full 18-tool econometric workstation (default):

```json
{
  "mcpServers": {
    "friedman": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "all", "--pillars", "all"]
    }
  }
}
```

Focused 7-tool structural + empirical macro agent:

```json
{
  "mcpServers": {
    "friedman-macro": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "all", "--pillars", "multivariate,structural"]
    }
  }
}
```

Direct flat leaf tools for structural macro (`39` tools = `5` control + `34` structural leaf tools, well under the `64`-tool cap):

```json
{
  "mcpServers": {
    "friedman-structural-flat": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "flat", "--pillars", "structural"]
    }
  }
}
```
