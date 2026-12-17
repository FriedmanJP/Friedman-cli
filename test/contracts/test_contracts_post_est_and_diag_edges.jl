# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using MacroEconometricModels
using Friedman

const _PED_MEM = MacroEconometricModels

@testset "Post-Estimation, Panel/Diag Tests & Data-Simulate Edge Contracts" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(; request_id = "ped-main", cwd = dir, data_root = dir, seed = UInt64(6201))
        vfit = fixture_var_fit()
        ts_var = _PED_MEM.TimeSeriesData(Matrix{Float64}(vfit.Y); varnames = vfit.varnames)
        Friedman.save_handle(vfit, "v.jld2"; ctx = ctx)
        Friedman.save_handle(ts_var, "vdata.jld2"; ctx = ctx)
        ols = _PED_MEM.estimate_reg(randn(Random.Xoshiro(6204), 40), hcat(ones(40), randn(Random.Xoshiro(6205), 40)))
        Friedman.save_handle(ols, "ols.jld2"; ctx = ctx)

        @testset "1. Post-Estimation Deep Paths (IRF/FEVD/HD/Forecast/Nowcast/Predict/Residuals)" begin
            # IRF with ignored option warning (unsupported kwarg on VARModel irf) & unsupported model error
            env_ign = Friedman.execute_op("irf", Dict{String,Any}(
                "handle" => "v.jld2", "horizons" => 6, "shock" => "1", "cumulative" => true,
            ), ctx)
            @test env_ign.status == "ok"
            @test Friedman.execute_op("irf", Dict{String,Any}("handle" => "vdata.jld2", "horizons" => 4), ctx).error.code == "spec/unsupported-model"

            # FEVD & HD with explicit --identified (AriasSVARResult / ICAResult)
            sign_spec = [Dict("variable" => vfit.varnames[1], "shock" => 1, "sign" => "positive", "horizons" => "0:1")]
            @test Friedman.execute_op("identify.arias", Dict{String,Any}(
                "handle" => "v.jld2", "restrictions" => sign_spec, "horizons" => 4, "n_draws" => 15, "n_rotations" => 60,
            ), ctx; save = "v_id.jld2").status == "ok"
            @test Friedman.execute_op("fevd", Dict{String,Any}("handle" => "v.jld2", "identified" => "v_id.jld2", "horizons" => 6), ctx).status == "ok"
            @test Friedman.execute_op("hd", Dict{String,Any}("handle" => "v.jld2", "identified" => "v_id.jld2", "horizons" => 6), ctx).status == "ok"

            # Forecast + unsupported shock_path rejection on VARModel + forecast.evaluate directly from VARForecast handle
            @test Friedman.execute_op("forecast.run", Dict{String,Any}(
                "handle" => "v.jld2", "horizons" => 4, "shock_path" => [0.5, 0.0, 0.0],
            ), ctx).error.code == "usage/conflicting-options"
            @test Friedman.execute_op("forecast.run", Dict{String,Any}(
                "handle" => "v.jld2", "horizons" => 4,
            ), ctx; save = "v_fc.jld2").status == "ok"
            fc_obj = Friedman.load_handle("v_fc.jld2"; ctx = ctx)
            actual_ts = _PED_MEM.TimeSeriesData(randn(Random.Xoshiro(6202), size(fc_obj.forecast)...); varnames = vfit.varnames)
            Friedman.save_handle(actual_ts, "actual.jld2"; ctx = ctx)
            @test Friedman.execute_op("forecast.evaluate", Dict{String,Any}(
                "forecasts" => "v_fc.jld2", "actual" => "actual.jld2",
            ), ctx).status == "ok"

            # GeneralizedDynamicFactorModel nowcast.run (with --data & missing --data error)
            mat_f = randn(Random.Xoshiro(6203), 60, 6)
            ts_f = _PED_MEM.TimeSeriesData(mat_f; varnames = ["x$(i)" for i in 1:6])
            Friedman.save_handle(ts_f, "fdata.jld2"; ctx = ctx)
            gdfm_m = _PED_MEM.estimate_gdfm(ts_f, 1; r = 2)
            Friedman.save_handle(gdfm_m, "gdfm.jld2"; ctx = ctx)
            @test Friedman.execute_op("nowcast.run", Dict{String,Any}("handle" => "gdfm.jld2"), ctx).error.code == "usage/missing-required"
            @test Friedman.execute_op("nowcast.run", Dict{String,Any}(
                "handle" => "gdfm.jld2", "data" => "fdata.jld2", "horizons" => 2,
            ), ctx).status == "ok"

            # predict (1-arg, horizons on LPModel, fitted fallback on VARModel) & residuals (with horizons on LPModel)
            @test Friedman.execute_op("predict", Dict{String,Any}("handle" => "v.jld2"), ctx).status == "ok"
            @test Friedman.execute_op("estimate.multivariate.lp", Dict{String,Any}(
                "data" => "vdata.jld2", "shock" => "1", "horizons" => 3, "lags" => 1,
            ), ctx; save = "lp.jld2").status == "ok"
            @test Friedman.execute_op("predict", Dict{String,Any}("handle" => "lp.jld2", "horizons" => 2), ctx).status == "ok"
            @test Friedman.execute_op("residuals", Dict{String,Any}("handle" => "lp.jld2", "horizons" => 2), ctx).status == "ok"
            @test Friedman.execute_op("predict", Dict{String,Any}("handle" => "ols.jld2"), ctx).status == "ok"
        end

        @testset "2. Teststat Panel/Diag Deep Paths & Error Contracts" begin
            # Panel CSV with explicit id_col & time_col in _tp_load_panel_ur
            pan_csv = joinpath(dir, "pan_ur.csv")
            open(pan_csv, "w") do io
                println(io, "id,t,y")
                rng = Random.Xoshiro(6210)
                for u in 1:4, t in 1:20
                    println(io, "$(u),$(t),$(round(randn(rng); digits = 5))")
                end
            end
            @test Friedman.execute_op("test.ips", Dict{String,Any}(
                "data" => pan_csv, "id_col" => "id", "time_col" => "t", "col" => "y", "lags" => "1",
            ), ctx).status == "ok"

            # test.ljung-box on raw vector data + wrong handle error, test.jarque-bera & test.anova wrong-kind, test.breusch-pagan with --het-regressors
            ts_1 = _PED_MEM.TimeSeriesData(randn(Random.Xoshiro(6211), 50, 1); varnames = ["e"])
            Friedman.save_handle(ts_1, "e_ts.jld2"; ctx = ctx)
            @test Friedman.execute_op("test.ljung-box", Dict{String,Any}("data" => "e_ts.jld2", "lags" => 4), ctx).status == "ok"
            @test Friedman.execute_op("test.ljung-box", Dict{String,Any}("handle" => "e_ts.jld2"), ctx).error.code == "data/wrong-kind"
            @test Friedman.execute_op("test.jarque-bera", Dict{String,Any}("handle" => "e_ts.jld2"), ctx).error.code == "data/wrong-kind"
            @test Friedman.execute_op("test.anova", Dict{String,Any}("data" => "ols.jld2", "value_col" => "y", "group_col" => "g"), ctx).error.code == "data/wrong-kind"

            het_mat = _PED_MEM.TimeSeriesData(randn(Random.Xoshiro(6212), 40, 2); varnames = ["z1", "z2"])
            Friedman.save_handle(het_mat, "het.jld2"; ctx = ctx)
            @test Friedman.execute_op("test.breusch-pagan", Dict{String,Any}(
                "handle" => "ols.jld2", "het_regressors" => "het.jld2",
            ), ctx).status == "ok"

            # LPIVModel -> test.sargan & test.weak-instruments
            rng_iv = Random.Xoshiro(6213)
            T_iv = 60
            Z_iv = randn(rng_iv, T_iv, 2)
            Y_iv = randn(rng_iv, T_iv, 3)
            Y_iv[:, 1] .= 0.7 .* Z_iv[:, 1] .+ 0.5 .* Z_iv[:, 2] .+ 0.3 .* randn(rng_iv, T_iv)
            lpiv = _PED_MEM.estimate_lp_iv(Y_iv, 1, Z_iv, 3; lags = 1)
            Friedman.save_handle(lpiv, "lpiv.jld2"; ctx = ctx)
            @test Friedman.execute_op("test.sargan", Dict{String,Any}("handle" => "lpiv.jld2", "horizon" => 1), ctx).status == "ok"
            @test Friedman.execute_op("test.weak-instruments", Dict{String,Any}("handle" => "lpiv.jld2"), ctx).status == "ok"

            # test.svar-hypothesis: impact_linear (on LanneLuotoGMMResult), horizon_irf (on LMSSVARResult)
            rng_ng = Random.Xoshiro(6214)
            ng_sim = _PED_MEM.dgp_nongaussian_var(rng_ng; T = 100, burn = 20)
            v2 = _PED_MEM.estimate_var(Matrix{Float64}(ng_sim.Y[:, 1:2]), 1)
            lms = _PED_MEM.estimate_lms_svar(v2; n_starts = 1, max_iter = 25, rng = Random.Xoshiro(6215))
            llg = _PED_MEM.estimate_lanne_luoto_gmm(v2; n_starts = 1, max_iter = 30, rng = Random.Xoshiro(6218))
            Friedman.save_handle(lms, "lms.jld2"; ctx = ctx)
            Friedman.save_handle(llg, "llg.jld2"; ctx = ctx)
            @test Friedman.execute_op("test.svar-hypothesis", Dict{String,Any}(
                "handle" => "llg.jld2", "hypothesis" => "impact_linear",
                "restrictions" => Any[Any[1.0, 0.0]], "rhs" => [0.0],
            ), ctx).status == "ok"
            @test Friedman.execute_op("test.svar-hypothesis", Dict{String,Any}(
                "handle" => "lms.jld2", "hypothesis" => "horizon_irf",
                "zeros" => Any[Any[1, 2, 1]], "n_boot" => 10,
            ), ctx).status == "ok"

            # test.qfm-spanning (with --data) & test.qfm-loading-constancy (with --data)
            qfm_mat = _PED_MEM.TimeSeriesData(randn(Random.Xoshiro(6216), 50, 6); varnames = ["q$(i)" for i in 1:6])
            Friedman.save_handle(qfm_mat, "qdata.jld2"; ctx = ctx)
            qfm = _PED_MEM.estimate_qfm(qfm_mat, 1, [0.25, 0.75]; n_starts = 1, max_iter = 20, rng = Random.Xoshiro(6217))
            Friedman.save_handle(qfm, "qfm.jld2"; ctx = ctx)
            @test Friedman.execute_op("test.qfm-spanning", Dict{String,Any}(
                "handle" => "qfm.jld2", "data" => "qdata.jld2", "r_pca" => "1", "r_max" => 2,
            ), ctx).status == "ok"
            @test Friedman.execute_op("test.qfm-loading-constancy", Dict{String,Any}(
                "data" => "qdata.jld2", "tau1" => 0.25, "tau2" => 0.75, "n_factors" => "1", "n_boot" => 10,
            ), ctx).status == "ok"
            @test_throws Friedman.FrdcError Friedman._tp_int_or_sym("bogus", (:auto,), "r_pca")
            @test_throws Friedman.FrdcError Friedman._tp_find_col(["a", "b"], "missing", "col")
        end

        @testset "3. Data Simulate & Truth Oracle Edge Paths" begin
            # arma_spectrum with spec["freqs"], mm_aggregate with --weights & spec["weights"], garch_family float d, mgarch n_vars, unit_root_pair, cross_section cluster
            @test Friedman.execute_op("data.truth", Dict{String,Any}(
                "truth" => "arma_spectrum",
                "phi" => [0.5], "theta" => Float64[], "sigma" => 1.0,
                "spec" => Dict("freqs" => [0.1, 0.5, 1.0]),
            ), ctx).status == "ok"
            F_mm = [Any[float(i), float(i + 1)] for i in 1:10]
            Lq_mm = Any[Any[1.0, 0.5]]
            @test Friedman.execute_op("data.truth", Dict{String,Any}(
                "truth" => "mm_aggregate",
                "spec" => Dict("F" => F_mm, "Lambda_Q" => Lq_mm, "weights" => [1.0, 2.0, 3.0, 2.0, 1.0]),
            ), ctx).status == "ok"
            @test Friedman.execute_op("data.truth", Dict{String,Any}(
                "truth" => "mm_aggregate",
                "spec" => Dict("F" => F_mm, "Lambda_Q" => Lq_mm),
                "weights" => [1.0, 2.0, 3.0, 2.0, 1.0],
            ), ctx).status == "ok"
            @test Friedman.execute_op("data.simulate", Dict{String,Any}(
                "dgp" => "garch_family", "n_obs" => 120, "dgp_params" => Dict("kind" => "figarch", "d" => 0.35),
            ), ctx).status == "ok"
            @test Friedman.execute_op("data.simulate", Dict{String,Any}(
                "dgp" => "mgarch", "n_obs" => 40, "n_vars" => 2,
            ), ctx).status == "ok"
            # Direct unit tests for _sim_arm_to_cols (matrix & tuple arms) + clustered cross_section
            m_arm, n_arm = Friedman._sim_arm_to_cols([1.0 2.0; 3.0 4.0], "h0")
            @test size(m_arm) == (2, 2) && n_arm == ["h0_1", "h0_2"]
            m_arm2, n_arm2 = Friedman._sim_arm_to_cols(([1.0, 2.0], [3.0, 4.0]), "h1")
            @test size(m_arm2) == (2, 2) && n_arm2 == ["h1_1", "h1_2"]
            @test Friedman.execute_op("data.simulate", Dict{String,Any}(
                "dgp" => "cross_section", "n_obs" => 40, "dgp_params" => Dict("cluster_rho" => 0.3, "G" => 5),
            ), ctx).status == "ok"
        end
    end
end
