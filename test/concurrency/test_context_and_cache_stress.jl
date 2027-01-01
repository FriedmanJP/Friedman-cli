# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using LinearAlgebra
using Logging
using SHA
using JSON3
using JLD2
using MacroEconometricModels
using Friedman

const _CC_MEM = MacroEconometricModels

function _cc_canonical_envelope(raw_json::AbstractString)::String
    s = replace(
        String(raw_json),
        r"\"elapsed_ms\":[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?" => "\"elapsed_ms\":0",
    )
    return replace(s, r"\"timestamp\":\"[^\"]*\"" => "\"timestamp\":\"\"")
end

function _cc_sha256_hex(s::AbstractString)::String
    return bytes2hex(SHA.sha256(Vector{UInt8}(codeunits(String(s)))))
end

function _cc_file_sha256(path::AbstractString)::String
    return open(String(path), "r") do io
        bytes2hex(SHA.sha256(io))
    end
end

function _cc_wait_ready(ready::Threads.Atomic{Int}, target::Int; timeout_s::Float64 = 15.0)::Nothing
    deadline = time() + timeout_s
    while ready[] < target && time() < deadline
        yield()
        sleep(0.001)
    end
    return nothing
end

function _cc_isolated_workload(i::Int)::Tuple{String,Dict{String,Any},Union{Nothing,String}}
    slot = mod1(i, 5)
    if slot == 1
        return ("estimate.multivariate.var", Dict{String,Any}("data" => "shared_ts.jld2", "lags" => 2), nothing)
    elseif slot == 2
        return (
            "estimate.multivariate.bvar",
            Dict{String,Any}(
                "data" => "shared_ts.jld2",
                "lags" => 2,
                "n_draws" => 30,
                "burnin" => 10,
                "prior" => "diffuse",
            ),
            nothing,
        )
    elseif slot == 3
        return (
            "data.simulate",
            Dict{String,Any}("dgp" => "var", "n_obs" => 60, "burn" => 20),
            nothing,
        )
    elseif slot == 4
        return (
            "structural.solve",
            Dict{String,Any}(
                "handle" => "shared_rbc.jld2",
                "solver" => "klein",
                "order" => 1,
                "steady_state" => "shared_rbc_ss.jld2",
            ),
            nothing,
        )
    else
        plot_name = "iso_plot_$(i).svg"
        return (
            "plot",
            Dict{String,Any}("handle" => "shared_var.jld2", "out" => plot_name),
            plot_name,
        )
    end
end

function _cc_run_isolated_task(
    i::Int,
    dir::String,
    barrier::Base.Event,
    ready::Threads.Atomic{Int},
)
    seed_u64 = UInt64(5000 + i)
    req_id = "iso-ctx-$(i)"
    ctx = Friedman.ExecutionContext(;
        request_id = req_id,
        cwd = dir,
        data_root = dir,
        seed = seed_u64,
        rng = Random.Xoshiro(seed_u64),
        log_level = Logging.Warn,
    )
    op_id, params, plot_name = _cc_isolated_workload(i)

    Threads.atomic_add!(ready, 1)
    wait(barrier)

    return Friedman.with_execution_context(ctx) do
        active_before = Friedman.current_ctx()
        before_ok = (active_before === ctx) &&
                    (active_before.request_id == req_id) &&
                    (active_before.seed == seed_u64)

        print(active_before.stdout_io, "[STDOUT-BEGIN:$(i)]\n")
        @warn "[WARN-SENTINEL:$(i)]"
        @error "[STDERR-SENTINEL:$(i)]"

        env = Friedman.execute_op(op_id, params, ctx)
        raw_json = Friedman.render_output(env, ctx)

        active_after = Friedman.current_ctx()
        after_ok = (active_after === ctx) &&
                   (active_after.request_id == req_id) &&
                   (active_after.seed == seed_u64)
        print(active_after.stdout_io, raw_json, "\n[STDOUT-END:$(i)]\n")

        return (
            idx = i,
            op = op_id,
            req_id = req_id,
            seed = seed_u64,
            before_ok = before_ok,
            after_ok = after_ok,
            status = env.status,
            raw_json = raw_json,
            stdout_text = String(take!(ctx.stdout_io)),
            stderr_text = String(take!(ctx.stderr_io)),
            plot_name = plot_name,
        )
    end
end

