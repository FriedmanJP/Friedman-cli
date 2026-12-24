# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _tsvn_err(code::String, msg::String, exit_code::Int, field::String; expected = nothing, got = nothing, fix_hint = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = true, field = field, expected = expected, got = got, fix_hint = fix_hint))
end

_tsvn_data_col_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:data; type = :string, required = true, description = "Input data path (.csv, .tsv, .json, .jld2, :example, \$node, or inline JSON array)."),
    ParamSpec(:col; type = :string, default = nothing, description = "Optional variable column name (defaults to first numeric column)."),
]

_tsvn_matrix_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:data; type = :string, required = true, description = "Multivariate return matrix data source (T x n numeric columns)."),
    ParamSpec(:cols; type = :array_string, default = nothing, description = "Optional subset of return column names."),
]

_tsvn_garch_dist_params()::Vector{ParamSpec} = vcat(_tsvn_data_col_params(), ParamSpec[
    ParamSpec(:garch_order; type = :int, default = 1, description = "GARCH order p >= 1."),
    ParamSpec(:arch_order; type = :int, default = 1, description = "ARCH order q >= 1."),
    ParamSpec(:method; type = :symbol, default = :mle, choices = ["mle"], upstream_kwarg = :method, description = "Estimation method (mle)."),
    ParamSpec(:dist; type = :symbol, default = :normal, choices = ["normal", "student_t", "ged"], upstream_kwarg = :dist, description = "Innovation distribution: normal, student_t, or ged."),
    ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
])

_tsvn_figarch_params()::Vector{ParamSpec} = vcat(_tsvn_data_col_params(), ParamSpec[
    ParamSpec(:garch_order; type = :int, default = 1, description = "GARCH polynomial order p."),
    ParamSpec(:arch_order; type = :int, default = 1, description = "ARCH polynomial order q."),
    ParamSpec(:d0; type = :float, default = 0.4, upstream_kwarg = :d0, description = "Initial fractional differencing value d0 in (0, 1)."),
    ParamSpec(:trunc_lag; type = :int, default = 1000, upstream_kwarg = :trunc_lag, description = "Long-memory truncation lag K >= 1."),
    ParamSpec(:dist; type = :symbol, default = :normal, choices = ["normal"], upstream_kwarg = :dist, description = "Innovation distribution (normal Gaussian QMLE)."),
    ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
])

_tsvn_ms_common_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:k_regimes; type = :int, default = 2, upstream_kwarg = :k_regimes, description = "Number of latent Markov regimes K >= 2."),
    ParamSpec(:switching_variance; type = :bool, default = true, upstream_kwarg = :switching_variance, description = "Allow error variance to switch across regimes."),
    ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter, description = "Maximum EM / optimizer iterations."),
    ParamSpec(:tol; type = :float, default = nothing, upstream_kwarg = :tol, description = "Optional convergence tolerance."),
]

_tsvn_threshold_tail_params()::Vector{ParamSpec} = ParamSpec[
    ParamSpec(:trim; type = :float, default = 0.15, upstream_kwarg = :trim, description = "Fraction of extreme threshold values trimmed from grid."),
    ParamSpec(:linearity; type = :bool, default = true, upstream_kwarg = :linearity, description = "Run Hansen (1996) bootstrap linearity test."),
    ParamSpec(:n_boot; type = :int, default = 1000, upstream_kwarg = :n_boot, description = "Bootstrap replications for linearity test."),
    ParamSpec(:conf_level; type = :float, default = 0.68, upstream_kwarg = :conf_level, description = "Confidence level in (0, 1) for Hansen (2000) threshold CI."),
    ParamSpec(:het; type = :bool, default = false, upstream_kwarg = :het, description = "Apply heteroskedasticity correction to threshold CI."),
]

function _tsvn_find_col(col::String, names::Vector{String}, field::String)::Int
    pos = findfirst(==(col), names)
    pos !== nothing && return pos
    idx = tryparse(Int, strip(col))
    (idx !== nothing && 1 <= idx <= length(names)) && return idx
    _tsvn_err(
        "data/missing-column", "Column '$(col)' not found in input data.", 3, field;
        expected = join(names, ", "), got = col,
    )
end

