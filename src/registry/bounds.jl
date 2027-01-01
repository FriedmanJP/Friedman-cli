# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _FLOAT_OPEN01_PARAMS = (
    :conf_level, :significance, :level,
    :tau, :tau1, :tau2, :p_enter, :p_remove, :p_gets, :diag_level,
)

const _FLOAT_STRICT_POS_PARAMS = (
    :tol, :em_tol, :tol_coarse, :tol_fine, :tol_rel, :vb_tol, :hdfe_tol,
    :g_tol, :rcond_tol, :spanned_tol, :eps, :rel_jitter,
    :hp_lambda, :sigma, :lambda_min_ratio, :min_ess, :penalty_weight,
    :threshold_scale, :kappa, :alpha0, :lambda0, :theta0, :theta_cross0,
    :k_q, :k_s, :k_w, :s_init, :tuning_k, :m_bar, :m_bound, :cut, :pl, :pu,
    :base_value, :annualize_factor, :threshold,
)

const _FLOAT_NONNEG_PARAMS = (:lambda, :time_bandwidth, :delta, :ridge)

const _INT_POS_PARAMS = (
    :horizons, :horizon, :irf_horizon, :max_iter, :maxit, :n_draws,
    :n_particles, :n_smc, :n_sim, :n_starts, :n_chains, :n_rotations,
    :max_draws, :factors, :max_factors, :periods, :n_paths, :n_freq,
    :n_grid, :n_quadrature, :limit,
    :em_max_iter, :max_iter_coarse, :max_iter_fine, :vb_maxiter, :hdfe_maxiter, :iter,
    :n_narrative_sims, :n_perm, :n_points, :n_quad, :n_pool, :n_periods,
    :n_test, :n_knots, :n_regimes, :n_components, :n_shocks, :n_factors,
    :n_moments, :n_freqs, :n_gh, :n_c, :n_gamma, :n_refine, :n_resample,
    :n_obs, :n_units, :n_vars, :n_monthly, :n_quarterly, :n_permanent,
    :nfolds, :nlambda, :npoints, :t_sim, :thin,
    :dynamic_factors, :freq_ratio, :frequency, :period, :seasonal_period,
    :annualization, :delay, :breaks, :max_breaks, :max_combinations,
    :max_points, :max_terms, :fmax, :r_max, :q_max, :k_regimes, :regimes,
    :b_iter, :gibbs_draws, :ci_gridpoints, :multistart, :solve_order,
    :trunc_lag, :truncation, :trunc, :width, :height, :dpi,
    :midas_lags, :min_lag_endo, :max_lag_endo, :block_length, :theta_grid,
    :pl, :pu, :sim_ratio,
    :min_periods, :min_obs, :n_bins, :k_donors, :max_cycles, :max_gap, :n_imputations,
)

const _INT_NONNEG_PARAMS = (
    :ar_order, :ma_order, :diff_order, :arch_order, :garch_order,
    :burnin, :burn, :leads, :time_cutoff, :seed,
    :max_p, :max_q, :max_d, :max_seasonal_p, :max_seasonal_q,
    :seasonal_ar, :seasonal_ma, :seasonal_diff,
    :bandwidth, :lag_bandwidth, :dist_workers, :static_factors,
    :pca_max_components, :segment_length, :fitdf, :chunk, :gibbs_burn,
    :n_lags_proj, :n_train, :max_rows, :poly_degree, :poly_order, :degree,
    :num_pre, :num_post, :trim, :y_lags, :dy_lags,
    :idle_seconds, :soft_rss_mb, :hard_rss_mb, :timeout_ms,
    :budget_wall_ms, :budget_ram_mb, :easter_window, :pre_window, :post_window,
    :p_ar, :d_ar, :q_ar,
)

const _INT_LAG_PARAMS = (
    :max_lags, :max_lag, :n_lags, :var_lags, :factor_lags,
    :lag_order, :lag_monthly, :lag_quarterly, :lag_target, :bg_lags, :moment_lags,
)

