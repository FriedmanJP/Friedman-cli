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

const _TSF_MEM = MacroEconometricModels

function _tsf_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save::Union{Nothing,String} = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    @test env.status == "ok"
    return env
end

function _tsf_err(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext, expected_code::String)
    env = Friedman.execute_op(op_id, params, ctx)
    @test env.status == "error"
    env.error !== nothing && @test env.error.code == expected_code
    return env
end

@testset "Wave 4B: TimeSeries Filter, Spectral, Estimation & Volatility/Nonlinear Full Contracts" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(; request_id = "tsf", cwd = dir, data_root = dir, seed = UInt64(20260411), format = :json)
        rng = Random.Xoshiro(20260411)

        # Reusable micro-datasets (fast, deterministic, mathematically well-conditioned)
        t_seas = collect(1:48)
        y_seas = [100.0 + 0.5 * t + 6.0 * sin(2pi * t / 4) + 0.3 * randn(rng) for t in t_seas]
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(y_seas, :, 1); varnames = ["y"], frequency = _TSF_MEM.Quarterly), "seas4.jld2"; ctx = ctx)

        y_ar1 = zeros(120)
        e_ar1 = randn(rng, 120)
        for t in 2:120; y_ar1[t] = 0.5 * y_ar1[t - 1] + e_ar1[t] + 0.3 * e_ar1[t - 1]; end
        x_exog = 0.4 .* y_ar1 .+ 0.8 .* randn(rng, 120)
        q_thr = randn(rng, 120)
        y_thr = [q_thr[t] > 0 ? 1.0 + 0.8 * x_exog[t] : -0.5 - 0.6 * x_exog[t] for t in 1:120] .+ 0.3 .* randn(rng, 120)
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(y_ar1, :, 1); varnames = ["y"]), "y1.jld2"; ctx = ctx)
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(x_exog, :, 1); varnames = ["x"]), "x1.jld2"; ctx = ctx)
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(q_thr, :, 1); varnames = ["q"]), "q1.jld2"; ctx = ctx)
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(hcat(y_ar1, x_exog); varnames = ["y", "x"]), "yx2.jld2"; ctx = ctx)
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(hcat(y_thr, x_exog, q_thr); varnames = ["y", "x", "q"]), "thr3.jld2"; ctx = ctx)

        garch_sim = _TSF_MEM.dgp_garch_family(rng; kind = :garch, T = 180)
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(Float64.(garch_sim.y), :, 1); varnames = ["r"]), "ret1.jld2"; ctx = ctx)
        mgarch_sim = _TSF_MEM.dgp_mgarch(rng; n_vars = 2, T = 160)
        Friedman.save_handle(_TSF_MEM.TimeSeriesData(Matrix{Float64}(mgarch_sim.Y); varnames = ["r1", "r2"]), "ret2.jld2"; ctx = ctx)

        @testset "1. Filter, Spectral & Order Selection Coverage" begin
            _tsf_ok("filter.x13", Dict{String,Any}(
                "data" => "seas4.jld2", "frequency" => 4, "method" => "x11",
                "start" => [2010, 1], "model" => "0,1,1,0,1,1", "outliers" => false,
            ), ctx)
            _tsf_err("filter.x13", Dict{String,Any}("data" => "seas4.jld2", "start" => [2010]), ctx, "usage/invalid-type")
            _tsf_err("filter.x13", Dict{String,Any}("data" => "seas4.jld2", "model" => "1,2,3"), ctx, "usage/invalid-type")
            _tsf_err("filter.x13", Dict{String,Any}("data" => "seas4.jld2", "model" => "1,0,0,0,0,-1"), ctx, "usage/invalid-type")

            _tsf_ok("filter.beveridge-nelson", Dict{String,Any}("data" => "y1.jld2", "ar_order" => "1", "ma_order" => "0"), ctx)
            _tsf_err("filter.beveridge-nelson", Dict{String,Any}("data" => "y1.jld2", "ar_order" => "-2"), ctx, "usage/invalid-type")

            _tsf_ok("spectral.ccf", Dict{String,Any}("data" => "yx2.jld2", "lags" => 6), ctx)
            _tsf_ok("spectral.ccf", Dict{String,Any}("data" => "y1.jld2", "data_y" => "x1.jld2", "lags" => 6), ctx)
            _tsf_err("spectral.ccf", Dict{String,Any}("data" => "y1.jld2"), ctx, "data/insufficient-columns")
            _tsf_err("spectral.ccf", Dict{String,Any}("data" => "yx2.jld2", "col_x" => "missing_col"), ctx, "data/missing-column")

            _tsf_ok("spectral.density", Dict{String,Any}("data" => "y1.jld2", "method" => "smoothed", "bandwidth" => 3), ctx; save = "sd_sm.jld2")
            _tsf_ok("spectral.density", Dict{String,Any}("data" => "y1.jld2", "method" => "ar", "ar_order" => 2, "n_freq" => 64), ctx)
            _tsf_ok("spectral.cross", Dict{String,Any}("data" => "yx2.jld2"), ctx)

            bp = _tsf_ok("spectral.band-power", Dict{String,Any}("handle" => "sd_sm.jld2", "f_low" => 0.1, "f_high" => 1.5), ctx)
            @test bp.tables[1].columns.band_power[1] > 0.0
            _tsf_err("spectral.band-power", Dict{String,Any}("handle" => "y1.jld2"), ctx, "data/wrong-kind")
            _tsf_ok("spectral.transfer", Dict{String,Any}("filter" => "baxter_king", "truncation" => 12, "n_freq" => 64), ctx)
            _tsf_ok("spectral.transfer", Dict{String,Any}("filter" => "baxter_king", "truncation" => 12, "pl" => 8.0, "pu" => 40.0, "n_freq" => 64), ctx)

            _tsf_ok("select.arima-order", Dict{String,Any}("data" => "y1.jld2", "max_p" => 2, "max_q" => 1, "method" => "css"), ctx)
        end

        @testset "2. Univariate, ARDL/NARDL, MIDAS, State-Space, Panel Cointreg, PMG & TVP-Reg" begin
            _tsf_ok("estimate.timeseries.ma", Dict{String,Any}("data" => "y1.jld2", "ma_order" => 1, "method" => "css"), ctx)
            _tsf_ok("estimate.timeseries.sarima", Dict{String,Any}(
                "data" => "seas4.jld2", "ar_order" => 1, "diff_order" => 0, "ma_order" => 0,
                "seasonal_ar" => 0, "seasonal_diff" => 1, "seasonal_ma" => 0, "period" => 4, "method" => "css",
            ), ctx)
            _tsf_ok("estimate.timeseries.auto-sarima", Dict{String,Any}(
                "data" => "seas4.jld2", "period" => 4, "diff_order" => 0, "seasonal_diff" => 1,
                "max_p" => 1, "max_q" => 0, "max_seasonal_p" => 1, "max_seasonal_q" => 0, "method" => "css",
            ), ctx)
            _tsf_ok("estimate.timeseries.arfima", Dict{String,Any}(
                "data" => "y1.jld2", "ar_order" => 0, "ma_order" => 0, "method" => "css",
            ), ctx)

            # ARDL (separate data_x + errors) & NARDL (all & explicit index + error)
            ardl_sim = _TSF_MEM.dgp_ardl(rng; T = 80)
            ardl_mat = hcat(Float64.(ardl_sim.y), Float64.(ardl_sim.x))
            Friedman.save_handle(_TSF_MEM.TimeSeriesData(ardl_mat; varnames = vcat(["y"], ["x$j" for j in 1:(size(ardl_mat, 2) - 1)])), "ardl.jld2"; ctx = ctx)
            _tsf_ok("estimate.timeseries.ardl", Dict{String,Any}("data" => "y1.jld2", "data_x" => "x1.jld2", "ar_order" => "1", "lag_order" => "1"), ctx)
            _tsf_err("estimate.timeseries.ardl", Dict{String,Any}("data" => "ardl.jld2", "ar_order" => "0"), ctx, "usage/invalid-type")
            _tsf_err("estimate.timeseries.ardl", Dict{String,Any}("data" => "ardl.jld2", "lag_order" => "-1"), ctx, "usage/invalid-type")
            _tsf_err("estimate.timeseries.ardl", Dict{String,Any}("data" => "y1.jld2"), ctx, "data/insufficient-columns")

            nardl_sim = _TSF_MEM.dgp_nardl(rng; T = 90)
            nardl_mat = hcat(Float64.(nardl_sim.y), Float64.(nardl_sim.x))
            Friedman.save_handle(_TSF_MEM.TimeSeriesData(nardl_mat; varnames = vcat(["y"], ["x$j" for j in 1:(size(nardl_mat, 2) - 1)])), "nardl.jld2"; ctx = ctx)
            _tsf_ok("estimate.timeseries.nardl", Dict{String,Any}("data" => "nardl.jld2", "asymmetric" => "all", "ar_order" => "1", "lag_order" => "1"), ctx)
            _tsf_ok("estimate.timeseries.nardl", Dict{String,Any}("data" => "nardl.jld2", "asymmetric" => "1", "ar_order" => "1", "lag_order" => "1"), ctx)
            _tsf_err("estimate.timeseries.nardl", Dict{String,Any}("data" => "nardl.jld2", "asymmetric" => "0"), ctx, "usage/invalid-type")

            # MIDAS
            midas_sim = _TSF_MEM.dgp_midas(rng; m = 3, K = 6, T = 40)
            Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(Float64.(midas_sim.y), :, 1); varnames = ["y"]), "m_lf.jld2"; ctx = ctx)
            Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(Float64.(midas_sim.x_hf), :, 1); varnames = ["x"]), "m_hf.jld2"; ctx = ctx)
            _tsf_ok("estimate.timeseries.midas", Dict{String,Any}(
                "data" => "m_lf.jld2", "data_hf" => "m_hf.jld2", "freq_ratio" => 3, "midas_lags" => 6, "weights" => "expalmon",
            ), ctx)

            # StateSpace (spec JSON, model_handle, inline 1D JSON, and error branches)
            ss_spec = Dict(
                "Z" => [[1.0]], "H" => [[0.5]], "T" => [[0.9]], "Q" => [[0.2]],
                "d" => [0.0], "c" => [0.0], "R" => [[1.0]], "a1" => [0.0], "P1" => [[1.0]],
            )
            _tsf_ok("estimate.timeseries.statespace", Dict{String,Any}("data" => "y1.jld2", "spec" => ss_spec), ctx)
            ss_mod = _TSF_MEM.StateSpaceModel([1.0;;], [0.5;;], [0.9;;], [0.2;;])
            Friedman.save_handle(ss_mod, "ssmod.jld2"; ctx = ctx)
            _tsf_ok("estimate.timeseries.statespace", Dict{String,Any}("data" => JSON3.write(y_ar1[1:20]), "model_handle" => "ssmod.jld2"), ctx)
            _tsf_err("estimate.timeseries.statespace", Dict{String,Any}("data" => "y1.jld2"), ctx, "usage/missing-required")
            _tsf_err("estimate.timeseries.statespace", Dict{String,Any}("data" => "y1.jld2", "spec" => ss_spec, "model_handle" => "ssmod.jld2"), ctx, "usage/conflicting-options")
            _tsf_err("estimate.timeseries.statespace", Dict{String,Any}("data" => "y1.jld2", "model_handle" => "y1.jld2"), ctx, "data/wrong-kind")
            _tsf_err("estimate.timeseries.statespace", Dict{String,Any}("data" => "y1.jld2", "spec" => Dict("Z" => [[1.0]])), ctx, "usage/missing-required")
            _tsf_err("estimate.timeseries.statespace", Dict{String,Any}("data" => "y1.jld2", "spec" => Dict("Z" => [[1.0, 2.0], [3.0]], "H" => [[0.5]], "T" => [[0.9]], "Q" => [[0.2]])), ctx, "usage/invalid-type")

            _tsf_ok("estimate.timeseries.local-linear-trend", Dict{String,Any}("data" => ":nile"), ctx)

            # Cointreg (bandwidth branches) & Panel Cointreg & PMG & TVP-Reg
            cr_sim = _TSF_MEM.dgp_cointreg(rng; T = 80)
            cr_mat = hcat(Float64.(cr_sim.y), Matrix{Float64}(cr_sim.X))
            Friedman.save_handle(_TSF_MEM.TimeSeriesData(cr_mat; varnames = vcat(["y"], ["x$j" for j in 1:(size(cr_mat, 2) - 1)])), "coint.jld2"; ctx = ctx)
            _tsf_ok("estimate.timeseries.cointreg", Dict{String,Any}("data" => "coint.jld2", "method" => "dols", "bandwidth" => "nw94", "leads" => "1", "lags" => "1"), ctx)
            _tsf_ok("estimate.timeseries.cointreg", Dict{String,Any}("data" => "coint.jld2", "method" => "ccr", "bandwidth" => "3"), ctx)
            _tsf_err("estimate.timeseries.cointreg", Dict{String,Any}("data" => "coint.jld2", "bandwidth" => "bogus"), ctx, "usage/invalid-type")

            _tsf_ok("estimate.timeseries.panel-cointreg", Dict{String,Any}("data" => ":grunfeld", "method" => "fmols", "pooling" => "group"), ctx)
            _tsf_err("estimate.timeseries.panel-cointreg", Dict{String,Any}("data" => ":grunfeld", "dep" => "nope"), ctx, "data/missing-column")

            _tsf_ok("data.simulate", Dict{String,Any}("dgp" => "pmg", "n_obs" => 25, "n_units" => 4, "burn" => 5), ctx; save = "pmg_d.jld2")
            _tsf_ok("estimate.timeseries.pmg", Dict{String,Any}("data" => "pmg_d.jld2", "ar_order" => 1, "lag_order" => 1, "method" => "mg"), ctx)
            _tsf_ok("estimate.timeseries.pmg", Dict{String,Any}("data" => "pmg_d.jld2", "ar_order" => 1, "lag_order" => 1, "method" => "dfe", "tol" => 1e-4), ctx)

            _tsf_ok("estimate.timeseries.tvp-reg", Dict{String,Any}("data" => "yx2.jld2", "max_iter" => 60), ctx)
            _tsf_ok("estimate.timeseries.tvp-reg", Dict{String,Any}("data" => "yx2.jld2", "max_iter" => 60, "tol" => 1e-4), ctx)
        end

        @testset "3. Volatility (ARCH/GARCH/MGARCH/SV) & Nonlinear (MS/Threshold/SETAR/STAR)" begin
            _tsf_ok("estimate.timeseries.arch", Dict{String,Any}("data" => "ret1.jld2", "arch_order" => 1), ctx)
            _tsf_ok("estimate.timeseries.aparch", Dict{String,Any}("data" => "ret1.jld2", "fix_delta" => 2.0, "max_iter" => 200), ctx)
            _tsf_ok("estimate.timeseries.igarch", Dict{String,Any}("data" => "ret1.jld2", "max_iter" => 200), ctx)
            _tsf_ok("estimate.timeseries.cgarch", Dict{String,Any}("data" => "ret1.jld2", "max_iter" => 200), ctx)
            _tsf_ok("estimate.timeseries.figarch", Dict{String,Any}("data" => "ret1.jld2", "trunc_lag" => 100, "max_iter" => 200), ctx)
            _tsf_ok("estimate.timeseries.fiegarch", Dict{String,Any}("data" => "ret1.jld2", "trunc_lag" => 100, "max_iter" => 200), ctx)
            _tsf_ok("estimate.timeseries.garch-midas", Dict{String,Any}("data" => "ret1.jld2", "freq_ratio" => 5, "midas_lags" => 4, "max_iter" => 200), ctx)
            lf_drv = randn(rng, 36)
            Friedman.save_handle(_TSF_MEM.TimeSeriesData(reshape(lf_drv, :, 1); varnames = ["m"]), "gm_lf.jld2"; ctx = ctx)
            _tsf_ok("estimate.timeseries.garch-midas", Dict{String,Any}("data" => "ret1.jld2", "data_lf" => "gm_lf.jld2", "freq_ratio" => 5, "midas_lags" => 4, "max_iter" => 200), ctx)

            _tsf_ok("estimate.timeseries.sv", Dict{String,Any}("data" => "ret1.jld2", "n_draws" => 60, "burnin" => 20), ctx)
            _tsf_ok("estimate.timeseries.sv", Dict{String,Any}(
                "data" => "ret1.jld2", "n_draws" => 60, "burnin" => 20, "leverage" => true, "dist" => "student_t",
            ), ctx; save = "sv_full.jld2")
            sv_m = Friedman.load_handle("sv_full.jld2"; ctx = ctx, cache = nothing)
            @test sv_m isa _TSF_MEM.SVModel
            @test _TSF_MEM.coefnames(sv_m) == ["mu", "phi", "sigma_eta", "rho", "nu"]
            @test length(_TSF_MEM.coef(sv_m)) == 5 && size(_TSF_MEM.vcov(sv_m)) == (5, 5) && all(isfinite, _TSF_MEM.vcov(sv_m))
            _tsf_ok("report", Dict{String,Any}("handle" => "sv_full.jld2", "backend" => "text"), ctx)
            _tsf_ok("test.arch-lm", Dict{String,Any}("handle" => "sv_full.jld2", "lags" => 4), ctx)
            _tsf_ok("test.ljung-box-squared", Dict{String,Any}("handle" => "sv_full.jld2", "lags" => 6), ctx)
            _tsf_ok("estimate.timeseries.ccc", Dict{String,Any}("data" => "ret2.jld2"), ctx)
            _tsf_ok("estimate.timeseries.dcc", Dict{String,Any}("data" => "ret2.jld2", "correction" => "aielli", "max_iter" => 200), ctx)
            _tsf_ok("estimate.timeseries.bekk", Dict{String,Any}("data" => "ret2.jld2", "kind" => "scalar", "max_iter" => 200), ctx)

            # Markov-switching: univariate, with indep, with data_x, and MS-AR
            _tsf_ok("estimate.timeseries.ms", Dict{String,Any}("data" => ":gnp_hamilton", "dep" => "1", "k_regimes" => 2, "max_iter" => 100), ctx)
            _tsf_ok("estimate.timeseries.ms", Dict{String,Any}("data" => "yx2.jld2", "dep" => "y", "indep" => ["x"], "k_regimes" => 2, "max_iter" => 80), ctx)
            _tsf_ok("estimate.timeseries.ms", Dict{String,Any}("data" => "y1.jld2", "dep" => "y", "data_x" => "x1.jld2", "k_regimes" => 2, "max_iter" => 80), ctx)
            _tsf_ok("estimate.timeseries.ms-ar", Dict{String,Any}("data" => ":gnp_hamilton", "ar_order" => 1, "k_regimes" => 2, "max_iter" => 100), ctx)

            # Threshold regression: all input wiring paths + error branches
            _tsf_ok("estimate.timeseries.threshold", Dict{String,Any}("data" => "thr3.jld2", "dep" => "y", "indep" => ["x"], "threshold_col" => "q", "n_boot" => 25), ctx)
            _tsf_ok("estimate.timeseries.threshold", Dict{String,Any}("data" => "y1.jld2", "dep" => "y", "data_x" => "x1.jld2", "data_q" => "q1.jld2", "n_boot" => 25), ctx)
            _tsf_ok("estimate.timeseries.threshold", Dict{String,Any}("data" => "yx2.jld2", "dep" => "y", "data_q" => "q1.jld2", "n_boot" => 25), ctx)
            _tsf_ok("estimate.timeseries.threshold", Dict{String,Any}("data" => "thr3.jld2", "dep" => "y", "data_x" => "x1.jld2", "n_boot" => 25), ctx)
            _tsf_err("estimate.timeseries.threshold", Dict{String,Any}("data" => "y1.jld2", "dep" => "y"), ctx, "data/insufficient-columns")
            _tsf_err("estimate.timeseries.threshold", Dict{String,Any}("data" => "yx2.jld2", "dep" => "y", "include_intercept" => false), ctx, "data/insufficient-columns")

            # SETAR (int delay, range delay, auto delay, invalid delays) & STAR (self-exciting, transition_col, data_s)
            _tsf_ok("estimate.timeseries.setar", Dict{String,Any}("data" => "y1.jld2", "ar_order" => 1, "delay" => "1", "n_boot" => 25), ctx)
            _tsf_ok("estimate.timeseries.setar", Dict{String,Any}("data" => "y1.jld2", "ar_order" => 1, "delay" => "1:2", "n_boot" => 25), ctx)
            _tsf_ok("estimate.timeseries.setar", Dict{String,Any}("data" => "y1.jld2", "ar_order" => 1, "delay" => "auto", "n_boot" => 25), ctx)
            _tsf_err("estimate.timeseries.setar", Dict{String,Any}("data" => "y1.jld2", "delay" => "0"), ctx, "usage/invalid-type")
            _tsf_err("estimate.timeseries.setar", Dict{String,Any}("data" => "y1.jld2", "delay" => "3:1"), ctx, "usage/invalid-type")

            _tsf_ok("estimate.timeseries.star", Dict{String,Any}("data" => "y1.jld2", "ar_order" => 1, "type" => "lstr1", "n_gamma" => 5, "n_c" => 5, "max_iter" => 100), ctx)
            _tsf_ok("estimate.timeseries.star", Dict{String,Any}("data" => "yx2.jld2", "col" => "y", "transition_col" => "x", "type" => "estr", "n_gamma" => 5, "n_c" => 5, "max_iter" => 100), ctx)
            _tsf_ok("estimate.timeseries.star", Dict{String,Any}("data" => "y1.jld2", "data_s" => "x1.jld2", "type" => "lstr1", "n_gamma" => 5, "n_c" => 5, "max_iter" => 100), ctx)
        end
    end
end