function _tsvn_parse_delay_spec(raw::String)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    if occursin(":", s)
        parts = split(s, ":")
        if length(parts) == 2
            a = tryparse(Int, strip(parts[1]))
            b = tryparse(Int, strip(parts[2]))
            if a !== nothing && b !== nothing && a >= 1 && b >= a
                return a:b
            end
        end
        _tsvn_err("usage/invalid-type", "Invalid SETAR delay range '$(raw)': expected 'auto', int >= 1, or 'a:b'.", 2, "delay"; got = raw)
    end
    v = tryparse(Int, s)
    (v === nothing || v < 1) && _tsvn_err(
        "usage/invalid-type", "Invalid SETAR delay '$(raw)': expected 'auto', integer >= 1, or range 'a:b'.", 2, "delay"; got = raw,
    )
    return v
end

function _tsvn_load_threshold_inputs(
    params::Dict{Symbol,Any},
    ctx::ExecutionContext,
)::Tuple{Vector{Float64},Matrix{Float64},Vector{Float64},Vector{String},String}
    dep = params[:dep]
    indep = params[:indep]
    tcol = params[:threshold_col]
    data_x = params[:data_x]
    data_q = params[:data_q]
    add_int = params[:include_intercept]

    local y::Vector{Float64}
    local X::Matrix{Float64}
    local q::Vector{Float64}
    local xnames::Vector{String}
    local qname::String

    if data_q !== nothing
        q, qname = load_vector_input(data_q; ctx = ctx, col = tcol)
        if data_x !== nothing
            y, _ = load_vector_input(params[:data]; ctx = ctx, col = dep)
            X, xnames = load_matrix_input(data_x; ctx = ctx, cols = indep)
        else
            mat, names = load_matrix_input(params[:data]; ctx = ctx)
            dep_idx = dep === nothing ? 1 : _tsvn_find_col(dep, names, "dep")
            y = vec(mat[:, dep_idx])
            x_idxs = indep !== nothing ?
                Int[_tsvn_find_col(c, names, "indep") for c in indep] :
                Int[j for j in 1:size(mat, 2) if j != dep_idx]
            X = isempty(x_idxs) ? Matrix{Float64}(undef, length(y), 0) : Matrix{Float64}(mat[:, x_idxs])
            xnames = isempty(x_idxs) ? String[] : names[x_idxs]
        end
    else
        mat, names = load_matrix_input(params[:data]; ctx = ctx)
        ncols = size(mat, 2)
        ncols >= 2 || _tsvn_err(
            "data/insufficient-columns",
            "Threshold regression requires at least 2 numeric columns in --data (or separate --data-q).", 3, "data";
            fix_hint = "Supply at least 2 numeric columns or specify --data-q.",
        )
        dep_idx = dep === nothing ? 1 : _tsvn_find_col(dep, names, "dep")
        q_idx = if tcol !== nothing
            _tsvn_find_col(tcol, names, "threshold_col")
        else
            dep_idx == ncols ? (ncols - 1) : ncols
        end
        y = vec(mat[:, dep_idx])
        q = vec(mat[:, q_idx])
        qname = names[q_idx]
        if data_x !== nothing
            X, xnames = load_matrix_input(data_x; ctx = ctx, cols = indep)
        elseif indep !== nothing
            x_idxs = Int[_tsvn_find_col(c, names, "indep") for c in indep]
            X = Matrix{Float64}(mat[:, x_idxs])
            xnames = names[x_idxs]
        else
            x_idxs = Int[j for j in 1:ncols if j != dep_idx && j != q_idx]
            X = isempty(x_idxs) ? Matrix{Float64}(undef, length(y), 0) : Matrix{Float64}(mat[:, x_idxs])
            xnames = isempty(x_idxs) ? String[] : names[x_idxs]
        end
    end

    if add_int
        X = hcat(ones(Float64, length(y)), X)
        xnames = vcat(String["const"], xnames)
    end
    size(X, 2) >= 1 || _tsvn_err(
        "data/insufficient-columns",
        "Threshold regression design matrix X has 0 columns; enable --include-intercept or specify --indep/--data-x.",
        3, "indep",
    )
    return (y, X, q, xnames, qname)
end

function _tsvn_dkw(data_ref::AbstractString, n::Int, ctx::ExecutionContext)
    dts = _v220_extract_ts_dates(data_ref, ctx)
    return (dts !== nothing && length(dts) == n) ? (; dates = dts) : (;)
