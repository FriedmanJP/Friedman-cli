# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _PRESET_NAMES = (
    :bewley_banks,
    :blanchard_olg,
    :continuous_aiyagari,
    :dcegm_retirement,
    :huggett,
    :khan_thomas,
    :kmv_two_asset,
    :krusell_smith,
    :lifecycle_olg,
    :luo_2008,
    :mackowiak_wiederholt_2009,
    :one_asset_hank,
    :sims_2003,
    :smets_wouters_2007,
    :two_asset_hank,
)

const _BLOCK_NAMES = (
    :asset_market_block,
    :bond_market_block,
    :cobb_douglas_firm_block,
    :credit_market_block,
    :kt_wage_clearing_block,
    :two_asset_firm_block,
    :two_asset_market_block,
)

const _ALL_PRESET_NAMES = (_PRESET_NAMES..., _BLOCK_NAMES...)

const _PRESET_REGISTRY = Dict{Symbol,Function}(
    :bewley_banks => MEM.Presets.bewley_banks,
    :blanchard_olg => MEM.Presets.blanchard_olg,
    :continuous_aiyagari => MEM.Presets.continuous_aiyagari,
    :dcegm_retirement => MEM.Presets.dcegm_retirement,
    :huggett => MEM.Presets.huggett,
    :khan_thomas => MEM.Presets.khan_thomas,
    :kmv_two_asset => MEM.Presets.kmv_two_asset,
    :krusell_smith => MEM.Presets.krusell_smith,
    :lifecycle_olg => MEM.Presets.lifecycle_olg,
    :luo_2008 => MEM.Presets.luo_2008,
    :mackowiak_wiederholt_2009 => MEM.Presets.mackowiak_wiederholt_2009,
    :one_asset_hank => MEM.Presets.one_asset_hank,
    :sims_2003 => MEM.Presets.sims_2003,
    :smets_wouters_2007 => MEM.Presets.smets_wouters_2007,
    :two_asset_hank => MEM.Presets.two_asset_hank,
    :asset_market_block => MEM.Presets.asset_market_block,
    :bond_market_block => MEM.Presets.bond_market_block,
    :cobb_douglas_firm_block => MEM.Presets.cobb_douglas_firm_block,
    :credit_market_block => MEM.Presets.credit_market_block,
    :kt_wage_clearing_block => MEM.Presets.kt_wage_clearing_block,
    :two_asset_firm_block => MEM.Presets.two_asset_firm_block,
    :two_asset_market_block => MEM.Presets.two_asset_market_block,
)

const _PRESET_META = Dict{Symbol,Tuple{String,String,String}}(
    :bewley_banks => ("model", "ha", "Heterogeneous intermediary economy (Jamilov-Monacelli)"),
    :blanchard_olg => ("model", "ct_olg", "Blanchard-Yaari perpetual-youth overlapping generations economy"),
    :continuous_aiyagari => ("model", "ct_olg", "Continuous-time Aiyagari HJB-KFE economy (Achdou et al. 2022)"),
    :dcegm_retirement => ("model", "ha", "Discrete-continuous retirement choice economy (Iskhakov et al. 2017)"),
    :huggett => ("model", "ha", "Huggett (1993) pure-exchange incomplete-markets economy"),
    :khan_thomas => ("model", "ha", "Khan-Thomas (2008) lumpy investment heterogeneous-plant economy"),
    :kmv_two_asset => ("model", "ct_olg", "Kaplan-Moll-Violante (2018) continuous-time two-asset HANK economy"),
    :krusell_smith => ("model", "ha", "Krusell-Smith (1998) heterogeneous-agent RBC economy"),
    :lifecycle_olg => ("model", "ct_olg", "Finite-age life-cycle overlapping generations economy"),
    :luo_2008 => ("model", "ri", "Luo (2008) permanent-income rational inattention consumption model"),
    :mackowiak_wiederholt_2009 => ("model", "ri", "Mackowiak-Wiederholt (2009) rational inattention price-setting model"),
    :one_asset_hank => ("model", "ha", "One-asset heterogeneous-agent New Keynesian economy"),
    :sims_2003 => ("model", "ri", "Sims (2003) linear-quadratic-Gaussian rational inattention model"),
    :smets_wouters_2007 => ("model", "dsge", "Smets-Wouters (2007) medium-scale New Keynesian DSGE economy"),
    :two_asset_hank => ("model", "ha", "Two-asset liquid/illiquid heterogeneous-agent New Keynesian economy"),
    :asset_market_block => ("block", "shared_block", "Aggregate capital and optional labor market-clearing block"),
    :bond_market_block => ("block", "shared_block", "Pure-exchange risk-free bond market-clearing block"),
    :cobb_douglas_firm_block => ("block", "shared_block", "Competitive Cobb-Douglas production block"),
    :credit_market_block => ("block", "shared_block", "Aggregate bank credit market-clearing block"),
    :kt_wage_clearing_block => ("block", "shared_block", "Hansen-Rogerson wage market-clearing block"),
    :two_asset_firm_block => ("block", "shared_block", "Two-asset Cobb-Douglas firm and fiscal bond block"),
    :two_asset_market_block => ("block", "shared_block", "Simultaneous illiquid-capital and liquid-bond market-clearing block"),
)

