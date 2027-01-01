# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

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
            expected = "JSON object", got = human_json_type(parsed),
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
            esc_jk = json_pointer_escape(jk)
            throw(FrdcError(
                "usage/conflicting-options",
                "Parameter '$(canon_jk)' was provided in both --params and CLI flag '$(cli_flag_name)'.";
                exit_code = 2, retryable = true, field = canon_jk,
                fix_hint = "Pass '$(canon_jk)' either inside --params OR via '$(cli_flag_name)', not both.",
                suggested_patch = Dict{String,Any}[Dict{String,Any}("op" => "remove", "path" => "/params/$(esc_jk)")],
            ))
        end
    end
    return merge(json_dict, cli_params)
end

function _parse_pos_int_opt(flag::String, field::String, val::String)::Int
    n = tryparse(Int, strip(val))
    if n === nothing || n < 1
        throw(FrdcError(
            "usage/out-of-range",
            "Invalid $(flag) value '$(val)': expected integer >= 1.";
            exit_code = 2, retryable = true, field = field,
            expected = "integer >= 1", got = val,
            fix_hint = "Pass a positive integer (>= 1) for $(flag).",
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
    canon_sym = _GLOBAL_FLAG_KEY[flag]
    if flag in _GLOBAL_BOOL_FLAGS
        bval = inline_val === nothing ? true : _parse_bool_str(flag, inline_val)
        canon_sym === :no_daemon && (gb.no_daemon = bval)
        canon_sym === :unsafe_allow_heavy && (gb.unsafe_allow_heavy = bval)
        canon_sym === :async_mode && (gb.async_mode = bval)
        canon_sym === :async_fallback && (gb.async_fallback = bval)
        push!(gb.seen, canon_sym)
        gb.seen_flags[canon_sym] = flag
        return idx + 1
    end

    val, next_idx = _consume_flag_value(args, idx, flag, inline_val)

    repeatable = canon_sym in (:select, :horizons, :shocks, :vars)
    prev_flag = get(gb.seen_flags, canon_sym, nothing)
    if prev_flag !== nothing
        if prev_flag != flag
            throw(FrdcError(
                "usage/conflicting-options",
                "Global option '$(flag)' conflicts with '$(prev_flag)'; specify only one spelling.";
                exit_code = 2,
                retryable = true,
                field = string(canon_sym),
                fix_hint = "Use either $(prev_flag) or $(flag), not both.",
            ))
        elseif !repeatable
            throw(FrdcError(
                "usage/conflicting-options",
                "Global option '$(flag)' was specified multiple times.";
                exit_code = 2,
                retryable = true,
                field = flag,
                fix_hint = "Specify $(flag) only once.",
            ))
        end
    end
    gb.seen_flags[canon_sym] = flag
    push!(gb.seen, canon_sym)

    if canon_sym === :format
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
    elseif canon_sym === :table_layout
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
    elseif canon_sym === :detail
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
    elseif canon_sym === :select
        parts = _parse_csv_strings(val)
        gb.select = gb.select === nothing ? parts : vcat(gb.select, parts)
    elseif canon_sym === :horizons
        parts = _parse_horizons_arg(val; flag = flag)
        gb.horizons = gb.horizons === nothing ? parts : vcat(gb.horizons, parts)
    elseif canon_sym === :shocks
        parts = _parse_csv_strings(val)
        gb.shocks = gb.shocks === nothing ? parts : vcat(gb.shocks, parts)
    elseif canon_sym === :vars
        parts = _parse_csv_strings(val)
        gb.vars = gb.vars === nothing ? parts : vcat(gb.vars, parts)
    elseif canon_sym === :max_rows
        n = tryparse(Int, strip(val))
        if n === nothing || n < 0
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid $(flag) value '$(val)': expected non-negative integer.";
                exit_code = 2,
                retryable = true,
                field = "max_rows",
                expected = "integer >= 0",
                got = val,
            ))
        end
        gb.max_rows = n
    elseif canon_sym === :precision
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
    elseif canon_sym === :seed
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
    elseif canon_sym === :save
        gb.save = val
    elseif canon_sym === :save_plot
        gb.save_plot = val
    elseif canon_sym === :plot_theme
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
    elseif canon_sym === :log_level
        gb.log_level = _parse_log_level(val)
    elseif canon_sym === :view
        gb.view = val
    elseif canon_sym === :params
        gb.params_raw = val
    elseif canon_sym === :max_output_bytes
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
    elseif canon_sym === :agent_id
        gb.agent_id = _sanitize_agent_id(val)
    elseif canon_sym === :wait_ms
        gb.wait_ms = _parse_nonneg_int_opt(flag, "wait_ms", val)
    elseif canon_sym === :budget_wall_ms
        gb.budget_wall_ms = _parse_pos_int_opt(flag, "budget_wall_ms", val)
    elseif canon_sym === :budget_ram_mb
        gb.budget_ram_mb = _parse_pos_int_opt(flag, "budget_ram_mb", val)
    end
    return next_idx
end

const _PREFIX_FLAG_AUTHORITY = Dict{String,Int}(
    "data.example" => 100,
    "structural.preset" => 100,
)

