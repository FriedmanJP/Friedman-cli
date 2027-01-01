# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _PE_KWARG_CACHE = Base.Lockable(Dict{Tuple{Any,DataType},Tuple{Set{Symbol},Bool}}(), ReentrantLock())

function _pe_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec
    return ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)
end

function _pe_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing, fix_hint = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got, fix_hint = fix_hint))
end

function _pe_method_kwargs(fn, argtypes::DataType)::Tuple{Set{Symbol},Bool}
    key = (fn, argtypes)
    cached = lock(_PE_KWARG_CACHE) do tbl
        get(tbl, key, nothing)
    end
    cached !== nothing && return cached

    explicit = Set{Symbol}()
    has_slurp = false
    if hasmethod(fn, argtypes)
        try
            m = which(fn, argtypes)
            for k in Base.kwarg_decl(m)
                ks = string(k)
                if endswith(ks, "...")
                    has_slurp = true
                else
                    push!(explicit, Symbol(ks))
                end
            end
        catch
            # Fallback to empty kwarg set if reflection fails
        end
    end
    entry = (explicit, has_slurp)
    lock(_PE_KWARG_CACHE) do tbl
        tbl[key] = entry
    end
    return entry
end

function _pe_slurp_accepts_kw(fn, obj, k::Symbol, eff_method::Union{Nothing,Symbol})::Bool
    if fn === MEM.irf || fn === MEM.fevd || fn === MEM.historical_decomposition
        m = eff_method === nothing ? :cholesky : eff_method
        obj isa MEM.VARModel && return _pe_q_kw_ok(m, k, false)
        obj isa Union{MEM.FAVARModel,MEM.VECMModel} && return (k in _pe_method_kwargs(fn, Tuple{MEM.VARModel{Float64},Int})[1]) || _pe_q_kw_ok(m, k, false)
        if obj isa Union{MEM.SVARModel,MEM.SVECResult,MEM.LanneLuotoGMMResult}
            ((fn === MEM.historical_decomposition && obj isa MEM.SVARModel) || k === :method) && return false
            return k in _pe_method_kwargs(fn, Tuple{MEM.VARModel{Float64},Int})[1]
        end
        obj isa MEM.BVARPosterior && return _pe_q_kw_ok(m, k, true)
        obj isa Union{MEM.BayesianFAVARPosterior,MEM.MFVARPosterior} && return (k in _pe_method_kwargs(fn, Tuple{MEM.BVARPosterior{Float64},Int})[1]) || _pe_q_kw_ok(m, k, true)
        if obj isa MEM.DSGEVARPosterior
            (eff_method === nothing || eff_method === :dsge_qr) && return false
            return (k in _pe_method_kwargs(fn, Tuple{MEM.BVARPosterior{Float64},Int})[1]) || _pe_q_kw_ok(eff_method, k, true)
        end
        (fn === MEM.irf && obj isa MEM.LPModel) && return k in _pe_method_kwargs(MEM.irf, Tuple{typeof(obj)})[1]
    elseif fn === MEM.forecast
        obj isa MEM.FAVARModel && return k in _pe_method_kwargs(MEM.forecast, Tuple{MEM.VARModel{Float64},Int})[1]
        obj isa MEM.QuantileFactorGrid && return k in _pe_method_kwargs(MEM.forecast, Tuple{MEM.QuantileFactorModel{Float64},Int})[1]
    end
    return true
end

function _pe_invoke_dynamic(fn, args::Tuple, candidates::Vector{Pair{Symbol,Any}}, ctx::ExecutionContext; op_id::String = "", extra_keys::Set{Symbol} = Set{Symbol}())
    argtypes = Tuple{map(typeof, args)...}
    if !hasmethod(fn, argtypes)
        tname = isempty(args) ? "nothing" : string(nameof(typeof(args[1])))
        _pe_err("spec/unsupported-model", "Operation '$(op_id)' is not supported for handle type '$(tname)'.", "handle";
            exit_code = 4, got = tname, fix_hint = "Provide a model handle compatible with $(op_id).")
    end
    explicit, has_slurp = _pe_method_kwargs(fn, argtypes)
    eff_m = nothing
    for (ck, cv) in candidates
        (ck === :method && cv isa Symbol) && (eff_m = cv)
    end
    fwd, ignored = Pair{Symbol,Any}[], String[]
    for (k, v) in candidates
        v === nothing && continue
        if (k in explicit) || (has_slurp && ((k in extra_keys) || isempty(args) || _pe_slurp_accepts_kw(fn, args[1], k, eff_m)))
            push!(fwd, k => v)
        else
            push!(ignored, string(k))
        end
    end
    if !isempty(args) && _pe_supports_rng(fn, args[1], argtypes, explicit, has_slurp) && !any(p -> p.first === :rng, fwd)
        push!(fwd, :rng => ctx.rng)
    end
    res = isempty(fwd) ? fn(args...) : fn(args...; fwd...)
    if !isempty(ignored)
        tname = isempty(args) ? "object" : string(nameof(typeof(args[1])))
        return HandlerResult(res; warnings = String["Ignored option(s) not supported by $(op_id) on $(tname): " * join(ignored, ", ") * "."])
    end
    return res
end

function _pe_parse_int_or_str(raw::String)
    s = strip(raw)
    p = tryparse(Int, s)
    return p === nothing ? s : p
end

function _pe_append_extra!(cands::Vector{Pair{Symbol,Any}}, extra, extra_keys::Set{Symbol})
    extra === nothing && return nothing
    extra isa AbstractDict || _pe_err("usage/invalid-type", "Parameter '--extra' must be a JSON object.", "extra")
    for (k, v) in pairs(extra)
        ks = Symbol(replace(string(k), "-" => "_"))
        val = v isa AbstractString && startswith(v, ":") ? Symbol(v[2:end]) : v
        push!(cands, ks => val)
        push!(extra_keys, ks)
    end
    return nothing
end

function _pe_check_horizons(params::Dict{Symbol,Any}; min_h::Int = 1)::Nothing
    h = get(params, :horizons, nothing)
    if h !== nothing && h < min_h
        _pe_err("usage/out-of-range", "Parameter '--horizons' must be >= $(min_h) (got $(h)).", "horizons";
            exit_code = 2, expected = ">= $(min_h)", got = string(h))
    end
    return nothing
