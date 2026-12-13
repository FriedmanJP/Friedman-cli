# Friedman-cli Constitutional Engineering Rules (`clirule.md`)

`Friedman-cli` (`frdc`) is governed by six mechanical laws (**C1–C6**), each backed by executable lint suites under `test/lint/` and `docs/lint_docs.jl`. No change may merge if any constitutional law fails.

---

## Law C1 — Upstream `MacroEconometricModels` Parity

*Enforced by `test/lint/test_upstream_parity_lint.jl`.*

1. **Exact Version Pin**: `Project.toml` pins `MacroEconometricModels = "=2.1.0"` under `[compat]` and imports the upstream module through the single internal alias `const MEM = MacroEconometricModels`.
2. **Live Symbol & Keyword Parity**: Every registered `OpSpec` declaring `upstream_fn` and `upstream_kwargs` (or `ParamSpec.upstream_kwarg`) must resolve to an exported or `public` symbol in `MacroEconometricModels`, and every declared keyword must appear in that symbol's live `Base.kwarg_decl`.
3. **Complete Exception Bijection**: All eight concrete subtypes of `MacroEconometricModels.MacroModelError` (`DataValidationError`, `SerializationError`, `SpecificationError`, `ConvergenceError`, `IdentificationError`, `SingularSystemError`, `DSGESolveError`, `StochasticSingularityError`) must map explicitly in `Friedman.map_exception` to deterministic exit codes (`3`, `4`, or `5`) with non-empty `fix_hint` guidance.
4. **Zero Retired Upstream Symbols**: Source files under `src/` must never invoke retired upstream wrappers or retired keyword spellings while preserving valid constructor keywords (such as `HMC`/`NUTS` `burnin`, `SMC` `n_smc`, `SMC2` `n_smc`/`n_particles`, and `DSGEVAR` `n_particles`).

---

## Law C2 — Spec–Signature Bijection & Canonical Grammar

*Enforced by `test/lint/test_spec_signature_lint.jl` and `src/registry/registry.jl`.*

1. **Canonical Dot-IDs**: Every operation ID matches `^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*){0,2}$` (1–3 lowercase kebab segments), is globally unique, and satisfies `spec.path == split(spec.id, ".")`.
2. **Long-Only `--kebab-case` Flags**: Every parameter CLI flag matches `^--[a-z][a-z0-9-]+$`. Single-letter short flags are forbidden and rejected at parse time with `usage/short-flag-unsupported` (exit `2`).
3. **Strict Schema Generation**: Every `OpSpec` generates a valid JSON Schema Draft 2020-12 document via `op_json_schema(spec)` with `type = "object"`, `additionalProperties = false`, finite numeric defaults, and enum-consistent defaults.
4. **Strict Handler Signatures**: Every handler implements `(params::Dict{Symbol,Any}, ctx::ExecutionContext)` with zero untyped `; kwargs...` slurp absorbers and zero legacy adapter shims.

---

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
3. **File Size Cap**: Every `.jl` file in `src/` and `test/` must be **`<= 800 LOC`** (`docs/*.jl` scripts target `<= 750 LOC`). Split cohesive responsibilities into sibling modules rather than growing monoliths.

---

## Law C4 — Direct `report()`, Native `Tables.jl` & Headless Plotting

*Enforced by `test/lint/test_reporting_plotting_lint.jl`.*

1. **Direct Upstream Reporting**: `src/output/render.jl` delegates formatted text, LaTeX, and HTML reports directly through `MacroEconometricModels.with_display_backend` and `MacroEconometricModels.report(io, obj; ...)`, filtering optional kwargs (`conf_level`, `repro`, `max_rows`) through a `Base.Lockable` `Base.kwarg_decl` cache.
2. **Native Columnar Tabular Streaming**: All tabular payloads stream directly through `Tables.jl` columnar `NamedTuple`s (`src/output/views.jl`, `src/output/envelope.jl`) and pure-Base RFC-4180 CSV I/O (`src/io/csv_reader.jl`) with zero external dataframe, table-formatting, or CSV packages. Non-finite floats serialize strictly as `"NaN"`, `"Inf"`, and `"-Inf"`, distinct from `null` (`missing`/`nothing`).
3. **Strictly Headless Visualization**: `src/plotting/plot_adapter.jl` delegates exclusively to `MacroEconometricModels.plot_result` and atomic `MacroEconometricModels.save_plot` (`.svg`, `.png`, `.pdf`, `.html`) and never calls interactive display hooks (`display_plot`).

---

## Law C5 — Clean History, `GPL-3.0-only` Licensing & Lean Dependencies

*Enforced by `test/lint/test_clean_history_license_lint.jl` and `docs/lint_docs.jl`.*

1. **Uniform License Header**: Every `.jl` file across `src/`, `test/`, `tools/`, and `docs/` carries the exact 6-line `GPL-3.0-only` header (`Licensed under GPL-3.0-only. See LICENSE for details.`).
2. **Exact 4 Non-Stdlib `[deps]`**: `Project.toml` declares strictly four non-stdlib runtime dependencies: `MacroEconometricModels`, `JLD2`, `JSON3`, and `Tables`.
3. **GPL-Compatible Binary Hygiene**: `LocalPreferences.toml` pins `[FFTW] provider = "fftw"`. Proprietary or GPL-incompatible solver/runtime JLLs (such as MKL, Ipopt, MUMPS, SPRAL, METIS, ASL, HSL, or PATH) are prohibited in `Manifest.toml` and standalone release bundles.
4. **Pure JLD2 v2 Storage & Normative Schemas**: Handle persistence uses `MacroEconometricModels` pure JLD2 v2 (`format_version = 2`) exclusively, backed by valid Draft 2020-12 JSON Schemas in `schema/envelope-v2.json` and `schema/dag-v2.json`.
5. **Clean Documentation & Canonical Hosting**: Documentation points strictly to `https://api.friedman.jp/Friedman-cli/stable/`, omits `[sources]` from `docs/Project.toml`, and keeps all source and prose free of historical development artifacts.

---

## Law C6 — Zero-Mock `ParallelTestRunner` Verification

*Enforced by `test/runtests.jl`, `test/lint/test_concurrency_hygiene_lint.jl`, and `docs/lint_docs.jl`.*

1. **Zero Synthetic Mocks**: Every unit, contract, and concurrency test runs against real `MacroEconometricModels` containers, estimators, solvers, and deterministic fixtures.
2. **Isolated Tiered Execution**: `test/runtests.jl` organizes verification into five combinable `ParallelTestRunner` tiers (`--lint`, `--unit`, `--contracts`, `--concurrency`, `--slow`) with `OPENBLAS_NUM_THREADS=1`, `--check-bounds=yes`, and dedicated multi-threaded workers for concurrency/chaos suites (`--worker-threads=4`).
3. **No Silent Test Skips**: Early `return` statements inside `@testset` blocks are statically forbidden so sibling assertions can never be skipped silently.
4. **Strict Documentation Gate**: Every change touching public docs or schemas must pass `docs/lint_docs.jl` and a strict `Documenter.jl` build (`warnonly = false`).
