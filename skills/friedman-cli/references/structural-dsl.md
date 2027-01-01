# Structural Macro, Mode A JSON & Mode B Zero-`eval` DSL (`frdc` v2.1.2)

Reference for the `structural` pillar (`38` operations, `48` presets/blocks = `33` canonical models across `9` families + `7` shared `Presets` blocks + `8` modular SAM blocks).

## 1. Mode A (Pure JSON) vs Mode B (Zero-`eval` `.jl` DSL)

| Dimension | Mode A — Declarative JSON | Mode B — Zero-`eval` `.jl` AST Sandbox |
|:---|:---|:---|
| Entrypoint | `structural.build --spec '{...}'` / `--spec-file m.json` | `structural.build --code '...'` / `--dsl m.jl` |
| Expectations | `E_expect(...)` **or** Unicode `𝔼[...]` (`E_expect` rewrite is **JSON-only**) | Unicode `𝔼[...]` **only** (`E_expect` in `@equations` fails `spec/invalid`; bare hits `usage/dsl-sandbox-denied`) |
| Presets & Blocks | `"kind": "preset"` or `"economy"` / `"blocks"` JSON specs (`ge_unknowns`, `ge_targets`, `ge_shocks` supported) | `Presets.<name>(...)` for 40 `MEM.Presets` exports; **bare** top-level calls for 8 SAM blocks |
| Info structures | `full`, `shannon`, `sticky`, `cognitive`, `noisy` (`build_info_structure`) | `FullInformation`, `Shannon`, `StickyInformation`, `CognitiveDiscounting`, `NoisyChannel(...; signal=...)` |
| Priors, Obs & Moments | `build_observation_from_json`, `build_priors_from_json` (marginals + `MvNormal` `JointPrior`); `--priors`/`--observe`/`--moments`/`--moments-vcov` accept handle paths, JSON strings, or inline JSON objects (`:handle_or_json`) | `@observe`, `@priors`, `NormalMS`/`BetaMS`/`GammaMS`/`InvGamma1MS`/`InvGamma2MS`/`UniformMS`, `JointPrior` |

### 9 Preset Model Families (33 Models) & 15 Reusable Blocks
Discover exact `--overrides` kwargs via `frdc structural preset --list` (all 48 entries use **ASCII** kwargs) and inspect live parameters across all block-based presets and Mode A/B economies via `frdc handle show --handle econ.jld2 --view parameters`:
- **`dsge`** (1): `smets_wouters_2007`
- **`ha`** (7): `bewley_banks`, `dcegm_retirement`, `huggett`, `khan_thomas`, `krusell_smith`, `one_asset_hank`, `two_asset_hank`
- **`ct_olg`** (4): `blanchard_olg`, `continuous_aiyagari`, `kmv_two_asset`, `lifecycle_olg`
- **`macro_finance`** (4): `bansal_yaron_2004`, `basu_bundick_2017`, `caldara_ez_rbc`, `rudebusch_swanson_2012`
- **`sovereign`** (3): `arellano_2008`, `chatterjee_eyigungor_2012`, `hatchondo_martinez_2009`
- **`sam`** (4): `cet_2016_sam`, `dmp_hagedorn_manovskii_2008`, `dmp_shimer_2005`, `hank_sam_gkn`
- **`ri`** (3): `luo_2008`, `mackowiak_wiederholt_2009`, `sims_2003`
- **`ge_ri`** (4): `afrouzi_yang_2021`, `hank_ri`, `mackowiak_wiederholt_2015`, `woodford_2003`
- **`sticky_info`** (3): `mankiw_reis_2002`, `mankiw_reis_2007`, `trabandt_2007`
- **7 shared `Presets.*` blocks**: `asset_market_block`, `bond_market_block`, `cobb_douglas_firm_block`, `credit_market_block`, `kt_wage_clearing_block`, `two_asset_firm_block`, `two_asset_market_block`
- **8 bare top-level SAM blocks** (call directly in DSL, NOT `Presets.*`): `cet_alternating_offer_wage_block`, `cobb_douglas_matching_block`, `dmp_job_creation_block`, `dmp_labor_flow_block`, `drw_matching_block`, `gertler_trigari_wage_block`, `hall_wage_norm_block`, `nash_wage_block`

