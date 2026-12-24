# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _df_parse_frequency(freq)::MEM.Frequency
    freq isa MEM.Frequency && return freq
    s = lowercase(strip(string(freq)))
    s in ("weekly", "w") && return MEM.Weekly
    s in ("semiannual", "semi_annual", "semi-annual", "h") && return MEM.SemiAnnual
    return _parse_frequency(freq)
end

function _df_parse_agg(raw::String)
    s = strip(raw)
    if startswith(s, "{")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid JSON agg dictionary '$(s)'.";
                exit_code = 2,
                retryable = true,
                field = "agg",
                schema_ref = "frdc://schema/data.aggregate-freq",
            ))
        end
        parsed isa AbstractDict || throw(FrdcError(
            "usage/invalid-type",
            "JSON agg mapping must be an object mapping variable names to agg symbols.";
            exit_code = 2,
            retryable = true,
            field = "agg",
            schema_ref = "frdc://schema/data.aggregate-freq",
        ))
        return Dict{String,Symbol}(string(k) => Symbol(strip(string(v))) for (k, v) in pairs(parsed))
    elseif startswith(s, "[")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid JSON agg array '$(s)'.";
                exit_code = 2,
                retryable = true,
                field = "agg",
                schema_ref = "frdc://schema/data.aggregate-freq",
            ))
        end
        parsed isa AbstractVector || throw(FrdcError(
            "usage/invalid-type",
            "JSON agg array must be a vector of agg method strings.";
            exit_code = 2,
            retryable = true,
            field = "agg",
            schema_ref = "frdc://schema/data.aggregate-freq",
        ))
        return Symbol[Symbol(strip(string(v))) for v in parsed]
    end
    return Symbol(s)
end

function _df_load_ts(ref::String, ctx::ExecutionContext)
    d = _data_load_macro(ref, ctx; kind = "timeseries")
    d isa MEM.TimeSeriesData || _data_wrong_kind("data", "TimeSeriesData", d)
    return d
end

