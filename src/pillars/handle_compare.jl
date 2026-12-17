# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

_hc_try_float(val)::Union{Nothing,Float64} =
    val isa Bool ? Float64(val ? 1.0 : 0.0) : (val isa Real ? Float64(val) : nothing)

_hc_try_call(fn::Function, obj)::Union{Nothing,Float64} =
    try _hc_try_float(fn(obj)) catch; nothing end

function _hc_add!(out::Vector{Pair{String,Float64}}, seen::Set{String}, name::String, v::Union{Nothing,Float64})::Nothing
    (v === nothing || isempty(name) || name in seen) && return nothing
    push!(seen, name); push!(out, name => v)
    return nothing
end

function _hc_extract_from_tables(obj; view::Union{Nothing,AbstractString} = nothing)::Vector{Pair{String,Float64}}
    out, seen = Pair{String,Float64}[], Set{String}()
    views = try extract_tables(obj; view = view) catch ex
        view !== nothing && rethrow()
        return out
    end
    for tv in views
        cols = tv.columns
        cnames = keys(cols)
        isempty(cnames) && continue
        nrows = length(getfield(cols, cnames[1]))
        nrows == 0 && continue
        k_sym = (:metric in cnames) ? :metric : ((:field in cnames) ? :field :
                ((:key in cnames) ? :key : ((:variable in cnames) ? :variable : nothing)))
        if k_sym !== nothing && (:value in cnames)
            kcol, vcol = getfield(cols, k_sym), getfield(cols, :value)
            for i in 1:nrows
                _hc_add!(out, seen, string(kcol[i]), _hc_try_float(vcol[i]))
            end
        elseif nrows == 1
            for cn in cnames
                _hc_add!(out, seen, string(cn), _hc_try_float(getfield(cols, cn)[1]))
            end
        end
    end
    return out
end

const _HC_CANON_SPECS = (
    ("loglik", MEM.loglikelihood, (:loglik, :log_likelihood, :log_marginal_likelihood)),
    ("aic", MEM.aic, (:aic,)),
    ("bic", MEM.bic, (:bic,)),
    ("hqic", nothing, (:hqic,)),
    ("nobs", MEM.nobs, (:nobs, :T_obs)),
    ("effective_nobs", MEM.effective_nobs, ()),
    ("nvars", MEM.nvars, (:nvars,)),
    ("nlags", MEM.nlags, (:p,)),
    ("r2", MEM.r2, (:r2,)),
    ("adj_r2", MEM.adjr2, (:adj_r2,)),
)

function _hc_add_data_metrics!(out::Vector{Pair{String,Float64}}, seen::Set{String}, obj)::Nothing
    raw_data = _safe_getprop(obj, :data, nothing)
    (raw_data isa AbstractArray && !isempty(raw_data)) || return nothing
    ssq = 0.0
    sval = 0.0
    nfin = 0
    for x in raw_data
        if x isa Real && !(x isa Bool)
            fx = Float64(x)
            if isfinite(fx)
                ssq += fx * fx
                sval += fx
                nfin += 1
            end
        end
    end
    if nfin > 0
        _hc_add!(out, seen, "data_frobenius_norm", sqrt(ssq))
        _hc_add!(out, seen, "data_mean", sval / Float64(nfin))
    end
    if raw_data isa AbstractMatrix
        vns = _safe_getprop(obj, :varnames, nothing)
        nrows, ncols = size(raw_data)
        for j in 1:ncols
            cname = (vns isa AbstractVector && j <= length(vns)) ? String(vns[j]) : "c$(j)"
            csum = 0.0
            cn = 0
            for r in 1:nrows
                x = raw_data[r, j]
                if x isa Real && !(x isa Bool)
                    fx = Float64(x)
                    if isfinite(fx)
                        csum += fx
                        cn += 1
                    end
                end
            end
            _hc_add!(out, seen, "col_mean." * cname, cn > 0 ? csum / Float64(cn) : NaN)
        end
    end
    return nothing
end

const _HC_DIM_ONLY_KEYS = ("nobs", "effective_nobs", "nvars", "nlags")

