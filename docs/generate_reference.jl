# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Friedman
using Printf

const _GEN_ROOT = dirname(@__DIR__)
const _GEN_REF_DIR = joinpath(@__DIR__, "src", "reference")
const _GEN_MEMS_BASE = "https://api.friedman.jp/MacroEconometricModels.jl/stable"
const _GEN_PILLAR_BEGIN = "<!-- BEGIN GENERATED: PILLAR_TABLE -->"
const _GEN_PILLAR_END = "<!-- END GENERATED: PILLAR_TABLE -->"
const _GEN_DOC_PILLAR_BEGIN = "```@raw html\n<!-- BEGIN GENERATED: PILLAR_TABLE -->\n```"
const _GEN_DOC_PILLAR_END = "```@raw html\n<!-- END GENERATED: PILLAR_TABLE -->\n```"

const _GEN_PILLAR_SCOPE = Dict{Symbol,String}(
    :core => "JLD2 v2 handle inspect, keys, show, compare, manifest & repro",
    :math => "HAC/LRV covariance, robust SEs, Conley spatial, wild bootstrap",
    :data => "23 example datasets, CSV/JSON I/O, FRED tcodes, 36 DGPs, 8 oracles",
    :timeseries => "ARMA/ARIMA/SARIMAX/ARDL/MIDAS, filters, spectral, GARCH/SV, nonlinear",
    :multivariate => "VAR/BVAR/TVP/MF-VAR, VECM, PVAR, SVAR (28 IDs), LP, factors, IRF/FEVD/HD",
    :regression => "OLS, IV/2SLS/LIML, quantile, RDD, logit/probit/count, panel FE/RE, DiD, GMM",
    :teststat => "Unit-root, cointegration, breaks, panel UR/coint, forecast & residual tests",
    :structural => "33 models + 15 blocks (48 total), zero-eval DSL, 16 solvers, 10 est, OPP",
    :io => "Leontief/Ghosh multipliers, RAS, linkages, SDA, Baqaee-Farhi networks",
    :reporting => "Polymorphic tri-backend report (text/latex/html) & citations",
    :plotting => "Headless SVG/PNG/PDF/HTML plotting (--describe, --var-labels, --batch)",
    :control => "schema, run (DAG), sweep, job.*, serve (MCP), daemon.*, cache.*",
)

