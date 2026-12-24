# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _tsest_err(code::String, msg::String, exit_code::Int, field::String; expected = nothing, got = nothing, fix_hint = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = true, field = field, expected = expected, got = got, fix_hint = fix_hint))
end

_tsest_data_col_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:data; type = :string, required = true, description = "Input data path (.csv, .tsv, .json, .jld2, :example, \$node, or inline JSON array)."),
    ParamSpec(:col; type = :string, default = nothing, description = "Optional variable column name (defaults to first numeric column)."),
]

_tsest_y_x_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:data; type = :string, required = true, description = "Primary data source with dependent variable y (and X unless --data-x is given)."),
    ParamSpec(:dep; type = :string, default = nothing, description = "Dependent variable column name (defaults to first numeric column)."),
    ParamSpec(:indep; type = :array_string, default = nothing, description = "Regressor column names (defaults to all numeric columns other than --dep)."),
    ParamSpec(:data_x; type = :string, default = nothing, description = "Optional separate data source for regressor matrix X."),
]

_tsest_panel_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:data; type = :string, required = true, description = "Panel data source (.jld2 PanelData, .csv, .tsv, .json, :example, or \$node)."),
    ParamSpec(:dep; type = :string, default = nothing, description = "Dependent variable column name (defaults to first panel variable)."),
    ParamSpec(:indep; type = :array_string, default = nothing, description = "Regressor variable names (defaults to all panel variables other than --dep)."),
    ParamSpec(:id_col; type = :string, default = nothing, description = "Optional panel unit/group identifier column name."),
    ParamSpec(:time_col; type = :string, default = nothing, description = "Optional panel time identifier column name."),
]

_tsest_arima_tail_params(default_method::Symbol, choices::Vector{String})::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:method; type = :symbol, default = default_method, choices = choices, upstream_kwarg = :method, description = "Estimation method."),
    ParamSpec(:include_intercept; type = :bool, default = true, upstream_kwarg = :include_intercept, description = "Include constant intercept term."),
    ParamSpec(:max_iter; type = :int, default = 500, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
]

_tsest_ardl_common_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:ar_order; type = :string, default = "auto", upstream_kwarg = :p, description = "AR lag order ('auto' or integer >= 1)."),
    ParamSpec(:lag_order; type = :string, default = "auto", upstream_kwarg = :q, description = "Distributed lag order ('auto', integer >= 0, or comma-separated ints)."),
    ParamSpec(:max_p; type = :int, default = 4, upstream_kwarg = :max_p, description = "Max AR lag for auto selection."),
    ParamSpec(:max_q; type = :int, default = 4, upstream_kwarg = :max_q, description = "Max regressor lag for auto selection."),
    ParamSpec(:ic; type = :symbol, default = :aic, choices = ["aic", "bic"], upstream_kwarg = :ic, description = "Information criterion for auto lag selection."),
    ParamSpec(:case; type = :int, default = 3, upstream_kwarg = :case, description = "Pesaran-Shin-Smith deterministic case (1..5)."),
]

_tsest_ss_init_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:init_mode; type = :symbol, default = :kappa, choices = ["kappa", "diffuse", "stationary", "explicit"], upstream_kwarg = :init_mode, description = "Kalman state initialization mode."),
    ParamSpec(:kappa; type = :float, default = 1.0e6, upstream_kwarg = :kappa, description = "Diffuse prior variance scale when init_mode=kappa."),
]

const _TSEST_TREND_CHOICES = String["none", "const", "constant", "linear", "trend"]

function _tsest_norm_cointreg_trend(t::Symbol)::Symbol
    t === :none && return :none
    (t === :const || t === :constant) && return :const
    (t === :linear || t === :trend) && return :linear
    return t
end

function _tsest_norm_pmg_trend(t::Symbol)::Symbol
    t === :none && return :none
    (t === :const || t === :constant) && return :constant
    (t === :linear || t === :trend) && return :trend
    return t
end

_tsest_cointreg_tail_params(method_choices::Vector{String})::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:method; type = :symbol, default = :fmols, choices = method_choices, upstream_kwarg = :method, description = "Cointegrating regression estimator."),
    ParamSpec(:trend; type = :symbol, default = :const, choices = _TSEST_TREND_CHOICES, upstream_kwarg = :trend, description = "Deterministic trend specification (none, const/constant, linear/trend)."),
    ParamSpec(:kernel; type = :symbol, default = :bartlett, choices = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], upstream_kwarg = :kernel, description = "HAC kernel for long-run covariance."),
    ParamSpec(:bandwidth; type = :string, default = "andrews", upstream_kwarg = :bandwidth, description = "Bandwidth rule ('andrews', 'nw94', or numeric value)."),
    ParamSpec(:leads; type = :string, default = "auto", upstream_kwarg = :leads, description = "DOLS lead order ('auto' or integer >= 0)."),
    ParamSpec(:lags; type = :string, default = "auto", upstream_kwarg = :lags, description = "DOLS lag order ('auto' or integer >= 0)."),
    ParamSpec(:ic; type = :symbol, default = :aic, choices = ["aic", "bic"], upstream_kwarg = :ic, description = "Information criterion for automatic DOLS lead/lag selection."),
    ParamSpec(:dols_se; type = :symbol, default = :lrv, choices = ["lrv", "robust"], upstream_kwarg = :dols_se, description = "DOLS standard error estimator: lrv or robust."),
]

