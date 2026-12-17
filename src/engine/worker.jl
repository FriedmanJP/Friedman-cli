# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _WorkerInflightMap = Base.Lockable{Dict{UInt64,CancellationToken},ReentrantLock}

_worker_reply_frame(req::IPCFrame, msg_type::UInt8, payload::Vector{UInt8}; flags::UInt16 = UInt16(0))::IPCFrame =
    IPCFrame(msg_type, payload; flags = flags, req_id = req.req_id, version = req.version, stream_id = req.stream_id)
_safe_worker_write(locked_io::Base.Lockable, frame::IPCFrame)::Nothing =
    (try _write_locked_frame(locked_io, frame) catch; end; nothing)
_safe_worker_reply_json(locked_io::Base.Lockable, req::IPCFrame, msg_type::UInt8, obj)::Nothing =
    _safe_worker_write(locked_io, _worker_reply_frame(req, msg_type, _json_bytes(obj)))
_close_locked_io!(locked_io::Base.Lockable)::Nothing =
    (lock(io -> (isopen(io) && close(io)), locked_io); nothing)
_register_worker_inflight!(inflight::_WorkerInflightMap, sid::UInt64, tok::CancellationToken)::Nothing =
    (lock(d -> (d[sid] = tok), inflight); nothing)
_unregister_worker_inflight!(inflight::_WorkerInflightMap, sid::UInt64, tok::CancellationToken)::Nothing =
    (lock(d -> (get(d, sid, nothing) === tok && delete!(d, sid)), inflight); nothing)
_wait_worker_tasks!(tasks::Vector{Task}, timeout_s::Float64)::Nothing =
    (isempty(tasks) || timedwait(() -> all(istaskdone, tasks), timeout_s; pollint = 0.005); nothing)

function _apply_worker_cache_limit!()::Nothing
    raw = strip(get(ENV, "FRDC_CACHE_MAX_MB", ""))
    mb = isempty(raw) ? nothing : tryparse(Int, raw)
    (mb === nothing || mb < 0) && return nothing
    limit_bytes = mb * 1024 * 1024
    lock(GLOBAL_CACHE.state) do st
        st.max_bytes = limit_bytes
        _lru_evict_to_locked!(st, limit_bytes)
    end
    return nothing
end

function _append_artifact_paths!(out::Vector{String}, seen::Set{String}, arts)::Nothing
    arts isa AbstractVector || return nothing
    for a in arts
        a isa AbstractDict || continue
        p = get(a, :path, get(a, "path", nothing))
        if p isa AbstractString && !isempty(p)
            ps = String(p)
            (ps in seen) || (push!(seen, ps); push!(out, ps))
        end
    end
    return nothing
end

function _extract_artifact_paths(output::String)::Vector{String}
    (isempty(output) || first(output) != '{' || !occursin("\"artifacts\"", output)) && return String[]
    out, seen = String[], Set{String}()
    try
        parsed = JSON3.read(output)
        parsed isa AbstractDict || return out
        _append_artifact_paths!(out, seen, get(parsed, :artifacts, nothing))
        nodes = get(parsed, :nodes, nothing)
        if nodes isa AbstractDict
            for node_info in values(nodes)
                node_info isa AbstractDict && _append_artifact_paths!(out, seen, get(node_info, :artifacts, nothing))
            end
        end
    catch
    end
    return out
end

function _make_worker_progress_cb(locked_io::Base.Lockable, req_frame::IPCFrame, ptok)::Function
    return (prog, total, msg) -> begin
        payload = Dict{String,Any}("progress" => prog, "total" => total, "message" => msg === nothing ? "" : string(msg))
        (ptok !== nothing && ptok !== true) && (payload["progressToken"] = ptok)
        _safe_worker_reply_json(locked_io, req_frame, MSG_PROGRESS, payload)
        return nothing
    end
end

function _extract_worker_req_opts(req::AbstractDict, locked_io::Base.Lockable, frame::IPCFrame; rpc_msg = nothing)
    agent_raw = get(req, "agent_id", nothing)
    agent_id = (agent_raw isa AbstractString && !isempty(strip(String(agent_raw)))) ? String(agent_raw) : nothing
    mob_raw = get(req, "max_output_bytes", nothing)
    max_ob = (mob_raw isa Integer && !(mob_raw isa Bool) && Int(mob_raw) >= 0) ? Int(mob_raw) : nothing
    unsafe_heavy = get(req, "unsafe_allow_heavy", false) === true
    ptok = get(req, "progress_token", nothing)
    if ptok === nothing && rpc_msg isa AbstractDict
        p = get(rpc_msg, "params", nothing)
        m = p isa AbstractDict ? get(p, "_meta", nothing) : nothing
        m isa AbstractDict && (ptok = get(m, "progressToken", nothing))
    end
    has_ptok = ptok !== nothing && ptok !== false && !(ptok isa AbstractString && isempty(strip(String(ptok))))
    stream_flag = (frame.flags & FLAG_STREAM_PROGRESS) != UInt16(0)
    pcb = (has_ptok || stream_flag) ? _make_worker_progress_cb(locked_io, frame, has_ptok ? ptok : true) : nothing
    return (agent_id, max_ob, unsafe_heavy, pcb)
