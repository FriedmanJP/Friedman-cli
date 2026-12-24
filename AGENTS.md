# AGENTS.md — Friedman-cli (`frdc`)

Dual agent contract: **Part 1** operates `frdc` v2.1.0 (`MacroEconometricModels.jl` `=2.2.0`); **Part 2** develops this repo.

## Part 1 — Operating `frdc` as an Agent

### Invocation Grammar & Discovery
- **Form**: `frdc [leading global flags] <op (1..3 tokens|dot-ID)> [--kebab val|--flag=val|--params '{...}'|@file|-] [trailing globals]`.
- **Long-only**: Short flags (`-f`) fail (`usage/short-flag-unsupported`, exit `2`); negative numbers (`-1`, `-.5`) are valid; bools support `--no-<flag>`.
- **Shadowing & Aliases**: Trailing op flags shadow globals (`--vars`, `--horizons`, `--view`, `--seed`, `--shocks`, `--agent-id`, `--max-rows`, `--format`, `--conditions`, `--params`, `--save`, `--budget-wall-ms`, `--budget-ram-mb`). Put colliding globals **before** op or use 7 aliases anywhere (`--out-format`, `--slice-{horizons,shocks,vars,view,max-rows}`, `--caller-agent-id`).
- **Contracts**: Same key in `--params` + CLI fails (`usage/conflicting-options` + RFC 6902 patch); regressions require `--depvar`; frequentist reg/VAR/LP coef tables default to `95%` (`--conf-level` overrides), macro/spectral/Bayesian `68%`, did/rdd/micro `90%`; VAR/LP IRF reports use 0-based `h=0..H-1`; numeric bounds throw `usage/out-of-range`.
- **6 positionals only**: `run <spec>`, `schema [<pillar>|<op>]`, `job.{status,result,cancel} <id>`, `job.wait <id>...`.
- **Discovery (`< 10 ms` CLI / `< 1 ms` MCP & `--version`)**: `frdc schema` -> `--search "<kw>"` (SQLite+FTS5) -> `--op <id>` (`structural.preset --list`, `plot --describe`); offline `skill install|print`; MCP `frdc://docs/*` & `frdc://schema/{op_id}`. Never dump all 461 schemas.

### JLD2 v2 Handles & Confinement
- `m.jld2` (single handle; rejects `#key`), `ws.jld2#key` (bundle; requires `#key`, list via `handle.keys`), `$step_id` / `$step_id.field` (DAG arena).
- 23 built-in datasets use `:` on `--data`/`--handle` (`:denmark`, `:stackloss`, `:grunfeld`, `:mpdta`, `:mp_shocks`, `:gnp_hamilton`, `:nile`, `:pwt`, `:wiot`, `:ddcg`, `:fred_md`, `:fred_qd`, `:mroz`, `:bea_io`, `:wiod_mrio`, `:us_nsa`, `:frb_daily`, `:head_start_rd`, `:us_counties`, `:nls_wages`, etc.; `data.example --list`); bare only on `--dataset`.
- `FRDC_DATA_ROOT` confines all paths including `--params @file` (`realpath`, relative to caller CWD); escapes throw `usage/path-denied` (exit `2`).

### Top-10 Footguns
| # | Trap | Fix |
|:---|:---|:---|
| 1 | Op flag shadows global (13 flags: `--vars`, `--horizons`, `--view`, `--seed`, `--format`, etc.) | Put global **before** op or use `--out-format`, `--slice-*`, `--caller-agent-id` |
| 2 | JSON int array for `array_string` (`policy_shocks: [1]`) | Pass strings `["1"]` in JSON or `--policy-shocks 1` on CLI |
| 3 | Missing `:` on `:example` or adding `:` on `data.example` | `--data :denmark` on compute ops; `data.example --dataset denmark` |
| 4 | Mixing single `.jld2` & `#key`, or saving non-serializable types | Separate single & bundle files; never `--save` `LeontiefModel`/`GhoshModel`/`CompiledEconomy` |
| 5 | `--select` fails on multi-table envelopes | Pair `--view <name> --select <cols>` |
| 6 | Structural param spelling, `E_expect`, or `Presets.*` SAM blocks | Presets use ASCII kwargs; `E_expect` is JSON-only (`𝔼[...]` in `.jl`); 8 SAM blocks are bare in DSL |
| 7 | Estimator option traps | `HMC`/`NUTS`=`burnin`, `SMC`=`n_smc`, `SMC2`=`n_smc`+`n_particles`, `DSGEVAR`=`n_particles`, `tpf`=`--measurement-error` |
| 8 | Heavy SMC/MCMC or `--parallel distributed` without gate check | Run `structural.estimate --scout` first; `distributed` needs `>= 32 GiB` RAM (or `FRDC_WORKER_MEM_BUDGET_MB >= 750*N`) |
| 9 | Silent `sweep` exit `0` when grid points fail | Check 0-based `tables[0].columns.status` (`"ok"` vs `"error"`) and `warnings[]` |
| 10 | MCP `64 KiB` auto-spill truncates inline tables | Narrow via `select`/`max_rows`/`slice_*`, set `max_output_bytes: 0`, or read spill `.jld2` via `handle.show` |

