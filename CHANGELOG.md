# Changelog

All notable changes to Friedman-cli (`frdc`) are documented in this file.

## [2.1.2] - 2027-01-01

`MacroEconometricModels = "=2.2.3"` (`#1169`–`#1178`) parity and contract hardening (`#446`–`#455`).

- **`MEMs v2.2.3`**: Optional `dof_adjust` on `irf`/`hd` bootstrap pools; `pvar` `min_lag_endo` defaults to `nothing` (`1` `:fod`, `2` `:fd`); CS-DiD cadence & omitted-horizon `NaN` handling (`plot_transforms.jl`); VECM/FastICA/elastic-net/Prais-Winsten/RI-logit/MI fixes.
- **Wire, Error & CLI (`#446`, `#451`–`#453`)**: Fail-closed `ci_method`/enum checks; `--data` alias on `81` `data.*`/`io.*` ops + RFC 6902 `move`; RFC 8259 `null` + `nonfinite`/`_nonfinite` maps; strict transient `error.retryable` (`env/*`) + `error.fixable_by_args` (Julia/C99 parity) + `data list` search boost.
- **Diagnostics & Views (`#447`–`#450`)**: `@warn` capture to `warnings[]` & `cond(X)`/`omitted` guards; `meta.test_metadata` (Cheung–Lai/MacKinnon); `MSModel`/multi-view + `68%` CI parity; `DIDResult` `band_type`/`crit_value`/`--cband`/`--aggregate`.
- **Provenance & Perf (`#454`–`#455`)**: `share/frdc/build_info.json` + JLD2 headers, C99 version macro guards, expanded `precompile_app.jl` & `bench_release.py` matrix.

## [2.1.1] - 2026-12-27

`MacroEconometricModels = "=2.2.2"` parity, Overwatch/C99/CLI UX (`UX-01..18`), and optional Tier-3 OKF (0.3) search (`#420`).

- **`MEMs v2.2.2` (`#436..#438`)**: Unified `true_var_irf`/`fevd` (`0..H-1`/`1..H`), `dof`-adjusted `VARModel` SEs, JLD2 v2 `LeontiefModel`/`GhoshModel`, multi-view preservation, `Nowcast` plots, `348` plottable types (`--alpha`), strict BK `--allow-indeterminate`, `Reiter` `capital_timing`, `NARDL` bounds, `anderson-rubin` `twoway`/`driscoll_kraay`, `MFVARPosterior` RNG, multi-matrix `predict`, binary `{0,1}` checks.
- **Overwatch, C99 & UX (`#430..#434`)**: Detached idempotent `daemon start`, C99 text fastpaths, zero-spawn prefix errors, stale `.lock` pruning, JSON-array flags & 2D matrices, `FRDC_FORMAT`, universal `schema_ref`, eager `--mode flat` cap, `sweep` warnings, `--var-labels` maps, `0..H-1` vs `LP` `0..H` docs.
- **OKF Search (`#420`)**: `tools/okf_ingest.jl`, `FRDC_OKF_DIR`, `schema --search --okf`, `--concept`, MCP `frdc://okf/{concept_id}`.

## [2.1.0] - 2026-12-23

`MacroEconometricModels = "=2.2.0"`, SQLite+FTS5 discovery, SSOT truthfulness, and Microsoft Store-only Windows `x64`/`ARM64` MSIX.

- **`MEMs v2.2.0` (`461` ops, `23` datasets / `20` TOMLs)**: Imputation/MI, frequency/panel ops, `data.balance`, BSM, ZLB LCP counterfactuals, `Economy` GE kwargs, `309` plottable types.
- **SQLite+FTS5 & SSOT (`HELP-01..11`, `HALL-01..28`)**: `frdc_search.sqlite` + `libfrdc_sqlite`, virtual-ID self-heal, AST plot views (`101`), `tables[0].columns.status`, shifted-Halton `halton`, dynamic `--version`, `100%` `frdc://schema/<id>`.
- **Windows Store MSIX**: Native `ARM64` `frdc.exe` + Prism `x64` engine; retired Windows `.zip`/sideload `.msix`/`install.ps1`/`FRDC_VERSION`.

## [2.0.2] - 2026-12-18

`MEMs = "=2.1.4"` (#405–#409): `Economy`/`TapeKernel`, GI-2015 OccBin, RA `SMC2`/DSGE-VAR/`IRFMatching`, BJS/CS/SA/LP-DiD, `0..H-1` IRFs, `src/precompile.jl`, `ParallelTestRunner` & CI/release speedups.

## [2.0.1] - 2026-12-17

`MEMs = "=2.1.3"` (#391–#404): CWD isolation, `@file` confinement, 500-node DAG cap, structured `daemon.status`, `PRIVACY.md`, required `--depvar`, `95%` freq CIs, `usage/out-of-range`, 7 global aliases, golden suite & 23-task eval.

## [2.0.0] - 2026-12-15

Clean-slate runtime (`MEMs = "=2.1.3"`, Julia `1.13+`): 403 ops, `--kebab-case`, `FRDCACHE v3`, pure-C99 Overwatch (`FRDIPC v3`, `T0`–`T4`, DRR, AIMD), DAG v2, `sweep`, NDJSON WAL `job.*`, 128-slot MCP (`64 KiB` spill), 33 presets + 15 blocks, zero-`eval` DSL, JLD2 v2, `GPL-3.0-only`, `llms*.txt`.
