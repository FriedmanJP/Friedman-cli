# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Shared build-time catalog harvester consumed by both tools/gen_fastpath_pack.jl
# and tools/gen_search_db.jl so there is exactly one build-time reader of the
# Friedman operation registry, presets, DGPs, bundled datasets, references.toml,
# and schema/search_catalog.toml.

module CatalogHarvest

using Friedman

const _TOML_UUID = Base.UUID("fa267f1f-6049-4f14-aa54-33bafae1ed76")
const _TOML_MOD = Ref{Any}(nothing)

function _toml()
    m = _TOML_MOD[]
    if m === nothing
        m = Base.require(Base.PkgId(_TOML_UUID, "TOML"))
        _TOML_MOD[] = m
    end
    return m
end

const ENVELOPE_SCHEMA_VERSION = 2
const MCP_PROTOCOL_VERSION = "2024-11-05"

const PILLAR_SUMMARIES = Dict{Symbol,String}(
    :core => "JLD2 v2 handle inspection, keys, tabular preview, comparison, manifests, reproducibility, and script export.",
    :math => "HAC/LRV covariance, robust and spatial Conley SEs, wild cluster bootstrap, MIDAS weights, and numerical linear algebra.",
    :data => "23 example datasets, CSV/JSON/JLD2 I/O, cleaning, transforms, panel ops, missingness/MI, frequency alignment, 36 DGPs, and 8 truth oracles.",
    :timeseries => "ARMA/ARIMA/SARIMA/ARDL/NARDL/MIDAS, state-space/BSM/sim-smoother, filters, spectral analysis, GARCH/SV, and nonlinear models.",
    :multivariate => "VAR/BVAR/TVP/MF-VAR, VECM, PVAR, SVAR (28 IDs), LP, factor/GDFM/QFM models, nowcasting, forecasting, and IRF/FEVD/HD.",
    :regression => "OLS/WLS, IV/2SLS/LIML, 3SLS/SUR, quantile, RDD, logit/probit/count, panel FE/RE/IV, DiD, penalized, nonparametric, and GMM/SMM.",
    :teststat => "Unit-root, cointegration, structural breaks, panel UR/coint, MCAR/Wald-MI, forecast accuracy, normality, and residual diagnostics.",
    :structural => "48 structural presets and blocks (33 models, 15 blocks), zero-eval DSL, 16 solvers, 10 estimators, HA diagnostics, and policy counterfactuals.",
    :io => "Input-output production networks, Leontief/Ghosh multipliers, RAS balancing, linkages, SDA, trade footprints, and Baqaee-Farhi equilibrium.",
    :reporting => "Polymorphic text, LaTeX, and HTML model reports plus bibliographic citations (text/BibTeX/LaTeX/HTML).",
    :plotting => "Headless SVG, PNG, PDF, and interactive HTML econometric plots (--describe, --var-labels, --batch).",
    :control => "Schema discovery, DAG pipelines (run), parameter sweeps (sweep), Overwatch jobs (job.*), daemon lifecycle, cache.*, MCP serve, and skill.*.",
)

const _UNICODE_ASCII_FOLD = Dict{Char,Char}(
    'á' => 'a', 'à' => 'a', 'ä' => 'a', 'â' => 'a', 'ã' => 'a', 'å' => 'a',
    'Á' => 'a', 'À' => 'a', 'Ä' => 'a', 'Â' => 'a', 'Ã' => 'a', 'Å' => 'a',
    'é' => 'e', 'è' => 'e', 'ë' => 'e', 'ê' => 'e', 'ě' => 'e',
    'É' => 'e', 'È' => 'e', 'Ë' => 'e', 'Ê' => 'e', 'Ě' => 'e',
    'í' => 'i', 'ì' => 'i', 'ï' => 'i', 'î' => 'i', 'ı' => 'i',
    'Í' => 'i', 'Ì' => 'i', 'Ï' => 'i', 'Î' => 'i',
    'ó' => 'o', 'ò' => 'o', 'ö' => 'o', 'ô' => 'o', 'õ' => 'o', 'ø' => 'o',
    'Ó' => 'o', 'Ò' => 'o', 'Ö' => 'o', 'Ô' => 'o', 'Õ' => 'o', 'Ø' => 'o',
    'ú' => 'u', 'ù' => 'u', 'ü' => 'u', 'û' => 'u',
    'Ú' => 'u', 'Ù' => 'u', 'Ü' => 'u', 'Û' => 'u',
    'ç' => 'c', 'Ç' => 'c', 'ć' => 'c', 'Ć' => 'c',
    'ń' => 'n', 'Ń' => 'n', 'ñ' => 'n', 'Ñ' => 'n',
    'š' => 's', 'Š' => 's', 'ž' => 'z', 'Ž' => 'z', 'ý' => 'y', 'Ý' => 'y',
)