const _GEN_ENV_META = Dict{String,Tuple{String,String,String}}(
    "FRDC_ACTIVE_OBJCACHE_DIR" => ("Internal", "driver-set", "Active per-build LMDB objcache dir exported by standalone frdc_driver.c"),
    "FRDC_AGENT_ID" => ("Runtime", "\"default\"", "Caller agent ID for spill dir isolation (.frdc-spill/<agent>/) and DRR"),
    "FRDC_BLAS_THREADS" => ("Overwatch", "1", "OPENBLAS_NUM_THREADS per Overwatch worker (1..64; 1 prevents oversubscription)"),
    "FRDC_BUILD_GIT_SHA" => ("Build", "git rev-parse HEAD", "Override git commit SHA stamped into share/frdc/build_info.json during standalone builds"),
    "FRDC_CACHE_DIR" => ("Runtime", "OS cache dir", "Override local per-user directory for standalone JULIA_OBJCACHE"),
    "FRDC_CACHE_MAX_MB" => ("Overwatch", "worker/8 (96..2048)", "Per-worker JLD2 handle cache soft ceiling in MiB (0..65536)"),
    "FRDC_CACHE_PACK" => ("Runtime", "share/frdc/cli_cache.bin", "Override path to FRDCACHE v3 metadata pack for C99 thin wrapper"),
    "FRDC_COMPRESS_SYSIMAGE" => ("Build", "true", "Enable standalone sysimage compression in build_release.jl"),
    "FRDC_CPU_TARGET" => ("Build", "target default", "Override Julia --cpu-target during standalone sysimage compilation"),
    "FRDC_DAEMON" => ("Runtime", "1", "Set 0/false to bypass resident Overwatch/daemon IPC and exec engine directly"),
    "FRDC_DAEMON_START_TIMEOUT_MS" => ("Runtime", "15000", "Max ms C99 client waits for autostarted Overwatch/daemon socket (100..120000)"),
    "FRDC_DATA_ROOT" => ("Runtime", "unset", "Confines all file, handle, plot, and script paths inside this root dir"),
    "FRDC_ENGINE" => ("Runtime", "sibling frdc-engine", "Override path to Julia engine executable invoked by C99 wrapper"),
    "FRDC_FORMAT" => ("Runtime", "json", "Default output format override (json|ndjson|csv|text|latex|html); explicit CLI flag wins"),
    "FRDC_GC_THREADS" => ("Overwatch", "profile-based", "Override JULIA_NUM_GC_THREADS (M or M,S) for Overwatch workers"),
    "FRDC_IDLE_SECONDS" => ("Overwatch", "1800", "Idle auto-shutdown TTL in seconds for Overwatch/daemon (0 disables)"),
    "FRDC_JULIA" => ("Runtime", "julia", "Julia binary path used by bin/frdc dev shim and Windows source-mode workers"),
    "FRDC_MAX_OUTPUT_BYTES" => ("MCP", "65536", "Default byte threshold for automatic MCP output spill (0 disables; CLI unlimited)"),
    "FRDC_MCP_CANCEL_ON_EOF" => ("MCP", "0", "Set 1/true to cancel in-flight MCP worker calls when client stdin closes"),
    "FRDC_MEMORY_LIMIT_MB" => ("Overwatch", "auto-detected", "Override total Overwatch worker-pool RAM budget in MiB (min 1024)"),
    "FRDC_NO_AUTOSTART" => ("Runtime", "0", "Set 1/true to prevent C99 wrapper from auto-spawning Overwatch/daemon"),
    "FRDC_NUMA_PIN" => ("Overwatch", "auto", "Enable/disable NUMA node pinning across workers (1/0; auto when numa>=2, w>=2)"),
    "FRDC_OBJCACHE" => ("Runtime", "1", "Set 0/false to disable standalone LMDB JULIA_OBJCACHE with zero disk writes"),
    "FRDC_OKF_DIR" => ("Build", "unset", "Optional OKF (0.3) bundle directory ingested into okf_concepts/okf_fts by gen_search_db.jl"),
    "FRDC_OVERWATCH" => ("Runtime", "1", "Set 0/false to fall back from Overwatch pool to single-process daemon"),
    "FRDC_OVERWATCH_DEBUG" => ("Overwatch", "0", "Set 1 to emit verbose Overwatch broker diagnostics to stderr (Linux/macOS)"),
    "FRDC_OVERWATCH_MANAGED" => ("Internal", "broker-set", "Set to 1 by Overwatch on workers so frdc_driver.c defers thread/heap tuning"),
    "FRDC_PRECOMPILE_WORKLOAD" => ("Build", "1", "Set 0/false to skip Friedman pkgimage precompile workload during Pkg.precompile()"),
    "FRDC_PROFILE" => ("Overwatch", "auto", "Force hardware sizing profile: tiny, small, medium, or large"),
    "FRDC_SEARCH_DB" => ("Runtime", "share/frdc/frdc_search.sqlite", "Override path to SQLite+FTS5 search catalog (frdc_search.sqlite)"),
    "FRDC_SEARCH_LOG" => ("Runtime", "unset", "Opt-in local NDJSON file path logging search/suggest queries (off when unset)"),
    "FRDC_SOCKET" => ("Runtime", "OS runtime dir", "Override Unix socket or Windows Named Pipe endpoint for Overwatch/daemon IPC"),
    "FRDC_SQLITE_LIB" => ("Runtime", "lib/libfrdc_sqlite.*", "Override path to shared libfrdc_sqlite library loaded by Julia bridge"),
    "FRDC_STATE_DIR" => ("Overwatch", "OS state dir", "Override directory for Overwatch async job NDJSON WAL and result JSONs"),
    "FRDC_THREADS" => ("Runtime", "auto (<=4/8)", "Override default Julia threads per worker (Overwatch and standalone driver)"),
    "FRDC_WORKERS" => ("Overwatch", "auto (1..16)", "Fixed Overwatch worker count override (clamped to 1..16)"),
    "FRDC_WORKER_MEM_BUDGET_MB" => ("Overwatch", "auto-derived", "Per-worker RAM budget in MiB governing guardrails and distributed burst gate"),
    "FRDC_WORKER_PIPE" => ("Internal", "broker-set", "Internal IPC pipe/socket path passed from Overwatch to frdc __worker"),
)

