---
page_id: orchestration
tier: core
pillars: [control, multivariate, structural]
live_cmd: "frdc schema --pillar control"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/orchestration.md"
---

# Orchestration: DAGs, Async Jobs, Sweeps & MCP

`Friedman-cli` exposes five execution patterns so agents minimize shell round trips, avoid disk thrash, and protect context windows.

## Execution Pattern Decision Tree

| Workload | Use | Why |
|:---|:---|:---|
| 1 fast/standard op (`< 5 s`) | Single CLI call (`frdc <op> ...`) | Lowest overhead; direct Envelope v2 |
| Multi-step dependent pipeline (`>= 2` ops, fan-out IRFs/forecasts/plots/reports) | **`frdc run`** (DAG v2) | Zero-copy `ObjectArena` (`$step`), automatic parallel waves, `emit: false` hides intermediates, 1 envelope |
| Parameter grid across 1 preset, DSL, handle, or op | **`frdc sweep`** | Reuses `CompiledEconomy` IR cache (64-entry LRU), homotopy snake warm-start, 1 compact table + 1 atomic bundle |
| Long-running MCMC/SMC/HANK/sweep (`> 10 s`) or concurrent agent batch | **`frdc job.*`** / `--async` / `--async-fallback` | Zero-polling `job wait --all\|--any`, durable NDJSON WAL, per-agent wall/RAM budgets (requires Overwatch) |
| Interactive LLM tool loop (Claude/Cursor/Codex/custom agent) | **`frdc serve --mcp`** | `< 1 ms` in-process MCP discovery, 128 concurrent slots, `_meta.progressToken`, `notifications/cancelled`, 64 KiB auto-spill |

## Single-Shot Parallel DAG v2 (`frdc run`)

