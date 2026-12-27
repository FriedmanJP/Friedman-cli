# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _batch_opt_symbol(job::AbstractDict, key::String, fallback::Symbol)::Symbol
    v = get(job, key, nothing)
    v === nothing && return fallback
    s = lowercase(strip(string(v)))
    if !(s in ("default", "dark"))
        throw(FrdcError(
            "usage/invalid-choice",
            "Invalid plot theme '$(v)' in batch entry.";
            exit_code = 2,
            retryable = true,
            field = "batch.$(key)",
            expected = "default, dark",
            got = string(v),
        ))
    end
    return Symbol(s)
end

function _batch_opt_string(job::AbstractDict, key::String, fallback::Union{Nothing,String})::Union{Nothing,String}
    v = get(job, key, nothing)
    v === nothing && return fallback
    v isa AbstractString && return String(v)
    v isa Symbol && return string(v)
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid string value for batch.$(key).";
        exit_code = 2,
        retryable = true,
        field = "batch.$(key)",
        expected = "string",
        got = human_json_type(v),
    ))
end

function _batch_opt_index_or_name(job::AbstractDict, key::String, fallback::Union{Nothing,String})::Union{Nothing,String}
    v = get(job, key, nothing)
    v === nothing && return fallback
    v isa AbstractString && return String(v)
    v isa Symbol && return string(v)
    (v isa Integer && !(v isa Bool)) && return string(v)
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid selector value for batch.$(key).";
        exit_code = 2,
        retryable = true,
        field = "batch.$(key)",
        expected = "string or integer",
        got = human_json_type(v),
    ))
end

function _batch_opt_float(job::AbstractDict, key::String, fallback::Union{Nothing,Float64})::Union{Nothing,Float64}
    v = get(job, key, nothing)
    v === nothing && return fallback
    if v isa Bool
        throw(FrdcError(
            "usage/invalid-type",
            "Invalid number '$(v)' for batch.$(key).";
            exit_code = 2,
            retryable = true,
            field = "batch.$(key)",
            expected = "number",
            got = "boolean",
        ))
    elseif v isa Real
        return Float64(v)
    elseif v isa AbstractString
        parsed = tryparse(Float64, strip(String(v)))
        parsed === nothing && throw(FrdcError(
            "usage/invalid-type",
            "Invalid number '$(v)' for batch.$(key).";
            exit_code = 2,
            retryable = true,
            field = "batch.$(key)",
            expected = "number",
            got = String(v),
        ))
        return parsed
    end
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid number for batch.$(key).";
        exit_code = 2,
        retryable = true,
        field = "batch.$(key)",
        expected = "number",
        got = human_json_type(v),
    ))
end

function _batch_opt_int(job::AbstractDict, key::String, fallback::Union{Nothing,Int})::Union{Nothing,Int}
    v = get(job, key, nothing)
    v === nothing && return fallback
    if v isa Bool
        throw(FrdcError(
            "usage/invalid-type",
            "Invalid integer '$(v)' for batch.$(key).";
            exit_code = 2,
            retryable = true,
            field = "batch.$(key)",
            expected = "integer",
            got = string(v),
        ))
    elseif v isa Integer
        return Int(v)
    elseif v isa AbstractString
        parsed = tryparse(Int, strip(String(v)))
        parsed === nothing && throw(FrdcError(
            "usage/invalid-type",
            "Invalid integer '$(v)' for batch.$(key).";
            exit_code = 2,
            retryable = true,
            field = "batch.$(key)",
            expected = "integer",
            got = String(v),
        ))
        return parsed
    end
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid integer '$(v)' for batch.$(key).";
        exit_code = 2,
        retryable = true,
        field = "batch.$(key)",
        expected = "integer",
        got = string(v),
    ))
end

