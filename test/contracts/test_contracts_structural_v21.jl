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
using Tables
using MacroEconometricModels
using Friedman

const _V21_MEM = MacroEconometricModels

const _V21_PF_RBC_DSL = """
@model V21PerfectForesightRBC begin
    @parameters begin
        beta = 0.99
        alpha = 0.36
        delta = 0.025
        gamma = 2.0
    end
    @variables c, k, y
    @shocks eps
    @equations begin
        :euler => c[t]^(-gamma) = beta * c[t + 1]^(-gamma) * (alpha * k[t]^(alpha - 1) + 1 - delta)
        :prod  => y[t] = k[t - 1]^alpha + eps[t]
        :cap   => k[t] = (1 - delta) * k[t - 1] + y[t] - c[t]
    end
    @steady_state begin
        k = ((1 / beta - 1 + delta) / alpha)^(1 / (alpha - 1))
        y = k^alpha
        c = y - delta * k
    end
end
"""

const _V21_AUTO_NSSS_RBC_DSL = """
@model V21AutoNSSSRBC begin
    @parameters begin
        beta = 0.99
        alpha = 0.36
        delta = 0.025
        gamma = 2.0
    end
    @variables c, k, y
    @shocks eps
    @equations begin
        :euler => c[t]^(-gamma) = beta * c[t + 1]^(-gamma) * (alpha * k[t]^(alpha - 1) + 1 - delta)
        :prod  => y[t] = k[t - 1]^alpha + eps[t]
        :cap   => k[t] = (1 - delta) * k[t - 1] + y[t] - c[t]
    end
end
"""

function _v21_exec_ok(
    op_id::String,
    params::Dict{String,Any},
    ctx::Friedman.ExecutionContext;
    save = nothing,
    save_plot = nothing,
)
    env = Friedman.execute_op(op_id, params, ctx; save = save, save_plot = save_plot)
    @test env.status == "ok"
    @test env.op == op_id
    @test env.error === nothing
    parsed = assert_envelope_v2(Friedman.render_output(env, ctx))
    @test parsed["status"] == "ok"
    @test parsed["op"] == op_id
    return env, parsed
end

function _v21_exec_err(
    op_id::String,
    params::Dict{String,Any},
    ctx::Friedman.ExecutionContext;
    expected_code::String,
    expected_exit::Int,
)
    env = Friedman.execute_op(op_id, params, ctx)
    @test env.status == "error"
    @test env.error !== nothing
    parsed = assert_envelope_v2(Friedman.render_output(env, ctx))
    @test parsed["status"] == "error"
    err_d = assert_error_self_healing(parsed["error"]; expected_exit = expected_exit)
    @test err_d["code"] == expected_code
    return env, parsed
end

function _v21_table_by_name(parsed::Dict{String,Any}, name::String)
    for t in parsed["tables"]
        String(t["name"]) == name && return t
    end
    return nothing
end

function _v21_assert_tri_report_parity(handle_ref::String, @nospecialize(obj), ctx::Friedman.ExecutionContext)::String
    text_ref = ""
    for (bstr, bsym) in (("text", :text), ("latex", :latex), ("html", :html))
        env_r, _ = _v21_exec_ok("report", Dict{String,Any}("handle" => handle_ref, "backend" => bstr), ctx)
        @test haskey(env_r.reports, bstr)
        ref = assert_report_parity(obj, env_r.reports[bstr]; backend = bsym)
        bsym === :text && (text_ref = ref)
    end
    return text_ref
end

