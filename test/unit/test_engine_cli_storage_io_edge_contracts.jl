# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using Sockets
using JSON3
using JLD2
import MacroEconometricModels as MEM
using Friedman

@testset "Engine, CLI, Storage, IO, Output & Plotting Edge Contracts" begin
    @testset "1. Registry Validation & CLI Parser / Dispatch Contracts" begin
        dummy_h = (p, c) -> nothing
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("BAD_ID", dummy_h; pillar = :core, summary = "x"))
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("a.b", dummy_h; path = ["a"], pillar = :core, summary = "x"))
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("a.b", dummy_h; pillar = :not_a_pillar, summary = "x"))
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("a.b", dummy_h; pillar = :core, summary = "   "))
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("a.b", dummy_h; pillar = :core, summary = "ok",
            params = [Friedman.ParamSpec(:x; type = :bogus_type)]))
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("a.b", dummy_h; pillar = :core, summary = "ok",
            params = [Friedman.ParamSpec(:x; cli_flag = "-x")]))
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("a.b", dummy_h; pillar = :core, summary = "ok",
            params = [Friedman.ParamSpec(:x), Friedman.ParamSpec(:x; cli_flag = "--x-alt")]))
        @test_throws Friedman.FrdcError Friedman.validate_op_spec(Friedman.OpSpec("a.b", dummy_h; pillar = :core, summary = "ok",
            params = [Friedman.ParamSpec(:x; cli_flag = "--dup"), Friedman.ParamSpec(:y; cli_flag = "--dup")]))
        existing = Friedman.get_op("data.example")
        @test existing !== nothing
        @test_throws Friedman.FrdcError Friedman.register_op!(existing)

        # search_ops exact & prefix scoring
        sr = Friedman.search_ops("data.example"; limit = 3)
        @test !isempty(sr) && sr[1]["op"] == "data.example"
        @test !isempty(Friedman.search_ops("var"; limit = 5))

        # CLI parser contracts: short-flag rejection, meta flag + global flags, missing cmd, prefix/search hints, bool forms, repeated arrays, unknown flags
        @test_throws Friedman.FrdcError Friedman.parse_cli_args(["-v"])
        @test_throws Friedman.FrdcError Friedman.parse_cli_args(["data", "example", "-x"])
        @test_throws Friedman.FrdcError Friedman.parse_cli_args(["--format", "json"])
        @test_throws Friedman.FrdcError Friedman.parse_cli_args(["estimate"])
        @test_throws Friedman.FrdcError Friedman.parse_cli_args(["estimate", "varr"])
        @test_throws Friedman.FrdcError Friedman.parse_cli_args(["zzzz_no_match_999"])
        @test_throws Friedman.FrdcError Friedman.parse_cli_args(["data", "example", "extra_positional"])
        p_unk1 = Friedman.parse_cli_args(["data", "example", "--unknown-eq=1"])
        @test p_unk1.raw_params["unknown_eq"] == "1"
        p_unk2 = Friedman.parse_cli_args(["data", "example", "--unknown-val", "foo"])
        @test p_unk2.raw_params["unknown_val"] == "foo"
        p_unk3 = Friedman.parse_cli_args(["data", "example", "--unknown-flag"])
        @test p_unk3.raw_params["unknown_flag"] === true

        p_meta = Friedman.parse_cli_args(["--version", "--format", "json", "ignored_tok"])
        @test p_meta.meta_action === :version && p_meta.globals.format === :json
        p_meta_short = try
            Friedman.parse_cli_args(["--version", "-x"])
            nothing
        catch e
            e
        end
        @test p_meta_short isa Friedman.FrdcError && p_meta_short.code == "usage/short-flag-unsupported"

        # Bool inline & space-separated + repeated array flag appending
        p_bool1 = Friedman.parse_cli_args(["data", "example", "--list=true"])
        @test p_bool1.raw_params["list"] === true
        p_bool2 = Friedman.parse_cli_args(["data", "example", "--list", "false"])
        @test p_bool2.raw_params["list"] === false
        p_arr = Friedman.parse_cli_args(["test", "unit-root-summary", "--data", ":fred_md", "--tests", "adf", "--tests", "kpss"])
        @test p_arr.raw_params["tests"] == ["adf", "kpss"]
        @test Friedman._is_negative_number("-3.14") === true

        # dispatch: serve --mcp via IOBuffer, budget_wall_ms timeout, unknown error rendering
        mktempdir() do dir
            ctx_m = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            mcp_in = IOBuffer("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}\n")
            ec, out = Friedman.dispatch(["serve", "--mcp", "--pillars", "core"]; ctx = ctx_m, stdin_io = mcp_in)
            @test ec == 0 && occursin("\"result\"", out)

            # Warm up data.example before measuring wall-clock budget under coverage instrumentation
            @test Friedman.dispatch(["data", "example", "--list"]; ctx = ctx_m)[1] == 0
            ec_b, out_b = Friedman.dispatch(["data", "example", "--list", "--budget-wall-ms", "60000"]; ctx = ctx_m)
            @test ec_b == 0 && occursin("\"status\":\"ok\"", out_b)

            ec_err, out_err = Friedman.dispatch(["-x"]; ctx = ctx_m)
            @test ec_err == 2 && occursin("usage/short-flag-unsupported", out_err)

            # _safe_pwd & JSON parse error scrubbing edge contracts
            @test !isempty(Friedman._safe_pwd())
            san1 = Friedman._sanitize_json_parse_error(
                ArgumentError("invalid JSON at byte position 4 while parsing type Any: InvalidChar\nSECRET_CANARY_SNIPPET\n"),
            )
            @test occursin("byte position 4", san1) && occursin("InvalidChar", san1) && !occursin("SECRET_CANARY_SNIPPET", san1)
            san2 = Friedman._sanitize_json_parse_error(
                ArgumentError("encountered invalid escape character in json string: \"\\qSECRET_CANARY\""),
            )
            @test !occursin("SECRET_CANARY", san2)
            san3 = Friedman._sanitize_json_parse_error(ErrorException("raw SECRET_CANARY payload"))
            @test san3 == "malformed JSON syntax" && !occursin("SECRET_CANARY", san3)

            # Top-level Friedman.main & julia_main entrypoints + worker arg errors
            @test Friedman.main(["--version"]) == Cint(0)
            @test Friedman.main(["-x"]) == Cint(2)
            @test Friedman.main(["__worker"]) == Cint(6)
            @test Friedman.main(["__worker", "--pipe=/nonexistent_frdc_worker_pipe_xyz"]) == Cint(6)
            saved_args = copy(ARGS)
            try
                empty!(ARGS); push!(ARGS, "--version")
                @test Friedman.julia_main() == Cint(0)
            finally
                empty!(ARGS); append!(ARGS, saved_args)
            end
        end
    end

    @testset "2. Storage JLD2, File Locks, IO Containers & CSV Reader Contracts" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)

            # _evict_oldest_half_stat_cache!
            st = Friedman._StatInfoCacheState(Dict{Tuple{String,String},Tuple{UInt64,Dict{String,Any}}}(), UInt64(0))
            for i in 1:6
                st.clock += UInt64(1)
                st.entries[("p$(i)", "fp$(i)")] = (st.clock, Dict{String,Any}())
            end
            Friedman._evict_oldest_half_stat_cache!(st)
            @test length(st.entries) == 3

            # Non-serializable exclusion hints across all 6 categories
            @test occursin("Economy", Friedman._serial_exclusion_hint("CompiledEconomy"))
            @test occursin("IOData", Friedman._serial_exclusion_hint("LeontiefModel"))
            @test occursin("export_plot", Friedman._serial_exclusion_hint("PlotOutput"))
            @test occursin("EstimationProblem", Friedman._serial_exclusion_hint("PartitionedLikelihood"))
            @test occursin("declaratively", Friedman._serial_exclusion_hint("NUTS"))
            @test occursin("EndogenousPricingBlock", Friedman._serial_exclusion_hint("ArellanoCost"))
            @test_throws Friedman.FrdcError Friedman._check_serializable(Dict("unregistered" => 1))

            # _map_serial_error & _is_corrupt_jld2_exception & _rethrow_jld2_error inside catch block
            @test Friedman._map_serial_error(ErrorException("format_version 1 unsupported"), "x.jld2").code == "data/version-mismatch"
            @test Friedman._map_serial_error(ErrorException("other serial failure"), "x.jld2").code == "data/serialization"
            @test Friedman._is_corrupt_jld2_exception(ErrorException("corrupt hdf5 superblock")) === true
            @test Friedman._is_corrupt_jld2_exception(ArgumentError("plain")) === false
            @test_throws ArgumentError begin
                try
                    throw(ArgumentError("plain"))
                catch ex
                    Friedman._rethrow_jld2_error(ex, "x.jld2")
                end
            end

            # Arena & Bundle inspect_handle + missing bundle key + list_handle_keys on non-bundle & arena
            ts = MEM.TimeSeriesData(randn(Random.Xoshiro(1), 15, 2); varnames = ["a", "b"])
            Friedman.save_handle(ts, "single.jld2"; ctx = ctx)
            Friedman.save_handle(ts, "bund.jld2#k1"; ctx = ctx)
            Friedman.arena_put!(ctx.arena, "mem_ts", ts, 5)
            insp_a = Friedman.inspect_handle("\$mem_ts"; ctx = ctx)
            @test insp_a["arena"] === true && insp_a["type"] == "TimeSeriesData"
            insp_b = Friedman.inspect_handle("bund.jld2"; ctx = ctx)
            @test insp_b["bundle"] === true && "k1" in insp_b["keys"]
            @test_throws Friedman.FrdcError Friedman.inspect_handle("bund.jld2#missing_key"; ctx = ctx)
            @test_throws Friedman.FrdcError Friedman.load_handle("bund.jld2#missing_key"; ctx = ctx)
            @test_throws Friedman.FrdcError Friedman.list_handle_keys("single.jld2"; ctx = ctx)
            @test_throws Friedman.FrdcError Friedman.list_handle_keys("\$mem_ts"; ctx = ctx)

            # File lock XDG_RUNTIME_DIR & _lock_user_tag fallback (non-Windows)
            if !Sys.iswindows()
                xdg_d = joinpath(dir, "xdg")
                mkpath(xdg_d)
                withenv("XDG_RUNTIME_DIR" => xdg_d) do
                    ld = Friedman._ensure_lock_dir()
                    @test startswith(ld, xdg_d) && isdir(ld)
                end
                withenv("USER" => "", "LOGNAME" => "") do
                    @test !isempty(Friedman._lock_user_tag())
                end
            end

            # CSV reader edge cases: duplicate headers, all-missing col, string-with-missing col, trailing field without newline, malformed errors
            csv_dup = joinpath(dir, "dup.csv")
            write(csv_dup, "a,a,m_all,s_miss\n1,2,,ok\n3,4,,NA")
            tbl_dup = Friedman.read_csv_columns(csv_dup)
            @test hasproperty(tbl_dup, :a) && hasproperty(tbl_dup, :a_2)
            @test all(ismissing, tbl_dup.m_all)
            @test tbl_dup.s_miss[1] == "ok" && ismissing(tbl_dup.s_miss[2])
            csv_bad = joinpath(dir, "bad.csv")
            write(csv_bad, "a,b\n1,2,3\n")
            @test_throws Friedman.FrdcError Friedman.read_csv_columns(csv_bad)
            csv_empty = joinpath(dir, "empty.csv")
            write(csv_empty, "")
            @test_throws Friedman.FrdcError Friedman.read_csv_columns(csv_empty)

            # IO containers: date_col, missing date_col, panel with cohort_col & string time_id, CrossSectionData col subset, load_matrix/vector direct inputs
            csv_ts = joinpath(dir, "ts_dates.csv")
            write(csv_ts, "date,x,y\n2020Q1,1.0,2.0\n2020Q2,1.5,2.5\n2020Q3,2.0,3.0\n")
            ts_d = Friedman.load_timeseries_input(csv_ts; ctx = ctx, date_col = "date")
            @test length(ts_d.dates) == 3
            @test Friedman.load_timeseries_input(ts_d; cols = ["x"]).varnames == ["x"]
            @test_throws Friedman.FrdcError Friedman.load_timeseries_input(csv_ts; ctx = ctx, date_col = "no_such_date")
            cs = MEM.CrossSectionData(randn(Random.Xoshiro(2), 10, 2); varnames = ["c1", "c2"])
            Friedman.save_handle(cs, "cs.jld2"; ctx = ctx)
            @test_throws Friedman.FrdcError Friedman.load_timeseries_input("cs.jld2"; ctx = ctx)

            csv_pan = joinpath(dir, "panel_str.csv")
            write(csv_pan, "unit,quarter,coh,y\nu1,2020Q1,2020,1.0\nu1,2020Q2,2020,1.2\nu2,2020Q1,0,2.0\nu2,2020Q2,0,2.3\n")
            pan = Friedman.load_panel_input(csv_pan; ctx = ctx, id_col = "unit", time_col = "quarter", cohort_col = "coh")
            @test pan isa MEM.PanelData && pan.cohort_id !== nothing
            @test Friedman.load_panel_input(pan; ctx = ctx) === pan
            @test_throws Friedman.FrdcError Friedman.load_panel_input(csv_pan; ctx = ctx, id_col = "no_id")
            @test_throws Friedman.FrdcError Friedman.load_panel_input("single.jld2"; ctx = ctx)

            @test Friedman.load_crosssection_input(cs; ctx = ctx) === cs
            @test Friedman.load_crosssection_input("cs.jld2"; ctx = ctx, cols = ["c2"]).varnames == ["c2"]
            @test_throws Friedman.FrdcError Friedman.load_crosssection_input("cs.jld2"; ctx = ctx, cols = ["missing_c"])
            @test_throws Friedman.FrdcError Friedman.load_crosssection_input("single.jld2"; ctx = ctx)

            mat_d, nms_d = Friedman.load_matrix_input([1.0 2.0; 3.0 4.0]; ctx = ctx)
            @test size(mat_d) == (2, 2) && nms_d == ["x1", "x2"]
            mat_c, nms_c = Friedman.load_matrix_input(ts; ctx = ctx, cols = ["b"])
            @test nms_c == ["b"]

            v_d, vn_d = Friedman.load_vector_input([1.0, 2.0, 3.0]; ctx = ctx, col = "v")
            @test v_d == [1.0, 2.0, 3.0] && vn_d == "v"
            v_idx, vn_idx = Friedman.load_vector_input(ts; ctx = ctx, col = 2)
            @test vn_idx == "b" && length(v_idx) == 15
            @test_throws Friedman.FrdcError Friedman.load_vector_input(ts; ctx = ctx, col = 99)
        end
    end

    @testset "3. Engine Dedup, Cache, DAG, MCP, Worker & Daemon Contracts" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)

            # ComputeDedupCache: NamedTuple/fallback hashing, bundle#key digest, LRU eviction, overwrite, cancelled flight
            ts = MEM.TimeSeriesData(randn(Random.Xoshiro(3), 10, 2); varnames = ["a", "b"])
            Friedman.save_handle(ts, "db.jld2#e1"; ctx = ctx)
            csv_f = joinpath(dir, "raw.csv")
            write(csv_f, "a,b\n1,2\n3,4\n")
            @test !isempty(Friedman._stat_file_digest(csv_f))
            spec_dl = Friedman.get_op("data.describe")
            k_nt = Friedman.compute_dedup_key(spec_dl, Dict{Symbol,Any}(:data => "db.jld2#e1", :extra => (x = 1, y = :s)), ctx)
            @test k_nt !== nothing
            dedup = Friedman.ComputeDedupCache(; max_bytes = 200)
            for i in 1:4
                Friedman.with_compute_dedup(spec_dl, Dict{Symbol,Any}(:data => "db.jld2#e1", :idx => i), ctx; dedup = dedup) do
                    fill(Float64(i), 20)
                end
            end
            lock(dedup.state) do st
                Friedman._dedup_insert_locked!(st, "k4", fill(9.0, 5), 64)
                Friedman._dedup_insert_locked!(st, "k4", fill(8.0, 5), 64)
                Friedman._dedup_evict_to_locked!(st, 32)
            end
            @test Friedman.compute_dedup_stats(dedup)["evictions"] >= 1
            tok_c = Friedman.CancellationToken()
            Friedman.cancel!(tok_c, "pre_cancelled")
            ctx_c = Friedman.ExecutionContext(; cwd = dir, data_root = dir, cancel = tok_c)
            @test_throws Friedman.FrdcError Friedman.with_compute_dedup(spec_dl, Dict{Symbol,Any}(:data => "db.jld2#e1"), ctx_c; dedup = dedup) do
                1
            end

            # ContentAddressableCache: sampling estimator (>512 elements) & overwrite existing key
            big_vec = Any[i for i in 1:600]
            @test Friedman._estimate_bytes(big_vec) > 0
            hc = Friedman.ContentAddressableCache(; max_bytes = 10_000)
            Friedman.cache_put!(hc, "hk1", [1.0, 2.0])
            Friedman.cache_put!(hc, "hk1", [1.0, 2.0, 3.0])
            @test Friedman.cache_get(hc, "hk1") == [1.0, 2.0, 3.0]

            # DAG: @file spec, array $ref extraction, node report (dict & string), defaults block
            dag_file = joinpath(dir, "mini_dag.json")
            dag_obj = Dict{String,Any}(
                "defaults" => Dict("table_layout" => "columnar", "detail" => "compact", "format" => "json", "wire_precision" => 4),
                "nodes" => Any[
                    Dict("id" => "sim", "op" => "data.simulate", "params" => Dict("dgp" => "var", "n_obs" => 30),
                         "report" => Dict("backend" => "text")),
                    Dict("id" => "fit", "op" => "estimate.multivariate.var", "params" => Dict("data" => "\$sim", "lags" => 1),
                         "report" => "latex"),
                ],
            )
            write(dag_file, JSON3.write(dag_obj))
            env_dag = Friedman.with_execution_context(ctx) do
                Friedman.execute_dag(Friedman.parse_dag_spec("@" * dag_file), ctx)
            end
            @test env_dag.status == "ok" && haskey(env_dag.nodes["sim"]["reports"], "text")
            @test haskey(env_dag.nodes["fit"]["reports"], "latex")
            refs = Set{String}()
            Friedman._extract_arena_refs!(refs, Any["\$a", Dict("k" => "\$b")])
            @test refs == Set(["a", "b"])
            @test_throws Friedman.FrdcError Friedman.with_execution_context(ctx) do
                Friedman.parse_dag_spec("@" * joinpath(dir, "no_such_dag.json"))
            end
            @test_throws Friedman.FrdcError Friedman.parse_dag_spec("{invalid json")

            # MCP: _matches_ops_filter (glob, prefix, vector, regex) & JSON-RPC error codes (-32600, -32602)
            @test Friedman._matches_ops_filter("data.example", "data.*") === true
            @test Friedman._matches_ops_filter("data.example", "data") === true
            @test Friedman._matches_ops_filter("data.example", ["math.*", "data.example"]) === true
            @test Friedman._matches_ops_filter("data.example", r"^data\.") === true
            @test Friedman._matches_ops_filter("data.example", "math.*") === false
            @test Friedman._matches_ops_filter("data.example", "") === true
            @test Friedman._matches_ops_filter("data.example", String[]) === true
            @test Friedman._matches_ops_filter("data.example", nothing) === true
            mcp_in = IOBuffer(join([
                "{\"jsonrpc\":\"2.0\",\"id\":1}",
                "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":\"bad\"}",
                "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{}}",
            ], "\n") * "\n")
            mcp_out = IOBuffer()
            Friedman.with_execution_context(ctx) do
                Friedman.serve_mcp(mcp_in, mcp_out)
            end
            out_s = String(take!(mcp_out))
            @test occursin("-32600", out_s) && occursin("-32602", out_s)

            # Worker helpers: _apply_worker_cache_limit!, _extract_artifact_paths (nodes), _make_worker_progress_cb
            prev_max = lock(st -> st.max_bytes, Friedman.GLOBAL_CACHE.state)
            try
                withenv("FRDC_CACHE_MAX_MB" => "64") do
                    Friedman._apply_worker_cache_limit!()
                end
                @test lock(st -> st.max_bytes, Friedman.GLOBAL_CACHE.state) == 64 * 1024 * 1024
            finally
                lock(st -> (st.max_bytes = prev_max), Friedman.GLOBAL_CACHE.state)
            end
            ap = Friedman._extract_artifact_paths("{\"artifacts\":[{\"path\":\"a.jld2\"}],\"nodes\":{\"n1\":{\"artifacts\":[{\"path\":\"b.svg\"}]}}}")
            @test ap == ["a.jld2", "b.svg"]
            pio = Base.Lockable(IOBuffer(), ReentrantLock())
            pfr = Friedman.IPCFrame(Friedman.MSG_EXEC_REQ, UInt8[]; version = Friedman.FRDIPC_VERSION_3, stream_id = UInt64(7))
            cb = Friedman._make_worker_progress_cb(pio, pfr, "tok-1")
            cb(1, 2, "halfway")
            @test lock(io -> position(io), pio) > 0

            # Daemon helpers: FRDC_SOCKET env, _mcp_tools_cache_key, idle & RSS watchdog shutdown, malformed frame reply
            withenv("FRDC_SOCKET" => joinpath(dir, "env.sock")) do
                @test endswith(Friedman.daemon_socket_path(), "env.sock")
            end
            @test Friedman._mcp_tools_cache_key(:tiered, UInt16(1), "data.*") == (:tiered, UInt16(1), "data.*")
            @test Friedman._mcp_tools_cache_key(:tiered, UInt16(1), ["a", "b"]) == (:tiered, UInt16(1), ("a", "b"))
            @test Friedman._mcp_tools_cache_key(:tiered, UInt16(1), :x) == (:tiered, UInt16(1), "x")
            if !Sys.iswindows()
                sock_idle = joinpath(dir, "idle.sock")
                dtask = Threads.@spawn Friedman.serve_daemon(; socket = sock_idle, idle_seconds = 1, soft_rss_mb = 999_999, hard_rss_mb = 999_999)
                ready = timedwait(() -> ispath(sock_idle), 5.0; pollint = 0.02)
                @test ready == :ok
                c = Sockets.connect(sock_idle)
                try
                    Friedman.write_frame(c, Friedman.IPCFrame(Friedman.MSG_EXEC_REQ, Vector{UInt8}(codeunits("{bad json"))))
                    rfr = Friedman.read_frame(c)
                    @test rfr !== nothing && rfr.msg_type == Friedman.MSG_EXEC_DONE
                    rbody = JSON3.read(String(rfr.payload))
                    @test Int(rbody["exit_code"]) in 1:6
                    renv = JSON3.read(String(rbody["output"]))
                    @test Int(renv["schema_version"]) == 2
                    @test renv["mode"] == "single" && renv["status"] == "error"
                    @test renv["nodes"] === nothing && renv["error"] !== nothing
                    @test haskey(renv, :meta) && haskey(renv, :tables) && haskey(renv, :reports) && haskey(renv, :artifacts) && haskey(renv, :warnings)
                finally
                    close(c)
                end
                @test timedwait(() -> istaskdone(dtask), 8.0; pollint = 0.05) == :ok
                wait(dtask)

                # RSS hard-ceiling watchdog shutdown (poll_s = clamp(2/4, 0.25, 5.0) = 0.5s < idle 2s)
                sock_rss = joinpath(dir, "rss.sock")
                rtask = Threads.@spawn Friedman.serve_daemon(; socket = sock_rss, idle_seconds = 2, soft_rss_mb = 1, hard_rss_mb = 1)
                @test timedwait(() -> istaskdone(rtask), 5.0; pollint = 0.05) == :ok
                wait(rtask)

                # core_handle serve + daemon.start / status / stop / restart & helpers
                env_srv = Friedman.execute_op("serve", Dict{String,Any}("mcp" => true, "mode" => "all", "pillars" => "core"), ctx)
                @test env_srv.status == "ok"
                sock_ops = joinpath(dir, "ops.sock")
                @test Friedman._daemon_socket_connectable(sock_ops) === false
                @test Friedman._posix_pid_alive(Int(getpid())) === true
                @test Friedman._posix_pid_alive(0) === false
                env_st0 = Friedman.execute_op("daemon.status", Dict{String,Any}("socket" => sock_ops), ctx)
                @test env_st0.status == "ok" && env_st0.tables[1].columns[:value][1] !== nothing

                t_start = Threads.@spawn Friedman.execute_op("daemon.start", Dict{String,Any}(
                    "socket" => sock_ops, "idle_seconds" => 10, "soft_rss_mb" => 0, "hard_rss_mb" => 0,
                ), ctx)
                @test timedwait(() -> Friedman._daemon_socket_connectable(sock_ops), 8.0; pollint = 0.05) == :ok
                env_st1 = Friedman.execute_op("daemon.status", Dict{String,Any}("socket" => sock_ops), ctx)
                @test env_st1.status == "ok"
                env_stp = Friedman.execute_op("daemon.stop", Dict{String,Any}("socket" => sock_ops), ctx)
                @test env_stp.status == "ok"
                @test timedwait(() -> istaskdone(t_start), 8.0; pollint = 0.05) == :ok
                @test fetch(t_start).status == "ok"
                Friedman._wait_for_daemon_exit(sock_ops, nothing; timeout_s = 0.2, poll_s = 0.02)

                sock_rst = joinpath(dir, "rst.sock")
                t_r1 = Threads.@spawn Friedman.serve_daemon(; socket = sock_rst, idle_seconds = 10, soft_rss_mb = 0, hard_rss_mb = 0)
                @test timedwait(() -> Friedman._daemon_socket_connectable(sock_rst), 8.0; pollint = 0.05) == :ok
                t_rst = Threads.@spawn Friedman.execute_op("daemon.restart", Dict{String,Any}(
                    "socket" => sock_rst, "idle_seconds" => 1, "soft_rss_mb" => 1, "hard_rss_mb" => 1,
                ), ctx)
                @test timedwait(() -> istaskdone(t_r1), 8.0; pollint = 0.05) == :ok
                wait(t_r1)
                @test timedwait(() -> istaskdone(t_rst), 8.0; pollint = 0.05) == :ok
                @test fetch(t_rst).status == "ok"
            end
        end
    end

    @testset "4. Output Envelope, Views, Spill & Plot Adapter Contracts" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)

            # Envelope: horizon range, select vector, JSON control char escaping, Symbol/Table/Envelope write
            @test Friedman._parse_horizon_filter("0:3") == Set([0, 1, 2, 3])
            @test_throws Friedman.FrdcError Friedman._parse_horizon_filter(3.14)
            @test Friedman._parse_select_list(["a", "b"]) == ["a", "b"]
            @test Friedman._parse_select_list(123) === nothing
            io = IOBuffer()
            Friedman.write_json_value(io, "a\b\f\r\t\x01"; precision = 4)
            esc_s = String(take!(io))
            @test occursin("\\b\\f\\r\\t\\u0001", esc_s)
            io2 = IOBuffer()
            Friedman.write_json_value(io2, :my_sym; precision = 4)
            @test String(take!(io2)) == "\"my_sym\""
            tp = Friedman.TablePayload("t", [Dict{String,String}("name" => "x", "type" => "float64")], 2, 2, false, (x = [1.0, 2.0],))
            io3 = IOBuffer()
            Friedman.write_json_value(io3, tp; precision = 4)
            @test occursin("\"name\":\"t\"", String(take!(io3)))
            rm_obj = MEM.ReproManifest(42, "Xoshiro", 1, "2.1.3", 1, "1.13.0", "darwin", Dict{String,String}(), "2026-01-01", "", "", "", true, nothing, nothing, Dict{String,Any}())
            env_small = Friedman.ok_envelope("data.example", (x = [1.0, 2.0],), ctx; repro_manifest = rm_obj)
            io4 = IOBuffer()
            Friedman.write_json_value(io4, env_small; precision = 4)
            @test occursin("\"repro_manifest\"", String(take!(io4)))

            # Views: Economy (incl. parameters/variables/shocks), NamedTuple steady-state aggregate, Dict, scalar, unknown-view
            ew = MEM.Presets.woodford_2003()
            vw_e = Friedman.extract_tables(ew)
            @test length(vw_e) >= 2
            erbc = fixture_rbc_economy()
            vw_rbc = Friedman._views_for_economy(erbc.blocks[1])
            @test any(v -> v.name == "parameters", vw_rbc) && any(v -> v.name == "variables", vw_rbc) && any(v -> v.name == "shocks", vw_rbc)
            nt_ss = (aggregates = (Y = 1.0, K = 10.0), prices = Dict(:r => 0.04))
            vw_ss = Friedman._views_for_steady_state(nt_ss)
            @test any(v -> v.name == "aggregates", vw_ss) && any(v -> v.name == "prices", vw_ss)
            vw_d = Friedman.extract_tables(Dict("a" => [1, 2], "b" => [3, 4]))
            @test length(vw_d) == 1 && length(vw_d[1].columns[:a]) == 2
            vw_s = Friedman.extract_tables(42.5)
            @test vw_s[1].columns[:value] == [42.5]
            @test_throws Friedman.FrdcError Friedman.extract_tables(ew; view = "nonexistent_view")

            # Spill tight byte-budget tiers (one_tbl, minimal_env, short_warn)
            env_big = Friedman.ok_envelope("data.describe", [
                (name = "t1", columns = (x = collect(1.0:50.0),)),
                (name = "t2", columns = (y = collect(1.0:50.0),)),
            ], ctx)
            for bud in (700, 460, 120)
                ctx_t = Friedman.ExecutionContext(; cwd = dir, data_root = dir, max_output_bytes = bud)
                sp_env = Friedman.apply_output_budget_spill(env_big, ctx_t)
                @test !isempty(sp_env.artifacts) && !isempty(sp_env.warnings)
            end

            # Plot adapter: _normalize_var_labels, _plot_mime_type, describe_plot_target_for_type & extract_keyword_enum_symbols
            ts = MEM.TimeSeriesData(randn(Random.Xoshiro(4), 30, 2); varnames = ["x", "y"])
            @test Friedman._normalize_var_labels("x, y") == ["x", "y"]
            @test_throws Friedman.FrdcError Friedman._normalize_var_labels(123)
            @test Friedman._plot_mime_type(".bin") == "application/octet-stream"
            @test "trace" in Friedman.describe_plot_target_for_type(MEM.BVARPosterior)["views"]
            @test Friedman.describe_plot_target_for_type(MEM.BVARPosterior)["views"] == ["acf", "density", "running", "trace"]
            @test :trace in Friedman.extract_keyword_enum_symbols(MEM.plot_result, MEM.BVARPosterior, :view)
            @test Friedman.describe_plot_target_for_type(MEM.RegModel)["views"] == ["diagnostics"]
            @test isempty(Friedman.describe_plot_target_for_type(MEM.DIDResult)["views"])
            @test Friedman.describe_plot_target_for_type(MEM.TimeSeriesData)["views"] == ["binscatter", "correlations", "density", "growth", "hist", "line", "scatter"]
            @test isempty(Friedman.describe_plot_target_for_type(MEM.Economy)["views"])
            @test Friedman.describe_plot_target_for_type(MEM.Economy)["plottable"] === false
            @test_throws Friedman.FrdcError Friedman.export_plot(ts, joinpath(dir, "bad.xyz"); ctx = ctx)
            @test_throws Friedman.FrdcError Friedman.export_plot(ts, joinpath(dir, "ok.svg"); ctx = ctx, shock = "1")
        end
    end
end