function _batch_opt_strvec(
    job::AbstractDict,
    key::String,
    fallback::Union{Nothing,Vector{String}},
)::Union{Nothing,Vector{String}}
    v = get(job, key, nothing)
    v === nothing && return fallback
    if v isa AbstractVector
        return String[string(el) for el in v]
    elseif v isa AbstractString
        return _parse_csv_strings(v)
    end
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid string list for batch.$(key).";
        exit_code = 2,
        retryable = true,
        field = "batch.$(key)",
        expected = "array of strings",
        got = string(v),
    ))
end

function _batch_opt_var_labels(job::AbstractDict, key::String, fallback)
    v = get(job, key, nothing)
    v === nothing && return fallback
    if v isa AbstractDict || v isa AbstractVector || v isa AbstractString
        return v
    end
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid variable-label specification for batch.$(key).";
        exit_code = 2,
        retryable = true,
        field = "batch.$(key)",
        expected = "array of strings, CSV string, or {\"old\":\"new\"} object",
        got = human_json_type(v),
    ))
end

function _handle_plot(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)

    if params[:describe]
        desc = describe_plot_target(obj)
        desc["handle"] = params[:handle]
        return desc
    end

    batch_jobs = params[:batch]
    if batch_jobs !== nothing
        if !(batch_jobs isa AbstractVector)
            throw(FrdcError(
                "usage/invalid-type",
                "Parameter '--batch' must be a JSON array of plot job objects.";
                exit_code = 2,
                retryable = true,
                field = "batch",
                expected = "JSON array of objects with 'out' path",
                got = human_json_type(batch_jobs),
                fix_hint = "Example: --batch '[{\"out\":\"a.svg\"},{\"out\":\"b.png\",\"title\":\"Alt\"}]'.",
            ))
        end
        artifacts = ArtifactPayload[]
        for (i, raw_job) in enumerate(batch_jobs)
            if !(raw_job isa AbstractDict)
                throw(FrdcError(
                    "usage/invalid-type",
                    "Batch plot entry #$(i) must be a JSON object.";
                    exit_code = 2,
                    retryable = true,
                    field = "batch[$(i)]",
                    expected = "JSON object",
                    got = human_json_type(raw_job),
                ))
            end
            job_out = get(raw_job, "out", nothing)
            if !(job_out isa AbstractString) || isempty(strip(String(job_out)))
                throw(FrdcError(
                    "usage/missing-required",
                    "Batch plot entry #$(i) is missing required string field 'out'.";
                    exit_code = 2,
                    retryable = true,
                    field = "batch[$(i)].out",
                    expected = "output file path (.svg, .png, .pdf, .html, or .htm)",
                    got = string(job_out),
                ))
            end
            bx = _batch_opt_index_or_name(raw_job, "x_var", nothing)
            bx === nothing && (bx = _batch_opt_index_or_name(raw_job, "x", params[:x_var]))
            by = _batch_opt_index_or_name(raw_job, "y_var", nothing)
            by === nothing && (by = _batch_opt_index_or_name(raw_job, "y", params[:y_var]))
            art = export_plot(
                obj,
                String(job_out);
                ctx = ctx,
                theme = _batch_opt_symbol(raw_job, "theme", params[:theme]),
                var = _batch_opt_index_or_name(raw_job, "var", params[:var]),
                shock = _batch_opt_index_or_name(raw_job, "shock", params[:shock]),
                x = bx,
                y = by,
                vars = _batch_opt_strvec(raw_job, "vars", params[:vars]),
                var_labels = _batch_opt_var_labels(raw_job, "var_labels", params[:var_labels]),
                view = _batch_opt_string(raw_job, "view", params[:view]),
                kind = _batch_opt_string(raw_job, "kind", params[:kind]),
                group = _batch_opt_index_or_name(raw_job, "group", params[:group]),
                dates = _batch_opt_strvec(raw_job, "dates", params[:dates]),
                max_rows = _batch_opt_int(raw_job, "max_rows", params[:max_rows]),
                max_vars = _batch_opt_int(raw_job, "max_vars", params[:max_vars]),
                ncols = _batch_opt_int(raw_job, "ncols", params[:ncols]),
                conf_level = _batch_opt_float(raw_job, "conf_level", params[:conf_level]),
                alpha = _batch_opt_float(raw_job, "alpha", params[:alpha]),
                width = _batch_opt_int(raw_job, "width", params[:width]),
                height = _batch_opt_int(raw_job, "height", params[:height]),
                dpi = _batch_opt_int(raw_job, "dpi", params[:dpi]),
                title = _batch_opt_string(raw_job, "title", params[:title]),
            )
            push!(artifacts, art)
        end
        summary = (
            path = String[a.path for a in artifacts],
            format = String[a.format for a in artifacts],
            bytes = Int[a.bytes for a in artifacts],
            sha256 = String[a.sha256 for a in artifacts],
        )
        return HandlerResult(summary; artifacts = artifacts)
    end

    out_path = params[:out]
    if out_path === nothing || isempty(strip(out_path))
        throw(FrdcError(
            "usage/missing-required",
            "Missing required parameter '--out' for plot export (or pass --describe or --batch).";
            exit_code = 2,
            retryable = true,
            field = "out",
            expected = "output path (.svg, .png, .pdf, .html, or .htm)",
            got = "missing",
            fix_hint = "Pass --out figure.svg (or .png, .pdf, .html, .htm), or pass --describe to inspect plot capabilities.",
            schema_ref = schema_uri("plot"),
        ))
    end

    art = export_plot(
        obj,
        out_path;
        ctx = ctx,
        theme = params[:theme],
        var = params[:var],
        shock = params[:shock],
        x = params[:x_var],
        y = params[:y_var],
        vars = params[:vars],
        var_labels = params[:var_labels],
        view = params[:view],
        kind = params[:kind],
        group = params[:group],
        dates = params[:dates],
        max_rows = params[:max_rows],
        max_vars = params[:max_vars],
        ncols = params[:ncols],
        conf_level = params[:conf_level],
        alpha = params[:alpha],
        width = params[:width],
        height = params[:height],
        dpi = params[:dpi],
        title = params[:title],
    )
    summary = Dict{String,Any}(
        "handle" => params[:handle],
        "path" => art.path,
        "format" => art.format,
        "mime_type" => art.mime_type,
        "bytes" => art.bytes,
        "sha256" => art.sha256,
    )
    return HandlerResult(summary; artifacts = ArtifactPayload[art])
