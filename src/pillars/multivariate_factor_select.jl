# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _MVF_FREQ_CHOICES = ["daily", "monthly", "quarterly", "yearly", "mixed", "other"]
const _MVF_KERNEL_CHOICES = ["bartlett", "parzen", "tukey"]

function _mvf_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec
    return ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)
end

function _mvf_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got))
end

function _mvf_ts(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return load_timeseries_input(params[:data]; ctx = ctx, cols = params[:cols], frequency = params[:frequency], date_col = params[:date_col])
end

function _mvf_panel(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return load_panel_input(params[:data]; ctx = ctx, id_col = params[:id_col], time_col = params[:time_col], cols = params[:cols])
end

function _mvf_parse_int_or_auto(raw::String, field::String)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    v = tryparse(Int, s)
    (v !== nothing && v >= 1) && return v
    _mvf_err("usage/invalid-type", "Parameter '$(field)' must be 'auto' or a positive integer; got '$(raw)'.", field; got = raw)
end

function _mvf_resolve_indices(vals::Vector{String}, varnames::Vector{String}, field::String)::Vector{Int}
    n = length(varnames)
    out = Int[]
    for v in vals
        s = strip(v)
        p = tryparse(Int, s)
        if p !== nothing && 1 <= p <= n
            push!(out, p)
        else
            pos = findfirst(==(s), varnames)
            pos === nothing && _mvf_err("data/missing-column", "Variable '$(s)' not found for $(field).", field;
                exit_code = 3, expected = "1..$(n) or " * join(varnames, ", "), got = s)
            push!(out, pos)
        end
    end
    return out
end

function _mvf_parse_factor_blocks(raw)::Union{Nothing,Dict{Symbol,Vector{Int}}}
    raw === nothing && return nothing
    raw isa AbstractDict || _mvf_err("usage/invalid-type", "Parameter '--blocks' must be a JSON object mapping block names to 1-based column index arrays.", "blocks")
    out = Dict{Symbol,Vector{Int}}()
    for (k, v) in pairs(raw)
        v isa AbstractVector || _mvf_err("usage/invalid-type", "Block '$(k)' in '--blocks' must be an integer array.", "blocks")
        out[Symbol(string(k))] = Int[Int(el) for el in v]
    end
    return out
end

function _mvf_parse_int_matrix(raw, field::String)::Union{Nothing,Matrix{Int}}
    raw === nothing && return nothing
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector) ||
        _mvf_err("usage/invalid-type", "Parameter '$(field)' must be a 2D integer JSON array.", field)
    nr, nc = length(raw), length(raw[1])
    mat = Matrix{Int}(undef, nr, nc)
    for i in 1:nr
        row = raw[i]
        (row isa AbstractVector && length(row) == nc) || _mvf_err("usage/invalid-type", "Ragged integer matrix in '$(field)' at row $(i).", field)
        for j in 1:nc
            mat[i, j] = Int(row[j])
        end
    end
    return mat
end

function _mvf_data_params(; required::Bool = true)::Vector{ParamSpec}
    return ParamSpec[
        _mvf_p(:data, :handle; required = required, desc = "Input data (.csv, .tsv, .json, .jld2, :example, or \$node)."),
        _mvf_p(:cols, :array_string; desc = "Optional ordered subset of variable columns."),
        _mvf_p(:frequency, :symbol; default = :quarterly, choices = _MVF_FREQ_CHOICES, desc = "Time-series frequency."),
        _mvf_p(:date_col, :string; desc = "Optional date column name."),
    ]
end

function _mvf_panel_params()::Vector{ParamSpec}
    return ParamSpec[
        _mvf_p(:data, :handle; required = true, desc = "Panel data (.csv, .tsv, .json, .jld2, :example, or \$node)."),
        _mvf_p(:id_col, :string; desc = "Panel entity identifier column."),
        _mvf_p(:time_col, :string; desc = "Panel time period column."),
        _mvf_p(:cols, :array_string; desc = "Optional subset of panel variable columns."),
    ]
end

# --- Factor / GDFM / QFM / FAVAR / Nowcast Handlers ---

function _handle_est_factors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_factors(ts, params[:factors]; standardize = params[:standardize], blocks = _mvf_parse_factor_blocks(params[:blocks]))
end

function _handle_est_dynamic_factors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_dynamic_factors(
        ts, params[:factors], params[:lags];
        method = params[:method], standardize = params[:standardize],
        max_iter = params[:max_iter], tol = params[:tol], diagonal_idio = params[:diagonal_idio],
    )
end

function _handle_est_structural_dfm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    p_val = _mvf_parse_int_or_auto(params[:lags], "lags")
    if params[:handle] !== nothing
        obj = load_handle(params[:handle]; ctx = ctx)
        obj isa MEM.GeneralizedDynamicFactorModel || _mvf_err(
            "spec/wrong-handle-type", "Expected GeneralizedDynamicFactorModel handle, got $(nameof(typeof(obj))).", "handle";
            exit_code = 4, expected = "GeneralizedDynamicFactorModel", got = string(nameof(typeof(obj))),
        )
        return MEM.estimate_structural_dfm(
            obj;
            identification = params[:identification], p = p_val, p_max = params[:max_lags],
            check_stability = params[:check_stability], H = params[:horizons], r = params[:static_factors],
            method = params[:method], n_perm = params[:n_perm], order = params[:order], units = params[:units],
            max_draws = params[:max_draws], target_vars = params[:target_vars], standardize = params[:standardize],
            shock_names = params[:shock_names], rng = ctx.rng,
        )
    end
    params[:data] === nothing && _mvf_err("usage/missing-required", "Specify --data or --handle for estimate.multivariate.structural-dfm.", "data")
    ts = _mvf_ts(params, ctx)
    q_val = _mvf_parse_int_or_auto(params[:dynamic_factors], "dynamic_factors")
    if q_val isa Symbol
        return MEM.estimate_structural_dfm(
            ts.data, q_val;
            q_method = params[:q_method], q_max = params[:q_max], r = params[:static_factors], p = p_val,
            standardize = params[:standardize], bandwidth = params[:bandwidth], kernel = params[:kernel],
            identification = params[:identification], p_max = params[:max_lags],
            check_stability = params[:check_stability], H = params[:horizons], method = params[:method],
            n_perm = params[:n_perm], order = params[:order], units = params[:units], max_draws = params[:max_draws],
            target_vars = params[:target_vars], varnames = ts.varnames, shock_names = params[:shock_names], rng = ctx.rng,
        )
    end
    return MEM.estimate_structural_dfm(
        ts.data, q_val;
        identification = params[:identification], p = p_val, p_max = params[:max_lags],
        check_stability = params[:check_stability], H = params[:horizons], r = params[:static_factors],
        method = params[:method], n_perm = params[:n_perm], order = params[:order], units = params[:units],
        max_draws = params[:max_draws], target_vars = params[:target_vars], standardize = params[:standardize],
        bandwidth = params[:bandwidth], kernel = params[:kernel], varnames = ts.varnames,
        shock_names = params[:shock_names], rng = ctx.rng,
    )
end

function _handle_est_gdfm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_gdfm(
        ts, params[:dynamic_factors];
        standardize = params[:standardize], bandwidth = params[:bandwidth], kernel = params[:kernel],
        r = params[:static_factors], allow_missing = params[:allow_missing],
        em_max_iter = params[:em_max_iter], em_tol = params[:em_tol], n_lags_proj = params[:n_lags_proj],
    )
end

function _handle_est_gdfm_fhlz(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_gdfm_fhlz(
        ts, params[:dynamic_factors];
        bandwidth = params[:bandwidth], kernel = params[:kernel], p_max = params[:max_lags],
        lag_criterion = params[:lag_criterion], n_perm = params[:n_perm], irf_horizon = params[:irf_horizon],
        standardize = params[:standardize], allow_missing = params[:allow_missing],
        em_max_iter = params[:em_max_iter], em_tol = params[:em_tol], rng = ctx.rng,
    )
end

function _handle_est_gdfm_i1(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_gdfm_i1(
        ts, params[:dynamic_factors];
        p_max = params[:max_lags], n_perm = params[:n_perm], bandwidth = params[:bandwidth],
        kernel = params[:kernel], trend = params[:trend], irf_horizon = params[:irf_horizon],
        identification = params[:identification], n_permanent = params[:n_permanent], order = params[:order],
        target_vars = params[:target_vars], max_draws = params[:max_draws],
        lag_criterion = params[:lag_criterion], standardize = params[:standardize],
        shock_names = params[:shock_names], rng = ctx.rng,
    )
end

function _handle_est_tv_gdfm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_tv_gdfm(
        ts.data, params[:dynamic_factors];
        time_bandwidth = params[:time_bandwidth], lag_bandwidth = params[:lag_bandwidth],
        time_kernel = params[:time_kernel], lag_kernel = params[:lag_kernel],
        n_grid = params[:n_grid], standardize = params[:standardize], varnames = ts.varnames,
    )
end

function _handle_est_qfm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    r_val = _mvf_parse_int_or_auto(params[:factors], "factors")
    if params[:taus] !== nothing
        return MEM.estimate_qfm(
            ts, r_val, params[:taus];
            standardize = params[:standardize], robust_scale = params[:robust_scale], init = params[:init],
            n_starts = params[:n_starts], max_iter = params[:max_iter], tol = params[:tol],
            method = params[:method], kernel = params[:kernel], cov_type = params[:cov_type],
            n_boot = params[:n_boot], rng = ctx.rng,
        )
    elseif r_val isa Symbol
        rmax = params[:max_factors] === nothing ? min(10, max(1, min(size(ts.data)...) - 1)) : params[:max_factors]
        return MEM.estimate_qfm(
            ts, r_val, params[:tau];
            r_max = rmax, criterion = params[:criterion],
            standardize = params[:standardize], robust_scale = params[:robust_scale], init = params[:init],
            n_starts = params[:n_starts], max_iter = params[:max_iter], tol = params[:tol],
            method = params[:method], kernel = params[:kernel], cov_type = params[:cov_type],
            n_boot = params[:n_boot], rng = ctx.rng,
        )
    end
    return MEM.estimate_qfm(
        ts, r_val, params[:tau];
        standardize = params[:standardize], robust_scale = params[:robust_scale], init = params[:init],
        n_starts = params[:n_starts], max_iter = params[:max_iter], tol = params[:tol],
        method = params[:method], kernel = params[:kernel], cov_type = params[:cov_type],
        n_boot = params[:n_boot], rng = ctx.rng,
    )
end

function _handle_est_panel_qfm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _mvf_panel(params, ctx)
    r_val = _mvf_parse_int_or_auto(params[:factors], "factors")
    return MEM.estimate_panel_qfm(pd, params[:dep_var], params[:regressors], r_val, params[:tau])
end

function _handle_est_favar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    if params[:key_data] !== nothing
        Y_key, _ = load_matrix_input(params[:key_data]; ctx = ctx, cols = params[:key_vars])
        return MEM.estimate_favar(
            ts.data, Y_key, params[:factors], params[:lags];
            method = params[:method], panel_varnames = ts.varnames, slow_indices = params[:slow_indices],
            n_draws = params[:n_draws], burnin = params[:burnin], rng = ctx.rng,
        )
    end
    k_idxs = params[:key_vars] === nothing ? Int[size(ts.data, 2)] : _mvf_resolve_indices(params[:key_vars], ts.varnames, "key_vars")
    return MEM.estimate_favar(
        ts.data, k_idxs, params[:factors], params[:lags];
        method = params[:method], panel_varnames = ts.varnames, slow_indices = params[:slow_indices],
        n_draws = params[:n_draws], burnin = params[:burnin], rng = ctx.rng,
    )
end

function _handle_est_qfavar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    if params[:key_data] !== nothing
        Y_key, knames = load_matrix_input(params[:key_data]; ctx = ctx, cols = params[:key_vars])
        return MEM.estimate_qfavar(
            ts.data, Y_key, params[:factors], params[:lags], params[:taus];
            method = params[:method], standardize = params[:standardize],
            panel_varnames = ts.varnames, key_names = knames, cov_type = params[:cov_type],
            vb_maxiter = params[:vb_maxiter], vb_tol = params[:vb_tol], n_draws = params[:n_draws], rng = ctx.rng,
        )
    end
    k_idxs = params[:key_vars] === nothing ? Int[size(ts.data, 2)] : _mvf_resolve_indices(params[:key_vars], ts.varnames, "key_vars")
    knames = String[ts.varnames[i] for i in k_idxs]
    return MEM.estimate_qfavar(
        ts.data, k_idxs, params[:factors], params[:lags], params[:taus];
        method = params[:method], standardize = params[:standardize],
        panel_varnames = ts.varnames, key_names = knames, cov_type = params[:cov_type],
        vb_maxiter = params[:vb_maxiter], vb_tol = params[:vb_tol], n_draws = params[:n_draws], rng = ctx.rng,
    )
end

function _handle_est_nowcast_dfm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_nowcast_dfm(
        ts, params[:n_monthly], params[:n_quarterly];
        r = params[:factors], p = params[:lags], idio = params[:idio],
        blocks = _mvf_parse_int_matrix(params[:blocks], "blocks"),
        max_iter = params[:max_iter], tol = params[:tol],
    )
end

function _handle_est_nowcast_bvar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_nowcast_bvar(
        ts, params[:n_monthly], params[:n_quarterly];
        lags = params[:lags], tol = params[:tol], max_iter = params[:max_iter],
        lambda0 = params[:lambda0], theta0 = params[:theta0], miu0 = params[:miu0],
        alpha0 = params[:alpha0], prior = params[:prior], theta_cross0 = params[:theta_cross0],
    )
end

function _handle_est_nowcast_bridge(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.estimate_nowcast_bridge(
        ts, params[:n_monthly], params[:n_quarterly];
        lagM = params[:lag_monthly], lagQ = params[:lag_quarterly], lagY = params[:lag_target],
    )
end

# --- Selection Handlers ---

function _handle_sel_lag_order(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    p_opt = MEM.select_lag_order(ts.data, params[:max_lags]; criterion = params[:criterion])
    return (optimal_lags = p_opt, max_lags = params[:max_lags], criterion = string(params[:criterion]))
end

function _handle_sel_vecm_rank(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    r_opt = MEM.select_vecm_rank(
        ts.data, params[:lags];
        criterion = params[:criterion], significance = params[:significance], deterministic = params[:deterministic],
    )
    return (rank = r_opt, lags = params[:lags], criterion = string(params[:criterion]),
        significance = params[:significance], deterministic = string(params[:deterministic]))
end

function _mvf_cell_float(x)::Float64
    x isa Real && return Float64(x)
    v = tryparse(Float64, strip(string(x)))
    return v === nothing ? NaN : v
end

function _handle_sel_pvar_lags(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _mvf_panel(params, ctx)
    sel = MEM.select_pvar_lags(pd, params[:max_lags]; dependent_vars = params[:dependent_vars])
    tbl = sel.table
    nr = size(tbl, 1)
    rows_view = (
        name = "criteria",
        columns = (
            lags = Int[Int(round(_mvf_cell_float(tbl[i, 1]))) for i in 1:nr],
            bic = Float64[_mvf_cell_float(tbl[i, 2]) for i in 1:nr],
            aic = Float64[_mvf_cell_float(tbl[i, 3]) for i in 1:nr],
            hqic = Float64[_mvf_cell_float(tbl[i, 4]) for i in 1:nr],
        ),
    )
    best_view = (
        name = "summary",
        columns = (best_bic = [sel.best_bic], best_aic = [sel.best_aic], best_hqic = [sel.best_hqic]),
    )
    return [rows_view, best_view]
end

function _handle_sel_factors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    res = MEM.select_factors(ts, params[:max_factors]; method = params[:method], standardize = params[:standardize])
    if res isa NamedTuple && haskey(res, :IC1) && haskey(res, :r_IC1)
        k = length(res.IC1)
        return [
            (name = "criteria", columns = (factors = collect(1:k), ic1 = collect(Float64, res.IC1), ic2 = collect(Float64, res.IC2), ic3 = collect(Float64, res.IC3))),
            (name = "summary", columns = (r_ic1 = [res.r_IC1], r_ic2 = [res.r_IC2], r_ic3 = [res.r_IC3])),
        ]
    end
    return res
end

function _handle_sel_dynamic_factors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    res = MEM.select_dynamic_factors(ts, params[:max_factors], params[:max_lags]; standardize = params[:standardize], method = params[:method])
    nr, nc = size(res.AIC)
    r_col, p_col, aic_col, bic_col = Int[], Int[], Float64[], Float64[]
    for r in 1:nr, p in 1:nc
        push!(r_col, r); push!(p_col, p); push!(aic_col, Float64(res.AIC[r, p])); push!(bic_col, Float64(res.BIC[r, p]))
    end
    return [
        (name = "grid", columns = (factors = r_col, lags = p_col, aic = aic_col, bic = bic_col)),
        (name = "summary", columns = (r_aic = [res.r_AIC], p_aic = [res.p_AIC], r_bic = [res.r_BIC], p_bic = [res.p_BIC])),
    ]
end

function _handle_sel_gdfm_factors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    max_q = params[:max_factors] === nothing ? min(8, max(1, size(ts.data, 2) - 2)) : params[:max_factors]
    return MEM.select_gdfm_factors(ts, max_q; method = params[:method])
end

function _handle_sel_qfm_factors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mvf_ts(params, ctx)
    return MEM.select_qfm_factors(
        ts, params[:max_factors], params[:tau];
        method = params[:method], threshold_scale = params[:threshold_scale], warn_boundary = params[:warn_boundary],
    )
end

# --- Registration ---

function _mvf_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Symbol, ukws::Vector{Symbol}, tags::Vector{String}; produces::Bool = true, plot::Bool = true)
    register_op!(OpSpec(id, handler; pillar = :multivariate, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = true, produces_handle = produces, supports_plot = plot, tags = tags))
    return nothing
end

"""
    register_multivariate_factor_select_ops!()

Register Factor, DFM, Structural DFM, GDFM, QFM, FAVAR, QFAVAR, Nowcasting, and
multivariate order/rank/factor selection operations under `:multivariate`.
"""
function register_multivariate_factor_select_ops!()::Nothing
    _mvf_reg!("estimate.multivariate.factors", _handle_est_factors,
        "Estimate a static approximate factor model by Principal Components.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:factors, :int; default = 2, desc = "Number of static factors r >= 1."),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize columns before PCA.", uk = :standardize),
            _mvf_p(:blocks, :json; desc = "Optional named block index map JSON.", uk = :blocks),
        ]),
        :estimate_factors, [:standardize, :blocks], ["factors", "pca", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.dynamic-factors", _handle_est_dynamic_factors,
        "Estimate a Dynamic Factor Model (DFM) by two-step PCA or Kalman EM.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:factors, :int; default = 2, desc = "Number of factors r >= 1."),
            _mvf_p(:lags, :int; default = 1, desc = "Factor VAR lag order p >= 1."),
            _mvf_p(:method, :symbol; default = :two_step, choices = ["two_step", "em"], desc = "Estimation algorithm.", uk = :method),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize columns.", uk = :standardize),
            _mvf_p(:max_iter, :int; default = 100, desc = "Maximum EM iterations.", uk = :max_iter),
            _mvf_p(:tol, :float; default = 1e-6, desc = "EM convergence tolerance.", uk = :tol),
            _mvf_p(:diagonal_idio, :bool; default = true, desc = "Diagonal idiosyncratic covariance.", uk = :diagonal_idio),
        ]),
        :estimate_dynamic_factors, [:method, :standardize, :max_iter, :tol, :diagonal_idio], ["dfm", "dynamic-factors", "kalman", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.structural-dfm", _handle_est_structural_dfm,
        "Estimate a Structural Dynamic Factor Model (FGLR / FHLZ) with structural identification.",
        vcat(ParamSpec[_mvf_p(:handle, :handle; desc = "Optional GeneralizedDynamicFactorModel handle.")], _mvf_data_params(; required = false), ParamSpec[
            _mvf_p(:dynamic_factors, :string; default = "2", desc = "Dynamic factor count q or 'auto'."),
            _mvf_p(:q_method, :symbol; default = :hallin_liska, choices = ["hallin_liska", "bai_ng", "amengual_watson"], desc = "Dynamic factor selection criterion when dynamic_factors='auto'.", uk = :q_method),
            _mvf_p(:q_max, :int; default = 8, desc = "Max q when dynamic_factors='auto'.", uk = :q_max),
            _mvf_p(:identification, :symbol; default = :cholesky, desc = "Structural identification scheme.", uk = :identification),
            _mvf_p(:lags, :string; default = "auto", desc = "Factor VAR lag order ('auto' or integer).", uk = :p),
            _mvf_p(:max_lags, :int; desc = "Maximum lag order when lags='auto'.", uk = :p_max),
            _mvf_p(:check_stability, :bool; default = true, desc = "Check factor VAR stability.", uk = :check_stability),
            _mvf_p(:horizons, :int; default = 40, desc = "Stored structural IRF horizon.", uk = :H),
            _mvf_p(:static_factors, :int; default = 0, desc = "Static factor dimension r (0 = auto).", uk = :r),
            _mvf_p(:method, :symbol; default = :fglr, choices = ["fglr", "fhlz"], desc = "One-sided filter method.", uk = :method),
            _mvf_p(:n_perm, :int; default = 30, desc = "Block permutations for FHLZ.", uk = :n_perm),
            _mvf_p(:order, :array_int; desc = "Variable ordering indices.", uk = :order),
            _mvf_p(:units, :symbol; default = :raw, choices = ["raw", "standardized"], desc = "Panel IRF units.", uk = :units),
            _mvf_p(:max_draws, :int; default = 1000, desc = "Max rotation draws.", uk = :max_draws),
            _mvf_p(:target_vars, :array_string; desc = "Target variables for identification.", uk = :target_vars),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize panel.", uk = :standardize),
            _mvf_p(:bandwidth, :int; default = 0, desc = "Spectral lag window bandwidth.", uk = :bandwidth),
            _mvf_p(:kernel, :symbol; default = :bartlett, choices = _MVF_KERNEL_CHOICES, desc = "Spectral kernel.", uk = :kernel),
            _mvf_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ]),
        :estimate_structural_dfm, [:q_method, :q_max, :identification, :p, :p_max, :check_stability, :H, :r, :method, :n_perm,
            :order, :units, :max_draws, :target_vars, :standardize, :bandwidth, :kernel, :shock_names, :rng],
        ["structural-dfm", "sdfm", "dfm", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.gdfm", _handle_est_gdfm,
        "Estimate a Generalized Dynamic Factor Model (Forni-Hallin-Lippi-Reichlin 2000).",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:dynamic_factors, :int; default = 2, desc = "Number of dynamic factors q >= 1."),
            _mvf_p(:static_factors, :int; default = 0, desc = "Optional static dimension r (0 = auto).", uk = :r),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize panel.", uk = :standardize),
            _mvf_p(:bandwidth, :int; default = 0, desc = "Spectral lag window bandwidth (0 = auto).", uk = :bandwidth),
            _mvf_p(:kernel, :symbol; default = :bartlett, choices = _MVF_KERNEL_CHOICES, desc = "Spectral kernel.", uk = :kernel),
            _mvf_p(:allow_missing, :bool; default = false, desc = "Handle ragged/missing observations via EM.", uk = :allow_missing),
            _mvf_p(:em_max_iter, :int; default = 50, desc = "Max EM imputation iterations.", uk = :em_max_iter),
            _mvf_p(:em_tol, :float; default = 1e-4, desc = "EM imputation tolerance.", uk = :em_tol),
            _mvf_p(:n_lags_proj, :int; default = 0, desc = "One-sided projection lag truncation.", uk = :n_lags_proj),
        ]),
        :estimate_gdfm, [:r, :standardize, :bandwidth, :kernel, :allow_missing, :em_max_iter, :em_tol, :n_lags_proj],
        ["gdfm", "spectral", "factors", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.gdfm-fhlz", _handle_est_gdfm_fhlz,
        "Estimate a one-sided FHLZ (2015/2017) Generalized Dynamic Factor Model.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:dynamic_factors, :int; default = 2, desc = "Number of dynamic factors q >= 1."),
            _mvf_p(:bandwidth, :int; default = 0, desc = "Spectral bandwidth (0 = auto).", uk = :bandwidth),
            _mvf_p(:kernel, :symbol; default = :bartlett, choices = _MVF_KERNEL_CHOICES, desc = "Spectral kernel.", uk = :kernel),
            _mvf_p(:max_lags, :int; default = 5, desc = "Maximum block-VAR lag order.", uk = :p_max),
            _mvf_p(:lag_criterion, :symbol; default = :bic, choices = ["bic", "aic"], desc = "Block-VAR lag criterion.", uk = :lag_criterion),
            _mvf_p(:n_perm, :int; default = 30, desc = "Cross-sectional block permutations.", uk = :n_perm),
            _mvf_p(:irf_horizon, :int; default = 40, desc = "Stored IRF horizon.", uk = :irf_horizon),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize panel.", uk = :standardize),
            _mvf_p(:allow_missing, :bool; default = false, desc = "Allow missing values via EM.", uk = :allow_missing),
            _mvf_p(:em_max_iter, :int; default = 50, desc = "Max EM iterations.", uk = :em_max_iter),
            _mvf_p(:em_tol, :float; default = 1e-4, desc = "EM tolerance.", uk = :em_tol),
        ]),
        :estimate_gdfm_fhlz, [:bandwidth, :kernel, :p_max, :lag_criterion, :n_perm, :irf_horizon, :standardize, :allow_missing, :em_max_iter, :em_tol, :rng],
        ["gdfm-fhlz", "fhlz", "gdfm", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.gdfm-i1", _handle_est_gdfm_i1,
        "Estimate a cointegrated I(1) Generalized Dynamic Factor Model (Barigozzi-Lippi-Luciani).",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:dynamic_factors, :int; default = 2, desc = "Number of dynamic factors q >= 1."),
            _mvf_p(:max_lags, :int; default = 4, desc = "Maximum block lag order.", uk = :p_max),
            _mvf_p(:n_perm, :int; default = 25, desc = "Cross-sectional permutations.", uk = :n_perm),
            _mvf_p(:bandwidth, :int; default = 0, desc = "Spectral bandwidth.", uk = :bandwidth),
            _mvf_p(:kernel, :symbol; default = :bartlett, choices = _MVF_KERNEL_CHOICES, desc = "Spectral kernel.", uk = :kernel),
            _mvf_p(:trend, :symbol; default = :constant, choices = ["none", "constant", "linear"], desc = "Deterministic trend.", uk = :trend),
            _mvf_p(:irf_horizon, :int; default = 40, desc = "Stored IRF horizon.", uk = :irf_horizon),
            _mvf_p(:identification, :symbol; default = :permanent_transitory, desc = "Identification scheme.", uk = :identification),
            _mvf_p(:n_permanent, :int; desc = "Number of permanent common shocks.", uk = :n_permanent),
            _mvf_p(:order, :array_int; desc = "Variable ordering.", uk = :order),
            _mvf_p(:target_vars, :array_string; desc = "Target variables.", uk = :target_vars),
            _mvf_p(:max_draws, :int; default = 1000, desc = "Max rotation draws.", uk = :max_draws),
            _mvf_p(:lag_criterion, :symbol; default = :bic, choices = ["bic", "aic"], desc = "Lag criterion.", uk = :lag_criterion),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize panel.", uk = :standardize),
            _mvf_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ]),
        :estimate_gdfm_i1, [:p_max, :n_perm, :bandwidth, :kernel, :trend, :irf_horizon, :identification, :n_permanent,
            :order, :target_vars, :max_draws, :lag_criterion, :standardize, :shock_names, :rng],
        ["gdfm-i1", "cointegration", "gdfm", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.tv-gdfm", _handle_est_tv_gdfm,
        "Estimate a locally stationary Time-Varying Generalized Dynamic Factor Model.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:dynamic_factors, :int; default = 2, desc = "Number of dynamic factors q >= 1."),
            _mvf_p(:time_bandwidth, :float; default = 0.0, desc = "Time-domain kernel bandwidth (0 = auto).", uk = :time_bandwidth),
            _mvf_p(:lag_bandwidth, :int; default = 0, desc = "Lag spectral bandwidth (0 = auto).", uk = :lag_bandwidth),
            _mvf_p(:time_kernel, :symbol; default = :epanechnikov, choices = ["epanechnikov", "gaussian", "uniform"], desc = "Time smoothing kernel.", uk = :time_kernel),
            _mvf_p(:lag_kernel, :symbol; default = :bartlett, choices = _MVF_KERNEL_CHOICES, desc = "Lag spectral kernel.", uk = :lag_kernel),
            _mvf_p(:n_grid, :int; default = 25, desc = "Number of local time grid points.", uk = :n_grid),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize panel.", uk = :standardize),
        ]),
        :estimate_tv_gdfm, [:time_bandwidth, :lag_bandwidth, :time_kernel, :lag_kernel, :n_grid, :standardize],
        ["tv-gdfm", "time-varying", "gdfm", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.qfm", _handle_est_qfm,
        "Estimate a Quantile Factor Model (single tau or multi-quantile QuantileFactorGrid).",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:factors, :string; default = "2", desc = "Factor count r or 'auto'."),
            _mvf_p(:tau, :float; default = 0.5, desc = "Single quantile level in (0, 1)."),
            _mvf_p(:taus, :array_float; desc = "Optional vector of quantile levels to estimate a QuantileFactorGrid."),
            _mvf_p(:max_factors, :int; desc = "Maximum factors r_max when factors='auto'.", uk = :r_max),
            _mvf_p(:criterion, :symbol; default = :rank, choices = ["rank", "ic1", "ic2", "ic3"], desc = "Auto-rank criterion.", uk = :criterion),
            _mvf_p(:standardize, :bool; default = false, desc = "Standardize panel.", uk = :standardize),
            _mvf_p(:robust_scale, :bool; default = true, desc = "Use robust IQR scaling.", uk = :robust_scale),
            _mvf_p(:init, :symbol; default = :pca, choices = ["pca", "quantile_svd", "random"], desc = "Initialization scheme.", uk = :init),
            _mvf_p(:n_starts, :int; default = 3, desc = "Multi-start initializations.", uk = :n_starts),
            _mvf_p(:max_iter, :int; default = 200, desc = "Max iterative QR iterations.", uk = :max_iter),
            _mvf_p(:tol, :float; default = 1e-7, desc = "Convergence tolerance.", uk = :tol),
            _mvf_p(:method, :symbol; default = :iqr, choices = ["iqr", "smoothed_iqr"], desc = "QFM estimation method.", uk = :method),
            _mvf_p(:kernel, :symbol; default = :gaussian, choices = ["gaussian", "logistic", "epanechnikov"], desc = "Smoothing kernel.", uk = :kernel),
            _mvf_p(:cov_type, :symbol; default = :none, choices = ["none", "asymptotic", "bootstrap"], desc = "SE estimator.", uk = :cov_type),
            _mvf_p(:n_boot, :int; default = 100, desc = "Bootstrap draws.", uk = :n_boot),
        ]),
        :estimate_qfm, [:r_max, :criterion, :standardize, :robust_scale, :init, :n_starts, :max_iter, :tol, :method, :kernel, :cov_type, :n_boot, :rng],
        ["qfm", "quantile", "factors", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.panel-qfm", _handle_est_panel_qfm,
        "Estimate a Panel Quantile Factor Model with interactive fixed effects.",
        vcat(_mvf_panel_params(), ParamSpec[
            _mvf_p(:dep_var, :string; required = true, desc = "Dependent variable name in panel."),
            _mvf_p(:regressors, :array_string; required = true, desc = "Regressor variable names in panel."),
            _mvf_p(:factors, :string; default = "1", desc = "Interactive factor count r or 'auto'."),
            _mvf_p(:tau, :float; default = 0.5, desc = "Quantile level in (0, 1)."),
        ]),
        :estimate_panel_qfm, Symbol[], ["panel-qfm", "quantile", "panel", "factors", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.favar", _handle_est_favar,
        "Estimate a Factor-Augmented VAR (Bernanke-Boivin-Eliasz 2005).",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:key_data, :handle; desc = "Optional external key-variable matrix input."),
            _mvf_p(:key_vars, :array_string; desc = "Key variable names or 1-based column indices (default last column)."),
            _mvf_p(:factors, :int; default = 2, desc = "Number of latent factors r >= 1."),
            _mvf_p(:lags, :int; default = 2, desc = "VAR lag order p >= 1."),
            _mvf_p(:method, :symbol; default = :two_step, choices = ["two_step", "bayesian"], desc = "Estimation method.", uk = :method),
            _mvf_p(:slow_indices, :array_int; desc = "Optional 1-based slow-moving variable indices for two-step factor rotation.", uk = :slow_indices),
            _mvf_p(:n_draws, :int; default = 5000, desc = "Posterior draws for Bayesian FAVAR.", uk = :n_draws),
            _mvf_p(:burnin, :int; default = 1000, desc = "Burn-in draws for Bayesian FAVAR.", uk = :burnin),
        ]),
        :estimate_favar, [:method, :slow_indices, :n_draws, :burnin, :rng], ["favar", "factors", "var", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.qfavar", _handle_est_qfavar,
        "Estimate a Quantile Factor-Augmented VAR (two-step or Variational Bayes).",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:key_data, :handle; desc = "Optional external key-variable matrix input."),
            _mvf_p(:key_vars, :array_string; desc = "Key variable names or 1-based column indices (default last column)."),
            _mvf_p(:factors, :int; default = 2, desc = "Number of latent quantile factors r >= 1."),
            _mvf_p(:lags, :int; default = 2, desc = "VAR lag order p >= 1."),
            _mvf_p(:taus, :array_float; default = [0.10, 0.50, 0.90], desc = "Quantile levels in (0, 1)."),
            _mvf_p(:method, :symbol; default = :two_step, choices = ["two_step", "vb"], desc = "Estimation method.", uk = :method),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize panel.", uk = :standardize),
            _mvf_p(:cov_type, :symbol; default = :none, choices = ["none", "asymptotic", "bootstrap"], desc = "Covariance estimator.", uk = :cov_type),
            _mvf_p(:vb_maxiter, :int; default = 100, desc = "Max Variational Bayes iterations.", uk = :vb_maxiter),
            _mvf_p(:vb_tol, :float; default = 1e-4, desc = "Variational Bayes tolerance.", uk = :vb_tol),
            _mvf_p(:n_draws, :int; default = 200, desc = "Posterior draws for VB QFAVAR.", uk = :n_draws),
        ]),
        :estimate_qfavar, [:method, :standardize, :cov_type, :vb_maxiter, :vb_tol, :n_draws, :rng],
        ["qfavar", "quantile", "favar", "multivariate", "estimate"])

    _mvf_reg!("estimate.multivariate.nowcast-dfm", _handle_est_nowcast_dfm,
        "Estimate a Bańbura-Modugno mixed-frequency Nowcasting DFM via Kalman EM.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:n_monthly, :int; required = true, desc = "Number of leading monthly indicator columns nM."),
            _mvf_p(:n_quarterly, :int; required = true, desc = "Number of trailing quarterly target columns nQ."),
            _mvf_p(:factors, :int; default = 2, desc = "Number of dynamic factors r.", uk = :r),
            _mvf_p(:lags, :int; default = 1, desc = "Factor VAR lag order p.", uk = :p),
            _mvf_p(:idio, :symbol; default = :ar1, choices = ["ar1", "iid"], desc = "Idiosyncratic dynamics.", uk = :idio),
            _mvf_p(:blocks, :json; desc = "Optional 2D binary block-loading matrix.", uk = :blocks),
            _mvf_p(:max_iter, :int; default = 100, desc = "Maximum EM iterations.", uk = :max_iter),
            _mvf_p(:tol, :float; desc = "EM convergence tolerance.", uk = :tol),
        ]),
        :estimate_nowcast_dfm, [:r, :p, :idio, :blocks, :max_iter, :tol], ["nowcast", "nowcast-dfm", "dfm", "multivariate", "estimate"]; plot = false)

    _mvf_reg!("estimate.multivariate.nowcast-bvar", _handle_est_nowcast_bvar,
        "Estimate a mixed-frequency Nowcasting Bayesian VAR.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:n_monthly, :int; required = true, desc = "Number of leading monthly columns nM."),
            _mvf_p(:n_quarterly, :int; required = true, desc = "Number of trailing quarterly columns nQ."),
            _mvf_p(:lags, :int; default = 5, desc = "Monthly VAR lag order.", uk = :lags),
            _mvf_p(:tol, :float; desc = "Convergence tolerance.", uk = :tol),
            _mvf_p(:max_iter, :int; desc = "Maximum EM iterations.", uk = :max_iter),
            _mvf_p(:lambda0, :float; default = 0.2, desc = "Overall tightness hyperparameter.", uk = :lambda0),
            _mvf_p(:theta0, :float; default = 1.0, desc = "Sum-of-coefficients hyperparameter.", uk = :theta0),
            _mvf_p(:miu0, :float; default = 1.0, desc = "Co-persistence hyperparameter.", uk = :miu0),
            _mvf_p(:alpha0, :float; default = 2.0, desc = "Lag decay hyperparameter.", uk = :alpha0),
            _mvf_p(:prior, :symbol; default = :conjugate, choices = ["conjugate", "litterman"], desc = "Prior family.", uk = :prior),
            _mvf_p(:theta_cross0, :float; desc = "Cross-variable Litterman tightness.", uk = :theta_cross0),
        ]),
        :estimate_nowcast_bvar, [:lags, :tol, :max_iter, :lambda0, :theta0, :miu0, :alpha0, :prior, :theta_cross0],
        ["nowcast", "nowcast-bvar", "bvar", "multivariate", "estimate"]; plot = false)

    _mvf_reg!("estimate.multivariate.nowcast-bridge", _handle_est_nowcast_bridge,
        "Estimate a Bridge Equation Nowcasting model linking monthly indicators to quarterly targets.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:n_monthly, :int; required = true, desc = "Number of leading monthly columns nM."),
            _mvf_p(:n_quarterly, :int; required = true, desc = "Number of trailing quarterly columns nQ."),
            _mvf_p(:lag_monthly, :int; default = 1, desc = "AR lag order for monthly indicators.", uk = :lagM),
            _mvf_p(:lag_quarterly, :int; default = 1, desc = "Quarterly indicator lag order.", uk = :lagQ),
            _mvf_p(:lag_target, :int; default = 1, desc = "Target autoregressive lag order.", uk = :lagY),
        ]),
        :estimate_nowcast_bridge, [:lagM, :lagQ, :lagY], ["nowcast", "nowcast-bridge", "bridge", "multivariate", "estimate"]; plot = false)

    # --- Selection Operations ---

    _mvf_reg!("select.lag-order", _handle_sel_lag_order,
        "Select optimal VAR lag order p via AIC, BIC, or HQIC.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:max_lags, :int; default = 8, desc = "Maximum candidate lag order."),
            _mvf_p(:criterion, :symbol; default = :bic, choices = ["aic", "bic", "hqic"], desc = "Information criterion.", uk = :criterion),
        ]),
        :select_lag_order, [:criterion], ["select", "lag-order", "var", "multivariate"]; produces = false, plot = false)

    _mvf_reg!("select.vecm-rank", _handle_sel_vecm_rank,
        "Select VECM cointegrating rank via sequential Johansen trace or max-eigenvalue test.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:lags, :int; default = 2, desc = "VAR-in-levels lag order."),
            _mvf_p(:criterion, :symbol; default = :trace, choices = ["trace", "max_eigen"], desc = "Johansen test statistic.", uk = :criterion),
            _mvf_p(:significance, :float; default = 0.05, desc = "Nominal test size.", uk = :significance),
            _mvf_p(:deterministic, :symbol; default = :constant, choices = ["none", "constant", "trend"], desc = "Deterministic specification.", uk = :deterministic),
        ]),
        :select_vecm_rank, [:criterion, :significance, :deterministic], ["select", "vecm", "rank", "cointegration", "multivariate"]; produces = false, plot = false)

    _mvf_reg!("select.pvar-lags", _handle_sel_pvar_lags,
        "Select optimal Panel VAR lag order via Andrews-Lu MMSC-BIC/AIC/HQIC.",
        vcat(_mvf_panel_params(), ParamSpec[
            _mvf_p(:max_lags, :int; default = 4, desc = "Maximum candidate PVAR lag order."),
            _mvf_p(:dependent_vars, :array_string; desc = "Endogenous panel variable names.", uk = :dependent_vars),
        ]),
        :select_pvar_lags, [:dependent_vars], ["select", "pvar", "lags", "panel", "multivariate"]; produces = false, plot = false)

    _mvf_reg!("select.factors", _handle_sel_factors,
        "Select optimal number of static factors via Bai-Ng IC, Ahn-Horenstein ER/GR, or Onatski ED.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:max_factors, :int; default = 8, desc = "Maximum candidate static factors."),
            _mvf_p(:method, :symbol; default = :bai_ng, choices = ["bai_ng", "ahn_horenstein", "onatski_ed"], desc = "Selection method.", uk = :method),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize columns.", uk = :standardize),
        ]),
        :select_factors, [:method, :standardize], ["select", "factors", "bai-ng", "multivariate"]; produces = false, plot = false)

    _mvf_reg!("select.dynamic-factors", _handle_sel_dynamic_factors,
        "Jointly select Dynamic Factor Model factor count r and lag order p via AIC/BIC.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:max_factors, :int; default = 4, desc = "Maximum candidate factors max_r."),
            _mvf_p(:max_lags, :int; default = 3, desc = "Maximum candidate lags max_p."),
            _mvf_p(:standardize, :bool; default = true, desc = "Standardize columns.", uk = :standardize),
            _mvf_p(:method, :symbol; default = :two_step, choices = ["two_step", "em"], desc = "DFM estimation method.", uk = :method),
        ]),
        :select_dynamic_factors, [:standardize, :method], ["select", "dynamic-factors", "dfm", "multivariate"]; produces = false, plot = false)

    _mvf_reg!("select.gdfm-factors", _handle_sel_gdfm_factors,
        "Select dynamic factor count q for a GDFM via Hallin-Liška, Onatski, Bai-Ng, or Amengual-Watson.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:max_factors, :int; desc = "Maximum candidate dynamic factors (default min(8, N-2))."),
            _mvf_p(:method, :symbol; default = :hallin_liska, choices = ["hallin_liska", "onatski", "bai_ng", "amengual_watson", "eigenvalue_ratio"], desc = "Selection criterion.", uk = :method),
        ]),
        :select_gdfm_factors, [:method], ["select", "gdfm", "factors", "multivariate"]; produces = false, plot = false)

    _mvf_reg!("select.qfm-factors", _handle_sel_qfm_factors,
        "Select number of quantile factors at quantile tau via rank-minimization and IC1-IC3.",
        vcat(_mvf_data_params(), ParamSpec[
            _mvf_p(:max_factors, :int; default = 6, desc = "Maximum candidate factors r_max."),
            _mvf_p(:tau, :float; default = 0.5, desc = "Quantile level in (0, 1)."),
            _mvf_p(:method, :symbol; default = :iqr, choices = ["iqr", "smoothed_iqr"], desc = "QFM estimation method.", uk = :method),
            _mvf_p(:threshold_scale, :float; default = 1.0, desc = "Rank-minimization threshold multiplier.", uk = :threshold_scale),
            _mvf_p(:warn_boundary, :bool; default = true, desc = "Warn when selected rank hits boundary.", uk = :warn_boundary),
        ]),
        :select_qfm_factors, [:method, :threshold_scale, :warn_boundary], ["select", "qfm", "quantile", "factors", "multivariate"]; produces = false, plot = false)

    return nothing
end
