# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Sockets
using JSON3
using JLD2
using MacroEconometricModels
using Friedman

_mm_json_bytes(obj)::Vector{UInt8} = Vector{UInt8}(codeunits(JSON3.write(obj)))
_mm_send!(io::IO, mtype::UInt8, payload; req_id::UInt32 = UInt32(1)) =
    Friedman.write_frame(io, Friedman.IPCFrame(mtype, payload; req_id = req_id))

function _mm_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    Sys.iswindows() && return ("\\\\.\\pipe\\frdc-mux-$(getpid())-$(tag)-$(time_ns())", nothing)
    cand = joinpath(String(dir), "$(tag).sock")
    ncodeunits(cand) <= 90 && return (cand, nothing)
    sd = mktempdir("/tmp")
    return (joinpath(sd, "$(tag).sock"), sd)
end

function _mm_wait_until(pred::Function; timeout_s::Float64 = 10.0, step_s::Float64 = 0.002)::Bool
    deadline = time() + timeout_s
    while time() < deadline
        pred() && return true
        yield()
        sleep(step_s)
    end
    return pred()
end

function _mm_wait_daemon_ready(sock_path::AbstractString; timeout_s::Float64 = 10.0)::Dict{String,Any}
    deadline, last_err = time() + timeout_s, nothing
    while time() < deadline
        try
            return Friedman.daemon_ping(sock_path)
        catch ex
            last_err = ex
            sleep(0.015)
        end
    end
    throw(ErrorException("Daemon at '$(sock_path)' not ready within $(timeout_s)s: $(last_err)"))
end

function _mm_with_daemon(f::Function, dir::AbstractString, tag::AbstractString; idle_seconds::Int = 1800)
    sock_path, extra_dir = _mm_short_socket(dir, tag)
    d_task = Threads.@spawn Friedman.serve_daemon(; socket = sock_path, idle_seconds = idle_seconds, soft_rss_mb = 32768, hard_rss_mb = 65536)
    stopped = Ref(false)
    try
        return f(sock_path, d_task, stopped, _mm_wait_daemon_ready(sock_path))
    finally
        if !stopped[]
            try Friedman.daemon_stop(sock_path) catch; end
            try wait(d_task) catch; end
            stopped[] = true
        end
        extra_dir !== nothing && isdir(extra_dir) && rm(extra_dir; recursive = true, force = true)
    end
end

function _mm_probe_handler(params::Dict{Symbol,Any}, ctx::Friedman.ExecutionContext)
    steps = max(1, Int(get(params, :steps, 3)))
    if ctx.progress_cb !== nothing
        for s in 1:steps
            ctx.progress_cb(s, steps, "step $(s)/$(steps)")
        end
    end
    max_out = ctx.max_output_bytes === nothing ? -1 : Int(ctx.max_output_bytes)
    return (agent = String[ctx.agent_id], steps = Int[steps], max_out = Int[max_out])
end

function _mm_with_probe_op(f::Function)
    op_id = "core.progress-probe"
    spec = Friedman.OpSpec(
        op_id,
        _mm_probe_handler;
        pillar = :core,
        summary = "Internal test probe for FRDIPC progress streaming and context propagation.",
        params = [Friedman.ParamSpec(:steps; type = :int, default = 3, description = "Number of progress emissions.")],
        pure_compute = false,
    )
    if Friedman.get_op(op_id) === nothing
        Friedman.register_op!(spec)
    end
    try
        return f(op_id)
    finally
        lock(Friedman._REGISTRY) do reg
            delete!(reg, op_id)
        end
    end
end

function _mm_read_until_terminal(io::IO, terminal_type::UInt8)
    progs = Friedman.IPCFrame[]
    while true
        fr = Friedman.read_frame(io)
        fr === nothing && throw(ErrorException("Unexpected EOF before terminal frame 0x$(string(terminal_type; base=16, pad=2))"))
        if fr.msg_type == Friedman.MSG_PROGRESS
            push!(progs, fr)
        elseif fr.msg_type == terminal_type
            return (progress = progs, terminal = fr)
        else
            throw(ErrorException("Unexpected FRDIPC frame type 0x$(string(fr.msg_type; base=16, pad=2))"))
        end
    end
