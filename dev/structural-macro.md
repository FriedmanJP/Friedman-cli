---
page_id: structural-macro
tier: core
pillars: [structural]
live_cmd: "frdc schema --pillar structural"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/structural-macro.md"
---

# Structural Macro & DSL

Pillar 8 (`structural`, bitmask `0x0080`, **38 operations**) wraps the complete [MacroEconometricModels.jl Structural API](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/) (`v2.2.3`): representative-agent DSGE, Epstein–Zin macro-finance, sticky/dispersed information and GE rational inattention (GE-RI), DMP/SAM labor markets, sovereign default, heterogeneous-agent economies (HANK, Huggett, Krusell–Smith, Khan–Thomas, OLG, continuous-time HJB–KFE), Bayesian/moment estimation with nonlinear filters, and policy counterfactuals/diagnostics.

For the auto-generated full tables of all **33 canonical presets**, **15 reusable blocks**, **16 solvers**, **10 estimators**, and **4 nonlinear filters**, see [Presets, Blocks & Datasets](https://api.friedman.jp/Friedman-cli/stable/reference/presets-and-datasets.md).

## Pillar 8 Surface (38 Operations)

| Subdomain | Count | Operations |
|:---|:---|:---|
| Build, Solve & Diagnostics | `14` | `structural.preset`, `structural.build`, `structural.compile`, `structural.steady-state`, `structural.solve`, `structural.transition`, `structural.simulate`, `structural.abcd`, `structural.determinacy`, `structural.update-params`, `structural.information`, `structural.ssj-jacobian`, `structural.occbin`, `structural.ha-diagnostics` |
| Finance, Info, Filtering & Sovereign | `9` | `structural.stochastic-steady-state`, `structural.asset-pricing`, `structural.sticky-truncate`, `structural.autocovariance`, `structural.likelihood`, `structural.smoother`, `structural.sovereign-moments`, `structural.debt-laffer`, `structural.default-event-study` |
| Empirical & Bayesian | `6` | `structural.observe`, `structural.priors`, `structural.estimate`, `structural.posterior-summary`, `structural.predictive`, `structural.identification` |
| Policy Counterfactuals & OPP | `9` | `structural.policy.news-matrix`, `structural.policy.causal-effects`, `structural.policy.counterfactual-rule`, `structural.policy.opp`, `structural.policy.model-average`, `structural.policy.optimal`, `structural.policy.modesty`, `structural.policy.lucas-wedge`, `structural.policy.spanning` |

## Mode A — Pure JSON Builders, Presets, Observations, Priors & Info

Mode A builds models strictly through `MacroEconometricModels` IR constructors with zero `eval`:

- **48 Built-In Presets & Blocks (`structural.preset`)**: **33 canonical models** across **9 families** (`ct_olg`, `dsge`, `ge_ri`, `ha`, `macro_finance`, `ri`, `sam`, `sovereign`, `sticky_info`) plus **15 reusable blocks** (`7` `MEM.Presets` shared blocks + `8` top-level modular DMP/SAM blocks). List exact live ASCII `--overrides` kwargs via `frdc structural preset --list`, instantiate with `--name <preset> --overrides '{...}' [--info '{...}'] --save econ.jld2`, and inspect live parameters across all block-based presets and Mode A/B economies via `frdc handle show --handle econ.jld2 --view parameters`.
- **Custom Economies (`structural.build --spec / --spec-file`)**: Backed by `build_economy_from_json`. Equations accept Unicode `𝔼[...]` **and** the **JSON-only ASCII rewrite `E_expect(...)`** (with optional conditioning vintage/channel args), smooth helpers (`expm1`, `expm1_div`, `clamp`, `ifelse`), `NoisyChannel` `signal` declarations, `Economy` GE JSON kwargs (`ge_unknowns`, `ge_targets`, `ge_shocks`), and multi-block composition combining custom blocks with `"preset_block"` entries (including all 8 DMP/SAM blocks):

```json
{
  "name": "nk3",
  "linear": true,
  "parameters": {"beta": 0.99, "kappa": 0.15, "phi_pi": 1.5, "rho_a": 0.9},
  "variables": ["y", "pi_inf", "r", "a"],
  "shocks": ["eps_a"],
  "equations": [
    "y[t] = E_expect(y[t+1]) - (r[t] - E_expect(pi_inf[t+1])) + a[t]",
    "pi_inf[t] = beta * E_expect(pi_inf[t+1]) + kappa * y[t]",
    "r[t] = phi_pi * pi_inf[t]",
    "a[t] = rho_a * a[t-1] + eps_a[t]"
  ]
}
```

- **Observations (`structural.observe`)**: Build an `ObservationModel` from `--observables`, `--measurement-error`, `--prefilter none|demean|first_diff|hp|hamilton|bk` (`--hp-lambda`), JSON `--spec`, or `@observe` `.jl` DSL. On `structural.estimate`, `--observe` uses `:handle_or_json` (accepting a handle/file path, comma-separated names, JSON string, or inline JSON object in `--params`/DAG/MCP).
- **Priors & Moments (`structural.priors` / `structural.estimate`)**: Supports moment-specified marginals (`NormalMS`, `BetaMS`, `GammaMS`, `InvGamma1MS`, `InvGamma2MS`, `UniformMS`), standard distributions (`Normal`, `Beta`, `Gamma`, `InverseGamma`, `InverseGamma1`, `Uniform`, `LogNormal`, `Exponential`, `TDist`), and multivariate `JointPrior` (`MvNormal`) in both JSON and `@priors` `.jl` DSL. On `structural.estimate`, `--priors`, `--moments`, and `--moments-vcov` (`irf-matching`, `analytical-gmm`, `smm`) use `:handle_or_json` (accepting `.jld2` IRF/Array handles, CSV/TSV matrices, JSON strings, or inline JSON arrays/objects in `--params`/DAG/MCP).
- **5 Information Structures (`structural.information` & `--info`)**: `full` (`FullInformation`), `shannon` (`Shannon`), `sticky` (`StickyInformation`), `cognitive` (`CognitiveDiscounting`), and `noisy` (`NoisyChannel`, accepting `precision`, `sigma_v`, or `H`/`Sigma_v`, plus optional `signal`).

## Mode B — Zero-`eval` 3-Stage AST DSL Sandbox

Pass `.jl` structural definitions to `structural.build --dsl model.jl` (or inline `--code '...'`, with `--target <binding>` when a script defines multiple artifacts). The DSL sandbox and core engine **never call `Core.eval`, `Base.eval`, `Base.include`, or `Base.invokelatest`** (`Base.invokelatest` is confined strictly to optional `src/engine/distributed_burst.jl` dynamic `Distributed` loading), ensuring zero world-age increments and zero cross-request leakage inside resident workers.

### Supported Macros & Pure-Data Primitives

- **5 Top-Level Macros**: `@model`, `@block`, `@agent`, `@observe`, `@priors` (optionally qualified as `MEM.@...` or `MacroEconometricModels.@...`).
- **27 Nested Sub-Macros**: `@inputs`, `@outputs`, `@parameters`, `@variables`, `@var`, `@shocks`, `@information`, `@equations`, `@steady_state`, `@calibrate`, `@constraints`, `@optimize`, `@objective`, `@choose`, `@subject_to`, `@time`, `@states`, `@state`, `@discrete`, `@controls`, `@transition`, `@drift`, `@terminal`, `@demographics`, `@aggregate`, `@prefilter`, `@covariance`.
- **Syntax & Namespace Rules**:
  - **Unicode `𝔼[...]` in `.jl` DSL**: `E_expect(...)` is strictly a JSON-mode rewrite and fails with `usage/dsl-sandbox-denied` inside `.jl` DSL.
  - **Bare SAM Block Constructors vs `Presets.*`**: `Presets.<name>` resolves strictly to the **40** `MEM.Presets` exports (33 models + 7 shared blocks). Call the **8** modular DMP/SAM constructors (`cobb_douglas_matching_block`, `drw_matching_block`, `dmp_labor_flow_block`, `dmp_job_creation_block`, `nash_wage_block`, `hall_wage_norm_block`, `gertler_trigari_wage_block`, `cet_alternating_offer_wage_block`) plus `check_matching_probabilities`, `TwoStateEmployment`, `NoisyChannel`, `EpsteinZin`, `expm1_div`, and sovereign pure-data structs (`EndogenousPricingBlock`, `ArellanoCost`, `QuadraticCost`, `ProportionalCost`, `RiskNeutralLender`, `RiskAverseLender`, `default_output`) **bare at top level**.

### 3-Stage Pipeline, Budgets & Banned Constructs

1. **Stage 1 (UTF-8 & AST Gate)**: Enforces `<= 512 KiB` source size, `<= 25,000` AST nodes, and `<= 64` nesting depth. Hard-bans `:function`, `:->`, `:do`, short-form `f(x) = ...`, `:for`, `:while`, `:try`, `:import`, `:using`, `:module`, `:baremodule`, `:macro`, `:struct`, `:const`, `:global`, `:quote`, `:ccall`, `:llvmcall`, `:cglobal`, `:foreigncall`, `GlobalRef`, dangerous symbols (`eval`, `include`, `open`, `run`, `read`, `write`, `rm`, `ENV`, `Main`, `Base`, `Core`, `Sys`, `Sockets`, `Downloads`, `Pkg`, `Threads`, `unsafe_*`), and closure-bearing **`MarkovTransition`** and **`CallableDefaultCost`**.
2. **Stage 2 (Closed-Set Macro Expansion)**: Expands strictly the 5 top-level macros via `macroexpand(MEM, ex; recursive = false)`.
3. **Stage 3 (Capability-Bound Interpreter)**: Evaluates the expanded AST inside an isolated `_DslScope` under hard budgets: **`<= 200,000` eval steps**, **`<= 10,000` loop/comprehension iterations** (macro-emitted `:for` is permitted strictly inside `@priors` expansions), **`<= 100,000` alloc elements**, and **`<= 1,024` tuple/named-tuple entries**. Violations return `usage/dsl-sandbox-denied` (exit `2`); syntax errors return `usage/dsl-syntax-error` (exit `2`).

### Verified Mode B `@model` Example

```julia
@model TinyNK begin
    @parameters begin
        beta = 0.99
        sigma = 1.0
        kappa = 0.15
        phi_pi = 1.5
        phi_y = 0.125
        rho_r = 0.5
        rho_a = 0.8
        sigma_r = 0.01
        sigma_a = 0.01
    end
    @variables y, pi_inf, r, a
    @shocks begin
        eps_r ~ Normal(0, sigma_r)
        eps_a ~ Normal(0, sigma_a)
    end
    @equations begin
        :is     => y[t] = 𝔼[y[t + 1]] - (1 / sigma) * (r[t] - 𝔼[pi_inf[t + 1]]) + a[t]
        :nkpc   => pi_inf[t] = beta * 𝔼[pi_inf[t + 1]] + kappa * y[t]
        :taylor => r[t] = rho_r * r[t - 1] + (1 - rho_r) * (phi_pi * pi_inf[t] + phi_y * y[t]) + eps_r[t]
        :demand => a[t] = rho_a * a[t - 1] + eps_a[t]
    end
    @steady_state begin
        y = 0.0
        pi_inf = 0.0
        r = 0.0
        a = 0.0
    end
end
```

## Solvers, Estimators & Nonlinear Filters

See [Presets, Blocks & Datasets](https://api.friedman.jp/Friedman-cli/stable/reference/presets-and-datasets.md) for the complete generated solver (`16`), estimator (`10`), and filter (`4`) tables. Key CLI contracts and option traps:

- **Normative Hyphenated Estimator Choices (`structural.estimate --estimator`)**: `mle`, `rwmh`, `hmc`, `nuts`, `smc`, `smc2`, **`dsge-var`**, **`irf-matching`**, `smm`, **`analytical-gmm`** (always hyphenated on the CLI, never underscores).
- **Constructor Option Traps (`--estimator-opts`)** *(all emit `fixable_by_args = true`, `retryable = false` with single-op RFC 6902 `move` patches under `/params/estimator_opts/...`, or `remove` when target exists)*:
  - `hmc` / `nuts`: use **`burnin`** (rejects `n_warmup`).
  - `smc`: use **`n_smc`** (rejects `n_particles`).
  - `smc2`: accepts **both** `n_smc` (parameter particles) and `n_particles` (state particles), plus `--delayed-acceptance false|true|pf|kalman`, `--screen-method pf|kalman`, `--mutation rwmh|mala|hmc`, `--block-strategy random|partitioned`, and `--fixed-blocks`.
  - `dsge-var`: use **`n_particles`** (rejects `n_smc`).
- **Likelihood Backends (`structural.likelihood --method`) & Smoother (`structural.smoother`)**:
  - Exact `kalman-gradient` (analytical gradient via `PartitionedLikelihood`), `whittle` (frequency-domain for `StickyInfoSolution`), and **4 nonlinear filters**: `inversion` (`InversionFilter`), `qkf` (`QuadraticKalmanFilter`), `ckf` (`CubicKalmanFilter`), and `tpf` (`TemperedParticleFilter` — **requires explicit positive `--measurement-error`**).
  - `structural.smoother` runs the Durbin–Koopman RTS state/shock smoother; returned `KalmanSmootherResult` handles plot cleanly via `plot --var-labels`.
- **Sovereign Default, OccBin, `Reiter` & Higher-Order Perturbation**: Sovereign `Economy` / `EndogenousPricingBlock` handles solve via `structural.solve --solver auto` (or `howard_vfi`) with `--solver-opts` (`mode`, `damping`, `howard_steps`, `init_horizon`, `threaded`). `reiter` accepts `capital_timing` (`auto`, `end_of_period`, `predetermined`) in `--solver-opts` (forwarded to `solve`). Indeterminate `DSGESolution` handles fail `irf`/`fevd`/`structural.simulate` with `model/dsge-solve` unless `--allow-indeterminate` is passed. `structural.occbin` defaults to `--no-anticipated` (`anticipated = false`, Guerrieri–Iacoviello 2015 sequential unanticipated multi-shock path; pass `--anticipated` for perfect foresight), supports `--curb-retrench`, and accepts model parameter-symbol RHS bounds (e.g. `i[t] >= i_min`). Perturbation (`order 1..3`) always uses pruned state-space evaluation (`--no-pruning` is unsupported and exits `2`); `irf` supports `--from deterministic_ss|stochastic_ss` and `--sss-method pruned|fixed_point`.

## Production Estimation: `--problem-only`, `--scout`, Checkpoints & Distributed Burst

1. **Stage reusable problem**: `structural.estimate --economy econ.jld2 --data obs.csv --observe "y,pi_inf,r" --priors priors.json --problem-only --save prob.jld2` saves an `EstimationProblem` handle (downstream calls using `--economy prob.jld2` no longer need `--data`/`--observe`/`--priors`). Posterior predictive checks (`structural.predictive --mode check`) support `--cols` and auto-subset multi-column `--data` by `obj.observables` when `--cols` is omitted.
2. **Pilot with `--scout` before committing**: `--scout` clamps estimator budgets to a fast diagnostic run (`rwmh`/`hmc`/`nuts`: `n_draws <= 40, burnin <= 10, n_chains = 1`; `smc`: `n_smc <= 40, max_stages <= 8`; `smc2`: `n_smc <= 32, n_particles <= 64, max_stages <= 6`; `dsge-var`: `n_draws <= 40, n_particles <= 40`; `smm`: `max_iter <= 20, n_sim <= 2, T_sim <= 100`; `mle`: `max_iter <= 25`) and returns `{scout, estimator, n_params, n_obs, n_periods, loglik, finite_loglik, elapsed_ms, recommended_params}`.
3. **Checkpoint & Resume**: Pass `--checkpoint-to ckpt.jld2` to atomically save warm-start state, and `--resume-from ckpt.jld2` on subsequent production runs (`BayesianDSGE`, `DSGEEstimation`, or `EstimationProblem` handles warm-start `theta0`).
4. **Parallelism (`--parallel auto|threads|distributed`, `--dist-workers N`)**: Supported on `structural.estimate`, `structural.sovereign-moments`, and `structural.asset-pricing`.
   - `auto` and `threads` **never load Julia's `Distributed` stdlib** (zero small-host RAM/startup penalty).
   - `--parallel distributed` enforces `1 <= dist_workers <= max(1, Sys.CPU_THREADS - 1)` and requires either **`>= 32 GiB` (`32768 MiB`) host RAM** or explicit **`FRDC_WORKER_MEM_BUDGET_MB >= dist_workers * 750` MiB** (otherwise fails with `usage/resource-limit-exceeded`, exit `2`, unless `--unsafe-allow-heavy` is passed), and requires `MacroEconometricModelsDistributedExt` (otherwise `env/distributed-unsupported`, exit `6`).
5. **`CompiledEconomy` IR Cache & Homotopy Sweeps**: `GLOBAL_COMPILED_CACHE` (64-entry LRU keyed by parameter-invariant topology SHA-256 + `MEMS_VERSION`) avoids recompiling across parameter grids in `frdc sweep` (see [Orchestration](https://api.friedman.jp/Friedman-cli/stable/orchestration.md)).

## Policy Counterfactuals, Information, HA/SAM & Sovereign Diagnostics

| Family | Operations & Key Flags |
|:---|:---|
| **McKay–Wolf Policy News & Rule Counterfactuals** | `structural.policy.news-matrix` (square `PolicyCausalEffects` from `Economy`), `structural.policy.causal-effects` (empirical `PolicyCausalEffects` from VAR/BVAR/SVAR IRF, sign-identified set, LP, SSJ, or `Economy`; `--policy-shocks` is `:array_string`; `--normalize` supports `unit`), `structural.policy.counterfactual-rule` (`--action rule\|forecast\|history\|moments\|behavioral`, `--mode news\|surprise`, `--floor`, `--cognitive-discount`, `--rule` JSON `taylor\|rate_peg\|rate_target\|inflation_target\|output_gap\|ngdp\|stack`, `--loss` JSON `quadratic\|ait`) |
| **Optimal Policy, Modesty, Lucas Wedge & Spanning** | `structural.policy.optimal` (`--action policy\|rule`), `structural.policy.modesty` (Leeper–Zha 2003 `ModestyDiagnostic`), `structural.policy.lucas-wedge` (Sims–Zha surprise vs McKay–Wolf news `LucasWedgeDecomposition`), `structural.policy.spanning` (`SpanningDiagnostic`) |
| **Barnichon–Mesters OPP** | `structural.policy.opp`: `--action opp` (unconstrained), `--action constrained` (returns plottable `ConstrainedOPPResult`; `--constraints` path/ZLB floors, `--method auto\|slsqp\|projection`, `--multistart`), `--action sensitivity` (`--lambda-grid`), `--action loss` (standalone `PolicyLoss` handle) |
| **Model Pooling & SVAR Audit** | `structural.policy.model-average`: `--action average` (posterior-weighted pooling of `ModelBankMember` handles) and `--action compare-svar` (audit DSGE/ABCD IRFs vs population SVAR via `best_rotation`, `cholesky`, `long_run`) |
| **ABCD, Information & Sticky/Dispersed** | `structural.abcd` (`--action abcd\|invertibility\|recoverability\|sufficiency`, `--state-trunc` for `StickyInfoSolution`), `structural.information` (`attach`, `capacity`, `cg-slope`, `implied-cg-slope`, `cg-test`), `structural.sticky-truncate`, `structural.autocovariance`, `structural.identification` (`rank` Iskrev 2010 or `search-observables`) |
| **Epstein–Zin & Transitions** | `structural.stochastic-steady-state` (`--method pruned\|fixed_point`), `structural.asset-pricing` (equity/bond moments, HJ bound, yield curves), `structural.transition` (`--initial-state`, `--terminal-state`, `--initial-path`, `--warm-start auto\|linear\|flat`, `--homotopy`) |
| **HA, DMP/SAM & Sovereign Analytics** | `structural.ha-diagnostics` (`grid`, `euler`, `htm`, `dist-irf`, `ineq-irf`, `den-haan`, `winberry-atom`, `matching-probs`), `structural.sovereign-moments`, `structural.debt-laffer`, `structural.default-event-study` |
