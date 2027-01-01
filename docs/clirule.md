# Friedman-cli Constitutional Engineering Rules (`clirule.md`)

`Friedman-cli` (`frdc`) is governed by six mechanical laws (**C1–C6**), each backed by executable lint suites under `test/lint/` and `docs/lint_docs.jl`. No change may merge if any constitutional law fails.

## Law C1 — Upstream `MacroEconometricModels` Parity

*Enforced by `test/lint/test_upstream_parity_lint.jl`.*

1. **Exact Version Pin**: `Project.toml` pins `MacroEconometricModels = "=2.2.3"` under `[compat]` and imports the upstream module through the single internal alias `const MEM = MacroEconometricModels`.
2. **Live Symbol & Keyword Parity**: Every registered `OpSpec` declaring `upstream_fn` and `upstream_kwargs` (or `ParamSpec.upstream_kwarg`) must resolve to an exported or `public` symbol in `MacroEconometricModels`, and every declared keyword must appear in that symbol's live `Base.kwarg_decl`.
3. **Complete Exception Bijection**: All eight concrete subtypes of `MacroEconometricModels.MacroModelError` (`DataValidationError`, `SerializationError`, `SpecificationError`, `ConvergenceError`, `IdentificationError`, `SingularSystemError`, `DSGESolveError`, `StochasticSingularityError`) must map explicitly in `Friedman.map_exception` to deterministic exit codes (`3`, `4`, or `5`) with non-empty `fix_hint` guidance.
4. **Zero Retired Upstream Symbols**: Source files under `src/` must never invoke retired upstream wrappers or retired keyword spellings while preserving valid constructor keywords (such as `HMC`/`NUTS` `burnin`, `SMC` `n_smc`, `SMC2` `n_smc`/`n_particles`, and `DSGEVAR` `n_particles`).

## Law C2 — Spec–Signature Bijection & Canonical Grammar

*Enforced by `test/lint/test_spec_signature_lint.jl` and `src/registry/registry.jl`.*

1. **Canonical Dot-IDs**: Every operation ID matches `^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*){0,2}$` (1–3 lowercase kebab segments), is globally unique, and satisfies `spec.path == split(spec.id, ".")`.
2. **Long-Only `--kebab-case` Flags**: Every parameter CLI flag matches `^--[a-z][a-z0-9-]+$`. Single-letter short flags are forbidden and rejected at parse time with `usage/short-flag-unsupported` (exit `2`).
3. **Strict Schema Generation**: Every `OpSpec` generates a valid JSON Schema Draft 2020-12 document via `op_json_schema(spec)` with `type = "object"`, `additionalProperties = false`, finite numeric defaults, and enum-consistent defaults.
4. **Strict Handler Signatures**: Every handler implements `(params::Dict{Symbol,Any}, ctx::ExecutionContext)` with zero untyped `; kwargs...` slurp absorbers and zero legacy adapter shims.

## Law C3 — Zero-Global-State Concurrency & Modularity (`<= 800 LOC`)

*Enforced by `test/lint/test_concurrency_hygiene_lint.jl`.*

1. **Task-Scoped Execution Context**: All per-request state (`request_id`, `stdout_io`, `stderr_io`, isolated `Random.Xoshiro(seed)`, `cwd`, `data_root`, env snapshot, `CancellationToken`, `ObjectArena`, wire options, and 12-bit `pillar_mask`) lives in an immutable `ExecutionContext` bound via `Base.ScopedValues` (`ACTIVE_CTX`).
2. **Forbidden Global Mutations in `src/`**:
   - No `redirect_stdout`, `redirect_stderr`, or `redirect_stdio`.
   - No global `Random.seed!`; every stochastic routine consumes `ctx.rng`.
   - No runtime `ENV` mutation (`ENV[...] =`, `delete!(ENV, ...)`, `withenv`).
   - No `Threads.threadid()` indexing or `Main.` coupling.
   - No `@eval`, `Core.eval`, `Base.eval`, or `Base.invokelatest` (structural DSL specifications run inside the zero-`eval` 3-stage AST sandbox in `src/structural/dsl_sandbox.jl` and `src/structural/dsl_allowlist.jl`).
   - No bare `error(...)` or `@assert`; all operational faults throw typed `FrdcError`.
   - No unlocked mutable module globals (`Ref`, `IdDict`, `Set`, `Channel`, `ReentrantLock`, or mutated `Dict`); shared state must be protected by `Base.Lockable` or initialized once via `Base.OncePerProcess`.
   - `BLAS.set_num_threads` is permitted strictly in `src/engine/scheduler.jl` (pinned to `1` once per process and coordinated with `MacroEconometricModels._IN_PARALLEL_REGION`).
3. **File Size Cap**: Every `.jl` file in `src/` and `test/` must be **`<= 800 LOC`** (`docs/*.jl`, `docs/eval/*.jl`, and `tools/*.jl` target `<= 750 LOC`). Split cohesive responsibilities into sibling modules rather than growing monoliths.

## Law C4 — Direct `report()`, Native `Tables.jl` & Headless Plotting

*Enforced by `test/lint/test_reporting_plotting_lint.jl`.*

