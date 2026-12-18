# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const PILLAR_ORDER = (
    :core,
    :math,
    :data,
    :timeseries,
    :multivariate,
    :regression,
    :teststat,
    :structural,
    :io,
    :reporting,
    :plotting,
)

const PILLAR_BITS = Dict{Symbol,UInt16}(
    :core => 0x0001,
    :math => 0x0002,
    :data => 0x0004,
    :timeseries => 0x0008,
    :multivariate => 0x0010,
    :regression => 0x0020,
    :teststat => 0x0040,
    :structural => 0x0080,
    :io => 0x0100,
    :reporting => 0x0200,
    :plotting => 0x0400,
    :control => 0x0800,
)

const PILLAR_ALL_MASK = UInt16(0x0fff)

const VALID_PARAM_TYPES = (
    :string,
    :int,
    :float,
    :bool,
    :symbol,
    :handle,
    :handle_or_json,
    :path,
    :json,
    :array_string,
    :array_float,
    :array_int,
)

"""
    json_pointer_escape(s::AbstractString) -> String

Escape a single RFC 6901 JSON Pointer reference token (`~` -> `~0`, `/` -> `~1`).
"""
json_pointer_escape(s::AbstractString)::String =
    replace(replace(String(s), "~" => "~0"), "/" => "~1")

"""
    parse_pillar_mask(raw::AbstractString; pointer_path::String="/pillars") -> UInt16

Parse a pillar selector string (`"all"` or comma-separated pillar names) into a
12-bit pillar mask. Always includes the `:control` bit (`0x0800`).
"""
function parse_pillar_mask(raw::AbstractString; pointer_path::String = "/pillars")::UInt16
    trimmed = lowercase(strip(String(raw)))
    if isempty(trimmed)
        throw(FrdcError(
            "usage/invalid-pillar",
            "Pillar selector cannot be empty.";
            exit_code = 2,
            retryable = true,
            field = "pillars",
            expected = "all or comma-separated pillar names: " * join(string.(PILLAR_ORDER), ", "),
            got = trimmed,
            fix_hint = "Pass --pillars all or a comma-separated list of valid pillar names.",
        ))
    end
    if trimmed == "all"
        return PILLAR_ALL_MASK
    end
    mask = PILLAR_BITS[:control]
    tokens = String[strip(String(part)) for part in split(trimmed, ",")]
    for (i, tok) in enumerate(tokens)
        if isempty(tok)
            throw(FrdcError(
                "usage/invalid-pillar",
                "Empty pillar token in '$(raw)'.";
                exit_code = 2,
                retryable = true,
                field = "pillars",
                expected = "all or comma-separated pillar names: " * join(string.(PILLAR_ORDER), ", "),
                got = String(raw),
                fix_hint = "Remove extra commas from --pillars.",
            ))
        end
        if tok == "all"
            mask |= PILLAR_ALL_MASK
            continue
        end
        sym = Symbol(tok)
        bit = get(PILLAR_BITS, sym, UInt16(0))
        if bit == UInt16(0)
            valid_list = join(string.(PILLAR_ORDER), ", ")
            nearest = _nearest_candidate(tok, String[string(p) for p in PILLAR_ORDER])
            patch = if nearest === nothing
                nothing
            else
                fixed = copy(tokens)
                fixed[i] = nearest
                Dict{String,Any}[
                    Dict{String,Any}("op" => "replace", "path" => pointer_path, "value" => join(fixed, ",")),
                ]
            end
            throw(FrdcError(
                "usage/invalid-pillar",
                "Unknown pillar '$(tok)'.";
                exit_code = 2,
                retryable = true,
                field = "pillars",
                expected = valid_list,
                got = tok,
                fix_hint = nearest === nothing ?
                    "Valid pillars: $(valid_list)." :
                    "Did you mean '$(nearest)'? Valid pillars: $(valid_list).",
                suggested_patch = patch,
            ))
        end
        mask |= bit
    end
    return mask
end

"""
    mask_to_pillars(mask::UInt16) -> Vector{Symbol}

Return enabled domain pillars in canonical `PILLAR_ORDER`.
"""
function mask_to_pillars(mask::UInt16)::Vector{Symbol}
    return Symbol[p for p in PILLAR_ORDER if (mask & PILLAR_BITS[p]) != UInt16(0)]
end

"""
    pillar_enabled(pillar::Symbol, mask::UInt16) -> Bool

Check whether `pillar` is permitted under `mask`.
"""
function pillar_enabled(pillar::Symbol, mask::UInt16)::Bool
    return (mask & get(PILLAR_BITS, pillar, UInt16(0))) != UInt16(0)
