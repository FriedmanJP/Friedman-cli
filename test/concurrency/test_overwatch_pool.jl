# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Sockets
using JSON3
using MacroEconometricModels
using Friedman

_ow_repo_root()::String = normpath(joinpath(@__DIR__, "..", ".."))
_ow_json_bytes(obj)::Vector{UInt8} = Vector{UInt8}(codeunits(JSON3.write(obj)))

function _ow_find_compiler()::Union{Nothing,String}
    (Sys.isapple() && isfile("/usr/bin/cc")) && return "/usr/bin/cc"
    for cand in ("cc", "gcc", "clang")
        found = Sys.which(cand)
        found !== nothing && return found
    end
    return nothing
end

function _ow_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    Sys.iswindows() && return ("\\\\.\\pipe\\frdc-ow-$(getpid())-$(tag)-$(time_ns())", nothing)
    cand = joinpath(String(dir), "$(tag).sock")
    ncodeunits(cand) <= 90 && return (cand, nothing)
    sd = mktempdir("/tmp")
    return (joinpath(sd, "$(tag).sock"), sd)
end

function _ow_wait_until(pred::Function; timeout_s::Float64 = 10.0, step_s::Float64 = 0.01)::Bool
    deadline = time() + timeout_s
    while time() < deadline
        pred() && return true
        yield()
        sleep(step_s)
    end
    return pred()
end

function _ow_run_cmd(
    exe::AbstractString, args::Vector{String};
    env_pairs::Vector{Pair{String,String}} = Pair{String,String}[],
    stdin_str::Union{Nothing,String} = nothing,
)
    out_buf, err_buf = IOBuffer(), IOBuffer()
    base_cmd = Cmd(vcat(String[String(exe)], args))
    cmd = isempty(env_pairs) ? base_cmd : addenv(base_cmd, env_pairs...)
    t0 = time_ns()
    proc = stdin_str === nothing ?
        run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = out_buf, stderr = err_buf)) :
        run(pipeline(ignorestatus(cmd); stdin = IOBuffer(stdin_str), stdout = out_buf, stderr = err_buf))
    return (exit_code = Int(proc.exitcode), termsignal = Int(proc.termsignal), stdout = String(take!(out_buf)), stderr = String(take!(err_buf)), elapsed_ms = Float64(time_ns() - t0) / 1.0e6)
end

function _ow_build_wrapper(repo_root::String, out_dir::String)
    script = joinpath(repo_root, "tools", "build_thin_wrapper.jl")
    jl_exe = Base.julia_cmd().exec[1]
    cmd = `$(jl_exe) --startup-file=no --project=$(repo_root) $(script) --output-dir $(out_dir) --strict`
    out_buf, err_buf = IOBuffer(), IOBuffer()
    proc = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = out_buf, stderr = err_buf))
    return (exit_code = Int(proc.exitcode), termsignal = Int(proc.termsignal), stdout = String(take!(out_buf)), stderr = String(take!(err_buf)))
end

function _ow_send_v3!(io::IO, msg_type::UInt8, payload; flags::UInt16 = UInt16(0), stream_id::UInt64 = UInt64(1), deadline_ms::UInt32 = UInt32(0))::Nothing
    Friedman.write_frame(io, Friedman.IPCFrame(msg_type, payload; flags = flags, version = Friedman.FRDIPC_VERSION_3, stream_id = stream_id, deadline_ms = deadline_ms))
    return nothing
end

function _ow_v3_roundtrip(sock_path::AbstractString, msg_type::UInt8, payload; flags::UInt16 = UInt16(0), stream_id::UInt64 = UInt64(1))::Friedman.IPCFrame
    conn = Sockets.connect(String(sock_path))
    try
        _ow_send_v3!(conn, msg_type, payload; flags = flags, stream_id = stream_id)
        rx = Friedman.read_frame(conn)
        rx === nothing && throw(ErrorException("EOF waiting for FRDIPC v3 reply"))
        return rx
    finally
        isopen(conn) && close(conn)
    end
end

function _ow_wait_hello(sock_path::AbstractString; timeout_s::Float64 = 15.0)
    deadline, last_err = time() + timeout_s, nothing
    while time() < deadline
        try
            fr = _ow_v3_roundtrip(sock_path, Friedman.MSG_HELLO, _ow_json_bytes(Dict{String,Any}("client" => "test-overwatch", "protocol_version" => 3)); stream_id = (UInt64(0x1) << 32) | UInt64(1))
            return (frame = fr, body = JSON3.read(String(copy(fr.payload))))
        catch ex
            last_err = ex; sleep(0.05)
        end
    end
    throw(ErrorException("Overwatch at '$(sock_path)' did not answer MSG_HELLO within $(timeout_s)s: $(last_err)"))
end

function _ow_extract_worker_pids(ping::AbstractDict; ready_only::Bool = false)::Vector{Int}
    pids = Int[]
    ws = get(ping, "workers", Any[])
    ws isa AbstractVector || return pids
    for w in ws
        w isa AbstractDict || continue
        p = Int(get(w, "pid", 0))
        p > 0 || continue
        if ready_only
            rss = Float64(get(w, "rss_mb", 0.0))
            st = lowercase(string(get(w, "state", "")))
            (rss > 10.0 && st == "ready") || continue
        end
        push!(pids, p)
    end
    return pids
