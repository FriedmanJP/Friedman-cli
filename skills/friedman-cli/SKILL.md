---
name: friedman-cli
description: "Operate Friedman-cli (frdc v2.1.2) over MacroEconometricModels.jl v2.2.3 for econometrics, data cleaning/imputation, VAR/BVAR/SVAR/LP/IRF, regression/panel/DiD, unit-root/cointegration, IO/BF, structural DSGE/HANK/sovereign/RI/SAM, counterfactuals, DAGs, sweeps, jobs, plots, reports, and MCP."
license: GPL-3.0-only
---

# Friedman-cli (`frdc`) Agent Skill

Drive `frdc` **v2.1.2** (`MacroEconometricModels.jl` `=2.2.3`) via Envelope v2 JSON (`null` + `nonfinite`), `< 10 ms` C99 / `< 2 ms` MCP SQLite+FTS5 discovery, and RFC 6902 self-healing.

## 1. Invocation Grammar & Handle Rules

- **Form**: `frdc [leading globals] <op (1..3 tokens|dot-ID)> [--kebab val|--flag=val|--params '{...}'|@file|-] [trailing globals]`.
- **Long-only**: Short flags fail (`usage/short-flag-unsupported`, exit `2`); negative numbers (`-1`, `-.5`) valid; bools support `--no-<flag>`.
- **Shadowing & Aliases**: Trailing op flags shadow globals (13: `--vars`, `--horizons`, `--view`, `--seed`, `--shocks`, `--agent-id`, `--max-rows`, `--format`, `--conditions`, `--params`, `--save`, `--budget-wall-ms`, `--budget-ram-mb`). Put colliding globals **before** op or use 7 aliases anywhere (`--out-format`, `--slice-{horizons,shocks,vars,view,max-rows}`, `--caller-agent-id`).
- **Targets, CIs & Bounds**: Regressions need `--depvar`; `data.*`/`io.*` accept `--data` alias for `--handle`; reg/VAR/LP CIs `95%` (`--conf-level`), macro/spectral/Bayes/`MSModel` `68%`, did/rdd/micro `90%`; IRF `0..H-1` (VAR/truth) vs `0..H` (LP), fail-closed `--ci-method`; `FRDC_FORMAT` default.
- **`--params` conflict**: Same key in `--params` + CLI fails (`usage/conflicting-options` + `suggested_patch`).
- **6 positionals only**: `run <spec>`, `schema [<pillar>|<op>]`, `job.{status,result,cancel} <id>`, `job.wait <id>...`.
- **Handles (JLD2 v2)**: `m.jld2` (no `#key`), `ws.jld2#key` (needs `#key`, list via `handle.keys`), `$step_id` / `$step_id.field` (DAG), 23 colon-prefixed `:example` sets (`:denmark`, `:stackloss`, `:grunfeld`, `:mpdta`, `:mp_shocks`, `:gnp_hamilton`, `:nile`, `:pwt`, `:wiot`, `:ddcg`, `:fred_md`, `:fred_qd`, `:mroz`, `:bea_io`, `:wiod_mrio`, `:us_nsa`, `:frb_daily`, etc.; bare only on `--dataset`), confined to `FRDC_DATA_ROOT`.
- **Discovery & Offline Skill**: `frdc schema` -> `--search "<kw>" [--okf]` / `--concept <id>` -> `--op <id>` (`structural.preset --list`, `data.simulate --list`, `plot --describe`); `frdc --format text skill print [--file SKILL.md|recipes|structural-dsl|error-recovery|overwatch-env]`, `frdc skill install`; MCP `frdc://docs/{quickref,footguns,recipes,skill}`, `frdc://schema/{op_id}`, `frdc://okf/{concept_id}`.

## 2. 12-Pillar Map (461 Operations)