function _tsest_find_col(col::String, names::Vector{String}, field::String)::Int
    pos = findfirst(==(col), names)
    pos === nothing && _tsest_err(
        "data/missing-column", "Column '$(col)' not found in input data.", 3, field;
        expected = join(names, ", "), got = col,
    )
    return pos
end

function _tsest_load_y_X(
    params::Dict{Symbol,Any},
    ctx::ExecutionContext,
)::Tuple{Vector{Float64},Matrix{Float64},String,Vector{String}}
    dep = params[:dep]
    indep = params[:indep]
    data_x = params[:data_x]
    if data_x !== nothing
        y, yname = load_vector_input(params[:data]; ctx = ctx, col = dep)
        X, xnames = load_matrix_input(data_x; ctx = ctx, cols = indep)
        return (y, X, yname, xnames)
    end
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    dep_idx = dep === nothing ? 1 : _tsest_find_col(dep, names, "dep")
    x_idxs = indep !== nothing ?
        Int[_tsest_find_col(c, names, "indep") for c in indep] :
        Int[j for j in 1:size(mat, 2) if j != dep_idx]
    isempty(x_idxs) && _tsest_err(
        "data/insufficient-columns",
        "Regression requires at least one regressor column besides '$(names[dep_idx])'.", 3, "indep";
        fix_hint = "Supply at least 2 numeric columns in --data or pass --data-x.",
    )
    return (vec(mat[:, dep_idx]), Matrix{Float64}(mat[:, x_idxs]), names[dep_idx], names[x_idxs])
end

function _tsest_resolve_panel_vars(pd::MEM.PanelData, dep, indep)::Tuple{String,Vector{String}}
    avail = String[String(v) for v in pd.varnames]
    isempty(avail) && _tsest_err("data/no-numeric-columns", "PanelData has no variable columns.", 3, "data")
    yname = if dep === nothing
        avail[1]
    else
        dep in avail || _tsest_err(
            "data/missing-column", "Dependent variable '$(dep)' not found in PanelData.", 3, "dep";
            expected = join(avail, ", "), got = dep,
        )
        dep
    end
    xnames = if indep !== nothing
        for c in indep
            c in avail || _tsest_err(
                "data/missing-column", "Regressor '$(c)' not found in PanelData.", 3, "indep";
                expected = join(avail, ", "), got = c,
            )
        end
        String[String(c) for c in indep]
    else
        String[v for v in avail if v != yname]
    end
    isempty(xnames) && _tsest_err(
        "data/insufficient-columns", "Panel estimator requires at least one regressor besides '$(yname)'.", 3, "indep",
    )
    return (yname, xnames)
end

function _tsest_parse_int_or_auto(raw::String, field::String, min_val::Int = 0)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    v = tryparse(Int, s)
    (v === nothing || v < min_val) && _tsest_err(
        "usage/invalid-type",
        "Invalid value '$(raw)' for '$(field)': expected 'auto' or integer >= $(min_val).", 2, field;
        expected = "auto or integer >= $(min_val)", got = raw,
    )
    return v
end

function _tsest_parse_q_spec(raw::String, field::String)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    parts = [strip(p) for p in split(s, ",") if !isempty(strip(p))]
    isempty(parts) && _tsest_err("usage/invalid-type", "Empty '$(field)' specification.", 2, field)
    vals = Int[]
    for tok in parts
        v = tryparse(Int, tok)
        (v === nothing || v < 0) && _tsest_err(
            "usage/invalid-type",
            "Invalid lag entry '$(tok)' in '$(field)': expected 'auto', int >= 0, or comma-separated ints.",
            2, field; got = raw,
        )
        push!(vals, v)
    end
    return length(vals) == 1 ? vals[1] : vals
end

function _tsest_parse_asymmetric(raw::String)
    s = lowercase(strip(raw))
    s == "all" && return :all
    parts = [strip(p) for p in split(s, ",") if !isempty(strip(p))]
    vals = Int[]
    for tok in parts
        v = tryparse(Int, tok)
        (v === nothing || v < 1) && _tsest_err(
            "usage/invalid-type",
            "Invalid asymmetric index '$(tok)': expected 'all' or comma-separated 1-based indices.",
            2, "asymmetric"; got = raw,
        )
        push!(vals, v)
    end
    isempty(vals) && _tsest_err("usage/invalid-type", "Empty 'asymmetric' specification.", 2, "asymmetric")
    return vals
end

