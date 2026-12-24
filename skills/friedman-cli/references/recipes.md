# Verified Agent Recipes (`frdc` v2.1.0)

Copy-paste commands verified against live `Friedman` v2.1.0 (`MacroEconometricModels.jl` `=2.2.0`) across all 11 domain pillars and `control`.

## 1. Progressive Discovery (`control`)

```bash
frdc schema                                  # frdc-c99-smoke
frdc schema --pillar structural              # frdc-c99-smoke
frdc schema --search "cointegration"         # frdc-c99-smoke
frdc schema --op estimate.multivariate.var   # frdc-c99-smoke
```

## 2. Data, Simulation & Handle Provenance (`data`, `core`)

```bash
# 23 bundled datasets (bare on data.example; colon on compute; --dgp-params on data.simulate --list)
frdc data example --list                                                             # frdc-op-smoke
frdc data example --dataset denmark --save ws.jld2#denmark                           # frdc-op-smoke

# Simulate synthetic VAR(1) data with deterministic seed
frdc data simulate --dgp var --n-obs 200 --n-vars 3 --seed 7 --save sim.jld2         # frdc-op-smoke

# Inspect bundle keys, handle metadata, and compare two fitted models side-by-side
frdc handle keys --handle ws.jld2                                                    # frdc-op-smoke
frdc handle info --handle sim.jld2                                                   # frdc-op-smoke
frdc estimate multivariate var --data :denmark --lags 1 --save ws.jld2#var1          # frdc-op-smoke
frdc estimate multivariate var --data :denmark --lags 2 --save ws.jld2#var2          # frdc-op-smoke
frdc handle compare --handles ws.jld2#var1,ws.jld2#var2 --metrics aic,bic,loglik     # frdc-op-smoke
```

## 3. HAC / Long-Run Variance & Spatial Inference (`math`)

```bash
frdc math lrvar --data :denmark --col LRM --kernel bartlett --prewhiten              # frdc-op-smoke
```

## 4. Univariate Filters & Time-Series Models (`timeseries`)

```bash
frdc filter hp --data :gnp_hamilton --lambda 1600 --save hp.jld2                                       # frdc-op-smoke
frdc estimate timeseries arima --data :nile --ar-order 1 --diff-order 1 --ma-order 1 --save arima.jld2 # frdc-op-smoke
frdc data simulate --dgp garch_family --n-obs 250 --seed 7 --save garch_data.jld2                      # frdc-op-smoke
frdc estimate timeseries garch --data garch_data.jld2 --save garch.jld2                                # frdc-op-smoke
```

## 5. Multivariate VAR, Local Projections & Post-Estimation (`multivariate`)

```bash
# Fit VAR(2) on :denmark into a workspace bundle
frdc estimate multivariate var --data :denmark --cols LRM,LRY,IBO,IDE --lags 2 --save ws.jld2#var2     # frdc-op-smoke

# Leading global --horizons slices output; trailing op --horizons H computes horizons 0..H-1 (Bayesian handles also accept --n-draws posterior subsampling)
frdc --horizons 0,1,4,8,12 irf --handle ws.jld2#var2 --horizons 20 \
  --method cholesky --ci-method bootstrap --n-boot 200 --save ws.jld2#irf                              # frdc-op-smoke

# Unconditional forecast & Jordà Local Projections (drop sample-boundary NaNs from :mp_shocks first)
frdc forecast run --handle ws.jld2#var2 --horizons 8                                                   # frdc-op-smoke
frdc data dropna --handle :mp_shocks --vars ygap,infl,ffr,rr --save mp_clean.jld2                      # frdc-op-smoke
frdc estimate multivariate lp --data mp_clean.jld2 --cols ygap,infl,ffr,rr --shock rr --horizons 8 --save lp.jld2  # frdc-op-smoke
```

## 6. Cross-Section OLS, Panel FE & Staggered DiD (`regression`)

Note exact column names (`stack.loss` with dot on `:stackloss`) and exact `--method callaway_santanna` choice:

```bash
frdc estimate regression reg --data :stackloss --depvar stack.loss --save ols.jld2                     # frdc-op-smoke
frdc estimate regression panel-reg --data :grunfeld --depvar invest --model fe --twoway --cov-type cluster --save fe.jld2  # frdc-op-smoke
frdc estimate regression did --data :mpdta --outcome lemp --treatment first_treat \
  --method callaway_santanna --save did.jld2                                                           # frdc-op-smoke
```

## 7. Unit Root, Cointegration & Panel Diagnostics (`teststat`)

```bash
frdc test adf --data :denmark --col LRM --trend constant                                               # frdc-op-smoke
frdc test johansen --data :denmark --cols LRM,LRY,IBO,IDE --lags 2 --cv-source mackinnon               # frdc-op-smoke
frdc test pesaran-cips --data :pwt --col rgdpe --lags auto                                             # frdc-op-smoke
```

## 8. Input-Output & Baqaee-Farhi Production Networks (`io`)

Note: `LeontiefModel` and `GhoshModel` are non-serializable — omit `--save` on `io.leontief` or persist parent `IOData` / `ProductionNetwork`:

```bash
frdc io leontief --handle :wiot                                                                        # frdc-op-smoke
frdc io bf network --handle :wiot --sigma 0.5 --save net.jld2                                          # frdc-op-smoke
frdc io bf hulten --handle net.jld2                                                                    # frdc-op-smoke
```

