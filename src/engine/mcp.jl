# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _MCP_PROTOCOL_VERSION = "2024-11-05"
const _MCP_FLAT_CAP = 64

function _mcp_tool_def(
    name::String,
    description::String,
    properties::Dict{String,Any};
    required::Vector{String} = String[],
)::Dict{String,Any}
    return Dict{String,Any}(
        "name" => name,
        "description" => description,
        "inputSchema" => Dict{String,Any}(
            "type" => "object",
            "properties" => properties,
            "required" => required,
            "additionalProperties" => false,
        ),
    )
end

function _mcp_discover_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_discover",
        "Progressive schema discovery across enabled econometric pillars, operations, and keyword search.",
        Dict{String,Any}(
            "pillar" => Dict{String,Any}("type" => "string", "description" => "Inspect operations in one pillar."),
            "op" => Dict{String,Any}("type" => "string", "description" => "Return full Draft 2020-12 JSON Schema for one operation ID."),
            "search" => Dict{String,Any}("type" => "string", "description" => "Keyword/tag search query."),
            "limit" => Dict{String,Any}("type" => "integer", "description" => "Maximum number of search matches."),
        ),
    )
end

function _mcp_exec_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_exec",
        "Execute any enabled canonical econometric operation by dot-ID and JSON parameter object.",
        Dict{String,Any}(
            "op" => Dict{String,Any}("type" => "string", "description" => "Canonical operation ID (e.g. 'handle.info', 'report')."),
            "params" => Dict{String,Any}("type" => "object", "description" => "Operation parameter dictionary."),
            "save" => Dict{String,Any}("type" => "string", "description" => "Optional .jld2 or workspace.jld2#key path to persist result."),
            "save_plot" => Dict{String,Any}("type" => "string", "description" => "Optional .svg/.png/.pdf/.html plot export path."),
            "format" => Dict{String,Any}("type" => "string", "enum" => ["json", "ndjson", "csv", "text", "latex", "html"]),
            "seed" => Dict{String,Any}("type" => "integer", "description" => "Deterministic RNG seed."),
        );
        required = String["op"],
    )
end

function _mcp_run_dag_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_run_dag",
        "Execute a multi-step in-memory JSON econometric DAG with parallel topological waves and ref-counted ObjectArena.",
        Dict{String,Any}(
            "schema_version" => Dict{String,Any}("type" => "integer", "const" => 2),
            "seed" => Dict{String,Any}("type" => "integer"),
            "on_error" => Dict{String,Any}("type" => "string", "enum" => ["fail_fast", "continue_independent"]),
            "nodes" => Dict{String,Any}(
                "type" => "array",
                "items" => Dict{String,Any}("type" => "object"),
                "description" => "Ordered list of DAG step objects ({id, op, params, depends_on, persist, report, plot, emit}).",
            ),
        );
        required = String["nodes"],
    )
end

function _mcp_handle_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_handle",
        "Inspect, list keys, show, reproduce, compare manifests, or export Julia scripts for .jld2 handles.",
        Dict{String,Any}(
            "action" => Dict{String,Any}(
                "type" => "string",
                "enum" => ["info", "keys", "show", "manifest", "diff-manifests", "reproduce", "export-script"],
            ),
            "params" => Dict{String,Any}("type" => "object", "description" => "Action parameters (e.g. handle path)."),
        );
        required = String["action"],
    )
end

function _mcp_schema_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_schema",
        "Inspect Envelope v2 / DAG v2 schema contract or progressive operation schemas.",
        Dict{String,Any}(
            "pillar" => Dict{String,Any}("type" => "string"),
            "op" => Dict{String,Any}("type" => "string"),
            "search" => Dict{String,Any}("type" => "string"),
            "pillars" => Dict{String,Any}("type" => "string"),
        ),
    )
end

