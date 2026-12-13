# [Agent Contract](@id agent-contract)

This document specifies the normative machine interface for invoking `frdc` from shell scripts, LLM tool loops, and automated pipelines. All single-operation responses conform to `schema/envelope-v2.json` (JSON Schema Draft 2020-12).

---

## [Canonical CLI Grammar (Long-Only `--kebab-case`)](@id cli-grammar)

Every `frdc` invocation follows a single unambiguous grammar:

```text
frdc [global-flags] <op-path> [op-flags]
```

- **Operation Path (`1`–`3` tokens)**: Space-separated tokens matching the canonical dot-ID (`estimate multivariate var`) or the dot-ID directly (`estimate.multivariate.var`).
- **Zero Short Flags**: Single-letter flags (`-f`, `-v`, `-h`, `-p`, `-J`, etc.) are strictly forbidden and rejected deterministically with `usage/short-flag-unsupported` (exit `2`). Negative numeric literals (such as `-1.5` or `-.25`) are recognized as values, not short flags.
- **Canonical Long Flags**: Every parameter flag matches `^--[a-z][a-z0-9-]+$` and accepts `--flag value` or `--flag=value`. Boolean flags accept `--flag`, `--flag=true|false`, or `--no-<flag>`. Array parameters (`--cols`, `--select`, `--horizons`, etc.) accept comma-separated lists, repeated flags, or integer range syntax (`0:4:20`).
- **Positional Shorthands**: Only `frdc run <spec>` and `frdc schema <pillar|op>` accept positional shorthand; all other operations require explicit `--kebab-case` flags or `--params`.
- **Flag Precedence**: When an operation parameter shares a flag name with a global option (such as `irf --horizons` or `report.refs --format`), trailing flags after `<op-path>` bind to the operation parameter while leading flags before `<op-path>` bind to global output options.

### Global & Meta Flags

| Flag | Default | Values / Semantics |
|---|---|---|
| `--format` | `json` | `json`, `ndjson`, `csv`, `text`, `latex`, `html` |
| `--table-layout` | `columnar` | `columnar` (compact column arrays) or `rows` (2D row matrix) |
| `--detail` | `full` | `full` or `summary` (keeps head 5 + tail 5 rows when `> 10` rows) |
| `--select` | *(all)* | Comma-separated or repeated column projection names |
| `--horizons` | *(all)* | Integer list or `start:step:stop` range filtering `horizon` column |
| `--shocks` | *(all)* | Filter `shock` / `shock_name` column |
| `--vars` | *(all)* | Filter `variable` / `var` / `response` column |
| `--max-rows` | *(none)* | Hard row cap (`>= 0`); sets `truncated: true` when clipped |
| `--precision` | `exact` | `exact` (full IEEE-754) or decimal rounding `0..16` for wire JSON |
| `--seed` | `42` | Unsigned 64-bit integer seeding task-local `Random.Xoshiro` |
| `--save` | *(none)* | Persist returned handle to `file.jld2` or `workspace.jld2#key` |
| `--save-plot` | *(none)* | Export headless plot (`.svg`, `.png`, `.pdf`, `.html`) alongside result |
| `--plot-theme` | `default` | `default` or `dark` theme for `--save-plot` |
| `--log-level` | `warn` | `debug`, `info`, `warn`, `error` (logs go strictly to stderr) |
| `--view` | *(all)* | Select a single named table view from the returned object |
| `--params` | *(none)* | JSON object payload: inline `'{...}'`, file `@params.json`, or stdin `-` |
| `--no-daemon` | `false` | Bypass resident Overwatch supervisor and `frdc-engine` daemon for this invocation |
| `--no-overwatch` | `false` | Bypass C99 Overwatch supervisor (`FRDC_OVERWATCH=0`) and talk directly to single-process `frdc-engine` |
| `--unsafe-allow-heavy` | `false` | Bypass pre-flight memory guardrails and distributed worker budget checks |
| `--max-output-bytes` | *(none / `65536` MCP)* | Byte cap for inline JSON envelopes; oversized tabular responses spill atomically to `.frdc-spill/<agent_id>/` JLD2 (`0` disables) |
| `--agent-id` | `default` | Caller agent identity for DRR fair scheduling, per-agent quotas/budgets, and `.frdc-spill/<agent_id>/` isolation |
| `--wait-ms` | *(none)* | Maximum synchronous wait (ms) before promoting an in-flight call to an async job when `--async-fallback` is set |
| `--async` | `false` | Immediately submit as a detached async job (`FLAG_DETACHED`), returning `job_id`, `state`, and `next_action` |
| `--async-fallback` | `false` | Allow Overwatch to promote a slow call to an async job (`FLAG_ASYNC_ALLOWED`) if `--wait-ms` elapses |
| `--budget-wall-ms` | *(none)* | Wall-clock budget in milliseconds (per invocation and cumulative per `agent_id`); breach returns `env/budget-exceeded` |
| `--budget-ram-mb` | *(none)* | Resident memory budget in MiB; breach returns `env/budget-exceeded` |
| `--version` | — | Emit CLI, `MacroEconometricModels`, and Julia versions (`FRDCACHE v3` fast path) |
| `--help` | — | Delegate to progressive `schema` discovery |
| `--warranty` / `--conditions` | — | Emit `GPL-3.0-only` warranty and redistribution terms |