function _cc_run_det_task(
    label::String,
    op_id::String,
    params::Dict{String,Any},
    seed_u64::UInt64,
    dir::String,
    barrier::Union{Nothing,Base.Event},
    ready::Union{Nothing,Threads.Atomic{Int}},
)
    ctx = Friedman.ExecutionContext(;
        request_id = "det-1t16t-$(label)",
        cwd = dir,
        data_root = dir,
        seed = seed_u64,
        rng = Random.Xoshiro(seed_u64),
        log_level = Logging.Warn,
    )
    if ready !== nothing
        Threads.atomic_add!(ready, 1)
    end
    if barrier !== nothing
        wait(barrier)
    end
    env = Friedman.execute_op(op_id, params, ctx)
    raw_json = Friedman.render_output(env, ctx)
    parsed = JSON3.read(raw_json)
    canon_sha = _cc_sha256_hex(_cc_canonical_envelope(raw_json))
    tables_sha = _cc_sha256_hex(JSON3.write(parsed["tables"]))
    return (
        label = label,
        op = op_id,
        status = env.status,
        raw_json = raw_json,
        canon_sha = canon_sha,
        tables_sha = tables_sha,
    )
end

function _cc_build_heavy_var_model(seed::UInt64, k_vars::Int, t_obs::Int, p_lags::Int)
    rng = Random.Xoshiro(seed)
    A = Matrix{Float64}(0.35 * I, k_vars, k_vars)
    for j in 1:(k_vars - 1)
        A[j, j + 1] = 0.05
    end
    B0 = Matrix{Float64}(I, k_vars, k_vars)
    sim = _CC_MEM.dgp_var(rng; A = A, B0 = B0, T = t_obs, burn = 60)
    ts = _CC_MEM.TimeSeriesData(
        sim.Y;
        varnames = String["v$(j)" for j in 1:k_vars],
        frequency = _CC_MEM.Quarterly,
    )
    return _CC_MEM.estimate_var(ts, p_lags)
end

function _cc_build_bundle_var_model(idx::Int)
    rng = Random.Xoshiro(UInt64(9100 + idx))
    A = [0.45 0.08; 0.05 0.35]
    B0 = [1.0 0.0; 0.25 1.0]
    sim = _CC_MEM.dgp_var(rng; A = A, B0 = B0, T = 70, burn = 30)
    ts = _CC_MEM.TimeSeriesData(
        sim.Y;
        varnames = String["b$(idx)_x", "b$(idx)_y"],
        frequency = _CC_MEM.Quarterly,
    )
    return _CC_MEM.estimate_var(ts, 1)
end

