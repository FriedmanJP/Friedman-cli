# Verified Agent Recipes (`frdc` v2.0.0)

Copy-paste commands verified against live `Friedman` v2.0.0 (`MacroEconometricModels.jl` `=2.1.3`) across all 11 domain pillars and `control`.

## 1. Progressive Discovery (`control`)

```bash
frdc schema                                  # Depth 0: 12 pillars & op counts
frdc schema --pillar structural              # Depth 1: all 34 structural ops
frdc schema --search "cointegration"         # Ranked BM25 search
frdc schema --op estimate.multivariate.var   # Depth 2: Draft 2020-12 JSON Schema
```

## 2. Data, Simulation & Handle Provenance (`data`, `core`)

```bash
# Inspect 13 bundled datasets (bare name on data.example; colon-prefix on compute ops)
frdc data example --list
frdc data example --dataset denmark --save ws.jld2#denmark

# Simulate synthetic VAR(1) data with deterministic seed
frdc data simulate --dgp var --n-obs 200 --n-vars 3 --seed 7 --save sim.jld2

# Inspect bundle keys, handle metadata, and compare two fitted models side-by-side
frdc handle keys --handle ws.jld2
frdc handle info --handle sim.jld2
frdc estimate multivariate var --data :denmark --lags 1 --save ws.jld2#var1
frdc estimate multivariate var --data :denmark --lags 2 --save ws.jld2#var2
frdc handle compare --handles ws.jld2#var1,ws.jld2#var2 --metrics aic,bic,loglik
```

## 3. HAC / Long-Run Variance & Spatial Inference (`math`)

```bash
frdc math lrvar --data :denmark --col LRM --kernel bartlett --prewhiten
```

## 4. Univariate Filters & Time-Series Models (`timeseries`)

```bash
frdc filter hp --data :gnp_hamilton --lambda 1600 --save hp.jld2
frdc estimate timeseries arima --data :nile --ar-order 1 --diff-order 1 --ma-order 1 --save arima.jld2
frdc estimate timeseries garch --data :gnp_hamilton --save garch.jld2
```

## 5. Multivariate VAR, Local Projections & Post-Estimation (`multivariate`)

```bash
# Fit VAR(2) on :denmark into a workspace bundle
frdc estimate multivariate var --data :denmark --cols LRM,LRY,IBO,IDE --lags 2 --save ws.jld2#var2

# Leading global --horizons slices output; trailing op --horizons H computes horizons 0..H-1 (so 20 covers 0..19 including 12)
frdc --horizons 0,1,4,8,12 irf --handle ws.jld2#var2 --horizons 20 \
  --method cholesky --ci-method bootstrap --n-boot 200 --save ws.jld2#irf

# Unconditional forecast & Jordà Local Projections
frdc forecast run --handle ws.jld2#var2 --horizons 8
frdc estimate multivariate lp --data :mp_shocks --shock 1 --horizons 12 --save lp.jld2
```

## 6. Cross-Section OLS, Panel FE & Staggered DiD (`regression`)

Note exact column names (`stack.loss` with dot on `:stackloss`) and exact `--method callaway_santanna` choice:

```bash
frdc estimate regression reg --data :stackloss --depvar stack.loss --save ols.jld2
frdc estimate regression panel-reg --data :grunfeld --depvar invest --model fe --twoway --cov-type cluster --save fe.jld2
frdc estimate regression did --data :mpdta --outcome lemp --treatment first_treat \
  --method callaway_santanna --save did.jld2
```

## 7. Unit Root, Cointegration & Panel Diagnostics (`teststat`)

```bash
frdc test adf --data :denmark --col LRM --trend constant
frdc test johansen --data :denmark --cols LRM,LRY,IBO,IDE --lags 2
frdc test pesaran-cips --data :pwt --col rgdpe --lags auto
```

## 8. Input-Output & Baqaee-Farhi Production Networks (`io`)

Note: `LeontiefModel` and `GhoshModel` are non-serializable — omit `--save` on `io.leontief` or persist parent `IOData` / `ProductionNetwork`:

```bash
frdc io leontief --handle :wiot
frdc io bf network --handle :wiot --sigma 0.5 --save net.jld2
frdc io bf hulten --handle net.jld2
```