const _TEST_LAGS_MIN1_OPS = (
    "test.johansen",
    "test.fisher-johansen",
    "test.granger",
    "test.granger-all",
    "test.dh-causality",
    "test.ljung-box-squared",
    "test.arch-lm",
    "test.breusch-godfrey",
)

@inline _has_any_bounds(p::ParamSpec)::Bool =
    p.min_val !== nothing || p.max_val !== nothing ||
    p.exclusive_min !== nothing || p.exclusive_max !== nothing

function _bounds_satisfied(p::ParamSpec, val::Real)::Bool
    val isa Bool && return false
    x = Float64(val)
    isfinite(x) || return false
    p.min_val !== nothing && x < p.min_val && return false
    p.max_val !== nothing && x > p.max_val && return false
    p.exclusive_min !== nothing && x <= p.exclusive_min && return false
    p.exclusive_max !== nothing && x >= p.exclusive_max && return false
    return true
end

function _fmt_bound_num(p::ParamSpec, b::Float64)::String
    return (p.type == :int && isfinite(b) && isinteger(b)) ? string(Int(round(b))) : string(b)
end

function _format_bounds_expected(p::ParamSpec)::String
    kind = p.type == :int ? "integer" : "number"
    lo_sym = p.exclusive_min !== nothing ? "(" : (p.min_val !== nothing ? "[" : nothing)
    lo_val = p.exclusive_min !== nothing ? p.exclusive_min : p.min_val
    hi_sym = p.exclusive_max !== nothing ? ")" : (p.max_val !== nothing ? "]" : nothing)
    hi_val = p.exclusive_max !== nothing ? p.exclusive_max : p.max_val
    if lo_sym !== nothing && hi_sym !== nothing
        return "$(kind) in $(lo_sym)$(_fmt_bound_num(p, lo_val)), $(_fmt_bound_num(p, hi_val))$(hi_sym)"
    elseif lo_sym !== nothing
        op = p.exclusive_min !== nothing ? ">" : ">="
        return "$(kind) $(op) $(_fmt_bound_num(p, lo_val))"
    elseif hi_sym !== nothing
        op = p.exclusive_max !== nothing ? "<" : "<="
        return "$(kind) $(op) $(_fmt_bound_num(p, hi_val))"
    end
    return kind
end

function _validate_param_bounds(spec::OpSpec, p::ParamSpec, coerced)::Nothing
    (p.type in (:int, :float) && coerced isa Real) || return nothing
    _has_any_bounds(p) || return nothing
    _bounds_satisfied(p, coerced) && return nothing
    sname = string(p.name)
    exp_str = _format_bounds_expected(p)
    throw(FrdcError(
        "usage/out-of-range",
        "Parameter '$(sname)' ($(p.cli_flag)) value $(coerced) is out of range for '$(spec.id)': expected $(exp_str).";
        exit_code = 2,
        retryable = true,
        field = sname,
        expected = exp_str,
        got = string(coerced),
        fix_hint = "Supply $(p.cli_flag) with a value satisfying $(exp_str).",
        schema_ref = "frdc://schema/$(spec.id)",
    ))
end

function _with_safe_bounds(
    p::ParamSpec;
    min_val::Union{Nothing,Float64} = nothing,
    max_val::Union{Nothing,Float64} = nothing,
    exclusive_min::Union{Nothing,Float64} = nothing,
    exclusive_max::Union{Nothing,Float64} = nothing,
)::ParamSpec
    cand = ParamSpec(
        p.name, p.cli_flag, p.type, p.required, p.default, p.choices,
        p.description, p.upstream_kwarg,
        min_val, max_val, exclusive_min, exclusive_max,
    )
    if p.default isa Real && !(p.default isa Bool)
        _bounds_satisfied(cand, p.default) || return p
    end
    return cand
end

