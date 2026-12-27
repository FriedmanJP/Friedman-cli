# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _sanitized_user_tag()::String
    raw = get(ENV, Sys.iswindows() ? "USERNAME" : "USER", "user")
    cleaned = replace(raw, r"[^A-Za-z0-9_-]" => "_")
    isempty(cleaned) && return "user"
    return first(cleaned, 16)
end

"""
    daemon_socket_path(; socket=nothing) -> String

Resolve the daemon IPC endpoint path, honoring `socket` override, `FRDC_SOCKET`,
POSIX `<= 104`-byte Unix domain socket bounds, and Windows Named Pipes.
"""
function daemon_socket_path(; socket::Union{Nothing,AbstractString} = nothing)::String
    if socket !== nothing
        s = strip(String(socket))
        !isempty(s) && return s
    end
    env_sock = get(ENV, "FRDC_SOCKET", nothing)
    if env_sock !== nothing
        s = strip(String(env_sock))
        !isempty(s) && return s
    end
    user = _sanitized_user_tag()
    if Sys.iswindows()
        return "\\\\.\\pipe\\frdc-v2-" * user
    end
    cand = joinpath(tempdir(), "frdc-v2-" * user * ".sock")
    if ncodeunits(cand) <= 100
        return cand
    end
    return "/tmp/frdc-v2-" * first(user, 12) * ".sock"
end

struct _WinProcessMemoryCountersEx
    cb::UInt32
    page_fault_count::UInt32
    peak_working_set_size::Csize_t
    working_set_size::Csize_t
    quota_peak_paged_pool_usage::Csize_t
    quota_paged_pool_usage::Csize_t
    quota_peak_nonpaged_pool_usage::Csize_t
    quota_nonpaged_pool_usage::Csize_t
    pagefile_usage::Csize_t
    peak_pagefile_usage::Csize_t
    private_usage::Csize_t
end

@static if Sys.isapple()
    function _current_rss_mb()::Float64
        try
            # struct rusage_info_v4 (RUSAGE_INFO_V4 = 4): sizeof = 296, offsetof(ri_phys_footprint) = 72
            buf = zeros(UInt8, 296)
            rc = ccall(
                :proc_pid_rusage,
                Cint,
                (Cint, Cint, Ptr{UInt8}),
                Cint(getpid()),
                Cint(4),
                buf,
            )
            if rc == 0
                phys = reinterpret(UInt64, buf)[10]
                if phys > UInt64(0)
                    return Float64(phys) / (1024.0 * 1024.0)
                end
            end
        catch
        end
        return Float64(Sys.maxrss()) / (1024.0 * 1024.0)
    end
elseif Sys.islinux()
    function _current_rss_mb()::Float64
        if isfile("/proc/self/smaps_rollup")
            try
                total_kb = 0
                seen_any = false
                open("/proc/self/smaps_rollup", "r") do io
                    for line in eachline(io)
                        if startswith(line, "Private_Dirty:") ||
                           startswith(line, "Private_Clean:") ||
                           startswith(line, "SwapPss:")
                            parts = split(line)
                            if length(parts) >= 2
                                v = tryparse(Int, parts[2])
                                if v !== nothing
                                    total_kb += v
                                    seen_any = true
                                end
                            end
                        end
                    end
                end
                if seen_any && total_kb > 0
                    return Float64(total_kb) / 1024.0
                end
            catch
            end
        end
        if isfile("/proc/self/statm")
            try
                parts = split(read("/proc/self/statm", String))
                if length(parts) >= 2
                    rss_pages = tryparse(Int64, parts[2])
                    if rss_pages !== nothing && rss_pages > 0
                        ps = ccall(:getpagesize, Cint, ())
                        page_bytes = ps > 0 ? Int64(ps) : Int64(4096)
                        return Float64(rss_pages * page_bytes) / (1024.0 * 1024.0)
                    end
                end
            catch
            end
        end
        return Float64(Sys.maxrss()) / (1024.0 * 1024.0)
    end
