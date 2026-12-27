# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using LinearAlgebra
using Statistics
using JSON3
using MacroEconometricModels
using Friedman

const _V22P_MEM = MacroEconometricModels

const _V22P_NK_DSL = """
@model V22PolicyNK begin
    @parameters begin
        beta = 0.99
        kappa = 0.15
        sigma = 1.0
        phi_pi = 1.5
        phi_y = 0.25
        rho_d = 0.7
        rho_i = 0.5
    end
    @variables infl, ygap, rate, d, mp
    @shocks eps_d, eps_i
    @equations begin
        :is_eq => ygap[t] = 𝔼[ygap[t + 1]] - (1 / sigma) * (rate[t] - 𝔼[infl[t + 1]]) + d[t]
        :nkpc  => infl[t] = beta * 𝔼[infl[t + 1]] + kappa * ygap[t]
        :tr    => rate[t] = phi_pi * infl[t] + phi_y * ygap[t] + mp[t]
        :dem   => d[t] = rho_d * d[t - 1] + eps_d[t]
        :mon   => mp[t] = rho_i * mp[t - 1] + eps_i[t]
    end
    @steady_state begin
        infl = 0.0
        ygap = 0.0
        rate = 0.0
        d = 0.0
        mp = 0.0
    end
end
"""

const _V22P_MW2_DSL = """
@model V22MW2 begin
    @parameters begin
        rho_a = 0.85
        sig_a = 0.02
        rho_i = 0.50
        sig_i = 0.06
        beta = 0.99
        kappa = 1.5
    end
    @variables x_a, x_i
    @shocks eps_a, eps_i
    @equations begin
        :agg_law  => x_a[t] = rho_a * x_a[t - 1] + sig_a * eps_a[t]
        :idio_law => x_i[t] = rho_i * x_i[t - 1] + sig_i * eps_i[t]
    end
    @information :firms begin
        channel = Shannon(capacity = kappa, units = :bits)
        noise = :idiosyncratic
        discount = beta
        :agg  => track(x_a[t], weight = 1.0)
        :idio => track(x_i[t], weight = 1.0)
    end
end
"""

function _v22p_ok(
    op_id::String,
    params::Dict{String,Any},
    ctx::Friedman.ExecutionContext;
    save = nothing,
    save_plot = nothing,
)
    env = Friedman.execute_op(op_id, params, ctx; save = save, save_plot = save_plot)
    env.status != "ok" && @warn "v220 policy op failed" op_id params err = env.error
    @test env.status == "ok"
    @test env.op == op_id
    @test env.error === nothing
    parsed = assert_envelope_v2(Friedman.render_output(env, ctx))
    @test parsed["status"] == "ok"
    @test parsed["op"] == op_id
    return env, parsed
end

function _v22p_check_roundtrip(
    op_id::String,
    fname::String,
    @nospecialize(obj),
    dir::AbstractString,
    ctx::Friedman.ExecutionContext,
)
    if hasmethod(_V22P_MEM.report, Tuple{IO,typeof(obj)})
        env_r, _ = _v22p_ok("report", Dict{String,Any}("handle" => fname, "backend" => "text"), ctx)
        @test haskey(env_r.reports, "text")
        rep_ref = assert_report_parity(obj, env_r.reports["text"]; backend = :text)
        assert_jld2_roundtrip(obj, dir; expected_report = rep_ref)
    else
        assert_jld2_roundtrip(obj, dir; check_report = false)
    end
    assert_refs_catalog_parity(op_id, obj)
    return nothing
end