"""
    apply_default_param_bounds(op_id::String, p::ParamSpec) -> ParamSpec

Populate Draft 2020-12 numeric bounds on `:int` and `:float` parameters that do
not already declare explicit bounds. Never contradicts `p.default` or valid `0`
options (e.g. unit-root `test.*` lags, `elastic-net` `alpha`, or zero defaults).
"""
function apply_default_param_bounds(op_id::String, p::ParamSpec)::ParamSpec
    (p.type in (:int, :float)) || return p
    _has_any_bounds(p) && return p

    nm = p.name
    is_zero_def = p.default isa Real && !(p.default isa Bool) && Float64(p.default) == 0.0

    if p.type == :float
        if nm == :alpha
            return op_id == "estimate.regression.elastic-net" ?
                _with_safe_bounds(p; min_val = 0.0, max_val = 1.0) :
                _with_safe_bounds(p; exclusive_min = 0.0, exclusive_max = 1.0)
        elseif nm in _FLOAT_OPEN01_PARAMS
            return _with_safe_bounds(p; exclusive_min = 0.0, exclusive_max = 1.0)
        elseif nm in (:bandwidth, :bias_bandwidth)
            return is_zero_def ?
                _with_safe_bounds(p; min_val = 0.0) :
                _with_safe_bounds(p; exclusive_min = 0.0)
        elseif nm in (:trim, :trimming)
            return _with_safe_bounds(p; min_val = 0.0, exclusive_max = 0.5)
        elseif nm == :overlap
            return _with_safe_bounds(p; min_val = 0.0, exclusive_max = 1.0)
        elseif nm in (:damping, :span)
            return _with_safe_bounds(p; exclusive_min = 0.0, max_val = 1.0)
        elseif nm in _FLOAT_STRICT_POS_PARAMS
            return _with_safe_bounds(p; exclusive_min = 0.0)
        elseif nm in _FLOAT_NONNEG_PARAMS
            return _with_safe_bounds(p; min_val = 0.0)
        end
        return p
    end

    # p.type == :int
    if nm == :n_boot
        return (startswith(op_id, "test.") || is_zero_def) ?
            _with_safe_bounds(p; min_val = 0.0) :
            _with_safe_bounds(p; min_val = 1.0)
    elseif nm == :lags
        if op_id in _TEST_LAGS_MIN1_OPS
            return _with_safe_bounds(p; min_val = 1.0)
        elseif startswith(op_id, "test.") || is_zero_def
            return _with_safe_bounds(p; min_val = 0.0)
        end
        return _with_safe_bounds(p; min_val = 1.0)
    elseif nm in _INT_LAG_PARAMS
        return (startswith(op_id, "test.") || is_zero_def) ?
            _with_safe_bounds(p; min_val = 0.0) :
            _with_safe_bounds(p; min_val = 1.0)
    elseif nm == :order
        return (startswith(op_id, "data.panel.") || is_zero_def) ?
            _with_safe_bounds(p; min_val = 0.0) :
            _with_safe_bounds(p; min_val = 1.0)
    elseif nm == :rank
        return _with_safe_bounds(p; min_val = is_zero_def ? 0.0 : 1.0)
    elseif nm in _INT_POS_PARAMS
        return _with_safe_bounds(p; min_val = is_zero_def ? 0.0 : 1.0)
    elseif nm in _INT_NONNEG_PARAMS
        return _with_safe_bounds(p; min_val = 0.0)
    end
    return p
end

