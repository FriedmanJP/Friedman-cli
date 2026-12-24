# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _REPORT_KWARG_CACHE = Base.Lockable(Dict{DataType,Tuple{Bool,Vector{Symbol}}}(), ReentrantLock())

function _report_kwargs_for(::Type{T})::Tuple{Bool,Vector{Symbol}} where {T}
    cached = lock(_REPORT_KWARG_CACHE) do tbl
        get(tbl, T, nothing)
    end
    cached !== nothing && return cached

    has_rep = hasmethod(MEM.report, Tuple{IO,T})
    kws = Symbol[]
    if has_rep
        try
            m = which(MEM.report, Tuple{IO,T})
            for k in Base.kwarg_decl(m)
                push!(kws, k)
            end
        catch
            # Fallback to empty kwarg list if method dispatch is ambiguous
        end
    end
    entry = (has_rep, kws)
    lock(_REPORT_KWARG_CACHE) do tbl
        tbl[T] = entry
    end
    return entry
end

"""
    render_report(obj; backend=:text, conf_level=nothing, repro=nothing, max_rows=nothing) -> Tuple{String,Vector{String}}

Render a formatted report by delegating directly to `MacroEconometricModels.with_display_backend`
and `MacroEconometricModels.report(io, obj; ...)`. Uses a memoized `Base.Lockable`
`Base.kwarg_decl` cache to forward only supported keyword arguments and emit clean
warnings for any unsupported requested options.
"""
function render_report(
    obj;
    backend::Symbol = :text,
    conf_level = nothing,
    repro = nothing,
    max_rows = nothing,
)::Tuple{String,Vector{String}}
    if !(backend in (:text, :latex, :html))
        throw(FrdcError(
            "usage/invalid-backend",
            "Unsupported report backend ':$(backend)'.";
            exit_code = 2,
            retryable = true,
            field = "backend",
            expected = "text, latex, html",
            got = string(backend),
        ))
    end

    has_rep, supported_kws = _report_kwargs_for(typeof(obj))
    has_varargs = any(k -> endswith(string(k), "..."), supported_kws)

    default_cl = conf_level === nothing ? default_coef_conf_level(obj) : nothing
    eff_conf = conf_level !== nothing ? conf_level : default_cl

    fwd = Pair{Symbol,Any}[]
    warnings = String[]
    if eff_conf !== nothing
        if has_rep && (has_varargs || (:conf_level in supported_kws))
            push!(fwd, :conf_level => eff_conf)
        elseif conf_level !== nothing
            push!(warnings, "Report option 'conf_level' is not supported by $(nameof(typeof(obj))); ignored.")
        end
    end
    for (k, v) in ((:repro, repro), (:max_rows, max_rows))
        v === nothing && continue
        if has_rep && (has_varargs || (k in supported_kws))
            push!(fwd, k => v)
        else
            push!(warnings, "Report option '$(k)' is not supported by $(nameof(typeof(obj))); ignored.")
        end
    end

    text = MEM.with_display_backend(backend) do
        sprint() do io
            if has_rep
                if isempty(fwd)
                    MEM.report(io, obj)
                else
                    MEM.report(io, obj; fwd...)
                end
            else
                show(io, obj)
            end
        end
    end

    text = normalize_upstream_report(obj, text, backend)
    return (text, warnings)
end

function _render_ndjson(env::Envelope, precision::Union{Nothing,Int})::String
    if env.status == "error" || isempty(env.tables)
        return sprint() do io
            write_envelope_json(io, env; layout = :columnar, precision = precision)
            write(io, '\n')
        end
    end

    multi = length(env.tables) > 1
    return sprint() do io
        for tp in env.tables
            cnames = keys(tp.columns)
            for r in 1:tp.nrows_returned
                write(io, '{')
                first_field = true
                if multi
                    _write_json_string(io, "_table")
                    write(io, ':')
                    _write_json_string(io, tp.name)
                    first_field = false
                end
                for c in cnames
                    first_field || write(io, ',')
                    first_field = false
                    _write_json_string(io, String(c))
                    write(io, ':')
                    write_json_value(io, getfield(tp.columns, c)[r]; precision = precision)
                end
                write(io, "}\n")
            end
        end
    end
