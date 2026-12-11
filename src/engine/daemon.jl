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

function _current_rss_mb()::Float64
    return Float64(Sys.maxrss()) / (1024.0 * 1024.0)
end

function _spawn_on_interactive(f)
    if Threads.nthreads(:interactive) > 0
        return Threads.@spawn :interactive f()
    end
    return Threads.@spawn f()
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

function _handle_daemon_exec(
    frame::IPCFrame,
    locked_io::Base.Lockable,
    inflight::Base.Lockable{Dict{UInt32,CancellationToken},ReentrantLock},
)::Nothing
    tok = CancellationToken()
    lock(inflight) do d
        d[frame.req_id] = tok
    end
    try
        req = isempty(frame.payload) ? Dict{String,Any}() :
            _dag_materialize(JSON3.read(String(frame.payload)))
        argv_raw = get(req, "argv", Any[])
        argv = String[string(a) for a in argv_raw]
        req_cwd = String(get(req, "cwd", pwd()))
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

        ctx = ExecutionContext(
            request_id = "ipc-" * string(frame.req_id),
            seed = req_seed,
            cwd = req_cwd,
            data_root = req_root === nothing ? nothing : String(req_root),
            env = req_env,
            cancel = tok,
            pillar_mask = pmask,
        )

        exit_code, output = with_compute_slot() do
            dispatch(argv; ctx = ctx, stdin_io = stdin_io)
        end
        resp = Dict{String,Any}(
            "exit_code" => exit_code,
            "output" => output,
            "stderr" => String(take!(ctx.stderr_io)),
            "elapsed_ms" => elapsed_ms(ctx),
        )
        _write_locked_frame(
            locked_io,
            IPCFrame(MSG_EXEC_DONE, _json_bytes(resp); req_id = frame.req_id),
        )
    catch ex
        err = map_exception(ex)
        resp = Dict{String,Any}(
            "exit_code" => err.exit_code,
            "output" => JSON3.write(Dict{String,Any}("error" => error_to_dict(err))),
            "stderr" => err.message,
        )
        _write_locked_frame(
            locked_io,
            IPCFrame(MSG_EXEC_DONE, _json_bytes(resp); req_id = frame.req_id),
        )
    finally
        lock(inflight) do d
            delete!(d, frame.req_id)
        end
    end
    return nothing
end

function _handle_daemon_mcp(
    frame::IPCFrame,
    locked_io::Base.Lockable,
    inflight::Base.Lockable{Dict{UInt32,CancellationToken},ReentrantLock},
)::Nothing
    tok = CancellationToken()
    lock(inflight) do d
        d[frame.req_id] = tok
    end
    try
        req = _dag_materialize(JSON3.read(String(frame.payload)))
        mode_sym = Symbol(lowercase(String(get(req, "mode", "all"))))
        pmask = parse_pillar_mask(String(get(req, "pillars", "all")))
        ops_f = get(req, "ops_filter", nothing)
        rpc_msg = get(req, "message", req)
        tools = build_mcp_tools(; mode = mode_sym, pillar_mask = pmask, ops_filter = ops_f)
        resp_obj = with_compute_slot() do
            _dispatch_mcp_message(rpc_msg, tools, mode_sym, pmask, ops_f, tok)
        end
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
            delete!(d, frame.req_id)
        end
    end
    return nothing
end