function _handle_data_aggregate_freq(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.aggregate-freq", "TimeSeriesData or PanelData", d)
    target = _df_parse_frequency(params[:target])
    agg = _df_parse_agg(params[:agg])
    return MEM.aggregate_frequency(d, target; agg = agg, complete_only = params[:complete_only])
end

function _handle_data_disaggregate_freq(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _df_load_ts(params[:handle], ctx)
    target = _df_parse_frequency(params[:target])
    ind_ref = params[:indicators]
    ind = (ind_ref === nothing || isempty(strip(ind_ref))) ? nothing : _df_load_ts(strip(ind_ref), ctx)
    return MEM.disaggregate_frequency(
        d, target;
        indicators = ind,
        method = params[:method],
        conversion = params[:conversion],
        rho = params[:rho],
        include_intercept = params[:include_intercept],
    )
end

function _handle_data_align(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    refs = params[:handles]
    isempty(refs) && throw(FrdcError(
        "usage/missing-required",
        "data.align requires at least one TimeSeriesData handle in --handles.";
        exit_code = 2,
        retryable = true,
        field = "handles",
        schema_ref = "frdc://schema/data.align",
    ))
    datasets = MEM.TimeSeriesData[_df_load_ts(r, ctx) for r in refs]
    tf = params[:target_frequency] === nothing ? nothing : _df_parse_frequency(params[:target_frequency])
    return MEM.align_data(
        datasets;
        join = params[:join],
        target_frequency = tf,
        low_freq_anchor = params[:low_freq_anchor],
        rename_duplicates = params[:rename_duplicates],
    )
end

function _handle_data_ragged_edge(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.inspect_ragged_edge(_df_load_ts(params[:handle], ctx))
end

function _handle_data_trim_ragged_edge(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _df_load_ts(params[:handle], ctx)
    return MEM.trim_ragged_edge(d; mode = params[:mode], vars = _de_parse_var_list(params[:vars], d))
end

function _handle_data_extract_balanced(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _df_load_ts(params[:handle], ctx)
    return MEM.extract_balanced(d; vars = _de_parse_var_list(params[:vars], d))
end

function _handle_data_pad_horizon(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _df_load_ts(params[:handle], ctx)
    return MEM.pad_horizon(d, params[:horizon])
end

"""
    register_data_frequency_ops!()

Register the 7 MacroEconometricModels v2.2.0 frequency conversion, alignment,
ragged-edge inspection/trimming, and horizon-padding operations under pillar `:data`.
"""
function register_data_frequency_ops!()::Nothing
    freq_choices = ["daily", "weekly", "monthly", "quarterly", "semiannual", "yearly"]

    register_op!(OpSpec(
        "data.aggregate-freq",
        _handle_data_aggregate_freq;
        pillar = :data,
        summary = "Temporally aggregate a TimeSeriesData or PanelData container to a lower calendar frequency.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle."),
            ParamSpec(:target; type = :symbol, required = true, choices = freq_choices, description = "Target lower calendar frequency."),
            ParamSpec(:agg; type = :string, default = "mean", description = "Aggregation rule symbol (mean, sum, last, first, median, min, max), JSON array, or JSON object per variable.", upstream_kwarg = :agg),
            ParamSpec(:complete_only; type = :bool, default = true, description = "Keep only complete calendar buckets.", upstream_kwarg = :complete_only),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = ["timeseries", "panel"], description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :aggregate_frequency,
        upstream_kwargs = [:agg, :complete_only],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "frequency", "aggregate", "temporal"],
    ))

    register_op!(OpSpec(
        "data.disaggregate-freq",
        _handle_data_disaggregate_freq;
        pillar = :data,
        summary = "Temporally disaggregate a low-frequency TimeSeriesData container (Denton, Chow-Lin, Fernandez, Litterman).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Low-frequency TimeSeriesData handle."),
            ParamSpec(:target; type = :symbol, required = true, choices = freq_choices, description = "Target higher calendar frequency."),
            ParamSpec(:indicators; type = :handle, default = nothing, description = "Optional high-frequency indicator TimeSeriesData handle.", upstream_kwarg = :indicators),
            ParamSpec(:method; type = :symbol, default = :denton_cholette, choices = ["denton_cholette", "denton", "chow_lin", "fernandez", "litterman"], description = "Temporal disaggregation method.", upstream_kwarg = :method),
            ParamSpec(:conversion; type = :symbol, default = :sum, choices = ["sum", "mean", "last", "first"], description = "Aggregation constraint rule.", upstream_kwarg = :conversion),
            ParamSpec(:rho; type = :float, default = nothing, exclusive_min = -1.0, exclusive_max = 1.0, description = "Optional AR(1) autocorrelation override for Chow-Lin/Litterman.", upstream_kwarg = :rho),
            ParamSpec(:include_intercept; type = :bool, default = true, description = "Include an intercept in indicator regressions.", upstream_kwarg = :include_intercept),
        ],
        upstream_fn = :disaggregate_frequency,
        upstream_kwargs = [:indicators, :method, :conversion, :rho, :include_intercept],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "frequency", "disaggregate", "denton", "chow-lin"],
    ))

    register_op!(OpSpec(
        "data.align",
        _handle_data_align;
        pillar = :data,
        summary = "Align and merge multiple TimeSeriesData handles onto a common calendar or time grid.",
        params = [
            ParamSpec(:handles; type = :array_string, required = true, description = "Ordered TimeSeriesData handles to align."),
            ParamSpec(:join; type = :symbol, default = :outer, choices = ["outer", "inner", "left", "right"], description = "Calendar join mode.", upstream_kwarg = :join),
            ParamSpec(:target_frequency; type = :symbol, default = nothing, choices = freq_choices, description = "Optional common target frequency.", upstream_kwarg = :target_frequency),
            ParamSpec(:low_freq_anchor; type = :symbol, default = :end, choices = ["end", "start"], description = "Anchor position when embedding low-frequency series.", upstream_kwarg = :low_freq_anchor),
            ParamSpec(:rename_duplicates; type = :bool, default = true, description = "Auto-suffix duplicate variable names across inputs.", upstream_kwarg = :rename_duplicates),
        ],
        upstream_fn = :align_data,
        upstream_kwargs = [:join, :target_frequency, :low_freq_anchor, :rename_duplicates],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "align", "merge", "frequency"],
    ))

    register_op!(OpSpec(
        "data.ragged-edge",
        _handle_data_ragged_edge;
        pillar = :data,
        summary = "Inspect leading, interior, and trailing missingness bounds (RaggedEdgeSummary) of a TimeSeriesData handle.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData handle or tabular file path."),
        ],
        upstream_fn = :inspect_ragged_edge,
        upstream_kwargs = Symbol[],
        accepts_handle = true, produces_handle = true,
        tags = ["data", "ragged-edge", "missing", "diagnostics"],
    ))

    register_op!(OpSpec(
        "data.trim-ragged-edge",
        _handle_data_trim_ragged_edge;
        pillar = :data,
        summary = "Trim leading and trailing missing rows according to all_missing or balanced_core mode.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData handle or tabular file path."),
            ParamSpec(:mode; type = :symbol, default = :balanced_core, choices = ["all_missing", "balanced_core"], description = "Boundary trimming rule.", upstream_kwarg = :mode),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables determining trim bounds.", upstream_kwarg = :vars),
        ],
        upstream_fn = :trim_ragged_edge,
        upstream_kwargs = [:mode, :vars],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "ragged-edge", "trim", "clean"],
    ))

    register_op!(OpSpec(
        "data.extract-balanced",
        _handle_data_extract_balanced;
        pillar = :data,
        summary = "Extract the longest contiguous subperiod in which all selected variables are finite.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData handle or tabular file path."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables required to be finite.", upstream_kwarg = :vars),
        ],
        upstream_fn = :extract_balanced,
        upstream_kwargs = [:vars],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "balanced", "ragged-edge", "extract"],
    ))

    register_op!(OpSpec(
        "data.pad-horizon",
        _handle_data_pad_horizon;
        pillar = :data,
        summary = "Append horizon trailing NaN rows with extrapolated calendar dates and extended time_index.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData handle or tabular file path."),
            ParamSpec(:horizon; type = :int, required = true, min_val = 0.0, description = "Non-negative number of trailing periods to append."),
        ],
        upstream_fn = :pad_horizon,
        upstream_kwargs = Symbol[],
        accepts_handle = true, produces_handle = true, supports_plot = true,
        tags = ["data", "pad", "horizon", "forecast"],
    ))

    return nothing
end