"""
    delatex_ascii(s::AbstractString) -> String

Strip common BibTeX/LaTeX accent escapes and fold Unicode diacritics to
lowercase ASCII tokens for citation search indexing.
"""
function delatex_ascii(s::AbstractString)::String
    out = String(s)
    for (pat, rep) in (
        ("\\\\'\\i", "i"), ("\\'\\i", "i"), ("{\\'\\i}", "i"), ("{\\'i}", "i"),
        ("\\\\'i", "i"), ("\\'i", "i"),
        ("{\\'a}", "a"), ("\\'a", "a"), ("{\\`a}", "a"), ("\\`a", "a"),
        ("{\\'c}", "c"), ("\\'c", "c"), ("{\\c{c}}", "c"), ("\\c{c}", "c"),
        ("{\\'e}", "e"), ("\\'e", "e"), ("{\\`e}", "e"), ("\\`e", "e"),
        ("\\v{e}", "e"), ("{\\v{e}}", "e"),
        ("{\\'n}", "n"), ("\\'n", "n"), ("{\\~n}", "n"), ("\\~n", "n"),
        ("{\\'o}", "o"), ("\\'o", "o"), ("{\\`O}", "o"), ("\\`O", "o"),
        ("{\\o}", "o"), ("\\o{}", "o"), ("{\\O}", "o"), ("\\O{}", "o"),
        ("{\\'u}", "u"), ("\\'u", "u"), ("{\\`u}", "u"), ("\\`u", "u"),
        ("{\\\"a}", "a"), ("\\\"a", "a"), ("{\\\"A}", "a"), ("\\\"A", "a"),
        ("{\\\"o}", "o"), ("\\\"o", "o"), ("{\\\"O}", "o"), ("\\\"O", "o"),
        ("{\\\"u}", "u"), ("\\\"u", "u"), ("{\\\"U}", "u"), ("\\\"U", "u"),
        ("{\\v{s}}", "s"), ("\\v{s}", "s"), ("{\\v{z}}", "z"), ("\\v{z}", "z"),
        ("\\&", " "), ("---", " "), ("--", " "),
        ("{", ""), ("}", ""), ("\\", ""),
    )
        out = replace(out, pat => rep)
    end
    io = IOBuffer()
    for ch in out
        print(io, get(_UNICODE_ASCII_FOLD, ch, lowercase(ch)))
    end
    return String(take!(io))
end

"""
    extract_author_surnames(authors_raw::AbstractString) -> Vector{String}

Extract unique ASCII-folded author surname tokens from a BibTeX `author` field
(`"Last1, First1 and Last2, First2"`).
"""
function extract_author_surnames(authors_raw::AbstractString)::Vector{String}
    seen = Set{String}()
    out = String[]
    for raw_part in split(String(authors_raw), " and ")
        part = strip(raw_part)
        isempty(part) && continue
        surname_raw = occursin(',', part) ? strip(first(split(part, ','))) : last(split(part))
        folded = delatex_ascii(surname_raw)
        clean_spaced = strip(replace(folded, r"[^a-z0-9]+" => " "))
        isempty(clean_spaced) && continue
        for tok in split(clean_spaced)
            if !(tok in seen)
                push!(seen, tok)
                push!(out, tok)
            end
        end
        joined = replace(folded, r"[^a-z0-9]+" => "")
        if length(joined) >= 3 && !(joined in seen) && occursin('\'', folded)
            push!(seen, joined)
            push!(out, joined)
        end
    end
    return out
end

function pack_json_safe(x)
    x isa Symbol && return string(x)
    if x isa AbstractVector
        return Any[pack_json_safe(el) for el in x]
    elseif x isa Tuple
        return Any[pack_json_safe(el) for el in x]
    elseif x isa AbstractDict
        return Dict{String,Any}(string(k) => pack_json_safe(v) for (k, v) in pairs(x))
    end
    return x