end

function _extract_worker_env_root(req::AbstractDict, fallback_env::Bool)
    env_raw = get(req, "env", nothing)
    req_env = env_raw isa AbstractDict ?
        Dict{String,String}(String(k) => String(v) for (k, v) in pairs(env_raw)) :
        (fallback_env ? Dict{String,String}(String(k) => String(v) for (k, v) in ENV) : nothing)
    root_raw = get(req, "data_root", nothing)
    (root_raw === nothing && req_env !== nothing) && (root_raw = get(req_env, "FRDC_DATA_ROOT", nothing))
    req_root = (root_raw isa AbstractString && !isempty(strip(String(root_raw)))) ? String(root_raw) : nothing
    return (req_env, req_root)
end

function _cancel_worker_stream!(inflight::_WorkerInflightMap, sid::UInt64, reason::String)::Bool
    return lock(inflight) do d
        tok = get(d, sid, nothing)
        tok === nothing && return false
        cancel!(tok, reason)
        return true
    end
end

function _cancel_all_inflight!(inflight::_WorkerInflightMap, reason::String)::Nothing
    lock(d -> foreach(tok -> cancel!(tok, reason), values(d)), inflight)
    return nothing
end

function _finish_worker_inflight!(
    inflight::_WorkerInflightMap, sid::UInt64, tok::CancellationToken,
    locked_io::Base.Lockable, drain_armed::Threads.Atomic{Bool},
)::Nothing
    should_close = lock(inflight) do d
        get(d, sid, nothing) === tok && delete!(d, sid)
        return drain_armed[] && isempty(d)
    end
    should_close && _close_locked_io!(locked_io)
    return nothing
end

function _run_worker_exec(frame::IPCFrame, locked_io::Base.Lockable, tok::CancellationToken, solo::Bool)::Nothing
    try
        req = isempty(frame.payload) ? Dict{String,Any}() : _dag_materialize(JSON3.read(String(frame.payload)))
        argv = String[string(a) for a in get(req, "argv", Any[])]
        req_cwd_raw = get(_safe_pwd, req, "cwd")
        req_cwd = (req_cwd_raw isa AbstractString && !isempty(strip(String(req_cwd_raw)))) ? String(req_cwd_raw) : _safe_pwd()
        req_env, req_root = _extract_worker_env_root(req, true)
        req_seed = haskey(req, "seed") && req["seed"] !== nothing ? Int64(req["seed"]) : Int64(42)
        stdin_str = get(req, "stdin", nothing)
        stdin_io = stdin_str === nothing ? nothing : IOBuffer(String(stdin_str))
        pillar_raw = get(req, "pillars", nothing)
        pmask = pillar_raw === nothing ? PILLAR_ALL_MASK : parse_pillar_mask(String(pillar_raw))
        req_agent, req_mob, req_unsafe, req_pcb = _extract_worker_req_opts(req, locked_io, frame)
        ctx = ExecutionContext(
            request_id = "ipc-" * string(frame.stream_id), seed = req_seed, cwd = req_cwd,
            data_root = req_root, env = req_env, cancel = tok, pillar_mask = pmask,
            agent_id = req_agent === nothing ? _default_agent_id(req_env) : req_agent,
            max_output_bytes = req_mob, unsafe_allow_heavy = req_unsafe, progress_cb = req_pcb,
        )
        exit_code, output = Base.ScopedValues.@with _SOLO_PARALLEL_HINT => solo begin
            dispatch(argv; ctx = ctx, stdin_io = stdin_io)
        end
        _safe_worker_reply_json(locked_io, frame, MSG_EXEC_DONE, Dict{String,Any}(
            "exit_code" => exit_code, "output" => output, "stderr" => take_stderr_string!(ctx),
            "elapsed_ms" => elapsed_ms(ctx), "artifacts" => _extract_artifact_paths(output),
        ))
    catch ex
        err = map_exception(ex)
        err_ctx = ExecutionContext(; request_id = "ipc-" * string(frame.stream_id), cwd = _safe_pwd(), data_root = nothing, env = Dict{String,String}())
        _safe_worker_reply_json(locked_io, frame, MSG_EXEC_DONE, Dict{String,Any}(
            "exit_code" => err.exit_code,
            "output" => render_output(error_envelope("", err, err_ctx), err_ctx),
            "stderr" => err.message, "artifacts" => String[],
        ))
    end
    return nothing