function _coerce_compatible_patch_value(p::ParamSpec, raw_v)::Tuple{Bool,Any}
    t = p.type
    if t == :bool
        if raw_v isa Bool
            return (true, raw_v)
        elseif raw_v isa AbstractString
            low = lowercase(strip(String(raw_v)))
            low in ("true", "1", "yes") && return (true, true)
            low in ("false", "0", "no") && return (true, false)
        end
        return (false, nothing)
    end

    # Valueless CLI flags (passed as `true`) and booleans are only valid for :bool params.
    raw_v isa Bool && return (false, nothing)

    if t == :int
        iv = if raw_v isa Integer
            Int(raw_v)
        elseif raw_v isa AbstractFloat && isfinite(raw_v) && isinteger(raw_v)
            Int(raw_v)
        elseif raw_v isa AbstractString
            tryparse(Int, strip(String(raw_v)))
        else
            nothing
        end
        iv === nothing && return (false, nothing)
        (_has_any_bounds(p) && !_bounds_satisfied(p, iv)) && return (false, nothing)
        (p.choices !== nothing && !(string(iv) in p.choices)) && return (false, nothing)
        return (true, iv)
    elseif t == :float
        fv = if raw_v isa Real
            Float64(raw_v)
        elseif raw_v isa AbstractString
            tryparse(Float64, strip(String(raw_v)))
        else
            nothing
        end
        (fv === nothing || !isfinite(fv)) && return (false, nothing)
        (_has_any_bounds(p) && !_bounds_satisfied(p, fv)) && return (false, nothing)
        return (true, fv)
    elseif t in (:string, :handle, :path)
        (raw_v isa AbstractString || raw_v isa Symbol) || return (false, nothing)
        sv = String(raw_v)
        (p.choices !== nothing && !(sv in p.choices)) && return (false, nothing)
        return (true, sv)
    elseif t == :symbol
        (raw_v isa Symbol || raw_v isa AbstractString) || return (false, nothing)
        sv = strip(String(raw_v))
        isempty(sv) && return (false, nothing)
        (p.choices !== nothing && !(sv in p.choices)) && return (false, nothing)
        return (true, sv)
    elseif t == :handle_or_json
        if raw_v isa AbstractString || raw_v isa Symbol
            return (true, String(raw_v))
        elseif raw_v isa AbstractDict
            return (true, _materialize_json(raw_v))
        end
        return (false, nothing)
    elseif t == :json
        if raw_v isa AbstractDict || raw_v isa AbstractVector
            return (true, _materialize_json(raw_v))
        elseif raw_v isa AbstractString
            try
                return (true, _materialize_json(JSON3.read(String(raw_v))))
            catch
                return (false, nothing)
            end
        end
        return (false, nothing)
    elseif t == :array_string
        arr = if raw_v isa AbstractVector
            all(el -> el isa AbstractString || el isa Symbol, raw_v) || return (false, nothing)
            String[string(el) for el in raw_v]
        elseif raw_v isa AbstractString
            s = strip(String(raw_v))
            isempty(s) ? String[] : String[strip(String(part)) for part in split(s, ",") if !isempty(strip(part))]
        else
            return (false, nothing)
        end
        if p.choices !== nothing && any(v -> !(v in p.choices), arr)
            return (false, nothing)
        end
        return (true, arr)
    elseif t == :array_float
        out = Float64[]
        if raw_v isa AbstractVector
            for el in raw_v
                el isa Bool && return (false, nothing)
                fv = el isa Real ? Float64(el) : (el isa AbstractString ? tryparse(Float64, strip(String(el))) : nothing)
                (fv === nothing || !isfinite(fv)) && return (false, nothing)
                push!(out, fv)
            end
            return (true, out)
        elseif raw_v isa AbstractString
            for part in split(strip(String(raw_v)), ",")
                tok = strip(String(part))
                isempty(tok) && continue
                fv = tryparse(Float64, tok)
                (fv === nothing || !isfinite(fv)) && return (false, nothing)
                push!(out, fv)
            end
            return (true, out)
        end
        return (false, nothing)
    elseif t == :array_int
        out = Int[]
        if raw_v isa AbstractVector
            for el in raw_v
                el isa Bool && return (false, nothing)
                if el isa Integer
                    push!(out, Int(el))
                elseif el isa AbstractFloat && isfinite(el) && isinteger(el)
                    push!(out, Int(el))
                elseif el isa AbstractString
                    pv = _parse_int_range_or_value(el)
                    isempty(pv) && return (false, nothing)
                    append!(out, pv)
                else
                    return (false, nothing)
                end
            end
            return (true, out)
        elseif raw_v isa AbstractString
            for part in split(strip(String(raw_v)), ",")
                tok = strip(String(part))
                isempty(tok) && continue
                pv = _parse_int_range_or_value(tok)
                isempty(pv) && return (false, nothing)
                append!(out, pv)
            end
            return (true, out)
        end
        return (false, nothing)
    end
    return (false, nothing)
