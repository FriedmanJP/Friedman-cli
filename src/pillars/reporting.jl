# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _handle_report(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    eff_backend = if params[:backend] !== nothing
        params[:backend]
    elseif ctx.format in (:text, :latex, :html)
        ctx.format
    else
        :text
    end
    text, warns = render_report(
        obj;
        backend = eff_backend,
        conf_level = params[:conf_level],
        repro = params[:repro],
        max_rows = params[:max_rows],
    )
    summary = Dict{String,Any}(
        "handle" => params[:handle],
        "type" => string(nameof(typeof(obj))),
        "backend" => string(eff_backend),
        "bytes" => ncodeunits(text),
    )
    reports = Dict{String,String}(string(eff_backend) => text)
    if ctx.format == :text && eff_backend != :text
        reports["text"] = text
    end
    return HandlerResult(
        summary;
        reports = reports,
        warnings = warns,
    )
end

function _handle_report_refs(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    handle_arg = params[:handle]
    key_arg = params[:key]
    if handle_arg === nothing && key_arg === nothing
        throw(FrdcError(
            "usage/missing-required",
            "Specify either --handle or --key for report.refs.";
            exit_code = 2,
            retryable = true,
            field = "handle",
            expected = "--handle <path.jld2> or --key <method_symbol>",
            got = "neither",
            fix_hint = "Provide --handle <model.jld2> or --key <method_name> (for example --key johansen).",
            schema_ref = "frdc://schema/report.refs",
        ))
    end
    if handle_arg !== nothing && key_arg !== nothing
        throw(FrdcError(
            "usage/conflicting-options",
            "Specify either --handle or --key for report.refs, not both.";
            exit_code = 2,
            retryable = true,
            field = "handle",
            fix_hint = "Remove either --handle or --key.",
            schema_ref = "frdc://schema/report.refs",
        ))
    end

    fmt = params[:format]
    target_label = ""
    ref_text = ""
    try
        if handle_arg !== nothing
            obj = load_handle(handle_arg; ctx = ctx)
            target_label = string(nameof(typeof(obj)))
            ref_text = sprint(io -> MEM.refs(io, obj; format = fmt))
        else
            key_sym = Symbol(strip(key_arg))
            target_label = string(key_sym)
            ref_text = sprint(io -> MEM.refs(io, key_sym; format = fmt))
        end
    catch ex
        if ex isa ArgumentError
            throw(FrdcError(
                "data/unknown-ref",
                ex.msg;
                exit_code = 3,
                retryable = true,
                field = handle_arg !== nothing ? "handle" : "key",
                got = target_label,
                fix_hint = "Pass a valid handle or citation key, e.g. 'frdc report refs --handle <model.jld2>' or 'frdc report refs --key johansen'.",
            ))
        end
        rethrow()
    end

    summary = Dict{String,Any}(
        "target" => target_label,
        "format" => string(fmt),
        "bytes" => ncodeunits(ref_text),
        "references" => ref_text,
    )
    reports = Dict{String,String}(string(fmt) => ref_text)
    if fmt == :bibtex || ctx.format == :text
        reports["text"] = ref_text
    end
    return HandlerResult(summary; reports = reports)
end

"""
    register_reporting_ops!()

Register polymorphic reporting and bibliographic citation operations under the
`:reporting` pillar.
"""
function register_reporting_ops!()::Nothing
    register_op!(OpSpec(
        "report",
        _handle_report;
        pillar = :reporting,
        summary = "Render a formatted text, LaTeX, or HTML report for any model or result handle.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = true,
                description = "Handle reference (.jld2, workspace.jld2#key, or \$node).",
            ),
            ParamSpec(
                :backend;
                type = :symbol,
                required = false,
                default = nothing,
                choices = ["text", "latex", "html"],
                description = "Report display backend (defaults to global --format if text/latex/html, else text).",
            ),
            ParamSpec(
                :conf_level;
                type = :float,
                required = false,
                default = nothing,
                description = "Confidence level for uncertainty intervals.",
                upstream_kwarg = :conf_level,
            ),
            ParamSpec(
                :repro;
                type = :bool,
                required = false,
                default = nothing,
                description = "Include reproducibility metadata section when supported.",
                upstream_kwarg = :repro,
            ),
            ParamSpec(
                :max_rows;
                type = :int,
                required = false,
                default = nothing,
                description = "Maximum table rows included in the rendered report.",
                upstream_kwarg = :max_rows,
            ),
        ],
        upstream_fn = :report,
        upstream_kwargs = [:conf_level, :repro, :max_rows],
        accepts_handle = true,
        tags = ["report", "summary", "latex", "html", "text", "reporting"],
    ))

    register_op!(OpSpec(
        "report.refs",
        _handle_report_refs;
        pillar = :reporting,
        summary = "Emit bibliographic citations for a model handle or econometric method key.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = false,
                default = nothing,
                description = "Model or result handle reference to cite.",
            ),
            ParamSpec(
                :key;
                type = :string,
                required = false,
                default = nothing,
                description = "Econometric method or type citation key (for example johansen, fastica, VARModel).",
            ),
            ParamSpec(
                :format;
                type = :symbol,
                required = false,
                default = :text,
                choices = ["text", "bibtex", "latex", "html"],
                description = "Citation output format.",
                upstream_kwarg = :format,
            ),
        ],
        upstream_fn = :refs,
        upstream_kwargs = [:format],
        accepts_handle = true,
        tags = ["report", "refs", "citations", "bibtex", "bibliography", "reporting"],
    ))

    return nothing
end
