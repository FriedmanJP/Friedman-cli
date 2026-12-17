# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _GLOBAL_VALUE_FLAGS = (
    "--format", "--table-layout", "--detail", "--select", "--horizons",
    "--shocks", "--vars", "--max-rows", "--precision", "--seed",
    "--save", "--save-plot", "--plot-theme", "--log-level", "--view",
    "--params", "--max-output-bytes", "--agent-id",
    "--wait-ms", "--budget-wall-ms", "--budget-ram-mb",
)

const _GLOBAL_BOOL_FLAGS = ("--no-daemon", "--unsafe-allow-heavy", "--async", "--async-fallback")
const _META_FLAGS = ("--version", "--help", "--warranty", "--conditions")

function _meta_flag_sym(flag::String)::Union{Nothing,Symbol}
    flag == "--version" && return :version
    flag == "--help" && return :help
    flag == "--warranty" && return :warranty
    flag == "--conditions" && return :conditions
    return nothing
end

function _is_negative_number(tok::AbstractString)::Bool
    s = String(tok)
    length(s) >= 2 || return false
    s[1] == '-' || return false
    c2 = s[2]
    if isdigit(c2) || (c2 == '.' && length(s) >= 3 && isdigit(s[3]))
        return tryparse(Float64, s) !== nothing
    end
    return false
end

function _is_short_flag(tok::AbstractString)::Bool
    return startswith(tok, "-") && !startswith(tok, "--") && length(tok) >= 2 && !_is_negative_number(tok)
end

function _reject_short_flag(tok::AbstractString)
    throw(FrdcError(
        "usage/short-flag-unsupported",
        "Single-letter short flag '$(tok)' is unsupported. Use canonical --kebab-case long flags.";
        exit_code = 2,
        retryable = true,
        field = String(tok),
        expected = "--<kebab-case-flag>",
        got = String(tok),
        fix_hint = "Use canonical --kebab-case long flags (run 'frdc schema' to inspect valid flags).",
    ))
end

function _split_flag_token(tok::AbstractString)::Tuple{String,Union{Nothing,String}}
    idx = findfirst('=', tok)
    if idx === nothing
        return (String(tok), nothing)
    end
    return (String(tok[1:prevind(tok, idx)]), String(tok[nextind(tok, idx):end]))
end

function _parse_bool_str(flag::AbstractString, raw::AbstractString)::Bool
    low = lowercase(strip(String(raw)))
    low in ("true", "1", "yes") && return true
    low in ("false", "0", "no") && return false
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid boolean value '$(raw)' for '$(flag)'.";
        exit_code = 2,
        retryable = true,
        field = String(flag),
        expected = "true or false",
        got = String(raw),
        fix_hint = "Pass true or false for $(flag).",
    ))
end

function _parse_log_level(raw::AbstractString)::Logging.LogLevel
    low = lowercase(strip(String(raw)))
    low == "debug" && return Logging.Debug
    low == "info" && return Logging.Info
    (low == "warn" || low == "warning") && return Logging.Warn
    low == "error" && return Logging.Error
    throw(FrdcError(
        "usage/invalid-choice",
        "Invalid log level '$(raw)'.";
        exit_code = 2,
        retryable = true,
        field = "log_level",
        expected = "debug, info, warn, error",
        got = String(raw),
        fix_hint = "Use one of: debug, info, warn, error.",
    ))
end

function _parse_csv_strings(raw::AbstractString)::Vector{String}
    s = strip(String(raw))
    isempty(s) && return String[]
    return String[strip(String(p)) for p in split(s, ",") if !isempty(strip(p))]
end

function _parse_horizons_arg(raw::AbstractString)::Vector{Int}
    s = strip(String(raw))
    isempty(s) && return Int[]
    out = Int[]
    for part in split(s, ",")
        tok = strip(String(part))
        isempty(tok) && continue
        vals = _parse_int_range_or_value(tok)
        if isempty(vals)
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid horizon entry '$(tok)' in '--horizons $(raw)'.";
                exit_code = 2,
                retryable = true,
                field = "horizons",
                expected = "comma-separated integers or start:step:stop ranges",
                got = tok,
                fix_hint = "Example: --horizons 0,1,4,8 or --horizons 0:4:20.",
            ))
        end
        append!(out, vals)
    end
    return out