### RFC 6902 Self-Heal Loop
Parse Envelope v2 stdout (`schema_version == 2`). If `status == "error"` and `error.retryable`: apply canonical `/params/...` `error.suggested_patch` (`add`/`replace`/`remove`) or consult `error.expected` & `error.schema_ref` (`frdc schema --op <id>` / `frdc://schema/<id>`), then retry (max 2x).

Pointers: [docs/src/quickref.md](docs/src/quickref.md) | [skills/friedman-cli/SKILL.md](skills/friedman-cli/SKILL.md).

## Part 2 — Developing `Friedman-cli`

### Constitutional Laws (C1–C6) — See [docs/clirule.md](docs/clirule.md)
- **C1**: Pin `MacroEconometricModels = "=2.2.0"` (`const MEM`); 100% live `upstream_fn`/`kwarg_decl` parity; all 8 `MacroModelError` subtypes mapped in `map_exception`.
- **C2**: 1–3 kebab dot-IDs, long-only `--kebab-case`, Draft 2020-12 schemas (`additionalProperties = false`), handlers `(params::Dict{Symbol,Any}, ctx::ExecutionContext)`.
- **C3**: Request state in `ExecutionContext` (`Base.ScopedValues`); zero `redirect_std*`, `Random.seed!`, runtime `ENV` writes, `threadid()`, `@eval`/`Core.eval`, bare `error`/`@assert`, or unlocked globals (`invokelatest` only in `src/engine/distributed_burst.jl`). Caps: **`<= 800 LOC`** (`src/`/`test/`), **`<= 750 LOC`** (`docs/`).
- **C4**: Direct `MEM.report()`, columnar `Tables.jl` (`"NaN"`/`"Inf"`/`"-Inf"` vs `null`), headless `plot_result`/`save_plot` only.
- **C5**: Exactly **4** non-stdlib `[deps]` (`MacroEconometricModels`, `JLD2`, `JSON3`, `Tables`) — **zero `Distributed`**, **zero MKL** (`[FFTW] provider = "fftw"`). Exact **5-line `GPL-3.0-only` header** + blank line on every `.jl`. Zero banned legacy tokens.
- **C6**: Zero mocks (real MEMs fixtures), no early `return` in `@testset`, zero-drift docs generator, 2-phase docs linter, 25-task eval.

### Verification Commands (Run Sequentially)
```bash
# 1. ParallelTestRunner suites (add --jobs=1 if RAM-constrained)
julia --startup-file=no --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--lint"])'
julia --startup-file=no --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--unit"])'
julia --startup-file=no --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--contracts"])'
julia --startup-file=no --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--concurrency"])'

# 2. Docs generator drift check, 2-phase linter, Documenter build & eval
julia --startup-file=no --project=. docs/generate_reference.jl --check
julia --startup-file=no --project=. docs/lint_docs.jl
julia --startup-file=no --project=docs docs/make.jl
julia --startup-file=no --project=. docs/lint_docs.jl --check-build
julia --startup-file=no --project=. docs/eval/run_doc_eval.jl

# 3. C99 thin wrapper strict + ASan/UBSan build & C99 eval smoke
julia --startup-file=no --project=. tools/build_thin_wrapper.jl --strict --sanitize --output-dir build/asan-wrapper
julia --startup-file=no --project=. docs/eval/run_doc_eval.jl --c99-bin build/asan-wrapper/bin/frdc
```