end

function _pack_bound_val(p::Friedman.ParamSpec, b::Real)
    return (p.type == :int && isinteger(b)) ? Int(round(b)) : Float64(b)
end

function _pack_param_bounds!(target::Dict{String,Any}, p::Friedman.ParamSpec)::Nothing
    for (prop_sym, json_key) in (
        (:min_val, "minimum"),
        (:max_val, "maximum"),
        (:exclusive_min, "exclusiveMinimum"),
        (:exclusive_max, "exclusiveMaximum"),
    )
        if hasproperty(p, prop_sym)
            bv = getproperty(p, prop_sym)
            if bv isa Real && !(bv isa Bool) && isfinite(Float64(bv)) && !haskey(target, json_key)
                target[json_key] = _pack_bound_val(p, bv)
            end
        end
    end
    return nothing
end

function _pack_param_dict(p::Friedman.ParamSpec)::Dict{String,Any}
    d = Dict{String,Any}(
        "name" => string(p.name),
        "flag" => p.cli_flag,
        "type" => string(p.type),
        "required" => p.required,
        "default" => pack_json_safe(p.default),
        "choices" => p.choices === nothing ? nothing : copy(p.choices),
        "description" => p.description,
    )
    _pack_param_bounds!(d, p)
    return d
end

function _extract_alias_strings(entry)::Vector{String}
    out = String[]
    entry isa AbstractDict || return out
    for raw in get(entry, "aliases", Any[])
        if raw isa AbstractString
            s = strip(String(raw))
            !isempty(s) && push!(out, s)
        elseif raw isa AbstractDict
            s = strip(string(get(raw, "alias", "")))
            !isempty(s) && push!(out, s)
        end
    end
    return out
end

function _pack_op_dict(spec::Friedman.OpSpec, search_entry)::Dict{String,Any}
    schema_dict = Friedman.op_json_schema(spec)
    props = get(schema_dict, "properties", nothing)
    if props isa AbstractDict
        for p in spec.params
            prop_obj = get(props, string(p.name), nothing)
            prop_obj isa Dict{String,Any} && _pack_param_bounds!(prop_obj, p)
        end
    end
    d = Dict{String,Any}(
        "id" => spec.id,
        "path" => copy(spec.path),
        "pillar" => string(spec.pillar),
        "bit" => Int(Friedman.PILLAR_BITS[spec.pillar]),
        "summary" => spec.summary,
        "tags" => copy(spec.tags),
        "accepts_handle" => spec.accepts_handle,
        "produces_handle" => spec.produces_handle,
        "supports_plot" => spec.supports_plot,
        "cost_class" => string(spec.cost_class),
        "base_mem_mb" => spec.base_mem_mb,
        "pure_compute" => spec.pure_compute,
        "upstream_fn" => spec.upstream_fn === nothing ? nothing : string(spec.upstream_fn),
        "params" => Dict{String,Any}[_pack_param_dict(p) for p in spec.params],
        "schema" => schema_dict,
    )
    aliases = _extract_alias_strings(search_entry)
    if !isempty(aliases)
        d["search_keywords"] = join(aliases, " ")
    end
    return d
end

"""
    find_mems_references_path(repo_root::AbstractString) -> String

Locate `MacroEconometricModels/data/references.toml` from the loaded package
directory (with sibling checkout fallback).
"""
function find_mems_references_path(repo_root::AbstractString)::String
    mems_dir = pkgdir(Friedman.MEM)
    if mems_dir !== nothing
        p = joinpath(mems_dir, "data", "references.toml")
        isfile(p) && return p
    end
    sibling = normpath(joinpath(String(repo_root), "..", "MacroEconometricModels", "data", "references.toml"))
    isfile(sibling) && return sibling
    error("Could not locate MacroEconometricModels data/references.toml")
end

