# [Friedman-cli (`frdc`)](@id home)

`Friedman-cli` (`frdc` **v2.0.0**) is an agent-native econometric runtime built directly on [MacroEconometricModels.jl](https://github.com/FriedmanJP/MacroEconometricModels.jl) (`=2.1.1`) and Julia `1.13+`. Every estimation, diagnostic test, structural macro solver, parameter sweep, policy counterfactual, publication report, and headless visualization is exposed through a deterministic machine interface with zero global mutable state.

---

## Runtime Capabilities

- **401 Canonical Operations** across **11 econometric pillars plus control**, each backed by a strict JSON Schema Draft 2020-12 contract, static resource cost metadata (`cost_class`, `base_mem_mb`, `pure_compute`), and canonical long-only `--kebab-case` CLI flags.
- **Zero-GC C99 Frontend & Overwatch Supervisor (`bin/frdc`)**: Native executable (`~5.4 ms` warm latency) serving `--version`, `--help`, 3-depth `schema` + BM25 search, L0 job control, and MCP discovery (`< 2 ms` in-process) from a zlib-compressed **`FRDCACHE v3`** catalog (`~100 KiB`) with zero Julia startup. `frdc __overwatch` supervises an elastic multi-worker pool with hardware-adaptive profiles (`tiny|small|medium|large`), 5-tier real-RSS governance (`T0`–`T4`), 4-lane anti-head-of-line DRR queueing, `OPENBLAS_NUM_THREADS=1`, `JULIA_OBJCACHE=0`, and full Linux/macOS/Windows IOCP parity.
- **Concurrent Multi-Worker Engine (`frdc-engine`)**: Multiplexes CLI compute, async jobs, and MCP `tools/call` streams over **`FRDIPC v3`** (24-byte big-endian frames with 64-bit `stream_id`, backward-compatible with 16-byte `v2`) using `Base.ScopedValues` request isolation, `:interactive`/`:default` thread pools, pre-flight memory guardrails, a `Base.Lockable` SHA-256 handle cache, `ComputeDedupCache` semantic singleflight memoization, and a parameter-invariant `CompiledEconomy` IR cache.
- **Async Jobs, Parallel DAGs & Native Sweeps (`frdc job`, `frdc run`, `frdc sweep`)**: Submit detached or `--wait-ms`/`--async-fallback` jobs backed by an async-only NDJSON WAL and zero-polling `frdc job wait --all|--any`; run single-shot parallel DAG pipelines with zero-copy `ObjectArena` (`$step`); and execute Cartesian, zip, or Sobol parameter sweeps with homotopy warm-start and single-lock atomic `save_bundle_batch!` persistence.
- **Multiplexed Pillar-Scoped MCP Proxy v2 (`frdc serve --mcp`)**: Combine `--mode all|minimal|flat` with 12-bit `--pillars` scoping (`18` tools by default across all pillars, `6` tools in `minimal`, or `<= 64` flat leaf tools including `39` for `structural`), `128` concurrent in-flight slots, `notifications/cancelled`, `notifications/progress`, `frdc_job`, `frdc_sweep`, and `64 KiB` auto-spill into confined JLD2 artifacts.
- **Zero-`eval` Structural Macro DSL & Presets**: Author DSGE, Epstein–Zin macro-finance, sticky/dispersed information, GE rational inattention, DMP/SAM labor-market, sovereign-default, HANK, OLG, and continuous-time models in pure JSON across **33 canonical Presets** and **15 reusable blocks** (**48** catalog entries), or in `.jl` DSL (`@model`, `@block`, `@agent`, `@observe`, `@priors`) via a 3-stage capability-bound AST interpreter with zero world-age churn, plus `--scout` pilot runs, `--checkpoint-to`/`--resume-from`, and optional Overwatch-budgeted `--parallel distributed` burst execution.
- **100% Pure JLD2 v2 Storage**: Native `file.jld2`, zero-deserialization `workspace.jld2#key` workspace bundles (with striped RWLock + OS sidecar locking and atomic batch commits), multi-handle `handle.compare`, and `$step` arena handles with SHA-256 verification and `ReproManifest` provenance.
- **Direct Reporting, Columnar JSON & Headless Plotting**: Tri-backend `MacroEconometricModels.report()` (`text`, `latex`, `html`), `Tables.jl` columnar JSON with lossless `"NaN"`/`"Inf"`/`"-Inf"` vs `null`, and headless `.svg`/`.png`/`.pdf`/`.html` plot exports.
- **Lean Dependencies & Distribution**: Strictly **4 non-stdlib `[deps]`** (`MacroEconometricModels`, `JLD2`, `JSON3`, `Tables` — zero core `Distributed` overhead), licensed under **`GPL-3.0-only`**, shipping standalone bundles for **Linux x86_64**, **Linux ARM64**, and **Windows x86_64 (+ MSIX)**.

---

## [11-Pillar + Control Map (401 Operations)](@id pillar-map)

Every operation belongs to exactly one pillar with a dedicated bit in the 12-bit `--pillars` filter mask (`0x0FFF` enables all 401 operations; `:control` bit `0x0800` is always active).

| Bitmask | Pillar | Ops | Scope & Representative Operations |
|---|---|---:|---|
| `0x0001` | `core` | `8` | Pure JLD2 v2 handle inspection, comparison & provenance: `handle.info`, `handle.keys`, `handle.show`, `handle.compare`, `handle.manifest`, `handle.diff-manifests`, `handle.reproduce`, `handle.export-script` |
| `0x0002` | `math` | `9` | HAC/LRV & spatial inference utilities: `math.lrcov`, `math.lrvar`, `math.robust-vcov`, `math.conley-se`, `math.wild-cluster`, `math.midas-weights` |
| `0x0004` | `data` | `16` | 13 bundled example datasets, pure-Base RFC-4180 loading/export, FRED tcodes, diagnostics, cleaning, panel lag/lead/diff, and 36-DGP simulation: `data.example`, `data.load`, `data.describe`, `data.transform`, `data.diagnose`, `data.fix`, `data.dropna`, `data.balance`, `data.simulate`, `data.export` |
| `0x0008` | `timeseries` | `54` | Univariate ARMA/ARIMA/SARIMAX/ARDL/NARDL/MIDAS, HP/Hamilton/BK/CF/Eurocoin filters, spectral density & coherence, ARCH/GARCH/EGARCH/GJR-GARCH/APARCH/FIGARCH/SV/MGARCH, SETAR/STAR/Markov switching |
| `0x0010` | `multivariate` | `83` | VAR, BVAR, TVP-VAR, MF-VAR, VECM, PVAR, QVAR, SVAR, SVARMA, LMS-SVAR, SV-SVAR, Local Projections (LP, LP-IV, smooth, state, propensity, doubly-robust, structural), static/dynamic/quantile/GDFM factor models, 28 SVAR identification schemes, and 12 generic handle-based post-estimation ops (`irf` including `--from stochastic_ss`, `fevd`, `hd`, `forecast.*`, `nowcast.*`, `predict`, `residuals`) |
| `0x0020` | `regression` | `45` | Cross-sectional OLS, IV/2SLS/LIML, quantile regression, RDD, penalized regression, logit/probit/ordered/multinomial/count/selection models, panel FE/RE/IV/logit/probit/xtqreg, Difference-in-Differences (TWFE, Callaway–Sant'Anna, event-study, LP-DiD, HonestDiD), SUR/3SLS, and GMM/SMM |
| `0x0040` | `teststat` | `109` | Unit-root & cointegration tests (ADF, KPSS, PP, ZA, DF-GLS, Ng–Perron, Johansen, Engle–Granger, Phillips–Ouliaris, Gregory–Hansen, bounds), structural breaks, panel unit-root/cointegration/causality (LLC, IPS, Hadri, Breitung, CIPS, PANIC, Pedroni, Kao, Westerlund), normality, serial/ARCH/BDS, heteroskedasticity, forecast evaluation (DM, Clark–West, MZ), IV/SVAR/factor diagnostics, and classical tests |
| `0x0080` | `structural` | `34` | 33 canonical Presets + 15 reusable blocks (`48` entries), zero-`eval` DSL & JSON economy builder, deterministic & stochastic steady states, 16 solvers, OccBin, ABCD/invertibility, SSJ Jacobians, Epstein–Zin asset pricing, Sticky/Dispersed/GE-RI & CG tests, DMP/SAM & HA diagnostics, sovereign default analytics, 10 structural estimators (`--scout`, checkpoints, optional `--parallel distributed`), 4 nonlinear filters & RTS smoother, Iskrev identification, McKay–Wolf policy counterfactuals, and Barnichon–Mesters OPP |
| `0x0100` | `io` | `24` | Input-output tables, RAS balancing, Leontief & Ghosh multipliers, key-sector linkages, hypothetical extraction, structural decomposition, and Baqaee–Farhi production network shocks |
| `0x0200` | `reporting` | `2` | Polymorphic tri-backend reporting (`report`) and bibliographic citations (`report.refs`) |
| `0x0400` | `plotting` | `1` | Polymorphic headless visualization (`plot` to `.svg`, `.png`, `.pdf`, `.html` with `--describe`, `--var-labels`, and `--batch`) |
| `0x0800` | `control` | `16` | Progressive schema discovery (`schema`), DAG runner (`run`), native parameter sweeps (`sweep`), async job lifecycle (`job.submit`, `job.status`, `job.wait`, `job.result`, `job.cancel`, `job.list`), MCP server (`serve`), resident Overwatch/daemon lifecycle (`daemon.start`, `daemon.status`, `daemon.stop`, `daemon.restart`), and cache control (`cache.stats`, `cache.clear`) |
| **Total** | **11 + control** | **401** | `385` domain operations + `16` control operations |

---

## [Quick Reference](@id quick-reference)

### 1. Progressive 3-Depth Discovery

Agents never need to scrape help text or load all 401 schemas at once:

```bash
frdc schema                                  # Depth 0: enabled pillars & counts
frdc schema --pillar multivariate            # Depth 1: operations in one pillar
frdc schema --op estimate.multivariate.var   # Depth 2: full Draft 2020-12 JSON Schema
frdc schema --search "cointegration rank"    # Ranked BM25 keyword/tag search
```

### 2. Single-Operation Workflow, Multi-Handle Comparison & Sweeps

```bash
# Load built-in dataset into a workspace bundle entry
frdc data example --dataset denmark --save workspace.jld2#denmark

# Estimate VAR(1) and VAR(2) into the same workspace bundle and compare directly
frdc estimate multivariate var --data workspace.jld2#denmark --lags 1 --save workspace.jld2#var1
frdc estimate multivariate var --data workspace.jld2#denmark --lags 2 --save workspace.jld2#var2
frdc handle compare --handles workspace.jld2#var1,workspace.jld2#var2

# Run a native homotopy DSGE sweep with CompiledEconomy IR reuse and one atomic bundle write
frdc sweep --preset caldara_ez_rbc --grid '{"beta":[0.985,0.99,0.992,0.995]}' \
  --homotopy true --save-bundle sweep_out.jld2
```

### 3. Async Jobs, Single-Shot Parallel DAG & Multiplexed MCP

```bash
# Submit an async job and block with zero polling until completion
frdc job submit -- estimate multivariate var --data :denmark --lags 2
frdc job wait job_... --all --emit-result

# Execute an in-memory parallel multi-step DAG
frdc run @pipeline.json

# Launch the default 18-tool multiplexed MCP server (7 control + 11 pillar routers)
frdc serve --mcp --mode all --pillars all

# Scope MCP to empirical multivariate + structural macro (7 tools total: 5 control + 2 routers)
frdc serve --mcp --mode all --pillars multivariate,structural
```

---

## Guide Index

- [Agent Contract](@ref agent-contract) — Long-only grammar, `--params`, Envelope v2, global budget/async/spill flags, exit codes `0`–`6`, Overwatch/guardrail/distributed error codes, all 8 `MacroModelError` mappings, RFC 6902 self-healing patches, JLD2 v2 handles (`handle.compare`), `report()`, and headless `plot`.
- [DAG Pipelines & MCP](@ref dag-and-mcp) — `frdc run` JSON DAG v2 semantics (`ObjectArena`, parallel wave fan-out, deterministic seeding), async jobs (`frdc job` + NDJSON WAL), native `frdc sweep`, and Multiplexed MCP Proxy v2 (`all`/`minimal`/`flat`, 12-bit `--pillars`, `128` slots, progress/cancel, `64 KiB` auto-spill).
- [Structural Macro & DSL](@ref structural-dsl) — Pillar 8 Mode A pure JSON (33 Presets, 15 reusable blocks, 16 solvers, 10 estimators, 4 nonlinear filters), `CompiledEconomy` IR cache, homotopy sweeps, `--scout` pilot mode, checkpoints, optional `--parallel distributed` burst mode, and Mode B zero-`eval` 3-stage AST DSL sandbox.
- [Runtime Architecture](@ref internals-architecture) — C99 `FRDCACHE v3`, Zero-GC C99 Overwatch Supervisor (`__overwatch`), hardware-adaptive profiles, 5-tier real-RSS governance, `FRDIPC v3`/`v2` framing, Linux/macOS/Windows IOCP backends, `ExecutionContext`, `ComputeDedupCache`, atomic JLD2 sidecar locks, and standalone packaging.