end

struct ParamSpec
    name::Symbol
    cli_flag::String
    type::Symbol
    required::Bool
    default::Any
    choices::Union{Nothing,Vector{String}}
    description::String
    upstream_kwarg::Union{Nothing,Symbol}
    min_val::Union{Nothing,Float64}
    max_val::Union{Nothing,Float64}
    exclusive_min::Union{Nothing,Float64}
    exclusive_max::Union{Nothing,Float64}
end

@inline _opt_bound_f64(@nospecialize(x))::Union{Nothing,Float64} = x === nothing ? nothing : Float64(x)

function ParamSpec(
    name::Symbol,
    cli_flag::String,
    type::Symbol,
    required::Bool,
    @nospecialize(default::Any),
    choices::Union{Nothing,Vector{String}},
    description::String,
    upstream_kwarg::Union{Nothing,Symbol},
)
    return ParamSpec(
        name, cli_flag, type, required, default, choices, description, upstream_kwarg,
        nothing, nothing, nothing, nothing,
    )
end

function ParamSpec(
    name::Symbol;
    cli_flag::String = "--" * replace(string(name), "_" => "-"),
    type::Symbol = :string,
    required::Bool = false,
    default::Any = nothing,
    choices::Union{Nothing,AbstractVector{<:AbstractString}} = nothing,
    description::AbstractString = "",
    upstream_kwarg::Union{Nothing,Symbol} = nothing,
    min_val::Union{Nothing,Real} = nothing,
    max_val::Union{Nothing,Real} = nothing,
    exclusive_min::Union{Nothing,Real} = nothing,
    exclusive_max::Union{Nothing,Real} = nothing,
)
    choices_vec = choices === nothing ? nothing : String[String(c) for c in choices]
    return ParamSpec(
        name, cli_flag, type, required, default, choices_vec, String(description), upstream_kwarg,
        _opt_bound_f64(min_val), _opt_bound_f64(max_val),
        _opt_bound_f64(exclusive_min), _opt_bound_f64(exclusive_max),
    )
end

const _IMPURE_OP_IDS = ("data.import", "data.export", "data.load", "plot", "report", "report.refs", "run", "serve", "schema", "structural.build")
const _PURE_TOP_OPS = ("irf", "fevd", "hd", "forecast", "nowcast")
const _PURE_DATA_OPS = ("data.example", "data.transform", "data.simulate", "data.describe", "data.diagnose", "data.balance", "data.dropna", "data.fix", "data.keeprows", "data.truth")
const _HEAVY_OP_IDS = ("structural.estimate", "estimate.multivariate.tvpvar", "estimate.multivariate.mfvar", "run")
const _FAST_EXACT_OPS = (
    "report", "report.refs", "structural.preset", "structural.determinacy",
    "structural.steady-state", "structural.steady_state",
    "estimate.regression.ols", "estimate.regression.reg", "estimate.regression.iv",
    "estimate.regression.logit", "estimate.regression.probit",
)
const _PURE_PREFIXES = ("math.", "test.", "filter.", "spectral.", "estimate.", "identify.", "select.", "io.", "forecast.", "nowcast.", "structural.", "data.panel.")
const _FAST_PREFIXES = ("handle.", "data.", "math.", "test.", "filter.", "spectral.", "select.", "io.")

@inline _cost_class_base_mem(cost_class::Symbol)::Int =
    cost_class === :fast ? 16 : (cost_class === :heavy ? 256 : 64)

function _infer_op_metadata(id::String, pillar::Symbol)::Tuple{Bool,Symbol,Int}
    pure = if pillar === :control || startswith(id, "handle.") || startswith(id, "daemon.") ||
              startswith(id, "cache.") || (id in _IMPURE_OP_IDS)
        false
    else
        any(p -> startswith(id, p), _PURE_PREFIXES) || (id in _PURE_TOP_OPS) || (id in _PURE_DATA_OPS)
    end
    cost = if id in _HEAVY_OP_IDS
        :heavy
    elseif pillar === :control || (id in _FAST_EXACT_OPS) || any(p -> startswith(id, p), _FAST_PREFIXES)
        :fast
    else
        :standard
    end
    return (pure, cost, _cost_class_base_mem(cost))
end

