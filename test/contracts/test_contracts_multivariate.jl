# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using LinearAlgebra
using Statistics
using MacroEconometricModels
using Friedman

const _MEM = MacroEconometricModels

function _mv_write_csv(path::AbstractString, cols::NamedTuple)::Nothing
    open(path, "w") do io
        Friedman.write_csv_columns(io, cols)
    end
    return nothing
end

function _mv_exec_ok(
    op_id::String,
    params::Dict{String,Any},
    ctx::Friedman.ExecutionContext;
    save = nothing,
)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    @test env.status == "ok"
    @test env.op == op_id
    @test env.error === nothing
    raw_json = Friedman.render_output(env, ctx)
    parsed = assert_envelope_v2(raw_json)
    @test parsed["status"] == "ok"
    @test parsed["op"] == op_id
    return env, parsed
end

function _mv_lookup_long(
    tbl::AbstractDict,
    horizon_val::Int,
    var_name::String,
    shock_name::String,
)::Float64
    cols = tbl["columns"]
    hs = cols["horizon"]
    vs = cols["variable"]
    ss = cols["shock"]
    vals = cols["value"]
    for idx in eachindex(hs)
        if Int(hs[idx]) == horizon_val && String(vs[idx]) == var_name && String(ss[idx]) == shock_name
            return Float64(vals[idx])
        end
    end
    return NaN
end

