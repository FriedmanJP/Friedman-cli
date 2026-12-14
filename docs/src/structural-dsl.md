# [Structural Macro & DSL](@id structural-dsl)

Pillar 8 (`structural`, bitmask `0x0080`, **34 operations**) wraps the complete `MacroEconometricModels v2.1.1` structural macroeconomics suite: representative-agent DSGE, Epstein–Zin macro-finance, sticky/dispersed information and general-equilibrium rational inattention (GE-RI), DMP/SAM search-and-matching labor markets, sovereign default, heterogeneous-agent economies (HANK, HANK-RI, HANK-SAM, Huggett, Krusell–Smith, Khan–Thomas, OLG, continuous-time HJB–KFE), Bayesian & moment-based structural estimation with nonlinear DSGE filters, and policy counterfactuals.

Models can be specified in two fully supported, zero-`eval` modes:

- **Mode A (Pure JSON)**: Instantiate any of the **33 canonical Presets** or **15 reusable blocks** (**48** catalog entries = `40` `MEM.Presets` + `8` top-level modular DMP/SAM `EquationBlock` constructors), or define custom economies, observations, priors, and information structures in pure JSON.
- **Mode B (Zero-`eval` `.jl` DSL Sandbox)**: Write native `MacroEconometricModels` `@model`, `@block`, `@agent`, `@observe`, and `@priors` definitions executed by a 3-stage capability-bound AST interpreter with zero `Core.eval` and zero world-age churn.

---

## Pillar 8 Operation Surface (34 Operations)

| Subdomain | Operations |
|---|---|
| **Build, Solve & Diagnostics (`14`)** | `structural.preset`, `structural.build`, `structural.compile`, `structural.steady-state`, `structural.solve`, `structural.transition`, `structural.simulate`, `structural.abcd`, `structural.determinacy`, `structural.update-params`, `structural.information`, `structural.ssj-jacobian`, `structural.occbin`, `structural.ha-diagnostics` |
| **Macro-Finance, Information, Filtering & Sovereign Analytics (`9`)** | `structural.stochastic-steady-state`, `structural.asset-pricing`, `structural.sticky-truncate`, `structural.autocovariance`, `structural.likelihood`, `structural.smoother`, `structural.sovereign-moments`, `structural.debt-laffer`, `structural.default-event-study` |
| **Empirical & Bayesian (`6`)** | `structural.observe`, `structural.priors`, `structural.estimate`, `structural.posterior-summary`, `structural.predictive`, `structural.identification` |
| **Policy Counterfactuals & OPP (`5`)** | `structural.policy.news-matrix`, `structural.policy.causal-effects`, `structural.policy.counterfactual-rule`, `structural.policy.opp`, `structural.policy.model-average` |

---

## [Mode A — Pure JSON Specifications, Presets, Solvers & Estimators](@id structural-mode-a)

### 33 Canonical Presets & 15 Reusable Blocks (48 Catalog Entries)

List all 48 built-in models and blocks (`40` `MacroEconometricModels.Presets` exports plus `8` top-level modular DMP/SAM `EquationBlock` constructors) together with their live accepted keyword overrides via `frdc structural preset --list`.

#### Canonical Model Presets (`33`)

