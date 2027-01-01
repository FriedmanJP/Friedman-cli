# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using JLD2
using JSON3
using MacroEconometricModels
using Friedman

const _GD_MEM = MacroEconometricModels

function _gd_wait_until(pred::Function; timeout_s::Float64 = 10.0, step_s::Float64 = 0.002)::Bool
    deadline = time() + timeout_s
    while time() < deadline
        pred() && return true
        yield()
        sleep(step_s)
    end
    return pred()
end

function _gd_apply_patch(params::Dict{Symbol,Any}, patches::Vector{Dict{String,Any}})::Dict{Symbol,Any}
    out = deepcopy(params)
    for p in patches
        op_kind = String(get(p, "op", ""))
        op_kind == "replace" || continue
        raw_path = String(get(p, "path", ""))
        rel = startswith(raw_path, "/params/") ? raw_path[9:end] : lstrip(raw_path, '/')
        segs = split(rel, "/")
        if length(segs) == 1
            out[Symbol(segs[1])] = p["value"]
        elseif length(segs) == 2
            parent = Symbol(segs[1])
            sub = get(out, parent, Dict{String,Any}())
            if sub isa AbstractDict
                sub_copy = Dict{String,Any}(String(k) => v for (k, v) in pairs(sub))
                sub_copy[String(segs[2])] = p["value"]
                out[parent] = sub_copy
            end
        end
    end
    return out
end

function _gd_micro_ts(tag::Int)::_GD_MEM.TimeSeriesData{Float64}
    base = Float64(tag)
    mat = Float64[
        base         base + 0.1;
        base + 1.0   base + 1.1;
        base + 2.0   base + 2.1;
        base + 3.0   base + 3.1;
        base + 4.0   base + 4.1;
        base + 5.0   base + 5.1
    ]
    return _GD_MEM.TimeSeriesData(mat; varnames = ["x", "y"], frequency = _GD_MEM.Quarterly)
end

function _gd_large_ts(nrows::Int, ncols::Int)::_GD_MEM.TimeSeriesData{Float64}
    rng = Random.Xoshiro(9042)
    mat = randn(rng, nrows, ncols)
    vnames = String["v$(j)" for j in 1:ncols]
    return _GD_MEM.TimeSeriesData(mat; varnames = vnames, frequency = _GD_MEM.Quarterly)
end

function _gd_wide_namedtuple(nrows::Int, ncols::Int)::NamedTuple
    syms = Tuple(Symbol("col_$(j)") for j in 1:ncols)
    vals = Tuple(Float64[Float64(i) + 0.001 * Float64(j) for i in 1:nrows] for j in 1:ncols)
    return NamedTuple{syms}(vals)
end

function _gd_capture_err(f::Function)
    try
        f()
        return nothing
    catch ex
        return ex
    end
end