function _tsest_parse_bandwidth(raw::String)
    s = lowercase(strip(raw))
    s == "andrews" && return :andrews
    s == "nw94" && return :nw94
    v = tryparse(Float64, s)
    (v === nothing || !isfinite(v) || v < 0.0) && _tsest_err(
        "usage/invalid-type",
        "Invalid bandwidth '$(raw)': expected 'andrews', 'nw94', or non-negative number.", 2, "bandwidth";
        expected = "andrews, nw94, or number >= 0", got = raw,
    )
    return v
end

function _tsest_json_matrix(val, field::String)::Matrix{Float64}
    (val isa AbstractVector && !isempty(val)) || _tsest_err(
        "usage/invalid-type", "State-space spec '$(field)' must be a non-empty 2D JSON array.", 2, "spec.$(field)",
    )
    if !(val[1] isa AbstractVector)
        return reshape(Float64[Float64(x) for x in val], 1, length(val))
    end
    nrows, ncols = length(val), length(val[1])
    ncols >= 1 || _tsest_err("usage/invalid-type", "Empty row in spec.$(field).", 2, "spec.$(field)")
    M = Matrix{Float64}(undef, nrows, ncols)
    for i in 1:nrows
        row = val[i]
        (row isa AbstractVector && length(row) == ncols) || _tsest_err(
            "usage/invalid-type", "Ragged matrix in spec.$(field) at row $(i).", 2, "spec.$(field)",
        )
        for j in 1:ncols
            el = row[j]
            (el isa Real && !(el isa Bool)) || _tsest_err(
                "usage/invalid-type", "Non-numeric entry in spec.$(field)[$(i),$(j)].", 2, "spec.$(field)",
            )
            M[i, j] = Float64(el)
        end
    end
    return M
end

function _tsest_json_vector(val, field::String)::Vector{Float64}
    val isa AbstractVector || _tsest_err(
        "usage/invalid-type", "State-space spec '$(field)' must be a 1D JSON array.", 2, "spec.$(field)",
    )
    out = Vector{Float64}(undef, length(val))
    for (i, el) in enumerate(val)
        (el isa Real && !(el isa Bool)) || _tsest_err(
            "usage/invalid-type", "Non-numeric entry in spec.$(field)[$(i)].", 2, "spec.$(field)",
        )
        out[i] = Float64(el)
    end
    return out
end

function _tsest_load_ss_obs(data::String, cols, ctx::ExecutionContext)::Matrix{Float64}
    trimmed = strip(data)
    if cols === nothing && startswith(trimmed, "[")
        parsed = JSON3.read(trimmed)
        if parsed isa AbstractVector && !isempty(parsed) && !(parsed[1] isa AbstractVector)
            y, _ = load_vector_input(data; ctx = ctx)
            return reshape(y, :, 1)
        end
    end
    Y, _ = load_matrix_input(data; ctx = ctx, cols = cols)
    return Y
end

function _handle_estimate_ar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_ar(y, params[:ar_order];
        method = params[:method], include_intercept = params[:include_intercept], max_iter = params[:max_iter])
end

