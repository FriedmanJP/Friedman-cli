# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using JSON3
using Friedman
using MacroEconometricModels

const _MVEF_MEM = MacroEconometricModels

function _mvef_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save::Union{Nothing,String} = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    env.status != "ok" && @warn "MVEF op failed" op_id params err = env.error
    @test env.status == "ok"
    return env
end

function _mvef_err(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext, expected_code::String)
    env = Friedman.execute_op(op_id, params, ctx)
    @test env.status == "error"
    env.error !== nothing && @test env.error.code == expected_code
    return env
end

@testset "Wave 5A: Multivariate Estimation, Factor, Nowcast & Selection Full Contracts" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(; request_id = "mvef", cwd = dir, data_root = dir, seed = UInt64(20260420), format = :json)
        rng = Random.Xoshiro(20260420)

        # Compact, well-conditioned synthetic datasets for fast real-MEMs execution
        var_sim = _MVEF_MEM.dgp_var(rng; T = 80, burn = 20)
        Y3 = Matrix{Float64}(var_sim.Y[:, 1:min(3, size(var_sim.Y, 2))])
        Y2 = Y3[:, 1:2]
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Y2; varnames = ["y1", "y2"]), "var2.jld2"; ctx = ctx)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Y3; varnames = ["y1", "y2", "y3"]), "var3.jld2"; ctx = ctx)

        ng_sim = _MVEF_MEM.dgp_nongaussian_var(rng; T = 115, burn = 20)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Matrix{Float64}(ng_sim.Y[:, 1:2]); varnames = ["y1", "y2"]), "ng2.jld2"; ctx = ctx)

        # Mixed-frequency panel (2 monthly + 1 quarterly, T=36)
        mf_sim = _MVEF_MEM.dgp_mixed_frequency_panel(rng; nM = 2, nQ = 1, r = 1, T = 36, burn = 10)
        Y_mf = Matrix{Float64}(mf_sim.Y)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Y_mf; varnames = ["m1", "m2", "q1"], frequency = _MVEF_MEM.Monthly), "mf3.jld2"; ctx = ctx)

        # Panel VAR / Panel QFM data
        _mvef_ok("data.simulate", Dict{String,Any}("dgp" => "panel_var", "n_obs" => 12, "n_units" => 8, "burn" => 5), ctx; save = "pvar_d.jld2")
        _mvef_ok("data.simulate", Dict{String,Any}("dgp" => "panel", "n_obs" => 15, "n_units" => 8), ctx; save = "panel_d.jld2")

        # LP-IV, state-LP, propensity-LP data
        lpiv_sim = _MVEF_MEM.dgp_lp_iv(rng; T = 80)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Matrix{Float64}(lpiv_sim.Y); varnames = ["s", "y", "x2"]), "lpiv_y.jld2"; ctx = ctx)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Matrix{Float64}(lpiv_sim.Z); varnames = ["z1"]), "lpiv_z.jld2"; ctx = ctx)

        tr_vec = Float64[rand(rng) < 0.45 ? 1.0 : 0.0 for _ in 1:80]
        cov_m = randn(rng, 80, 2)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(reshape(tr_vec, :, 1); varnames = ["treat"]), "treat.jld2"; ctx = ctx)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(cov_m; varnames = ["c1", "c2"]), "covs.jld2"; ctx = ctx)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(reshape(randn(rng, 80), :, 1); varnames = ["st"]), "state1.jld2"; ctx = ctx)

        # 6-variable factor panel for PCA/DFM/GDFM/QFM/FAVAR/QFAVAR
        fac_sim = _MVEF_MEM.dgp_dynamic_factors(rng; N = 6, r = 2, p = 1, T = 60, burn = 10)
        Y_fac = Matrix{Float64}(fac_sim.X)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Y_fac; varnames = ["x$i" for i in 1:6]), "fac6.jld2"; ctx = ctx)
        Friedman.save_handle(_MVEF_MEM.TimeSeriesData(Y_fac[:, 6:6]; varnames = ["k1"]), "key1.jld2"; ctx = ctx)

        @testset "1. VAR/BVAR/TVP-VAR/MF-VAR/VECM/PVAR/QVAR/SVAR/SVARMA/LP Suite" begin
            _mvef_ok("estimate.multivariate.var", Dict{String,Any}("data" => "var2.jld2", "lags" => 1), ctx; save = "vfit2.jld2")
            _mvef_ok("estimate.multivariate.bvar", Dict{String,Any}(
                "data" => "var2.jld2", "lags" => 1, "prior" => "minnesota", "n_draws" => 25,
                "hyper" => Dict("tau" => 0.2, "decay" => 1.0),
            ), ctx; save = "bvar2.jld2")
            _mvef_err("estimate.multivariate.bvar", Dict{String,Any}("data" => "var2.jld2", "hyper" => [1, 2]), ctx, "usage/invalid-type")

            _mvef_ok("estimate.multivariate.tvpvar", Dict{String,Any}(
                "data" => "var2.jld2", "lags" => 1, "tvp" => true, "sv" => false, "n_draws" => 25, "burnin" => 10, "n_train" => 15,
            ), ctx)
            _mvef_ok("estimate.multivariate.mfvar", Dict{String,Any}(
                "data" => "mf3.jld2", "lags" => 1, "low_freq" => [3], "freq_ratio" => 3, "n_draws" => 20, "burnin" => 10,
            ), ctx; save = "mfvar2.jld2")
            # M222-13: deterministic --seed fevd & hd on MFVARPosterior
            ctx_mfs1 = Friedman.ExecutionContext(; request_id = "mfs1", cwd = dir, data_root = dir, seed = UInt64(42), rng = Random.Xoshiro(42), format = :json)
            ctx_mfs2 = Friedman.ExecutionContext(; request_id = "mfs2", cwd = dir, data_root = dir, seed = UInt64(42), rng = Random.Xoshiro(42), format = :json)
            mf_fevd1 = _mvef_ok("fevd", Dict{String,Any}("handle" => "mfvar2.jld2", "horizons" => 4), ctx_mfs1)
            mf_fevd2 = _mvef_ok("fevd", Dict{String,Any}("handle" => "mfvar2.jld2", "horizons" => 4), ctx_mfs2)
            @test mf_fevd1.tables[1].columns == mf_fevd2.tables[1].columns
            mf_hd1 = _mvef_ok("hd", Dict{String,Any}("handle" => "mfvar2.jld2", "horizons" => 8), ctx_mfs1)
            mf_hd2 = _mvef_ok("hd", Dict{String,Any}("handle" => "mfvar2.jld2", "horizons" => 8), ctx_mfs2)
            @test mf_hd1.tables[1].columns == mf_hd2.tables[1].columns
            _mvef_ok("estimate.multivariate.vecm", Dict{String,Any}("data" => ":denmark", "lags" => 2, "rank" => "1"), ctx)
            _mvef_ok("estimate.multivariate.vecm", Dict{String,Any}(
                "data" => ":denmark", "lags" => 2, "rank" => "1", "deterministic" => "unrestricted_trend",
            ), ctx; save = "vecm_ut.jld2")
            vecm_ut = Friedman.load_handle("vecm_ut.jld2"; ctx = ctx, cache = nothing)
            @test vecm_ut isa _MVEF_MEM.VECMModel && vecm_ut.deterministic === :unrestricted_trend &&
                  length(vecm_ut.trend) == 5 && all(isfinite, vecm_ut.trend)
            _mvef_err("estimate.multivariate.vecm", Dict{String,Any}("data" => ":denmark", "rank" => "bad"), ctx, "usage/invalid-type")

            _mvef_ok("estimate.multivariate.pvar", Dict{String,Any}("data" => "pvar_d.jld2", "lags" => 1, "collapse" => true), ctx)
            _mvef_ok("estimate.multivariate.pvar-feols", Dict{String,Any}("data" => "pvar_d.jld2", "lags" => 1), ctx)
            _mvef_ok("estimate.multivariate.qvar", Dict{String,Any}(
                "data" => "var2.jld2", "lags" => 1, "taus" => [0.25, 0.5, 0.75], "n_boot" => 15,
            ), ctx; save = "qvar2.jld2")
            qvar_m = Friedman.load_handle("qvar2.jld2"; ctx = ctx, cache = nothing)
            @test qvar_m isa _MVEF_MEM.QuantileVARModel && length(qvar_m.A0_se_list) == 3 &&
                  length(qvar_m.vcov_list) == 3 && all(m -> all(isfinite, m), qvar_m.A0_se_list) &&
                  all(m -> all(isfinite, m), qvar_m.vcov_list)
            _mvef_ok("handle.info", Dict{String,Any}("handle" => "qvar2.jld2"), ctx)

            # SVAR across all 5 pattern branches + missing/wrong-handle errors
            _mvef_ok("estimate.multivariate.svar", Dict{String,Any}("handle" => "vfit2.jld2", "pattern" => "recursive", "n_starts" => 1, "max_iter" => 50), ctx)
            _mvef_ok("estimate.multivariate.svar", Dict{String,Any}("handle" => "vfit2.jld2", "pattern" => "blanchard_quah", "n_starts" => 1, "max_iter" => 50), ctx)
            _mvef_ok("estimate.multivariate.svar", Dict{String,Any}("handle" => "vfit2.jld2", "pattern" => "a_model", "a_matrix" => [[1.0, 0.0], ["NaN", 1.0]], "n_starts" => 1, "max_iter" => 50), ctx)
            _mvef_ok("estimate.multivariate.svar", Dict{String,Any}("handle" => "vfit2.jld2", "pattern" => "b_model", "b_matrix" => [[1.0, 0.0], [nothing, 1.0]], "n_starts" => 1, "max_iter" => 50), ctx)
            _mvef_ok("estimate.multivariate.svar", Dict{String,Any}(
                "data" => "var2.jld2", "lags" => 1, "pattern" => "ab_model",
                "a_matrix" => [[1.0, 0.0], ["*", 1.0]], "b_matrix" => [["free", 0.0], [0.0, "free"]],
                "n_starts" => 1, "max_iter" => 50,
            ), ctx)
            _mvef_err("estimate.multivariate.svar", Dict{String,Any}("pattern" => "recursive"), ctx, "usage/missing-required")
            _mvef_err("estimate.multivariate.svar", Dict{String,Any}("handle" => "var2.jld2", "pattern" => "recursive"), ctx, "spec/wrong-handle-type")
            _mvef_err("estimate.multivariate.svar", Dict{String,Any}("handle" => "vfit2.jld2", "pattern" => "a_model"), ctx, "usage/missing-required")
            _mvef_err("estimate.multivariate.svar", Dict{String,Any}("handle" => "vfit2.jld2", "pattern" => "b_model"), ctx, "usage/missing-required")
            _mvef_err("estimate.multivariate.svar", Dict{String,Any}("handle" => "vfit2.jld2", "pattern" => "ab_model"), ctx, "usage/missing-required")

            _mvef_ok("estimate.multivariate.svarma", Dict{String,Any}("data" => "ng2.jld2", "ar_order" => 1, "ma_order" => 1, "n_starts" => 1, "max_iter" => 40), ctx)
            _mvef_ok("estimate.multivariate.lms-svar", Dict{String,Any}("handle" => "vfit2.jld2", "distributions" => ["student_t"], "n_starts" => 1, "max_iter" => 40), ctx)
            _mvef_ok("estimate.multivariate.lms-svar", Dict{String,Any}("data" => "ng2.jld2", "lags" => 1, "distributions" => ["student_t", "student_t"], "n_starts" => 1, "max_iter" => 40), ctx)
            _mvef_err("estimate.multivariate.lms-svar", Dict{String,Any}(), ctx, "usage/missing-required")
            _mvef_ok("estimate.multivariate.sv-svar", Dict{String,Any}("data" => "ng2.jld2", "lags" => 1, "hetero" => [1, 1], "max_iter" => 10, "b_iter" => 5, "gibbs_burn" => 5, "gibbs_draws" => 10), ctx)
            _mvef_err("estimate.multivariate.sv-svar", Dict{String,Any}("data" => "ng2.jld2", "hetero" => [1, 1, 1]), ctx, "spec/dimension-mismatch")

            # Local Projections full suite
            _mvef_ok("estimate.multivariate.lp", Dict{String,Any}("data" => "var3.jld2", "shock" => "y1", "horizons" => 4, "lags" => 1), ctx)
            _mvef_ok("estimate.multivariate.lp", Dict{String,Any}("data" => "var3.jld2", "shock" => "y1", "horizons" => 4, "lags" => 1, "control_vars" => ["1", "2"]), ctx)
            _mvef_ok("estimate.multivariate.lp-iv", Dict{String,Any}("data" => "lpiv_y.jld2", "instruments" => "lpiv_z.jld2", "shock" => "s", "horizons" => 4, "lags" => 1), ctx)
            _mvef_ok("estimate.multivariate.smooth-lp", Dict{String,Any}("data" => "var2.jld2", "shock" => "1", "horizons" => 6, "lags" => 1, "degree" => 2, "n_knots" => 2, "lambda" => 1.0), ctx)
            _mvef_ok("estimate.multivariate.state-lp", Dict{String,Any}("data" => "var3.jld2", "state_col" => "y3", "shock" => "y1", "horizons" => 3, "lags" => 1, "gamma" => "1.5", "threshold" => "0.0"), ctx)
            _mvef_ok("estimate.multivariate.state-lp", Dict{String,Any}("data" => "var2.jld2", "state_data" => "state1.jld2", "shock" => "y1", "horizons" => 3, "lags" => 1, "gamma" => "1.5", "threshold" => "0.0"), ctx)
            _mvef_err("estimate.multivariate.state-lp", Dict{String,Any}("data" => "var2.jld2", "shock" => "y1", "horizons" => 3), ctx, "usage/missing-required")
            _mvef_err("estimate.multivariate.state-lp", Dict{String,Any}("data" => "var2.jld2", "state_col" => "y2", "gamma" => "bad"), ctx, "usage/invalid-type")
            _mvef_ok("estimate.multivariate.propensity-lp", Dict{String,Any}("data" => "var2.jld2", "treatment" => "treat.jld2", "covariates" => "covs.jld2", "horizons" => 3, "lags" => 1), ctx)
            _mvef_ok("estimate.multivariate.doubly-robust-lp", Dict{String,Any}("data" => "var2.jld2", "treatment" => "treat.jld2", "covariates" => "covs.jld2", "horizons" => 3, "lags" => 1), ctx)
            _mvef_err("estimate.multivariate.propensity-lp", Dict{String,Any}("data" => "var2.jld2", "treatment" => "treat.jld2", "covariates" => "covs.jld2", "trimming" => [0.8, 0.2]), ctx, "usage/invalid-type")
            _mvef_ok("estimate.multivariate.structural-lp", Dict{String,Any}(
                "data" => "var2.jld2", "horizons" => 3, "lags" => 1, "var_lags" => 1, "n_boot" => 15,
            ), ctx; save = "slp3.jld2")
            slp3 = Friedman.load_handle("slp3.jld2"; ctx = ctx, cache = nothing)
            @test slp3 isa _MVEF_MEM.StructuralLP && size(slp3.irf.values, 1) == 4 && size(slp3.se, 1) == 4
            _mvef_ok("hd", Dict{String,Any}("handle" => "slp3.jld2", "horizons" => 10), ctx; save = "slp3_hd.jld2")
            slp3_hd = Friedman.load_handle("slp3_hd.jld2"; ctx = ctx, cache = nothing)
            @test slp3_hd isa _MVEF_MEM.HistoricalDecomposition && size(slp3_hd.contributions, 1) == 10
            _mvef_ok("plot", Dict{String,Any}("handle" => "slp3.jld2", "out" => "slp3.svg"), ctx)
            slp_svg = read(joinpath(dir, "slp3.svg"), String)
            @test startswith(lstrip(slp_svg), "<svg") || startswith(lstrip(slp_svg), "<?xml")
            env_lpc = _mvef_ok("estimate.multivariate.lp-cholesky", Dict{String,Any}("data" => "var2.jld2", "horizons" => 3, "lags" => 1), ctx)
            @test !isempty(env_lpc.tables) && env_lpc.tables[1].name == "lp_cholesky" &&
                  hasproperty(env_lpc.tables[1].columns, :shock) && hasproperty(env_lpc.tables[1].columns, :std_error)
            _mvef_ok("estimate.multivariate.lp-gmm", Dict{String,Any}("data" => "var2.jld2", "shock" => "1", "horizons" => 3, "lags" => 1), ctx)
            _mvef_ok("estimate.multivariate.lp-gmm", Dict{String,Any}(
                "data" => "var2.jld2", "shock" => "1", "response_var" => "2", "horizons" => 3, "lags" => 1, "hac" => false, "bandwidth" => 2,
            ), ctx)
            _mvef_ok("estimate.multivariate.lp-multi", Dict{String,Any}("data" => "var3.jld2", "shocks" => ["y1", "y2"], "horizons" => 3, "lags" => 1), ctx)
        end

        @testset "2. Factor, DFM, Structural-DFM, GDFM, QFM, FAVAR, Nowcast & Selection Suite" begin
            _mvef_ok("estimate.multivariate.factors", Dict{String,Any}(
                "data" => "fac6.jld2", "factors" => 2, "blocks" => Dict("b1" => [1, 2, 3], "b2" => [4, 5, 6]),
            ), ctx)
            _mvef_err("estimate.multivariate.factors", Dict{String,Any}("data" => "fac6.jld2", "blocks" => [1, 2]), ctx, "usage/invalid-type")
            _mvef_ok("estimate.multivariate.dynamic-factors", Dict{String,Any}("data" => "fac6.jld2", "factors" => 2, "lags" => 1, "max_iter" => 20), ctx)

            _mvef_ok("estimate.multivariate.gdfm", Dict{String,Any}("data" => "fac6.jld2", "dynamic_factors" => 1, "static_factors" => 2), ctx; save = "gdfm1.jld2")
            _mvef_ok("estimate.multivariate.structural-dfm", Dict{String,Any}("handle" => "gdfm1.jld2", "horizons" => 4, "lags" => "1"), ctx)
            _mvef_ok("estimate.multivariate.structural-dfm", Dict{String,Any}("data" => "fac6.jld2", "dynamic_factors" => "1", "horizons" => 4, "lags" => "1"), ctx)
            _mvef_ok("estimate.multivariate.structural-dfm", Dict{String,Any}("data" => "fac6.jld2", "dynamic_factors" => "auto", "q_max" => 2, "horizons" => 4, "lags" => "1"), ctx)
            _mvef_err("estimate.multivariate.structural-dfm", Dict{String,Any}(), ctx, "usage/missing-required")
            _mvef_err("estimate.multivariate.structural-dfm", Dict{String,Any}("handle" => "var2.jld2"), ctx, "spec/wrong-handle-type")

            _mvef_ok("estimate.multivariate.gdfm-fhlz", Dict{String,Any}("data" => "fac6.jld2", "dynamic_factors" => 1, "max_lags" => 2, "n_perm" => 2, "irf_horizon" => 4), ctx)
            _mvef_ok("estimate.multivariate.gdfm-i1", Dict{String,Any}("data" => "fac6.jld2", "dynamic_factors" => 1, "max_lags" => 2, "n_perm" => 2, "irf_horizon" => 4), ctx)
            _mvef_ok("estimate.multivariate.tv-gdfm", Dict{String,Any}("data" => "fac6.jld2", "dynamic_factors" => 1, "n_grid" => 5), ctx)

            # QFM (single tau, multi taus, auto factors) & Panel QFM
            _mvef_ok("estimate.multivariate.qfm", Dict{String,Any}("data" => "fac6.jld2", "factors" => "1", "tau" => 0.5, "n_starts" => 1, "max_iter" => 25), ctx)
            _mvef_ok("estimate.multivariate.qfm", Dict{String,Any}("data" => "fac6.jld2", "factors" => "1", "taus" => [0.25, 0.5, 0.75], "n_starts" => 1, "max_iter" => 25), ctx)
            _mvef_ok("estimate.multivariate.qfm", Dict{String,Any}("data" => "fac6.jld2", "factors" => "auto", "max_factors" => 2, "tau" => 0.5, "n_starts" => 1, "max_iter" => 25), ctx)
            _mvef_err("estimate.multivariate.qfm", Dict{String,Any}("data" => "fac6.jld2", "factors" => "0"), ctx, "usage/invalid-type")

            p_names = Friedman.load_handle("panel_d.jld2"; ctx = ctx).varnames
            _mvef_ok("estimate.multivariate.panel-qfm", Dict{String,Any}("data" => "panel_d.jld2", "dep_var" => p_names[1], "regressors" => p_names[2:end], "factors" => "1", "tau" => 0.5), ctx)

            # FAVAR & QFAVAR (both index and external key_data, plus slow_indices)
            _mvef_ok("estimate.multivariate.favar", Dict{String,Any}("data" => "fac6.jld2", "key_vars" => ["x6"], "factors" => 1, "lags" => 1), ctx)
            _mvef_ok("estimate.multivariate.favar", Dict{String,Any}("data" => "fac6.jld2", "key_vars" => ["x6"], "slow_indices" => [1, 2, 3], "factors" => 1, "lags" => 1), ctx)
            _mvef_ok("estimate.multivariate.favar", Dict{String,Any}("data" => "fac6.jld2", "key_data" => "key1.jld2", "slow_indices" => [1, 2, 3], "factors" => 1, "lags" => 1), ctx)
            # M222-16: forecast.run on BayesianFAVARPosterior
            _mvef_ok("estimate.multivariate.favar", Dict{String,Any}(
                "data" => "fac6.jld2", "key_vars" => ["x6"], "factors" => 1, "lags" => 1,
                "method" => "bayesian", "n_draws" => 25, "burnin" => 10,
            ), ctx; save = "bfavar1.jld2")
            @test Friedman.load_handle("bfavar1.jld2"; ctx = ctx, cache = nothing) isa _MVEF_MEM.BayesianFAVARPosterior
            _mvef_ok("forecast.run", Dict{String,Any}("handle" => "bfavar1.jld2", "horizons" => 3), ctx)
            _mvef_ok("estimate.multivariate.qfavar", Dict{String,Any}("data" => "fac6.jld2", "key_vars" => ["x6"], "factors" => 1, "lags" => 1, "taus" => [0.5], "vb_maxiter" => 15), ctx)
            _mvef_ok("estimate.multivariate.qfavar", Dict{String,Any}("data" => "fac6.jld2", "key_data" => "key1.jld2", "factors" => 1, "lags" => 1, "taus" => [0.5], "vb_maxiter" => 15), ctx)

            # Nowcast DFM (with blocks), BVAR, Bridge
            _mvef_ok("estimate.multivariate.nowcast-dfm", Dict{String,Any}(
                "data" => "mf3.jld2", "n_monthly" => 2, "n_quarterly" => 1, "factors" => 1, "lags" => 1,
                "blocks" => [[1], [1], [1]], "max_iter" => 15,
            ), ctx)
            _mvef_err("estimate.multivariate.nowcast-dfm", Dict{String,Any}(
                "data" => "mf3.jld2", "n_monthly" => 2, "n_quarterly" => 1, "blocks" => [[1], [1, 2]],
            ), ctx, "usage/invalid-type")
            _mvef_ok("estimate.multivariate.nowcast-bvar", Dict{String,Any}("data" => "mf3.jld2", "n_monthly" => 2, "n_quarterly" => 1, "lags" => 2, "max_iter" => 20), ctx)
            _mvef_ok("estimate.multivariate.nowcast-bridge", Dict{String,Any}("data" => "mf3.jld2", "n_monthly" => 2, "n_quarterly" => 1, "lag_monthly" => 1, "lag_quarterly" => 1, "lag_target" => 1), ctx)

            # All 7 selection ops
            _mvef_ok("select.lag-order", Dict{String,Any}("data" => "var2.jld2", "max_lags" => 3), ctx)
            _mvef_ok("select.vecm-rank", Dict{String,Any}("data" => ":denmark", "lags" => 2), ctx)
            _mvef_ok("select.pvar-lags", Dict{String,Any}("data" => "pvar_d.jld2", "max_lags" => 2), ctx)
            _mvef_ok("select.factors", Dict{String,Any}("data" => "fac6.jld2", "max_factors" => 3), ctx)
            _mvef_ok("select.dynamic-factors", Dict{String,Any}("data" => "fac6.jld2", "max_factors" => 2, "max_lags" => 2), ctx)
            _mvef_ok("select.gdfm-factors", Dict{String,Any}("data" => "fac6.jld2", "max_factors" => 3), ctx)
            _mvef_ok("select.qfm-factors", Dict{String,Any}("data" => "fac6.jld2", "max_factors" => 3, "tau" => 0.5), ctx)
        end
    end
end