---

## `--params` JSON Schema Validation

Every operation accepts structured JSON parameters through `--params` using any of three input forms:

```bash
# Inline JSON object
frdc estimate multivariate var --params '{"data":":denmark","lags":2}'

# File payload
frdc estimate multivariate var --params @var_spec.json

# Standard input
echo '{"data":":denmark","lags":2}' | frdc estimate multivariate var --params -
```

- **Strict Draft 2020-12 Validation**: `frdc schema --op <id>` returns the exact JSON Schema (`$schema: "https://json-schema.org/draft/2020-12/schema"`, `additionalProperties: false`, `x-cli-flag` on every property).
- **Supported Parameter Types**: `string`, `int`, `float`, `bool`, `symbol`, `handle`, `path`, `json`, `array_string`, `array_float`, `array_int`.
- **Conflict Rejection**: Passing the same parameter in both `--params` and an explicit CLI flag throws `usage/conflicting-options` (exit `2`) with an RFC 6902 `remove` patch targeting `/params/<key>`.
- **Zero-Cost Discovery**: `frdc schema`, `frdc schema --pillar <p>`, `frdc schema --op <id>`, and `frdc schema --search <query> --limit N` execute directly in C99 against `FRDCACHE v3` without starting Julia.

---

## [Normative Envelope v2 (`schema/envelope-v2.json`)](@id envelope-v2)

Under default `--format json`, stdout emits **strictly one RFC-8259 JSON object**. Progress messages and warnings emitted via Julia's logging framework go strictly to stderr.

```json
{
  "schema_version": 2,
  "mode": "single",
  "status": "ok",
  "op": "estimate.multivariate.var",
  "meta": {
    "cli_version": "2.0.0",
    "mems_version": "2.1.0",
    "julia_version": "1.13.0",
    "request_id": "req-1",
    "elapsed_ms": 14.2,
    "seed": 42,
    "table_layout": "columnar",
    "detail": "full",
    "wire_precision": "exact",
    "repro_manifest": {
      "seed": 42,
      "rng_type": "Xoshiro",
      "n_threads": 4,
      "blas_threads": 1,
      "package_version": "2.1.0"
    }
  },
  "tables": [
    {
      "name": "result",
      "layout": "columnar",
      "schema": [
        { "name": "equation", "type": "string" },
        { "name": "term", "type": "string" },
        { "name": "estimate", "type": "float64" }
      ],
      "nrows_total": 36,
      "nrows_returned": 36,
      "truncated": false,
      "columns": {
        "equation": ["LRM", "LRM"],
        "term": ["const", "LRM.L1"],
        "estimate": [0.1428, 0.9103]
      }
    }
  ],
  "reports": {},
  "artifacts": [],
  "nodes": null,
  "warnings": [],
  "error": null
}
```