end

function _pe_resolve_col_idx(sel::AbstractString, names::Vector{String}, field::String)::Int
    s = strip(String(sel))
    pos = findfirst(==(s), names)
    pos !== nothing && return pos
    p = tryparse(Int, s)
    if p !== nothing
        (1 <= p <= length(names)) && return p
        _pe_err("usage/out-of-range", "Column index $(p) out of range 1..$(length(names)) for $(field).", field;
            exit_code = 2, expected = "1..$(length(names))", got = s)
    end
    _pe_err("data/missing-column", "Column '$(s)' not found for $(field).", field;
        exit_code = 3, expected = "1..$(length(names)) or " * join(names, ", "), got = s)
end

function _pe_resolve_target_var(raw, obj, fallback_names::Vector{String} = String[])::Union{Nothing,Int}
    raw === nothing && return nothing
    s = strip(string(raw))
    vnames_raw = _safe_getprop(obj, :varnames, nothing)
    vnames = (vnames_raw isa AbstractVector && !isempty(vnames_raw)) ? String[string(v) for v in vnames_raw] : fallback_names
    n_cols = if !isempty(vnames)
        length(vnames)
    elseif hasproperty(obj, :X_sm)
        size(getproperty(obj, :X_sm), 2)
    elseif hasproperty(obj, :nM) && hasproperty(obj, :nQ)
        Int(getproperty(obj, :nM)) + Int(getproperty(obj, :nQ))
    else
        0
    end
    p = tryparse(Int, s)
    if p !== nothing
        if p < 1 || (n_cols > 0 && p > n_cols)
            exp_s = n_cols > 0 ? "1..$(n_cols)" : ">= 1"
            _pe_err("usage/out-of-range", "Target variable index $(p) out of range ($(exp_s)).", "target_var";
                exit_code = 2, expected = exp_s, got = s)
        end
        return p
    end
    if !isempty(vnames)
        pos = findfirst(==(s), vnames)
        pos !== nothing && return pos
        _pe_err("data/missing-column", "Target variable '$(s)' not found.", "target_var";
            exit_code = 3, expected = "1..$(length(vnames)) or " * join(vnames, ", "), got = s)
    end
    exp_hint = n_cols > 0 ? "1..$(n_cols)" : "positive integer"
    _pe_err("data/missing-column", "Target variable name '$(s)' cannot be resolved because $(nameof(typeof(obj))) does not store column names; pass a 1-based column index ($(exp_hint)).", "target_var";
        exit_code = 3, expected = exp_hint, got = s)
end

function _pe_extract_forecast_array(ref::String, cols, ctx::ExecutionContext)
    raw = strip(ref)
    if startswith(raw, "\$") || endswith(lowercase(split(raw, "#")[1]), ".jld2")
        obj = load_handle(raw; ctx = ctx)
        if hasproperty(obj, :forecast)
            fc = getproperty(obj, :forecast)
            if fc isa AbstractVector
                return Float64[Float64(x) for x in fc]
            elseif fc isa AbstractMatrix
                if cols !== nothing && !isempty(cols)
                    vn = _safe_getprop(obj, :varnames, _safe_getprop(obj, :variables, nothing))
                    vnames = vn isa AbstractVector ? String[string(v) for v in vn] : String["x$(j)" for j in 1:size(fc, 2)]
                    idxs = Int[_pe_resolve_col_idx(String(c), vnames, "forecast_cols") for c in cols]
                    sub = Matrix{Float64}(fc[:, idxs])
                    return size(sub, 2) == 1 ? vec(sub[:, 1]) : sub
                end
                return Matrix{Float64}(fc)
            end
        elseif obj isa MEM.TimeSeriesData || obj isa MEM.CrossSectionData || obj isa MEM.PanelData
            vnames = String[String(v) for v in obj.varnames]
            mat = if cols !== nothing && !isempty(cols)
                idxs = Int[_pe_resolve_col_idx(String(c), vnames, "forecast_cols") for c in cols]
                Matrix{Float64}(obj.data[:, idxs])
            else
                Matrix{Float64}(obj.data)
            end
            return size(mat, 2) == 1 ? vec(mat[:, 1]) : mat
        elseif obj isa AbstractVector
            return Float64[Float64(x) for x in obj]
        elseif obj isa AbstractMatrix
            if cols !== nothing && !isempty(cols)
                vnames = String["x$(j)" for j in 1:size(obj, 2)]
                idxs = Int[_pe_resolve_col_idx(String(c), vnames, "forecast_cols") for c in cols]
                sub = Matrix{Float64}(obj[:, idxs])
                return size(sub, 2) == 1 ? vec(sub[:, 1]) : sub
            end
            return Matrix{Float64}(obj)
        end
    end
    mat, _ = load_matrix_input(ref; ctx = ctx, cols = cols)
    return size(mat, 2) == 1 ? vec(mat[:, 1]) : mat
end

function _pe_extract_forecast_matrix(ref::String, cols, ctx::ExecutionContext)::Matrix{Float64}
    arr = _pe_extract_forecast_array(ref, cols, ctx)
    return arr isa AbstractMatrix ? Matrix{Float64}(arr) : reshape(Float64[Float64(x) for x in arr], :, 1)
end

function _pe_parse_conditions(raw)::Vector{Any}
    (raw isa AbstractVector && !isempty(raw)) ||
        _pe_err("usage/invalid-type", "Parameter '--conditions' must be a non-empty JSON array of condition objects.", "conditions")
    out = Any[]
    for (i, item) in enumerate(raw)
        item isa AbstractDict || _pe_err("usage/invalid-type", "Condition #$(i) must be a JSON object.", "conditions[$(i)]")
        vraw = get(item, "variable", get(item, "var", nothing))
        hraw = get(item, "horizon", get(item, "h", nothing))
        valraw = get(item, "value", nothing)
        (vraw === nothing || hraw === nothing || valraw === nothing) &&
            _pe_err("usage/missing-required", "Condition #$(i) requires 'variable', 'horizon', and 'value'.", "conditions[$(i)]")
        v = vraw isa Integer ? Int(vraw) : String(vraw)
        sd_val = Float64(get(item, "sd", 0.0))
        push!(out, MEM.forecast_condition(v, Int(hraw), Float64(valraw); sd = sd_val))
    end
    return out