const _GEN_VENDORED_FILES = Set{String}(["yyjson.c", "yyjson.h", "miniz_tinfl.h", "sqlite3.c", "sqlite3.h"])

function _gen_escape_cell(s::AbstractString)::String
    cleaned = replace(strip(String(s)), r"\s+" => " ")
    return replace(cleaned, "|" => "\\|")
end

function _gen_truncate(s::AbstractString, max_chars::Int)::String
    clean = rstrip(_gen_escape_cell(s), '.')
    length(clean) <= max_chars && return clean
    return rstrip(first(clean, max_chars - 3)) * "..."
end

function _gen_param_choices(op_id::String, param_name::Symbol)::Vector{String}
    spec = Friedman.get_op(op_id)
    spec === nothing && error("Missing operation '$(op_id)' during reference generation.")
    for p in spec.params
        if p.name === param_name
            p.choices === nothing && error("Param ':$(param_name)' on '$(op_id)' has choices === nothing.")
            return copy(p.choices)
        end
    end
    error("Param ':$(param_name)' not found on operation '$(op_id)'.")
end

"""
    extract_error_codes(root::AbstractString=_GEN_ROOT) -> Vector{String}

Deterministically extract all canonical `ns/slug` error codes referenced in Julia
`src/` and non-vendored C `packaging/` sources.
"""
function extract_error_codes(root::AbstractString = _GEN_ROOT)::Vector{String}
    rx = r"\"((?:internal|usage|data|spec|model|env)/[a-z0-9][a-z0-9-]*)\""
    codes = Set{String}()
    src_dir = joinpath(root, "src")
    if isdir(src_dir)
        for (dir, _, files) in walkdir(src_dir)
            for f in files
                endswith(f, ".jl") || continue
                raw = read(joinpath(dir, f), String)
                for m in eachmatch(rx, raw)
                    push!(codes, String(m.captures[1]))
                end
            end
        end
    end
    pkg_dir = joinpath(root, "packaging")
    if isdir(pkg_dir)
        for (dir, _, files) in walkdir(pkg_dir)
            for f in files
                (endswith(f, ".c") || endswith(f, ".h")) || continue
                f in _GEN_VENDORED_FILES && continue
                raw = read(joinpath(dir, f), String)
                for m in eachmatch(rx, raw)
                    push!(codes, String(m.captures[1]))
                end
            end
        end
    end
    return sort!(collect(codes))
end

"""
    extract_env_vars(root::AbstractString=_GEN_ROOT) -> Vector{String}

Deterministically extract all `FRDC_*` environment variables read or set across
`src/`, `packaging/`, `bin/frdc`, and `build_release.jl`.
"""
function extract_env_vars(root::AbstractString = _GEN_ROOT)::Vector{String}
    rx = r"\"(FRDC_[A-Z0-9_]+)(?:=[^\"]*)?\"|\$env:(FRDC_[A-Z0-9_]+)|\$\{?(FRDC_[A-Z0-9_]+)\}?"
    vars = Set{String}()
    targets = String[]
    for (dir, _, files) in walkdir(joinpath(root, "src"))
        for f in files
            endswith(f, ".jl") && push!(targets, joinpath(dir, f))
        end
    end
    pkg_dir = joinpath(root, "packaging")
    if isdir(pkg_dir)
        for (dir, _, files) in walkdir(pkg_dir)
            for f in files
                f in _GEN_VENDORED_FILES && continue
                if endswith(f, ".c") || endswith(f, ".h") || endswith(f, ".ps1") || endswith(f, ".in")
                    push!(targets, joinpath(dir, f))
                end
            end
        end
    end
    for extra in ("bin/frdc", "build_release.jl", "tools/okf_ingest.jl")
        ep = joinpath(root, extra)
        isfile(ep) && push!(targets, ep)
    end
    for path in targets
        raw = read(path, String)
        for m in eachmatch(rx, raw)
            for c in m.captures
                c !== nothing && push!(vars, String(c))
            end
        end
    end
    return sort!(collect(vars))
end

