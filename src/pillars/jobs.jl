# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _overwatch_job_query(
    payload::Dict{String,Any},
    ctx::ExecutionContext;
    socket::Union{Nothing,AbstractString} = nothing,
)::Tuple{UInt8,Dict{String,Any}}
    eff_sock = socket !== nothing ? socket : get(ctx.env, "FRDC_SOCKET", nothing)
    sock_path = daemon_socket_path(; socket = eff_sock)
    local conn
    try
        conn = Sockets.connect(sock_path)
    catch ex
        throw(FrdcError(
            "env/overwatch-required",
            "Overwatch async job broker is unreachable at '$(sock_path)': " * sprint(showerror, ex);
            exit_code = 6,
            retryable = true,
            fix_hint = "Start Overwatch or point --socket / FRDC_SOCKET to a live Overwatch broker.",
        ))
    end
    try
        req = IPCFrame(
            MSG_JOB_QUERY,
            _json_bytes(payload);
            flags = UInt16(0),
            version = FRDIPC_VERSION_3,
            stream_id = UInt64(1),
        )
        write_frame(conn, req)
        reply = read_frame(conn)
        if reply === nothing
            throw(FrdcError("env/overwatch-required", "Overwatch closed connection before answering job query."; exit_code = 6, retryable = true))
        end
        if !(reply.msg_type in (MSG_JOB_ACCEPTED, MSG_JOB_STATE, MSG_REJECTED))
            throw(FrdcError("env/overwatch-required", "Connected daemon at '$(sock_path)' does not support Overwatch async jobs.";
                exit_code = 6, retryable = false, fix_hint = "Connect to an Overwatch supervisor socket rather than standalone Julia daemon mode."))
        end
        raw = isempty(reply.payload) ? Dict{String,Any}() :
            _dag_materialize(JSON3.read(String(copy(reply.payload))))
        body = raw isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in pairs(raw)) :
            Dict{String,Any}("value" => raw)
        if reply.msg_type == MSG_REJECTED
            code = string(get(body, "code", "env/queue-full"))
            ec_raw = get(body, "exit_code", 6)
            ec = ec_raw isa Integer && Int(ec_raw) > 0 ? Int(ec_raw) : 6
            msg = string(get(body, "message", "Async job request rejected by Overwatch."))
            ret = get(body, "retryable", true) === true
            hint = get(body, "fix_hint", nothing)
            throw(FrdcError(code, msg; exit_code = ec, retryable = ret, fix_hint = hint === nothing ? nothing : string(hint)))
        end
        if get(body, "ok", true) === false
            code = string(get(body, "error_code", get(body, "code", "env/job-failed")))
            ec_raw = get(body, "exit_code", exit_code_for(code))
            ec = ec_raw isa Integer && Int(ec_raw) > 0 ? Int(ec_raw) : exit_code_for(code)
            msg = string(get(body, "message", "Async job query failed."))
            ret = get(body, "retryable", ec == 6) === true
            throw(FrdcError(code, msg; exit_code = ec, retryable = ret))
        end
        return (reply.msg_type, body)
    finally
        isopen(conn) && close(conn)
    end
end

function _job_json_cell(val)::Union{Nothing,String}
    val === nothing && return nothing
    val isa AbstractString && return String(val)
    return JSON3.write(val)
end