@testset "Contracts: MacroEconometricModels v2.2.0 Structural Policy, GE JSON & RI" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            request_id = "v22p",
            cwd = dir,
            data_root = dir,
            seed = UInt64(22101),
            rng = Random.Xoshiro(22101),
        )

        # Shared empirical & structural fixtures
        vfit = fixture_var_fit()
        ts_var = fixture_ts_data()
        fc_v = _V22P_MEM.forecast(vfit, 6)
        irf_v = _V22P_MEM.irf(vfit, 6)
        Friedman.save_handle(vfit, "vfit.jld2"; ctx = ctx)
        Friedman.save_handle(ts_var, "ts_var.jld2"; ctx = ctx)
        Friedman.save_handle(fc_v, "fc_v.jld2"; ctx = ctx)
        Friedman.save_handle(irf_v, "irf_v.jld2"; ctx = ctx)

        nk_jl = joinpath(dir, "nk.jl")
        write(nk_jl, _V22P_NK_DSL)
        _v22p_ok("structural.build", Dict{String,Any}("dsl" => nk_jl), ctx; save = "nk.jld2")
        nk_econ = Friedman.load_handle("nk.jld2"; ctx = ctx)
        nk_sol = _V22P_MEM.solve(nk_econ; method = :gensys)
        Friedman.save_handle(nk_sol, "nk_sol.jld2"; ctx = ctx)

        H = 6
        base_nk = _V22P_MEM.baseline_path(nk_sol, :eps_d, [:infl => :infl, :ygap => :ygap], [:rate => :rate]; H = H)
        Friedman.save_handle(base_nk, "base_nk.jld2"; ctx = ctx)

        @testset "1. news-matrix (--policy-shocks), optimal, modesty, lucas-wedge & spanning" begin
            _v22p_ok("structural.policy.news-matrix", Dict{String,Any}(
                "handle" => "nk_sol.jld2",
                "policy_shocks" => ["eps_i"],
                "outcomes" => Dict("infl" => "infl", "ygap" => "ygap"),
                "instruments" => Dict("rate" => "rate"),
                "horizon" => H,
            ), ctx; save = "ce_nk.jld2")
            ce_nk = Friedman.load_handle("ce_nk.jld2"; ctx = ctx)
            @test ce_nk isa _V22P_MEM.PolicyCausalEffects && _V22P_MEM.is_square(ce_nk)
            assert_refs_catalog_parity("structural.policy.news-matrix", ce_nk)

            loss_spec = Dict{String,Any}("outcomes" => ["infl", "ygap"], "lambda" => [1.0, 0.5], "beta" => 0.99, "horizon" => H)
            _v22p_ok("structural.policy.optimal", Dict{String,Any}(
                "action" => "policy", "causal_effects" => "ce_nk.jld2",
                "baseline" => "base_nk.jld2", "loss" => loss_spec,
            ), ctx; save = "opt_pol.jld2")
            opt_pol = Friedman.load_handle("opt_pol.jld2"; ctx = ctx)
            @test opt_pol isa _V22P_MEM.PolicyCounterfactual
            _v22p_check_roundtrip("structural.policy.optimal", "opt_pol.jld2", opt_pol, dir, ctx)

            _v22p_ok("structural.policy.optimal", Dict{String,Any}(
                "action" => "policy", "causal_effects" => "ce_nk.jld2",
                "baseline" => "base_nk.jld2", "loss" => loss_spec, "floor" => -0.05,
            ), ctx; save = "opt_pol_zlb.jld2")
            @test all(z -> z >= -0.05 - 1e-8, Friedman.load_handle("opt_pol_zlb.jld2"; ctx = ctx).z_cf[1])

            _v22p_ok("structural.policy.optimal", Dict{String,Any}(
                "action" => "rule", "causal_effects" => "ce_nk.jld2", "loss" => loss_spec,
            ), ctx; save = "opt_rule.jld2")
            @test Friedman.load_handle("opt_rule.jld2"; ctx = ctx) isa _V22P_MEM.PolicyRule

            rule_spec = Dict{String,Any}("type" => "taylor", "rho" => 0.0, "phi_pi" => 2.0, "phi_y" => 0.5, "pi_var" => "infl", "y_var" => "ygap")
            _v22p_ok("structural.policy.modesty", Dict{String,Any}(
                "baseline" => "base_nk.jld2", "causal_effects" => "ce_nk.jld2",
                "rule" => rule_spec, "benchmark" => "ce_nk.jld2", "threshold" => 2.0,
            ), ctx; save = "mod_4h.jld2")
            mod_obj = Friedman.load_handle("mod_4h.jld2"; ctx = ctx)
            @test mod_obj isa _V22P_MEM.ModestyDiagnostic
            _v22p_check_roundtrip("structural.policy.modesty", "mod_4h.jld2", mod_obj, dir, ctx)
            mod_plts = assert_plot_export(mod_obj, joinpath(dir, "plt_mod"); formats = (:svg,))
            @test isfile(mod_plts[:svg].path)
            _v22p_ok("plot", Dict{String,Any}("handle" => "mod_4h.jld2", "out" => "mod.svg"), ctx)
            @test isfile(joinpath(dir, "mod.svg"))

            _v22p_ok("structural.policy.modesty", Dict{String,Any}(
                "handle" => "opt_pol.jld2", "benchmark" => "ce_nk.jld2", "threshold" => 2.0,
            ), ctx; save = "mod_2h.jld2")
            @test Friedman.load_handle("mod_2h.jld2"; ctx = ctx) isa _V22P_MEM.ModestyDiagnostic

            _v22p_ok("structural.policy.lucas-wedge", Dict{String,Any}(
                "baseline" => "base_nk.jld2", "causal_effects" => "ce_nk.jld2", "rule" => rule_spec,
            ), ctx; save = "lw.jld2")
            lw = Friedman.load_handle("lw.jld2"; ctx = ctx)
            @test lw isa _V22P_MEM.LucasWedgeDecomposition
            for j in eachindex(lw.x_news)
                @test isapprox(lw.x_news[j], lw.x_surprise[j] .+ lw.x_wedge[j]; atol = 1e-10)
            end
            for j in eachindex(lw.z_news)
                @test isapprox(lw.z_news[j], lw.z_surprise[j] .+ lw.z_wedge[j]; atol = 1e-10)
            end
            _v22p_check_roundtrip("structural.policy.lucas-wedge", "lw.jld2", lw, dir, ctx)
            lw_plts = assert_plot_export(lw, joinpath(dir, "plt_lw"); formats = (:svg,))
            @test isfile(lw_plts[:svg].path)
            _v22p_ok("plot", Dict{String,Any}("handle" => "lw.jld2", "out" => "lw.svg"), ctx)
            @test isfile(joinpath(dir, "lw.svg"))

            ce_emp = _V22P_MEM.PolicyCausalEffects(
                outcomes = ce_nk.outcomes,
                instruments = ce_nk.instruments,
                Theta_x = [M[:, 1:2] for M in ce_nk.Theta_x],
                Theta_z = [M[:, 1:2] for M in ce_nk.Theta_z],
                source = :var,
            )
            Friedman.save_handle(ce_emp, "ce_emp.jld2"; ctx = ctx)
            _v22p_ok("structural.policy.spanning", Dict{String,Any}(
                "baseline" => "base_nk.jld2",
                "causal_effects_emp" => "ce_emp.jld2",
                "causal_effects_full" => "ce_nk.jld2",
                "rule" => rule_spec,
                "n_sim" => 20,
            ), ctx; save = "span.jld2")
            span = Friedman.load_handle("span.jld2"; ctx = ctx)
            @test span isa _V22P_MEM.SpanningDiagnostic
            _v22p_check_roundtrip("structural.policy.spanning", "span.jld2", span, dir, ctx)
        end

        @testset "2. ConstrainedOPPResult (reproduce & plot views) & counterfactual-rule extensions" begin
            _v22p_ok("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "irf_v.jld2",
                "policy_shocks" => ["3"],
                "outcomes" => ["y1", "y2"],
                "instruments" => ["y3"],
                "horizon" => H,
            ), ctx; save = "ce_var.jld2")
            _v22p_ok("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "irf_v.jld2",
                "policy_shocks" => ["3"],
                "outcomes" => ["y1", "y2"],
                "instruments" => ["y3"],
                "horizon" => H,
                "normalize" => "unit",
            ), ctx)

            _v22p_ok("structural.policy.opp", Dict{String,Any}(
                "action" => "constrained",
                "causal_effects" => "ce_var.jld2",
                "forecast" => "fc_v.jld2",
                "loss" => Dict("outcomes" => ["y1", "y2"], "lambda" => [1.0, 1.0], "horizon" => H),
                "instrument_path" => Dict("y3" => fill(0.02, H)),
                "constraints" => Any[Dict("instrument" => "y3", "floor" => -0.5, "horizons" => [1, H])],
                "method" => "projection",
                "n_sim" => 10,
            ), ctx; save = "copp.jld2")
            copp = Friedman.load_handle("copp.jld2"; ctx = ctx)
            @test copp isa _V22P_MEM.ConstrainedOPPResult
            _v22p_check_roundtrip("structural.policy.opp", "copp.jld2", copp, dir, ctx)
            _v22p_ok("handle.reproduce", Dict{String,Any}("handle" => "copp.jld2"), ctx)
            for vw in ("paths", "delta")
                _v22p_ok("plot", Dict{String,Any}(
                    "handle" => "copp.jld2", "view" => vw, "out" => "copp_$(vw).svg",
                ), ctx)
                @test isfile(joinpath(dir, "copp_$(vw).svg"))
            end

            stack_rule = Dict{String,Any}(
                "type" => "stack",
                "name" => "stacked_taylor",
                "rules" => Any[
                    Dict("type" => "taylor", "rho" => 0.0, "phi_pi" => 1.8, "phi_y" => 0.4, "pi_var" => "infl", "y_var" => "ygap"),
                    Dict("type" => "output_gap", "y_var" => "ygap"),
                ],
            )
            _v22p_ok("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "rule",
                "causal_effects" => "ce_nk.jld2",
                "baseline" => "base_nk.jld2",
                "rule" => Dict("type" => "taylor", "rho" => 0.0, "phi_pi" => 2.0, "phi_y" => 0.5, "pi_var" => "infl", "y_var" => "ygap"),
                "mode" => "surprise",
                "floor" => -0.05,
                "ridge" => 0.01,
                "method" => "minnorm",
            ), ctx; save = "cf_ext.jld2")
            @test Friedman.load_handle("cf_ext.jld2"; ctx = ctx) isa _V22P_MEM.PolicyCounterfactual

            _v22p_ok("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "rule",
                "causal_effects" => "ce_nk.jld2",
                "baseline" => "base_nk.jld2",
                "rule" => stack_rule,
                "method" => "ls",
            ), ctx)

            _v22p_ok("structural.policy.counterfactual-rule", Dict{String,Any}(
                "action" => "behavioral",
                "causal_effects" => "ce_nk.jld2",
                "cognitive_discount" => 0.8,
                "decouple" => true,
            ), ctx; save = "ce_beh.jld2")
            @test Friedman.load_handle("ce_beh.jld2"; ctx = ctx) isa _V22P_MEM.PolicyCausalEffects
        end

        @testset "3. causal-effects across SVAR, LP, VECM, woodford_2003 & HANK" begin
            _v22p_ok("estimate.multivariate.svar", Dict{String,Any}(
                "handle" => "vfit.jld2", "pattern" => "recursive", "n_starts" => 1, "max_iter" => 50,
            ), ctx; save = "svar.jld2")
            _v22p_ok("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "svar.jld2", "policy_shocks" => ["3"],
                "outcomes" => ["y1", "y2"], "instruments" => ["y3"], "horizon" => 4,
            ), ctx)

            _v22p_ok("estimate.multivariate.lp", Dict{String,Any}(
                "data" => "ts_var.jld2", "shock" => "y3", "horizons" => 4, "lags" => 1,
            ), ctx; save = "lp.jld2")
            _v22p_ok("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "lp.jld2",
                "outcomes" => ["y1", "y2"], "instruments" => ["y3"], "horizon" => 4, "n_draws" => 10,
            ), ctx)

            _v22p_ok("estimate.multivariate.vecm", Dict{String,Any}(
                "data" => ":denmark", "lags" => 2, "rank" => "1",
            ), ctx; save = "vecm.jld2")
            _v22p_ok("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "vecm.jld2", "policy_shocks" => ["3"],
                "outcomes" => ["LRM", "LRY"], "instruments" => ["IBO"], "horizon" => 4,
            ), ctx)

            _v22p_ok("structural.preset", Dict{String,Any}(
                "name" => "woodford_2003", "overrides" => Dict("precision" => 10.0, "r" => 0.85),
            ), ctx; save = "wf.jld2")
            _v22p_ok("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "wf.jld2", "policy_shocks" => ["eps_x"],
                "outcomes" => ["y", "p"], "instruments" => ["x"], "horizon" => 6,
            ), ctx)

            _v22p_ok("structural.preset", Dict{String,Any}(
                "name" => "one_asset_hank", "overrides" => Dict("n_a" => 12, "n_e" => 2),
            ), ctx; save = "h1.jld2")
            _v22p_ok("structural.steady-state", Dict{String,Any}("handle" => "h1.jld2"), ctx; save = "h1_ss.jld2")
            _v22p_ok("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "h1_ss.jld2", "outcomes" => ["C", "K"],
                "rule_closure" => "market", "horizon" => 4, "t_horizon" => 16,
            ), ctx; save = "ce_h1.jld2")
            @test Friedman.load_handle("ce_h1.jld2"; ctx = ctx) isa _V22P_MEM.PolicyCausalEffects

            _v22p_ok("structural.ha-diagnostics", Dict{String,Any}(
                "handle" => "h1_ss.jld2", "action" => "grid", "block" => "household",
            ), ctx)
            _v22p_ok("structural.ha-diagnostics", Dict{String,Any}(
                "handle" => "h1_ss.jld2", "action" => "winberry-atom", "block" => "household", "n_moments" => 2,
            ), ctx)
        end

        @testset "4. GE JSON kwargs, vector strategic_complementarity, estimate_ri, RI transition & ABCD sufficiency" begin
            ge_spec = Dict{String,Any}(
                "name" => "ge_json_test",
                "parameters" => Dict("rho" => 0.8),
                "variables" => ["x", "z"],
                "shocks" => ["eps"],
                "equations" => ["x[t] = rho * x[t-1] + eps[t]", "z[t] = x[t]"],
                "steady_state" => Dict("x" => 0.0, "z" => 0.0),
                "unknowns" => ["x"],
                "targets" => ["z"],
                "ge_shocks" => ["eps"],
                "exogenous" => Dict("eps" => 0.0),
                "bounds" => Dict("x" => [-10.0, 10.0]),
                "initial_guess" => [0.0],
                "compile_now" => true,
            )
            _v22p_ok("structural.build", Dict{String,Any}("spec" => ge_spec, "kind" => "economy"), ctx; save = "ge_econ.jld2")
            ge_econ = Friedman.load_handle("ge_econ.jld2"; ctx = ctx)
            ge_meta = Dict{Symbol,Any}(ge_econ.ir.metadata)
            @test ge_meta[:ge_unknowns] == [:x]
            @test ge_meta[:ge_targets] == [:z]
            @test ge_meta[:ge_shocks] == [:eps]
            @test ge_meta[:ge_exogenous][:eps] == 0.0
            @test ge_meta[:ge_bounds][:x] == (-10.0, 10.0)
            @test ge_meta[:ge_guess] == [0.0]

            # Multi-block RI with vector --strategic-complementarity
            mw_jl = joinpath(dir, "mw2.jl")
            write(mw_jl, _V22P_MW2_DSL)
            _v22p_ok("structural.build", Dict{String,Any}("dsl" => mw_jl), ctx; save = "mw2.jld2")
            _v22p_ok("structural.solve", Dict{String,Any}(
                "handle" => "mw2.jld2",
                "solver" => "rational_inattention",
                "strategic_complementarity" => [0.3, 0.7],
                "horizon" => 12,
            ), ctx; save = "mw2_sol.jld2")
            @test Friedman.load_handle("mw2_sol.jld2"; ctx = ctx) isa _V22P_MEM.MultiBlockRISolution

            # estimate_ri and dynamic RI structural.transition on sims_2003
            _v22p_ok("structural.preset", Dict{String,Any}(
                "name" => "sims_2003", "overrides" => Dict("capacity" => 0.75, "units" => "bits"),
            ), ctx; save = "sims.jld2")
            sims_econ = Friedman.load_handle("sims.jld2"; ctx = ctx)
            sims_sol = _V22P_MEM.solve(sims_econ)
            sim_raw = _V22P_MEM.simulate(sims_sol, 80; burn = 40, rng = Random.Xoshiro(22102))
            ts_ri = _V22P_MEM.TimeSeriesData(hcat(sim_raw.states, sim_raw.actions); varnames = ["x", "u"])
            Friedman.save_handle(ts_ri, "sims_data.jld2"; ctx = ctx)

            _v22p_ok("structural.estimate", Dict{String,Any}(
                "economy" => "sims.jld2",
                "data" => "sims_data.jld2",
                "estimator" => "mle",
                "estimator_opts" => Dict("estimate_param" => "capacity"),
            ), ctx; save = "ri_est.jld2")
            ri_est = Friedman.load_handle("ri_est.jld2"; ctx = ctx)
            @test ri_est isa _V22P_MEM.RIEstimationResult
            @test isfinite(ri_est.capacity) && ri_est.capacity > 0.0

            _v22p_ok("structural.transition", Dict{String,Any}(
                "handle" => "sims.jld2",
                "shock_path" => Any[Any[2.0]],
                "periods" => 10,
            ), ctx; save = "ri_dyn.jld2")
            @test Friedman.load_handle("ri_dyn.jld2"; ctx = ctx) isa _V22P_MEM.DynamicRISolution

            rbc_econ = fixture_rbc_economy()
            Friedman.save_handle(rbc_econ, "rbc.jld2"; ctx = ctx)
            _v22p_ok("structural.abcd", Dict{String,Any}(
                "handle" => "rbc.jld2", "action" => "sufficiency", "observables" => ["Y"], "horizon" => 6,
            ), ctx)
        end
    end
end