"""
    render_pillar_table() -> String

Render the canonical 12-pillar overview Markdown table from live `Friedman`
registry metadata with explicit `:---` left-aligned columns and valid 1:1
`MacroEconometricModels.jl` `api/<pillar>/` cross-links.
"""
function render_pillar_table()::String
    all_ops = Friedman.list_ops(; pillar_mask = Friedman.PILLAR_ALL_MASK)
    counts = Dict{Symbol,Int}()
    for s in all_ops
        counts[s.pillar] = get(counts, s.pillar, 0) + 1
    end
    domain_total = sum(get(counts, p, 0) for p in Friedman.PILLAR_ORDER)
    ctrl_total = get(counts, :control, 0)

    io = IOBuffer()
    println(io, "| Bit | Pillar | Ops | Scope | MEMs API |")
    println(io, "| :--- | :--- | :--- | :--- | :--- |")
    for p in (Friedman.PILLAR_ORDER..., :control)
        bit_str = Printf.@sprintf("0x%04X", Friedman.PILLAR_BITS[p])
        cnt = get(counts, p, 0)
        scope = get(_GEN_PILLAR_SCOPE, p, "")
        link = p === :control ? "—" : "[$(p)]($(_GEN_MEMS_BASE)/api/$(p)/)"
        println(io, "| `$(bit_str)` | `$(p)` | `$(cnt)` | $(scope) | $(link) |")
    end
    println(
        io,
        "| `0x0FFF` | **Total** | **$(length(all_ops))** | `$(domain_total)` domain + `$(ctrl_total)` control (`frdc` v$(Friedman.FRDC_VERSION) / MEMs v$(Friedman.MEMS_VERSION)) | [docs]($(_GEN_MEMS_BASE)/) |",
    )
    return chomp(String(take!(io)))
end

