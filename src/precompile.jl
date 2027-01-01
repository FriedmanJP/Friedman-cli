# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

_pc_ctx(dir::String, env::Dict{String,String})::ExecutionContext =
    ExecutionContext(; cwd = dir, data_root = dir, env = env, stdout_io = IOBuffer(), stderr_io = IOBuffer())

function _pc_ok(args::Vector{String}, dir::String, env::Dict{String,String}; stdin_io::Union{Nothing,IO} = nothing)::String
    rc, out = dispatch(args; ctx = _pc_ctx(dir, env), stdin_io = stdin_io === nothing ? IOBuffer() : stdin_io)
    rc == 0 || throw(FrdcError("internal/unexpected", "Precompile dispatch failed (rc=$(rc)) for '$(join(args, ' '))': $(first(out, 240))"))
    return out
end

function _pc_reset_state!(lock_paths::Tuple{Vararg{String}})::Nothing
    for p in lock_paths; try rm(_sidecar_lock_path(p); force = true) catch; end; end
    cache_clear!(GLOBAL_CACHE)
    lock(st -> (empty!(st.inflight); st.hits = 0; st.misses = 0; st.evictions = 0; st.coalesced = 0; st.generation = UInt64(0)), GLOBAL_CACHE.state)
    compute_dedup_clear!(GLOBAL_COMPUTE_DEDUP)
    lock(st -> (empty!(st.inflight); st.hits = 0; st.misses = 0; st.coalesced = 0; st.evictions = 0; st.generation = UInt64(0)), GLOBAL_COMPUTE_DEDUP.state)
    compiled_cache_clear!(GLOBAL_COMPILED_CACHE)
    for c in (_FILE_DIGEST_CACHE, _DAEMON_MCP_TOOLS_CACHE, _REPORT_KWARG_CACHE, _PE_KWARG_CACHE)
        lock(empty!, c)
    end
    lock(st -> (empty!(st.entries); st.clock = UInt64(0)), _STAT_INFO_CACHE)
    lock(st -> (st.active_compute = 0; st.total_requests = 0), GLOBAL_SCHEDULER)
    _REQ_COUNTER[] = UInt64(0); _STAGE_SEQ[] = UInt64(0); _SPILL_SEQ[] = UInt64(0)
    for _ in 1:4; yield(); end
    return nothing
end

