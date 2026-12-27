# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

_tsfs_window_choices()::Vector{String} = String[
    "rectangular", "bartlett", "hann", "hanning", "hamming", "blackman", "tukey", "flat_top",
]

function _tsfs_data_col_params()::Vector{ParamSpec}
    return ParamSpec[
        ParamSpec(:data; type = :string, required = true,
            description = "Input data path (.csv, .tsv, .json, .jld2, :example, \$node, or inline JSON array)."),
        ParamSpec(:col; type = :string, default = nothing,
            description = "Optional variable column name (defaults to first numeric column)."),
    ]
end

function _tsfs_two_series_params()::Vector{ParamSpec}
    return ParamSpec[
        ParamSpec(:data; type = :string, required = true,
            description = "Primary data source containing both series (or first series x when --data-y is given)."),
        ParamSpec(:data_y; type = :string, default = nothing,
            description = "Optional separate data source for the second series y."),
        ParamSpec(:col_x; type = :string, default = nothing,
            description = "Column name for first series x (defaults to first numeric column)."),
        ParamSpec(:col_y; type = :string, default = nothing,
            description = "Column name for second series y (defaults to second column in --data, or first in --data-y)."),
    ]
end

function _tsfs_find_col(col::String, names::Vector{String}, field::String)::Int
    pos = findfirst(==(col), names)
    pos === nothing && throw(FrdcError(
        "data/missing-column",
        "Column '$(col)' not found in input data.";
        exit_code = 3,
        field = field,
        expected = join(names, ", "),
        got = col,
    ))
    return pos
end

function _tsfs_load_two_series(
    params::Dict{Symbol,Any},
    ctx::ExecutionContext,
)::Tuple{Vector{Float64},Vector{Float64}}
    data_y = params[:data_y]
    col_x = params[:col_x]
    col_y = params[:col_y]
    if data_y !== nothing
        x, _ = load_vector_input(params[:data]; ctx = ctx, col = col_x)
        y, _ = load_vector_input(data_y; ctx = ctx, col = col_y)
        return (x, y)
    end
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    ncols = size(mat, 2)
    ncols >= 2 || throw(FrdcError(
        "data/insufficient-columns",
        "Two-series spectral analysis requires at least 2 numeric columns in '$(params[:data])' (or pass --data-y).";
        exit_code = 3,
        retryable = true,
        field = "data",
        expected = ">= 2 numeric columns or separate --data-y",
        got = "$(ncols) column(s)",
        fix_hint = "Supply a dataset with at least 2 numeric columns or specify --data-y.",
    ))
    ix = col_x === nothing ? 1 : _tsfs_find_col(col_x, names, "col_x")
    iy = col_y === nothing ? (ix == 1 ? 2 : 1) : _tsfs_find_col(col_y, names, "col_y")
    return (vec(mat[:, ix]), vec(mat[:, iy]))
end

function _tsfs_parse_int_or_auto(raw::String, field::String, op_id::String)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    v = tryparse(Int, s)
    if v === nothing || v < 0
        throw(FrdcError(
            "usage/invalid-type",
            "Invalid value '$(raw)' for '$(field)' in '$(op_id)': expected 'auto' or non-negative integer.";
            exit_code = 2,
            retryable = true,
            field = field,
            expected = "auto or integer >= 0",
            got = raw,
            fix_hint = "Pass 'auto' or a non-negative integer for --$(replace(field, "_" => "-")).",
        ))
    end
    return v
end

function _tsfs_parse_x13_model(raw::String)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    parts = [strip(p) for p in split(s, ",") if !isempty(strip(p))]
    if length(parts) != 6
        throw(FrdcError(
            "usage/invalid-type",
            "Invalid X-13 ARIMA model '$(raw)': expected 'auto' or 6 comma-separated integers 'p,d,q,P,D,Q'.";
            exit_code = 2,
            retryable = true,
            field = "model",
            expected = "auto or p,d,q,P,D,Q",
            got = raw,
            fix_hint = "Example: --model auto or --model 0,1,1,0,1,1.",
        ))
    end
    vals = Int[]
    for tok in parts
        v = tryparse(Int, tok)
        if v === nothing || v < 0
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid integer '$(tok)' in X-13 --model '$(raw)'.";
                exit_code = 2,
                retryable = true,
                field = "model",
                expected = "six non-negative integers",
                got = tok,
            ))
        end
        push!(vals, v)
    end
    return (vals[1], vals[2], vals[3], vals[4], vals[5], vals[6])
