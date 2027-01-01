# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _REPORT_KWARG_CACHE = Base.Lockable(Dict{DataType,Tuple{Bool,Vector{Symbol}}}(), ReentrantLock())

const _GLOBAL_ENUM_CHOICES = (
    ("--out-format", "{json|ndjson|csv|text|latex|html}"),
    ("--detail", "{full|summary}"),
    ("--table-layout", "{columnar|rows}"),
    ("--precision", "{exact|0..16}"),
    ("--plot-theme", "{default|dark}"),
)

function _is_columnar_namedtuple(obj)::Bool
    obj isa NamedTuple || return false
    isempty(obj) && return false
    vals = values(obj)
    all(v -> v isa AbstractVector, vals) || return false
    n0 = length(first(vals))
    return all(v -> length(v) == n0, vals)
end

function _is_columnar_dict(obj)::Bool
    obj isa AbstractDict || return false
    isempty(obj) && return false
    vals = collect(values(obj))
    all(v -> v isa AbstractVector, vals) || return false
    n0 = length(first(vals))
    return all(v -> length(v) == n0, vals)
end

function _is_structured_mem_namedtuple(nt::NamedTuple)::Bool
    ks = keys(nt)
    ((:effects in ks) && (:se in ks) && (:varnames in ks) && (:categories in ks)) && return true
    ((:statistic in ks) && (:pvalue in ks) && (:pairs in ks)) && return true
    if (:results in ks) && (:conclusion in ks) && (nt.results isa AbstractDict)
        return all(k -> k isa Symbol, keys(nt.results)) &&
               all(v -> v isa MEM.AbstractUnitRootTest, values(nt.results))
    end
    return false
end