| Preset Name | Family | Summary |
|---|---|---|
| `smets_wouters_2007` | `dsge` | Smets–Wouters (2007) medium-scale New Keynesian DSGE economy |
| `caldara_ez_rbc` | `macro_finance` | Caldara et al. (2012) recursive Epstein–Zin RBC economy |
| `bansal_yaron_2004` | `macro_finance` | Bansal–Yaron (2004) long-run risks Epstein–Zin asset-pricing economy |
| `rudebusch_swanson_2012` | `macro_finance` | Rudebusch–Swanson (2012) sticky-price NK Epstein–Zin bond-pricing economy |
| `basu_bundick_2017` | `macro_finance` | Basu–Bundick (2017) sticky-price NK DSGE with demand uncertainty |
| `mankiw_reis_2002` | `sticky_info` | Mankiw–Reis (2002) Sticky-Information Phillips Curve economy |
| `mankiw_reis_2007` | `sticky_info` | Mankiw–Reis (2007) three-sector pervasive sticky-information DSGE |
| `trabandt_2007` | `sticky_info` | Trabandt (2007) habit-augmented sticky-information NK DSGE |
| `mackowiak_wiederholt_2015` | `ge_ri` | Maćkowiak–Wiederholt (2015) GE business-cycle rational inattention DSGE |
| `afrouzi_yang_2021` | `ge_ri` | Afrouzi–Yang (2021) dynamic GE rational inattention Phillips curve economy |
| `woodford_2003` | `ge_ri` | Woodford (2003) exogenous dispersed-information beauty-contest economy |
| `hank_ri` | `ge_ri` | One-asset HANK economy with rationally inattentive households |
| `sims_2003` | `ri` | Sims (2003) linear-quadratic-Gaussian rational inattention model |
| `luo_2008` | `ri` | Luo (2008) permanent-income rational inattention consumption model |
| `mackowiak_wiederholt_2009` | `ri` | Maćkowiak–Wiederholt (2009) rational inattention price-setting model |
| `dmp_shimer_2005` | `sam` | Shimer (2005) baseline DMP search-and-matching labor-market economy |
| `dmp_hagedorn_manovskii_2008` | `sam` | Hagedorn–Manovskii (2008) small-surplus DMP search-and-matching economy |
| `cet_2016_sam` | `sam` | Christiano–Eichenbaum–Trabandt (2016) alternating-offer NK-SAM DSGE |
| `hank_sam_gkn` | `sam` | Gornemann–Kuester–Nakajima (2021) HANK-SAM economy with unemployment risk |
| `arellano_2008` | `sovereign` | Arellano (2008) one-period sovereign default and bond-pricing economy |
| `chatterjee_eyigungor_2012` | `sovereign` | Chatterjee–Eyigungor (2012) long-term sovereign default economy |
| `hatchondo_martinez_2009` | `sovereign` | Hatchondo–Martinez (2009) long-duration interpolated sovereign default economy |
| `huggett` | `ha` | Huggett (1993) pure-exchange incomplete-markets economy |
| `krusell_smith` | `ha` | Krusell–Smith (1998) heterogeneous-agent RBC economy |
| `one_asset_hank` | `ha` | One-asset heterogeneous-agent New Keynesian economy |
| `two_asset_hank` | `ha` | Two-asset liquid/illiquid heterogeneous-agent New Keynesian economy |
| `khan_thomas` | `ha` | Khan–Thomas (2008) lumpy-investment heterogeneous-plant economy |
| `bewley_banks` | `ha` | Heterogeneous intermediary economy (Jamilov–Monacelli) |
| `dcegm_retirement` | `ha` | Discrete-continuous retirement choice economy (Iskhakov et al. 2017) |
| `continuous_aiyagari` | `ct_olg` | Continuous-time Aiyagari HJB–KFE economy (Achdou et al. 2022) |
| `kmv_two_asset` | `ct_olg` | Kaplan–Moll–Violante (2018) continuous-time two-asset HANK economy |
| `blanchard_olg` | `ct_olg` | Blanchard–Yaari perpetual-youth overlapping generations economy |
| `lifecycle_olg` | `ct_olg` | Finite-age life-cycle overlapping generations economy |

#### Reusable Blocks (`15`: `7` `MEM.Presets` Shared Blocks + `8` Modular DMP/SAM Blocks)

