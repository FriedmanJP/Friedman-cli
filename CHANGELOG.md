# Changelog

All notable changes to Friedman-cli (`frdc`) are documented in this file.

## [2.0.2] - 2026-12-18

Upstream correctness, native pkgimage precompile, test-runner latency, CI sharding, and standalone release build acceleration (`MacroEconometricModels = "=2.1.4"`, Julia `1.13+`).

- **`MacroEconometricModels v2.1.4` Adoption (#405)**: Upgraded to `MacroEconometricModels = "=2.1.4"` (concrete `Economy` & single-pass `TapeKernel` DSGE compiler, GI-2015 sequential `anticipated=false` OccBin, multi-lead `gensys` & BK determinacy guards, RA `SMC2`/DSGE-VAR/`IRFMatching`/Koopman–Durbin diffuse Kalman, matrix-free BJS/IV/Heckman & CS/SA/LP-DiD/ARP HonestDiD, centered PVAR Hansen `J`, VECM `2nr-r^2` dof, MacKinnon `--cv-source` Johansen/ADF/PP CVs & `--n-draws` posterior subsampling, Hawkins–Simon IO guards, honest `StatsAPI.vcov` & 0-based `h = 0..H-1` IRF headers, Vector bundle & source-dependent `reproduce()`/`export-script` parity, and unexported internal plumbing hygiene).
- **Native Zero-Dependency Pkgimage Precompile (#406)**: Added Law-C3/C5-compliant `src/precompile.jl` (`:jl_tag_newly_inferred_enable`, `FRDC_PRECOMPILE_WORKLOAD=0` opt-out, `@nospecialize` registry barrier, clean cache/task reset) warming CSV/JLD2 I/O, CLI parser, 4-depth `schema`, RFC 6902 self-heal, OLS/VAR/Cholesky IRF/HP filter/`report`, zero-`eval` DSL + linear `gensys`, 2-node `$step` `run` DAG, `FRDIPC`, and in-memory `serve --mcp` while keeping exact **4** non-stdlib `[deps]`.
- **`ParallelTestRunner` Worker Reuse, LPT Seeding & Lazy Harness (#407)**: Enabled persistent Malt worker reuse across `concurrency/*`, `max_worker_rss` (`JULIA_TEST_MAXRSS_MB`) guardrails, complete finite LPT `TestHistory` priors (eliminating `Inf` mis-scheduling), lazy `Base.OncePerProcess{Any}` fixtures, once-per-run shared C99 thin-wrapper compilation, and `25 x 250`-draw zero-mock cancel-DAG & structural simulation streamlining.
- **Portable AVX2 CI/Coverage Sharding & Parallel Codegen (#408)**: Configured portable `JULIA_CPU_TARGET="haswell,-rdrnd"` (`apple-m1` on arm64), `JULIA_IMAGE_THREADS` / `JULIA_NUM_PRECOMPILE_TASKS`, single-pass `--check-bounds=yes` precompilation (`JULIA_PKG_PRECOMPILE_AUTO="0"` on pure in-process test legs), pillar-coherent 17/17 Ubuntu & Windows contract shards, scheduled `Coverage.yml` RSS tuning, and `-O1` fast ASan/UBSan `yyjson.c` builds.
- **Faster Standalone `PackageCompiler` Release Builds (#409)**: Enabled per-platform `JULIA_IMAGE_THREADS` (`3` Linux, `2` Windows, `1` local fallback), eliminated root-env precompile cache bloat in `release.yml`, and streamlined `build_release.jl` sysimage tracing (`woodford_2003` solve + deduplicated VAR/BVAR/OLS/4-format plot/tri-backend report/DAG/MCP workload).

## [2.0.1] - 2026-12-17

Hardening, correctness, and agent-contract release (`MacroEconometricModels = "=2.1.3"`, Julia `1.13+`).

- **Daemon CWD & `--params @<file>` Confinement (#391)**: Decoupled Overwatch/workers from transient boot dirs, upgraded daemon fallbacks to Envelope v2, confined `--params @<file>` under `FRDC_DATA_ROOT` + `ctx.cwd`, and scrubbed raw lines from JSON parse errors.
- **Economy IR, RFC 6902 & `predictive --cols` (#392)**: Added `economy_ir_helpers.jl` fixing `handle.show --view parameters` across all 48 presets/DSL models; standardized structural option traps to `remove`+`add` `/params/...` patches; added `--cols` to `structural.predictive --mode check` and `:handle_or_json` for `priors`/`observe`.
- **DAG Cap, `stderr`, `daemon.status` & Docs Eval (#393, #394)**: Enforced 500-node DAG cap; propagated `stderr`/`@warn` across dedup/DAG/`sweep`; upgraded `daemon.status` tables; skipped `FRDCACHE v3` load on `--version`/`daemon.*`/`job.*`; added `PRIVACY.md`, 23-task eval, and release E2E smoke.
- **Data, Panel, Structural & Output Parity (#397, #398, #402, #403)**: Required `--depvar` on regressions; excluded calendar `year` columns; hardened panel/PVAR/SVAR/LP/nowcast selectors; defaulted frequentist JSON/text CIs to `95%`; normalized IRF reports to 0-based `h=0..H-1`; required `--view` on multi-table CSV; made spills readable via `handle.show`.
- **Schema Bounds, Aliases, Search & 20-Op Golden Suite (#398, #400, #404)**: Enforced Draft 2020-12 bounds (`usage/out-of-range`); added 7 collision-free global aliases (`--out-format`, `--slice-*`, `--caller-agent-id`) and BM25 synonym search; hardened C99/`FRDCACHE v3` parity; added 20-op `test_golden_values.jl` and skill recipe CI smoke.

## [2.0.0] - 2026-12-15

Clean-slate agent-first econometric and structural-macro runtime (`MacroEconometricModels = "=2.1.3"`, Julia `1.13+`).

- **403 Operations & Pure-C99 Overwatch (`bin/frdc`)**: 11 domain pillars + `control` with long-only `--kebab-case` grammar, Draft 2020-12 schemas, `< 10 ms` CLI / `< 1 ms` MCP `FRDCACHE v3` discovery, offline `skill.*`, and elastic `FRDIPC v3` worker supervision (`T0`–`T4` RSS tiers, DRR, AIMD, `epoll`/`kqueue`/IOCP).
- **Orchestration & Multiplexed MCP Proxy v2**: Parallel JSON DAG v2 (`frdc run`, zero-copy `$step_id` `ObjectArena`), Cartesian/homotopy/zip/Sobol `sweep` with `save_bundle_batch!`, NDJSON WAL `job.*`, and 128-slot `frdc serve --mcp` (`frdc://docs/*`, `frdc://schema/{op_id}`, `--mode all|minimal|flat`, `64 KiB` auto-spill).
- **Structural Macro, Zero-Global Engine & LLM-First Docs**: 33 presets + 15 blocks, Mode A JSON (`E_expect`) & Mode B zero-`eval` AST DSL, 16 solvers, 10 estimators, `Base.ScopedValues` `ExecutionContext`, pure JLD2 v2 handles, tri-backend `MEM.report()`, headless `.svg`/`.png`/`.pdf`/`.html` plots, **4** non-stdlib `[deps]` (`GPL-3.0-only`), 11-page `llms*.txt` docs, `docs/lint_docs.jl`, and zero-mock `ParallelTestRunner` suites.