end

function _consume_flag_value(
    args::Vector{String},
    idx::Int,
    flag::String,
    inline_val::Union{Nothing,String},
)::Tuple{String,Int}
    if inline_val !== nothing
        return (inline_val, idx + 1)
    end
    if idx + 1 > length(args)
        throw(FrdcError(
            "usage/missing-value",
            "Flag '$(flag)' requires a value.";
            exit_code = 2,
            retryable = true,
            field = flag,
            fix_hint = "Provide a value after $(flag), e.g. $(flag) <value>.",
        ))
    end
    nxt = args[idx + 1]
    if startswith(nxt, "--")
        throw(FrdcError(
            "usage/missing-value",
            "Flag '$(flag)' requires a value, but got next flag '$(nxt)'.";
            exit_code = 2,
            retryable = true,
            field = flag,
            got = nxt,
            fix_hint = "Provide a value after $(flag).",
        ))
    end
    return (nxt, idx + 2)
end

function _sanitize_json_parse_error(ex)::String
    msg = ex isa ArgumentError ? String(ex.msg) : sprint(showerror, ex)
    first_line = strip(first(split(msg, '\n')))
    m = match(r"^invalid JSON at byte position (\d+) while parsing type [^:]+: ([A-Za-z0-9_]+)", first_line)
    m !== nothing && return "invalid JSON at byte position $(m.captures[1]) ($(m.captures[2]))"
    startswith(first_line, "encountered invalid escape character") && return "invalid escape character in JSON string"
    startswith(first_line, "encountered unescaped control character") && return "unescaped control character in JSON string"
    startswith(first_line, "JSON invalid unicode hex value") && return "invalid unicode hex escape in JSON string"
    return "malformed JSON syntax"
end

function _load_json_params(raw::AbstractString; stdin_io::Union{Nothing,IO} = nothing, ctx::ExecutionContext = ExecutionContext())::Dict{String,Any}
    s = String(raw)
    json_text = if s == "-"
        read(stdin_io === nothing ? Base.stdin : stdin_io, String)
    elseif startswith(s, "@")
        fpath = strip(s[2:end])
        resolved = isempty(fpath) ? "" : resolve_confined_path(fpath, ctx)
        (isempty(resolved) || !isfile(resolved)) && throw(FrdcError(
            "data/io-error", "JSON parameter file not found: '$(fpath)'.";
            exit_code = 3, retryable = true, field = "params", got = s,
            fix_hint = "Pass an existing JSON file path via --params @file.json.",
        ))
        read(resolved, String)
    else
        s
    end
    return try
        parsed = JSON3.read(json_text)
        parsed isa AbstractDict || throw(FrdcError(
            "usage/invalid-json", "--params payload must be a JSON object.";
            exit_code = 2, retryable = true, field = "params",
            expected = "JSON object", got = string(typeof(parsed)),
            fix_hint = "Wrap parameters in a JSON object: {\"key\": value}.",
        ))
        Dict{String,Any}(string(k) => _materialize_json(v) for (k, v) in pairs(parsed))
    catch ex
        ex isa FrdcError && rethrow()
        throw(FrdcError(
            "usage/invalid-json",
            "Failed to parse --params JSON payload: $(_sanitize_json_parse_error(ex)).";
            exit_code = 2, retryable = true, field = "params",
            fix_hint = "Provide a valid JSON object via --params '{...}', --params @file.json, or --params -.",
        ))
    end
end