function _handle_estimate_ma(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_ma(y, params[:ma_order];
        method = params[:method], include_intercept = params[:include_intercept], max_iter = params[:max_iter])
end

function _handle_estimate_arma(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_arma(y, params[:ar_order], params[:ma_order];
        method = params[:method], include_intercept = params[:include_intercept], max_iter = params[:max_iter])
end

function _handle_estimate_arima(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_arima(y, params[:ar_order], params[:diff_order], params[:ma_order];
        method = params[:method], include_intercept = params[:include_intercept], max_iter = params[:max_iter])
end

function _handle_auto_arima(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.auto_arima(y;
        max_p = params[:max_p], max_q = params[:max_q], max_d = params[:max_d],
        criterion = params[:criterion], method = params[:method],
        include_intercept = params[:include_intercept], stepwise = params[:stepwise])
end

function _handle_estimate_sarima(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_sarima(
        y, params[:ar_order], params[:diff_order], params[:ma_order],
        params[:seasonal_ar], params[:seasonal_diff], params[:seasonal_ma], params[:period];
        method = params[:method], include_intercept = params[:include_intercept], max_iter = params[:max_iter],
    )
end

function _handle_auto_sarima(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.auto_sarima(
        y, params[:period];
        d = params[:diff_order], D = params[:seasonal_diff],
        max_p = params[:max_p], max_q = params[:max_q],
        max_P = params[:max_seasonal_p], max_Q = params[:max_seasonal_q],
        criterion = params[:criterion], method = params[:method],
        include_intercept = params[:include_intercept],
    )
end

function _handle_estimate_arfima(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_arfima(y, params[:ar_order], params[:ma_order];
        method = params[:method], d0 = params[:d0], trunc_lag = params[:trunc_lag], max_iter = params[:max_iter])
end

function _handle_estimate_ardl(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X, yname, xnames = _tsest_load_y_X(params, ctx)
    p_val = _tsest_parse_int_or_auto(params[:ar_order], "ar_order", 1)
    q_val = _tsest_parse_q_spec(params[:lag_order], "lag_order")
    return MEM.estimate_ardl(y, X;
        p = p_val, q = q_val, max_p = params[:max_p], max_q = params[:max_q],
        ic = params[:ic], case = params[:case], xnames = xnames, yname = yname,
        collinearity = params[:collinearity])
end

function _handle_estimate_nardl(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X, yname, xnames = _tsest_load_y_X(params, ctx)
    asym_val = _tsest_parse_asymmetric(params[:asymmetric])
    p_val = _tsest_parse_int_or_auto(params[:ar_order], "ar_order", 1)
    q_val = _tsest_parse_q_spec(params[:lag_order], "lag_order")
    return MEM.estimate_nardl(y, X;
        asymmetric = asym_val, p = p_val, q = q_val, max_p = params[:max_p], max_q = params[:max_q],
        ic = params[:ic], case = params[:case], xnames = xnames, yname = yname)
end

function _handle_estimate_midas(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y_lf, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    x_hf, _ = load_vector_input(params[:data_hf]; ctx = ctx, col = params[:col_hf])
    return MEM.estimate_midas(y_lf, x_hf;
        m = params[:freq_ratio], K = params[:midas_lags], weights = params[:weights],
        p_ar = params[:ar_order], poly_degree = params[:poly_degree],
        h = params[:horizon], max_iter = params[:max_iter])
end

function _handle_estimate_statespace(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mh, sp = params[:model_handle], params[:spec]
    if mh === nothing && sp === nothing
        _tsest_err("usage/missing-required",
            "Specify either --model-handle or --spec for estimate.timeseries.statespace.", 2, "spec";
            fix_hint = "Pass --spec '{\"Z\":...,\"H\":...,\"T\":...,\"Q\":...}' or --model-handle <path.jld2>.")
    elseif mh !== nothing && sp !== nothing
        _tsest_err("usage/conflicting-options", "Specify either --model-handle or --spec, not both.", 2, "spec")
    end
    Y = _tsest_load_ss_obs(params[:data], params[:cols], ctx)
    ss = if mh !== nothing
        obj = load_handle(mh; ctx = ctx)
        obj isa MEM.StateSpaceModel || _tsest_err(
            "data/wrong-kind", "Parameter '--model-handle' requires StateSpaceModel, got $(nameof(typeof(obj))).",
            3, "model_handle"; expected = "StateSpaceModel", got = string(nameof(typeof(obj))),
        )
        obj
    else
        sp isa AbstractDict || _tsest_err(
            "usage/invalid-type", "Parameter '--spec' must be a JSON object with Z, H, T (or Tt), Q.", 2, "spec",
        )
        for req in ("Z", "H", "Q")
            haskey(sp, req) || _tsest_err("usage/missing-required", "Missing matrix '$(req)' in --spec.", 2, "spec.$(req)")
        end
        t_raw = haskey(sp, "T") ? sp["T"] : get(sp, "Tt", nothing)
        t_raw === nothing && _tsest_err("usage/missing-required", "Missing matrix 'T' (or 'Tt') in --spec.", 2, "spec.T")
        MEM.StateSpaceModel(
            _tsest_json_matrix(sp["Z"], "Z"),
            _tsest_json_matrix(sp["H"], "H"),
            _tsest_json_matrix(t_raw, "T"),
            _tsest_json_matrix(sp["Q"], "Q");
            d = get(sp, "d", nothing) === nothing ? nothing : _tsest_json_vector(sp["d"], "d"),
            c = get(sp, "c", nothing) === nothing ? nothing : _tsest_json_vector(sp["c"], "c"),
            R = get(sp, "R", nothing) === nothing ? nothing : _tsest_json_matrix(sp["R"], "R"),
            G = get(sp, "G", nothing) === nothing ? nothing : _tsest_json_matrix(sp["G"], "G"),
            a1 = get(sp, "a1", nothing) === nothing ? nothing : _tsest_json_vector(sp["a1"], "a1"),
            P1 = get(sp, "P1", nothing) === nothing ? nothing : _tsest_json_matrix(sp["P1"], "P1"),
            init_mode = params[:init_mode],
            kappa = params[:kappa],
        )
    end
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == size(Y, 1)) ? (; dates = dts) : (;)
    return MEM.estimate_statespace(Y, ss; dkw...)
end

function _handle_estimate_local_level(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    return MEM.estimate_local_level(y; init_mode = params[:init_mode], kappa = params[:kappa], dkw...)
end

function _handle_estimate_local_linear_trend(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    return MEM.estimate_local_linear_trend(y; init_mode = params[:init_mode], kappa = params[:kappa], dkw...)
end

function _handle_estimate_cointreg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X, _, _ = _tsest_load_y_X(params, ctx)
    return MEM.estimate_cointreg(y, X;
        method = params[:method], trend = _tsest_norm_cointreg_trend(params[:trend]), kernel = params[:kernel],
        bandwidth = _tsest_parse_bandwidth(params[:bandwidth]),
        leads = _tsest_parse_int_or_auto(params[:leads], "leads", 0),
        lags = _tsest_parse_int_or_auto(params[:lags], "lags", 0),
        ic = params[:ic], dols_se = params[:dols_se])
end

function _handle_estimate_panel_cointreg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = load_panel_input(params[:data]; ctx = ctx, id_col = params[:id_col], time_col = params[:time_col])
    yname, xnames = _tsest_resolve_panel_vars(pd, params[:dep], params[:indep])
    return MEM.estimate_panel_cointreg(pd, yname, xnames;
        method = params[:method], pooling = params[:pooling], trend = _tsest_norm_cointreg_trend(params[:trend]),
        kernel = params[:kernel], bandwidth = _tsest_parse_bandwidth(params[:bandwidth]),
        leads = _tsest_parse_int_or_auto(params[:leads], "leads", 0),
        lags = _tsest_parse_int_or_auto(params[:lags], "lags", 0),
        ic = params[:ic], dols_se = params[:dols_se])
end

function _handle_estimate_pmg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = load_panel_input(params[:data]; ctx = ctx, id_col = params[:id_col], time_col = params[:time_col])
    yname, xnames = _tsest_resolve_panel_vars(pd, params[:dep], params[:indep])
    xsyms = Symbol[Symbol(x) for x in xnames]
    eff_trend = _tsest_norm_pmg_trend(params[:trend])
    if params[:tol] === nothing
        return MEM.estimate_pmg(pd, Symbol(yname), xsyms...;
            p = params[:ar_order], q = params[:lag_order], method = params[:method],
            trend = eff_trend, max_iter = params[:max_iter])
    end
    return MEM.estimate_pmg(pd, Symbol(yname), xsyms...;
        p = params[:ar_order], q = params[:lag_order], method = params[:method],
        trend = eff_trend, max_iter = params[:max_iter], tol = params[:tol])
end

function _handle_estimate_tvp_reg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X, _, _ = _tsest_load_y_X(params, ctx)
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    if params[:tol] === nothing
        return MEM.estimate_tvp_reg(y, X;
            include_intercept = params[:include_intercept], init_mode = params[:init_mode],
            kappa = params[:kappa], max_iter = params[:max_iter], dkw...)
    end
    return MEM.estimate_tvp_reg(y, X;
        include_intercept = params[:include_intercept], init_mode = params[:init_mode],
        kappa = params[:kappa], max_iter = params[:max_iter], tol = params[:tol], dkw...)
end

function _tsest_reg!(
    id::String,
    handler::Function,
    summary::String,
    params::Vector{ParamSpec},
    upstream_fn::Symbol,
    upstream_kwargs::Vector{Symbol},
    tags::Vector{String};
    accepts_handle::Bool = false,
)::Nothing
    register_op!(OpSpec(
        id, handler;
        pillar = :timeseries, summary = summary, params = params,
        upstream_fn = upstream_fn, upstream_kwargs = upstream_kwargs,
        accepts_handle = accepts_handle, produces_handle = true, supports_plot = true,
        tags = tags,
    ))
    return nothing
end

"""
    register_timeseries_estimate_ops!()

Register all 18 univariate ARIMA/SARIMA/ARFIMA, ARDL/NARDL, MIDAS, state-space,
cointegrating regression, PMG, and TVP regression operations under `:timeseries`.
"""
function register_timeseries_estimate_ops!()::Nothing
    arma_methods = String["css", "mle", "css_mle"]

    _tsest_reg!(
        "estimate.timeseries.ar", _handle_estimate_ar,
        "Estimate an autoregressive AR(p) model via OLS or MLE.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, description = "Autoregressive order p >= 1."),
        ], _tsest_arima_tail_params(:ols, String["ols", "mle"])),
        :estimate_ar, [:method, :include_intercept, :max_iter],
        ["estimate", "timeseries", "ar", "univariate", "arima"],
    )

    _tsest_reg!(
        "estimate.timeseries.ma", _handle_estimate_ma,
        "Estimate a moving-average MA(q) model via CSS, MLE, or CSS-MLE.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:ma_order; type = :int, default = 1, description = "Moving-average order q >= 1."),
        ], _tsest_arima_tail_params(:css_mle, arma_methods)),
        :estimate_ma, [:method, :include_intercept, :max_iter],
        ["estimate", "timeseries", "ma", "univariate", "arima"],
    )

    _tsest_reg!(
        "estimate.timeseries.arma", _handle_estimate_arma,
        "Estimate a stationary ARMA(p, q) model.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, description = "Autoregressive order p >= 0."),
            ParamSpec(:ma_order; type = :int, default = 1, description = "Moving-average order q >= 0."),
        ], _tsest_arima_tail_params(:css_mle, arma_methods)),
        :estimate_arma, [:method, :include_intercept, :max_iter],
        ["estimate", "timeseries", "arma", "univariate", "arima"],
    )

    _tsest_reg!(
        "estimate.timeseries.arima", _handle_estimate_arima,
        "Estimate an integrated ARIMA(p, d, q) model.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, description = "Autoregressive order p >= 0."),
            ParamSpec(:diff_order; type = :int, default = 1, description = "Integration differencing order d >= 0."),
            ParamSpec(:ma_order; type = :int, default = 0, description = "Moving-average order q >= 0."),
        ], _tsest_arima_tail_params(:css_mle, arma_methods)),
        :estimate_arima, [:method, :include_intercept, :max_iter],
        ["estimate", "timeseries", "arima", "univariate"],
    )

    _tsest_reg!(
        "estimate.timeseries.auto-arima", _handle_auto_arima,
        "Automatic ARIMA(p, d, q) order selection and estimation.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:max_p; type = :int, default = 5, upstream_kwarg = :max_p, description = "Maximum AR order."),
            ParamSpec(:max_q; type = :int, default = 5, upstream_kwarg = :max_q, description = "Maximum MA order."),
            ParamSpec(:max_d; type = :int, default = 2, upstream_kwarg = :max_d, description = "Maximum differencing order."),
            ParamSpec(:criterion; type = :symbol, default = :bic, choices = ["aic", "bic"],
                upstream_kwarg = :criterion, description = "Information criterion: aic or bic."),
            ParamSpec(:method; type = :symbol, default = :css_mle, choices = arma_methods,
                upstream_kwarg = :method, description = "ARIMA estimation method."),
            ParamSpec(:include_intercept; type = :bool, default = true,
                upstream_kwarg = :include_intercept, description = "Include constant term."),
            ParamSpec(:stepwise; type = :bool, default = true,
                upstream_kwarg = :stepwise, description = "Use stepwise Hyndman-Khandakar search."),
        ]),
        :auto_arima, [:max_p, :max_q, :max_d, :criterion, :method, :include_intercept, :stepwise],
        ["estimate", "timeseries", "auto-arima", "arima", "selection"],
    )

    _tsest_reg!(
        "estimate.timeseries.sarima", _handle_estimate_sarima,
        "Estimate a seasonal SARIMA(p, d, q)(P, D, Q)_s model.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, description = "Non-seasonal AR order p."),
            ParamSpec(:diff_order; type = :int, default = 0, description = "Non-seasonal differencing order d."),
            ParamSpec(:ma_order; type = :int, default = 0, description = "Non-seasonal MA order q."),
            ParamSpec(:seasonal_ar; type = :int, default = 0, description = "Seasonal AR order P."),
            ParamSpec(:seasonal_diff; type = :int, default = 1, description = "Seasonal differencing order D."),
            ParamSpec(:seasonal_ma; type = :int, default = 0, description = "Seasonal MA order Q."),
            ParamSpec(:period; type = :int, default = 12, description = "Seasonal period s (12 monthly, 4 quarterly)."),
        ], _tsest_arima_tail_params(:css_mle, arma_methods)),
        :estimate_sarima, [:method, :include_intercept, :max_iter],
        ["estimate", "timeseries", "sarima", "seasonal", "arima"],
    )

    _tsest_reg!(
        "estimate.timeseries.auto-sarima", _handle_auto_sarima,
        "Automatic seasonal SARIMA order selection and estimation.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:period; type = :int, default = 12, description = "Seasonal period s (e.g. 4 or 12)."),
            ParamSpec(:diff_order; type = :int, default = nothing, upstream_kwarg = :d, description = "Optional fixed non-seasonal d."),
            ParamSpec(:seasonal_diff; type = :int, default = nothing, upstream_kwarg = :D, description = "Optional fixed seasonal D."),
            ParamSpec(:max_p; type = :int, default = 2, upstream_kwarg = :max_p, description = "Maximum non-seasonal AR order."),
            ParamSpec(:max_q; type = :int, default = 2, upstream_kwarg = :max_q, description = "Maximum non-seasonal MA order."),
            ParamSpec(:max_seasonal_p; type = :int, default = 1, upstream_kwarg = :max_P, description = "Maximum seasonal AR order P."),
            ParamSpec(:max_seasonal_q; type = :int, default = 1, upstream_kwarg = :max_Q, description = "Maximum seasonal MA order Q."),
            ParamSpec(:criterion; type = :symbol, default = :aic, choices = ["aic", "bic"],
                upstream_kwarg = :criterion, description = "Information criterion: aic or bic."),
            ParamSpec(:method; type = :symbol, default = :css_mle, choices = arma_methods,
                upstream_kwarg = :method, description = "Estimation method for final refit."),
            ParamSpec(:include_intercept; type = :bool, default = true,
                upstream_kwarg = :include_intercept, description = "Include constant term."),
        ]),
        :auto_sarima, [:d, :D, :max_p, :max_q, :max_P, :max_Q, :criterion, :method, :include_intercept],
        ["estimate", "timeseries", "auto-sarima", "sarima", "seasonal"],
    )

    _tsest_reg!(
        "estimate.timeseries.arfima", _handle_estimate_arfima,
        "Estimate a fractionally integrated long-memory ARFIMA(p, d, q) model.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 0, description = "AR order p >= 0."),
            ParamSpec(:ma_order; type = :int, default = 0, description = "MA order q >= 0."),
            ParamSpec(:method; type = :symbol, default = :css, choices = ["css", "mle"],
                upstream_kwarg = :method, description = "Estimation method: css or mle."),
            ParamSpec(:d0; type = :float, default = nothing, upstream_kwarg = :d0,
                description = "Optional initial value for fractional differencing parameter d."),
            ParamSpec(:trunc_lag; type = :int, default = 200, upstream_kwarg = :trunc_lag,
                description = "MA(infinity) truncation lag for exact MLE autocovariances."),
            ParamSpec(:max_iter; type = :int, default = 500, upstream_kwarg = :max_iter,
                description = "Maximum optimizer iterations."),
        ]),
        :estimate_arfima, [:method, :d0, :trunc_lag, :max_iter],
        ["estimate", "timeseries", "arfima", "long-memory", "fractional"],
    )

    _tsest_reg!(
        "estimate.timeseries.ardl", _handle_estimate_ardl,
        "Estimate an Autoregressive Distributed Lag ARDL(p, q) model with PSS long-run levels.",
        vcat(_tsest_y_x_params(), _tsest_ardl_common_params(), ParamSpec[
            ParamSpec(:collinearity; type = :symbol, default = :omit, choices = ["omit", "error"],
                upstream_kwarg = :collinearity, description = "Collinear regressor policy: omit or error."),
        ]),
        :estimate_ardl, [:p, :q, :max_p, :max_q, :ic, :case, :xnames, :yname, :collinearity],
        ["estimate", "timeseries", "ardl", "cointegration", "bounds"],
    )

    _tsest_reg!(
        "estimate.timeseries.nardl", _handle_estimate_nardl,
        "Estimate a Nonlinear ARDL (Shin-Yu-Greenwood-Nimmo 2014) asymmetric cointegration model.",
        vcat(_tsest_y_x_params(), ParamSpec[
            ParamSpec(:asymmetric; type = :string, default = "all", upstream_kwarg = :asymmetric,
                description = "Asymmetric regressors ('all' or comma-separated 1-based column indices)."),
        ], _tsest_ardl_common_params()),
        :estimate_nardl, [:asymmetric, :p, :q, :max_p, :max_q, :ic, :case, :xnames, :yname],
        ["estimate", "timeseries", "nardl", "ardl", "asymmetric", "cointegration"],
    )

    _tsest_reg!(
        "estimate.timeseries.midas", _handle_estimate_midas,
        "Estimate a mixed-frequency MIDAS / ADL-MIDAS regression.",
        vcat(_tsest_data_col_params(), ParamSpec[
            ParamSpec(:data_hf; type = :string, required = true, description = "High-frequency indicator X_hf data source."),
            ParamSpec(:col_hf; type = :string, default = nothing, description = "Column name in --data-hf for X_hf."),
            ParamSpec(:freq_ratio; type = :int, required = true, upstream_kwarg = :m,
                description = "High-to-low frequency ratio m (e.g. 3 for monthly-to-quarterly)."),
            ParamSpec(:midas_lags; type = :int, required = true, upstream_kwarg = :K,
                description = "Number of high-frequency lags K >= 1."),
            ParamSpec(:weights; type = :symbol, default = :expalmon,
                choices = ["expalmon", "beta2", "beta3", "almon", "umidas"],
                upstream_kwarg = :weights, description = "MIDAS weighting polynomial scheme."),
            ParamSpec(:ar_order; type = :int, default = 0, upstream_kwarg = :p_ar,
                description = "Autoregressive lags of low-frequency target (ADL-MIDAS)."),
            ParamSpec(:poly_degree; type = :int, default = 2, upstream_kwarg = :poly_degree,
                description = "Polynomial degree when weights=almon."),
            ParamSpec(:horizon; type = :int, default = 1, upstream_kwarg = :h,
                description = "Direct multi-step forecast horizon h >= 1."),
            ParamSpec(:max_iter; type = :int, default = 500, upstream_kwarg = :max_iter,
                description = "Maximum LBFGS iterations per start."),
        ]),
        :estimate_midas, [:m, :K, :weights, :p_ar, :poly_degree, :h, :max_iter],
        ["estimate", "timeseries", "midas", "mixed-frequency"],
    )

    _tsest_reg!(
        "estimate.timeseries.statespace", _handle_estimate_statespace,
        "Filter and smooth a linear-Gaussian state-space model from a handle or JSON matrix spec.",
        vcat(ParamSpec[
            ParamSpec(:data; type = :string, required = true, description = "Observation data source (T x n_obs or univariate)."),
            ParamSpec(:cols; type = :array_string, default = nothing, description = "Optional observation column names."),
            ParamSpec(:model_handle; type = :handle, default = nothing,
                description = "Existing StateSpaceModel handle to filter/smooth against --data."),
            ParamSpec(:spec; type = :json, default = nothing,
                description = "JSON state-space matrices {Z, H, T, Q, [R, d, c, G, a1, P1]}."),
        ], _tsest_ss_init_params()),
        :estimate_statespace, [:init_mode, :kappa, :dates],
        ["estimate", "timeseries", "statespace", "kalman", "smoother"];
        accepts_handle = true,
    )

    _tsest_reg!(
        "estimate.timeseries.local-level", _handle_estimate_local_level,
        "Estimate a local-level (random-walk plus noise) structural state-space model via MLE.",
        vcat(_tsest_data_col_params(), _tsest_ss_init_params()),
        :estimate_local_level, [:init_mode, :kappa, :dates],
        ["estimate", "timeseries", "local-level", "statespace", "kalman"],
    )

    _tsest_reg!(
        "estimate.timeseries.local-linear-trend", _handle_estimate_local_linear_trend,
        "Estimate a local-linear-trend structural state-space model via MLE.",
        vcat(_tsest_data_col_params(), _tsest_ss_init_params()),
        :estimate_local_linear_trend, [:init_mode, :kappa, :dates],
        ["estimate", "timeseries", "local-linear-trend", "statespace", "kalman"],
    )

    _tsest_reg!(
        "estimate.timeseries.cointreg", _handle_estimate_cointreg,
        "Estimate a cointegrating regression via FMOLS, CCR, or DOLS.",
        vcat(_tsest_y_x_params(), _tsest_cointreg_tail_params(String["fmols", "ccr", "dols"])),
        :estimate_cointreg, [:method, :trend, :kernel, :bandwidth, :leads, :lags, :ic, :dols_se],
        ["estimate", "timeseries", "cointreg", "fmols", "ccr", "dols", "cointegration"],
    )

    _tsest_reg!(
        "estimate.timeseries.panel-cointreg", _handle_estimate_panel_cointreg,
        "Estimate a panel cointegrating regression (Pedroni FMOLS / Kao-Chiang-Mark-Sul DOLS).",
        vcat(_tsest_panel_params(), ParamSpec[
            ParamSpec(:pooling; type = :symbol, default = :group, choices = ["group", "pooled"],
                upstream_kwarg = :pooling, description = "Pooling dimension: group (between) or pooled (within)."),
        ], _tsest_cointreg_tail_params(String["fmols", "dols"])),
        :estimate_panel_cointreg, [:method, :pooling, :trend, :kernel, :bandwidth, :leads, :lags, :ic, :dols_se],
        ["estimate", "timeseries", "panel-cointreg", "fmols", "dols", "panel", "cointegration"],
    )

    _tsest_reg!(
        "estimate.timeseries.pmg", _handle_estimate_pmg,
        "Estimate a panel ARDL error-correction model via PMG, MG, or DFE (Pesaran-Shin-Smith).",
        vcat(_tsest_panel_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, upstream_kwarg = :p, description = "Autoregressive order p >= 1."),
            ParamSpec(:lag_order; type = :int, default = 1, upstream_kwarg = :q, description = "Distributed-lag order q >= 0."),
            ParamSpec(:method; type = :symbol, default = :pmg, choices = ["pmg", "mg", "dfe"],
                upstream_kwarg = :method, description = "Panel ARDL estimator: pmg, mg, or dfe."),
            ParamSpec(:trend; type = :symbol, default = :constant, choices = _TSEST_TREND_CHOICES,
                upstream_kwarg = :trend, description = "Deterministic specification (none, constant/const, trend/linear)."),
            ParamSpec(:max_iter; type = :int, default = 100, upstream_kwarg = :max_iter,
                description = "Maximum PMG outer-loop iterations."),
            ParamSpec(:tol; type = :float, default = nothing, upstream_kwarg = :tol,
                description = "Optional convergence tolerance."),
        ]),
        :estimate_pmg, [:p, :q, :method, :trend, :max_iter, :tol],
        ["estimate", "timeseries", "pmg", "mg", "dfe", "panel", "ardl"],
    )

    _tsest_reg!(
        "estimate.timeseries.tvp-reg", _handle_estimate_tvp_reg,
        "Estimate a time-varying-parameter (TVP) state-space regression via MLE and Kalman smoother.",
        vcat(_tsest_y_x_params(), ParamSpec[
            ParamSpec(:include_intercept; type = :bool, default = true, upstream_kwarg = :include_intercept,
                description = "Prepend a time-varying intercept column of ones to X."),
        ], _tsest_ss_init_params(), ParamSpec[
            ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter,
                description = "Maximum L-BFGS iterations."),
            ParamSpec(:tol; type = :float, default = nothing, upstream_kwarg = :tol,
                description = "Optional gradient convergence tolerance."),
        ]),
        :estimate_tvp_reg, [:include_intercept, :init_mode, :kappa, :max_iter, :tol, :dates],
        ["estimate", "timeseries", "tvp-reg", "statespace", "kalman", "time-varying"],
    )

    return nothing
end
