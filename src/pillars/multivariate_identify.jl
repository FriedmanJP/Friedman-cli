# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _MVI_ML_COV_CHOICES = ["auto", "hessian", "sandwich", "opg"]

function _mvi_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec
    return ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)
end

function _mvi_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got))
end

function _mvi_load_typed(ref::String, ::Type{T}, ctx::ExecutionContext, op_id::String) where {T}
    obj = load_handle(ref; ctx = ctx)
    obj isa T || _mvi_err("spec/wrong-handle-type", "Operation '$(op_id)' requires a $(nameof(T)) handle, got $(nameof(typeof(obj))).", "handle";
        exit_code = 4, expected = string(nameof(T)), got = string(nameof(typeof(obj))))
    return obj
end

function _mvi_var_index(val, varnames::Vector{String}, field::String)::Int
    n = length(varnames)
    if val isa Bool
        _mvi_err("usage/invalid-type", "Variable selector in $(field) cannot be a boolean.", field; got = string(val))
    elseif val isa Integer
        i = Int(val)
        (1 <= i <= n) && return i
        _mvi_err("usage/out-of-range", "Variable index $(i) out of range 1..$(n) in $(field).", field; exit_code = 2, expected = "1..$(n)", got = string(i))
    else
        s = strip(string(val))
        p = tryparse(Int, s)
        if p !== nothing
            (1 <= p <= n) && return p
            _mvi_err("usage/out-of-range", "Variable index $(p) out of range 1..$(n) in $(field).", field; exit_code = 2, expected = "1..$(n)", got = s)
        end
        pos = findfirst(==(s), varnames)
        pos !== nothing && return pos
    end
    _mvi_err("data/missing-column", "Variable '$(val)' not found for $(field).", field;
        exit_code = 3, expected = "1..$(n) or " * join(varnames, ", "), got = string(val))
end

function _mvi_obj_shock_names(obj, params::Dict{Symbol,Any})::Vector{String}
    sn = _safe_getprop(obj, :shock_names, nothing)
    (sn isa AbstractVector && !isempty(sn)) && return String[string(x) for x in sn]
    psn = get(params, :shock_names, nothing)
    (psn isa AbstractVector && !isempty(psn)) && return String[string(x) for x in psn]
    return String[]
end

function _mvi_shock_index(val, n_vars::Int, shock_names::Vector{String}, varnames::Vector{String}, field::String)::Int
    if val isa Bool
        _mvi_err("usage/invalid-type", "Shock selector in $(field) cannot be a boolean.", field; got = string(val))
    elseif val isa Integer || (val isa AbstractFloat && isfinite(val) && isinteger(val))
        i = Int(val)
        (1 <= i <= n_vars) && return i
        _mvi_err("usage/out-of-range", "Shock index $(i) out of range 1..$(n_vars) in $(field).", field; exit_code = 2, expected = "1..$(n_vars)", got = string(i))
    elseif val isa AbstractFloat
        _mvi_err("usage/invalid-type", "Shock selector '$(val)' in $(field) must be a 1-based integer or name.", field; got = string(val))
    end
    s = strip(string(val))
    p = tryparse(Int, s)
    if p !== nothing
        (1 <= p <= n_vars) && return p
        _mvi_err("usage/out-of-range", "Shock index $(p) out of range 1..$(n_vars) in $(field).", field; exit_code = 2, expected = "1..$(n_vars)", got = s)
    end
    pos = findfirst(==(s), shock_names)
    pos !== nothing && return pos
    pos = findfirst(==(s), varnames)
    pos !== nothing && return pos
    cands = isempty(shock_names) ? varnames : unique(vcat(shock_names, varnames))
    _mvi_err("data/missing-column", "Shock '$(val)' not found for $(field).", field;
        exit_code = 3, expected = "1..$(n_vars) or " * join(cands, ", "), got = s)
end

function _mvi_parse_sign(raw, field::String)::Symbol
    if raw isa Bool
        _mvi_err("usage/invalid-choice", "Invalid boolean sign '$(raw)' in $(field).", field; expected = "positive, negative, +, -, 1, -1", got = string(raw))
    elseif raw isa Integer
        v = Int(raw)
        v > 0 && return :positive
        v < 0 && return :negative
        _mvi_err("usage/invalid-choice", "Invalid sign '0' in $(field): must be positive (>0) or negative (<0).", field; expected = "positive, negative, +, -, 1, -1", got = "0")
    end
    s = lowercase(strip(string(raw)))
    s in ("positive", "pos", "+", "1") && return :positive
    s in ("negative", "neg", "-", "-1") && return :negative
    _mvi_err("usage/invalid-choice", "Invalid sign '$(raw)' in $(field).", field; expected = "positive, negative, +, -, 1, -1", got = string(raw))
end

function _mvi_parse_range(raw, field::String)::UnitRange{Int}
    if raw isa Integer
        v = Int(raw)
        return v:v
    elseif raw isa AbstractVector
        isempty(raw) && _mvi_err("usage/invalid-type", "Empty range in $(field).", field)
        vals = Int[Int(x) for x in raw]
        return length(vals) == 2 ? (vals[1]:vals[2]) : (minimum(vals):maximum(vals))
    elseif raw isa AbstractString
        s = strip(String(raw))
        if contains(s, ":")
            parts = split(s, ":")
            length(parts) == 2 || _mvi_err("usage/invalid-type", "Invalid range '$(raw)' in $(field).", field)
            a, b = tryparse(Int, strip(parts[1])), tryparse(Int, strip(parts[2]))
            (a !== nothing && b !== nothing) || _mvi_err("usage/invalid-type", "Invalid range '$(raw)' in $(field).", field)
            return a:b
        end
        v = tryparse(Int, s)
        v !== nothing && return v:v
    end
    _mvi_err("usage/invalid-type", "Expected integer range (e.g. '0:4' or [0, 4]) in $(field).", field)
end

function _mvi_parse_nan_matrix(raw, field::String)::Union{Nothing,Matrix{Float64}}
    raw === nothing && return nothing
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector) ||
        _mvi_err("usage/invalid-type", "Parameter '$(field)' must be a 2D JSON matrix (null/'NaN' = free).", field)
    nr, nc = length(raw), length(raw[1])
    mat = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        row = raw[i]
        (row isa AbstractVector && length(row) == nc) || _mvi_err("usage/invalid-type", "Ragged matrix in '$(field)' at row $(i).", field)
        for j in 1:nc
            el = row[j]
            if el === nothing || el isa Missing || (el isa AbstractString && lowercase(strip(el)) in ("nan", "free", "*"))
                mat[i, j] = NaN
            elseif el isa Real && !(el isa Bool)
                mat[i, j] = Float64(el)
            else
                v = tryparse(Float64, strip(string(el)))
                v === nothing && _mvi_err("usage/invalid-type", "Invalid matrix entry '$(el)' in '$(field)'.", field)
                mat[i, j] = v
            end
        end
    end
    return mat
end