end

function _render_csv(env::Envelope)::String
    if env.status == "error" && env.error !== nothing
        err_cols = (
            code = [env.error.code],
            exit_code = [env.error.exit_code],
            message = [env.error.message],
        )
        return sprint() do io
            write_csv_columns(io, err_cols)
        end
    end
    isempty(env.tables) && return ""
    if env.status == "ok" && length(env.tables) > 1
        avail = join(String[t.name for t in env.tables], ", ")
        throw(FrdcError(
            "usage/ambiguous-view",
            "CSV format requires --view (or --slice-view) on multi-table outputs. Available views: $(avail).";
            exit_code = 2,
            retryable = true,
            field = "view",
            expected = avail,
        ))
    end
    return sprint() do io
        write_csv_columns(io, env.tables[1].columns)
    end
end

function _render_compact_text_table(io::IO, tp::TablePayload)::Nothing
    cnames = keys(tp.columns)
    isempty(cnames) && return nothing
    println(io, join([String(c) for c in cnames], '\t'))
    for r in 1:tp.nrows_returned
        vals = Vector{String}(undef, length(cnames))
        for (j, c) in enumerate(cnames)
            v = getfield(tp.columns, c)[r]
            vals[j] = (v === nothing || v isa Missing) ? "" : string(v)
        end
        println(io, join(vals, '\t'))
    end
    if tp.truncated
        println(io, "# truncated: showing $(tp.nrows_returned) of $(tp.nrows_total) rows")
    end
    return nothing
end

function _render_help_text(help_dict::AbstractDict)::String
    return sprint() do io
        if haskey(help_dict, "commands")
            cli_v = get(help_dict, "cli_version", "")
            mems_v = get(help_dict, "mems_version", "")
            jl_v = get(help_dict, "julia_version", "")
            total = get(help_dict, "total_ops", 0)
            println(io, "frdc ", cli_v, " (MacroEconometricModels ", mems_v, ", Julia ", jl_v, ") — ", total, " operations")
            println(io, "Usage: ", get(help_dict, "usage", "frdc <command> [--<kebab-flag> <value>]"))
            cmds = get(help_dict, "commands", Any[])
            if cmds isa AbstractVector && !isempty(cmds)
                println(io, "\nCommands:")
                println(io, "  ", join(String[string(c) for c in cmds], ", "))
            end
            pils = get(help_dict, "pillars", Any[])
            if pils isa AbstractVector && !isempty(pils)
                println(io, "\nPillars:")
                for p in pils
                    p isa AbstractDict || continue
                    pname = string(get(p, "pillar", get(p, "name", "")))
                    pcount = get(p, "count", 0)
                    psum = string(get(p, "summary", ""))
                    println(io, "  ", rpad(pname, 14), lpad(string(pcount), 3), "  ", psum)
                end
            end
            gflags = get(help_dict, "global_flags", Any[])
            if gflags isa AbstractVector && !isempty(gflags)
                println(io, "\nGlobal flags:")
                println(io, "  ", join(String[string(f) for f in gflags], " "))
            end
            println(io, "\nDiscovery:")
            println(io, "  frdc schema --search <query> | frdc schema --pillar <pillar> | frdc schema --op <op_id>")
        elseif haskey(help_dict, "prefix")
            pfx = string(get(help_dict, "prefix", ""))
            ops = get(help_dict, "operations", Any[])
            println(io, replace(pfx, "." => " "), " (", get(help_dict, "count", 0), " operations):")
            if ops isa AbstractVector
                for entry in ops
                    entry isa AbstractDict || continue
                    cmd = string(get(entry, "command", get(entry, "op", "")))
                    println(io, "  ", rpad(cmd, 34), " ", string(get(entry, "summary", "")))
                end
            end
            println(io, "\nRun 'frdc <command> --help' or 'frdc schema --op <op_id>' for flags and JSON Schema.")
        elseif haskey(help_dict, "op")
            op_id = string(get(help_dict, "op", ""))
            path = get(help_dict, "path", Any[])
            cmd = path isa AbstractVector && !isempty(path) ?
                "frdc " * join(String[string(t) for t in path], " ") :
                "frdc " * replace(op_id, "." => " ")
            println(io, op_id, "  [pillar: ", string(get(help_dict, "pillar", "")), "]")
            println(io, string(get(help_dict, "summary", "")))
            println(io, "Usage: ", cmd, " [--<flag> <value> | --params '{...}']")
            flags = get(help_dict, "cli_flags", Any[])
            if flags isa AbstractVector && !isempty(flags)
                println(io, "\nFlags:")
                for fl in flags
                    fl isa AbstractDict || continue
                    fstr = string(get(fl, "flag", ""))
                    ftype = string(get(fl, "type", "string"))
                    req = get(fl, "required", false) === true ? " [required]" : ""
                    def = get(fl, "default", nothing)
                    def_s = def === nothing ? "" : " (default: $(def))"
                    ch = get(fl, "choices", nothing)
                    ch_s = (ch isa AbstractVector && !isempty(ch)) ?
                        " {" * join(String[string(c) for c in ch], "|") * "}" : ""
                    println(io, "  ", rpad(fstr, 24), ftype, req, ch_s, def_s)
                    desc = string(get(fl, "description", ""))
                    !isempty(desc) && println(io, "      ", desc)
                end
            end
        else
            println(io, "frdc — run 'frdc --help' or 'frdc schema' for operations.")
        end
    end