end

function _ow_wait_pool_ready(sock_path::AbstractString; timeout_s::Float64 = 90.0)::Union{Nothing,Dict{String,Any}}
    deadline = time() + timeout_s
    while time() < deadline
        p = try Friedman.daemon_ping(sock_path) catch; nothing end
        (p !== nothing && get(p, "overwatch", false) === true && !isempty(_ow_extract_worker_pids(p; ready_only = true))) && return p
        sleep(0.2)
    end
    return nothing
end

function _ow_wait_recovery(ow_proc, sock_path::AbstractString, victim_pid::Int; timeout_s::Float64 = 35.0)::Bool
    deadline = time() + timeout_s
    while time() < deadline
        process_running(ow_proc) || return false
        p = try Friedman.daemon_ping(sock_path) catch; nothing end
        if p !== nothing && get(p, "overwatch", false) === true
            cur_all = _ow_extract_worker_pids(p)
            cur_ready = _ow_extract_worker_pids(p; ready_only = true)
            (!(victim_pid in cur_all) && !isempty(cur_ready)) && return true
        end
        sleep(0.2)
    end
    return false
end

@static if !Sys.iswindows()
    _ow_sigkill_pid(pid::Int)::Bool = pid > 1 && ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(9)) == Cint(0)
    _ow_pid_alive(pid::Int)::Bool = pid > 1 && ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(0)) == Cint(0)
else
    _ow_sigkill_pid(pid::Int)::Bool = false
    _ow_pid_alive(pid::Int)::Bool = false
end

_ow_wait_pids_gone(pids::Vector{Int}; timeout_s::Float64 = 5.0)::Bool =
    _ow_wait_until(() -> all(p -> !_ow_pid_alive(p), pids); timeout_s = timeout_s, step_s = 0.05)

_ow_spawn_worker(sock_path::String)::Task = Threads.@spawn Friedman.serve_worker(; pipe_path = sock_path)
_ow_spawn_cli(exe::String, args::Vector{String}, env_pairs::Vector{Pair{String,String}})::Task =
    Threads.@spawn _ow_run_cmd(exe, args; env_pairs = env_pairs)

function _ow_has_opaque_cell(env::AbstractDict)::Bool
    for t in env["tables"]
        cols = get(t, "columns", nothing)
        cols isa AbstractDict || continue
        for vec in values(cols)
            vec isa AbstractVector || continue
            for cell in vec
                cell isa AbstractString || continue
                (occursin("Dict(", cell) || occursin("Vector{Any}(", cell)) && return true
            end
        end
    end
    return false
end

function _ow_with_probe_ops(f::Function)
    solo_id, cancel_id = "core.ow-solo-probe", "core.ow-cancel-probe"
    started_ch = Channel{Bool}(8)
    solo_spec = Friedman.OpSpec(
        solo_id, (params, ctx) -> (in_parallel = Bool[MacroEconometricModels._IN_PARALLEL_REGION[]],);
        pillar = :core, summary = "Test probe reporting _IN_PARALLEL_REGION state.", pure_compute = false,
    )
    cancel_spec = Friedman.OpSpec(
        cancel_id,
        (params, ctx) -> begin
            put!(started_ch, true)
            deadline = time() + 5.0
            while time() < deadline
                Friedman.check_cancelled!(ctx.cancel)
                sleep(0.01)
            end
            return (completed = Bool[true],)
        end;
        pillar = :core, summary = "Test probe for cooperative cancellation.", pure_compute = false,
    )
    Friedman.get_op(solo_id) === nothing && Friedman.register_op!(solo_spec)
    Friedman.get_op(cancel_id) === nothing && Friedman.register_op!(cancel_spec)
    try
        return f(started_ch)
    finally
        lock(Friedman._REGISTRY) do reg
            delete!(reg, solo_id)
            delete!(reg, cancel_id)
        end
        close(started_ch)
    end
end