| Block Name | Family | Role |
|---|---|---|
| `asset_market_block` | `shared_block` | Aggregate capital and optional labor market-clearing block |
| `bond_market_block` | `shared_block` | Pure-exchange risk-free bond market-clearing block |
| `cobb_douglas_firm_block` | `shared_block` | Competitive Cobb–Douglas production block |
| `credit_market_block` | `shared_block` | Aggregate bank credit market-clearing block |
| `kt_wage_clearing_block` | `shared_block` | Hansen–Rogerson wage market-clearing block |
| `two_asset_firm_block` | `shared_block` | Two-asset Cobb–Douglas firm and fiscal bond block |
| `two_asset_market_block` | `shared_block` | Simultaneous illiquid-capital and liquid-bond market-clearing block |
| `cobb_douglas_matching_block` | `sam_block` | Cobb–Douglas labor-market matching-function block |
| `drw_matching_block` | `sam_block` | Den Haan–Ramey–Watson (2000) probability-bounded matching block |
| `dmp_labor_flow_block` | `sam_block` | DMP labor-flow and optional endogenous separation block |
| `dmp_job_creation_block` | `sam_block` | DMP free-entry job-creation block with optional vacancy ZLB |
| `nash_wage_block` | `sam_block` | Continuous period-by-period Nash wage-bargaining block |
| `hall_wage_norm_block` | `sam_block` | Hall (2005) sticky real-wage norm block |
| `gertler_trigari_wage_block` | `sam_block` | Gertler–Trigari (2009) staggered Nash wage-bargaining block |
| `cet_alternating_offer_wage_block` | `sam_block` | CET (2016) alternating-offer wage-bargaining block |

Instantiate any preset or block with validated keyword `--overrides` and optional pre-GE `--info`:

```bash
frdc structural preset --name huggett \
  --overrides '{"n_a":100,"n_e":5}' \
  --save workspace.jld2#huggett

frdc structural steady-state --handle workspace.jld2#huggett \
  --save workspace.jld2#huggett_ss
```

### Pure JSON Custom Economies, Observations & Priors

`structural.build --spec '{...}'` (or `--spec-file model.json`) builds `Economy`, `ObservationModel`, or `PriorSpec`/`JointPrior` directly through `MacroEconometricModels` IR constructors without any `eval`. Equations support Unicode `𝔼[...]` and ASCII `E_expect(...)` conditional expectations, smooth math helpers (`expm1`, `expm1_div`, `clamp`, `ifelse`), `NoisyChannel` `signal` declarations, and multi-block composition combining custom blocks with `"preset_block"` entries (including all 8 DMP/SAM blocks):

```json
{
  "name": "nk3",
  "linear": true,
  "parameters": { "beta": 0.99, "kappa": 0.15, "phi_pi": 1.5, "rho_a": 0.9 },
  "variables": ["y", "pi", "i", "a"],
  "shocks": ["e_a"],
  "equations": [
    "y[t] = E_expect(y[t+1]) - (i[t] - E_expect(pi[t+1])) + a[t]",
    "pi[t] = beta * E_expect(pi[t+1]) + kappa * y[t]",
    "i[t] = phi_pi * pi[t]",
    "a[t] = rho_a * a[t-1] + e_a[t]"
  ]
}
```

### 16 Canonical Structural Solvers (`structural.solve`)

| Solver (`--solver`) | Aliases | Key `--solver-opts` |
|---|---|---|
| `perturbation` | `gensys`, `klein`, `blanchard_kahn`, `bk`, `sparse_klein` | `order` (`1..3`, pruned by default; order-3 sparse perturbation), `method` |
| `egm` | — | `max_iter`, `tol` |
| `two_asset_egm` | — | `max_iter`, `tol`, `howard_steps` |
| `dcegm` | — | `max_iter`, `tol` |
| `howard_vfi` | — | `max_iter`, `tol`, `howard_steps` *(plus sovereign pass-through `mode`, `damping`, `init_horizon`, `threaded`)* |
| `upwind_hjb` | `hjb` | `max_iter`, `tol`, `dt` |
| `lifecycle_egm` | — | `max_iter`, `tol` |
| `ssj` | — | `T_horizon`, `n_reduced`, `unknowns`, `targets`, `shocks`, `eps`, `endogenous_gain`, `ri_tol`, `ri_max_iter` |
| `reiter` | `winberry` | `n_reduced`, `hh_solver`, `distribution`, `n_moments`, `n_quad` |
| `krusell_smith` | `ks` | `T_sim`, `burnin`, `max_outer`, `seed` |
| `projection` | `chebyshev` | `degree`, `max_iter`, `tol` |
| `pfi` | `time_iteration` | `degree`, `damping`, `max_iter`, `tol` |
| `vfi` | — | `max_iter`, `tol`, `howard_steps` |
| `rational_inattention` | `ri` | `strategic_complementarity`, `horizon`, `method`, `ma_trunc`, `tol`, `max_iter`, `anderson_m` *(supports partial-equilibrium RI & GE-RI)* |
| `sticky_info` | `stickyinfo` | `method`, `max_lag`, `state_trunc`, `trunc`, `likelihood`, `fire_method` |
| `dispersed_info` | `dispersedinfo` | `ma_trunc`, `tol`, `max_iter`, `anderson_m`, `fire_method` |