end

function _run_worker_mcp(frame::IPCFrame, locked_io::Base.Lockable, tok::CancellationToken, solo::Bool)::Nothing
    try
        req = _dag_materialize(JSON3.read(String(frame.payload)))
        mode_sym = Symbol(lowercase(String(get(req, "mode", "all"))))
        pmask = parse_pillar_mask(String(get(req, "pillars", "all")))
        ops_f = get(req, "ops_filter", nothing)
        rpc_msg = get(req, "message", req)
        req_cwd_raw = get(req, "cwd", nothing)
        req_cwd = (req_cwd_raw isa AbstractString && !isempty(strip(String(req_cwd_raw)))) ? String(req_cwd_raw) : nothing
        req_env, req_root = _extract_worker_env_root(req, false)
        req_agent, req_mob, req_unsafe, req_pcb = _extract_worker_req_opts(req, locked_io, frame; rpc_msg = rpc_msg)
        tools = _cached_mcp_tools(mode_sym, pmask, ops_f)
        resp_obj = Base.ScopedValues.@with _SOLO_PARALLEL_HINT => solo begin
            _dispatch_mcp_message(
                rpc_msg, tools, mode_sym, pmask, ops_f, tok;
                cwd = req_cwd, data_root = req_root, env = req_env, agent_id = req_agent,
                max_output_bytes = req_mob, unsafe_allow_heavy = req_unsafe, progress_cb = req_pcb,
            )
        end
        payload = resp_obj === nothing ? _json_bytes(Dict{String,Any}("ok" => true)) : _json_bytes(resp_obj)
        _safe_worker_write(locked_io, _worker_reply_frame(frame, MSG_MCP_RESULT, payload))
    catch ex
        err = map_exception(ex)
        _safe_worker_reply_json(locked_io, frame, MSG_MCP_RESULT, Dict{String,Any}(
            "jsonrpc" => "2.0", "id" => nothing,
            "error" => Dict{String,Any}("code" => -32000, "message" => err.message, "data" => error_to_dict(err)),
        ))
    end
    return nothing
end

function _worker_compute_task(
    frame::IPCFrame, locked_io::Base.Lockable, inflight::_WorkerInflightMap,
    tok::CancellationToken, drain_armed::Threads.Atomic{Bool},
)::Nothing
    solo = (frame.flags & FLAG_SOLO_PARALLEL) != UInt16(0)
    timer = frame.deadline_ms > UInt32(0) ?
        Timer(_ -> cancel!(tok, "deadline_exceeded"), Float64(frame.deadline_ms) / 1000.0) : nothing
    try
        frame.msg_type == MSG_EXEC_REQ ?
            _run_worker_exec(frame, locked_io, tok, solo) :
            _run_worker_mcp(frame, locked_io, tok, solo)
    finally
        timer !== nothing && close(timer)
        _finish_worker_inflight!(inflight, frame.stream_id, tok, locked_io, drain_armed)
    end
    return nothing
end

function _worker_heartbeat_frame(frame::IPCFrame, locked_io::Base.Lockable)::Nothing
    reply_type = frame.msg_type == MSG_WORKER_HEARTBEAT ? MSG_WORKER_HEARTBEAT : MSG_PONG
    _safe_worker_reply_json(locked_io, frame, reply_type, Dict{String,Any}(
        "ok" => true, "pid" => getpid(), "rss_mb" => _current_rss_mb(),
        "scheduler" => scheduler_stats(), "cache" => cache_stats(GLOBAL_CACHE),
    ))
    return nothing
end

function _worker_trim_cache_frame(frame::IPCFrame, locked_io::Base.Lockable, target_mb::Int, full_gc::Bool)::Nothing
    cache_evict_to!(GLOBAL_CACHE, max(0, target_mb) * 1024 * 1024)
    compute_dedup_clear!(GLOBAL_COMPUTE_DEDUP)
    GC.gc(full_gc)
    _safe_worker_reply_json(locked_io, frame, MSG_WORKER_CONTROL, Dict{String,Any}("ok" => true, "action" => "trim_cache", "rss_mb" => _current_rss_mb()))
    return nothing
end