function _mcp_pillar_router_tool(pillar::Symbol)::Dict{String,Any}
    pstr = string(pillar)
    return _mcp_tool_def(
        "frdc_" * pstr,
        "Route and execute operations belonging to the '$(pstr)' econometric pillar. Use frdc_discover(pillar='$(pstr)') to inspect operation schemas.",
        Dict{String,Any}(
            "op" => Dict{String,Any}("type" => "string", "description" => "Canonical operation ID within pillar '$(pstr)'."),
            "params" => Dict{String,Any}("type" => "object", "description" => "Operation parameter dictionary."),
            "save" => Dict{String,Any}("type" => "string", "description" => "Optional .jld2 persistence target."),
            "save_plot" => Dict{String,Any}("type" => "string", "description" => "Optional plot output path."),
            "format" => Dict{String,Any}("type" => "string", "enum" => ["json", "ndjson", "csv", "text", "latex", "html"]),
            "seed" => Dict{String,Any}("type" => "integer"),
        );
        required = String["op"],
    )
end

function _mcp_flat_leaf_name(op_id::AbstractString)::String
    return "frdc_" * replace(String(op_id), "." => "_", "-" => "_")
end

function _matches_ops_filter(op_id::String, ops_filter)::Bool
    ops_filter === nothing && return true
    if ops_filter isa AbstractString
        f = strip(String(ops_filter))
        isempty(f) && return true
        for pat in split(f, ",")
            p = strip(String(pat))
            isempty(p) && continue
            if endswith(p, "*")
                startswith(op_id, p[1:prevind(p, lastindex(p))]) && return true
            elseif op_id == p || startswith(op_id, p * ".")
                return true
            end
        end
        return false
    elseif ops_filter isa AbstractVector
        isempty(ops_filter) && return true
        return any(p -> _matches_ops_filter(op_id, string(p)), ops_filter)
    elseif ops_filter isa Regex
        return occursin(ops_filter, op_id)
    end
    return true
end

"""
    build_mcp_tools(; mode=:all, pillar_mask=PILLAR_ALL_MASK, ops_filter=nothing, ops=nothing) -> Vector{Dict{String,Any}}

Construct the MCP `tools/list` catalog according to composable `--mode` and
`--pillars` scoping:
- `:all` with all 11 pillars enabled: 16 tools (5 control + 11 pillar routers).
- `:all` with a scoped subset of pillars (e.g. `--pillars structural`): 3 control tools
  (`frdc_discover`, `frdc_run_dag`, `frdc_handle`) + 1 router per enabled pillar (4 tools
  for a single pillar).
- `:minimal`: 4 tools (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`).
- `:flat`: direct leaf tools filtered by `pillar_mask` and `ops_filter`, enforcing a hard
  cap of `<= 64` tools (`FrdcError("usage/mcp-flat-cap", ...)` if exceeded).
"""
function build_mcp_tools(;
    mode::Symbol = :all,
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
    ops_filter = nothing,
    ops::Union{Nothing,AbstractVector{OpSpec}} = nothing,
)::Vector{Dict{String,Any}}
    if !(mode in (:all, :minimal, :flat))
        throw(FrdcError(
            "usage/invalid-mode",
            "Unknown MCP mode '$(mode)'.";
            exit_code = 2,
            retryable = true,
            field = "mode",
            expected = "all, minimal, flat",
            got = string(mode),
            fix_hint = "Use --mode all, --mode minimal, or --mode flat.",
        ))
    end

    if mode == :minimal
        return Dict{String,Any}[
            _mcp_discover_tool(),
            _mcp_exec_tool(),
            _mcp_run_dag_tool(),
            _mcp_handle_tool(),
        ]
    elseif mode == :all
        enabled = mask_to_pillars(pillar_mask)
        tools = Dict{String,Any}[]
        if length(enabled) == length(PILLAR_ORDER)
            push!(tools, _mcp_discover_tool())
            push!(tools, _mcp_exec_tool())
            push!(tools, _mcp_run_dag_tool())
            push!(tools, _mcp_handle_tool())
            push!(tools, _mcp_schema_tool())
        else
            push!(tools, _mcp_discover_tool())
            push!(tools, _mcp_run_dag_tool())
            push!(tools, _mcp_handle_tool())
        end
        for p in enabled
            push!(tools, _mcp_pillar_router_tool(p))
        end
        return tools
    else
        # :flat mode with hard 64-tool cap
        tools = Dict{String,Any}[
            _mcp_discover_tool(),
            _mcp_run_dag_tool(),
            _mcp_handle_tool(),
        ]
        seen = Set{String}(String[t["name"] for t in tools])
        cand_ops = ops === nothing ? list_ops(; pillar_mask = pillar_mask) : OpSpec[o for o in ops]
        for spec in cand_ops
            spec.pillar === :control && continue
            pillar_enabled(spec.pillar, pillar_mask) || continue
            _matches_ops_filter(spec.id, ops_filter) || continue
            tname = _mcp_flat_leaf_name(spec.id)
            tname in seen && continue
            push!(seen, tname)
            push!(tools, Dict{String,Any}(
                "name" => tname,
                "description" => spec.summary,
                "inputSchema" => op_json_schema(spec),
            ))
            if length(tools) > _MCP_FLAT_CAP
                throw(FrdcError(
                    "usage/mcp-flat-cap",
                    "MCP flat mode exceeded the hard cap of $(_MCP_FLAT_CAP) tools.";
                    exit_code = 2,
                    retryable = true,
                    field = "mode",
                    expected = "<= $(_MCP_FLAT_CAP) tools",
                    got = "> $(_MCP_FLAT_CAP) tools",
                    fix_hint = "Scope flat mode with --pillars <p1,p2> or --ops, or switch to --mode all or --mode minimal.",
                ))
            end
        end
        return tools
    end