Sovereign default `Economy` and `EndogenousPricingBlock` handles solve directly via `structural.solve --solver auto` (or `--solver howard_vfi`) with optional sovereign `--solver-opts` (`mode`, `damping`, `howard_steps`, `init_horizon`, `threaded`).

### Extended Structural Analysis, Transitions & Diagnostics

- **Epstein–Zin Macro-Finance & Risky Steady States**:
  - `structural.stochastic-steady-state`: Computes the stochastic (risky) steady state and precautionary shifts (`--method pruned|fixed_point`, `--order`, `--tol`, `--max-iter`, `--steady-state`).
  - `structural.asset-pricing`: Computes annualized equity/bond moments, Hansen–Jagannathan bound, and real/nominal yield curves (`--sdf`, `--risk-free`, `--equity-return`, `--consumption-growth`, `--dividend-growth`, `--inflation`, `--leverage`, `--maturities`, `--annualization`, `--n-gh`, `--n-periods`, `--burnin`, `--order`).
  - `irf` (generic post-estimation): Accepts `--from deterministic_ss|stochastic_ss` and `--sss-method pruned|fixed_point` on higher-order perturbation solutions.
- **Perfect-Foresight Transitions & Multi-Family Simulation**:
  - `structural.transition`: Supports boundary and continuation controls `--initial-state`, `--terminal-state`, `--initial-path` (handle or 2D JSON array), `--warm-start auto|linear|flat`, and `--homotopy`.
  - `structural.simulate`: Supports `StickyInfoSolution`, `DispersedInfoSolution`, `GERISolution` (with `--levels`), and `SovereignDefaultSolution` (with `--n-paths`), alongside DSGE, perturbation (`--antithetic`), projection, HA, SSJ, and RI solutions.
- **Sticky Info, Dispersed Info, GE-RI & Information Diagnostics**:
  - `structural.sticky-truncate`: Lowers a sticky-information `Economy` to a finite cohort-truncation rational-expectations `Economy` (`--trunc J`).
  - `structural.autocovariance`: Computes exact population `MA(∞)` autocovariances from a `StickyInfoSolution` (`--max-lag`).
  - `structural.abcd`: Supports `StickyInfoSolution` (with `--state-trunc`), `DispersedInfoSolution`, and `GERISolution` across `abcd`, `invertibility`, `recoverability`, and `sufficiency`.
  - `structural.information`: Attaches any of five concrete information structures (`full`, `shannon`, `sticky`, `cognitive`, `noisy` — where `NoisyChannel` accepts `precision`, `sigma_v`, or `H`/`Sigma_v`, plus optional `signal` variable) and runs five actions: `attach`, `capacity`, `cg-slope`, `implied-cg-slope` (with `--channel`, `--block`, `--horizon`, `--weights`), and `cg-test` (empirical Coibion–Gorodnichenko regression with Bartlett HAC SEs).