function _gen_render_presets_and_datasets()::String
    preset_syms = collect(Friedman._PRESET_NAMES)
    shared_blocks = collect(Friedman._PRESET_BLOCK_NAMES)
    sam_blocks = collect(Friedman._SAM_BLOCK_NAMES)
    examples = Friedman._EXAMPLE_CATALOG
    dgp_choices = _gen_param_choices("data.simulate", :dgp)
    truth_choices = _gen_param_choices("data.truth", :truth)
    dgp_map = Dict{String,Any}(s.name => s for s in Friedman._SIM_DGP_SPECS)
    truth_map = Dict{String,Any}(t.name => t for t in Friedman._TRUTH_SPECS)

    families = unique(String[Friedman._PRESET_META[s][2] for s in preset_syms])
    sort!(families)

    # Normative CLI choices: always from get_op(id).params[i].choices where defined.
    est_choices = _gen_param_choices("structural.estimate", :estimator)
    flt_choices = _gen_param_choices("structural.estimate", :filter)
    mut_choices = _gen_param_choices("structural.estimate", :mutation)
    pre_choices = _gen_param_choices("structural.estimate", :prefilter)
    par_choices = _gen_param_choices("structural.estimate", :parallel)
    lik_choices = _gen_param_choices("structural.likelihood", :method)
    # structural.solve --solver has choices === nothing, so use _SOLVER_CANONICAL_NAMES.
    solvers = collect(Friedman._SOLVER_CANONICAL_NAMES)

    io = IOBuffer()
    println(io, "# [Presets, Datasets & Structural Catalog](@id frdc_ref_presets_datasets)")
    println(io)
    println(
        io,
        "Auto-generated from live `Friedman` v$(Friedman.FRDC_VERSION) / `MacroEconometricModels.jl` v$(Friedman.MEMS_VERSION) (`docs/generate_reference.jl`). " *
        "Covers **$(length(preset_syms))** structural presets (**$(length(families))** families), **$(length(shared_blocks) + length(sam_blocks))** blocks, " *
        "**$(length(solvers))** solvers, **$(length(est_choices))** estimators, **$(length(examples))** datasets, **$(length(dgp_choices))** DGPs, and **$(length(truth_choices))** truth oracles.",
    )
    println(io)

    # 1. Structural model presets
    println(io, "## Structural Model Presets ($(length(preset_syms)) Models, $(length(families)) Families)")
    println(io)
    println(io, "Inspect live override kwargs via `frdc structural.preset --list`.")
    println(io)
    println(io, "| Preset (`--name`) | Family | Summary |")
    println(io, "| :--- | :--- | :--- |")
    for sym in preset_syms
        _, fam, summary = Friedman._PRESET_META[sym]
        println(io, "| `$(sym)` | `$(fam)` | $(_gen_escape_cell(summary)) |")
    end
    println(io)

    # 2. Modular blocks (7 MEM.Presets + 8 top-level SAM)
    println(io, "## Modular Structural Blocks ($(length(shared_blocks) + length(sam_blocks)) Blocks)")
    println(io)
    println(
        io,
        "In Mode B `.jl` DSL, qualify the $(length(shared_blocks)) shared blocks as `Presets.<name>(...)`, " *
        "and call the $(length(sam_blocks)) SAM blocks bare as `<name>(...)` (not under `Presets.`).",
    )
    println(io)
    println(io, "| Block (`--name`) | DSL Namespace | Summary |")
    println(io, "| :--- | :--- | :--- |")
    for sym in shared_blocks
        _, _, summary = Friedman._PRESET_META[sym]
        println(io, "| `$(sym)` | `Presets.$(sym)` | $(_gen_escape_cell(summary)) |")
    end
    for sym in sam_blocks
        _, _, summary = Friedman._PRESET_META[sym]
        println(io, "| `$(sym)` | bare `$(sym)` | $(_gen_escape_cell(summary)) |")
    end
    println(io)

    # 3. Solvers, Estimators, Filters
    println(io, "## Structural Solvers, Estimators & Likelihood Methods")
    println(io)
    println(io, "| Operation & Flag | Normative CLI Values |")
    println(io, "| :--- | :--- |")
    println(io, "| `structural.solve --solver` ($(length(solvers))) | " * join(["`$(s)`" for s in solvers], ", ") * " |")
    println(io, "| `structural.estimate --estimator` ($(length(est_choices))) | " * join(["`$(s)`" for s in est_choices], ", ") * " |")
    println(io, "| `structural.estimate --filter` ($(length(flt_choices))) | " * join(["`$(s)`" for s in flt_choices], ", ") * " |")
    println(io, "| `structural.estimate --mutation` ($(length(mut_choices))) | " * join(["`$(s)`" for s in mut_choices], ", ") * " |")
    println(io, "| `structural.estimate --prefilter` ($(length(pre_choices))) | " * join(["`$(s)`" for s in pre_choices], ", ") * " |")
    println(io, "| `structural.estimate --parallel` ($(length(par_choices))) | " * join(["`$(s)`" for s in par_choices], ", ") * " |")
    println(io, "| `structural.likelihood --method` ($(length(lik_choices))) | " * join(["`$(s)`" for s in lik_choices], ", ") * " |")
    println(io)

    # 4. Bundled example datasets
    println(io, "## Bundled Example Datasets ($(length(examples)) Datasets)")
    println(io)
    println(io, "Pass `--data :<name>` on any estimation/test op (leading colon required), or `frdc data.example --dataset <name>` (no colon).")
    println(io)
    println(io, "| Dataset | Kind | Description |")
    println(io, "| :--- | :--- | :--- |")
    for e in examples
        println(io, "| `:$(e.name)` | `$(e.kind)` | $(_gen_escape_cell(e.description)) |")
    end
    println(io)

    # 5. Synthetic data DGPs
    println(io, "## Synthetic Data DGPs (`data.simulate --dgp`, $(length(dgp_choices)) DGPs)")
    println(io)
    println(io, "Run `frdc data.simulate --list` for full per-DGP `--dgp-params` kwargs.")
    println(io)
    println(io, "| DGP | Container | Upstream |")
    println(io, "| :--- | :--- | :--- |")
    for dgp in dgp_choices
        spec = get(dgp_map, dgp, nothing)
        cont = spec === nothing ? "—" : spec.container
        mems = spec === nothing ? "—" : spec.mems
        println(io, "| `$(dgp)` | `$(cont)` | `$(mems)` |")
    end
    println(io)

    # 6. Analytical truth oracles
    println(io, "## Analytical Truth Oracles (`data.truth --truth`, $(length(truth_choices)) Oracles)")
    println(io)
    println(io, "| Oracle | Upstream | Required / Key Inputs |")
    println(io, "| :--- | :--- | :--- |")
    for tr in truth_choices
        spec = get(truth_map, tr, nothing)
        mems = spec === nothing ? "—" : spec.mems
        inps = spec === nothing ? "—" : _gen_escape_cell(spec.inputs)
        println(io, "| `$(tr)` | `$(mems)` | $(inps) |")
    end
    return String(take!(io))