elseif Sys.iswindows()
    function _current_rss_mb()::Float64
        try
            hproc = ccall((:GetCurrentProcess, "kernel32"), stdcall, Ptr{Cvoid}, ())
            sz = UInt32(sizeof(_WinProcessMemoryCountersEx))
            pmc = Ref(_WinProcessMemoryCountersEx(
                sz,
                UInt32(0),
                Csize_t(0),
                Csize_t(0),
                Csize_t(0),
                Csize_t(0),
                Csize_t(0),
                Csize_t(0),
                Csize_t(0),
                Csize_t(0),
                Csize_t(0),
            ))
            ok = ccall(
                (:K32GetProcessMemoryInfo, "kernel32"),
                stdcall,
                Int32,
                (Ptr{Cvoid}, Ref{_WinProcessMemoryCountersEx}, UInt32),
                hproc,
                pmc,
                sz,
            )
            if ok != 0
                v = pmc[]
                bytes = v.private_usage > 0 ? v.private_usage : v.working_set_size
                if bytes > 0
                    return Float64(bytes) / (1024.0 * 1024.0)
                end
            end
        catch
        end
        return Float64(Sys.maxrss()) / (1024.0 * 1024.0)
    end
else
    _current_rss_mb()::Float64 = Float64(Sys.maxrss()) / (1024.0 * 1024.0)
end

const _DAEMON_MCP_TOOLS_CACHE = Base.Lockable(
    Dict{Any,Vector{Dict{String,Any}}}(),
    ReentrantLock(),
)

function _mcp_tools_cache_key(mode_sym::Symbol, pmask::UInt16, ops_f)
    norm_ops = if ops_f === nothing
        nothing
    elseif ops_f isa AbstractString
        String(ops_f)
    elseif ops_f isa AbstractVector
        Tuple(String[string(x) for x in ops_f])
    else
        string(ops_f)
    end
    return (mode_sym, pmask, norm_ops)
end

function _cached_mcp_tools(
    mode_sym::Symbol,
    pmask::UInt16,
    ops_f,
)::Vector{Dict{String,Any}}
    key = _mcp_tools_cache_key(mode_sym, pmask, ops_f)
    cached = lock(_DAEMON_MCP_TOOLS_CACHE) do d
        return get(d, key, nothing)
    end
    cached !== nothing && return cached
    tools = build_mcp_tools(; mode = mode_sym, pillar_mask = pmask, ops_filter = ops_f)
    lock(_DAEMON_MCP_TOOLS_CACHE) do d
        if length(d) >= 256
            empty!(d)
        end
        d[key] = tools
    end
    return tools
end

function _spawn_on_interactive(f)
    if Threads.nthreads(:interactive) > 0
        return Threads.@spawn :interactive f()
    end
    return Threads.@spawn f()
end

function _push_pruned!(tasks::Vector{Task}, t::Task)::Nothing
    filter!(!istaskdone, tasks)
    push!(tasks, t)
    return nothing
end

function _write_locked_frame(
    locked_io::Base.Lockable{T,ReentrantLock},
    frame::IPCFrame,
)::Nothing where {T<:IO}
    lock(locked_io) do io
        isopen(io) && write_frame(io, frame)
    end
    return nothing
end

function _json_bytes(obj)::Vector{UInt8}
    return Vector{UInt8}(codeunits(JSON3.write(obj)))
end

const _InflightMap = Base.Lockable{Dict{Tuple{UInt64,UInt32},CancellationToken},ReentrantLock}

function _make_progress_cb(locked_io::Base.Lockable, req_id::UInt32, ptok)::Function
    return (prog, total, msg) -> begin
        payload = Dict{String,Any}(
            "progress" => prog,
            "total" => total,
            "message" => msg === nothing ? "" : string(msg),
        )
        (ptok !== nothing && ptok !== true) && (payload["progressToken"] = ptok)
        try
            _write_locked_frame(locked_io, IPCFrame(MSG_PROGRESS, _json_bytes(payload); req_id = req_id))
        catch
        end
        return nothing
    end
