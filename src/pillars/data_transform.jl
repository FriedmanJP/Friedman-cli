# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _dt_wrap_transform_pair(d_out, tr, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    primary = params[:return_transform] ? tr : d_out
    st_path = params[:save_transform]
    if st_path !== nothing && !isempty(strip(st_path))
        art = save_handle(tr, strip(st_path); ctx = ctx)
        return HandlerResult(primary; artifacts = ArtifactPayload[art])
    end
    return primary
end

function _dt_load_transform(ref::String, ctx::ExecutionContext)
    tr = _load_source_object(ref, ctx)
    tr isa MEM.DataTransform || _data_wrong_kind("data.transform", "DataTransform", tr; field = "transform")
    return tr
end

function _dt_parse_breaks(raw::Union{Nothing,Vector{String}})
    raw === nothing && return nothing
    isempty(raw) && return nothing
    out = Any[]
    for tok in raw
        s = strip(tok)
        iv = tryparse(Int, s)
        push!(out, iv === nothing ? s : iv)
    end
    return out
end

function _dt_parse_base(base_str::String, base_end::Union{Nothing,String})
    s1 = strip(base_str)
    if base_end !== nothing && !isempty(strip(base_end))
        p1 = _de_parse_date_endpoint(s1)
        p2 = _de_parse_date_endpoint(strip(base_end))
        return p1 => p2
    elseif occursin("=>", s1)
        parts = split(s1, "=>")
        length(parts) == 2 || throw(FrdcError(
            "usage/invalid-choice",
            "Rebase window '$(s1)' must have format 'start=>end'.";
            exit_code = 2,
            retryable = true,
            field = "base",
            schema_ref = "frdc://schema/data.rebase",
        ))
        return _de_parse_date_endpoint(parts[1]) => _de_parse_date_endpoint(parts[2])
    end
    return _de_parse_date_endpoint(s1)
end

function _dt_parse_shift_ks(ks::Vector{Int}, op_id::String)
    isempty(ks) && throw(FrdcError(
        "usage/invalid-choice",
        "Shift order list cannot be empty.";
        exit_code = 2,
        retryable = true,
        field = "lags",
        schema_ref = "frdc://schema/$(op_id)",
    ))
    return length(ks) == 1 ? ks[1] : ks
end

