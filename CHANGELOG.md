# Changelog

All notable changes to Friedman-cli (`frdc`) are documented in this file.

## [2.1.1] - 2026-12-27

`MacroEconometricModels = "=2.2.2"` parity, Overwatch/C99/CLI UX hardening (`UX-01..18`), and optional Tier-3 OKF (0.3) search (`#420`).

- **`MacroEconometricModels v2.2.2` (`#436..#438`)**: Unified `true_var_irf`/`true_var_fevd` (`H >= 1`: `0..H-1`/`1..H`), `dof`-adjusted `VARModel` SEs (`vm.Sigma` stays ML), JLD2 v2 serialization for `LeontiefModel`/`GhoshModel`, multi-view preservation alongside `Tables.istable` (`"result"` + secondary views), `Nowcast{DFM,BVAR,Bridge}` plot views, `348` plottable types with `--alpha`, strict BK `--allow-indeterminate`, `Reiter` `capital_timing`, `causal-effects --normalize unit`, `NARDL` bounds + `narayan` CVs, `anderson-rubin` `twoway`/`driscoll_kraay`, `MFVARPosterior` RNG, multi-matrix `predict`, binary `{0,1}` treatment validation, and calendar-spaced `load_panel_input`.
- **Overwatch, C99 Fastpaths & CLI UX (`#430..#434`)**: Detached idempotent `daemon start` (plus standalone hijack guard), C99 `--out-format text` fastpaths on `daemon.*` & `schema`, zero-spawn prefix errors, stale `.lock` pruning, JSON-array CLI flags & 2D numeric JSON matrices, `FRDC_FORMAT` default & root help choices, universal `error.schema_ref`, eager `--mode flat` cap check, full `--out-format text report --backend latex|html`, row-oriented `NamedTuple` text tables, `sweep` failure/indeterminacy warnings, `repro` `"unknown"` normalization, compatible solver guards, `DIDResult` unestimated horizon stripping/CI%/dedup header, `--var-labels` rename maps, DSL/container/synonym RFC 6902 self-healing, and explicit `0..H-1` vs `LP` `0..H` docs.
- **Optional Tier-3 OKF (0.3) Search (`#420`)**: Added `tools/okf_ingest.jl`, `gen_search_db.jl --okf-dir` / `FRDC_OKF_DIR`, `schema --search --okf`, `schema --concept`, and MCP `frdc://okf/{concept_id}` (omitted cleanly when no OKF bundle is provided).

## [2.1.0] - 2026-12-23

`MacroEconometricModels = "=2.2.0"`, SQLite+FTS5 discovery, SSOT help/CLI truthfulness, and Microsoft Store-only Windows `x64`/`ARM64` distribution (Julia `1.13+`).

- **`MacroEconometricModels v2.2.0` (`461` ops, `23` datasets / `20` TOMLs)**: Added data ergonomics, imputation/outliers/MI pooling (`data.diagnose-missing`, `data.impute*`, `data.pool-mi`, `test.mcar`, `test.wald-mi`), frequency alignment, panel transforms, `data.balance` 5 strategies, BSM/sim-smoother, counterfactual v2/ZLB LCP (`structural.policy.{optimal,modesty,lucas-wedge,spanning}`, `behavioral --cognitive-discount`), `Economy` GE kwargs, RI bridges, and `309` plottable types.
- **Single SQLite+FTS5 Search & Alias Self-Heal**: Shipped `share/frdc/frdc_search.sqlite` + `libfrdc_sqlite` C ABI (`FRDC_SEARCH_DB`, `FRDC_SQLITE_LIB`, opt-in `FRDC_SEARCH_LOG`) for unified C99/MCP/Julia discovery and virtual-ID RFC 6902 self-healing (`estimate.regression.ols`, `test.dm`, `estimate.panel.fe`).
- **SSOT `101`-View Plotting & Truthfulness (`HELP-01..11`, `HALL-01..28`)**: Replaced hardcoded plot views with AST synthesis (`309` types / `101` view-accepting), fixed `tables[0].columns.status`, shifted-Halton `halton` (`sobol` legacy alias), `schema/dag-v2.json` parity, unified C99/Julia `--help`, dynamic `--version`, `100%` `frdc://schema/<id>`, `model/convergence` `"add"` patches, and accurate CI/shadowing docs.
- **Microsoft Store-Only Windows `x64` & `ARM64` MSIX**: Added native `ARM64` (`0xAA64`) `frdc.exe` + Prism-emulated `x64` engine MSIX CI (`windows-11-arm`), removed Windows `.zip`/sideload `.msix` from GitHub Releases, and retired `install.ps1` and `FRDC_VERSION`.

## [2.0.2] - 2026-12-18

Upstream correctness, pkgimage precompile, test latency, CI sharding, and release build acceleration (`MacroEconometricModels = "=2.1.4"`).

- **`MEMs v2.1.4` (#405)**: Concrete `Economy`/`TapeKernel`, GI-2015 OccBin, RA `SMC2`/DSGE-VAR/`IRFMatching`, BJS/CS/SA/LP-DiD/HonestDiD, centered PVAR `J`, MacKinnon CVs, 0-based `h=0..H-1` IRFs, `reproduce()`/`export-script` parity.
- **Native Pkgimage Precompile (#406)**: Added Law-C3/C5 `src/precompile.jl` (`FRDC_PRECOMPILE_WORKLOAD=0` opt-out) keeping **4** non-stdlib `[deps]`.
- **`ParallelTestRunner`, CI & Release Speedups (#407–#409)**: Persistent Malt reuse, `max_worker_rss`, LPT priors, portable `JULIA_CPU_TARGET`, 17/17 contract shards, per-platform `JULIA_IMAGE_THREADS`, and streamlined `build_release.jl`.

## [2.0.1] - 2026-12-17

Hardening and agent-contract release (`MacroEconometricModels = "=2.1.3"`).

- **Daemon, Economy IR & Eval (#391–#394)**: CWD isolation, `--params @file` confinement, `economy_ir_helpers.jl`, 500-node DAG cap, `daemon.status` tables, `PRIVACY.md`, 23-task eval, release E2E smoke.
- **Contracts, Bounds & Search (#397–#404)**: Required `--depvar`, frequentist `95%` coef CIs, Draft 2020-12 `usage/out-of-range`, 7 global aliases, 20-op golden suite, and skill recipe CI smoke.

## [2.0.0] - 2026-12-15

Clean-slate agent-first CLI/MCP runtime (`MacroEconometricModels = "=2.1.3"`, Julia `1.13+`).

- **403 Ops & Pure-C99 Overwatch**: 11 domain pillars + `control`, `--kebab-case`, `FRDCACHE v3`, offline `skill.*`, elastic `FRDIPC v3` pool (`T0`–`T4`, DRR, AIMD).
- **Orchestration & MCP Proxy v2**: Parallel DAG v2 (`frdc run`), `sweep`, NDJSON WAL `job.*`, 128-slot `frdc serve --mcp` (`64 KiB` auto-spill, `frdc://docs/*`).
- **Structural Macro & Zero-Global Engine**: 33 presets + 15 blocks, Mode A JSON / Mode B zero-`eval` DSL, 16 solvers, 10 estimators, JLD2 v2 handles, `GPL-3.0-only`, 11-page `llms*.txt` docs.
