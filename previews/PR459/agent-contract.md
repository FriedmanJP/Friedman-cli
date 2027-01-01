---
page_id: agent-contract
tier: core
pillars: [core, reporting, plotting, control]
live_cmd: "frdc schema --op handle.info"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/agent-contract.md"
---

# Agent Contract

Normative machine interface for invoking `frdc` v2.1.2 from scripts, LLM tool loops, and multi-agent pipelines. Responses conform to [envelope-v2.json](https://api.friedman.jp/Friedman-cli/stable/schema/envelope-v2.json) (Draft 2020-12).

## Normative CLI Grammar

```text
frdc [leading-global-flags] <op-path> [op-flags | --params <payload>] [trailing-global-flags]
```

- **Operation Path (`1`–`3` tokens)**: Space-separated tokens (`estimate multivariate var`) or dot-ID (`estimate.multivariate.var`).
- **Long-Only `--kebab-case`**: Flags match `^--[a-z][a-z0-9-]+$` (`--flag val` or `--flag=val`). All single-letter short flags (`-f`, `-v`, `-h`, etc.) fail immediately with `usage/short-flag-unsupported` (exit `2`). **Negative numbers** (`-1`, `-.25`) parse as values, not short flags.
- **Booleans & Arrays**: Booleans accept `--flag`, `--flag=true|false`, `--no-<flag>`. Arrays accept CSV (`a,b`), repeated flags, or ranges (`a:b`, `a:step:b`).
- **Leading Global vs Trailing Op Shadowing**: Trailing flags after `<op-path>` bind to the operation; **leading flags before `<op-path>` bind to global options**:
  - **13 shadowed global flags** (`--vars` 31 ops, `--horizons` 27, `--view` 4, `--seed` 2 [`data.impute`, `data.impute-multiple`], `--shocks` 2 [`estimate.multivariate.lp-multi`, `identify.proxy`], `--agent-id` 2 [`job.submit`, `job.list`], `--max-rows` 2 [`plot`, `report`], `--format` [`report.refs`], `--conditions` [`forecast.conditional`], `--params`/`--save`/`--budget-wall-ms`/`--budget-ram-mb` [`job.submit`]). Example: `frdc --horizons 0,1,4,8,12 irf --handle m.jld2 --horizons 20`, `frdc --format text report refs --key johansen --format bibtex`.
  - **7 collision-free global aliases** (valid leading OR trailing, never shadowed): `--out-format` (`--format`), `--slice-horizons` (`--horizons`), `--slice-shocks` (`--shocks`), `--slice-vars` (`--vars`), `--slice-view` (`--view`), `--slice-max-rows` (`--max-rows`), `--caller-agent-id` (`--agent-id`).
- **All 6 Positional Shorthands** (all other positionals fail with `usage/unexpected-positional`, exit `2`):
  1. `frdc run <spec>` (`@file.json`, inline JSON, or `-`)
  2. `frdc schema [<pillar>|<op-tokens>]`
  3. `frdc job status <job_id>`
  4. `frdc job result <job_id>`
  5. `frdc job cancel <job_id>`
  6. `frdc job wait <job_id1> [<job_id2>...]`
- **`--params`, Alias, Bounds & Conflict**: Inline JSON, `@params.json` (relative to caller CWD, `FRDC_DATA_ROOT`-confined), or stdin `-`. The `81` `data.*`/`io.*` ops alias `--data` to `--handle` (both -> `usage/conflicting-options`). Draft 2020-12 (`additionalProperties: false`, `x-cli-flag`, numeric bounds -> `usage/out-of-range`) across 12 types (`string`, `int`, `float`, `bool`, `symbol`, `handle`, `handle_or_json`, `path`, `json`, `array_string`, `array_float`, `array_int`). Regressions require `--depvar`. Duplicate key in `--params` + CLI throws `usage/conflicting-options` (exit `2`) with RFC 6902 `remove` on `/params/<key>`.

### Global (26 + 7 Collision-Free Aliases) & Meta (4) Flags

| Flag | Default | Semantics |
|:---|:---|:---|
| `--format` / `--out-format` | `json` | `json`, `ndjson`, `csv`, `text`, `latex`, `html` |
| `--table-layout` | `columnar` | `columnar` (`columns: {...}`) or `rows` (2D row array) |
| `--detail` | `full` | `full` or `summary` (head 5 + tail 5 when `> 10` rows & `--max-rows` unset) |
| `--view` / `--slice-view` | *(all)* | Select one named table view |
| `--select` | *(all)* | Project column names (pair with `--view` on multi-table ops) |
| `--horizons` / `--slice-horizons` | *(all)* | Filter `horizon` column (CSV, repeated, or `a:step:b`) |
| `--shocks` / `--slice-shocks` | *(all)* | Filter `shock` / `shock_name` column |
| `--vars` / `--slice-vars` | *(all)* | Filter `variable` / `var` / `response` column |
| `--max-rows` / `--slice-max-rows` | *(none)* | Hard row cap (`>= 0`); sets `truncated: true` |
| `--precision` | `exact` | `exact` (IEEE-754) or decimal rounding `0..16` for wire JSON |
| `--seed` | `42` | `UInt64` seeding task-local `Random.Xoshiro` |
| `--save` | *(none)* | Persist handle atomically to `file.jld2` or `ws.jld2#key` |
| `--save-plot` | *(none)* | Export headless plot (`.svg`, `.png`, `.pdf`, `.html`) |
| `--plot-theme` | `default` | `default` or `dark` for `--save-plot` |
| `--log-level` | `warn` | `debug`, `info`, `warn`, `error` (strictly stderr) |
| `--params` | *(none)* | JSON object payload (`'{...}'`, `@file.json`, `-`) |
| `--max-output-bytes` | *(none / `65536` MCP)* | Inline JSON byte cap; oversized tables spill to `.frdc-spill/<agent>/` (`0` disables) |
| `--agent-id` / `--caller-agent-id` | `default` | Agent identity for DRR scheduling, quotas, budgets & spill isolation |
| `--wait-ms` | *(none)* | Sync wait ceiling (ms) before async promotion with `--async-fallback` |
| `--async` | `false` | Submit detached async job immediately (`FLAG_DETACHED`) |
| `--async-fallback` | `false` | Promote slow call to async job (`FLAG_ASYNC_ALLOWED`) after `--wait-ms` |
| `--budget-wall-ms` | *(none)* | Per-call and cumulative agent wall-time cap (ms; `env/budget-exceeded`) |
| `--budget-ram-mb` | *(none)* | Resident RAM cap (MiB; `env/budget-exceeded`) |
| `--no-daemon` | `false` | Bypass Overwatch and `frdc-engine` daemon |
| `--no-overwatch` | `false` | **C99 binary ONLY**: sets `FRDC_OVERWATCH=0` and strips flag before Julia |
| `--unsafe-allow-heavy` | `false` | Bypass pre-flight memory and `--parallel distributed` guardrails |
| `--version` / `--help` / `--warranty` / `--conditions` | — | Meta flags: **only** `--version` (`< 1 ms`, skips pack load) and `--help` (`< 10 ms` from `FRDCACHE v3`) are 0-Julia C99; `--warranty` and `--conditions` invoke Julia |

> **C99-only note**: `--no-overwatch` and `frdc job submit -- <op> <flags>` exist ONLY in compiled C99 `bin/frdc`. In dev/source shims, export `FRDC_OVERWATCH=0` and use portable `frdc job submit --op <id> --params '{...}'`.

## Envelope v2 (`schema_version = 2`)

Under `--format json`, stdout emits **one RFC-8259 JSON object** (`additionalProperties: false`):

```json
{
  "schema_version": 2, "mode": "single", "status": "ok", "op": "estimate.multivariate.var",
  "meta": {"cli_version": "2.1.2", "mems_version": "2.2.3", "julia_version": "1.13.6", "request_id": "req-1", "elapsed_ms": 14.2, "seed": 42, "table_layout": "columnar", "detail": "full", "wire_precision": "exact", "repro_manifest": {"seed": 42, "rng_type": "Xoshiro", "n_threads": 4, "blas_threads": 1, "package_version": "2.2.3"}},
  "tables": [{"name": "result", "layout": "columnar", "schema": [{"name": "term", "type": "string"}, {"name": "estimate", "type": "float64"}], "nrows_total": 36, "nrows_returned": 36, "truncated": false, "columns": {"term": ["const"], "estimate": [0.1428]}}],
  "reports": {}, "artifacts": [], "nodes": null, "warnings": [], "error": null
}
```

| Field | `mode = "single"` | `mode = "dag"` |
|:---|:---|:---|
| `status` | `"ok"` \| `"error"` | `"ok"` \| `"partial"` \| `"error"` |
| `op` | Canonical dot-ID (e.g., `"irf"`) | `"run"` |
| `tables` | `TablePayload[]` | `[]` (per-step tables under `nodes[id].tables`) |
| `reports` | `{"text"\|"latex"\|"html": "..."}` | `{"<node_id>:<backend>": "..."}` |
| `artifacts` | `ArtifactPayload[]` (`kind` in `data\|model\|result\|bundle\|plot\|report\|export\|spill`, `format`, `path`, `bytes`, `sha256`) | Flattened across completed nodes |
| `nodes` | `null` | `{"<node_id>": DagNodeResult}` |
| `warnings` / `error` | Non-fatal strings / `null` or `ErrorPayload` | Aggregated warnings / first failing `ErrorPayload` |

### Formats, Non-Finite Sentinels & Spill Protocol

- **Columnar & metadata**: `schema` (`float64`, `int64`, `bool`, `string`, `date`, `any`) + `columns` (`--table-layout rows` for 2D arrays), plus optional `conf_level`, `band_type` (`"uniform"`/`"pointwise"`), `crit_value`, `nonfinite`. Tests attach `meta.test_metadata` (`h0`, `h1`, `cv_method`, `pvalue_method`, `nobs`, `lags`, `trend`; `ADF`/`PP`: `"mackinnon1996+cheung_lai1995"`).
- **Non-finite floats**: In JSON arrays & NDJSON cells, `NaN`/`±Inf` serialize as RFC 8259 **`null`** (`missing`/`nothing` -> `null`, `-0.0` -> `0.0`), with `"nonfinite": {"col": {"0": "NaN"|"Inf"|"-Inf"}}` (NDJSON: `"_nonfinite": {"col": "..."}`).
- **Formats, views & CIs**: `json`, `ndjson` (`"_table"` if multi), `csv` (needs `--view` if multi), `text`/`latex`/`html` (`MEM.report()`; default `FRDC_FORMAT`). `@warn` (incl. `cond(X) > 1e7` & `omitted`) routes to `warnings[]` (empty stderr). Default CIs: freq reg/VAR/LP `95%` (`--conf-level`), macro/spectral/Bayes/`MSModel` `68%`, causal/micro `90%`. `MSModel` emits 6 views (`result`, `transition`, `regime_dynamics`, `fit`, `smoothed_probs`, `filtered_probs`). `DIDResult` adds `overall`/`group_time_att`, `--cband false` (pointwise JSON), CS `--aggregate simple|group|calendar|all` (point-only; `null` SEs), and `MEM v2.2.3` omitted-horizon `NaN`s (`null`+`nonfinite`). `irf`/`fevd`/`hd`/`forecast.run` validate `--ci-method` fail-closed; IRF is `0..H-1` (VAR/truth) vs `0..H` (LP).
- **Slicing & precision**: `--view`, `--select` (with `--view`), `--horizons`, `--shocks`, `--vars`, `--detail`, `--max-rows`, `--precision` (`|x| < 1e15`; `.jld2` exact).
- **Spill (`--max-output-bytes`)**: On `format=json` (`status="ok"`, CLI unlim., MCP `65536` B, `0` off), writes `.frdc-spill/<agent>/spill_*.jld2` (`handle.show`/`data.export`), appends `ArtifactPayload(kind="spill")`, shrinks rows `(100..3)` -> `spill_summary` -> `[]`.

## Exit Codes (`0..6`, `130`), `ErrorPayload` & RFC 6902 Self-Heal

Strictly exit codes **`0..6`** plus **`130`** (**no exit code `7`**). Full auto-generated catalog: [Error Codes & Environment Variables](https://api.friedman.jp/Friedman-cli/stable/reference/errors-and-env.md).

| Exit | Namespace | Scope |
|:---|:---|:---|
| `0` | — | Success (`status = "ok"`) or `--async` accepted |
| `1` | `internal/*` | Unexpected internal runtime error |
| `2` | `usage/*` | Syntax, short flag, param/type/choice/bounds, pillar denial, path confinement, DAG/DSL sandbox, guardrails |
| `3` | `data/*` | Missing file, non-`.jld2`, corrupt archive, bundle mismatch, non-serializable, `DataValidationError`, `SerializationError` |
| `4` | `spec/*` | Specification, dimension mismatch, wrong handle type, unplottable target (`SpecificationError`) |
| `5` | `model/*` | Solver/estimation failure (`ConvergenceError`, `IdentificationError`, `SingularSystemError`, `DSGESolveError`, `StochasticSingularityError`) |
| `6` | `env/*` | Missing optional dep, SQLite search library/DB errors, IPC/Overwatch unavailable, queue/quota/RSS/OOM/budget rejection, `env/cancelled`, unsupported distributed ext |
| `130` | — | C99 `SIGINT`/signal termination (Envelope v2 `env/cancelled` uses exit `6`) |

### `MacroModelError` 1:1 Mapping (8 Subtypes)

| `mems_exception` | `error.code` (Exit) | `retryable` / `fixable_by_args` | Automated Guidance |
|:---|:---|:---|:---|
| `DataValidationError` | `data/validation` (`3`) | `false` / `true` | Extracts `columns` (`field`), `n_missing` (`got`); run `data.dropna`/`data.fix` |
| `SerializationError` | `data/serialization` (`3`) | `false` / `true` | Verify JLD2 v2 integrity (`handle.info`) or re-save |
| `SpecificationError` | `spec/invalid` (`4`) | `false` / `true` | Extracts `context`; inspect lags, sample size, or bounds |
| `ConvergenceError` | `model/convergence` (`5`) | `false` / `true` | Reports `tol` vs `residual`/`iters`; emits RFC 6902 `"add"` patch (`2000` floor when `max_iter <= 1000`, else `2x`) targeting `/params/solver_opts/max_iter` on `structural.solve` or `/params/max_iter` if present (else `null`) |
| `IdentificationError` | `model/identification` (`5`) | `false` / `true` | Reports `required_rank` vs `rank`; revise restrictions/instruments |
| `SingularSystemError` | `model/singular` (`5`) | `false` / `true` | Lists `collinear_vars` & `cond` (including pre-fit equilibrated `cond(X) > 1e7`); drop collinear cols or cut lags |
| `DSGESolveError` | `model/dsge-solve` (`5`) | `false` / `true` | Check steady state, Blanchard–Kahn determinacy, or solver opts |
| `StochasticSingularityError` | `model/stochastic-singularity` (`5`) | `false` / `true` | Add `--measurement-error` or match observables to shock count |

### `ErrorPayload`, Canonical `schema_ref` & RFC 6902 Loop

`error` carries `{code, exit_code, retryable, fixable_by_args, message, mems_exception?, field?, expected?, got?, fix_hint?, suggested_patch?, schema_ref?}`:

- **1:1 `error_policy` (Julia & C99)**: `retryable=true` strictly for transient `env/*` (excl. `unsupported-platform`, `missing-binary`, `permission-denied`). `fixable_by_args=true` for `usage/*`, `spec/*`, `model/*`, `data/*` (excl. `corrupt-handle`, `integrity-failed`, `io-error`), and `env/{budget-exceeded,timeout}`.
- **Canonical `schema_ref`**: All `schema_ref` values use `"frdc://schema/<op_id>"` (`resources/read` or `frdc schema --op <op_id>`).
- **RFC 6902 `suggested_patch`**: `add`/`remove`/`replace`/`move` (`from`+`path`) targeting `/params/...` (or unknown-op `/op` aliases like `estimate.regression.ols`->`reg`, `test.dm`->`diebold-mariano`) for typos, missing params, bad choices/bounds, option traps (`n_warmup`->`burnin`, `n_particles`<->`n_smc`), conflicts, `ConvergenceError`, and memory clamps.
- **Self-heal loop**: On `fixable_by_args`, apply `suggested_patch` (or check `schema_ref`) and retry (max 2x). Retry unchanged only if `retryable`.

## JLD2 v2 Handles, Bundles & `FRDC_DATA_ROOT`

Persistence uses strictly `MacroEconometricModels` pure JLD2 v2 (`format_version = 2`, SHA-256 + `ReproManifest`; [MEMs core API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/)). Non-`.jld2` fails with `data/unsupported-format` (exit `3`).

| Form | Store | Contract |
|:---|:---|:---|
| `model.jld2` | Single JLD2 v2 | Atomic temp-stage + `rename(2)`/`MoveFileExW` under striped RWLock + OS sidecar lock |
| `ws.jld2#key` | Keyed bundle | Key `^[A-Za-z0-9_.-/]+$` (no `..`); single file rejects `#key` (`data/not-a-bundle`); bundle requires `#key` (`data/bundle-key-required`) |
| `$step_id` | DAG `ObjectArena` | Zero-copy ref-counted in-memory handle (`$step_id.field` for scalar/array fields) |
| `:example` | 23 datasets | Colon prefix in `--data`/`--handle` (20 TOMLs; `data.example --list`); bare name ONLY in `data.example --dataset` |

The 8 `core` ops (`handle.{info,keys,show,compare,manifest,diff-manifests,reproduce,export-script}`) verify and export handles. Standalone bundles stamp `share/frdc/build_info.json` (`cli_version`, `cli_git_sha`, `mems_version`, `mems_tree_sha1`, `julia_version`) and normalize `"unknown"` `package_version` headers (keeping `MEM.load_model(..., verify_integrity=true)` compatible).

- **`FRDC_DATA_ROOT`**: Confines every read, `--params @file` (relative to caller CWD), `--save`, `--save-plot`, checkpoint, spill, and DAG `@file` via `realpath` on deepest existing ancestor (`usage/path-denied`, exit `2`).
- **Non-serializable types**: `CompiledEconomy`, `PlotOutput`, `PartitionedLikelihood`, solver/estimator/filter config structs, and sub-block primitives (`TwoStateEmployment`, sovereign cost/lender structs) fail with `data/not-serializable` (exit `3`); persist parent `Economy`, use DAG `$step_id`, or export via `plot --out`. (`LeontiefModel` and `GhoshModel` are JLD2 v2-serializable in `MEM v2.2.2+`.)

## Direct `report`, Headless `plot` & `GPL-3.0-only` Note

- **`reporting`** ([MEMs reporting API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/reporting/)): `report --handle <ref> --backend text|latex|html [--conf-level] [--repro] [--max-rows]`; `report.refs` emits `text`/`bibtex`/`latex`/`html` (put global `--format text` before `report refs --format bibtex`).
- **`plotting`** ([MEMs plotting API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/plotting/)): Headless `.svg`/`.png`/`.pdf`/`.html` via `plot --out`, `--batch` (accepts string or integer `var`/`shock`), `--alpha` (exclusive of `--conf-level`), or `--save-plot`. `plot --describe` reports `supported_kwargs`, `supported_flags`, and AST-extracted `views` across all `348` `plot_result` dispatches (`NowcastDFM`: `overview`, `heatmap`, `contributions`; `NowcastBVAR`/`NowcastBridge`: `overview`, `heatmap`) without writing. `--var-labels` accepts ordered lists/CSV or JSON rename maps `{"LRM":"Log Real Money"}` on supported types (check `plot --describe`). Returns `ArtifactPayload(kind="plot")` with `dimensions_px` and panel metadata.
- **`GPL-3.0-only` standalone note**: `LocalPreferences.toml` pins `[FFTW] provider = "fftw"` (zero MKL). `Ipopt` and `PATHSolver` are **excluded** from standalone bundles and appear solely as upstream optional-dependency error pass-throughs (`env/missing-optional-dep`, exit `6`) in custom source environments.