## 9. Structural Macro, DSL, `--scout` & Policy Counterfactual (`structural`)

```bash
# Discover 48 presets/blocks (--overrides keys), load and solve first-order perturbation
frdc structural preset --list                                                                          # frdc-op-smoke
frdc structural preset --name smets_wouters_2007 --save sw.jld2                                        # frdc-op-smoke
frdc structural solve --handle sw.jld2 --solver perturbation --order 1 --save sw_sol.jld2              # frdc-op-smoke

# Inline Mode B zero-eval DSL model (Unicode parameters allowed)
frdc structural build --code '@model begin @parameters begin β=0.99; ρ=0.9; σ=0.01 end; @variables begin y; a end; @shocks begin ε end; @equations begin y[t]=a[t]; a[t]=ρ*a[t-1]+σ*ε[t] end end' --save tiny.jld2  # frdc-op-smoke

# Fast --scout pilot + checkpointed SMC (illustrative local obs.csv/priors.json)
frdc structural estimate --economy sw.jld2 --data obs.csv --observe "y,pinf,robs" \
  --priors priors.json --estimator smc --scout
frdc structural estimate --economy sw.jld2 --data obs.csv --observe "y,pinf,robs" \
  --priors priors.json --estimator smc --estimator-opts '{"n_smc":500}' \
  --checkpoint-to sw_post.jld2 --async

# Empirical policy causal effects (--policy-shocks accepts CSV on CLI, string array ["1"] in JSON)
frdc structural policy causal-effects --handle ws.jld2#irf --policy-shocks 1 \
  --outcomes '{"pi":"IBO","y":"LRY"}' --instruments '["IDE"]' --horizon 8 --save ce.jld2               # frdc-op-smoke
```

## 10. Single-Shot Parallel DAG (`run`)

Pass inline JSON, `@pipeline.json`, or `--spec -` on stdin. Wave 1 runs `fit` (`emit: false`); Wave 2 fans out `irf` (VAR `irf` computes `H` horizons indexed `0..H-1`, so `"horizons": 20` covers `0..19` including `12`) and `forecast.run` concurrently over zero-copy `$fit`:

<!-- frdc-dag-smoke -->
```bash
frdc run --spec - <<'EOF'
{
  "schema_version": 2,
  "seed": 42,
  "on_error": "fail_fast",
  "nodes": [
    {
      "id": "fit",
      "op": "estimate.multivariate.var",
      "params": { "data": ":denmark", "cols": ["LRM", "LRY", "IBO", "IDE"], "lags": 2 },
      "persist": "dag_ws.jld2#var2",
      "emit": false
    },
    {
      "id": "irf",
      "op": "irf",
      "params": { "handle": "$fit", "horizons": 20, "method": "cholesky" },
      "plot": { "out": "dag_irf.svg", "theme": "default" },
      "emit": { "horizons": [0, 1, 4, 8, 12] }
    },
    {
      "id": "fc",
      "op": "forecast.run",
      "params": { "handle": "$fit", "horizons": 8 },
      "report": "latex"
    }
  ]
}
EOF
```

## 11. Homotopy Parameter Sweep (`sweep`) & Async Jobs (`job.*`)

Use valid `woodford_2003` kwargs (`rho`, `r`, `precision`, `sigma`) and **always inspect 0-based `tables[0].columns.status` and `warnings[]`** because `sweep` exits `0` even when grid points fail:

```bash
frdc sweep --preset woodford_2003 \
  --grid '{"rho":[0.7,0.8,0.9],"r":{"min":0.7,"max":0.9,"steps":3}}' \
  --metrics determined,residual_norm --homotopy --save-bundle sweep.jld2                                 # frdc-op-smoke

# Detached async job (requires Overwatch) + zero-polling wait
frdc job submit --op estimate.multivariate.bvar \
  --params '{"data":":denmark","lags":2,"n_draws":2000}' --save bvar.jld2
frdc job wait <job_id> --emit-result
```

## 12. Headless Plotting (`plotting`) & Tri-Backend Reporting (`reporting`)

```bash
# v2.2.0: data.{diagnose-missing,impute*,pool-mi}, structural.policy.{optimal,modesty,lucas-wedge,spanning}
frdc plot --handle ws.jld2#irf --describe                                                              # frdc-op-smoke
frdc plot --handle ws.jld2#irf --out irf.svg --theme dark                                              # frdc-op-smoke
frdc --format latex report --handle ws.jld2#var2                                                       # frdc-op-smoke
frdc --format text report refs --key johansen --format bibtex                                          # frdc-op-smoke
```

## 13. MCP Server Configurations (`serve --mcp`)

| Target Profile | `args` | Exposed Tools |
|:---|:---|:---|
| Minimal context | `["serve","--mcp","--mode","minimal"]` | `6` (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_job`, `frdc_sweep`) |
| Scoped pillars | `["serve","--mcp","--mode","all","--pillars","multivariate,structural"]` | `7` (`5` core control + `2` pillar routers) |
| Full default | `["serve","--mcp","--mode","all","--pillars","all"]` | `18` (`7` control + `11` pillar routers) |
| Direct leaf tools | `["serve","--mcp","--mode","flat","--ops","estimate.multivariate.var,irf,forecast.run"]` | `8` (`5` control + `3` leaf tools; cap `<= 64`) |

Always set `"FRDC_DATA_ROOT"` and `"FRDC_MAX_OUTPUT_BYTES": "65536"`.