end

function _handle_estimate_arch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_arch(y, params[:arch_order]; method = params[:method], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_garch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_garch(y, params[:garch_order], params[:arch_order];
        method = params[:method], dist = params[:dist], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_egarch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_egarch(y, params[:garch_order], params[:arch_order];
        method = params[:method], dist = params[:dist], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_gjr_garch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_gjr_garch(y, params[:garch_order], params[:arch_order];
        method = params[:method], dist = params[:dist], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_aparch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_aparch(y, params[:garch_order], params[:arch_order];
        fix_delta = params[:fix_delta], fix_gamma = params[:fix_gamma],
        method = params[:method], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_igarch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_igarch(y, params[:garch_order], params[:arch_order];
        method = params[:method], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_cgarch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_cgarch(y; method = params[:method], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_figarch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    r, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_figarch(r, params[:garch_order], params[:arch_order];
        d0 = params[:d0], trunc_lag = params[:trunc_lag], dist = params[:dist], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(r), ctx)...)
end

function _handle_estimate_fiegarch(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    r, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_fiegarch(r, params[:garch_order], params[:arch_order];
        d0 = params[:d0], trunc_lag = params[:trunc_lag], dist = params[:dist], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(r), ctx)...)
end

function _handle_estimate_garch_midas(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    r, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dkw = _tsvn_dkw(params[:data], length(r), ctx)
    data_lf = params[:data_lf]
    if data_lf !== nothing
        x_lf, _ = load_vector_input(data_lf; ctx = ctx, col = params[:col_lf])
        eff_rv = params[:rv] === nothing ? :macro : params[:rv]
        return MEM.estimate_garch_midas(r, x_lf;
            K = params[:midas_lags], m = params[:freq_ratio], rv = eff_rv,
            span = params[:span], max_iter = params[:max_iter], dkw...)
    end
    eff_rv = params[:rv] === nothing ? :realized : params[:rv]
    return MEM.estimate_garch_midas(r;
        K = params[:midas_lags], m = params[:freq_ratio], rv = eff_rv,
        span = params[:span], max_iter = params[:max_iter], dkw...)
end

function _handle_estimate_sv(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_sv(y;
        n_draws = params[:n_draws], burnin = params[:burnin], dist = params[:dist],
        leverage = params[:leverage], quantiles = params[:quantiles], rng = ctx.rng, _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_ccc(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    Y, _ = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    return MEM.estimate_ccc(Y, params[:garch_order], params[:arch_order]; _tsvn_dkw(params[:data], size(Y, 1), ctx)...)
end

function _handle_estimate_dcc(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    Y, _ = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    return MEM.estimate_dcc(Y, params[:garch_order], params[:arch_order];
        correction = params[:correction], max_iter = params[:max_iter], _tsvn_dkw(params[:data], size(Y, 1), ctx)...)
end

function _handle_estimate_bekk(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    Y, _ = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    return MEM.estimate_bekk(Y; kind = params[:kind], max_iter = params[:max_iter], _tsvn_dkw(params[:data], size(Y, 1), ctx)...)
end

function _handle_estimate_ms(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    dep = params[:dep]
    indep = params[:indep]
    data_x = params[:data_x]
    if indep === nothing && data_x === nothing
        y, _ = load_vector_input(params[:data]; ctx = ctx, col = dep)
        return MEM.estimate_ms(y;
            k_regimes = params[:k_regimes], switching_variance = params[:switching_variance],
            max_iter = params[:max_iter], tol = params[:tol], _tsvn_dkw(params[:data], length(y), ctx)...)
    end
    local y::Vector{Float64}
    local X::Matrix{Float64}
    local xnames::Vector{String}
    if data_x !== nothing
        y, _ = load_vector_input(params[:data]; ctx = ctx, col = dep)
        X, xnames = load_matrix_input(data_x; ctx = ctx, cols = indep)
    else
        mat, names = load_matrix_input(params[:data]; ctx = ctx)
        dep_idx = dep === nothing ? 1 : _tsvn_find_col(dep, names, "dep")
        x_idxs = Int[_tsvn_find_col(c, names, "indep") for c in indep]
        y = vec(mat[:, dep_idx])
        X = Matrix{Float64}(mat[:, x_idxs])
        xnames = names[x_idxs]
    end
    if params[:include_intercept]
        X = hcat(ones(Float64, length(y)), X)
        xnames = vcat(String["const"], xnames)
    end
    return MEM.estimate_ms(y, X;
        k_regimes = params[:k_regimes], switching_variance = params[:switching_variance],
        max_iter = params[:max_iter], tol = params[:tol], xnames = xnames, _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_ms_ar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, yname = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.estimate_ms_ar(y, params[:ar_order];
        k_regimes = params[:k_regimes], switching_variance = params[:switching_variance],
        max_iter = params[:max_iter], tol = params[:tol], yname = yname, _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_threshold(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X, q, xnames, qname = _tsvn_load_threshold_inputs(params, ctx)
    return MEM.estimate_threshold(y, X, q;
        trim = params[:trim], linearity = params[:linearity], n_boot = params[:n_boot],
        conf_level = params[:conf_level], het = params[:het], rng = ctx.rng,
        xnames = xnames, qname = qname, _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_setar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    d_val = _tsvn_parse_delay_spec(params[:delay])
    return MEM.estimate_setar(y, params[:ar_order];
        d = d_val, trim = params[:trim], linearity = params[:linearity],
        n_boot = params[:n_boot], conf_level = params[:conf_level], het = params[:het], rng = ctx.rng, _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _handle_estimate_star(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    s_vec = if params[:data_s] !== nothing
        load_vector_input(params[:data_s]; ctx = ctx, col = params[:transition_col])[1]
    elseif params[:transition_col] !== nothing
        load_vector_input(params[:data]; ctx = ctx, col = params[:transition_col])[1]
    else
        nothing
    end
    return MEM.estimate_star(y, params[:ar_order];
        s = s_vec, d = params[:delay], type = params[:type],
        n_gamma = params[:n_gamma], n_c = params[:n_c], max_iter = params[:max_iter], _tsvn_dkw(params[:data], length(y), ctx)...)
end

function _tsvn_reg!(
    id::String,
    handler::Function,
    summary::String,
    params::Vector{ParamSpec},
    upstream_fn::Symbol,
    upstream_kwargs::Vector{Symbol},
    tags::Vector{String},
)::Nothing
    register_op!(OpSpec(
        id, handler;
        pillar = :timeseries, summary = summary, params = params,
        upstream_fn = upstream_fn, upstream_kwargs = upstream_kwargs,
        produces_handle = true, supports_plot = true, tags = tags,
    ))
    return nothing
end

"""
    register_timeseries_vol_nonlinear_ops!()

Register all 14 volatility (ARCH/GARCH/MGARCH/SV) and 5 nonlinear regime-switching
(Markov-switching, threshold, SETAR, STAR) operations under `:timeseries`.
"""
function register_timeseries_vol_nonlinear_ops!()::Nothing
    _tsvn_reg!(
        "estimate.timeseries.arch", _handle_estimate_arch,
        "Estimate an ARCH(q) conditional heteroskedasticity model via MLE.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:arch_order; type = :int, default = 1, description = "ARCH lag order q >= 1."),
            ParamSpec(:method; type = :symbol, default = :mle, choices = ["mle"], upstream_kwarg = :method, description = "Estimation method (mle)."),
            ParamSpec(:max_iter; type = :int, default = 500, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
        ]),
        :estimate_arch, [:method, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "arch"],
    )

    _tsvn_reg!(
        "estimate.timeseries.garch", _handle_estimate_garch,
        "Estimate a symmetric GARCH(p, q) volatility model with normal, Student-t, or GED errors.",
        _tsvn_garch_dist_params(),
        :estimate_garch, [:method, :dist, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "garch"],
    )

    _tsvn_reg!(
        "estimate.timeseries.egarch", _handle_estimate_egarch,
        "Estimate an asymmetric exponential EGARCH(p, q) volatility model.",
        _tsvn_garch_dist_params(),
        :estimate_egarch, [:method, :dist, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "egarch", "garch"],
    )

    _tsvn_reg!(
        "estimate.timeseries.gjr-garch", _handle_estimate_gjr_garch,
        "Estimate a threshold-asymmetric GJR-GARCH(p, q) volatility model.",
        _tsvn_garch_dist_params(),
        :estimate_gjr_garch, [:method, :dist, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "gjr-garch", "garch"],
    )

    _tsvn_reg!(
        "estimate.timeseries.aparch", _handle_estimate_aparch,
        "Estimate an Asymmetric Power APARCH(p, q) volatility model.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:garch_order; type = :int, default = 1, description = "GARCH order p >= 1."),
            ParamSpec(:arch_order; type = :int, default = 1, description = "ARCH order q >= 1."),
            ParamSpec(:fix_delta; type = :float, default = nothing, upstream_kwarg = :fix_delta, description = "Optional fixed power parameter delta > 0."),
            ParamSpec(:fix_gamma; type = :float, default = nothing, upstream_kwarg = :fix_gamma, description = "Optional fixed leverage parameter gamma in (-1, 1)."),
            ParamSpec(:method; type = :symbol, default = :mle, choices = ["mle"], upstream_kwarg = :method, description = "Estimation method (mle)."),
            ParamSpec(:max_iter; type = :int, default = 1500, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
        ]),
        :estimate_aparch, [:fix_delta, :fix_gamma, :method, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "aparch", "garch"],
    )

    _tsvn_reg!(
        "estimate.timeseries.igarch", _handle_estimate_igarch,
        "Estimate an Integrated IGARCH(p, q) unit-persistence volatility model.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:garch_order; type = :int, default = 1, description = "GARCH order p >= 1."),
            ParamSpec(:arch_order; type = :int, default = 1, description = "ARCH order q >= 1."),
            ParamSpec(:method; type = :symbol, default = :mle, choices = ["mle"], upstream_kwarg = :method, description = "Estimation method (mle)."),
            ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
        ]),
        :estimate_igarch, [:method, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "igarch", "garch"],
    )

    _tsvn_reg!(
        "estimate.timeseries.cgarch", _handle_estimate_cgarch,
        "Estimate an Engle-Lee permanent-transitory Component GARCH (CGARCH) model.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:method; type = :symbol, default = :mle, choices = ["mle"], upstream_kwarg = :method, description = "Estimation method (mle)."),
            ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
        ]),
        :estimate_cgarch, [:method, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "cgarch", "garch"],
    )

    _tsvn_reg!(
        "estimate.timeseries.figarch", _handle_estimate_figarch,
        "Estimate a Fractionally Integrated long-memory FIGARCH(p, d, q) model.",
        _tsvn_figarch_params(),
        :estimate_figarch, [:d0, :trunc_lag, :dist, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "figarch", "long-memory"],
    )

    _tsvn_reg!(
        "estimate.timeseries.fiegarch", _handle_estimate_fiegarch,
        "Estimate a Fractionally Integrated Exponential FIEGARCH(p, d, q) model.",
        _tsvn_figarch_params(),
        :estimate_fiegarch, [:d0, :trunc_lag, :dist, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "fiegarch", "long-memory"],
    )

    _tsvn_reg!(
        "estimate.timeseries.garch-midas", _handle_estimate_garch_midas,
        "Estimate a mixed-frequency GARCH-MIDAS (Engle-Ghysels-Sohn) volatility model.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:data_lf; type = :string, default = nothing, description = "Optional low-frequency macro driver x_lf data source."),
            ParamSpec(:col_lf; type = :string, default = nothing, description = "Optional column name in --data-lf."),
            ParamSpec(:midas_lags; type = :int, default = 12, upstream_kwarg = :K, description = "Number of MIDAS lags K >= 2."),
            ParamSpec(:freq_ratio; type = :int, required = true, upstream_kwarg = :m, description = "High-to-low frequency ratio m >= 1."),
            ParamSpec(:rv; type = :symbol, default = nothing, choices = ["macro", "realized"], upstream_kwarg = :rv, description = "Long-run variance driver: macro or realized."),
            ParamSpec(:span; type = :symbol, default = :fixed, choices = ["fixed", "rolling"], upstream_kwarg = :span, description = "Long-run span: fixed or rolling."),
            ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations."),
        ]),
        :estimate_garch_midas, [:K, :m, :rv, :span, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "garch-midas", "midas"],
    )

    _tsvn_reg!(
        "estimate.timeseries.sv", _handle_estimate_sv,
        "Estimate a Bayesian Stochastic Volatility (SV) model via Gibbs sampling.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:n_draws; type = :int, default = 2000, upstream_kwarg = :n_draws, description = "Number of posterior draws retained after burn-in."),
            ParamSpec(:burnin; type = :int, default = 1000, upstream_kwarg = :burnin, description = "Number of burn-in draws discarded."),
            ParamSpec(:dist; type = :symbol, default = :normal, choices = ["normal", "student_t"], upstream_kwarg = :dist, description = "Return innovation distribution: normal or student_t."),
            ParamSpec(:leverage; type = :bool, default = false, upstream_kwarg = :leverage, description = "Include leverage correlation between return and volatility shocks."),
            ParamSpec(:quantiles; type = :array_float, default = [0.16, 0.5, 0.84], upstream_kwarg = :quantiles, description = "Posterior volatility quantile levels."),
        ]),
        :estimate_sv, [:n_draws, :burnin, :dist, :leverage, :quantiles, :dates, :rng],
        ["estimate", "timeseries", "volatility", "sv", "bayesian", "mcmc"],
    )

    _tsvn_reg!(
        "estimate.timeseries.ccc", _handle_estimate_ccc,
        "Estimate a Bollerslev Constant Conditional Correlation (CCC) multivariate GARCH model.",
        vcat(_tsvn_matrix_params(), ParamSpec[
            ParamSpec(:garch_order; type = :int, default = 1, description = "Univariate margin GARCH order p >= 1."),
            ParamSpec(:arch_order; type = :int, default = 1, description = "Univariate margin ARCH order q >= 1."),
        ]),
        :estimate_ccc, [:dates],
        ["estimate", "timeseries", "volatility", "mgarch", "ccc"],
    )

    _tsvn_reg!(
        "estimate.timeseries.dcc", _handle_estimate_dcc,
        "Estimate an Engle / Aielli Dynamic Conditional Correlation (DCC) multivariate GARCH model.",
        vcat(_tsvn_matrix_params(), ParamSpec[
            ParamSpec(:garch_order; type = :int, default = 1, description = "Univariate margin GARCH order p >= 1."),
            ParamSpec(:arch_order; type = :int, default = 1, description = "Univariate margin ARCH order q >= 1."),
            ParamSpec(:correction; type = :symbol, default = :none, choices = ["none", "aielli"], upstream_kwarg = :correction, description = "DCC specification: none (Engle) or aielli (cDCC)."),
            ParamSpec(:max_iter; type = :int, default = 2000, upstream_kwarg = :max_iter, description = "Maximum optimizer iterations per stage."),
        ]),
        :estimate_dcc, [:correction, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "mgarch", "dcc"],
    )

    _tsvn_reg!(
        "estimate.timeseries.bekk", _handle_estimate_bekk,
        "Estimate a scalar or diagonal BEKK multivariate GARCH covariance model.",
        vcat(_tsvn_matrix_params(), ParamSpec[
            ParamSpec(:kind; type = :symbol, default = :scalar, choices = ["scalar", "diagonal"], upstream_kwarg = :kind, description = "BEKK structure: scalar or diagonal."),
            ParamSpec(:max_iter; type = :int, default = nothing, upstream_kwarg = :max_iter, description = "Optional optimizer iteration cap."),
        ]),
        :estimate_bekk, [:kind, :max_iter, :dates],
        ["estimate", "timeseries", "volatility", "mgarch", "bekk"],
    )

    _tsvn_reg!(
        "estimate.timeseries.ms", _handle_estimate_ms,
        "Estimate a Markov-Switching mean or regression model via Hamilton EM / MLE.",
        vcat(ParamSpec[
            ParamSpec(:data; type = :string, required = true, description = "Input data source with dependent variable y (and optional regressors X)."),
            ParamSpec(:dep; type = :string, required = true, description = "Dependent variable column name."),
            ParamSpec(:indep; type = :array_string, default = nothing, description = "Optional regressor column names (omit for univariate switching mean)."),
            ParamSpec(:data_x; type = :string, default = nothing, description = "Optional separate data source for regressor matrix X."),
            ParamSpec(:include_intercept; type = :bool, default = true, description = "Prepend intercept column of ones when regressors X are supplied."),
        ], _tsvn_ms_common_params()),
        :estimate_ms, [:k_regimes, :switching_variance, :max_iter, :tol, :xnames, :dates],
        ["estimate", "timeseries", "nonlinear", "markov-switching", "ms", "regime"],
    )

    _tsvn_reg!(
        "estimate.timeseries.ms-ar", _handle_estimate_ms_ar,
        "Estimate a Hamilton Markov-Switching autoregressive MS-AR(p) model.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, description = "Autoregressive order p >= 1."),
        ], _tsvn_ms_common_params()),
        :estimate_ms_ar, [:k_regimes, :switching_variance, :max_iter, :tol, :yname, :dates],
        ["estimate", "timeseries", "nonlinear", "markov-switching", "ms-ar", "regime"],
    )

    _tsvn_reg!(
        "estimate.timeseries.threshold", _handle_estimate_threshold,
        "Estimate a Hansen (2000) two-regime threshold regression with bootstrap linearity test.",
        vcat(ParamSpec[
            ParamSpec(:data; type = :string, required = true, description = "Primary data source with y, regressors X, and threshold variable q."),
            ParamSpec(:dep; type = :string, required = true, description = "Dependent variable column name."),
            ParamSpec(:indep; type = :array_string, default = nothing, description = "Regressor column names (defaults to remaining columns other than dep and threshold_col)."),
            ParamSpec(:threshold_col; type = :string, default = nothing, description = "Threshold variable column name (defaults to last column)."),
            ParamSpec(:data_x; type = :string, default = nothing, description = "Optional separate data source for regressor matrix X."),
            ParamSpec(:data_q; type = :string, default = nothing, description = "Optional separate data source for threshold variable q."),
            ParamSpec(:include_intercept; type = :bool, default = true, description = "Prepend intercept column of ones to X."),
        ], _tsvn_threshold_tail_params()),
        :estimate_threshold, [:trim, :linearity, :n_boot, :conf_level, :het, :rng, :xnames, :qname, :dates],
        ["estimate", "timeseries", "nonlinear", "threshold", "hansen", "regime"],
    )

    _tsvn_reg!(
        "estimate.timeseries.setar", _handle_estimate_setar,
        "Estimate a Self-Exciting Threshold Autoregressive SETAR(p, d) model.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, description = "Autoregressive order p >= 1."),
            ParamSpec(:delay; type = :string, default = "1", upstream_kwarg = :d, description = "Threshold delay ('auto', int >= 1, or range 'a:b')."),
        ], _tsvn_threshold_tail_params()),
        :estimate_setar, [:d, :trim, :linearity, :n_boot, :conf_level, :het, :rng, :dates],
        ["estimate", "timeseries", "nonlinear", "setar", "threshold", "regime"],
    )

    _tsvn_reg!(
        "estimate.timeseries.star", _handle_estimate_star,
        "Estimate a Smooth Transition Autoregressive STAR (LSTR1/LSTR2/ESTR) model.",
        vcat(_tsvn_data_col_params(), ParamSpec[
            ParamSpec(:ar_order; type = :int, default = 1, description = "Autoregressive order p >= 1."),
            ParamSpec(:transition_col; type = :string, default = nothing, upstream_kwarg = :s, description = "Optional transition variable column (omit for self-exciting y_{t-d})."),
            ParamSpec(:data_s; type = :string, default = nothing, description = "Optional separate data source for transition variable s."),
            ParamSpec(:delay; type = :int, default = 1, upstream_kwarg = :d, description = "Transition delay d >= 1 for self-exciting STAR."),
            ParamSpec(:type; type = :symbol, default = :auto, choices = ["auto", "lstr1", "lstr2", "estr"], upstream_kwarg = :type, description = "Transition function: auto, lstr1, lstr2, or estr."),
            ParamSpec(:n_gamma; type = :int, default = 15, upstream_kwarg = :n_gamma, description = "Grid resolution for transition slope gamma."),
            ParamSpec(:n_c; type = :int, default = 15, upstream_kwarg = :n_c, description = "Grid resolution for transition threshold c."),
            ParamSpec(:max_iter; type = :int, default = 1000, upstream_kwarg = :max_iter, description = "Maximum LBFGS iterations for NLS refinement."),
        ]),
        :estimate_star, [:s, :d, :type, :n_gamma, :n_c, :max_iter, :dates],
        ["estimate", "timeseries", "nonlinear", "star", "lstr", "estr", "regime"],
    )

    return nothing
end
