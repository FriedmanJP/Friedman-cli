---
page_id: quickref
tier: core
pillars: [all]
live_cmd: "frdc schema"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/quickref.md"
---

# Agent Quickref

Single-page operational cheat sheet for LLM agents invoking `frdc` v2.1.2 (`MacroEconometricModels.jl` `=2.2.3`). For full normative rules, see [Agent Contract](https://api.friedman.jp/Friedman-cli/stable/agent-contract.md); for full catalogs, see [Presets, Blocks & Datasets](https://api.friedman.jp/Friedman-cli/stable/reference/presets-and-datasets.md) and [Error Codes & Environment Variables](https://api.friedman.jp/Friedman-cli/stable/reference/errors-and-env.md).

## Invocation Grammar

```text
frdc [leading-global-flags] <op-path> [op-flags | --params '{...}'|@file|-] [trailing-global-flags]
```

- **Operation path**: `1`–`3` space-separated tokens (`estimate multivariate var`) or dot-ID (`estimate.multivariate.var`).
- **Long-only `--kebab-case`**: Zero single-letter short flags (`-f`, `-v`, `-h` -> exit `2`, `usage/short-flag-unsupported`). Negative numbers (`-1`, `-.25`) are parsed as values.
- **Shadowing & collision-free aliases**: Trailing flags after `<op-path>` bind to the operation; **place colliding global flags BEFORE `<op-path>`** (13 shadowed: `--vars` 31, `--horizons` 27, `--view` 4, `--seed` 2, `--shocks` 2, `--agent-id` 2, `--max-rows` 2, `--format`, `--conditions`, `--params`, `--save`, `--budget-wall-ms`, `--budget-ram-mb`), or use the **7 aliases** anywhere: `--out-format`, `--slice-horizons`, `--slice-shocks`, `--slice-vars`, `--slice-view`, `--slice-max-rows`, `--caller-agent-id`.
- **Positional shorthands (6 ops ONLY)**: `run <spec>`, `schema [<pillar>|<op>]`, `job status <id>`, `job result <id>`, `job cancel <id>`, `job wait <id1> [<id2>...]`. All other positionals fail (`usage/unexpected-positional`).
- **Boolean & array flags**: Booleans accept `--flag`, `--flag=true|false`, `--no-<flag>`. Arrays accept CSV (`a,b`), repeated flags, or ranges (`0:4:20`). Passing the same key in both `--params` and a CLI flag throws `usage/conflicting-options`.
- **Offline Skill & MCP Resources (`< 10 ms` C99 CLI / `< 1 ms` MCP)**: Run `frdc skill install [--agent generic|claude|codex|antigravity|cursor] [--target <dir>] [--force]` (or `frdc --format text skill print`) with zero repo checkout; `frdc serve --mcp` delivers `InitializeResult.instructions` plus zero-Julia `resources/read` for `frdc://docs/{quickref,footguns,recipes,skill}` and `frdc://schema/{op_id}`.

## Global & Meta Flags

| Category | Flags & Defaults |
|:---|:---|
| **Output & Slicing** | `--format`/`--out-format json\|ndjson\|csv\|text\|latex\|html` (`FRDC_FORMAT`, def `json`); `--table-layout columnar\|rows`; `--detail full\|summary`; `--view`/`--slice-view`; `--select`; `--horizons`/`--slice-horizons`; `--shocks`/`--slice-shocks`; `--vars`/`--slice-vars`; `--max-rows`/`--slice-max-rows`; `--precision exact\|0..16`; `--max-output-bytes` (CLI unlim., MCP `65536`). JSON non-finite floats -> `null` + `nonfinite` map (`_nonfinite` in NDJSON). CIs: reg/VAR/LP `95%`, macro/spectral/Bayes/`MSModel` `68%`, did/rdd/micro `90%`. IRF: VAR/truth `0..H-1` vs LP `0..H`; `--ci-method` fails closed. |
| **Storage, Plot & Seed** | `--save <file.jld2\|ws.jld2#key>`; `--save-plot <out.svg\|png\|pdf\|html>`; `--plot-theme default\|dark` (`default`); `--seed <u64>` (`42`); `--params '{...}'\|@file\|-`; `--log-level debug\|info\|warn\|error` (`warn`, stderr only) |
| **Async, Agent & Budget** | `--agent-id`/`--caller-agent-id <id>` (`default`); `--async` (detached job); `--async-fallback` + `--wait-ms <ms>` (sync-to-async promotion); `--budget-wall-ms <ms>`; `--budget-ram-mb <MiB>` |
| **Runtime & Safety** | `--no-daemon`; `--no-overwatch` *(C99 binary ONLY; sets `FRDC_OVERWATCH=0`)*; `--unsafe-allow-heavy` (bypass memory/distributed guardrails) |
| **Meta** | `--version`, `--help` *(0-Julia C99)*; `--warranty`, `--conditions` *(invoke Julia; `--conditions` shadowed by `forecast.conditional`)* |

## Handle & Dataset URI Rules

| Form | Backing Store | Rule / Example |
|:---|:---|:---|
| `model.jld2` | Single-object JLD2 v2 | Atomic write + SHA-256 + `ReproManifest`; non-`.jld2` fails (`data/unsupported-format`) |
| `ws.jld2#key` | Keyed workspace bundle | Key `^[A-Za-z0-9_.-/]+$` (no `..`); keep single files and bundles separate; list via `handle.keys` |
| `$step_id` / `$step_id.field` | In-memory DAG `ObjectArena` | Zero-copy reference inside `frdc run` pipelines (auto ref-counted eviction) |
| `:example` | 23 built-in datasets | Colon prefix required in `--data`/`--handle` (`data.*`/`io.*` accept `--data` alias for `--handle`; `:denmark`, `:mpdta`, `:bea_io`, `:wiod_mrio`, `:us_nsa`; `data.example --list`); bare name ONLY in `data.example --dataset denmark` |

## 5 Golden Copy-Paste Recipes

```bash
# 1. Zero-Julia progressive discovery
frdc schema
frdc schema --search "local projection"
frdc schema --op estimate.multivariate.var

# 2. VAR(2) + shadowed leading --horizons slice on IRF + headless SVG plot
frdc estimate multivariate var --data :denmark --cols LRM,LRY,IBO,IDE --lags 2 --save ws.jld2#var2
frdc --horizons 0,1,4,8,12 irf --handle ws.jld2#var2 --horizons 20 --method cholesky --save ws.jld2#irf --save-plot irf.svg

# 3. Staggered Difference-in-Differences (Callaway-Sant'Anna)
frdc estimate regression did --data :mpdta --outcome lemp --treatment first_treat --method callaway_santanna --save did.jld2

# 4. Structural preset + solve + determinacy check
frdc structural preset --name woodford_2003 --save wf.jld2
frdc structural solve --handle wf.jld2 --save wf_sol.jld2

# 5. Single-shot zero-copy DAG (VAR -> parallel IRF + Forecast)
frdc run '{"schema_version":2,"seed":42,"nodes":[{"id":"fit","op":"estimate.multivariate.var","params":{"data":":denmark","cols":["LRM","LRY","IBO","IDE"],"lags":2},"persist":"ws.jld2#var2","emit":false},{"id":"irf","op":"irf","params":{"handle":"$fit","horizons":20,"method":"cholesky"},"plot":"irf.svg","emit":{"horizons":[0,1,4,8,12]}},{"id":"fc","op":"forecast.run","params":{"handle":"$fit","horizons":8},"report":"latex"}]}'
```

## Exit Codes (`0..6` + `130`)

| Exit | Namespace | Meaning & Action |
|:---|:---|:---|
| `0` | — | Success (`status="ok"`) or `--async` accepted (for `sweep`, ALSO check `columns.status`!) |
| `1` | `internal/*` | Unexpected internal runtime error |
| `2` | `usage/*` | CLI syntax, short flag, invalid param/type/choice, pillar denial, path confinement, DSL sandbox, resource guardrail |
| `3` | `data/*` | Missing file, non-`.jld2`, bundle mismatch, non-serializable type, `DataValidationError`, `SerializationError` |
| `4` | `spec/*` | Specification error, dimension mismatch, wrong handle type (`SpecificationError`) |
| `5` | `model/*` | Numerical/econometric failure (`ConvergenceError`, `IdentificationError`, `SingularSystemError`, `DSGESolveError`, `StochasticSingularityError`) |
| `6` | `env/*` | Missing optional dep, IPC/Overwatch unavailable, queue/quota/RSS/OOM/budget rejection, `env/cancelled`, unsupported distributed ext |
| `130` | — | C99 `SIGINT`/signal termination (Envelope v2 `env/cancelled` uses exit `6`) |

## Top-16 Footguns (Ultra-Dense Summary)

Full code-grounded explanations and RFC 6902 recovery playbooks live in [Footguns & Automated Recovery](https://api.friedman.jp/Friedman-cli/stable/footguns-and-recovery.md).

1. **Global flag shadowing**: Put colliding global flags (`--horizons`, `--format`, `--agent-id`, `--conditions`) BEFORE `<op-path>`, or use collision-free aliases (`--out-format`, `--slice-*`, `--caller-agent-id`) anywhere. Cross-section/panel regressions require explicit `--depvar`.
2. **`:array_string` rejects JSON ints**: Pass `{"policy_shocks": ["1"]}`, never `[1]`.
3. **Unicode vs ASCII param names** (`ρ` vs `rho`): Presets take **ASCII** kwargs (inspect via `structural.preset --list` with `--overrides`; DGPs via `data.simulate --list` with `--dgp-params`); custom `@model` DSL may use Unicode (`ρ`). Inspect live IR via `handle.show --view parameters`.
4. **JSON vs `.jl` DSL syntax**: `E_expect(...)` is JSON-only (use `𝔼[...]` in `.jl` DSL); call the 8 SAM blocks bare at top level, never under `Presets.*`.
5. **`:example` colon rule**: Use `:denmark` in `--data`/`--handle`; bare `denmark` ONLY in `data.example --dataset`.
6. **Single `.jld2` vs bundle `#key`**: Never mix single-object files and `#key` bundles in the same file.
7. **Non-serializable types**: `CompiledEconomy`, `PlotOutput` cannot be `--save`d (`LeontiefModel`/`GhoshModel` ARE serializable in `v2.2.2+`); use `$step` in a DAG or export plots.
8. **`--select` needs `--view` on multi-table outputs**: Pair `--view <name> --select <cols>` to avoid `usage/unknown-column`. Check `plot --describe` (`supported_kwargs`, `supported_flags`, `views`) before passing `--var-labels` or `--view`.
9. **Structural handle types**: `Economy` != `EstimationProblem` != `BayesianDSGE` != solution handle (`spec/wrong-handle-type`).
10. **Estimator option names**: `hmc`/`nuts` use `burnin` (not `n_warmup`); `smc` uses `n_smc` (not `n_particles`); `dsge-var` uses `n_particles`; `tpf` requires `--measurement-error`.
11. **Skip `--scout` at your own cost**: Always pilot Bayesian estimation with `--scout` before full SMC/MCMC.
12. **`--parallel distributed` 32 GiB RAM gate**: Keep default `--parallel auto` on `< 32 GiB` hosts unless setting `FRDC_WORKER_MEM_BUDGET_MB` or `--unsafe-allow-heavy`.
13. **Avoid sequential CLI chains**: Use `frdc run` DAG for pipelines and `frdc sweep` for grids; note `--save-bundle` disables `--shard broker`.
14. **`FRDC_DATA_ROOT` & 64 KiB MCP spill**: Keep all paths (including `--params @file`) inside `FRDC_DATA_ROOT`; spill `.jld2` archives (including table-only fallback spills) are readable via `handle.show`/`data.export`, or narrow MCP responses.
15. **Never guess op IDs or short flags**: Verify via `frdc schema --search` (e.g. `estimate.regression.reg`, `forecast.run`, `test.pesaran-cips`); Overwatch is required for `job.*`.
16. **Silent `sweep` exit-0 trap**: `frdc sweep` exits `0` even if 100% of grid points error—always check 0-based `tables[0].columns.status` and `warnings[]`.
