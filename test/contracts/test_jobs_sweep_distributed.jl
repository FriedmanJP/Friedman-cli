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

_jsd_repo_root()::String = normpath(joinpath(@__DIR__, "..", ".."))
_jsd_json_bytes(obj)::Vector{UInt8} = Vector{UInt8}(codeunits(JSON3.write(obj)))

function _jsd_find_compiler()::Union{Nothing,String}
    (Sys.isapple() && isfile("/usr/bin/cc")) && return "/usr/bin/cc"
    for cand in ("cc", "gcc", "clang")
        found = Sys.which(cand)
        found !== nothing && return found
    end
    return nothing
end

function _jsd_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    Sys.iswindows() && return ("\\\\.\\pipe\\frdc-jsd-$(getpid())-$(tag)-$(time_ns())", nothing)
    cand = joinpath(String(dir), "$(tag).sock")
    ncodeunits(cand) <= 90 && return (cand, nothing)
    sd = mktempdir("/tmp")
    return (joinpath(sd, "$(tag).sock"), sd)
end

function _jsd_wait_until(pred::Function; timeout_s::Float64 = 15.0, step_s::Float64 = 0.02)::Bool
    deadline = time() + timeout_s
    while time() < deadline
        pred() && return true
        yield(); sleep(step_s)
    end
    return pred()
end

function _jsd_run_cmd(
    exe::AbstractString,
    args::Vector{String};
    env_pairs::Vector{Pair{String,String}} = Pair{String,String}[],
    cwd::Union{Nothing,String} = nothing,
)
    out_buf, err_buf = IOBuffer(), IOBuffer()
    base_cmd = Cmd(vcat(String[String(exe)], args))
    cmd = isempty(env_pairs) ? base_cmd : addenv(base_cmd, env_pairs...)
    cmd = cwd === nothing ? cmd : Cmd(cmd; dir = cwd)
    t0 = time_ns()
    proc = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = out_buf, stderr = err_buf))
    return (
        exit_code = Int(proc.exitcode),
        termsignal = Int(proc.termsignal),
        stdout = String(take!(out_buf)),
        stderr = String(take!(err_buf)),
        elapsed_ms = Float64(time_ns() - t0) / 1.0e6,
    )
end

function _jsd_build_wrapper(repo_root::String, out_dir::String)
    script = joinpath(repo_root, "tools", "build_thin_wrapper.jl")
    jl_exe = Base.julia_cmd().exec[1]
    cmd = `$(jl_exe) --startup-file=no --project=$(repo_root) $(script) --output-dir $(out_dir) --strict`
    out_buf, err_buf = IOBuffer(), IOBuffer()
    proc = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = out_buf, stderr = err_buf))
    return (exit_code = Int(proc.exitcode), termsignal = Int(proc.termsignal), stdout = String(take!(out_buf)), stderr = String(take!(err_buf)))
end

function _jsd_v3_roundtrip(sock_path::AbstractString, msg_type::UInt8, payload; stream_id::UInt64 = UInt64(1))::Friedman.IPCFrame
    conn = Sockets.connect(String(sock_path))
    try
        Friedman.write_frame(conn, Friedman.IPCFrame(msg_type, payload; version = Friedman.FRDIPC_VERSION_3, stream_id = stream_id))
        rx = Friedman.read_frame(conn)
        rx === nothing && throw(ErrorException("EOF waiting for FRDIPC v3 reply"))
        return rx
    finally
        isopen(conn) && close(conn)
    end
end

function _jsd_wait_hello(sock_path::AbstractString; timeout_s::Float64 = 15.0)
    deadline, last_err = time() + timeout_s, nothing
    while time() < deadline
        try
            fr = _jsd_v3_roundtrip(sock_path, Friedman.MSG_HELLO, _jsd_json_bytes(Dict{String,Any}("client" => "test-jobs", "protocol_version" => 3)); stream_id = (UInt64(0x1) << 32) | UInt64(1))
            return (frame = fr, body = JSON3.read(String(copy(fr.payload))))
        catch ex
            last_err = ex; sleep(0.05)
        end
    end
    throw(ErrorException("Overwatch at '$(sock_path)' did not answer MSG_HELLO within $(timeout_s)s: $(last_err)"))
end

function _jsd_extract_worker_pids(ping::AbstractDict; ready_only::Bool = false)::Vector{Int}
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