end

function _gen_render_errors_and_env(root::AbstractString)::String
    codes = extract_error_codes(root)
    env_vars = extract_env_vars(root)

    by_ns = Dict{String,Vector{String}}()
    for c in codes
        ns = String(first(split(c, '/')))
        push!(get!(by_ns, ns, String[]), c)
    end

    ns_order = (
        ("internal", 1, "Unexpected runtime or internal invariant error (`retryable=false`, `fixable_by_args=false`)"),
        ("usage", 2, "CLI grammar, unknown op/param, invalid choice/type, pillar/path denial, DSL sandbox, guardrails (`retryable=false`, `fixable_by_args=true`)"),
        ("data", 3, "Missing file, CSV/JSON parse failure, corrupt/missing JLD2 handle, `DataValidationError`, `SerializationError` (`retryable=false`; most `fixable_by_args=true`)"),
        ("spec", 4, "Invalid model specification, wrong handle type, non-plottable object, `SpecificationError`, dimension mismatch (`retryable=false`, `fixable_by_args=true`)"),
        ("model", 5, "Numerical convergence, identification rank, singularity, DSGE solve, stochastic singularity, domain errors (`retryable=false`, `fixable_by_args=true`)"),
        ("env", 6, "Daemon/Overwatch IPC, job queue, cancellation, budget exceeded, missing optional dep, distributed unsupported (transient `retryable=true`)"),
    )

    io = IOBuffer()
    println(io, "# [Error Codes & Environment Variables](@id frdc_ref_errors_env)")
    println(io)
    println(
        io,
        "Auto-generated from live `Friedman` v$(Friedman.FRDC_VERSION) (`src/` + `packaging/` + scripts via `docs/generate_reference.jl`). " *
        "Enumerates all **$(length(codes))** canonical error codes across **6** exit-code namespaces (`0..6`, `130`) and all **$(length(env_vars))** `FRDC_*` environment variables.",
    )
    println(io)

    println(io, "## Deterministic Exit Code Classes")
    println(io)
    println(io, "| Exit | Namespace | Semantics |")
    println(io, "| :--- | :--- | :--- |")
    println(io, "| `0` | — | Success (`status=\"ok\"`; check `columns.status` + `warnings[]` on `sweep`) |")
    for (ns, ec, desc) in ns_order
        cnt = length(get(by_ns, ns, String[]))
        println(io, "| `$(ec)` | `$(ns)/*` (`$(cnt)`) | $(desc) |")
    end
    println(io, "| `130` | — | C99 `SIGINT` / signal termination (Envelope v2 `env/cancelled` uses exit `6`) |")
    println(io)

    println(io, "## Canonical Error Codes ($(length(codes)) Codes)")
    println(io)
    println(io, "Every error envelope carries `error.code`, `error.exit_code`, `error.retryable` (transient `env/*` only), `error.fixable_by_args`, `error.fix_hint`, and optional RFC 6902 `error.suggested_patch` (`add`/`remove`/`replace`/`move`).")
    println(io)
    for (ns, ec, _) in ns_order
        ns_codes = sort!(copy(get(by_ns, ns, String[])))
        println(io, "### `$(ns)/*` (exit `$(ec)`, $(length(ns_codes)) codes)")
        println(io)
        println(io, join(["`$(c)`" for c in ns_codes], ", "))
        println(io)
    end

    println(io, "## Environment Variables ($(length(env_vars)) `FRDC_*` Variables)")
    println(io)
    println(io, "| Variable | Scope | Default | Description |")
    println(io, "| :--- | :--- | :--- | :--- |")
    for v in env_vars
        scope, def, desc = get(_GEN_ENV_META, v, ("Runtime", "unset", "Runtime environment variable."))
        println(io, "| `$(v)` | $(scope) | `$(def)` | $(_gen_escape_cell(desc)) |")
    end
    return String(take!(io))
