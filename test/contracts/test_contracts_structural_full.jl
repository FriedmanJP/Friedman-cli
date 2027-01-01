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

const _SF_MEM = MacroEconometricModels

function _sf_nk_economy()
    return _SF_MEM.@model SFTestNK begin
        @parameters begin
            β = 0.99
            κ = 0.10
            σ = 1.0
            ϕ_π = 1.5
            ϕ_y = 0.125
            ρ_r = 0.5
            ρ_a = 0.8
            σ_m = 0.01
            σ_a = 0.01
        end
        @variables begin
            y
            π
            i
            a
        end
        @shocks begin
            ε_m ~ Normal(0, σ_m)
            ε_a ~ Normal(0, σ_a)
        end
        @equations begin
            :is     => y[t] = 𝔼[y[t + 1]] - (1 / σ) * (i[t] - 𝔼[π[t + 1]]) + a[t]
            :nkpc   => π[t] = β * 𝔼[π[t + 1]] + κ * y[t]
            :taylor => i[t] = ρ_r * i[t - 1] + (1 - ρ_r) * (ϕ_π * π[t] + ϕ_y * y[t]) + ε_m[t]
            :demand => a[t] = ρ_a * a[t - 1] + ε_a[t]
        end
        @steady_state begin
            y = 0.0
            π = 0.0
            i = 0.0
            a = 0.0
        end
    end
end