"""
    load_mems_references(repo_root::AbstractString)

Parse `MacroEconometricModels/data/references.toml` into `(path, references, type_refs)`.
"""
function load_mems_references(repo_root::AbstractString)
    refs_path = find_mems_references_path(repo_root)
    raw = _toml().parsefile(refs_path)
    raw_refs = get(raw, "references", Dict{String,Any}())
    refs = Dict{String,Any}()
    for (k, d) in pairs(raw_refs)
        ks = String(k)
        authors = String(get(d, "authors", ""))
        title = String(get(d, "title", ""))
        refs[ks] = Dict{String,Any}(
            "key" => ks,
            "authors" => authors,
            "surnames" => extract_author_surnames(authors),
            "year" => Int(get(d, "year", 0)),
            "title" => title,
            "title_ascii" => delatex_ascii(title),
            "journal" => String(get(d, "journal", "")),
            "entry_type" => String(get(d, "entry_type", "")),
            "doi" => String(get(d, "doi", "")),
        )
    end
    raw_tr = get(raw, "type_refs", Dict{String,Any}())
    type_refs = Dict{String,Vector{String}}()
    for (k, v) in pairs(raw_tr)
        if v isa AbstractVector
            type_refs[String(k)] = String[String(x) for x in v]
        end
    end
    return (refs_path, refs, type_refs)
end

"""
    load_search_catalog_toml(path::AbstractString) -> Dict{String,Any}

Parse `schema/search_catalog.toml` using Julia's stdlib TOML parser.
"""
function load_search_catalog_toml(path::AbstractString)::Dict{String,Any}
    isfile(path) || error("Missing search catalog TOML: $(path)")
    return _toml().parsefile(String(path))
end

function _harvest_presets()::Vector{Dict{String,Any}}
    out = Dict{String,Any}[]
    if isdefined(Friedman, :_CATALOG_REGISTRY) && isdefined(Friedman, :_PRESET_META)
        reg = getfield(Friedman, :_CATALOG_REGISTRY)
        meta = getfield(Friedman, :_PRESET_META)
        for nm in sort!(collect(keys(reg)); by = string)
            kind, family, desc = get(meta, nm, ("preset", "structural", ""))
            push!(out, Dict{String,Any}(
                "name" => string(nm),
                "kind" => String(kind),
                "family" => String(family),
                "description" => String(desc),
            ))
        end
    end
    return out
end

function _harvest_dgps()::Vector{Dict{String,Any}}
    out = Dict{String,Any}[]
    if isdefined(Friedman, :_SIM_DGP_SPECS)
        specs = getfield(Friedman, :_SIM_DGP_SPECS)
        for s in specs
            push!(out, Dict{String,Any}(
                "name" => String(s.name),
                "mems" => String(s.mems),
                "container" => String(s.container),
                "kwargs" => String[string(k) for k in s.kwargs],
            ))
        end
        sort!(out; by = d -> d["name"])
    end
    return out
end

function _harvest_datasets()::Vector{Dict{String,Any}}
    out = Dict{String,Any}[]
    if isdefined(Friedman, :_EXAMPLE_CATALOG)
        cat = getfield(Friedman, :_EXAMPLE_CATALOG)
        for e in cat
            push!(out, Dict{String,Any}(
                "name" => String(e.name),
                "kind" => String(e.kind),
                "description" => String(e.description),
            ))
        end
        sort!(out; by = d -> d["name"])
    end
    return out
end

function _harvest_command_trees(ops_raw::Vector{Friedman.OpSpec})
    top_set = Set{String}()
    prefixes = Dict{String,Vector{String}}()
    for spec in ops_raw
        isempty(spec.path) && continue
        push!(top_set, spec.path[1])
        for depth in 1:length(spec.path)
            pref = join(spec.path[1:depth], " ")
            push!(get!(prefixes, pref, String[]), spec.id)
        end
    end
    top_commands = sort!(collect(top_set))
    for (_, ids) in prefixes
        sort!(ids)
    end
    return (top_commands, prefixes)
end