end

_value_compatible_with_param(raw_v, p::ParamSpec)::Bool =
    first(_coerce_compatible_patch_value(p, raw_v))

const _PARAM_SYNONYMS = Dict{Symbol,Tuple{Vararg{Symbol}}}(
    :data => (:handle, :dataset),
    :handle => (:data, :dataset),
    :dataset => (:data, :handle),
    :depvar => (:outcome,),
    :outcome => (:depvar,),
    :var => (:vars,),
    :vars => (:var,),
    :horizon => (:horizons,),
    :horizons => (:horizon,),
    :lag => (:lags,),
    :lags => (:lag,),
    :shock => (:shocks,),
    :shocks => (:shock,),
    :n_burn => (:burnin,),
    :burnin => (:n_burn,),
    :bw => (:bandwidth,),
    :bandwidth => (:bw,),
    :format => (:backend, :export_format),
    :backend => (:format, :export_format),
    :handles => (:left, :handle1),
)

function _supports_data_handle_alias(spec::OpSpec)::Bool
    (spec.pillar === :data || spec.pillar === :io) || return false
    has_handle = false
    for p in spec.params
        p.name === :data && return false
        p.name === :handle && (has_handle = true)
    end
    return has_handle
end

function _apply_data_handle_alias(spec::OpSpec, raw::AbstractDict)
    _supports_data_handle_alias(spec) || return raw
    has_data = any(k -> string(k) == "data", keys(raw))
    has_data || return raw
    has_handle = any(k -> string(k) == "handle", keys(raw))
    if has_handle
        throw(FrdcError(
            "usage/conflicting-options",
            "Cannot specify both '--data' and '--handle'; they refer to the same input.";
            exit_code = 2,
            field = "data",
            expected = "either --data or --handle",
            got = "--data and --handle",
            fix_hint = "Pass either '--data' or '--handle', not both.",
            suggested_patch = Dict{String,Any}[
                Dict{String,Any}("op" => "remove", "path" => "/params/data"),
            ],
            schema_ref = schema_uri(spec),
        ))
    end
    out = Dict{Any,Any}()
    for (k, v) in pairs(raw)
        if string(k) == "data"
            if haskey(out, "handle")
                throw(FrdcError(
                    "usage/conflicting-options",
                    "Parameter 'data' was supplied under multiple spellings in '$(spec.id)'.";
                    exit_code = 2,
                    field = "data",
                    expected = "single --data or --handle",
                    got = "duplicate data",
                    fix_hint = "Pass either '--data' or '--handle' once.",
                    suggested_patch = Dict{String,Any}[
                        Dict{String,Any}("op" => "remove", "path" => "/params/data"),
                    ],
                    schema_ref = schema_uri(spec),
                ))
            end
            out["handle"] = v
        else
            out[k] = v
        end
    end
    return out
end

function _singular_plural_candidate(
    norm_sym::Symbol,
    by_key::Dict{String,ParamSpec},
    present_canon::Set{Symbol},
)::Union{Nothing,String}
    s = string(norm_sym)
    alt = (length(s) > 1 && endswith(s, "s")) ? s[1:(end - 1)] : (s * "s")
    p_cand = get(by_key, alt, nothing)
    (p_cand === nothing || p_cand.name in present_canon) && return nothing
    return alt
end