## 2. Mode B Zero-`eval` DSL Sandbox Grammar & Budgets

Executes via a 3-stage capability-bound AST interpreter with zero `Core.eval` and zero world-age churn.

- **5 top-level macros**: `@model`, `@block`, `@agent`, `@observe`, `@priors`.
- **27 sub-macros**: `@inputs`, `@outputs`, `@parameters`, `@variables`, `@var`, `@shocks`, `@information`, `@equations`, `@steady_state`, `@calibrate`, `@constraints`, `@optimize`, `@objective`, `@choose`, `@subject_to`, `@time`, `@states`, `@state`, `@discrete`, `@controls`, `@transition`, `@drift`, `@terminal`, `@demographics`, `@aggregate`, `@prefilter`, `@covariance`.
- **Hard sandbox budgets** (violations throw `usage/dsl-sandbox-denied`, exit `2`):
  - Source size `<= 512 KiB`, AST nodes `<= 25,000`, AST depth `<= 64`, eval steps `<= 200,000`, comprehension/loop iterations `<= 10,000`, array/concat allocation length `<= 100,000`, tuple length `<= 1,024`.
- **Allowed math/macro helpers**: `@optimize recursive=EpsteinZin(...)`, `expm1_div`, `TwoStateEmployment`, `Rouwenhorst`, `Tauchen`, `PoissonJump`, `DiscreteMarkov`, `DoubleExpGrid`/`GeometricGrid`/`UniformGrid`/`PowerGrid`, pure-data sovereign costs (`ArellanoCost`, `QuadraticCost`, `ProportionalCost`) and lenders (`RiskNeutralLender`, `RiskAverseLender`).
- **Strictly banned** (`usage/dsl-sandbox-denied`): function definitions (`function`, `->`, `do`), `for`/`while` (except `for` emitted inside `@priors`), `import`/`using`/`module`/`struct`/`const`/`global`/`try`/`quote`/`$`, `eval`/`include`/`ENV`/`ccall`/`Base`/`Core`/`Sys`/`Main`/`Distributed`, and closure-bearing `MarkovTransition` or `CallableDefaultCost`.

## 3. Solvers (16), Estimators (10) & Nonlinear Filters (4)

- **16 canonical solvers (`structural.solve --solver`)**: `perturbation`, `egm`, `two_asset_egm`, `dcegm`, `howard_vfi`, `upwind_hjb`, `lifecycle_egm`, `ssj`, `reiter`, `krusell_smith`, `projection`, `pfi`, `vfi`, `rational_inattention`, `sticky_info`, `dispersed_info`.
- **10 canonical estimators (`structural.estimate --estimator`)** — **NOTE exact hyphenated CLI choices**:
  `mle`, `rwmh`, `hmc`, `nuts`, `smc`, `smc2`, **`dsge-var`**, **`irf-matching`**, `smm`, **`analytical-gmm`**.
- **Critical `--estimator-opts` constructor traps** (`usage/invalid-estimator-option`, `fixable_by_args = true`, `retryable = false`, single-op RFC 6902 `move` patch under `/params/estimator_opts/...`, or `remove` if target exists):
  - `hmc` / `nuts`: use **`burnin`** (never `n_warmup`).
  - `smc`: use **`n_smc`** (never `n_particles`).
  - `smc2`: uses both **`n_smc`** and **`n_particles`**.
  - `dsge-var`: uses **`n_particles`** (never `n_smc`).
  - `irf-matching` / `smm` / `analytical-gmm`: valid `weighting` values are `identity`, `diagonal`, `two_step`, `optimal`, `efficient`; pass empirical target moments and optional covariance via `--moments` and `--moments-vcov` (IRF/Array `.jld2` handle, CSV/TSV matrix, or 1D/2D/3D JSON array; preserved across `--resume-from`).