function _merge_json_params(cli_params::Dict{String,Any}, params_raw::AbstractString, ctx::ExecutionContext; stdin_io::Union{Nothing,IO} = nothing)::Dict{String,Any}
    json_dict = _load_json_params(params_raw; stdin_io = stdin_io, ctx = ctx)
    cli_norm = Set{String}(replace(k, "-" => "_") for k in keys(cli_params))
    for jk in keys(json_dict)
        canon_jk = replace(jk, "-" => "_")
        if canon_jk in cli_norm
            cli_flag_name = "--" * replace(canon_jk, "_" => "-")
            throw(FrdcError(
                "usage/conflicting-options",
                "Parameter '$(canon_jk)' was provided in both --params and CLI flag '$(cli_flag_name)'.";
                exit_code = 2, retryable = true, field = canon_jk,
                fix_hint = "Pass '$(canon_jk)' either inside --params OR via '$(cli_flag_name)', not both.",
                suggested_patch = Dict{String,Any}[Dict{String,Any}("op" => "remove", "path" => "/params/$(jk)")],
            ))
        end
    end
    return merge(json_dict, cli_params)
end

mutable struct _GlobalBuilder
    format::Symbol
    table_layout::Symbol
    detail::Symbol
    select::Union{Nothing,Vector{String}}
    horizons::Union{Nothing,Vector{Int}}
    shocks::Union{Nothing,Vector{String}}
    vars::Union{Nothing,Vector{String}}
    max_rows::Union{Nothing,Int}
    precision::Union{Nothing,Int}
    seed::UInt64
    save::Union{Nothing,String}
    save_plot::Union{Nothing,String}
    plot_theme::Symbol
    log_level::Logging.LogLevel
    no_daemon::Bool
    view::Union{Nothing,String}
    params_raw::Union{Nothing,String}
    unsafe_allow_heavy::Bool
    max_output_bytes::Union{Nothing,Int}
    agent_id::Union{Nothing,String}
    wait_ms::Union{Nothing,Int}
    async_mode::Bool
    async_fallback::Bool
    budget_wall_ms::Union{Nothing,Int}
    budget_ram_mb::Union{Nothing,Int}
    seen::Set{String}
end

function _GlobalBuilder()
    return _GlobalBuilder(
        :json, :columnar, :full, nothing, nothing, nothing, nothing,
        nothing, nothing, UInt64(42), nothing, nothing, :default,
        Logging.Warn, false, nothing, nothing, false, nothing, nothing,
        nothing, false, false, nothing, nothing, Set{String}(),
    )
end

function _build_globals(gb::_GlobalBuilder)::GlobalOpts
    return GlobalOpts(
        gb.format, gb.table_layout, gb.detail, gb.select, gb.horizons,
        gb.shocks, gb.vars, gb.max_rows, gb.precision, gb.seed,
        gb.save, gb.save_plot, gb.plot_theme, gb.log_level, gb.no_daemon,
        gb.view, gb.params_raw, gb.unsafe_allow_heavy, gb.max_output_bytes,
        gb.agent_id, gb.wait_ms, gb.async_mode, gb.async_fallback,
        gb.budget_wall_ms, gb.budget_ram_mb,
    )
end

function _parse_nonneg_int_opt(flag::String, field::String, val::String)::Int
    n = tryparse(Int, strip(val))
    if n === nothing || n < 0
        throw(FrdcError(
            "usage/invalid-type",
            "Invalid $(flag) value '$(val)': expected integer >= 0.";
            exit_code = 2, retryable = true, field = field,
            expected = "integer >= 0", got = val,
        ))
    end
    return n
end