function _handle_data_scale(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.scale", "TimeSeriesData, PanelData, or CrossSectionData", d)
    d_out, tr = MEM.scale_data(
        d;
        method = params[:method],
        vars = _de_parse_var_list(params[:vars], d),
        exclude = _de_parse_var_list(params[:exclude], d),
        skip_binary = params[:skip_binary],
        by_group = params[:by_group],
        by_time = params[:by_time],
        weights = params[:weights],
    )
    return _dt_wrap_transform_pair(d_out, tr, params, ctx)
end

function _handle_data_demean(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.demean", "TimeSeriesData, PanelData, or CrossSectionData", d)
    d_out, tr = MEM.demean_data(
        d;
        vars = _de_parse_var_list(params[:vars], d),
        exclude = _de_parse_var_list(params[:exclude], d),
        skip_binary = params[:skip_binary],
        by_group = params[:by_group],
        by_time = params[:by_time],
        weights = params[:weights],
    )
    return _dt_wrap_transform_pair(d_out, tr, params, ctx)
end

function _handle_data_detrend(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.detrend", "TimeSeriesData or PanelData", d)
    d_out, tr = MEM.detrend_data(
        d;
        degree = params[:degree],
        breaks = _dt_parse_breaks(params[:breaks]),
        vars = _de_parse_var_list(params[:vars], d),
    )
    return _dt_wrap_transform_pair(d_out, tr, params, ctx)
end

function _handle_data_rebase(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.rebase", "TimeSeriesData or PanelData", d)
    base = _dt_parse_base(params[:base], params[:base_end])
    d_out, tr = MEM.rebase_index(
        d, base;
        base_value = params[:base_value],
        vars = _de_parse_var_list(params[:vars], d),
    )
    return _dt_wrap_transform_pair(d_out, tr, params, ctx)
end

function _handle_data_transform_tcode(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.transform-tcode", "TimeSeriesData or PanelData", d)
    tc = params[:tcodes]
    tc_arg = (tc === nothing || isempty(tc)) ? nothing : (length(tc) == 1 ? tc[1] : tc)
    d_out, tr = MEM.transform_tcode(d; tcodes = tc_arg, strict = params[:strict])
    return _dt_wrap_transform_pair(d_out, tr, params, ctx)
end

function _handle_data_compose_transforms(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    refs = params[:transforms]
    isempty(refs) && throw(FrdcError(
        "usage/missing-required",
        "data.compose-transforms requires at least one DataTransform handle.";
        exit_code = 2,
        retryable = true,
        field = "transforms",
        schema_ref = "frdc://schema/data.compose-transforms",
    ))
    trs = MEM.DataTransform[_dt_load_transform(r, ctx) for r in refs]
    return MEM.compose_transforms(trs...)
end

function _handle_data_apply_transform(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    tr = _dt_load_transform(params[:transform], ctx)
    obj = _load_source_object(params[:handle], ctx)
    if obj isa NamedTuple
        mat, _ = load_matrix_input(params[:handle]; ctx = ctx)
        return MEM.apply_transform(mat, tr)
    end
    return MEM.apply_transform(obj, tr)
end

function _handle_data_invert_transform(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    tr = _dt_load_transform(params[:transform], ctx)
    obj = _load_source_object(params[:handle], ctx)
    if obj isa NamedTuple
        mat, _ = load_matrix_input(params[:handle]; ctx = ctx)
        return MEM.invert_transform(mat, tr; kind = params[:kind])
    end
    return MEM.invert_transform(obj, tr; kind = params[:kind])
end

function _handle_data_lag(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.lag", "TimeSeriesData or PanelData", d)
    return MEM.lag_data(
        d, _dt_parse_shift_ks(params[:lags], "data.lag");
        vars = _de_parse_var_list(params[:vars], d),
        step = params[:step],
        drop_na = params[:drop_na],
        keep_original = params[:keep_original],
        suffix = params[:suffix],
    )
end

function _handle_data_lead(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.lead", "TimeSeriesData or PanelData", d)
    return MEM.lead_data(
        d, _dt_parse_shift_ks(params[:leads], "data.lead");
        vars = _de_parse_var_list(params[:vars], d),
        step = params[:step],
        drop_na = params[:drop_na],
        keep_original = params[:keep_original],
        suffix = params[:suffix],
    )
end

function _handle_data_diff(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.diff", "TimeSeriesData or PanelData", d)
    return MEM.diff_data(
        d;
        k = params[:lag],
        order = params[:order],
        log_diff = params[:log_diff],
        vars = _de_parse_var_list(params[:vars], d),
        step = params[:step],
        drop_na = params[:drop_na],
        strict = params[:strict],
    )
end

function _handle_data_growth(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.growth", "TimeSeriesData or PanelData", d)
    return MEM.compute_growth(
        d;
        kind = params[:growth_kind],
        span = params[:span],
        scale = params[:scale],
        annualize_factor = params[:annualize_factor],
        vars = _de_parse_var_list(params[:vars], d),
        step = params[:step],
        drop_na = params[:drop_na],
        strict = params[:strict],
    )
end

function _handle_data_rolling_stats(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.rolling-stats", "TimeSeriesData or PanelData", d)
    w = params[:window]
    m_obs = params[:min_obs] === nothing ? w : params[:min_obs]
    return MEM.rolling_stats(
        d, w;
        stat = params[:stat],
        q = params[:quantile],
        min_obs = m_obs,
        align = params[:align],
        vars = _de_parse_var_list(params[:vars], d),
    )
end

function _handle_data_rolling_corr(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.rolling-corr", "TimeSeriesData or PanelData", d)
    w = params[:window]
    m_obs = params[:min_obs] === nothing ? w : params[:min_obs]
    return MEM.rolling_corr(
        d, _data_parse_var_selector(params[:var1]), _data_parse_var_selector(params[:var2]), w;
        min_obs = m_obs,
        align = params[:align],
        name = params[:name],
    )
end

function _handle_data_cumulate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.cumulate", "TimeSeriesData or PanelData", d)
    return MEM.cumulate_data(
        d;
        op = params[:op],
        vars = _de_parse_var_list(params[:vars], d),
        skip_nan = params[:skip_nan],
        strict = params[:strict],
    )
end

function _handle_data_ratio(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.ratio", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.compute_ratio(
        d, _data_parse_var_selector(params[:num]), _data_parse_var_selector(params[:den]);
        log_scale = params[:log_scale],
        scale = params[:scale],
        name = params[:name],
        append = params[:append],
        strict = params[:strict],
    )
end

function _dt_tr_params()::Vector{ParamSpec}
    return ParamSpec[
        ParamSpec(:save_transform; type = :path, default = nothing, description = "Optional .jld2 handle path to persist the reversible DataTransform."),
        ParamSpec(:return_transform; type = :bool, default = false, description = "Return the DataTransform object instead of the transformed container."),
    ]
end

"""
    register_data_transform_ops!()

Register the 16 MacroEconometricModels v2.2.0 reversible transform, shift,
difference, growth, rolling-window, cumulation, and ratio operations under pillar `:data`.
"""
function register_data_transform_ops!()::Nothing
    kind_3 = ["timeseries", "panel", "cross-section"]
    kind_ts_p = ["timeseries", "panel"]

    register_op!(OpSpec(
        "data.scale",
        _handle_data_scale;
        pillar = :data,
        summary = "Scale selected variables reversibly (zscore, demean, minmax, iqr, mad) and capture a DataTransform.",
        params = vcat(ParamSpec[
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:method; type = :symbol, default = :zscore, choices = ["zscore", "demean", "minmax", "iqr", "mad"], description = "Scaling method.", upstream_kwarg = :method),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Variables to scale (default: all).", upstream_kwarg = :vars),
            ParamSpec(:exclude; type = :array_string, default = nothing, description = "Variables to exclude from scaling.", upstream_kwarg = :exclude),
            ParamSpec(:skip_binary; type = :bool, default = true, description = "Skip binary 0/1 indicator columns.", upstream_kwarg = :skip_binary),
            ParamSpec(:by_group; type = :bool, default = false, description = "Scale within each panel entity.", upstream_kwarg = :by_group),
            ParamSpec(:by_time; type = :bool, default = false, description = "Scale within each panel period.", upstream_kwarg = :by_time),
            ParamSpec(:weights; type = :array_float, default = nothing, description = "Optional non-negative observation weights.", upstream_kwarg = :weights),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ], _dt_tr_params()),
        upstream_fn = :scale_data,
        upstream_kwargs = [:method, :vars, :exclude, :skip_binary, :by_group, :by_time, :weights],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "transform", "scale", "standardize", "reversible"],
    ))

    register_op!(OpSpec(
        "data.demean",
        _handle_data_demean;
        pillar = :data,
        summary = "Demean selected variables reversibly and capture a DataTransform.",
        params = vcat(ParamSpec[
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Variables to demean (default: all).", upstream_kwarg = :vars),
            ParamSpec(:exclude; type = :array_string, default = nothing, description = "Variables to exclude.", upstream_kwarg = :exclude),
            ParamSpec(:skip_binary; type = :bool, default = true, description = "Skip binary 0/1 indicator columns.", upstream_kwarg = :skip_binary),
            ParamSpec(:by_group; type = :bool, default = false, description = "Demean within each panel entity.", upstream_kwarg = :by_group),
            ParamSpec(:by_time; type = :bool, default = false, description = "Demean within each panel period.", upstream_kwarg = :by_time),
            ParamSpec(:weights; type = :array_float, default = nothing, description = "Optional non-negative observation weights.", upstream_kwarg = :weights),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ], _dt_tr_params()),
        upstream_fn = :demean_data,
        upstream_kwargs = [:vars, :exclude, :skip_binary, :by_group, :by_time, :weights],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "transform", "demean", "reversible"],
    ))

    register_op!(OpSpec(
        "data.detrend",
        _handle_data_detrend;
        pillar = :data,
        summary = "Remove a polynomial trend (with optional breaks) reversibly and capture a DataTransform.",
        params = vcat(ParamSpec[
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:degree; type = :int, default = 1, min_val = 0.0, description = "Polynomial trend degree (0=constant, 1=linear, ...).", upstream_kwarg = :degree),
            ParamSpec(:breaks; type = :array_string, default = nothing, description = "Optional structural break indices or date labels.", upstream_kwarg = :breaks),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Variables to detrend (default: all).", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ], _dt_tr_params()),
        upstream_fn = :detrend_data,
        upstream_kwargs = [:degree, :breaks, :vars],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "transform", "detrend", "trend", "reversible"],
    ))

    register_op!(OpSpec(
        "data.rebase",
        _handle_data_rebase;
        pillar = :data,
        summary = "Rebase index series to base_value at a base period or window and capture a DataTransform.",
        params = vcat(ParamSpec[
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:base; type = :string, required = true, description = "Base row index, period, date label, or window 'start=>end'."),
            ParamSpec(:base_end; type = :string, default = nothing, description = "Optional inclusive window end when --base is the window start."),
            ParamSpec(:base_value; type = :float, default = 100.0, exclusive_min = 0.0, description = "Target index level at the base period(s).", upstream_kwarg = :base_value),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Variables to rebase (default: all).", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ], _dt_tr_params()),
        upstream_fn = :rebase_index,
        upstream_kwargs = [:base_value, :vars],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "transform", "rebase", "index", "reversible"],
    ))

    register_op!(OpSpec(
        "data.transform-tcode",
        _handle_data_transform_tcode;
        pillar = :data,
        summary = "Apply FRED transformation codes reversibly and capture a DataTransform.",
        params = vcat(ParamSpec[
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:tcodes; type = :array_int, default = nothing, description = "Single code or per-variable FRED tcodes (omit to use stored tcodes).", upstream_kwarg = :tcodes),
            ParamSpec(:strict; type = :bool, default = false, description = "Error instead of falling back on non-positive log-code inputs.", upstream_kwarg = :strict),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ], _dt_tr_params()),
        upstream_fn = :transform_tcode,
        upstream_kwargs = [:tcodes, :strict],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "transform", "tcode", "fred", "reversible"],
    ))

    register_op!(OpSpec(
        "data.compose-transforms",
        _handle_data_compose_transforms;
        pillar = :data,
        summary = "Compose one or more compatible DataTransform handles into a single multi-stage DataTransform.",
        params = [
            ParamSpec(:transforms; type = :array_string, required = true, description = "Ordered DataTransform handle references to compose."),
        ],
        upstream_fn = :compose_transforms,
        upstream_kwargs = Symbol[],
        accepts_handle = true, produces_handle = true,
        tags = ["data", "transform", "compose", "reversible"],
    ))

    register_op!(OpSpec(
        "data.apply-transform",
        _handle_data_apply_transform;
        pillar = :data,
        summary = "Apply a saved DataTransform handle forward to a container or numeric matrix.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Target container or matrix handle."),
            ParamSpec(:transform; type = :handle, required = true, description = "Saved DataTransform handle."),
        ],
        upstream_fn = :apply_transform,
        upstream_kwargs = Symbol[],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "transform", "apply", "reversible"],
    ))

    register_op!(OpSpec(
        "data.invert-transform",
        _handle_data_invert_transform;
        pillar = :data,
        summary = "Invert a saved DataTransform on a container, matrix, forecast (14 types), or IRF (5 types).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Container, matrix, forecast, or IRF handle."),
            ParamSpec(:transform; type = :handle, required = true, description = "Saved DataTransform handle."),
            ParamSpec(:kind; type = :symbol, default = :levels, choices = ["levels", "irf"], description = "Inversion semantics ('levels' or 'irf').", upstream_kwarg = :kind),
        ],
        upstream_fn = :invert_transform,
        upstream_kwargs = [:kind],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "transform", "invert", "forecast", "irf", "reversible"],
    ))

    register_op!(OpSpec(
        "data.lag",
        _handle_data_lag;
        pillar = :data,
        summary = "Construct one or more calendar- or unit-stepped lag columns on TimeSeriesData or PanelData.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:lags; type = :array_int, default = [1], description = "Single lag order or list of lag orders (default [1])."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to lag.", upstream_kwarg = :vars),
            ParamSpec(:step; type = :symbol, default = :auto, choices = ["auto", "unit"], description = "Coordinate stepping mode.", upstream_kwarg = :step),
            ParamSpec(:drop_na; type = :bool, default = false, description = "Drop rows containing NaN after shifting.", upstream_kwarg = :drop_na),
            ParamSpec(:keep_original; type = :bool, default = false, description = "Retain original variables alongside shifted columns.", upstream_kwarg = :keep_original),
            ParamSpec(:suffix; type = :string, default = nothing, description = "Optional custom suffix for lagged columns.", upstream_kwarg = :suffix),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :lag_data,
        upstream_kwargs = [:vars, :step, :drop_na, :keep_original, :suffix],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "lag", "shift"],
    ))

    register_op!(OpSpec(
        "data.lead",
        _handle_data_lead;
        pillar = :data,
        summary = "Construct one or more calendar- or unit-stepped lead columns on TimeSeriesData or PanelData.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:leads; type = :array_int, default = [1], description = "Single lead order or list of lead orders (default [1])."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to lead.", upstream_kwarg = :vars),
            ParamSpec(:step; type = :symbol, default = :auto, choices = ["auto", "unit"], description = "Coordinate stepping mode.", upstream_kwarg = :step),
            ParamSpec(:drop_na; type = :bool, default = false, description = "Drop rows containing NaN after shifting.", upstream_kwarg = :drop_na),
            ParamSpec(:keep_original; type = :bool, default = false, description = "Retain original variables alongside shifted columns.", upstream_kwarg = :keep_original),
            ParamSpec(:suffix; type = :string, default = nothing, description = "Optional custom suffix for lead columns.", upstream_kwarg = :suffix),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :lead_data,
        upstream_kwargs = [:vars, :step, :drop_na, :keep_original, :suffix],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "lead", "shift"],
    ))

    register_op!(OpSpec(
        "data.diff",
        _handle_data_diff;
        pillar = :data,
        summary = "Compute k-period, higher-order, or log differences on TimeSeriesData or PanelData.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:lag; type = :int, default = 1, min_val = 1.0, description = "Difference lag k (>= 1).", upstream_kwarg = :k),
            ParamSpec(:order; type = :int, default = 1, min_val = 1.0, description = "Repeated difference order (>= 1).", upstream_kwarg = :order),
            ParamSpec(:log_diff; type = :bool, default = false, description = "Take log differences.", upstream_kwarg = :log_diff),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to difference.", upstream_kwarg = :vars),
            ParamSpec(:step; type = :symbol, default = :auto, choices = ["auto", "unit"], description = "Coordinate stepping mode.", upstream_kwarg = :step),
            ParamSpec(:drop_na; type = :bool, default = false, description = "Drop rows with NaN after differencing.", upstream_kwarg = :drop_na),
            ParamSpec(:strict; type = :bool, default = false, description = "Error on non-positive inputs when log_diff=true.", upstream_kwarg = :strict),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :diff_data,
        upstream_kwargs = [:k, :order, :log_diff, :vars, :step, :drop_na, :strict],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "diff", "difference"],
    ))

    register_op!(OpSpec(
        "data.growth",
        _handle_data_growth;
        pillar = :data,
        summary = "Compute percentage, log, annualized, or YoY growth rates on TimeSeriesData or PanelData.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:growth_kind; type = :symbol, default = :pct, choices = ["log", "pct", "ann_log", "ann_pct", "yoy_log", "yoy_pct"], description = "Growth rate definition.", upstream_kwarg = :kind),
            ParamSpec(:span; type = :int, default = nothing, min_val = 1.0, description = "Optional lag span override.", upstream_kwarg = :span),
            ParamSpec(:scale; type = :float, default = 100.0, description = "Multiplicative scaling factor (default 100).", upstream_kwarg = :scale),
            ParamSpec(:annualize_factor; type = :float, default = nothing, exclusive_min = 0.0, description = "Annualization factor override.", upstream_kwarg = :annualize_factor),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables.", upstream_kwarg = :vars),
            ParamSpec(:step; type = :symbol, default = :auto, choices = ["auto", "unit"], description = "Coordinate stepping mode.", upstream_kwarg = :step),
            ParamSpec(:drop_na; type = :bool, default = false, description = "Drop rows with NaN results.", upstream_kwarg = :drop_na),
            ParamSpec(:strict; type = :bool, default = false, description = "Error on zero/non-positive denominators.", upstream_kwarg = :strict),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :compute_growth,
        upstream_kwargs = [:kind, :span, :scale, :annualize_factor, :vars, :step, :drop_na, :strict],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "growth", "yoy", "annualized"],
    ))

    register_op!(OpSpec(
        "data.rolling-stats",
        _handle_data_rolling_stats;
        pillar = :data,
        summary = "Compute rolling-window summary statistics (symbol stat choices only) on TimeSeriesData or PanelData.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:window; type = :int, required = true, min_val = 1.0, description = "Rolling window length (>= 1)."),
            ParamSpec(:stat; type = :symbol, default = :mean, choices = ["mean", "std", "var", "median", "quantile", "min", "max", "sum", "iqr"], description = "Rolling statistic.", upstream_kwarg = :stat),
            ParamSpec(:quantile; type = :float, default = 0.5, min_val = 0.0, max_val = 1.0, description = "Quantile probability when stat='quantile'.", upstream_kwarg = :q),
            ParamSpec(:min_obs; type = :int, default = nothing, min_val = 1.0, description = "Minimum finite observations per window (default window).", upstream_kwarg = :min_obs),
            ParamSpec(:align; type = :symbol, default = :right, choices = ["right", "center"], description = "Window alignment.", upstream_kwarg = :align),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables.", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :rolling_stats,
        upstream_kwargs = [:stat, :q, :min_obs, :align, :vars],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "rolling", "window", "statistics"],
    ))

    register_op!(OpSpec(
        "data.rolling-corr",
        _handle_data_rolling_corr;
        pillar = :data,
        summary = "Compute rolling-window correlation between two variables on TimeSeriesData or PanelData.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:var1; type = :string, required = true, description = "First variable name or 1-based column index."),
            ParamSpec(:var2; type = :string, required = true, description = "Second variable name or 1-based column index."),
            ParamSpec(:window; type = :int, required = true, min_val = 2.0, description = "Rolling window length (>= 2)."),
            ParamSpec(:min_obs; type = :int, default = nothing, min_val = 2.0, description = "Minimum paired observations per window (default window).", upstream_kwarg = :min_obs),
            ParamSpec(:align; type = :symbol, default = :right, choices = ["right", "center"], description = "Window alignment.", upstream_kwarg = :align),
            ParamSpec(:name; type = :string, default = nothing, description = "Optional output column name.", upstream_kwarg = :name),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :rolling_corr,
        upstream_kwargs = [:min_obs, :align, :name],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "rolling", "correlation"],
    ))

    register_op!(OpSpec(
        "data.cumulate",
        _handle_data_cumulate;
        pillar = :data,
        summary = "Cumulate selected variables via sum, product, or log-return compounding.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:op; type = :symbol, default = :sum, choices = ["sum", "prod", "log_return"], description = "Cumulation operator.", upstream_kwarg = :op),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables.", upstream_kwarg = :vars),
            ParamSpec(:skip_nan; type = :bool, default = true, description = "Skip NaN entries when cumulating.", upstream_kwarg = :skip_nan),
            ParamSpec(:strict; type = :bool, default = false, description = "Error on invalid values (e.g. non-positive log returns).", upstream_kwarg = :strict),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_ts_p, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :cumulate_data,
        upstream_kwargs = [:op, :vars, :skip_nan, :strict],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "cumulate", "cumsum", "index"],
    ))

    register_op!(OpSpec(
        "data.ratio",
        _handle_data_ratio;
        pillar = :data,
        summary = "Compute elementwise ratio scale*(num/den) or scale*log(num/den).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:num; type = :string, required = true, description = "Numerator variable name or 1-based column index."),
            ParamSpec(:den; type = :string, required = true, description = "Denominator variable name or 1-based column index."),
            ParamSpec(:log_scale; type = :bool, default = false, description = "Compute scale * log(num / den).", upstream_kwarg = :log_scale),
            ParamSpec(:scale; type = :float, default = 1.0, description = "Multiplicative scaling factor.", upstream_kwarg = :scale),
            ParamSpec(:name; type = :string, default = nothing, description = "Optional output column name.", upstream_kwarg = :name),
            ParamSpec(:append; type = :bool, default = true, description = "Append ratio column to input container (false returns single-column).", upstream_kwarg = :append),
            ParamSpec(:strict; type = :bool, default = false, description = "Error on zero denominators or non-positive log ratios.", upstream_kwarg = :strict),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :compute_ratio,
        upstream_kwargs = [:log_scale, :scale, :name, :append, :strict],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "ratio", "share", "transform"],
    ))

    return nothing
end