@testset "Contracts: Structural Builders, Presets, Solvers, Empirical, Policy & Sweep Edge Paths" begin
    @testset "1. All 16 Solvers, Univariate/Joint Priors & Presets Info/Coercion Builders" begin
        solvers_ok = [
            ("perturbation", Dict("order" => 1, "method" => "gensys")),
            ("bk", Dict("order" => 1)),
            ("egm", Dict("max_iter" => 50, "tol" => 1e-6)),
            ("two_asset_egm", Dict("max_iter" => 20, "howard_steps" => 5)),
            ("dcegm", Dict("max_iter" => 20)),
            ("howard_vfi", Dict("max_iter" => 20, "howard_steps" => 5)),
            ("upwind_hjb", Dict("max_iter" => 20, "dt" => 1.0)),
            ("lifecycle_egm", Dict("max_iter" => 20)),
            ("ssj", Dict("T_horizon" => 20, "endogenous_gain" => false, "unknowns" => ["K"])),
            ("winberry", Dict("n_moments" => 2, "n_quad" => 5)),
            ("krusell_smith", Dict("T_sim" => 50, "burnin" => 10, "max_outer" => 2, "seed" => 7)),
            ("projection", Dict("degree" => 3, "max_iter" => 20)),
            ("pfi", Dict("degree" => 3, "damping" => 0.5)),
            ("vfi", Dict("max_iter" => 20, "howard_steps" => 3)),
            ("rational_inattention", Dict("horizon" => 10, "ma_trunc" => 10)),
            ("sticky_info", Dict("max_lag" => 10, "trunc" => 10)),
            ("dispersed_info", Dict("ma_trunc" => 10, "max_iter" => 20)),
        ]
        for (sname, sopts) in solvers_ok
            @test Friedman.build_solver(sname, sopts) isa _SF_MEM.AbstractSolver
        end
        err_slv = try Friedman.build_solver("perturb_typo"); nothing catch ex; ex end
        @test err_slv isa Friedman.FrdcError && err_slv.code == "usage/unknown-solver" && err_slv.suggested_patch !== nothing
        err_opt = try Friedman.build_solver("egm", Dict("max_iters" => 10)); nothing catch ex; ex end
        @test err_opt isa Friedman.FrdcError && err_opt.code == "usage/invalid-solver-option" && err_opt.suggested_patch !== nothing

        # All 16 univariate prior distributions + dict-keyed PriorSpec + JointPrior
        priors_dict = Dict{String,Any}(
            "p1" => Dict("dist" => "NormalMS", "mean" => 0.5, "std" => 0.1, "bounds" => [0.0, 1.0]),
            "p2" => Dict("dist" => "BetaMS", "mean" => 0.5, "std" => 0.1, "lower" => 0.0, "upper" => 1.0),
            "p3" => Dict("dist" => "GammaMS", "mean" => 1.0, "std" => 0.2),
            "p4" => Dict("dist" => "InvGamma1MS", "mean" => 0.05, "std" => 0.02),
            "p5" => Dict("dist" => "InvGamma2MS", "mean" => 0.05, "std" => 0.02),
            "p6" => Dict("dist" => "UniformMS", "mean" => 0.5, "std" => 0.1),
            "p7" => Dict("dist" => "UniformMS", "lower" => 0.1, "upper" => 0.9),
            "p8" => Dict("dist" => "Normal", "params" => [0.0, 1.0]),
            "p9" => Dict("dist" => "Beta", "alpha" => 2.0, "beta" => 2.0),
            "p10" => Dict("dist" => "Gamma", "shape" => 2.0, "scale" => 0.5),
            "p11" => Dict("dist" => "InverseGamma", "shape" => 3.0, "scale" => 1.0),
            "p12" => Dict("dist" => "InverseGamma1", "s" => 0.05, "nu" => 4.0),
            "p13" => Dict("dist" => "Uniform", "lower" => 0.0, "upper" => 1.0),
            "p14" => Dict("dist" => "LogNormal", "mu" => 0.0, "sigma" => 0.5),
            "p15" => Dict("dist" => "Exponential", "theta" => 1.0),
            "p16" => Dict("dist" => "TDist", "df" => 5.0),
        )
        ps = Friedman.build_priors_from_json(priors_dict)
        @test ps isa _SF_MEM.PriorSpec && length(ps.param_names) == 16

        jp = Friedman.build_priors_from_json(Dict(
            "kind" => "joint", "params" => ["a", "b"], "dist" => "MvNormal",
            "mean" => [0.0, 0.0], "cov" => [[1.0, 0.0], [0.0, 1.0]], "lower" => -2.0, "upper" => [2.0, 2.0],
        ))
        @test jp isa _SF_MEM.JointPrior
        @test_throws Friedman.FrdcError Friedman.build_priors_from_json(Dict("x" => Dict("dist" => "CauchyBogus")))
        @test_throws Friedman.FrdcError Friedman.build_priors_from_json(Dict("x" => Dict("mean" => 1.0)))

        # Preset coercion, kind filter & _attach_info_to_object
        @test Friedman.list_presets_table(; kind = "model").name isa Vector{String}
        @test Friedman.list_presets_table(; kind = "block").name isa Vector{String}
        @test_throws Friedman.FrdcError Friedman.list_presets_table(; kind = "invalid")

        @test Friedman._coerce_preset_kwarg(:huggett, :info, Dict("type" => "full")) isa _SF_MEM.FullInformation
        @test Friedman._coerce_preset_kwarg(:huggett, :n_a, 20.0) == 20
        @test Friedman._coerce_preset_kwarg(:huggett, :endogenous_labor, "true") === true
        @test Friedman._coerce_preset_kwarg(:huggett, :endogenous_labor, "false") === false
        @test Friedman._coerce_preset_kwarg(:huggett, :foo, [1, 2]) == Float64[1.0, 2.0]
        @test isinf(Friedman._coerce_preset_kwarg(:huggett, :foo, "inf"))
        @test Friedman._coerce_preset_kwarg(:huggett, :foo, "-inf") == -Inf
        @test Friedman._coerce_preset_kwarg(:huggett, :foo, "2.5") == 2.5
        @test_throws Friedman.FrdcError Friedman._coerce_preset_kwarg(:huggett, :info, 123)
        @test_throws Friedman.FrdcError Friedman._coerce_preset_kwarg(:huggett, :n_a, 1.5)
        @test_throws Friedman.FrdcError Friedman._coerce_preset_kwarg(:huggett, :endogenous_labor, "maybe")

        econ_nk = _sf_nk_economy()
        @test Friedman._attach_info_to_object(econ_nk, Dict("type" => "cognitive_discounting", "m" => 0.85)) isa _SF_MEM.Economy
        @test Friedman._attach_info_to_object(econ_nk, "full") isa _SF_MEM.Economy
        @test Friedman._attach_info_to_object(econ_nk, Dict{String,Any}()) === econ_nk
        @test_throws Friedman.FrdcError Friedman._attach_info_to_object(econ_nk, 42)
        @test_throws Friedman.FrdcError Friedman._attach_info_to_object(fixture_ts_data(), _SF_MEM.FullInformation())
    end

    @testset "2. Structural Solve Ops: OccBin, Information, HA Diagnostics & SSJ Jacobian" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "sf-solve", cwd = dir, data_root = dir, seed = UInt64(5101))
            econ_nk = _sf_nk_economy()
            Friedman.save_handle(econ_nk, "nk.jld2"; ctx = ctx)

            # OccBin solve (JSON string constraint) & irf (JSON object constraint)
            env_occ1 = Friedman.execute_op("structural.occbin", Dict{String,Any}(
                "handle" => "nk.jld2",
                "mode" => "solve",
                "constraint" => "\"i[t] >= -0.02\"",
                "periods" => 12,
                "shock_size" => -0.05,
                "max_iter" => 30,
            ), ctx)
            @test env_occ1.status == "ok"

            env_occ2 = Friedman.execute_op("structural.occbin", Dict{String,Any}(
                "handle" => "nk.jld2",
                "mode" => "irf",
                "constraint" => Dict("variable" => "i", "op" => ">=", "bound" => -0.02),
                "periods" => 12,
                "shock_size" => -0.05,
                "max_iter" => 30,
            ), ctx)
            @test env_occ2.status == "ok"

            @test Friedman.execute_op("structural.occbin", Dict{String,Any}(
                "handle" => "nk.jld2", "constraint" => "bad constraint",
            ), ctx).status == "error"

            # structural.information: attach, capacity, cg-slope, implied-cg-slope, cg-test
            env_inf_a = Friedman.execute_op("structural.information", Dict{String,Any}(
                "action" => "attach", "handle" => "nk.jld2",
                "info" => Dict("type" => "shannon", "capacity" => 2.0),
            ), ctx; save = "nk_shannon.jld2")
            @test env_inf_a.status == "ok" && isfile(joinpath(dir, "nk_shannon.jld2"))

            env_inf_cap = Friedman.execute_op("structural.information", Dict{String,Any}(
                "action" => "capacity", "handle" => "nk_shannon.jld2",
            ), ctx)
            @test env_inf_cap.status == "ok"

            env_wf = Friedman.execute_op("structural.preset", Dict{String,Any}(
                "name" => "woodford_2003", "overrides" => Dict("precision" => 100.0, "r" => 0.85),
            ), ctx; save = "wf.jld2")
            @test env_wf.status == "ok"
            env_inf_icg = Friedman.execute_op("structural.information", Dict{String,Any}(
                "action" => "implied-cg-slope", "handle" => "wf.jld2",
            ), ctx)
            @test env_inf_icg.status == "ok"

            rng = Random.Xoshiro(5102)
            f_ser = cumsum(0.2 .* randn(rng, 40))
            y_ser = f_ser .+ 0.3 .* vcat(0.0, diff(f_ser)) .+ 0.1 .* randn(rng, 40)
            y_csv, f_csv = joinpath(dir, "cg_y.csv"), joinpath(dir, "cg_f.csv")
            write(y_csv, "v\n" * join(string.(y_ser), "\n") * "\n")
            write(f_csv, "v\n" * join(string.(f_ser), "\n") * "\n")
            @test Friedman.execute_op("structural.information", Dict{String,Any}(
                "action" => "cg-test", "realized" => y_csv, "forecast" => f_csv, "hac_lags" => "2",
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.information", Dict{String,Any}(
                "action" => "cg-test", "realized" => y_csv, "forecast" => f_csv, "hac_lags" => "auto",
            ), ctx).status == "ok"

            # structural.ha-diagnostics matching-probs via explicit f/q, f/theta, q/theta, and TimeSeriesData
            f_p = fill(0.35, 6); q_p = fill(0.65, 6); th_p = f_p ./ q_p
            for kw_m in (
                Dict{String,Any}("action" => "matching-probs", "f_path" => f_p, "q_path" => q_p),
                Dict{String,Any}("action" => "matching-probs", "f_path" => f_p, "theta_path" => th_p),
                Dict{String,Any}("action" => "matching-probs", "q_path" => q_p, "theta_path" => th_p),
            )
                @test Friedman.execute_op("structural.ha-diagnostics", kw_m, ctx).status == "ok"
            end
            ts_fq = _SF_MEM.TimeSeriesData(hcat(f_p, q_p); varnames = ["f", "q"], frequency = _SF_MEM.Quarterly)
            Friedman.save_handle(ts_fq, "fq.jld2"; ctx = ctx)
            @test Friedman.execute_op("structural.ha-diagnostics", Dict{String,Any}(
                "action" => "matching-probs", "handle" => "fq.jld2",
            ), ctx).status == "ok"

            # structural.steady-state + HA diagnostics (grid, euler, winberry-atom, ineq-irf, htm wrong-kind) + ssj-jacobian on lightweight Huggett preset
            env_hug = Friedman.execute_op("structural.preset", Dict{String,Any}(
                "name" => "huggett", "overrides" => Dict("n_a" => 25),
            ), ctx; save = "hug.jld2")
            @test env_hug.status == "ok"
            env_hss = Friedman.execute_op("structural.steady-state", Dict{String,Any}(
                "handle" => "hug.jld2",
            ), ctx; save = "hug_ss.jld2")
            @test env_hss.status == "ok"
            # UX-13: incompatible solver on HA Economy returns exit 4 spec/invalid + suggested_patch -> "ssj"
            env_hug_bad = Friedman.execute_op("structural.solve", Dict{String,Any}(
                "handle" => "hug.jld2", "solver" => "egm",
            ), ctx)
            @test env_hug_bad.status == "error" && env_hug_bad.error.code == "spec/invalid" && env_hug_bad.error.exit_code == 4
            @test env_hug_bad.error.retryable === false && env_hug_bad.error.fixable_by_args === true && env_hug_bad.error.suggested_patch !== nothing
            @test env_hug_bad.error.suggested_patch[1]["path"] == "/params/solver" && env_hug_bad.error.suggested_patch[1]["value"] == "ssj"
            # M222-08: Reiter capital_timing extracted into solve kwargs (and bogus value rejected cleanly)
            r_opts = Dict{String,Any}("n_reduced" => 10, "capital_timing" => "predetermined")
            r_extra = Friedman._ss_extract_solve_extra!(r_opts, "reiter", nothing, nothing, Dict{Symbol,Any}(:order => 1, :horizon => nothing))
            @test r_extra["capital_timing"] === :predetermined && !haskey(r_opts, "capital_timing")
            err_ct = try
                Friedman._ss_extract_solve_extra!(Dict{String,Any}("capital_timing" => "predet"), "reiter", nothing, nothing, Dict{Symbol,Any}(:order => 1, :horizon => nothing))
                nothing
            catch ex
                ex
            end
            @test err_ct isa Friedman.FrdcError && err_ct.code == "usage/invalid-solver-option" && err_ct.exit_code == 2 && err_ct.suggested_patch !== nothing
            hug_ss = Friedman.load_handle("hug_ss.jld2"; ctx = ctx)
            r_ss = Float64(hug_ss.prices[:r])
            @test Friedman.execute_op("structural.ssj-jacobian", Dict{String,Any}(
                "handle" => "hug.jld2", "periods" => 6,
                "unknowns" => ["r"], "targets" => ["bond_mkt"], "shock_ports" => ["w"],
                "exogenous" => Dict("r" => r_ss, "w" => 1.0),
            ), ctx).status == "ok"
            for act in ("grid", "euler", "winberry-atom", "ineq-irf")
                @test Friedman.execute_op("structural.ha-diagnostics", Dict{String,Any}(
                    "action" => act, "handle" => "hug_ss.jld2", "periods" => 6,
                ), ctx).status == "ok"
            end
            @test Friedman.execute_op("structural.ha-diagnostics", Dict{String,Any}(
                "action" => "winberry-atom",
                "grid" => [0.0, 0.5, 1.0, 2.0, 4.0],
                "dist" => [0.2, 0.3, 0.25, 0.15, 0.1],
                "n_moments" => 2,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.ha-diagnostics", Dict{String,Any}(
                "action" => "htm", "handle" => "hug_ss.jld2",
            ), ctx).error.code == "spec/wrong-handle-type"
        end
    end

    @testset "3. Structural Empirical Ops: Observe, Priors, Identification, Estimate, Summary, Predictive & Policy" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "sf-emp", cwd = dir, data_root = dir, seed = UInt64(5201))
            econ_rbc = fixture_rbc_economy()
            sol_rbc = _SF_MEM.solve(econ_rbc; method = :perturbation, order = 1)
            sim_raw = _SF_MEM.simulate(sol_rbc, 45; rng = Random.Xoshiro(5202))
            sim_mat = sim_raw isa AbstractMatrix ? Matrix{Float64}(sim_raw) : Matrix{Float64}(sim_raw.data)
            ts_rbc = _SF_MEM.TimeSeriesData(sim_mat[:, 1:1]; varnames = ["Y"], frequency = _SF_MEM.Quarterly)
            Friedman.save_handle(econ_rbc, "rbc.jld2"; ctx = ctx)
            Friedman.save_handle(ts_rbc, "rbc_y.jld2"; ctx = ctx)

            # structural.observe
            env_obs1 = Friedman.execute_op("structural.observe", Dict{String,Any}(
                "observables" => ["Y"], "measurement_error" => [0.005],
            ), ctx; save = "obs.jld2")
            @test env_obs1.status == "ok"
            @test Friedman.execute_op("structural.observe", Dict{String,Any}(
                "spec" => Dict("equations" => [Dict("obs" => "Y", "expr" => "Y", "noise_sd" => 0.005)]),
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.observe", Dict{String,Any}(), ctx).error.code == "usage/missing-required"
            @test Friedman.execute_op("structural.observe", Dict{String,Any}(
                "observables" => ["Y"], "spec" => Dict("observables" => ["Y"]),
            ), ctx).error.code == "usage/conflicting-options"

            # structural.priors via --spec-file
            pr_spec = Dict{String,Any}(
                "marginals" => Any[
                    Dict("param" => "ρ", "dist" => "BetaMS", "mean" => 0.90, "std" => 0.05),
                    Dict("param" => "σ_a", "dist" => "InvGamma1MS", "mean" => 0.01, "std" => 0.005),
                ],
            )
            pr_file = joinpath(dir, "priors.json")
            write(pr_file, JSON3.write(pr_spec))
            @test Friedman.execute_op("structural.priors", Dict{String,Any}("spec_file" => pr_file), ctx; save = "priors.jld2").status == "ok"

            # structural.identification (rank & search-observables)
            @test Friedman.execute_op("structural.identification", Dict{String,Any}(
                "handle" => "rbc.jld2", "param_names" => ["ρ", "σ_a"], "observables" => ["Y"],
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.identification", Dict{String,Any}(
                "action" => "search-observables", "handle" => "rbc.jld2", "k_obs" => 1, "max_combinations" => 5,
            ), ctx).status == "ok"

            # structural.estimate with --scout + --checkpoint-to -> posterior-summary (all 4 actions) & predictive (all 3 modes)
            env_est = Friedman.execute_op("structural.estimate", Dict{String,Any}(
                "economy" => "rbc.jld2",
                "data" => "rbc_y.jld2",
                "observe" => "obs.jld2",
                "priors" => "priors.jld2",
                "estimator" => "rwmh",
                "estimator_opts" => Dict("n_draws" => 30, "burnin" => 10, "n_chains" => 1),
                "scout" => true,
                "checkpoint_to" => "post.jld2",
            ), ctx)
            @test env_est.status == "ok" && isfile(joinpath(dir, "post.jld2"))

            for act in ("summary", "diagnostics", "table", "marginal-likelihood")
                @test Friedman.execute_op("structural.posterior-summary", Dict{String,Any}(
                    "handle" => "post.jld2", "action" => act,
                ), ctx).status == "ok"
            end

            @test Friedman.execute_op("structural.predictive", Dict{String,Any}(
                "handle" => "rbc.jld2", "mode" => "prior", "priors" => "priors.jld2",
                "observables" => ["Y"], "n_draws" => 5, "periods" => 6,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.predictive", Dict{String,Any}(
                "handle" => "post.jld2", "mode" => "posterior", "n_draws" => 6, "periods" => 6,
            ), ctx).status == "ok"
            @test Friedman.execute_op("structural.predictive", Dict{String,Any}(
                "handle" => "post.jld2", "mode" => "check", "data" => "rbc_y.jld2", "n_draws" => 6,
            ), ctx).status == "ok"

            # structural.policy: news-matrix, causal-effects, counterfactual-rule (rule + moments)
            econ_nk = _sf_nk_economy()
            Friedman.save_handle(econ_nk, "nk.jld2"; ctx = ctx)
            @test Friedman.execute_op("structural.policy.news-matrix", Dict{String,Any}(
                "handle" => "nk.jld2", "policy_shock" => "ε_m",
                "outcomes" => ["y", "π"], "instruments" => ["i"], "horizon" => 8,
            ), ctx; save = "ce_nk.jld2").status == "ok"

            vfit = fixture_var_fit()
            irf_v = _SF_MEM.irf(vfit, 8)
            Friedman.save_handle(vfit, "var.jld2"; ctx = ctx)
            Friedman.save_handle(irf_v, "irf.jld2"; ctx = ctx)
            @test Friedman.execute_op("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "var.jld2", "policy_shocks" => ["y3"],
                "outcomes" => ["y1", "y2"], "instruments" => ["y3"], "horizon" => 6,
            ), ctx; save = "ce_var.jld2").status == "ok"

            @test Friedman.execute_op("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "rule", "causal_effects" => "ce_var.jld2",
                "rule" => Dict("weights" => Dict("y1" => 1.5, "y2" => 0.5)),
                "baseline" => "irf.jld2", "shock" => "1",
            ), ctx).status == "ok"

            @test Friedman.execute_op("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "moments", "causal_effects" => "ce_var.jld2",
                "rule" => Dict("weights" => Dict("y1" => 1.5, "y2" => 0.5)),
                "model" => "var.jld2", "frequencies" => "business_cycle",
            ), ctx).status == "ok"

            # Sweep: zip mode + sobol mode + IRF metric extraction + mock broker shard
            env_sw_zip = Friedman.execute_op("sweep", Dict{String,Any}(
                "handle" => "nk.jld2", "grid_mode" => "zip", "solve_order" => 1,
                "grid" => Dict("ϕ_π" => Any[1.5, 2.0], "ϕ_y" => Any[0.125, 0.25]),
                "metrics" => Any["irf.y.ε_m.1", "steady_state.y"],
            ), ctx)
            @test env_sw_zip.status == "ok" && env_sw_zip.tables[1].nrows_total == 2

            env_sw_sob = Friedman.execute_op("sweep", Dict{String,Any}(
                "handle" => "nk.jld2", "grid_mode" => "sobol", "max_points" => 2, "solve_order" => 1,
                "grid" => Dict("ϕ_π" => Any[1.4, 2.2]),
                "metrics" => Any["steady_state.y"],
            ), ctx)
            @test env_sw_sob.status == "ok" && env_sw_sob.tables[1].nrows_total == 2

            sock_sw = Sys.iswindows() ? "\\\\.\\pipe\\frdc-sw-$(getpid())-$(time_ns())" : joinpath(dir, "sw.sock")
            srv = Sockets.listen(sock_sw)
            stop_sw = Threads.Atomic{Bool}(false)
            j_cnt = Threads.Atomic{Int}(0)
            stask = Threads.@spawn begin
                while !stop_sw[]
                    c = try Sockets.accept(srv) catch; break end
                    try
                        fr = Friedman.read_frame(c)
                        if fr !== nothing
                            req = JSON3.read(String(copy(fr.payload)), Dict{String,Any})
                            act = String(get(req, "action", ""))
                            if act == "submit"
                                n = Threads.atomic_add!(j_cnt, 1) + 1
                                resp = Dict("ok" => true, "job_id" => "swj-$(n)")
                                Friedman.write_frame(c, Friedman.IPCFrame(Friedman.MSG_JOB_ACCEPTED, Vector{UInt8}(codeunits(JSON3.write(resp))); version = Friedman.FRDIPC_VERSION_3, stream_id = fr.stream_id))
                            elseif act == "wait"
                                jids = get(req, "job_ids", Any[])
                                jobs = [Dict("job_id" => string(j), "state" => "succeeded", "elapsed_ms" => 5,
                                    "result" => JSON3.write(Dict("tables" => [Dict("columns" => Dict("nobs" => [30]))]))) for j in jids]
                                resp = Dict("ok" => true, "jobs" => jobs)
                                Friedman.write_frame(c, Friedman.IPCFrame(Friedman.MSG_JOB_STATE, Vector{UInt8}(codeunits(JSON3.write(resp))); version = Friedman.FRDIPC_VERSION_3, stream_id = fr.stream_id))
                            end
                        end
                    catch
                    finally
                        isopen(c) && close(c)
                    end
                end
            end
            try
                ctx_sw = Friedman.ExecutionContext(; cwd = dir, data_root = dir, env = Dict("FRDC_SOCKET" => sock_sw))
                env_sw_br = Friedman.execute_op("sweep", Dict{String,Any}(
                    "op" => "data.simulate",
                    "base_params" => Dict("dgp" => "var"),
                    "grid" => Dict("n_obs" => Any[30, 35]),
                    "metrics" => Any["nobs"],
                    "shard" => "broker",
                ), ctx_sw)
                @test env_sw_br.status == "ok" && env_sw_br.tables[1].nrows_total == 2
            finally
                stop_sw[] = true
                try close(srv) catch; end
                try wait(stask) catch; end
                !Sys.iswindows() && ispath(sock_sw) && rm(sock_sw; force = true)
            end
        end
    end
end
