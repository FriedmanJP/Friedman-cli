# [Structural Macro & DSL](@id structural-dsl)

Pillar 8 (`structural`, bitmask `0x0080`, **25 operations**) wraps the complete `MacroEconometricModels v2.0.1` structural macroeconomics suite: representative-agent DSGE, heterogeneous-agent economies (HANK, Huggett, Krusell–Smith, Khan–Thomas, OLG, continuous-time HJB-KFE), rational inattention, Bayesian & moment-based structural estimation, and policy counterfactuals.

Models can be specified in two fully supported, zero-`eval` modes:

- **Mode A (Pure JSON)**: Instantiate any of the **15 canonical Presets** or **7 shared blocks**, or define custom economies, observations, priors, and information structures in pure JSON.
- **Mode B (Zero-`eval` `.jl` DSL Sandbox)**: Write native `MacroEconometricModels` `@model`, `@block`, `@agent`, `@observe`, and `@priors` definitions executed by a 3-stage capability-bound AST interpreter with zero `Core.eval` and zero world-age churn.

---

## Pillar 8 Operation Surface (25 Operations)

| Subdomain | Operations |
|---|---|
| **Build, Solve & Diagnostics (`14`)** | `structural.preset`, `structural.build`, `structural.compile`, `structural.steady-state`, `structural.solve`, `structural.transition`, `structural.simulate`, `structural.abcd`, `structural.determinacy`, `structural.update-params`, `structural.information`, `structural.ssj-jacobian`, `structural.occbin`, `structural.ha-diagnostics` |
| **Empirical & Bayesian (`6`)** | `structural.observe`, `structural.priors`, `structural.estimate`, `structural.posterior-summary`, `structural.predictive`, `structural.identification` |
| **Policy Counterfactuals & OPP (`5`)** | `structural.policy.news-matrix`, `structural.policy.causal-effects`, `structural.policy.counterfactual-rule`, `structural.policy.opp`, `structural.policy.model-average` |

---

## [Mode A — Pure JSON Specifications, Presets, Solvers & Estimators](@id structural-mode-a)

### 15 Canonical Presets & 7 Shared Blocks

List all 22 built-in models and blocks together with their live accepted keyword overrides via `frdc structural preset --list`.

#### Canonical Model Presets (`15`)

| Preset Name | Family | Summary |
|---|---|---|
| `smets_wouters_2007` | `dsge` | Smets–Wouters (2007) medium-scale New Keynesian DSGE economy |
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
| `sims_2003` | `ri` | Sims (2003) linear-quadratic-Gaussian rational inattention model |
| `luo_2008` | `ri` | Luo (2008) permanent-income rational inattention consumption model |
| `mackowiak_wiederholt_2009` | `ri` | Maćkowiak–Wiederholt (2009) rational inattention price-setting model |

#### Shared Reusable Blocks (`7`)

| Block Name | Role |
|---|---|
| `asset_market_block` | Aggregate capital and optional labor market-clearing block |
| `bond_market_block` | Pure-exchange risk-free bond market-clearing block |
| `cobb_douglas_firm_block` | Competitive Cobb–Douglas production block |
| `credit_market_block` | Aggregate bank credit market-clearing block |
| `kt_wage_clearing_block` | Hansen–Rogerson wage market-clearing block |
| `two_asset_firm_block` | Two-asset Cobb–Douglas firm and fiscal bond block |
| `two_asset_market_block` | Simultaneous illiquid-capital and liquid-bond market-clearing block |

Instantiate any preset with validated keyword `--overrides` and optional pre-GE `--info`:

```bash
frdc structural preset --name huggett \
  --overrides '{"n_a":100,"n_e":5}' \
  --save workspace.jld2#huggett

frdc structural steady-state --handle workspace.jld2#huggett \
  --save workspace.jld2#huggett_ss
```

### Pure JSON Custom Economies, Observations & Priors

`structural.build --spec '{...}'` (or `--spec-file model.json`) builds `Economy`, `ObservationModel`, or `PriorSpec`/`JointPrior` directly through `MacroEconometricModels` IR constructors without any `eval`. Equations support both Unicode `𝔼[...]` and ASCII `E_expect(...)` conditional expectations, as well as multi-block composition combining custom blocks with `"preset_block"` entries:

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

### 14 Structural Solvers (`structural.solve`)

| Solver (`--solver`) | Aliases | Key `--solver-opts` |
|---|---|---|
| `perturbation` | `gensys`, `klein`, `blanchard_kahn`, `bk`, `sparse_klein` | `order` (`1..3`, pruned by default), `method` |
| `egm` | — | `max_iter`, `tol` |
| `two_asset_egm` | — | `max_iter`, `tol`, `howard_steps` |
| `dcegm` | — | `max_iter`, `tol` |
| `howard_vfi` | — | `max_iter`, `tol`, `howard_steps` |
| `upwind_hjb` | `hjb` | `max_iter`, `tol`, `dt` |
| `lifecycle_egm` | — | `max_iter`, `tol` |
| `ssj` | — | `T_horizon`, `n_reduced`, `unknowns`, `targets`, `shocks`, `eps` |
| `reiter` | `winberry` | `n_reduced`, `hh_solver`, `distribution`, `n_moments`, `n_quad` |
| `krusell_smith` | `ks` | `T_sim`, `burnin`, `max_outer`, `seed` |
| `projection` | `chebyshev` | `degree`, `max_iter`, `tol` |
| `pfi` | `time_iteration` | `degree`, `damping`, `max_iter`, `tol` |
| `vfi` | — | `max_iter`, `tol`, `howard_steps` |
| `rational_inattention` | `ri` | `strategic_complementarity`, `horizon` |