- **4 nonlinear DSGE filters (`structural.likelihood --method` / `structural.estimate --filter`)**: `inversion`, `qkf`, `ckf`, `tpf` (**`tpf` requires `--measurement-error`**); `structural.smoother` is the linear Durbin–Koopman RTS Kalman smoother.
- **OccBin, `Reiter`, BK guard & perturbation pruning**: `reiter` accepts `capital_timing` (`auto`, `end_of_period`, `predetermined`) in `--solver-opts`. Indeterminate `DSGESolution` handles fail `irf`/`fevd`/`structural.simulate` with `model/dsge-solve` unless `--allow-indeterminate` is passed. `structural.occbin` defaults to `--no-anticipated` (`anticipated = false`, GI-2015 sequential unanticipated multi-shock path; pass `--anticipated` for perfect foresight), supports `--curb-retrench`, and accepts parameter-symbol RHS bounds (e.g. `i[t] >= i_min`). Higher-order perturbation always uses pruned state-space evaluation (`--no-pruning` is unsupported, exit `2`).

## 4. `--problem-only`, `--scout`, Checkpoints & Parallel Execution

| Step | Command Pattern | Behavior |
|:---|:---|:---|
| 1. Build reusable problem | `structural.estimate --economy e.jld2 --data obs.csv --observe ... --priors ... --problem-only --save prob.jld2` | Persists `EstimationProblem`; downstream estimation can omit `--data` |
| 2. Fast `--scout` pilot | `structural.estimate --economy prob.jld2 --estimator smc --scout` | Clamps draws (`rwmh/hmc/nuts`: `n_draws<=40, burnin<=10, n_chains=1`; `smc`: `n_smc<=40, max_stages<=8`; `smc2`: `n_smc<=32, n_particles<=64, max_stages<=6`; `dsge-var`: `n_draws<=40, n_particles<=40`; `smm`: `max_iter<=20, n_sim<=2, T_sim<=100`; `mle`: `max_iter<=25`); returns `finite_loglik` + `recommended_params` |
| 3. Full run + checkpoint | `--estimator smc --estimator-opts '{"n_smc":500}' --checkpoint-to ckpt.jld2 --async` | Saves warm-startable checkpoint; resume via `--resume-from ckpt.jld2`; `structural.predictive --mode check` supports `--cols` and auto-subsets `--data` by `obj.observables` |
| 4. Parallelism | `--parallel auto\|threads\|distributed --dist-workers N` | Default `auto` uses threads (zero `Distributed` load); `distributed` requires `>= 32 GiB` host RAM or `FRDC_WORKER_MEM_BUDGET_MB >= 750 * N` |

## 5. Policy Counterfactuals & Optimal Policy Perturbations (OPP)

- **Structural news matrix**: `structural.policy.news-matrix --handle econ.jld2 --policy-shock eps_r --outcomes '{"pi":"pi","y":"y"}' --horizon 40` -> `PolicyCausalEffects`.
- **Empirical causal effects**: `structural.policy.causal-effects --handle ws.jld2#irf --policy-shocks 1 --outcomes '{"pi":"IBO","y":"LRY"}' --instruments '["IDE"]' [--normalize unit]` (in JSON `--params`/DAG, pass `"policy_shocks": ["1"]`).
- **McKay–Wolf counterfactuals**: `structural.policy.counterfactual-rule --action rule|forecast|history|moments|behavioral --causal-effects ce.jld2 --mode news|surprise [--floor ...] [--cognitive-discount m] --rule '{"type":"taylor"|"stack",...}'`.
- **v2.2.2+ policy extensions**: `structural.policy.optimal` (`--action policy|rule`), `structural.policy.modesty` (`ModestyDiagnostic`), `structural.policy.lucas-wedge` (`LucasWedgeDecomposition`), `structural.policy.spanning` (`SpanningDiagnostic`).
- **Barnichon–Mesters OPP**: `structural.policy.opp --action opp|constrained|sensitivity|loss --causal-effects ce.jld2 --forecast fc.jld2 --loss '{"type":"quadratic",...}'` (`--action constrained` returns plottable `ConstrainedOPPResult` directly).
- **Model averaging & DSGE-vs-SVAR audit**: `structural.policy.model-average --action average|compare-svar`.