end

"""
    register_plotting_ops!()

Register the polymorphic headless plotting operation under the `:plotting` pillar.
"""
function register_plotting_ops!()::Nothing
    register_op!(OpSpec(
        "plot",
        _handle_plot;
        pillar = :plotting,
        summary = "Render headless SVG, PNG, PDF, or interactive HTML plots for any plottable handle.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = true,
                description = "Handle reference (.jld2, workspace.jld2#key, or \$node) to plot.",
            ),
            ParamSpec(
                :out;
                type = :path,
                required = false,
                default = nothing,
                description = "Destination path (.svg, .png, .pdf, or .html). Required unless --describe or --batch is set.",
            ),
            ParamSpec(
                :theme;
                type = :symbol,
                required = false,
                default = :default,
                choices = ["default", "dark"],
                description = "Plot color theme.",
            ),
            ParamSpec(
                :var;
                type = :string,
                required = false,
                default = nothing,
                description = "Single response or series variable filter.",
                upstream_kwarg = :var,
            ),
            ParamSpec(
                :shock;
                type = :string,
                required = false,
                default = nothing,
                description = "Single shock filter.",
                upstream_kwarg = :shock,
            ),
            ParamSpec(
                :x_var;
                type = :string,
                required = false,
                default = nothing,
                description = "Horizontal-axis variable selector (name or 1-based index, e.g. for binscatter).",
                upstream_kwarg = :x,
            ),
            ParamSpec(
                :y_var;
                type = :string,
                required = false,
                default = nothing,
                description = "Vertical-axis variable selector (name or 1-based index, e.g. for binscatter).",
                upstream_kwarg = :y,
            ),
            ParamSpec(
                :vars;
                type = :array_string,
                required = false,
                default = nothing,
                description = "Comma-separated or array list of variables to include.",
                upstream_kwarg = :vars,
            ),
            ParamSpec(
                :var_labels;
                type = :json,
                required = false,
                default = nothing,
                description = "Explicit variable labels (ordered array/CSV string, or JSON object rename map {\"old\":\"new\"}).",
                upstream_kwarg = :var_labels,
            ),
            ParamSpec(
                :view;
                type = :string,
                required = false,
                default = nothing,
                description = "Named plot view selector.",
                upstream_kwarg = :view,
            ),
            ParamSpec(
                :kind;
                type = :string,
                required = false,
                default = nothing,
                description = "Plot subtype selector for multi-kind results.",
                upstream_kwarg = :kind,
            ),
            ParamSpec(
                :group;
                type = :string,
                required = false,
                default = nothing,
                description = "Panel entity selector (group name or 1-based group_id).",
                upstream_kwarg = :group,
            ),
            ParamSpec(
                :dates;
                type = :array_string,
                required = false,
                default = nothing,
                description = "Comma-separated or JSON array of calendar date labels for the x-axis.",
                upstream_kwarg = :dates,
            ),
            ParamSpec(
                :max_rows;
                type = :int,
                required = false,
                default = nothing,
                min_val = 1,
                description = "Maximum observation rows or bins displayed before downsampling.",
                upstream_kwarg = :max_rows,
            ),
            ParamSpec(
                :max_vars;
                type = :int,
                required = false,
                default = nothing,
                min_val = 1,
                description = "Maximum variable panels displayed.",
                upstream_kwarg = :max_vars,
            ),
            ParamSpec(
                :ncols;
                type = :int,
                required = false,
                default = nothing,
                min_val = 0,
                description = "Number of panel grid columns (0 for automatic layout).",
                upstream_kwarg = :ncols,
            ),
            ParamSpec(
                :conf_level;
                type = :float,
                required = false,
                default = nothing,
                description = "Confidence or credible interval level in (0, 1).",
                upstream_kwarg = :conf_level,
            ),
            ParamSpec(
                :alpha;
                type = :float,
                required = false,
                default = nothing,
                exclusive_min = 0.0,
                exclusive_max = 1.0,
                description = "Significance level alpha in (0, 1) for test critical-value lines (cannot be combined with --conf-level).",
                upstream_kwarg = :alpha,
            ),
            ParamSpec(
                :width;
                type = :int,
                required = false,
                default = nothing,
                description = "Output width in pixels.",
            ),
            ParamSpec(
                :height;
                type = :int,
                required = false,
                default = nothing,
                description = "Output height in pixels.",
            ),
            ParamSpec(
                :dpi;
                type = :int,
                required = false,
                default = nothing,
                description = "Raster resolution in dots per inch for PNG output.",
            ),
            ParamSpec(
                :title;
                type = :string,
                required = false,
                default = nothing,
                description = "Override figure title.",
                upstream_kwarg = :title,
            ),
            ParamSpec(
                :describe;
                type = :bool,
                required = false,
                default = false,
                description = "Describe plottability, CLI-exposed kwargs/flags, and available views without rendering.",
            ),
            ParamSpec(
                :batch;
                type = :json,
                required = false,
                default = nothing,
                description = "JSON array of plot specifications ({out, view, kind, group, dates, max_rows, max_vars, ncols, conf_level, alpha, var, shock, x_var, y_var, vars, var_labels, title, theme, width, height, dpi}).",
            ),
        ],
        upstream_fn = :plot_result,
        upstream_kwargs = [:var, :shock, :x, :y, :vars, :var_labels, :view, :kind, :group, :dates, :max_rows, :max_vars, :ncols, :conf_level, :alpha, :title],
        accepts_handle = true,
        supports_plot = true,
        tags = ["plot", "figure", "svg", "png", "pdf", "html", "headless", "plotting"],
    ))

    return nothing
end