end

function _render_fallback_text(env::Envelope)::String
    if env.error !== nothing
        return sprint() do io
            println(io, "ERROR [", env.error.code, "] (exit ", env.error.exit_code, "): ", env.error.message)
            if env.error.fix_hint !== nothing && !isempty(env.error.fix_hint)
                println(io, "Hint: ", env.error.fix_hint)
            end
        end
    end
    if !isempty(env.tables)
        return sprint() do io
            for (idx, tp) in enumerate(env.tables)
                idx > 1 && println(io)
                length(env.tables) > 1 && println(io, "# ", tp.name)
                _render_compact_text_table(io, tp)
            end
        end
    end
    return "status: $(env.status)\nop: $(env.op)\n"
end

"""
    render_output(env::Envelope, ctx::ExecutionContext) -> String

Serialize an `Envelope` according to `ctx.format`:
- `:json`: Envelope v2 JSON (`ctx.table_layout` columnar or rows, `ctx.wire_precision`).
- `:ndjson`: newline-delimited JSON objects streamed per table row.
- `:csv`: pure-Base RFC-4180 comma-separated output via `write_csv_columns`.
- `:text`, `:latex`, `:html`: returns `env.reports[string(ctx.format)]` verbatim when
  present, falling back to a compact plain summary otherwise.
"""
function render_output(env::Envelope, ctx::ExecutionContext)::String
    fmt = ctx.format
    if fmt == :json
        eff_env = if ctx.max_output_bytes !== nothing &&
                     ctx.max_output_bytes > 0 &&
                     !any(a -> a.kind == "spill", env.artifacts)
            apply_output_budget_spill(env, ctx)
        else
            env
        end
        return sprint() do io
            write_envelope_json(io, eff_env; layout = ctx.table_layout, precision = ctx.wire_precision)
        end
    elseif fmt == :ndjson
        return _render_ndjson(env, ctx.wire_precision)
    elseif fmt == :csv
        return _render_csv(env)
    elseif fmt in (:text, :latex, :html)
        key = String(fmt)
        if haskey(env.reports, key)
            return env.reports[key]
        end
        return _render_fallback_text(env)
    else
        throw(FrdcError(
            "usage/invalid-format",
            "Unsupported output format ':$(fmt)'.";
            exit_code = 2,
            retryable = true,
            field = "format",
            expected = "json, ndjson, csv, text, latex, html",
            got = string(fmt),
        ))
    end
end
