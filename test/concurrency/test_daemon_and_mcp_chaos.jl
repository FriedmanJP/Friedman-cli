# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using Sockets
using JSON3
using MacroEconometricModels
using Friedman

function _dm_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    if Sys.iswindows()
        return ("\\\\.\\pipe\\frdc-chaos-$(getpid())-$(tag)-$(time_ns())", nothing)
    end
    cand = joinpath(String(dir), "$(tag).sock")
    if ncodeunits(cand) <= 90
        return (cand, nothing)
    end
    short_dir = mktempdir("/tmp")
    return (joinpath(short_dir, "$(tag).sock"), short_dir)
end

function _dm_wait_ready(ready::Threads.Atomic{Int}, target::Int; timeout_s::Float64 = 15.0)::Nothing
    deadline = time() + timeout_s
    while ready[] < target && time() < deadline
        yield()
        sleep(0.001)
    end
    return nothing
end

function _dm_wait_daemon_ready(sock_path::AbstractString; timeout_s::Float64 = 15.0)::Dict{String,Any}
    deadline = time() + timeout_s
    last_err = nothing
    while time() < deadline
        try
            return Friedman.daemon_ping(sock_path)
        catch ex
            last_err = ex
            sleep(0.02)
        end
    end
    throw(ErrorException("Daemon at '$(sock_path)' did not become ready within $(timeout_s)s: $(last_err)"))
end

_dm_json_bytes(obj)::Vector{UInt8} = Vector{UInt8}(codeunits(JSON3.write(obj)))

function _dm_exec_via_daemon(
    sock_path::String,
    argv::Vector{String},
    req_id::UInt32;
    cwd::String = pwd(),
    data_root::Union{Nothing,String} = nothing,
    seed::Int = 42,
)
    req_obj = Dict{String,Any}("argv" => argv, "cwd" => cwd, "seed" => seed)
    data_root !== nothing && (req_obj["data_root"] = data_root)
    frame = Friedman.daemon_request(
        sock_path,
        Friedman.MSG_EXEC_REQ,
        _dm_json_bytes(req_obj);
        req_id = req_id,
    )
    return (frame = frame, body = JSON3.read(String(frame.payload)))
end

function _dm_build_cancel_dag(data_file::String)::Dict{String,Any}
    nodes = Any[]
    for k in 1:8
        node = Dict{String,Any}(
            "id" => "wave_$(k)",
            "op" => "estimate.multivariate.bvar",
            "params" => Dict{String,Any}(
                "data" => data_file,
                "lags" => 3,
                "sampler" => "gibbs",
                "n_draws" => 6000 + k,
                "burnin" => 1000,
            ),
        )
        k > 1 && (node["depends_on"] = String["wave_$(k - 1)"])
        push!(nodes, node)
    end
    return Dict{String,Any}(
        "schema_version" => 2,
        "seed" => 7070,
        "on_error" => "fail_fast",
        "nodes" => nodes,
    )
end

function _dm_mcp_write!(io::IO, obj)::Nothing
    write(io, JSON3.write(obj) * "\n")
    flush(io)
    return nothing
end

function _dm_mcp_tool_call!(io::IO, req_id, tool_name::String, args::Dict{String,Any})::Nothing
    _dm_mcp_write!(
        io,
        Dict{String,Any}(
            "jsonrpc" => "2.0",
            "id" => req_id,
            "method" => "tools/call",
            "params" => Dict{String,Any}("name" => tool_name, "arguments" => args),
        ),
    )
    return nothing
end

function _dm_mcp_read_json(io::IO)
    line = readline(io)
    isempty(strip(line)) && throw(ErrorException("Unexpected EOF/empty line from MCP server"))
    return JSON3.read(line)
end

function _dm_run_mcp_session(
    f::Function;
    mode::Symbol = :all,
    pillar_mask::UInt16 = Friedman.PILLAR_ALL_MASK,
    ops_filter = nothing,
)
    in_pipe = TestLockedStream()
    out_pipe = TestLockedStream()
    server_task = Threads.@spawn begin
        try
            Friedman.serve_mcp(
                in_pipe,
                out_pipe;
                mode = mode,
                pillar_mask = pillar_mask,
                ops_filter = ops_filter,
            )
        finally
            close(out_pipe)
        end
    end
    try
        return f(in_pipe, out_pipe)
    finally
        isopen(in_pipe) && close(in_pipe)
        wait(server_task)
    end
end

