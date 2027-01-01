---
page_id: recipes
tier: core
pillars: [all]
live_cmd: "frdc schema"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/recipes.md"
---

# Canonical Agent Recipes

Thirteen empirically verified recipes covering all 11 econometric pillars plus DAG orchestration, homotopy sweeps, async jobs, and MCP configuration. Tagged commands execute directly in CI (`# frdc-op-smoke` in Julia, `frdc-dag-smoke` JSON DAG validation/execution, and `# frdc-c99-smoke` against the compiled C99 binary).

## 1. Progressive Zero-Julia Discovery & Offline Skill (`control`)

Query live contracts and embedded Agent Skill docs with zero Julia startup (`< 1 ms` for `--version`/`daemon.*` and in-process MCP; `< 10 ms` cold C99 CLI `schema`/`skill` from `FRDCACHE v3`, zero repo checkout) before running unfamiliar operations:

```bash
frdc --version                                # frdc-c99-smoke
frdc schema                                   # frdc-c99-smoke
frdc schema --pillar multivariate             # frdc-c99-smoke
frdc schema --search "cointegration"          # frdc-c99-smoke
frdc schema --op estimate.multivariate.var    # frdc-c99-smoke
frdc --format text skill print --file SKILL.md  # frdc-c99-smoke
frdc skill print --file recipes                 # frdc-op-smoke
# Install all 5 offline skill files (~/.agents/skills/friedman-cli or --target <dir>):
# frdc skill install --agent generic
```

## 2. Data Loading, Simulation & Multi-Handle Comparison (`data`, `core`)

Use bare dataset names ONLY in `data.example --dataset`; use colon-prefixed `:denmark` in `--data`/`--handle` on all compute operations (`data.example --list` enumerates all `23` keys across `20` TOMLs; `data.simulate --list` lists DGP kwargs passed via `--dgp-params`). See [MEMs data API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/data/) and [MEMs core API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/).

```bash
frdc data example --dataset denmark --save den.jld2                                                                # frdc-op-smoke
frdc data simulate --dgp var --n-obs 120 --seed 7 --save sim.jld2                                                  # frdc-op-smoke
frdc handle info --handle sim.jld2                                                                                 # frdc-op-smoke
frdc estimate multivariate var --data :denmark --cols LRM,LRY,IBO,IDE --lags 1 --save ws.jld2#var1                 # frdc-op-smoke
frdc estimate multivariate var --data :denmark --cols LRM,LRY,IBO,IDE --lags 2 --save ws.jld2#var2                 # frdc-op-smoke
frdc handle compare --handles ws.jld2#var1,ws.jld2#var2                                                            # frdc-op-smoke
```

## 3. HAC Long-Run Variance & Spatial Inference (`math`)

Compute Andrews–Monahan prewhitened Bartlett HAC long-run variance directly from a built-in dataset ([MEMs math API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/math/)):

```bash
frdc math lrvar --data :denmark --col LRM --kernel bartlett --prewhiten                                            # frdc-op-smoke
```

## 4. Timeseries Filtering, ARIMA & Volatility (`timeseries`)

Decompose quarterly GNP growth with HP filtering, fit ARIMA(1,1,1) to `:nile`, and fit GARCH(1,1) to simulated returns ([MEMs timeseries API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/timeseries/)):

```bash
frdc filter hp --data :gnp_hamilton --lambda 1600 --save hp.jld2                                                   # frdc-op-smoke
frdc estimate timeseries arima --data :nile --ar-order 1 --diff-order 1 --ma-order 1 --save arima.jld2             # frdc-op-smoke
frdc data simulate --dgp garch_family --n-obs 250 --seed 7 --save garch_data.jld2                                  # frdc-op-smoke
frdc estimate timeseries garch --data garch_data.jld2 --save garch.jld2                                            # frdc-op-smoke
```

## 5. Multivariate VAR, Shadowed-Flag IRF, Forecast & Local Projections (`multivariate`)

Note leading global `--horizons 0,1,4,8,12` before `irf` (output slice) versus trailing `--horizons 20` (`VAR/SVAR/BVAR/MF-VAR/FAVAR/VECM/PVAR/data.truth` compute `H` horizons indexed `0..H-1`, so `--horizons 20` covers `0..19`; `LP` computes `0..H`, i.e., `H + 1` rows; use `estimate.multivariate.svar --pattern recursive|blanchard_quah` for persisted `SVARModel` handles vs `identify.{cholesky,long-run}` rotation tables; Bayesian posterior `irf`/`fevd`/`hd` also accept `--n-draws`, and `hd` supports `BayesianSetIdentifiedSVAR`). Drop sample-boundary `NaN` rows from `:mp_shocks` before Local Projections ([MEMs multivariate API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/multivariate/)):

