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

const _MVIP_MEM = MacroEconometricModels

function _mvip_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save::Union{Nothing,String} = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    env.status != "ok" && @warn "MVIP op failed" op_id params err = env.error
    @test env.status == "ok"
    return env
end

function _mvip_err(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext, expected_code::String)
    env = Friedman.execute_op(op_id, params, ctx)
    @test env.status == "error"
    env.error !== nothing && @test env.error.code == expected_code
    return env
end

@testset "Wave 5B: Multivariate Identification (28 ops) & Post-Estimation (12 ops) Full Contracts" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(; request_id = "mvip", cwd = dir, data_root = dir, seed = UInt64(20260421), format = :json)
        rng = Random.Xoshiro(20260421)

        # Well-conditioned 2-var non-Gaussian VAR + heteroskedastic VAR + BVAR + VECM + PVAR + NowcastDFM
        ng_sim = _MVIP_MEM.dgp_nongaussian_var(rng; T = 120, burn = 20)
        Y2 = Matrix{Float64}(ng_sim.Y[:, 1:2])
        ts2 = _MVIP_MEM.TimeSeriesData(Y2; varnames = ["y1", "y2"])
        Friedman.save_handle(ts2, "ng2.jld2"; ctx = ctx)

        v2 = _MVIP_MEM.estimate_var(ts2, 1)
        Friedman.save_handle(v2, "var2.jld2"; ctx = ctx)
        bv2 = _MVIP_MEM.estimate_bvar(ts2, 1; n_draws = 30, rng = rng)
        Friedman.save_handle(bv2, "bvar2.jld2"; ctx = ctx)

        vecm2 = _MVIP_MEM.estimate_vecm(_MVIP_MEM.load_example(:denmark), 2; rank = 1)
        Friedman.save_handle(vecm2, "vecm.jld2"; ctx = ctx)

        # Proxy instrument aligned with residual 1, plus transition & regime indicators
        U2 = _MVIP_MEM.residuals(v2)
        T_u = size(U2, 1)
        z_proxy = U2[:, 1] .+ 0.3 .* randn(rng, T_u)
        Friedman.save_handle(_MVIP_MEM.TimeSeriesData(reshape(z_proxy, :, 1); varnames = ["z1"]), "proxy1.jld2"; ctx = ctx)
        trans_v = Float64[t / T_u for t in 1:T_u]
        reg_v = Float64[t <= div(T_u, 2) ? 1.0 : 2.0 for t in 1:T_u]
        Friedman.save_handle(_MVIP_MEM.TimeSeriesData(reshape(trans_v, :, 1); varnames = ["tr"]), "trans1.jld2"; ctx = ctx)
        Friedman.save_handle(_MVIP_MEM.TimeSeriesData(reshape(reg_v, :, 1); varnames = ["reg"]), "reg1.jld2"; ctx = ctx)

        @testset "1. Helper Parsing & All 28 identify.* Operations" begin
            # Direct restriction parser coverage across all 13 restriction types & error branches
            rest_all = Dict{String,Any}(
                "zeros" => Any[
                    Dict("type" => "zero", "variable" => "y1", "shock" => 2, "horizon" => 0),
                    Dict("type" => "long_run_zero", "variable" => 1, "shock" => 2),
                    Dict("type" => "a0_zero", "variable" => "y1", "shock" => 2),
                    Dict("type" => "aplus_zero", "variable" => "y1", "shock" => 2, "lag" => 1),
                ],
                "signs" => Any[
                    Dict("type" => "sign", "variable" => "y1", "shock" => 1, "sign" => "+", "horizons" => "0:1"),
                    Dict("type" => "a0_sign", "variable" => "y1", "shock" => 1, "sign" => "positive"),
                    Dict("type" => "aplus_sign", "variable" => "y1", "shock" => 1, "sign" => "-", "lag" => 1),
                    Dict("type" => "cumulative", "variable" => "y1", "shock" => 1, "sign" => 1, "horizons" => [0, 2]),
                ],
                "bounds" => Any[
                    Dict("type" => "magnitude_bound", "variable" => "y1", "shock" => 1, "horizon" => 0, "lower" => -5.0, "upper" => 5.0),
                    Dict("numerator" => "y2", "denominator" => "y1", "shock" => 1, "horizon" => 0, "lower" => -5.0, "upper" => 5.0),
                    Dict("type" => "fevd_share", "variable" => "y1", "shock" => 1, "horizon" => 0, "lower" => 0.0, "upper" => 1.0),
                ],
                "narrative" => Any[
                    Dict("dates" => [5], "shock" => 1, "sign" => "positive"),
                    Dict("variable" => "y1", "shock" => 1, "window" => "5:6", "kind" => "most_important"),
                ],
            )
            parsed_r = Friedman._mvi_parse_restrictions(rest_all, 2, ["y1", "y2"])
            @test length(parsed_r.zeros) == 4
            @test length(parsed_r.signs) >= 8
            @test_throws Friedman.FrdcError Friedman._mvi_parse_restrictions([Dict("type" => "bogus")], 2, ["y1", "y2"])
            @test_throws Friedman.FrdcError Friedman._mvi_parse_sign("neutral", "sign")
            @test_throws Friedman.FrdcError Friedman._mvi_parse_range("1:2:3", "horizons")
            @test_throws Friedman.FrdcError Friedman._mvi_parse_nan_matrix([[1.0, 2.0], [3.0]], "M")

            # Classical / Set / Proxy / Max-Share / SVEC identification
            _mvip_ok("identify.cholesky", Dict{String,Any}("handle" => "var2.jld2"), ctx)
            _mvip_ok("identify.long-run", Dict{String,Any}("handle" => "var2.jld2"), ctx)
            _mvip_err("identify.cholesky", Dict{String,Any}("handle" => "ng2.jld2"), ctx, "spec/wrong-handle-type")

            sign_spec = [Dict("variable" => "y1", "shock" => 1, "sign" => "positive", "horizons" => "0:1")]
            _mvip_ok("identify.sign", Dict{String,Any}("handle" => "var2.jld2", "restrictions" => sign_spec, "horizons" => 4, "max_draws" => 200, "store_all" => false), ctx)
            _mvip_ok("identify.sign", Dict{String,Any}("handle" => "var2.jld2", "restrictions" => sign_spec, "horizons" => 4, "max_draws" => 100, "store_all" => true), ctx)

            narr_spec = [
                Dict("type" => "sign", "variable" => "y1", "shock" => 1, "sign" => "positive", "horizon" => 0),
                Dict("type" => "narrative_shock", "shock" => 1, "dates" => [10], "sign" => "positive"),
            ]
            _mvip_ok("identify.narrative", Dict{String,Any}("handle" => "var2.jld2", "restrictions" => narr_spec, "horizons" => 4, "n_draws" => 15, "n_rotations" => 80, "n_narrative_sims" => 20), ctx)
            _mvip_ok("identify.uhlig", Dict{String,Any}("handle" => "var2.jld2", "restrictions" => sign_spec, "horizons" => 4, "n_starts" => 1, "n_refine" => 1, "max_iter_coarse" => 20, "max_iter_fine" => 20), ctx)
            _mvip_ok("identify.arias", Dict{String,Any}("handle" => "var2.jld2", "restrictions" => sign_spec, "horizons" => 4, "n_draws" => 20, "n_rotations" => 80), ctx; save = "arias.jld2")
            _mvip_ok("identify.arias-bayesian", Dict{String,Any}("handle" => "bvar2.jld2", "restrictions" => sign_spec, "horizons" => 4, "n_rotations" => 30), ctx)
            _mvip_ok("identify.robust-bayes", Dict{String,Any}("handle" => "bvar2.jld2", "restrictions" => sign_spec, "horizons" => 4, "n_draws" => 10, "n_rotations" => 25), ctx)

            _mvip_ok("identify.proxy", Dict{String,Any}("handle" => "var2.jld2", "instruments" => "proxy1.jld2"), ctx; save = "proxy_id.jld2")
            _mvip_ok("identify.proxy", Dict{String,Any}("handle" => "var2.jld2", "instruments" => "proxy1.jld2", "normalize_value" => 2.5), ctx; save = "proxy_id_scaled.jld2")
            pid1 = Friedman.load_handle("proxy_id.jld2"; ctx = ctx, cache = nothing)
            pid2 = Friedman.load_handle("proxy_id_scaled.jld2"; ctx = ctx, cache = nothing)
            @test isapprox(pid2.B0[1, 1], 2.5 * pid1.B0[1, 1]; rtol = 1e-8)
            _mvip_ok("identify.max-share", Dict{String,Any}("handle" => "var2.jld2", "target" => "y1", "horizons" => [1, 2, 3, 4]), ctx)
            _mvip_ok("identify.max-share", Dict{String,Any}("handle" => "var2.jld2", "target" => "1", "band" => [0.2, 1.0]), ctx)
            _mvip_err("identify.max-share", Dict{String,Any}("handle" => "var2.jld2", "band" => [0.2]), ctx, "usage/invalid-type")
            _mvip_ok("identify.svec", Dict{String,Any}("handle" => "vecm.jld2", "n_starts" => 1, "max_iter" => 40), ctx)

            # Statistical / Non-Gaussian ICA & ML identification (fast caps)
            _mvip_ok("identify.fastica", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 50), ctx; save = "ica.jld2")
            _mvip_ok("identify.jade", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 50), ctx)
            _mvip_ok("identify.sobi", Dict{String,Any}("handle" => "var2.jld2", "max_lag" => 3, "max_iter" => 50), ctx)
            _mvip_ok("identify.dcov", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 30), ctx)
            _mvip_ok("identify.hsic", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 30), ctx; save = "hsic_auto.jld2")
            @test all(isfinite, Friedman.load_handle("hsic_auto.jld2"; ctx = ctx, cache = nothing).B0)
            _mvip_ok("identify.hsic", Dict{String,Any}("handle" => "var2.jld2", "sigma" => 0.8, "max_iter" => 30), ctx)
            _mvip_ok("identify.cvm", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 30, "n_starts" => 1), ctx)
            _mvip_ok("identify.pml", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 40, "n_starts" => 1), ctx)
            _mvip_ok("identify.student-t", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 40, "n_starts" => 1), ctx)
            _mvip_ok("identify.mixture-normal", Dict{String,Any}("handle" => "var2.jld2", "n_components" => 2, "max_iter" => 30, "n_starts" => 1), ctx)
            _mvip_ok("identify.skew-normal", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 40, "n_starts" => 1), ctx)
            _mvip_ok("identify.nongaussian-ml", Dict{String,Any}("handle" => "var2.jld2", "distribution" => "student_t", "max_iter" => 40, "n_starts" => 1), ctx)

            # Heteroskedasticity & GMM moments identification
            _mvip_ok("identify.garch", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 40), ctx)
            _mvip_ok("identify.markov-switching", Dict{String,Any}("handle" => "var2.jld2", "n_regimes" => 2, "max_iter" => 30, "n_starts" => 1), ctx)
            _mvip_ok("identify.smooth-transition", Dict{String,Any}("handle" => "var2.jld2", "transition" => "trans1.jld2", "max_iter" => 40), ctx)
            _mvip_ok("identify.external-volatility", Dict{String,Any}("handle" => "var2.jld2", "regime_indicator" => "reg1.jld2"), ctx)
            _mvip_ok("identify.lewis-tvv", Dict{String,Any}("handle" => "var2.jld2", "n_lags" => 2, "max_iter" => 30, "n_starts" => 1), ctx)
            _mvip_ok("identify.gmm-moments", Dict{String,Any}("handle" => "var2.jld2", "max_iter" => 30, "n_starts" => 1), ctx)
        end

        @testset "2. Post-Estimation Operations (IRF, FEVD, HD, Forecast, GAR, Nowcast, Predict, Residuals)" begin
            # IRF: cumulative, extra, PVAR orth/girf, unsupported --no-orth error, unsupported model error
            _mvip_ok("irf", Dict{String,Any}("handle" => "var2.jld2", "horizons" => 6, "cumulative" => true, "extra" => Dict("method" => ":cholesky")), ctx)
            _mvip_err("irf", Dict{String,Any}("handle" => "var2.jld2", "orth" => false), ctx, "usage/unsupported-option")
            _mvip_err("irf", Dict{String,Any}("handle" => "ng2.jld2"), ctx, "spec/unsupported-model")

            # PVAR --no-orth -> :girf
            _mvip_ok("data.simulate", Dict{String,Any}("dgp" => "panel_var", "n_obs" => 12, "n_units" => 8, "burn" => 5), ctx; save = "pvd.jld2")
            _mvip_ok("estimate.multivariate.pvar-feols", Dict{String,Any}("data" => "pvd.jld2", "lags" => 1), ctx; save = "pvar.jld2")
            _mvip_ok("irf", Dict{String,Any}("handle" => "pvar.jld2", "horizons" => 4, "orth" => false), ctx)

            # FEVD: generalized (true/false/invalid normalize), identified
            _mvip_ok("fevd", Dict{String,Any}("handle" => "var2.jld2", "horizons" => 6, "generalized" => true, "normalize" => "true"), ctx)
            _mvip_err("fevd", Dict{String,Any}("handle" => "var2.jld2", "horizons" => 6, "generalized" => true, "normalize" => "maybe"), ctx, "usage/invalid-choice")
            _mvip_ok("fevd", Dict{String,Any}("handle" => "var2.jld2", "horizons" => 6, "method" => "cholesky"), ctx)

            # HD: with method, with conf_level, invalid conf_level
            _mvip_ok("hd", Dict{String,Any}("handle" => "var2.jld2", "method" => "cholesky"), ctx)
            _mvip_ok("hd", Dict{String,Any}("handle" => "bvar2.jld2", "conf_level" => 0.68), ctx)
            _mvip_err("hd", Dict{String,Any}("handle" => "var2.jld2", "conf_level" => 1.5), ctx, "usage/out-of-range")

            # forecast.run, forecast.conditional, forecast.evaluate, forecast.combine, forecast.gar
            _mvip_ok("forecast.run", Dict{String,Any}("handle" => "var2.jld2", "horizons" => 4), ctx; save = "fc2.jld2")
            _mvip_ok("forecast.conditional", Dict{String,Any}(
                "handle" => "var2.jld2", "horizons" => 4,
                "conditions" => [Dict("variable" => "y1", "horizon" => 1, "value" => 0.5, "sd" => 0.0)],
            ), ctx)
            _mvip_err("forecast.conditional", Dict{String,Any}("handle" => "var2.jld2", "conditions" => Any[]), ctx, "usage/invalid-type")
            _mvip_err("forecast.conditional", Dict{String,Any}("handle" => "var2.jld2", "conditions" => [Dict("variable" => "y1")]), ctx, "usage/missing-required")

            act_v = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0]
            f_mat = [[1.1, 0.9], [1.9, 2.2], [3.1, 2.8], [4.2, 3.9], [4.9, 5.1], [6.1, 5.8], [7.2, 6.9], [7.9, 8.2]]
            Friedman.save_handle(_MVIP_MEM.TimeSeriesData(reshape(act_v, :, 1); varnames = ["a"]), "act.jld2"; ctx = ctx)
            Friedman.save_handle(_MVIP_MEM.TimeSeriesData(Float64[f_mat[i][j] for i in 1:8, j in 1:2]; varnames = ["f1", "f2"]), "fcs.jld2"; ctx = ctx)
            _mvip_ok("forecast.evaluate", Dict{String,Any}("actual" => "act.jld2", "forecasts" => "fcs.jld2", "insample" => "act.jld2", "model_names" => ["M1", "M2"]), ctx)
            _mvip_ok("forecast.combine", Dict{String,Any}("actual" => "act.jld2", "forecasts" => "fcs.jld2", "method" => "equal", "model_names" => ["M1", "M2"]), ctx)

            # Growth-at-Risk on 6-var factor dataset
            fac_sim = _MVIP_MEM.dgp_dynamic_factors(rng; N = 4, r = 1, p = 1, T = 60, burn = 10)
            Friedman.save_handle(_MVIP_MEM.TimeSeriesData(Matrix{Float64}(fac_sim.X); varnames = ["g1", "g2", "g3", "g4"]), "gar_d.jld2"; ctx = ctx)
            _mvip_ok("forecast.gar", Dict{String,Any}("handle" => "gar_d.jld2", "target" => "g1", "horizons" => 2, "factors" => 1, "taus" => [0.05, 0.25, 0.75, 0.95], "lags" => 1), ctx)

            # nowcast.run & nowcast.news
            mf_sim = _MVIP_MEM.dgp_mixed_frequency_panel(rng; nM = 2, nQ = 1, r = 1, T = 36, burn = 10)
            Y_old = Matrix{Float64}(mf_sim.Y)
            Y_new = copy(Y_old)
            Y_old[end, 1] = NaN
            Y_new[end, 1] = Y_old[end - 1, 1] + 0.5
            Friedman.save_handle(_MVIP_MEM.TimeSeriesData(Y_old; varnames = ["m1", "m2", "q1"], frequency = _MVIP_MEM.Monthly), "nc_old.jld2"; ctx = ctx)
            Friedman.save_handle(_MVIP_MEM.TimeSeriesData(Y_new; varnames = ["m1", "m2", "q1"], frequency = _MVIP_MEM.Monthly), "nc_new.jld2"; ctx = ctx)
            _mvip_ok("estimate.multivariate.nowcast-dfm", Dict{String,Any}("data" => "nc_old.jld2", "n_monthly" => 2, "n_quarterly" => 1, "factors" => 1, "lags" => 1, "max_iter" => 15), ctx; save = "ncdfm.jld2")
            _mvip_ok("nowcast.run", Dict{String,Any}("handle" => "ncdfm.jld2"), ctx)
            _mvip_ok("nowcast.news", Dict{String,Any}("handle" => "ncdfm.jld2", "old_data" => "nc_old.jld2", "new_data" => "nc_new.jld2", "target_period" => "36"), ctx)

            # predict (--fitted, --newdata, error) & residuals
            reg_m = _MVIP_MEM.estimate_reg(Y2[:, 1], hcat(ones(size(Y2, 1)), Y2[:, 2]); varnames = ["c", "x"])
            Friedman.save_handle(reg_m, "reg_p.jld2"; ctx = ctx)
            _mvip_ok("predict", Dict{String,Any}("handle" => "reg_p.jld2", "fitted" => true), ctx)
            _mvip_ok("predict", Dict{String,Any}("handle" => "reg_p.jld2", "newdata" => "[[1.0, 0.5], [1.0, -0.5]]"), ctx)
            _mvip_err("predict", Dict{String,Any}("handle" => "ng2.jld2", "fitted" => true), ctx, "spec/unsupported-model")
            _mvip_err("predict", Dict{String,Any}("handle" => "ng2.jld2"), ctx, "spec/unsupported-model")
            _mvip_ok("residuals", Dict{String,Any}("handle" => "var2.jld2"), ctx)
        end
    end
end