end

function _mcp_jsonrpc_ok(id, result)::Dict{String,Any}
    return Dict{String,Any}(
        "jsonrpc" => "2.0",
        "id" => id,
        "result" => result,
    )
end

function _mcp_jsonrpc_err(id, code::Int, message::AbstractString; data = nothing)::Dict{String,Any}
    err = Dict{String,Any}("code" => code, "message" => String(message))
    data !== nothing && (err["data"] = data)
    return Dict{String,Any}(
        "jsonrpc" => "2.0",
        "id" => id,
        "error" => err,
    )
end

function _mcp_tool_content(text::AbstractString; is_error::Bool = false)::Dict{String,Any}
    return Dict{String,Any}(
        "content" => Dict{String,Any}[
            Dict{String,Any}("type" => "text", "text" => String(text)),
        ],
        "isError" => is_error,
    )
end

function _execute_mcp_tool_call(
    tool_name::String,
    args::Dict{String,Any},
    pillar_mask::UInt16,
    ops_filter,
    cancel_tok::CancellationToken;
    cwd::Union{Nothing,AbstractString} = nothing,
    data_root::Union{Nothing,AbstractString} = nothing,
    env::Union{Nothing,AbstractDict{<:AbstractString,<:AbstractString}} = nothing,
)::Dict{String,Any}
    fmt = Symbol(lowercase(String(get(args, "format", "json"))))
    seed_raw = get(args, "seed", 42)
    eff_env = env === nothing ? ENV : env
    eff_cwd = (cwd === nothing || isempty(strip(String(cwd)))) ? pwd() : String(cwd)
    eff_root = if data_root !== nothing && !isempty(strip(String(data_root)))
        String(data_root)
    else
        get(eff_env, "FRDC_DATA_ROOT", nothing)
    end
    ctx = ExecutionContext(
        seed = seed_raw isa Integer ? seed_raw : 42,
        cwd = eff_cwd,
        data_root = eff_root,
        env = eff_env,
        cancel = cancel_tok,
        format = fmt,
        pillar_mask = pillar_mask,
    )

    if tool_name == "frdc_discover" || tool_name == "frdc_schema"
        sym_params = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(args))
        resp = build_schema_response(sym_params, ctx)
        return _mcp_tool_content(JSON3.write(resp); is_error = false)
    elseif tool_name == "frdc_run_dag"
        envelope = with_execution_context(ctx) do
            execute_dag(args, ctx)
        end
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    elseif tool_name == "frdc_exec"
        op_id = String(get(args, "op", ""))
        raw_p = get(args, "params", Dict{String,Any}())
        envelope = execute_op(
            op_id,
            raw_p isa AbstractDict ? raw_p : Dict{String,Any}(),
            ctx;
            save = get(args, "save", nothing),
            save_plot = get(args, "save_plot", nothing),
        )
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    elseif tool_name == "frdc_handle"
        act = String(get(args, "action", ""))
        op_id = startswith(act, "handle.") ? act : ("handle." * act)
        raw_p = get(args, "params", Dict{String,Any}())
        envelope = execute_op(op_id, raw_p isa AbstractDict ? raw_p : Dict{String,Any}(), ctx)
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    end

    # Pillar router tools (`frdc_<pillar>`)
    for p in PILLAR_ORDER
        if tool_name == "frdc_" * string(p)
            if !pillar_enabled(p, pillar_mask)
                throw(FrdcError(
                    "usage/pillar-denied",
                    "Pillar '$(p)' is disabled in this MCP session.";
                    exit_code = 2,
                ))
            end
            op_id = String(get(args, "op", ""))
            spec = get_op(op_id)
            if spec !== nothing && spec.pillar != p
                throw(FrdcError(
                    "usage/pillar-denied",
                    "Operation '$(op_id)' belongs to pillar '$(spec.pillar)', not '$(p)'.";
                    exit_code = 2,
                ))
            end
            raw_p = get(args, "params", Dict{String,Any}())
            envelope = execute_op(
                op_id,
                raw_p isa AbstractDict ? raw_p : Dict{String,Any}(),
                ctx;
                save = get(args, "save", nothing),
                save_plot = get(args, "save_plot", nothing),
            )
            return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
        end
    end

    # Flat leaf tool lookup
    for spec in list_ops(; pillar_mask = pillar_mask)
        spec.pillar === :control && continue
        if _mcp_flat_leaf_name(spec.id) == tool_name && _matches_ops_filter(spec.id, ops_filter)
            envelope = execute_op(spec.id, args, ctx)
            return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
        end
    end

    throw(FrdcError(
        "usage/unknown-tool",
        "Unknown MCP tool '$(tool_name)'.";
        exit_code = 2,
        field = "name",
        got = tool_name,
        fix_hint = "Call tools/list to inspect enabled MCP tools.",
    ))