function _mvi_check_keys(d::AbstractDict, allowed::Tuple{Vararg{String}}, fld::String)::Nothing
    for k in keys(d)
        ks = string(k)
        ks in allowed || _mvi_err("usage/unknown-param", "Unrecognized key '$(ks)' in $(fld).", fld; expected = join(allowed, ", "), got = ks)
    end
    return nothing
end

function _mvi_req_key(d::AbstractDict, ks::Tuple{Vararg{String}}, label::String, fld::String)
    for k in ks
        haskey(d, k) && d[k] !== nothing && return d[k]
    end
    _mvi_err("usage/missing-required", "Missing required key '$(label)' in $(fld).", fld)
end

const _MVI_WRAPPER_SECTIONS = (("zeros", "zero"), ("zero", "zero"), ("signs", "sign"), ("sign", "sign"), ("narrative", "narrative_shock"), ("bounds", "magnitude_bound"), ("restrictions", "sign"))
const _MVI_WRAPPER_KEYS = ("restrictions", "zeros", "zero", "signs", "sign", "narrative", "bounds")

function _mvi_collect_restriction_items(raw)::Vector{Dict{String,Any}}
    items = Dict{String,Any}[]
    if raw isa AbstractVector
        for el in raw
            el isa AbstractDict || _mvi_err("usage/invalid-type", "Each restriction must be a JSON object.", "restrictions")
            push!(items, Dict{String,Any}(string(k) => v for (k, v) in pairs(el)))
        end
    elseif raw isa AbstractDict
        raw_d = Dict{String,Any}(string(k) => v for (k, v) in pairs(raw))
        is_single = (haskey(raw_d, "variable") || haskey(raw_d, "var") || haskey(raw_d, "equation") || haskey(raw_d, "shock") || haskey(raw_d, "numerator")) &&
                    !any(k -> haskey(raw_d, k), ("restrictions", "zeros", "signs", "narrative", "bounds")) &&
                    !(get(raw_d, "sign", nothing) isa AbstractVector) && !(get(raw_d, "zero", nothing) isa AbstractVector)
        if is_single
            push!(items, raw_d)
            return items
        end
        has_sec = any(k -> haskey(raw_d, k), _MVI_WRAPPER_KEYS)
        has_sec || _mvi_err("usage/invalid-type", "Restriction JSON object must contain wrapper key(s) ($(join(_MVI_WRAPPER_KEYS, ", "))) or specify a single restriction ({variable, shock, ...}).", "restrictions")
        for k in keys(raw_d)
            k in _MVI_WRAPPER_KEYS || _mvi_err("usage/unknown-param", "Unrecognized top-level restriction key '$(k)'.", "restrictions"; expected = join(_MVI_WRAPPER_KEYS, ", "), got = k)
        end
        for (sec_key, default_t) in _MVI_WRAPPER_SECTIONS
            arr = get(raw_d, sec_key, nothing)
            arr === nothing && continue
            arr isa AbstractVector || _mvi_err("usage/invalid-type", "Restriction section '$(sec_key)' must be a JSON array.", "restrictions")
            for el in arr
                el isa AbstractDict || _mvi_err("usage/invalid-type", "Each entry in '$(sec_key)' must be a JSON object.", "restrictions")
                d = Dict{String,Any}(string(k) => v for (k, v) in pairs(el))
                if !haskey(d, "type")
                    d["type"] = haskey(d, "window") ? "narrative_contribution" : (haskey(d, "dates") ? "narrative_shock" : (haskey(d, "numerator") ? "elasticity_bound" : default_t))
                end
                push!(items, d)
            end
        end
    else
        _mvi_err("usage/invalid-type", "Parameter '--restrictions' must be a JSON array or object.", "restrictions")
    end
    return items
end