struct OpSpec
    id::String
    path::Vector{String}
    pillar::Symbol
    summary::String
    params::Vector{ParamSpec}
    handler::Function
    upstream_fn::Union{Nothing,Symbol}
    upstream_kwargs::Vector{Symbol}
    accepts_handle::Bool
    produces_handle::Bool
    supports_plot::Bool
    tags::Vector{String}
    pure_compute::Bool
    cost_class::Symbol
    base_mem_mb::Int
end

function OpSpec(
    id::String,
    @nospecialize(handler::Function);
    path::AbstractVector{<:AbstractString} = split(id, "."),
    pillar::Symbol = :core,
    summary::AbstractString = "",
    params::AbstractVector{ParamSpec} = ParamSpec[],
    upstream_fn::Union{Nothing,Symbol} = nothing,
    upstream_kwargs::AbstractVector{Symbol} = Symbol[],
    accepts_handle::Bool = false,
    produces_handle::Bool = false,
    supports_plot::Bool = false,
    tags::AbstractVector{<:AbstractString} = String[],
    pure_compute::Union{Nothing,Bool} = nothing,
    cost_class::Union{Nothing,Symbol} = nothing,
    base_mem_mb::Union{Nothing,Int} = nothing,
)
    def_pure, def_cost, def_mem = _infer_op_metadata(id, pillar)
    eff_pure = pure_compute === nothing ? def_pure : pure_compute
    eff_cost = cost_class === nothing ? def_cost : cost_class
    if !(eff_cost in (:fast, :standard, :heavy))
        throw(FrdcError(
            "usage/invalid-choice",
            "Invalid OpSpec cost_class ':$(eff_cost)' for '$(id)'.";
            exit_code = 2,
            field = "cost_class",
            expected = "fast, standard, heavy",
            got = string(eff_cost),
        ))
    end
    eff_mem = base_mem_mb === nothing ?
        (cost_class === nothing ? def_mem : _cost_class_base_mem(eff_cost)) :
        max(1, base_mem_mb)
    return OpSpec(
        id,
        String[String(t) for t in path],
        pillar,
        String(summary),
        ParamSpec[p for p in params],
        handler,
        upstream_fn,
        Symbol[kw for kw in upstream_kwargs],
        accepts_handle,
        produces_handle,
        supports_plot,
        String[String(t) for t in tags],
        eff_pure,
        eff_cost,
        eff_mem,
    )
end

function _json_safe_value(@nospecialize(x))
    x isa Symbol && return string(x)
    if x isa AbstractVector
        return Any[_json_safe_value(el) for el in x]
    end
    return x
end

@inline _schema_bound_val(p::ParamSpec, b::Float64) =
    (p.type == :int && isfinite(b) && isinteger(b)) ? Int(round(b)) : b

function _param_json_schema(p::ParamSpec)::Dict{String,Any}
    prop = Dict{String,Any}()
    if p.type in (:string, :symbol, :handle, :path)
        prop["type"] = "string"
    elseif p.type == :handle_or_json
        prop["type"] = ["string", "object"]
    elseif p.type == :int
        prop["type"] = "integer"
    elseif p.type == :float
        prop["type"] = "number"
    elseif p.type == :bool
        prop["type"] = "boolean"
    elseif p.type == :json
        prop["type"] = ["object", "array", "string", "number", "boolean", "null"]
    elseif p.type == :array_string
        prop["type"] = "array"
        prop["items"] = Dict{String,Any}("type" => "string")
    elseif p.type == :array_float
        prop["type"] = "array"
        prop["items"] = Dict{String,Any}("type" => "number")
    elseif p.type == :array_int
        prop["type"] = "array"
        prop["items"] = Dict{String,Any}("type" => "integer")
    else
        prop["type"] = "string"
    end
    !isempty(p.description) && (prop["description"] = p.description)
    p.choices !== nothing && (prop["enum"] = copy(p.choices))
    p.default !== nothing && (prop["default"] = _json_safe_value(p.default))
    p.min_val !== nothing && (prop["minimum"] = _schema_bound_val(p, p.min_val))
    p.max_val !== nothing && (prop["maximum"] = _schema_bound_val(p, p.max_val))
    p.exclusive_min !== nothing && (prop["exclusiveMinimum"] = _schema_bound_val(p, p.exclusive_min))
    p.exclusive_max !== nothing && (prop["exclusiveMaximum"] = _schema_bound_val(p, p.exclusive_max))
    prop["x-cli-flag"] = p.cli_flag
    return prop
end

param_to_json_schema(p::ParamSpec)::Dict{String,Any} = _param_json_schema(p)

