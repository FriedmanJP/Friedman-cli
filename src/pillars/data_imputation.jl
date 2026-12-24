# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _IMPUTE_METHOD_CHOICES = [
    "auto",
    "locf", "nocb", "linear", "pchip", "cubic_spline", "akima",
    "moving_median", "moving_mean",
    "kalman_level", "kalman_trend", "kalman_bsm", "kalman_arima",
    "dfm", "em_pca", "gdfm", "fhlz",
    "mean", "median", "group_mean", "group_median", "hot_deck",
    "knn", "em_mvn", "pmm", "mice",
    "panel_em_pca", "mc_nnm",
]

const _MI_METHOD_CHOICES = [
    "auto", "mice", "pmm", "em_mvn", "dfm",
    "kalman_trend", "kalman_bsm", "kalman_arima", "mc_nnm_boot", "hot_deck",
]

const _IMPUTE_EXTRA_ALLOWED_KEYS = (
    "window", "s", "seasonal", "order", "p", "d", "q",
    "groups", "bandwidth", "p_max", "n_perm", "n_lags_proj",
    "max_iter", "tol", "mice_continuous",
)

function _di_validate_limits(op_id::String, lo::Float64, hi::Float64)::Tuple{Float64,Float64}
    (isfinite(lo) && isfinite(hi) && 0.0 <= lo < hi <= 1.0) || throw(FrdcError(
        "usage/out-of-range",
        "Quantile limits must satisfy 0 <= lower < upper <= 1, got ($(lo), $(hi)).";
        exit_code = 2,
        retryable = true,
        field = "lower",
        expected = "0 <= lower < upper <= 1",
        got = "($(lo), $(hi))",
        schema_ref = "frdc://schema/$(op_id)",
    ))
    return (lo, hi)
end

function _di_parse_impute_extra(raw)::Vector{Pair{Symbol,Any}}
    raw === nothing && return Pair{Symbol,Any}[]
    raw isa AbstractDict || throw(FrdcError(
        "usage/invalid-type",
        "Parameter '--extra' must be a JSON object of method-specific imputation options.";
        exit_code = 2,
        retryable = true,
        field = "extra",
        schema_ref = "frdc://schema/data.impute",
    ))
    kws = Pair{Symbol,Any}[]
    for (k_raw, v) in pairs(raw)
        k = string(k_raw)
        k in _IMPUTE_EXTRA_ALLOWED_KEYS || throw(FrdcError(
            "usage/unknown-param",
            "Unsupported extra imputation option '$(k)'.";
            exit_code = 2,
            retryable = true,
            field = "extra",
            expected = join(_IMPUTE_EXTRA_ALLOWED_KEYS, ", "),
            got = k,
            schema_ref = "frdc://schema/data.impute",
        ))
        sym = Symbol(k)
        val = if sym in (:seasonal, :mice_continuous) && v isa AbstractString
            Symbol(strip(v))
        elseif sym === :order && v isa AbstractVector
            Tuple(Int(x) for x in v)
        elseif sym === :groups && v isa AbstractVector
            Any[x isa AbstractString ? String(x) : x for x in v]
        elseif sym in (:window, :s, :p, :d, :q, :bandwidth, :p_max, :n_perm, :n_lags_proj, :max_iter) && v isa Real && !(v isa Bool)
            Int(v)
        elseif sym === :tol && v isa Real && !(v isa Bool)
            Float64(v)
        else
            v
        end
        push!(kws, sym => val)
    end
    return kws
end

function _handle_data_outliers(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.outliers", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.detect_outliers(
        d;
        method = params[:method],
        threshold = params[:threshold],
        skip_binary = params[:skip_binary],
        by_group = params[:by_group],
        by_time = params[:by_time],
        vars = _de_parse_var_list(params[:vars], d),
    )
end

function _handle_data_clean_outliers(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.clean-outliers", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.clean_outliers(
        d;
        method = params[:method],
        threshold = params[:threshold],
        action = params[:action],
        window = params[:window],
        skip_binary = params[:skip_binary],
        by_group = params[:by_group],
        by_time = params[:by_time],
        vars = _de_parse_var_list(params[:vars], d),
    )
end

