---
name: friedman-cli
description: "Operate Friedman-cli (frdc v2.0.2) over MacroEconometricModels.jl v2.1.4 for econometrics, time-series, VAR/BVAR/SVAR/LP/IRF/FEVD/HD, cross-section/IV/panel/DiD, unit-root/cointegration, input-output/Baqaee-Farhi, structural DSGE/HANK/OLG/sovereign/RI/SAM models, JSON DAGs, homotopy sweeps, async jobs, headless plots, reports, and MCP."
license: GPL-3.0-only
---

# Friedman-cli (`frdc`) Agent Skill

Drive `frdc` **v2.0.2** (`MacroEconometricModels.jl` `=2.1.4`) reliably on shot 1 via Envelope v2 JSON, `< 10 ms` C99 CLI / `< 1 ms` MCP discovery, and RFC 6902 self-healing.

## 1. Invocation Grammar & Handle Rules

- **Form**: `frdc [leading global flags] <op (1..3 tokens OR dot-ID)> [--kebab-flag val | --flag=val | --params '{...}'|@file|-] [trailing global flags]`.
- **Long-only**: Short flags fail (`usage/short-flag-unsupported`, exit `2`); negative numbers (`-1`, `-.5`) are valid; bool op flags accept `--no-<flag>`.
- **Shadowing & Aliases**: Trailing op flags shadow globals (`--horizons` 27 ops, `--agent-id` 2, `--format` `report.refs`, `--view` 4, `--conditions` `forecast.conditional`). Put colliding globals **before** op or use 7 collision-free aliases anywhere (`--out-format`, `--slice-{horizons,shocks,vars,view,max-rows}`, `--caller-agent-id`).
- **Targets, CIs & Bounds**: Regressions require `--depvar`; frequentist JSON/text CIs default to `95%` (`--conf-level` overrides); VAR/LP IRF reports use 0-based `h=0..H-1`; Draft 2020-12 bounds enforce valid ranges (`usage/out-of-range`).
- **`--params` conflict**: Same key in `--params` and CLI fails (`usage/conflicting-options` + `suggested_patch`).
- **6 positional shorthands only**: `run <spec>`, `schema [<pillar>|<op>]`, `job.{status,result,cancel} <id>`, `job.wait <id>...`.
- **Handles (JLD2 v2)**: `m.jld2` (single; rejects `#key`), `ws.jld2#key` (bundle; requires `#key`, list via `handle.keys`), `$step_id` / `$step_id.field` (DAG arena), 13 colon-prefixed `:example` sets (`:denmark`, `:stackloss`, `:grunfeld`, `:mpdta`, `:mp_shocks`, `:gnp_hamilton`, `:nile`, `:pwt`, `:wiot`, `:ddcg`, `:fred_md`, `:fred_qd`, `:mroz`; bare name only on `data.example --dataset`), confined to `FRDC_DATA_ROOT` (including `--params @file` resolved relative to caller CWD).
- **Discovery (`< 10 ms` CLI / `< 1 ms` MCP & `--version`)**: `frdc schema` -> `frdc schema --search "<kw>"` -> `frdc schema --op <id>` (`structural.preset --list`, `plot --describe`).
- **Offline Skill & MCP Resources (`< 10 ms` CLI / `< 1 ms` MCP)**: `frdc --format text skill print [--file SKILL.md|recipes|structural-dsl|error-recovery|overwatch-env]` and `frdc skill install [--agent generic|claude|codex|antigravity|cursor] [--target <dir>] [--force]` work with zero repo checkout; `frdc serve --mcp` exposes `InitializeResult.instructions` plus `resources/read` for `frdc://docs/{quickref,footguns,recipes,skill}` and `frdc://schema/{op_id}`.

## 2. 12-Pillar Map (403 Operations)

