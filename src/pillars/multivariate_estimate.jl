# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _MVE_COV_CHOICES = ["newey_west", "white", "driscoll_kraay"]
const _MVE_FREQ_CHOICES = ["daily", "weekly", "monthly", "quarterly", "semiannual", "yearly", "mixed", "other"]
const _MVE_ID_METHODS = [
    "cholesky", "long_run", "sign", "narrative",
    "fastica", "jade", "sobi", "dcov", "hsic", "cvm",
    "student_t", "mixture_normal", "mixture_normal_asym", "pml", "skew_normal", "nongaussian_ml", "lms",
    "gmm_moments", "lewis_tvv", "sv_em",
    "markov_switching", "garch", "smooth_transition", "external_volatility",
    "arias", "uhlig", "proxy", "ab", "svar", "max_share", "svec",
]

function _mve_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec
    return ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)
end

function _mve_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got))
end

function _mve_ts(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return load_timeseries_input(params[:data]; ctx = ctx, cols = params[:cols], frequency = params[:frequency], date_col = params[:date_col])
end

function _mve_panel(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return load_panel_input(params[:data]; ctx = ctx, id_col = params[:id_col], time_col = params[:time_col], cols = params[:cols])
end

function _mve_col_index(val, varnames::Vector{String}, field::String)::Int
    n = length(varnames)
    if val isa Integer
        idx = Int(val)
        (1 <= idx <= n) && return idx
    else
        s = strip(string(val))
        p = tryparse(Int, s)
        (p !== nothing && 1 <= p <= n) && return p
        pos = findfirst(==(s), varnames)
        pos !== nothing && return pos
    end
    _mve_err("data/missing-column", "Variable '$(val)' not found for $(field).", field;
        exit_code = 3, expected = "1..$(n) or " * join(varnames, ", "), got = string(val))
end

function _mve_col_indices(vals, varnames::Vector{String}, field::String)::Vector{Int}
    vals === nothing && return collect(1:length(varnames))
    return Int[_mve_col_index(v, varnames, field) for v in vals]
end

function _mve_json_matrix(raw, field::String; allow_nan::Bool = true)::Matrix{Float64}
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector) ||
        _mve_err("usage/invalid-type", "Parameter '$(field)' must be a 2D JSON array.", field; expected = "2D JSON array")
    nr, nc = length(raw), length(raw[1])
    mat = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        row = raw[i]
        (row isa AbstractVector && length(row) == nc) || _mve_err("usage/invalid-type", "Ragged matrix in '$(field)' at row $(i).", field)
        for j in 1:nc
            el = row[j]
            if (el === nothing || el isa Missing) && allow_nan
                mat[i, j] = NaN
            elseif el isa Real && !(el isa Bool)
                mat[i, j] = Float64(el)
            elseif el isa AbstractString
                low = lowercase(strip(String(el)))
                if allow_nan && low in ("nan", "free", "*")
                    mat[i, j] = NaN
                else
                    v = tryparse(Float64, low)
                    v === nothing && _mve_err("usage/invalid-type", "Invalid entry '$(el)' in '$(field)' at ($(i),$(j)).", field)
                    mat[i, j] = v
                end
            else
                _mve_err("usage/invalid-type", "Invalid entry in '$(field)' at ($(i),$(j)).", field)
            end
        end
    end
    return mat
end

function _mve_minnesota_hyper(raw)
    raw === nothing && return nothing
    raw isa AbstractDict || _mve_err("usage/invalid-type", "Parameter '--hyper' must be a JSON object.", "hyper"; expected = "JSON object")
    kws = Pair{Symbol,Any}[]
    for (k, sym) in (("tau", :tau), ("decay", :decay), ("lambda", :lambda), ("mu", :mu), ("omega", :omega))
        haskey(raw, k) && raw[k] !== nothing && push!(kws, sym => Float64(raw[k]))
    end
    return isempty(kws) ? MEM.MinnesotaHyperparameters() : MEM.MinnesotaHyperparameters(; kws...)
end

function _mve_load_var_or_fit(params::Dict{Symbol,Any}, ctx::ExecutionContext, op_id::String)
    if params[:handle] !== nothing
        obj = load_handle(params[:handle]; ctx = ctx)
        obj isa MEM.VARModel || _mve_err("spec/wrong-handle-type", "Operation '$(op_id)' requires a VARModel handle, got $(nameof(typeof(obj))).", "handle";
            exit_code = 4, expected = "VARModel", got = string(nameof(typeof(obj))))
        return obj
    elseif params[:data] !== nothing
        return MEM.estimate_var(_mve_ts(params, ctx), params[:lags]; check_stability = true)
    end
    _mve_err("usage/missing-required", "Specify either --handle (VARModel) or --data for '$(op_id)'.", "handle")
end

function _mve_parse_float_or_sym(raw::String, sym::Symbol, field::String)
    s = strip(raw)
    lowercase(s) == string(sym) && return sym
    v = tryparse(Float64, s)
    v !== nothing && return v
    _mve_err("usage/invalid-type", "Parameter '$(field)' must be '$(sym)' or a finite float; got '$(raw)'.", field; got = raw)
end

function _mve_parse_rank(raw::String)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    r = tryparse(Int, s)
    (r !== nothing && r >= 0) && return r
    _mve_err("usage/invalid-type", "Parameter 'rank' must be 'auto' or integer >= 0; got '$(raw)'.", "rank"; got = raw)
end

function _mve_trimming_tuple(arr::Vector{Float64})::Tuple{Float64,Float64}
    (length(arr) == 2 && 0.0 <= arr[1] < arr[2] <= 1.0) ||
        _mve_err("usage/invalid-type", "Parameter '--trimming' must be [low, high] with 0 <= low < high <= 1.", "trimming"; got = string(arr))
    return (arr[1], arr[2])
end

function _mve_data_params(; required::Bool = true)::Vector{ParamSpec}
    return ParamSpec[
        _mve_p(:data, :handle; required = required, desc = "Input data (.csv, .tsv, .json, .jld2, :example, or \$node)."),
        _mve_p(:cols, :array_string; desc = "Optional ordered subset of variable columns."),
        _mve_p(:frequency, :symbol; default = :quarterly, choices = _MVE_FREQ_CHOICES, desc = "Time-series frequency."),
        _mve_p(:date_col, :string; desc = "Optional date column name."),
    ]
end

function _mve_panel_params()::Vector{ParamSpec}
    return ParamSpec[
        _mve_p(:data, :handle; required = true, desc = "Panel data (.csv, .tsv, .json, .jld2, :example, or \$node)."),
        _mve_p(:id_col, :string; desc = "Panel entity identifier column."),
        _mve_p(:time_col, :string; desc = "Panel time period column."),
        _mve_p(:cols, :array_string; desc = "Optional subset of panel variable columns."),
    ]
end

function _mve_lp_tail_params(; with_uk::Bool = true)::Vector{ParamSpec}
    return ParamSpec[
        _mve_p(:lags, :int; default = 4, desc = "Number of control lags.", uk = with_uk ? :lags : nothing),
        _mve_p(:response_vars, :array_string; desc = "Response variable indices or names (default all).", uk = with_uk ? :response_vars : nothing),
        _mve_p(:cov_type, :symbol; default = :newey_west, choices = _MVE_COV_CHOICES, desc = "HAC covariance estimator.", uk = with_uk ? :cov_type : nothing),
        _mve_p(:bandwidth, :int; default = 0, desc = "HAC bandwidth (0 for automatic).", uk = with_uk ? :bandwidth : nothing),
    ]
end

# --- Handlers ---

function _mve_check_conf_level(params::Dict{Symbol,Any})::Nothing
    cl = get(params, :conf_level, nothing)
    if cl !== nothing && (!isfinite(cl) || !(0.0 < cl < 1.0))
        _mve_err("usage/out-of-range", "Parameter '--conf-level' must lie strictly in (0, 1) (got $(cl)).", "conf_level";
            exit_code = 2, expected = "0 < conf_level < 1", got = string(cl))
    end
    return nothing
end

function _handle_est_var(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _mve_check_conf_level(params)
    return MEM.estimate_var(_mve_ts(params, ctx), params[:lags]; check_stability = params[:check_stability])
end

function _handle_est_bvar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.estimate_bvar(
        _mve_ts(params, ctx), params[:lags];
        n_draws = params[:n_draws], sampler = params[:sampler], burnin = params[:burnin],
        thin = params[:thin], prior = params[:prior], hyper = _mve_minnesota_hyper(params[:hyper]),
        hyperopt = params[:hyperopt], rng = ctx.rng,
    )
end

function _handle_est_tvpvar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.estimate_tvpvar(
        _mve_ts(params, ctx), params[:lags];
        tvp = params[:tvp], sv = params[:sv], n_draws = params[:n_draws], burnin = params[:burnin],
        thin = params[:thin], n_train = params[:n_train],
        k_Q = params[:k_q], k_S = params[:k_s], k_W = params[:k_w], rng = ctx.rng,
    )
end

function _handle_est_mfvar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.estimate_mfvar(
        _mve_ts(params, ctx), params[:lags];
        low_freq = params[:low_freq], freq_ratio = params[:freq_ratio], aggregation = params[:aggregation],
        n_draws = params[:n_draws], burnin = params[:burnin], prior = params[:prior],
        hyper = _mve_minnesota_hyper(params[:hyper]), rng = ctx.rng,
    )
end

function _handle_est_vecm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.estimate_vecm(
        _mve_ts(params, ctx), params[:lags];
        rank = _mve_parse_rank(params[:rank]), deterministic = params[:deterministic],
        method = params[:method], significance = params[:significance],
    )
end

function _handle_est_pvar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _mve_check_conf_level(params)
    return MEM.estimate_pvar(
        _mve_panel(params, ctx), params[:lags];
        dependent_vars = params[:dependent_vars], predet_vars = params[:predet_vars],
        exog_vars = params[:exog_vars], transformation = params[:transformation], steps = params[:steps],
        system_instruments = params[:system_instruments], system_constant = params[:system_constant],
        min_lag_endo = params[:min_lag_endo], max_lag_endo = params[:max_lag_endo],
        collapse = params[:collapse], pca_instruments = params[:pca_instruments],
        pca_max_components = params[:pca_max_components], max_iter = params[:max_iter],
    )
end

function _handle_est_pvar_feols(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _mve_check_conf_level(params)
    return MEM.estimate_pvar_feols(
        _mve_panel(params, ctx), params[:lags];
        dependent_vars = params[:dependent_vars], predet_vars = params[:predet_vars], exog_vars = params[:exog_vars],
    )
end

function _handle_est_qvar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    ord = params[:ordering] === nothing ? collect(1:size(ts.data, 2)) : params[:ordering]
    return MEM.estimate_qvar(ts, params[:lags], params[:taus]; ordering = ord, cov_type = params[:cov_type], n_boot = params[:n_boot], rng = ctx.rng)
end

function _handle_est_svar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    var_m = _mve_load_var_or_fit(params, ctx, "estimate.multivariate.svar")
    n = size(var_m.Y, 2)
    pk = params[:pattern]
    lr_pat = params[:long_run_pattern] === nothing ? nothing : _mve_json_matrix(params[:long_run_pattern], "long_run_pattern")
    lr_c1 = params[:long_run_matrix] === nothing ? nothing : _mve_json_matrix(params[:long_run_matrix], "long_run_matrix"; allow_nan = false)
    pat = if pk === :recursive
        MEM.recursive_pattern(n)
    elseif pk === :blanchard_quah
        MEM.blanchard_quah_pattern(n)
    elseif pk === :a_model
        params[:a_matrix] === nothing && _mve_err("usage/missing-required", "Pattern 'a_model' requires --a-matrix.", "a_matrix")
        MEM.a_model_pattern(_mve_json_matrix(params[:a_matrix], "a_matrix"))
    elseif pk === :b_model
        params[:b_matrix] === nothing && _mve_err("usage/missing-required", "Pattern 'b_model' requires --b-matrix.", "b_matrix")
        MEM.b_model_pattern(_mve_json_matrix(params[:b_matrix], "b_matrix"))
    else
        (params[:a_matrix] === nothing || params[:b_matrix] === nothing) &&
            _mve_err("usage/missing-required", "Pattern 'ab_model' requires --a-matrix and --b-matrix.", "a_matrix")
        MEM.ab_model_pattern(_mve_json_matrix(params[:a_matrix], "a_matrix"), _mve_json_matrix(params[:b_matrix], "b_matrix"); long_run = lr_pat)
    end
    return MEM.estimate_svar(
        var_m, pat;
        n_starts = params[:n_starts], max_iter = params[:max_iter],
        long_run_matrix = lr_c1, shock_names = params[:shock_names], rng = ctx.rng,
    )
end

function _handle_est_svarma(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    p, q = params[:ar_order], params[:ma_order]
    k_iv = params[:k_iv] === nothing ? p + 3 : params[:k_iv]
    return MEM.estimate_svarma(
        _mve_ts(params, ctx), p, q;
        method = params[:method], distribution = params[:distribution], k_iv = k_iv,
        cov_type = params[:cov_type], max_iter = params[:max_iter], tol = params[:tol],
        n_starts = params[:n_starts], shock_names = params[:shock_names], rng = ctx.rng,
    )
end

function _handle_est_lms_svar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    dists = params[:distributions] === nothing ? :student_t :
        (length(params[:distributions]) == 1 ? Symbol(params[:distributions][1]) : Symbol[Symbol(d) for d in params[:distributions]])
    if params[:handle] !== nothing
        var_m = _mve_load_var_or_fit(params, ctx, "estimate.multivariate.lms-svar")
        return MEM.estimate_lms_svar(
            var_m; distributions = dists, method = params[:method], cov_type = params[:cov_type],
            n_starts = params[:n_starts], max_iter = params[:max_iter], tol = params[:tol],
            shock_names = params[:shock_names], rng = ctx.rng,
        )
    end
    params[:data] === nothing && _mve_err("usage/missing-required", "Specify --handle or --data for estimate.multivariate.lms-svar.", "data")
    return MEM.estimate_lms_svar(
        _mve_ts(params, ctx), params[:lags];
        check_stability = params[:check_stability], distributions = dists, method = params[:method],
        cov_type = params[:cov_type], n_starts = params[:n_starts], max_iter = params[:max_iter],
        tol = params[:tol], shock_names = params[:shock_names], rng = ctx.rng,
    )
end

function _handle_est_sv_svar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    n = size(ts.data, 2)
    hmask = if params[:hetero] === nothing
        trues(n)
    else
        length(params[:hetero]) == n || _mve_err("spec/dimension-mismatch", "Length of --hetero must equal variable count $(n).", "hetero"; exit_code = 4)
        Bool[x != 0 for x in params[:hetero]]
    end
    return MEM.estimate_sv_svar(
        ts, params[:lags];
        shock_names = params[:shock_names], hetero = hmask, smoother = params[:smoother],
        max_iter = params[:max_iter], tol = params[:tol], b_iter = params[:b_iter],
        gibbs_burn = params[:gibbs_burn], gibbs_draws = params[:gibbs_draws], init = params[:init],
        phi_init = params[:phi_init], s_init = params[:s_init], theta_grid = params[:theta_grid], rng = ctx.rng,
    )
end

function _handle_est_lp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    ctrl = params[:control_vars] === nothing ? collect(1:size(ts.data, 2)) : _mve_col_indices(params[:control_vars], ts.varnames, "control_vars")
    return MEM.estimate_lp(
        ts, _mve_col_index(params[:shock], ts.varnames, "shock"), params[:horizons];
        lags = params[:lags], response_vars = _mve_col_indices(params[:response_vars], ts.varnames, "response_vars"),
        control_vars = ctrl, cov_type = params[:cov_type], bandwidth = params[:bandwidth], conf_level = params[:conf_level],
    )
end

function _handle_est_lp_iv(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    Z_mat, _ = load_matrix_input(params[:instruments]; ctx = ctx, cols = params[:instrument_cols])
    return MEM.estimate_lp_iv(
        ts, _mve_col_index(params[:shock], ts.varnames, "shock"), Z_mat, params[:horizons];
        lags = params[:lags], response_vars = _mve_col_indices(params[:response_vars], ts.varnames, "response_vars"),
        cov_type = params[:cov_type], bandwidth = params[:bandwidth],
    )
end

function _handle_est_smooth_lp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    return MEM.estimate_smooth_lp(
        ts, _mve_col_index(params[:shock], ts.varnames, "shock"), params[:horizons];
        degree = params[:degree], n_knots = params[:n_knots], lambda = params[:lambda],
        lags = params[:lags], response_vars = _mve_col_indices(params[:response_vars], ts.varnames, "response_vars"),
        cov_type = params[:cov_type], bandwidth = params[:bandwidth],
    )
end

function _handle_est_state_lp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    state_vec = if params[:state_data] !== nothing
        load_vector_input(params[:state_data]; ctx = ctx, col = params[:state_col])[1]
    elseif params[:state_col] !== nothing
        vec(ts.data[:, _mve_col_index(params[:state_col], ts.varnames, "state_col")])
    else
        _mve_err("usage/missing-required", "Specify --state-data or --state-col for estimate.multivariate.state-lp.", "state_col")
    end
    return MEM.estimate_state_lp(
        ts, _mve_col_index(params[:shock], ts.varnames, "shock"), state_vec, params[:horizons];
        gamma = _mve_parse_float_or_sym(params[:gamma], :estimate, "gamma"),
        threshold = _mve_parse_float_or_sym(params[:threshold], :estimate, "threshold"),
        lags = params[:lags], response_vars = _mve_col_indices(params[:response_vars], ts.varnames, "response_vars"),
        cov_type = params[:cov_type], bandwidth = params[:bandwidth],
    )
end

function _mve_run_ps_lp(fn::Function, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    treat = _strict_binary_treatment(load_vector_input(params[:treatment]; ctx = ctx, col = params[:treatment_col])[1], "treatment")
    cov_mat, _ = load_matrix_input(params[:covariates]; ctx = ctx, cols = params[:covariate_cols])
    dts = _v220_format_ts_dates(ts)
    dkw = (dts !== nothing && length(dts) == size(ts.data, 1)) ? (; dates = dts) : (;)
    return fn(
        ts.data, treat, cov_mat, params[:horizons];
        ps_method = params[:ps_method], trimming = _mve_trimming_tuple(params[:trimming]),
        lags = params[:lags], response_vars = _mve_col_indices(params[:response_vars], ts.varnames, "response_vars"),
        cov_type = params[:cov_type], bandwidth = params[:bandwidth], varnames = ts.varnames, dkw...,
    )
end

_handle_est_propensity_lp(params::Dict{Symbol,Any}, ctx::ExecutionContext) = _mve_run_ps_lp(MEM.estimate_propensity_lp, params, ctx)
_handle_est_doubly_robust_lp(params::Dict{Symbol,Any}, ctx::ExecutionContext) = _mve_run_ps_lp(MEM.estimate_doubly_robust_lp, params, ctx)

function _handle_est_structural_lp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.estimate_structural_lp(
        _mve_ts(params, ctx), params[:horizons];
        method = params[:method], lags = params[:lags], var_lags = params[:var_lags],
        cov_type = params[:cov_type], conf_level = params[:conf_level], ci_method = params[:ci_method],
        n_boot = params[:n_boot], max_draws = params[:max_draws], shock_names = params[:shock_names], rng = ctx.rng,
    )
end

function _handle_est_lp_cholesky(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.estimate_lp_cholesky(_mve_ts(params, ctx), params[:horizons]; lags = params[:lags], cov_type = params[:cov_type])
end

function _handle_est_lp_gmm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    shk = _mve_col_index(params[:shock], ts.varnames, "shock")
    rvar = params[:response_var] === nothing ? shk : _mve_col_index(params[:response_var], ts.varnames, "response_var")
    return MEM.estimate_lp_gmm(
        ts, shk, params[:horizons];
        response_var = rvar, lags = params[:lags], weighting = params[:weighting],
        hac = params[:hac], bandwidth = params[:bandwidth],
    )
end

function _handle_est_lp_multi(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ts = _mve_ts(params, ctx)
    return MEM.estimate_lp_multi(
        ts, _mve_col_indices(params[:shocks], ts.varnames, "shocks"), params[:horizons];
        lags = params[:lags], cov_type = params[:cov_type], bandwidth = params[:bandwidth],
    )
end

# --- Registration ---

function _mve_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Symbol, ukws::Vector{Symbol}, tags::Vector{String}; produces::Bool = true, plot::Bool = true)
    register_op!(OpSpec(id, handler; pillar = :multivariate, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = true, produces_handle = produces, supports_plot = plot, tags = tags))
    return nothing
end

"""
    register_multivariate_estimate_ops!()

Register VAR, BVAR, TVP-VAR, MF-VAR, VECM, PVAR, QVAR, SVAR, SVARMA, LMS-SVAR,
SV-SVAR, and Local Projection estimation operations under `:multivariate`.
"""
function register_multivariate_estimate_ops!()::Nothing
    _mve_reg!("estimate.multivariate.var", _handle_est_var,
        "Estimate a frequentist reduced-form VAR(p) model by OLS. Uses ML residual covariance vm.Sigma = U'U / T for Cholesky IRFs, while coefficient standard errors and coef_table/report use finite-sample dof-adjusted U'U / (T - k).",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "VAR lag order p >= 1."),
            _mve_p(:check_stability, :bool; default = true, desc = "Check companion matrix stability.", uk = :check_stability),
            _mve_p(:conf_level, :float; default = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
        ]),
        :estimate_var, [:check_stability], ["var", "ols", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.bvar", _handle_est_bvar,
        "Estimate a Bayesian VAR(p) posterior with diffuse or Minnesota prior.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "BVAR lag order p >= 1."),
            _mve_p(:n_draws, :int; default = 1000, desc = "Posterior draws.", uk = :n_draws),
            _mve_p(:sampler, :symbol; default = :direct, choices = ["direct", "gibbs"], desc = "Posterior sampler.", uk = :sampler),
            _mve_p(:burnin, :int; default = 0, desc = "Burn-in draws.", uk = :burnin),
            _mve_p(:thin, :int; default = 1, desc = "Thinning interval.", uk = :thin),
            _mve_p(:prior, :symbol; default = :diffuse, choices = ["diffuse", "minnesota"], desc = "Prior specification.", uk = :prior),
            _mve_p(:hyperopt, :symbol; default = :glp, choices = ["glp", "grid"], desc = "Minnesota hyperparameter search.", uk = :hyperopt),
            _mve_p(:hyper, :json; desc = "Optional Minnesota hyperparameters JSON ({tau, decay, lambda, mu, omega}).", uk = :hyper),
        ]),
        :estimate_bvar, [:n_draws, :sampler, :burnin, :thin, :prior, :hyper, :hyperopt, :rng], ["bvar", "bayesian", "minnesota", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.tvpvar", _handle_est_tvpvar,
        "Estimate a Primiceri time-varying parameter VAR with stochastic volatility.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "Lag order p >= 1."),
            _mve_p(:tvp, :bool; default = true, desc = "Enable time-varying coefficients.", uk = :tvp),
            _mve_p(:sv, :bool; default = true, desc = "Enable stochastic volatility.", uk = :sv),
            _mve_p(:n_draws, :int; default = 2000, desc = "Kept MCMC draws.", uk = :n_draws),
            _mve_p(:burnin, :int; default = 1000, desc = "Burn-in MCMC draws.", uk = :burnin),
            _mve_p(:thin, :int; default = 1, desc = "Thinning interval.", uk = :thin),
            _mve_p(:n_train, :int; default = 0, desc = "Training sample size (0 = automatic).", uk = :n_train),
            _mve_p(:k_q, :float; default = 0.01, desc = "State innovation scale k_Q.", uk = :k_Q),
            _mve_p(:k_s, :float; default = 0.1, desc = "Contemporaneous covariance scale k_S.", uk = :k_S),
            _mve_p(:k_w, :float; default = 0.01, desc = "Volatility innovation scale k_W.", uk = :k_W),
        ]),
        :estimate_tvpvar, [:tvp, :sv, :n_draws, :burnin, :thin, :n_train, :k_Q, :k_S, :k_W, :rng], ["tvpvar", "primiceri", "stochastic-volatility", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.mfvar", _handle_est_mfvar,
        "Estimate a mixed-frequency Bayesian VAR via Durbin-Koopman Gibbs sampling.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "High-frequency VAR lag order."),
            _mve_p(:low_freq, :array_int; default = Int[], desc = "1-based indices of low-frequency series.", uk = :low_freq),
            _mve_p(:freq_ratio, :int; default = 3, desc = "High-to-low frequency ratio.", uk = :freq_ratio),
            _mve_p(:aggregation, :symbol; default = :growth, choices = ["growth", "flow", "average", "stock"], desc = "Temporal aggregation rule.", uk = :aggregation),
            _mve_p(:n_draws, :int; default = 1000, desc = "Posterior draws.", uk = :n_draws),
            _mve_p(:burnin, :int; default = 500, desc = "Burn-in draws.", uk = :burnin),
            _mve_p(:prior, :symbol; default = :minnesota, choices = ["minnesota", "diffuse"], desc = "Prior specification.", uk = :prior),
            _mve_p(:hyper, :json; desc = "Optional Minnesota hyperparameters JSON.", uk = :hyper),
        ]),
        :estimate_mfvar, [:low_freq, :freq_ratio, :aggregation, :n_draws, :burnin, :prior, :hyper, :rng], ["mfvar", "mixed-frequency", "bvar", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.vecm", _handle_est_vecm,
        "Estimate a Vector Error Correction Model (VECM) by Johansen ML or Engle-Granger.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "VAR-in-levels lag order p >= 1."),
            _mve_p(:rank, :string; default = "auto", desc = "Cointegrating rank ('auto' or integer).", uk = :rank),
            _mve_p(:deterministic, :symbol; default = :constant, choices = ["none", "constant", "unrestricted_constant", "trend", "unrestricted_trend"], desc = "Deterministic specification.", uk = :deterministic),
            _mve_p(:method, :symbol; default = :johansen, choices = ["johansen", "engle_granger"], desc = "Estimation method.", uk = :method),
            _mve_p(:significance, :float; default = 0.05, desc = "Rank test significance level.", uk = :significance),
        ]),
        :estimate_vecm, [:rank, :deterministic, :method, :significance], ["vecm", "cointegration", "johansen", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.pvar", _handle_est_pvar,
        "Estimate a dynamic Panel VAR by Arellano-Bond / Blundell-Bond GMM.",
        vcat(_mve_panel_params(), ParamSpec[
            _mve_p(:lags, :int; default = 1, desc = "Panel VAR lag order p >= 1."),
            _mve_p(:dependent_vars, :array_string; desc = "Endogenous variable names.", uk = :dependent_vars),
            _mve_p(:predet_vars, :array_string; default = String[], desc = "Predetermined variable names.", uk = :predet_vars),
            _mve_p(:exog_vars, :array_string; default = String[], desc = "Exogenous variable names.", uk = :exog_vars),
            _mve_p(:transformation, :symbol; default = :fd, choices = ["fd", "fod"], desc = "Panel transformation.", uk = :transformation),
            _mve_p(:steps, :symbol; default = :two_step, choices = ["one_step", "two_step", "m_step"], desc = "GMM step mode.", uk = :steps),
            _mve_p(:system_instruments, :bool; default = false, desc = "Include level equations (System GMM).", uk = :system_instruments),
            _mve_p(:system_constant, :bool; default = true, desc = "Include constant in level equations.", uk = :system_constant),
            _mve_p(:min_lag_endo, :int; default = nothing, desc = "Minimum endogenous instrument lag (default: 1 for fod, 2 for fd).", uk = :min_lag_endo),
            _mve_p(:max_lag_endo, :int; default = 99, desc = "Maximum instrument lag.", uk = :max_lag_endo),
            _mve_p(:collapse, :bool; default = false, desc = "Collapse GMM instrument matrix.", uk = :collapse),
            _mve_p(:pca_instruments, :bool; default = false, desc = "Compress instruments via PCA.", uk = :pca_instruments),
            _mve_p(:pca_max_components, :int; default = 0, desc = "Max PCA instrument components.", uk = :pca_max_components),
            _mve_p(:max_iter, :int; default = 100, desc = "Max iterations for m-step GMM.", uk = :max_iter),
            _mve_p(:conf_level, :float; default = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
        ]),
        :estimate_pvar, [:dependent_vars, :predet_vars, :exog_vars, :transformation, :steps, :system_instruments,
            :system_constant, :min_lag_endo, :max_lag_endo, :collapse, :pca_instruments, :pca_max_components, :max_iter],
        ["pvar", "panel", "gmm", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.pvar-feols", _handle_est_pvar_feols,
        "Estimate a Panel VAR by fixed-effects within-group OLS.",
        vcat(_mve_panel_params(), ParamSpec[
            _mve_p(:lags, :int; default = 1, desc = "Panel VAR lag order p >= 1."),
            _mve_p(:dependent_vars, :array_string; desc = "Endogenous variable names.", uk = :dependent_vars),
            _mve_p(:predet_vars, :array_string; default = String[], desc = "Predetermined variable names.", uk = :predet_vars),
            _mve_p(:exog_vars, :array_string; default = String[], desc = "Exogenous variable names.", uk = :exog_vars),
            _mve_p(:conf_level, :float; default = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
        ]),
        :estimate_pvar_feols, [:dependent_vars, :predet_vars, :exog_vars], ["pvar", "feols", "panel", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.qvar", _handle_est_qvar,
        "Estimate a Quantile VAR(p) across conditional quantile levels.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "Lag order p >= 1."),
            _mve_p(:taus, :array_float; default = [0.10, 0.50, 0.90], desc = "Quantile levels in (0, 1)."),
            _mve_p(:ordering, :array_int; desc = "Recursive Cholesky ordering.", uk = :ordering),
            _mve_p(:cov_type, :symbol; default = :asymptotic, choices = ["asymptotic", "bootstrap", "none"], desc = "SE estimator.", uk = :cov_type),
            _mve_p(:n_boot, :int; default = 199, desc = "Bootstrap replications.", uk = :n_boot),
        ]),
        :estimate_qvar, [:ordering, :cov_type, :n_boot, :rng], ["qvar", "quantile", "var", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.svar", _handle_est_svar,
        "Estimate an Amisano-Giannini A/B/AB structural VAR by maximum likelihood.",
        vcat(ParamSpec[_mve_p(:handle, :handle; desc = "Optional estimated VARModel handle.")], _mve_data_params(; required = false), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "Lag order when estimating from --data."),
            _mve_p(:pattern, :symbol; default = :recursive, choices = ["recursive", "blanchard_quah", "a_model", "b_model", "ab_model"], desc = "Identification pattern."),
            _mve_p(:a_matrix, :json; desc = "2D JSON pattern matrix for A (null/'NaN' = free)."),
            _mve_p(:b_matrix, :json; desc = "2D JSON pattern matrix for B (null/'NaN' = free)."),
            _mve_p(:long_run_pattern, :json; desc = "Optional 2D JSON long-run restriction pattern for ab_model."),
            _mve_p(:long_run_matrix, :json; desc = "Optional 2D JSON C(1) long-run multiplier override.", uk = :long_run_matrix),
            _mve_p(:n_starts, :int; default = 5, desc = "Multi-start initializations.", uk = :n_starts),
            _mve_p(:max_iter, :int; default = 400, desc = "Maximum ML iterations.", uk = :max_iter),
            _mve_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ]),
        :estimate_svar, [:n_starts, :max_iter, :long_run_matrix, :shock_names, :rng], ["svar", "ab-model", "structural", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.svarma", _handle_est_svarma,
        "Estimate a non-Gaussian structural VARMA(p, q) model.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:ar_order, :int; default = 1, desc = "Autoregressive order p."),
            _mve_p(:ma_order, :int; default = 1, desc = "Moving-average order q."),
            _mve_p(:method, :symbol; default = :pml, choices = ["pml", "ml", "gmm"], desc = "Estimation method.", uk = :method),
            _mve_p(:distribution, :symbol; default = :student_t, choices = ["student_t", "mixture_normal", "skew_normal", "pml"], desc = "Shock density.", uk = :distribution),
            _mve_p(:k_iv, :int; desc = "IV lag truncation k_iv (default p + 3).", uk = :k_iv),
            _mve_p(:cov_type, :symbol; default = :auto, choices = ["auto", "hessian", "sandwich", "opg"], desc = "Covariance estimator.", uk = :cov_type),
            _mve_p(:max_iter, :int; default = 500, desc = "Maximum iterations.", uk = :max_iter),
            _mve_p(:tol, :float; default = 1e-6, desc = "Convergence tolerance.", uk = :tol),
            _mve_p(:n_starts, :int; default = 3, desc = "Multi-start initializations.", uk = :n_starts),
            _mve_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ]),
        :estimate_svarma, [:method, :distribution, :k_iv, :cov_type, :max_iter, :tol, :n_starts, :shock_names, :rng], ["svarma", "nonfundamental", "nongaussian", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.lms-svar", _handle_est_lms_svar,
        "Estimate a Lanne-Meitz-Saikkonen non-Gaussian ML structural VAR.",
        vcat(ParamSpec[_mve_p(:handle, :handle; desc = "Optional estimated VARModel handle.")], _mve_data_params(; required = false), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "Lag order when estimating from --data."),
            _mve_p(:check_stability, :bool; default = true, desc = "Check VAR stability.", uk = :check_stability),
            _mve_p(:distributions, :array_string; desc = "Shock distribution(s) (student_t, skewed_t, mixture_normal_asym, pearson_iv, skew_normal, ged).", uk = :distributions),
            _mve_p(:method, :symbol; default = :three_step, choices = ["three_step", "full_ml"], desc = "Estimation method.", uk = :method),
            _mve_p(:cov_type, :symbol; default = :hessian, choices = ["hessian", "sandwich", "opg"], desc = "Covariance estimator.", uk = :cov_type),
            _mve_p(:n_starts, :int; default = 5, desc = "Multi-start initializations.", uk = :n_starts),
            _mve_p(:max_iter, :int; default = 500, desc = "Maximum iterations.", uk = :max_iter),
            _mve_p(:tol, :float; desc = "Convergence tolerance.", uk = :tol),
            _mve_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ]),
        :estimate_lms_svar, [:check_stability, :distributions, :method, :cov_type, :n_starts, :max_iter, :tol, :shock_names, :rng], ["lms-svar", "nongaussian", "svar", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.sv-svar", _handle_est_sv_svar,
        "Estimate a Bertsche-Braun stochastic-volatility structural VAR via KSC EM.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:lags, :int; default = 2, desc = "VAR lag order p >= 1."),
            _mve_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
            _mve_p(:hetero, :array_int; desc = "0/1 heteroskedasticity mask per shock.", uk = :hetero),
            _mve_p(:smoother, :symbol; default = :ksc, choices = ["ksc"], desc = "SV smoother algorithm.", uk = :smoother),
            _mve_p(:max_iter, :int; default = 500, desc = "Maximum EM iterations.", uk = :max_iter),
            _mve_p(:tol, :float; default = 1e-3, desc = "EM convergence tolerance.", uk = :tol),
            _mve_p(:b_iter, :int; default = 5, desc = "Inner B-step iterations.", uk = :b_iter),
            _mve_p(:gibbs_burn, :int; default = 5, desc = "KSC Gibbs burn-in.", uk = :gibbs_burn),
            _mve_p(:gibbs_draws, :int; default = 100, desc = "KSC Gibbs draws.", uk = :gibbs_draws),
            _mve_p(:init, :symbol; default = :ols_chol, choices = ["ols_chol", "haar"], desc = "Initial rotation scheme.", uk = :init),
            _mve_p(:phi_init, :float; default = 0.9, desc = "Initial SV persistence.", uk = :phi_init),
            _mve_p(:s_init, :float; default = 0.2, desc = "Initial SV innovation std.", uk = :s_init),
            _mve_p(:theta_grid, :int; default = 12, desc = "Givens grid points per angle.", uk = :theta_grid),
        ]),
        :estimate_sv_svar, [:shock_names, :hetero, :smoother, :max_iter, :tol, :b_iter, :gibbs_burn, :gibbs_draws, :init, :phi_init, :s_init, :theta_grid, :rng],
        ["sv-svar", "stochastic-volatility", "heteroskedastic", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.lp", _handle_est_lp,
        "Estimate Jordà (2005) Local Projections for a target shock variable.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:shock, :string; default = "1", desc = "Shock variable index (1-based) or column name."),
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
            _mve_p(:conf_level, :float; default = 0.95, desc = "Confidence level in (0, 1).", uk = :conf_level),
            _mve_p(:control_vars, :array_string; desc = "Optional control variable names or 1-based indices for lagged controls (default all).", uk = :control_vars),
        ], _mve_lp_tail_params()),
        :estimate_lp, [:lags, :response_vars, :control_vars, :cov_type, :bandwidth, :conf_level], ["lp", "local-projection", "jorda", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.lp-iv", _handle_est_lp_iv,
        "Estimate Instrumental-Variables Local Projections (LP-IV / 2SLS).",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:instruments, :handle; required = true, desc = "External instrument matrix input."),
            _mve_p(:instrument_cols, :array_string; desc = "Optional instrument column names."),
            _mve_p(:shock, :string; default = "1", desc = "Endogenous shock variable index or name."),
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
        ], _mve_lp_tail_params()),
        :estimate_lp_iv, [:lags, :response_vars, :cov_type, :bandwidth], ["lp-iv", "iv", "local-projection", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.smooth-lp", _handle_est_smooth_lp,
        "Estimate B-spline smoothed Local Projections (Barnichon & Brownlees 2019).",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:shock, :string; default = "1", desc = "Shock variable index or name."),
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
            _mve_p(:degree, :int; default = 3, desc = "B-spline polynomial degree.", uk = :degree),
            _mve_p(:n_knots, :int; default = 4, desc = "Number of interior knots.", uk = :n_knots),
            _mve_p(:lambda, :float; default = 0.0, desc = "Roughness penalty weight.", uk = :lambda),
        ], _mve_lp_tail_params()),
        :estimate_smooth_lp, [:degree, :n_knots, :lambda, :lags, :response_vars, :cov_type, :bandwidth], ["smooth-lp", "spline", "local-projection", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.state-lp", _handle_est_state_lp,
        "Estimate state-dependent smooth-transition Local Projections.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:state_data, :handle; desc = "Optional external state-variable vector input."),
            _mve_p(:state_col, :string; desc = "State variable column name or index."),
            _mve_p(:shock, :string; default = "1", desc = "Shock variable index or name."),
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
            _mve_p(:gamma, :string; default = "estimate", desc = "Transition smoothness ('estimate' or float).", uk = :gamma),
            _mve_p(:threshold, :string; default = "estimate", desc = "Transition threshold ('estimate' or float).", uk = :threshold),
        ], _mve_lp_tail_params()),
        :estimate_state_lp, [:gamma, :threshold, :lags, :response_vars, :cov_type, :bandwidth], ["state-lp", "nonlinear", "local-projection", "multivariate", "estimate"])

    ps_params = vcat(_mve_data_params(), ParamSpec[
        _mve_p(:treatment, :handle; required = true, desc = "Binary treatment indicator vector input."),
        _mve_p(:treatment_col, :string; desc = "Treatment column selector."),
        _mve_p(:covariates, :handle; required = true, desc = "Propensity covariate matrix input."),
        _mve_p(:covariate_cols, :array_string; desc = "Covariate column names."),
        _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1."),
        _mve_p(:ps_method, :symbol; default = :logit, choices = ["logit", "probit"], desc = "Propensity link.", uk = :ps_method),
        _mve_p(:trimming, :array_float; default = [0.01, 0.99], desc = "Propensity score trimming [low, high].", uk = :trimming),
    ], _mve_lp_tail_params())

    _mve_reg!("estimate.multivariate.propensity-lp", _handle_est_propensity_lp,
        "Estimate inverse-propensity-weighted Local Projections.", ps_params,
        :estimate_propensity_lp, [:ps_method, :trimming, :lags, :response_vars, :cov_type, :bandwidth, :dates],
        ["propensity-lp", "ipw", "local-projection", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.doubly-robust-lp", _handle_est_doubly_robust_lp,
        "Estimate doubly-robust AIPW Local Projections for binary treatments.", copy(ps_params),
        :estimate_doubly_robust_lp, [:ps_method, :trimming, :lags, :response_vars, :cov_type, :bandwidth, :dates],
        ["doubly-robust-lp", "aipw", "local-projection", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.structural-lp", _handle_est_structural_lp,
        "Estimate structural Local Projections with VAR-identified shocks.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
            _mve_p(:method, :symbol; default = :cholesky, choices = _MVE_ID_METHODS, desc = "Structural identification method.", uk = :method),
            _mve_p(:lags, :int; default = 4, desc = "LP control lags.", uk = :lags),
            _mve_p(:var_lags, :int; desc = "Auxiliary VAR lag order.", uk = :var_lags),
            _mve_p(:cov_type, :symbol; default = :newey_west, choices = _MVE_COV_CHOICES, desc = "HAC covariance estimator.", uk = :cov_type),
            _mve_p(:conf_level, :float; default = 0.95, desc = "Confidence level.", uk = :conf_level),
            _mve_p(:ci_method, :symbol; default = :analytical, choices = ["analytical", "bootstrap", "none"], desc = "Inference method.", uk = :ci_method),
            _mve_p(:n_boot, :int; default = 200, desc = "Bootstrap replications.", uk = :n_boot),
            _mve_p(:max_draws, :int; default = 1000, desc = "Max rotation draws.", uk = :max_draws),
            _mve_p(:shock_names, :array_string; desc = "Structural shock labels.", uk = :shock_names),
        ]),
        :estimate_structural_lp, [:method, :lags, :var_lags, :cov_type, :conf_level, :ci_method, :n_boot, :max_draws, :shock_names, :rng],
        ["structural-lp", "svar", "local-projection", "multivariate", "estimate"])

    _mve_reg!("estimate.multivariate.lp-cholesky", _handle_est_lp_cholesky,
        "Estimate Local Projections for all Cholesky-orthogonalized VAR shocks.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
            _mve_p(:lags, :int; default = 4, desc = "Auxiliary VAR and LP lags.", uk = :lags),
            _mve_p(:cov_type, :symbol; default = :newey_west, choices = _MVE_COV_CHOICES, desc = "HAC covariance estimator.", uk = :cov_type),
        ]),
        :estimate_lp_cholesky, [:lags, :cov_type], ["lp-cholesky", "local-projection", "multivariate", "estimate"]; produces = false, plot = false)

    _mve_reg!("estimate.multivariate.lp-gmm", _handle_est_lp_gmm,
        "Estimate horizon-by-horizon Local Projections by GMM.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:shock, :string; default = "1", desc = "Shock variable index or name."),
            _mve_p(:response_var, :string; desc = "Optional response variable column name or 1-based index (default: shock variable).", uk = :response_var),
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
            _mve_p(:lags, :int; default = 4, desc = "Control lags.", uk = :lags),
            _mve_p(:weighting, :symbol; default = :two_step, choices = ["identity", "optimal", "two_step", "iterated"], desc = "GMM weighting.", uk = :weighting),
            _mve_p(:hac, :bool; default = true, desc = "Use Newey-West HAC moment covariance.", uk = :hac),
            _mve_p(:bandwidth, :int; default = 0, desc = "HAC bandwidth (0 for automatic).", uk = :bandwidth),
        ]),
        :estimate_lp_gmm, [:response_var, :lags, :weighting, :hac, :bandwidth], ["lp-gmm", "gmm", "local-projection", "multivariate", "estimate"]; produces = false, plot = false)

    _mve_reg!("estimate.multivariate.lp-multi", _handle_est_lp_multi,
        "Estimate Local Projections across multiple specified shock variables.",
        vcat(_mve_data_params(), ParamSpec[
            _mve_p(:shocks, :array_string; desc = "Shock variable indices or names (default all)."),
            _mve_p(:horizons, :int; default = 12, desc = "Maximum horizon H >= 1 (0..H; H + 1 rows)."),
            _mve_p(:lags, :int; default = 4, desc = "Control lags."),
            _mve_p(:cov_type, :symbol; default = :newey_west, choices = _MVE_COV_CHOICES, desc = "HAC covariance estimator."),
            _mve_p(:bandwidth, :int; default = 0, desc = "HAC bandwidth (0 for automatic)."),
        ]),
        :estimate_lp_multi, Symbol[], ["lp-multi", "local-projection", "multivariate", "estimate"]; produces = false, plot = false)

    return nothing
end
