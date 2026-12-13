# [DAG Pipelines & MCP](@id dag-and-mcp)

`Friedman-cli` provides two first-class orchestration interfaces designed to eliminate multi-turn shell round trips and context bloat: single-shot parallel JSON DAG execution (`frdc run`) and a composable pillar-scoped MCP server (`frdc serve --mcp`).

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

## [Composable Pillar-Scoped MCP Server (`frdc serve --mcp`)](@id mcp-server)

`frdc serve --mcp` implements the Model Context Protocol (`protocolVersion: "2024-11-05"`) over newline-delimited JSON-RPC `2.0` on stdio.

### Orthogonal Composition: `--mode` × `--pillars` × `--ops`

Tool exposure is controlled independently by topology (`--mode`) and domain visibility (the 12-bit `--pillars` bitmask; see [11-Pillar + Control Map](@ref pillar-map)):

| `--mode` | `--pillars` | Exposed Tools | Catalog Composition |
|---|---|---:|---|
| `all` *(default)* | `all` *(default)* | **`16`** | `5` control (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_schema`) + `11` pillar routers (`frdc_core` .. `frdc_plotting`) |
| `all` | `structural` | **`4`** | `3` control (`frdc_discover`, `frdc_run_dag`, `frdc_handle`) + `frdc_structural` |
| `all` | `multivariate,structural` | **`5`** | `3` control + `frdc_multivariate` + `frdc_structural` |
| `minimal` | `all` or subset | **`4`** | `frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle` (domain calls still enforced by `pillar_mask`) |
| `flat` | scoped subset / `--ops` | **`<= 64`** | `3` control (`frdc_discover`, `frdc_run_dag`, `frdc_handle`) + direct `frdc_<op_id>` leaf tools (dots/hyphens replaced with `_`; e.g. `--pillars structural` exposes `37 = 3 + 34` tools). Exceeding `64` tools returns JSON-RPC `-32602` (`usage/mcp-flat-cap`) |

The `--ops` filter (used with `--mode flat`) accepts comma-separated exact IDs, dot prefixes (`estimate.multivariate`), or trailing wildcards (`structural.*`). Any attempt to invoke an operation outside the active 12-bit `--pillars` mask fails deterministically with `usage/pillar-denied` (exit `2`) in both `frdc_exec` / pillar routers and nested `frdc_run_dag` nodes.

### `< 2 ms` C99 Discovery & Concurrent Multiplexing

In standalone builds, `bin/frdc serve --mcp` runs the native C99 proxy (`packaging/thin_wrapper/mcp_proxy.c`) backed directly by `FRDCACHE v3`:

1. **Zero-Julia Control Plane (`< 2 ms`)**: `initialize`, `notifications/initialized`, `ping`, `tools/list`, and `tools/call` for `frdc_discover` or `frdc_schema` (including full 3-depth lookup and BM25 search) execute entirely inside C99 with zero Julia startup (`5.44 ms` median end-to-end cold spawn + `initialize` + `tools/list`).
2. **Resident Compute Forwarding (`FRDIPC v2`)**: Compute `tools/call` requests (`frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_<pillar>`, or flat leaf tools) forward over `FRDIPC v2` (`MSG_MCP_CALL` -> `MSG_MCP_RESULT`) to the resident `frdc-engine` daemon, falling back automatically to a lazy `frdc-engine serve --mcp` child process if `--no-daemon` is set or the daemon is disabled.
3. **Concurrent JSON-RPC Multiplexing & Cancellation**: Inside `src/engine/mcp.jl`, each `tools/call` spawns concurrently on `Threads.@spawn` while outbound responses synchronize through a `Base.Lockable` writer, allowing fast calls to complete out-of-order ahead of long-running MCMC or DSGE jobs. Sending `notifications/cancelled` with `params.requestId` triggers cooperative cancellation on the matching in-flight `CancellationToken`.

### Client Configuration Examples

Full 16-tool econometric workstation (default):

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

Focused 5-tool structural + empirical macro agent:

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

Direct flat leaf tools for structural macro (`37` tools = `3` control + `34` structural leaf tools, well under the `64`-tool cap):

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