1. **Direct Upstream Reporting**: `src/output/render.jl` delegates formatted text, LaTeX, and HTML reports directly through `MacroEconometricModels.with_display_backend` and `MacroEconometricModels.report(io, obj; ...)`, filtering optional kwargs (`conf_level`, `repro`, `max_rows`) through a `Base.Lockable` `Base.kwarg_decl` cache.
2. **Native Columnar Tabular Streaming**: All tabular payloads stream directly through `Tables.jl` columnar `NamedTuple`s (`src/output/views.jl`, `src/output/envelope.jl`) and pure-Base RFC-4180 CSV I/O (`src/io/csv_reader.jl`) with zero external dataframe, table-formatting, or CSV packages. Non-finite floats serialize strictly as RFC 8259 `null` in JSON numeric arrays (and NDJSON cells), accompanied by an optional table-level `nonfinite` map (row-level `_nonfinite` in NDJSON) recording 0-based row indices as `"NaN"`, `"Inf"`, or `"-Inf"`.
3. **Strictly Headless Visualization**: `src/plotting/plot_adapter.jl` delegates exclusively to `MacroEconometricModels.plot_result` and atomic `MacroEconometricModels.save_plot` (`.svg`, `.png`, `.pdf`, `.html`) and never calls interactive display hooks (`display_plot`).

## Law C5 — Clean History, `GPL-3.0-only` Licensing & Lean Dependencies

*Enforced by `test/lint/test_clean_history_license_lint.jl` and `docs/lint_docs.jl`.*

1. **Uniform License Header**: Every `.jl` file across `src/`, `test/`, `tools/`, `docs/`, and `docs/eval/` carries the exact 5-line `GPL-3.0-only` comment header followed by a blank line (`Licensed under GPL-3.0-only. See LICENSE for details.`).
2. **Exact 4 Non-Stdlib `[deps]`**: `Project.toml` declares strictly four non-stdlib runtime dependencies: `MacroEconometricModels`, `JLD2`, `JSON3`, and `Tables` (zero core `Distributed` dependency).
3. **GPL-Compatible Binary Hygiene**: `LocalPreferences.toml` pins `[FFTW] provider = "fftw"`. Proprietary or GPL-incompatible solver/runtime JLLs (such as MKL, Ipopt, MUMPS, SPRAL, METIS, ASL, HSL, or PATH) are prohibited in `Manifest.toml` and standalone release bundles.
4. **Pure JLD2 v2 Storage & Normative Schemas**: Handle persistence uses `MacroEconometricModels` pure JLD2 v2 (`format_version = 2`) exclusively, backed by valid Draft 2020-12 JSON Schemas in `schema/envelope-v2.json` and `schema/dag-v2.json` pinned to `https://api.friedman.jp/Friedman-cli/stable/schema/`.
5. **Clean Documentation & Canonical Hosting**: Documentation points strictly to `https://api.friedman.jp/Friedman-cli/stable/`, omits `[sources]` from `docs/Project.toml`, and keeps all source, prose, `AGENTS.md`, and `skills/friedman-cli/` free of historical development artifacts.

## Law C6 — Zero-Mock `ParallelTestRunner` & LLM-First Docs Verification

*Enforced by `test/runtests.jl`, `test/lint/test_concurrency_hygiene_lint.jl`, `docs/generate_reference.jl`, `docs/lint_docs.jl`, and `docs/eval/run_doc_eval.jl`.*

1. **Zero Synthetic Mocks**: Every unit, contract, and concurrency test runs against real `MacroEconometricModels` containers, estimators, solvers, and deterministic fixtures.
2. **Isolated Tiered Execution**: `test/runtests.jl` organizes verification into five combinable `ParallelTestRunner` tiers (`--lint`, `--unit`, `--contracts`, `--concurrency`, `--slow`) with `OPENBLAS_NUM_THREADS=1`, `--check-bounds=yes`, and dedicated multi-threaded workers for concurrency/chaos suites (`--worker-threads=4`).
3. **No Silent Test Skips**: Early `return` statements inside `@testset` blocks are statically forbidden so sibling assertions can never be skipped silently.
4. **11-Page LLM-First Documentation & Zero-Drift Generation**:
   - `docs/src/` maintains 11 canonical pages (`index.md`, `quickref.md`, `agent-contract.md`, `orchestration.md`, `structural-macro.md`, `recipes.md`, `footguns-and-recovery.md`, `reference/presets-and-datasets.md`, `reference/errors-and-env.md`, `reference/ops-index.md`, `internals/architecture.md`) paired with `README.md`, `AGENTS.md`, and the portable `skills/friedman-cli/` Agent Skill bundle.
   - `docs/generate_reference.jl` reflects live `Friedman` registry metadata, presets, error codes, and `FRDC_*` env vars to generate `docs/src/reference/*.md` and sync `PILLAR_TABLE` blocks (`--check` fails on any byte drift).
   - `docs/make.jl` builds strict Documenter HTML (`warnonly = false`), strips unused Catppuccin themes, compacts `search_index.js`, copies `schema/*.json`, and emits `llms.txt`, `llms-full.txt`, and lowered per-page `.md` mirrors with YAML frontmatter.
5. **2-Phase Constitutional Docs Linter & Closed-Book Agent Eval**:
   - Pre-build `docs/lint_docs.jl` enforces deterministic token ceilings (`ceil(ncodeunits / 4)`), live-registry zero-drift and stale-identifier checks, `skills/friedman-cli/SKILL.md` frontmatter and reference parity, `README.md` HTML hygiene and canonical badges, explicit `:---` table alignment, `frdc-meta` page headers, valid `MacroEconometricModels.jl` `/api/<pillar>/` cross-links, schema `$id` parity, and Law C5 legacy bans.
   - Post-build `docs/lint_docs.jl --check-build` verifies `llms.txt` (`<= 1,200 tok`), `llms-full.txt` (`<= 32,500 tok`), lowered `.md` mirrors (zero leaked `@id`/`@ref`), `search_index.js <= 512 KiB`, and zero unused Catppuccin CSS assets.
   - `docs/eval/run_doc_eval.jl` executes all tagged recipe/DAG/DSL smoke blocks and the 25-task closed-book benchmark in `docs/eval/agent_doc_eval.json` (plus `--c99-bin` smoke against the compiled C99 thin wrapper).