end

function _mm_mcp_write!(io::IO, obj)::Nothing
    write(io, JSON3.write(obj) * "\n")
    flush(io)
    return nothing
end

function _mm_mcp_read_json(io::IO)
    line = readline(io)
    isempty(strip(line)) && throw(ErrorException("Unexpected EOF/empty line from MCP server"))
    return JSON3.read(line)
end

function _mm_mcp_tool_call!(io::IO, req_id, tool_name::String, args::Dict{String,Any})::Nothing
    _mm_mcp_write!(io, Dict{String,Any}(
        "jsonrpc" => "2.0", "id" => req_id, "method" => "tools/call",
        "params" => Dict{String,Any}("name" => tool_name, "arguments" => args),
    ))
    return nothing
end

function _mm_heavy_chain_dag(data_file::String; steps::Int = 25, final_persist::String = "mux_unreached.jld2")::Dict{String,Any}
    nodes = Any[]
    for k in 1:steps
        node = Dict{String,Any}(
            "id" => "step_$(k)", "op" => "estimate.multivariate.bvar",
            "params" => Dict{String,Any}("data" => data_file, "lags" => 3, "sampler" => "gibbs", "n_draws" => 250 + k, "burnin" => 50),
        )
        k > 1 && (node["depends_on"] = String["step_$(k - 1)"])
        k == steps && (node["persist"] = final_persist)
        push!(nodes, node)
    end
    return Dict{String,Any}("schema_version" => 2, "seed" => 8201, "on_error" => "fail_fast", "nodes" => nodes)
end