"""
    op_json_schema(spec::OpSpec) -> Dict{String,Any}

Generate a strict JSON Schema Draft 2020-12 object describing `spec`'s parameters.
"""
function op_json_schema(spec::OpSpec)::Dict{String,Any}
    props = Dict{String,Any}()
    reqs = String[]
    for p in spec.params
        key = string(p.name)
        props[key] = _param_json_schema(p)
        if p.required
            push!(reqs, key)
        end
    end
    return Dict{String,Any}(
        "\$schema" => "https://json-schema.org/draft/2020-12/schema",
        "title" => spec.id,
        "description" => spec.summary,
        "type" => "object",
        "properties" => props,
        "required" => reqs,
        "additionalProperties" => false,
    )
end

function _levenshtein(a::AbstractString, b::AbstractString)::Int
    sa = collect(a)
    sb = collect(b)
    m = length(sa)
    n = length(sb)
    m == 0 && return n
    n == 0 && return m
    prev = collect(0:n)
    curr = Vector{Int}(undef, n + 1)
    for i in 1:m
        curr[1] = i
        for j in 1:n
            cost = sa[i] == sb[j] ? 0 : 1
            curr[j + 1] = min(curr[j] + 1, prev[j + 1] + 1, prev[j] + cost)
        end
        prev, curr = curr, prev
    end
    return prev[n + 1]
end

function _nearest_candidate(target::AbstractString, candidates)::Union{Nothing,String}
    isempty(candidates) && return nothing
    t = lowercase(String(target))
    best_cand = nothing
    best_dist = typemax(Int)
    for c in candidates
        d = _levenshtein(t, lowercase(c))
        if d < best_dist || (d == best_dist && best_cand !== nothing && c < best_cand)
            best_dist = d
            best_cand = c
        end
    end
    max_allowed = max(3, cld(length(t), 2))
    return best_dist <= max_allowed ? best_cand : nothing
end

function _placeholder_for_type(t::Symbol)
    t == :int && return 0
    t == :float && return 0.0
    t == :bool && return false
    t == :array_string && return String[]
    t == :array_float && return Float64[]
    t == :array_int && return Int[]
    t == :json && return Dict{String,Any}()
    return "<value>"
end

function _materialize_json(x)
    if x isa AbstractDict
        d = Dict{String,Any}()
        for (k, v) in pairs(x)
            d[string(k)] = _materialize_json(v)
        end
        return d
    elseif x isa AbstractVector
        return Any[_materialize_json(el) for el in x]
    elseif x isa AbstractString
        return String(x)
    end
    return x
end

function _parse_int_range_or_value(tok::AbstractString)::Vector{Int}
    s = strip(String(tok))
    isempty(s) && return Int[]
    if contains(s, ":")
        parts = split(s, ":")
        if length(parts) == 2
            a = tryparse(Int, strip(parts[1]))
            b = tryparse(Int, strip(parts[2]))
            (a === nothing || b === nothing) && return Int[]
            return collect(a:b)
        elseif length(parts) == 3
            a = tryparse(Int, strip(parts[1]))
            step_val = tryparse(Int, strip(parts[2]))
            b = tryparse(Int, strip(parts[3]))
            (a === nothing || step_val === nothing || b === nothing || step_val == 0) && return Int[]
            return collect(a:step_val:b)
        end
        return Int[]
    end
    v = tryparse(Int, s)
    return v === nothing ? Int[] : Int[v]
end

function _throw_type_error(spec::OpSpec, p::ParamSpec, @nospecialize(val))
    sname = string(p.name)
    esc_name = json_pointer_escape(sname)
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid value for parameter '$(sname)' ($(p.cli_flag)) in '$(spec.id)': expected $(p.type), got $(typeof(val)) ($(repr(val))).";
        exit_code = 2,
        retryable = true,
        field = sname,
        expected = string(p.type),
        got = string(val),
        fix_hint = "Pass a valid $(p.type) value for $(p.cli_flag).",
        suggested_patch = Dict{String,Any}[
            Dict{String,Any}("op" => "replace", "path" => "/params/$(esc_name)", "value" => _placeholder_for_type(p.type)),
        ],
        schema_ref = "frdc://schema/$(spec.id)",
    ))
end

