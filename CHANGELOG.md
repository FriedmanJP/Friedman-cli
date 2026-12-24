# Changelog

All notable changes to Friedman-cli (`frdc`) are documented in this file.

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