<!-- BEGIN GENERATED: PILLAR_TABLE -->
| Bit | Pillar | Ops | Scope | MEMs API |
| :--- | :--- | :--- | :--- | :--- |
| `0x0001` | `core` | `8` | JLD2 v2 handle inspect, keys, show, compare, manifest & repro | [core](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/) |
| `0x0002` | `math` | `9` | HAC/LRV covariance, robust SEs, Conley spatial, wild bootstrap | [math](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/math/) |
| `0x0004` | `data` | `66` | 23 example datasets, CSV/JSON I/O, FRED tcodes, 36 DGPs, 8 oracles | [data](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/data/) |
| `0x0008` | `timeseries` | `56` | ARMA/ARIMA/SARIMAX/ARDL/MIDAS, filters, spectral, GARCH/SV, nonlinear | [timeseries](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/timeseries/) |
| `0x0010` | `multivariate` | `83` | VAR/BVAR/TVP/MF-VAR, VECM, PVAR, SVAR (28 IDs), LP, factors, IRF/FEVD/HD | [multivariate](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/multivariate/) |
| `0x0020` | `regression` | `45` | OLS, IV/2SLS/LIML, quantile, RDD, logit/probit/count, panel FE/RE, DiD, GMM | [regression](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/regression/) |
| `0x0040` | `teststat` | `111` | Unit-root, cointegration, breaks, panel UR/coint, forecast & residual tests | [teststat](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/teststat/) |
| `0x0080` | `structural` | `38` | 33 models + 15 blocks (48 total), zero-eval DSL, 16 solvers, 10 est, OPP | [structural](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/) |
| `0x0100` | `io` | `24` | Leontief/Ghosh multipliers, RAS, linkages, SDA, Baqaee-Farhi networks | [io](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/io/) |
| `0x0200` | `reporting` | `2` | Polymorphic tri-backend report (text/latex/html) & citations | [reporting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/reporting/) |
| `0x0400` | `plotting` | `1` | Headless SVG/PNG/PDF/HTML plotting (--describe, --var-labels, --batch) | [plotting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/plotting/) |
| `0x0800` | `control` | `18` | schema, run (DAG), sweep, job.*, serve (MCP), daemon.*, cache.* | — |
| `0x0FFF` | **Total** | **461** | `443` domain + `18` control (`frdc` v2.1.2 / MEMs v2.2.3) | [docs](https://api.friedman.jp/MacroEconometricModels.jl/stable/) |
<!-- END GENERATED: PILLAR_TABLE -->

## 3. Execution Mode Decision Tree

| Task Shape | Mode | Key Rule |
|:---|:---|:---|
| Single op (estimate, impute, test, plot, report) | Single CLI op | Reuse handles via `--save ws.jld2#key` |
| 2+ dependent ops / fan-out | `frdc run` JSON DAG (`schema_version: 2`) | Zero-copy `$step_id`, `emit: false`, `<= 500` nodes |
| Parameter grid / comparative statics | `frdc sweep` (`cartesian`/`zip`/`halton`) | `halton` = shifted Halton (`sobol` alias); check `tables[0].columns.status` |
| Heavy MCMC/SMC/BVAR (`> 5 s`) | `job.submit` / `--async` / `--async-fallback` | Needs Overwatch; zero-poll `job wait <id> --emit-result` |
| Tool-calling agent host | `frdc serve --mcp` (`minimal` 6 / `all` 18 / `flat <= 64`) | Scope via `--pillars`; `64 KiB` spill -> `.frdc-spill/<agent>/` |

## 4. Top-16 Footguns (Condensed)

1. **Shadowing & IRF horizons**: Put colliding globals **before** op (or `--slice-*`/`--out-format`/`--caller-agent-id`); `VAR/SVAR/BVAR/MF-VAR/FAVAR/VECM/PVAR/data.truth` index `0..H-1`, `LP` indexes `0..H`.
2. **String arrays**: `array_string` rejects JSON ints (`["1"]`, never `[1]`).
3. **Unicode vs ASCII**: 48 presets take ASCII (`--overrides` / `--dgp-params`); DSL matches codepoints (`ρ` != `rho`); `handle.show --view parameters`.
4. **DSL vs JSON**: `E_expect(...)` is JSON-only (`𝔼[...]` in `.jl`); 8 SAM blocks bare in DSL, not `Presets.*`.
5. **`:example` colon**: `--data :denmark`; bare `denmark` only on `data.example --dataset`.
6. **Single vs `#key`**: Never load bundle without `#key` or save `#key` into single `.jld2`.
7. **Non-serializable & `identify.*`**: Never `--save` `CompiledEconomy`, `PlotOutput` (`LeontiefModel`/`GhoshModel` ARE serializable in `v2.2.2+`); use `estimate.multivariate.svar` for persisted `SVARModel` handles vs `identify.{cholesky,long-run}` `Q` tables.
8. **`--select` & `plot --describe`**: Pair `--view <name> --select <cols>`; check `plot --describe` (`supported_kwargs`, `supported_flags`, `views`) before `--var-labels`.
9. **Structural handles**: `Economy` needs `--data`; `EstimationProblem` makes it optional; `priors`/`observe`/`moments` accept handles/JSON; `occbin` defaults `--no-anticipated`; `predictive --mode check` supports `--cols`; `Economy` supports `ge_unknowns`/`ge_targets`/`ge_shocks`.
10. **Estimator opts**: `HMC`/`NUTS`=`burnin`, `SMC`=`n_smc`, `SMC2`=`n_smc`+`n_particles`, `DSGEVAR`=`n_particles`, `tpf`=`--measurement-error`.
11. **Heavy Bayesian**: Run `structural.estimate --scout` first.
12. **`--parallel distributed`**: Default `auto`; `distributed` needs `>= 32 GiB` RAM (or `FRDC_WORKER_MEM_BUDGET_MB >= 750*N`).
13. **DAG & sweep sharding**: Use `frdc run` for chains; `--save-bundle` or structural mode warns & runs locally in `sweep`.
14. **`FRDC_DATA_ROOT` & spill**: Confine all paths; read spill `.jld2` via `handle.show`/`data.export` or set `max_output_bytes: 0`.
15. **Op names & Overwatch**: Never guess op IDs or short flags (`frdc schema --search`); `job.*` needs Overwatch.
16. **Silent `sweep` exit `0`**: Always inspect 0-based `tables[0].columns.status` and `warnings[]`.

## 5. RFC 6902 Self-Heal Loop

Parse Envelope v2 stdout (`schema_version == 2`, exits `0..6`/`130`, non-finite floats as `null` + `nonfinite`). If `error.fixable_by_args`, apply `/params/...` (or `/op`) RFC 6902 `suggested_patch` (`move`/`add`/`replace`/`remove`) and retry (max 2x); else inspect `schema_ref` (`frdc://schema/<id>`). `error.retryable` is strictly transient `env/*`.

## 6. On-Demand References

- [references/recipes.md](references/recipes.md) — Verified CLI, DAG, sweep, job, imputation & MCP recipes.
- [references/structural-dsl.md](references/structural-dsl.md) — Mode A JSON, Mode B zero-`eval` DSL, solvers, `--scout`, counterfactuals & OPP.
- [references/error-recovery.md](references/error-recovery.md) — Exits `0..6`/`130`, RFC 6902 patches, spill & sweep checks.
- [references/overwatch-env.md](references/overwatch-env.md) — Overwatch T0–T4/DRR/AIMD, 32 GiB gate, WAL, all 32 user `FRDC_*` vars.