const _PRESET_SYM_KWARGS = (:distribution, :units, :noise, :name, :grid_type)
const _PRESET_INT_KWARGS = (
    :n_a, :n_e, :n_k, :n_eps, :n_n, :n_xi, :n_periods, :n_shocks,
    :n_liquid, :n_illiquid, :I, :Ib, :Ia, :J, :J_retire,
)
const _PRESET_BOOL_KWARGS = (:endogenous_labor, :block_only, :annuities, :include_observables)

_jhas(d::AbstractDict, k::Symbol)::Bool = haskey(d, k) || haskey(d, string(k))
_jget(d::AbstractDict, k::Symbol, default = nothing) = haskey(d, k) ? d[k] : get(d, string(k), default)

function _jreq_sym(d::AbstractDict, ks::Tuple, field::AbstractString)::Symbol
    for k in ks
        v = _jget(d, k, nothing)
        if v !== nothing
            s = strip(string(v))
            !isempty(s) && return Symbol(s)
        end
    end
    throw(FrdcError("usage/missing-field", "Missing required identifier field '$(field)'."; exit_code = 2, field = field))
end

function _jfloat(v, field::AbstractString)::Float64
    v isa Real && !(v isa Bool) && return Float64(v)
    if v isa AbstractString
        s = lowercase(strip(String(v)))
        s == "inf" && return Inf
        s == "-inf" && return -Inf
        p = tryparse(Float64, s)
        p !== nothing && return p
    end
    throw(FrdcError("usage/invalid-number", "Field '$(field)' must be numeric."; exit_code = 2, field = field, expected = "number", got = string(v)))
end

_jopt_float(v, field::AbstractString)::Union{Nothing,Float64} = v === nothing ? nothing : _jfloat(v, field)

function _jint(v, field::AbstractString)::Int
    v isa Integer && !(v isa Bool) && return Int(v)
    v isa AbstractFloat && isfinite(v) && isinteger(v) && return Int(v)
    throw(FrdcError("usage/invalid-integer", "Field '$(field)' must be an integer."; exit_code = 2, field = field, expected = "integer", got = string(v)))
end

function _jbool(v, field::AbstractString)::Bool
    v isa Bool && return v
    if v isa AbstractString
        low = lowercase(strip(String(v)))
        low == "true" && return true
        low == "false" && return false
    end
    throw(FrdcError("usage/invalid-boolean", "Field '$(field)' must be a boolean."; exit_code = 2, field = field, expected = "boolean", got = string(v)))
end