- **DMP/SAM & Heterogeneous-Agent Diagnostics (`structural.ha-diagnostics`)**:
  - Actions: `grid`, `euler`, `htm`, `dist-irf`, `ineq-irf`, `den-haan` (with `--z-channel tfp|effective_capital`), `winberry-atom` (boundary atom + interior moments via `--n-moments` from a handle or `--dist`/`--grid`), and `matching-probs` (validates `[0, 1]` bounds on `f_t`, `q_t` from `--f-path`/`--q-path`/`--theta-path` or a DMP/SAM handle).
- **Sovereign Default Analytics**:
  - `structural.sovereign-moments`: Ergodic sovereign business-cycle, default-frequency, and bond-spread moments (`--t-sim`, `--burnin`, `--n-paths`).
  - `structural.debt-laffer`: Debt-issuance Laffer curve and peak revenue across the debt grid (optional `--y-idx`).
  - `structural.default-event-study`: Pre/post sovereign default episode trajectories (`--pre-window`, `--post-window`, `--t-sim`, `--burnin`).

### 10 Structural Estimators, 4 Nonlinear Filters, Likelihood & Smoother

#### 10 Canonical Estimators (`structural.estimate`)

| Estimator (`--estimator`) | Key `--estimator-opts` |
|---|---|
| `mle` | `optimizer`, `transform`, `f_reltol`, `max_iter` |
| `rwmh` | `n_draws`, `burnin`, `n_chains`, `keep_burnin`, `proposal`, `proposal_scale`, `adapt_interval`, `transform` |
| `hmc` | `n_draws`, `burnin` *(not `n_warmup`)*, `n_chains`, `step_size`, `n_leapfrog`, `adapt_step_size`, `adapt_delta`, `mass_matrix`, `keep_burnin` |
| `nuts` | `n_draws`, `burnin` *(not `n_warmup`)*, `n_chains`, `step_size`, `adapt_delta`, `max_tree_depth`, `mass_matrix`, `keep_burnin` |
| `smc` | `n_smc` *(not `n_particles`)*, `n_mh_steps`, `ess_target`, `n_blocks`, `max_stages`, `min_dphi` |
| `smc2` | `n_smc`, `n_particles`, `n_mh_steps`, `ess_target`, `n_blocks`, `delayed_acceptance`, `n_screen`, `max_stages`, `min_dphi` |
| `dsge-var` | `p`, `lambda`, `method`, `include_intercept`, `measurement_jitter`, `n_draws`, `burnin`, `n_particles`, `step_scale` |
| `irf-matching` | `horizon`, `weighting` (`identity`, `diagonal`, `two_step`, `optimal`, `efficient`), `optimizer`, `max_iter` |
| `smm` | `n_sim`, `T_sim`, `n_lags`, `burn`, `weighting`, `optimizer`, `max_iter` |
| `analytical-gmm` | `n_lags`, `weighting`, `optimizer`, `max_iter` |

Bayesian DSGE runs on `structural.estimate` also accept direct filter, mutation, delayed-acceptance, and parameter-blocking controls: `--filter auto|kalman|inversion|qkf|ckf|bootstrap|tpf`, `--mutation rwmh|mala|hmc`, `--delayed-acceptance false|true|pf|kalman`, `--screen-method pf|kalman`, `--block-strategy random|partitioned`, and `--fixed-blocks`.

Moment-specified priors (`NormalMS`, `BetaMS`, `GammaMS`, `InvGamma1MS`, `InvGamma2MS`, `UniformMS`), standard `Distributions` (`Normal`, `Beta`, `Gamma`, `InverseGamma`, `InverseGamma1`, `Uniform`, `LogNormal`, `Exponential`, `TDist`), and multivariate `JointPrior` (`MvNormal`) are supported in both JSON (`structural.priors --spec`) and `.jl` DSL (`@priors`).

#### Likelihood Evaluation (`structural.likelihood`), 4 Nonlinear Filters & Smoother (`structural.smoother`)