_spawn_worker_compute(frame::IPCFrame, locked_io::Base.Lockable, inflight::_WorkerInflightMap, tok::CancellationToken, drain_armed::Threads.Atomic{Bool})::Task =
    Threads.@spawn _worker_compute_task(frame, locked_io, inflight, tok, drain_armed)
_spawn_worker_heartbeat(frame::IPCFrame, locked_io::Base.Lockable)::Task =
    _spawn_on_interactive(() -> _worker_heartbeat_frame(frame, locked_io))
_spawn_worker_trim(frame::IPCFrame, locked_io::Base.Lockable, target_mb::Int, full_gc::Bool)::Task =
    _spawn_on_interactive(() -> _worker_trim_cache_frame(frame, locked_io, target_mb, full_gc))
_spawn_worker_reply(locked_io::Base.Lockable, reply_frame::IPCFrame)::Task =
    _spawn_on_interactive(() -> _safe_worker_write(locked_io, reply_frame))
_spawn_worker_warm(path::String, cwd::String, data_root::Union{Nothing,String})::Task =
    Threads.@spawn (try load_handle(path; ctx = ExecutionContext(; cwd = cwd, data_root = data_root)) catch; end; nothing)

function _handle_worker_control!(
    frame::IPCFrame, locked_io::Base.Lockable, inflight::_WorkerInflightMap,
    draining::Threads.Atomic{Bool}, drain_armed::Threads.Atomic{Bool}, tasks::Vector{Task},
)::Bool
    ctrl = try isempty(frame.payload) ? Dict{String,Any}() : _dag_materialize(JSON3.read(String(frame.payload))) catch; Dict{String,Any}() end
    action = lowercase(strip(String(get(ctrl, "action", ""))))
    if action == "trim_cache"
        raw_mb = get(ctrl, "target_mb", 64)
        target_mb = (raw_mb isa Real && !(raw_mb isa Bool) && isfinite(raw_mb)) ? max(0, round(Int, raw_mb)) : 64
        gc_mode = lowercase(strip(String(get(ctrl, "gc", get(ctrl, "gc_mode", "incremental")))))
        _push_pruned!(tasks, _spawn_worker_trim(frame, locked_io, target_mb, gc_mode == "full"))
    elseif action == "drain"
        draining[] = true
        n_in = lock(length, inflight)
        _write_locked_frame(locked_io, _worker_reply_frame(frame, MSG_WORKER_CONTROL, _json_bytes(Dict{String,Any}("ok" => true, "action" => "drain", "inflight" => n_in))))
        drain_armed[] = true
        return lock(isempty, inflight)
    elseif action == "warm_cache"
        wpath = get(ctrl, "path", nothing)
        accepted = wpath isa AbstractString && !isempty(strip(String(wpath)))
        if accepted
            wroot_raw = get(ctrl, "data_root", get(ENV, "FRDC_DATA_ROOT", nothing))
            wcwd_raw = get(_safe_pwd, ctrl, "cwd")
            wcwd = (wcwd_raw isa AbstractString && !isempty(strip(String(wcwd_raw)))) ? String(wcwd_raw) : _safe_pwd()
            _push_pruned!(tasks, _spawn_worker_warm(String(wpath), wcwd, wroot_raw === nothing ? nothing : String(wroot_raw)))
        end
        _push_pruned!(tasks, _spawn_worker_reply(locked_io, _worker_reply_frame(frame, MSG_WORKER_CONTROL, _json_bytes(Dict{String,Any}("ok" => true, "action" => "warm_cache", "accepted" => accepted)))))
    else
        _push_pruned!(tasks, _spawn_worker_reply(locked_io, _worker_reply_frame(frame, MSG_WORKER_CONTROL, _json_bytes(Dict{String,Any}("ok" => false, "action" => action, "error" => "Unknown action '$(action)'")))))
    end
    return false
end

function _parse_worker_pipe_arg(args::Vector{String})::Union{Nothing,String}
    for i in 2:length(args)
        a = args[i]
        a == "--pipe" && i + 1 <= length(args) && return args[i + 1]
        startswith(a, "--pipe=") && return a[8:end]
    end
    return nothing
end