end

function _extract_ipc_req_opts(req::AbstractDict, locked_io::Base.Lockable, req_id::UInt32; rpc_msg = nothing)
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
    has_prog = ptok !== nothing && ptok !== false && !(ptok isa AbstractString && isempty(strip(String(ptok))))
    pcb = has_prog ? _make_progress_cb(locked_io, req_id, ptok) : nothing
    return (agent_id, max_ob, unsafe_heavy, pcb)
end

function _handle_daemon_exec(
    conn_id::UInt64,
    frame::IPCFrame,
    locked_io::Base.Lockable,
    inflight::_InflightMap,
    tok::CancellationToken,
)::Nothing
    key = (conn_id, frame.req_id)
    try
        req = isempty(frame.payload) ? Dict{String,Any}() :
            _dag_materialize(JSON3.read(String(frame.payload)))
        argv_raw = get(req, "argv", Any[])
        argv = String[string(a) for a in argv_raw]
        req_cwd_raw = get(_safe_pwd, req, "cwd")
        req_cwd = (req_cwd_raw isa AbstractString && !isempty(strip(String(req_cwd_raw)))) ? String(req_cwd_raw) : _safe_pwd()
        req_env_raw = get(req, "env", nothing)
        req_env = if req_env_raw isa AbstractDict
            Dict{String,String}(String(k) => String(v) for (k, v) in pairs(req_env_raw))
        else
            Dict{String,String}(String(k) => String(v) for (k, v) in ENV)
        end
        req_root = get(req, "data_root", get(req_env, "FRDC_DATA_ROOT", nothing))
        req_seed = haskey(req, "seed") && req["seed"] !== nothing ? Int64(req["seed"]) : Int64(42)
        stdin_str = get(req, "stdin", nothing)
        stdin_io = stdin_str === nothing ? nothing : IOBuffer(String(stdin_str))
        pillar_raw = get(req, "pillars", nothing)
        pmask = pillar_raw === nothing ? PILLAR_ALL_MASK : parse_pillar_mask(String(pillar_raw))
        req_agent, req_mob, req_unsafe, req_pcb = _extract_ipc_req_opts(req, locked_io, frame.req_id)

        ctx = ExecutionContext(
            request_id = "ipc-" * string(frame.req_id),
            seed = req_seed,
            cwd = req_cwd,
            data_root = req_root === nothing ? nothing : String(req_root),
            env = req_env,
            cancel = tok,
            pillar_mask = pmask,
            agent_id = req_agent === nothing ? _default_agent_id(req_env) : req_agent,
            max_output_bytes = req_mob,
            unsafe_allow_heavy = req_unsafe,
            progress_cb = req_pcb,
        )

        exit_code, output = dispatch(argv; ctx = ctx, stdin_io = stdin_io)
        resp = Dict{String,Any}(
            "exit_code" => exit_code,
            "output" => output,
            "stderr" => take_stderr_string!(ctx),
            "elapsed_ms" => elapsed_ms(ctx),
        )
        _write_locked_frame(
            locked_io,
            IPCFrame(MSG_EXEC_DONE, _json_bytes(resp); req_id = frame.req_id),
        )
    catch ex
        err = map_exception(ex)
        err_ctx = ExecutionContext(; request_id = "ipc-" * string(frame.req_id), cwd = _safe_pwd(), data_root = nothing, env = Dict{String,String}())
        resp = Dict{String,Any}(
            "exit_code" => err.exit_code,
            "output" => render_output(error_envelope("", err, err_ctx), err_ctx),
            "stderr" => err.message,
        )
        _write_locked_frame(
            locked_io,
            IPCFrame(MSG_EXEC_DONE, _json_bytes(resp); req_id = frame.req_id),
        )
    finally
        lock(inflight) do d
            if get(d, key, nothing) === tok
                delete!(d, key)
            end
        end
    end
    return nothing