### Top-Level Contract Invariants

| Field | Single Mode (`mode = "single"`) | DAG Mode (`mode = "dag"`) |
|---|---|---|
| `schema_version` | Constant `2` | Constant `2` |
| `status` | `"ok"` or `"error"` | `"ok"`, `"partial"`, or `"error"` |
| `op` | Canonical dot-ID (e.g. `"irf"`) | `"run"` |
| `tables` | Extracted `TablePayload[]` | `[]` (per-node tables live under `nodes[id].tables`) |
| `reports` | `{"text"|"latex"|"html": "..."}` | Aggregated `{"<node_id>:<backend>": "..."}` |
| `artifacts` | Saved handles, plots, exports, spill archives | Flattened artifacts across all completed nodes |
| `nodes` | `null` | `{"<node_id>": DagNodeResult}` |
| `warnings` | Non-fatal diagnostic strings | Aggregated warnings across nodes |
| `error` | `null` on `"ok"`, `ErrorPayload` on `"error"` | `null` on `"ok"`, first failing `ErrorPayload` otherwise |

### Columnar Default, Slicing, Output Auto-Spill & Non-Finite Sentinels

- **Columnar Layout (Default)**: Each `TablePayload` emits `schema` (`float64`, `int64`, `bool`, `string`, `date`, `any`) plus `columns: {"col": [...]}`. Switch to row-major arrays (`rows: [[...]]`) with `--table-layout rows`.
- **Output Budget Auto-Spill (`--max-output-bytes`)**: When a successful tabular JSON envelope exceeds `max_output_bytes` (default `65536` bytes / `64 KiB` in MCP sessions; opt-in on CLI; `0` disables), `apply_output_budget_spill` persists the complete result atomically to a confined `.frdc-spill/<agent_id>/spill_*.jld2` archive, appends a `"spill"` `ArtifactPayload` with SHA-256 digest and byte size, truncates inline tables to a compact digest guaranteed to fit within budget, and attaches a narrowing warning (`--select`, `--max-rows`, `--horizons`).
- **Lossless Non-Finite Floats vs Missing Data**:
  - `NaN` serializes strictly as `"NaN"`.
  - `+Inf` serializes strictly as `"Inf"`.
  - `-Inf` serializes strictly as `"-Inf"`.
  - `missing` and `nothing` serialize strictly as JSON `null`.
  - Negative zero (`-0.0`) normalizes to `0.0`.
- **Wire Precision**: Full IEEE-754 precision (`wire_precision: "exact"`) is the default. Passing `--precision 4` rounds finite floats with `abs(x) < 1e15` to 4 decimal places on the wire while keeping persisted `.jld2` handles exact.
- **Alternative Output Formats**:
  - `--format ndjson`: Streams one JSON object per table row (injecting `"_table"` when multiple views are present).
  - `--format csv`: Pure-Base RFC-4180 CSV of the primary table (or 1-row `code,exit_code,message` on error).
  - `--format text|latex|html`: Returns `env.reports[format]` verbatim from `MacroEconometricModels.report()`.

---

## [Deterministic Exit Codes (`0`–`6`) & `MacroModelError` Mapping](@id exit-codes)

Every command exits with one of seven stable integer status classes:

| Exit Code | Namespace | Meaning |
|---:|---|---|
| `0` | — | Success (`status = "ok"`) |
| `1` | `internal/*` | Unexpected internal runtime exception |
| `2` | `usage/*` | CLI syntax error, short flag, invalid parameter/choice/type, unknown op, pillar denial, path confinement, DAG validation, DSL sandbox denial, or pre-flight resource guardrail (`usage/resource-limit-exceeded`) |
| `3` | `data/*` | Missing/unreadable file, non-`.jld2` handle extension, corrupt/tampered JLD2 archive, `DataValidationError`, or `SerializationError` |
| `4` | `spec/*` | Model specification error, dimension mismatch, incompatible handle type, unplottable target, or `SpecificationError` |
| `5` | `model/*` | Numerical/econometric failure during estimation or solving (`ConvergenceError`, `IdentificationError`, `SingularSystemError`, `DSGESolveError`, `StochasticSingularityError`) |
| `6` | `env/*` | Missing optional weak dependency (`NonlinearSolve`, `Ipopt`, `PATHSolver`, `XLSX`, `ZipFile`), `FRDIPC` framing/daemon error, cooperative cancellation (`env/cancelled`), Overwatch admission/RSS/budget/restart faults, or unsupported distributed extension |

