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

function _ep_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    if Sys.iswindows()
        return ("\\\\.\\pipe\\frdc-ep-$(getpid())-$(tag)-$(time_ns())", nothing)
    end
    cand = joinpath(String(dir), "$(tag).sock")
    ncodeunits(cand) <= 90 && return (cand, nothing)
    sd = mktempdir("/tmp")
    return (joinpath(sd, "$(tag).sock"), sd)
end

@testset "Unit: Engine Protocols (Worker, MCP, DAG, Cache, Dedup, Guardrails, IPC & Locks)" begin
    @testset "1. Worker Protocol Edge Cases (serve_worker, MSG_MCP_CALL, warm_cache, shutdown)" begin
        @test Friedman._parse_worker_pipe_arg(String["__worker", "--pipe", "/tmp/w.sock"]) == "/tmp/w.sock"
        @test Friedman._parse_worker_pipe_arg(String["__worker", "--pipe=/tmp/w2.sock"]) == "/tmp/w2.sock"
        @test Friedman._parse_worker_pipe_arg(String["__worker"]) === nothing

        mktempdir() do dir
            missing_p = Sys.iswindows() ? "\\\\.\\pipe\\frdc-wmiss-$(getpid())-$(time_ns())" : joinpath(dir, "nope.sock")
            err_conn = try Friedman.serve_worker(; pipe_path = missing_p); nothing catch ex; ex end
            @test err_conn isa Friedman.FrdcError && err_conn.code == "env/worker-connect-failed"

            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            Friedman.save_handle(fixture_ts_data(), "warm.jld2"; ctx = ctx)

            sock, extra = _ep_short_socket(dir, "wk")
            !Sys.iswindows() && ispath(sock) && rm(sock; force = true)
            srv = Sockets.listen(sock)
            wtask = Threads.@spawn Friedman.serve_worker(; pipe_path = sock)
            try
                conn = Sockets.accept(srv)
                try
                    hello = Friedman.read_frame(conn)
                    @test hello !== nothing && hello.msg_type === Friedman.MSG_WORKER_HELLO

                    send_v3!(mtype, obj, sid; flags = UInt16(0), deadline_ms = UInt32(0)) =
                        Friedman.write_frame(conn, Friedman.IPCFrame(
                            mtype,
                            obj isa Vector{UInt8} ? obj : Vector{UInt8}(codeunits(JSON3.write(obj)));
                            flags = flags, version = Friedman.FRDIPC_VERSION_3, stream_id = UInt64(sid),
                            deadline_ms = deadline_ms,
                        ))

                    # MSG_MCP_CALL valid + invalid JSON error
                    send_v3!(Friedman.MSG_MCP_CALL, Dict{String,Any}(
                        "mode" => "all", "pillars" => "all", "cwd" => dir, "data_root" => dir,
                        "agent_id" => "wk-agent", "max_output_bytes" => 65536,
                        "message" => Dict{String,Any}(
                            "jsonrpc" => "2.0", "id" => 11, "method" => "tools/call",
                            "params" => Dict{String,Any}("name" => "frdc_data", "arguments" => Dict{String,Any}("op" => "data.example", "params" => Dict("dataset" => "denmark"))),
                        ),
                    ), 101; flags = Friedman.FLAG_SOLO_PARALLEL, deadline_ms = UInt32(5000))
                    r_mcp = Friedman.read_frame(conn)
                    @test r_mcp !== nothing && r_mcp.msg_type === Friedman.MSG_MCP_RESULT && r_mcp.stream_id == 101

                    send_v3!(Friedman.MSG_MCP_CALL, Vector{UInt8}(codeunits("{bad json")), 102)
                    r_mcp_err = Friedman.read_frame(conn)
                    @test r_mcp_err !== nothing && r_mcp_err.msg_type === Friedman.MSG_MCP_RESULT
                    @test JSON3.read(String(copy(r_mcp_err.payload)))["error"]["code"] == -32000

                    # MSG_WORKER_CONTROL: warm_cache (valid + empty), trim_cache (full GC), unknown action
                    send_v3!(Friedman.MSG_WORKER_CONTROL, Dict{String,Any}("action" => "warm_cache", "path" => "warm.jld2", "cwd" => dir, "data_root" => dir), 103)
                    r_warm = Friedman.read_frame(conn)
                    @test r_warm !== nothing && JSON3.read(String(copy(r_warm.payload)))["accepted"] === true

                    send_v3!(Friedman.MSG_WORKER_CONTROL, Dict{String,Any}("action" => "warm_cache", "path" => ""), 104)
                    r_warm2 = Friedman.read_frame(conn)
                    @test r_warm2 !== nothing && JSON3.read(String(copy(r_warm2.payload)))["accepted"] === false

                    send_v3!(Friedman.MSG_WORKER_CONTROL, Dict{String,Any}("action" => "trim_cache", "target_mb" => 0, "gc" => "full"), 105)
                    r_trim = Friedman.read_frame(conn)
                    @test r_trim !== nothing && JSON3.read(String(copy(r_trim.payload)))["ok"] === true

                    send_v3!(Friedman.MSG_WORKER_CONTROL, Dict{String,Any}("action" => "bogus_ctrl"), 106)
                    r_unk_c = Friedman.read_frame(conn)
                    @test r_unk_c !== nothing && JSON3.read(String(copy(r_unk_c.payload)))["ok"] === false

                    # MSG_CANCEL_REQ on idle stream & unknown frame type
                    send_v3!(Friedman.MSG_CANCEL_REQ, Vector{UInt8}(codeunits("test_cancel")), 999)
                    r_can = Friedman.read_frame(conn)
                    @test r_can !== nothing && JSON3.read(String(copy(r_can.payload)))["cancelled"] === false

                    send_v3!(UInt8(0x7e), Dict{String,Any}(), 107)
                    r_unk_f = Friedman.read_frame(conn)
                    @test r_unk_f !== nothing && JSON3.read(String(copy(r_unk_f.payload)))["ok"] === false

                    # MSG_SHUTDOWN graceful exit
                    send_v3!(Friedman.MSG_SHUTDOWN, Dict{String,Any}(), 108)
                    r_sd = Friedman.read_frame(conn)
                    @test r_sd !== nothing && JSON3.read(String(copy(r_sd.payload)))["stopping"] === true
                finally
                    isopen(conn) && close(conn)
                end
                @test fetch(wtask) == 0
            finally
                try close(srv) catch; end
                !Sys.iswindows() && ispath(sock) && rm(sock; force = true)
                extra !== nothing && isdir(extra) && rm(extra; recursive = true, force = true)
            end
        end
    end

    @testset "2. MCP Tool Routers (frdc_handle, frdc_job, frdc_sweep, flat leaf, JSON-RPC errors)" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, agent_id = "mcp-ep")
            Friedman.save_handle(fixture_var_fit(), "m.jld2"; ctx = ctx)

            in_p = TestLockedStream()
            out_p = TestLockedStream()
            st = Threads.@spawn try
                Friedman.with_execution_context(ctx) do
                    Friedman.serve_mcp(in_p, out_p; mode = :all, pillar_mask = Friedman.PILLAR_ALL_MASK)
                end
            finally
                close(out_p)
            end
            try
                send_line!(s::String) = (write(in_p, s * "\n"); flush(in_p))
                send_rpc!(obj) = send_line!(JSON3.write(obj))
                read_rpc() = JSON3.read(readline(out_p))

                # Parse error (-32700), Invalid Request (-32600), Method not found (-32601)
                send_line!("{not valid json")
                @test read_rpc()["error"]["code"] == -32700
                send_line!("123")
                @test read_rpc()["error"]["code"] == -32600
                send_rpc!(Dict("jsonrpc" => "2.0", "id" => 1, "method" => "bogus/method"))
                @test read_rpc()["error"]["code"] == -32601

                # frdc_handle, frdc_schema, frdc_job (unreachable error verifies flattening), frdc_sweep, cross-pillar denial, unknown tool
                calls = [
                    (2, "frdc_handle", Dict{String,Any}("action" => "info", "params" => Dict("handle" => "m.jld2"))),
                    (3, "frdc_schema", Dict{String,Any}("pillar" => "io")),
                    (4, "frdc_job", Dict{String,Any}("action" => "list", "params" => Dict("limit" => 5), "socket" => joinpath(dir, "no_ow.sock"))),
                    (5, "frdc_sweep", Dict{String,Any}(
                        "op" => "data.simulate",
                        "base_params" => Dict("dgp" => "var", "n_obs" => 30, "burn" => 10),
                        "grid" => Dict("n_obs" => Any[30, 35]),
                        "metrics" => Any["nobs"],
                    )),
                    (6, "frdc_io", Dict{String,Any}("op" => "data.example", "params" => Dict("dataset" => "denmark"))),
                    (7, "frdc_nonexistent_tool", Dict{String,Any}()),
                ]
                for (cid, tname, targs) in calls
                    send_rpc!(Dict(
                        "jsonrpc" => "2.0", "id" => cid, "method" => "tools/call",
                        "params" => Dict("name" => tname, "arguments" => targs, "_meta" => Dict("progressToken" => "pt-$(cid)")),
                    ))
                end
                close(in_p)
                resps = Dict{Int,Any}()
                for l in eachline(out_p)
                    s = strip(l); isempty(s) && continue
                    o = JSON3.read(s)
                    haskey(o, :id) && o["id"] !== nothing && (resps[Int(o["id"])] = o)
                end
                @test resps[2]["result"]["isError"] === false
                @test resps[3]["result"]["isError"] === false
                @test resps[4]["result"]["isError"] === true # unreachable mock socket
                @test resps[5]["result"]["isError"] === false
                @test resps[6]["result"]["isError"] === true # cross-pillar denied
                @test resps[7]["result"]["isError"] === true # unknown tool
            finally
                isopen(in_p) && close(in_p)
                wait(st)
            end

            # Flat leaf tool execution + env max_output_bytes + progress cb helper
            flat_tools = Friedman.build_mcp_tools(; mode = :flat, pillar_mask = Friedman.parse_pillar_mask("io"))
            @test any(t -> t["name"] == "frdc_io_leontief", flat_tools)
            res_flat = Friedman._execute_mcp_tool_call(
                "frdc_io_leontief", Dict{String,Any}("handle" => ":wiot", "agent_id" => "flat-a"),
                Friedman.parse_pillar_mask("io"), nothing, Friedman.CancellationToken();
                cwd = dir, data_root = dir, env = Dict("FRDC_MAX_OUTPUT_BYTES" => "131072"),
            )
            @test res_flat["isError"] === false

            pbuf = IOBuffer()
            pcb = Friedman._make_mcp_progress_cb(Base.Lockable(pbuf, ReentrantLock()), "tok-1")
            pcb(1, 2, "halfway")
            @test occursin("notifications/progress", String(take!(pbuf)))
        end
    end

    @testset "3. DAG Arena Dot-Paths, Partial Failure & Validation Errors (src/engine/dag.jl)" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, table_layout = :rows)
            arena = Friedman.ObjectArena()
            Friedman.arena_put!(arena, "d1", Dict("a" => Dict(:b => 42), "v" => [1, 2]))
            Friedman.arena_put!(arena, "ts", fixture_ts_data())

            @test Friedman._resolve_arena_value("\$d1.a.b", arena) == 42
            @test Friedman._resolve_arena_value("\$ts.varnames", arena) == ["y1", "y2", "y3"]
            @test Friedman._resolve_arena_value(Dict("x" => Any["\$d1.a.b"]), arena)["x"] == Any[42]
            @test_throws Friedman.FrdcError Friedman._resolve_arena_value("\$d1.missing_key", arena)
            @test_throws Friedman.FrdcError Friedman._resolve_arena_value("\$ts.missing_prop", arena)

            # Partial DAG (on_error = continue_independent) + invalid on_error rejection + persist + save_plot
            @test_throws Friedman.FrdcError Friedman.parse_dag_spec(Dict{String,Any}(
                "schema_version" => 2, "on_error" => "continue", "nodes" => Any[],
            ))
            dag_partial = Dict{String,Any}(
                "schema_version" => 2,
                "on_error" => "continue_independent",
                "nodes" => Any[
                    Dict{String,Any}("id" => "ok1", "op" => "data.example", "params" => Dict("dataset" => "denmark"), "persist" => "den.jld2", "plot" => Dict("out" => "den.svg")),
                    Dict{String,Any}("id" => "bad1", "op" => "estimate.multivariate.var", "params" => Dict("data" => ":denmark", "lags" => 999)),
                    Dict{String,Any}("id" => "skip1", "op" => "irf", "depends_on" => Any["bad1"], "params" => Dict("handle" => "\$bad1", "horizons" => 4)),
                ],
            )
            env_p = Friedman.execute_dag(dag_partial, ctx)
            @test env_p.status == "partial" && isfile(joinpath(dir, "den.jld2")) && isfile(joinpath(dir, "den.svg"))
            @test env_p.nodes["skip1"]["status"] == "skipped"

            # DAG validation errors: cycle, duplicate ID, unknown dep, unknown op
            @test_throws Friedman.FrdcError Friedman.validate_dag(Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[
                    Dict{String,Any}("id" => "a", "op" => "data.example", "depends_on" => Any["b"], "params" => Dict()),
                    Dict{String,Any}("id" => "b", "op" => "data.example", "depends_on" => Any["a"], "params" => Dict()),
                ],
            ))
            @test_throws Friedman.FrdcError Friedman.validate_dag(Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[
                    Dict{String,Any}("id" => "a", "op" => "data.example", "params" => Dict()),
                    Dict{String,Any}("id" => "a", "op" => "data.example", "params" => Dict()),
                ],
            ))
            @test_throws Friedman.FrdcError Friedman.validate_dag(Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[Dict{String,Any}("id" => "a", "op" => "data.example", "depends_on" => Any["ghost"], "params" => Dict())],
            ))
            @test_throws Friedman.FrdcError Friedman.validate_dag(Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[Dict{String,Any}("id" => "a", "op" => "no.such.op", "params" => Dict())],
            ))
        end
    end

    @testset "4. Cache Byte Estimator, Guardrails Hard Caps, Dedup TTL & IPC Errors" begin
        # Cache estimator across sampled large Vector{Any}, Dict, Set, NamedTuple, Tuple
        big_vec = Any["item_$(i)" for i in 1:100]
        big_dict = Dict("k_$(i)" => [Float64(i)] for i in 1:80)
        big_set = Set(["s_$(i)" for i in 1:80])
        nt_mix = (a = big_vec, b = big_dict, c = big_set, d = (1, 2.0, :sym))
        c = Friedman.ContentAddressableCache(; max_bytes = 64 * 1024 * 1024)
        Friedman.cache_put!(c, "mix", nt_mix)
        @test Friedman.cache_stats(c)["total_bytes"] > 1000
        @test Friedman.cache_evict_to!(c, 0) >= 1

        # Guardrails hard caps & dynamic clamping
        g_spec = Friedman.OpSpec("test.heavy", (p, c) -> p; pillar = :structural, summary = "Heavy test", cost_class = :heavy, base_mem_mb = 64)
        g_ctx = Friedman.ExecutionContext(; env = Dict("FRDC_WORKER_MEM_BUDGET_MB" => "256"))
        for bad_p in (
            Dict{Symbol,Any}(:burnin => 9_000_000),
            Dict{Symbol,Any}(:n_a => 50_000),
            Dict{Symbol,Any}(:n_grid => 50_000),
            Dict{Symbol,Any}(:n_k => 50_000),
            Dict{Symbol,Any}(:n_particles => 10_000, :n_smc => 10_000),
            Dict{Symbol,Any}(:n_particles => 50_000_000),
            Dict{Symbol,Any}(:n_smc => 50_000_000),
            Dict{Symbol,Any}(:n_z => 5000, :n_y => 5000),
            Dict{Symbol,Any}(:nodes => fill(Dict("id" => "x"), 300)),
        )
            err = try Friedman.check_preflight_guardrails!(g_spec, bad_p, g_ctx); nothing catch ex; ex end
            @test err isa Friedman.FrdcError && err.code == "usage/resource-limit-exceeded"
        end

        # ComputeDedup TTL expiry & eviction
        dd = Friedman.ComputeDedupCache(; max_bytes = 256, ttl_seconds = 0.01)
        s_fast = Friedman.OpSpec("test.dedup", (p, c) -> p; pillar = :core, summary = "Dedup", pure_compute = true)
        ctx_d = Friedman.ExecutionContext()
        calls = Ref(0)
        v1 = Friedman.with_compute_dedup(s_fast, Dict{Symbol,Any}(:x => 1), ctx_d; dedup = dd) do _
            calls[] += 1
            return (v = [1.0],)
        end
        v2 = Friedman.with_compute_dedup(s_fast, Dict{Symbol,Any}(:x => 1), ctx_d; dedup = dd) do _
            calls[] += 1
            return (v = [1.0],)
        end
        @test v1 == v2 && calls[] == 1
        sleep(0.025)
        Friedman.with_compute_dedup(s_fast, Dict{Symbol,Any}(:x => 1), ctx_d; dedup = dd) do _
            calls[] += 1
            return (v = [2.0],)
        end
        @test calls[] == 2
        Friedman.compute_dedup_clear!(dd)
        @test Friedman.compute_dedup_stats(dd)["entries"] == 0

        # IPC framing errors: bad magic, unsupported version, empty EOF
        @test Friedman.read_frame(IOBuffer(UInt8[])) === nothing
        bad_magic = UInt8[0x00, 0x00, 0x00, 0x00, 0x02, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        @test_throws Friedman.FrdcError Friedman.read_frame(IOBuffer(bad_magic))
        bad_ver = UInt8[0x46, 0x52, 0x44, 0x43, 0x09, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        @test_throws Friedman.FrdcError Friedman.read_frame(IOBuffer(bad_ver))

        # daemon_socket_path resolution & unreachable ping
        @test Friedman.daemon_socket_path(; socket = "/tmp/custom.sock") == "/tmp/custom.sock"
        @test !isempty(Friedman.daemon_socket_path(; socket = nothing))
        mktempdir() do dir
            ms = Sys.iswindows() ? "\\\\.\\pipe\\frdc-pmiss-$(getpid())-$(time_ns())" : joinpath(dir, "miss.sock")
            @test_throws Friedman.FrdcError Friedman.daemon_ping(ms)
            # bundle_batch validation errors
            ctx_b = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            @test_throws Friedman.FrdcError Friedman.save_bundle_batch!(Pair{String,Any}["a" => fixture_ts_data()], "bad.jld2#k"; ctx = ctx_b)
            @test_throws Friedman.FrdcError Friedman.save_bundle_batch!(Pair{String,Any}["a" => fixture_ts_data()], "bad.txt"; ctx = ctx_b)
            @test_throws Friedman.FrdcError Friedman.save_bundle_batch!(Pair{String,Any}["" => fixture_ts_data()], "badk.jld2"; ctx = ctx_b)
            @test_throws Friedman.FrdcError Friedman.save_bundle_batch!(Pair{String,Any}["dup" => fixture_ts_data(), "dup" => fixture_ts_data()], "dup.jld2"; ctx = ctx_b)
            # parse_handle_ref edge cases
            r_ref = Friedman.parse_handle_ref("sub/file.jld2#key1")
            @test r_ref.path == "sub/file.jld2" && r_ref.key == "key1"
            @test_throws Friedman.FrdcError Friedman.resolve_confined_path("../escape.jld2", ctx_b)
        end
    end
end