end

function _handle_daemon_mcp(
    conn_id::UInt64,
    frame::IPCFrame,
    locked_io::Base.Lockable,
    inflight::_InflightMap,
    tok::CancellationToken,
)::Nothing
    key = (conn_id, frame.req_id)
    try
        req = _dag_materialize(JSON3.read(String(frame.payload)))
        mode_sym = Symbol(lowercase(String(get(req, "mode", "all"))))
        pmask = parse_pillar_mask(String(get(req, "pillars", "all")))
        ops_f = get(req, "ops_filter", nothing)
        rpc_msg = get(req, "message", req)

        req_cwd_raw = get(req, "cwd", nothing)
        req_cwd = (req_cwd_raw isa AbstractString && !isempty(strip(String(req_cwd_raw)))) ?
            String(req_cwd_raw) : nothing
        req_env_raw = get(req, "env", nothing)
        req_env = if req_env_raw isa AbstractDict
            Dict{String,String}(String(k) => String(v) for (k, v) in pairs(req_env_raw))
        else
            nothing
        end
        req_root_raw = get(req, "data_root", nothing)
        if req_root_raw === nothing && req_env !== nothing
            req_root_raw = get(req_env, "FRDC_DATA_ROOT", nothing)
        end
        req_root = (req_root_raw isa AbstractString && !isempty(strip(String(req_root_raw)))) ?
            String(req_root_raw) : nothing

        req_agent, req_mob, req_unsafe, req_pcb = _extract_ipc_req_opts(
            req, locked_io, frame.req_id; rpc_msg = rpc_msg,
        )
        tools = _cached_mcp_tools(mode_sym, pmask, ops_f)
        resp_obj = _dispatch_mcp_message(
            rpc_msg, tools, mode_sym, pmask, ops_f, tok;
            cwd = req_cwd, data_root = req_root, env = req_env,
            agent_id = req_agent, max_output_bytes = req_mob,
            unsafe_allow_heavy = req_unsafe, progress_cb = req_pcb,
        )
        payload = resp_obj === nothing ? _json_bytes(Dict{String,Any}("ok" => true)) : _json_bytes(resp_obj)
        _write_locked_frame(
            locked_io,
            IPCFrame(MSG_MCP_RESULT, payload; req_id = frame.req_id),
        )
    catch ex
        err = map_exception(ex)
        resp = Dict{String,Any}(
            "jsonrpc" => "2.0",
            "id" => nothing,
            "error" => Dict{String,Any}(
                "code" => -32000,
                "message" => err.message,
                "data" => error_to_dict(err),
            ),
        )
        _write_locked_frame(
            locked_io,
            IPCFrame(MSG_MCP_RESULT, _json_bytes(resp); req_id = frame.req_id),
        )
    finally
        lock(inflight) do d
            if get(d, key, nothing) === tok
                delete!(d, key)
            end
        end
    end
    return nothing
end