## 9. Structural Macro, DSL, `--scout` & Policy Counterfactual (`structural`)

```bash
# Discover 48 presets/blocks, load and solve first-order perturbation
frdc structural preset --list
frdc structural preset --name smets_wouters_2007 --save sw.jld2
frdc structural solve --handle sw.jld2 --solver perturbation --order 1 --save sw_sol.jld2

# Inline Mode B zero-eval DSL model (Unicode parameters allowed)
frdc structural build --code '@model begin @parameters begin β=0.99; ρ=0.9; σ=0.01 end; @variables begin y; a end; @shocks begin ε end; @equations begin y[t]=a[t]; a[t]=ρ*a[t-1]+σ*ε[t] end end' --save tiny.jld2

# Fast --scout pilot before full Bayesian SMC estimation with checkpointing
frdc structural estimate --economy sw.jld2 --data obs.csv --observe "y,pinf,robs" \
  --priors priors.json --estimator smc --scout
frdc structural estimate --economy sw.jld2 --data obs.csv --observe "y,pinf,robs" \
  --priors priors.json --estimator smc --estimator-opts '{"n_smc":500}' \
  --checkpoint-to sw_post.jld2 --async

# Empirical policy causal effects (--policy-shocks accepts CSV on CLI, string array ["1"] in JSON)
frdc structural policy causal-effects --handle ws.jld2#irf --policy-shocks 1 \
  --outcomes '{"pi":"IBO","y":"LRY"}' --instruments '["IDE"]' --save ce.jld2
```

## 10. Single-Shot Parallel DAG (`run`)

Pass inline JSON, `@pipeline.json`, or `--spec -` on stdin. Wave 1 runs `fit` (`emit: false`); Wave 2 fans out `irf` (VAR `irf` computes `H` horizons indexed `0..H-1`, so `"horizons": 20` covers `0..19` including `12`) and `forecast.run` concurrently over zero-copy `$fit`:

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
      "persist": "ws.jld2#var2",
      "emit": false
    },
    {
      "id": "irf",
      "op": "irf",
      "params": { "handle": "$fit", "horizons": 20, "method": "cholesky" },
      "plot": { "out": "irf.svg", "theme": "default" },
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

Use valid `woodford_2003` kwargs (`rho`, `r`, `precision`, `sigma`) and **always inspect `tables[1].columns.status` and `warnings[]`** because `sweep` exits `0` even when grid points fail:

```bash
frdc sweep --preset woodford_2003 \
  --grid '{"rho":[0.7,0.8,0.9],"r":{"min":0.7,"max":0.9,"steps":3}}' \
  --metrics determined,residual_norm --homotopy --save-bundle sweep.jld2

# Detached async job (requires Overwatch) + zero-polling wait
frdc job submit --op estimate.multivariate.bvar \
  --params '{"data":":denmark","lags":2,"n_draws":2000}' --save bvar.jld2
frdc job wait <job_id> --emit-result
```

## 12. Headless Plotting (`plotting`) & Tri-Backend Reporting (`reporting`)

```bash
frdc plot --handle ws.jld2#irf --describe
frdc plot --handle ws.jld2#irf --out irf.svg --theme dark
frdc --format latex report --handle ws.jld2#var2
frdc --format text report refs --key johansen --format bibtex
```

## 13. MCP Server Configurations (`serve --mcp`)

| Target Profile | `args` | Exposed Tools |
|:---|:---|:---|
| Minimal context | `["serve","--mcp","--mode","minimal"]` | `6` (`discover`, `exec`, `run_dag`, `handle`, `job`, `sweep`) |
| Scoped pillars | `["serve","--mcp","--mode","all","--pillars","multivariate,structural"]` | `7` (`5` core control + `2` pillar routers) |
| Full default | `["serve","--mcp","--mode","all","--pillars","all"]` | `18` (`7` control + `11` pillar routers) |
| Direct leaf tools | `["serve","--mcp","--mode","flat","--ops","estimate.multivariate.var,irf,forecast.run"]` | `8` (`5` control + `3` leaf tools; cap `<= 64`) |

Always configure `env` with `"FRDC_DATA_ROOT": "/abs/workspace"` and `"FRDC_MAX_OUTPUT_BYTES": "65536"`.