@testset "Guardrails, Semantic Compute Dedup, Batch Bundles & Output Spill" begin
    @testset "1. Dynamic Memory Guardrails, nthreads Scaling, OOM Bombs & Bypass" begin
        # 1a. Dynamic budget scaling across FRDC_WORKER_MEM_BUDGET_MB tiers
        expected_tiers = (
            ("1310", 1310.0, 330.0),
            ("3996", 3996.0, 1673.0),
            ("11200", 11200.0, 5275.0),
        )
        for (raw_mb, want_budget, want_max_op) in expected_tiers
            ctx = Friedman.ExecutionContext(; env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => raw_mb))
            @test Friedman.worker_memory_budget_mb(ctx) == want_budget
            @test Friedman.max_op_memory_mb(ctx; cache_bytes = 0) == want_max_op
            @test Friedman.max_op_memory_mb(ctx; cache_bytes = 256 * 1024 * 1024) <= want_max_op
            @test Friedman.max_op_memory_mb(ctx; cache_bytes = 100 * 1024 * 1024 * 1024) == 128.0
        end

        ctx_default = Friedman.ExecutionContext(; env = Dict{String,String}())
        @test isfinite(Friedman.worker_memory_budget_mb(ctx_default))
        @test Friedman.worker_memory_budget_mb(ctx_default) > 0.0
        !haskey(ENV, "FRDC_WORKER_MEM_BUDGET_MB") && @test Friedman.worker_memory_budget_mb(ctx_default) >= 1024.0
        @test Friedman.max_op_memory_mb(ctx_default; cache_bytes = 0) >= 128.0

        # 1b. OpSpec metadata inference (pure_compute, cost_class, base_mem_mb)
        bvar_spec = Friedman.get_op("estimate.multivariate.bvar")
        est_struct_spec = Friedman.get_op("structural.estimate")
        handle_info_spec = Friedman.get_op("handle.info")
        export_spec = Friedman.get_op("data.export")
        @test bvar_spec !== nothing && bvar_spec.pure_compute === true && bvar_spec.cost_class === :standard
        @test est_struct_spec !== nothing && est_struct_spec.cost_class === :heavy && est_struct_spec.base_mem_mb == 256
        @test handle_info_spec !== nothing && handle_info_spec.pure_compute === false && handle_info_spec.cost_class === :fast
        @test export_spec !== nothing && export_spec.pure_compute === false

        # 1c. Scratch-pool nthreads scaling on multi-threaded estimators
        bvar_p = Dict{Symbol,Any}(:n_draws => 20_000, :burnin => 5_000)
        est_1 = Friedman.estimate_op_memory_mb(bvar_spec, bvar_p; nthreads = 1, limit_mb = 2000.0)
        est_4 = Friedman.estimate_op_memory_mb(bvar_spec, bvar_p; nthreads = 4, limit_mb = 2000.0)
        est_8 = Friedman.estimate_op_memory_mb(bvar_spec, bvar_p; nthreads = 8, limit_mb = 2000.0)
        @test est_1.est_mb > 0.0
        @test est_4.est_mb > est_1.est_mb
        @test est_8.est_mb > est_4.est_mb

        fast_spec = Friedman.get_op("data.example")
        fast_1 = Friedman.estimate_op_memory_mb(fast_spec, Dict{Symbol,Any}(:dataset => "denmark"); nthreads = 1)
        fast_8 = Friedman.estimate_op_memory_mb(fast_spec, Dict{Symbol,Any}(:dataset => "denmark"); nthreads = 8)
        @test fast_1.est_mb == fast_8.est_mb

        # 1d. OOM-bomb rejections return exit_code=2, usage/resource-limit-exceeded, and self-healing RFC 6902 patch
        ctx_3996 = Friedman.ExecutionContext(; env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => "3996"))
        ctx_unsafe = Friedman.ExecutionContext(;
            env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => "1310"),
            unsafe_allow_heavy = true,
        )
        preset_spec = Friedman.get_op("structural.preset")
        irf_spec = Friedman.get_op("irf")
        @test preset_spec !== nothing && irf_spec !== nothing

        oom_cases = (
            ("bvar-draws", bvar_spec, Dict{Symbol,Any}(:n_draws => 10_000_000, :burnin => 1000)),
            ("grid-nb", preset_spec, Dict{Symbol,Any}(:n_b => 5000)),
            ("irf-horizons", irf_spec, Dict{Symbol,Any}(:horizons => 50_000)),
            ("irf-boot", irf_spec, Dict{Symbol,Any}(:n_boot => 200_000, :horizons => 20)),
        )
        for (_label, spec, bad_params) in oom_cases
            err = _gd_capture_err(() -> Friedman.check_preflight_guardrails!(spec, bad_params, ctx_3996))
            @test err isa Friedman.FrdcError
            @test err.exit_code == 2
            @test err.code == "usage/resource-limit-exceeded"
            @test err.retryable === false && err.fixable_by_args === true
            @test err.suggested_patch !== nothing && !isempty(err.suggested_patch)
            assert_error_self_healing(err; expected_exit = 2)
            for patch_op in err.suggested_patch
                @test patch_op["op"] == "replace"
                @test startswith(String(patch_op["path"]), "/params/")
            end

            # Applying suggested_patch MUST pass pre-flight guardrails cleanly
            patched = _gd_apply_patch(bad_params, err.suggested_patch)
            @test Friedman.check_preflight_guardrails!(spec, patched, ctx_3996) === nothing

            # --unsafe-allow-heavy bypasses pre-flight guardrails cleanly
            @test Friedman.check_preflight_guardrails!(spec, bad_params, ctx_unsafe) === nothing
        end

        # 1e. CLI global flag parsing for --unsafe-allow-heavy, --max-output-bytes, --agent-id
        parsed = Friedman.parse_cli_args([
            "--unsafe-allow-heavy", "--max-output-bytes", "8192", "--agent-id", "bot-1", "schema",
        ])
        @test parsed.globals.unsafe_allow_heavy === true
        @test parsed.globals.max_output_bytes == 8192
        @test parsed.globals.agent_id == "bot-1"
    end

    @testset "2. Semantic Compute Dedup, Singleflight Coalescing & Waiter-Refcounted Cancel" begin
        mktempdir() do dir
            ctx_a = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(101))
            ctx_b = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(202))
            var_spec = Friedman.get_op("estimate.multivariate.var")
            @test var_spec !== nothing && var_spec.pure_compute === true

            # 2a. Key invariance to output-only params (save, save_plot, out, overwrite)
            k_base = Friedman.compute_dedup_key(var_spec, Dict{Symbol,Any}(:data => ":denmark", :lags => 2), ctx_a)
            k_save = Friedman.compute_dedup_key(
                var_spec,
                Dict{Symbol,Any}(:data => ":denmark", :lags => 2, :save => "m.jld2", :save_plot => "p.svg", :overwrite => true),
                ctx_a,
            )
            @test k_base !== nothing && k_base == k_save

            # 2b. Key sensitivity to seed, model parameters, and input handle content SHA-256
            k_seed = Friedman.compute_dedup_key(var_spec, Dict{Symbol,Any}(:data => ":denmark", :lags => 2), ctx_b)
            k_lags = Friedman.compute_dedup_key(var_spec, Dict{Symbol,Any}(:data => ":denmark", :lags => 3), ctx_a)
            @test k_seed !== nothing && k_seed != k_base
            @test k_lags !== nothing && k_lags != k_base

            Friedman.save_handle(_gd_micro_ts(1), "in.jld2"; ctx = ctx_a)
            k_f1 = Friedman.compute_dedup_key(var_spec, Dict{Symbol,Any}(:data => "in.jld2", :lags => 1), ctx_a)
            Friedman.save_handle(_gd_micro_ts(99), "in.jld2"; ctx = ctx_a, overwrite = true)
            k_f2 = Friedman.compute_dedup_key(var_spec, Dict{Symbol,Any}(:data => "in.jld2", :lags => 1), ctx_a)
            @test k_f1 !== nothing && k_f2 !== nothing && k_f1 != k_f2

            # 2c. pure_compute == false bypasses dedup completely
            impure_calls = Threads.Atomic{Int}(0)
            impure_spec = Friedman.OpSpec(
                "test.impure-bypass",
                (p::Dict{Symbol,Any}, c::Friedman.ExecutionContext) -> nothing;
                pillar = :core,
                summary = "Impure dedup bypass probe.",
                pure_compute = false,
            )
            dedup = Friedman.ComputeDedupCache(; max_bytes = 16 * 1024 * 1024, ttl_seconds = 60.0)
            @test Friedman.compute_dedup_key(impure_spec, Dict{Symbol,Any}(:x => 1), ctx_a) === nothing
            r_imp1 = Friedman.with_compute_dedup(impure_spec, Dict{Symbol,Any}(:x => 1), ctx_a; dedup = dedup) do _c
                Threads.atomic_add!(impure_calls, 1) + 1
            end
            r_imp2 = Friedman.with_compute_dedup(impure_spec, Dict{Symbol,Any}(:x => 1), ctx_a; dedup = dedup) do _c
                Threads.atomic_add!(impure_calls, 1) + 1
            end
            @test impure_calls[] == 2 && r_imp1 == 1 && r_imp2 == 2

            # 2d. 4-thread singleflight coalescing executes leader strictly once
            sf_spec = Friedman.OpSpec(
                "test.singleflight-compute",
                (p::Dict{Symbol,Any}, c::Friedman.ExecutionContext) -> nothing;
                pillar = :core,
                summary = "Pure singleflight coalescing probe.",
                pure_compute = true,
            )
            sf_calls = Threads.Atomic{Int}(0)
            barrier = Base.Event()
            ready = Threads.Atomic{Int}(0)
            sf_params = Dict{Symbol,Any}(:alpha => 7, :beta => "coalesce")
            sf_tasks = map(1:4) do i
                Threads.@spawn begin
                    tctx = Friedman.ExecutionContext(; request_id = "sf-$(i)", cwd = dir, data_root = dir, seed = UInt64(555))
                    Threads.atomic_add!(ready, 1)
                    wait(barrier)
                    Friedman.with_compute_dedup(sf_spec, sf_params, tctx; dedup = dedup) do _run_ctx
                        Threads.atomic_add!(sf_calls, 1)
                        sleep(0.08)
                        (val = 4242, vec = collect(1:16))
                    end
                end
            end
            @test _gd_wait_until(() -> ready[] >= 4)
            notify(barrier)
            sf_vals = fetch.(sf_tasks)
            @test sf_calls[] == 1
            @test all(v -> v.val == 4242 && v.vec == collect(1:16), sf_vals)

            # 2e. Memo ring hit & compute_dedup_clear!
            memo_ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(555))
            memo_res = Friedman.with_compute_dedup(sf_spec, sf_params, memo_ctx; dedup = dedup) do _run_ctx
                Threads.atomic_add!(sf_calls, 1)
                (val = 9999, vec = Int[])
            end
            @test sf_calls[] == 1 && memo_res.val == 4242
            st_hit = Friedman.compute_dedup_stats(dedup)
            @test Int(get(st_hit, "entries", 0)) >= 1
            @test Int(get(st_hit, "hits", 0)) >= 1

            Friedman.compute_dedup_clear!(dedup)
            st_clr = Friedman.compute_dedup_stats(dedup)
            @test Int(get(st_clr, "entries", -1)) == 0
            after_clr = Friedman.with_compute_dedup(sf_spec, sf_params, memo_ctx; dedup = dedup) do _run_ctx
                Threads.atomic_add!(sf_calls, 1)
                (val = 7777, vec = Int[1, 2])
            end
            @test sf_calls[] == 2 && after_clr.val == 7777

            # 2f. Waiter-refcounted cancellation: Waiter A cancels -> env/cancelled; Waiter B succeeds!
            cancel_params = Dict{Symbol,Any}(:alpha => 99, :beta => "refcount-cancel")
            leader_entered = Base.Event()
            allow_finish = Base.Event()
            leader_cancel_seen = Threads.Atomic{Bool}(false)
            cancel_calls = Threads.Atomic{Int}(0)

            tok_a = Friedman.CancellationToken()
            tok_b = Friedman.CancellationToken()
            ctx_wa = Friedman.ExecutionContext(; request_id = "wa", cwd = dir, data_root = dir, seed = UInt64(888), cancel = tok_a)
            ctx_wb = Friedman.ExecutionContext(; request_id = "wb", cwd = dir, data_root = dir, seed = UInt64(888), cancel = tok_b)

            task_a = Threads.@spawn _gd_capture_err() do
                Friedman.with_compute_dedup(sf_spec, cancel_params, ctx_wa; dedup = dedup) do run_ctx
                    Threads.atomic_add!(cancel_calls, 1)
                    notify(leader_entered)
                    wait(allow_finish)
                    leader_cancel_seen[] = Friedman.is_cancelled(run_ctx.cancel)
                    Friedman.check_cancelled!(run_ctx.cancel)
                    "shared-flight-ok"
                end
            end
            @test _gd_wait_until(() -> leader_entered.set)

            coal_before = Int(Friedman.compute_dedup_stats(dedup)["coalesced"])
            task_b = Threads.@spawn Friedman.with_compute_dedup(sf_spec, cancel_params, ctx_wb; dedup = dedup) do run_ctx
                Threads.atomic_add!(cancel_calls, 1)
                "unexpected-second-exec"
            end
            @test _gd_wait_until(() -> Int(Friedman.compute_dedup_stats(dedup)["coalesced"]) > coal_before; timeout_s = 5.0)
            sleep(0.01)

            # Cancel Waiter A only; shared flight must remain alive for Waiter B
            Friedman.cancel!(tok_a, "waiter-a-cancelled")
            err_a = fetch(task_a)
            @test err_a isa Friedman.FrdcError
            @test err_a.code == "env/cancelled"
            @test err_a.exit_code == 6

            notify(allow_finish)
            res_b = fetch(task_b)
            @test res_b == "shared-flight-ok"
            @test cancel_calls[] == 1
            @test leader_cancel_seen[] === false

            # Solo waiter cancel drops active_waiters to 0 and cancels leader flight_cancel
            solo_params = Dict{Symbol,Any}(:alpha => 100, :beta => "solo-cancel")
            solo_entered = Base.Event()
            solo_tok_cancelled = Threads.Atomic{Bool}(false)
            tok_solo = Friedman.CancellationToken()
            ctx_solo = Friedman.ExecutionContext(; request_id = "solo", cwd = dir, data_root = dir, seed = UInt64(889), cancel = tok_solo)
            task_solo = Threads.@spawn _gd_capture_err() do
                Friedman.with_compute_dedup(sf_spec, solo_params, ctx_solo; dedup = dedup) do run_ctx
                    notify(solo_entered)
                    _gd_wait_until(() -> Friedman.is_cancelled(run_ctx.cancel); timeout_s = 3.0)
                    solo_tok_cancelled[] = Friedman.is_cancelled(run_ctx.cancel)
                    Friedman.check_cancelled!(run_ctx.cancel)
                    "never"
                end
            end
            @test _gd_wait_until(() -> solo_entered.set)
            Friedman.cancel!(tok_solo, "solo-abort")
            err_solo = fetch(task_solo)
            @test err_solo isa Friedman.FrdcError && err_solo.code == "env/cancelled" && err_solo.exit_code == 6
            @test _gd_wait_until(() -> solo_tok_cancelled[]; timeout_s = 2.0)
        end
    end

    @testset "3. Batch JLD2 Bundle Commits (save_bundle_batch!)" begin
        mktempdir() do dir
            sandbox = joinpath(dir, "ws")
            mkpath(sandbox)
            ctx = Friedman.ExecutionContext(; cwd = sandbox, data_root = sandbox)
            ts_sample = _gd_micro_ts(1)

            # 3a. Spec validation & path confinement rejections
            for bad_call in (
                () -> Friedman.save_bundle_batch!(["k1" => ts_sample], "bad.jld2#k1"; ctx = ctx),
                () -> Friedman.save_bundle_batch!(["k1" => ts_sample], "bad.jld2"; ctx = ctx, mode = :append),
                () -> Friedman.save_bundle_batch!(["" => ts_sample], "bad.jld2"; ctx = ctx),
                () -> Friedman.save_bundle_batch!(["a#b" => ts_sample], "bad.jld2"; ctx = ctx),
                () -> Friedman.save_bundle_batch!(["a b" => ts_sample], "bad.jld2"; ctx = ctx),
                () -> Friedman.save_bundle_batch!(["dup" => ts_sample, "dup" => ts_sample], "bad.jld2"; ctx = ctx),
            )
                err = _gd_capture_err(bad_call)
                @test err isa Friedman.FrdcError
                @test err.code == "usage/invalid-bundle-spec"
                @test err.exit_code == 2
            end

            @test isempty(Friedman.save_bundle_batch!(Pair{String,Any}[], "empty.jld2"; ctx = ctx))
            @test !isfile(joinpath(sandbox, "empty.jld2"))

            esc_err = _gd_capture_err(() -> Friedman.save_bundle_batch!(["k1" => ts_sample], "../escape.jld2"; ctx = ctx))
            @test esc_err isa Friedman.FrdcError && esc_err.code == "usage/path-denied" && esc_err.exit_code == 2

            # 3b. 50-key batch write + full round-trip read of all 50 keys
            items50 = Pair{String,Any}[
                ("k" * lpad(string(i), 2, '0')) => _gd_micro_ts(i) for i in 1:50
            ]
            arts50 = Friedman.save_bundle_batch!(items50, "batch50.jld2"; ctx = ctx, mode = :replace)
            @test length(arts50) == 50
            @test [a.key for a in arts50] == [first(p) for p in items50]
            for a in arts50
                @test a.kind == "bundle" && a.format == "jld2" && a.bytes > 0
                @test occursin(r"^[0-9a-f]{64}$", a.sha256)
                @test a.meta["format_version"] == 2 && a.meta["bundle"] === true
            end
            @test Friedman.list_handle_keys("batch50.jld2"; ctx = ctx) == sort!([first(p) for p in items50])
            for i in 1:50
                k = "k" * lpad(string(i), 2, '0')
                obj = Friedman.load_handle("batch50.jld2#$(k)"; ctx = ctx, verify_integrity = true, cache = nothing)
                @test obj isa _GD_MEM.TimeSeriesData && obj.data[1, 1] == Float64(i)
            end

            # 3c. :merge preserves unaffected sibling SHA-256 and supports AbstractDict overload; :replace overwrites
            sha_k02_before = Friedman.inspect_handle("batch50.jld2#k02"; ctx = ctx)["payload_sha256"]
            merge_dict = Dict{String,Any}("k01" => _gd_micro_ts(901), "k51" => _gd_micro_ts(51), "k52" => _gd_micro_ts(52))
            merge_arts = Friedman.save_bundle_batch!(merge_dict, "batch50.jld2"; ctx = ctx, mode = :merge)
            @test length(merge_arts) == 3 && [a.key for a in merge_arts] == ["k01", "k51", "k52"]
            @test length(Friedman.list_handle_keys("batch50.jld2"; ctx = ctx)) == 52
            @test Friedman.inspect_handle("batch50.jld2#k02"; ctx = ctx)["payload_sha256"] == sha_k02_before
            @test Friedman.load_handle("batch50.jld2#k01"; ctx = ctx, cache = nothing).data[1, 1] == 901.0
            @test Friedman.load_handle("batch50.jld2#k52"; ctx = ctx, cache = nothing).data[1, 1] == 52.0

            repl_arts = Friedman.save_bundle_batch!(["only_a" => _gd_micro_ts(7), "only_b" => _gd_micro_ts(8)], "batch50.jld2"; ctx = ctx, mode = :replace)
            @test length(repl_arts) == 2
            @test Friedman.list_handle_keys("batch50.jld2"; ctx = ctx) == ["only_a", "only_b"]

            # 3d. Zero .stage.* leftovers & benchmark confirming 50-key batch is strictly faster than 20 sequential appends
            Friedman.save_handle(_gd_micro_ts(1), "warm_seq.jld2#w1"; ctx = ctx)
            Friedman.save_bundle_batch!(["w1" => _gd_micro_ts(1)], "warm_batch.jld2"; ctx = ctx, mode = :replace)

            t_seq0 = time_ns()
            for i in 1:20
                Friedman.save_handle(items50[i][2], "seq20.jld2#s$(i)"; ctx = ctx)
            end
            t_seq_ns = time_ns() - t_seq0

            t_batch0 = time_ns()
            Friedman.save_bundle_batch!(items50, "bench50.jld2"; ctx = ctx, mode = :replace)
            t_batch_ns = time_ns() - t_batch0

            @test t_batch_ns < t_seq_ns
            @test isempty(filter(f -> occursin(".stage.", f), readdir(sandbox)))
        end
    end

    @testset "4. Output-Budget Auto-Spill & Confinement (apply_output_budget_spill)" begin
        mktempdir() do dir
            ws = joinpath(dir, "spill_ws")
            mkpath(ws)

            # 4a. Small envelope passes untouched with zero .frdc-spill directory created
            ctx_small = Friedman.ExecutionContext(; cwd = ws, data_root = ws, agent_id = "agent_alpha", max_output_bytes = 8192)
            small_env = Friedman.ok_envelope("test.small", (a = [1, 2, 3], b = [4.0, 5.0, 6.0]), ctx_small)
            @test Friedman.apply_output_budget_spill(small_env, ctx_small) === small_env
            @test !isdir(joinpath(ws, ".frdc-spill"))

            # Unlimited budgets (nothing or 0) pass large envelopes untouched
            large_ts = _gd_large_ts(500, 6)
            ctx_unlim = Friedman.ExecutionContext(; cwd = ws, data_root = ws, max_output_bytes = 0)
            large_env_u = Friedman.ok_envelope("data.simulate", large_ts, ctx_unlim)
            @test Friedman.apply_output_budget_spill(large_env_u, ctx_unlim; obj = large_ts) === large_env_u
            @test !isdir(joinpath(ws, ".frdc-spill"))

            # 4b. Oversized envelope with MEMs obj spills inside data_root/.frdc-spill/<agent>/ and stays <= 8192 B
            large_env = Friedman.ok_envelope("data.simulate", large_ts, ctx_small)
            spilled = Friedman.apply_output_budget_spill(large_env, ctx_small; obj = large_ts)
            rendered = Friedman.render_output(spilled, ctx_small)
            @test ncodeunits(rendered) <= 8192

            spill_arts = filter(a -> a.kind == "spill", spilled.artifacts)
            @test length(spill_arts) == 1
            sart = spill_arts[1]
            @test sart.format == "jld2" && sart.bytes > 0 && isfile(sart.path)
            @test occursin(r"^[0-9a-f]{64}$", sart.sha256)
            sep = Base.Filesystem.path_separator
            expected_agent_dir = realpath(joinpath(ws, ".frdc-spill", "agent_alpha"))
            @test startswith(realpath(sart.path), expected_agent_dir * sep)
            @test any(w -> occursin("--select", w) && occursin("--max-rows", w) && occursin(sart.path, w), spilled.warnings)

            # Spilled MEMs handle reloads cleanly with full 500x6 matrix
            reloaded_ts = Friedman.load_handle(sart.path; ctx = ctx_small, verify_integrity = true, cache = nothing)
            @test reloaded_ts isa _GD_MEM.TimeSeriesData && size(reloaded_ts.data) == (500, 6)

            # 4c. render_output auto-spills tabular envelopes with obj=nothing (fallback JLD2) & wide tables compact to spill_summary
            wide_ctx = Friedman.ExecutionContext(; cwd = ws, data_root = ws, agent_id = "wide-agent", max_output_bytes = 4096)
            wide_env = Friedman.ok_envelope("test.wide", _gd_wide_namedtuple(20, 80), wide_ctx)
            wide_json = Friedman.render_output(wide_env, wide_ctx)
            @test ncodeunits(wide_json) <= 4096
            parsed_wide = JSON3.read(wide_json)
            @test parsed_wide["status"] == "ok"
            @test parsed_wide["tables"][1]["name"] == "spill_summary"
            wide_art = first(filter(a -> String(a["kind"]) == "spill", parsed_wide["artifacts"]))
            @test isfile(String(wide_art["path"]))
            JLD2.jldopen(String(wide_art["path"]), "r") do f
                @test f["spill"] === true && haskey(f["tables"], "result")
            end

            # 4d. Path-traversal agent_id ("../evil") stays strictly confined inside data_root/.frdc-spill/
            ctx_evil = Friedman.ExecutionContext(; cwd = ws, data_root = ws, agent_id = "../evil", max_output_bytes = 8192)
            evil_env = Friedman.apply_output_budget_spill(large_env, ctx_evil; obj = large_ts)
            evil_art = first(filter(a -> a.kind == "spill", evil_env.artifacts))
            @test isfile(evil_art.path)
            @test !occursin("..", evil_art.path)
            spill_root_real = realpath(joinpath(ws, ".frdc-spill"))
            @test startswith(realpath(evil_art.path), spill_root_real * sep)
            @test !isdir(joinpath(dir, "evil"))
        end
    end

    @testset "5. DAG 500-Node Guardrail (BUG-A5) & Stderr/@warn Propagation (BUG-A6)" begin
        mktempdir() do dir
            nodes501 = Dict{String,Any}[
                Dict{String,Any}(
                    "id" => "n$(i)",
                    "op" => "data.example",
                    "params" => Dict{String,Any}("list" => true),
                    "emit" => (i == 1),
                ) for i in 1:501
            ]
            dag501 = Dict{String,Any}("schema_version" => 2, "nodes" => nodes501)
            dag501_json = JSON3.write(dag501)
            write(joinpath(dir, "dag501.json"), dag501_json)

            ctx_lim = Friedman.ExecutionContext(;
                cwd = dir,
                data_root = dir,
                env = Dict{String,String}("FRDC_WORKER_MEM_BUDGET_MB" => "32768"),
            )

            # 5a. Inline JSON, @file, and stdin 501-node DAGs rejected with exit 2 & usage/resource-limit-exceeded
            for (args, sio) in (
                (String["run", dag501_json], nothing),
                (String["run", "@dag501.json"], nothing),
                (String["run", "-"], IOBuffer(dag501_json)),
            )
                rc, out = Friedman.dispatch(args; ctx = ctx_lim, stdin_io = sio)
                @test rc == 2
                env = assert_envelope_v2(out)
                @test env["status"] == "error"
                @test String(env["error"]["code"]) == "usage/resource-limit-exceeded"
                @test env["error"]["retryable"] === false && env["error"]["fixable_by_args"] === true
                assert_error_self_healing(env["error"]; expected_exit = 2)
            end

            # Path confinement still runs before reading @file
            rc_esc, out_esc = Friedman.dispatch(String["run", "@../outside.json"]; ctx = ctx_lim)
            @test rc_esc == 2
            @test String(assert_envelope_v2(out_esc)["error"]["code"]) == "usage/path-denied"

            # Programmatic validate_dag defense-in-depth rejects > 500 nodes unless unsafe_allow_heavy
            err_vd = _gd_capture_err(() -> Friedman.validate_dag(dag501, ctx_lim))
            @test err_vd isa Friedman.FrdcError
            @test err_vd.code == "usage/resource-limit-exceeded" && err_vd.exit_code == 2 && err_vd.retryable === false && err_vd.fixable_by_args === true

            # --unsafe-allow-heavy bypasses both validate_dag and CLI frdc run cleanly
            ctx_allow = Friedman.ExecutionContext(; cwd = dir, data_root = dir, unsafe_allow_heavy = true)
            waves501 = Friedman.validate_dag(dag501, ctx_allow)
            @test length(waves501) == 1 && length(waves501[1]) == 501

            rc_ok, out_ok = Friedman.dispatch(String["--unsafe-allow-heavy", "run", "@dag501.json"]; ctx = ctx_lim)
            @test rc_ok == 0
            env_ok = assert_envelope_v2(out_ok)
            @test env_ok["status"] == "ok" && Int(env_ok["meta"]["nodes_succeeded"]) == 501

            # 5b. math.lrvar --data :denmark --col LRM --prewhiten routes MEM @warn to envelope.warnings (empty raw stderr) on first flight & cache hit
            Friedman.compute_dedup_clear!(Friedman.GLOBAL_COMPUTE_DEDUP)
            lrvar_argv = String["math", "lrvar", "--data", ":denmark", "--col", "LRM", "--prewhiten"]

            ctx_w1 = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(42))
            rc_w1, out_w1 = Friedman.dispatch(lrvar_argv; ctx = ctx_w1)
            @test rc_w1 == 0
            env_w1 = assert_envelope_v2(out_w1)
            @test env_w1["status"] == "ok" && env_w1["op"] == "math.lrvar"
            @test !isempty(env_w1["warnings"])
            @test isempty(strip(Friedman.take_stderr_string!(ctx_w1)))

            hits_before = Int(Friedman.compute_dedup_stats(Friedman.GLOBAL_COMPUTE_DEDUP)["hits"])
            ctx_w2 = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(42))
            rc_w2, out_w2 = Friedman.dispatch(lrvar_argv; ctx = ctx_w2)
            @test rc_w2 == 0
            env_w2 = assert_envelope_v2(out_w2)
            @test env_w2["status"] == "ok" && env_w2["op"] == "math.lrvar"
            @test Int(Friedman.compute_dedup_stats(Friedman.GLOBAL_COMPUTE_DEDUP)["hits"]) > hits_before
            @test env_w2["warnings"] == env_w1["warnings"]
            @test isempty(strip(Friedman.take_stderr_string!(ctx_w2)))

            # 5c. Coalesced singleflight waiters all receive flight @warn on their own ctx.stderr_io
            dedup_w = Friedman.ComputeDedupCache(; max_bytes = 8 * 1024 * 1024, ttl_seconds = 60.0)
            wf_spec = Friedman.OpSpec(
                "test.warn-singleflight",
                (p::Dict{Symbol,Any}, c::Friedman.ExecutionContext) -> nothing;
                pillar = :core,
                summary = "Singleflight stderr propagation probe.",
                pure_compute = true,
            )
            wf_bar, wf_rdy = Base.Event(), Threads.Atomic{Int}(0)
            wf_tasks = map(1:2) do i
                Threads.@spawn begin
                    tc = Friedman.ExecutionContext(; request_id = "wf-$(i)", cwd = dir, data_root = dir, seed = UInt64(77))
                    Threads.atomic_add!(wf_rdy, 1)
                    wait(wf_bar)
                    val = Friedman.with_compute_dedup(wf_spec, Dict{Symbol,Any}(:x => 1), tc; dedup = dedup_w) do _rc
                        sleep(0.05)
                        @warn "coalesced-flight-stability-warning"
                        123
                    end
                    (val = val, stderr = Friedman.take_stderr_string!(tc))
                end
            end
            @test _gd_wait_until(() -> wf_rdy[] >= 2)
            notify(wf_bar)
            wf_outs = fetch.(wf_tasks)
            @test all(o -> o.val == 123 && occursin("coalesced-flight-stability-warning", o.stderr), wf_outs)

            # 5d. DAG & Sweep route child node/point @warn into envelope.warnings with empty raw stderr
            warn_dag = Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[
                    Dict{String,Any}("id" => "l1", "op" => "math.lrvar", "params" => Dict{String,Any}("data" => ":denmark", "col" => "LRM", "prewhiten" => true)),
                    Dict{String,Any}("id" => "l2", "op" => "math.lrvar", "params" => Dict{String,Any}("data" => ":denmark", "col" => "LRM", "prewhiten" => true, "kernel" => "parzen")),
                ],
            )
            ctx_dw = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(42))
            rc_dw, out_dw = Friedman.dispatch(String["run", JSON3.write(warn_dag)]; ctx = ctx_dw)
            @test rc_dw == 0
            env_dw = assert_envelope_v2(out_dw)
            @test env_dw["status"] == "ok" && Int(env_dw["meta"]["nodes_succeeded"]) == 2
            @test !isempty(env_dw["warnings"])
            @test isempty(strip(Friedman.take_stderr_string!(ctx_dw)))

            ctx_sw = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(42))
            rc_sw, out_sw = Friedman.dispatch(String[
                "sweep", "--op", "math.lrvar",
                "--base-params", "{\"data\":\":denmark\",\"col\":\"LRM\",\"prewhiten\":true}",
                "--grid", "{\"kernel\":[\"bartlett\",\"parzen\"]}",
            ]; ctx = ctx_sw)
            @test rc_sw == 0
            env_sw = assert_envelope_v2(out_sw)
            @test env_sw["status"] == "ok" && env_sw["op"] == "sweep"
            @test !isempty(env_sw["warnings"])
            @test isempty(strip(Friedman.take_stderr_string!(ctx_sw)))
        end
    end
end