function _serve_daemon_client(
    conn_id::UInt64,
    client,
    server,
    shutdown_flag::Threads.Atomic{Bool},
    shutdown_ev::Base.Event,
    last_activity_ns::Threads.Atomic{UInt64},
    inflight::_InflightMap,
)::Nothing
    locked_io = Base.Lockable(client, ReentrantLock())
    client_tasks = Task[]
    conn_has_work = false
    try
        while isopen(client)
            frame = read_frame(client)
            frame === nothing && break
            last_activity_ns[] = time_ns()

            if frame.msg_type == MSG_PING
                t = _spawn_on_interactive() do
                    payload = Dict{String,Any}(
                        "ok" => true,
                        "pid" => getpid(),
                        "cli_version" => FRDC_VERSION,
                        "rss_mb" => _current_rss_mb(),
                        "scheduler" => scheduler_stats(),
                        "cache" => cache_stats(GLOBAL_CACHE),
                        "compute_dedup" => compute_dedup_stats(GLOBAL_COMPUTE_DEDUP),
                    )
                    _write_locked_frame(
                        locked_io,
                        IPCFrame(MSG_PONG, _json_bytes(payload); req_id = frame.req_id),
                    )
                end
                _push_pruned!(client_tasks, t)
            elseif frame.msg_type == MSG_CANCEL_REQ
                allow_oob_cancel = !conn_has_work
                t = _spawn_on_interactive() do
                    cancelled = false
                    reason = isempty(frame.payload) ? "cancelled" : String(frame.payload)
                    lock(inflight) do d
                        tok = get(d, (conn_id, frame.req_id), nothing)
                        if tok !== nothing
                            cancel!(tok, reason)
                            cancelled = true
                        elseif allow_oob_cancel
                            matched_tok = nothing
                            match_count = 0
                            for ((_, rid), candidate) in pairs(d)
                                if rid == frame.req_id
                                    matched_tok = candidate
                                    match_count += 1
                                end
                            end
                            if match_count == 1 && matched_tok !== nothing
                                cancel!(matched_tok, reason)
                                cancelled = true
                            end
                        end
                    end
                    payload = Dict{String,Any}(
                        "ok" => true,
                        "cancelled" => cancelled,
                        "req_id" => Int(frame.req_id),
                    )
                    _write_locked_frame(
                        locked_io,
                        IPCFrame(MSG_PONG, _json_bytes(payload); req_id = frame.req_id),
                    )
                end
                _push_pruned!(client_tasks, t)
            elseif frame.msg_type == MSG_SHUTDOWN
                t = _spawn_on_interactive() do
                    payload = Dict{String,Any}("ok" => true, "stopping" => true, "pid" => getpid())
                    _write_locked_frame(
                        locked_io,
                        IPCFrame(MSG_PONG, _json_bytes(payload); req_id = frame.req_id),
                    )
                    shutdown_flag[] = true
                    notify(shutdown_ev)
                    isopen(server) && close(server)
                end
                _push_pruned!(client_tasks, t)
                break
            elseif frame.msg_type == MSG_EXEC_REQ
                conn_has_work = true
                tok = CancellationToken()
                key = (conn_id, frame.req_id)
                lock(inflight) do d
                    d[key] = tok
                end
                t = try
                    Threads.@spawn _handle_daemon_exec(conn_id, frame, locked_io, inflight, tok)
                catch
                    lock(inflight) do d
                        get(d, key, nothing) === tok && delete!(d, key)
                    end
                    rethrow()
                end
                _push_pruned!(client_tasks, t)
            elseif frame.msg_type == MSG_MCP_CALL
                conn_has_work = true
                tok = CancellationToken()
                key = (conn_id, frame.req_id)
                lock(inflight) do d
                    d[key] = tok
                end
                t = try
                    Threads.@spawn _handle_daemon_mcp(conn_id, frame, locked_io, inflight, tok)
                catch
                    lock(inflight) do d
                        get(d, key, nothing) === tok && delete!(d, key)
                    end
                    rethrow()
                end
                _push_pruned!(client_tasks, t)
            else
                err_payload = Dict{String,Any}(
                    "ok" => false,
                    "error" => "Unknown FRDIPC message type 0x$(string(frame.msg_type; base=16, pad=2))",
                )
                _write_locked_frame(
                    locked_io,
                    IPCFrame(MSG_PONG, _json_bytes(err_payload); req_id = frame.req_id),
                )
            end
        end
    catch
        # Connection dropped cleanly by peer
    finally
        lock(inflight) do d
            for ((cid, _), tok) in pairs(d)
                if cid == conn_id
                    cancel!(tok, "client_disconnected")
                end
            end
        end
        for t in client_tasks
            try
                wait(t)
            catch
            end
        end
        lock(inflight) do d
            stale = Tuple{UInt64,UInt32}[k for k in keys(d) if k[1] == conn_id]
            for k in stale
                delete!(d, k)
            end
        end
        isopen(client) && close(client)
    end
    return nothing