end

function _dispatch_mcp_message(
    msg::AbstractDict,
    tools::Vector{Dict{String,Any}},
    mode::Symbol,
    pillar_mask::UInt16,
    ops_filter,
    cancel_tok::CancellationToken;
    cwd::Union{Nothing,AbstractString} = nothing,
    data_root::Union{Nothing,AbstractString} = nothing,
    env::Union{Nothing,AbstractDict{<:AbstractString,<:AbstractString}} = nothing,
)::Union{Nothing,Dict{String,Any}}
    has_id = haskey(msg, "id")
    req_id = has_id ? msg["id"] : nothing
    method = get(msg, "method", nothing)
    if !(method isa AbstractString)
        return has_id ? _mcp_jsonrpc_err(req_id, -32600, "Invalid Request: missing method") : nothing
    end
    m = String(method)
    if m == "initialize"
        return _mcp_jsonrpc_ok(
            req_id,
            Dict{String,Any}(
                "protocolVersion" => _MCP_PROTOCOL_VERSION,
                "capabilities" => Dict{String,Any}(
                    "tools" => Dict{String,Any}("listChanged" => false),
                ),
                "serverInfo" => Dict{String,Any}(
                    "name" => "friedman-cli",
                    "version" => FRDC_VERSION,
                ),
            ),
        )
    elseif m == "notifications/initialized" || m == "notifications/cancelled"
        return nothing
    elseif m == "ping"
        return _mcp_jsonrpc_ok(req_id, Dict{String,Any}())
    elseif m == "tools/list"
        return _mcp_jsonrpc_ok(req_id, Dict{String,Any}("tools" => tools))
    elseif m == "tools/call"
        params_raw = get(msg, "params", Dict{String,Any}())
        if !(params_raw isa AbstractDict)
            return _mcp_jsonrpc_err(req_id, -32602, "Invalid params: expected object")
        end
        tname = get(params_raw, "name", nothing)
        if !(tname isa AbstractString) || isempty(strip(String(tname)))
            return _mcp_jsonrpc_err(req_id, -32602, "Invalid params: missing tool name")
        end
        targs_raw = get(params_raw, "arguments", Dict{String,Any}())
        targs = targs_raw isa AbstractDict ? _dag_materialize(targs_raw) : Dict{String,Any}()
        try
            res = _execute_mcp_tool_call(
                String(tname),
                targs,
                pillar_mask,
                ops_filter,
                cancel_tok;
                cwd = cwd,
                data_root = data_root,
                env = env,
            )
            return _mcp_jsonrpc_ok(req_id, res)
        catch ex
            err = map_exception(ex)
            err_json = JSON3.write(Dict{String,Any}("error" => error_to_dict(err)))
            return _mcp_jsonrpc_ok(req_id, _mcp_tool_content(err_json; is_error = true))
        end
    else
        return has_id ? _mcp_jsonrpc_err(req_id, -32601, "Method not found: $(m)") : nothing
    end