function _apply_global_flag!(
    gb::_GlobalBuilder,
    flag::String,
    inline_val::Union{Nothing,String},
    args::Vector{String},
    idx::Int,
)::Int
    if flag in _GLOBAL_BOOL_FLAGS
        bval = inline_val === nothing ? true : _parse_bool_str(flag, inline_val)
        flag == "--no-daemon" && (gb.no_daemon = bval)
        flag == "--unsafe-allow-heavy" && (gb.unsafe_allow_heavy = bval)
        flag == "--async" && (gb.async_mode = bval)
        flag == "--async-fallback" && (gb.async_fallback = bval)
        return idx + 1
    end

    val, next_idx = _consume_flag_value(args, idx, flag, inline_val)

    repeatable = flag in ("--select", "--horizons", "--shocks", "--vars")
    if !repeatable && (flag in gb.seen)
        throw(FrdcError(
            "usage/conflicting-options",
            "Global option '$(flag)' was specified multiple times.";
            exit_code = 2,
            retryable = true,
            field = flag,
            fix_hint = "Specify $(flag) only once.",
        ))
    end
    push!(gb.seen, flag)

    if flag == "--format"
        low = lowercase(strip(val))
        if !(low in ("json", "ndjson", "csv", "text", "latex", "html"))
            throw(FrdcError(
                "usage/invalid-choice",
                "Invalid output format '$(val)'.";
                exit_code = 2,
                retryable = true,
                field = "format",
                expected = "json, ndjson, csv, text, latex, html",
                got = val,
                fix_hint = "Use one of: json, ndjson, csv, text, latex, html.",
            ))
        end
        gb.format = Symbol(low)
    elseif flag == "--table-layout"
        low = lowercase(strip(val))
        if !(low in ("columnar", "rows"))
            throw(FrdcError(
                "usage/invalid-choice",
                "Invalid table layout '$(val)'.";
                exit_code = 2,
                retryable = true,
                field = "table_layout",
                expected = "columnar, rows",
                got = val,
            ))
        end
        gb.table_layout = Symbol(low)
    elseif flag == "--detail"
        low = lowercase(strip(val))
        if !(low in ("full", "summary"))
            throw(FrdcError(
                "usage/invalid-choice",
                "Invalid detail level '$(val)'.";
                exit_code = 2,
                retryable = true,
                field = "detail",
                expected = "full, summary",
                got = val,
            ))
        end
        gb.detail = Symbol(low)
    elseif flag == "--select"
        parts = _parse_csv_strings(val)
        gb.select = gb.select === nothing ? parts : vcat(gb.select, parts)
    elseif flag == "--horizons"
        parts = _parse_horizons_arg(val)
        gb.horizons = gb.horizons === nothing ? parts : vcat(gb.horizons, parts)
    elseif flag == "--shocks"
        parts = _parse_csv_strings(val)
        gb.shocks = gb.shocks === nothing ? parts : vcat(gb.shocks, parts)
    elseif flag == "--vars"
        parts = _parse_csv_strings(val)
        gb.vars = gb.vars === nothing ? parts : vcat(gb.vars, parts)
    elseif flag == "--max-rows"
        n = tryparse(Int, strip(val))
        if n === nothing || n < 0
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid --max-rows value '$(val)': expected non-negative integer.";
                exit_code = 2,
                retryable = true,
                field = "max_rows",
                expected = "integer >= 0",
                got = val,
            ))
        end
        gb.max_rows = n
    elseif flag == "--precision"
        low = lowercase(strip(val))
        if low == "exact"
            gb.precision = nothing
        else
            n = tryparse(Int, low)
            if n === nothing || n < 0 || n > 16
                throw(FrdcError(
                    "usage/invalid-type",
                    "Invalid --precision value '$(val)': expected 'exact' or integer 0..16.";
                    exit_code = 2,
                    retryable = true,
                    field = "precision",
                    expected = "exact or integer 0..16",
                    got = val,
                ))
            end
            gb.precision = n
        end
    elseif flag == "--seed"
        s = tryparse(UInt64, strip(val))
        if s === nothing
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid --seed value '$(val)': expected unsigned integer.";
                exit_code = 2,
                retryable = true,
                field = "seed",
                expected = "unsigned integer",
                got = val,
            ))
        end
        gb.seed = s
    elseif flag == "--save"
        gb.save = val
    elseif flag == "--save-plot"
        gb.save_plot = val
    elseif flag == "--plot-theme"
        low = lowercase(strip(val))
        if !(low in ("default", "dark"))
            throw(FrdcError(
                "usage/invalid-choice",
                "Invalid --plot-theme value '$(val)'.";
                exit_code = 2,
                retryable = true,
                field = "plot_theme",
                expected = "default, dark",
                got = val,
            ))
        end
        gb.plot_theme = Symbol(low)
    elseif flag == "--log-level"
        gb.log_level = _parse_log_level(val)
    elseif flag == "--view"
        gb.view = val
    elseif flag == "--params"
        gb.params_raw = val
    elseif flag == "--max-output-bytes"
        n = tryparse(Int, strip(val))
        if n === nothing || n < 0
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid --max-output-bytes value '$(val)': expected integer >= 0 (0 disables).";
                exit_code = 2, retryable = true, field = "max_output_bytes",
                expected = "integer >= 0", got = val,
            ))
        end
        gb.max_output_bytes = n
    elseif flag == "--agent-id"
        gb.agent_id = _sanitize_agent_id(val)
    elseif flag == "--wait-ms"
        gb.wait_ms = _parse_nonneg_int_opt(flag, "wait_ms", val)
    elseif flag == "--budget-wall-ms"
        gb.budget_wall_ms = _parse_nonneg_int_opt(flag, "budget_wall_ms", val)
    elseif flag == "--budget-ram-mb"
        gb.budget_ram_mb = _parse_nonneg_int_opt(flag, "budget_ram_mb", val)
    end
    return next_idx