function _render_escape_html(s::AbstractString)::String
    return replace(String(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;", "'" => "&#39;")
end

function _render_escape_latex(s::AbstractString)::String
    out = IOBuffer()
    for ch in String(s)
        if ch == '\\'; print(out, "\\textbackslash{}")
        elseif ch == '&'; print(out, "\\&")
        elseif ch == '%'; print(out, "\\%")
        elseif ch == '$'; print(out, "\\\$")
        elseif ch == '#'; print(out, "\\#")
        elseif ch == '_'; print(out, "\\_")
        elseif ch == '{'; print(out, "\\{")
        elseif ch == '}'; print(out, "\\}")
        elseif ch == '~'; print(out, "\\textasciitilde{}")
        elseif ch == '^'; print(out, "\\textasciicircum{}")
        else; print(out, ch)
        end
    end
    return String(take!(out))
end

function _format_report_cell(v)::String
    if v === nothing || v isa Missing
        return ""
    elseif v isa Bool
        return v ? "true" : "false"
    elseif v isa Integer
        return string(v)
    elseif v isa AbstractFloat
        isnan(v) && return "NaN"
        isinf(v) && return v > 0 ? "Inf" : "-Inf"
        return @sprintf("%.6g", Float64(v))
    elseif v isa Symbol
        return String(v)
    elseif v isa AbstractVector
        length(v) == 1 && return _format_report_cell(first(v))
        isempty(v) && return ""
        return join(String[_format_report_cell(el) for el in v], ", ")
    elseif v isa AbstractDict
        return _format_dict_cell(v)
    else
        return string(v)
    end
end

function _column_is_numeric(col::AbstractVector)::Bool
    isempty(col) && return false
    for el in col
        (el === nothing || el isa Missing) && continue
        if el isa AbstractVector && length(el) == 1
            x = first(el)
            (x isa Real && !(x isa Bool)) || return false
        elseif !(el isa Real && !(el isa Bool))
            return false
        end
    end
    return true
end

function _render_row_table_backend(
    headers::Vector{String},
    cols_fmt::Vector{Vector{String}},
    num_flags::Vector{Bool},
    nrows_total::Int,
    nrows_shown::Int,
    backend::Symbol,
)::String
    nc = length(headers)
    if backend === :latex
        align_s = join(Char[nf ? 'r' : 'l' for nf in num_flags], "")
        return sprint() do io
            println(io, "\\begin{tabular}{", align_s, "}")
            println(io, "\\hline")
            println(io, join(String[_render_escape_latex(h) for h in headers], " & "), " \\\\")
            println(io, "\\hline")
            for r in 1:nrows_shown
                println(io, join(String[_render_escape_latex(cols_fmt[j][r]) for j in 1:nc], " & "), " \\\\")
            end
            println(io, "\\hline")
            println(io, "\\end{tabular}")
            if nrows_total > nrows_shown
                println(io, "% showing ", nrows_shown, " of ", nrows_total, " rows")
            end
        end
    elseif backend === :html
        return sprint() do io
            println(io, "<table>")
            print(io, "<thead><tr>")
            for j in 1:nc
                al = num_flags[j] ? " style=\"text-align:right\"" : ""
                print(io, "<th", al, ">", _render_escape_html(headers[j]), "</th>")
            end
            println(io, "</tr></thead>")
            println(io, "<tbody>")
            for r in 1:nrows_shown
                print(io, "<tr>")
                for j in 1:nc
                    al = num_flags[j] ? " style=\"text-align:right\"" : ""
                    print(io, "<td", al, ">", _render_escape_html(cols_fmt[j][r]), "</td>")
                end
                println(io, "</tr>")
            end
            println(io, "</tbody>")
            println(io, "</table>")
            if nrows_total > nrows_shown
                println(io, "<p>Showing ", nrows_shown, " of ", nrows_total, " rows.</p>")
            end
        end
    else
        widths = Int[textwidth(headers[j]) for j in 1:nc]
        for j in 1:nc, r in 1:nrows_shown
            w = textwidth(cols_fmt[j][r])
            w > widths[j] && (widths[j] = w)
        end
        pad_cell(s, w, right) = right ? (" "^max(0, w - textwidth(s)) * s) : (s * " "^max(0, w - textwidth(s)))
        return sprint() do io
            hdr_line = join(String[pad_cell(headers[j], widths[j], num_flags[j]) for j in 1:nc], "  ")
            sep_line = join(String["-"^widths[j] for j in 1:nc], "  ")
            println(io, hdr_line)
            println(io, sep_line)
            for r in 1:nrows_shown
                println(io, join(String[pad_cell(cols_fmt[j][r], widths[j], num_flags[j]) for j in 1:nc], "  "))
            end
            if nrows_total > nrows_shown
                println(io, "... (showing ", nrows_shown, " of ", nrows_total, " rows)")
            end
        end
    end
end

function _render_columnar_backend(cols::NamedTuple, backend::Symbol, max_rows)::String
    cnames = keys(cols)
    isempty(cnames) && return ""
    nc = length(cnames)
    nrows = length(getfield(cols, first(cnames)))
    if nrows == 1 && nc > 1
        k_col = String[String(k) for k in cnames]
        v_col = String[_format_report_cell(getfield(cols, k)[1]) for k in cnames]
        cap = (max_rows isa Integer && max_rows > 0) ? min(nc, Int(max_rows)) : nc
        return _render_row_table_backend(
            ["Field", "Value"],
            [k_col[1:cap], v_col[1:cap]],
            [false, false],
            nc,
            cap,
            backend,
        )
    end
    cap = (max_rows isa Integer && max_rows > 0) ? min(nrows, Int(max_rows)) : nrows
    headers = String[String(k) for k in cnames]
    cols_fmt = Vector{String}[]
    num_flags = Bool[]
    for k in cnames
        col = getfield(cols, k)
        push!(num_flags, _column_is_numeric(col))
        push!(cols_fmt, String[_format_report_cell(col[r]) for r in 1:cap])
    end
    return _render_row_table_backend(headers, cols_fmt, num_flags, nrows, cap, backend)
end

function _render_kv_pairs_backend(pairs_vec::Vector{Pair{String,Any}}, backend::Symbol, max_rows)::String
    nrows = length(pairs_vec)
    nrows == 0 && return ""
    cap = (max_rows isa Integer && max_rows > 0) ? min(nrows, Int(max_rows)) : nrows
    k_col = String[p.first for p in pairs_vec[1:cap]]
    v_col = String[_format_report_cell(p.second) for p in pairs_vec[1:cap]]
    return _render_row_table_backend(["Field", "Value"], [k_col, v_col], [false, false], nrows, cap, backend)
end

function _render_tabular_object_report(obj, backend::Symbol, max_rows)::Union{Nothing,String}
    if obj isa NamedTuple && !_is_structured_mem_namedtuple(obj)
        if _is_columnar_namedtuple(obj)
            return _render_columnar_backend(obj, backend, max_rows)
        end
        isempty(obj) && return ""
        pairs_vec = Pair{String,Any}[String(k) => getfield(obj, k) for k in keys(obj)]
        return _render_kv_pairs_backend(pairs_vec, backend, max_rows)
    elseif obj isa AbstractDict && _is_columnar_dict(obj)
        ks = sort!(String[string(k) for k in keys(obj)])
        kmap = Dict{String,Any}(string(k) => v for (k, v) in pairs(obj))
        nt = NamedTuple{Tuple(Symbol(k) for k in ks)}(Tuple(kmap[k] for k in ks))
        return _render_columnar_backend(nt, backend, max_rows)
    end
    return nothing
end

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

    tab_text = _render_tabular_object_report(obj, backend, max_rows)
    if tab_text !== nothing
        warnings = conf_level !== nothing ?
            String["Report option 'conf_level' is not supported by $(nameof(typeof(obj))); ignored."] :
            String[]
        repro !== nothing && push!(warnings, "Report option 'repro' is not supported by $(nameof(typeof(obj))); ignored.")
        return (tab_text, warnings)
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
                row_nf = Dict{String,String}()
                for c in cnames
                    val = getfield(tp.columns, c)[r]
                    lbl = _nonfinite_label(val)
                    lbl !== nothing && (row_nf[String(c)] = lbl)
                    first_field || write(io, ',')
                    first_field = false
                    _write_json_string(io, String(c))
                    write(io, ':')
                    write_json_value(io, val; precision = precision)
                end
                if !isempty(row_nf)
                    first_field || write(io, ',')
                    _write_json_string(io, "_nonfinite")
                    write(io, ':')
                    write_json_value(io, row_nf; precision = precision)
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
                enum_names = Set{String}(first.(collect(_GLOBAL_ENUM_CHOICES)))
                push!(enum_names, "--format")
                println(io, "  ", join(String["$(f) $(ch)" for (f, ch) in _GLOBAL_ENUM_CHOICES], "  "))
                rest = String[string(f) for f in gflags if !(string(f) in enum_names)]
                !isempty(rest) && println(io, "  ", join(rest, " "))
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