function _handle_data_winsorize(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.winsorize", "TimeSeriesData, PanelData, or CrossSectionData", d)
    lims = _di_validate_limits("data.winsorize", params[:lower], params[:upper])
    return MEM.winsorize_data(
        d;
        limits = lims,
        by_group = params[:by_group],
        by_time = params[:by_time],
        weights = params[:weights],
        skip_binary = params[:skip_binary],
        vars = _de_parse_var_list(params[:vars], d),
    )
end

function _handle_data_trim(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.trim", "TimeSeriesData, PanelData, or CrossSectionData", d)
    lims = _di_validate_limits("data.trim", params[:lower], params[:upper])
    return MEM.trim_data(
        d;
        limits = lims,
        by_group = params[:by_group],
        by_time = params[:by_time],
        weights = params[:weights],
        skip_binary = params[:skip_binary],
        vars = _de_parse_var_list(params[:vars], d),
        drop_rows = params[:drop_rows],
    )
end

function _handle_data_diagnose_missing(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.diagnose-missing", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.diagnose_missing(d)
end

function _handle_data_impute(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.impute", "TimeSeriesData, PanelData, or CrossSectionData", d)
    extra_kws = _di_parse_impute_extra(params[:extra])
    return MEM.impute_data(
        d;
        method = params[:method],
        vars = _de_parse_var_list(params[:vars], d),
        max_gap = params[:max_gap],
        fill_edges = params[:fill_edges],
        preserve_domain = params[:preserve_domain],
        return_result = params[:return_result],
        r = params[:factors],
        k = params[:neighbors],
        k_donors = params[:k_donors],
        max_cycles = params[:max_cycles],
        lambda = params[:lambda],
        tcode_transform = params[:tcode_transform],
        rng = ctx.rng,
        seed = params[:seed],
        extra_kws...,
    )
end

function _handle_data_impute_multiple(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.impute-multiple", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.impute_multiple(
        d;
        M = params[:n_imputations],
        method = params[:method],
        vars = _de_parse_var_list(params[:vars], d),
        max_cycles = params[:max_cycles],
        k_donors = params[:k_donors],
        continuous_method = params[:continuous_method],
        preserve_domain = params[:preserve_domain],
        r = params[:factors],
        p = params[:lags],
        lambda = params[:lambda],
        tcode_transform = params[:tcode_transform],
        fill_edges = params[:fill_edges],
        max_gap = params[:max_gap],
        s = params[:seasonal_period],
        seasonal = params[:seasonal],
        p_ar = params[:p_ar],
        d_ar = params[:d_ar],
        q_ar = params[:q_ar],
        rng = ctx.rng,
        seed = params[:seed],
        threaded = params[:threaded],
    )
end

function _handle_data_pool_mi(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    refs = params[:handles]
    length(refs) >= 2 || throw(FrdcError(
        "usage/out-of-range",
        "data.pool-mi requires at least 2 fitted model handles, got $(length(refs)).";
        exit_code = 2,
        retryable = true,
        field = "handles",
        expected = ">= 2 model handle references",
        got = string(length(refs)),
        schema_ref = "frdc://schema/data.pool-mi",
    ))
    models = Any[_load_source_object(ref, ctx) for ref in refs]
    return MEM.pool_mi(
        models;
        conf_level = params[:conf_level],
        dof_complete = params[:dof_complete],
        method = params[:method],
    )
end

"""
    register_data_imputation_ops!()

Register the 8 MacroEconometricModels v2.2.0 outlier, missing-diagnostics,
single/multiple imputation, and Rubin pooling operations under pillar `:data`.
"""
function register_data_imputation_ops!()::Nothing
    kind_3 = ["timeseries", "panel", "cross-section"]

    register_op!(OpSpec(
        "data.outliers",
        _handle_data_outliers;
        pillar = :data,
        summary = "Detect outliers via IQR, MAD, or z-score rules and return an OutlierDiagnostic.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:method; type = :symbol, default = :iqr, choices = ["iqr", "mad", "zscore"], description = "Outlier detection criterion.", upstream_kwarg = :method),
            ParamSpec(:threshold; type = :float, default = 10.0, exclusive_min = 0.0, description = "Strictly positive detection threshold.", upstream_kwarg = :threshold),
            ParamSpec(:skip_binary; type = :bool, default = true, description = "Skip binary 0/1 indicator columns.", upstream_kwarg = :skip_binary),
            ParamSpec(:by_group; type = :bool, default = false, description = "Compute thresholds separately per panel group.", upstream_kwarg = :by_group),
            ParamSpec(:by_time; type = :bool, default = false, description = "Compute thresholds separately per panel period.", upstream_kwarg = :by_time),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to inspect.", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :detect_outliers,
        upstream_kwargs = [:method, :threshold, :skip_binary, :by_group, :by_time, :vars],
        accepts_handle = true,
        produces_handle = true,
        tags = ["data", "outliers", "diagnostics", "quality"],
    ))

    register_op!(OpSpec(
        "data.clean-outliers",
        _handle_data_clean_outliers;
        pillar = :data,
        summary = "Replace detected outliers with NaN, clipped bounds, global median, or local median.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:method; type = :symbol, default = :iqr, choices = ["iqr", "mad", "zscore"], description = "Outlier detection criterion.", upstream_kwarg = :method),
            ParamSpec(:threshold; type = :float, default = 10.0, exclusive_min = 0.0, description = "Strictly positive detection threshold.", upstream_kwarg = :threshold),
            ParamSpec(:action; type = :symbol, default = :nan, choices = ["nan", "clip", "median", "local_median"], description = "Remediation action for flagged outliers.", upstream_kwarg = :action),
            ParamSpec(:window; type = :int, default = 5, min_val = 1.0, description = "Window width for local_median replacement.", upstream_kwarg = :window),
            ParamSpec(:skip_binary; type = :bool, default = true, description = "Skip binary 0/1 indicator columns.", upstream_kwarg = :skip_binary),
            ParamSpec(:by_group; type = :bool, default = false, description = "Apply detection/cleaning per panel group.", upstream_kwarg = :by_group),
            ParamSpec(:by_time; type = :bool, default = false, description = "Apply detection/cleaning per panel period.", upstream_kwarg = :by_time),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to clean.", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :clean_outliers,
        upstream_kwargs = [:method, :threshold, :action, :window, :skip_binary, :by_group, :by_time, :vars],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "outliers", "clean"],
    ))

    register_op!(OpSpec(
        "data.winsorize",
        _handle_data_winsorize;
        pillar = :data,
        summary = "Winsorize selected variables at lower and upper quantile limits.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:lower; type = :float, default = 0.01, min_val = 0.0, exclusive_max = 1.0, description = "Lower quantile probability (0 <= lower < upper <= 1)."),
            ParamSpec(:upper; type = :float, default = 0.99, exclusive_min = 0.0, max_val = 1.0, description = "Upper quantile probability (0 <= lower < upper <= 1)."),
            ParamSpec(:by_group; type = :bool, default = false, description = "Compute quantiles per panel group.", upstream_kwarg = :by_group),
            ParamSpec(:by_time; type = :bool, default = false, description = "Compute quantiles per panel period.", upstream_kwarg = :by_time),
            ParamSpec(:weights; type = :array_float, default = nothing, description = "Optional non-negative observation weights.", upstream_kwarg = :weights),
            ParamSpec(:skip_binary; type = :bool, default = true, description = "Skip binary 0/1 indicator columns.", upstream_kwarg = :skip_binary),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to winsorize.", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :winsorize_data,
        upstream_kwargs = [:limits, :by_group, :by_time, :weights, :skip_binary, :vars],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "winsorize", "outliers", "clean"],
    ))

    register_op!(OpSpec(
        "data.trim",
        _handle_data_trim;
        pillar = :data,
        summary = "Trim observations outside quantile limits by setting values to NaN or dropping rows.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:lower; type = :float, default = 0.01, min_val = 0.0, exclusive_max = 1.0, description = "Lower quantile probability (0 <= lower < upper <= 1)."),
            ParamSpec(:upper; type = :float, default = 0.99, exclusive_min = 0.0, max_val = 1.0, description = "Upper quantile probability (0 <= lower < upper <= 1)."),
            ParamSpec(:by_group; type = :bool, default = false, description = "Compute quantiles per panel group.", upstream_kwarg = :by_group),
            ParamSpec(:by_time; type = :bool, default = false, description = "Compute quantiles per panel period.", upstream_kwarg = :by_time),
            ParamSpec(:weights; type = :array_float, default = nothing, description = "Optional non-negative observation weights.", upstream_kwarg = :weights),
            ParamSpec(:skip_binary; type = :bool, default = true, description = "Skip binary 0/1 indicator columns.", upstream_kwarg = :skip_binary),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to trim.", upstream_kwarg = :vars),
            ParamSpec(:drop_rows; type = :bool, default = false, description = "Drop rows containing trimmed values instead of replacing with NaN.", upstream_kwarg = :drop_rows),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :trim_data,
        upstream_kwargs = [:limits, :by_group, :by_time, :weights, :skip_binary, :vars, :drop_rows],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "trim", "outliers", "clean"],
    ))

    register_op!(OpSpec(
        "data.diagnose-missing",
        _handle_data_diagnose_missing;
        pillar = :data,
        summary = "Compute missingness pattern, leading/interior/trailing counts, and co-missing matrix.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :diagnose_missing,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "missing", "diagnostics", "pattern"],
    ))

    register_op!(OpSpec(
        "data.impute",
        _handle_data_impute;
        pillar = :data,
        summary = "Single-imputation across 27 methods (plus :auto), returning the imputed container or ImputationResult.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:method; type = :symbol, default = :auto, choices = _IMPUTE_METHOD_CHOICES, description = "Imputation algorithm (auto or one of 27 methods).", upstream_kwarg = :method),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to impute.", upstream_kwarg = :vars),
            ParamSpec(:max_gap; type = :int, default = nothing, min_val = 1.0, description = "Maximum interior gap length to impute.", upstream_kwarg = :max_gap),
            ParamSpec(:fill_edges; type = :bool, default = false, description = "Impute leading/trailing edge missing values.", upstream_kwarg = :fill_edges),
            ParamSpec(:preserve_domain; type = :bool, default = true, description = "Preserve observed positivity/binary column domains.", upstream_kwarg = :preserve_domain),
            ParamSpec(:return_result; type = :bool, default = false, description = "Return ImputationResult diagnostic bundle instead of container.", upstream_kwarg = :return_result),
            ParamSpec(:factors; type = :int, default = nothing, min_val = 1.0, description = "Number of latent factors r for factor/matrix-completion methods.", upstream_kwarg = :r),
            ParamSpec(:neighbors; type = :int, default = 5, min_val = 1.0, description = "k for k-NN or default window width for moving-window methods.", upstream_kwarg = :k),
            ParamSpec(:k_donors; type = :int, default = 5, min_val = 1.0, description = "Number of donor matches for PMM/MICE.", upstream_kwarg = :k_donors),
            ParamSpec(:max_cycles; type = :int, default = 10, min_val = 1.0, description = "Maximum MICE chained-equation cycles.", upstream_kwarg = :max_cycles),
            ParamSpec(:lambda; type = :float, default = nothing, min_val = 0.0, description = "Nuclear-norm penalty for MC-NNM.", upstream_kwarg = :lambda),
            ParamSpec(:tcode_transform; type = :bool, default = true, description = "Apply container tcodes inside factor-based imputers.", upstream_kwarg = :tcode_transform),
            ParamSpec(:seed; type = :int, default = nothing, min_val = 0.0, description = "Optional deterministic RNG seed override.", upstream_kwarg = :seed),
            ParamSpec(:extra; type = :json, default = nothing, description = "Validated JSON object of method-specific kwargs (window, s, seasonal, order, p, d, q, groups, bandwidth, p_max, n_perm, n_lags_proj, max_iter, tol, mice_continuous)."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :impute_data,
        upstream_kwargs = [:method, :vars, :max_gap, :fill_edges, :preserve_domain, :return_result, :r, :k, :k_donors, :max_cycles, :lambda, :tcode_transform, :rng, :seed],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "impute", "missing", "kalman", "dfm", "mice"],
    ))

    register_op!(OpSpec(
        "data.impute-multiple",
        _handle_data_impute_multiple;
        pillar = :data,
        summary = "Generate M multiply imputed datasets via Rubin-compatible methods (default single-threaded for RAM safety).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:n_imputations; type = :int, default = 20, min_val = 2.0, description = "Number of multiply imputed datasets M (>= 2).", upstream_kwarg = :M),
            ParamSpec(:method; type = :symbol, default = :auto, choices = _MI_METHOD_CHOICES, description = "Multiple imputation algorithm.", upstream_kwarg = :method),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to impute.", upstream_kwarg = :vars),
            ParamSpec(:max_cycles; type = :int, default = 10, min_val = 1.0, description = "Maximum MICE cycles per imputation.", upstream_kwarg = :max_cycles),
            ParamSpec(:k_donors; type = :int, default = 5, min_val = 1.0, description = "Donor pool size for PMM/MICE.", upstream_kwarg = :k_donors),
            ParamSpec(:continuous_method; type = :symbol, default = :pmm, choices = ["pmm", "bayes_linear"], description = "Continuous draw method within MICE.", upstream_kwarg = :continuous_method),
            ParamSpec(:preserve_domain; type = :bool, default = true, description = "Preserve observed positivity/binary column domains.", upstream_kwarg = :preserve_domain),
            ParamSpec(:factors; type = :int, default = nothing, min_val = 1.0, description = "Number of latent factors r.", upstream_kwarg = :r),
            ParamSpec(:lags; type = :int, default = nothing, min_val = 1.0, description = "Factor VAR lag order p.", upstream_kwarg = :p),
            ParamSpec(:lambda; type = :float, default = nothing, min_val = 0.0, description = "Penalty parameter for MC-NNM bootstrap.", upstream_kwarg = :lambda),
            ParamSpec(:tcode_transform; type = :bool, default = true, description = "Apply container tcodes inside DFM imputer.", upstream_kwarg = :tcode_transform),
            ParamSpec(:fill_edges; type = :bool, default = true, description = "Impute leading/trailing edge missing values.", upstream_kwarg = :fill_edges),
            ParamSpec(:max_gap; type = :int, default = nothing, min_val = 1.0, description = "Maximum interior gap length to impute.", upstream_kwarg = :max_gap),
            ParamSpec(:seasonal_period; type = :int, default = nothing, min_val = 2.0, description = "Seasonal period s for kalman_bsm.", upstream_kwarg = :s),
            ParamSpec(:seasonal; type = :symbol, default = :dummy, choices = ["dummy", "trigonometric"], description = "Seasonal component form for kalman_bsm.", upstream_kwarg = :seasonal),
            ParamSpec(:p_ar; type = :int, default = 1, min_val = 0.0, description = "AR order for kalman_arima.", upstream_kwarg = :p_ar),
            ParamSpec(:d_ar; type = :int, default = 1, min_val = 0.0, description = "Differencing order for kalman_arima.", upstream_kwarg = :d_ar),
            ParamSpec(:q_ar; type = :int, default = 0, min_val = 0.0, description = "MA order for kalman_arima.", upstream_kwarg = :q_ar),
            ParamSpec(:seed; type = :int, default = nothing, min_val = 0.0, description = "Optional deterministic RNG seed override.", upstream_kwarg = :seed),
            ParamSpec(:threaded; type = :bool, default = false, description = "Enable multi-threaded imputation draws (default false).", upstream_kwarg = :threaded),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :impute_multiple,
        upstream_kwargs = [:M, :method, :vars, :max_cycles, :k_donors, :continuous_method, :preserve_domain, :r, :p, :lambda, :tcode_transform, :fill_edges, :max_gap, :s, :seasonal, :p_ar, :d_ar, :q_ar, :rng, :seed, :threaded],
        accepts_handle = true,
        produces_handle = true,
        tags = ["data", "impute", "multiple-imputation", "mice", "rubin"],
    ))

    register_op!(OpSpec(
        "data.pool-mi",
        _handle_data_pool_mi;
        pillar = :data,
        summary = "Pool M fitted model handles via Rubin's rules and Barnard-Rubin degrees of freedom.",
        params = [
            ParamSpec(:handles; type = :array_string, required = true, description = "List of >= 2 fitted model handles (.jld2 or \$step_id)."),
            ParamSpec(:conf_level; type = :float, default = nothing, exclusive_min = 0.0, exclusive_max = 1.0, description = "Confidence level override (default from model).", upstream_kwarg = :conf_level),
            ParamSpec(:dof_complete; type = :float, default = nothing, exclusive_min = 0.0, description = "Complete-data residual degrees of freedom override.", upstream_kwarg = :dof_complete),
            ParamSpec(:method; type = :symbol, default = :custom, description = "Method label stored on MIPooledModel.", upstream_kwarg = :method),
        ],
        upstream_fn = :pool_mi,
        upstream_kwargs = [:conf_level, :dof_complete, :method],
        accepts_handle = true,
        produces_handle = true,
        tags = ["data", "impute", "pool", "rubin", "mi"],
    ))

    return nothing
end