end

function _gen_op_flags(spec::Friedman.OpSpec)::String
    buf = IOBuffer()
    spec.accepts_handle && write(buf, 'H')
    spec.produces_handle && write(buf, 'O')
    spec.supports_plot && write(buf, 'P')
    spec.pure_compute && write(buf, 'C')
    s = String(take!(buf))
    return isempty(s) ? "-" : s
end

function _gen_cost_tag(cost::Symbol)::String
    cost === :fast && return "F"
    cost === :heavy && return "H"
    return "S"
end

function _gen_render_ops_index()::String
    all_ops = Friedman.list_ops(; pillar_mask = Friedman.PILLAR_ALL_MASK)
    mcp_all = length(Friedman.build_mcp_tools(; mode = :all))
    mcp_min = length(Friedman.build_mcp_tools(; mode = :minimal))

    by_pillar = Dict{Symbol,Vector{Friedman.OpSpec}}()
    for s in all_ops
        push!(get!(by_pillar, s.pillar, Friedman.OpSpec[]), s)
    end

    io = IOBuffer()
    println(io, "# [Operation Index ($(length(all_ops)) Operations)](@id frdc_ref_ops_index)")
    println(io)
    println(
        io,
        "Auto-generated from live `Friedman` v$(Friedman.FRDC_VERSION) / `MacroEconometricModels.jl` v$(Friedman.MEMS_VERSION) " *
        "($(length(all_ops)) ops across 11 domain pillars + `control`; MCP tools: $(mcp_all) `all` / $(mcp_min) `minimal`). " *
        "Run `frdc schema --op <id>` for full Draft 2020-12 JSON Schema and `--kebab-case` flags. " *
        "Cost: `F`=fast, `S`=standard, `H`=heavy. Flags: `H`=`accepts_handle`, `O`=`produces_handle`, `P`=`supports_plot`, `C`=`pure_compute`.",
    )
    println(io)

    for p in (Friedman.PILLAR_ORDER..., :control)
        ops = get(by_pillar, p, Friedman.OpSpec[])
        bit_str = Printf.@sprintf("0x%04X", Friedman.PILLAR_BITS[p])
        println(io, "## $(p)")
        println(io)
        if p === :control
            println(io, "Bit `$(bit_str)` | $(length(ops)) ops | `frdc schema --pillar $(p)`")
        else
            println(io, "Bit `$(bit_str)` | $(length(ops)) ops | `frdc schema --pillar $(p)` | [MEMs $(p)]($(_GEN_MEMS_BASE)/api/$(p)/)")
        end
        println(io)
        println(io, "|Op ID|Cost|Flags|Summary|")
        println(io, "|:---|:---|:---|:---|")
        for s in ops
            println(io, "|`$(s.id)`|$(_gen_cost_tag(s.cost_class))|$(_gen_op_flags(s))|$(_gen_truncate(s.summary, 86))|")
        end
        println(io)
    end
    return String(take!(io))
end

function _gen_sync_pillar_block(raw::String, table_md::String; documenter::Bool = false)::Tuple{Bool,String}
    if documenter
        r_begin = findfirst(_GEN_DOC_PILLAR_BEGIN, raw)
        r_end = findfirst(_GEN_DOC_PILLAR_END, raw)
        if r_begin !== nothing && r_end !== nothing && first(r_end) > last(r_begin)
            prefix = raw[1:last(r_begin)]
            suffix = raw[first(r_end):end]
            return (true, prefix * "\n\n" * table_md * "\n\n" * suffix)
        end
        rb_raw = findfirst(_GEN_PILLAR_BEGIN, raw)
        re_raw = findfirst(_GEN_PILLAR_END, raw)
        if rb_raw !== nothing && re_raw !== nothing && first(re_raw) > last(rb_raw)
            prefix = rstrip(raw[1:prevind(raw, first(rb_raw))], '\n')
            suffix = lstrip(raw[nextind(raw, last(re_raw)):end], '\n')
            updated = prefix * "\n\n" * _GEN_DOC_PILLAR_BEGIN * "\n\n" * table_md * "\n\n" * _GEN_DOC_PILLAR_END * "\n\n" * suffix
            return (true, updated)
        end
        return (false, raw)
    end
    r_begin = findfirst(_GEN_PILLAR_BEGIN, raw)
    r_end = findfirst(_GEN_PILLAR_END, raw)
    if r_begin === nothing || r_end === nothing || first(r_end) <= last(r_begin)
        return (false, raw)
    end
    prefix = raw[1:last(r_begin)]
    suffix = raw[first(r_end):end]
    updated = prefix * "\n" * table_md * "\n" * suffix
    return (true, updated)