@testset "Contracts & Mathematical Oracles: Multivariate Pillar & Generic Post-Estimation" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            cwd = dir,
            data_root = dir,
            seed = UInt64(5051),
            rng = Random.Xoshiro(5051),
        )

        # 1. Asymmetric 3-variable VAR(1) dataset to expose any variable/shock axis transposition
        rng_v = Random.Xoshiro(401)
        A_asym = [0.55 0.25 0.0; 0.05 0.40 0.20; 0.15 0.0 0.30]
        B0_asym = [1.0 0.0 0.0; 0.6 1.0 0.0; -0.3 0.5 1.0]
        sim_asym = _MEM.dgp_var(rng_v; A = A_asym, B0 = B0_asym, T = 120, burn = 50)
        ts_asym = _MEM.TimeSeriesData(
            sim_asym.Y;
            varnames = ["y1", "y2", "y3"],
            frequency = _MEM.Quarterly,
            desc = "Asymmetric 3-var micro-VAR(1)",
        )
        Friedman.save_handle(ts_asym, "ts_asym.jld2"; ctx = ctx)

        # 2. Non-Gaussian 3-variable VAR dataset for FastICA identification
        rng_ng = Random.Xoshiro(402)
        sim_ng = _MEM.dgp_nongaussian_var(rng_ng; A = A_asym, B0 = B0_asym, dist = :student_t, nu = 5.0, T = 140, burn = 40)
        ts_ng = _MEM.TimeSeriesData(sim_ng.Y; varnames = ["y1", "y2", "y3"], frequency = _MEM.Quarterly)
        Friedman.save_handle(ts_ng, "ts_ng.jld2"; ctx = ctx)

        # 3. Cointegrated 3-variable I(1) dataset for VECM and rank selection
        rng_c = Random.Xoshiro(403)
        n_c = 130
        w1 = cumsum(randn(rng_c, n_c))
        w2 = cumsum(randn(rng_c, n_c))
        Y_coint = hcat(
            w1 .+ 0.25 .* randn(rng_c, n_c),
            0.5 .* w1 .+ w2 .+ 0.25 .* randn(rng_c, n_c),
            2.0 .* w1 .- w2 .+ 0.25 .* randn(rng_c, n_c),
        )
        ts_coint = _MEM.TimeSeriesData(Y_coint; varnames = ["c1", "c2", "c3"], frequency = _MEM.Quarterly)
        Friedman.save_handle(ts_coint, "ts_coint.jld2"; ctx = ctx)

        # 4. 6-variable, 2-factor synthetic panel for factors, dynamic-factors, FAVAR, select.factors
        rng_f = Random.Xoshiro(404)
        n_f = 90
        F_lat = zeros(Float64, n_f, 2)
        for t in 2:n_f
            F_lat[t, 1] = 0.65 * F_lat[t - 1, 1] + randn(rng_f)
            F_lat[t, 2] = 0.45 * F_lat[t - 1, 2] + 0.2 * F_lat[t - 1, 1] + randn(rng_f)
        end
        Lam = [1.0 0.1; 0.9 0.2; 0.8 -0.1; 0.1 1.0; -0.2 0.9; 0.3 0.8]
        X_fac = F_lat * Lam' .+ 0.35 .* randn(rng_f, n_f, 6)
        ts_fac = _MEM.TimeSeriesData(
            X_fac;
            varnames = ["x1", "x2", "x3", "x4", "x5", "x6"],
            frequency = _MEM.Quarterly,
        )
        Friedman.save_handle(ts_fac, "ts_fac.jld2"; ctx = ctx)

        # 5. Mixed-frequency 4-series panel (3 monthly + 1 quarterly with NaN in non-quarter-end months)
        rng_nc = Random.Xoshiro(405)
        n_nc = 48
        f_m = zeros(Float64, n_nc)
        for t in 2:n_nc
            f_m[t] = 0.7 * f_m[t - 1] + randn(rng_nc)
        end
        Y_nc = Matrix{Float64}(undef, n_nc, 4)
        Y_nc[:, 1] = 1.0 .* f_m .+ 0.3 .* randn(rng_nc, n_nc)
        Y_nc[:, 2] = 0.8 .* f_m .+ 0.3 .* randn(rng_nc, n_nc)
        Y_nc[:, 3] = 0.6 .* f_m .+ 0.3 .* randn(rng_nc, n_nc)
        for t in 1:n_nc
            if t % 3 == 0 && t >= 5
                mm = (f_m[t] + 2.0 * f_m[t - 1] + 3.0 * f_m[t - 2] + 2.0 * f_m[t - 3] + f_m[t - 4]) / 9.0
                Y_nc[t, 4] = 1.1 * mm + 0.2 * randn(rng_nc)
            elseif t % 3 == 0
                Y_nc[t, 4] = 1.1 * f_m[t] + 0.2 * randn(rng_nc)
            else
                Y_nc[t, 4] = NaN
            end
        end
        ts_nc = _MEM.TimeSeriesData(Y_nc; varnames = ["m1", "m2", "m3", "q1"], frequency = _MEM.Monthly)
        Friedman.save_handle(ts_nc, "ts_nc.jld2"; ctx = ctx)

        @testset "Multivariate estimators, selectors, and structural identifiers" begin
            # VAR(1) on asymmetric DGP & VAR(1) on non-Gaussian DGP
            _mv_exec_ok(
                "estimate.multivariate.var",
                Dict{String,Any}("data" => "ts_asym.jld2", "lags" => 1),
                ctx;
                save = "var_asym.jld2",
            )
            var_asym = Friedman.load_handle("var_asym.jld2"; ctx = ctx, cache = nothing)
            @test var_asym isa _MEM.VARModel

            _mv_exec_ok(
                "estimate.multivariate.var",
                Dict{String,Any}("data" => "ts_ng.jld2", "lags" => 1),
                ctx;
                save = "var_ng.jld2",
            )

            # BVAR(2) posterior
            _mv_exec_ok(
                "estimate.multivariate.bvar",
                Dict{String,Any}(
                    "data" => "ts_asym.jld2",
                    "lags" => 2,
                    "n_draws" => 60,
                    "burnin" => 20,
                    "prior" => "diffuse",
                ),
                ctx;
                save = "bvar.jld2",
            )
            bvar_obj = Friedman.load_handle("bvar.jld2"; ctx = ctx, cache = nothing)
            @test bvar_obj isa _MEM.BVARPosterior

            # VECM
            _mv_exec_ok(
                "estimate.multivariate.vecm",
                Dict{String,Any}("data" => "ts_coint.jld2", "lags" => 2, "rank" => "1"),
                ctx;
                save = "vecm.jld2",
            )
            @test Friedman.load_handle("vecm.jld2"; ctx = ctx, cache = nothing) isa _MEM.VECMModel

            # Local Projections
            _mv_exec_ok(
                "estimate.multivariate.lp",
                Dict{String,Any}("data" => "ts_asym.jld2", "shock" => "y1", "horizons" => 6, "lags" => 2),
                ctx;
                save = "lp.jld2",
            )
            @test Friedman.load_handle("lp.jld2"; ctx = ctx, cache = nothing) isa _MEM.LPModel

            # Factors, Dynamic Factors, FAVAR, Nowcast DFM
            _mv_exec_ok(
                "estimate.multivariate.factors",
                Dict{String,Any}("data" => "ts_fac.jld2", "factors" => 2),
                ctx;
                save = "factors.jld2",
            )
            @test Friedman.load_handle("factors.jld2"; ctx = ctx, cache = nothing) isa _MEM.FactorModel

            _mv_exec_ok(
                "estimate.multivariate.dynamic-factors",
                Dict{String,Any}("data" => "ts_fac.jld2", "factors" => 2, "lags" => 1, "method" => "two_step"),
                ctx;
                save = "dfm.jld2",
            )
            @test Friedman.load_handle("dfm.jld2"; ctx = ctx, cache = nothing) isa _MEM.DynamicFactorModel

            _mv_exec_ok(
                "estimate.multivariate.favar",
                Dict{String,Any}(
                    "data" => "ts_fac.jld2",
                    "key_vars" => ["x6"],
                    "factors" => 2,
                    "lags" => 1,
                    "method" => "two_step",
                ),
                ctx;
                save = "favar.jld2",
            )
            @test Friedman.load_handle("favar.jld2"; ctx = ctx, cache = nothing) isa _MEM.FAVARModel

            _mv_exec_ok(
                "estimate.multivariate.nowcast-dfm",
                Dict{String,Any}(
                    "data" => "ts_nc.jld2",
                    "n_monthly" => 3,
                    "n_quarterly" => 1,
                    "factors" => 1,
                    "lags" => 1,
                    "max_iter" => 30,
                ),
                ctx;
                save = "nc_dfm.jld2",
            )
            @test Friedman.load_handle("nc_dfm.jld2"; ctx = ctx, cache = nothing) isa _MEM.NowcastDFM

            # Selection ops: select.lag-order, select.vecm-rank, select.factors
            _, env_lag = _mv_exec_ok(
                "select.lag-order",
                Dict{String,Any}("data" => "ts_asym.jld2", "max_lags" => 4, "criterion" => "bic"),
                ctx,
            )
            @test Int(env_lag["tables"][1]["columns"]["optimal_lags"][1]) >= 1

            _, env_rk = _mv_exec_ok(
                "select.vecm-rank",
                Dict{String,Any}("data" => "ts_coint.jld2", "lags" => 2, "criterion" => "trace"),
                ctx,
            )
            @test Int(env_rk["tables"][1]["columns"]["rank"][1]) >= 1

            _mv_exec_ok(
                "select.factors",
                Dict{String,Any}("data" => "ts_fac.jld2", "max_factors" => 4, "method" => "bai_ng"),
                ctx,
            )

            # Structural identifiers: cholesky, long-run, sign, fastica
            _mv_exec_ok("identify.cholesky", Dict{String,Any}("handle" => "var_asym.jld2"), ctx)
            _mv_exec_ok("identify.long-run", Dict{String,Any}("handle" => "var_asym.jld2"), ctx)
            _mv_exec_ok(
                "identify.sign",
                Dict{String,Any}(
                    "handle" => "var_asym.jld2",
                    "restrictions" => [
                        Dict{String,Any}("variable" => "y1", "shock" => 1, "sign" => "positive", "horizon" => 0),
                    ],
                    "horizons" => 6,
                    "max_draws" => 200,
                    "store_all" => true,
                ),
                ctx;
                save = "sign_id.jld2",
            )
            @test Friedman.load_handle("sign_id.jld2"; ctx = ctx, cache = nothing) isa _MEM.SignIdentifiedSet

            _mv_exec_ok(
                "identify.fastica",
                Dict{String,Any}("handle" => "var_ng.jld2", "max_iter" => 200),
                ctx;
                save = "ica_id.jld2",
            )
            @test Friedman.load_handle("ica_id.jld2"; ctx = ctx, cache = nothing) isa _MEM.ICASVARResult
        end

        @testset "Closed-form true_var_irf, true_var_fevd, true_var_hd axis-ordering oracles" begin
            var_asym = Friedman.load_handle("var_asym.jld2"; ctx = ctx, cache = nothing)
            n = 3
            H = 8
            A1_est = _MEM.extract_ar_coefficients(var_asym.B, n, var_asym.p)
            L_est = Matrix{Float64}(cholesky(Symmetric(var_asym.Sigma)).L)

            # 1. IRF contract & exact true_var_irf axis-ordering oracle
            _, env_irf = _mv_exec_ok(
                "irf",
                Dict{String,Any}("handle" => "var_asym.jld2", "horizons" => H, "method" => "cholesky"),
                ctx;
                save = "irf_var.jld2",
            )
            irf_obj = Friedman.load_handle("irf_var.jld2"; ctx = ctx, cache = nothing)
            @test irf_obj isa _MEM.ImpulseResponse
            ref_irf = _MEM.true_var_irf(A1_est, L_est, H - 1)
            @test size(irf_obj.values) == (H, n, n)
            @test maximum(abs.(irf_obj.values .- ref_irf)) < 1e-10
            # Verify asymmetry (so a variable/shock transpose would fail loudly)
            @test abs(ref_irf[2, 1, 2] - ref_irf[2, 2, 1]) > 1e-3
            # Verify wire JSON table never transposes (horizon, variable, shock)
            irf_tbl = env_irf["tables"][1]
            for h_idx in 1:H, v in 1:n, s in 1:n
                wire_val = _mv_lookup_long(irf_tbl, h_idx - 1, irf_obj.variables[v], irf_obj.shocks[s])
                @test isapprox(wire_val, ref_irf[h_idx, v, s]; atol = 1e-10)
            end

            # 2. FEVD standard & generalized contracts + exact true_var_fevd axis-ordering oracle
            _, env_fevd = _mv_exec_ok(
                "fevd",
                Dict{String,Any}("handle" => "var_asym.jld2", "horizons" => H, "method" => "cholesky"),
                ctx;
                save = "fevd_var.jld2",
            )
            fevd_obj = Friedman.load_handle("fevd_var.jld2"; ctx = ctx, cache = nothing)
            @test fevd_obj isa _MEM.FEVD
            ref_fevd = _MEM.true_var_fevd(A1_est, L_est, H - 1)
            @test size(fevd_obj.proportions) == (n, n, H)
            fevd_tbl = env_fevd["tables"][1]
            for h_idx in 1:H, v in 1:n
                @test isapprox(sum(fevd_obj.proportions[v, :, h_idx]), 1.0; atol = 1e-10)
                for s in 1:n
                    @test isapprox(fevd_obj.proportions[v, s, h_idx], ref_fevd[h_idx, v, s]; atol = 1e-10)
                    wire_val = _mv_lookup_long(fevd_tbl, h_idx, fevd_obj.variables[v], fevd_obj.shocks[s])
                    @test isapprox(wire_val, ref_fevd[h_idx, v, s]; atol = 1e-10)
                end
            end

            # Pesaran-Shin generalized FEVD
            _mv_exec_ok(
                "fevd",
                Dict{String,Any}("handle" => "var_asym.jld2", "horizons" => H, "generalized" => true, "normalize" => "true"),
                ctx;
                save = "gfevd_var.jld2",
            )
            gfevd_obj = Friedman.load_handle("gfevd_var.jld2"; ctx = ctx, cache = nothing)
            @test gfevd_obj isa _MEM.FEVD
            for h_idx in 1:H, v in 1:n
                @test isapprox(sum(gfevd_obj.proportions[v, :, h_idx]), 1.0; atol = 1e-10)
            end

            # 3. Historical decomposition + exact true_var_hd & accounting identity oracles
            _mv_exec_ok(
                "hd",
                Dict{String,Any}("handle" => "var_asym.jld2", "method" => "cholesky"),
                ctx;
                save = "hd_var.jld2",
            )
            hd_obj = Friedman.load_handle("hd_var.jld2"; ctx = ctx, cache = nothing)
            @test hd_obj isa _MEM.HistoricalDecomposition
            ref_hd = _MEM.true_var_hd(A1_est, L_est, hd_obj.shocks)
            @test size(hd_obj.contributions) == size(ref_hd)
            @test maximum(abs.(hd_obj.contributions .- ref_hd)) < 1e-10
            recon = dropdims(sum(hd_obj.contributions; dims = 3); dims = 3) .+ hd_obj.initial_conditions
            @test maximum(abs.(recon .- hd_obj.actual)) < 1e-10
        end

        @testset "BVARPosterior central=:median vs central=:mean oracle" begin
            bvar_obj = Friedman.load_handle("bvar.jld2"; ctx = ctx, cache = nothing)
            H_b = 8

            # BVAR IRF: central="median" vs central="mean"
            _mv_exec_ok(
                "irf",
                Dict{String,Any}("handle" => "bvar.jld2", "horizons" => H_b, "central" => "median"),
                ctx;
                save = "bvar_irf_med.jld2",
            )
            _mv_exec_ok(
                "irf",
                Dict{String,Any}("handle" => "bvar.jld2", "horizons" => H_b, "central" => "mean"),
                ctx;
                save = "bvar_irf_mean.jld2",
            )
            irf_med = Friedman.load_handle("bvar_irf_med.jld2"; ctx = ctx, cache = nothing)
            irf_mean = Friedman.load_handle("bvar_irf_mean.jld2"; ctx = ctx, cache = nothing)
            @test irf_med isa _MEM.BayesianImpulseResponse
            @test irf_mean isa _MEM.BayesianImpulseResponse

            # Numerically distinct and exact 1e-10 parity with direct MEM.irf(bvar, H; central=...)
            @test maximum(abs.(irf_med.point_estimate .- irf_mean.point_estimate)) > 1e-6
            ref_irf_med = _MEM.irf(bvar_obj, H_b; central = :median)
            ref_irf_mean = _MEM.irf(bvar_obj, H_b; central = :mean)
            @test maximum(abs.(irf_med.point_estimate .- ref_irf_med.point_estimate)) < 1e-10
            @test maximum(abs.(irf_mean.point_estimate .- ref_irf_mean.point_estimate)) < 1e-10

            # BVAR FEVD: central="median" vs central="mean"
            _mv_exec_ok(
                "fevd",
                Dict{String,Any}("handle" => "bvar.jld2", "horizons" => H_b, "central" => "median"),
                ctx;
                save = "bvar_fevd_med.jld2",
            )
            _mv_exec_ok(
                "fevd",
                Dict{String,Any}("handle" => "bvar.jld2", "horizons" => H_b, "central" => "mean"),
                ctx;
                save = "bvar_fevd_mean.jld2",
            )
            fevd_med = Friedman.load_handle("bvar_fevd_med.jld2"; ctx = ctx, cache = nothing)
            fevd_mean = Friedman.load_handle("bvar_fevd_mean.jld2"; ctx = ctx, cache = nothing)
            @test fevd_med isa _MEM.BayesianFEVD
            @test fevd_mean isa _MEM.BayesianFEVD
            @test maximum(abs.(fevd_med.point_estimate .- fevd_mean.point_estimate)) > 1e-6
            ref_fevd_med = _MEM.fevd(bvar_obj, H_b; central = :median)
            ref_fevd_mean = _MEM.fevd(bvar_obj, H_b; central = :mean)
            @test maximum(abs.(fevd_med.point_estimate .- ref_fevd_med.point_estimate)) < 1e-10
            @test maximum(abs.(fevd_mean.point_estimate .- ref_fevd_mean.point_estimate)) < 1e-10
        end

        @testset "Generic forecast, nowcast, predict, residuals, report parity, and SVG/PNG plots" begin
            # forecast.run
            _mv_exec_ok(
                "forecast.run",
                Dict{String,Any}("handle" => "var_asym.jld2", "horizons" => 6),
                ctx;
                save = "fc_var.jld2",
            )
            @test Friedman.load_handle("fc_var.jld2"; ctx = ctx, cache = nothing) isa _MEM.VARForecast

            # forecast.evaluate
            rng_ev = Random.Xoshiro(406)
            act = randn(rng_ev, 40)
            fc1 = act .+ 0.2 .* randn(rng_ev, 40)
            fc2 = act .+ 0.8 .* randn(rng_ev, 40)
            _mv_write_csv(joinpath(dir, "fc_eval.csv"), (actual = act, m1 = fc1, m2 = fc2))
            _mv_exec_ok(
                "forecast.evaluate",
                Dict{String,Any}(
                    "actual" => "fc_eval.csv",
                    "actual_col" => "actual",
                    "forecasts" => "fc_eval.csv",
                    "forecast_cols" => ["m1", "m2"],
                    "model_names" => ["m1", "m2"],
                ),
                ctx,
            )

            # nowcast.run
            _mv_exec_ok("nowcast.run", Dict{String,Any}("handle" => "nc_dfm.jld2"), ctx; save = "nc_res.jld2")
            @test Friedman.load_handle("nc_res.jld2"; ctx = ctx, cache = nothing) isa _MEM.NowcastResult

            # predict & residuals + fitted + residuals == actual identity
            _, env_pred = _mv_exec_ok("predict", Dict{String,Any}("handle" => "var_asym.jld2", "fitted" => true), ctx)
            _, env_res = _mv_exec_ok("residuals", Dict{String,Any}("handle" => "var_asym.jld2"), ctx)
            var_asym = Friedman.load_handle("var_asym.jld2"; ctx = ctx, cache = nothing)
            pred_c1 = Float64.(env_pred["tables"][1]["columns"]["col_1"])
            res_c1 = Float64.(env_res["tables"][1]["columns"]["col_1"])
            @test maximum(abs.(pred_c1 .+ res_c1 .- var_asym.Y[(var_asym.p + 1):end, 1])) < 1e-10

            # End-to-end CLI dispatch for generic post-estimation
            code_irf, out_irf = Friedman.dispatch(
                ["irf", "--handle", "bvar.jld2", "--horizons", "6", "--central", "median"];
                ctx = ctx,
            )
            @test code_irf == 0
            @test assert_envelope_v2(out_irf)["op"] == "irf"

            # Report parity & headless SVG/PNG plot export on VAR, IRF, and FEVD handles
            irf_obj = Friedman.load_handle("irf_var.jld2"; ctx = ctx, cache = nothing)
            fevd_obj = Friedman.load_handle("fevd_var.jld2"; ctx = ctx, cache = nothing)

            for (fname, target) in (("var_asym.jld2", var_asym), ("irf_var.jld2", irf_obj), ("fevd_var.jld2", fevd_obj))
                code_r, rep_txt = Friedman.dispatch(["report", "--handle", fname, "--format", "text"]; ctx = ctx)
                @test code_r == 0
                assert_report_parity(target, rep_txt; backend = :text)
            end

            assert_plot_export(var_asym, dir; formats = (:svg, :png))
            assert_plot_export(irf_obj, dir; formats = (:svg, :png))
            assert_plot_export(fevd_obj, dir; formats = (:svg, :png))

            # Pure JLD2 v2 round-trip verification
            @test assert_jld2_roundtrip(irf_obj, dir) isa _MEM.ImpulseResponse
            @test assert_jld2_roundtrip(fevd_obj, dir) isa _MEM.FEVD
        end
    end
end