@testset "Concurrency Tier 3: ExecutionContext Isolation, Bit-Exact 1T==16T Determinism & Cache/JLD2 Stress" begin
    mktempdir() do dir
        setup_ctx = Friedman.ExecutionContext(;
            request_id = "cc-setup",
            cwd = dir,
            data_root = dir,
            seed = UInt64(4200),
            rng = Random.Xoshiro(4200),
        )
        Friedman.save_handle(fixture_ts_data(), "shared_ts.jld2"; ctx = setup_ctx)
        Friedman.save_handle(fixture_var_fit(), "shared_var.jld2"; ctx = setup_ctx)
        Friedman.save_handle(fixture_rbc_economy(), "shared_rbc.jld2"; ctx = setup_ctx)
        ss_env = Friedman.execute_op(
            "structural.steady-state",
            Dict{String,Any}("handle" => "shared_rbc.jld2"),
            setup_ctx;
            save = "shared_rbc_ss.jld2",
        )
        @test ss_env.status == "ok"

        @testset "1. K=16 concurrent ExecutionContext isolation across 5 real-MEMs operations" begin
            K = 16
            barrier = Base.Event()
            ready = Threads.Atomic{Int}(0)
            tasks = [
                Threads.@spawn _cc_run_isolated_task(i, dir, barrier, ready)
                for i in 1:K
            ]
            _cc_wait_ready(ready, K)
            notify(barrier)
            results = fetch.(tasks)

            bvar_table_hashes = String[]
            sim_table_hashes = String[]

            for r in results
                @test r.before_ok
                @test r.after_ok
                @test r.status == "ok"
                parsed = assert_envelope_v2(r.raw_json)
                @test parsed["status"] == "ok"
                @test parsed["op"] == r.op
                @test parsed["meta"]["request_id"] == r.req_id
                @test UInt64(parsed["meta"]["seed"]) == r.seed

                # Zero stdout cross-bleed across all 16 task buffers
                @test occursin("[STDOUT-BEGIN:$(r.idx)]", r.stdout_text)
                @test occursin("[STDOUT-END:$(r.idx)]", r.stdout_text)
                @test occursin("\"request_id\":\"$(r.req_id)\"", r.stdout_text)
                for j in 1:K
                    j == r.idx && continue
                    @test !occursin("[STDOUT-BEGIN:$(j)]", r.stdout_text)
                    @test !occursin("[STDOUT-END:$(j)]", r.stdout_text)
                end

                # Zero warn/stderr cross-bleed across all 16 task logger buffers (#447 routes @warn to env.warnings)
                warns = parsed["warnings"]
                @test any(w -> occursin("[WARN-SENTINEL:$(r.idx)]", String(w)), warns)
                @test !occursin("[WARN-SENTINEL:", r.stderr_text)
                @test occursin("[STDERR-SENTINEL:$(r.idx)]", r.stderr_text)
                for j in 1:K
                    j == r.idx && continue
                    @test !any(w -> occursin("[WARN-SENTINEL:$(j)]", String(w)), warns)
                    @test !occursin("[STDERR-SENTINEL:$(j)]", r.stderr_text)
                end

                if r.plot_name !== nothing
                    svg_path = joinpath(dir, r.plot_name)
                    @test isfile(svg_path)
                    svg_text = read(svg_path, String)
                    @test occursin("<svg", svg_text)
                    @test occursin("</svg>", svg_text)
                    @test length(parsed["artifacts"]) == 1
                    @test parsed["artifacts"][1]["format"] == "svg"
                    @test String(parsed["artifacts"][1]["sha256"]) == _cc_file_sha256(svg_path)
                elseif r.op == "estimate.multivariate.bvar"
                    push!(bvar_table_hashes, _cc_sha256_hex(JSON3.write(parsed["tables"])))
                elseif r.op == "data.simulate"
                    push!(sim_table_hashes, _cc_sha256_hex(JSON3.write(parsed["tables"])))
                end
            end

            # Distinct per-context seeds yield distinct stochastic draws (no shared RNG)
            @test length(bvar_table_hashes) == 3
            @test length(unique(bvar_table_hashes)) == 3
            @test length(sim_table_hashes) == 3
            @test length(unique(sim_table_hashes)) == 3
        end

        @testset "2. 100% bit-exact 1T == 16T SHA-256 identity for deterministic same-seed computations" begin
            det_specs = (
                (
                    label = "bvar",
                    op = "estimate.multivariate.bvar",
                    params = Dict{String,Any}(
                        "data" => "shared_ts.jld2",
                        "lags" => 2,
                        "n_draws" => 35,
                        "burnin" => 15,
                        "prior" => "diffuse",
                    ),
                    seed = UInt64(7771),
                ),
                (
                    label = "var",
                    op = "estimate.multivariate.var",
                    params = Dict{String,Any}("data" => "shared_ts.jld2", "lags" => 2),
                    seed = UInt64(7772),
                ),
                (
                    label = "simulate",
                    op = "data.simulate",
                    params = Dict{String,Any}("dgp" => "var", "n_obs" => 80, "burn" => 25),
                    seed = UInt64(7773),
                ),
                (
                    label = "solve",
                    op = "structural.solve",
                    params = Dict{String,Any}(
                        "handle" => "shared_rbc.jld2",
                        "solver" => "klein",
                        "order" => 1,
                        "steady_state" => "shared_rbc_ss.jld2",
                    ),
                    seed = UInt64(7774),
                ),
            )

            # 1T sequential reference hashes
            ref_by_label = Dict{String,NamedTuple}()
            for sp in det_specs
                ref = _cc_run_det_task(sp.label, sp.op, sp.params, sp.seed, dir, nothing, nothing)
                @test ref.status == "ok"
                assert_envelope_v2(ref.raw_json)
                ref_by_label[sp.label] = ref
            end

            # 16T concurrent execution (4 simultaneous copies of each deterministic spec)
            K = 16
            barrier = Base.Event()
            ready = Threads.Atomic{Int}(0)
            tasks = [
                let sp = det_specs[mod1(i, 4)]
                    Threads.@spawn _cc_run_det_task(sp.label, sp.op, sp.params, sp.seed, dir, barrier, ready)
                end
                for i in 1:K
            ]
            _cc_wait_ready(ready, K)
            notify(barrier)
            par_results = fetch.(tasks)

            for r in par_results
                ref = ref_by_label[r.label]
                @test r.status == "ok"
                @test r.canon_sha == ref.canon_sha
                @test r.tables_sha == ref.tables_sha
            end

            sched = Friedman.scheduler_stats()
            @test sched["blas_threads"] == 1
            @test sched["active_compute"] == 0
        end

        @testset "3. ContentAddressableCache singleflight coalescing under 16-way cold miss on real .jld2 VAR handle" begin
            sf_var = _cc_build_heavy_var_model(UInt64(8881), 5, 400, 4)
            sf_art = Friedman.save_handle(
                sf_var,
                "singleflight_var.jld2";
                ctx = setup_ctx,
                compress = true,
            )
            @test isfile(sf_art.path)
            @test sf_art.bytes > 0

            # Warm O(1) stat header metadata cache without touching ContentAddressableCache
            sf_info = Friedman.inspect_handle("singleflight_var.jld2"; ctx = setup_ctx)
            @test sf_info["format_version"] == 2
            @test sf_info["type"] == "VARModel"

            cache = Friedman.ContentAddressableCache(; max_bytes = 64 * 1024 * 1024)
            K = 16
            barrier = Base.Event()
            ready = Threads.Atomic{Int}(0)
            tasks = map(1:K) do i
                Threads.@spawn begin
                    ctx_i = Friedman.ExecutionContext(;
                        request_id = "sf-load-$(i)",
                        cwd = dir,
                        data_root = dir,
                        seed = UInt64(8800 + i),
                        rng = Random.Xoshiro(UInt64(8800 + i)),
                    )
                    Threads.atomic_add!(ready, 1)
                    wait(barrier)
                    Friedman.load_handle(
                        "singleflight_var.jld2";
                        ctx = ctx_i,
                        verify_integrity = true,
                        cache = cache,
                    )
                end
            end
            _cc_wait_ready(ready, K)
            notify(barrier)
            loaded = fetch.(tasks)

            @test length(loaded) == K
            for v in loaded
                @test v isa _CC_MEM.VARModel
                @test v === loaded[1]
                @test v.B == sf_var.B
                @test v.Sigma == sf_var.Sigma
                @test v.varnames == sf_var.varnames
            end

            st = Friedman.cache_stats(cache)
            @test st["entries"] == 1
            @test st["inflight"] == 0
            @test st["misses"] == 1
            @test st["hits"] == K - 1
            @test st["coalesced"] >= 1

            # Follow-up warm load hits cache without incrementing misses
            warm = Friedman.load_handle(
                "singleflight_var.jld2";
                ctx = setup_ctx,
                verify_integrity = true,
                cache = cache,
            )
            @test warm === loaded[1]
            st_after = Friedman.cache_stats(cache)
            @test st_after["misses"] == 1
            @test st_after["hits"] == K
        end

        @testset "4. Concurrent save_handle bundle upserts (workspace.jld2#k1..#k8) preserve all 8 keys & SHA-256 integrity" begin
            n_keys = 8
            models = [_cc_build_bundle_var_model(i) for i in 1:n_keys]
            barrier = Base.Event()
            ready = Threads.Atomic{Int}(0)

            save_tasks = map(1:n_keys) do i
                Threads.@spawn begin
                    ctx_i = Friedman.ExecutionContext(;
                        request_id = "bundle-save-$(i)",
                        cwd = dir,
                        data_root = dir,
                        seed = UInt64(9200 + i),
                        rng = Random.Xoshiro(UInt64(9200 + i)),
                    )
                    Threads.atomic_add!(ready, 1)
                    wait(barrier)
                    Friedman.save_handle(models[i], "workspace.jld2#k$(i)"; ctx = ctx_i)
                end
            end
            _cc_wait_ready(ready, n_keys)
            notify(barrier)
            arts = fetch.(save_tasks)

            for (i, art) in enumerate(arts)
                @test art isa Friedman.ArtifactPayload
                @test art.kind == "bundle"
                @test art.format == "jld2"
                @test art.key == "k$(i)"
                @test art.bytes > 0
                @test occursin(r"^[0-9a-f]{64}$", art.sha256)
                @test occursin(r"^[0-9a-f]{64}$", String(art.meta["payload_sha256"]))
            end

            expected_keys = String["k$(i)" for i in 1:n_keys]
            @test Friedman.list_handle_keys("workspace.jld2"; ctx = setup_ctx) == expected_keys

            for i in 1:n_keys
                ref_key = "workspace.jld2#k$(i)"
                info_i = Friedman.inspect_handle(ref_key; ctx = setup_ctx)
                @test info_i["format_version"] == 2
                @test info_i["bundle"] === true
                @test info_i["key"] == "k$(i)"
                @test info_i["type"] == "VARModel"
                @test String(info_i["payload_sha256"]) == String(arts[i].meta["payload_sha256"])

                reloaded_i = Friedman.load_handle(
                    ref_key;
                    ctx = setup_ctx,
                    verify_integrity = true,
                    cache = nothing,
                )
                @test reloaded_i isa _CC_MEM.VARModel
                @test reloaded_i.B == models[i].B
                @test reloaded_i.Sigma == models[i].Sigma
                @test reloaded_i.varnames == models[i].varnames
            end
        end
    end
end