Submit an entire pipeline as one [dag-v2.json](https://api.friedman.jp/Friedman-cli/stable/schema/dag-v2.json) object via positional shorthand or `--spec`:

```bash
frdc run @pipeline.json           # Confined JSON file (subject to FRDC_DATA_ROOT)
frdc run --spec '{...}'           # Inline JSON DAG specification
cat pipeline.json | frdc run -    # Standard input
```

### DAG v2 Schema

| Top-Level Field | Type / Values | Default | Semantics |
|:---|:---|:---|:---|
| `schema_version` | `2` *(const)* | *(required)* | Normative DAG v2 schema version (`dag_version: 2` also accepted) |
| `seed` | `integer \| null` | `42` | Root RNG seed; each node gets `Xoshiro(hash(seed, hash(node_id)))` |
| `on_error` | `"fail_fast" \| "continue_independent"` | `"fail_fast"` | Cross-branch failure policy (CLI override: `--on-error`) |
| `defaults` | `DagDefaults` | *(optional)* | Inherited `table_layout`, `detail`, `wire_precision`, `format` |
| `nodes` | `DagNode[]` (`1 <= len <= 500`) | *(required)* | Pipeline steps; hard guardrail cap `max_nodes <= 500` (`usage/resource-limit-exceeded`) |

| Node Field | Required | Semantics |
|:---|:---|:---|
| `id` | Yes | Unique dot-free ID (`^[A-Za-z][A-Za-z0-9_-]*$`), referenced downstream as `"$id"` or `"$id.field"` |
| `op` | Yes | Canonical dot-ID of any enabled operation (subject to active 12-bit `--pillars` mask) |
| `params` | No (`{}`) | Parameter object; `"$step_id"` resolves zero-copy handle from `ObjectArena`; `"$step_id.field"` extracts scalar/array fields |
| `depends_on` | No (`[]`) | Explicit ordering edges beyond implicit `"$step_id"` refs |
| `emit` | No (`true`) | `false` suppresses intermediate tables; or `{view, select, horizons, shocks, vars, max_rows >= 0, detail, table_layout}` |
| `persist` | No (`null`) | Explicit JLD2 v2 target (`file.jld2` or `workspace.jld2#key`); no implicit temp files |
| `plot` | No (`null`) | Path string or `{out|path, theme, var, shock, vars, var_labels, view, width, height, dpi, title}` |
| `report` | No (`null`) | `true`, `"text"\|"latex"\|"html"`, or `{backend, conf_level, repro, max_rows}` |

### Execution Guarantees

1. **Static Pre-Flight Validation (`validate_dag`)**: Checks schema, unique IDs (`usage/dag-duplicate-id`), op existence (`usage/unknown-op`), pillar permissions (`usage/pillar-denied`), `$step` targets (`usage/dag-ref`), `persist` path confinement (`usage/path-denied`), `nodes <= 500`, and acyclicity via Kahn's sort (`usage/dag-cycle`) before executing any node.
2. **Parallel Wave Fan-Out & Zero-Copy `ObjectArena`**: Independent nodes in the same topological wave run concurrently under the thread-budget scheduler. Each node's Julia object enters `ObjectArena` with reference count equal to its exact consumer count and is evicted immediately via `arena_release!` once consumers finish or skip.
3. **Bit-Identical Seeding & Error Policies**: Per-node `Xoshiro(hash(dag_seed, hash(node_id)))` guarantees identical outputs across 1-thread and multi-thread runs. `fail_fast` cancels remaining waves immediately; `continue_independent` skips only transitive dependents of the failed node and returns `status = "partial"`.

```json
{
  "schema_version": 2,
  "seed": 42,
  "on_error": "continue_independent",
  "nodes": [
    {"id": "fit", "op": "estimate.multivariate.var", "params": {"data": ":denmark", "cols": ["LRM", "LRY", "IBO", "IDE"], "lags": 2}, "persist": "ws.jld2#var2", "emit": false},
    {"id": "irf", "op": "irf", "params": {"handle": "$fit", "horizons": 20, "method": "cholesky"}, "plot": {"out": "irf.svg", "theme": "default"}, "emit": {"horizons": [0, 1, 4, 8, 12]}},
    {"id": "fc", "op": "forecast.run", "params": {"handle": "$fit", "horizons": 8}, "report": "latex"}
  ]
}
```

## Async `job.*` WAL Queue (`frdc job`)

Long-running MCMC, SMC, HANK, or sweep jobs execute asynchronously under Overwatch with zero-polling waits and an async-only NDJSON WAL (synchronous L1/L2 calls perform zero WAL disk I/O).

| Command | Positional Shorthand | Behavior |
|:---|:---|:---|
| `job.submit` | C99-only `-- <argv>` | Enqueue detached job into Overwatch DRR queue; returns `job_<hex_ms>_<hex_seq>`, `state`, `lane`, `queue_position`, `next_action` |
| `job.status` | `frdc job status <id>` | Inspect `state` (`queued\|running\|succeeded\|failed\|cancelled`), timestamps, `exit_code`, `error_code` (`< 1 ms`) |
| `job.wait` | `frdc job wait <id1> [<id2>...]` | Zero-polling barrier with `--all` or `--any`, `--timeout-ms` (`30000`), and optional `--emit-result` |
| `job.result` | `frdc job result <id>` | Fetch completed Envelope v2 from RAM or atomic `results/<job_id>.json` (`env/job-not-ready` if unfinished) |
| `job.cancel` | `frdc job cancel <id>` | Cancel queued/running job (`MSG_CANCEL_REQ` to worker; Envelope v2 `env/cancelled` exit `6`, C99 `SIGINT` `130`), log to WAL, wake waiters |
| `job.list` | — | List recent jobs (up to `1024` tracked) filtered by `--status`, `--agent-id`, `--limit` |

- **Overwatch Required**: `job.*` requires a live C99 Overwatch supervisor. Running against `--no-overwatch` or a standalone Julia daemon returns `env/overwatch-required` (exit `6`).
- **Portable vs C99-only `job submit`**:
  - **Portable** (works in C99 CLI, Julia source shim, and MCP `frdc_job`): `frdc job submit --op estimate.multivariate.bvar --params '{"data":":denmark","lags":2,"n_draws":2000}' --save bvar.jld2`
  - **C99-only shorthand**: `frdc job submit -- estimate multivariate bvar --data :denmark --lags 2 --n-draws 2000 --save bvar.jld2`
- **Inline Async Flags**: Pass `--async` on any command to submit detached immediately, or `--async-fallback --wait-ms 5000` so fast calls return inline while slow calls promote seamlessly to a WAL-backed async job after `5000 ms` without interrupting the worker.
- **WAL, Structured Status & Crash Recovery**: Overwatch persists `journal.wal` and atomic `results/<job_id>.json` (`<= 256 MiB` / `1 h` LRU retention; `256 KiB` inline result cap) under `FRDC_STATE_DIR` (default `$XDG_STATE_HOME/frdc/jobs` or `$HOME/.local/state/frdc/jobs`; Windows `%LOCALAPPDATA%\frdc\jobs`). On restart, WAL replay reconciles orphaned `queued`/`running` jobs to `state = "failed"`, `error_code = "env/broker-restarted"`. `frdc daemon status` emits structured multi-table views (`summary`, `workers`, `queues`, `scheduler`, plus `cache`/`compute_dedup` when present; zero stringified `Dict(...)` cells), and Overwatch detaches from transient caller CWDs on startup.

## Homotopy Parameter Sweeps (`frdc sweep`)

`frdc sweep` evaluates multi-point grids in one call and returns one compact columnar table instead of N envelopes:

- **Targets**: Structural (`--preset`, `--dsl`, or `--handle`, reusing `GLOBAL_COMPILED_CACHE` 64-entry LRU IR cache) OR general op (`--op <dot.id>` + `--base-params '{...}'`, loading shared datasets once in `ObjectArena`).
- **Grid Expansion (`--grid-mode`)**:
  - `cartesian` (default): Full product; traverses in **boustrophedon snake order** when `--homotopy true` (chains steady states as warm starts in structural mode; snake-order traversal only in `--op` mode).
  - `zip`: Element-wise pairing across equal-length parameter lists.
  - `halton`: Cranley–Patterson randomly shifted Halton low-discrepancy sequence on the first 25 primes seeded by `--seed` (`sobol` accepted as legacy alias).
  - Numeric ranges accept explicit arrays (`[0.7, 0.8, 0.9]`) or range objects (`{"min": 0.7, "max": 0.9, "steps": 3}`). Default cap: `--max-points 512`.
- **Sharding (`--shard auto|local|broker`)**: `auto` currently runs locally. `--shard broker` distributes general `--op` sweep points across Overwatch workers ONLY when `--save-bundle` is **omitted**; passing `--save-bundle out.jld2` (for atomic single-lock `save_bundle_batch!`) or using structural mode emits a warning and runs locally.
- **CRITICAL Silent Exit-0 Trap**: `frdc sweep` returns exit `0` and envelope `status = "ok"` even if **100% of grid points fail** (for example, invalid preset kwargs or solver divergence). Agents MUST inspect 0-based `tables[0].columns.status` (`"ok"` vs `"error"`) and `warnings[]` (`"point i: ..."`), never exit code alone!

## Multiplexed Pillar-Scoped MCP Server (`frdc serve --mcp`)

`frdc serve --mcp` serves Model Context Protocol **`protocolVersion: "2024-11-05"`** over newline-delimited JSON-RPC 2.0 on stdio. In standalone C99 builds (`bin/frdc`), `mcp_proxy.c` loads `FRDCACHE v3` and `share/frdc/frdc_search.sqlite` once at proxy start and answers `initialize`, `ping`, `tools/list`, `resources/list`, `resources/templates/list`, `resources/read`, `frdc_discover`, and `frdc_schema` (progressive operation schema discovery with optional pillar mask filter, mirroring `frdc_discover`) in `< 2 ms` in-process with zero Julia spawn, multiplexing up to **`128`** concurrent out-of-order `tools/call` streams over `FRDIPC v3` to Overwatch.

### Orthogonal Mode × Pillar Tool Exposure

| `--mode` | `--pillars` | Tool Count | Exposed Tools |
|:---|:---|:---|:---|
| `all` *(default)* | `all` *(default)* | **`18`** | `7` control (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_schema`, `frdc_job`, `frdc_sweep`) + `11` pillar routers (`frdc_core`..`frdc_plotting`) |
| `all` | Scoped `k < 11` pillars | **`5 + k`** | `5` control (omits `frdc_exec`, `frdc_schema`) + `k` pillar routers (e.g., `multivariate,structural` = **`7`** tools) |
| `minimal` | `all` or subset | **`6`** | `frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_job`, `frdc_sweep` (enforces active `pillar_mask`) |
| `flat` | Subset / `--ops` | **`<= 64`** | `5` control + direct leaf `frdc_<op_id_underscored>` tools (`--pillars structural` = `43` tools). Exceeding `64` returns JSON-RPC `-32602` in C99 MCP (`usage/mcp-flat-cap`, Envelope v2 exit `2` in Julia CLI) |

### Self-Teaching Instructions & MCP Resources

`frdc serve --mcp` teaches connecting LLM clients automatically with zero Julia startup (`< 1 ms` in-process from embedded `FRDCACHE v3` in C99; identical payloads in pure-Julia `serve_mcp`):

- **`InitializeResult.instructions`**: Every `initialize` response emits a compact (`<= 350 tok`) bootstrap card under top-level `instructions` (progressive discovery, JLD2 v2 handle/bundle rules, `:example` colon rule, top footguns, and RFC 6902 self-heal) alongside `capabilities.resources = {"subscribe": false, "listChanged": false}`.
- **`resources/list`**: Exposes four lowered `text/markdown` operational docs (stripped of Documenter `@id`/`@ref`/`@raw` syntax):

| URI | MIME Type | Contents |
|:---|:---|:---|
| `frdc://docs/quickref` | `text/markdown` | Invocation grammar, global flags, JLD2 handles, golden recipes, exits, Top-16 footguns |
| `frdc://docs/footguns` | `text/markdown` | Top-16 LLM agent footguns and RFC 6902 self-heal recovery matrix |
| `frdc://docs/recipes` | `text/markdown` | Verified copy-paste CLI, DAG, sweep, async job, and MCP recipes across all 11 pillars |
| `frdc://docs/skill` | `text/markdown` | Portable `agentskills.io` `SKILL.md` operational playbook for driving `frdc` |

- **`resources/templates/list`**: Exposes `frdc://schema/{op_id}` (`application/json`), making every canonical `ErrorPayload.schema_ref` live-dereferenceable via `resources/read` (enforcing the session `--pillars` mask) with full Draft 2020-12 `json_schema` and `cli_flags`.
- **`resources/read`**: Returns `{"contents": [{"uri": ..., "mimeType": ..., "text": ...}]}` for any `frdc://docs/*` URI or permitted `frdc://schema/<op_id>`. Unknown URIs or unregistered `op_id`s return JSON-RPC error **`-32002`** (`Resource not found`); schemas outside `--pillars` return **`-32602`**; missing or non-string `params.uri` returns **`-32602`**.

### Progress, Cancellation, Detached Calls & Precedence

- **Progress & Cancellation**: Passing `_meta.progressToken` streams worker `MSG_PROGRESS` frames as MCP `notifications/progress` (throttled `>= 250 ms` per slot). Sending `notifications/cancelled` with `params.requestId` forwards `MSG_CANCEL_REQ` immediately to cancel the worker's `CancellationToken`.
- **Detached MCP Calls**: Passing `_meta.detached: true` submits the tool call as a detached Overwatch async job returning `job_id` immediately (poll/wait via `frdc_job`).
- **Runtime Option Precedence & Narrowing**:
  - `cwd`: Proxy process `getcwd()` (never `cd()` inside workers).
  - `data_root`: `FRDC_DATA_ROOT` environment variable forwarded per call over `FRDIPC v3`.
  - `agent_id`: `args.agent_id` / `args.caller_agent_id` > `FRDC_AGENT_ID` > `initialize.params.clientInfo.name` > `"default"`.
  - `max_output_bytes`: `args.max_output_bytes` > session flag > `FRDC_MAX_OUTPUT_BYTES` > **`65536`** (`0` disables auto-spill). Both single-op and DAG spills (including table-only fallback spills) are readable via `frdc_handle` (`handle.show`/`data.export`).
  - **Inline narrowing args**: `frdc_exec` and pillar routers accept `format`/`out_format`, `table_layout`, `detail`, `precision`, `view`/`slice_view`, `select`, `horizons`/`slice_horizons`, `shocks`/`slice_shocks`, `vars`/`slice_vars`, and `max_rows`/`slice_max_rows`.

### Client JSON Templates

```json
{
  "mcpServers": {
    "friedman-minimal": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "minimal"],
      "env": {"FRDC_DATA_ROOT": "/path/to/workspace", "FRDC_MAX_OUTPUT_BYTES": "65536"}
    },
    "friedman-macro": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "all", "--pillars", "multivariate,structural"],
      "env": {"FRDC_DATA_ROOT": "/path/to/workspace"}
    },
    "friedman-structural-flat": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "flat", "--pillars", "structural"]
    }
  }
}
```