function _jmatrix_float(v, field::AbstractString)::Matrix{Float64}
    v isa AbstractMatrix && return Matrix{Float64}(Float64.(v))
    if v isa AbstractVector && !isempty(v) && all(r -> r isa AbstractVector, v)
        nr, nc = length(v), length(v[1])
        nc >= 1 || throw(FrdcError("usage/invalid-matrix", "Matrix '$(field)' cannot have empty rows."; exit_code = 2, field = field))
        mat = Matrix{Float64}(undef, nr, nc)
        for i in 1:nr
            length(v[i]) == nc || throw(FrdcError("usage/invalid-matrix", "Ragged matrix rows in '$(field)'."; exit_code = 2, field = field))
            for j in 1:nc
                mat[i, j] = _jfloat(v[i][j], "$(field)[$(i),$(j)]")
            end
        end
        return mat
    end
    throw(FrdcError("usage/invalid-matrix", "Field '$(field)' must be a 2D numeric array."; exit_code = 2, field = field, got = string(typeof(v))))
end

function _jbounds(raw, def_lo::Float64, def_hi::Float64, field::AbstractString)::Tuple{Float64,Float64}
    raw === nothing && return (def_lo, def_hi)
    if (raw isa AbstractVector || raw isa Tuple) && length(raw) == 2
        lo = raw[1] === nothing ? def_lo : _jfloat(raw[1], "$(field)[1]")
        hi = raw[2] === nothing ? def_hi : _jfloat(raw[2], "$(field)[2]")
        return (lo, hi)
    end
    throw(FrdcError("usage/invalid-bounds", "Field '$(field)' must be a 2-element [lower, upper] array."; exit_code = 2, field = field, got = string(raw)))
end

function _edit_distance(a::AbstractString, b::AbstractString)::Int
    sa = collect(lowercase(String(a)))
    sb = collect(lowercase(String(b)))
    m, n = length(sa), length(sb)
    m == 0 && return n
    n == 0 && return m
    prev = collect(0:n)
    curr = Vector{Int}(undef, n + 1)
    for i in 1:m
        curr[1] = i
        ca = sa[i]
        for j in 1:n
            cost = ca == sb[j] ? 0 : 1
            curr[j + 1] = min(prev[j + 1] + 1, curr[j] + 1, prev[j] + cost)
        end
        prev, curr = curr, prev
    end
    return prev[n + 1]
end

function _closest_candidate(query::AbstractString, candidates)::Union{Nothing,String}
    isempty(candidates) && return nothing
    best_name = ""
    best_dist = typemax(Int)
    for c in candidates
        cs = string(c)
        d = _edit_distance(query, cs)
        if d < best_dist
            best_dist = d
            best_name = cs
        end
    end
    return best_name
end

function _preset_kwargs(fn::Function)::Vector{Symbol}
    out = Symbol[]
    for m in methods(fn)
        for kw in Base.kwarg_decl(m)
            ks = string(kw)
            endswith(ks, "...") && continue
            sym = Symbol(ks)
            sym in out || push!(out, sym)
        end
    end
    return out
end

function _coerce_preset_kwarg(preset_sym::Symbol, ksym::Symbol, val)
    val === nothing && return nothing
    if ksym === :info
        if val isa MEM.AbstractInformationStructure
            return val
        elseif val isa AbstractDict || val isa AbstractString
            return build_info_structure(val)
        end
        throw(FrdcError(
            "usage/invalid-preset-override",
            "Override ':info' must be an information structure or JSON object.";
            exit_code = 2, field = "overrides.info", got = string(typeof(val)),
        ))
    elseif ksym in _PRESET_SYM_KWARGS || (ksym === :cost && preset_sym === :kmv_two_asset)
        val isa Symbol && return val
        val isa AbstractString && return Symbol(strip(String(val)))
        throw(FrdcError(
            "usage/invalid-preset-override",
            "Override ':$(ksym)' for preset '$(preset_sym)' must be a string or symbol.";
            exit_code = 2, field = "overrides.$(ksym)", expected = "string", got = string(typeof(val)),
        ))
    elseif ksym in _PRESET_INT_KWARGS
        if val isa Integer && !(val isa Bool)
            return Int(val)
        elseif val isa AbstractFloat && isfinite(val) && isinteger(val)
            return Int(val)
        end
        throw(FrdcError(
            "usage/invalid-preset-override",
            "Override ':$(ksym)' for preset '$(preset_sym)' must be an integer.";
            exit_code = 2, field = "overrides.$(ksym)", expected = "integer", got = string(val),
        ))
    elseif ksym in _PRESET_BOOL_KWARGS
        val isa Bool && return val
        if val isa AbstractString
            low = lowercase(strip(String(val)))
            low == "true" && return true
            low == "false" && return false
        end
        throw(FrdcError(
            "usage/invalid-preset-override",
            "Override ':$(ksym)' for preset '$(preset_sym)' must be a boolean.";
            exit_code = 2, field = "overrides.$(ksym)", expected = "boolean", got = string(val),
        ))
    elseif val isa AbstractVector
        return Float64[Float64(x) for x in val]
    elseif val isa Integer && !(val isa Bool)
        return Int(val)
    elseif val isa Real && !(val isa Bool)
        return Float64(val)
    end
    return val