function _coerce_single_param(spec::OpSpec, p::ParamSpec, @nospecialize(val))
    t = p.type
    if t in (:string, :handle, :path)
        if val isa AbstractString
            return String(val)
        elseif val isa Symbol
            return string(val)
        end
        _throw_type_error(spec, p, val)
    elseif t == :handle_or_json
        if val isa AbstractString
            return String(val)
        elseif val isa Symbol
            return string(val)
        elseif val isa AbstractDict
            return _materialize_json(val)
        end
        _throw_type_error(spec, p, val)
    elseif t == :symbol
        if val isa Symbol
            return val
        elseif val isa AbstractString
            s = strip(String(val))
            isempty(s) && _throw_type_error(spec, p, val)
            return Symbol(s)
        end
        _throw_type_error(spec, p, val)
    elseif t == :int
        if val isa Bool
            _throw_type_error(spec, p, val)
        elseif val isa Integer
            return Int(val)
        elseif val isa AbstractFloat
            if isfinite(val) && isinteger(val)
                return Int(val)
            end
            _throw_type_error(spec, p, val)
        elseif val isa AbstractString
            parsed = tryparse(Int, strip(String(val)))
            parsed === nothing && _throw_type_error(spec, p, val)
            return parsed
        end
        _throw_type_error(spec, p, val)
    elseif t == :float
        if val isa Bool
            _throw_type_error(spec, p, val)
        elseif val isa Real
            return Float64(val)
        elseif val isa AbstractString
            parsed = tryparse(Float64, strip(String(val)))
            parsed === nothing && _throw_type_error(spec, p, val)
            return parsed
        end
        _throw_type_error(spec, p, val)
    elseif t == :bool
        if val isa Bool
            return val
        elseif val isa AbstractString
            low = lowercase(strip(String(val)))
            low in ("true", "1", "yes") && return true
            low in ("false", "0", "no") && return false
        end
        _throw_type_error(spec, p, val)
    elseif t == :json
        if val isa AbstractString
            try
                return _materialize_json(JSON3.read(String(val)))
            catch
                _throw_type_error(spec, p, val)
            end
        elseif val isa AbstractDict || val isa AbstractVector || val isa Real || val isa Bool || val === nothing
            return _materialize_json(val)
        end
        _throw_type_error(spec, p, val)
    elseif t == :array_string
        if val isa AbstractVector
            out = String[]
            for el in val
                if el isa AbstractString
                    push!(out, String(el))
                elseif el isa Symbol
                    push!(out, string(el))
                else
                    _throw_type_error(spec, p, val)
                end
            end
            return out
        elseif val isa AbstractString
            s = strip(String(val))
            isempty(s) && return String[]
            return String[strip(String(part)) for part in split(s, ",") if !isempty(strip(part))]
        end
        _throw_type_error(spec, p, val)
    elseif t == :array_float
        if val isa AbstractVector
            out = Float64[]
            for el in val
                if el isa Bool
                    _throw_type_error(spec, p, val)
                elseif el isa Real
                    push!(out, Float64(el))
                elseif el isa AbstractString
                    parsed = tryparse(Float64, strip(String(el)))
                    parsed === nothing && _throw_type_error(spec, p, val)
                    push!(out, parsed)
                else
                    _throw_type_error(spec, p, val)
                end
            end
            return out
        elseif val isa AbstractString
            s = strip(String(val))
            isempty(s) && return Float64[]
            out = Float64[]
            for part in split(s, ",")
                tok = strip(String(part))
                isempty(tok) && continue
                parsed = tryparse(Float64, tok)
                parsed === nothing && _throw_type_error(spec, p, val)
                push!(out, parsed)
            end
            return out
        end
        _throw_type_error(spec, p, val)
    elseif t == :array_int
        if val isa AbstractVector
            out = Int[]
            for el in val
                if el isa Bool
                    _throw_type_error(spec, p, val)
                elseif el isa Integer
                    push!(out, Int(el))
                elseif el isa AbstractFloat && isfinite(el) && isinteger(el)
                    push!(out, Int(el))
                elseif el isa AbstractString
                    parsed_vec = _parse_int_range_or_value(el)
                    isempty(parsed_vec) && _throw_type_error(spec, p, val)
                    append!(out, parsed_vec)
                else
                    _throw_type_error(spec, p, val)
                end
            end
            return out
        elseif val isa AbstractString
            s = strip(String(val))
            isempty(s) && return Int[]
            out = Int[]
            for part in split(s, ",")
                tok = strip(String(part))
                isempty(tok) && continue
                parsed_vec = _parse_int_range_or_value(tok)
                isempty(parsed_vec) && _throw_type_error(spec, p, val)
                append!(out, parsed_vec)
            end
            return out
        end
        _throw_type_error(spec, p, val)
    end
    _throw_type_error(spec, p, val)
end