function _harvest_mcp_and_docs()
    all_mcp_tools = Friedman.build_mcp_tools(;
        mode = :all,
        pillar_mask = Friedman.PILLAR_ALL_MASK,
    )
    expected_control = (
        "frdc_discover",
        "frdc_exec",
        "frdc_run_dag",
        "frdc_handle",
        "frdc_schema",
        "frdc_job",
        "frdc_sweep",
    )
    expected_pillars = Tuple("frdc_" * string(p) for p in Friedman.PILLAR_ORDER)
    control_set = Set{String}(expected_control)
    pillar_set = Set{String}(expected_pillars)
    mcp_control_tools = Dict{String,Any}[t for t in all_mcp_tools if String(t["name"]) in control_set]
    mcp_pillar_tools = Dict{String,Any}[t for t in all_mcp_tools if String(t["name"]) in pillar_set]
    length(mcp_control_tools) == length(expected_control) ||
        error("Expected $(length(expected_control)) MCP control tools, got $(length(mcp_control_tools))")
    length(mcp_pillar_tools) == length(expected_pillars) ||
        error("Expected $(length(expected_pillars)) MCP pillar tools, got $(length(mcp_pillar_tools))")

    mcp_resources = Dict{String,Any}[]
    for meta in Friedman.list_doc_resources()
        uri = String(meta["uri"])
        res = Friedman.read_doc_resource(uri)
        (res === nothing || isempty(res["contents"])) &&
            error("Missing embedded MCP doc resource '$(uri)' during catalog harvest")
        txt = String(res["contents"][1]["text"])
        push!(mcp_resources, Dict{String,Any}(
            "uri" => uri,
            "name" => String(meta["name"]),
            "description" => String(meta["description"]),
            "mimeType" => String(meta["mimeType"]),
            "text" => txt,
        ))
    end
    skill_bundle = Friedman.skill_bundle_files()
    return (
        mcp_control_tools = mcp_control_tools,
        mcp_pillar_tools = mcp_pillar_tools,
        mcp_instructions = Friedman.MCP_BOOTSTRAP_INSTRUCTIONS,
        mcp_resources = mcp_resources,
        skill_bundle = skill_bundle,
    )
end

"""
    harvest_catalog(; repo_root, catalog_path, include_mcp=false, require_search_toml=true)

Single build-time reader of the live `Friedman` registry, command prefix trees,
presets, DGPs, bundled datasets, `MacroEconometricModels` `data/references.toml`,
and `schema/search_catalog.toml`.
"""
function harvest_catalog(;
    repo_root::AbstractString = normpath(joinpath(@__DIR__, "..")),
    catalog_path::AbstractString = joinpath(repo_root, "schema", "search_catalog.toml"),
    include_mcp::Bool = false,
    require_search_toml::Bool = true,
)
    ops_raw = sort!(collect(Friedman.list_ops(; pillar_mask = Friedman.PILLAR_ALL_MASK)); by = s -> s.id)
    counts = Dict{Symbol,Int}()
    for spec in ops_raw
        counts[spec.pillar] = get(counts, spec.pillar, 0) + 1
    end

    all_pillars = Symbol[p for p in Friedman.PILLAR_ORDER]
    push!(all_pillars, :control)
    pillars_payload = Vector{Dict{String,Any}}(undef, length(all_pillars))
    for (i, p) in enumerate(all_pillars)
        pillars_payload[i] = Dict{String,Any}(
            "name" => string(p),
            "bit" => Int(Friedman.PILLAR_BITS[p]),
            "count" => get(counts, p, 0),
            "summary" => get(PILLAR_SUMMARIES, p, "Econometric operations for $(p)."),
        )
    end

    search_toml = if isfile(catalog_path)
        load_search_catalog_toml(catalog_path)
    elseif require_search_toml
        error("Missing required search catalog TOML: $(catalog_path)")
    else
        Dict{String,Any}()
    end
    search_ops = get(search_toml, "ops", Dict{String,Any}())
    ops_payload = Dict{String,Any}[
        _pack_op_dict(spec, get(search_ops, spec.id, nothing))
        for spec in ops_raw
    ]

    top_commands, command_prefixes = _harvest_command_trees(ops_raw)
    presets = _harvest_presets()
    dgps = _harvest_dgps()
    datasets = _harvest_datasets()
    refs_path, references, type_refs = load_mems_references(repo_root)

    mcp_data = include_mcp ? _harvest_mcp_and_docs() : nothing
    return (
        cli_version = String(Friedman.FRDC_VERSION),
        mems_version = String(Friedman.MEMS_VERSION),
        julia_version = string(VERSION),
        envelope_schema_version = ENVELOPE_SCHEMA_VERSION,
        mcp_protocol_version = MCP_PROTOCOL_VERSION,
        pillars = pillars_payload,
        ops_raw = ops_raw,
        ops = ops_payload,
        top_commands = top_commands,
        command_prefixes = command_prefixes,
        presets = presets,
        dgps = dgps,
        datasets = datasets,
        refs_path = refs_path,
        references = references,
        type_refs = type_refs,
        search_toml = search_toml,
        mcp = mcp_data,
    )
end

end # module CatalogHarvest
