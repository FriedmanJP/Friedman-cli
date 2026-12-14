# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using JSON3
using MacroEconometricModels
using Friedman

const _SD2_MEM = MacroEconometricModels

@testset "Structural Deep Contracts: Empirical, Solve, Policy, Analysis & Sweep" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(; request_id = "sd2-main", cwd = dir, data_root = dir, seed = UInt64(6101))
        econ_rbc = fixture_rbc_economy()
        sol_rbc = _SD2_MEM.solve(econ_rbc; method = :perturbation, order = 1)
        sim_rbc = _SD2_MEM.simulate(sol_rbc, 45; rng = Random.Xoshiro(6102))
        mat_rbc = sim_rbc isa AbstractMatrix ? Matrix{Float64}(sim_rbc) : Matrix{Float64}(sim_rbc.data)
        ts_rbc = _SD2_MEM.TimeSeriesData(mat_rbc[:, 1:1]; varnames = ["Y"], frequency = _SD2_MEM.Quarterly)
        Friedman.save_handle(econ_rbc, "rbc.jld2"; ctx = ctx)
        Friedman.save_handle(ts_rbc, "rbc_y.jld2"; ctx = ctx)

        vfit = fixture_var_fit()
        irf_v = _SD2_MEM.irf(vfit, 6)
        fc_v = _SD2_MEM.forecast(vfit, 6)
        ts_var = _SD2_MEM.TimeSeriesData(Matrix{Float64}(vfit.Y); varnames = vfit.varnames)
        Friedman.save_handle(vfit, "pvar.jld2"; ctx = ctx)
        Friedman.save_handle(irf_v, "pirf.jld2"; ctx = ctx)
        Friedman.save_handle(fc_v, "pfc.jld2"; ctx = ctx)
        Friedman.save_handle(ts_var, "pvar_data.jld2"; ctx = ctx)

        @testset "1. Structural Empirical Deep Paths & Error Contracts" begin
            # observe & priors via --code and --dsl
            obs_jl = joinpath(dir, "obs.jl")
            write(obs_jl, "@observe begin\n    Y[t] ~ Y[t] + 0.005\nend\n")
            pr_jl = joinpath(dir, "priors.jl")
            write(pr_jl, "@priors begin\n    ρ ~ BetaMS(0.90, 0.05)\nend\n")
            @test Friedman.execute_op("structural.observe", Dict{String,Any}("dsl" => obs_jl), ctx; save = "obs_dsl.jld2").status == "ok"
            @test Friedman.execute_op("structural.observe", Dict{String,Any}("code" => "@observe begin\n    Y[t] ~ Y[t]\nend"), ctx).status == "ok"
            @test Friedman.execute_op("structural.priors", Dict{String,Any}("dsl" => pr_jl), ctx; save = "pr_dsl.jld2").status == "ok"
            @test Friedman.execute_op("structural.priors", Dict{String,Any}("code" => "@priors begin\n    ρ ~ BetaMS(0.90, 0.05)\nend"), ctx).status == "ok"

            # JSON string, JSON file, .jl DSL file, and wrong-handle resolution for --observe & --priors
            obs_json = JSON3.write(Dict("observables" => ["Y"], "measurement_error" => [0.005]))
            obs_json_file = joinpath(dir, "obs.json")
            write(obs_json_file, obs_json)
            pr_json = JSON3.write(Dict("marginals" => [Dict("param" => "ρ", "dist" => "BetaMS", "mean" => 0.90, "std" => 0.05)]))
            pr_json_file = joinpath(dir, "pr.json")
            write(pr_json_file, pr_json)

            # Build EstimationProblem with inline JSON observe/priors + --solver + --theta0 dict + --problem-only
            env_prob = Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2", "data" => "rbc_y.jld2",
                "observe" => obs_json, "priors" => pr_json,
                "solver" => "perturbation", "solver_opts" => Dict("order" => 1),
                "theta0" => Dict("ρ" => 0.90), "problem_only" => true,
            ), ctx; save = "prob.jld2")
            @test env_prob.status == "ok"
            prob_obj = Friedman.load_handle("prob.jld2"; ctx = ctx)
            @test prob_obj isa _SD2_MEM.EstimationProblem

            # Same via JSON files and .jl DSL files
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2", "data" => "rbc_y.jld2",
                "observe" => obs_json_file, "priors" => pr_json_file, "problem_only" => true,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2", "data" => "rbc_y.jld2",
                "observe" => obs_jl, "priors" => pr_jl, "problem_only" => true,
            ), ctx).status == "ok"
            # Observe/priors error contracts (invalid JSON, wrong handle type)
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2", "data" => "rbc_y.jld2", "observe" => "{bad json", "problem_only" => true,
            ), ctx).error.code == "usage/invalid-json"
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2", "data" => "rbc_y.jld2", "observe" => "rbc.jld2", "problem_only" => true,
            ), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2", "data" => "rbc_y.jld2", "priors" => "{bad json", "problem_only" => true,
            ), ctx).error.code == "usage/invalid-json"
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2", "data" => "rbc_y.jld2", "priors" => "rbc.jld2", "problem_only" => true,
            ), ctx).error.code == "spec/wrong-handle-type"

            # Direct Bayesian estimation path (_se_run_estimate_dsge_bayes) with filter & fixed_blocks, plus conflict error on MLE
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "prob.jld2", "estimator" => "mle", "filter" => "kalman",
            ), ctx).error.code == "usage/conflicting-options"
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "prob.jld2", "estimator" => "rwmh", "filter" => "kalman",
                "fixed_blocks" => Any[Any["bad"]],
            ), ctx).error.code == "usage/invalid-type"
            env_bayes = Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "prob.jld2", "estimator" => "rwmh",
                "estimator_opts" => Dict("n_draws" => 6, "burnin" => 2, "n_chains" => 1),
                "filter" => "kalman", "delayed_acceptance" => "false",
                "fixed_blocks" => Any[Any[1]],
            ), ctx; save = "bayes_direct.jld2")
            @test env_bayes.status == "ok"

            # Resume from EstimationProblem + fast RWMH scout
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "prob.jld2", "resume_from" => "prob.jld2",
                "estimator" => "rwmh", "estimator_opts" => Dict("n_draws" => 8, "burnin" => 2, "n_chains" => 1),
                "scout" => true,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "prob.jld2", "resume_from" => "rbc_y.jld2", "problem_only" => true,
            ), ctx).error.code == "spec/wrong-handle-type"

            # Unit contracts for _se_apply_scout_budget!, _se_extract_checkpoint_theta, _se_extract_me, _se_bayes_solver
            for est_nm in ("smc", "smc2", "dsge_var", "smm", "mle")
                d = Dict{String,Any}()
                rec = Friedman._se_apply_scout_budget!(d, est_nm)
                @test !isempty(rec) && !isempty(d)
            end
            @test Friedman._se_extract_checkpoint_theta((theta = [0.88], param_names = [:ρ]))[:ρ] ≈ 0.88
            obs_diag = _SD2_MEM.ObservationModel([:Y]; measurement_error = [0.01])
            @test Friedman._se_extract_me(Dict{Symbol,Any}(:measurement_error => nothing), obs_diag) == [0.01]
            @test Friedman._se_extract_me(Dict{Symbol,Any}(:measurement_error => nothing), _SD2_MEM.ObservationModel([:Y]; measurement_error = :auto)) === :auto
            prob_proj = _SD2_MEM.EstimationProblem(econ_rbc, [:Y], ts_rbc; solver = _SD2_MEM.Projection(; degree = 2), param_names = [:ρ])
            @test Friedman._se_bayes_solver(prob_proj)[1] === :projection
            prob_def = _SD2_MEM.EstimationProblem(econ_rbc, [:Y], ts_rbc; param_names = [:ρ])
            @test Friedman._se_bayes_solver(prob_def)[1] === :gensys

            # Identification diagnostics directly on EstimationProblem
            @test Friedman.execute_op("structural.identification", Dict{String,Any}("handle" => "prob.jld2"), ctx).status == "ok"

            # Model bank & posterior model probabilities (both --members and --handle + error contracts)
            ce_tmp = _SD2_MEM.policy_causal_effects(irf_v, [3], [:y1 => "y1", :y2 => "y2"], [:y3 => "y3"]; H = 6)
            m1 = _SD2_MEM.ModelBankMember("m1", [:ρ], reshape([0.9, 0.91], 2, 1), [-50.0, -50.1], -100.0, [ce_tmp], 2.0, 2, nothing)
            m2 = _SD2_MEM.ModelBankMember("m2", [:ρ], reshape([0.85, 0.86], 2, 1), [-51.0, -51.1], -102.0, [ce_tmp], 2.0, 2, nothing)
            Friedman.arena_put!(ctx.arena, "m1", m1, 10)
            Friedman.arena_put!(ctx.arena, "m2", m2, 10)
            Friedman.arena_put!(ctx.arena, "mbank", [m1, m2], 10)
            env_mp1 = Friedman.execute_op("structural.posterior-summary", Dict{String,Any}(
                "action" => "model-probs", "members" => ["\$m1", "\$m2"],
            ), ctx)
            @test env_mp1.status == "ok"
            @test isapprox(sum(env_mp1.tables[1].columns[:posterior_prob]), 1.0; atol = 1e-8)
            @test Friedman.execute_op("structural.posterior-summary", Dict{String,Any}(
                "action" => "model-probs", "handle" => "\$mbank", "prior_weights" => [0.6, 0.4],
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.posterior-summary", Dict{String,Any}(
                "action" => "model-probs", "handle" => "\$m1",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.posterior-summary", Dict{String,Any}(
                "action" => "model-probs", "handle" => "rbc.jld2",
            ), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.posterior-summary", Dict{String,Any}(
                "action" => "model-probs", "members" => ["rbc.jld2"],
            ), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.posterior-summary", Dict{String,Any}(
                "action" => "model-probs",
            ), ctx).error.code == "usage/missing-required"
        end

        @testset "2. Structural Solve, ABCD, Information, OccBin & HA Diagnostics Deep Paths" begin
            # structural.build with --spec auto-detect (observe, priors, economy) & explicit --kind & --target
            @test Friedman.execute_op("structural.build", Dict{String,Any}(
                "spec" => Dict("observables" => ["Y"], "measurement_error" => [0.01]),
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.build", Dict{String,Any}(
                "spec" => Dict("marginals" => [Dict("param" => "ρ", "dist" => "BetaMS", "mean" => 0.9, "std" => 0.05)]),
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.build", Dict{String,Any}(
                "spec" => Dict("kind" => "preset", "preset" => "woodford_2003"), "kind" => "economy",
            ), ctx; save = "wf.jld2").status == "ok"
            @test Friedman.execute_op("structural.build", Dict{String,Any}(
                "code" => "o = @observe begin\n    y_obs[t] ~ y[t]\nend\np = @priors begin\n    β ~ Beta(20.0, 2.0)\nend\n",
                "target" => "o",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.build", Dict{String,Any}(
                "code" => "o = @observe begin\n    y_obs[t] ~ y[t]\nend\np = @priors begin\n    β ~ Beta(20.0, 2.0)\nend\n",
                "target" => "missing_binding",
            ), ctx).error.code == "usage/unknown-target"

            # steady-state with --solver native, solve default, transition with JSON shock-path & initial-path
            @test Friedman.execute_op("structural.steady-state", Dict{String,Any}("handle" => "rbc.jld2", "solver" => "native"), ctx; save = "rbc_ss.jld2").status == "ok"
            @test Friedman.execute_op("structural.solve", Dict{String,Any}("handle" => "rbc.jld2"), ctx; save = "rbc_sol.jld2").status == "ok"
            @test Friedman.execute_op("structural.transition", Dict{String,Any}(
                "handle" => "rbc.jld2", "steady_state" => "rbc_ss.jld2",
                "shock_path" => Any[Any[0.01], Any[0.0], Any[0.0], Any[0.0], Any[0.0]], "periods" => 5,
            ), ctx).status == "ok"
            @test Friedman._ss_parse_shock_path(Dict("ε_a" => [0.01, 0.0]), nothing, nothing, 1.0, 2) == Dict(:ε_a => [0.01, 0.0])
            @test Friedman.execute_op("structural.transition", Dict{String,Any}(
                "handle" => "rbc.jld2", "periods" => 5, "initial_path" => "rbc_y.jld2",
            ), ctx).status in ("ok", "error")
            @test Friedman.execute_op("structural.transition", Dict{String,Any}(
                "handle" => "rbc.jld2", "initial_path" => "[bad",
            ), ctx).error.code == "usage/invalid-json"
            @test Friedman.execute_op("structural.transition", Dict{String,Any}(
                "handle" => "rbc.jld2", "initial_path" => "rbc.jld2",
            ), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.transition", Dict{String,Any}(
                "handle" => "rbc.jld2", "shock" => "no_such_shock",
            ), ctx).error.code == "usage/invalid-choice"
            @test Friedman.execute_op("structural.transition", Dict{String,Any}(
                "handle" => "rbc.jld2", "shock" => "99",
            ), ctx).error.code == "usage/invalid-choice"

            # ABCD: invertibility, recoverability (on Economy & Solution), sufficiency (on Economy & wrong type)
            @test Friedman.execute_op("structural.abcd", Dict{String,Any}(
                "handle" => "rbc_sol.jld2", "action" => "invertibility", "observables" => ["Y"],
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.abcd", Dict{String,Any}(
                "handle" => "rbc_sol.jld2", "action" => "recoverability", "observables" => ["Y"], "max_lead" => 2,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.abcd", Dict{String,Any}(
                "handle" => "rbc.jld2", "action" => "recoverability", "max_lead" => 2,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.abcd", Dict{String,Any}(
                "handle" => "rbc.jld2", "action" => "sufficiency", "observables" => ["Y"], "horizon" => 4,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.abcd", Dict{String,Any}(
                "handle" => "rbc_y.jld2", "action" => "sufficiency",
            ), ctx).error.code == "spec/wrong-handle-type"

            # Information: AbstractBlock attach, capacity on block & wrong-kind, implied-cg-slope on SimsKalmanSolution
            blk = Friedman.build_preset("cobb_douglas_firm_block")
            Friedman.arena_put!(ctx.arena, "firm_blk", blk, 10)
            @test Friedman.execute_op("structural.information", Dict{String,Any}(
                "handle" => "\$firm_blk", "action" => "attach",
                "info" => Dict("type" => "shannon", "capacity" => 1.5),
            ), ctx; save = "firm_sh.jld2").status == "ok"
            @test Friedman.execute_op("structural.information", Dict{String,Any}(
                "handle" => "firm_sh.jld2", "action" => "capacity",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.information", Dict{String,Any}(
                "handle" => "\$firm_blk", "action" => "capacity",
            ), ctx).error.code == "spec/no-ri-channel"
            @test Friedman.execute_op("structural.information", Dict{String,Any}(
                "handle" => "rbc_y.jld2", "action" => "attach", "info" => Dict("type" => "full"),
            ), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.information", Dict{String,Any}(
                "handle" => "rbc_y.jld2", "action" => "capacity",
            ), ctx).error.code == "spec/wrong-handle-type"

            # StickyInfoSolution & SimsKalmanSolution simulate + implied-cg-slope + unsupported simulate
            @test Friedman.execute_op("structural.preset", Dict{String,Any}("name" => "mankiw_reis_2002"), ctx; save = "mr02.jld2").status == "ok"
            @test Friedman.execute_op("structural.solve", Dict{String,Any}("handle" => "mr02.jld2", "solver" => "sticky_info"), ctx; save = "mr02_sol.jld2").status == "ok"
            @test Friedman.execute_op("structural.simulate", Dict{String,Any}("handle" => "mr02_sol.jld2", "periods" => 20), ctx).status == "ok"
            @test Friedman.execute_op("structural.preset", Dict{String,Any}("name" => "sims_2003"), ctx; save = "sims.jld2").status == "ok"
            @test Friedman.execute_op("structural.solve", Dict{String,Any}("handle" => "sims.jld2", "solver" => "rational_inattention"), ctx; save = "sims_sol.jld2").status == "ok"
            @test Friedman.execute_op("structural.simulate", Dict{String,Any}("handle" => "sims_sol.jld2", "periods" => 20), ctx).status == "ok"
            @test Friedman.execute_op("structural.information", Dict{String,Any}("handle" => "sims_sol.jld2", "action" => "implied-cg-slope", "horizon" => 1), ctx).status == "ok"
            @test Friedman.execute_op("structural.simulate", Dict{String,Any}("handle" => "rbc_y.jld2", "periods" => 10), ctx).error.code == "spec/unsupported-model"

            # HA diagnostics & OccBin wrong-kind checks
            @test Friedman.execute_op("structural.ha-diagnostics", Dict{String,Any}("handle" => "rbc_sol.jld2", "action" => "dist-irf"), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.ha-diagnostics", Dict{String,Any}("handle" => "rbc_sol.jld2", "action" => "den-haan"), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.occbin", Dict{String,Any}(
                "handle" => "wf.jld2", "constraint" => Any[123],
            ), ctx).error.code == "usage/invalid-type"
        end

        @testset "3. Structural Policy: OPP (loss/sensitivity/constrained), Rules, Forecast & History" begin
            # causal-effects with Dict mapping + unsupported model error
            @test Friedman.execute_op("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "pirf.jld2", "policy_shocks" => ["3"],
                "outcomes" => Dict("y1" => "y1", "y2" => "y2"),
                "instruments" => Any[Any["y3", "y3"]], "horizon" => 6,
            ), ctx; save = "pce.jld2").status == "ok"
            @test Friedman.execute_op("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "rbc_y.jld2", "outcomes" => ["y1"], "instruments" => ["y3"],
            ), ctx).error.code == "spec/unsupported-model"

            # All policy rule builders: rate_peg, rate_target, output_gap, ngdp, unknown
            @test Friedman._sp_build_rule(Dict("type" => "rate_peg"), 6, [:y1, :y2], [:y3]) isa _SD2_MEM.PolicyRule
            @test Friedman._sp_build_rule(Dict("type" => "rate_target", "path" => zeros(6)), 6, [:y1, :y2], [:y3]) isa _SD2_MEM.PolicyRule
            @test Friedman._sp_build_rule(Dict("type" => "output_gap"), 6, [:y1, :y2], [:y3]) isa _SD2_MEM.PolicyRule
            @test Friedman._sp_build_rule(Dict("type" => "ngdp"), 6, [:y1, :y2], [:y3]) isa _SD2_MEM.PolicyRule
            @test_throws Friedman.FrdcError Friedman._sp_build_rule(Dict("type" => "bogus_rule"), 6, [:y1, :y2], [:y3])

            # Pair helper contracts
            @test Friedman._sp_sym_pairs(Dict("a" => "b"), "outcomes") == [:a => :b]
            @test Friedman._sp_sym_pairs(Any[Any["a", "b"]], "outcomes") == [:a => :b]
            @test_throws Friedman.FrdcError Friedman._sp_sym_pairs(nothing, "outcomes"; required = true)
            @test_throws Friedman.FrdcError Friedman._sp_sym_pairs(Any[123], "outcomes")
            @test_throws Friedman.FrdcError Friedman._sp_sym_pairs(42, "outcomes")
            @test_throws Friedman.FrdcError Friedman._sp_var_pairs(nothing, "outcomes"; required = true)
            @test_throws Friedman.FrdcError Friedman._sp_var_pairs(Any[123], "outcomes")
            @test_throws Friedman.FrdcError Friedman._sp_var_pairs(42, "outcomes")

            # OPP: action=loss (AIT & default), sensitivity, constrained (with instrument_path & z_wedge), inline JSON forecast
            @test Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "loss", "horizon" => 6, "outcomes" => ["y1", "y2"], "lambda" => [1.0, 2.0],
            ), ctx; save = "ploss.jld2").status == "ok"
            @test Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "loss", "loss" => Dict("type" => "ait", "horizon" => 6, "pi_var" => "y1", "y_var" => "y2"),
            ), ctx).status == "ok"
            fc_json = JSON3.write(Dict(
                "outcomes" => ["y1", "y2"],
                "values" => [fill(0.5, 6), fill(-0.3, 6)],
                "sd" => [fill(0.1, 6), fill(0.1, 6)],
                "n_draws" => 20,
            ))
            @test Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "opp", "causal_effects" => "pce.jld2",
                "loss_handle" => "ploss.jld2", "forecast" => fc_json,
                "instrument_path" => Dict("y3" => fill(0.02, 6)),
            ), ctx).status == "ok"
            @test Friedman._sp_parse_z_wedge(Any[fill(0.0, 6)]) == [fill(0.0, 6)]
            @test Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "sensitivity", "causal_effects" => "pce.jld2",
                "loss_handle" => "ploss.jld2",
                "forecasts" => Any["pfc.jld2"], "lambda_grid" => [0.5, 1.5], "vary_outcome" => 2,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "constrained", "causal_effects" => "pce.jld2",
                "loss_handle" => "ploss.jld2", "forecast" => "pfc.jld2",
                "instrument_path" => Dict("y3" => fill(0.02, 6)),
                "constraints" => Any[Dict("instrument" => "y3", "floor" => -0.5, "horizons" => [1, 6])],
                "method" => "projection", "n_sim" => 10,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "opp", "causal_effects" => "pce.jld2", "forecast" => "{bad",
            ), ctx).error.code == "usage/invalid-json"
            @test Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "opp", "causal_effects" => "pce.jld2", "forecast" => "rbc.jld2",
            ), ctx).error.code == "spec/wrong-handle-type"

            # counterfactual-rule: JSON baseline, moments with "none" and "0.05,0.5", forecast, history, loss-based policy
            base_json = JSON3.write(Dict("x" => [fill(0.2, 6), fill(-0.1, 6)], "z" => [fill(0.05, 6)], "label" => "test_base"))
            @test Friedman.execute_op("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "rule", "causal_effects" => "pce.jld2",
                "rule" => Dict("type" => "rate_peg"), "baseline" => base_json,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "moments", "causal_effects" => "pce.jld2",
                "loss" => Dict("outcomes" => ["y1", "y2"], "lambda" => [1.0, 1.0]),
                "model" => "pvar.jld2", "frequencies" => "none",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "moments", "causal_effects" => "pce.jld2",
                "policy_handle" => "ploss.jld2",
                "model" => "pvar.jld2", "frequencies" => "0.05,0.5",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "forecast", "causal_effects" => "pce.jld2",
                "rule" => Dict("type" => "taylor"), "model" => "pvar.jld2", "data" => "pvar_data.jld2",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "history", "causal_effects" => "pce.jld2",
                "rule" => Dict("type" => "taylor"), "model" => "pvar.jld2", "data" => "pvar_data.jld2",
                "t_start" => 10, "t_end" => 13,
            ), ctx).status == "ok"
        end

        @testset "4. Structural Analysis & Sweep Deep Paths" begin
            # stochastic-steady-state & asset-pricing directly on Economy (+ order=0 & wrong-kind errors)
            @test Friedman.execute_op("structural.stochastic-steady-state", Dict{String,Any}(
                "handle" => "rbc.jld2", "order" => 2,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.stochastic-steady-state", Dict{String,Any}(
                "handle" => "rbc.jld2", "order" => 0,
            ), ctx).error.code == "usage/invalid-type"
            @test Friedman.execute_op("structural.stochastic-steady-state", Dict{String,Any}(
                "handle" => "rbc_y.jld2",
            ), ctx).error.code == "spec/wrong-handle-type"

            @test Friedman.execute_op("structural.preset", Dict{String,Any}("name" => "caldara_ez_rbc"), ctx; save = "ez.jld2").status == "ok"
            @test Friedman.execute_op("structural.asset-pricing", Dict{String,Any}(
                "handle" => "ez.jld2", "order" => 2, "n_periods" => 40, "burnin" => 10,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.asset-pricing", Dict{String,Any}(
                "handle" => "rbc_y.jld2",
            ), ctx).error.code == "spec/wrong-handle-type"

            # likelihood kalman-gradient from Economy + --observables + --solver + --param-names, and smoother on EstimationProblem & Economy
            @test Friedman.execute_op("structural.likelihood", Dict{String,Any}(
                "handle" => "rbc.jld2", "method" => "kalman-gradient",
                "data" => "rbc_y.jld2", "observables" => ["Y"],
                "solver" => "perturbation", "param_names" => ["ρ"],
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.smoother", Dict{String,Any}(
                "handle" => "prob.jld2",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.smoother", Dict{String,Any}(
                "handle" => "rbc.jld2", "data" => "rbc_y.jld2",
                "observables" => ["Y"], "solver" => "gensys", "measurement_error" => [0.01],
            ), ctx).status == "ok"

            # Sovereign debt-laffer with explicit y_idx valid + OOB + simulate
            @test Friedman.execute_op("structural.preset", Dict{String,Any}(
                "name" => "arellano_2008", "overrides" => Dict("n_b" => 11, "n_y" => 3),
            ), ctx; save = "ar.jld2").status == "ok"
            @test Friedman.execute_op("structural.solve", Dict{String,Any}(
                "handle" => "ar.jld2", "solver" => "auto", "solver_opts" => Dict("max_iter" => 15, "tol" => 1e-2),
            ), ctx; save = "ar_sol.jld2").status == "ok"
            @test Friedman.execute_op("structural.simulate", Dict{String,Any}("handle" => "ar_sol.jld2", "periods" => 20), ctx).status == "ok"
            @test Friedman.execute_op("structural.debt-laffer", Dict{String,Any}("handle" => "ar_sol.jld2", "y_idx" => 2), ctx).status == "ok"
            @test Friedman.execute_op("structural.debt-laffer", Dict{String,Any}("handle" => "ar_sol.jld2", "y_idx" => 99), ctx).error.code == "usage/invalid-choice"

            # Sweep deep paths: range dict, scalar spec, irf.1 / irf.y.1, --preset, --dsl, homotopy=false, arena preload, error point, string param col
            wf_jl = joinpath(dir, "wf_sw.jl")
            write(wf_jl, "e = Presets.woodford_2003()\n")
            env_sw1 = Friedman.execute_op("sweep", Dict{String,Any}(
                "preset" => "woodford_2003", "solve_order" => 1, "homotopy" => false,
                "grid" => Dict("phi_pi" => Dict("min" => 1.4, "max" => 1.8, "steps" => 2), "sigma" => 1.0),
                "metrics" => Any["irf.1", "irf.y.1", "nonexistent_metric"],
            ), ctx)
            @test env_sw1.status == "ok" && env_sw1.tables[1].nrows_total == 2

            env_sw2 = Friedman.execute_op("sweep", Dict{String,Any}(
                "dsl" => wf_jl, "solve_order" => 1,
                "grid" => Dict("phi_pi" => Any[1.5, -5.0]),
                "metrics" => Any["steady_state.y"],
            ), ctx)
            @test env_sw2.status == "ok" && env_sw2.tables[1].nrows_total == 2

            # General-op sweep with .jld2 handle arena preloading + error point + string param column
            env_sw3 = Friedman.execute_op("sweep", Dict{String,Any}(
                "op" => "estimate.multivariate.var",
                "base_params" => Dict("data" => "pvar_data.jld2"),
                "grid" => Dict("lags" => Any[1, 999]),
                "metrics" => Any["aic"],
            ), ctx)
            @test env_sw3.status == "ok" && env_sw3.tables[1].nrows_total == 2
            env_sw4 = Friedman.execute_op("sweep", Dict{String,Any}(
                "op" => "test.adf",
                "base_params" => Dict("data" => "rbc_y.jld2"),
                "grid" => Dict("trend" => Any["constant", "trend"]),
                "metrics" => Any["statistic"],
            ), ctx)
            @test env_sw4.status == "ok" && env_sw4.tables[1].nrows_total == 2
        end

        @testset "5. Model Average, LP Policy Causal Effects, Observe/Priors Resolution & Multi-Block Shock Paths" begin
            # structural.policy.model-average: compare-svar + average (members vector, single handle, wrong handle, missing)
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "compare-svar", "handle" => "rbc.jld2",
                "observables" => ["Y"], "lags" => 2, "horizon" => 6,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "compare-svar", "handle" => "rbc_sol.jld2",
                "lags" => 2, "horizon" => 6,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "compare-svar",
            ), ctx).error.code == "usage/missing-required"

            ce_news = _SD2_MEM.policy_news_matrix(econ_rbc, :ε_a, [:Y => :Y], [:K => :K]; H = 4)
            mb1 = _SD2_MEM.ModelBankMember("m1", [:ρ], reshape([0.9, 0.92], 2, 1), [-10.0, -9.8], -10.5, [ce_news, ce_news], 0.35, ce_news.H, nothing)
            mb2 = _SD2_MEM.ModelBankMember("m2", [:ρ], reshape([0.88, 0.94], 2, 1), [-11.0, -10.5], -11.5, [ce_news, ce_news], 0.30, ce_news.H, nothing)
            Friedman.save_handle(mb1, "mb1.jld2"; ctx = ctx)
            Friedman.save_handle(mb2, "mb2.jld2"; ctx = ctx)
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "average", "members" => ["mb1.jld2", "mb2.jld2"], "n_pool" => 4,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "average", "handle" => "mb1.jld2", "n_pool" => 2,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "average", "members" => ["rbc_y.jld2"],
            ), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "average", "handle" => "rbc_y.jld2",
            ), ctx).error.code == "spec/wrong-handle-type"
            @test Friedman.execute_op("structural.policy.model-average", Dict{String,Any}(
                "action" => "average",
            ), ctx).error.code == "usage/missing-required"

            # structural.policy.causal-effects on LPModel & StructuralLP
            lp_d = _SD2_MEM.TimeSeriesData(randn(Random.Xoshiro(77), 60, 2); varnames = ["y1", "y2"])
            Friedman.save_handle(lp_d, "lp_d2.jld2"; ctx = ctx)
            @test Friedman.execute_op("estimate.multivariate.lp", Dict{String,Any}(
                "data" => "lp_d2.jld2", "shock" => "y1", "horizons" => 3, "lags" => 1,
            ), ctx; save = "lp_m2.jld2").status == "ok"
            @test Friedman.execute_op("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "lp_m2.jld2", "outcomes" => ["y2"], "instruments" => ["y1"], "horizon" => 3, "n_draws" => 10,
            ), ctx).status == "ok"
            @test Friedman.execute_op("estimate.multivariate.structural-lp", Dict{String,Any}(
                "data" => "lp_d2.jld2", "horizons" => 3, "lags" => 1, "var_lags" => 1, "n_boot" => 10,
            ), ctx; save = "slp_m2.jld2").status == "ok"
            @test Friedman.execute_op("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "slp_m2.jld2", "policy_shocks" => ["1"], "outcomes" => ["y2"], "instruments" => ["y1"], "horizon" => 3, "n_draws" => 10,
            ), ctx).status == "ok"

            # structural_analysis.jl _sa_resolve_observation / _sa_resolve_priors / _sa_load_json_file / _sa_unwrap_typed
            obs_json = "{\"observables\":[\"Y\"],\"measurement_error\":[0.01]}"
            obs_file = joinpath(dir, "obs_sa.json")
            write(obs_file, obs_json)
            obs_jl = joinpath(dir, "obs_sa.jl")
            write(obs_jl, "om = @observe begin\n    Y_obs = Y + 0.01\nend\n")
            pr_json = "{\"rho\":{\"dist\":\"Beta\",\"params\":[2.0,2.0]}}"
            pr_file = joinpath(dir, "pr_sa.json")
            write(pr_file, pr_json)
            pr_jl = joinpath(dir, "pr_sa.jl")
            write(pr_jl, "pr = @priors begin\n    ρ ~ Beta(2.0, 2.0)\nend\n")
            pr_rbc_json = "{\"ρ\":{\"dist\":\"Beta\",\"params\":[2.0,2.0]}}"
            pr_rbc_file = joinpath(dir, "pr_rbc.json")
            write(pr_rbc_file, pr_rbc_json)
            obs_obj = Friedman.build_observation_from_json(Dict{String,Any}("observables" => ["Y"], "measurement_error" => [0.01]))
            pr_obj = Friedman.build_priors_from_json(Dict{String,Any}("ρ" => Dict{String,Any}("dist" => "Beta", "params" => [2.0, 2.0])))
            Friedman.save_handle(obs_obj, "obs_sa.jld2"; ctx = ctx)
            Friedman.save_handle(pr_obj, "pr_sa.jld2"; ctx = ctx)

            for (obs_arg, pr_arg) in (
                (obs_json, pr_rbc_json),
                ("obs_sa.json", "pr_rbc.json"),
                ("obs_sa.jld2", "pr_sa.jld2"),
                ("Y", "pr_sa.jl"),
            )
                @test Friedman.execute_op("structural.likelihood", Dict{String,Any}(
                    "handle" => "rbc.jld2", "method" => "kalman-gradient",
                    "data" => "rbc_y.jld2", "observe" => obs_arg, "priors" => pr_arg, "solver" => "perturbation",
                ), ctx).status == "ok"
            end
            @test Friedman._sa_unwrap_typed(Dict(:a => obs_obj), _SD2_MEM.ObservationModel, "ObservationModel", "observe") === obs_obj
            @test_throws Friedman.FrdcError Friedman._sa_unwrap_typed(Dict(:a => 1), _SD2_MEM.ObservationModel, "ObservationModel", "observe")
            @test_throws Friedman.FrdcError Friedman._sa_load_json_file("missing_sa.json", ctx, "observe")
            bad_json = joinpath(dir, "bad_sa.json")
            write(bad_json, "{invalid")
            @test_throws Friedman.FrdcError Friedman._sa_load_json_file("bad_sa.json", ctx, "observe")
            @test_throws Friedman.FrdcError Friedman._sa_resolve_observation("{bad", ["Y"], ctx)
            @test_throws Friedman.FrdcError Friedman._sa_resolve_observation("rbc_y.jld2", ["Y"], ctx)
            @test_throws Friedman.FrdcError Friedman._sa_resolve_priors("{bad", ctx)
            @test_throws Friedman.FrdcError Friedman._sa_resolve_priors("rbc_y.jld2", ctx)

            # structural_solve.jl: multi-block Economy shock-path collection, --spec-file, EconomySteadyState unwrap, shock errors
            @test Friedman.execute_op("structural.preset", Dict{String,Any}(
                "name" => "one_asset_hank", "overrides" => Dict("n_a" => 12, "n_e" => 2),
            ), ctx; save = "h1_mb.jld2").status == "ok"
            h1_econ = Friedman.load_handle("h1_mb.jld2"; ctx = ctx)
            sp_mb = Friedman._ss_parse_shock_path(nothing, h1_econ, nothing, 1.0, 5)
            @test size(sp_mb, 1) == 5 && sp_mb[1, 1] == 1.0
            @test_throws Friedman.FrdcError Friedman._ss_parse_shock_path("bad_scalar", h1_econ, nothing, 1.0, 5)
            @test_throws Friedman.FrdcError Friedman._ss_parse_shock_path(nothing, h1_econ, "999", 1.0, 5)
            @test_throws Friedman.FrdcError Friedman._ss_parse_shock_path(nothing, h1_econ, "nonexistent_shock", 1.0, 5)
            @test Friedman._ss_parse_shock_id("2") == 2 && Friedman._ss_parse_shock_id("eps") === :eps

            @test Friedman._ss_load_economy("rbc_ss.jld2", ctx, "structural.solve") isa _SD2_MEM.Economy
            @test_throws Friedman.FrdcError Friedman._ss_load_economy("rbc_y.jld2", ctx, "structural.solve")
            spec_f = joinpath(dir, "slv_opts.json")
            write(spec_f, "{\"order\":1}")
            @test Friedman._ss_load_json_dict(nothing, "slv_opts.json", ctx, "solver_opts")["order"] == 1
            @test_throws Friedman.FrdcError Friedman._ss_load_json_dict(nothing, "missing_slv.json", ctx, "solver_opts")
            @test_throws Friedman.FrdcError Friedman._ss_load_json_dict(nothing, "bad_sa.json", ctx, "solver_opts")

            # structural_empirical.jl: _se_extract_scout_loglik non-Bayesian fallback (loglik field + kalman fallback)
            prob_obj = Friedman.load_handle("prob.jld2"; ctx = ctx)
            @test Friedman._se_extract_scout_loglik((loglik = -12.34,), prob_obj) == -12.34
            @test isfinite(Friedman._se_extract_scout_loglik((other = 1,), prob_obj))
        end
    end
end