```bash
frdc --horizons 0,1,4,8,12 irf --handle ws.jld2#var2 --horizons 20 --method cholesky --save ws.jld2#irf            # frdc-op-smoke
frdc forecast run --handle ws.jld2#var2 --horizons 8                                                               # frdc-op-smoke
frdc data dropna --handle :mp_shocks --vars ygap,infl,ffr,rr --save mp_clean.jld2                                  # frdc-op-smoke
frdc estimate multivariate lp --data mp_clean.jld2 --cols ygap,infl,ffr,rr --shock rr --horizons 8 --save lp.jld2  # frdc-op-smoke
```

## 6. Cross-Section OLS, Panel FE & Staggered DiD (`regression`)

Note exact column name `stack.loss` (dot, not underscore) in `:stackloss` and canonical `--method callaway_santanna` on `estimate.regression.did` (supports `--cband false` pointwise JSON rewrite and `--aggregate simple|group|calendar|all`; see [MEMs regression API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/regression/)):

```bash
frdc estimate regression reg --data :stackloss --depvar stack.loss --save ols.jld2                                 # frdc-op-smoke
frdc estimate regression panel-reg --data :grunfeld --depvar invest --model fe --twoway --cov-type cluster --save fe.jld2  # frdc-op-smoke
frdc estimate regression did --data :mpdta --outcome lemp --treatment first_treat --method callaway_santanna --save did.jld2  # frdc-op-smoke
```

## 7. Unit Root, Cointegration & Panel Diagnostics (`teststat`)

Run ADF unit-root, Johansen rank (`--cv-source mackinnon` MacKinnon–Haug–Michelis 1999 default or `osterwald_lenum`; `test.dfgls`/`test.ng-perron`/`test.ers` default to `--lags maic`), and second-generation Pesaran CIPS panel tests ([MEMs teststat API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/teststat/)):

```bash
frdc test adf --data :denmark --col LRM --trend constant                                                           # frdc-op-smoke
frdc test johansen --data :denmark --cols LRM,LRY,IBO,IDE --lags 2 --cv-source mackinnon                           # frdc-op-smoke
frdc test pesaran-cips --data :pwt --col rgdpe --lags auto                                                         # frdc-op-smoke
```

## 8. Input-Output Multipliers & Baqaee–Farhi Production Networks (`io`)

`io.leontief` and `io.ghosh` enforce Hawkins–Simon productivity (`--check-productive` by default), accept `--data` as an alias for `--handle` (like all `81` dataset-consuming `data.*`/`io.*` ops), and support full JLD2 v2 `--save`/`load` round-trips in `MEM v2.2.2+` (`io.ghosh` is also plottable via `plot`). See [MEMs io API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/io/):

```bash
frdc io leontief --handle :wiot                                                                                    # frdc-op-smoke
frdc io bf network --handle :wiot --sigma 0.5 --save net.jld2                                                      # frdc-op-smoke
frdc io bf hulten --handle net.jld2                                                                                # frdc-op-smoke
```

## 9. Structural Macro Preset, Solve, Policy Causal Effects & `--scout` (`structural`)