@testset "Concurrency: FRDIPC Progress, MCP Output Budget & Multiplexed Cancellation" begin
    @testset "1. MSG_PROGRESS (0x0E) Frame Encoding & Decoding" begin
        @test Friedman.MSG_PROGRESS === UInt8(0x0E)
        payload = _mm_json_bytes(Dict{String,Any}("progress" => 3, "total" => 10, "message" => "sampling"))
        tx = Friedman.IPCFrame(Friedman.MSG_PROGRESS, payload; flags = UInt16(0x0002), req_id = UInt32(77))
        buf = IOBuffer()
        Friedman.write_frame(buf, tx)
        raw = take!(copy(buf))
        @test length(raw) == Friedman.FRDIPC_HEADER_SIZE + length(payload)
        @test raw[6] == UInt8(0x0E)

        seekstart(buf)
        rx = Friedman.read_frame(buf)
        @test rx !== nothing
        @test rx.msg_type == Friedman.MSG_PROGRESS
        @test rx.flags == UInt16(0x0002)
        @test rx.req_id == UInt32(77)
        decoded = JSON3.read(String(rx.payload))
        @test Int(decoded["progress"]) == 3
        @test Int(decoded["total"]) == 10
        @test String(decoded["message"]) == "sampling"
    end

    @testset "2. Live Daemon Progress Streaming, Agent ID Forwarding & MCP 64 KiB Budget Spill" begin
        mktempdir() do dir
            ws = joinpath(dir, "mux_ws")
            mkpath(ws)
            ws_ctx = Friedman.ExecutionContext(; cwd = ws, data_root = ws)

            _mm_with_probe_op() do op_id
                _mm_with_daemon(dir, "mux2") do sock_path, _d_task, _stopped, _ping0
                    # 2a. Live MSG_PROGRESS streaming + agent_id forwarding over MSG_EXEC_REQ
                    c_exec = Sockets.connect(sock_path)
                    try
                        req = Dict{String,Any}(
                            "argv" => String["core", "progress-probe", "--steps", "4"],
                            "cwd" => ws,
                            "data_root" => ws,
                            "agent_id" => "agent-exec-42",
                            "progress_token" => "tok-exec-1",
                        )
                        _mm_send!(c_exec, Friedman.MSG_EXEC_REQ, _mm_json_bytes(req); req_id = UInt32(11))
                        res = _mm_read_until_terminal(c_exec, Friedman.MSG_EXEC_DONE)
                        @test length(res.progress) == 4
                        prog_nums = Int[]
                        for pf in res.progress
                            @test pf.msg_type == Friedman.MSG_PROGRESS
                            @test pf.req_id == UInt32(11)
                            body = JSON3.read(String(pf.payload))
                            push!(prog_nums, Int(body["progress"]))
                            @test Int(body["total"]) == 4
                            @test String(body["progressToken"]) == "tok-exec-1"
                        end
                        @test prog_nums == [1, 2, 3, 4]

                        done_body = JSON3.read(String(res.terminal.payload))
                        @test Int(done_body["exit_code"]) == 0
                        env = assert_envelope_v2(String(done_body["output"]))
                        @test env["status"] == "ok" && env["op"] == op_id
                        @test String(env["tables"][1]["columns"]["agent"][1]) == "agent-exec-42"
                        @test Int(env["tables"][1]["columns"]["steps"][1]) == 4
                    finally
                        isopen(c_exec) && close(c_exec)
                    end

                    # 2b. Live MSG_PROGRESS + agent_id + default 64 KiB budget over MSG_MCP_CALL
                    c_mcp = Sockets.connect(sock_path)
                    try
                        mcp_req = Dict{String,Any}(
                            "mode" => "all", "pillars" => "all", "cwd" => ws, "data_root" => ws,
                            "agent_id" => "mcp-bot-7", "progress_token" => "tok-mcp-1",
                            "message" => Dict{String,Any}(
                                "jsonrpc" => "2.0", "id" => 22, "method" => "tools/call",
                                "params" => Dict{String,Any}(
                                    "name" => "frdc_exec",
                                    "arguments" => Dict{String,Any}("op" => op_id, "params" => Dict{String,Any}("steps" => 3)),
                                ),
                            ),
                        )
                        _mm_send!(c_mcp, Friedman.MSG_MCP_CALL, _mm_json_bytes(mcp_req); req_id = UInt32(22))
                        res = _mm_read_until_terminal(c_mcp, Friedman.MSG_MCP_RESULT)
                        @test length(res.progress) == 3
                        prog_bodies = [JSON3.read(String(copy(pf.payload))) for pf in res.progress]
                        @test [Int(b["progress"]) for b in prog_bodies] == [1, 2, 3]
                        @test all(pf -> pf.req_id == UInt32(22), res.progress)
                        @test all(b -> String(b["progressToken"]) == "tok-mcp-1", prog_bodies)

                        rpc = JSON3.read(String(res.terminal.payload))
                        @test rpc["id"] == 22 && rpc["result"]["isError"] === false
                        env = assert_envelope_v2(String(rpc["result"]["content"][1]["text"]))
                        @test String(env["tables"][1]["columns"]["agent"][1]) == "mcp-bot-7"
                        @test Int(env["tables"][1]["columns"]["max_out"][1]) == 65536
                    finally
                        isopen(c_mcp) && close(c_mcp)
                    end

                    # 2c. MCP default 64 KiB output-budget auto-spill vs explicit max_output_bytes = 0 disable
                    sim_rpc = Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 31,
                        "method" => "tools/call",
                        "params" => Dict{String,Any}(
                            "name" => "frdc_data",
                            "arguments" => Dict{String,Any}(
                                "op" => "data.simulate",
                                "params" => Dict{String,Any}("dgp" => "var", "n_obs" => 3000, "burn" => 20),
                                "seed" => 9101,
                            ),
                        ),
                    )
                    spill_req = Dict{String,Any}(
                        "mode" => "all", "pillars" => "all", "cwd" => ws, "data_root" => ws,
                        "agent_id" => "spill-agent", "message" => sim_rpc,
                    )
                    fr_spill = Friedman.daemon_request(sock_path, Friedman.MSG_MCP_CALL, _mm_json_bytes(spill_req); req_id = UInt32(31))
                    @test fr_spill.msg_type == Friedman.MSG_MCP_RESULT
                    rpc_spill = JSON3.read(String(fr_spill.payload))
                    @test rpc_spill["id"] == 31 && rpc_spill["result"]["isError"] === false
                    txt_spill = String(rpc_spill["result"]["content"][1]["text"])
                    @test ncodeunits(txt_spill) <= 65536
                    env_spill = JSON3.read(txt_spill)
                    @test String(env_spill["status"]) == "ok" && String(env_spill["op"]) == "data.simulate"
                    spill_arts = [a for a in env_spill["artifacts"] if String(a["kind"]) == "spill"]
                    @test length(spill_arts) == 1
                    spill_path = String(spill_arts[1]["path"])
                    sep = Base.Filesystem.path_separator
                    @test isfile(spill_path)
                    @test startswith(realpath(spill_path), realpath(joinpath(ws, ".frdc-spill", "spill-agent")) * sep)
                    reloaded = Friedman.load_handle(spill_path; ctx = ws_ctx, verify_integrity = true, cache = nothing)
                    @test reloaded isa MacroEconometricModels.TimeSeriesData && size(reloaded.data, 1) == 3000

                    # Explicit max_output_bytes = 0 disables auto-spill and returns full inline table
                    sim_rpc_unlim = deepcopy(sim_rpc)
                    sim_rpc_unlim["id"] = 32
                    unlim_req = Dict{String,Any}(
                        "mode" => "all", "pillars" => "all", "cwd" => ws, "data_root" => ws,
                        "agent_id" => "spill-agent", "max_output_bytes" => 0, "message" => sim_rpc_unlim,
                    )
                    fr_unlim = Friedman.daemon_request(sock_path, Friedman.MSG_MCP_CALL, _mm_json_bytes(unlim_req); req_id = UInt32(32))
                    @test fr_unlim.msg_type == Friedman.MSG_MCP_RESULT
                    rpc_unlim = JSON3.read(String(fr_unlim.payload))
                    @test rpc_unlim["id"] == 32 && rpc_unlim["result"]["isError"] === false
                    txt_unlim = String(rpc_unlim["result"]["content"][1]["text"])
                    @test ncodeunits(txt_unlim) > 65536
                    env_unlim = assert_envelope_v2(txt_unlim)
                    @test env_unlim["status"] == "ok"
                    @test isempty([a for a in env_unlim["artifacts"] if String(a["kind"]) == "spill"])
                    @test Int(env_unlim["tables"][1]["nrows_returned"]) == 3000
                end
            end
        end
    end

    @testset "3. Concurrent serve_mcp Multiplexing & notifications/cancelled Isolation" begin
        mktempdir() do dir
            ws_ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, agent_id = "mux-session", seed = UInt64(8200))
            Friedman.save_handle(fixture_ts_data(), "mux_ts.jld2"; ctx = ws_ctx)

            in_pipe = TestLockedStream()
            out_pipe = TestLockedStream()
            server_task = Threads.@spawn begin
                try
                    Friedman.with_execution_context(ws_ctx) do
                        Friedman.serve_mcp(in_pipe, out_pipe; mode = :all, pillar_mask = Friedman.PILLAR_ALL_MASK)
                    end
                finally
                    close(out_pipe)
                end
            end

            try
                _mm_mcp_write!(in_pipe, Dict{String,Any}(
                    "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
                    "params" => Dict{String,Any}(
                        "protocolVersion" => "2024-11-05",
                        "clientInfo" => Dict{String,Any}("name" => "mux-test", "version" => "2.0"),
                        "capabilities" => Dict{String,Any}(),
                    ),
                ))
                init_resp = _mm_mcp_read_json(out_pipe)
                @test init_resp["id"] == 1 && init_resp["result"]["protocolVersion"] == "2024-11-05"
                _mm_mcp_write!(in_pipe, Dict{String,Any}("jsonrpc" => "2.0", "method" => "notifications/initialized"))

                # Launch slow chained DAG alongside 4 fast overlapping sibling calls
                _mm_mcp_tool_call!(in_pipe, "slow-cancel", "frdc_run_dag", _mm_heavy_chain_dag("mux_ts.jld2"; final_persist = "mux_unreached.jld2"))
                @test _mm_wait_until(() -> Int(Friedman.scheduler_stats()["active_compute"]) >= 1; timeout_s = 5.0)

                _mm_mcp_tool_call!(in_pipe, 201, "frdc_discover", Dict{String,Any}("search" => "bvar"))
                _mm_mcp_tool_call!(in_pipe, 202, "frdc_data", Dict{String,Any}("op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark")))
                _mm_mcp_tool_call!(in_pipe, 203, "frdc_multivariate", Dict{String,Any}("op" => "estimate.multivariate.var", "params" => Dict{String,Any}("data" => "mux_ts.jld2", "lags" => 2)))
                _mm_mcp_tool_call!(in_pipe, 204, "frdc_multivariate", Dict{String,Any}(
                    "op" => "estimate.multivariate.bvar",
                    "params" => Dict{String,Any}("data" => "mux_ts.jld2", "lags" => 2, "n_draws" => 80, "burnin" => 20, "prior" => "diffuse"),
                    "seed" => 8204,
                ))

                # Cancel ONLY "slow-cancel"; overlapping sibling calls must complete undisturbed
                _mm_mcp_write!(in_pipe, Dict{String,Any}(
                    "jsonrpc" => "2.0",
                    "method" => "notifications/cancelled",
                    "params" => Dict{String,Any}("requestId" => "slow-cancel", "reason" => "mux-iso-cancel"),
                ))

                # Follow-up post-cancel call verifies session stays healthy
                _mm_mcp_tool_call!(in_pipe, 205, "frdc_data", Dict{String,Any}("op" => "data.example", "params" => Dict{String,Any}("list" => true)))
                close(in_pipe)

                responses = Dict{Any,Any}()
                for raw_line in eachline(out_pipe)
                    s = strip(raw_line)
                    isempty(s) && continue
                    parsed = JSON3.read(s)
                    @test parsed["jsonrpc"] == "2.0"
                    rid = parsed["id"]
                    @test !haskey(responses, rid)
                    responses[rid] = parsed
                end
                @test Set(keys(responses)) == Set(Any["slow-cancel", 201, 202, 203, 204, 205])

                for ok_id in (201, 202, 203, 204, 205)
                    r = responses[ok_id]
                    @test !haskey(r, :error)
                    @test r["result"]["isError"] === false
                    txt = String(r["result"]["content"][1]["text"])
                    if ok_id != 201
                        env = assert_envelope_v2(txt)
                        @test env["status"] == "ok"
                    else
                        @test Int(JSON3.read(txt)["count"]) >= 1
                    end
                end

                slow_r = responses["slow-cancel"]
                slow_env = assert_envelope_v2(String(slow_r["result"]["content"][1]["text"]))
                was_cancelled = (slow_env["status"] == "error" && slow_env["error"] !== nothing && String(slow_env["error"]["code"]) == "env/cancelled") ||
                                (slow_env["nodes"] isa AbstractDict && any(v -> String(v["status"]) == "skipped", values(slow_env["nodes"])))
                @test was_cancelled
                @test !isfile(joinpath(dir, "mux_unreached.jld2"))
            finally
                isopen(in_pipe) && close(in_pipe)
                wait(server_task)
            end
        end
    end
end