- **`structural.likelihood --method <m>`** evaluates six structural likelihood backends:
  - `kalman-gradient`: Exact linear Kalman log-likelihood and analytical parameter gradient via `PartitionedLikelihood`.
  - `whittle`: Frequency-domain Whittle log-likelihood for `StickyInfoSolution` handles.
  - **4 Nonlinear DSGE Filters** (configured via `--filter-opts`):
    - `inversion` (`InversionFilter`: `tol`, `max_iter`, `damping`, `init_state`)
    - `qkf` (`QuadraticKalmanFilter`: `init`, `jitter`)
    - `ckf` (`CubicKalmanFilter`: `init`, `n_gh`, `jitter`)
    - `tpf` (`TemperedParticleFilter`: `n_particles`, `r_star`, `n_mh_steps`, `c_init`, `target_acc`, `max_stages`; requires explicit positive `--measurement-error`)
- **`structural.smoother`**: Runs the Durbin–Koopman Rauch–Tung–Striebel state and shock smoother on `DSGESolution`, `EstimationProblem`, `Economy`, or `DSGEStateSpace` handles (`--data`, `--observables`, `--measurement-error`, `--theta`, `--solver`). Returned `KalmanSmootherResult` handles render headlessly with `plot` using automatic or explicit `--var-labels`.

### `CompiledEconomy` IR Cache, Homotopy Sweeps, `--scout`, Checkpoints & Optional Distributed Burst

- **`CompiledEconomy` IR Cache (`GLOBAL_COMPILED_CACHE`)**: A `Base.Lockable` 64-entry LRU cache keyed by the structural IR topology SHA-256 (equation/variable/parameter/shock signature + `MEMS_VERSION`, invariant to parameter values). Both `structural.build` (DSL sandbox) and `frdc sweep` reuse compiled `TapeKernel`/`PackedKernel` objects across parameter grids without re-running `compile_economy`.
- **Homotopy DSGE Sweeps (`frdc sweep`)**: Evaluates parameter grids (`cartesian`, `zip`, or `sobol`) against `--preset`, `--dsl`, or `--handle` while traversing `cartesian` grids in boustrophedon snake order (`--homotopy true`) so each point warm-starts from its neighbor's steady state and commits all point handles atomically in one `save_bundle_batch!` pass (`--save-bundle`).
- **Scout Mode & Checkpointing (`structural.estimate`)**:
  - `--scout true`: Runs a fast bounded pilot (`n_draws <= 40`, `burnin <= 10`, `n_particles <= 64`, `n_smc <= 40`), emits progress notifications, and returns compact diagnostics (finite log-likelihood, elapsed time, and recommended production parameters) before committing to full MCMC/SMC runs.
  - `--checkpoint-to <path>` / `--resume-from <path>`: Atomically saves and resumes confined JLD2 estimation checkpoints so interrupted Bayesian runs restart warm from prior posterior/initial points.
- **Optional Overwatch-Budgeted `Distributed` L3 Burst (`--parallel`, `--dist-workers`)**:
  - Supported on `structural.estimate`, `structural.sovereign-moments`, and `structural.asset-pricing` via `--parallel auto|threads|distributed` (default `auto`) and `--dist-workers N`.
  - `Distributed` is **excluded from `Project.toml` `[deps]`** and stays completely unloaded under `auto` and `threads` (zero cold-start or small-host RAM penalty).
  - Under `--parallel distributed`, `check_distributed_budget` enforces host CPU and RAM caps (requiring `>= 32 GiB` host RAM or sufficient `FRDC_WORKER_MEM_BUDGET_MB`, otherwise throwing `usage/resource-limit-exceeded` with exit `2` unless `--unsafe-allow-heavy` is set), dynamically loads `Distributed`, activates `MacroEconometricModelsDistributedExt` (MEMs `2.1.1+`), and executes `RWMH`/`HMC`/`NUTS`/`SMC`/`SMC2` across spawned multi-process workers via `with_distributed_burst` (or emits `env/distributed-unsupported` with exit `6` if unavailable).