end

function _write_mcp_line(locked_out::Base.Lockable{T,ReentrantLock}, obj)::Nothing where {T<:IO}
    line = JSON3.write(obj)
    lock(locked_out) do io
        write(io, line, '\n')
        flush(io)
    end
    return nothing
end

"""
    serve_mcp(in_io::IO, out_io::IO; mode=:all, pillar_mask=PILLAR_ALL_MASK, ops_filter=nothing)

Run the pure-Julia concurrent MCP JSON-RPC 2.0 server over `in_io`/`out_io`.
Synchronizes outbound writes via `Base.Lockable`, dispatches `tools/call` requests
concurrently with out-of-order responses, and supports cooperative cancellation via
`notifications/cancelled`.
"""
function serve_mcp(
    in_io::IO,
    out_io::IO;
    mode::Symbol = :all,
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
    ops_filter = nothing,
)::Nothing
    tools = build_mcp_tools(; mode = mode, pillar_mask = pillar_mask, ops_filter = ops_filter)
    locked_out = Base.Lockable(out_io, ReentrantLock())
    inflight = Base.Lockable(Dict{Any,CancellationToken}(), ReentrantLock())
    spawned = Task[]
    active = ACTIVE_CTX[]
    sess_cwd = active === nothing ? nothing : active.cwd
    sess_root = active === nothing ? nothing : active.data_root
    sess_env = active === nothing ? nothing : active.env

    for raw_line in eachline(in_io)
        line = strip(raw_line)
        isempty(line) && continue

        local msg
        try
            msg = _dag_materialize(JSON3.read(line))
        catch ex
            _write_mcp_line(locked_out, _mcp_jsonrpc_err(nothing, -32700, "Parse error: " * sprint(showerror, ex)))
            continue
        end

        if !(msg isa AbstractDict)
            _write_mcp_line(locked_out, _mcp_jsonrpc_err(nothing, -32600, "Invalid Request"))
            continue
        end

        method = get(msg, "method", nothing)
        if method == "notifications/cancelled"
            params_raw = get(msg, "params", Dict{String,Any}())
            if params_raw isa AbstractDict && haskey(params_raw, "requestId")
                cid = params_raw["requestId"]
                reason = string(get(params_raw, "reason", "mcp_cancelled"))
                lock(inflight) do d
                    tok = get(d, cid, nothing)
                    tok !== nothing && cancel!(tok, reason)
                end
            end
            continue
        elseif method == "tools/call"
            req_id = get(msg, "id", nothing)
            tok = CancellationToken()
            if req_id !== nothing
                lock(inflight) do d
                    d[req_id] = tok
                end
            end
            filter!(!istaskdone, spawned)
            t = Threads.@spawn begin
                try
                    resp = _dispatch_mcp_message(
                        msg,
                        tools,
                        mode,
                        pillar_mask,
                        ops_filter,
                        tok;
                        cwd = sess_cwd,
                        data_root = sess_root,
                        env = sess_env,
                    )
                    resp !== nothing && _write_mcp_line(locked_out, resp)
                finally
                    if req_id !== nothing
                        lock(inflight) do d
                            delete!(d, req_id)
                        end
                    end
                end
            end
            push!(spawned, t)
        else
            resp = _dispatch_mcp_message(
                msg,
                tools,
                mode,
                pillar_mask,
                ops_filter,
                CancellationToken();
                cwd = sess_cwd,
                data_root = sess_root,
                env = sess_env,
            )
            resp !== nothing && _write_mcp_line(locked_out, resp)
        end
    end

    for t in spawned
        try
            wait(t)
        catch
        end
    end
    return nothing
end