function _jsd_wait_pool_ready(sock_path::AbstractString; timeout_s::Float64 = 90.0)::Union{Nothing,Dict{String,Any}}
    deadline = time() + timeout_s
    while time() < deadline
        p = try Friedman.daemon_ping(sock_path) catch; nothing end
        (p !== nothing && get(p, "overwatch", false) === true && !isempty(_jsd_extract_worker_pids(p; ready_only = true))) && return p
        sleep(0.2)
    end
    return nothing
end

@static if !Sys.iswindows()
    _jsd_sigkill_pid(pid::Int)::Bool = pid > 1 && ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(9)) == Cint(0)
    _jsd_pid_alive(pid::Int)::Bool = pid > 1 && ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(0)) == Cint(0)
else
    _jsd_sigkill_pid(pid::Int)::Bool = false
    _jsd_pid_alive(pid::Int)::Bool = false
end

_jsd_wait_pids_gone(pids::Vector{Int}; timeout_s::Float64 = 5.0)::Bool =
    _jsd_wait_until(() -> all(p -> !_jsd_pid_alive(p), pids); timeout_s = timeout_s, step_s = 0.05)

function _jsd_exec_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    @test env.status == "ok" && env.op == op_id && env.error === nothing
    parsed = assert_envelope_v2(Friedman.render_output(env, ctx))
    @test parsed["status"] == "ok" && parsed["op"] == op_id
    return env, parsed
end

function _jsd_kv_dict(env)::Dict{String,Any}
    out = Dict{String,Any}()
    tbls = get(env, "tables", Any[])
    isempty(tbls) && return out
    cols = tbls[1]["columns"]
    ks, vs = cols["key"], cols["value"]
    for i in eachindex(ks)
        out[String(ks[i])] = vs[i]
    end
    return out
end

function _jsd_heavy_cancel_dag(data_file::String)::Dict{String,Any}
    nodes = Any[]
    for k in 1:8
        node = Dict{String,Any}(
            "id" => "step_$(k)", "op" => "estimate.multivariate.bvar",
            "params" => Dict{String,Any}("data" => data_file, "lags" => 3, "sampler" => "gibbs", "n_draws" => 6000 + k, "burnin" => 1000),
        )
        k > 1 && (node["depends_on"] = String["step_$(k - 1)"])
        push!(nodes, node)
    end
    return Dict{String,Any}("schema_version" => 2, "seed" => 9505, "on_error" => "fail_fast", "nodes" => nodes)
end

function _jsd_stop_overwatch!(frdc_exe::String, sock_path::String, ow_proc, tracked_pids::Vector{Int})::Bool
    try _jsd_run_cmd(frdc_exe, String["daemon", "stop", "--socket", sock_path]; env_pairs = Pair{String,String}["FRDC_NO_AUTOSTART" => "1"]) catch; end
    exited = _jsd_wait_until(() -> !process_running(ow_proc); timeout_s = 15.0, step_s = 0.05)
    if !exited
        try kill(ow_proc) catch; end
        try wait(ow_proc) catch; end
    end
    if !Sys.iswindows()
        for p in tracked_pids
            _jsd_pid_alive(p) && _jsd_sigkill_pid(p)
        end
        ispath(sock_path) && rm(sock_path; force = true)
    end
    return exited
end