function _jobs_list_table(jobs_raw; is_wait::Bool = false, include_result::Bool = false)::NamedTuple
    rows = jobs_raw isa AbstractVector ? jobs_raw : Any[]
    n = length(rows)
    job_id = Vector{String}(undef, n)
    state = Vector{String}(undef, n)
    op = Vector{String}(undef, n)
    agent_id = Vector{String}(undef, n)
    lane = Vector{Int}(undef, n)
    exit_code = Vector{Int}(undef, n)
    error_code = Vector{String}(undef, n)
    col_a = Vector{Int}(undef, n)
    col_b = is_wait ? Vector{String}(undef, n) : Vector{Int}(undef, n)
    res_col = (is_wait && include_result) ? Vector{Union{Nothing,String}}(undef, n) : nothing

    for (i, item) in enumerate(rows)
        d = item isa AbstractDict ? item : Dict{String,Any}()
        job_id[i] = string(get(d, "job_id", ""))
        state[i] = string(get(d, "state", ""))
        op[i] = string(get(d, "op", ""))
        agent_id[i] = string(get(d, "agent_id", ""))
        ln = get(d, "lane", 0)
        lane[i] = ln isa Integer ? Int(ln) : 0
        ec = get(d, "exit_code", 0)
        exit_code[i] = ec isa Integer ? Int(ec) : 0
        error_code[i] = string(get(d, "error_code", ""))
        if is_wait
            el = get(d, "elapsed_ms", 0)
            col_a[i] = el isa Integer ? Int(el) : 0
            col_b[i] = string(get(d, "result_path", ""))
            if res_col !== nothing
                res_col[i] = _job_json_cell(get(d, "result", nothing))
            end
        else
            cr = get(d, "created_ms", 0)
            fn = get(d, "finished_ms", 0)
            col_a[i] = cr isa Integer ? Int(cr) : 0
            col_b[i] = fn isa Integer ? Int(fn) : 0
        end
    end

    if is_wait
        if res_col !== nothing
            return (
                job_id = job_id, state = state, op = op, agent_id = agent_id,
                lane = lane, exit_code = exit_code, error_code = error_code,
                elapsed_ms = col_a, result_path = col_b, result = res_col,
            )
        end
        return (
            job_id = job_id, state = state, op = op, agent_id = agent_id,
            lane = lane, exit_code = exit_code, error_code = error_code,
            elapsed_ms = col_a, result_path = col_b,
        )
    end
    return (
        job_id = job_id, state = state, op = op, agent_id = agent_id,
        lane = lane, exit_code = exit_code, error_code = error_code,
        created_ms = col_a, finished_ms = col_b,
    )
end

function _job_parse_submit_params(raw, ctx::ExecutionContext)::Dict{String,Any}
    raw isa AbstractDict && return Dict{String,Any}(string(k) => v for (k, v) in pairs(raw))
    s = strip(String(raw))
    json_text = if startswith(s, "@")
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
            "usage/invalid-json", "job.submit --params payload must be a JSON object.";
            exit_code = 2, retryable = true, field = "params",
            expected = "JSON object", got = human_json_type(parsed),
            fix_hint = "Wrap parameters in a JSON object: {\"key\": value}.",
        ))
        Dict{String,Any}(string(k) => _materialize_json(v) for (k, v) in pairs(parsed))
    catch ex
        ex isa FrdcError && rethrow()
        throw(FrdcError(
            "usage/invalid-json",
            "Failed to parse job.submit --params JSON payload: $(_sanitize_json_parse_error(ex)).";
            exit_code = 2, retryable = true, field = "params",
            fix_hint = "Provide a valid JSON object via --params '{...}' or --params @file.json.",
        ))
    end
end