end

function _is_single_info_dict(d::AbstractDict)::Bool
    return haskey(d, "type") || haskey(d, :type) || haskey(d, "kind") || haskey(d, :kind)
end

function _attach_info_to_object(obj, info)
    if info isa MEM.AbstractInformationStructure
        if obj isa MEM.AbstractBlock
            return MEM.with_information(obj, info)
        elseif obj isa MEM.Economy && !isempty(obj.blocks)
            target_idx = findfirst(b -> b isa MEM.AbstractAgentBlock, obj.blocks)
            blk = obj.blocks[target_idx === nothing ? 1 : target_idx]
            return MEM.with_information(obj, MEM.block_name(blk) => info)
        end
        throw(FrdcError(
            "spec/invalid-info-target",
            "Cannot attach information structure to object of type $(typeof(obj)).";
            exit_code = 4, field = "info",
        ))
    elseif info isa Pair
        k = Symbol(info.first)
        v = info.second isa MEM.AbstractInformationStructure ? info.second : build_info_structure(info.second)
        return MEM.with_information(obj, k => v)
    elseif info isa AbstractString
        return _attach_info_to_object(obj, build_info_structure(info))
    elseif info isa AbstractDict
        if _is_single_info_dict(info)
            info_obj = build_info_structure(info)
            blk_raw = haskey(info, "block") ? info["block"] : get(info, :block, nothing)
            if blk_raw !== nothing && obj isa MEM.Economy
                return MEM.with_information(obj, Symbol(strip(string(blk_raw))) => info_obj)
            end
            return _attach_info_to_object(obj, info_obj)
        end
        isempty(info) && return obj
        pairs = Pair{Symbol,MEM.AbstractInformationStructure}[
            Symbol(strip(string(k))) => (v isa MEM.AbstractInformationStructure ? v : build_info_structure(v))
            for (k, v) in info
        ]
        return MEM.with_information(obj, pairs...)
    end
    throw(FrdcError(
        "usage/invalid-info",
        "Unsupported information specification of type $(typeof(info)).";
        exit_code = 2, field = "info",
    ))
end

"""
    list_presets_table(; kind=nothing) -> NamedTuple

Return a columnar `Tables.jl`-compatible summary of all 15 canonical models and
7 shared blocks exported by `MacroEconometricModels.Presets` together with their
accepted keyword arguments from `Base.kwarg_decl`.
"""
function list_presets_table(; kind::Union{Nothing,AbstractString} = nothing)::NamedTuple
    kind_filter = kind === nothing ? nothing : lowercase(strip(String(kind)))
    if kind_filter !== nothing && !(kind_filter in ("model", "block"))
        throw(FrdcError(
            "usage/invalid-preset-kind",
            "Preset kind filter must be 'model' or 'block', got '$(kind)'.";
            exit_code = 2, field = "kind", expected = "model, block", got = String(kind),
        ))
    end

    names_col = String[]
    kinds_col = String[]
    fams_col = String[]
    sums_col = String[]
    kws_col = String[]
    for sym in _ALL_PRESET_NAMES
        k_str, fam_str, sum_str = _PRESET_META[sym]
        if kind_filter !== nothing && k_str != kind_filter
            continue
        end
        fn = _PRESET_REGISTRY[sym]
        push!(names_col, string(sym))
        push!(kinds_col, k_str)
        push!(fams_col, fam_str)
        push!(sums_col, sum_str)
        push!(kws_col, join(string.(_preset_kwargs(fn)), ", "))
    end
    return (
        name = names_col,
        kind = kinds_col,
        family = fams_col,
        summary = sums_col,
        kwargs = kws_col,
    )