@testset "Contracts: CompiledEconomy Cache, Sweeps, Handle Compare, Budgets, Distributed & Async Jobs" begin
    @testset "1. CompiledEconomy IR Cache & Homotopy DSGE Sweep" begin
        Friedman.compiled_cache_clear!()
        st0 = Friedman.compiled_cache_stats()
        @test Int(st0["entries"]) == 0 && Int(st0["hits"]) == 0 && Int(st0["misses"]) == 0

        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "jsd-sweep", cwd = dir, data_root = dir, seed = UInt64(9101), rng = Random.Xoshiro(9101))

            _, p1 = _jsd_exec_ok(
                "sweep",
                Dict{String,Any}(
                    "preset" => "caldara_ez_rbc",
                    "grid" => Dict{String,Any}("beta" => Any[0.985, 0.99, 0.992, 0.995]),
                    "grid_mode" => "cartesian",
                    "solve_order" => 1,
                    "homotopy" => true,
                    "save_bundle" => "sweep_out.jld2",
                ),
                ctx,
            )
            @test length(p1["tables"]) == 1
            @test Int(p1["tables"][1]["nrows_total"]) == 4 && Int(p1["tables"][1]["nrows_returned"]) == 4
            @test all(s -> String(s) == "ok", p1["tables"][1]["columns"]["status"])
            @test isfile(joinpath(dir, "sweep_out.jld2"))
            @test length(Friedman.list_handle_keys("sweep_out.jld2"; ctx = ctx)) == 4
            st1 = Friedman.compiled_cache_stats()
            @test Int(st1["entries"]) >= 1

            # Second sweep reuses cached CompiledEconomy IR without recompiling
            _, p2 = _jsd_exec_ok(
                "sweep",
                Dict{String,Any}(
                    "preset" => "caldara_ez_rbc",
                    "grid" => Dict{String,Any}("beta" => Any[0.988, 0.993]),
                    "grid_mode" => "cartesian",
                    "solve_order" => 1,
                    "homotopy" => true,
                ),
                ctx,
            )
            @test length(p2["tables"]) == 1 && Int(p2["tables"][1]["nrows_total"]) == 2
            @test all(s -> String(s) == "ok", p2["tables"][1]["columns"]["status"])
            st2 = Friedman.compiled_cache_stats()
            @test Int(st2["hits"]) >= 1 && Int(st2["hits"]) > Int(st1["hits"])

            # General econometric op sweep (VAR lag grid)
            _, p_var = _jsd_exec_ok(
                "sweep",
                Dict{String,Any}(
                    "op" => "estimate.multivariate.var",
                    "base_params" => Dict{String,Any}("data" => ":denmark"),
                    "grid" => Dict{String,Any}("lags" => Any[1, 2, 3]),
                ),
                ctx,
            )
            @test length(p_var["tables"]) == 1
            @test Int(p_var["tables"][1]["nrows_total"]) == 3 && Int(p_var["tables"][1]["nrows_returned"]) == 3
            @test all(s -> String(s) == "ok", p_var["tables"][1]["columns"]["status"])

            # Issue #383: sweep --save-bundle defaults to :merge (preserving sibling keys),
            # while explicit --bundle-mode replace overwrites existing keys.
            _jsd_exec_ok("estimate.multivariate.var", Dict{String,Any}("data" => ":denmark", "lags" => 1), ctx; save = "shared_ws.jld2#sib_var1")
            _jsd_exec_ok("estimate.multivariate.var", Dict{String,Any}("data" => ":denmark", "lags" => 2), ctx; save = "shared_ws.jld2#sib_var2")
            _jsd_exec_ok(
                "sweep",
                Dict{String,Any}(
                    "op" => "estimate.multivariate.var",
                    "base_params" => Dict{String,Any}("data" => ":denmark"),
                    "grid" => Dict{String,Any}("lags" => Any[1, 2]),
                    "save_bundle" => "shared_ws.jld2",
                ),
                ctx,
            )
            merged_keys = Set(String.(Friedman.list_handle_keys("shared_ws.jld2"; ctx = ctx)))
            @test "sib_var1" in merged_keys && "sib_var2" in merged_keys
            @test "pt_0001" in merged_keys && "pt_0002" in merged_keys
            @test length(merged_keys) == 4
            @test Friedman.load_handle("shared_ws.jld2#sib_var1"; ctx = ctx) isa MacroEconometricModels.VARModel

            _jsd_exec_ok(
                "sweep",
                Dict{String,Any}(
                    "op" => "estimate.multivariate.var",
                    "base_params" => Dict{String,Any}("data" => ":denmark"),
                    "grid" => Dict{String,Any}("lags" => Any[3]),
                    "save_bundle" => "shared_ws.jld2",
                    "bundle_mode" => "replace",
                ),
                ctx,
            )
            replaced_keys = Set(String.(Friedman.list_handle_keys("shared_ws.jld2"; ctx = ctx)))
            @test replaced_keys == Set(["pt_0001"])
        end
    end

    @testset "2. Multi-Handle Comparison (handle.compare)" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "jsd-compare", cwd = dir, data_root = dir, seed = UInt64(9201), rng = Random.Xoshiro(9201))
            _jsd_exec_ok("estimate.multivariate.var", Dict{String,Any}("data" => ":denmark", "lags" => 1), ctx; save = "var1.jld2")
            _jsd_exec_ok("estimate.multivariate.var", Dict{String,Any}("data" => ":denmark", "lags" => 2), ctx; save = "var2.jld2")

            _, p_cmp = _jsd_exec_ok("handle.compare", Dict{String,Any}("handles" => String["var1.jld2", "var2.jld2"]), ctx)
            @test !isempty(p_cmp["tables"])
            tbl = p_cmp["tables"][1]
            cols, nrows = tbl["columns"], Int(tbl["nrows_total"])
            @test nrows >= 1
            for req_col in ("metric", "h1", "h2", "delta_2_1")
                @test haskey(cols, req_col)
            end
            checked = 0
            for i in 1:nrows
                v1, v2, dv = cols["h1"][i], cols["h2"][i], cols["delta_2_1"][i]
                if v1 isa Real && v2 isa Real && dv isa Real && isfinite(Float64(v1)) && isfinite(Float64(v2)) && isfinite(Float64(dv))
                    @test isapprox(Float64(dv), Float64(v2) - Float64(v1); atol = 1e-6, rtol = 1e-6)
                    checked += 1
                end
            end
            @test checked >= 1
        end
    end

    @testset "3. Scout Mode, Checkpoint/Resume & Agent Budgets" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "jsd-scout", cwd = dir, data_root = dir, seed = UInt64(9301), rng = Random.Xoshiro(9301))
            _jsd_exec_ok("structural.preset", Dict{String,Any}("name" => "caldara_ez_rbc"), ctx; save = "ez_econ.jld2")
            _jsd_exec_ok("structural.solve", Dict{String,Any}("handle" => "ez_econ.jld2", "solver" => "klein", "order" => 1), ctx; save = "ez_sol1.jld2")
            _jsd_exec_ok("structural.simulate", Dict{String,Any}("handle" => "ez_sol1.jld2", "periods" => 35, "burn" => 10), ctx; save = "ez_sim.jld2")
            _jsd_exec_ok(
                "structural.priors",
                Dict{String,Any}(
                    "spec" => Dict{String,Any}(
                        "marginals" => Any[
                            Dict{String,Any}("param" => "rho_z", "dist" => "BetaMS", "mean" => 0.90, "std" => 0.05),
                            Dict{String,Any}("param" => "sigma_z", "dist" => "InvGamma1MS", "mean" => 0.01, "std" => 0.01),
                        ],
                    ),
                ),
                ctx;
                save = "ez_priors.jld2",
            )
            _jsd_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_econ.jld2", "data" => "ez_sim.jld2", "cols" => String["C"], "observe" => "C",
                    "priors" => "ez_priors.jld2", "param_names" => String["rho_z", "sigma_z"],
                    "theta0" => Float64[0.95, 0.01], "measurement_error" => Float64[0.005], "problem_only" => true,
                ),
                ctx;
                save = "ez_prob.jld2",
            )

            _, p_scout = _jsd_exec_ok(
                "structural.estimate",
                Dict{String,Any}("economy" => "ez_prob.jld2", "estimator" => "rwmh", "scout" => true),
                ctx,
            )
            @test !isempty(p_scout["tables"])

            _, p_ckpt = _jsd_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_prob.jld2", "estimator" => "rwmh",
                    "estimator_opts" => Dict{String,Any}("n_draws" => 8, "burnin" => 4),
                    "checkpoint_to" => "est_ckpt.jld2",
                ),
                ctx,
            )
            @test !isempty(p_ckpt["tables"]) && isfile(joinpath(dir, "est_ckpt.jld2"))

            _, p_resume = _jsd_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_prob.jld2", "estimator" => "rwmh",
                    "estimator_opts" => Dict{String,Any}("n_draws" => 8, "burnin" => 4),
                    "resume_from" => "est_ckpt.jld2",
                ),
                ctx,
            )
            @test !isempty(p_resume["tables"])

            # Verify --budget-wall-ms 0 triggers env/budget-exceeded (exit_code == 6)
            b_code, b_out = Friedman.dispatch(String["--budget-wall-ms", "0", "estimate", "multivariate", "var", "--data", ":denmark", "--lags", "2"])
            b_env = assert_envelope_v2(b_out)
            @test b_code == 6 && b_env["status"] == "error" && b_env["error"] !== nothing
            @test String(b_env["error"]["code"]) == "env/budget-exceeded" && Int(b_env["error"]["exit_code"]) == 6
        end
    end

    @testset "4. Optional Distributed L3 Burst Mode" begin
        # Verify in a clean Julia process (without ParallelTestRunner's own Distributed import)
        # that loading Friedman and running :auto / :threads never loads Distributed.
        repo_root = normpath(joinpath(@__DIR__, "..", ".."))
        probe_expr = """
        using Friedman
        c = Friedman.ExecutionContext(; request_id="probe", seed=UInt64(9401))
        b0 = Friedman.distributed_loaded()
        r1 = Friedman.resolve_parallel_mode(:auto, 0, c)
        r2 = Friedman.resolve_parallel_mode(:threads, 0, c)
        b1 = Friedman.distributed_loaded()
        try Friedman.check_distributed_budget(999, c) catch end
        b2 = Friedman.distributed_loaded()
        println(b0, ",", b1, ",", b2, ",", r1.mode, ",", r2.mode)
        """
        jl_exe = Base.julia_cmd().exec[1]
        probe_out = strip(read(`$(jl_exe) --startup-file=no --project=$(repo_root) -e $(probe_expr)`, String))
        @test probe_out == "false,false,false,threads,threads"

        ctx_def = Friedman.ExecutionContext(; request_id = "jsd-dist", seed = UInt64(9401))
        r_auto = Friedman.resolve_parallel_mode(:auto, 0, ctx_def)
        @test r_auto.mode === :threads && r_auto.workers == 0 && r_auto.mems_ext_available === false
        r_thr = Friedman.resolve_parallel_mode(:threads, 0, ctx_def)
        @test r_thr.mode === :threads && r_thr.workers == 0 && r_thr.mems_ext_available === false

        err_big = try Friedman.check_distributed_budget(999, ctx_def); nothing catch ex; ex end
        @test err_big isa Friedman.FrdcError && err_big.code == "usage/resource-limit-exceeded" && err_big.exit_code == 2

        low_ctx = Friedman.ExecutionContext(; request_id = "jsd-dist-low", env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => "512"))
        err_low = try Friedman.check_distributed_budget(1, low_ctx); nothing catch ex; ex end
        @test err_low isa Friedman.FrdcError && err_low.code == "usage/resource-limit-exceeded" && err_low.exit_code == 2

        big_budget_ctx = Friedman.ExecutionContext(;
            request_id = "jsd-dist-big",
            env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => "4096"),
            unsafe_allow_heavy = true,
        )
        r_dist = Friedman.resolve_parallel_mode(:distributed, 2, big_budget_ctx)
        @test r_dist.mode === :distributed && r_dist.workers == 2 && r_dist.mems_ext_available === true
        @test Base.get_extension(MacroEconometricModels, :MacroEconometricModelsDistributedExt) !== nothing

        # Live 1-worker Distributed burst round-trip + deterministic worker teardown
        burst_n = Friedman.with_distributed_burst(1, big_budget_ctx) do pids
            return length(pids)
        end
        @test burst_n == 1
    end

    @testset "5. Live Overwatch Async Job Lifecycle & WAL Replay" begin
        compiler = _jsd_find_compiler()
        if compiler === nothing
            @test compiler === nothing
        else
            repo_root = _jsd_repo_root()
            mktempdir() do dir
                stage_dir = joinpath(dir, "stage")
                build_res = _jsd_build_wrapper(repo_root, stage_dir)
                if build_res.exit_code != 0
                    @error "build_thin_wrapper.jl failed" stdout = build_res.stdout stderr = build_res.stderr
                end
                @test build_res.termsignal == 0 && build_res.exit_code == 0

                frdc_exe = joinpath(stage_dir, "bin", "frdc" * (Sys.iswindows() ? ".exe" : ""))
                @test isfile(frdc_exe) && filesize(frdc_exe) > 0

                state_dir = joinpath(dir, "ow_state")
                mkpath(state_dir)
                Friedman.save_handle(fixture_ts_data(), "cancel_ts.jld2"; ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(9501)))

                sock1, extra1 = _jsd_short_socket(dir, "owj1")
                ow_env = Pair{String,String}["FRDC_JULIA" => Base.julia_cmd().exec[1], "FRDC_STATE_DIR" => state_dir, "OPENBLAS_NUM_THREADS" => "1"]
                ow_cmd1 = addenv(Cmd(String[frdc_exe, "__overwatch", "--socket", sock1, "--workers", "1", "--threads", "2", "--idle-seconds", "60"]), ow_env...)
                ow_proc1 = run(pipeline(ignorestatus(ow_cmd1); stdin = devnull, stdout = IOBuffer(), stderr = IOBuffer()); wait = false)
                stopped1, pids1 = false, Int[]

                try
                    h1 = _jsd_wait_hello(sock1; timeout_s = 15.0)
                    @test h1.frame.msg_type === Friedman.MSG_HELLO_ACK && h1.body["overwatch"] === true
                    ready1 = _jsd_wait_pool_ready(sock1; timeout_s = 90.0)
                    @test ready1 !== nothing
                    pids1 = _jsd_extract_worker_pids(ready1)

                    cli_env = Pair{String,String}["FRDC_SOCKET" => sock1, "FRDC_DAEMON" => "1", "FRDC_NO_AUTOSTART" => "1", "FRDC_DATA_ROOT" => dir]

                    # Submit 2 async jobs via C99 `frdc job submit`
                    s1 = _jsd_run_cmd(frdc_exe, String["job", "submit", "--socket", sock1, "--agent-id", "jsd-agent", "--", "data", "example", "--dataset", "denmark"]; env_pairs = cli_env, cwd = dir)
                    @test s1.termsignal == 0 && s1.exit_code == 0
                    kv1 = _jsd_kv_dict(assert_envelope_v2(s1.stdout))
                    jid1 = String(kv1["job_id"])
                    @test startswith(jid1, "job_")

                    s2 = _jsd_run_cmd(frdc_exe, String["job", "submit", "--socket", sock1, "--agent-id", "jsd-agent", "--", "estimate", "multivariate", "var", "--data", ":denmark", "--lags", "2"]; env_pairs = cli_env, cwd = dir)
                    @test s2.termsignal == 0 && s2.exit_code == 0
                    kv2 = _jsd_kv_dict(assert_envelope_v2(s2.stdout))
                    jid2 = String(kv2["job_id"])
                    @test startswith(jid2, "job_") && jid2 != jid1

                    # `frdc job status` & `frdc job list`
                    st_res = _jsd_run_cmd(frdc_exe, String["job", "status", "--socket", sock1, jid1]; env_pairs = cli_env, cwd = dir)
                    @test st_res.termsignal == 0 && st_res.exit_code == 0
                    @test String(_jsd_kv_dict(assert_envelope_v2(st_res.stdout))["job_id"]) == jid1

                    ls_res = _jsd_run_cmd(frdc_exe, String["job", "list", "--socket", sock1, "--agent-id", "jsd-agent", "--limit", "20"]; env_pairs = cli_env, cwd = dir)
                    @test ls_res.termsignal == 0 && ls_res.exit_code == 0
                    ls_env = assert_envelope_v2(ls_res.stdout)
                    listed_ids = Set(String[String(x) for x in ls_env["tables"][1]["columns"]["job_id"]])
                    @test jid1 in listed_ids && jid2 in listed_ids

                    # Zero-polling `frdc job wait --all --emit-result`
                    w_res = _jsd_run_cmd(frdc_exe, String["job", "wait", "--socket", sock1, jid1, jid2, "--all", "--timeout-ms", "30000", "--emit-result"]; env_pairs = cli_env, cwd = dir)
                    @test w_res.termsignal == 0 && w_res.exit_code == 0
                    w_env = assert_envelope_v2(w_res.stdout)
                    @test w_env["meta"]["timed_out"] === false
                    w_cols = w_env["tables"][1]["columns"]
                    @test Int(w_env["tables"][1]["nrows_total"]) == 2
                    for i in 1:2
                        @test String(w_cols["state"][i]) == "succeeded" && Int(w_cols["exit_code"][i]) == 0
                        @test assert_envelope_v2(String(w_cols["result"][i]))["status"] == "ok"
                    end

                    # `frdc job result`
                    r_res = _jsd_run_cmd(frdc_exe, String["job", "result", "--socket", sock1, jid1]; env_pairs = cli_env, cwd = dir)
                    @test r_res.termsignal == 0 && r_res.exit_code == 0
                    r_env = assert_envelope_v2(r_res.stdout)
                    @test String(_jsd_kv_dict(r_env)["state"]) == "succeeded"
                    @test assert_envelope_v2(String(r_env["reports"]["json"]))["op"] == "data.example"

                    # Submit heavy chained DAG and cancel via `frdc job cancel`
                    dag_json = JSON3.write(_jsd_heavy_cancel_dag("cancel_ts.jld2"))
                    s3 = _jsd_run_cmd(frdc_exe, String["job", "submit", "--socket", sock1, "--agent-id", "jsd-agent", "--", "run", "--spec", dag_json]; env_pairs = cli_env, cwd = dir)
                    @test s3.termsignal == 0 && s3.exit_code == 0
                    jid3 = String(_jsd_kv_dict(assert_envelope_v2(s3.stdout))["job_id"])

                    c_res = _jsd_run_cmd(frdc_exe, String["job", "cancel", "--socket", sock1, jid3, "--reason", "contract_cancel"]; env_pairs = cli_env, cwd = dir)
                    @test c_res.termsignal == 0 && c_res.exit_code == 0
                    c_kv = _jsd_kv_dict(assert_envelope_v2(c_res.stdout))
                    @test String(c_kv["job_id"]) == jid3 && String(c_kv["state"]) in ("cancelled", "succeeded", "failed")

                    wal_path = joinpath(state_dir, "journal.wal")
                    @test isfile(wal_path) && filesize(wal_path) > 0

                    pids1 = _jsd_extract_worker_pids(Friedman.daemon_ping(sock1))
                    stopped1 = _jsd_stop_overwatch!(frdc_exe, sock1, ow_proc1, pids1)
                    @test stopped1
                    if !Sys.iswindows()
                        @test !ispath(sock1) && _jsd_wait_pids_gone(pids1; timeout_s = 5.0)
                    end
                finally
                    !stopped1 && _jsd_stop_overwatch!(frdc_exe, sock1, ow_proc1, pids1)
                    extra1 !== nothing && isdir(extra1) && rm(extra1; recursive = true, force = true)
                end

                # Seed an orphaned running WAL entry & restart Overwatch to verify env/broker-restarted replay
                orphan_id = "job_0000deadbeef_00000099"
                open(joinpath(state_dir, "journal.wal"), "a") do io
                    write(
                        io,
                        JSON3.write(Dict{String,Any}(
                            "ts_ms" => 1700000000000, "job_id" => orphan_id, "state" => "running",
                            "agent_id" => "replay-agent", "lane" => 2, "op" => "estimate.multivariate.var",
                            "created_ms" => 1700000000000, "started_ms" => 1700000000001, "finished_ms" => 0,
                            "exit_code" => 0, "error_code" => "", "result_path" => "",
                        )),
                        '\n',
                    )
                end

                sock2, extra2 = _jsd_short_socket(dir, "owj2")
                ow_cmd2 = addenv(Cmd(String[frdc_exe, "__overwatch", "--socket", sock2, "--workers", "1", "--threads", "2", "--idle-seconds", "60"]), ow_env...)
                ow_proc2 = run(pipeline(ignorestatus(ow_cmd2); stdin = devnull, stdout = IOBuffer(), stderr = IOBuffer()); wait = false)
                stopped2, pids2 = false, Int[]

                try
                    h2 = _jsd_wait_hello(sock2; timeout_s = 15.0)
                    @test h2.frame.msg_type === Friedman.MSG_HELLO_ACK && h2.body["overwatch"] === true

                    cli_env2 = Pair{String,String}["FRDC_SOCKET" => sock2, "FRDC_DAEMON" => "1", "FRDC_NO_AUTOSTART" => "1"]
                    rep_res = _jsd_run_cmd(frdc_exe, String["job", "status", "--socket", sock2, orphan_id]; env_pairs = cli_env2, cwd = dir)
                    @test rep_res.termsignal == 0 && rep_res.exit_code == 0
                    rep_kv = _jsd_kv_dict(assert_envelope_v2(rep_res.stdout))
                    @test String(rep_kv["job_id"]) == orphan_id
                    @test String(rep_kv["state"]) == "failed"
                    @test Int(rep_kv["exit_code"]) == 6
                    @test String(rep_kv["error_code"]) == "env/broker-restarted"

                    pids2 = try _jsd_extract_worker_pids(Friedman.daemon_ping(sock2)) catch; Int[] end
                    stopped2 = _jsd_stop_overwatch!(frdc_exe, sock2, ow_proc2, pids2)
                    @test stopped2
                    if !Sys.iswindows()
                        @test !ispath(sock2) && _jsd_wait_pids_gone(pids2; timeout_s = 5.0)
                    end
                finally
                    !stopped2 && _jsd_stop_overwatch!(frdc_exe, sock2, ow_proc2, pids2)
                    extra2 !== nothing && isdir(extra2) && rm(extra2; recursive = true, force = true)
                end
            end
        end
    end
end