"""
    serve_worker(; pipe_path=nothing) -> Int

Run a private pooled `FRDIPC v3` worker connected to the Overwatch supervisor
over `pipe_path` (or `FRDC_WORKER_PIPE`). Handles heartbeats, cache trimming,
draining, cooperative cancellation by 64-bit `stream_id`, `FLAG_SOLO_PARALLEL`
propagation, and immediate clean self-exit on broker EOF.
"""
function serve_worker(; pipe_path::Union{Nothing,AbstractString} = nothing)::Int
    endpoint = strip(pipe_path === nothing ? get(ENV, "FRDC_WORKER_PIPE", "") : String(pipe_path))
    isempty(endpoint) && throw(FrdcError("env/worker-no-pipe", "Worker mode requires a broker endpoint via pipe_path or FRDC_WORKER_PIPE."; exit_code = 6, retryable = false))
    _BLAS_INIT()
    _apply_worker_cache_limit!()
    conn = try
        Sockets.connect(endpoint)
    catch ex
        throw(FrdcError("env/worker-connect-failed", "Could not connect worker to broker endpoint '$(endpoint)': " * sprint(showerror, ex); exit_code = 6, retryable = true))
    end
    locked_io = Base.Lockable(conn, ReentrantLock())
    inflight = Base.Lockable(Dict{UInt64,CancellationToken}(), ReentrantLock())
    draining, drain_armed, shutdown = Threads.Atomic{Bool}(false), Threads.Atomic{Bool}(false), Threads.Atomic{Bool}(false)
    tasks = Task[]
    try
        hello = Dict{String,Any}(
            "pid" => getpid(), "default_threads" => Threads.nthreads(:default),
            "interactive_threads" => Threads.nthreads(:interactive),
            "blas_threads" => LinearAlgebra.BLAS.get_num_threads(),
            "rss_mb" => _current_rss_mb(), "julia_version" => string(VERSION), "frdc_version" => FRDC_VERSION,
        )
        _write_locked_frame(locked_io, IPCFrame(MSG_WORKER_HELLO, _json_bytes(hello); flags = FLAG_INTERNAL_WORKER, version = FRDIPC_VERSION_3, stream_id = UInt64(0)))
        while !shutdown[] && isopen(conn)
            frame = read_frame(conn)
            frame === nothing && break
            if frame.msg_type == MSG_WORKER_HEARTBEAT || frame.msg_type == MSG_PING
                _push_pruned!(tasks, _spawn_worker_heartbeat(frame, locked_io))
            elseif frame.msg_type == MSG_WORKER_CONTROL
                _handle_worker_control!(frame, locked_io, inflight, draining, drain_armed, tasks) && break
            elseif frame.msg_type == MSG_CANCEL_REQ
                reason = isempty(frame.payload) ? "cancelled" : String(frame.payload)
                found = _cancel_worker_stream!(inflight, frame.stream_id, reason)
                _push_pruned!(tasks, _spawn_worker_reply(locked_io, _worker_reply_frame(frame, MSG_PONG, _json_bytes(Dict{String,Any}("ok" => true, "cancelled" => found, "stream_id" => frame.stream_id)))))
            elseif frame.msg_type == MSG_SHUTDOWN
                shutdown[] = true
                _cancel_all_inflight!(inflight, "worker_shutdown")
                _wait_worker_tasks!(tasks, 2.0)
                _safe_worker_reply_json(locked_io, frame, MSG_PONG, Dict{String,Any}("ok" => true, "stopping" => true, "pid" => getpid()))
                break
            elseif frame.msg_type == MSG_EXEC_REQ || frame.msg_type == MSG_MCP_CALL
                if draining[] || shutdown[]
                    rej_err = FrdcError("env/worker-draining", "Worker is draining and not accepting new requests."; exit_code = 6, retryable = true)
                    _push_pruned!(tasks, _spawn_worker_reply(locked_io, _worker_reply_frame(frame, MSG_REJECTED, _json_bytes(Dict{String,Any}("exit_code" => 6, "error" => error_to_dict(rej_err))))))
                else
                    tok = CancellationToken()
                    _register_worker_inflight!(inflight, frame.stream_id, tok)
                    t = try
                        _spawn_worker_compute(frame, locked_io, inflight, tok, drain_armed)
                    catch
                        _unregister_worker_inflight!(inflight, frame.stream_id, tok)
                        rethrow()
                    end
                    _push_pruned!(tasks, t)
                end
            else
                _push_pruned!(tasks, _spawn_worker_reply(locked_io, _worker_reply_frame(frame, MSG_PONG, _json_bytes(Dict{String,Any}("ok" => false, "error" => "Unknown FRDIPC message type 0x$(string(frame.msg_type; base=16, pad=2))")))))
            end
        end
    catch ex
        (ex isa Base.IOError || ex isa EOFError || (ex isa FrdcError && ex.code == "env/ipc-truncated")) || (isopen(conn) && rethrow())
    finally
        _cancel_all_inflight!(inflight, "broker_disconnected")
        _wait_worker_tasks!(tasks, 2.0)
        _close_locked_io!(locked_io)
        _wait_worker_tasks!(tasks, 0.5)
    end
    return 0
end