@testset "Contracts & Oracles: Structural Macro v2.1.3 End-to-End Suites" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            cwd = dir,
            data_root = dir,
            seed = UInt64(21001),
            rng = Random.Xoshiro(21001),
        )

        @testset "A. Epstein-Zin & Macro-Finance: order-3 perturbation, risky SS, asset pricing & risky-SS IRF" begin
            _v21_exec_ok("structural.preset", Dict{String,Any}("name" => "caldara_ez_rbc"), ctx; save = "ez_econ.jld2")
            ez_econ = Friedman.load_handle("ez_econ.jld2"; ctx = ctx, cache = nothing)
            @test ez_econ isa _V21_MEM.Economy

            _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}("handle" => "ez_econ.jld2", "solver" => "perturbation", "order" => 3),
                ctx;
                save = "ez_sol3.jld2",
            )
            ez_sol3 = Friedman.load_handle("ez_sol3.jld2"; ctx = ctx, cache = nothing)
            @test ez_sol3 isa _V21_MEM.PerturbationSolution
            @test ez_sol3.order == 3
            @test _V21_MEM.is_determined(ez_sol3)

            _, p_sss = _v21_exec_ok(
                "structural.stochastic-steady-state",
                Dict{String,Any}("handle" => "ez_sol3.jld2", "method" => "pruned"),
                ctx;
                save = "ez_sss.jld2",
            )
            @test _v21_table_by_name(p_sss, "summary") !== nothing
            @test _v21_table_by_name(p_sss, "variables") !== nothing
            ez_sss = Friedman.load_handle("ez_sss.jld2"; ctx = ctx, cache = nothing)
            @test ez_sss isa _V21_MEM.StochasticSteadyState
            @test ez_sss.converged
            @test ez_sss.order == 3
            assert_jld2_roundtrip(ez_sss, dir; expected_report = _v21_assert_tri_report_parity("ez_sss.jld2", ez_sss, ctx))

            _, p_apm = _v21_exec_ok(
                "structural.asset-pricing",
                Dict{String,Any}(
                    "handle" => "ez_sol3.jld2",
                    "maturities" => [1, 4, 8],
                    "n_periods" => 200,
                    "burnin" => 100,
                    "n_gh" => 3,
                ),
                ctx;
                save = "ez_apm.jld2",
            )
            @test _v21_table_by_name(p_apm, "moments") !== nothing
            @test _v21_table_by_name(p_apm, "yield_curve") !== nothing
            @test _v21_table_by_name(p_apm, "summary") !== nothing
            ez_apm = Friedman.load_handle("ez_apm.jld2"; ctx = ctx, cache = nothing)
            @test ez_apm isa _V21_MEM.AssetPricingMoments
            @test isfinite(ez_apm.rf_mean)
            @test isfinite(ez_apm.equity_premium)
            @test isfinite(ez_apm.sharpe_ratio)
            assert_jld2_roundtrip(ez_apm, dir; expected_report = _v21_assert_tri_report_parity("ez_apm.jld2", ez_apm, ctx))

            _v21_exec_ok(
                "irf",
                Dict{String,Any}("handle" => "ez_sol3.jld2", "horizons" => 8, "from" => "deterministic_ss"),
                ctx;
                save = "ez_irf_det.jld2",
            )
            _v21_exec_ok(
                "irf",
                Dict{String,Any}("handle" => "ez_sol3.jld2", "horizons" => 8, "from" => "stochastic_ss", "sss_method" => "pruned"),
                ctx;
                save = "ez_irf_sss.jld2",
            )
            irf_det = Friedman.load_handle("ez_irf_det.jld2"; ctx = ctx, cache = nothing)
            irf_sss = Friedman.load_handle("ez_irf_sss.jld2"; ctx = ctx, cache = nothing)
            @test irf_det isa _V21_MEM.ImpulseResponse
            @test irf_sss isa _V21_MEM.ImpulseResponse
            @test all(isfinite, irf_det.values) && all(isfinite, irf_sss.values)
            @test maximum(abs.(irf_sss.values .- irf_det.values)) > 0.0
        end

        @testset "B. Sticky Info: mankiw_reis_2002 solve, truncate, autocovariance, Whittle likelihood, IRF, simulate & ABCD" begin
            _v21_exec_ok("structural.preset", Dict{String,Any}("name" => "mankiw_reis_2002"), ctx; save = "mr02_econ.jld2")

            _, p_si = _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}(
                    "handle" => "mr02_econ.jld2",
                    "solver" => "sticky_info",
                    "solver_opts" => Dict{String,Any}("max_lag" => 100, "state_trunc" => 25),
                ),
                ctx;
                save = "mr02_sol.jld2",
            )
            @test _v21_table_by_name(p_si, "summary") !== nothing
            @test _v21_table_by_name(p_si, "impact") !== nothing
            @test _v21_table_by_name(p_si, "cohorts") !== nothing
            mr02_sol = Friedman.load_handle("mr02_sol.jld2"; ctx = ctx, cache = nothing)
            @test mr02_sol isa _V21_MEM.StickyInfoSolution
            @test _V21_MEM.is_determined(mr02_sol)
            assert_jld2_roundtrip(mr02_sol, dir; expected_report = _v21_assert_tri_report_parity("mr02_sol.jld2", mr02_sol, ctx))

            _v21_exec_ok(
                "structural.sticky-truncate",
                Dict{String,Any}("handle" => "mr02_econ.jld2", "trunc" => 12),
                ctx;
                save = "mr02_trunc.jld2",
            )
            mr02_trunc = Friedman.load_handle("mr02_trunc.jld2"; ctx = ctx, cache = nothing)
            @test mr02_trunc isa _V21_MEM.Economy
            @test length(_V21_MEM.compile(mr02_trunc).endog) > 3

            _, p_ac = _v21_exec_ok(
                "structural.autocovariance",
                Dict{String,Any}("handle" => "mr02_sol.jld2", "max_lag" => 6),
                ctx,
            )
            ac_tbl = p_ac["tables"][1]
            @test Int(ac_tbl["nrows_total"]) == 3 * 3 * 7
            @test all(isfinite, Float64[Float64(v) for v in ac_tbl["columns"]["value"]])

            _v21_exec_ok("irf", Dict{String,Any}("handle" => "mr02_sol.jld2", "horizons" => 12), ctx; save = "mr02_irf.jld2")
            mr02_irf = Friedman.load_handle("mr02_irf.jld2"; ctx = ctx, cache = nothing)
            @test mr02_irf isa _V21_MEM.ImpulseResponse
            pi_idx = findfirst(==("pi"), mr02_irf.variables)
            @test argmax(mr02_irf.values[:, pi_idx, 1]) >= 2

            _v21_exec_ok(
                "structural.simulate",
                Dict{String,Any}("handle" => "mr02_sol.jld2", "periods" => 80, "burn" => 20),
                ctx;
                save = "mr02_sim.jld2",
            )
            mr02_sim = Friedman.load_handle("mr02_sim.jld2"; ctx = ctx, cache = nothing)
            @test mr02_sim isa _V21_MEM.TimeSeriesData
            @test size(mr02_sim.data) == (80, 3)
            @test all(isfinite, mr02_sim.data)

            _, p_wh = _v21_exec_ok(
                "structural.likelihood",
                Dict{String,Any}(
                    "handle" => "mr02_sol.jld2",
                    "method" => "whittle",
                    "data" => "mr02_sim.jld2",
                    "observables" => ["pi", "y"],
                    "measurement_error" => [0.001, 0.001],
                ),
                ctx,
            )
            wh_cols = p_wh["tables"][1]["columns"]
            ll_w = Float64(wh_cols["loglik"][1])
            @test String(wh_cols["method"][1]) == "whittle"
            @test isfinite(ll_w) && ll_w != -Inf
            @test Int(wh_cols["n_obs"][1]) == 2
            @test Int(wh_cols["n_periods"][1]) == 80

            _v21_exec_ok(
                "structural.abcd",
                Dict{String,Any}("handle" => "mr02_sol.jld2", "action" => "abcd", "state_trunc" => 8),
                ctx;
                save = "mr02_abcd.jld2",
            )
            mr02_abcd = Friedman.load_handle("mr02_abcd.jld2"; ctx = ctx, cache = nothing)
            @test mr02_abcd isa _V21_MEM.ABCDSystem
            @test size(mr02_abcd.A, 1) > 0
        end

        @testset "C. GE-RI & Dispersed Info: woodford_2003 & mackowiak_wiederholt_2015 solve, IRF, FEVD, CG slope" begin
            _v21_exec_ok(
                "structural.preset",
                Dict{String,Any}("name" => "woodford_2003", "overrides" => Dict{String,Any}("precision" => 100.0, "r" => 0.85)),
                ctx;
                save = "wf_econ.jld2",
            )
            _, p_wf = _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}(
                    "handle" => "wf_econ.jld2",
                    "solver" => "dispersed_info",
                    "solver_opts" => Dict{String,Any}("ma_trunc" => 30, "tol" => 1e-8),
                ),
                ctx;
                save = "wf_sol.jld2",
            )
            @test _v21_table_by_name(p_wf, "summary") !== nothing
            @test _v21_table_by_name(p_wf, "impact") !== nothing
            @test _v21_table_by_name(p_wf, "state_space") !== nothing
            @test _v21_table_by_name(p_wf, "channels") !== nothing
            wf_sol = Friedman.load_handle("wf_sol.jld2"; ctx = ctx, cache = nothing)
            @test wf_sol isa _V21_MEM.DispersedInfoSolution
            @test wf_sol.converged
            assert_jld2_roundtrip(wf_sol, dir; expected_report = _v21_assert_tri_report_parity("wf_sol.jld2", wf_sol, ctx))

            _v21_exec_ok("irf", Dict{String,Any}("handle" => "wf_sol.jld2", "horizons" => 10), ctx; save = "wf_irf.jld2")
            _v21_exec_ok("fevd", Dict{String,Any}("handle" => "wf_sol.jld2", "horizons" => 10), ctx; save = "wf_fevd.jld2")
            @test Friedman.load_handle("wf_irf.jld2"; ctx = ctx, cache = nothing) isa _V21_MEM.ImpulseResponse
            @test Friedman.load_handle("wf_fevd.jld2"; ctx = ctx, cache = nothing) isa _V21_MEM.FEVD
            _, p_wf_cg = _v21_exec_ok(
                "structural.information",
                Dict{String,Any}("action" => "implied-cg-slope", "handle" => "wf_sol.jld2"),
                ctx,
            )
            @test Float64(p_wf_cg["tables"][1]["columns"]["implied_cg_slope"][1]) > 0.0

            _v21_exec_ok(
                "structural.preset",
                Dict{String,Any}(
                    "name" => "mackowiak_wiederholt_2015",
                    "overrides" => Dict{String,Any}("capacity" => 3.0, "r" => 0.85, "sigma_m" => 0.01, "sigma_i" => 0.05),
                ),
                ctx;
                save = "mw15_econ.jld2",
            )
            _, p_mw = _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}(
                    "handle" => "mw15_econ.jld2",
                    "solver" => "rational_inattention",
                    "solver_opts" => Dict{String,Any}("ma_trunc" => 24, "tol" => 1e-7),
                ),
                ctx;
                save = "mw15_sol.jld2",
            )
            @test _v21_table_by_name(p_mw, "summary") !== nothing
            @test _v21_table_by_name(p_mw, "impact") !== nothing
            @test _v21_table_by_name(p_mw, "state_space") !== nothing
            @test _v21_table_by_name(p_mw, "capacities") !== nothing
            mw_sol = Friedman.load_handle("mw15_sol.jld2"; ctx = ctx, cache = nothing)
            @test mw_sol isa _V21_MEM.GERISolution
            @test mw_sol.converged && mw_sol.total_capacity_bits > 0.0
            assert_jld2_roundtrip(mw_sol, dir; expected_report = _v21_assert_tri_report_parity("mw15_sol.jld2", mw_sol, ctx))

            _v21_exec_ok("irf", Dict{String,Any}("handle" => "mw15_sol.jld2", "horizons" => 10), ctx; save = "mw15_irf.jld2")
            _v21_exec_ok("fevd", Dict{String,Any}("handle" => "mw15_sol.jld2", "horizons" => 10), ctx; save = "mw15_fevd.jld2")
            @test Friedman.load_handle("mw15_irf.jld2"; ctx = ctx, cache = nothing) isa _V21_MEM.ImpulseResponse
            @test Friedman.load_handle("mw15_fevd.jld2"; ctx = ctx, cache = nothing) isa _V21_MEM.FEVD
            _, p_mw_cg = _v21_exec_ok(
                "structural.information",
                Dict{String,Any}("action" => "implied-cg-slope", "handle" => "mw15_sol.jld2"),
                ctx,
            )
            mw_slope_val = p_mw_cg["tables"][1]["columns"]["implied_cg_slope"][1]
            mw_nf_all = get(p_mw_cg["tables"][1], "nonfinite", nothing)
            mw_nf_col = mw_nf_all isa AbstractDict ? get(mw_nf_all, "implied_cg_slope", nothing) : nothing
            mw_nf_0 = mw_nf_col isa AbstractDict ? get(mw_nf_col, "0", get(mw_nf_col, Symbol("0"), nothing)) : nothing
            @test (mw_slope_val === nothing && mw_nf_0 == "Inf") || (mw_slope_val isa Real && isfinite(Float64(mw_slope_val)))
            _, p_mw_idio = _v21_exec_ok(
                "structural.information",
                Dict{String,Any}("action" => "implied-cg-slope", "handle" => "mw15_sol.jld2", "channel" => "firms", "block" => "idio"),
                ctx,
            )
            @test isfinite(Float64(p_mw_idio["tables"][1]["columns"]["implied_cg_slope"][1]))
        end

        @testset "D. DMP / SAM / HANK-SAM: dmp_shimer_2005, matching-probs & hank_sam_gkn SSJ" begin
            _v21_exec_ok("structural.preset", Dict{String,Any}("name" => "dmp_shimer_2005"), ctx; save = "dmp_econ.jld2")
            _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}("handle" => "dmp_econ.jld2", "solver" => "klein", "order" => 1),
                ctx;
                save = "dmp_sol.jld2",
            )
            _, p_det = _v21_exec_ok("structural.determinacy", Dict{String,Any}("handle" => "dmp_sol.jld2"), ctx)
            @test Bool(p_det["tables"][1]["columns"]["determined"][1]) === true

            _, p_mp = _v21_exec_ok(
                "structural.ha-diagnostics",
                Dict{String,Any}(
                    "action" => "matching-probs",
                    "f_path" => [0.25, 0.35, 0.45],
                    "q_path" => [0.55, 0.65, 0.70],
                ),
                ctx,
            )
            mp_cols = p_mp["tables"][1]["columns"]
            @test Bool(mp_cols["valid"][1]) === true
            @test Int(mp_cols["n_f_violations"][1]) == 0
            @test Int(mp_cols["n_q_violations"][1]) == 0

            _, p_mp_h = _v21_exec_ok(
                "structural.ha-diagnostics",
                Dict{String,Any}("action" => "matching-probs", "handle" => "dmp_sol.jld2", "periods" => 20),
                ctx,
            )
            @test haskey(p_mp_h["tables"][1]["columns"], "valid")

            _v21_exec_ok(
                "structural.preset",
                Dict{String,Any}("name" => "hank_sam_gkn", "overrides" => Dict{String,Any}("n_a" => 20)),
                ctx;
                save = "hsam_econ.jld2",
            )
            _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}(
                    "handle" => "hsam_econ.jld2",
                    "solver" => "ssj",
                    "solver_opts" => Dict{String,Any}("T_horizon" => 20, "n_reduced" => 6),
                ),
                ctx;
                save = "hsam_sol.jld2",
            )
            hsam_sol = Friedman.load_handle("hsam_sol.jld2"; ctx = ctx, cache = nothing)
            @test hsam_sol isa _V21_MEM.SSJEconomySolution
            @test haskey(hsam_sol.irf_paths, :m_shock)
            @test all(isfinite, hsam_sol.irf_paths[:m_shock][:C])
        end

        @testset "E. Sovereign Default: arellano_2008 solve, moments, Laffer, event study & simulate" begin
            _v21_exec_ok(
                "structural.preset",
                Dict{String,Any}(
                    "name" => "arellano_2008",
                    "overrides" => Dict{String,Any}("n_b" => 15, "n_y" => 7, "max_iter" => 50, "tol" => 1e-4),
                ),
                ctx;
                save = "sov_econ.jld2",
            )
            _, p_sov = _v21_exec_ok("structural.solve", Dict{String,Any}("handle" => "sov_econ.jld2"), ctx; save = "sov_sol.jld2")
            @test _v21_table_by_name(p_sov, "summary") !== nothing
            @test _v21_table_by_name(p_sov, "income_states") !== nothing
            sov_sol = Friedman.load_handle("sov_sol.jld2"; ctx = ctx, cache = nothing)
            @test sov_sol isa _V21_MEM.SovereignDefaultSolution
            assert_jld2_roundtrip(sov_sol, dir; expected_report = _v21_assert_tri_report_parity("sov_sol.jld2", sov_sol, ctx))

            _, p_mom = _v21_exec_ok(
                "structural.sovereign-moments",
                Dict{String,Any}("handle" => "sov_sol.jld2", "t_sim" => 500, "burnin" => 200, "n_paths" => 1),
                ctx;
                save = "sov_mom.jld2",
            )
            @test _v21_table_by_name(p_mom, "moments") !== nothing
            @test _v21_table_by_name(p_mom, "summary") !== nothing
            sov_mom = Friedman.load_handle("sov_mom.jld2"; ctx = ctx, cache = nothing)
            @test sov_mom isa _V21_MEM.SovereignMoments
            @test isfinite(sov_mom.default_rate_ann)
            assert_jld2_roundtrip(sov_mom, dir; expected_report = _v21_assert_tri_report_parity("sov_mom.jld2", sov_mom, ctx))

            _, p_laf = _v21_exec_ok("structural.debt-laffer", Dict{String,Any}("handle" => "sov_sol.jld2"), ctx; save = "sov_laffer.jld2")
            @test _v21_table_by_name(p_laf, "curve") !== nothing
            @test _v21_table_by_name(p_laf, "summary") !== nothing
            sov_laf = Friedman.load_handle("sov_laffer.jld2"; ctx = ctx, cache = nothing)
            @test sov_laf isa _V21_MEM.DebtLafferCurve
            @test length(sov_laf.b_grid) == 15
            assert_jld2_roundtrip(sov_laf, dir; expected_report = _v21_assert_tri_report_parity("sov_laffer.jld2", sov_laf, ctx))

            _, p_ev = _v21_exec_ok(
                "structural.default-event-study",
                Dict{String,Any}("handle" => "sov_sol.jld2", "pre_window" => 4, "post_window" => 3, "t_sim" => 1200, "burnin" => 200),
                ctx;
                save = "sov_ev.jld2",
            )
            @test _v21_table_by_name(p_ev, "event_study") !== nothing
            @test _v21_table_by_name(p_ev, "summary") !== nothing
            sov_ev = Friedman.load_handle("sov_ev.jld2"; ctx = ctx, cache = nothing)
            @test sov_ev isa _V21_MEM.SovereignEventStudy
            @test length(sov_ev.horizons) == 8
            assert_jld2_roundtrip(sov_ev, dir; expected_report = _v21_assert_tri_report_parity("sov_ev.jld2", sov_ev, ctx))

            _, p_sim = _v21_exec_ok(
                "structural.simulate",
                Dict{String,Any}("handle" => "sov_sol.jld2", "periods" => 200, "burn" => 20, "n_paths" => 1),
                ctx,
            )
            sim_tbl = p_sim["tables"][1]
            @test Int(sim_tbl["nrows_total"]) == 200
            for col in ("t", "path", "y", "c", "b", "q", "spread", "tb_y", "default_event", "in_autarky")
                @test haskey(sim_tbl["columns"], col)
            end
        end

        @testset "F. HMC/NUTS, Nonlinear Filters, Adjoint Gradient, Smoother & SMC-MALA" begin
            _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}("handle" => "ez_econ.jld2", "solver" => "klein", "order" => 1),
                ctx;
                save = "ez_sol1.jld2",
            )
            _v21_exec_ok(
                "structural.solve",
                Dict{String,Any}("handle" => "ez_econ.jld2", "solver" => "perturbation", "order" => 2),
                ctx;
                save = "ez_sol2.jld2",
            )
            _v21_exec_ok(
                "structural.simulate",
                Dict{String,Any}("handle" => "ez_sol1.jld2", "periods" => 35, "burn" => 10),
                ctx;
                save = "ez_sim.jld2",
            )
            _v21_exec_ok(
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
            _v21_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_econ.jld2",
                    "data" => "ez_sim.jld2",
                    "cols" => ["C"],
                    "observe" => "C",
                    "priors" => "ez_priors.jld2",
                    "param_names" => ["rho_z", "sigma_z"],
                    "theta0" => [0.95, 0.01],
                    "measurement_error" => [0.005],
                    "problem_only" => true,
                ),
                ctx;
                save = "ez_prob.jld2",
            )

            _, p_kg = _v21_exec_ok(
                "structural.likelihood",
                Dict{String,Any}("handle" => "ez_prob.jld2", "method" => "kalman-gradient", "theta" => [0.95, 0.01]),
                ctx,
            )
            kg_sum = _v21_table_by_name(p_kg, "summary")
            kg_grd = _v21_table_by_name(p_kg, "gradient")
            @test kg_sum !== nothing && kg_grd !== nothing
            @test isfinite(Float64(kg_sum["columns"]["loglik"][1]))
            @test Int(kg_grd["nrows_total"]) == 2
            @test all(isfinite, Float64[Float64(g) for g in kg_grd["columns"]["gradient"]])

            for (mname, sol_ref, extra) in (
                ("inversion", "ez_sol2.jld2", Dict{String,Any}()),
                ("qkf", "ez_sol2.jld2", Dict{String,Any}("measurement_error" => [0.005])),
                ("ckf", "ez_sol3.jld2", Dict{String,Any}("measurement_error" => [0.005], "filter_opts" => Dict{String,Any}("n_gh" => 3))),
                ("tpf", "ez_sol2.jld2", Dict{String,Any}("measurement_error" => [0.005], "filter_opts" => Dict{String,Any}("n_particles" => 32, "max_stages" => 10))),
            )
                args = merge(
                    Dict{String,Any}("handle" => sol_ref, "method" => mname, "data" => "ez_sim.jld2", "observables" => ["C"]),
                    extra,
                )
                _, p_f = _v21_exec_ok("structural.likelihood", args, ctx)
                @test String(p_f["tables"][1]["columns"]["method"][1]) == mname
                @test isfinite(Float64(p_f["tables"][1]["columns"]["loglik"][1]))
            end

            _v21_exec_err(
                "structural.likelihood",
                Dict{String,Any}("handle" => "ez_sol2.jld2", "method" => "tpf", "data" => "ez_sim.jld2", "observables" => ["C"]),
                ctx;
                expected_code = "usage/missing-required-param",
                expected_exit = 2,
            )

            _, p_sm = _v21_exec_ok(
                "structural.smoother",
                Dict{String,Any}("handle" => "ez_sol1.jld2", "data" => "ez_sim.jld2", "observables" => ["C"], "measurement_error" => [0.005]),
                ctx;
                save = "ez_sm.jld2",
            )
            @test _v21_table_by_name(p_sm, "smoothed_states") !== nothing
            @test _v21_table_by_name(p_sm, "summary") !== nothing
            ez_sm = Friedman.load_handle("ez_sm.jld2"; ctx = ctx, cache = nothing)
            @test ez_sm isa _V21_MEM.KalmanSmootherResult
            @test isfinite(ez_sm.log_likelihood)
            assert_jld2_roundtrip(ez_sm, dir; expected_report = _v21_assert_tri_report_parity("ez_sm.jld2", ez_sm, ctx))

            env_plt_auto, _ = _v21_exec_ok("plot", Dict{String,Any}("handle" => "ez_sm.jld2", "out" => "ez_sm_auto.svg"), ctx)
            @test length(env_plt_auto.artifacts) == 1
            @test isfile(joinpath(dir, "ez_sm_auto.svg"))
            @test occursin("<svg", read(joinpath(dir, "ez_sm_auto.svg"), String))
            n_states = size(ez_sm.smoothed_states, 1)
            @test env_plt_auto.artifacts[1].meta["var_labels"] == String["state_$(i)" for i in 1:n_states]

            custom_labels = String["x_$(i)" for i in 1:n_states]
            env_plt_exp, _ = _v21_exec_ok(
                "plot",
                Dict{String,Any}("handle" => "ez_sm.jld2", "out" => "ez_sm_explicit.svg", "var_labels" => custom_labels),
                ctx,
            )
            @test length(env_plt_exp.artifacts) == 1
            @test isfile(joinpath(dir, "ez_sm_explicit.svg"))
            @test env_plt_exp.artifacts[1].meta["var_labels"] == custom_labels
            assert_plot_export(ez_sm, dir; formats = (:svg,))

            _v21_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_prob.jld2",
                    "estimator" => "hmc",
                    "estimator_opts" => Dict{String,Any}("n_draws" => 6, "burnin" => 4, "n_leapfrog" => 3),
                ),
                ctx;
                save = "ez_hmc.jld2",
            )
            ez_hmc = Friedman.load_handle("ez_hmc.jld2"; ctx = ctx, cache = nothing)
            @test ez_hmc isa _V21_MEM.BayesianDSGE
            @test ez_hmc.method === :hmc
            @test size(ez_hmc.theta_draws) == (2, 2)
            @test all(isfinite, ez_hmc.theta_draws)

            _v21_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_prob.jld2",
                    "estimator" => "nuts",
                    "estimator_opts" => Dict{String,Any}("n_draws" => 6, "burnin" => 4, "max_tree_depth" => 4),
                ),
                ctx;
                save = "ez_nuts.jld2",
            )
            ez_nuts = Friedman.load_handle("ez_nuts.jld2"; ctx = ctx, cache = nothing)
            @test ez_nuts isa _V21_MEM.BayesianDSGE
            @test ez_nuts.method === :nuts
            @test size(ez_nuts.theta_draws) == (2, 2)
            @test all(isfinite, ez_nuts.theta_draws)

            _v21_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_prob.jld2",
                    "estimator" => "smc",
                    "mutation" => "mala",
                    "measurement_error" => [0.005],
                    "estimator_opts" => Dict{String,Any}("n_smc" => 16, "max_stages" => 25, "n_mh_steps" => 1),
                ),
                ctx;
                save = "ez_smc_mala.jld2",
            )
            ez_smc = Friedman.load_handle("ez_smc_mala.jld2"; ctx = ctx, cache = nothing)
            @test ez_smc isa _V21_MEM.BayesianDSGE
            @test ez_smc.method === :smc
            @test all(isfinite, ez_smc.theta_draws)
            @test isfinite(ez_smc.log_marginal_likelihood)

            # BUG-A3: block-aware default param_names on structural.identification rank check
            _, p_id = _v21_exec_ok(
                "structural.identification",
                Dict{String,Any}("handle" => "ez_econ.jld2", "action" => "rank", "observables" => ["C", "Y"], "solver" => "klein"),
                ctx,
            )
            @test !isempty(p_id["tables"])

            # BUG-A7: structural.predictive --mode check on multi-column ez_sim.jld2 (auto-subset & --cols)
            _v21_exec_ok("structural.predictive", Dict{String,Any}("handle" => "ez_smc_mala.jld2", "mode" => "check", "data" => "ez_sim.jld2", "n_draws" => 4), ctx)
            _v21_exec_ok("structural.predictive", Dict{String,Any}("handle" => "ez_smc_mala.jld2", "mode" => "check", "data" => "ez_sim.jld2", "cols" => ["C"], "n_draws" => 4), ctx)

            # DOC-B5: inline Dict priors & observe inside --params on structural.estimate
            _v21_exec_ok(
                "structural.estimate",
                Dict{String,Any}(
                    "economy" => "ez_econ.jld2",
                    "data" => "ez_sim.jld2",
                    "cols" => ["C"],
                    "observe" => Dict{String,Any}("observables" => ["C"], "measurement_error" => [0.005]),
                    "priors" => Dict{String,Any}(
                        "rho_z" => Dict{String,Any}("dist" => "BetaMS", "mean" => 0.90, "std" => 0.05),
                        "sigma_z" => Dict{String,Any}("dist" => "InvGamma1MS", "mean" => 0.01, "std" => 0.01),
                    ),
                    "param_names" => ["rho_z", "sigma_z"],
                    "theta0" => [0.95, 0.01],
                    "problem_only" => true,
                ),
                ctx,
            )

            # BUG-A4: true RFC 6902 apply-and-retry end-to-end on HMC (n_warmup), SMC (n_particles), DSGE-VAR (n_smc)
            for (ename, bad_opts) in (
                ("hmc", Dict{String,Any}("n_draws" => 4, "n_warmup" => 2, "n_leapfrog" => 1)),
                ("smc", Dict{String,Any}("n_particles" => 8, "ess_target" => 0.2, "max_stages" => 15, "n_mh_steps" => 1)),
                ("dsge-var", Dict{String,Any}("p" => 1, "method" => "rwmh", "n_draws" => 4, "burnin" => 1, "n_smc" => 8)),
            )
                bad_p = Dict{String,Any}("economy" => "ez_prob.jld2", "estimator" => ename, "estimator_opts" => bad_opts)
                env_e, _ = _v21_exec_err("structural.estimate", bad_p, ctx; expected_code = "usage/invalid-estimator-option", expected_exit = 2)
                @test env_e.error.retryable === false && env_e.error.fixable_by_args === true && length(env_e.error.suggested_patch) == 1
                doc = Dict{String,Any}("params" => deepcopy(bad_p))
                for op_d in env_e.error.suggested_patch
                    segs = split(String(op_d["path"]), "/")[2:end]
                    cur = doc
                    for s in segs[1:(end - 1)]; cur = cur[String(s)]; end
                    if op_d["op"] == "remove"
                        delete!(cur, String(segs[end]))
                    elseif op_d["op"] == "move"
                        fsegs = split(String(op_d["from"]), "/")[2:end]
                        fcur = doc
                        for s in fsegs[1:(end - 1)]; fcur = fcur[String(s)]; end
                        cur[String(segs[end])] = pop!(fcur, String(fsegs[end]))
                    else
                        cur[String(segs[end])] = deepcopy(op_d["value"])
                    end
                end
                _v21_exec_ok("structural.estimate", doc["params"], ctx)
            end
        end

        @testset "G. Perfect Foresight: boundary states, linear warm-start, homotopy & initial_path" begin
            _v21_exec_ok("structural.build", Dict{String,Any}("code" => _V21_PF_RBC_DSL), ctx; save = "pf_econ.jld2")
            _v21_exec_ok("structural.steady-state", Dict{String,Any}("handle" => "pf_econ.jld2"), ctx; save = "pf_ss.jld2")
            pf_ss = Friedman.load_handle("pf_ss.jld2"; ctx = ctx, cache = nothing)
            @test pf_ss isa _V21_MEM.EconomySteadyState && pf_ss.converged

            y_term = Float64[Float64(x) for x in pf_ss.values]
            y_init = copy(y_term)
            y_init[2] = 0.85 * y_term[2]

            _v21_exec_ok(
                "structural.transition",
                Dict{String,Any}(
                    "handle" => "pf_econ.jld2",
                    "periods" => 40,
                    "initial_state" => y_init,
                    "terminal_state" => y_term,
                    "warm_start" => "linear",
                    "homotopy" => true,
                ),
                ctx;
                save = "pf_hom.jld2",
            )
            pf_hom = Friedman.load_handle("pf_hom.jld2"; ctx = ctx, cache = nothing)
            @test pf_hom isa _V21_MEM.PerfectForesightPath
            @test pf_hom.converged
            @test size(pf_hom.path) == (40, 3)
            @test all(isfinite, pf_hom.path)
            @test y_init[2] < pf_hom.path[1, 2] < y_term[2]

            _v21_exec_ok(
                "structural.transition",
                Dict{String,Any}(
                    "handle" => "pf_econ.jld2",
                    "periods" => 40,
                    "initial_state" => y_init,
                    "terminal_state" => y_term,
                    "initial_path" => "pf_hom.jld2",
                ),
                ctx;
                save = "pf_warm.jld2",
            )
            pf_warm = Friedman.load_handle("pf_warm.jld2"; ctx = ctx, cache = nothing)
            @test pf_warm isa _V21_MEM.PerfectForesightPath
            @test pf_warm.converged
            @test pf_warm.iterations == 0
            @test maximum(abs.(pf_warm.path .- pf_hom.path)) < 1e-10
        end

        @testset "H. Symbolic Auto-NSSS & CompiledEconomy ss_plan_cache Sharing (MEMs v2.1.2)" begin
            _v21_exec_ok("structural.build", Dict{String,Any}("code" => _V21_AUTO_NSSS_RBC_DSL), ctx; save = "nsss_econ.jld2")
            _v21_exec_ok("structural.steady-state", Dict{String,Any}("handle" => "nsss_econ.jld2"), ctx; save = "nsss_ss.jld2")
            nsss_ss = Friedman.load_handle("nsss_ss.jld2"; ctx = ctx, cache = nothing)
            @test nsss_ss isa _V21_MEM.EconomySteadyState && nsss_ss.converged
            k_ref = ((1.0 / 0.99 - 1.0 + 0.025) / 0.36)^(1.0 / (0.36 - 1.0))
            @test isapprox(nsss_ss.values[2], k_ref; rtol = 1e-8)

            # Verify CompiledEconomyCache shares MEMs v2.1.2 ss_plan_cache across parameter rebinds
            econ_nsss = Friedman.load_handle("nsss_econ.jld2"; ctx = ctx, cache = nothing)
            cc_nsss = Friedman.CompiledEconomyCache(; max_entries = 8)
            ce1 = Friedman.compiled_cache_get_or_compile(econ_nsss; cache = cc_nsss)
            econ_c1 = _V21_MEM.Economy(econ_nsss.name, econ_nsss.blocks, econ_nsss.ir, ce1)
            ss_c1 = _V21_MEM.steady_state(econ_c1)
            @test ss_c1.converged
            @test (@atomic ce1.ss_plan_cache.plan) !== nothing

            econ_c2 = Friedman._update_economy_params_cached(econ_c1, Dict(:alpha => 0.34); cache = cc_nsss)
            @test econ_c2.compiled isa _V21_MEM.CompiledEconomy
            @test econ_c2.compiled.ss_plan_cache === ce1.ss_plan_cache
            ss_c2 = _V21_MEM.steady_state(econ_c2)
            @test ss_c2.converged && !isapprox(ss_c2.values[2], ss_c1.values[2]; rtol = 1e-4)

            nsss_jl = joinpath(dir, "auto_nsss_rbc.jl")
            write(nsss_jl, _V21_AUTO_NSSS_RBC_DSL)
            env_sw, _ = _v21_exec_ok("sweep", Dict{String,Any}(
                "dsl" => nsss_jl, "solve_order" => 1,
                "grid" => Dict("alpha" => Any[0.34, 0.36]),
                "metrics" => Any["determined", "residual_norm"],
            ), ctx)
            @test env_sw.tables[1].nrows_total == 2
            @test all(==("ok"), env_sw.tables[1].columns.status)
        end
    end
end
