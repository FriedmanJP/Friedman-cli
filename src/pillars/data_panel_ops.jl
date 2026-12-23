# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _COLLAPSE_STATS_CHOICES = (
    "mean", "median", "std", "var", "iqr", "p10", "p90", "min", "max", "sum", "count",
)

function _dp_parse_weights(raw::Union{Nothing,AbstractString})
    raw === nothing && return nothing
    s = strip(String(raw))
    isempty(s) && return nothing
    if startswith(s, "[")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid JSON weights array '$(s)'.";
                exit_code = 2,
                retryable = true,
                field = "weights",
            ))
        end
        parsed isa AbstractVector || throw(FrdcError(
            "usage/invalid-type",
            "Weights JSON must be a 1D array of numbers.";
            exit_code = 2,
            retryable = true,
            field = "weights",
        ))
        return Float64[_coerce_json_float(x) for x in parsed]
    end
    return _data_parse_var_selector(s)
end

function _dp_parse_period(raw::String)
    s = strip(raw)
    iv = tryparse(Int, s)
    return iv === nothing ? s : iv
end

function _handle_data_panel_slice(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    vars_sel = _de_parse_var_list(params[:vars], pd)
    return MEM.cross_section_at(pd, _dp_parse_period(params[:period]); vars = vars_sel)
end

function _handle_data_panel_collapse(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    raw_stats = params[:stats]
    isempty(raw_stats) && throw(FrdcError(
        "usage/invalid-choice",
        "Parameter '--stats' cannot be empty for 'data.panel.collapse'.";
        exit_code = 2,
        retryable = true,
        field = "stats",
        expected = join(_COLLAPSE_STATS_CHOICES, ", "),
        got = "[]",
        schema_ref = "frdc://schema/data.panel.collapse",
    ))
    for s in raw_stats
        s in _COLLAPSE_STATS_CHOICES || throw(FrdcError(
            "usage/invalid-choice",
            "Invalid collapse statistic '$(s)' for 'data.panel.collapse'.";
            exit_code = 2,
            retryable = true,
            field = "stats",
            expected = join(_COLLAPSE_STATS_CHOICES, ", "),
            got = s,
            schema_ref = "frdc://schema/data.panel.collapse",
        ))
    end
    stat_syms = Symbol[Symbol(s) for s in raw_stats]
    vars_sel = _de_parse_var_list(params[:vars], pd)
    w_sel = _dp_parse_weights(params[:weights])
    return MEM.collapse_panel(pd; by = params[:by], stats = stat_syms, vars = vars_sel, weights = w_sel)
end

function _handle_data_panel_within(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    vars_sel = _de_parse_var_list(params[:vars], pd)
    w_sel = _dp_parse_weights(params[:weights])
    return MEM.transform_within(
        pd;
        effect = params[:effect],
        vars = vars_sel,
        weights = w_sel,
        tol = params[:tol],
        max_iter = params[:max_iter],
    )
end

function _handle_data_panel_between(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    vars_sel = _de_parse_var_list(params[:vars], pd)
    w_sel = _dp_parse_weights(params[:weights])
    return MEM.transform_between(pd; vars = vars_sel, weights = w_sel)
end

function _handle_data_panel_fod(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    vars_sel = _de_parse_var_list(params[:vars], pd)
    return MEM.transform_fod(pd; vars = vars_sel)
end

function _handle_data_panel_mundlak(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    vars_sel = _de_parse_var_list(params[:vars], pd)
    return MEM.add_mundlak_means(pd; vars = vars_sel, prefix = params[:prefix])
end

function _handle_data_panel_event_time(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    return MEM.add_event_time(pd; name = params[:name])
end

function _handle_data_panel_event_indicators(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _data_load_panel_handle(params[:handle], ctx)
    ws = params[:window_start]
    we = params[:window_end]
    ws <= we || throw(FrdcError(
        "usage/out-of-range",
        "Event window start ($(ws)) must be <= window end ($(we)).";
        exit_code = 2,
        retryable = true,
        field = "window_start",
        expected = "window_start <= window_end",
        got = "$(ws):$(we)",
        schema_ref = "frdc://schema/data.panel.event-indicators",
    ))
    ref_val = params[:no_ref] ? nothing : params[:ref]
    return MEM.make_event_indicators(
        pd;
        window = ws:we,
        ref = ref_val,
        bin_endpoints = params[:bin_endpoints],
        prefix = params[:prefix],
    )
end

"""
    register_data_panel_ops!()

Register the 8 MacroEconometricModels v2.2.0 panel operator transformations
under pillar `:data`.
"""
function register_data_panel_ops!()::Nothing
    register_op!(OpSpec(
        "data.panel.slice",
        _handle_data_panel_slice;
        pillar = :data,
        summary = "Extract a single period cross-section (CrossSectionData) from a PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:period; type = :string, required = true, description = "Integer time_id or calendar period label."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to include.", upstream_kwarg = :vars),
        ],
        upstream_fn = :cross_section_at,
        upstream_kwargs = [:vars],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "slice", "cross-section"],
    ))

    register_op!(OpSpec(
        "data.panel.collapse",
        _handle_data_panel_collapse;
        pillar = :data,
        summary = "Collapse a PanelData container by group, time, or cohort using summary statistics.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:by; type = :symbol, default = :group, choices = ["group", "time", "cohort"], description = "Aggregation axis.", upstream_kwarg = :by),
            ParamSpec(:stats; type = :array_string, default = ["mean"], description = "Summary statistics to compute (valid: " * join(_COLLAPSE_STATS_CHOICES, ", ") * ").", upstream_kwarg = :stats),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to aggregate.", upstream_kwarg = :vars),
            ParamSpec(:weights; type = :string, default = nothing, description = "Optional weight column selector or JSON numeric array.", upstream_kwarg = :weights),
        ],
        upstream_fn = :collapse_panel,
        upstream_kwargs = [:by, :stats, :vars, :weights],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "collapse", "aggregate"],
    ))

    register_op!(OpSpec(
        "data.panel.within",
        _handle_data_panel_within;
        pillar = :data,
        summary = "Apply one-way or two-way fixed-effects within demeaning to a PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:effect; type = :symbol, default = :twoway, choices = ["group", "time", "twoway"], description = "Fixed-effect demeaning axis.", upstream_kwarg = :effect),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to demean.", upstream_kwarg = :vars),
            ParamSpec(:weights; type = :string, default = nothing, description = "Optional weight column selector or JSON numeric array.", upstream_kwarg = :weights),
            ParamSpec(:tol; type = :float, default = 1e-12, exclusive_min = 0.0, description = "Iterative two-way demeaning convergence tolerance.", upstream_kwarg = :tol),
            ParamSpec(:max_iter; type = :int, default = 2000, min_val = 1.0, description = "Maximum iterations for two-way demeaning.", upstream_kwarg = :max_iter),
        ],
        upstream_fn = :transform_within,
        upstream_kwargs = [:effect, :vars, :weights, :tol, :max_iter],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "within", "fixed-effects"],
    ))

    register_op!(OpSpec(
        "data.panel.between",
        _handle_data_panel_between;
        pillar = :data,
        summary = "Compute entity-level between means as a CrossSectionData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to average.", upstream_kwarg = :vars),
            ParamSpec(:weights; type = :string, default = nothing, description = "Optional weight column selector or JSON numeric array.", upstream_kwarg = :weights),
        ],
        upstream_fn = :transform_between,
        upstream_kwargs = [:vars, :weights],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "between"],
    ))

    register_op!(OpSpec(
        "data.panel.fod",
        _handle_data_panel_fod;
        pillar = :data,
        summary = "Apply Arellano-Bover (1995) forward orthogonal deviations (FOD) within each panel entity.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to transform.", upstream_kwarg = :vars),
        ],
        upstream_fn = :transform_fod,
        upstream_kwargs = [:vars],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "fod", "arellano-bover"],
    ))

    register_op!(OpSpec(
        "data.panel.mundlak",
        _handle_data_panel_mundlak;
        pillar = :data,
        summary = "Append entity-level Mundlak/Chamberlain within-group means to a PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to average.", upstream_kwarg = :vars),
            ParamSpec(:prefix; type = :string, default = "mean_", description = "Column prefix for appended entity means.", upstream_kwarg = :prefix),
        ],
        upstream_fn = :add_mundlak_means,
        upstream_kwargs = [:vars, :prefix],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "mundlak", "correlated-random-effects"],
    ))

    register_op!(OpSpec(
        "data.panel.event-time",
        _handle_data_panel_event_time;
        pillar = :data,
        summary = "Append relative event-time column (time_id - cohort_id) to a cohort-tagged PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle with cohort_id populated."),
            ParamSpec(:name; type = :string, default = "event_time", description = "Output event-time column name.", upstream_kwarg = :name),
        ],
        upstream_fn = :add_event_time,
        upstream_kwargs = [:name],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "event-study", "did"],
    ))

    register_op!(OpSpec(
        "data.panel.event-indicators",
        _handle_data_panel_event_indicators;
        pillar = :data,
        summary = "Append staggered-adoption event-study indicator columns over an inclusive window.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle with cohort_id populated."),
            ParamSpec(:window_start; type = :int, default = -4, description = "Inclusive lower bound of event-time window."),
            ParamSpec(:window_end; type = :int, default = 8, description = "Inclusive upper bound of event-time window."),
            ParamSpec(:ref; type = :int, default = -1, description = "Omitted reference event period.", upstream_kwarg = :ref),
            ParamSpec(:no_ref; type = :bool, default = false, description = "Keep all event indicators without omitting a reference period."),
            ParamSpec(:bin_endpoints; type = :bool, default = true, description = "Bin observations outside window into endpoint indicators.", upstream_kwarg = :bin_endpoints),
            ParamSpec(:prefix; type = :string, default = "event_", description = "Column prefix for indicator variables.", upstream_kwarg = :prefix),
        ],
        upstream_fn = :make_event_indicators,
        upstream_kwargs = [:ref, :bin_endpoints, :prefix],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "event-study", "indicators", "did"],
    ))

    return nothing
end
