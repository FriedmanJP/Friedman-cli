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

function _jcc_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    if Sys.iswindows()
        return ("\\\\.\\pipe\\frdc-jcc-$(getpid())-$(tag)-$(time_ns())", nothing)
    end
    cand = joinpath(String(dir), "$(tag).sock")
    ncodeunits(cand) <= 90 && return (cand, nothing)
    sd = mktempdir("/tmp")
    return (joinpath(sd, "$(tag).sock"), sd)
end

function _jcc_with_mock_overwatch(f::Function, dir::AbstractString, handler::Function)
    sock_path, extra_dir = _jcc_short_socket(dir, "ow")
    !Sys.iswindows() && ispath(sock_path) && rm(sock_path; force = true)
    srv = Sockets.listen(sock_path)
    running = Threads.Atomic{Bool}(true)
    seen = Base.Lockable(Dict{String,Any}[], ReentrantLock())
    srv_task = Threads.@spawn begin
        while running[]
            conn = try
                Sockets.accept(srv)
            catch
                break
            end
            try
                fr = Friedman.read_frame(conn)
                if fr !== nothing
                    req = JSON3.read(String(copy(fr.payload)), Dict{String,Any})
                    lock(seen) do v
                        push!(v, req)
                    end
                    resp = handler(req, fr)
                    if resp !== nothing
                        msg_type, body = resp
                        payload = body isa Vector{UInt8} ? body : Vector{UInt8}(codeunits(JSON3.write(body)))
                        Friedman.write_frame(
                            conn,
                            Friedman.IPCFrame(
                                msg_type,
                                payload;
                                version = Friedman.FRDIPC_VERSION_3,
                                stream_id = fr.stream_id,
                            ),
                        )
                    end
                end
            catch
            finally
                isopen(conn) && close(conn)
            end
        end
    end
    try
        return f(sock_path, seen)
    finally
        running[] = false
        try close(srv) catch; end
        try wait(srv_task) catch; end
        !Sys.iswindows() && ispath(sock_path) && rm(sock_path; force = true)
        extra_dir !== nothing && isdir(extra_dir) && rm(extra_dir; recursive = true, force = true)
    end
end