end

function _apply_positional_shorthand!(
    op::OpSpec,
    extra_pos::Vector{String},
    cli_params::Dict{String,Any},
    cli_keys::Set{String},
)
    isempty(extra_pos) && return nothing
    if op.id == "run" && length(extra_pos) == 1
        cli_params["spec"] = extra_pos[1]
        push!(cli_keys, "spec")
        return nothing
    elseif (op.id in ("job.status", "job.result", "job.cancel")) && length(extra_pos) == 1
        cli_params["job_id"] = extra_pos[1]
        push!(cli_keys, "job_id")
        return nothing
    elseif op.id == "job.wait"
        cli_params["job_ids"] = copy(extra_pos)
        push!(cli_keys, "job_ids")
        return nothing
    elseif op.id == "schema" && length(extra_pos) <= 3
        if length(extra_pos) == 1
            low = lowercase(extra_pos[1])
            if haskey(PILLAR_BITS, Symbol(low)) && get_op(low) === nothing
                cli_params["pillar"] = low
                push!(cli_keys, "pillar")
                return nothing
            end
        end
        cli_params["op"] = join(extra_pos, ".")
        push!(cli_keys, "op")
        return nothing
    end
    throw(FrdcError(
        "usage/unexpected-positional",
        "Unexpected positional argument(s) '$(join(extra_pos, " "))' for operation '$(op.id)'.";
        exit_code = 2,
        retryable = true,
        got = join(extra_pos, " "),
        fix_hint = "Pass parameters with canonical --kebab-case flags or --params JSON.",
    ))
end