@testset "Concurrency: Overwatch Pool, FRDIPC v3 & Pooled Worker Runtime" begin
    @testset "1. FRDIPC v3 Dual-Version Framing" begin
        @test Friedman.FRDIPC_VERSION === UInt8(2) && Friedman.FRDIPC_HEADER_SIZE === 16
        @test Friedman.FRDIPC_VERSION_3 === UInt8(3) && Friedman.FRDIPC_HEADER_V3_SIZE === 24

        all_opcodes = (
            (Friedman.MSG_PING, 0x01), (Friedman.MSG_PONG, 0x02), (Friedman.MSG_EXEC_REQ, 0x03),
            (Friedman.MSG_EXEC_DONE, 0x04), (Friedman.MSG_CANCEL_REQ, 0x05), (Friedman.MSG_MCP_CALL, 0x06),
            (Friedman.MSG_MCP_RESULT, 0x07), (Friedman.MSG_SHUTDOWN, 0x08), (Friedman.MSG_HELLO, 0x09),
            (Friedman.MSG_HELLO_ACK, 0x0A), (Friedman.MSG_JOB_ACCEPTED, 0x0B), (Friedman.MSG_JOB_QUERY, 0x0C),
            (Friedman.MSG_JOB_STATE, 0x0D), (Friedman.MSG_PROGRESS, 0x0E), (Friedman.MSG_REJECTED, 0x0F),
            (Friedman.MSG_WORKER_HELLO, 0x10), (Friedman.MSG_WORKER_HEARTBEAT, 0x11), (Friedman.MSG_WORKER_CONTROL, 0x12),
        )
        for (actual, expected) in all_opcodes
            @test actual === UInt8(expected)
        end

        @test Friedman.FLAG_ASYNC_ALLOWED === UInt16(0x0001) && Friedman.FLAG_DETACHED === UInt16(0x0002)
        @test Friedman.FLAG_STREAM_PROGRESS === UInt16(0x0004) && Friedman.FLAG_LANE_MASK === UInt16(0x0030)
        @test Friedman.FLAG_PRIO_MASK === UInt16(0x00C0) && Friedman.FLAG_NO_COALESCE === UInt16(0x0100)
        @test Friedman.FLAG_INTERNAL_WORKER === UInt16(0x0200) && Friedman.FLAG_SOLO_PARALLEL === UInt16(0x0400)

        # v2 16-byte round-trip (positional 4-arg constructor compatibility)
        v2_pos = Friedman.IPCFrame(Friedman.MSG_PING, UInt16(0x0005), UInt32(77), UInt8[0x7b, 0x7d])
        @test v2_pos.version === Friedman.FRDIPC_VERSION && v2_pos.stream_id === UInt64(77) && v2_pos.deadline_ms === UInt32(0)

        v2_buf = IOBuffer()
        Friedman.write_frame(v2_buf, v2_pos)
        raw_v2 = take!(copy(v2_buf))
        @test length(raw_v2) == 18 && raw_v2[5] == UInt8(2)

        # v3 24-byte round-trip across all opcodes 0x01..0x12 with 64-bit stream_id > typemax(UInt32)
        v3_buf = IOBuffer()
        base_sid = (UInt64(0x12345678) << 32) | UInt64(0x9abcdef0)
        v3_flags = Friedman.FLAG_SOLO_PARALLEL | Friedman.FLAG_STREAM_PROGRESS | Friedman.FLAG_INTERNAL_WORKER
        for (idx, (op, _)) in enumerate(all_opcodes)
            sid = base_sid + UInt64(idx)
            tx = Friedman.IPCFrame(op, "{\"idx\":$(idx)}"; flags = v3_flags, version = Friedman.FRDIPC_VERSION_3, stream_id = sid, deadline_ms = UInt32(1000 * idx))
            p0 = position(v3_buf)
            Friedman.write_frame(v3_buf, tx)
            @test position(v3_buf) - p0 == 24 + length(tx.payload)
        end
        Friedman.write_frame(v3_buf, v2_pos)
        seekstart(v3_buf)
        for (idx, (op, _)) in enumerate(all_opcodes)
            rx = Friedman.read_frame(v3_buf)
            sid = base_sid + UInt64(idx)
            @test rx !== nothing && rx.version === Friedman.FRDIPC_VERSION_3 && rx.msg_type === op && rx.flags === v3_flags
            @test rx.stream_id === sid && rx.req_id === UInt32(sid & UInt64(0xffffffff)) && rx.deadline_ms === UInt32(1000 * idx)
            @test String(copy(rx.payload)) == "{\"idx\":$(idx)}"
        end
        rx_v2 = Friedman.read_frame(v3_buf)
        @test rx_v2 !== nothing && rx_v2.version === Friedman.FRDIPC_VERSION && rx_v2.req_id === UInt32(77)
        @test Friedman.read_frame(v3_buf) === nothing

        # Bad version and truncated v3 header rejections
        for bad_ver in (UInt8(1), UInt8(4), UInt8(99))
            bad_hdr = copy(raw_v2[1:16])
            bad_hdr[5] = bad_ver
            err = try Friedman.read_frame(IOBuffer(bad_hdr)); nothing catch ex; ex end
            @test err isa Friedman.FrdcError && err.code == "env/ipc-bad-version" && err.exit_code == 6
        end
        trunc_v3 = IOBuffer()
        _ow_send_v3!(trunc_v3, Friedman.MSG_HELLO, "{}"; stream_id = base_sid)
        err_tr = try Friedman.read_frame(IOBuffer(take!(trunc_v3)[1:20])); nothing catch ex; ex end
        @test err_tr isa Friedman.FrdcError && err_tr.code == "env/ipc-truncated" && err_tr.exit_code == 6

        # SOLO_PARALLEL slot propagation & OpSpec cost metadata checks
        @test Friedman.with_compute_slot(() -> MacroEconometricModels._IN_PARALLEL_REGION[]; solo_parallel = true) === false
        @test Friedman.with_compute_slot(() -> MacroEconometricModels._IN_PARALLEL_REGION[]; solo_parallel = false) === true
        @test Base.ScopedValues.@with(Friedman._SOLO_PARALLEL_HINT => false, Friedman.with_compute_slot(() -> MacroEconometricModels._IN_PARALLEL_REGION[])) === true
        @test Base.ScopedValues.@with(Friedman._SOLO_PARALLEL_HINT => true, Friedman.with_compute_slot(() -> MacroEconometricModels._IN_PARALLEL_REGION[])) === false
        var_spec = Friedman.get_op("estimate.multivariate.var")
        @test var_spec !== nothing && var_spec.cost_class in (:fast, :standard, :heavy) && var_spec.base_mem_mb > 0 && var_spec.pure_compute === true
    end

    @testset "2. Julia serve_worker Protocol & EOF Self-Exit" begin
        err_np = try Friedman.serve_worker(; pipe_path = ""); nothing catch ex; ex end
        @test err_np isa Friedman.FrdcError && err_np.code == "env/worker-no-pipe" && err_np.exit_code == 6

        mktempdir() do dir
            _ow_with_probe_ops() do started_ch
                sock1, extra1 = _ow_short_socket(dir, "w1")
                srv1 = Sockets.listen(sock1)
                worker1 = _ow_spawn_worker(sock1)
                broker1 = nothing
                try
                    broker1 = Sockets.accept(srv1)
                    hello = Friedman.read_frame(broker1)
                    @test hello !== nothing && hello.version === Friedman.FRDIPC_VERSION_3 && hello.msg_type === Friedman.MSG_WORKER_HELLO
                    @test (hello.flags & Friedman.FLAG_INTERNAL_WORKER) != UInt16(0)
                    hobj = JSON3.read(String(copy(hello.payload)))
                    @test Int(hobj["pid"]) == getpid() && Int(hobj["default_threads"]) == Threads.nthreads(:default)
                    @test Int(hobj["interactive_threads"]) == Threads.nthreads(:interactive) && Int(hobj["blas_threads"]) >= 1
                    @test Float64(hobj["rss_mb"]) > 0.0 && String(hobj["frdc_version"]) == Friedman.FRDC_VERSION

                    # Heartbeat over 64-bit stream_id
                    hb_sid = (UInt64(0x2) << 32) | UInt64(11)
                    _ow_send_v3!(broker1, Friedman.MSG_WORKER_HEARTBEAT, "{}"; stream_id = hb_sid)
                    hb = Friedman.read_frame(broker1)
                    @test hb !== nothing && hb.version === Friedman.FRDIPC_VERSION_3 && hb.msg_type === Friedman.MSG_WORKER_HEARTBEAT && hb.stream_id === hb_sid
                    hb_body = JSON3.read(String(copy(hb.payload)))
                    @test hb_body["ok"] === true && Int(hb_body["pid"]) == getpid() && Float64(hb_body["rss_mb"]) > 0.0
                    @test haskey(hb_body, :scheduler) && haskey(hb_body, :cache)

                    # MSG_EXEC_REQ with FLAG_SOLO_PARALLEL set vs unset
                    req_solo = _ow_json_bytes(Dict{String,Any}("argv" => String["core", "ow-solo-probe"], "cwd" => dir, "data_root" => dir))
                    sid_solo = (UInt64(0x3) << 32) | UInt64(21)
                    _ow_send_v3!(broker1, Friedman.MSG_EXEC_REQ, req_solo; flags = Friedman.FLAG_SOLO_PARALLEL, stream_id = sid_solo)
                    r_solo = Friedman.read_frame(broker1)
                    @test r_solo !== nothing && r_solo.version === Friedman.FRDIPC_VERSION_3 && r_solo.msg_type === Friedman.MSG_EXEC_DONE && r_solo.stream_id === sid_solo
                    d_solo = JSON3.read(String(copy(r_solo.payload)))
                    @test Int(d_solo["exit_code"]) == 0 && Bool(assert_envelope_v2(String(d_solo["output"]))["tables"][1]["columns"]["in_parallel"][1]) === false

                    sid_shared = (UInt64(0x3) << 32) | UInt64(22)
                    _ow_send_v3!(broker1, Friedman.MSG_EXEC_REQ, req_solo; flags = UInt16(0), stream_id = sid_shared)
                    r_shared = Friedman.read_frame(broker1)
                    @test r_shared !== nothing && r_shared.msg_type === Friedman.MSG_EXEC_DONE && r_shared.stream_id === sid_shared
                    d_shared = JSON3.read(String(copy(r_shared.payload)))
                    @test Int(d_shared["exit_code"]) == 0 && Bool(assert_envelope_v2(String(d_shared["output"]))["tables"][1]["columns"]["in_parallel"][1]) === true

                    # Artifact affinity attachment in MSG_EXEC_DONE
                    saved_path = joinpath(dir, "denmark_w.jld2")
                    sid_save = (UInt64(0x4) << 32) | UInt64(31)
                    req_save = _ow_json_bytes(Dict{String,Any}("argv" => String["data", "example", "--dataset", "denmark", "--save", saved_path], "cwd" => dir, "data_root" => dir))
                    _ow_send_v3!(broker1, Friedman.MSG_EXEC_REQ, req_save; flags = Friedman.FLAG_SOLO_PARALLEL, stream_id = sid_save)
                    r_save = Friedman.read_frame(broker1)
                    @test r_save !== nothing && r_save.msg_type === Friedman.MSG_EXEC_DONE && r_save.stream_id === sid_save
                    d_save = JSON3.read(String(copy(r_save.payload)))
                    @test Int(d_save["exit_code"]) == 0 && isfile(saved_path) && any(p -> realpath(String(p)) == realpath(saved_path), d_save["artifacts"])

                    # Cancellation by 64-bit stream_id
                    sid_can = (UInt64(0x9) << 32) | UInt64(777)
                    req_can = _ow_json_bytes(Dict{String,Any}("argv" => String["core", "ow-cancel-probe"], "cwd" => dir, "data_root" => dir))
                    _ow_send_v3!(broker1, Friedman.MSG_EXEC_REQ, req_can; stream_id = sid_can)
                    @test _ow_wait_until(() -> isready(started_ch); timeout_s = 10.0)
                    isready(started_ch) && take!(started_ch)
                    _ow_send_v3!(broker1, Friedman.MSG_CANCEL_REQ, "user_cancel"; stream_id = sid_can)
                    f_a, f_b = Friedman.read_frame(broker1), Friedman.read_frame(broker1)
                    @test f_a !== nothing && f_b !== nothing
                    by_type = Dict{UInt8,Friedman.IPCFrame}(f_a.msg_type => f_a, f_b.msg_type => f_b)
                    @test haskey(by_type, Friedman.MSG_PONG) && haskey(by_type, Friedman.MSG_EXEC_DONE)
                    c_ack = JSON3.read(String(copy(by_type[Friedman.MSG_PONG].payload)))
                    @test c_ack["ok"] === true && c_ack["cancelled"] === true && by_type[Friedman.MSG_PONG].stream_id === sid_can
                    @test Int(JSON3.read(String(copy(by_type[Friedman.MSG_EXEC_DONE].payload)))["exit_code"]) != 0

                    # trim_cache & drain control frames
                    Friedman.cache_put!(Friedman.GLOBAL_CACHE, "ow-trim-test-key", ones(Float64, 512))
                    @test Int(Friedman.cache_stats(Friedman.GLOBAL_CACHE)["total_bytes"]) > 0
                    sid_trim = (UInt64(0x5) << 32) | UInt64(41)
                    _ow_send_v3!(broker1, Friedman.MSG_WORKER_CONTROL, _ow_json_bytes(Dict{String,Any}("action" => "trim_cache", "target_mb" => 0, "gc" => "incremental")); stream_id = sid_trim)
                    r_trim = Friedman.read_frame(broker1)
                    @test r_trim !== nothing && r_trim.msg_type === Friedman.MSG_WORKER_CONTROL && r_trim.stream_id === sid_trim
                    t_body = JSON3.read(String(copy(r_trim.payload)))
                    @test t_body["ok"] === true && String(t_body["action"]) == "trim_cache" && Float64(t_body["rss_mb"]) > 0.0
                    @test Int(Friedman.cache_stats(Friedman.GLOBAL_CACHE)["total_bytes"]) == 0

                    sid_drain = (UInt64(0x5) << 32) | UInt64(42)
                    _ow_send_v3!(broker1, Friedman.MSG_WORKER_CONTROL, _ow_json_bytes(Dict{String,Any}("action" => "drain")); stream_id = sid_drain)
                    r_drain = Friedman.read_frame(broker1)
                    @test r_drain !== nothing && r_drain.msg_type === Friedman.MSG_WORKER_CONTROL && r_drain.stream_id === sid_drain
                    dr_body = JSON3.read(String(copy(r_drain.payload)))
                    @test dr_body["ok"] === true && String(dr_body["action"]) == "drain" && Int(dr_body["inflight"]) == 0
                    @test _ow_wait_until(() -> istaskdone(worker1); timeout_s = 5.0) && fetch(worker1) == 0
                finally
                    broker1 !== nothing && isopen(broker1) && close(broker1)
                    isopen(srv1) && close(srv1)
                    try wait(worker1) catch; end
                    !Sys.iswindows() && ispath(sock1) && rm(sock1; force = true)
                    extra1 !== nothing && isdir(extra1) && rm(extra1; recursive = true, force = true)
                end

                # Immediate clean self-exit on broker EOF with an active compute task
                sock2, extra2 = _ow_short_socket(dir, "w2")
                srv2 = Sockets.listen(sock2)
                worker2 = _ow_spawn_worker(sock2)
                broker2 = nothing
                try
                    broker2 = Sockets.accept(srv2)
                    h2 = Friedman.read_frame(broker2)
                    @test h2 !== nothing && h2.msg_type === Friedman.MSG_WORKER_HELLO
                    req_eof = _ow_json_bytes(Dict{String,Any}("argv" => String["core", "ow-cancel-probe"], "cwd" => dir, "data_root" => dir))
                    _ow_send_v3!(broker2, Friedman.MSG_EXEC_REQ, req_eof; stream_id = UInt64(9001))
                    @test _ow_wait_until(() -> isready(started_ch); timeout_s = 10.0)
                    isready(started_ch) && take!(started_ch)
                    close(broker2)
                    @test _ow_wait_until(() -> istaskdone(worker2); timeout_s = 5.0) && fetch(worker2) == 0
                finally
                    broker2 !== nothing && isopen(broker2) && close(broker2)
                    isopen(srv2) && close(srv2)
                    try wait(worker2) catch; end
                    !Sys.iswindows() && ispath(sock2) && rm(sock2; force = true)
                    extra2 !== nothing && isdir(extra2) && rm(extra2; recursive = true, force = true)
                end
            end
        end
    end

    @testset "3. Live C99 Overwatch Multi-Worker Pool & Fault Recovery" begin
        compiler = _ow_find_compiler()
        if compiler === nothing
            @test compiler === nothing
        else
            repo_root = _ow_repo_root()
            mktempdir() do dir
                stage_dir = joinpath(dir, "stage")
                build_res = _ow_build_wrapper(repo_root, stage_dir)
                if build_res.exit_code != 0
                    @error "build_thin_wrapper.jl failed" stdout = build_res.stdout stderr = build_res.stderr
                end
                @test build_res.termsignal == 0 && build_res.exit_code == 0

                exe_ext = Sys.iswindows() ? ".exe" : ""
                frdc_exe = joinpath(stage_dir, "bin", "frdc" * exe_ext)
                pack_path = joinpath(stage_dir, "share", "frdc", "cli_cache.bin")
                @test isfile(frdc_exe) && filesize(frdc_exe) > 0 && isfile(pack_path) && filesize(pack_path) >= 48

                sock_path, extra_dir = _ow_short_socket(dir, "ow")
                ow_cmd = addenv(
                    Cmd(String[frdc_exe, "__overwatch", "--socket", sock_path, "--workers", "2", "--threads", "2"]),
                    "FRDC_JULIA" => Base.julia_cmd().exec[1],
                    "FRDC_IDLE_SECONDS" => "300",
                    "OPENBLAS_NUM_THREADS" => "1",
                )
                ow_out, ow_err = IOBuffer(), IOBuffer()
                ow_proc = run(pipeline(ignorestatus(ow_cmd); stdin = devnull, stdout = ow_out, stderr = ow_err); wait = false)
                stopped = false
                tracked_pids = Int[]

                try
                    hello_res = _ow_wait_hello(sock_path; timeout_s = 15.0)
                    @test hello_res.frame.msg_type === Friedman.MSG_HELLO_ACK
                    @test hello_res.body["ok"] === true && hello_res.body["overwatch"] === true && Int64(hello_res.body["pack_crc32"]) != 0

                    ready_ping = _ow_wait_pool_ready(sock_path; timeout_s = 90.0)
                    @test ready_ping !== nothing
                    @test ready_ping["overwatch"] === true && !isempty(_ow_extract_worker_pids(ready_ping; ready_only = true))
                    tracked_pids = _ow_extract_worker_pids(ready_ping)

                    ipc_env = Pair{String,String}["FRDC_SOCKET" => sock_path, "FRDC_DAEMON" => "1", "FRDC_NO_AUTOSTART" => "1"]

                    # BUG-A8: Structured multi-table daemon.status parity across C99 & Julia (summary, workers, queues, scheduler)
                    st_c99 = _ow_run_cmd(frdc_exe, String["daemon", "status", "--socket", sock_path]; env_pairs = ipc_env)
                    @test st_c99.termsignal == 0 && st_c99.exit_code == 0
                    st_c99_env = assert_envelope_v2(st_c99.stdout)
                    st_jl_code, st_jl_out = Friedman.dispatch(String["daemon", "status", "--socket", sock_path])
                    @test st_jl_code == 0
                    st_jl_env = assert_envelope_v2(st_jl_out)

                    c99_tnames = String[String(t["name"]) for t in st_c99_env["tables"]]
                    jl_tnames = String[String(t["name"]) for t in st_jl_env["tables"]]
                    @test c99_tnames == String["summary", "workers", "queues", "scheduler"]
                    @test jl_tnames == c99_tnames
                    for env_st in (st_c99_env, st_jl_env)
                        @test env_st["status"] == "ok" && env_st["op"] == "daemon.status"
                        @test !_ow_has_opaque_cell(env_st)
                        by_name = Dict{String,Any}(String(t["name"]) => t for t in env_st["tables"])
                        skv = Dict{String,Any}(String(k) => v for (k, v) in zip(by_name["summary"]["columns"]["key"], by_name["summary"]["columns"]["value"]))
                        @test skv["running"] === true && skv["overwatch"] === true && Int(skv["pid"]) > 0 && Int(skv["workers_count"]) >= 1
                        wcols = by_name["workers"]["columns"]
                        @test Int(by_name["workers"]["nrows_returned"]) >= 1
                        @test any(p -> p isa Integer && Int(p) > 0, wcols["pid"])
                        @test any(r -> r isa Real && Float64(r) > 0.0, wcols["rss_mb"])
                        @test "ready" in String[String(s) for s in wcols["state"]]
                        qkeys = Set(String[String(m) for m in by_name["queues"]["columns"]["metric"]])
                        @test qkeys == Set(["l1", "l2", "l3", "total", "buffered_bytes"])
                        skeys = Set(String[String(m) for m in by_name["scheduler"]["columns"]["metric"]])
                        @test "active_compute" in skeys && "max_concurrent" in skeys && "phi_mem" in skeys && "total_requests" in skeys
                    end
                    for (t_c, t_j) in zip(st_c99_env["tables"], st_jl_env["tables"])
                        @test String[String(s["name"]) for s in t_c["schema"]] == String[String(s["name"]) for s in t_j["schema"]]
                    end

                    # Offline daemon.status emits clean summary table with running=false
                    off_sock, off_extra = _ow_short_socket(dir, "offline")
                    off_res = _ow_run_cmd(frdc_exe, String["daemon", "status", "--socket", off_sock]; env_pairs = ipc_env)
                    @test off_res.termsignal == 0 && off_res.exit_code == 0
                    off_env = assert_envelope_v2(off_res.stdout)
                    @test String(off_env["tables"][1]["name"]) == "summary" && !_ow_has_opaque_cell(off_env)
                    off_kv = Dict{String,Any}(String(k) => v for (k, v) in zip(off_env["tables"][1]["columns"]["key"], off_env["tables"][1]["columns"]["value"]))
                    @test off_kv["running"] === false
                    off_extra !== nothing && isdir(off_extra) && rm(off_extra; recursive = true, force = true)

                    denmark_path = joinpath(dir, "denmark.jld2")
                    prep = _ow_run_cmd(frdc_exe, String["data", "example", "--dataset", "denmark", "--save", denmark_path]; env_pairs = ipc_env)
                    @test prep.exit_code == 0 && isfile(denmark_path)

                    warm_schema = _ow_run_cmd(frdc_exe, String["schema"]; env_pairs = ipc_env)
                    @test warm_schema.exit_code == 0

                    burst_tasks = Task[]
                    for _ in 1:4
                        push!(burst_tasks, _ow_spawn_cli(frdc_exe, String["data", "example", "--dataset", "denmark"], ipc_env))
                        push!(burst_tasks, _ow_spawn_cli(frdc_exe, String["estimate", "multivariate", "var", "--data", denmark_path, "--lags", "2"], ipc_env))
                    end

                    t_ping0 = time_ns()
                    mid_ping = Friedman.daemon_ping(sock_path)
                    @test mid_ping["overwatch"] === true && (Float64(time_ns() - t_ping0) / 1.0e6) < 10.0

                    best_schema_ms, schema_ok = Inf, false
                    for _ in 1:3
                        s_res = _ow_run_cmd(frdc_exe, String["schema"]; env_pairs = ipc_env)
                        if s_res.exit_code == 0
                            sj = JSON3.read(s_res.stdout)
                            schema_ok = (Int(sj["depth"]) == 0 && Int(sj["total_ops"]) == length(Friedman.list_ops()))
                            best_schema_ms = min(best_schema_ms, s_res.elapsed_ms)
                        end
                    end
                    @test schema_ok && best_schema_ms < (Sys.iswindows() ? 100.0 : 25.0)

                    for t in burst_tasks
                        res = fetch(t)
                        @test res.termsignal == 0 && res.exit_code == 0 && assert_envelope_v2(res.stdout)["status"] == "ok"
                    end

                    if !Sys.iswindows()
                        pids_pre = _ow_extract_worker_pids(Friedman.daemon_ping(sock_path); ready_only = true)
                        @test !isempty(pids_pre)
                        victim_pid = pids_pre[1]
                        @test _ow_sigkill_pid(victim_pid)
                        @test _ow_wait_recovery(ow_proc, sock_path, victim_pid; timeout_s = 35.0)
                        @test process_running(ow_proc) && ispath(sock_path)
                    end

                    post_var = _ow_run_cmd(frdc_exe, String["estimate", "multivariate", "var", "--data", denmark_path, "--lags", "2"]; env_pairs = ipc_env)
                    @test post_var.termsignal == 0 && post_var.exit_code == 0
                    post_env = assert_envelope_v2(post_var.stdout)
                    @test post_env["status"] == "ok" && post_env["op"] == "estimate.multivariate.var"

                    tracked_pids = _ow_extract_worker_pids(Friedman.daemon_ping(sock_path))
                    stop_res = _ow_run_cmd(frdc_exe, String["daemon", "stop", "--socket", sock_path]; env_pairs = ipc_env)
                    @test stop_res.termsignal == 0 && stop_res.exit_code == 0 && assert_envelope_v2(stop_res.stdout)["status"] == "ok"

                    @test _ow_wait_until(() -> !process_running(ow_proc); timeout_s = 15.0, step_s = 0.05)
                    stopped = !process_running(ow_proc)
                    if !Sys.iswindows()
                        @test !ispath(sock_path)
                        @test _ow_wait_pids_gone(tracked_pids; timeout_s = 5.0)
                    end

                    # Issues #385 & #386: C99 native `daemon restart` recycles Overwatch cleanly
                    # (never hangs foreground) and cleans up `<socket>.lock` on stop/restart.
                    rst_sock, rst_extra = _ow_short_socket(dir, "rst")
                    rst_state = joinpath(dir, "rst_state")
                    rst_env = Pair{String,String}[
                        "FRDC_SOCKET" => rst_sock,
                        "FRDC_STATE_DIR" => rst_state,
                        "FRDC_DAEMON" => "1",
                        "FRDC_NO_AUTOSTART" => "0",
                        "FRDC_JULIA" => Base.julia_cmd().exec[1],
                        "FRDC_WORKERS" => "1",
                        "FRDC_THREADS" => "2",
                        "FRDC_IDLE_SECONDS" => "300",
                        "OPENBLAS_NUM_THREADS" => "1",
                        "FRDC_DAEMON_START_TIMEOUT_MS" => "60000",
                    ]
                    rst_pids = Int[]
                    try
                        # Cold-autostart Overwatch via a fast daemon.restart (no prior daemon running)
                        r_cold = _ow_run_cmd(frdc_exe, String["daemon", "restart", "--socket", rst_sock, "--idle-seconds", "300"]; env_pairs = rst_env)
                        @test r_cold.termsignal == 0 && r_cold.exit_code == 0
                        cold_env = assert_envelope_v2(r_cold.stdout)
                        @test cold_env["status"] == "ok" && cold_env["op"] == "daemon.restart"
                        cold_kv = Dict(String(k) => v for (k, v) in zip(cold_env["tables"][1]["columns"]["key"], cold_env["tables"][1]["columns"]["value"]))
                        @test cold_kv["restarted"] === true && cold_kv["running"] === true && cold_kv["overwatch"] === true
                        pid1 = Int(cold_kv["pid"])
                        @test pid1 > 0
                        @test _ow_wait_pool_ready(rst_sock; timeout_s = 90.0) !== nothing

                        # Invalid --idle-seconds fails fast with structured Envelope v2 usage/invalid-type
                        r_bad = _ow_run_cmd(frdc_exe, String["daemon", "restart", "--socket", rst_sock, "--idle-seconds", "notanint"]; env_pairs = rst_env)
                        @test r_bad.termsignal == 0 && r_bad.exit_code == 2
                        @test assert_envelope_v2(r_bad.stdout)["error"]["code"] == "usage/invalid-type"

                        # Live recycle via `daemon restart` replaces Overwatch PID cleanly without hanging
                        r_live = _ow_run_cmd(frdc_exe, String["daemon", "restart", "--socket", rst_sock, "--idle-seconds", "300"]; env_pairs = rst_env)
                        @test r_live.termsignal == 0 && r_live.exit_code == 0
                        live_env = assert_envelope_v2(r_live.stdout)
                        @test live_env["status"] == "ok" && live_env["op"] == "daemon.restart"
                        live_kv = Dict(String(k) => v for (k, v) in zip(live_env["tables"][1]["columns"]["key"], live_env["tables"][1]["columns"]["value"]))
                        pid2 = Int(live_kv["pid"])
                        @test live_kv["restarted"] === true && live_kv["overwatch"] === true
                        @test Int(live_kv["previous_pid"]) == pid1 && pid2 > 0 && pid2 != pid1
                        ready2 = _ow_wait_pool_ready(rst_sock; timeout_s = 90.0)
                        @test ready2 !== nothing
                        rst_pids = _ow_extract_worker_pids(ready2)
                        push!(rst_pids, pid2)

                        # Clean stop removes socket AND companion `<socket>.lock` file (Issue #386)
                        stop2 = _ow_run_cmd(frdc_exe, String["daemon", "stop", "--socket", rst_sock]; env_pairs = Pair{String,String}["FRDC_NO_AUTOSTART" => "1"])
                        @test stop2.termsignal == 0 && stop2.exit_code == 0
                        if !Sys.iswindows()
                            @test _ow_wait_pids_gone(rst_pids; timeout_s = 15.0)
                            @test _ow_wait_until(() -> !ispath(rst_sock) && !ispath(rst_sock * ".lock"); timeout_s = 5.0, step_s = 0.05)
                        end
                    finally
                        try _ow_run_cmd(frdc_exe, String["daemon", "stop", "--socket", rst_sock]; env_pairs = Pair{String,String}["FRDC_NO_AUTOSTART" => "1"]) catch; end
                        if !Sys.iswindows()
                            for p in rst_pids
                                _ow_pid_alive(p) && _ow_sigkill_pid(p)
                            end
                            ispath(rst_sock) && rm(rst_sock; force = true)
                            ispath(rst_sock * ".lock") && rm(rst_sock * ".lock"; force = true)
                        end
                        rst_extra !== nothing && isdir(rst_extra) && rm(rst_extra; recursive = true, force = true)
                    end
                finally
                    if !stopped
                        try _ow_run_cmd(frdc_exe, String["daemon", "stop", "--socket", sock_path]; env_pairs = Pair{String,String}["FRDC_NO_AUTOSTART" => "1"]) catch; end
                        _ow_wait_until(() -> !process_running(ow_proc); timeout_s = 5.0, step_s = 0.05) || (try kill(ow_proc) catch; end)
                        try wait(ow_proc) catch; end
                    end
                    if !Sys.iswindows()
                        for p in tracked_pids
                            _ow_pid_alive(p) && _ow_sigkill_pid(p)
                        end
                        ispath(sock_path) && rm(sock_path; force = true)
                    end
                    extra_dir !== nothing && isdir(extra_dir) && rm(extra_dir; recursive = true, force = true)
                end
            end
        end
    end
end