function _handle_job_submit(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    argv = params[:argv]
    op_id = params[:op]
    has_argv = argv !== nothing && !isempty(argv)
    has_op = op_id !== nothing && !isempty(strip(String(op_id)))
    if !has_argv && !has_op
        throw(FrdcError(
            "usage/missing-required",
            "job.submit requires either 'op' or non-empty 'argv'.";
            exit_code = 2,
            retryable = true,
            field = "op",
            fix_hint = "Pass --op <op_id> (with optional --params JSON) or --argv.",
        ))
    end

    req = Dict{String,Any}(
        "action" => "submit",
        "cwd" => ctx.cwd,
        "agent_id" => params[:agent_id] !== nothing ? String(params[:agent_id]) : ctx.agent_id,
    )
    ctx.data_root !== nothing && (req["data_root"] = ctx.data_root)
    if has_argv
        req["argv"] = String[String(a) for a in argv]
    else
        req["op"] = strip(String(op_id))
        params[:params] !== nothing && (req["params"] = _job_parse_submit_params(params[:params], ctx))
        params[:save] !== nothing && (req["save"] = String(params[:save]))
    end
    if params[:budget_wall_ms] !== nothing
        bw = Int(params[:budget_wall_ms])
        bw > 0 || throw(FrdcError(
            "usage/invalid-type", "Invalid --budget-wall-ms value $(bw): expected integer > 0.";
            exit_code = 2, retryable = true, field = "budget_wall_ms", expected = "integer > 0", got = string(bw),
        ))
        req["budget_wall_ms"] = bw
    end
    if params[:budget_ram_mb] !== nothing
        br = Int(params[:budget_ram_mb])
        br > 0 || throw(FrdcError(
            "usage/invalid-type", "Invalid --budget-ram-mb value $(br): expected integer > 0.";
            exit_code = 2, retryable = true, field = "budget_ram_mb", expected = "integer > 0", got = string(br),
        ))
        req["budget_ram_mb"] = br
    end

    _, body = _overwatch_job_query(req, ctx; socket = params[:socket])
    return body
end

function _handle_job_status(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    req = Dict{String,Any}("action" => "status", "job_id" => String(params[:job_id]))
    _, body = _overwatch_job_query(req, ctx; socket = params[:socket])
    return body
end

function _handle_job_wait(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ids = String[]
    if params[:job_ids] !== nothing
        for x in params[:job_ids]
            s = strip(String(x))
            !isempty(s) && push!(ids, s)
        end
    end
    if params[:job_id] !== nothing
        s = strip(String(params[:job_id]))
        !isempty(s) && !(s in ids) && push!(ids, s)
    end
    if isempty(ids)
        throw(FrdcError(
            "usage/missing-required",
            "job.wait requires at least one job ID via --job-ids or --job-id.";
            exit_code = 2,
            retryable = true,
            field = "job_ids",
            fix_hint = "Pass one or more job IDs: frdc job wait <id1> [<id2> ...].",
        ))
    end
    any_f = params[:any] === true
    all_f = params[:all] === true
    mode_p = params[:mode]
    if (any_f && all_f) || (mode_p === :all && any_f) || (mode_p === :any && all_f)
        throw(FrdcError(
            "usage/conflicting-options",
            "Conflicting wait barrier flags: cannot combine --any with --all or a disagreeing --mode.";
            exit_code = 2, retryable = true, field = "mode",
            expected = "one of --any, --all, or --mode all|any",
            fix_hint = "Pass either --any, --all, or --mode all|any (not both).",
        ))
    end
    mode_str = any_f ? "any" : (all_f ? "all" : (mode_p === nothing ? "all" : string(mode_p)))
    emit_res = params[:emit_result] === true
    req = Dict{String,Any}(
        "action" => "wait",
        "job_ids" => ids,
        "mode" => mode_str,
        "timeout_ms" => max(0, Int(params[:timeout_ms])),
        "emit_result" => emit_res,
    )
    _, body = _overwatch_job_query(req, ctx; socket = params[:socket])
    tbl = _jobs_list_table(get(body, "jobs", Any[]); is_wait = true, include_result = emit_res)
    warns = get(body, "timed_out", false) === true ?
        String["Wait timed out before all jobs reached a terminal state."] : String[]
    return HandlerResult(tbl; warnings = warns)
end

function _handle_job_result(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    req = Dict{String,Any}("action" => "result", "job_id" => String(params[:job_id]))
    _, body = _overwatch_job_query(req, ctx; socket = params[:socket])
    res_str = _job_json_cell(get(body, "result", nothing))
    out = Dict{String,Any}()
    for (k, v) in pairs(body)
        out[k] = (k == "result") ? res_str : v
    end
    reports = (res_str !== nothing && !isempty(res_str)) ?
        Dict{String,String}("json" => res_str) : Dict{String,String}()
    return HandlerResult(out; reports = reports)
end

function _handle_job_cancel(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    req = Dict{String,Any}(
        "action" => "cancel",
        "job_id" => String(params[:job_id]),
        "reason" => String(params[:reason]),
    )
    _, body = _overwatch_job_query(req, ctx; socket = params[:socket])
    return body
end

function _handle_job_list(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    req = Dict{String,Any}("action" => "list", "limit" => max(1, Int(params[:limit])))
    params[:status] !== nothing && (req["status"] = String(params[:status]))
    params[:agent_id] !== nothing && (req["agent_id"] = String(params[:agent_id]))
    _, body = _overwatch_job_query(req, ctx; socket = params[:socket])
    return _jobs_list_table(get(body, "jobs", Any[]); is_wait = false, include_result = false)
end

"""
    register_job_ops!()

Register the six `:control` async job lifecycle operations (`job.submit`,
`job.status`, `job.wait`, `job.result`, `job.cancel`, `job.list`) backed by
Overwatch `FRDIPC v3` `MSG_JOB_QUERY`.
"""
function register_job_ops!()::Nothing
    sock_p = ParamSpec(:socket; type = :string, default = nothing,
        description = "Override Overwatch IPC socket or Named Pipe path.")

    register_op!(OpSpec(
        "job.submit", _handle_job_submit;
        pillar = :control, cost_class = :fast, base_mem_mb = 16, pure_compute = false,
        summary = "Submit a detached async job to Overwatch and return its job ID immediately.",
        params = [
            ParamSpec(:op; type = :string, default = nothing, description = "Canonical operation ID to execute asynchronously."),
            ParamSpec(:params; type = :handle_or_json, default = nothing, description = "JSON parameter dictionary or @file.json path for --op."),
            ParamSpec(:argv; type = :array_string, default = nothing, description = "Raw CLI argv array to enqueue asynchronously."),
            ParamSpec(:save; type = :path, default = nothing, description = "Optional .jld2 persistence target for --op."),
            ParamSpec(:agent_id; type = :string, default = nothing, description = "Caller agent identifier."),
            ParamSpec(:budget_wall_ms; type = :int, default = nothing, description = "Optional per-agent cumulative wall-time budget in ms."),
            ParamSpec(:budget_ram_mb; type = :int, default = nothing, description = "Optional per-agent RAM budget in MiB."),
            sock_p,
        ],
        tags = ["job", "async", "submit", "queue", "control"],
    ))

    register_op!(OpSpec(
        "job.status", _handle_job_status;
        pillar = :control, cost_class = :fast, base_mem_mb = 16, pure_compute = false,
        summary = "Query live status and timing metadata for a detached Overwatch async job.",
        params = [
            ParamSpec(:job_id; type = :string, required = true, description = "Target async job ID."),
            sock_p,
        ],
        tags = ["job", "async", "status", "inspect", "control"],
    ))

    register_op!(OpSpec(
        "job.wait", _handle_job_wait;
        pillar = :control, cost_class = :fast, base_mem_mb = 16, pure_compute = false,
        summary = "Park event-driven until one (--any) or all (--all) async jobs reach a terminal state.",
        params = [
            ParamSpec(:job_ids; type = :array_string, default = String[], description = "One or more async job IDs to wait on."),
            ParamSpec(:job_id; type = :string, default = nothing, description = "Single async job ID shorthand."),
            ParamSpec(:mode; type = :symbol, default = nothing, choices = ["all", "any"], description = "Completion barrier mode (defaults to 'all')."),
            ParamSpec(:all; type = :bool, default = false, description = "Wait until all listed jobs reach terminal state."),
            ParamSpec(:any; type = :bool, default = false, description = "Wake as soon as any listed job reaches terminal state."),
            ParamSpec(:timeout_ms; type = :int, default = 30000, description = "Maximum wait duration in milliseconds."),
            ParamSpec(:emit_result; type = :bool, default = false, description = "Include terminal result payloads in output."),
            sock_p,
        ],
        tags = ["job", "async", "wait", "barrier", "control"],
    ))

    register_op!(OpSpec(
        "job.result", _handle_job_result;
        pillar = :control, cost_class = :fast, base_mem_mb = 16, pure_compute = false,
        summary = "Retrieve the stored terminal result envelope for a completed async job.",
        params = [
            ParamSpec(:job_id; type = :string, required = true, description = "Completed async job ID."),
            sock_p,
        ],
        tags = ["job", "async", "result", "output", "control"],
    ))

    register_op!(OpSpec(
        "job.cancel", _handle_job_cancel;
        pillar = :control, cost_class = :fast, base_mem_mb = 16, pure_compute = false,
        summary = "Cancel a queued or running Overwatch async job cooperatively.",
        params = [
            ParamSpec(:job_id; type = :string, required = true, description = "Target async job ID to cancel."),
            ParamSpec(:reason; type = :string, default = "cancelled", description = "Cancellation reason tag."),
            sock_p,
        ],
        tags = ["job", "async", "cancel", "control"],
    ))

    register_op!(OpSpec(
        "job.list", _handle_job_list;
        pillar = :control, cost_class = :fast, base_mem_mb = 16, pure_compute = false,
        summary = "List active and recent Overwatch async jobs with optional status and agent filters.",
        params = [
            ParamSpec(:status; type = :string, default = nothing, choices = ["queued", "running", "succeeded", "failed", "cancelled"], description = "Filter by job state."),
            ParamSpec(:agent_id; type = :string, default = nothing, description = "Filter by caller agent ID."),
            ParamSpec(:limit; type = :int, default = 100, description = "Maximum number of jobs to return."),
            sock_p,
        ],
        tags = ["job", "async", "list", "control"],
    ))

    return nothing
end