function _dm_mcp_handshake!(in_pipe::IO, out_pipe::IO)
    _dm_mcp_write!(
        in_pipe,
        Dict{String,Any}(
            "jsonrpc" => "2.0",
            "id" => 1,
            "method" => "initialize",
            "params" => Dict{String,Any}(
                "protocolVersion" => "2024-11-05",
                "clientInfo" => Dict{String,Any}("name" => "chaos-test", "version" => "1.0"),
                "capabilities" => Dict{String,Any}(),
            ),
        ),
    )
    init_resp = _dm_mcp_read_json(out_pipe)

    # Notification produces zero output; following ping verifies silence
    _dm_mcp_write!(in_pipe, Dict{String,Any}("jsonrpc" => "2.0", "method" => "notifications/initialized"))
    _dm_mcp_write!(in_pipe, Dict{String,Any}("jsonrpc" => "2.0", "id" => 2, "method" => "ping"))
    ping_resp = _dm_mcp_read_json(out_pipe)

    _dm_mcp_write!(in_pipe, Dict{String,Any}("jsonrpc" => "2.0", "id" => 3, "method" => "tools/list"))
    list_resp = _dm_mcp_read_json(out_pipe)
    return (init = init_resp, ping = ping_resp, list = list_resp)
end

@testset "Concurrency Tier 3: Live Daemon Chaos & Concurrent MCP Multiplexing" begin
    @testset "1. Live serve_daemon: 16-way herd, :interactive ping, MSG_CANCEL_REQ & clean shutdown" begin
        mktempdir() do dir
            setup_ctx = Friedman.ExecutionContext(;
                request_id = "dm-setup",
                cwd = dir,
                data_root = dir,
                seed = UInt64(6100),
                rng = Random.Xoshiro(6100),
            )
            Friedman.save_handle(fixture_ts_data(), "daemon_ts.jld2"; ctx = setup_ctx)

            sock_path, extra_dir = _dm_short_socket(dir, "d")
            if !Sys.iswindows()
                @test ncodeunits(sock_path) <= 90
            end

            daemon_task = Threads.@spawn Friedman.serve_daemon(;
                socket = sock_path,
                idle_seconds = 0,
                soft_rss_mb = 32768,
                hard_rss_mb = 65536,
            )
            stopped = false

            try
                ping0 = _dm_wait_daemon_ready(sock_path)
                @test ping0["ok"] === true
                @test ping0["pid"] == getpid()
                @test ping0["cli_version"] == Friedman.FRDC_VERSION

                # 1a. 16-way concurrent thundering herd of MSG_PING + MSG_EXEC_REQ
                K = 16
                barrier = Base.Event()
                ready = Threads.Atomic{Int}(0)
                herd_tasks = map(1:K) do i
                    Threads.@spawn begin
                        req_id = UInt32(100 + i)
                        slot = mod1(i, 4)
                        Threads.atomic_add!(ready, 1)
                        wait(barrier)
                        if slot == 1
                            fr = Friedman.daemon_request(
                                sock_path,
                                Friedman.MSG_PING,
                                _dm_json_bytes(Dict{String,Any}());
                                req_id = req_id,
                            )
                            (kind = :ping, req_id = req_id, frame = fr, body = JSON3.read(String(fr.payload)))
                        elseif slot == 2
                            res = _dm_exec_via_daemon(sock_path, String["schema"], req_id; cwd = dir, data_root = dir, seed = 6200 + i)
                            (kind = :schema, req_id = req_id, frame = res.frame, body = res.body)
                        elseif slot == 3
                            res = _dm_exec_via_daemon(sock_path, String["data", "example", "--dataset", "denmark"], req_id; cwd = dir, data_root = dir, seed = 6200 + i)
                            (kind = :example, req_id = req_id, frame = res.frame, body = res.body)
                        else
                            res = _dm_exec_via_daemon(sock_path, String["estimate", "multivariate", "var", "--data", "daemon_ts.jld2", "--lags", "2"], req_id; cwd = dir, data_root = dir, seed = 6200 + i)
                            (kind = :var, req_id = req_id, frame = res.frame, body = res.body)
                        end
                    end
                end
                _dm_wait_ready(ready, K)
                notify(barrier)
                herd_results = fetch.(herd_tasks)

                @test length(herd_results) == K
                for r in herd_results
                    @test r.frame.req_id == r.req_id
                    if r.kind === :ping
                        @test r.frame.msg_type == Friedman.MSG_PONG
                        @test r.body["ok"] === true
                        @test r.body["cli_version"] == Friedman.FRDC_VERSION
                    else
                        @test r.frame.msg_type == Friedman.MSG_EXEC_DONE
                        @test Int(r.body["exit_code"]) == 0
                        if r.kind === :schema
                            schema_out = JSON3.read(String(r.body["output"]))
                            @test Int(schema_out["depth"]) == 0
                            @test schema_out["pillars"] isa AbstractVector
                            @test !isempty(schema_out["pillars"])
                        else
                            env = assert_envelope_v2(String(r.body["output"]))
                            @test env["status"] == "ok"
                            if r.kind === :example
                                @test env["op"] == "data.example"
                                @test Int(env["tables"][1]["nrows_total"]) == 55
                            else
                                @test env["op"] == "estimate.multivariate.var"
                                @test !isempty(env["tables"])
                            end
                        end
                    end
                end

                # 1b. :interactive responsiveness check while concurrent compute requests execute
                comp_barrier = Base.Event()
                comp_ready = Threads.Atomic{Int}(0)
                comp_tasks = map(1:4) do j
                    Threads.@spawn begin
                        Threads.atomic_add!(comp_ready, 1)
                        wait(comp_barrier)
                        _dm_exec_via_daemon(
                            sock_path,
                            String[
                                "estimate", "multivariate", "bvar",
                                "--data", "daemon_ts.jld2",
                                "--lags", "2",
                                "--n-draws", "120",
                                "--burnin", "40",
                                "--prior", "diffuse",
                            ],
                            UInt32(500 + j);
                            cwd = dir,
                            data_root = dir,
                            seed = 6500 + j,
                        )
                    end
                end
                _dm_wait_ready(comp_ready, 4)
                notify(comp_barrier)

                ping_replies = [Friedman.daemon_ping(sock_path) for _ in 1:4]
                for pr in ping_replies
                    @test pr["ok"] === true
                    @test pr["cli_version"] == Friedman.FRDC_VERSION
                    @test haskey(pr, "scheduler")
                end
                for cr in fetch.(comp_tasks)
                    @test cr.frame.msg_type == Friedman.MSG_EXEC_DONE
                    @test Int(cr.body["exit_code"]) == 0
                    env = assert_envelope_v2(String(cr.body["output"]))
                    @test env["status"] == "ok"
                    @test env["op"] == "estimate.multivariate.bvar"
                end

                # 1c. MSG_CANCEL_REQ mid-flight cancellation test on a chained 8-wave DAG
                cancel_req_id = UInt32(9001)
                dag_spec_json = JSON3.write(_dm_build_cancel_dag("daemon_ts.jld2"))
                long_task = Threads.@spawn _dm_exec_via_daemon(
                    sock_path,
                    String["run", "--spec", dag_spec_json],
                    cancel_req_id;
                    cwd = dir,
                    data_root = dir,
                    seed = 7070,
                )

                wait_deadline = time() + 3.0
                while !istaskdone(long_task) && time() < wait_deadline
                    st_ping = Friedman.daemon_ping(sock_path)
                    Int(st_ping["scheduler"]["active_compute"]) >= 1 && break
                    sleep(0.005)
                end

                cancel_frame = Friedman.daemon_request(
                    sock_path,
                    Friedman.MSG_CANCEL_REQ,
                    Vector{UInt8}(codeunits("chaos-midflight-cancel"));
                    req_id = cancel_req_id,
                )
                @test cancel_frame.msg_type == Friedman.MSG_PONG
                @test cancel_frame.req_id == cancel_req_id
                cancel_body = JSON3.read(String(cancel_frame.payload))
                @test cancel_body["ok"] === true
                @test Int(cancel_body["req_id"]) == Int(cancel_req_id)
                @test cancel_body["cancelled"] === true

                long_res = fetch(long_task)
                @test long_res.frame.msg_type == Friedman.MSG_EXEC_DONE
                @test long_res.frame.req_id == cancel_req_id
                long_env = assert_envelope_v2(String(long_res.body["output"]))
                cancelled_before_start = (long_env["status"] == "error") &&
                                         (long_env["error"] !== nothing) &&
                                         (String(long_env["error"]["code"]) == "env/cancelled")
                skipped_downstream = (long_env["nodes"] isa AbstractDict) &&
                                     any(v -> String(v["status"]) == "skipped", values(long_env["nodes"]))
                @test cancelled_before_start || skipped_downstream

                # Unknown req_id cancellation returns cancelled=false cleanly
                unknown_cancel = Friedman.daemon_request(
                    sock_path,
                    Friedman.MSG_CANCEL_REQ,
                    Vector{UInt8}(codeunits("nonexistent"));
                    req_id = UInt32(99999),
                )
                @test unknown_cancel.msg_type == Friedman.MSG_PONG
                unk_body = JSON3.read(String(unknown_cancel.payload))
                @test unk_body["ok"] === true
                @test unk_body["cancelled"] === false

                @test Friedman.daemon_ping(sock_path)["ok"] === true

                # 1d. Clean MSG_SHUTDOWN + verify socket file removed
                stop_resp = Friedman.daemon_stop(sock_path)
                @test stop_resp["ok"] === true
                @test stop_resp["stopping"] === true
                @test stop_resp["pid"] == getpid()
                wait(daemon_task)
                stopped = true

                if !Sys.iswindows()
                    @test !ispath(sock_path)
                end

                post_err = try
                    Friedman.daemon_ping(sock_path)
                    nothing
                catch ex
                    ex
                end
                @test post_err isa Friedman.FrdcError
                @test post_err.code == "env/daemon-unavailable"
                @test post_err.exit_code == 6
            finally
                if !stopped
                    try
                        Friedman.daemon_stop(sock_path)
                    catch
                    end
                    try
                        wait(daemon_task)
                    catch
                    end
                end
                if extra_dir !== nothing && isdir(extra_dir)
                    rm(extra_dir; recursive = true, force = true)
                end
            end
        end
    end

    @testset "2. Live serve_mcp: topologies, frdc_discover search, out-of-order multiplexing & pillar denial" begin
        @testset "2a. --mode all --pillars all (18 tools), frdc_discover & 12-way out-of-order multiplexing" begin
            _dm_run_mcp_session(; mode = :all, pillar_mask = Friedman.PILLAR_ALL_MASK) do in_pipe, out_pipe
                hs = _dm_mcp_handshake!(in_pipe, out_pipe)
                @test hs.init["jsonrpc"] == "2.0"
                @test hs.init["id"] == 1
                @test hs.init["result"]["protocolVersion"] == "2024-11-05"
                @test hs.init["result"]["serverInfo"]["version"] == Friedman.FRDC_VERSION

                @test hs.ping["jsonrpc"] == "2.0"
                @test hs.ping["id"] == 2
                @test isempty(hs.ping["result"])

                @test hs.list["id"] == 3
                tools = hs.list["result"]["tools"]
                @test length(tools) == 18
                tool_names = Set(String[String(t["name"]) for t in tools])
                for req_t in (
                    "frdc_discover", "frdc_exec", "frdc_run_dag", "frdc_handle", "frdc_schema",
                    "frdc_job", "frdc_sweep",
                    "frdc_core", "frdc_math", "frdc_data", "frdc_timeseries", "frdc_multivariate",
                    "frdc_regression", "frdc_teststat", "frdc_structural", "frdc_io",
                    "frdc_reporting", "frdc_plotting",
                )
                    @test req_t in tool_names
                end

                # frdc_discover search: query="bvar", "huggett", and "hank"
                _dm_mcp_tool_call!(in_pipe, 10, "frdc_discover", Dict{String,Any}("search" => "bvar"))
                bvar_resp = _dm_mcp_read_json(out_pipe)
                @test bvar_resp["id"] == 10
                @test bvar_resp["result"]["isError"] === false
                bvar_inner = JSON3.read(String(bvar_resp["result"]["content"][1]["text"]))
                @test bvar_inner["depth"] == "search"
                @test bvar_inner["query"] == "bvar"
                @test Int(bvar_inner["count"]) >= 1
                @test "estimate.multivariate.bvar" in String[String(m["op"]) for m in bvar_inner["matches"]]

                _dm_mcp_tool_call!(in_pipe, 11, "frdc_discover", Dict{String,Any}("search" => "huggett"))
                hug_resp = _dm_mcp_read_json(out_pipe)
                @test hug_resp["id"] == 11
                @test hug_resp["result"]["isError"] === false
                hug_inner = JSON3.read(String(hug_resp["result"]["content"][1]["text"]))
                @test hug_inner["depth"] == "search"
                @test hug_inner["query"] == "huggett"
                @test hug_inner["matches"] isa AbstractVector
                @test Int(hug_inner["count"]) == length(hug_inner["matches"])

                _dm_mcp_tool_call!(in_pipe, 12, "frdc_discover", Dict{String,Any}("search" => "hank"))
                hank_resp = _dm_mcp_read_json(out_pipe)
                @test hank_resp["id"] == 12
                @test hank_resp["result"]["isError"] === false
                hank_inner = JSON3.read(String(hank_resp["result"]["content"][1]["text"]))
                @test Int(hank_inner["count"]) >= 1
                @test "structural.preset" in String[String(m["op"]) for m in hank_inner["matches"]]

                # Concurrent out-of-order tools/call burst (12 distinct JSON-RPC IDs)
                mux_calls = Tuple{Int,String,Dict{String,Any}}[
                    (101, "frdc_multivariate", Dict{String,Any}("op" => "estimate.multivariate.bvar", "params" => Dict{String,Any}("data" => ":denmark", "lags" => 2, "n_draws" => 60, "burnin" => 20, "prior" => "diffuse"), "seed" => 8101)),
                    (102, "frdc_discover", Dict{String,Any}("pillar" => "structural")),
                    (103, "frdc_data", Dict{String,Any}("op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark"))),
                    (104, "frdc_data", Dict{String,Any}("op" => "data.simulate", "params" => Dict{String,Any}("dgp" => "var", "n_obs" => 60, "burn" => 20), "seed" => 8104)),
                    (105, "frdc_multivariate", Dict{String,Any}("op" => "estimate.multivariate.var", "params" => Dict{String,Any}("data" => ":denmark", "lags" => 2))),
                    (106, "frdc_discover", Dict{String,Any}("op" => "estimate.multivariate.var")),
                    (107, "frdc_structural", Dict{String,Any}("op" => "structural.preset", "params" => Dict{String,Any}("list" => true))),
                    (108, "frdc_exec", Dict{String,Any}("op" => "io.leontief", "params" => Dict{String,Any}("handle" => ":wiot"))),
                    (109, "frdc_multivariate", Dict{String,Any}("op" => "estimate.multivariate.bvar", "params" => Dict{String,Any}("data" => ":denmark", "lags" => 1, "n_draws" => 50, "burnin" => 15, "prior" => "diffuse"), "seed" => 8109)),
                    (110, "frdc_discover", Dict{String,Any}("search" => "leontief")),
                    (111, "frdc_data", Dict{String,Any}("op" => "data.example", "params" => Dict{String,Any}("list" => true))),
                    (112, "frdc_io", Dict{String,Any}("op" => "io.ghosh", "params" => Dict{String,Any}("handle" => ":wiot"))),
                ]

                for (rid, tname, targs) in mux_calls
                    _dm_mcp_tool_call!(in_pipe, rid, tname, targs)
                end
                close(in_pipe)

                raw_lines = String[strip(l) for l in eachline(out_pipe) if !isempty(strip(l))]
                @test length(raw_lines) == length(mux_calls)

                seen_ids = Set{Int}()
                for raw_line in raw_lines
                    parsed = JSON3.read(raw_line)
                    @test parsed["jsonrpc"] == "2.0"
                    @test !haskey(parsed, :error)
                    rid = Int(parsed["id"])
                    @test !(rid in seen_ids)
                    push!(seen_ids, rid)
                    @test parsed["result"]["isError"] === false
                    inner_txt = String(parsed["result"]["content"][1]["text"])
                    inner_obj = JSON3.read(inner_txt)
                    if !(rid in (102, 106, 110))
                        env = assert_envelope_v2(inner_txt)
                        @test env["status"] == "ok"
                    else
                        @test haskey(inner_obj, :depth)
                    end
                end
                @test seen_ids == Set(101:112)
            end
        end

        @testset "2b. --mode all --pillars structural (exact 6 tools) & least-privilege pillar denial" begin
            _dm_run_mcp_session(; mode = :all, pillar_mask = Friedman.parse_pillar_mask("structural")) do in_pipe, out_pipe
                hs = _dm_mcp_handshake!(in_pipe, out_pipe)
                @test hs.init["result"]["protocolVersion"] == "2024-11-05"
                @test isempty(hs.ping["result"])

                tools = hs.list["result"]["tools"]
                @test length(tools) == 6
                @test Set(String[String(t["name"]) for t in tools]) ==
                      Set(["frdc_discover", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep", "frdc_structural"])

                # Attempt 1: disabled pillar router frdc_io
                io_args = Dict{String,Any}("op" => "io.leontief", "params" => Dict{String,Any}("handle" => ":wiot"))
                _dm_mcp_tool_call!(in_pipe, 21, "frdc_io", io_args)
                r21 = _dm_mcp_read_json(out_pipe)
                @test r21["id"] == 21
                @test r21["result"]["isError"] === true
                e21 = JSON3.read(String(r21["result"]["content"][1]["text"]))
                @test String(e21["error"]["code"]) == "usage/pillar-denied"
                @test Int(e21["error"]["exit_code"]) == 2

                # Attempt 2: cross-pillar op via frdc_structural router
                _dm_mcp_tool_call!(in_pipe, 22, "frdc_structural", io_args)
                r22 = _dm_mcp_read_json(out_pipe)
                @test r22["id"] == 22
                @test r22["result"]["isError"] === true
                e22 = JSON3.read(String(r22["result"]["content"][1]["text"]))
                @test String(e22["error"]["code"]) == "usage/pillar-denied"
                @test Int(e22["error"]["exit_code"]) == 2

                # Attempt 3: cross-pillar op via frdc_exec
                _dm_mcp_tool_call!(in_pipe, 23, "frdc_exec", io_args)
                r23 = _dm_mcp_read_json(out_pipe)
                @test r23["id"] == 23
                @test r23["result"]["isError"] === true
                env23 = assert_envelope_v2(String(r23["result"]["content"][1]["text"]))
                @test env23["status"] == "error"
                @test String(env23["error"]["code"]) == "usage/pillar-denied"
                @test Int(env23["error"]["exit_code"]) == 2

                # Allowed structural op succeeds cleanly
                _dm_mcp_tool_call!(in_pipe, 24, "frdc_structural", Dict{String,Any}("op" => "structural.preset", "params" => Dict{String,Any}("list" => true)))
                r24 = _dm_mcp_read_json(out_pipe)
                @test r24["id"] == 24
                @test r24["result"]["isError"] === false
                env24 = assert_envelope_v2(String(r24["result"]["content"][1]["text"]))
                @test env24["status"] == "ok"
            end
        end

        @testset "2c. --mode all --pillars data,multivariate,teststat,plotting (exact 9 tools)" begin
            _dm_run_mcp_session(; mode = :all, pillar_mask = Friedman.parse_pillar_mask("data,multivariate,teststat,plotting")) do in_pipe, out_pipe
                hs = _dm_mcp_handshake!(in_pipe, out_pipe)
                tools = hs.list["result"]["tools"]
                @test length(tools) == 9
                @test Set(String[String(t["name"]) for t in tools]) == Set([
                    "frdc_discover", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep",
                    "frdc_data", "frdc_multivariate", "frdc_teststat", "frdc_plotting",
                ])
            end
        end

        @testset "2d. --mode minimal (exact 6 tools)" begin
            _dm_run_mcp_session(; mode = :minimal, pillar_mask = Friedman.PILLAR_ALL_MASK) do in_pipe, out_pipe
                hs = _dm_mcp_handshake!(in_pipe, out_pipe)
                tools = hs.list["result"]["tools"]
                @test length(tools) == 6
                @test Set(String[String(t["name"]) for t in tools]) ==
                      Set(["frdc_discover", "frdc_exec", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep"])
            end
        end

        @testset "2e. --mode flat --pillars io (<= 64 direct leaf tools)" begin
            _dm_run_mcp_session(; mode = :flat, pillar_mask = Friedman.parse_pillar_mask("io")) do in_pipe, out_pipe
                hs = _dm_mcp_handshake!(in_pipe, out_pipe)
                tools = hs.list["result"]["tools"]
                @test 24 <= length(tools) <= 64
                tnames = Set(String[String(t["name"]) for t in tools])
                @test "frdc_discover" in tnames
                @test "frdc_run_dag" in tnames
                @test "frdc_handle" in tnames
                @test "frdc_job" in tnames
                @test "frdc_sweep" in tnames
                @test "frdc_io_leontief" in tnames
                @test "frdc_io_ghosh" in tnames
                for t in tools
                    @test haskey(t, :inputSchema)
                end
            end
        end
    end

    @testset "3. Outer daemon/worker Envelope v2 error fallback & deleted-boot-CWD resilience" begin
        mktempdir() do work_dir
            setup_ctx = Friedman.ExecutionContext(;
                request_id = "dm-cwd-setup",
                cwd = work_dir,
                data_root = work_dir,
                seed = UInt64(9100),
                rng = Random.Xoshiro(9100),
            )
            Friedman.save_handle(fixture_ts_data(), "cwd_ts.jld2"; ctx = setup_ctx)

            # 3a. In-process serve_daemon + serve_worker outer catch Envelope v2 validation (all platforms)
            dsock, d_extra = _dm_short_socket(work_dir, "errd")
            wsock, w_extra = _dm_short_socket(work_dir, "errw")
            dtask = Threads.@spawn Friedman.serve_daemon(;
                socket = dsock, idle_seconds = 0, soft_rss_mb = 32768, hard_rss_mb = 65536,
            )
            broker_srv = Sockets.listen(wsock)
            acc_task = Threads.@spawn Sockets.accept(broker_srv)
            wtask = Threads.@spawn Friedman.serve_worker(; pipe_path = wsock)
            broker_conn = nothing
            d_stopped = false
            try
                @test _dm_wait_daemon_ready(dsock)["ok"] === true
                @test timedwait(() -> istaskdone(acc_task), 15.0; pollint = 0.02) == :ok
                broker_conn = fetch(acc_task)
                hello_fr = Friedman.read_frame(broker_conn)
                @test hello_fr !== nothing && hello_fr.msg_type == Friedman.MSG_WORKER_HELLO

                # Daemon outer catch emits schema-valid Envelope v2
                bad_d = Friedman.daemon_request(dsock, Friedman.MSG_EXEC_REQ, Vector{UInt8}(codeunits("{bad_daemon")); req_id = UInt32(301))
                @test bad_d.msg_type == Friedman.MSG_EXEC_DONE
                bad_d_body = JSON3.read(String(bad_d.payload))
                @test Int(bad_d_body["exit_code"]) in 1:6
                bad_d_env = assert_envelope_v2(String(bad_d_body["output"]))
                @test bad_d_env["status"] == "error"

                # Worker outer catch emits schema-valid Envelope v2 + warm_cache without cwd succeeds
                Friedman.write_frame(broker_conn, Friedman.IPCFrame(
                    Friedman.MSG_EXEC_REQ, Vector{UInt8}(codeunits("{bad_worker"));
                    version = Friedman.FRDIPC_VERSION_3, stream_id = UInt64(401),
                ))
                bad_w = Friedman.read_frame(broker_conn)
                @test bad_w !== nothing && bad_w.msg_type == Friedman.MSG_EXEC_DONE
                bad_w_body = JSON3.read(String(bad_w.payload))
                @test Int(bad_w_body["exit_code"]) in 1:6
                bad_w_env = assert_envelope_v2(String(bad_w_body["output"]))
                @test bad_w_env["status"] == "error"

                Friedman.write_frame(broker_conn, Friedman.IPCFrame(
                    Friedman.MSG_WORKER_CONTROL,
                    _dm_json_bytes(Dict{String,Any}("action" => "warm_cache", "path" => joinpath(work_dir, "cwd_ts.jld2"), "data_root" => work_dir));
                    version = Friedman.FRDIPC_VERSION_3, stream_id = UInt64(402),
                ))
                warm_w = Friedman.read_frame(broker_conn)
                @test warm_w !== nothing && warm_w.msg_type == Friedman.MSG_WORKER_CONTROL
                warm_w_body = JSON3.read(String(warm_w.payload))
                @test warm_w_body["ok"] === true && warm_w_body["accepted"] === true

                Friedman.write_frame(broker_conn, Friedman.IPCFrame(
                    Friedman.MSG_SHUTDOWN, UInt8[];
                    version = Friedman.FRDIPC_VERSION_3, stream_id = UInt64(403),
                ))
                stop_w = Friedman.read_frame(broker_conn)
                @test stop_w !== nothing && stop_w.msg_type == Friedman.MSG_PONG
                @test fetch(wtask) == 0

                @test Friedman.daemon_stop(dsock)["stopping"] === true
                wait(dtask)
                d_stopped = true
            finally
                if !d_stopped
                    try Friedman.daemon_stop(dsock) catch; end
                    try wait(dtask) catch; end
                end
                broker_conn !== nothing && isopen(broker_conn) && close(broker_conn)
                isopen(broker_srv) && close(broker_srv)
                try wait(acc_task) catch; end
                try wait(wtask) catch; end
                d_extra !== nothing && isdir(d_extra) && rm(d_extra; recursive = true, force = true)
                w_extra !== nothing && isdir(w_extra) && rm(w_extra; recursive = true, force = true)
            end

            # 3b. Real deleted-boot-CWD child subprocess (POSIX): delete boot_dir while daemon & worker live
            if !Sys.iswindows()
                boot_dir = mktempdir()
                cd_sock, cd_extra = _dm_short_socket(work_dir, "cd_d")
                cw_sock, cw_extra = _dm_short_socket(work_dir, "cd_w")
                c_srv = Sockets.listen(cw_sock)
                c_acc = Threads.@spawn Sockets.accept(c_srv)
                repo_root = normpath(joinpath(@__DIR__, "..", ".."))
                child_script = "using Friedman; td = Threads.@spawn Friedman.serve_daemon(; socket = ARGS[1], idle_seconds = 0, soft_rss_mb = 32768, hard_rss_mb = 65536); tw = Threads.@spawn Friedman.serve_worker(; pipe_path = ARGS[2]); wait(td); wait(tw)"
                jl_exe = Base.julia_cmd().exec[1]
                child_cmd = addenv(Cmd(
                    `$(jl_exe) --startup-file=no --project=$(repo_root) -e $(child_script) -- $(cd_sock) $(cw_sock)`;
                    dir = boot_dir,
                ), "OPENBLAS_NUM_THREADS" => "1")
                child_out, child_err = IOBuffer(), IOBuffer()
                child_proc = run(pipeline(ignorestatus(child_cmd); stdin = devnull, stdout = child_out, stderr = child_err); wait = false)
                c_conn = nothing
                try
                    @test _dm_wait_daemon_ready(cd_sock; timeout_s = 120.0)["ok"] === true
                    @test timedwait(() -> istaskdone(c_acc), 120.0; pollint = 0.05) == :ok
                    c_conn = fetch(c_acc)
                    c_hello = Friedman.read_frame(c_conn)
                    @test c_hello !== nothing && c_hello.msg_type == Friedman.MSG_WORKER_HELLO

                    # Delete the directory from which both daemon and worker booted
                    rm(boot_dir; recursive = true, force = true)
                    @test !isdir(boot_dir)

                    # Daemon: compute with valid cwd, compute without cwd, MCP without cwd, outer error fallback
                    r_d1 = _dm_exec_via_daemon(cd_sock, String["estimate", "multivariate", "var", "--data", "cwd_ts.jld2", "--lags", "1"], UInt32(501); cwd = work_dir, data_root = work_dir)
                    @test Int(r_d1.body["exit_code"]) == 0
                    @test assert_envelope_v2(String(r_d1.body["output"]))["status"] == "ok"

                    fr_d2 = Friedman.daemon_request(cd_sock, Friedman.MSG_EXEC_REQ, _dm_json_bytes(Dict{String,Any}("argv" => String["data", "example", "--dataset", "denmark"])); req_id = UInt32(502))
                    b_d2 = JSON3.read(String(fr_d2.payload))
                    @test Int(b_d2["exit_code"]) == 0
                    @test assert_envelope_v2(String(b_d2["output"]))["status"] == "ok"

                    mcp_req = Dict{String,Any}(
                        "mode" => "all", "pillars" => "all",
                        "message" => Dict{String,Any}(
                            "jsonrpc" => "2.0", "id" => 77, "method" => "tools/call",
                            "params" => Dict{String,Any}("name" => "frdc_data", "arguments" => Dict{String,Any}("op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark"))),
                        ),
                    )
                    fr_mcp = Friedman.daemon_request(cd_sock, Friedman.MSG_MCP_CALL, _dm_json_bytes(mcp_req); req_id = UInt32(503))
                    b_mcp = JSON3.read(String(fr_mcp.payload))
                    @test b_mcp["result"]["isError"] === false
                    @test assert_envelope_v2(String(b_mcp["result"]["content"][1]["text"]))["status"] == "ok"

                    fr_derr = Friedman.daemon_request(cd_sock, Friedman.MSG_EXEC_REQ, Vector{UInt8}(codeunits("{bad_after_rm")); req_id = UInt32(504))
                    b_derr = JSON3.read(String(fr_derr.payload))
                    @test Int(b_derr["exit_code"]) in 1:6
                    @test assert_envelope_v2(String(b_derr["output"]))["status"] == "error"

                    # Worker: compute with cwd, compute without cwd, warm_cache, and outer error fallback
                    for (sid, payload_obj) in (
                        (UInt64(601), Dict{String,Any}("argv" => String["data", "example", "--dataset", "denmark"], "cwd" => work_dir, "data_root" => work_dir)),
                        (UInt64(602), Dict{String,Any}("argv" => String["data", "example", "--dataset", "denmark"])),
                    )
                        Friedman.write_frame(c_conn, Friedman.IPCFrame(Friedman.MSG_EXEC_REQ, _dm_json_bytes(payload_obj); version = Friedman.FRDIPC_VERSION_3, stream_id = sid))
                        wr = Friedman.read_frame(c_conn)
                        @test wr !== nothing && wr.msg_type == Friedman.MSG_EXEC_DONE
                        wb = JSON3.read(String(wr.payload))
                        @test Int(wb["exit_code"]) == 0
                        @test assert_envelope_v2(String(wb["output"]))["status"] == "ok"
                    end

                    for (sid, w_ctrl) in (
                        (UInt64(603), Dict{String,Any}("action" => "warm_cache", "path" => "cwd_ts.jld2", "cwd" => work_dir, "data_root" => work_dir)),
                        (UInt64(604), Dict{String,Any}("action" => "warm_cache", "path" => joinpath(work_dir, "cwd_ts.jld2"), "data_root" => work_dir)),
                    )
                        Friedman.write_frame(c_conn, Friedman.IPCFrame(Friedman.MSG_WORKER_CONTROL, _dm_json_bytes(w_ctrl); version = Friedman.FRDIPC_VERSION_3, stream_id = sid))
                        w_warm = Friedman.read_frame(c_conn)
                        @test w_warm !== nothing && JSON3.read(String(w_warm.payload))["accepted"] === true
                    end

                    Friedman.write_frame(c_conn, Friedman.IPCFrame(Friedman.MSG_EXEC_REQ, Vector{UInt8}(codeunits("{bad_w_after_rm")); version = Friedman.FRDIPC_VERSION_3, stream_id = UInt64(605)))
                    w_err = Friedman.read_frame(c_conn)
                    @test w_err !== nothing && w_err.msg_type == Friedman.MSG_EXEC_DONE
                    @test assert_envelope_v2(String(JSON3.read(String(w_err.payload))["output"]))["status"] == "error"

                    # Graceful shutdown of both child daemon and child worker
                    Friedman.write_frame(c_conn, Friedman.IPCFrame(Friedman.MSG_SHUTDOWN, UInt8[]; version = Friedman.FRDIPC_VERSION_3, stream_id = UInt64(606)))
                    @test Friedman.read_frame(c_conn) !== nothing
                    @test Friedman.daemon_stop(cd_sock)["stopping"] === true
                    @test timedwait(() -> !process_running(child_proc), 20.0; pollint = 0.05) == :ok
                    wait(child_proc)
                    @test child_proc.exitcode == 0
                finally
                    if process_running(child_proc)
                        try kill(child_proc) catch; end
                    end
                    try wait(child_proc) catch; end
                    c_conn !== nothing && isopen(c_conn) && close(c_conn)
                    isopen(c_srv) && close(c_srv)
                    try wait(c_acc) catch; end
                    isdir(boot_dir) && rm(boot_dir; recursive = true, force = true)
                    cd_extra !== nothing && isdir(cd_extra) && rm(cd_extra; recursive = true, force = true)
                    cw_extra !== nothing && isdir(cw_extra) && rm(cw_extra; recursive = true, force = true)
                end
            end
        end
    end
end