@noinline function _precompile_workload!()::Nothing
    env = Dict{String,String}()
    rng = Random.Xoshiro(0)
    mktempdir() do raw_dir
        d = isdir(raw_dir) ? realpath(raw_dir) : raw_dir
        ts_csv, panel_csv = joinpath(d, "ts.csv"), joinpath(d, "panel.csv")
        m_jld2, ws_jld2, irf_jld2 = joinpath(d, "var.jld2"), joinpath(d, "ws.jld2"), joinpath(d, "irf.jld2")
        dsl_path, econ_jld2 = joinpath(d, "ar1.jl"), joinpath(d, "econ.jld2")
        try
            # 1. Pure-Base RFC-4180 CSV & container loaders (24x2 TS + 12x4 Panel)
            x1, x2 = Vector{Float64}(undef, 24), Vector{Float64}(undef, 24)
            x1[1] = 0.5; x2[1] = -0.3
            @inbounds for t in 2:24
                x1[t] = 0.55 * x1[t - 1] + 0.10 * x2[t - 1] + 0.25 * randn(rng)
                x2[t] = -0.05 * x1[t - 1] + 0.50 * x2[t - 1] + 0.25 * randn(rng)
            end
            write_csv_columns(ts_csv, (y1 = x1, y2 = x2))
            read_csv_columns(ts_csv)
            write_csv_columns(panel_csv, (
                id = repeat(1:3; inner = 4), time = repeat(1:4; outer = 3),
                y = randn(rng, 12), x = randn(rng, 12),
            ))
            io_ctx = _pc_ctx(d, env)
            load_timeseries_input(ts_csv; ctx = io_ctx)
            load_matrix_input(ts_csv; ctx = io_ctx)
            load_vector_input(ts_csv; ctx = io_ctx)
            load_panel_input(panel_csv; ctx = io_ctx)

            # 2. CLI parser, --version, 4-depth schema & RFC 6902 self-heal error path
            _pc_ok(["--version"], d, env)
            _pc_ok(["--version", "--format", "text"], d, env)
            _pc_ok(["schema"], d, env)
            _pc_ok(["schema", "--pillar", "multivariate"], d, env)
            _pc_ok(["schema", "--op", "estimate.multivariate.var"], d, env)
            _pc_ok(["schema", "--search", "var"], d, env)
            rc_err, _ = dispatch(["estimate", "multivariate", "var", "--data", ":denmark", "--lagz", "1"]; ctx = _pc_ctx(d, env), stdin_io = IOBuffer())
            rc_err == 2 || throw(FrdcError("internal/unexpected", "Precompile self-heal check returned rc=$(rc_err)"))

            # 3. Thin MEM glue across Data, Regression, Multivariate, TimeSeries & Reporting
            _pc_ok(["data", "example", "--dataset", "stackloss"], d, env)
            _pc_ok(["estimate", "regression", "reg", "--data", ":stackloss", "--depvar", "stack.loss"], d, env)
            _pc_ok(["estimate", "multivariate", "var", "--data", ts_csv, "--lags", "1", "--save", m_jld2], d, env)
            _pc_ok(["estimate", "multivariate", "var", "--data", ts_csv, "--lags", "1", "--table-layout", "rows", "--save", ws_jld2 * "#v1"], d, env)
            frdc_build_info()
            _pc_ok(["handle", "info", "--handle", m_jld2], d, env)
            _pc_ok(["handle", "keys", "--handle", ws_jld2], d, env)
            _pc_ok(["handle", "show", "--handle", ws_jld2 * "#v1"], d, env)
            _pc_ok(["handle", "export-script", "--handle", m_jld2], d, env)
            _pc_ok(["identify", "cholesky", "--handle", m_jld2, "--slice-view", "impact_matrix"], d, env)
            _pc_ok(["irf", "--handle", m_jld2, "--horizons", "4", "--save", irf_jld2], d, env)
            _pc_ok(["filter", "hp", "--data", ts_csv, "--out-format", "csv"], d, env)
            _pc_ok(["report", "--handle", m_jld2, "--backend", "text"], d, env)
            normalize_upstream_report(load_handle(irf_jld2; ctx = io_ctx), "h=1 0.1\nh=2 0.2", :text)

            # 4. Structural zero-eval DSL sandbox, JSON builder & decoupled linear 1-eq solve
            write(dsl_path, "@model _pc_ar1 linear=true begin\n    @parameters begin\n        rho = 0.85\n        sigma = 0.01\n    end\n    @variables y\n    @shocks eps\n    @equations begin\n        y[t] = rho * y[t - 1] + sigma * eps[t]\n    end\nend\n")
            _pc_ok(["structural", "build", "--dsl", dsl_path, "--save", econ_jld2], d, env)
            _pc_ok(["structural", "solve", "--handle", econ_jld2, "--solver", "gensys"], d, env)
            build_economy_from_json(Dict{String,Any}(
                "name" => "pc_json", "linear" => true, "compile_now" => false,
                "parameters" => Dict{String,Any}("beta" => 0.99, "rho" => 0.8),
                "variables" => Any["y", "a"], "shocks" => Any["eps_a"],
                "equations" => Any["y[t] == beta * E_expect(y[t+1]) + a[t]", "a[t] == rho * a[t-1] + eps_a[t]"],
            ))

            # 5. 2-node $step DAG, FRDIPC v2/v3 framing & MCP handshake over IOBuffer
            dag_json = JSON3.write(Dict{String,Any}(
                "schema_version" => 2, "seed" => 42, "on_error" => "fail_fast",
                "nodes" => Any[
                    Dict{String,Any}("id" => "v", "op" => "estimate.multivariate.var", "params" => Dict{String,Any}("data" => ts_csv, "lags" => 1)),
                    Dict{String,Any}("id" => "r", "op" => "irf", "params" => Dict{String,Any}("handle" => "\$v", "horizons" => 4)),
                ],
            ))
            _pc_ok(["run", "--spec", dag_json], d, env)
            ipc_buf = IOBuffer()
            write_frame(ipc_buf, IPCFrame(MSG_PING, "{}"; req_id = 1, version = FRDIPC_VERSION))
            write_frame(ipc_buf, IPCFrame(MSG_HELLO, "{}"; req_id = 2, version = FRDIPC_VERSION_3, stream_id = 2, deadline_ms = 1000))
            seekstart(ipc_buf); read_frame(ipc_buf); read_frame(ipc_buf)
            mcp_in = IOBuffer(
                "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"clientInfo\":{\"name\":\"precompile\",\"version\":\"1.0\"},\"capabilities\":{}}}\n" *
                "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n" *
                "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}\n" *
                "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"resources/list\"}\n",
            )
            _pc_ok(["serve", "--mcp", "--mode", "all"], d, env; stdin_io = mcp_in)
        finally
            _pc_reset_state!((ts_csv, panel_csv, m_jld2, ws_jld2, irf_jld2, dsl_path, econ_jld2))
        end
    end
    return nothing
end

if ccall(:jl_generating_output, Cint, ()) == 1 &&
   !(lowercase(strip(get(ENV, "FRDC_PRECOMPILE_WORKLOAD", "1"))) in ("0", "false", "no"))
    ccall(:jl_tag_newly_inferred_enable, Cvoid, ())
    try
        _precompile_workload!()
    finally
        ccall(:jl_tag_newly_inferred_disable, Cvoid, ())
    end
end
