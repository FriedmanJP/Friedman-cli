---
page_id: footguns-and-recovery
tier: core
pillars: [all]
live_cmd: "frdc schema"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/footguns-and-recovery.md"
---

# Footguns & Automated Recovery

Code-grounded failure catalog and symptom -> `error.code` -> RFC 6902 recovery playbook. Full auto-generated error-code and `FRDC_*` catalog: [Error Codes & Environment Variables](https://api.friedman.jp/Friedman-cli/stable/reference/errors-and-env.md).

## Top-16 LLM Agent Footguns

| # | Footgun | Failure Mode | Exact Fix |
|:---|:---|:---|:---|
| 1 | **Op flags shadow global flags & IRF `0..H-1` vs LP `0..H`** (13 flags: `--vars` 31, `--horizons` 27, `--view` 4, `--seed` 2, `--shocks` 2, `--agent-id` 2, `--max-rows` 2, `--format`, `--conditions`, `--params`, `--save`, `--budget-wall-ms`, `--budget-ram-mb`) | Trailing `irf --horizons 0,1,4` fails (`:int` expected); `VAR`/`data.truth` `irf --horizons H` computes `0..H-1` (missing `H`) while `LP` computes `0..H`; `report refs --format bibtex` still outputs JSON | Put colliding **global** flags **BEFORE** `<op-path>` (or use the 7 aliases `--out-format`, `--slice-horizons`, `--slice-shocks`, `--slice-vars`, `--slice-view`, `--slice-max-rows`, `--caller-agent-id` anywhere) and pass `--horizons 20` on VAR to cover `0..19` (`LP` gives `0..20`). |
| 2 | **`:array_string` rejects JSON ints** | `{"policy_shocks": [1]}` throws `usage/invalid-type` (exit `2`) | Pass string arrays `{"policy_shocks": ["1"]}` or CSV `--policy-shocks 1`. |
| 3 | **Unicode vs ASCII param names** (`ρ` vs `rho`) | Presets take **ASCII** kwargs (`rho`, `beta`); custom `@model` DSL may use Unicode (`ρ`) | Inspect live IR via `handle.show --view parameters`, preset kwargs via `structural.preset --list` (pass via `--overrides`), and DGP kwargs via `data.simulate --list` (pass via `--dgp-params`). |
| 4 | **`E_expect(...)` JSON-only; bare SAM blocks vs `Presets.*`** | `E_expect(...)` in `@equations` fails `spec/invalid` (exit `4`; bare -> `usage/dsl-sandbox-denied`); `Presets.nash_wage_block()` hits `usage/dsl-sandbox-denied` | In `.jl` DSL use Unicode `𝔼[...]` and call the 8 SAM blocks bare (`nash_wage_block()`); reserve `Presets.*` for the 40 `MEM.Presets` exports. |
| 5 | **`:example` colon rule** | `--data denmark` fails (`data/unsupported-format`); `data.example --dataset :denmark` fails choice check | Use `:denmark` in `--data`/`--handle` on all compute ops; bare `denmark` ONLY in `data.example --dataset`. |
| 6 | **Single `.jld2` vs bundle `ws.jld2#key`** | Bundle without `#key` -> `data/bundle-key-required`; `#key` on single file -> `data/not-a-bundle` | Keep single files and keyed bundles separate; list keys with `handle.keys`. |
| 7 | **Non-serializable types** (`CompiledEconomy`, `PlotOutput`) & `identify.*` rotation tables | `--save` throws `data/not-serializable` (exit `3`); `identify.cholesky`/`identify.long-run` return `Q` rotation tables rather than `SVARModel` handles | Persist parent `Economy`, use `estimate.multivariate.svar --pattern recursive\|blanchard_quah` for persisted `SVARModel` handles, keep intermediates in DAG `$step`, or export plots via `plot --out` (`LeontiefModel`/`GhoshModel` are serializable in `MEM v2.2.2+`). |
| 8 | **`--select` without `--view` & unsupported `--var-labels`** | `--select` filters every view (`usage/unknown-column`); `--var-labels` fails on unsupported plot targets | Pair `--view <name> --select <cols>` (discover via `handle.show`); check `plot --describe` (`supported_kwargs`, `supported_flags`, `views`) before `--var-labels` (accepts list/CSV or JSON rename map `{"LRM":"Log Real Money"}` on supported types) or `--view`. |
| 9 | **Structural handle types & empirical inputs** | Passing `Economy` to `structural.posterior-summary` or `structural.sovereign-moments` -> `spec/wrong-handle-type` | Distinguish `Economy`, `EstimationProblem` (`--problem-only`), `BayesianDSGE`, and solution handles. `--priors`/`--observe`/`--moments`/`--moments-vcov` accept handles, JSON strings, or inline objects (`:handle_or_json`); `structural.occbin` defaults to `--no-anticipated` (GI-2015 sequential shocks); `structural.predictive --mode check` supports `--cols` and auto-subsets by `obj.observables`. |
| 10 | **Estimator & filter option traps** | `hmc`/`nuts` reject `n_warmup`; `smc` rejects `n_particles`; `dsge-var` rejects `n_smc`; `tpf` rejects missing measurement error | Use `burnin` (`hmc`/`nuts`), `n_smc` (`smc`), `n_smc`+`n_particles` (`smc2`), `n_particles` (`dsge-var`), `--measurement-error` (`tpf`). |
| 11 | **Skipping `--scout` on Bayesian runs** | Direct full SMC/NUTS wastes minutes on bad likelihoods or trips `usage/resource-limit-exceeded` | Pilot with `structural.estimate --scout` first; launch production with `--checkpoint-to` + `--async`. |
| 12 | **`--parallel distributed` 32 GiB RAM gate** | Fails on `< 32 GiB` hosts (`usage/resource-limit-exceeded`, exit `2`) or without ext (`env/distributed-unsupported`, exit `6`) | Keep default `--parallel auto` (threads); use `distributed` only on `>= 32 GiB` hosts or with `FRDC_WORKER_MEM_BUDGET_MB >= 750*N`. |
| 13 | **Sequential CLI chains & `sweep --shard broker`** | Repeated disk JLD2 I/O + IR rebuild; `sweep --shard broker` warns and executes locally with `--save-bundle` or in structural mode | Use `frdc run` DAG (`$step`, `emit: false`) for pipelines and `frdc sweep` for grids (broker sharding applies to `--op` mode without `--save-bundle`; `--shard auto` currently runs locally). |
| 14 | **`FRDC_DATA_ROOT` & MCP `64 KiB` auto-spill** | Paths (including `--params @file`, resolved relative to caller CWD) outside `FRDC_DATA_ROOT` -> `usage/path-denied`; MCP spills `> 64 KiB` JSON tables | Keep all paths confined; spill `.jld2` archives (including table-only fallback & DAG spills) are readable via `handle.show`/`data.export`, or narrow via MCP args (`select`/`max_rows`/`slice_*`) or `max_output_bytes: 0`. |
| 15 | **Guessed op IDs, short flags & `--no-overwatch` `job.*`** | Wrong guess like `estimate.regression.ols`, `forecast`, or `test.panel.cips` fails; `-f json` fails; `job.*` without Overwatch fails (`env/overwatch-required`) | Verify via `frdc schema --search` (real: `estimate.regression.reg`, `forecast.run`, `test.pesaran-cips`); never use short flags; keep Overwatch active for `job.*`. |
| 16 | **Silent `sweep` exit-0 trap** | `frdc sweep` exits **`0`** (`status = "ok"`) even when 100% of grid points error | ALWAYS inspect 0-based `tables[0].columns.status` (`"ok"` vs `"error"`) and `warnings[]` (`"point i: ..."`) on every sweep. |

## Symptom -> `error.code` -> Automated Recovery Playbook

| Symptom | `error.code` (Exit) | `retryable` / `fixable_by_args` | Automated Recovery Action |
|:---|:---|:---|:---|
| Short flag rejected | `usage/short-flag-unsupported` (`2`) | `false` / `true` | Rewrite to canonical `--kebab-case`. |
| Param in both `--params` & CLI | `usage/conflicting-options` (`2`) | `false` / `true` | Apply RFC 6902 `suggested_patch` (`remove` `/params/<key>`; never pass both `--data` and `--handle`). |
| Flag/key typo or option trap | `usage/unknown-param`, `usage/invalid-estimator-option`, `usage/invalid-preset-override` (`2`) | `false` / `true` | Apply canonical `/params/...` `suggested_patch` (`move` with `from`+`path`, or `remove` when target exists) verbatim and retry. |
| Missing param (`--depvar`) / bad type, enum, or bound | `usage/missing-required`, `usage/invalid-type`, `usage/invalid-choice`, `usage/out-of-range` (`2`) | `false` / `true` | Apply `suggested_patch`, supply required target, or select within `error.expected` bounds (`irf`/`fevd`/`hd`/`forecast.run` validate `--ci-method` fail-closed). |
| Multi-table `--select` or CSV error | `usage/unknown-column`, `usage/ambiguous-view` (`2`) | `false` / `true` | Re-run with `--view <name>` (and `--select <cols>`). |
| Path escape | `usage/path-denied` (`2`) | `false` / `true` | Rewrite path inside `FRDC_DATA_ROOT` without `..` or external symlinks. |
| DSL blocked construct | `usage/dsl-sandbox-denied` (`2`) | `false` / `true` | Remove banned syntax (`function`, `->`, `for`, `E_expect`, `MarkovTransition`, `Presets.<sam>`). |
| Memory / worker cap exceeded | `usage/resource-limit-exceeded` (`2`) | `false` / `true` | Apply `suggested_patch` clamps, use `--parallel threads`, or add `--unsafe-allow-heavy` + `--async`. |
| MCP flat > 64 tools | `usage/mcp-flat-cap` (`2`) | `false` / `true` | Narrow `--pillars`/`--ops` to `<= 59` leaf ops or use `--mode all`/`minimal`. |
| Bad format / bundle / non-serializable | `data/unsupported-format`, `data/bundle-key-required`, `data/not-a-bundle`, `data/not-serializable` (`3`) | `false` / `true` | Use `.jld2` / `ws.jld2#key` consistently; persist parent `Economy`/`IOData` or use DAG `$step`. |
| Missing/NaN/Inf values | `data/validation` (`3`) | `false` / `true` | Run `data.dropna` or `data.fix` on `error.field` columns first (`null` + `nonfinite` in JSON). |
| Wrong handle class / incompatible `--ci-method` | `spec/wrong-handle-type`, `spec/unsupported-model` (`4`) | `false` / `true` | Inspect via `handle.info` and pass `error.expected` class or handle-supported `--ci-method`. |
| Optimizer non-convergence | `model/convergence` (`5`) | `false` / `true` | Apply `suggested_patch` (`"op":"add"`, `2000` floor when `max_iter <= 1000`, else `2x`; `/params/solver_opts/max_iter` on `structural.solve` or `/params/max_iter` when present) or run `--scout`. |
| Near-singular / DSGE / singularity fault | `model/singular`, `model/dsge-solve`, `model/stochastic-singularity` (`5`) | `false` / `true` | Drop/rescale collinear cols (pre-fit `cond(X) > 1e7` under `--collinearity error`; `omit` emits `warnings[]` + `omitted`), check BK (`--allow-indeterminate`), or add `--measurement-error`. |
| Overwatch unavailable | `env/overwatch-required` (`6`) | `true` / `false` | Drop `--no-overwatch` / `FRDC_OVERWATCH=0` and invoke compiled C99 `frdc`. |
| Queue / quota / RSS pressure | `env/queue-full`, `env/agent-quota-exceeded`, `env/memory-pressure` (`6`) | `true` / `false` | Wait via `frdc job wait --any`, back off, or submit via `frdc job submit`. |
| `T4` OOM kill or budget hit | `env/oom-killed`, `env/budget-exceeded` (`6`) | `true` / `false` (`budget-exceeded`: `true`) | Reduce draws/grids, run `--scout`, or raise `--budget-wall-ms` / `--budget-ram-mb`. |
| Broker crashed mid-job | `env/broker-restarted` (`6`) | `true` / `false` | Re-submit via `frdc job submit`. |
| No distributed ext | `env/distributed-unsupported` (`6`) | `true` / `false` | Switch to `--parallel threads` or `auto`. |
| `sweep` exit `0`, failed points | *(exit `0`)* | — / `true` | Inspect 0-based `tables[0].columns.status` and `warnings[]`; fix grid keys/bounds. |
| MCP 64 KiB spill | *(exit `0`, `kind="spill"`)* | — | Read `artifacts[kind="spill"].path` via `frdc_handle`, narrow query, or pass `max_output_bytes: 0`. |

## 4-Step Deterministic Self-Heal Loop

```text
1. Invoke op with structured `--params` JSON (or MCP args).
2. On exit 0: if op == "sweep", assert every tables[0].columns.status == "ok" (0-based JSON); if artifacts has kind == "spill", follow path or narrow query.
3. On exit != 0 with error.fixable_by_args == true: apply canonical /params/... (or /op alias) RFC 6902 error.suggested_patch (move/add/replace/remove) verbatim and retry (max 2x); else read error.schema_ref ("frdc://schema/<id>") -> inspect schema -> repair. Retry unchanged only when error.retryable == true (transient env/*).
4. On retry exhausted (or both flags false): surface error.code, error.field, and error.fix_hint without blind retry loops.
```