### Overwatch, Guardrail, Budget & Distributed Error Codes

| `error.code` | Exit | `retryable` | Trigger & Agent Action |
|---|---:|---|---|
| `usage/resource-limit-exceeded` | `2` | `true` | Pre-flight memory guardrail or `--dist-workers` budget exceeded; apply RFC 6902 `suggested_patch` clamps, reduce `--dist-workers`, use `--parallel threads`, or pass `--unsafe-allow-heavy` |
| `env/queue-full` | `6` | `true` | Overwatch lane queue (`128/256/128`) or `64 MiB` pending buffer cap reached; back off or submit asynchronously via `frdc job submit` |
| `env/agent-quota-exceeded` | `6` | `true` | Caller `--agent-id` exceeded its `40%` shared queue cap under multi-agent contention; wait for in-flight jobs via `frdc job wait` |
| `env/memory-pressure` | `6` | `true` | Overwatch entered `T2`/`T3` real-RSS pressure and shed L2/L3 admissions; retry after pool trim or reduce workload size |
| `env/oom-killed` | `6` | `false` | Overwatch `T4` victim kill terminated a heavy L3 worker to protect host RAM (innocent L1/L2 siblings auto-requeue once); reduce draws/grids or run `--scout` first |
| `env/budget-exceeded` | `6` | `false` | Invocation or cumulative per-`agent_id` `--budget-wall-ms` or `--budget-ram-mb` cap exceeded; raise budget or use `--scout` / smaller grid |
| `env/broker-restarted` | `6` | `true` | Overwatch NDJSON WAL startup replay reconciled an orphaned queued/running async job from a prior crashed broker; re-submit the job cleanly |
| `env/distributed-unsupported` | `6` | `false` | `--parallel distributed` requested when `MacroEconometricModelsDistributedExt` is unavailable (e.g. MEMs `2.1.0`); use `--parallel threads` or upgrade MEMs to `2.1.1+` |

### Complete 1:1 `MacroEconometricModels.MacroModelError` Mapping

Every concrete subtype of `MacroEconometricModels.MacroModelError` (all 8 subtypes verified mechanically by Law C1) maps deterministically in `Friedman.map_exception`:

| Upstream Exception (`mems_exception`) | `error.code` | Exit | `retryable` | Automatic Self-Healing Guidance |
|---|---|---:|---|---|
| `DataValidationError` | `data/validation` | `3` | `false` | Extracts offending `columns` (`field`) and `n_missing` (`got`); suggests `data.dropna` or `data.fix` |
| `SerializationError` | `data/serialization` | `3` | `false` | Prompts JLD2 v2 format/integrity check or re-save (`data/integrity-failed` / `data/version-mismatch` on direct handle inspection) |
| `SpecificationError` | `spec/invalid` | `4` | `true` | Extracts `context` (`field`); prompts review of lag order, sample size, or parameter bounds |
| `ConvergenceError` | `model/convergence` | `5` | `true` | Reports `tol` (`expected`) and `residual`/`iters` (`got`); emits RFC 6902 patch doubling `/max_iter` when `max_iter > 0` |
| `IdentificationError` | `model/identification` | `5` | `true` | Reports `required_rank` vs achieved `rank`; prompts checking restrictions or instruments |
| `SingularSystemError` | `model/singular` | `5` | `true` | Extracts `collinear_vars` (`field`) and `cond` (`got`); prompts dropping collinear columns, reducing lags, or regularizing |
| `DSGESolveError` | `model/dsge-solve` | `5` | `true` | Prompts checking steady-state calibration, Blanchard–Kahn determinacy, or solver settings |
| `StochasticSingularityError` | `model/stochastic-singularity` | `5` | `false` | Prompts adding measurement error or matching observables to structural shock count |