### 8 Structural Estimators (`structural.estimate`)

| Estimator (`--estimator`) | Key `--estimator-opts` |
|---|---|
| `mle` | `optimizer`, `transform`, `f_reltol`, `max_iter` |
| `rwmh` | `n_draws`, `burnin`, `n_chains`, `keep_burnin`, `proposal`, `proposal_scale`, `adapt_interval`, `transform` |
| `smc` | `n_smc` *(note: SMC uses `n_smc`, not `n_particles`)*, `n_mh_steps`, `ess_target`, `n_blocks`, `max_stages`, `min_dphi` |
| `smc2` | `n_smc`, `n_particles`, `n_mh_steps`, `ess_target`, `n_blocks`, `delayed_acceptance`, `n_screen`, `max_stages`, `min_dphi` |
| `dsge-var` | `p`, `lambda`, `method`, `include_intercept`, `measurement_jitter`, `n_draws`, `burnin`, `n_particles`, `step_scale` |
| `irf-matching` | `horizon`, `weighting`, `optimizer`, `max_iter` |
| `smm` | `n_sim`, `T_sim`, `n_lags`, `weighting`, `optimizer`, `max_iter` |
| `analytical-gmm` | `n_lags`, `weighting`, `optimizer`, `max_iter` |

Moment-specified priors (`NormalMS`, `BetaMS`, `GammaMS`, `InvGamma1MS`, `InvGamma2MS`, `UniformMS`), standard `Distributions` (`Normal`, `Beta`, `Gamma`, `InverseGamma`, `InverseGamma1`, `Uniform`, `LogNormal`, `Exponential`, `TDist`), and multivariate `JointPrior` (`MvNormal`) are supported in both JSON (`structural.priors --spec`) and `.jl` DSL (`@priors`).

### Rational Inattention & Information Frictions (`structural.information`)

Five concrete information structures can be attached to any block or economy via `--info`:

- `full` (`FullInformation`)
- `shannon` (`Shannon`: `capacity` or `cost`, `units: "bits"|"nats"`, `noise: "common"|"idiosyncratic"`, `rho_news`)
- `sticky` (`StickyInformation`: `lambda`, `noise`)
- `cognitive` (`CognitiveDiscounting`: `m`, `noise`)
- `noisy` (`NoisyChannel`: `precision` or explicit `H` and `Sigma_v` matrices, `noise`)

`structural.information` supports four actions: `attach`, `capacity` (Shannon channel capacity in bits), `cg-slope` (model-implied Coibion–Gorodnichenko slope), and `cg-test` (empirical Coibion–Gorodnichenko forecast-error-on-revision regression with Bartlett HAC SEs).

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

### Supported Declarative Macros

- **5 Top-Level Macros**: `@model`, `@block`, `@agent`, `@observe`, `@priors` (optionally qualified as `MEM.@model` or `MacroEconometricModels.@model`).
- **27 Nested Sub-Macros**: `@inputs`, `@outputs`, `@parameters`, `@variables`, `@var`, `@shocks`, `@information`, `@equations`, `@steady_state`, `@calibrate`, `@constraints`, `@optimize`, `@objective`, `@choose`, `@subject_to`, `@time`, `@states`, `@state`, `@discrete`, `@controls`, `@transition`, `@drift`, `@terminal`, `@demographics`, `@aggregate`, `@prefilter`, `@covariance`.

### 3-Stage Execution Pipeline (`src/structural/dsl_sandbox.jl`)

1. **Stage 1 — Source & AST Gate**: Validates UTF-8 encoding and `<= 512 KiB` file size, parses via `Meta.parseall`, and walks the AST enforcing `<= 25,000` nodes and `<= 64` nesting depth against a closed allowlist of expression heads. Hard-bans `:function`, `:->`, `:do`, `:ccall`, `:llvmcall`, `:cglobal`, `:import`, `:using`, `:module`, `:baremodule`, `:macro`, `:for`, `:while`, `:try`, `:global`, `:quote`, `:foreigncall`, `:struct`, `:const`, `GlobalRef`, and dangerous symbols (`eval`, `include`, `open`, `run`, `read`, `write`, `rm`, `ENV`, `Main`, `Base`, `Core`, `Sys`, `Sockets`, `Downloads`, `Pkg`, `Threads`, `unsafe_*`, etc.).
2. **Stage 2 — Closed-Set Macro Expansion**: Expands strictly the 5 permitted top-level structural macros via `macroexpand(MEM, ex; recursive = false)`.
3. **Stage 3 — Capability-Bound Tree-Walking Interpreter**: Evaluates the expanded AST inside a fresh per-request `_DslScope` lexical frame against frozen value, distribution, preset, and constructor allowlists with strict execution budgets:
   - `<= 200,000` AST evaluation steps
   - `<= 10,000` loop/comprehension iterations (macro-emitted `:for`/`:local` is permitted strictly inside `@priors` expansions while user loops remain banned in Stage 1)
   - `<= 100,000` array/concatenation/broadcast elements
   - `<= 1,024` tuple/named-tuple/keyword entries

### Security Boundary & Zero World-Age Churn

- Any forbidden construct, disallowed symbol, or budget overrun fails deterministically with `usage/dsl-sandbox-denied` (exit `2`). Syntax errors return `usage/dsl-syntax-error` (exit `2`).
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