```bash
# 1. Fast scout pilot + checkpoint before production estimation
frdc structural estimate --economy ez_prob.jld2 --estimator rwmh \
  --scout true --checkpoint-to workspace.jld2#scout_ckpt

# 2. Homotopy DSGE parameter sweep reusing CompiledEconomy IR
frdc sweep --preset caldara_ez_rbc \
  --grid '{"beta":[0.985,0.99,0.992,0.995]}' \
  --homotopy true --save-bundle ez_sweep.jld2
```

---

## [Policy Counterfactuals & Optimal Policy Perturbations](@id structural-policy)

Pillar 8 provides complete Lucas-robust policy counterfactual and optimal policy tooling:

- **McKay–Wolf Policy News & Rule Counterfactuals**:
  - `structural.policy.news-matrix`: Assembles square structural `PolicyCausalEffects` from an `Economy` handle.
  - `structural.policy.causal-effects`: Extracts empirical `PolicyCausalEffects` from VAR/BVAR IRFs, sign-identified sets, or Local Projections (`LPModel`, `LPIVModel`, `StructuralLP`).
  - `structural.policy.counterfactual-rule`: Evaluates counterfactual `--action rule|forecast|history|moments` against declarative `--rule` JSON (`taylor`, `rate_peg`, `rate_target`, `inflation_target`, `output_gap`, `ngdp`) or `--loss` JSON (`quadratic`, `ait`), with full posterior/bootstrap uncertainty propagation.
- **Barnichon–Mesters Optimal Policy Perturbations (`structural.policy.opp`)**:
  - `--action opp`: Unconstrained optimal policy perturbation given `PolicyCausalEffects`, `PolicyForecast` (or `VARForecast`/`BVARForecast`), and `PolicyLoss`.
  - `--action constrained`: Path-floor and ZLB-constrained OPP (`--constraints '[{"instrument":"rate","floor":0.0,"horizons":[1,12]}]'`, `--method auto|slsqp|projection`, `--multistart`).
  - `--action sensitivity`: Preference-weight sensitivity sweep across `--lambda-grid`.
  - `--action loss`: Construct and persist a standalone `PolicyLoss` handle (`quadratic` or Average Inflation Targeting `ait`).
- **Model Pooling & SVAR Auditing (`structural.policy.model-average`)**:
  - `--action average`: Posterior-weighted pooling of `ModelBankMember` policy causal effects.
  - `--action compare-svar`: Audits theoretical DSGE/ABCD IRFs against population SVAR IRFs (`best_rotation`, `cholesky`, `long_run`).

---

## [Mode B — Zero-`eval` 3-Stage AST DSL Sandbox](@id structural-mode-b)

Pass `.jl` structural definitions to `structural.build --dsl model.jl` (or inline `--code '...'`, with optional `--target <binding>` when a script defines multiple objects). The runtime **never calls `Core.eval`, `Base.eval`, `Base.include`, or `Base.invokelatest`**.

### Supported Declarative Macros & Pure-Data Primitives

- **5 Top-Level Macros**: `@model`, `@block`, `@agent`, `@observe`, `@priors` (optionally qualified as `MEM.@model` or `MacroEconometricModels.@model`).
- **27 Nested Sub-Macros**: `@inputs`, `@outputs`, `@parameters`, `@variables`, `@var`, `@shocks`, `@information`, `@equations`, `@steady_state`, `@calibrate`, `@constraints`, `@optimize`, `@objective`, `@choose`, `@subject_to`, `@time`, `@states`, `@state`, `@discrete`, `@controls`, `@transition`, `@drift`, `@terminal`, `@demographics`, `@aggregate`, `@prefilter`, `@covariance`.
- **Recursive Preferences & Numerical Helpers**: `@optimize` with `@objective recursive=EpsteinZin(β, γ, ψ) flow=...` and `expm1_div`.
- **Information & Labor/Sovereign Pure-Data Primitives**: `NoisyChannel(...; signal=...)`, `TwoStateEmployment`, all **8** top-level modular DMP/SAM block constructors (`cobb_douglas_matching_block`, `drw_matching_block`, `dmp_labor_flow_block`, `dmp_job_creation_block`, `nash_wage_block`, `hall_wage_norm_block`, `gertler_trigari_wage_block`, `cet_alternating_offer_wage_block`) plus `check_matching_probabilities`, and pure-data sovereign default/lender constructors (`EndogenousPricingBlock`, `ArellanoCost`, `QuadraticCost`, `ProportionalCost`, `RiskNeutralLender`, `RiskAverseLender`, `default_output`). `Presets.<name>` resolves strictly to the `40` `MEM.Presets` exports; call the 8 DMP/SAM constructors directly at top level.

