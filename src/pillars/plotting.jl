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
    return String(v)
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
                got = string(typeof(batch_jobs)),
                fix_hint = "Example: --batch '[{\"out\":\"a.svg\",\"view\":\"irf\"}]'.",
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
                    got = string(typeof(raw_job)),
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
                    expected = "output file path (.svg, .png, .pdf, or .html)",
                    got = string(job_out),
                ))
            end
            art = export_plot(
                obj,
                String(job_out);
                ctx = ctx,
                theme = _batch_opt_symbol(raw_job, "theme", params[:theme]),
                var = _batch_opt_string(raw_job, "var", params[:var]),
                shock = _batch_opt_string(raw_job, "shock", params[:shock]),
                vars = _batch_opt_strvec(raw_job, "vars", params[:vars]),
                var_labels = _batch_opt_strvec(raw_job, "var_labels", params[:var_labels]),
                view = _batch_opt_string(raw_job, "view", params[:view]),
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
            expected = "output path (.svg, .png, .pdf, or .html)",
            got = "missing",
            fix_hint = "Pass --out figure.svg (or .png, .pdf, .html), or pass --describe to inspect plot capabilities.",
            schema_ref = "frdc schema --op plot",
        ))
    end

    art = export_plot(
        obj,
        out_path;
        ctx = ctx,
        theme = params[:theme],
        var = params[:var],
        shock = params[:shock],
        vars = params[:vars],
        var_labels = params[:var_labels],
        view = params[:view],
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
                :vars;
                type = :array_string,
                required = false,
                default = nothing,
                description = "Comma-separated or array list of variables to include.",
                upstream_kwarg = :vars,
            ),
            ParamSpec(
                :var_labels;
                type = :array_string,
                required = false,
                default = nothing,
                description = "Explicit variable labels (e.g. for KalmanSmootherResult).",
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
                description = "Describe plottability, supported kwargs, and available views without rendering.",
            ),
            ParamSpec(
                :batch;
                type = :json,
                required = false,
                default = nothing,
                description = "JSON array of plot specifications ({out, view, var, shock, vars, var_labels, title, theme, width, height, dpi}).",
            ),
        ],
        upstream_fn = :plot_result,
        upstream_kwargs = [:var, :shock, :vars, :var_labels, :view, :title],
        accepts_handle = true,
        supports_plot = true,
        tags = ["plot", "figure", "svg", "png", "pdf", "html", "headless", "plotting"],
    ))

    return nothing
end