function _extract_scalar_metrics(obj; view::Union{Nothing,AbstractString} = nothing)::Vector{Pair{String,Float64}}
    (view !== nothing && !isempty(strip(String(view)))) && return _hc_extract_from_tables(obj; view = strip(String(view)))
    out, seen = Pair{String,Float64}[], Set{String}()
    for (mname, fn, props) in _HC_CANON_SPECS
        val = fn === nothing ? nothing : _hc_try_call(fn, obj)
        if val === nothing
            for psym in props
                val = _hc_try_float(_safe_getprop(obj, psym, nothing))
                val !== nothing && break
            end
        end
        _hc_add!(out, seen, mname, val)
    end
    if obj isa MEM.EconomySteadyState
        _hc_add!(out, seen, "residual_norm", Float64(obj.residual_norm))
        _hc_add!(out, seen, "converged", obj.converged ? 1.0 : 0.0)
        ce = compiled_cache_get_or_compile(obj.economy)
        for (nm, val) in zip(ce.original_endog, obj.original)
            _hc_add!(out, seen, "steady_state." * String(nm), Float64(val))
        end
    end
    is_data_container = obj isa Union{MEM.TimeSeriesData,MEM.PanelData,MEM.CrossSectionData}
    if is_data_container || (hasproperty(obj, :data) && (isempty(out) || all(kv -> kv.first in _HC_DIM_ONLY_KEYS, out)))
        _hc_add_data_metrics!(out, seen, obj)
    end
    if length(out) < 2
        for (k, v) in _hc_extract_from_tables(obj); _hc_add!(out, seen, k, v); end
    end
    return out
end

function _hc_walk_path(root, segs::Vector{SubString{String}})::Union{Nothing,Float64}
    cur = root
    for seg in segs
        cur === nothing && return nothing
        idx = tryparse(Int, seg)
        if cur isa AbstractDict
            cur = haskey(cur, seg) ? cur[seg] : (haskey(cur, Symbol(seg)) ? cur[Symbol(seg)] : nothing)
        elseif idx !== nothing && (cur isa AbstractArray || cur isa Tuple)
            cur = (1 <= idx <= length(cur)) ? cur[idx] : nothing
        else
            sym = Symbol(seg)
            cur = hasproperty(cur, sym) ? (try getproperty(cur, sym) catch; nothing end) : nothing
        end
    end
    return _hc_try_float(cur)
end

function _extract_metric_path(obj, path::AbstractString; ss = nothing, canon::Union{Nothing,Dict{String,Float64}} = nothing)::Float64
    p = strip(String(path))
    isempty(p) && return NaN
    canon !== nothing && haskey(canon, p) && return canon[p]
    if startswith(p, "steady_state.") || startswith(p, "ss.")
        vname = p[(findfirst('.', p) + 1):end]
        vsym = Symbol(vname)
        ss_obj = ss !== nothing ? ss : (obj isa MEM.AbstractSteadyState ? obj : nothing)
        if ss_obj isa MEM.EconomySteadyState
            ce = compiled_cache_get_or_compile(ss_obj.economy)
            pos = findfirst(==(vsym), ce.original_endog)
            pos !== nothing && return Float64(ss_obj.original[pos])
            eidx = get(ce.endog_index, vsym, 0)
            eidx > 0 && return Float64(ss_obj.values[eidx])
        elseif ss_obj !== nothing
            agg = _safe_getprop(ss_obj, :aggregates, nothing)
            if agg isa AbstractDict && (haskey(agg, vsym) || haskey(agg, vname))
                fv = _hc_try_float(haskey(agg, vsym) ? agg[vsym] : agg[vname])
                fv !== nothing && return fv
            end
        end
        if obj isa MEM.DSGESolution || obj isa MEM.PerturbationSolution
            sp = _safe_getprop(obj, :spec, nothing)
            vns = _safe_getprop(sp, :varnames, nothing)
            ssv = obj isa MEM.PerturbationSolution ? obj.steady_state : _safe_getprop(sp, :steady_state, nothing)
            if vns isa AbstractVector && ssv isa AbstractVector
                pos = findfirst(==(vname), String[string(x) for x in vns])
                pos !== nothing && pos <= length(ssv) && return Float64(ssv[pos])
            end
        end
    end
    segs = split(p, ".")
    v = _hc_walk_path(obj, segs)
    v !== nothing && return v
    if ss !== nothing
        vs = _hc_walk_path(ss, segs)
        vs !== nothing && return vs
    end
    if canon === nothing
        cmap = Dict{String,Float64}(_extract_scalar_metrics(obj))
        haskey(cmap, p) && return cmap[p]
    end
    return NaN