"""
    parse_cli_args(args::Vector{String}; stdin_io=nothing, ctx=nothing, defer_params=false) -> ParsedCommand

Parse long-only CLI arguments against the registered operation tree. Rejects
single-letter short flags (`usage/short-flag-unsupported`), supports `--params`
JSON (`{...}`, `@file.json`, or `-`), and detects conflicts between `--params`
and explicit CLI flags (`usage/conflicting-options`).
"""
function parse_cli_args(
    args::Vector{String};
    stdin_io::Union{Nothing,IO} = nothing,
    ctx::Union{Nothing,ExecutionContext} = nothing,
    defer_params::Bool = false,
)::ParsedCommand
    if isempty(args)
        return ParsedCommand("", nothing, Dict{String,Any}(), GlobalOpts(), :help)
    end

    gb = _GlobalBuilder()
    meta_action = nothing
    idx = 1
    n = length(args)

    # Peel leading meta or global flags before command tokens
    while idx <= n
        tok = args[idx]
        if _is_short_flag(tok)
            _reject_short_flag(tok)
        elseif startswith(tok, "--")
            flag, inline_val = _split_flag_token(tok)
            msym = _meta_flag_sym(flag)
            if msym !== nothing
                meta_action = msym
                idx += 1
            elseif flag in _GLOBAL_VALUE_FLAGS || flag in _GLOBAL_BOOL_FLAGS
                idx = _apply_global_flag!(gb, flag, inline_val, args, idx)
            else
                throw(FrdcError(
                    "usage/unknown-flag",
                    "Unknown leading flag '$(flag)' before command.";
                    exit_code = 2,
                    retryable = true,
                    field = flag,
                    got = flag,
                    fix_hint = "Specify a command before operation flags, or run 'frdc schema'.",
                ))
            end
        else
            break
        end
    end

    # Collect positional command tokens before option flags
    cmd_tokens = String[]
    while idx <= n
        tok = args[idx]
        if _is_short_flag(tok)
            _reject_short_flag(tok)
        elseif startswith(tok, "--")
            break
        else
            push!(cmd_tokens, tok)
            idx += 1
        end
    end

    # Match longest registered command path (depth 3 down to 1, also accepts dot-ID directly)
    matched_op = nothing
    matched_len = 0
    for k in min(3, length(cmd_tokens)):-1:1
        cand = get_op_by_path(cmd_tokens[1:k])
        if cand !== nothing
            matched_op = cand
            matched_len = k
            break
        end
    end

    if matched_op === nothing
        # Scan remaining flags first so short flags or --help are handled cleanly
        while idx <= n
            tok = args[idx]
            if _is_short_flag(tok)
                _reject_short_flag(tok)
            elseif startswith(tok, "--")
                flag, inline_val = _split_flag_token(tok)
                msym = _meta_flag_sym(flag)
                if msym !== nothing
                    meta_action = msym
                    idx += 1
                elseif flag in _GLOBAL_VALUE_FLAGS || flag in _GLOBAL_BOOL_FLAGS
                    idx = _apply_global_flag!(gb, flag, inline_val, args, idx)
                else
                    idx += 1
                end
            else
                idx += 1
            end
        end

        if meta_action !== nothing
            return ParsedCommand("", nothing, Dict{String,Any}(), _build_globals(gb), meta_action)
        end
        if isempty(cmd_tokens)
            throw(FrdcError(
                "usage/missing-command",
                "No command specified.";
                exit_code = 2,
                retryable = true,
                fix_hint = "Run 'frdc schema' or 'frdc --help' to list available operations.",
            ))
        end

        attempted = join(cmd_tokens, " ")
        prefix = join(cmd_tokens, ".") * "."
        sub_ops = String[s.id for s in list_ops() if startswith(s.id, prefix)]
        hint = if !isempty(sub_ops)
            "Available subcommands under '$(attempted)': " * join(sub_ops, ", ") * "."
        else
            matches = search_ops(attempted; limit = 5)
            if isempty(matches)
                "Run 'frdc schema' to list available commands."
            else
                "Did you mean: " * join(String[m["op"] for m in matches], ", ") * "?"
            end
        end
        throw(FrdcError(
            "usage/unknown-command",
            "Unknown command '$(attempted)'.";
            exit_code = 2,
            retryable = true,
            field = "command",
            got = attempted,
            fix_hint = hint,
        ))
    end

    cli_params = Dict{String,Any}()
    cli_keys = Set{String}()
    extra_pos = matched_len < length(cmd_tokens) ? cmd_tokens[(matched_len + 1):end] : String[]
    _apply_positional_shorthand!(matched_op, extra_pos, cli_params, cli_keys)

    # Build operation-specific flag maps (op flags take precedence over global flags)
    flag_to_param = Dict{String,ParamSpec}()
    neg_flag_to_param = Dict{String,ParamSpec}()
    for p in matched_op.params
        flag_to_param[p.cli_flag] = p
        if p.type == :bool
            neg_flag_to_param["--no-" * p.cli_flag[3:end]] = p
        end
    end

    while idx <= n
        tok = args[idx]
        if _is_short_flag(tok)
            _reject_short_flag(tok)
        elseif !startswith(tok, "--")
            throw(FrdcError(
                "usage/unexpected-positional",
                "Unexpected positional argument '$(tok)' for operation '$(matched_op.id)'.";
                exit_code = 2,
                retryable = true,
                got = tok,
                fix_hint = "Pass all parameters via canonical --kebab-case flags or --params JSON.",
            ))
        end

        flag, inline_val = _split_flag_token(tok)
        if flag == "--help"
            meta_action = :help
            idx += 1
            continue
        end

        p = get(flag_to_param, flag, nothing)
        if p !== nothing
            key = string(p.name)
            is_arr = p.type in (:array_string, :array_float, :array_int)
            if !is_arr && (key in cli_keys)
                throw(FrdcError(
                    "usage/conflicting-options",
                    "Option '$(flag)' was specified multiple times.";
                    exit_code = 2,
                    retryable = true,
                    field = key,
                    fix_hint = "Specify $(flag) only once.",
                ))
            end

            if p.type == :bool
                if inline_val !== nothing
                    cli_params[key] = _parse_bool_str(flag, inline_val)
                    idx += 1
                elseif idx + 1 <= n && lowercase(args[idx + 1]) in ("true", "false")
                    cli_params[key] = _parse_bool_str(flag, args[idx + 1])
                    idx += 2
                else
                    cli_params[key] = true
                    idx += 1
                end
            elseif is_arr
                val, idx = _consume_flag_value(args, idx, flag, inline_val)
                parts = _parse_csv_strings(val)
                if haskey(cli_params, key) && cli_params[key] isa Vector{String}
                    append!(cli_params[key], parts)
                else
                    cli_params[key] = parts
                end
            else
                val, idx = _consume_flag_value(args, idx, flag, inline_val)
                cli_params[key] = val
            end
            push!(cli_keys, key)
            continue
        end

        neg_p = get(neg_flag_to_param, flag, nothing)
        if neg_p !== nothing
            key = string(neg_p.name)
            if key in cli_keys
                throw(FrdcError(
                    "usage/conflicting-options",
                    "Conflicting boolean flags for '$(neg_p.cli_flag)'.";
                    exit_code = 2,
                    retryable = true,
                    field = key,
                ))
            end
            cli_params[key] = inline_val === nothing ? false : !_parse_bool_str(flag, inline_val)
            push!(cli_keys, key)
            idx += 1
            continue
        end

        if flag in _GLOBAL_VALUE_FLAGS || flag in _GLOBAL_BOOL_FLAGS
            idx = _apply_global_flag!(gb, flag, inline_val, args, idx)
            continue
        end

        # Unknown --flag: pass through into cli_params so coerce_and_validate_params
        # produces a self-healing usage/unknown-param error with suggested_patch.
        unknown_key = replace(flag[3:end], "-" => "_")
        if inline_val !== nothing
            cli_params[unknown_key] = inline_val
            idx += 1
        elseif idx + 1 <= n && !startswith(args[idx + 1], "--") && !_is_short_flag(args[idx + 1])
            cli_params[unknown_key] = args[idx + 1]
            idx += 2
        else
            cli_params[unknown_key] = true
            idx += 1
        end
        push!(cli_keys, unknown_key)
    end

    # Merge --params JSON payload unless deferred until after _build_effective_ctx
    merged = if !defer_params && gb.params_raw !== nothing && meta_action === nothing
        eff_ctx = ctx === nothing ? ExecutionContext() : ctx
        _merge_json_params(cli_params, gb.params_raw, eff_ctx; stdin_io = stdin_io)
    else
        cli_params
    end

    return ParsedCommand(matched_op.id, matched_op, merged, _build_globals(gb), meta_action)
end