end

function _handle_filter_hp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    return MEM.filter_hp(y; lambda = params[:lambda], dkw...)
end

function _handle_filter_hamilton(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    return MEM.filter_hamilton(y; h = params[:horizon], p = params[:lags], dkw...)
end

function _handle_filter_beveridge_nelson(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    p_val = _tsfs_parse_int_or_auto(params[:ar_order], "ar_order", "filter.beveridge-nelson")
    q_val = _tsfs_parse_int_or_auto(params[:ma_order], "ma_order", "filter.beveridge-nelson")
    return MEM.filter_beveridge_nelson(
        y;
        method = params[:method],
        p = p_val,
        q = q_val,
        max_terms = params[:max_terms],
        cycle_order = params[:cycle_order],
        dkw...,
    )
end

function _handle_filter_baxter_king(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    return MEM.filter_baxter_king(y; pl = params[:pl], pu = params[:pu], K = params[:truncation], dkw...)
end

function _handle_filter_boosted_hp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    return MEM.filter_boosted_hp(
        y;
        lambda = params[:lambda],
        stopping = params[:stopping],
        max_iter = params[:max_iter],
        alpha = params[:alpha],
        dkw...,
    )
end

function _handle_filter_bandpass(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    dts = _v220_extract_ts_dates(params[:data], ctx)
    dkw = (dts !== nothing && length(dts) == length(y)) ? (; dates = dts) : (;)
    return MEM.filter_bandpass(y, params[:f_low], params[:f_high]; dkw...)
end

function _handle_filter_x13(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    st = params[:start]
    length(st) == 2 || throw(FrdcError(
        "usage/invalid-type",
        "Parameter 'start' must contain exactly 2 integers [year, period], got $(length(st)).";
        exit_code = 2,
        retryable = true,
        field = "start",
        expected = "[year, period]",
        got = string(st),
    ))
    model_val = _tsfs_parse_x13_model(params[:model])
    return MEM.filter_x13(
        y;
        frequency = params[:frequency],
        method = params[:method],
        start = (st[1], st[2]),
        transform = params[:transform],
        model = model_val,
        trading_day = params[:trading_day],
        easter = params[:easter],
        easter_window = params[:easter_window],
        outliers = params[:outliers],
        critical_value = params[:critical_value],
    )
end

function _handle_spectral_acf(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.acf(y; lags = params[:lags], conf_level = params[:conf_level])
end

function _handle_spectral_pacf(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.pacf(y; lags = params[:lags], method = params[:method], conf_level = params[:conf_level])
end

function _handle_spectral_ccf(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    x, y = _tsfs_load_two_series(params, ctx)
    return MEM.ccf(x, y; lags = params[:lags], conf_level = params[:conf_level])
end

function _handle_spectral_density(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    meth = params[:method]
    cl = params[:conf_level]
    if meth == :welch
        return MEM.spectral_density(
            y;
            method = :welch,
            window = params[:window] === nothing ? :hann : params[:window],
            segment_length = params[:segment_length] === nothing ? 0 : params[:segment_length],
            overlap = params[:overlap] === nothing ? 0.5 : params[:overlap],
            conf_level = cl,
        )
    elseif meth == :smoothed
        return MEM.spectral_density(
            y;
            method = :smoothed,
            window = params[:window] === nothing ? :rectangular : params[:window],
            bandwidth = params[:bandwidth] === nothing ? 0 : params[:bandwidth],
            conf_level = cl,
        )
    end
    return MEM.spectral_density(
        y;
        method = :ar,
        order = params[:ar_order] === nothing ? 0 : params[:ar_order],
        n_freq = params[:n_freq] === nothing ? 256 : params[:n_freq],
        conf_level = cl,
    )
end

function _handle_spectral_periodogram(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.periodogram(y; window = params[:window], conf_level = params[:conf_level])
end

function _handle_spectral_cross(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    x, y = _tsfs_load_two_series(params, ctx)
    return MEM.cross_spectrum(
        x, y;
        window = params[:window],
        segment_length = params[:segment_length],
        overlap = params[:overlap],
    )
end

function _handle_spectral_coherence(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    x, y = _tsfs_load_two_series(params, ctx)
    freq, coh = MEM.coherence(
        x, y;
        window = params[:window],
        segment_length = params[:segment_length],
        overlap = params[:overlap],
    )
    return (freq = Float64.(freq), coherence = Float64.(coh))
end

function _handle_spectral_transfer(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.transfer_function(
        params[:filter];
        lambda = params[:lambda],
        K = params[:truncation],
        pl = params[:pl],
        pu = params[:pu],
        h = params[:horizon],
        n_freq = params[:n_freq],
    )
end

function _handle_spectral_band_power(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    obj isa MEM.SpectralDensityResult || throw(FrdcError(
        "data/wrong-kind",
        "Operation 'spectral.band-power' requires a SpectralDensityResult handle, got $(nameof(typeof(obj))).";
        exit_code = 3,
        retryable = true,
        field = "handle",
        expected = "SpectralDensityResult",
        got = string(nameof(typeof(obj))),
        fix_hint = "Save a spectral.density or spectral.periodogram result to .jld2 and pass it via --handle.",
    ))
    pw = MEM.band_power(obj, params[:f_low], params[:f_high])
    return (band_power = Float64(pw), f_low = Float64(params[:f_low]), f_high = Float64(params[:f_high]))
end

function _handle_select_arima_order(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _ = load_vector_input(params[:data]; ctx = ctx, col = params[:col])
    return MEM.select_arima_order(
        y,
        params[:max_p],
        params[:max_q];
        criterion = params[:criterion],
        d = params[:diff_order],
        method = params[:method],
        include_intercept = params[:include_intercept],
    )
end

"""
    register_timeseries_filter_spectral_ops!()

Register all 7 trend-cycle/seasonal filters, 9 spectral/autocorrelation operations,
and ARIMA order selection under the `:timeseries` pillar.
"""
function register_timeseries_filter_spectral_ops!()::Nothing
    win_choices = _tsfs_window_choices()

    register_op!(OpSpec(
        "filter.hp", _handle_filter_hp;
        pillar = :timeseries,
        summary = "Hodrick-Prescott trend-cycle decomposition filter.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:lambda; type = :float, default = 1600.0, upstream_kwarg = :lambda,
                description = "HP smoothing parameter (1600 quarterly, 14400 monthly, 6.25 annual)."),
        ]),
        upstream_fn = :filter_hp, upstream_kwargs = [:lambda, :dates],
        produces_handle = true, supports_plot = true,
        tags = ["filter", "hp", "hodrick-prescott", "trend", "cycle", "timeseries"],
    ))

    register_op!(OpSpec(
        "filter.hamilton", _handle_filter_hamilton;
        pillar = :timeseries,
        summary = "Hamilton (2018) regression-based trend-cycle filter.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:horizon; type = :int, default = 8, upstream_kwarg = :h,
                description = "Forecast horizon h (default 8 for quarterly data)."),
            ParamSpec(:lags; type = :int, default = 4, upstream_kwarg = :p,
                description = "Number of autoregressive lags p (default 4)."),
        ]),
        upstream_fn = :filter_hamilton, upstream_kwargs = [:h, :p, :dates],
        produces_handle = true, supports_plot = true,
        tags = ["filter", "hamilton", "trend", "cycle", "timeseries"],
    ))

    register_op!(OpSpec(
        "filter.beveridge-nelson", _handle_filter_beveridge_nelson;
        pillar = :timeseries,
        summary = "Beveridge-Nelson permanent-transitory decomposition via ARIMA or correlated state-space.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:method; type = :symbol, default = :arima, choices = ["arima", "statespace"],
                upstream_kwarg = :method, description = "Decomposition method: arima or statespace."),
            ParamSpec(:ar_order; type = :string, default = "auto", upstream_kwarg = :p,
                description = "AR order for differenced series ('auto' or integer >= 0)."),
            ParamSpec(:ma_order; type = :string, default = "auto", upstream_kwarg = :q,
                description = "MA order for differenced series ('auto' or integer >= 0)."),
            ParamSpec(:max_terms; type = :int, default = 500, upstream_kwarg = :max_terms,
                description = "Maximum psi-weights for MA(infinity) truncation."),
            ParamSpec(:cycle_order; type = :int, default = 2, upstream_kwarg = :cycle_order,
                description = "AR order for cyclical component under statespace method (1 or 2)."),
        ]),
        upstream_fn = :filter_beveridge_nelson,
        upstream_kwargs = [:method, :p, :q, :max_terms, :cycle_order, :dates],
        produces_handle = true, supports_plot = true,
        tags = ["filter", "beveridge-nelson", "trend", "cycle", "decomposition", "timeseries"],
    ))

    register_op!(OpSpec(
        "filter.baxter-king", _handle_filter_baxter_king;
        pillar = :timeseries,
        summary = "Baxter-King symmetric moving-average bandpass filter.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:pl; type = :int, default = 6, upstream_kwarg = :pl,
                description = "Minimum cycle period (default 6 quarters)."),
            ParamSpec(:pu; type = :int, default = 32, upstream_kwarg = :pu,
                description = "Maximum cycle period (default 32 quarters)."),
            ParamSpec(:truncation; type = :int, default = 12, upstream_kwarg = :K,
                description = "Symmetric MA truncation lag K (default 12)."),
        ]),
        upstream_fn = :filter_baxter_king, upstream_kwargs = [:pl, :pu, :K, :dates],
        produces_handle = true, supports_plot = true,
        tags = ["filter", "baxter-king", "bandpass", "cycle", "timeseries"],
    ))

    register_op!(OpSpec(
        "filter.boosted-hp", _handle_filter_boosted_hp;
        pillar = :timeseries,
        summary = "Phillips-Shi (2021) iterative boosted Hodrick-Prescott filter.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:lambda; type = :float, default = 1600.0, upstream_kwarg = :lambda,
                description = "HP smoothing parameter."),
            ParamSpec(:stopping; type = :symbol, default = :bic, choices = ["bic", "adf", "fixed"],
                upstream_kwarg = :stopping, description = "Boosting stopping rule: bic, adf (requires T >= 20), or fixed."),
            ParamSpec(:max_iter; type = :int, default = 100, upstream_kwarg = :max_iter,
                description = "Maximum boosting iterations."),
            ParamSpec(:alpha; type = :float, default = 0.05, upstream_kwarg = :alpha,
                description = "Significance level for ADF stopping rule."),
        ]),
        upstream_fn = :filter_boosted_hp, upstream_kwargs = [:lambda, :stopping, :max_iter, :alpha, :dates],
        produces_handle = true, supports_plot = true,
        tags = ["filter", "boosted-hp", "hp", "trend", "cycle", "timeseries"],
    ))

    register_op!(OpSpec(
        "filter.bandpass", _handle_filter_bandpass;
        pillar = :timeseries,
        summary = "Ideal frequency-domain FFT bandpass filter over [f_low, f_high] radians.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:f_low; type = :float, default = 2pi / 32,
                description = "Lower cutoff angular frequency in radians [0, pi)."),
            ParamSpec(:f_high; type = :float, default = 2pi / 6,
                description = "Upper cutoff angular frequency in radians (f_low, pi]."),
        ]),
        upstream_fn = :filter_bandpass, upstream_kwargs = [:dates],
        produces_handle = true, supports_plot = true,
        tags = ["filter", "bandpass", "fft", "spectral", "cycle", "timeseries"],
    ))

    register_op!(OpSpec(
        "filter.x13", _handle_filter_x13;
        pillar = :timeseries,
        summary = "X-13ARIMA-SEATS / X-11 seasonal adjustment decomposition.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:frequency; type = :int, default = 12, upstream_kwarg = :frequency,
                description = "Seasonal frequency (4 quarterly or 12 monthly)."),
            ParamSpec(:method; type = :symbol, default = :seats, choices = ["seats", "x11"],
                upstream_kwarg = :method, description = "Seasonal decomposition method: seats or x11."),
            ParamSpec(:start; type = :array_int, default = [1, 1], upstream_kwarg = :start,
                description = "Start date as [year, period]."),
            ParamSpec(:transform; type = :symbol, default = :auto, choices = ["auto", "log", "none"],
                upstream_kwarg = :transform, description = "Pre-transformation mode: auto, log, or none."),
            ParamSpec(:model; type = :string, default = "auto", upstream_kwarg = :model,
                description = "SARIMA specification: 'auto' or 'p,d,q,P,D,Q'."),
            ParamSpec(:trading_day; type = :bool, default = false, upstream_kwarg = :trading_day,
                description = "Include trading-day calendar regressors."),
            ParamSpec(:easter; type = :bool, default = false, upstream_kwarg = :easter,
                description = "Include Easter holiday effect regressor."),
            ParamSpec(:easter_window; type = :int, default = 8, upstream_kwarg = :easter_window,
                description = "Easter regressor window length in days."),
            ParamSpec(:outliers; type = :bool, default = true, upstream_kwarg = :outliers,
                description = "Perform automatic outlier detection."),
            ParamSpec(:critical_value; type = :float, default = 0.0, upstream_kwarg = :critical_value,
                description = "Outlier detection critical value (0.0 for automatic)."),
        ]),
        upstream_fn = :filter_x13,
        upstream_kwargs = [
            :frequency, :method, :start, :transform, :model,
            :trading_day, :easter, :easter_window, :outliers, :critical_value,
        ],
        produces_handle = true, supports_plot = true,
        tags = ["filter", "x13", "seasonal", "seats", "x11", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.acf", _handle_spectral_acf;
        pillar = :timeseries,
        summary = "Sample autocorrelation function (ACF) with confidence bands and Ljung-Box Q statistics.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:lags; type = :int, default = 0, upstream_kwarg = :lags,
                description = "Maximum lag (0 selects min(n-1, round(10*log10(n))))."),
            ParamSpec(:conf_level; type = :float, default = 0.68, upstream_kwarg = :conf_level,
                description = "Confidence level for white-noise bands."),
        ]),
        upstream_fn = :acf, upstream_kwargs = [:lags, :conf_level],
        produces_handle = true, supports_plot = true,
        tags = ["spectral", "acf", "autocorrelation", "correlogram", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.pacf", _handle_spectral_pacf;
        pillar = :timeseries,
        summary = "Partial autocorrelation function (PACF) via Levinson-Durbin or OLS.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:lags; type = :int, default = 0, upstream_kwarg = :lags,
                description = "Maximum lag (0 for automatic selection)."),
            ParamSpec(:method; type = :symbol, default = :levinson, choices = ["levinson", "ols"],
                upstream_kwarg = :method, description = "PACF estimation method: levinson or ols."),
            ParamSpec(:conf_level; type = :float, default = 0.68, upstream_kwarg = :conf_level,
                description = "Confidence level for white-noise bands."),
        ]),
        upstream_fn = :pacf, upstream_kwargs = [:lags, :method, :conf_level],
        produces_handle = true, supports_plot = true,
        tags = ["spectral", "pacf", "autocorrelation", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.ccf", _handle_spectral_ccf;
        pillar = :timeseries,
        summary = "Sample cross-correlation function (CCF) between two time series.",
        params = vcat(_tsfs_two_series_params(), ParamSpec[
            ParamSpec(:lags; type = :int, default = 0, upstream_kwarg = :lags,
                description = "Maximum positive and negative lag (0 for automatic)."),
            ParamSpec(:conf_level; type = :float, default = 0.68, upstream_kwarg = :conf_level,
                description = "Confidence level for significance bands."),
        ]),
        upstream_fn = :ccf, upstream_kwargs = [:lags, :conf_level],
        produces_handle = true, supports_plot = true,
        tags = ["spectral", "ccf", "cross-correlation", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.density", _handle_spectral_density;
        pillar = :timeseries,
        summary = "Estimate power spectral density via Welch, kernel-smoothed periodogram, or Burg AR.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:method; type = :symbol, default = :welch, choices = ["welch", "smoothed", "ar"],
                upstream_kwarg = :method, description = "Spectral density estimator: welch, smoothed, or ar."),
            ParamSpec(:window; type = :symbol, default = nothing, choices = win_choices,
                description = "Data taper window for welch or smoothed estimators."),
            ParamSpec(:conf_level; type = :float, default = 0.68,
                description = "Confidence level for chi-squared spectral density intervals."),
            ParamSpec(:segment_length; type = :int, default = nothing,
                description = "Segment length for Welch method (0 for automatic)."),
            ParamSpec(:overlap; type = :float, default = nothing,
                description = "Segment overlap fraction in [0, 1) for Welch method."),
            ParamSpec(:bandwidth; type = :int, default = nothing,
                description = "Daniell kernel half-width for smoothed method (0 for automatic)."),
            ParamSpec(:ar_order; type = :int, default = nothing,
                description = "Burg AR order for ar method (0 selects by AIC)."),
            ParamSpec(:n_freq; type = :int, default = nothing,
                description = "Number of angular frequency grid points for ar method."),
        ]),
        upstream_fn = :spectral_density, upstream_kwargs = [:method],
        produces_handle = true, supports_plot = true,
        tags = ["spectral", "density", "welch", "frequency", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.periodogram", _handle_spectral_periodogram;
        pillar = :timeseries,
        summary = "Compute raw or tapered FFT periodogram with chi-squared confidence intervals.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:window; type = :symbol, default = :rectangular, choices = win_choices,
                upstream_kwarg = :window, description = "Data taper window (default rectangular)."),
            ParamSpec(:conf_level; type = :float, default = 0.68, upstream_kwarg = :conf_level,
                description = "Confidence level for chi-squared intervals."),
        ]),
        upstream_fn = :periodogram, upstream_kwargs = [:window, :conf_level],
        produces_handle = true, supports_plot = true,
        tags = ["spectral", "periodogram", "fft", "frequency", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.cross", _handle_spectral_cross;
        pillar = :timeseries,
        summary = "Estimate Welch cross-spectral density, co-spectrum, quadrature, coherence, and phase.",
        params = vcat(_tsfs_two_series_params(), ParamSpec[
            ParamSpec(:window; type = :symbol, default = :hann, choices = win_choices,
                upstream_kwarg = :window, description = "Data taper window (default hann)."),
            ParamSpec(:segment_length; type = :int, default = 0, upstream_kwarg = :segment_length,
                description = "Segment length (0 for automatic)."),
            ParamSpec(:overlap; type = :float, default = 0.5, upstream_kwarg = :overlap,
                description = "Segment overlap fraction in [0, 1)."),
        ]),
        upstream_fn = :cross_spectrum, upstream_kwargs = [:window, :segment_length, :overlap],
        produces_handle = true, supports_plot = true,
        tags = ["spectral", "cross-spectrum", "coherence", "phase", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.coherence", _handle_spectral_coherence;
        pillar = :timeseries,
        summary = "Compute squared coherence spectrum between two time series.",
        params = vcat(_tsfs_two_series_params(), ParamSpec[
            ParamSpec(:window; type = :symbol, default = :hann, choices = win_choices,
                description = "Data taper window (default hann)."),
            ParamSpec(:segment_length; type = :int, default = 0,
                description = "Segment length (0 for automatic)."),
            ParamSpec(:overlap; type = :float, default = 0.5,
                description = "Segment overlap fraction in [0, 1)."),
        ]),
        upstream_fn = :coherence, upstream_kwargs = Symbol[],
        tags = ["spectral", "coherence", "cross-spectrum", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.transfer", _handle_spectral_transfer;
        pillar = :timeseries,
        summary = "Analytical frequency-domain transfer function (gain and phase) of HP, Baxter-King, or Hamilton filters.",
        params = ParamSpec[
            ParamSpec(:filter; type = :symbol, required = true,
                choices = ["hp", "baxter_king", "hamilton"],
                description = "Filter family: hp, baxter_king, or hamilton."),
            ParamSpec(:lambda; type = :float, default = 1600.0, upstream_kwarg = :lambda,
                description = "HP smoothing parameter (used when filter=hp)."),
            ParamSpec(:truncation; type = :int, default = 12, upstream_kwarg = :K,
                description = "Baxter-King truncation lag K (used when filter=baxter_king)."),
            ParamSpec(:pl; type = :float, default = 6.0, upstream_kwarg = :pl,
                description = "Baxter-King minimum oscillation period (>= 2)."),
            ParamSpec(:pu; type = :float, default = 32.0, upstream_kwarg = :pu,
                description = "Baxter-King maximum oscillation period (> pl)."),
            ParamSpec(:horizon; type = :int, default = 8, upstream_kwarg = :h,
                description = "Hamilton horizon h (used when filter=hamilton)."),
            ParamSpec(:n_freq; type = :int, default = 256, upstream_kwarg = :n_freq,
                description = "Number of angular frequency grid points in [0, pi]."),
        ],
        upstream_fn = :transfer_function, upstream_kwargs = [:lambda, :K, :pl, :pu, :h, :n_freq],
        produces_handle = true, supports_plot = true,
        tags = ["spectral", "transfer-function", "filter", "gain", "phase", "timeseries"],
    ))

    register_op!(OpSpec(
        "spectral.band-power", _handle_spectral_band_power;
        pillar = :timeseries,
        summary = "Integrate power of a SpectralDensityResult handle over frequency band [f_low, f_high].",
        params = ParamSpec[
            ParamSpec(:handle; type = :handle, required = true,
                description = "Handle to a SpectralDensityResult (.jld2, workspace.jld2#key, or \$node)."),
            ParamSpec(:f_low; type = :float, default = 2pi / 32,
                description = "Lower angular frequency bound in radians [0, pi)."),
            ParamSpec(:f_high; type = :float, default = 2pi / 6,
                description = "Upper angular frequency bound in radians (f_low, pi]."),
        ],
        upstream_fn = :band_power, upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["spectral", "band-power", "variance", "frequency", "timeseries"],
    ))

    register_op!(OpSpec(
        "select.arima-order", _handle_select_arima_order;
        pillar = :timeseries,
        summary = "Select optimal ARMA/ARIMA (p, q) orders via AIC/BIC grid search.",
        params = vcat(_tsfs_data_col_params(), ParamSpec[
            ParamSpec(:max_p; type = :int, default = 3,
                description = "Maximum AR order to evaluate."),
            ParamSpec(:max_q; type = :int, default = 3,
                description = "Maximum MA order to evaluate."),
            ParamSpec(:diff_order; type = :int, default = 0, upstream_kwarg = :d,
                description = "Integration order d (0 for ARMA)."),
            ParamSpec(:criterion; type = :symbol, default = :bic, choices = ["aic", "bic"],
                upstream_kwarg = :criterion, description = "Information criterion: aic or bic."),
            ParamSpec(:method; type = :symbol, default = :css_mle, choices = ["css", "mle", "css_mle"],
                upstream_kwarg = :method, description = "ARIMA estimation method: css, mle, or css_mle."),
            ParamSpec(:include_intercept; type = :bool, default = true, upstream_kwarg = :include_intercept,
                description = "Include constant intercept term."),
        ]),
        upstream_fn = :select_arima_order,
        upstream_kwargs = [:criterion, :d, :method, :include_intercept],
        produces_handle = true, supports_plot = true,
        tags = ["select", "arima", "arma", "order-selection", "aic", "bic", "timeseries"],
    ))

    return nothing
end