end

function _hc_pct_diff(base::Float64, other::Float64)::Float64
    (isfinite(base) && isfinite(other)) || return NaN
    abs(base) > 0.0 && return 100.0 * (other - base) / abs(base)
    return other == base ? 0.0 : NaN
end

function _handle_compare(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    handles = params[:handles]::Vector{String}
    length(handles) >= 2 || throw(FrdcError(
        "usage/invalid-type",
        "Operation 'handle.compare' requires at least 2 handles in '--handles', got $(length(handles)).";
        exit_code = 2, retryable = true, field = "handles", expected = ">= 2 handle references",
        got = string(length(handles)), fix_hint = "Pass two or more handles, e.g. --handles m1.jld2,m2.jld2.",
    ))
    view_opt = params[:view]
    n_h = length(handles)
    objs = Vector{Any}(undef, n_h)
    maps = Vector{Dict{String,Float64}}(undef, n_h)
    ordered_keys, seen_keys = String[], Set{String}()
    for (i, href) in enumerate(handles)
        check_cancelled!(ctx.cancel)
        obj = load_handle(href; ctx = ctx)
        objs[i] = obj
        d = Dict{String,Float64}()
        for (k, v) in _extract_scalar_metrics(obj; view = view_opt)
            d[k] = v
            if !(k in seen_keys); push!(seen_keys, k); push!(ordered_keys, k); end
        end
        maps[i] = d
    end
    req_metrics = params[:metrics]
    metric_names = (req_metrics !== nothing && !isempty(req_metrics)) ?
        String[strip(m) for m in req_metrics if !isempty(strip(m))] : ordered_keys
    n_m = length(metric_names)
    col_syms, col_vecs = Symbol[:metric], Any[metric_names]
    h_vals = Vector{Vector{Float64}}(undef, n_h)
    for k in 1:n_h
        vec_k = Float64[
            haskey(maps[k], mn) ? maps[k][mn] : _extract_metric_path(objs[k], mn; canon = maps[k])
            for mn in metric_names
        ]
        h_vals[k] = vec_k
        push!(col_syms, Symbol("h", k)); push!(col_vecs, vec_k)
    end
    base_v = h_vals[1]
    for k in 2:n_h
        vk = h_vals[k]
        push!(col_syms, Symbol("delta_", k, "_1"))
        push!(col_vecs, Float64[vk[i] - base_v[i] for i in 1:n_m])
        push!(col_syms, Symbol("pct_diff_", k, "_1"))
        push!(col_vecs, Float64[_hc_pct_diff(base_v[i], vk[i]) for i in 1:n_m])
    end
    return NamedTuple{Tuple(col_syms)}(Tuple(col_vecs))
end

"""
    register_handle_compare_ops!() -> Nothing

Register the `:core` multi-handle comparison operation (`handle.compare`).
"""
function register_handle_compare_ops!()::Nothing
    register_op!(OpSpec(
        "handle.compare", _handle_compare;
        pillar = :core,
        summary = "Load two or more handles via cache and compare scalar fit metrics and deltas in one compact table.",
        params = ParamSpec[
            ParamSpec(:handles; type = :array_string, required = true,
                description = "Two or more handle references (.jld2, bundle.jld2#key, or \$node) to compare."),
            ParamSpec(:metrics; type = :array_string, required = false, default = nothing,
                description = "Optional ordered subset of metric names or dot-paths to extract."),
            ParamSpec(:view; type = :string, required = false, default = nothing,
                description = "Optional named tabular view to compare across handles."),
        ],
        accepts_handle = true, produces_handle = false, pure_compute = true,
        cost_class = :fast, base_mem_mb = 16,
        tags = ["handle", "compare", "metrics", "delta", "core"],
    ))
    return nothing
end