### 3-Stage Execution Pipeline (`src/structural/dsl_sandbox.jl`, `src/structural/dsl_allowlist.jl`)

1. **Stage 1 — Source & AST Gate**: Validates UTF-8 encoding and `<= 512 KiB` file size, parses via `Meta.parseall`, and walks the AST enforcing `<= 25,000` nodes and `<= 64` nesting depth against a closed allowlist of expression heads. Hard-bans `:function`, `:->`, `:do`, `:ccall`, `:llvmcall`, `:cglobal`, `:import`, `:using`, `:module`, `:baremodule`, `:macro`, `:for`, `:while`, `:try`, `:global`, `:quote`, `:foreigncall`, `:struct`, `:const`, `GlobalRef`, dangerous symbols (`eval`, `include`, `open`, `run`, `read`, `write`, `rm`, `ENV`, `Main`, `Base`, `Core`, `Sys`, `Sockets`, `Downloads`, `Pkg`, `Threads`, `unsafe_*`, etc.), and closure-bearing structural types **`MarkovTransition`** and **`CallableDefaultCost`**.
2. **Stage 2 — Closed-Set Macro Expansion**: Expands strictly the 5 permitted top-level structural macros via `macroexpand(MEM, ex; recursive = false)`.
3. **Stage 3 — Capability-Bound Tree-Walking Interpreter**: Evaluates the expanded AST inside a fresh per-request `_DslScope` lexical frame against frozen value, distribution, preset, and constructor allowlists (explicitly denying `MarkovTransition` and `CallableDefaultCost` in type and callable checks) with strict execution budgets:
   - `<= 200,000` AST evaluation steps
   - `<= 10,000` loop/comprehension iterations (macro-emitted `:for`/`:local` is permitted strictly inside `@priors` expansions while user loops remain banned in Stage 1)
   - `<= 100,000` array/concatenation/broadcast elements
   - `<= 1,024` tuple/named-tuple/keyword entries

### Security Boundary & Zero World-Age Churn

- Any forbidden construct, disallowed symbol/type (including `MarkovTransition` and `CallableDefaultCost`), or budget overrun fails deterministically with `usage/dsl-sandbox-denied` (exit `2`). Syntax errors return `usage/dsl-syntax-error` (exit `2`).
- Because nothing is evaluated into `Main` or any Julia module, concurrent DSL compilations inside the resident `frdc-engine` incur **zero Julia world-age increments**, **zero method-table growth**, and **zero cross-request leakage**.

### Mode B Example (`nk3.jl`)

```julia
econ = @model nk3 begin
    @parameters begin
        beta = 0.99
        kappa = 0.15
        phi_pi = 1.5
        rho_a = 0.9
    end
    @variables y pi i a
    @shocks e_a
    @equations begin
        y[t] = 𝔼[y[t+1]] - (i[t] - 𝔼[pi[t+1]]) + a[t]
        pi[t] = beta * 𝔼[pi[t+1]] + kappa * y[t]
        i[t] = phi_pi * pi[t]
        a[t] = rho_a * a[t-1] + e_a[t]
    end
end
```

```bash
frdc structural build --dsl nk3.jl --save workspace.jld2#nk3
frdc structural solve --handle workspace.jld2#nk3 --solver gensys --save workspace.jld2#nk3_sol
frdc irf --handle workspace.jld2#nk3_sol --horizons 20 --save-plot nk3_irf.svg
```