<!-- BEGIN GENERATED: PILLAR_TABLE -->
| Bit | Pillar | Ops | Scope | MEMs API |
| :--- | :--- | :--- | :--- | :--- |
| `0x0001` | `core` | `8` | JLD2 v2 handle inspect, keys, show, compare, manifest & repro | [core](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/) |
| `0x0002` | `math` | `9` | HAC/LRV covariance, robust SEs, Conley spatial, wild bootstrap | [math](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/math/) |
| `0x0004` | `data` | `16` | 13 example datasets, CSV/JSON I/O, FRED tcodes, 36 DGPs, 8 oracles | [data](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/data/) |
| `0x0008` | `timeseries` | `54` | ARMA/ARIMA/SARIMAX/ARDL/MIDAS, filters, spectral, GARCH/SV, nonlinear | [timeseries](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/timeseries/) |
| `0x0010` | `multivariate` | `83` | VAR/BVAR/TVP/MF-VAR, VECM, PVAR, SVAR (28 IDs), LP, factors, IRF/FEVD/HD | [multivariate](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/multivariate/) |
| `0x0020` | `regression` | `45` | OLS, IV/2SLS/LIML, quantile, RDD, logit/probit/count, panel FE/RE, DiD, GMM | [regression](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/regression/) |
| `0x0040` | `teststat` | `109` | Unit-root, cointegration, breaks, panel UR/coint, forecast & residual tests | [teststat](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/teststat/) |
| `0x0080` | `structural` | `34` | 33 models + 15 blocks (48 total), zero-eval DSL, 16 solvers, 10 est, OPP | [structural](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/) |
| `0x0100` | `io` | `24` | Leontief/Ghosh multipliers, RAS, linkages, SDA, Baqaee-Farhi networks | [io](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/io/) |
| `0x0200` | `reporting` | `2` | Polymorphic tri-backend report (text/latex/html) & citations | [reporting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/reporting/) |
| `0x0400` | `plotting` | `1` | Headless SVG/PNG/PDF/HTML plotting (--describe, --var-labels, --batch) | [plotting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/plotting/) |
| `0x0800` | `control` | `18` | schema, run (DAG), sweep, job.*, serve (MCP), daemon.*, cache.* | — |
| `0x0FFF` | **Total** | **403** | `385` domain + `18` control (`frdc` v2.0.2 / MEMs v2.1.4) | [docs](https://api.friedman.jp/MacroEconometricModels.jl/stable/) |
<!-- END GENERATED: PILLAR_TABLE -->

## 3. Execution Mode Decision Tree

| Task Shape | Mode | Key Rule |
|:---|:---|:---|
| Fast single op (estimate, test, filter, plot, report) | Single CLI op | Reuse handles via `--save ws.jld2#key` |
| 2+ dependent ops or parallel fan-out | `frdc run` JSON DAG (`schema_version: 2`) | Zero-copy `$step_id`, `emit: false` intermediates, `<= 500` nodes |
| Parameter grid / structural comparative statics | `frdc sweep` (`cartesian`/`zip`/`sobol`) | Snake `--homotopy` + IR reuse; always check `columns.status` |
| Heavy MCMC/SMC/BVAR/TVP-VAR (`> 5 s`) | `job.submit` / `--async` / `--async-fallback --wait-ms 5000` | Requires Overwatch; zero-poll `frdc job wait <id> --emit-result` |
| Tool-calling agent host | `frdc serve --mcp` (`minimal` 6 / `all` 18 / `flat <= 64`) | Scope via `--pillars`; `64 KiB` auto-spill -> `.frdc-spill/<agent>/` |

## 4. Top-16 Footguns (Condensed)

1. **Shadowed flags & IRF `0..H-1`**: Put global `--horizons`/`--format`/`--agent-id`/`--view` **before** op (or use `--slice-*`/`--out-format`/`--caller-agent-id`); VAR `irf --horizons H` indexes `0..H-1` in JSON and reports.
2. **String arrays**: `array_string` rejects JSON ints (`{"policy_shocks": ["1"]}`, never `[1]`).
3. **Unicode vs ASCII**: 48 presets take ASCII kwargs; custom DSL matches exact codepoints (`ρ` != `rho`); `handle.show --view parameters` works across all block-based presets and Mode A/B economies.
4. **DSL vs JSON**: `E_expect(...)` is JSON-only (`𝔼[...]` in `.jl`); 8 SAM blocks are bare in DSL, not `Presets.*`.
5. **`:example` colon**: `--data :denmark` on compute ops; bare `denmark` only on `data.example --dataset`.
6. **Single vs `#key`**: Never load bundle without `#key` or save `#key` into single `.jld2`.
7. **Non-serializable types**: Never `--save` `LeontiefModel`, `GhoshModel`, `CompiledEconomy`, `PlotOutput`.
8. **Multi-table `--select` & `--var-labels`**: Pair `--view <name> --select <cols>`; check `plot --describe` before `--var-labels` (e.g., `KalmanSmootherResult`, not `ImpulseResponse`).
9. **Structural handles**: `Economy` needs `--data` in `structural.estimate`; `EstimationProblem` makes it optional; `--priors`/`--observe`/`--moments`/`--moments-vcov` accept handles, JSON strings, or inline objects (`:handle_or_json`); `structural.occbin` defaults to `--no-anticipated` (GI-2015 sequential shocks; pass `--anticipated` for perfect foresight); `structural.predictive --mode check` supports `--cols` and auto-subsets by `obj.observables`.
10. **Estimator opts**: `HMC`/`NUTS`=`burnin`, `SMC`=`n_smc`, `SMC2`=`n_smc`+`n_particles`, `DSGEVAR`=`n_particles`, `tpf`=`--measurement-error`.
11. **Heavy Bayesian**: Run `structural.estimate --scout` first; apply `suggested_patch` or `--unsafe-allow-heavy --async`.
12. **`--parallel distributed`**: Keep default `auto`; `distributed` requires `>= 32 GiB` RAM (or `FRDC_WORKER_MEM_BUDGET_MB >= 750*N`).
13. **DAG vs disk & sweep sharding**: Use `frdc run` for chains; `--save-bundle` disables broker sharding in `sweep`.
14. **`FRDC_DATA_ROOT` & spill**: Keep paths inside `FRDC_DATA_ROOT`; spill `.jld2` archives (including table-only fallback spills) are readable via `handle.show`/`data.export`, or narrow via MCP args / `max_output_bytes: 0`.
15. **Op names & Overwatch**: Never guess op IDs or short flags (`frdc schema --search`); `job.*` needs Overwatch.
16. **Silent `sweep` exit `0`**: `sweep` exits `0` even if all grid points fail; inspect `tables[1].columns.status` and `warnings[]`.

## 5. RFC 6902 Self-Heal Loop

Parse Envelope v2 stdout (`schema_version == 2`, exits `0..6`/`130`). If `status == "error"` and `error.retryable`, apply canonical `/params/...` RFC 6902 `error.suggested_patch` (`remove`+`add`/`replace`) verbatim to `{"params": ...}` and retry (max 2x); else inspect `error.expected`, `error.fix_hint`, and `error.schema_ref` (`frdc schema --op <id>` or `frdc://schema/<id>`).

## 6. On-Demand References

- [references/recipes.md](references/recipes.md) — Verified copy-paste commands across all 11 pillars, DAG, sweep, jobs, MCP.
- [references/structural-dsl.md](references/structural-dsl.md) — Mode A JSON, Mode B zero-`eval` DSL macros/budgets, solvers/estimators/filters, `--scout`, OPP.
- [references/error-recovery.md](references/error-recovery.md) — Exit codes `0..6`/`130`, namespaces, RFC 6902 patterns, spill recovery, sweep checks.
- [references/overwatch-env.md](references/overwatch-env.md) — Overwatch T0–T4 / DRR / AIMD, 32 GiB distributed gate, WAL rules, all 27 user `FRDC_*` vars.