---

## [Self-Healing RFC 6902 `suggested_patch`](@id self-healing-patches)

When `status = "error"`, `error` carries machine-actionable repair fields (`code`, `exit_code`, `message`, `retryable`, `mems_exception`, `field`, `expected`, `got`, `fix_hint`, `suggested_patch`, `schema_ref`). For correctable faults, `suggested_patch` is an [RFC 6902 JSON Patch](https://datatracker.ietf.org/doc/html/rfc6902) array (`add`, `remove`, `replace`) that an agent can apply directly to its parameter payload and retry:

```json
{
  "code": "usage/unknown-param",
  "exit_code": 2,
  "retryable": true,
  "message": "Unknown parameter 'lag' for operation 'estimate.multivariate.var'.",
  "field": "lag",
  "expected": "check_stability, cols, data, date_col, frequency, lags",
  "got": "lag",
  "fix_hint": "Did you mean 'lags'? Valid parameters: check_stability, cols, data, date_col, frequency, lags.",
  "suggested_patch": [
    { "op": "remove", "path": "/params/lag" },
    { "op": "add", "path": "/params/lags", "value": "2" }
  ],
  "schema_ref": "frdc schema --op estimate.multivariate.var"
}
```

Automatic patches are emitted across:
- **Unknown parameters** (`usage/unknown-param`): Levenshtein nearest-neighbor `remove` + `add`.
- **Missing required parameters** (`usage/missing-required`): `add` with type-appropriate placeholder.
- **Type mismatches** (`usage/invalid-type`): `replace` with typed placeholder.
- **Invalid enum choices & catalog names** (`usage/invalid-choice`, `usage/invalid-pillar`, `usage/unknown-preset`, `usage/unknown-solver`, `usage/unknown-estimator`, `usage/unknown-filter`): `replace` with Levenshtein nearest valid choice (plus targeted estimator option repairs such as `n_warmup` -> `burnin` for `hmc`/`nuts`, `n_particles` -> `n_smc` for `smc`, and `n_smc` -> `n_particles` for `dsge-var`).
- **`--params` vs CLI flag conflict** (`usage/conflicting-options`): `remove` on `/params/<key>`.
- **Pre-flight memory guardrail** (`usage/resource-limit-exceeded`): `replace` clamps on `/params/n_draws`, `/params/burnin`, `/params/n_boot`, `/params/horizons`, `/params/n_particles`, `/params/n_smc`, or grid dimensions sized to fit `max_op_memory_mb`.
- **Non-convergence** (`model/convergence`): `replace` on `/max_iter` with `2 * max_iter`.

---

## [Pure JLD2 v2 Handles & Workspace Bundles](@id jld2-handles)

`Friedman-cli` persists models, datasets, and post-estimation results strictly in `MacroEconometricModels` pure JLD2 v2 (`format_version = 2`) with embedded SHA-256 checksums and `ReproManifest` metadata. Any non-`.jld2` handle extension fails immediately with `data/unsupported-format` (exit `3`).

| Handle Reference Form | Backing Store | Behavior |
|---|---|---|
| `model.jld2` | Single-object JLD2 v2 file | Atomic temp-stage write + POSIX `rename(2)` / Win32 `MoveFileExW` under striped RWLock + OS sidecar lock |
| `workspace.jld2#var2` | Keyed workspace bundle | Zero-deserialization sibling copy on upsert and single-lock atomic multi-entry `save_bundle_batch!`; key matches `^[A-Za-z0-9_.-/]+$` without `..` |
| `$fit` | In-memory DAG `ObjectArena` | Zero-copy object reference within a `frdc run` pipeline (see [DAG Pipelines & MCP](@ref dag-and-mcp)) |

### Handle Lifecycle Operations (`:core` Pillar)

| Operation | Behavior |
|---|---|
| `handle.info --handle <ref>` | O(1) header, type, `format_version`, and SHA-256 inspection without deserializing arrays |
| `handle.keys --handle <bundle.jld2>` | O(1) sorted key listing for workspace bundles |
| `handle.show --handle <ref> [--view <v>]` | Load handle (with `--verify-integrity` default `true`) and extract tabular views |
| `handle.compare --handles a.jld2,b.jld2 [--metrics ...] [--view <v>]` | Load `>= 2` handles via `GLOBAL_CACHE` and emit one compact columnar comparison table (`metric`, `h1`, `h2`, ..., `delta_2_1`, `pct_diff_2_1`) |
| `handle.manifest --handle <ref>` | Extract embedded `ReproManifest` provenance record |
| `handle.diff-manifests --left <a> --right <b>` | Recursive field-level manifest comparison (`--include-timestamp` optional) |
| `handle.reproduce --handle <ref>` | Bypass RAM cache and re-verify disk SHA-256 payload integrity |
| `handle.export-script --handle <ref> [--out repro.jl]` | Emit a standalone Julia reproduction script |

### Workspace Path Confinement & Serialization Exclusions

- **Path Confinement (`FRDC_DATA_ROOT`)**: When `FRDC_DATA_ROOT` is set, every file read/write (including `.frdc-spill/<agent_id>/` archives and estimation checkpoints) resolves through `realpath` on the deepest existing ancestor; escaping via `..` or symlinks fails with `usage/path-denied` (exit `2`).
- **Non-Serializable Types**: Transient, closure-bearing, or pure-config types (`CompiledEconomy`, `LeontiefModel`, `GhoshModel`, `PlotOutput`, `PartitionedLikelihood`, declarative solver/estimator/filter structs such as `StickyInfo`, `DispersedInfo`, `HMC`, `NUTS`, nonlinear filters, and sub-block primitives such as `TwoStateEmployment` or sovereign cost/lender structs) fail cleanly with `data/not-serializable` (exit `3`) and an actionable `fix_hint` identifying the serializable parent object (e.g. persist `Economy`, `EndogenousPricingBlock`, or `IOData`, pass solver/estimator/filter options declaratively, or export `PlotOutput` via `plot`).

---

## [Direct `report()` & Headless `plot`](@id report-and-plot)

### Publication Reports & Citations (`:reporting` Pillar)

- **`report`**: Delegates directly to `MacroEconometricModels.with_display_backend` and `MacroEconometricModels.report(io, obj; ...)` across `text`, `latex`, and `html` backends, forwarding supported `--conf-level`, `--repro`, and `--max-rows` options via memoized `Base.kwarg_decl` introspection (unsupported options emit clean warnings rather than crashing).
- **`report.refs`**: Emits formatted citations (`text`, `bibtex`, `latex`, `html`) for either an estimated `--handle` or a method `--key` (e.g. `--key johansen`).

```bash
frdc report --handle workspace.jld2#var2 --backend latex --repro true --format latex
frdc --format text report refs --handle workspace.jld2#var2 --format bibtex
```

### Headless Visualization (`:plotting` Pillar)

- **`plot`**: Strictly headless rendering through `MacroEconometricModels.plot_result` and atomic `MacroEconometricModels.save_plot` to `.svg`, `.png`, `.pdf`, or `.html`.
  - Use `--describe` to inspect plottability, accepted keyword arguments, formats, themes (`default`, `dark`), and available `views` without writing files.
  - Use `--var-labels` to supply explicit variable labels (e.g. for `KalmanSmootherResult` state plots; auto-defaults when omitted, and also accepted inside `--batch` entries and DAG `plot` objects).
  - Use `--out <path>` for a single figure, `--batch '[...]'` to render multiple views/formats from one handle load, or global `--save-plot <path>` on any plottable command.
  - Every rendered plot returns a self-describing `ArtifactPayload` containing `kind = "plot"`, `format`, `path`, `mime_type`, `bytes`, `sha256`, PNG/SVG pixel `dimensions_px`, and structured figure panel metadata (`title`, `subtitle`, `n_panels`, `panels`, plus `var_labels` when applicable).