end

const _DAEMON_BIND_SEQ = Threads.Atomic{UInt64}(UInt64(0))

function _bind_daemon_socket(sock_path::String)
    if Sys.iswindows()
        return (Sockets.listen(sock_path), UInt64(0), nothing)
    end
    sock_dir = dirname(sock_path)
    mkpath(sock_dir)
    seq = Threads.atomic_add!(_DAEMON_BIND_SEQ, UInt64(1))
    cand_name = ".s$(string(getpid() & 0xffff, base = 16))$(string(seq & 0xffff, base = 16))"
    cand_path = joinpath(sock_dir, cand_name)
    if ncodeunits(cand_path) <= 102
        ispath(cand_path) && rm(cand_path; force = true)
        srv = Sockets.listen(cand_path)
        try
            chmod(cand_path, 0o600)
            _atomic_replace(cand_path, sock_path)
        catch
            isopen(srv) && close(srv)
            ispath(cand_path) && rm(cand_path; force = true)
            rethrow()
        end
        inode = ispath(sock_path) ? UInt64(stat(sock_path).inode) : UInt64(0)
        return (srv, inode, cand_path)
    end
    ispath(sock_path) && rm(sock_path; force = true)
    srv = Sockets.listen(sock_path)
    ispath(sock_path) && chmod(sock_path, 0o600)
    inode = ispath(sock_path) ? UInt64(stat(sock_path).inode) : UInt64(0)
    return (srv, inode, nothing)
end

"""
    serve_daemon(; socket=nothing, idle_seconds=1800, soft_rss_mb=1536, hard_rss_mb=2048)

Run the concurrent multi-agent `FRDIPC v2` daemon server. Routes connection I/O and
control frames (`MSG_PING`, `MSG_CANCEL_REQ`, `MSG_SHUTDOWN`) on the `:interactive`
threadpool and compute frames (`MSG_EXEC_REQ`, `MSG_MCP_CALL`) on `:default`, with
two-stage RSS watchdog eviction/recycling and idle TTL shutdown.
"""
function serve_daemon(;
    socket::Union{Nothing,AbstractString} = nothing,
    idle_seconds::Int = 1800,
    soft_rss_mb::Int = 1536,
    hard_rss_mb::Int = 2048,
)::Nothing
    sock_path = daemon_socket_path(; socket = socket)
    _guard_daemon_socket_available(sock_path)
    server, listen_inode, staged_bind = _bind_daemon_socket(sock_path)

    shutdown_flag = Threads.Atomic{Bool}(false)
    shutdown_ev = Base.Event()
    last_activity_ns = Threads.Atomic{UInt64}(time_ns())
    inflight = Base.Lockable(Dict{Tuple{UInt64,UInt32},CancellationToken}(), ReentrantLock())
    client_handlers = Task[]
    conn_counter = UInt64(0)

    watchdog = _spawn_on_interactive() do
        poll_s = clamp(Float64(idle_seconds) / 4.0, 0.25, 5.0)
        wake_ev = Base.Event(true)
        shutdown_relay = _spawn_on_interactive() do
            wait(shutdown_ev)
            notify(wake_ev)
        end
        try
            while !shutdown_flag[] && isopen(server)
                timer = Timer(_ -> notify(wake_ev), poll_s)
                try
                    if !shutdown_flag[]
                        wait(wake_ev)
                    end
                finally
                    close(timer)
                end
                shutdown_flag[] && break
                rss = _current_rss_mb()
                if rss >= Float64(soft_rss_mb)
                    cache_evict_to!(GLOBAL_CACHE, 64 * 1024 * 1024)
                    compute_dedup_clear!(GLOBAL_COMPUTE_DEDUP)
                    GC.gc(false)
                    if _current_rss_mb() >= Float64(hard_rss_mb)
                        GC.gc(true)
                        if _current_rss_mb() >= Float64(hard_rss_mb)
                            shutdown_flag[] = true
                            notify(shutdown_ev)
                            isopen(server) && close(server)
                            break
                        end
                    end
                end
                idle_s = Float64(time_ns() - last_activity_ns[]) / 1.0e9
                if idle_seconds > 0 && idle_s >= Float64(idle_seconds)
                    st = scheduler_stats()
                    if st["active_compute"] == 0
                        shutdown_flag[] = true
                        notify(shutdown_ev)
                        isopen(server) && close(server)
                        break
                    end
                end
            end
        finally
            notify(shutdown_ev)
            try
                wait(shutdown_relay)
            catch
            end
        end
    end

    try
        while !shutdown_flag[] && isopen(server)
            local client
            try
                client = Sockets.accept(server)
            catch
                if shutdown_flag[] || !isopen(server)
                    break
                end
                continue
            end
            conn_counter += UInt64(1)
            cid = conn_counter
            t = _spawn_on_interactive() do
                _serve_daemon_client(
                    cid,
                    client,
                    server,
                    shutdown_flag,
                    shutdown_ev,
                    last_activity_ns,
                    inflight,
                )
            end
            _push_pruned!(client_handlers, t)
        end
    finally
        shutdown_flag[] = true
        notify(shutdown_ev)
        isopen(server) && close(server)
        for t in client_handlers
            try
                wait(t)
            catch
            end
        end
        try
            wait(watchdog)
        catch
        end
        if staged_bind !== nothing && ispath(staged_bind)
            try
                rm(staged_bind; force = true)
            catch
            end
        end
        if !Sys.iswindows() && ispath(sock_path) && listen_inode != UInt64(0)
            try
                if UInt64(stat(sock_path).inode) == listen_inode
                    rm(sock_path; force = true)
                end
            catch
            end
        end
    end
    return nothing