function _validate_choices(spec::OpSpec, p::ParamSpec, @nospecialize(coerced))
    choices = p.choices
    choices === nothing && return nothing
    sname = string(p.name)
    esc_name = json_pointer_escape(sname)
    is_vec = coerced isa AbstractVector
    vals = is_vec ? String[string(v) for v in coerced] : String[string(coerced)]
    for (bad_idx, v) in enumerate(vals)
        if !(v in choices)
            nearest = _nearest_candidate(v, choices)
            patch_val = nearest === nothing ? choices[1] : nearest
            patch_path = is_vec ? "/params/$(esc_name)/$(bad_idx - 1)" : "/params/$(esc_name)"
            throw(FrdcError(
                "usage/invalid-choice",
                "Invalid value '$(v)' for parameter '$(sname)' ($(p.cli_flag)) in '$(spec.id)'.";
                exit_code = 2,
                retryable = true,
                field = sname,
                expected = join(choices, ", "),
                got = v,
                fix_hint = nearest === nothing ?
                    "Allowed values: " * join(choices, ", ") * "." :
                    "Did you mean '$(nearest)'? Allowed values: " * join(choices, ", ") * ".",
                suggested_patch = Dict{String,Any}[
                    Dict{String,Any}("op" => "replace", "path" => patch_path, "value" => patch_val),
                ],
                schema_ref = "frdc://schema/$(spec.id)",
            ))
        end
    end
    return nothing
end

"""
    coerce_and_validate_params(spec::OpSpec, raw::AbstractDict) -> Dict{Symbol,Any}

Validate and coerce a raw parameter dictionary against `spec.params`. Rejects
unknown keys, missing required keys, invalid types, out-of-enum choices, and
out-of-range numeric bounds with structured self-healing `FrdcError`s.
"""
function coerce_and_validate_params(spec::OpSpec, raw::AbstractDict)::Dict{Symbol,Any}
    by_key = Dict{String,ParamSpec}()
    valid_names = String[]
    for p in spec.params
        sname = string(p.name)
        kebab = replace(sname, "_" => "-")
        flag_stem = lstrip(p.cli_flag, '-')
        by_key[sname] = p
        by_key[kebab] = p
        by_key[flag_stem] = p
        push!(valid_names, sname)
    end
    sort!(valid_names)

    present_canon = Set{Symbol}()
    for raw_k in keys(raw)
        p_known = get(by_key, string(raw_k), nothing)
        p_known !== nothing && push!(present_canon, p_known.name)
    end

    normalized = Dict{Symbol,Any}()
    schema_ref = "frdc://schema/$(spec.id)"

    for (raw_k, raw_v) in pairs(raw)
        k_str = string(raw_k)
        p = get(by_key, k_str, nothing)
        if p === nothing
            _throw_unknown_param_error(spec, by_key, valid_names, present_canon, k_str, raw_v)
        end
        if haskey(normalized, p.name)
            throw(FrdcError(
                "usage/conflicting-options",
                "Parameter '$(p.name)' was supplied under multiple spellings in '$(spec.id)'.";
                exit_code = 2,
                retryable = true,
                field = string(p.name),
                expected = string(p.name),
                got = k_str,
                fix_hint = "Pass '$(p.name)' only once using its canonical name.",
                schema_ref = schema_ref,
            ))
        end
        normalized[p.name] = raw_v
    end

    out = Dict{Symbol,Any}()
    for p in spec.params
        val = get(normalized, p.name, nothing)
        if val === nothing
            if p.required
                sname = string(p.name)
                esc_name = json_pointer_escape(sname)
                throw(FrdcError(
                    "usage/missing-required",
                    "Missing required parameter '$(sname)' ($(p.cli_flag)) for operation '$(spec.id)'.";
                    exit_code = 2,
                    retryable = true,
                    field = sname,
                    expected = string(p.type),
                    got = "missing",
                    fix_hint = "Supply $(p.cli_flag) or '\"$(sname)\"' in --params.",
                    suggested_patch = Dict{String,Any}[
                        Dict{String,Any}(
                            "op" => "add",
                            "path" => "/params/$(esc_name)",
                            "value" => _placeholder_for_type(p.type),
                        ),
                    ],
                    schema_ref = schema_ref,
                ))
            end
            out[p.name] = p.default isa AbstractVector ? copy(p.default) : p.default
        else
            coerced = _coerce_single_param(spec, p, val)
            _validate_choices(spec, p, coerced)
            _validate_param_bounds(spec, p, coerced)
            out[p.name] = coerced
        end
    end

    return out
end