end

function _pe_choose_horizon_args(fn, obj, h::Union{Nothing,Int}, default_h::Int, op_id::String)::Tuple
    if h !== nothing
        hasmethod(fn, Tuple{typeof(obj),Int}) && return (obj, h)
        hasmethod(fn, Tuple{typeof(obj)}) && return (obj,)
    else
        hasmethod(fn, Tuple{typeof(obj)}) && return (obj,)
        hasmethod(fn, Tuple{typeof(obj),Int}) && return (obj, default_h)
    end
    _pe_err("spec/unsupported-model",
        "Operation '$(op_id)' is not supported for handle type '$(nameof(typeof(obj)))'.", "handle";
        exit_code = 4, got = string(nameof(typeof(obj))),
        fix_hint = "Provide a model handle compatible with $(op_id).")
end

# --- Handlers ---

function _handle_irf(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    eff_method = params[:method]
    if params[:orth] !== nothing && eff_method === nothing
        if obj isa MEM.PVARModel
            eff_method = params[:orth] ? :oirf : :girf
        elseif params[:orth] === false
            _pe_err("usage/unsupported-option",
                "Non-orthogonalized (--no-orth) IRF is supported on PVARModel (using :girf); $(nameof(typeof(obj))) requires a structural identification --method.", "orth";
                fix_hint = "Specify --method (e.g. cholesky, long_run, sign, fastica) or omit --no-orth.")
        end
    end

    args = _pe_choose_horizon_args(MEM.irf, obj, params[:horizons], 20, "irf")
    eff_conf = params[:conf_level]
    if eff_conf !== nothing && (!isfinite(eff_conf) || !(0.0 < eff_conf < 1.0))
        _pe_err("usage/out-of-range", "Parameter '--conf-level' must lie strictly in (0, 1) (got $(eff_conf)).", "conf_level";
            exit_code = 2, expected = "0 < conf_level < 1", got = string(eff_conf))
    elseif eff_conf === nothing && hasproperty(obj, :conf_level)
        cval = getproperty(obj, :conf_level)
        if cval isa Real && !(cval isa Bool) && isfinite(cval) && 0.0 < Float64(cval) < 1.0
            expl, has_sl = _pe_method_kwargs(MEM.irf, Tuple{map(typeof, args)...})
            if (:conf_level in expl) || (has_sl && _pe_slurp_accepts_kw(MEM.irf, obj, :conf_level, eff_method))
                eff_conf = Float64(cval)
            end
        end
    end
    cands = Pair{Symbol,Any}[
        :method => eff_method,
        :shock => params[:shock] === nothing ? nothing : _pe_parse_int_or_str(params[:shock]),
        :central => params[:central],
        :ci_method => params[:ci_method],
        :n_boot => params[:n_boot],
        :dof_adjust => params[:dof_adjust],
        :n_draws => params[:n_draws],
        :conf_level => eff_conf,
        :quantiles => params[:quantiles],
        :shock_names => params[:shock_names],
        :space => params[:space],
        :regime => params[:regime],
        :normalize => params[:normalize],
        :from => params[:from],
        :sss_method => params[:sss_method],
        :allow_indeterminate => _pe_indet_kw(obj, params),
    ]
    extra_keys = Set{Symbol}()
    _pe_append_extra!(cands, params[:extra], extra_keys)
    _pe_validate_irf_options!(obj, eff_method, params, cands)
    out = _pe_invoke_dynamic(MEM.irf, args, cands, ctx; op_id = "irf", extra_keys = extra_keys)
    if params[:cumulative]
        val = out isa HandlerResult ? out.value : out
        warns = out isa HandlerResult ? copy(out.warnings) : String[]
        if hasmethod(MEM.cumulative_irf, Tuple{typeof(val)})
            cum = MEM.cumulative_irf(val)
            return isempty(warns) ? cum : HandlerResult(cum; warnings = warns)
        end
        push!(warns, "cumulative_irf is not defined for $(nameof(typeof(val))); returning level IRF.")
        return HandlerResult(val; warnings = warns)
    end
    return out
end

function _handle_fevd(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    gen = params[:generalized]
    fn = gen ? MEM.generalized_fevd : MEM.fevd
    args = if !gen && params[:identified] !== nothing
        id_obj = load_handle(params[:identified]; ctx = ctx)
        h_val = params[:horizons] === nothing ? 20 : params[:horizons]
        (obj, id_obj, h_val)
    else
        _pe_choose_horizon_args(fn, obj, params[:horizons], 20, "fevd")
    end

    _pe_validate_fevd_options!(obj, gen, params)
    norm_val = _pe_fevd_normalize(gen, params[:normalize])

    cands = Pair{Symbol,Any}[
        :method => params[:method],
        :central => params[:central],
        :ci_method => params[:ci_method],
        :conf_level => params[:conf_level],
        :n_boot => params[:n_boot],
        :n_draws => params[:n_draws],
        :quantiles => params[:quantiles],
        :normalize => norm_val,
        :shock_names => params[:shock_names],
        :space => params[:space],
        :include_idiosyncratic => params[:include_idiosyncratic],
        :allow_indeterminate => _pe_indet_kw(obj, params),
    ]
    return _pe_invoke_dynamic(fn, args, cands, ctx; op_id = "fevd")
end

function _handle_hd(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    id_post = nothing
    args = if params[:identified] !== nothing
        id_obj = load_handle(params[:identified]; ctx = ctx)
        if id_obj isa MEM.BayesianSetIdentifiedSVAR && !hasmethod(MEM.historical_decomposition, Tuple{typeof(obj),typeof(id_obj)})
            id_post = obj
            params[:horizons] === nothing ? (id_obj,) : (id_obj, params[:horizons])
        else
            params[:horizons] === nothing ? (obj, id_obj) : (obj, id_obj, params[:horizons])
        end
    elseif params[:horizons] !== nothing
        hasmethod(MEM.historical_decomposition, Tuple{typeof(obj),Int}) ? (obj, params[:horizons]) : (obj,)
    else
        (obj,)
    end

    quants = params[:quantiles]
    if quants === nothing && params[:conf_level] !== nothing
        cl = params[:conf_level]
        (0.0 < cl < 1.0) || _pe_err("usage/invalid-type", "Parameter '--conf-level' must lie in (0, 1).", "conf_level"; got = string(cl))
        half_a = (1.0 - cl) / 2.0
        quants = Float64[half_a, 0.5, 1.0 - half_a]
    end

    _pe_validate_hd_options!(obj, params)
    cands = Pair{Symbol,Any}[
        :post => id_post,
        :method => params[:method],
        :central => params[:central],
        :ci_method => params[:ci_method],
        :dof_adjust => params[:dof_adjust],
        :n_draws => params[:n_draws],
        :quantiles => quants,
        :shock_names => params[:shock_names],
        :space => params[:space],
        :include_idiosyncratic => params[:include_idiosyncratic],
    ]
    return _pe_invoke_dynamic(MEM.historical_decomposition, args, cands, ctx; op_id = "hd")
end

function _handle_forecast_run(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    h = params[:horizons]
    args = if params[:shock_path] !== nothing
        if hasmethod(MEM.forecast, Tuple{typeof(obj),Int,Vector{Float64}})
            (obj, h, params[:shock_path])
        elseif hasmethod(MEM.forecast, Tuple{typeof(obj),Vector{Float64}})
            (obj, params[:shock_path])
        else
            _pe_err("usage/conflicting-options",
                "Parameter '--shock-path' is not supported for $(nameof(typeof(obj))) forecasts.", "shock_path";
                exit_code = 2, fix_hint = "Omit --shock-path for unconditional forecasts on $(nameof(typeof(obj))).")
        end
    else
        (obj, h)
    end
    _pe_validate_forecast_options!(obj, params)
    tvar = _pe_resolve_target_var(params[:target_var], obj)
    cands = Pair{Symbol,Any}[
        :central => params[:central],
        :ci_method => params[:ci_method],
        :conf_level => params[:conf_level],
        :n_boot => params[:n_boot],
        :n_draws => params[:n_draws],
        :n_sim => params[:n_sim],
        :method => params[:method],
        :space => params[:space],
        :target_var => tvar,
        :stationary_only => params[:stationary_only],
        :rearrange => params[:rearrange],
    ]
    return _pe_invoke_dynamic(MEM.forecast, args, cands, ctx; op_id = "forecast.run")
end

function _handle_forecast_conditional(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    conds = _pe_parse_conditions(params[:conditions])
    cands = Pair{Symbol,Any}[
        :central => params[:central],
        :conf_level => params[:conf_level],
        :n_sim => params[:n_sim],
        :n_draws => params[:n_draws],
        :driving_shocks => params[:driving_shocks],
        :shock_names => params[:shock_names],
    ]
    return _pe_invoke_dynamic(MEM.conditional_forecast, (obj, conds, params[:horizons]), cands, ctx; op_id = "forecast.conditional")
end

function _handle_forecast_evaluate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    actual, _ = load_vector_input(params[:actual]; ctx = ctx, col = params[:actual_col])
    fc = _pe_extract_forecast_array(params[:forecasts], params[:forecast_cols], ctx)
    ins = params[:insample] === nothing ? nothing : load_vector_input(params[:insample]; ctx = ctx, col = params[:insample_col])[1]
    return MEM.forecast_evaluate(actual, fc; seasonal_period = params[:seasonal_period], insample = ins, model_names = params[:model_names])
end

function _handle_forecast_combine(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    actual, _ = load_vector_input(params[:actual]; ctx = ctx, col = params[:actual_col])
    F_mat = _pe_extract_forecast_matrix(params[:forecasts], params[:forecast_cols], ctx)
    return MEM.combine_forecasts(actual, F_mat; method = params[:method], model_names = params[:model_names])
end

function _handle_forecast_gar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    tgt = _pe_parse_int_or_str(params[:target])
    cands = Pair{Symbol,Any}[
        :r => params[:factors], :taus => params[:taus], :lags => params[:lags],
        :rearrange => params[:rearrange], :alpha => params[:alpha], :density => params[:density],
        :standardize => params[:standardize], :oos_split => params[:oos_split],
        :dates => (obj isa MEM.TimeSeriesData ? nothing : _safe_getprop(obj, :dates, nothing)),
    ]
    return _pe_invoke_dynamic(MEM.growth_at_risk, (obj, tgt, params[:horizons]), cands, ctx; op_id = "forecast.gar")
end

function _handle_nowcast_run(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    if obj isa MEM.GeneralizedDynamicFactorModel
        params[:data] === nothing && _pe_err("usage/missing-required", "Nowcasting with a GeneralizedDynamicFactorModel requires --data.", "data")
        ts = load_timeseries_input(params[:data]; ctx = ctx)
        args = params[:horizons] === nothing ? (obj, ts) : (obj, ts, params[:horizons])
        return _pe_invoke_dynamic(MEM.nowcast, args, Pair{Symbol,Any}[:n_lags => params[:n_lags]], ctx; op_id = "nowcast.run")
    end
    tvar = _pe_resolve_target_var(params[:target_var], obj)
    return _pe_invoke_dynamic(MEM.nowcast, (obj,), Pair{Symbol,Any}[:target_var => tvar], ctx; op_id = "nowcast.run")
end

function _pe_load_news_vintage(ref::String, ctx::ExecutionContext)
    s = strip(ref)
    if !isempty(s) && !startswith(s, "[") && !startswith(s, "{")
        src = try; _load_source_object(s, ctx); catch; nothing; end
        src isa MEM.TimeSeriesData && return (Matrix{Float64}(src.data), String[String(v) for v in src.varnames], _v220_format_ts_dates(src), true)
    end
    mat, names = load_matrix_input(ref; ctx = ctx)
    return (mat, names, nothing, false)
end

function _handle_nowcast_news(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    X_old, old_names, old_dts, old_ts = _pe_load_news_vintage(params[:old_data], ctx)
    X_new, new_names, new_dts, new_ts = _pe_load_news_vintage(params[:new_data], ctx)
    tvar = _pe_resolve_target_var(params[:target_var], obj, new_names)
    tp_raw = strip(params[:target_period])
    tp_int = tryparse(Int, tp_raw)
    tp_arg = tp_int === nothing ? String(tp_raw) : tp_int
    dts_eff = params[:dates] !== nothing ? params[:dates] : (new_dts !== nothing ? new_dts : old_dts)
    vns_eff = params[:varnames] !== nothing ? params[:varnames] : (new_ts ? new_names : (old_ts ? old_names : nothing))
    cands = Pair{Symbol,Any}[
        :target_var => tvar, :groups => params[:groups], :group_names => params[:group_names],
        :dates => (dts_eff !== nothing && length(dts_eff) == size(X_new, 1) ? dts_eff : nothing),
        :varnames => (vns_eff !== nothing && length(vns_eff) == size(X_new, 2) ? vns_eff : nothing),
    ]
    return _pe_invoke_dynamic(MEM.nowcast_news, (obj, X_old, X_new, tp_arg), cands, ctx; op_id = "nowcast.news")
end

function _handle_predict(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params)
    obj = load_handle(params[:handle]; ctx = ctx)
    _pe_validate_predict_options!(obj, params)
    if params[:fitted]
        hasmethod(MEM.fitted, Tuple{typeof(obj)}) || _pe_err("spec/unsupported-model",
            "Model type '$(nameof(typeof(obj)))' has no fitted() method.", "handle";
            exit_code = 4, got = string(nameof(typeof(obj))),
            fix_hint = "Provide an estimated model handle that supports fitted(), or omit --fitted.")
        return MEM.fitted(obj)
    elseif params[:newdata] !== nothing
        X_new = obj isa Union{MEM.SURModel,MEM.ThreeSLSModel} ?
            _pe_load_system_newdata(params[:newdata], ctx) :
            load_matrix_input(params[:newdata]; ctx = ctx)[1]
        return _pe_invoke_dynamic(MEM.predict, (obj, X_new), Pair{Symbol,Any}[:kind => params[:kind]], ctx; op_id = "predict")
    elseif params[:horizons] !== nothing
        hasmethod(MEM.predict, Tuple{typeof(obj),Int}) || _pe_err(
            "usage/conflicting-options",
            "Parameter '--horizons' is not supported by predict() for $(nameof(typeof(obj))); omit --horizons for in-sample predictions or use 'forecast.run'.",
            "horizons"; exit_code = 2,
            fix_hint = "Use 'forecast.run' for multi-step forecasts on $(nameof(typeof(obj))).")
        return _pe_invoke_dynamic(MEM.predict, (obj, params[:horizons]), Pair{Symbol,Any}[:kind => params[:kind]], ctx; op_id = "predict")
    elseif hasmethod(MEM.predict, Tuple{typeof(obj)})
        return _pe_invoke_dynamic(MEM.predict, (obj,), Pair{Symbol,Any}[:kind => params[:kind]], ctx; op_id = "predict")
    elseif hasmethod(MEM.fitted, Tuple{typeof(obj)})
        return MEM.fitted(obj)
    end
    _pe_err("spec/unsupported-model",
        "Model type '$(nameof(typeof(obj)))' supports neither predict() nor fitted().", "handle";
        exit_code = 4, got = string(nameof(typeof(obj))),
        fix_hint = "Provide an estimated model handle compatible with predict() or fitted().")
end

function _handle_residuals(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _pe_check_horizons(params; min_h = 0)
    obj = load_handle(params[:handle]; ctx = ctx)
    _pe_validate_residuals_options!(obj, params)
    if params[:horizons] !== nothing && hasmethod(MEM.residuals, Tuple{typeof(obj),Int})
        return MEM.residuals(obj, params[:horizons])
    end
    return _pe_invoke_dynamic(MEM.residuals, (obj,), Pair{Symbol,Any}[:kind => params[:kind]], ctx; op_id = "residuals")
end

# --- Registration ---

function _pe_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Symbol, ukws::Vector{Symbol}, tags::Vector{String}; produces::Bool = true, plot::Bool = true)
    register_op!(OpSpec(id, handler; pillar = :multivariate, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = true, produces_handle = produces, supports_plot = plot, tags = tags))
    return nothing
end

"""
    register_post_estimation_ops!()

Register pure generic handle-only post-estimation operations (`irf`, `fevd`,
`hd`, `forecast.*`, `nowcast.*`, `predict`, `residuals`) under `:multivariate`.
"""
function register_post_estimation_ops!()::Nothing
    h_model = _pe_p(:handle, :handle; required = true, desc = "Estimated model or result handle (.jld2, bundle#key, or \$node).")

    _pe_reg!("irf", _handle_irf,
        "Compute structural or reduced-form impulse response functions for any supported model handle.",
        ParamSpec[
            h_model,
            _pe_p(:horizons, :int; desc = "Forecast horizon H >= 1 (defaults to 20 when required by model; 0..H-1 (H rows) for VAR/SVAR/BVAR/MF-VAR/FAVAR/VECM/PVAR vs 0..H (H + 1 rows) for LP)."),
            _pe_p(:method, :symbol; choices = _PE_IRF_METHODS, desc = "Structural identification method (e.g. cholesky, long_run, sign, fastica, oirf, girf, analytical, simulation, dsge_qr).", uk = :method),
            _pe_p(:shock, :string; desc = "Shock index or name (used by QVAR and single-shock models).", uk = :shock),
            _pe_p(:central, :symbol; choices = ["mean", "median"], desc = "Posterior central tendency for Bayesian handles.", uk = :central),
            _pe_p(:ci_method, :symbol; choices = _PE_IRF_CI_METHODS, desc = "Confidence band method (per-model: none; bootstrap; theoretical [VAR/VECM/FAVAR with --method cholesky]; analytical [LPModel only]; credible [VBQuantileFAVARPosterior only]). Simulation bands apply to forecast.run, not irf.", uk = :ci_method),
            _pe_p(:n_boot, :int; desc = "Bootstrap replications.", uk = :n_boot),
            _pe_p(:dof_adjust, :bool; desc = "Apply Stine (1987) finite-sample DoF residual rescaling during bootstrap.", uk = :dof_adjust),
            _pe_p(:n_draws, :int; desc = "Optional cap on posterior draws processed for Bayesian handles.", uk = :n_draws),
            _pe_p(:conf_level, :float; desc = "Confidence level in (0, 1).", uk = :conf_level),
            _pe_p(:quantiles, :array_float; desc = "Posterior quantile levels for Bayesian handles.", uk = :quantiles),
            _pe_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
            _pe_p(:space, :symbol; choices = ["factor", "panel"], desc = "Response space for FAVAR/SDFM models.", uk = :space),
            _pe_p(:regime, :symbol; choices = _PE_IRF_REGIMES, desc = "Regime selector for StateLPModel (both, expansion, recession, difference).", uk = :regime),
            _pe_p(:normalize, :symbol; choices = ["unit_variance", "unit_effect"], desc = "Shock impact normalization.", uk = :normalize),
            _pe_p(:from, :symbol; choices = ["deterministic_ss", "stochastic_ss"], desc = "Starting point for higher-order perturbation IRFs (deterministic_ss or stochastic_ss).", uk = :from),
            _pe_p(:sss_method, :symbol; choices = ["pruned", "fixed_point"], desc = "Stochastic steady-state method when --from stochastic_ss (pruned or fixed_point).", uk = :sss_method),
            _pe_p(:allow_indeterminate, :bool; default = false, desc = "Allow indeterminate DSGESolution IRFs instead of throwing DSGESolveError.", uk = :allow_indeterminate),
            _pe_p(:cumulative, :bool; default = false, desc = "Accumulate impulse responses via cumulative_irf."),
            _pe_p(:orth, :bool; desc = "Orthogonalized (true) vs generalized (false) IRF where supported."),
            _pe_p(:extra, :json; desc = "Optional model-specific keyword overrides forwarded via Base.kwarg_decl."),
        ],
        :irf, [:method, :shock, :central, :ci_method, :n_boot, :dof_adjust, :n_draws, :conf_level, :quantiles, :shock_names, :space, :regime, :normalize, :from, :sss_method, :allow_indeterminate, :rng],
        ["irf", "impulse-response", "post-estimation", "handle", "multivariate"])

    _pe_reg!("fevd", _handle_fevd,
        "Compute standard or Pesaran-Shin generalized forecast error variance decomposition for any model handle.",
        ParamSpec[
            h_model,
            _pe_p(:identified, :handle; desc = "Optional identified SVAR handle (SignIdentifiedSet, AriasSVARResult, UhligSVARResult)."),
            _pe_p(:horizons, :int; desc = "Forecast horizon H >= 1 (defaults to 20 when required by model; covers horizons 1..H)."),
            _pe_p(:generalized, :bool; default = false, desc = "Compute order-invariant Pesaran-Shin generalized FEVD."),
            _pe_p(:method, :symbol; choices = _PE_FEVD_METHODS, desc = "Structural identification method (or r2, lp_a, lp_b for StructuralLP).", uk = :method),
            _pe_p(:central, :symbol; choices = ["mean", "median"], desc = "Posterior central tendency for Bayesian handles.", uk = :central),
            _pe_p(:ci_method, :symbol; choices = _PE_FEVD_CI_METHODS, desc = "Optional inference band method (none supported on fevd)."),
            _pe_p(:conf_level, :float; desc = "Confidence level in (0, 1).", uk = :conf_level),
            _pe_p(:n_boot, :int; desc = "Bootstrap replications.", uk = :n_boot),
            _pe_p(:n_draws, :int; desc = "Optional cap on posterior draws processed for Bayesian handles.", uk = :n_draws),
            _pe_p(:quantiles, :array_float; desc = "Posterior quantile levels.", uk = :quantiles),
            _pe_p(:normalize, :string; desc = "Row normalization ('true'/'false' for --generalized, or 'unit_variance'/'unit_effect')."),
            _pe_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
            _pe_p(:space, :symbol; choices = ["factor", "panel"], desc = "Output space for StructuralDFM.", uk = :space),
            _pe_p(:include_idiosyncratic, :bool; desc = "Include idiosyncratic share for factor models.", uk = :include_idiosyncratic),
            _pe_p(:allow_indeterminate, :bool; default = false, desc = "Allow indeterminate DSGESolution FEVD instead of throwing DSGESolveError.", uk = :allow_indeterminate),
        ],
        :fevd, [:method, :central, :conf_level, :n_boot, :n_draws, :quantiles, :shock_names, :space, :include_idiosyncratic, :allow_indeterminate, :rng],
        ["fevd", "variance-decomposition", "generalized-fevd", "post-estimation", "handle", "multivariate"])

    _pe_reg!("hd", _handle_hd,
        "Compute historical shock decomposition for any supported VAR, BVAR, VECM, FAVAR, or structural handle.",
        ParamSpec[
            h_model,
            _pe_p(:identified, :handle; desc = "Optional identified SVAR handle (SignIdentifiedSet, AriasSVARResult, UhligSVARResult, BayesianSetIdentifiedSVAR)."),
            _pe_p(:horizons, :int; desc = "Optional decomposition window length (defaults to full sample)."),
            _pe_p(:method, :symbol; choices = _PE_HD_METHODS, desc = "Structural identification method.", uk = :method),
            _pe_p(:central, :symbol; choices = ["mean", "median"], desc = "Posterior central tendency for Bayesian handles.", uk = :central),
            _pe_p(:ci_method, :symbol; choices = _PE_HD_CI_METHODS, desc = "Optional band method (SVARModel supports none, bootstrap).", uk = :ci_method),
            _pe_p(:dof_adjust, :bool; desc = "Apply Stine (1987) finite-sample DoF residual rescaling during SVARModel bootstrap.", uk = :dof_adjust),
            _pe_p(:n_draws, :int; desc = "Optional cap on posterior draws processed for Bayesian handles.", uk = :n_draws),
            _pe_p(:conf_level, :float; desc = "Nominal credible interval probability converted to quantiles for Bayesian handles."),
            _pe_p(:quantiles, :array_float; desc = "Posterior quantile levels.", uk = :quantiles),
            _pe_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
            _pe_p(:space, :symbol; choices = ["factor", "panel"], desc = "Decomposition space for factor models.", uk = :space),
            _pe_p(:include_idiosyncratic, :bool; desc = "Include idiosyncratic component.", uk = :include_idiosyncratic),
        ],
        :historical_decomposition, [:method, :central, :ci_method, :dof_adjust, :n_draws, :quantiles, :shock_names, :space, :include_idiosyncratic, :post, :rng],
        ["hd", "historical-decomposition", "post-estimation", "handle", "multivariate"])

    _pe_reg!("forecast.run", _handle_forecast_run,
        "Compute multi-step unconditional forecasts with uncertainty bands for any supported model handle (including VAR, BVAR, FAVAR, BayesianFAVARPosterior, MF-VAR, ARIMA, GARCH, and state-space models).",
        ParamSpec[
            h_model,
            _pe_p(:horizons, :int; default = 12, desc = "Forecast horizon H >= 1."),
            _pe_p(:central, :symbol; choices = ["mean", "median"], desc = "Posterior central tendency for Bayesian handles.", uk = :central),
            _pe_p(:ci_method, :symbol; choices = _PE_FC_CI_METHODS, desc = "Confidence interval method (per-model: VAR/FAVAR=none|bootstrap|analytic; LP/StructuralLP=none|bootstrap|analytical; VECM=none|bootstrap|simulation; DynamicFactor=none|theoretical|bootstrap|simulation; GDFM/CointegratedGDFM/Factor=none|theoretical|bootstrap; QFM/StructuralDFM=none|bootstrap).", uk = :ci_method),
            _pe_p(:conf_level, :float; desc = "Confidence level in (0, 1).", uk = :conf_level),
            _pe_p(:n_boot, :int; desc = "Bootstrap replications.", uk = :n_boot),
            _pe_p(:n_draws, :int; desc = "Posterior forecast draws.", uk = :n_draws),
            _pe_p(:n_sim, :int; desc = "Simulation paths.", uk = :n_sim),
            _pe_p(:method, :symbol; choices = _PE_FC_METHODS, desc = "Forecast algorithm for GeneralizedDynamicFactorModel (ar, one_sided, spectral).", uk = :method),
            _pe_p(:space, :symbol; choices = ["factor", "panel"], desc = "Forecast space for FAVAR/QFAVAR.", uk = :space),
            _pe_p(:target_var, :string; desc = "Target variable 1-based index or column name for nowcast models.", uk = :target_var),
            _pe_p(:stationary_only, :bool; desc = "Filter non-stationary bootstrap draws.", uk = :stationary_only),
            _pe_p(:rearrange, :bool; desc = "Monotone quantile rearrangement.", uk = :rearrange),
            _pe_p(:shock_path, :array_float; desc = "Optional shock path for LP / StructuralLP forecasts."),
        ],
        :forecast, [:central, :ci_method, :conf_level, :n_boot, :n_draws, :n_sim, :method, :space, :target_var, :stationary_only, :rearrange, :rng],
        ["forecast", "post-estimation", "handle", "multivariate"])

    _pe_reg!("forecast.conditional", _handle_forecast_conditional,
        "Compute Waggoner-Zha conditional forecasts given hard or soft JSON target paths.",
        ParamSpec[
            h_model,
            _pe_p(:conditions, :json; required = true, desc = "JSON array of conditions ({variable, horizon, value, sd?})."),
            _pe_p(:horizons, :int; default = 12, desc = "Forecast horizon H >= 1."),
            _pe_p(:central, :symbol; choices = ["mean", "median"], desc = "Posterior central tendency for BVARPosterior.", uk = :central),
            _pe_p(:conf_level, :float; desc = "Confidence level in (0, 1).", uk = :conf_level),
            _pe_p(:n_sim, :int; desc = "Simulation draws for frequentist VARModel.", uk = :n_sim),
            _pe_p(:n_draws, :int; desc = "Posterior draws for BVARPosterior.", uk = :n_draws),
            _pe_p(:driving_shocks, :array_int; desc = "Optional 1-based shock indices driving the conditional path.", uk = :driving_shocks),
            _pe_p(:shock_names, :array_string; desc = "Optional structural shock names for driving_shocks and output diagnostics.", uk = :shock_names),
        ],
        :conditional_forecast, [:central, :conf_level, :n_sim, :n_draws, :driving_shocks, :shock_names, :rng],
        ["forecast", "conditional-forecast", "waggoner-zha", "handle", "multivariate"])

    _pe_reg!("forecast.evaluate", _handle_forecast_evaluate,
        "Evaluate point forecast accuracy (RMSE, MAE, MAPE, sMAPE, Theil U, Mincer-Zarnowitz decomposition).",
        ParamSpec[
            _pe_p(:actual, :handle; required = true, desc = "Realized outcome vector input."),
            _pe_p(:actual_col, :string; desc = "Optional column name for realized outcomes."),
            _pe_p(:forecasts, :handle; required = true, desc = "Forecast vector/matrix or forecast handle."),
            _pe_p(:forecast_cols, :array_string; desc = "Optional column names for forecasts."),
            _pe_p(:insample, :handle; desc = "Optional in-sample series for MASE scaling.", uk = :insample),
            _pe_p(:insample_col, :string; desc = "Optional column name for in-sample series."),
            _pe_p(:seasonal_period, :int; default = 1, desc = "Seasonal period for MASE.", uk = :seasonal_period),
            _pe_p(:model_names, :array_string; desc = "Labels for candidate forecast models.", uk = :model_names),
        ],
        :forecast_evaluate, [:seasonal_period, :insample, :model_names],
        ["forecast", "evaluate", "accuracy", "rmse", "multivariate"]; plot = false)

    _pe_reg!("forecast.combine", _handle_forecast_combine,
        "Combine competing forecast paths via Equal, Bates-Granger, or Granger-Ramanathan weights.",
        ParamSpec[
            _pe_p(:actual, :handle; required = true, desc = "Realized outcome vector input."),
            _pe_p(:actual_col, :string; desc = "Optional column name for realized outcomes."),
            _pe_p(:forecasts, :handle; required = true, desc = "Matrix of competing forecasts."),
            _pe_p(:forecast_cols, :array_string; desc = "Optional forecast column names."),
            _pe_p(:method, :symbol; default = :equal, choices = ["equal", "bates_granger", "granger_ramanathan"], desc = "Weighting scheme.", uk = :method),
            _pe_p(:model_names, :array_string; desc = "Candidate model labels.", uk = :model_names),
        ],
        :combine_forecasts, [:method, :model_names],
        ["forecast", "combine", "ensemble", "multivariate"]; plot = false)

    _pe_reg!("forecast.gar", _handle_forecast_gar,
        "Compute Adrian-Boyarchenko-Giannone Growth-at-Risk predictive quantiles and skewed-t density.",
        ParamSpec[
            h_model,
            _pe_p(:target, :string; default = "1", desc = "Target variable index or name."),
            _pe_p(:horizons, :int; default = 1, desc = "Predictive horizon h >= 1."),
            _pe_p(:factors, :int; desc = "Factor count r when handle is a TimeSeriesData matrix.", uk = :r),
            _pe_p(:taus, :array_float; desc = "Quantile grid in (0, 1).", uk = :taus),
            _pe_p(:lags, :int; default = 1, desc = "Autoregressive lags of target.", uk = :lags),
            _pe_p(:rearrange, :bool; default = true, desc = "Chernozhukov-Fernández-Val-Galichon quantile rearrangement.", uk = :rearrange),
            _pe_p(:alpha, :float; default = 0.05, desc = "Tail risk probability level alpha.", uk = :alpha),
            _pe_p(:density, :symbol; default = :skewed_t, choices = ["skewed_t", "normal", "none"], desc = "Parametric density fit.", uk = :density),
            _pe_p(:standardize, :bool; default = true, desc = "Standardize predictors (TimeSeriesData input).", uk = :standardize),
            _pe_p(:oos_split, :int; desc = "Optional out-of-sample split index.", uk = :oos_split),
        ],
        :growth_at_risk, [:r, :taus, :lags, :rearrange, :alpha, :density, :standardize, :oos_split, :dates, :rng],
        ["forecast", "gar", "growth-at-risk", "quantile", "handle", "multivariate"])

    _pe_reg!("nowcast.run", _handle_nowcast_run,
        "Compute current-quarter nowcast from a NowcastDFM, NowcastBVAR, NowcastBridge, or GDFM handle.",
        ParamSpec[
            h_model,
            _pe_p(:data, :handle; desc = "Updated data matrix/TS (required for GeneralizedDynamicFactorModel handles)."),
            _pe_p(:horizons, :int; desc = "Optional horizon for GeneralizedDynamicFactorModel nowcast."),
            _pe_p(:target_var, :string; desc = "Target variable 1-based column index or name.", uk = :target_var),
            _pe_p(:n_lags, :int; desc = "Projection lags for GDFM nowcast.", uk = :n_lags),
        ],
        :nowcast, [:target_var, :n_lags],
        ["nowcast", "post-estimation", "handle", "multivariate"])

    _pe_reg!("nowcast.news", _handle_nowcast_news,
        "Decompose nowcast revisions between two data vintages into data-release news contributions.",
        ParamSpec[
            h_model,
            _pe_p(:old_data, :handle; required = true, desc = "Earlier vintage data matrix/TS handle."),
            _pe_p(:new_data, :handle; required = true, desc = "Updated vintage data matrix/TS handle."),
            _pe_p(:target_period, :string; required = true, desc = "1-based target period index or calendar date label (e.g. '2020-03-01', '2020Q1')."),
            _pe_p(:target_var, :string; desc = "Target variable 1-based column index or name.", uk = :target_var),
            _pe_p(:groups, :array_int; desc = "Group assignment vector for series.", uk = :groups),
            _pe_p(:group_names, :array_string; desc = "Human-readable group labels.", uk = :group_names),
            _pe_p(:dates, :array_string; desc = "Optional calendar date labels overriding model/container dates.", uk = :dates),
            _pe_p(:varnames, :array_string; desc = "Optional variable names overriding model/container varnames.", uk = :varnames),
        ],
        :nowcast_news, [:target_var, :groups, :group_names, :dates, :varnames],
        ["nowcast", "news", "vintage", "handle", "multivariate"])

    _pe_reg!("predict", _handle_predict,
        "Compute in-sample fitted values or out-of-sample predictions from any estimated model handle.",
        ParamSpec[
            h_model,
            _pe_p(:newdata, :handle; desc = "Optional new predictor matrix handle for out-of-sample prediction."),
            _pe_p(:horizons, :int; desc = "Optional forecast horizon for time-series predict() methods."),
            _pe_p(:fitted, :bool; default = false, desc = "Return in-sample fitted values via fitted()."),
            _pe_p(:kind, :symbol; choices = _PE_PREDICT_KINDS, desc = "Prediction kind for RILogitModel (auto, conditional, unconditional).", uk = :kind),
        ],
        :predict, [:kind],
        ["predict", "fitted", "post-estimation", "handle", "multivariate"]; produces = false, plot = false)

    _pe_reg!("residuals", _handle_residuals,
        "Extract model residuals from any estimated model handle.",
        ParamSpec[
            h_model,
            _pe_p(:horizons, :int; desc = "Optional horizon index for Local Projection residual extraction."),
            _pe_p(:kind, :symbol; choices = _PE_RESID_KINDS, desc = "Residual kind (OrderedLogit/OrderedProbit/MultinomialLogit: response, pearson, deviance; RILogitModel: response).", uk = :kind),
        ],
        :residuals, [:kind],
        ["residuals", "diagnostics", "post-estimation", "handle", "multivariate"]; produces = false, plot = false)

    return nothing
end
