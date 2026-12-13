# [Friedman-cli (`frdc`)](@id home)

`Friedman-cli` (`frdc` **v2.0.0**) is an agent-native econometric runtime built directly on [MacroEconometricModels.jl](https://github.com/FriedmanJP/MacroEconometricModels.jl) (`=2.1.0`) and Julia `1.13+`. Every estimation, diagnostic test, structural macro solver, policy counterfactual, publication report, and headless visualization is exposed through a deterministic machine interface with zero global mutable state.

---

## Runtime Capabilities

- **393 Canonical Operations** across **11 econometric pillars plus control**, each backed by a strict JSON Schema Draft 2020-12 contract and canonical long-only `--kebab-case` CLI flags.
- **Ultra-Fast C99 Frontend (`bin/frdc`)**: `~333 KiB` native executable (`5.4 ms` warm latency) serving `--version`, `--help`, 3-depth `schema` + BM25 search, and MCP discovery (`< 2 ms` in-process) from a `~100 KiB` zlib-compressed **`FRDCACHE v3`** catalog (`9.6×` compression ratio) with zero Julia startup.
- **Concurrent Resident Engine (`frdc-engine`)**: Multiplexes CLI compute and MCP `tools/call` traffic over **`FRDIPC v2`** (16-byte big-endian binary frames on POSIX Unix domain sockets and Win32 Overlapped Named Pipes) with `Base.ScopedValues` request isolation, `:interactive`/`:default` thread pools, and a `Base.Lockable` SHA-256 singleflight cache.
- **Single-Shot Parallel DAG Pipelines (`frdc run`)**: Run multi-step empirical and structural workflows in one call with static validation, topological wave fan-out, zero-copy `ObjectArena` (`$step`), and deterministic per-node `Xoshiro` seeding.
- **Composable Pillar-Scoped MCP (`frdc serve --mcp`)**: Combine `--mode all|minimal|flat` with 12-bit `--pillars` scoping (`16` tools by default across all pillars, `4` tools in `minimal`, or `<= 64` flat leaf tools).
- **Zero-`eval` Structural Macro DSL & Presets**: Author DSGE, Epstein–Zin macro-finance, sticky/dispersed information, GE rational inattention, DMP/SAM labor-market, sovereign-default, HANK, OLG, and continuous-time models in pure JSON across **33 canonical Presets** and **15 reusable blocks** (**48** catalog entries), or in `.jl` DSL (`@model`, `@block`, `@agent`, `@observe`, `@priors`) via a 3-stage capability-bound AST interpreter with zero world-age churn.
- **100% Pure JLD2 v2 Storage**: Native `file.jld2`, zero-deserialization `workspace.jld2#key` workspace bundles, and `$step` arena handles with SHA-256 verification and `ReproManifest` provenance.
- **Direct Reporting, Columnar JSON & Headless Plotting**: Tri-backend `MacroEconometricModels.report()` (`text`, `latex`, `html`), `Tables.jl` columnar JSON with lossless `"NaN"`/`"Inf"`/`"-Inf"` vs `null`, and headless `.svg`/`.png`/`.pdf`/`.html` plot exports.
- **Lean Dependencies & Distribution**: Strictly **4 non-stdlib `[deps]`** (`MacroEconometricModels`, `JLD2`, `JSON3`, `Tables`), licensed under **`GPL-3.0-only`**, shipping standalone bundles for **Linux x86_64**, **Linux ARM64**, and **Windows x86_64 (+ MSIX)**.

---

## [11-Pillar + Control Map (393 Operations)](@id pillar-map)

Every operation belongs to exactly one pillar with a dedicated bit in the 12-bit `--pillars` filter mask (`0x0FFF` enables all 393 operations; `:control` bit `0x0800` is always active).

| Bitmask | Pillar | Ops | Scope & Representative Operations |
|---|---|---:|---|
| `0x0001` | `core` | `7` | Pure JLD2 v2 handle inspection & provenance: `handle.info`, `handle.keys`, `handle.show`, `handle.manifest`, `handle.diff-manifests`, `handle.reproduce`, `handle.export-script` |
| `0x0002` | `math` | `9` | HAC/LRV & spatial inference utilities: `math.lrcov`, `math.lrvar`, `math.robust-vcov`, `math.conley-se`, `math.wild-cluster`, `math.midas-weights` |
| `0x0004` | `data` | `16` | 13 bundled example datasets, pure-Base RFC-4180 loading/export, FRED tcodes, diagnostics, cleaning, panel lag/lead/diff, and 36-DGP simulation: `data.example`, `data.load`, `data.describe`, `data.transform`, `data.diagnose`, `data.fix`, `data.dropna`, `data.balance`, `data.simulate`, `data.export` |
| `0x0008` | `timeseries` | `54` | Univariate ARMA/ARIMA/SARIMAX/ARDL/NARDL/MIDAS, HP/Hamilton/BK/CF/Eurocoin filters, spectral density & coherence, ARCH/GARCH/EGARCH/GJR-GARCH/APARCH/FIGARCH/SV/MGARCH, SETAR/STAR/Markov switching |
| `0x0010` | `multivariate` | `83` | VAR, BVAR, TVP-VAR, MF-VAR, VECM, PVAR, QVAR, SVAR, SVARMA, LMS-SVAR, SV-SVAR, Local Projections (LP, LP-IV, smooth, state, propensity, doubly-robust, structural), static/dynamic/quantile/GDFM factor models, 28 SVAR identification schemes, and 12 generic handle-based post-estimation ops (`irf` including `--from stochastic_ss`, `fevd`, `hd`, `forecast.*`, `nowcast.*`, `predict`, `residuals`) |
| `0x0020` | `regression` | `45` | Cross-sectional OLS, IV/2SLS/LIML, quantile regression, RDD, penalized regression, logit/probit/ordered/multinomial/count/selection models, panel FE/RE/IV/logit/probit/xtqreg, Difference-in-Differences (TWFE, Callaway–Sant'Anna, event-study, LP-DiD, HonestDiD), SUR/3SLS, and GMM/SMM |
| `0x0040` | `teststat` | `109` | Unit-root & cointegration tests (ADF, KPSS, PP, ZA, DF-GLS, Ng–Perron, Johansen, Engle–Granger, Phillips–Ouliaris, Gregory–Hansen, bounds), structural breaks, panel unit-root/cointegration/causality (LLC, IPS, Hadri, Breitung, CIPS, PANIC, Pedroni, Kao, Westerlund), normality, serial/ARCH/BDS, heteroskedasticity, forecast evaluation (DM, Clark–West, MZ), IV/SVAR/factor diagnostics, and classical tests |
| `0x0080` | `structural` | `34` | 33 canonical Presets + 15 reusable blocks (`48` entries), zero-`eval` DSL & JSON economy builder, deterministic & stochastic steady states, 16 solvers, OccBin, ABCD/invertibility, SSJ Jacobians, Epstein–Zin asset pricing, Sticky/Dispersed/GE-RI & CG tests, DMP/SAM & HA diagnostics, sovereign default analytics, 10 structural estimators, 4 nonlinear filters & RTS smoother, Iskrev identification, McKay–Wolf policy counterfactuals, and Barnichon–Mesters OPP |
| `0x0100` | `io` | `24` | Input-output tables, RAS balancing, Leontief & Ghosh multipliers, key-sector linkages, hypothetical extraction, structural decomposition, and Baqaee–Farhi production network shocks |
| `0x0200` | `reporting` | `2` | Polymorphic tri-backend reporting (`report`) and bibliographic citations (`report.refs`) |
| `0x0400` | `plotting` | `1` | Polymorphic headless visualization (`plot` to `.svg`, `.png`, `.pdf`, `.html` with `--describe`, `--var-labels`, and `--batch`) |
| `0x0800` | `control` | `9` | Progressive schema discovery (`schema`), DAG runner (`run`), MCP server (`serve`), resident daemon lifecycle (`daemon.start`, `daemon.status`, `daemon.stop`, `daemon.restart`), and cache control (`cache.stats`, `cache.clear`) |
| **Total** | **11 + control** | **393** | `384` domain operations + `9` control operations |

---

## [Quick Reference](@id quick-reference)

### 1. Progressive 3-Depth Discovery

Agents never need to scrape help text or load all 393 schemas at once:

```bash
frdc schema                                  # Depth 0: enabled pillars & counts
frdc schema --pillar multivariate            # Depth 1: operations in one pillar
frdc schema --op estimate.multivariate.var   # Depth 2: full Draft 2020-12 JSON Schema
frdc schema --search "cointegration rank"    # Ranked BM25 keyword/tag search
```

### 2. Single-Operation Workflow with Handles

```bash
# Load built-in dataset into a workspace bundle entry
frdc data example --dataset denmark --save workspace.jld2#denmark

# Estimate VAR(2) and persist to the same workspace bundle
frdc estimate multivariate var --data workspace.jld2#denmark --lags 2 \
  --save workspace.jld2#var2

# Run handle-based IRF with headless SVG export and sliced JSON output
frdc --horizons 0,1,4,8,12 irf --handle workspace.jld2#var2 --horizons 12 \
  --method cholesky --save-plot irf.svg

# Render publication-ready LaTeX report directly via MacroEconometricModels.report()
frdc report --handle workspace.jld2#var2 --backend latex --format latex
```

### 3. Single-Shot Parallel DAG & Composable MCP

```bash
# Execute an in-memory parallel multi-step DAG
frdc run @pipeline.json

# Launch the default 16-tool MCP server (5 control + 11 pillar routers)
frdc serve --mcp --mode all --pillars all

# Scope MCP to empirical multivariate + structural macro (5 tools total)
frdc serve --mcp --mode all --pillars multivariate,structural
```

---

## Guide Index

- [Agent Contract](@ref agent-contract) — Long-only grammar, `--params`, Envelope v2, exit codes `0`–`6`, all 8 `MacroModelError` mappings, RFC 6902 self-healing patches, JLD2 v2 handles, `report()`, and headless `plot`.
- [DAG Pipelines & MCP](@ref dag-and-mcp) — `frdc run` JSON DAG v2 semantics (`ObjectArena`, parallel wave fan-out, deterministic seeding, error policies) and composable `frdc serve --mcp` (`all`/`minimal`/`flat`, 12-bit `--pillars`, `< 2 ms` C99 discovery).
- [Structural Macro & DSL](@ref structural-dsl) — Pillar 8 Mode A pure JSON (33 Presets, 15 reusable blocks, 16 solvers, 10 estimators, 4 nonlinear filters, Epstein–Zin, Sticky/Dispersed/GE-RI, DMP/SAM, sovereign default, McKay–Wolf & Barnichon–Mesters policy) and Mode B zero-`eval` 3-stage AST DSL sandbox.
- [Runtime Architecture](@ref internals-architecture) — C99 `FRDCACHE v3`, `FRDIPC v2`, POSIX `flock` & Win32 Overlapped Named Pipes, `Base.ScopedValues` `ExecutionContext`, thread-budget scheduler, SHA-256 singleflight cache, and standalone packaging.