function _serve_daemon_client(
    client,
    server,
    shutdown_flag::Threads.Atomic{Bool},
    last_activity_ns::Threads.Atomic{UInt64},
    inflight::Base.Lockable{Dict{UInt32,CancellationToken},ReentrantLock},
)::Nothing
    locked_io = Base.Lockable(client, ReentrantLock())
    client_tasks = Task[]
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
                    )
                    _write_locked_frame(
                        locked_io,
                        IPCFrame(MSG_PONG, _json_bytes(payload); req_id = frame.req_id),
                    )
                end
                push!(client_tasks, t)
            elseif frame.msg_type == MSG_CANCEL_REQ
                t = _spawn_on_interactive() do
                    cancelled = false
                    reason = isempty(frame.payload) ? "cancelled" : String(frame.payload)
                    lock(inflight) do d
                        tok = get(d, frame.req_id, nothing)
                        if tok !== nothing
                            cancel!(tok, reason)
                            cancelled = true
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
                push!(client_tasks, t)
            elseif frame.msg_type == MSG_SHUTDOWN
                t = _spawn_on_interactive() do
                    payload = Dict{String,Any}("ok" => true, "stopping" => true, "pid" => getpid())
                    _write_locked_frame(
                        locked_io,
                        IPCFrame(MSG_PONG, _json_bytes(payload); req_id = frame.req_id),
                    )
                    shutdown_flag[] = true
                    isopen(server) && close(server)
                end
                push!(client_tasks, t)
                break
            elseif frame.msg_type == MSG_EXEC_REQ
                t = Threads.@spawn _handle_daemon_exec(frame, locked_io, inflight)
                push!(client_tasks, t)
            elseif frame.msg_type == MSG_MCP_CALL
                t = Threads.@spawn _handle_daemon_mcp(frame, locked_io, inflight)
                push!(client_tasks, t)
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
        for t in client_tasks
            try
                wait(t)
            catch
            end
        end
        isopen(client) && close(client)
    end
    return nothing
end

"""
    serve_daemon(; socket=nothing, idle_seconds=1800, soft_rss_mb=1536, hard_rss_mb=2048)

Run the concurrent multi-agent `FRDIPC v2` daemon server. Routes control frames
(`MSG_PING`, `MSG_CANCEL_REQ`, `MSG_SHUTDOWN`) on the `:interactive` threadpool and
compute frames (`MSG_EXEC_REQ`, `MSG_MCP_CALL`) on `:default` under `with_compute_slot`,
with two-stage RSS watchdog eviction/recycling and idle TTL shutdown.
"""
function serve_daemon(;
    socket::Union{Nothing,AbstractString} = nothing,
    idle_seconds::Int = 1800,
    soft_rss_mb::Int = 1536,
    hard_rss_mb::Int = 2048,
)::Nothing
    sock_path = daemon_socket_path(; socket = socket)
    if !Sys.iswindows()
        mkpath(dirname(sock_path))
        if ispath(sock_path)
            rm(sock_path; force = true)
        end
    end

    server = Sockets.listen(sock_path)
    if !Sys.iswindows() && ispath(sock_path)
        chmod(sock_path, 0o600)
    end

    shutdown_flag = Threads.Atomic{Bool}(false)
    last_activity_ns = Threads.Atomic{UInt64}(time_ns())
    inflight = Base.Lockable(Dict{UInt32,CancellationToken}(), ReentrantLock())
    client_handlers = Task[]

    watchdog = _spawn_on_interactive() do
        poll_s = clamp(Float64(idle_seconds) / 4.0, 0.25, 5.0)
        while !shutdown_flag[] && isopen(server)
            sleep(poll_s)
            shutdown_flag[] && break
            rss = _current_rss_mb()
            if rss >= Float64(soft_rss_mb)
                cache_evict_to!(GLOBAL_CACHE, 64 * 1024 * 1024)
                GC.gc(false)
                if _current_rss_mb() >= Float64(hard_rss_mb)
                    GC.gc(true)
                    if _current_rss_mb() >= Float64(hard_rss_mb)
                        shutdown_flag[] = true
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
                    isopen(server) && close(server)
                    break
                end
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
            t = Threads.@spawn _serve_daemon_client(
                client,
                server,
                shutdown_flag,
                last_activity_ns,
                inflight,
            )
            push!(client_handlers, t)
        end
    finally
        shutdown_flag[] = true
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
        if !Sys.iswindows() && ispath(sock_path)
            rm(sock_path; force = true)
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