end

function _gen_write_atomic(path::String, content::String)::Nothing
    parent = dirname(path)
    isdir(parent) || mkpath(parent)
    tmp = joinpath(parent, ".gen_tmp_$(getpid())_$(time_ns()).md")
    try
        write(tmp, content)
        mv(tmp, path; force = true)
    catch
        isfile(tmp) && rm(tmp; force = true)
        rethrow()
    end
    return nothing
end

"""
    run_generate(; check::Bool=false, root::AbstractString=_GEN_ROOT) -> Bool

Regenerate the 3 zero-drift reference pages under `docs/src/reference/` and sync
delimited `PILLAR_TABLE` blocks in `README.md`, `docs/src/index.md`, and
`skills/friedman-cli/SKILL.md`.

When `check=true`, generates into `mktempdir()` and verifies byte-for-byte parity
against committed files without modifying the working tree. Returns `true` when
all targets match (or after successful write), `false` on drift in check mode.
"""
function run_generate(; check::Bool = false, root::AbstractString = _GEN_ROOT)::Bool
    ref_outputs = Pair{String,String}[
        joinpath("docs", "src", "reference", "presets-and-datasets.md") => _gen_render_presets_and_datasets(),
        joinpath("docs", "src", "reference", "errors-and-env.md") => _gen_render_errors_and_env(root),
        joinpath("docs", "src", "reference", "ops-index.md") => _gen_render_ops_index(),
    ]
    pillar_table = render_pillar_table()
    sync_targets = (
        ("README.md", false),
        (joinpath("docs", "src", "index.md"), true),
        (joinpath("skills", "friedman-cli", "SKILL.md"), false),
    )

    if !check
        for (rel, content) in ref_outputs
            _gen_write_atomic(joinpath(root, rel), content)
        end
        synced = String[]
        for (rel, is_doc) in sync_targets
            full = joinpath(root, rel)
            isfile(full) || continue
            raw = read(full, String)
            has_markers, updated = _gen_sync_pillar_block(raw, pillar_table; documenter = is_doc)
            if has_markers
                updated == raw || _gen_write_atomic(full, updated)
                push!(synced, rel)
            end
        end
        println(
            "generate_reference: wrote $(length(ref_outputs)) reference pages" *
            (isempty(synced) ? "" : " and synced PILLAR_TABLE in " * join(synced, ", ")),
        )
        return true
    end

    drifts = String[]
    mktempdir() do tmpdir
        for (rel, content) in ref_outputs
            staged = joinpath(tmpdir, rel)
            mkpath(dirname(staged))
            write(staged, content)
            committed = joinpath(root, rel)
            if !isfile(committed)
                push!(drifts, "$(rel): missing committed file")
            elseif read(committed) != read(staged)
                push!(drifts, "$(rel): out of sync with live registry (run `julia --project=. docs/generate_reference.jl`)")
            end
        end
        for (rel, is_doc) in sync_targets
            committed = joinpath(root, rel)
            isfile(committed) || continue
            raw = read(committed, String)
            has_markers, expected = _gen_sync_pillar_block(raw, pillar_table; documenter = is_doc)
            has_markers || continue
            staged = joinpath(tmpdir, rel)
            mkpath(dirname(staged))
            write(staged, expected)
            if Vector{UInt8}(codeunits(raw)) != read(staged)
                push!(drifts, "$(rel): PILLAR_TABLE block drifted (run `julia --project=. docs/generate_reference.jl`)")
            end
        end
    end

    if !isempty(drifts)
        for d in drifts
            println(stderr, "generate_reference --check DRIFT: $(d)")
        end
        return false
    end
    return true
end

if abspath(PROGRAM_FILE) == @__FILE__
    check_mode = "--check" in ARGS
    ok = run_generate(; check = check_mode)
    if check_mode && !ok
        exit(1)
    end
end