end

"""
    daemon_request(sock_path, msg_type, payload=UInt8[]; flags=0x0000, req_id=1) -> IPCFrame

Send one `FRDIPC v2` request frame to the daemon socket at `sock_path` and return
its response frame.
"""
function daemon_request(
    sock_path::AbstractString,
    msg_type::UInt8,
    payload::AbstractVector{UInt8} = UInt8[];
    flags::UInt16 = UInt16(0),
    req_id::UInt32 = UInt32(1),
)::IPCFrame
    local conn
    try
        conn = Sockets.connect(String(sock_path))
    catch ex
        throw(FrdcError(
            "env/daemon-unavailable",
            "Could not connect to daemon at '$(sock_path)': " * sprint(showerror, ex);
            exit_code = 6,
            retryable = true,
            fix_hint = "Start the daemon via 'frdc daemon start' or pass --no-daemon.",
        ))
    end
    try
        write_frame(conn, IPCFrame(msg_type, Vector{UInt8}(payload); flags = flags, req_id = req_id))
        reply = read_frame(conn)
        if reply === nothing
            throw(FrdcError(
                "env/daemon-eof",
                "Daemon closed connection before sending a response.";
                exit_code = 6,
                retryable = true,
            ))
        end
        return reply
    finally
        isopen(conn) && close(conn)
    end
end

"""
    daemon_ping(sock_path=daemon_socket_path()) -> Dict{String,Any}

Ping a running daemon and return its telemetry snapshot.
"""
function daemon_ping(sock_path::AbstractString = daemon_socket_path())::Dict{String,Any}
    reply = daemon_request(sock_path, MSG_PING, _json_bytes(Dict{String,Any}()))
    return _dag_materialize(JSON3.read(String(reply.payload)))
end

"""
    daemon_stop(sock_path=daemon_socket_path()) -> Dict{String,Any}

Request graceful shutdown of the daemon listening on `sock_path`.
"""
function daemon_stop(sock_path::AbstractString = daemon_socket_path())::Dict{String,Any}
    reply = daemon_request(sock_path, MSG_SHUTDOWN, _json_bytes(Dict{String,Any}()))
    return _dag_materialize(JSON3.read(String(reply.payload)))
end
