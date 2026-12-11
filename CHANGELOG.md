# Changelog

All notable changes to Friedman-cli (`frdc`) are documented in this file.

## [2.0.0] - 2026-12-11

Clean-slate agent-native econometric runtime targeting `MacroEconometricModels.jl` `v2.0.1` and Julia `1.13+`.

### Architecture & Capabilities
- **11-Pillar Verb-First Command Surface**: Canonical long-only `--kebab-case` grammar (`--params` Draft 2020-12 JSON Schema input) mirroring `MacroEconometricModels.jl` across all 11 pillars (`core`, `math`, `data`, `timeseries`, `multivariate`, `regression`, `teststat`, `structural`, `io`, `reporting`, `plotting`) with pure generic handle-based post-estimation (`irf`, `fevd`, `hd`, `forecast`, `nowcast`, `predict`, `residuals`, `report`, `plot`).
- **Single-Shot Parallel DAG Execution (`frdc run`)**: Execute multi-step econometric pipelines in one warm invocation with static pre-flight validation, zero-copy `ObjectArena`, topological parallel wave fan-out, and deterministic per-node `Xoshiro` seeding.
- **Composable Pillar-Scoped MCP (`frdc serve --mcp`)**: Default `--mode all` (`16` tools) with orthogonal `--pillars <all|p1,p2,...>` 12-bit mask filtering, `--mode minimal` (`4` tools), `--mode flat` (hard-capped at `<= 64` tools), and `<2 ms` C99 `frdc_discover` over `FRDCACHE v3`.
- **Concurrent Zero-Global-State Engine (`frdc-engine`)**: `Base.ScopedValues` `ExecutionContext`, `:interactive` + `:default` thread-budget scheduler bridged to `MacroEconometricModels._IN_PARALLEL_REGION`, `Base.Lockable` SHA-256 content-addressed LRU cache with singleflight coalescing, and multiplexed `FRDIPC v2` over Unix domain sockets and overlapped Win32 Named Pipes.
- **Zero-`eval` Structural Macro DSL & Presets**: Pure-Julia 3-stage AST sandbox for `@model`, `@block`, `@agent`, `@observe`, and `@priors`, plus declarative JSON specifications across all 15 `Presets` and 7 shared blocks.
- **100% Pure JLD2 v2 Storage**: Native `save_model`/`load_model`/`model_info` (`format_version = 2`, SHA-256 checksums, `ReproManifest`), atomic cross-platform commits, and zero-deserialization `workspace.jld2#key` bundle upserts.
- **Direct `report()` & Zero-DataFrame `Tables.jl` Streaming**: Exact tri-backend (`text`, `latex`, `html`) delegation to `MacroEconometricModels.report`, columnar JSON/NDJSON/CSV streaming via `Tables.columns` with lossless non-finite sentinels (`"NaN"`, `"Inf"`, `"-Inf"`), and headless `.svg`/`.png`/`.pdf`/`.html` plotting via `plot_result`/`save_plot`.
- **Cross-Platform Standalone Distribution**: Linux x86_64, Linux ARM64, and Windows x86_64 (+ MSIX) bundles with `GPL-3.0-only` licensing and relocated `MEMS_DATA_DIR` / `MEMS_ASSETS_DIR` asset resolution.