function _mvi_parse_restrictions(raw, n_vars::Int, varnames::Vector{String}; shock_names::Vector{String} = String[], model = nothing)
    items = _mvi_collect_restriction_items(raw)
    isempty(items) && _mvi_err("usage/invalid-type", "At least one restriction is required.", "restrictions")
    zeros_r = MEM.AbstractSVARRestriction[]
    signs_r = MEM.AbstractSVARRestriction[]
    for (idx, d) in enumerate(items)
        fld = "restrictions[$(idx)]"
        rtype = lowercase(strip(string(get(d, "type", haskey(d, "sign") ? "sign" : "zero"))))
        s = _mvi_shock_index(_mvi_req_key(d, ("shock",), "shock", fld), n_vars, shock_names, varnames, fld)
        if rtype in ("zero", "irf_zero")
            _mvi_check_keys(d, ("type", "variable", "var", "shock", "horizon"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
            h_raw = get(d, "horizon", 0)
            h = (h_raw isa AbstractString && lowercase(strip(h_raw)) == "long_run") ? :long_run : Int(h_raw)
            push!(zeros_r, MEM.zero_restriction(v, s; horizon = h))
        elseif rtype in ("long_run_zero", "long_run")
            _mvi_check_keys(d, ("type", "variable", "var", "shock"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
            push!(zeros_r, MEM.zero_restriction(v, s; horizon = :long_run))
        elseif rtype == "a0_zero"
            _mvi_check_keys(d, ("type", "variable", "var", "equation", "shock"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var", "equation"), "variable", fld), varnames, fld)
            push!(zeros_r, MEM.a0_zero_restriction(v, s))
        elseif rtype == "aplus_zero"
            _mvi_check_keys(d, ("type", "variable", "var", "equation", "shock", "lag"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var", "equation"), "variable", fld), varnames, fld)
            push!(zeros_r, MEM.aplus_zero_restriction(v, s; lag = Int(get(d, "lag", 1))))
        elseif rtype in ("sign", "irf_sign")
            _mvi_check_keys(d, ("type", "variable", "var", "shock", "sign", "horizon", "horizons"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
            sg = _mvi_parse_sign(_mvi_req_key(d, ("sign",), "sign", fld), fld)
            if haskey(d, "horizons") && d["horizons"] !== nothing
                for r in MEM.sign_restriction(v, s, sg; horizons = _mvi_parse_range(d["horizons"], fld)); push!(signs_r, r); end
            else
                push!(signs_r, MEM.sign_restriction(v, s, sg; horizon = Int(get(d, "horizon", 0))))
            end
        elseif rtype == "a0_sign"
            _mvi_check_keys(d, ("type", "variable", "var", "equation", "shock", "sign"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var", "equation"), "variable", fld), varnames, fld)
            push!(signs_r, MEM.a0_sign_restriction(v, s, _mvi_parse_sign(_mvi_req_key(d, ("sign",), "sign", fld), fld)))
        elseif rtype == "aplus_sign"
            _mvi_check_keys(d, ("type", "variable", "var", "equation", "shock", "sign", "lag"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var", "equation"), "variable", fld), varnames, fld)
            push!(signs_r, MEM.aplus_sign_restriction(v, s, _mvi_parse_sign(_mvi_req_key(d, ("sign",), "sign", fld), fld); lag = Int(get(d, "lag", 1))))
        elseif rtype == "cumulative"
            _mvi_check_keys(d, ("type", "variable", "var", "shock", "sign", "horizons", "horizon"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
            sg = _mvi_parse_sign(_mvi_req_key(d, ("sign",), "sign", fld), fld)
            push!(signs_r, MEM.cumulative_restriction(v, s, sg; horizons = _mvi_parse_range(get(d, "horizons", get(d, "horizon", "0:4")), fld)))
        elseif rtype in ("magnitude_bound", "magnitude")
            _mvi_check_keys(d, ("type", "variable", "var", "shock", "horizon", "lower", "upper"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
            lo = Float64(_mvi_req_key(d, ("lower",), "lower", fld)); hi = Float64(_mvi_req_key(d, ("upper",), "upper", fld))
            push!(signs_r, MEM.magnitude_bound(v, s; horizon = Int(get(d, "horizon", 0)), lower = lo, upper = hi))
        elseif rtype in ("elasticity_bound", "elasticity")
            _mvi_check_keys(d, ("type", "numerator", "denominator", "shock", "horizon", "lower", "upper"), fld)
            num = _mvi_var_index(_mvi_req_key(d, ("numerator",), "numerator", fld), varnames, fld)
            den = _mvi_var_index(_mvi_req_key(d, ("denominator",), "denominator", fld), varnames, fld)
            lo = Float64(_mvi_req_key(d, ("lower",), "lower", fld)); hi = Float64(_mvi_req_key(d, ("upper",), "upper", fld))
            push!(signs_r, MEM.elasticity_bound(num, den, s; horizon = Int(get(d, "horizon", 0)), lower = lo, upper = hi))
        elseif rtype in ("fevd_share", "fevd")
            _mvi_check_keys(d, ("type", "variable", "var", "shock", "horizon", "lower", "upper"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
            lo = Float64(_mvi_req_key(d, ("lower",), "lower", fld)); hi = Float64(_mvi_req_key(d, ("upper",), "upper", fld))
            push!(signs_r, MEM.fevd_share_restriction(v, s; horizon = Int(get(d, "horizon", 0)), lower = lo, upper = hi))
        elseif rtype == "narrative_shock"
            _mvi_check_keys(d, ("type", "shock", "dates", "sign"), fld)
            ds_raw = _mvi_req_key(d, ("dates",), "dates", fld)
            sg = _mvi_parse_sign(_mvi_req_key(d, ("sign",), "sign", fld), fld)
            if ds_raw isa Bool
                _mvi_err("usage/invalid-type", "Narrative 'dates' in $(fld) cannot be boolean.", fld)
            elseif ds_raw isa Integer
                push!(signs_r, MEM.narrative_shock_restriction(s, Int[Int(ds_raw)], sg))
            elseif ds_raw isa AbstractString
                push!(signs_r, MEM.narrative_shock_restriction(s, String[strip(String(ds_raw))], sg; model = model))
            elseif ds_raw isa AbstractVector && !isempty(ds_raw)
                if all(x -> x isa Integer && !(x isa Bool), ds_raw)
                    push!(signs_r, MEM.narrative_shock_restriction(s, Int[Int(x) for x in ds_raw], sg))
                elseif all(x -> x isa AbstractString, ds_raw)
                    push!(signs_r, MEM.narrative_shock_restriction(s, String[strip(String(x)) for x in ds_raw], sg; model = model))
                else
                    _mvi_err("usage/invalid-type", "Narrative 'dates' in $(fld) must be all 1-based integers or all calendar date strings.", fld)
                end
            else
                _mvi_err("usage/invalid-type", "Narrative 'dates' in $(fld) must be an integer, calendar date string, or non-empty array thereof.", fld)
            end
        elseif rtype == "narrative_contribution"
            _mvi_check_keys(d, ("type", "variable", "var", "shock", "window", "dates", "kind"), fld)
            v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
            win = _mvi_parse_range(_mvi_req_key(d, ("window", "dates"), "window", fld), fld)
            push!(signs_r, MEM.narrative_contribution_restriction(v, s, win; kind = Symbol(lowercase(string(get(d, "kind", "most_important"))))))
        else
            _mvi_err("usage/invalid-choice", "Unknown restriction type '$(rtype)' in $(fld).", fld;
                expected = "sign, zero, long_run_zero, a0_zero, a0_sign, aplus_zero, aplus_sign, cumulative, magnitude_bound, elasticity_bound, fevd_share, narrative_shock, narrative_contribution", got = rtype)
        end
    end
    return MEM.SVARRestrictions(n_vars; zeros = zeros_r, signs = signs_r)
end

function _mvi_build_sign_check(raw, varnames::Vector{String}; shock_names::Vector{String} = String[])
    items = _mvi_collect_restriction_items(raw)
    isempty(items) && _mvi_err("usage/invalid-type", "At least one sign restriction is required.", "restrictions")
    n_vars = length(varnames)
    rules = Tuple{Int,Int,Int,Int}[]
    for (idx, d) in enumerate(items)
        fld = "restrictions[$(idx)]"
        rtype = lowercase(strip(string(get(d, "type", "sign"))))
        if !(rtype in ("sign", "irf_sign"))
            throw(FrdcError("usage/invalid-choice", "identify.sign only supports sign restrictions (got type='$(rtype)'); use 'identify.arias' for zero + sign restrictions.";
                exit_code = 2, retryable = true, field = "restrictions", expected = "sign", got = rtype))
        end
        _mvi_check_keys(d, ("type", "variable", "var", "shock", "sign", "horizon", "horizons"), fld)
        v = _mvi_var_index(_mvi_req_key(d, ("variable", "var"), "variable", fld), varnames, fld)
        s = _mvi_shock_index(_mvi_req_key(d, ("shock",), "shock", fld), n_vars, shock_names, varnames, fld)
        sg = _mvi_parse_sign(_mvi_req_key(d, ("sign",), "sign", fld), fld) == :positive ? 1 : -1
        if haskey(d, "horizons") && d["horizons"] !== nothing
            for h in _mvi_parse_range(d["horizons"], fld); push!(rules, (h + 1, v, s, sg)); end
        else
            push!(rules, (Int(get(d, "horizon", 0)) + 1, v, s, sg))
        end
    end
    return function (irf_arr)
        Hmax = size(irf_arr, 1)
        for (hi, v, s, sg) in rules
            hi <= Hmax || return false
            val = irf_arr[hi, v, s]
            sg > 0 ? (val > 0 || return false) : (val < 0 || return false)
        end
        return true
    end
end

function _mvi_q_tables(Q::AbstractMatrix, B0::AbstractMatrix, varnames::Vector{String})
    n = size(Q, 1)
    snames = String["shock_$(j)" for j in 1:n]
    return [
        (name = "impact_matrix", columns = _matrix_to_long_table(B0, varnames, snames; row_col = :variable, col_col = :shock, val_col = :value)),
        (name = "rotation_matrix", columns = _matrix_to_long_table(Q, varnames, snames; row_col = :row, col_col = :col, val_col = :value)),
    ]
end

# --- Handlers ---

function _handle_id_cholesky(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.cholesky")
    Q = MEM.identify_cholesky(m)
    return _mvi_q_tables(Q, MEM.cholesky_factor(m) * Q, m.varnames)
end

function _handle_id_long_run(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.long-run")
    Q = MEM.identify_long_run(m)
    return _mvi_q_tables(Q, MEM.cholesky_factor(m) * Q, m.varnames)
end

function _handle_id_sign(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.sign")
    chk = _mvi_build_sign_check(params[:restrictions], m.varnames; shock_names = _mvi_obj_shock_names(m, params))
    res = MEM.identify_sign(m, chk, params[:horizons]; max_draws = params[:max_draws], store_all = params[:store_all], shock_names = params[:shock_names], rng = ctx.rng)
    res isa Tuple && return _mvi_q_tables(res[1], MEM.cholesky_factor(m) * res[1], m.varnames)
    return res
end

function _handle_id_narrative(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.narrative")
    rest = _mvi_parse_restrictions(params[:restrictions], size(m.Y, 2), m.varnames; shock_names = _mvi_obj_shock_names(m, params), model = m)
    return MEM.identify_narrative(m, rest, params[:horizons]; n_draws = params[:n_draws], n_rotations = params[:n_rotations], n_narrative_sims = params[:n_narrative_sims], shock_names = params[:shock_names], rng = ctx.rng)
end

function _handle_id_uhlig(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.uhlig")
    rest = _mvi_parse_restrictions(params[:restrictions], size(m.Y, 2), m.varnames; shock_names = _mvi_obj_shock_names(m, params), model = m)
    return MEM.identify_uhlig(m, rest, params[:horizons]; shock_names = params[:shock_names], n_starts = params[:n_starts], n_refine = params[:n_refine], max_iter_coarse = params[:max_iter_coarse], max_iter_fine = params[:max_iter_fine], tol_coarse = params[:tol_coarse], tol_fine = params[:tol_fine], penalty_weight = params[:penalty_weight], scale = params[:scale], rng = ctx.rng)
end

function _handle_id_arias(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.arias")
    rest = _mvi_parse_restrictions(params[:restrictions], size(m.Y, 2), m.varnames; shock_names = _mvi_obj_shock_names(m, params), model = m)
    return MEM.identify_arias(m, rest, params[:horizons]; n_draws = params[:n_draws], n_rotations = params[:n_rotations], compute_weights = params[:compute_weights], normalize_weights = params[:normalize_weights], check_id = params[:check_id], n_narrative_sims = params[:n_narrative_sims], shock_names = params[:shock_names], rng = ctx.rng)
end

function _handle_id_arias_bayesian(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    post = _mvi_load_typed(params[:handle], MEM.BVARPosterior, ctx, "identify.arias-bayesian")
    rest = _mvi_parse_restrictions(params[:restrictions], post.n, post.varnames; shock_names = _mvi_obj_shock_names(post, params), model = post)
    ext_data = params[:data] === nothing ? nothing : load_matrix_input(params[:data]; ctx = ctx)[1]
    return MEM.identify_arias_bayesian(post, rest, params[:horizons]; data = ext_data, n_rotations = params[:n_rotations], quantiles = params[:quantiles], compute_weights = params[:compute_weights], n_narrative_sims = params[:n_narrative_sims], rng = ctx.rng)
end

function _handle_id_proxy(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.proxy")
    Z_mat, Z_names = load_matrix_input(params[:instruments]; ctx = ctx, cols = params[:instrument_cols])
    inames = params[:instrument_names] === nothing ? Z_names : params[:instrument_names]
    shocks_arg = params[:shocks] === nothing ? (1:size(Z_mat, 2)) : params[:shocks]
    nvar = _mvi_var_index(params[:normalize_var], m.varnames, "normalize_var")
    return MEM.identify_proxy(m, Z_mat; shocks = shocks_arg, normalize = params[:normalize], align = params[:align], normalize_var = nvar, normalize_value = params[:normalize_value], instrument_names = inames, shock_names = params[:shock_names])
end

function _handle_id_max_share(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.max-share")
    tgt_raw = strip(params[:target])
    tgt_int = tryparse(Int, tgt_raw)
    tgt = tgt_int === nothing ? tgt_raw : tgt_int
    band_arg = if params[:band] === nothing
        nothing
    else
        length(params[:band]) == 2 || _mvi_err("usage/invalid-type", "Parameter '--band' must have 2 frequencies [low, high].", "band")
        (params[:band][1], params[:band][2])
    end
    return MEM.identify_max_share(m; target = tgt, horizons = params[:horizons], band = band_arg, cumulative = params[:cumulative], n_shocks = params[:n_shocks], n_quad = params[:n_quad], shock_names = params[:shock_names])
end

function _handle_id_robust_bayes(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    post = _mvi_load_typed(params[:handle], MEM.BVARPosterior, ctx, "identify.robust-bayes")
    rest = _mvi_parse_restrictions(params[:restrictions], post.n, post.varnames; shock_names = _mvi_obj_shock_names(post, params))
    ext_data = params[:data] === nothing ? nothing : load_matrix_input(params[:data]; ctx = ctx)[1]
    return MEM.identify_robust_bayes(post, rest, params[:horizons]; shock_names = params[:shock_names], conf_level = params[:conf_level], solver = params[:solver], n_draws = params[:n_draws], n_rotations = params[:n_rotations], data = ext_data, rng = ctx.rng)
end

function _handle_id_svec(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    vecm = _mvi_load_typed(params[:handle], MEM.VECMModel, ctx, "identify.svec")
    return MEM.identify_svec(vecm; shock_names = params[:shock_names], long_run_zeros = _mvi_parse_nan_matrix(params[:long_run_zeros], "long_run_zeros"), short_run_zeros = _mvi_parse_nan_matrix(params[:short_run_zeros], "short_run_zeros"), n_starts = params[:n_starts], max_iter = params[:max_iter], rng = ctx.rng)
end

_handle_id_fastica(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_fastica(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.fastica"); contrast = params[:contrast], approach = params[:approach], max_iter = params[:max_iter], tol = params[:tol], rng = ctx.rng)
_handle_id_jade(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_jade(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.jade"); max_iter = params[:max_iter], tol = params[:tol])
_handle_id_sobi(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_sobi(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.sobi"); lags = 1:params[:max_lag], max_iter = params[:max_iter], tol = params[:tol])
_handle_id_dcov(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_dcov(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.dcov"); max_iter = params[:max_iter], tol = params[:tol])
_handle_id_hsic(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_hsic(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.hsic"); kernel = params[:kernel], sigma = params[:sigma], max_iter = params[:max_iter], tol = params[:tol], rng = ctx.rng)
_handle_id_cvm(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_cvm(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.cvm"); max_iter = params[:max_iter], n_starts = params[:n_starts], tol = params[:tol], rng = ctx.rng)

function _mvi_run_ngml(fn::Function, op_id::String, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, op_id)
    return fn(m; max_iter = params[:max_iter], tol = params[:tol], cov_type = params[:cov_type], n_starts = params[:n_starts], rng = ctx.rng)
end

_handle_id_pml(params::Dict{Symbol,Any}, ctx::ExecutionContext) = _mvi_run_ngml(MEM.identify_pml, "identify.pml", params, ctx)
_handle_id_student_t(params::Dict{Symbol,Any}, ctx::ExecutionContext) = _mvi_run_ngml(MEM.identify_student_t, "identify.student-t", params, ctx)
_handle_id_skew_normal(params::Dict{Symbol,Any}, ctx::ExecutionContext) = _mvi_run_ngml(MEM.identify_skew_normal, "identify.skew-normal", params, ctx)
_handle_id_garch(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_garch(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.garch"); max_iter = params[:max_iter], tol = params[:tol])
_handle_id_markov_switching(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_markov_switching(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.markov-switching"); n_regimes = params[:n_regimes], max_iter = params[:max_iter], tol = params[:tol], n_starts = params[:n_starts], rng = ctx.rng)
_handle_id_mixture_normal(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_mixture_normal(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.mixture-normal"); n_components = params[:n_components], asymmetric = params[:asymmetric], max_iter = params[:max_iter], tol = params[:tol], cov_type = params[:cov_type], n_starts = params[:n_starts], rng = ctx.rng)
_handle_id_nongaussian_ml(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.identify_nongaussian_ml(_mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.nongaussian-ml"); distribution = params[:distribution], asymmetric = params[:asymmetric], max_iter = params[:max_iter], tol = params[:tol], cov_type = params[:cov_type], n_starts = params[:n_starts], rng = ctx.rng)

function _handle_id_smooth_transition(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.smooth-transition")
    tv, _ = load_vector_input(params[:transition]; ctx = ctx, col = params[:transition_col])
    return MEM.identify_smooth_transition(m, tv; max_iter = params[:max_iter], tol = params[:tol])
end

function _handle_id_external_volatility(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.external-volatility")
    rv, _ = load_vector_input(params[:regime_indicator]; ctx = ctx, col = params[:regime_col])
    return MEM.identify_external_volatility(m, Int[round(Int, x) for x in rv]; regimes = params[:regimes])
end

function _handle_id_lewis_tvv(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.lewis-tvv")
    lag_vec = params[:lags] === nothing ? collect(1:params[:n_lags]) : params[:lags]
    return MEM.identify_lewis_tvv(m; K = params[:n_lags], lags = lag_vec, weighting = params[:weighting], hac = params[:hac], bandwidth = params[:bandwidth], n_starts = params[:n_starts], max_iter = params[:max_iter], tol = params[:tol], rng = ctx.rng)
end

function _handle_id_gmm_moments(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m = _mvi_load_typed(params[:handle], MEM.VARModel, ctx, "identify.gmm-moments")
    return MEM.identify_gmm_moments(m; moments = params[:moments], weighting = params[:weighting], cov_type = params[:cov_type], hac = params[:hac], bandwidth = params[:bandwidth], max_iter = params[:max_iter], tol = params[:tol], n_starts = params[:n_starts], rng = ctx.rng)
end

# --- Registration ---

function _mvi_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Symbol, ukws::Vector{Symbol}, tags::Vector{String}; produces::Bool = true, plot::Bool = true)
    register_op!(OpSpec(id, handler; pillar = :multivariate, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = true, produces_handle = produces, supports_plot = plot, tags = tags))
    return nothing
end

function _mvi_ngml_params()::Vector{ParamSpec}
    return ParamSpec[
        _mvi_p(:handle, :handle; required = true, desc = "Estimated VARModel handle."),
        _mvi_p(:max_iter, :int; default = 500, desc = "Maximum ML iterations.", uk = :max_iter),
        _mvi_p(:tol, :float; default = 1e-6, desc = "Convergence tolerance.", uk = :tol),
        _mvi_p(:cov_type, :symbol; default = :auto, choices = _MVI_ML_COV_CHOICES, desc = "Covariance estimator.", uk = :cov_type),
        _mvi_p(:n_starts, :int; default = 5, desc = "Multi-start initializations.", uk = :n_starts),
    ]
end

"""
    register_multivariate_identify_ops!()

Register all 28 structural VAR/VECM identification operations (`identify.*`)
under `:multivariate`.
"""
function register_multivariate_identify_ops!()::Nothing
    h_var = _mvi_p(:handle, :handle; required = true, desc = "Estimated VARModel handle.")
    h_bvar = _mvi_p(:handle, :handle; required = true, desc = "Estimated BVARPosterior handle.")

    _mvi_reg!("identify.cholesky", _handle_id_cholesky,
        "Identify structural shocks via recursive lower-triangular Cholesky decomposition (returns Q/B0 rotation tables; use estimate.multivariate.svar with recursive pattern for persisted SVARModel handles).",
        ParamSpec[h_var], :identify_cholesky, Symbol[], ["identify", "cholesky", "svar", "multivariate"]; produces = false, plot = false)

    _mvi_reg!("identify.long-run", _handle_id_long_run,
        "Identify structural shocks via Blanchard-Quah long-run restrictions (returns Q/B0 rotation tables; use estimate.multivariate.svar with blanchard_quah pattern for persisted SVARModel handles).",
        ParamSpec[h_var], :identify_long_run, Symbol[], ["identify", "long-run", "blanchard-quah", "svar", "multivariate"]; produces = false, plot = false)

    _mvi_reg!("identify.sign", _handle_id_sign,
        "Identify structural VAR via Haar random rotations satisfying JSON sign restrictions.",
        ParamSpec[
            h_var,
            _mvi_p(:restrictions, :json; required = true, desc = "JSON array or object of sign restrictions ({variable, shock, sign, horizon|horizons})."),
            _mvi_p(:horizons, :int; default = 20, desc = "IRF horizon for sign restriction evaluation."),
            _mvi_p(:max_draws, :int; default = 1000, desc = "Maximum Haar rotation draws.", uk = :max_draws),
            _mvi_p(:store_all, :bool; default = true, desc = "Collect full SignIdentifiedSet instead of first draw.", uk = :store_all),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ],
        :identify_sign, [:max_draws, :store_all, :shock_names, :rng], ["identify", "sign", "svar", "multivariate"])

    _mvi_reg!("identify.narrative", _handle_id_narrative,
        "Identify structural VAR via Antolín-Díaz & Rubio-Ramírez narrative + sign/zero restrictions.",
        ParamSpec[
            h_var,
            _mvi_p(:restrictions, :json; required = true, desc = "JSON restriction spec (sign, zero, narrative_shock, narrative_contribution, bounds)."),
            _mvi_p(:horizons, :int; default = 20, desc = "IRF horizon."),
            _mvi_p(:n_draws, :int; default = 1000, desc = "Target accepted draws."),
            _mvi_p(:n_rotations, :int; default = 1000, desc = "Candidate rotation draws."),
            _mvi_p(:n_narrative_sims, :int; default = 1000, desc = "Importance-weight narrative simulations."),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ],
        :identify_narrative, [:shock_names, :rng], ["identify", "narrative", "adrr", "svar", "multivariate"])

    _mvi_reg!("identify.uhlig", _handle_id_uhlig,
        "Identify structural VAR via Mountford-Uhlig penalty-function optimization.",
        ParamSpec[
            h_var,
            _mvi_p(:restrictions, :json; required = true, desc = "JSON SVARRestrictions specification."),
            _mvi_p(:horizons, :int; default = 20, desc = "IRF horizon."),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
            _mvi_p(:n_starts, :int; default = 50, desc = "Coarse multi-start count.", uk = :n_starts),
            _mvi_p(:n_refine, :int; default = 10, desc = "Top candidates refined.", uk = :n_refine),
            _mvi_p(:max_iter_coarse, :int; default = 500, desc = "Coarse optimizer iterations.", uk = :max_iter_coarse),
            _mvi_p(:max_iter_fine, :int; default = 2000, desc = "Fine optimizer iterations.", uk = :max_iter_fine),
            _mvi_p(:tol_coarse, :float; default = 1e-4, desc = "Coarse convergence tolerance.", uk = :tol_coarse),
            _mvi_p(:tol_fine, :float; default = 1e-8, desc = "Fine convergence tolerance.", uk = :tol_fine),
            _mvi_p(:penalty_weight, :float; default = 100.0, desc = "Penalty violation weight.", uk = :penalty_weight),
            _mvi_p(:scale, :symbol; default = :diff, choices = ["diff", "residual", "none", "unit"], desc = "Response scaling scheme.", uk = :scale),
        ],
        :identify_uhlig, [:shock_names, :n_starts, :n_refine, :max_iter_coarse, :max_iter_fine, :tol_coarse, :tol_fine, :penalty_weight, :scale, :rng],
        ["identify", "uhlig", "penalty", "svar", "multivariate"])

    _mvi_reg!("identify.arias", _handle_id_arias,
        "Identify structural VAR via Arias-Rubio-Ramírez-Waggoner zero + sign importance sampling.",
        ParamSpec[
            h_var,
            _mvi_p(:restrictions, :json; required = true, desc = "JSON SVARRestrictions spec (zero, sign, a0, aplus, bounds, narrative)."),
            _mvi_p(:horizons, :int; default = 20, desc = "IRF horizon."),
            _mvi_p(:n_draws, :int; default = 1000, desc = "Target accepted draws.", uk = :n_draws),
            _mvi_p(:n_rotations, :int; default = 1000, desc = "Candidate rotations.", uk = :n_rotations),
            _mvi_p(:compute_weights, :bool; default = true, desc = "Compute volume-element importance weights.", uk = :compute_weights),
            _mvi_p(:normalize_weights, :bool; default = true, desc = "Normalize importance weights.", uk = :normalize_weights),
            _mvi_p(:check_id, :bool; default = true, desc = "Run zero-restriction rank check.", uk = :check_id),
            _mvi_p(:n_narrative_sims, :int; default = 1000, desc = "Narrative importance simulations.", uk = :n_narrative_sims),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ],
        :identify_arias, [:n_draws, :n_rotations, :compute_weights, :normalize_weights, :check_id, :n_narrative_sims, :shock_names, :rng],
        ["identify", "arias", "zero-sign", "svar", "multivariate"])

    _mvi_reg!("identify.arias-bayesian", _handle_id_arias_bayesian,
        "Identify a Bayesian VAR posterior via Arias-Rubio-Ramírez-Waggoner importance sampling.",
        ParamSpec[
            h_bvar,
            _mvi_p(:restrictions, :json; required = true, desc = "JSON SVARRestrictions specification."),
            _mvi_p(:horizons, :int; default = 20, desc = "IRF horizon."),
            _mvi_p(:data, :handle; desc = "Optional data override matrix.", uk = :data),
            _mvi_p(:n_rotations, :int; default = 100, desc = "Rotations per posterior draw.", uk = :n_rotations),
            _mvi_p(:quantiles, :array_float; default = [0.16, 0.5, 0.84], desc = "Posterior quantile levels.", uk = :quantiles),
            _mvi_p(:compute_weights, :bool; default = true, desc = "Compute importance weights.", uk = :compute_weights),
            _mvi_p(:n_narrative_sims, :int; default = 1000, desc = "Narrative importance simulations.", uk = :n_narrative_sims),
        ],
        :identify_arias_bayesian, [:data, :n_rotations, :quantiles, :compute_weights, :n_narrative_sims, :rng],
        ["identify", "arias", "bayesian", "bvar", "svar", "multivariate"])

    _mvi_reg!("identify.proxy", _handle_id_proxy,
        "Identify structural shocks via Mertens-Ravn / Stock-Watson external instruments (Proxy SVAR).",
        ParamSpec[
            h_var,
            _mvi_p(:instruments, :handle; required = true, desc = "External instrument matrix or vector input."),
            _mvi_p(:instrument_cols, :array_string; desc = "Optional instrument column names."),
            _mvi_p(:shocks, :array_int; desc = "1-based shock indices to identify.", uk = :shocks),
            _mvi_p(:normalize, :symbol; default = :unit_effect, choices = ["unit_effect", "unit_variance"], desc = "Impact normalization.", uk = :normalize),
            _mvi_p(:align, :bool; default = true, desc = "Align instrument sample with VAR residuals.", uk = :align),
            _mvi_p(:normalize_var, :string; default = "1", desc = "Variable index (1-based) or column name normalized to unit effect.", uk = :normalize_var),
            _mvi_p(:normalize_value, :float; default = 1.0, desc = "Target impact value for unit_effect normalization.", uk = :normalize_value),
            _mvi_p(:instrument_names, :array_string; desc = "Instrument labels.", uk = :instrument_names),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ],
        :identify_proxy, [:shocks, :normalize, :align, :normalize_var, :normalize_value, :instrument_names, :shock_names],
        ["identify", "proxy", "iv", "svar", "multivariate"])

    _mvi_reg!("identify.max-share", _handle_id_max_share,
        "Identify structural shock(s) maximizing target FEVD share over horizons or frequency band.",
        ParamSpec[
            h_var,
            _mvi_p(:target, :string; default = "1", desc = "Target variable index or name.", uk = :target),
            _mvi_p(:horizons, :array_int; desc = "Time-domain forecast horizons (e.g. '0:20').", uk = :horizons),
            _mvi_p(:band, :array_float; desc = "Frequency band [omega_low, omega_high] (mutually exclusive with --horizons).", uk = :band),
            _mvi_p(:cumulative, :bool; default = false, desc = "Maximize cumulative-response variance share.", uk = :cumulative),
            _mvi_p(:n_shocks, :int; default = 1, desc = "Number of orthogonal max-share shocks.", uk = :n_shocks),
            _mvi_p(:n_quad, :int; default = 32, desc = "Gauss-Legendre quadrature nodes for frequency band.", uk = :n_quad),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ],
        :identify_max_share, [:target, :horizons, :band, :cumulative, :n_shocks, :n_quad, :shock_names],
        ["identify", "max-share", "barsky-sims", "svar", "multivariate"])

    _mvi_reg!("identify.robust-bayes", _handle_id_robust_bayes,
        "Compute Giacomini-Kitagawa prior-robust Bayesian identified-set bounds for a BVAR posterior.",
        ParamSpec[
            h_bvar,
            _mvi_p(:restrictions, :json; required = true, desc = "JSON SVARRestrictions specification."),
            _mvi_p(:horizons, :int; default = 20, desc = "IRF horizon."),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
            _mvi_p(:conf_level, :float; default = 0.68, desc = "Credible set probability level.", uk = :conf_level),
            _mvi_p(:solver, :symbol; default = :optimize, choices = ["optimize", "draws"], desc = "Identified-set solver.", uk = :solver),
            _mvi_p(:n_draws, :int; default = 200, desc = "Admissible draws per posterior draw when solver=draws.", uk = :n_draws),
            _mvi_p(:n_rotations, :int; default = 100, desc = "Candidate rotations per posterior draw.", uk = :n_rotations),
            _mvi_p(:data, :handle; desc = "Optional data override matrix.", uk = :data),
        ],
        :identify_robust_bayes, [:shock_names, :conf_level, :solver, :n_draws, :n_rotations, :data, :rng],
        ["identify", "robust-bayes", "giacomini-kitagawa", "bvar", "svar", "multivariate"])

    _mvi_reg!("identify.svec", _handle_id_svec,
        "Identify permanent and transitory shocks in a VECM (Structural VEC / KPSW).",
        ParamSpec[
            _mvi_p(:handle, :handle; required = true, desc = "Estimated VECMModel handle."),
            _mvi_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
            _mvi_p(:long_run_zeros, :json; desc = "Optional n x n JSON pattern matrix on Xi * B0 (null/'NaN' = free).", uk = :long_run_zeros),
            _mvi_p(:short_run_zeros, :json; desc = "Optional n x n JSON pattern matrix on B0 (null/'NaN' = free).", uk = :short_run_zeros),
            _mvi_p(:n_starts, :int; default = 5, desc = "Multi-start initializations.", uk = :n_starts),
            _mvi_p(:max_iter, :int; default = 400, desc = "Maximum ML iterations.", uk = :max_iter),
        ],
        :identify_svec, [:shock_names, :long_run_zeros, :short_run_zeros, :n_starts, :max_iter, :rng],
        ["identify", "svec", "vecm", "cointegration", "multivariate"])

    _mvi_reg!("identify.fastica", _handle_id_fastica,
        "Identify structural VAR shocks via FastICA independent component analysis.",
        ParamSpec[
            h_var,
            _mvi_p(:contrast, :symbol; default = :logcosh, choices = ["logcosh", "exp", "kurtosis"], desc = "Non-Gaussianity contrast.", uk = :contrast),
            _mvi_p(:approach, :symbol; default = :deflation, choices = ["deflation", "symmetric"], desc = "Extraction mode.", uk = :approach),
            _mvi_p(:max_iter, :int; default = 200, desc = "Max iterations.", uk = :max_iter),
            _mvi_p(:tol, :float; default = 1e-6, desc = "Convergence tolerance.", uk = :tol),
        ],
        :identify_fastica, [:contrast, :approach, :max_iter, :tol, :rng], ["identify", "fastica", "ica", "nongaussian", "multivariate"])

    _mvi_reg!("identify.jade", _handle_id_jade,
        "Identify structural VAR via JADE joint diagonalization of fourth-order cumulants.",
        ParamSpec[h_var, _mvi_p(:max_iter, :int; default = 100, desc = "Max sweeps.", uk = :max_iter), _mvi_p(:tol, :float; default = 1e-6, desc = "Tolerance.", uk = :tol)],
        :identify_jade, [:max_iter, :tol], ["identify", "jade", "ica", "nongaussian", "multivariate"])

    _mvi_reg!("identify.sobi", _handle_id_sobi,
        "Identify structural VAR via SOBI second-order blind identification across lags.",
        ParamSpec[
            h_var,
            _mvi_p(:max_lag, :int; default = 12, desc = "Maximum autocovariance lag (builds 1:max_lag).", uk = :lags),
            _mvi_p(:max_iter, :int; default = 100, desc = "Max sweeps.", uk = :max_iter),
            _mvi_p(:tol, :float; default = 1e-6, desc = "Tolerance.", uk = :tol),
        ],
        :identify_sobi, [:lags, :max_iter, :tol], ["identify", "sobi", "ica", "nongaussian", "multivariate"])

    _mvi_reg!("identify.dcov", _handle_id_dcov,
        "Identify structural VAR by minimizing Matteson-Tsay distance covariance across shocks.",
        ParamSpec[h_var, _mvi_p(:max_iter, :int; default = 200, desc = "Max iterations.", uk = :max_iter), _mvi_p(:tol, :float; default = 1e-6, desc = "Tolerance.", uk = :tol)],
        :identify_dcov, [:max_iter, :tol], ["identify", "dcov", "ica", "nongaussian", "multivariate"])

    _mvi_reg!("identify.hsic", _handle_id_hsic,
        "Identify structural VAR by minimizing Hilbert-Schmidt Independence Criterion (HSIC).",
        ParamSpec[
            h_var,
            _mvi_p(:kernel, :symbol; default = :gaussian, choices = ["gaussian"], desc = "Characteristic kernel.", uk = :kernel),
            _mvi_p(:sigma, :float; default = nothing, desc = "Kernel bandwidth (default: median heuristic).", uk = :sigma),
            _mvi_p(:max_iter, :int; default = 200, desc = "Max iterations.", uk = :max_iter),
            _mvi_p(:tol, :float; default = 1e-6, desc = "Tolerance.", uk = :tol),
        ],
        :identify_hsic, [:kernel, :sigma, :max_iter, :tol, :rng], ["identify", "hsic", "ica", "nongaussian", "multivariate"])

    _mvi_reg!("identify.cvm", _handle_id_cvm,
        "Identify structural VAR by minimizing Cramér-von Mises independence distance.",
        ParamSpec[
            h_var,
            _mvi_p(:max_iter, :int; default = 200, desc = "Max iterations.", uk = :max_iter),
            _mvi_p(:n_starts, :int; default = 3, desc = "Multi-start initializations.", uk = :n_starts),
            _mvi_p(:tol, :float; default = 1e-6, desc = "Tolerance.", uk = :tol),
        ],
        :identify_cvm, [:max_iter, :n_starts, :tol, :rng], ["identify", "cvm", "ica", "nongaussian", "multivariate"])

    _mvi_reg!("identify.pml", _handle_id_pml,
        "Identify structural VAR via Gouriéroux-Monfort-Renne pseudo-maximum likelihood (Pearson IV).",
        _mvi_ngml_params(), :identify_pml, [:max_iter, :tol, :cov_type, :n_starts, :rng], ["identify", "pml", "nongaussian", "multivariate"])

    _mvi_reg!("identify.student-t", _handle_id_student_t,
        "Identify structural VAR via Student-t non-Gaussian maximum likelihood.",
        _mvi_ngml_params(), :identify_student_t, [:max_iter, :tol, :cov_type, :n_starts, :rng], ["identify", "student-t", "nongaussian", "multivariate"])

    _mvi_reg!("identify.mixture-normal", _handle_id_mixture_normal,
        "Identify structural VAR via mixture-of-normals non-Gaussian maximum likelihood.",
        vcat(_mvi_ngml_params(), ParamSpec[
            _mvi_p(:n_components, :int; default = 2, desc = "Number of mixture components (2).", uk = :n_components),
            _mvi_p(:asymmetric, :bool; default = false, desc = "Allow asymmetric normal mixture.", uk = :asymmetric),
        ]),
        :identify_mixture_normal, [:n_components, :asymmetric, :max_iter, :tol, :cov_type, :n_starts, :rng], ["identify", "mixture-normal", "nongaussian", "multivariate"])

    _mvi_reg!("identify.skew-normal", _handle_id_skew_normal,
        "Identify structural VAR via Azzalini skew-normal maximum likelihood.",
        _mvi_ngml_params(), :identify_skew_normal, [:max_iter, :tol, :cov_type, :n_starts, :rng], ["identify", "skew-normal", "nongaussian", "multivariate"])

    _mvi_reg!("identify.nongaussian-ml", _handle_id_nongaussian_ml,
        "Identify structural VAR via non-Gaussian maximum likelihood with selectable shock density.",
        vcat(_mvi_ngml_params(), ParamSpec[
            _mvi_p(:distribution, :symbol; default = :student_t, choices = ["student_t", "mixture_normal", "mixture_normal_asym", "pml", "skew_normal"], desc = "Shock density family.", uk = :distribution),
            _mvi_p(:asymmetric, :bool; default = false, desc = "Use asymmetric variant for mixture_normal.", uk = :asymmetric),
        ]),
        :identify_nongaussian_ml, [:distribution, :asymmetric, :max_iter, :tol, :cov_type, :n_starts, :rng], ["identify", "nongaussian-ml", "nongaussian", "multivariate"])

    _mvi_reg!("identify.garch", _handle_id_garch,
        "Identify structural VAR via Normandin-Phaneuf GARCH volatility heteroskedasticity.",
        ParamSpec[h_var, _mvi_p(:max_iter, :int; default = 500, desc = "Max iterations.", uk = :max_iter), _mvi_p(:tol, :float; default = 1e-6, desc = "Tolerance.", uk = :tol)],
        :identify_garch, [:max_iter, :tol], ["identify", "garch", "heteroskedastic", "multivariate"])

    _mvi_reg!("identify.markov-switching", _handle_id_markov_switching,
        "Identify structural VAR via Lanne-Lütkepohl-Maciejowska Markov-switching volatility regimes.",
        ParamSpec[
            h_var,
            _mvi_p(:n_regimes, :int; default = 2, desc = "Number of volatility regimes.", uk = :n_regimes),
            _mvi_p(:max_iter, :int; default = 500, desc = "Max EM iterations.", uk = :max_iter),
            _mvi_p(:tol, :float; default = 1e-6, desc = "Convergence tolerance.", uk = :tol),
            _mvi_p(:n_starts, :int; default = 5, desc = "Multi-start initializations.", uk = :n_starts),
        ],
        :identify_markov_switching, [:n_regimes, :max_iter, :tol, :n_starts, :rng], ["identify", "markov-switching", "heteroskedastic", "multivariate"])

    _mvi_reg!("identify.smooth-transition", _handle_id_smooth_transition,
        "Identify structural VAR via Lütkepohl-Netšunajev smooth-transition heteroskedasticity.",
        ParamSpec[
            h_var,
            _mvi_p(:transition, :handle; required = true, desc = "Transition variable vector input."),
            _mvi_p(:transition_col, :string; desc = "Optional column name for transition vector."),
            _mvi_p(:max_iter, :int; default = 500, desc = "Max iterations.", uk = :max_iter),
            _mvi_p(:tol, :float; default = 1e-6, desc = "Tolerance.", uk = :tol),
        ],
        :identify_smooth_transition, [:max_iter, :tol], ["identify", "smooth-transition", "heteroskedastic", "multivariate"])

    _mvi_reg!("identify.external-volatility", _handle_id_external_volatility,
        "Identify structural VAR via Rigobon external volatility regime indicator.",
        ParamSpec[
            h_var,
            _mvi_p(:regime_indicator, :handle; required = true, desc = "Integer regime indicator vector input."),
            _mvi_p(:regime_col, :string; desc = "Optional column name for regime indicator."),
            _mvi_p(:regimes, :int; default = 2, desc = "Number of volatility regimes.", uk = :regimes),
        ],
        :identify_external_volatility, [:regimes], ["identify", "external-volatility", "rigobon", "heteroskedastic", "multivariate"])

    _mvi_reg!("identify.lewis-tvv", _handle_id_lewis_tvv,
        "Identify structural VAR via Lewis (2021) time-varying volatility autocovariance GMM.",
        ParamSpec[
            h_var,
            _mvi_p(:n_lags, :int; default = 5, desc = "Number of autocovariance lags K.", uk = :K),
            _mvi_p(:lags, :array_int; desc = "Explicit lag indices (default 1:n_lags).", uk = :lags),
            _mvi_p(:weighting, :symbol; default = :two_step, choices = ["one_step", "two_step", "cue"], desc = "GMM weighting.", uk = :weighting),
            _mvi_p(:hac, :bool; default = true, desc = "Use HAC covariance matrix.", uk = :hac),
            _mvi_p(:bandwidth, :int; default = 0, desc = "HAC bandwidth (0 = auto).", uk = :bandwidth),
            _mvi_p(:n_starts, :int; default = 10, desc = "Multi-start count.", uk = :n_starts),
            _mvi_p(:max_iter, :int; default = 100, desc = "Max iterations.", uk = :max_iter),
            _mvi_p(:tol, :float; default = 1e-8, desc = "Convergence tolerance.", uk = :tol),
        ],
        :identify_lewis_tvv, [:K, :lags, :weighting, :hac, :bandwidth, :n_starts, :max_iter, :tol, :rng],
        ["identify", "lewis-tvv", "heteroskedastic", "gmm", "multivariate"])

    _mvi_reg!("identify.gmm-moments", _handle_id_gmm_moments,
        "Identify structural VAR via higher-order coskewness/cokurtosis moment GMM.",
        ParamSpec[
            h_var,
            _mvi_p(:moments, :symbol; default = :both, choices = ["coskewness", "cokurtosis", "both"], desc = "Higher-order moment set.", uk = :moments),
            _mvi_p(:weighting, :symbol; default = :two_step, choices = ["two_step", "cue"], desc = "GMM weighting.", uk = :weighting),
            _mvi_p(:cov_type, :symbol; default = :sandwich, choices = ["sandwich"], desc = "Covariance estimator.", uk = :cov_type),
            _mvi_p(:hac, :bool; default = true, desc = "Use HAC covariance.", uk = :hac),
            _mvi_p(:bandwidth, :int; default = 0, desc = "HAC bandwidth (0 = auto).", uk = :bandwidth),
            _mvi_p(:max_iter, :int; default = 100, desc = "Max iterations.", uk = :max_iter),
            _mvi_p(:tol, :float; default = 1e-8, desc = "Convergence tolerance.", uk = :tol),
            _mvi_p(:n_starts, :int; default = 1, desc = "Multi-start count.", uk = :n_starts),
        ],
        :identify_gmm_moments, [:moments, :weighting, :cov_type, :hac, :bandwidth, :max_iter, :tol, :n_starts, :rng],
        ["identify", "gmm-moments", "higher-moments", "nongaussian", "multivariate"])

    return nothing
end