end

"""
    build_preset(name::AbstractString; overrides=Dict{String,Any}(), info=nothing)

Instantiate any of the 15 canonical `MacroEconometricModels.Presets` models or
7 shared blocks with validated keyword overrides and optional pre-GE information
attachment via `MEM.with_information`.
"""
function build_preset(
    name::AbstractString;
    overrides::AbstractDict = Dict{String,Any}(),
    info = nothing,
)
    norm = lowercase(replace(strip(String(name)), "-" => "_"))
    sym = Symbol(norm)
    if !haskey(_PRESET_REGISTRY, sym)
        best = _closest_candidate(norm, _ALL_PRESET_NAMES)
        patch = best === nothing ? nothing :
            [Dict{String,Any}("op" => "replace", "path" => "/name", "value" => best)]
        throw(FrdcError(
            "usage/unknown-preset",
            "Unknown structural preset '$(name)'.";
            exit_code = 2,
            field = "name",
            expected = join(string.(_ALL_PRESET_NAMES), ", "),
            got = String(name),
            fix_hint = best === nothing ? "Run structural.preset --list to view available presets." :
                "Did you mean '$(best)'? Run structural.preset --list to view all 22 presets and blocks.",
            suggested_patch = patch,
        ))
    end

    fn = _PRESET_REGISTRY[sym]
    valid_kws = _preset_kwargs(fn)
    kw_map = Dict{Symbol,Any}()
    for (raw_k, raw_v) in overrides
        ksym = Symbol(strip(string(raw_k)))
        if !(ksym in valid_kws)
            best_kw = _closest_candidate(string(ksym), valid_kws)
            patch = best_kw === nothing ? nothing :
                [Dict{String,Any}("op" => "replace", "path" => "/overrides/$(ksym)", "value" => best_kw)]
            throw(FrdcError(
                "usage/invalid-preset-override",
                "Preset '$(sym)' does not accept keyword argument ':$(ksym)'.";
                exit_code = 2,
                field = "overrides.$(ksym)",
                expected = join(string.(valid_kws), ", "),
                got = string(ksym),
                fix_hint = "Valid overrides for '$(sym)': $(join(string.(valid_kws), ", ")).",
                suggested_patch = patch,
            ))
        end
        kw_map[ksym] = _coerce_preset_kwarg(sym, ksym, raw_v)
    end

    post_info = (info isa AbstractString && startswith(strip(String(info)), "{")) ? JSON3.read(strip(String(info))) : info
    if post_info !== nothing && (:info in valid_kws) && !haskey(kw_map, :info)
        if post_info isa MEM.AbstractInformationStructure
            kw_map[:info] = post_info
            post_info = nothing
        elseif post_info isa AbstractString
            kw_map[:info] = build_info_structure(post_info)
            post_info = nothing
        elseif post_info isa AbstractDict && _is_single_info_dict(post_info) &&
               !haskey(post_info, "block") && !haskey(post_info, :block)
            kw_map[:info] = build_info_structure(post_info)
            post_info = nothing
        end
    end

    obj = try
        isempty(kw_map) ? fn() : fn(; (k => v for (k, v) in kw_map)...)
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.preset"))
    end

    if post_info !== nothing
        obj = try
            _attach_info_to_object(obj, post_info)
        catch ex
            ex isa FrdcError && rethrow()
            throw(map_exception(ex; op = "structural.preset"))
        end
    end

    return obj
end