@inline _move_param_patch(bad_k::String, canon_k::String)::Vector{Dict{String,Any}} =
    Dict{String,Any}[
        Dict{String,Any}(
            "op" => "move",
            "from" => "/params/$(json_pointer_escape(bad_k))",
            "path" => "/params/$(json_pointer_escape(canon_k))",
        ),
    ]

function _throw_unknown_param_error(
    spec::OpSpec,
    by_key::Dict{String,ParamSpec},
    valid_names::Vector{String},
    present_canon::Set{Symbol},
    k_str::String,
    raw_v,
)
    norm_k = replace(k_str, "-" => "_")
    norm_sym = Symbol(lowercase(norm_k))
    patch = Dict{String,Any}[
        Dict{String,Any}("op" => "remove", "path" => "/params/$(json_pointer_escape(k_str))"),
    ]

    hint_cand = nothing
    syn_matched = false
    for cand_sym in get(_PARAM_SYNONYMS, norm_sym, ())
        cand_str = string(cand_sym)
        p_cand = get(by_key, cand_str, nothing)
        (p_cand === nothing || p_cand.name in present_canon) && continue
        hint_cand === nothing && (hint_cand = cand_str)
        ok, _ = _coerce_compatible_patch_value(p_cand, raw_v)
        if ok
            hint_cand = cand_str
            patch = _move_param_patch(k_str, cand_str)
            syn_matched = true
            break
        end
    end

    if !syn_matched
        sp_cand = _singular_plural_candidate(norm_sym, by_key, present_canon)
        if sp_cand !== nothing
            hint_cand === nothing && (hint_cand = sp_cand)
            ok, _ = _coerce_compatible_patch_value(by_key[sp_cand], raw_v)
            if ok
                hint_cand = sp_cand
                patch = _move_param_patch(k_str, sp_cand)
                syn_matched = true
            end
        end
    end

    if !syn_matched && hint_cand === nothing
        nearest_any = _nearest_candidate(norm_k, valid_names)
        if raw_v isa Bool
            # Valueless CLI flag or boolean value: keep spelling hint for any close candidate,
            # but only emit a "move" patch when the candidate parameter is itself :bool.
            hint_cand = nearest_any
            if nearest_any !== nothing
                p_cand = by_key[nearest_any]
                if p_cand.type == :bool && !(p_cand.name in present_canon)
                    patch = _move_param_patch(k_str, nearest_any)
                end
            end
        else
            compat_names = sort!(String[
                string(p2.name) for p2 in spec.params if _value_compatible_with_param(raw_v, p2)
            ])
            nearest_compat = _nearest_candidate(norm_k, compat_names)
            if nearest_compat !== nothing
                hint_cand = nearest_compat
                p_cand = by_key[nearest_compat]
                if !(p_cand.name in present_canon)
                    ok, _ = _coerce_compatible_patch_value(p_cand, raw_v)
                    if ok
                        patch = _move_param_patch(k_str, nearest_compat)
                    end
                end
            elseif nearest_any !== nothing
                dist = _levenshtein(lowercase(norm_k), lowercase(nearest_any))
                if dist <= max(1, fld(length(norm_k), 2))
                    hint_cand = nearest_any
                end
            end
        end
    end

    expected_str = isempty(valid_names) ? "(no parameters accepted)" : join(valid_names, ", ")
    hint = if hint_cand !== nothing
        "Did you mean '$(hint_cand)'? Valid parameters: $(expected_str)."
    elseif isempty(valid_names)
        "Operation '$(spec.id)' takes no parameters."
    else
        "Valid parameters: $(expected_str)."
    end
    throw(FrdcError(
        "usage/unknown-param",
        "Unknown parameter '$(k_str)' for operation '$(spec.id)'.";
        exit_code = 2,
        retryable = true,
        field = k_str,
        expected = expected_str,
        got = k_str,
        fix_hint = hint,
        suggested_patch = patch,
        schema_ref = "frdc://schema/$(spec.id)",
    ))
end