@testset "Unit: Async Job Handlers, Handle Compare, Daemon Helpers, Budgets & Distributed Burst" begin
    @testset "1. Async Job Lifecycle Handlers (src/pillars/jobs.jl)" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "jcc-jobs", cwd = dir, data_root = dir, agent_id = "agent-jcc")

            # Validation errors before socket connect
            env_sub_miss = Friedman.execute_op("job.submit", Dict{String,Any}(), ctx)
            @test env_sub_miss.status == "error"
            @test env_sub_miss.error.code == "usage/missing-required"

            env_wait_miss = Friedman.execute_op("job.wait", Dict{String,Any}(), ctx)
            @test env_wait_miss.status == "error"
            @test env_wait_miss.error.code == "usage/missing-required"

            # Unreachable socket error
            bad_sock = Sys.iswindows() ? "\\\\.\\pipe\\frdc-missing-$(getpid())-$(time_ns())" : joinpath(dir, "missing.sock")
            env_unreach = Friedman.execute_op("job.status", Dict{String,Any}("job_id" => "j-none", "socket" => bad_sock), ctx)
            @test env_unreach.status == "error"
            @test env_unreach.error.code == "env/overwatch-required"
            @test env_unreach.error.exit_code == 6

            mock_handler = function (req::Dict{String,Any}, _fr)
                act = String(get(req, "action", ""))
                jid = String(get(req, "job_id", ""))
                if jid == "eof-job"
                    return nothing
                elseif jid == "wrong-type"
                    return (Friedman.MSG_EXEC_DONE, Dict{String,Any}("ok" => true))
                elseif jid == "rejected-job"
                    return (Friedman.MSG_REJECTED, Dict{String,Any}(
                        "code" => "env/queue-full",
                        "exit_code" => 6,
                        "message" => "Queue full",
                        "retryable" => true,
                        "fix_hint" => "Retry shortly.",
                    ))
                elseif jid == "failed-job"
                    return (Friedman.MSG_JOB_STATE, Dict{String,Any}(
                        "ok" => false,
                        "error_code" => "data/io-error",
                        "exit_code" => 3,
                        "message" => "Job lookup failed",
                    ))
                elseif act == "submit"
                    return (Friedman.MSG_JOB_ACCEPTED, Dict{String,Any}(
                        "ok" => true,
                        "job_id" => "job-101",
                        "state" => "queued",
                        "op" => String(get(req, "op", "argv")),
                    ))
                elseif act == "status"
                    return (Friedman.MSG_JOB_STATE, Dict{String,Any}(
                        "ok" => true,
                        "job_id" => jid,
                        "state" => "running",
                        "op" => "data.example",
                    ))
                elseif act == "wait"
                    inc = get(req, "emit_result", false) === true
                    jentry = Dict{String,Any}(
                        "job_id" => "job-101",
                        "state" => "succeeded",
                        "op" => "data.example",
                        "agent_id" => "agent-jcc",
                        "lane" => 1,
                        "exit_code" => 0,
                        "error_code" => "",
                        "elapsed_ms" => 12,
                        "result_path" => joinpath(dir, "job-101.json"),
                    )
                    inc && (jentry["result"] = Dict{String,Any}("status" => "ok", "rows" => 5))
                    return (Friedman.MSG_JOB_STATE, Dict{String,Any}(
                        "ok" => true,
                        "timed_out" => get(req, "mode", "all") == "any",
                        "jobs" => Any[jentry],
                    ))
                elseif act == "result"
                    res_val = jid == "job-str" ? "{\"raw\":1}" : Dict{String,Any}("status" => "ok", "n" => 3)
                    return (Friedman.MSG_JOB_STATE, Dict{String,Any}(
                        "ok" => true,
                        "job_id" => jid,
                        "state" => "succeeded",
                        "result" => res_val,
                    ))
                elseif act == "cancel"
                    return (Friedman.MSG_JOB_STATE, Dict{String,Any}(
                        "ok" => true,
                        "job_id" => jid,
                        "state" => "cancelled",
                        "reason" => String(get(req, "reason", "")),
                    ))
                elseif act == "list"
                    return (Friedman.MSG_JOB_STATE, Dict{String,Any}(
                        "ok" => true,
                        "jobs" => Any[
                            Dict{String,Any}(
                                "job_id" => "job-101",
                                "state" => "succeeded",
                                "op" => "data.example",
                                "agent_id" => "agent-jcc",
                                "lane" => 1,
                                "exit_code" => 0,
                                "error_code" => "",
                                "created_ms" => 1000,
                                "finished_ms" => 1012,
                            ),
                        ],
                    ))
                end
                return (Friedman.MSG_JOB_STATE, Dict{String,Any}("ok" => true))
            end

            _jcc_with_mock_overwatch(dir, mock_handler) do sock, seen
                # job.submit with --op + params + save + budgets
                env_sub1 = Friedman.execute_op("job.submit", Dict{String,Any}(
                    "op" => "data.example",
                    "params" => Dict{String,Any}("dataset" => "denmark"),
                    "save" => "out.jld2",
                    "agent_id" => "custom-agent",
                    "budget_wall_ms" => 5000,
                    "budget_ram_mb" => 2048,
                    "socket" => sock,
                ), ctx)
                @test env_sub1.status == "ok"

                # job.submit with --argv
                env_sub2 = Friedman.execute_op("job.submit", Dict{String,Any}(
                    "argv" => String["data", "example", "--dataset", "denmark"],
                    "socket" => sock,
                ), ctx)
                @test env_sub2.status == "ok"

                # job.status
                env_st = Friedman.execute_op("job.status", Dict{String,Any}("job_id" => "job-101", "socket" => sock), ctx)
                @test env_st.status == "ok"

                # job.wait (--all, no result) & (--any, emit_result=true, timed_out warning)
                env_w1 = Friedman.execute_op("job.wait", Dict{String,Any}(
                    "job_ids" => String["job-101"],
                    "job_id" => "job-102",
                    "all" => true,
                    "timeout_ms" => 500,
                    "socket" => sock,
                ), ctx)
                @test env_w1.status == "ok"
                @test isempty(env_w1.warnings)
                @test env_w1.tables[1].nrows_total == 1

                env_w2 = Friedman.execute_op("job.wait", Dict{String,Any}(
                    "job_id" => "job-101",
                    "any" => true,
                    "emit_result" => true,
                    "timeout_ms" => 200,
                    "socket" => sock,
                ), ctx)
                @test env_w2.status == "ok"
                @test !isempty(env_w2.warnings)
                @test haskey(env_w2.tables[1].columns, :result)

                # job.result (dict + string result -> reports["json"])
                env_r1 = Friedman.execute_op("job.result", Dict{String,Any}("job_id" => "job-101", "socket" => sock), ctx)
                @test env_r1.status == "ok"
                @test haskey(env_r1.reports, "json")

                env_r2 = Friedman.execute_op("job.result", Dict{String,Any}("job_id" => "job-str", "socket" => sock), ctx)
                @test env_r2.status == "ok"
                @test env_r2.reports["json"] == "{\"raw\":1}"

                # job.cancel & job.list
                env_can = Friedman.execute_op("job.cancel", Dict{String,Any}(
                    "job_id" => "job-101", "reason" => "agent_abort", "socket" => sock,
                ), ctx)
                @test env_can.status == "ok"

                env_ls = Friedman.execute_op("job.list", Dict{String,Any}(
                    "limit" => 10, "status" => "succeeded", "agent_id" => "agent-jcc", "socket" => sock,
                ), ctx)
                @test env_ls.status == "ok"
                @test env_ls.tables[1].nrows_total == 1

                # Error protocol frames: EOF, wrong msg_type, MSG_REJECTED, ok=false
                @test Friedman.execute_op("job.status", Dict{String,Any}("job_id" => "eof-job", "socket" => sock), ctx).error.code == "env/overwatch-required"
                @test Friedman.execute_op("job.status", Dict{String,Any}("job_id" => "wrong-type", "socket" => sock), ctx).error.code == "env/overwatch-required"
                err_rej = Friedman.execute_op("job.status", Dict{String,Any}("job_id" => "rejected-job", "socket" => sock), ctx)
                @test err_rej.status == "error" && err_rej.error.code == "env/queue-full" && err_rej.error.fix_hint == "Retry shortly."
                err_fail = Friedman.execute_op("job.status", Dict{String,Any}("job_id" => "failed-job", "socket" => sock), ctx)
                @test err_fail.status == "error" && err_fail.error.code == "data/io-error" && err_fail.error.exit_code == 3

                n_seen = lock(length, seen)
                @test n_seen >= 10
            end
        end
    end

    @testset "2. Multi-Handle Comparison & Metric Extractors (src/pillars/handle_compare.jl)" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "jcc-cmp", cwd = dir, data_root = dir)
            ts = fixture_ts_data()
            v1 = MacroEconometricModels.estimate_var(ts, 1)
            v2 = MacroEconometricModels.estimate_var(ts, 2)
            v3 = MacroEconometricModels.estimate_var(ts, 3)
            econ = fixture_rbc_economy()
            ss = MacroEconometricModels.steady_state(econ)
            sol = MacroEconometricModels.solve(econ; method = :perturbation, order = 1)

            Friedman.save_handle(v1, "v1.jld2"; ctx = ctx)
            Friedman.save_handle(v2, "v2.jld2"; ctx = ctx)
            Friedman.save_handle(v3, "v3.jld2"; ctx = ctx)
            Friedman.save_handle(ss, "ss1.jld2"; ctx = ctx)
            Friedman.save_handle(ss, "ss2.jld2"; ctx = ctx)
            Friedman.save_handle(sol, "sol1.jld2"; ctx = ctx)

            # < 2 handles error
            env_bad = Friedman.execute_op("handle.compare", Dict{String,Any}("handles" => String["v1.jld2"]), ctx)
            @test env_bad.status == "error" && env_bad.error.code == "usage/invalid-type"

            # 3-handle comparison with delta_2_1, pct_diff_2_1, delta_3_1, pct_diff_3_1
            env_3 = Friedman.execute_op("handle.compare", Dict{String,Any}(
                "handles" => String["v1.jld2", "v2.jld2", "v3.jld2"],
                "metrics" => String["loglik", "aic", "bic", "nlags", "nonexistent.metric"],
            ), ctx)
            @test env_3.status == "ok"
            cols3 = env_3.tables[1].columns
            @test haskey(cols3, :h1) && haskey(cols3, :h2) && haskey(cols3, :h3)
            @test haskey(cols3, :delta_2_1) && haskey(cols3, :pct_diff_2_1)
            @test haskey(cols3, :delta_3_1) && haskey(cols3, :pct_diff_3_1)
            @test isnan(cols3[:h1][end])

            # EconomySteadyState + PerturbationSolution steady_state.<var> / ss.<var> extraction
            env_ss = Friedman.execute_op("handle.compare", Dict{String,Any}(
                "handles" => String["ss1.jld2", "ss2.jld2"],
                "metrics" => String["residual_norm", "converged", "steady_state.K", "ss.Y"],
            ), ctx)
            @test env_ss.status == "ok"
            @test all(x -> isfinite(x), env_ss.tables[1].columns[:h1])

            env_sol = Friedman.execute_op("handle.compare", Dict{String,Any}(
                "handles" => String["ss1.jld2", "sol1.jld2"],
                "metrics" => String["steady_state.K", "ss.Y"],
            ), ctx)
            @test env_sol.status == "ok"
            @test isfinite(env_sol.tables[1].columns[:h1][1])

            # View-based table extraction + internal helpers
            v_name = first(Friedman.list_views(v1))
            env_view = Friedman.execute_op("handle.compare", Dict{String,Any}(
                "handles" => String["v1.jld2", "v2.jld2"],
                "view" => v_name,
            ), ctx)
            @test env_view.status == "ok"
            @test !isempty(Friedman._hc_extract_from_tables((alpha = [1.0], beta = [2.0])))
            @test !isempty(Friedman._hc_extract_from_tables((key = ["m1", "m2"], value = [1.2, 3.4])))

            @test Friedman._hc_pct_diff(0.0, 0.0) == 0.0
            @test isnan(Friedman._hc_pct_diff(0.0, 1.0))
            @test isnan(Friedman._hc_pct_diff(NaN, 1.0))
            @test Friedman._hc_pct_diff(10.0, 12.0) ≈ 20.0
            nested = Dict("a" => (1.5, [2.5, 3.5]), :sym => Dict(:k => 4.25))
            @test Friedman._hc_walk_path(nested, split("a.2.2", ".")) == 3.5
            @test Friedman._hc_walk_path(nested, split("sym.k", ".")) == 4.25
            @test Friedman._hc_walk_path(nested, split("a.9", ".")) === nothing
            @test Friedman._extract_metric_path(Dict("aggregates" => Dict(:Y => 7.0)), "ss.Y"; ss = (aggregates = Dict(:Y => 7.0),)) == 7.0
            @test isnan(Friedman._extract_metric_path(v1, ""))
        end
    end

    @testset "3. Daemon Helpers (core_handle.jl) & Agent Budgets / Stdin DAG (dispatch.jl)" begin
        mktempdir() do dir
            missing_sock = Sys.iswindows() ? "\\\\.\\pipe\\frdc-none-$(getpid())-$(time_ns())" : joinpath(dir, "none.sock")
            @test Friedman._daemon_socket_connectable(missing_sock) === false

            sock, extra = _jcc_short_socket(dir, "dh")
            srv = Sockets.listen(sock)
            try
                @test Friedman._daemon_socket_connectable(sock) === true
                Friedman._wait_for_daemon_exit(sock, nothing; timeout_s = 0.04, poll_s = 0.01)
            finally
                close(srv)
                !Sys.iswindows() && ispath(sock) && rm(sock; force = true)
                extra !== nothing && isdir(extra) && rm(extra; recursive = true, force = true)
            end
            Friedman._wait_for_daemon_exit(missing_sock, 999_999_999; timeout_s = 0.05, poll_s = 0.01)

            if Sys.iswindows()
                @test Friedman._posix_pid_alive(Int(getpid())) === false
            else
                @test Friedman._posix_pid_alive(Int(getpid())) === true
                @test Friedman._posix_pid_alive(0) === false
                @test Friedman._posix_pid_alive(999_999_999) === false
            end

            ctx = Friedman.ExecutionContext(; request_id = "jcc-disp", cwd = dir, data_root = dir)
            ec_bw, out_bw = Friedman.dispatch(String["data", "example", "--dataset", "denmark", "--budget-wall-ms", "0"]; ctx = ctx)
            @test ec_bw == 2 && JSON3.read(out_bw)["error"]["code"] == "usage/out-of-range"

            ec_jw, out_jw = Friedman.dispatch(String["job.wait", "job-1", "--any", "--all"]; ctx = ctx)
            @test ec_jw == 2 && JSON3.read(out_jw)["error"]["code"] == "usage/conflicting-options"

            ec_br, out_br = Friedman.dispatch(String["data", "example", "--dataset", "denmark", "--budget-ram-mb", "1"]; ctx = ctx)
            @test ec_br == 6 && JSON3.read(out_br)["error"]["code"] == "env/budget-exceeded"

            ec_ok, out_ok = Friedman.dispatch(String["data", "example", "--dataset", "denmark", "--budget-wall-ms", "30000"]; ctx = ctx)
            @test ec_ok == 0 && JSON3.read(out_ok)["status"] == "ok"

            dag_json = JSON3.write(Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[
                    Dict{String,Any}("id" => "d1", "op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark")),
                ],
            ))
            ec_dag, out_dag = Friedman.dispatch(String["run", "--spec", "-"]; ctx = ctx, stdin_io = IOBuffer(dag_json))
            @test ec_dag == 0 && JSON3.read(out_dag)["status"] == "ok"
        end
    end

    @testset "4. Distributed Burst Budget & Edge Paths (src/engine/distributed_burst.jl)" begin
        ctx = Friedman.ExecutionContext(; request_id = "jcc-dist")
        err_lt1 = try Friedman.check_distributed_budget(0, ctx); nothing catch ex; ex end
        @test err_lt1 isa Friedman.FrdcError && err_lt1.code == "usage/invalid-type"

        err_cpu = try Friedman.check_distributed_budget(Sys.CPU_THREADS + 5, ctx); nothing catch ex; ex end
        @test err_cpu isa Friedman.FrdcError && err_cpu.code == "usage/resource-limit-exceeded"
        @test err_cpu.suggested_patch !== nothing && !isempty(err_cpu.suggested_patch)

        ctx_low = Friedman.ExecutionContext(; request_id = "jcc-low", env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => "400"))
        err_ram = try Friedman.check_distributed_budget(1, ctx_low); nothing catch ex; ex end
        @test err_ram isa Friedman.FrdcError && err_ram.code == "usage/resource-limit-exceeded"
        @test err_ram.suggested_patch !== nothing

        ctx_ok = Friedman.ExecutionContext(; request_id = "jcc-ok", env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => "4096"))
        @test Friedman.check_distributed_budget(1, ctx_ok) === nothing

        err_mode = try Friedman.resolve_parallel_mode(:bogus, 1, ctx); nothing catch ex; ex end
        @test err_mode isa Friedman.FrdcError && err_mode.code == "usage/invalid-choice"

        # Default host RAM path (without explicit FRDC_WORKER_MEM_BUDGET_MB)
        ctx_no_env = Friedman.ExecutionContext(; request_id = "jcc-noenv", env = Dict{String,String}())
        if isempty(strip(get(ENV, "FRDC_WORKER_MEM_BUDGET_MB", "")))
            if Sys.total_memory() / (1024.0^2) < 32768.0
                err_host = try Friedman.check_distributed_budget(1, ctx_no_env); nothing catch ex; ex end
                @test err_host isa Friedman.FrdcError && err_host.code == "usage/resource-limit-exceeded"
            else
                @test Friedman.check_distributed_budget(1, ctx_no_env) === nothing
            end
        end
    end
end