Inspect presets (`structural.preset --list` reports `--overrides` keys), solve `woodford_2003`, and extract McKay–Wolf policy causal effects from `ws.jld2#irf` (note: in JSON `--params`, `--policy-shocks` MUST be string array `["1"]`, never `[1]`; `--normalize` supports `unit`). For `v2.2.3` policy extensions (`structural.policy.{optimal,modesty,lucas-wedge,spanning}`, `counterfactual-rule --action behavioral --cognitive-discount`), see [Structural Macro & DSL](https://api.friedman.jp/Friedman-cli/stable/structural-macro.md) and [MEMs structural API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/):

```bash
frdc structural preset --list                                                                                      # frdc-op-smoke
frdc structural preset --name woodford_2003 --save wf.jld2                                                         # frdc-op-smoke
frdc structural solve --handle wf.jld2 --save wf_sol.jld2                                                          # frdc-op-smoke
frdc structural policy causal-effects --handle ws.jld2#irf --policy-shocks 1 --outcomes '["IBO","LRY"]' --instruments '["IDE"]' --horizon 8 --save ce.jld2  # frdc-op-smoke
```

Same `structural.policy.causal-effects` call using `--params` JSON (demonstrating string-array `policy_shocks`), plus the production `--scout` -> checkpointed SMC workflow (requires user-supplied `obs.csv` and `priors.json`):

```bash
frdc structural policy causal-effects --params '{"handle":"ws.jld2#irf","policy_shocks":["1"],"outcomes":["IBO","LRY"],"instruments":["IDE"],"horizon":8}'  # frdc-op-smoke

# Pilot with --scout first, then launch full checkpointed SMC asynchronously (illustrative with local obs.csv/priors.json)
frdc structural preset --name smets_wouters_2007 --save sw.jld2
frdc structural estimate --economy sw.jld2 --data obs.csv --observe "y,pinf,robs" --priors priors.json --estimator smc --scout
frdc structural estimate --economy sw.jld2 --data obs.csv --observe "y,pinf,robs" --priors priors.json --estimator smc --estimator-opts '{"n_smc":500}' --checkpoint-to sw_ckpt.jld2 --async
```

## 10. Single-Shot Zero-Copy DAG (`run`, `control`)

Execute VAR estimation -> parallel IRF (with headless `.svg` plot) + Forecast (with LaTeX report) in one zero-copy `ObjectArena` request:

```json
{
  "schema_version": 2,
  "seed": 42,
  "on_error": "continue_independent",
  "nodes": [
    {
      "id": "fit",
      "op": "estimate.multivariate.var",
      "params": {"data": ":denmark", "cols": ["LRM", "LRY", "IBO", "IDE"], "lags": 2},
      "persist": "dag_ws.jld2#var2",
      "emit": false
    },
    {
      "id": "irf",
      "op": "irf",
      "params": {"handle": "$fit", "horizons": 20, "method": "cholesky"},
      "plot": "dag_irf.svg",
      "emit": {"horizons": [0, 1, 4, 8, 12]}
    },
    {
      "id": "fc",
      "op": "forecast.run",
      "params": {"handle": "$fit", "horizons": 8},
      "report": "latex"
    }
  ]
}
```

Run from file, inline, or stdin: `frdc run @pipeline.json`.

## 11. Homotopy Parameter Sweep & Overwatch Async Jobs (`sweep`, `job.*`, `control`)

Sweep valid `woodford_2003` kwargs (`rho`, `r`) with homotopy warm-starting and single-lock atomic bundle persistence. **Always verify every row in 0-based `tables[0].columns.status == "ok"` and empty `warnings[]`** (see Footgun #16 in [Footguns & Automated Recovery](https://api.friedman.jp/Friedman-cli/stable/footguns-and-recovery.md)):

```bash
frdc sweep --preset woodford_2003 --grid '{"rho":[0.7,0.8,0.9],"r":{"min":0.7,"max":0.9,"steps":3}}' --metrics determined,residual_norm --homotopy --save-bundle sweep.jld2  # frdc-op-smoke
```

Submit long-running jobs asynchronously under Overwatch (portable JSON form works across C99 CLI, source shims, and MCP; `-- <argv>` shorthand is C99-only):

```bash
# Portable Overwatch async submit + zero-polling wait
frdc job submit --op estimate.multivariate.bvar --params '{"data":":denmark","lags":2,"n_draws":2000}' --save bvar.jld2
frdc job wait <job_id> --all --emit-result

# C99-only shorthand and sync-to-async promotion
frdc job submit -- estimate multivariate bvar --data :denmark --lags 2 --n-draws 2000 --save bvar.jld2
frdc --wait-ms 5000 --async-fallback estimate multivariate bvar --data :denmark --lags 2 --n-draws 2000 --save bvar.jld2
```

## 12. Headless Plotting & Tri-Backend Reporting (`plotting`, `reporting`)

Inspect plottability (`supported_kwargs`, `supported_flags`, and AST-extracted `views`) with `--describe`, render dark-theme `.svg`, emit LaTeX report verbatim via leading `--format latex`, and emit BibTeX citations via leading `--format text` + trailing `--format bibtex` ([MEMs plotting API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/plotting/), [MEMs reporting API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/reporting/)):

```bash
frdc plot --handle ws.jld2#irf --describe                                                                          # frdc-op-smoke
frdc plot --handle ws.jld2#irf --out irf.svg --theme dark                                                          # frdc-op-smoke
frdc --format latex report --handle ws.jld2#var2                                                                   # frdc-op-smoke
frdc --format text report refs --key johansen --format bibtex                                                      # frdc-op-smoke
```

## 13. MCP Server Client Configuration (`serve`, `control`)

Pick the leanest tool topology for your agent's context budget: `minimal` (6 tools, ~1.1k tok), domain-scoped `all` (`5 + k` tools), or `flat` (`<= 64` leaf tools):

```json
{
  "mcpServers": {
    "friedman": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "minimal"],
      "env": {
        "FRDC_DATA_ROOT": "/path/to/workspace",
        "FRDC_MAX_OUTPUT_BYTES": "65536"
      }
    }
  }
}
```

Alternative args: `["serve", "--mcp", "--mode", "all", "--pillars", "multivariate,structural"]` (`7` tools) or `["serve", "--mcp", "--mode", "flat", "--ops", "estimate.multivariate.var,irf,forecast.run"]` (`8` tools). On `initialize`, the server automatically delivers `instructions` plus zero-Julia `resources/read` for `frdc://docs/{quickref,footguns,recipes,skill}` and `frdc://schema/{op_id}`.