function _rank_prefix_flag_candidates(cmd_tokens::Vector{String})
    length(cmd_tokens) < 2 && return nothing
    pfx = join(cmd_tokens[1:(end - 1)], ".") * "."
    tok = lowercase(replace(cmd_tokens[end], "_" => "-"))
    isempty(tok) && return nothing
    flag_name = "--" * tok
    hits = Tuple{Int,Int,String,OpSpec,ParamSpec}[]
    for s in list_ops()
        startswith(s.id, pfx) || continue
        for p in s.params
            if p.cli_flag == flag_name
                auth = get(_PREFIX_FLAG_AUTHORITY, s.id, 0)
                push!(hits, (-auth, length(s.id), s.id, s, p))
                break
            end
        end
    end
    isempty(hits) && return nothing
    sort!(hits; by = h -> (h[1], h[2], h[3]))
    _, _, top_id, top_spec, top_param = hits[1]
    match_ids = String[h[3] for h in hits]
    if top_param.type === :bool
        hint = "Did you mean '$(top_id) $(flag_name)'? Matching operations: " * join(match_ids, ", ") * "."
        patch = Dict{String,Any}[
            Dict{String,Any}("op" => "replace", "path" => "/op", "value" => top_id),
            Dict{String,Any}("op" => "add", "path" => "/params/$(json_pointer_escape(string(top_param.name)))", "value" => true),
        ]
        return (hint, patch, true)
    end
    hint = "Did you mean '$(top_id) $(flag_name) <value>'? Matching operations: " * join(match_ids, ", ") * "."
    patch = Dict{String,Any}[
        Dict{String,Any}("op" => "replace", "path" => "/op", "value" => top_id),
    ]
    return (hint, patch, true)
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
JSON (`{...}`, `@file.json`, or `-`), supports the 7 collision-free global
aliases in both leading and trailing positions, and detects conflicts between
`--params` and explicit CLI flags (`usage/conflicting-options`).
"""
function parse_cli_args(
    args::Vector{String};
    stdin_io::Union{Nothing,IO} = nothing,
    ctx::Union{Nothing,ExecutionContext} = nothing,
    defer_params::Bool = false,
)::ParsedCommand
    eff_env = ctx === nothing ? ENV : ctx.env
    env_fmt = _resolve_env_format(eff_env)
    if isempty(args)
        g = env_fmt === nothing ? GlobalOpts() : GlobalOpts(; format = env_fmt, seen = Set{Symbol}([:format]))
        return ParsedCommand("", nothing, Dict{String,Any}(), g, :help)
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
            elseif _is_global_flag(flag)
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
            _reject_short_flag(tok; cmd_prefix = isempty(cmd_tokens) ? nothing : join(cmd_tokens, " "))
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
        # Scan remaining flags first so short flags, meta flags, and invalid global values are handled cleanly.
        # Record unknown non-global flags so unknown commands followed by op flags still emit usage/unknown-command
        # with alias-aware RFC 6902 suggested_patch (matching C99 frdc_thin.c).
        first_unknown_flag = nothing
        while idx <= n
            tok = args[idx]
            if _is_short_flag(tok)
                _reject_short_flag(tok; cmd_prefix = isempty(cmd_tokens) ? nothing : join(cmd_tokens, " "))
            elseif startswith(tok, "--")
                flag, inline_val = _split_flag_token(tok)
                msym = _meta_flag_sym(flag)
                if msym !== nothing
                    meta_action = msym
                    idx += 1
                elseif _is_global_flag(flag)
                    idx = _apply_global_flag!(gb, flag, inline_val, args, idx)
                else
                    first_unknown_flag === nothing && (first_unknown_flag = flag)
                    idx += 1
                end
            else
                idx += 1
            end
        end

        if first_unknown_flag !== nothing && (meta_action !== nothing || isempty(cmd_tokens))
            throw(FrdcError(
                "usage/unknown-flag",
                "Unknown flag '$(first_unknown_flag)'.";
                exit_code = 2,
                retryable = true,
                field = first_unknown_flag,
                got = first_unknown_flag,
                fix_hint = "Run 'frdc --help' to inspect valid flags and commands.",
            ))
        end

        if meta_action !== nothing
            if !(:format in gb.seen) && env_fmt !== nothing
                gb.format = env_fmt
                push!(gb.seen, :format)
            end
            if meta_action === :help && !isempty(cmd_tokens)
                prefix = join(cmd_tokens, ".")
                sub_ops = String[s.id for s in list_ops() if startswith(s.id, prefix * ".")]
                if !isempty(sub_ops)
                    return ParsedCommand(
                        "", nothing, Dict{String,Any}("_help_prefix" => prefix), _build_globals(gb), :help,
                    )
                end
                # Unknown command passed with --help: fall through to emit usage/unknown-command (exit 2)
            else
                return ParsedCommand("", nothing, Dict{String,Any}(), _build_globals(gb), meta_action)
            end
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
        hint, patch, retryable = if !isempty(sub_ops)
            p = length(sub_ops) == 1 ?
                Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/op", "value" => sub_ops[1])] :
                nothing
            ("Available subcommands under '$(attempted)': " * join(sub_ops, ", ") * ".", p, p !== nothing)
        else
            sq_resp = _query_sqlite_suggest_or_nothing(attempted)
            sq_tier = sq_resp === nothing ? nothing : get(sq_resp, "match_tier", nothing)
            sq_strong = sq_tier isa AbstractString && sq_tier in ("strict_alias", "exact_op", "edit_distance")
            norm_op = replace(join(cmd_tokens, "."), "_" => "-")
            fm = (!sq_strong && get_op(norm_op) === nothing) ? _rank_prefix_flag_candidates(cmd_tokens) : nothing
            if fm !== nothing
                fm
            elseif sq_resp === nothing
                ("Run 'frdc schema' to inspect enabled pillars and operations.", nothing, false)
            else
                hint_raw = get(sq_resp, "fix_hint", nothing)
                h_str = (hint_raw isa AbstractString && !isempty(strip(String(hint_raw)))) ?
                    String(hint_raw) :
                    "Run 'frdc schema' to inspect enabled pillars and operations."
                p_val = _normalize_suggested_patch(get(sq_resp, "suggested_patch", nothing))
                (h_str, p_val, p_val !== nothing)
            end
        end
        throw(FrdcError(
            "usage/unknown-command",
            "Unknown command '$(attempted)'.";
            exit_code = 2,
            retryable = retryable,
            field = "command",
            got = attempted,
            fix_hint = hint,
            suggested_patch = patch,
        ))
    end

    cli_params = Dict{String,Any}()
    cli_keys = Set{String}()
    unknown_flags = String[]
    extra_pos = matched_len < length(cmd_tokens) ? cmd_tokens[(matched_len + 1):end] : String[]
    _apply_positional_shorthand!(matched_op, extra_pos, cli_params, cli_keys)

    # Build operation-specific flag maps (op flags shadow legacy global flags,
    # while collision-free _GLOBAL_ALIAS_FLAGS are always routed to globals)
    flag_to_param = Dict{String,ParamSpec}()
    neg_flag_to_param = Dict{String,ParamSpec}()
    data_alias_active = _supports_data_handle_alias(matched_op)
    for p in matched_op.params
        flag_to_param[p.cli_flag] = p
        if p.type == :bool
            neg_flag_to_param["--no-" * p.cli_flag[3:end]] = p
        end
    end
    if data_alias_active && haskey(flag_to_param, "--handle") && !haskey(flag_to_param, "--data")
        flag_to_param["--data"] = flag_to_param["--handle"]
    end

    while idx <= n
        tok = args[idx]
        if _is_short_flag(tok)
            _reject_short_flag(tok; cmd_prefix = join(matched_op.path, " "))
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

        # Collision-free global aliases are never shadowed by op params
        if flag in _GLOBAL_ALIAS_FLAGS
            idx = _apply_global_flag!(gb, flag, inline_val, args, idx)
            continue
        end

        p = get(flag_to_param, flag, nothing)
        if p !== nothing
            key = (data_alias_active && flag == "--data") ? "data" : string(p.name)
            if data_alias_active && ((flag == "--data" && ("handle" in cli_keys)) || (flag == "--handle" && ("data" in cli_keys)))
                throw(FrdcError(
                    "usage/conflicting-options",
                    "Cannot specify both '--data' and '--handle'; they refer to the same input.";
                    exit_code = 2,
                    field = "data",
                    expected = "either --data or --handle",
                    got = "--data and --handle",
                    fix_hint = "Pass either '--data' or '--handle', not both.",
                    suggested_patch = Dict{String,Any}[
                        Dict{String,Any}("op" => "remove", "path" => "/params/data"),
                    ],
                    schema_ref = schema_uri(matched_op),
                ))
            end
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
                parts = _parse_cli_array_arg(val, p.type; flag = flag, op_id = matched_op.id)
                if haskey(cli_params, key) && cli_params[key] isa Vector
                    existing = cli_params[key]
                    if existing isa Vector{String} && parts isa Vector{String}
                        append!(existing, parts)
                    else
                        cli_params[key] = vcat(Vector{Any}(existing), Vector{Any}(parts))
                    end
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

        if _is_global_flag(flag)
            idx = _apply_global_flag!(gb, flag, inline_val, args, idx)
            continue
        end

        # Unknown --flag: pass through into cli_params so coerce_and_validate_params
        # produces a self-healing usage/unknown-param error with validated suggested_patch.
        push!(unknown_flags, flag)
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

    if meta_action === :help && !isempty(unknown_flags)
        bad = unknown_flags[1]
        throw(FrdcError(
            "usage/unknown-flag",
            "Unknown flag '$(bad)' for operation '$(matched_op.id)'.";
            exit_code = 2,
            retryable = true,
            field = bad,
            got = bad,
            fix_hint = "Run 'frdc $(join(matched_op.path, " ")) --help' to inspect valid flags.",
        ))
    end

    if !(:format in gb.seen) && env_fmt !== nothing
        gb.format = env_fmt
        push!(gb.seen, :format)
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
