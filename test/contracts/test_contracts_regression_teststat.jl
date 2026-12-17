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

function _rt_write_csv(path::AbstractString, cols::NamedTuple)::Nothing
    open(path, "w") do io
        Friedman.write_csv_columns(io, cols)
    end
    return nothing
end

function _rt_exec_ok(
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

function _rt_sim_poisson(rng::Random.AbstractRNG, lambda::Float64)::Float64
    limit = exp(-lambda)
    k = 0
    prod_u = 1.0
    while true
        k += 1
        prod_u *= rand(rng)
        if prod_u <= limit
            return Float64(k - 1)
        end
    end
end

function _rt_normal_cdf(z::Float64)::Float64
    # Abramowitz & Stegun 7.1.26 erf approximation (max abs error < 1.5e-7)
    x = abs(z) / sqrt(2.0)
    t = 1.0 / (1.0 + 0.3275911 * x)
    poly = (((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t) - 0.284496736) * t + 0.254829592) * t
    erf_x = 1.0 - poly * exp(-x * x)
    return z >= 0.0 ? 0.5 * (1.0 + erf_x) : 0.5 * (1.0 - erf_x)
end

@testset "Contracts & Mathematical Oracles: Regression and Teststat Pillars" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            cwd = dir,
            data_root = dir,
            seed = UInt64(4041),
            rng = Random.Xoshiro(4041),
        )

        # 1. Cross-sectional linear regression dataset
        rng_ols = Random.Xoshiro(301)
        n_ols = 200
        x1 = randn(rng_ols, n_ols)
        x2 = 0.4 .* x1 .+ sqrt(1.0 - 0.4^2) .* randn(rng_ols, n_ols)
        y_ols = 1.25 .+ 2.5 .* x1 .- 0.8 .* x2 .+ 0.6 .* randn(rng_ols, n_ols)
        _rt_write_csv(joinpath(dir, "ols.csv"), (y = y_ols, x1 = x1, x2 = x2))

        # 2. Overidentified IV dataset (1 endogenous x_en, 1 exog w, 2 instruments z1, z2)
        rng_iv = Random.Xoshiro(302)
        n_iv = 250
        w_iv = randn(rng_iv, n_iv)
        z1_iv = randn(rng_iv, n_iv)
        z2_iv = randn(rng_iv, n_iv)
        u_iv = randn(rng_iv, n_iv)
        v_iv = 0.6 .* u_iv .+ 0.8 .* randn(rng_iv, n_iv)
        x_en = 0.7 .* z1_iv .+ 0.6 .* z2_iv .+ 0.3 .* w_iv .+ v_iv
        y_iv = 0.5 .+ 1.8 .* x_en .- 0.7 .* w_iv .+ u_iv
        _rt_write_csv(
            joinpath(dir, "iv.csv"),
            (y = y_iv, w = w_iv, x_en = x_en, z1 = z1_iv, z2 = z2_iv),
        )

        # 3. Binary choice (logit / probit) datasets with exact continuous regressors
        rng_ldv = Random.Xoshiro(303)
        n_ldv = 400
        xl1 = randn(rng_ldv, n_ldv)
        xl2 = randn(rng_ldv, n_ldv)
        beta_ldv = [-0.2, 1.1, -0.7]
        eta_ldv = beta_ldv[1] .+ beta_ldv[2] .* xl1 .+ beta_ldv[3] .* xl2
        p_logit = 1.0 ./ (1.0 .+ exp.(-eta_ldv))
        y_logit = Float64[rand(rng_ldv) < p_logit[i] ? 1.0 : 0.0 for i in 1:n_ldv]
        p_probit = Float64[_rt_normal_cdf(eta_ldv[i]) for i in 1:n_ldv]
        y_probit = Float64[rand(rng_ldv) < p_probit[i] ? 1.0 : 0.0 for i in 1:n_ldv]
        _rt_write_csv(joinpath(dir, "logit.csv"), (y = y_logit, x1 = xl1, x2 = xl2))
        _rt_write_csv(joinpath(dir, "probit.csv"), (y = y_probit, x1 = xl1, x2 = xl2))

        # 4. Count data (Poisson & overdispersed NegBin)
        rng_cnt = Random.Xoshiro(304)
        n_cnt = 220
        xc1 = 0.5 .* randn(rng_cnt, n_cnt)
        xc2 = 0.5 .* randn(rng_cnt, n_cnt)
        mu_pois = exp.(0.6 .+ 0.5 .* xc1 .- 0.3 .* xc2)
        y_pois = Float64[_rt_sim_poisson(rng_cnt, mu_pois[i]) for i in 1:n_cnt]
        overdisp = exp.(0.6 .* randn(rng_cnt, n_cnt))
        y_nb = Float64[_rt_sim_poisson(rng_cnt, min(30.0, mu_pois[i] * overdisp[i])) for i in 1:n_cnt]
        _rt_write_csv(joinpath(dir, "poisson.csv"), (y = y_pois, x1 = xc1, x2 = xc2))
        _rt_write_csv(joinpath(dir, "negbin.csv"), (y = y_nb, x1 = xc1, x2 = xc2))

        # 5. Panel & VAR handles saved from worker-cached real MEMs fixtures
        Friedman.save_handle(fixture_panel_data(), "panel.jld2"; ctx = ctx)
        Friedman.save_handle(fixture_var_fit(), "var_fit.jld2"; ctx = ctx)

        @testset "Regression estimators and closed-form OLS / VIF / AME oracles" begin
            # estimate.regression.reg + EXACT OLS normal-equations oracle: beta == (X'X)^(-1) X'y to 1e-10
            _rt_exec_ok(
                "estimate.regression.reg",
                Dict{String,Any}("data" => "ols.csv", "depvar" => "y", "indepvars" => ["x1", "x2"], "cov_type" => "hc1"),
                ctx;
                save = "ols.jld2",
            )
            ols_obj = Friedman.load_handle("ols.jld2"; ctx = ctx, cache = nothing)
            @test ols_obj isa _MEM.RegModel
            X_ols = hcat(ones(Float64, n_ols), x1, x2)
            beta_exact = (X_ols' * X_ols) \ (X_ols' * y_ols)
            @test maximum(abs.(ols_obj.beta .- beta_exact)) < 1e-10
            @test maximum(abs.(ols_obj.residuals .- (y_ols .- X_ols * beta_exact))) < 1e-10

            # regression.vif + closed-form 1 / (1 - r^2) oracle
            _, env_vif = _rt_exec_ok("regression.vif", Dict{String,Any}("handle" => "ols.jld2"), ctx)
            vif_vals = Float64.(env_vif["tables"][1]["columns"]["value"])
            vif_exact = 1.0 / (1.0 - cor(x1, x2)^2)
            @test length(vif_vals) == 2
            @test maximum(abs.(vif_vals .- vif_exact)) < 1e-10

            # estimate.regression.iv (overidentified 2SLS)
            _rt_exec_ok(
                "estimate.regression.iv",
                Dict{String,Any}(
                    "data" => "iv.csv",
                    "depvar" => "y",
                    "exog" => ["w"],
                    "endog" => ["x_en"],
                    "instruments" => ["z1", "z2"],
                    "method" => "tsls",
                ),
                ctx;
                save = "iv.jld2",
            )
            iv_obj = Friedman.load_handle("iv.jld2"; ctx = ctx, cache = nothing)
            @test iv_obj isa _MEM.RegModel
            @test iv_obj.sargan_stat !== nothing

            # estimate.regression.qreg, ridge, lasso
            _rt_exec_ok(
                "estimate.regression.qreg",
                Dict{String,Any}("data" => "ols.csv", "depvar" => "y", "indepvars" => ["x1", "x2"], "tau" => [0.5], "cov_type" => "iid"),
                ctx;
                save = "qreg.jld2",
            )
            @test Friedman.load_handle("qreg.jld2"; ctx = ctx, cache = nothing) isa _MEM.QuantileRegModel

            _rt_exec_ok(
                "estimate.regression.ridge",
                Dict{String,Any}("data" => "ols.csv", "depvar" => "y", "indepvars" => ["x1", "x2"], "lambda" => "0.5"),
                ctx;
                save = "ridge.jld2",
            )
            @test Friedman.load_handle("ridge.jld2"; ctx = ctx, cache = nothing) isa _MEM.PenalizedRegModel

            _rt_exec_ok(
                "estimate.regression.lasso",
                Dict{String,Any}("data" => "ols.csv", "depvar" => "y", "indepvars" => ["x1", "x2"], "lambda" => "0.05"),
                ctx;
                save = "lasso.jld2",
            )
            @test Friedman.load_handle("lasso.jld2"; ctx = ctx, cache = nothing) isa _MEM.PenalizedRegModel

            # estimate.regression.logit + regression.marginal-effects + true_logit_ame oracle
            _rt_exec_ok(
                "estimate.regression.logit",
                Dict{String,Any}("data" => "logit.csv", "depvar" => "y", "indepvars" => ["x1", "x2"]),
                ctx;
                save = "logit.jld2",
            )
            logit_obj = Friedman.load_handle("logit.jld2"; ctx = ctx, cache = nothing)
            @test logit_obj isa _MEM.LogitModel
            @test logit_obj.converged === true

            _rt_exec_ok(
                "regression.marginal-effects",
                Dict{String,Any}("handle" => "logit.jld2", "type" => "ame"),
                ctx;
                save = "me_logit.jld2",
            )
            me_logit = Friedman.load_handle("me_logit.jld2"; ctx = ctx, cache = nothing)
            @test me_logit isa _MEM.MarginalEffects
            ame_logit_exact = _MEM.true_logit_ame(logit_obj.X, logit_obj.beta)
            ame_logit_pop = _MEM.true_logit_ame(logit_obj.X, beta_ldv)
            @test isnan(me_logit.effects[1])
            @test maximum(abs.(me_logit.effects[2:end] .- ame_logit_exact[2:end])) < 1e-10
            @test maximum(abs.(me_logit.effects[2:end] .- ame_logit_pop[2:end])) < 0.08

            # estimate.regression.probit + regression.marginal-effects + true_probit_ame oracle
            _rt_exec_ok(
                "estimate.regression.probit",
                Dict{String,Any}("data" => "probit.csv", "depvar" => "y", "indepvars" => ["x1", "x2"]),
                ctx;
                save = "probit.jld2",
            )
            probit_obj = Friedman.load_handle("probit.jld2"; ctx = ctx, cache = nothing)
            @test probit_obj isa _MEM.ProbitModel
            @test probit_obj.converged === true

            _rt_exec_ok(
                "regression.marginal-effects",
                Dict{String,Any}("handle" => "probit.jld2", "type" => "ame"),
                ctx;
                save = "me_probit.jld2",
            )
            me_probit = Friedman.load_handle("me_probit.jld2"; ctx = ctx, cache = nothing)
            @test me_probit isa _MEM.MarginalEffects
            ame_probit_exact = _MEM.true_probit_ame(probit_obj.X, probit_obj.beta)
            ame_probit_pop = _MEM.true_probit_ame(probit_obj.X, beta_ldv)
            @test isnan(me_probit.effects[1])
            @test maximum(abs.(me_probit.effects[2:end] .- ame_probit_exact[2:end])) < 1e-10
            @test maximum(abs.(me_probit.effects[2:end] .- ame_probit_pop[2:end])) < 0.08

            # estimate.regression.poisson & negbin
            _rt_exec_ok(
                "estimate.regression.poisson",
                Dict{String,Any}("data" => "poisson.csv", "depvar" => "y", "indepvars" => ["x1", "x2"]),
                ctx;
                save = "poisson.jld2",
            )
            @test Friedman.load_handle("poisson.jld2"; ctx = ctx, cache = nothing) isa _MEM.PoissonModel

            _rt_exec_ok(
                "estimate.regression.negbin",
                Dict{String,Any}("data" => "negbin.csv", "depvar" => "y", "indepvars" => ["x1", "x2"]),
                ctx;
                save = "negbin.jld2",
            )
            @test Friedman.load_handle("negbin.jld2"; ctx = ctx, cache = nothing) isa _MEM.NegBinModel

            # estimate.regression.panel-reg (FE and RE on panel fixture)
            _rt_exec_ok(
                "estimate.regression.panel-reg",
                Dict{String,Any}("data" => "panel.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"], "model" => "fe"),
                ctx;
                save = "panel_fe.jld2",
            )
            @test Friedman.load_handle("panel_fe.jld2"; ctx = ctx, cache = nothing) isa _MEM.PanelRegModel

            _rt_exec_ok(
                "estimate.regression.panel-reg",
                Dict{String,Any}("data" => "panel.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"], "model" => "re"),
                ctx;
                save = "panel_re.jld2",
            )
            @test Friedman.load_handle("panel_re.jld2"; ctx = ctx, cache = nothing) isa _MEM.PanelRegModel

            # estimate.regression.did (TWFE on simulated staggered DiD panel)
            _rt_exec_ok(
                "data.simulate",
                Dict{String,Any}(
                    "dgp" => "staggered_did",
                    "n_units" => 36,
                    "n_obs" => 10,
                    "dgp_params" => Dict{String,Any}("cohorts" => [4, 6]),
                ),
                ctx;
                save = "did_panel.jld2",
            )
            _rt_exec_ok(
                "estimate.regression.did",
                Dict{String,Any}(
                    "data" => "did_panel.jld2",
                    "outcome" => "y",
                    "treatment" => "D",
                    "method" => "twfe",
                    "horizon" => 3,
                ),
                ctx;
                save = "did_res.jld2",
            )
            @test Friedman.load_handle("did_res.jld2"; ctx = ctx, cache = nothing) isa _MEM.DIDResult
        end

        @testset "Unit-root, bubble, cointegration, and stationary vs random-walk ADF/KPSS oracle" begin
            rng_ur = Random.Xoshiro(305)
            n_ur = 260
            y_stat = zeros(Float64, n_ur)
            for t in 2:n_ur
                y_stat[t] = 0.2 * y_stat[t - 1] + randn(rng_ur)
            end
            y_rw = cumsum(0.15 .+ randn(rng_ur, n_ur))
            x_c = cumsum(randn(rng_ur, n_ur))
            y_c = 1.0 .+ 1.5 .* x_c .+ 0.4 .* randn(rng_ur, n_ur)
            _rt_write_csv(
                joinpath(dir, "unitroot.csv"),
                (stat = y_stat, rw = y_rw, yc = y_c, xc = x_c),
            )

            # Stationary AR(0.2): ADF rejects H0 (unit root), KPSS fails to reject H0 (stationary)
            _rt_exec_ok(
                "test.adf",
                Dict{String,Any}("data" => "unitroot.csv", "col" => "stat", "trend" => "constant", "lags" => "1"),
                ctx;
                save = "adf_stat.jld2",
            )
            adf_stat = Friedman.load_handle("adf_stat.jld2"; ctx = ctx, cache = nothing)
            @test adf_stat isa _MEM.ADFResult
            @test adf_stat.pvalue < 0.05

            _rt_exec_ok(
                "test.kpss",
                Dict{String,Any}("data" => "unitroot.csv", "col" => "stat", "trend" => "constant", "bandwidth" => "4"),
                ctx;
                save = "kpss_stat.jld2",
            )
            kpss_stat = Friedman.load_handle("kpss_stat.jld2"; ctx = ctx, cache = nothing)
            @test kpss_stat isa _MEM.KPSSResult
            @test kpss_stat.pvalue > 0.05

            # Random walk with drift: ADF fails to reject H0 (unit root), KPSS rejects H0 (stationary)
            _rt_exec_ok(
                "test.adf",
                Dict{String,Any}("data" => "unitroot.csv", "col" => "rw", "trend" => "constant", "lags" => "1"),
                ctx;
                save = "adf_rw.jld2",
            )
            adf_rw = Friedman.load_handle("adf_rw.jld2"; ctx = ctx, cache = nothing)
            @test adf_rw.pvalue > 0.05
            @test adf_stat.statistic < adf_rw.statistic

            _rt_exec_ok(
                "test.kpss",
                Dict{String,Any}("data" => "unitroot.csv", "col" => "rw", "trend" => "constant", "bandwidth" => "4"),
                ctx;
                save = "kpss_rw.jld2",
            )
            kpss_rw = Friedman.load_handle("kpss_rw.jld2"; ctx = ctx, cache = nothing)
            @test kpss_rw.pvalue < 0.05
            @test kpss_rw.statistic > kpss_stat.statistic

            # test.pp, test.sadf, test.variance-ratio
            _rt_exec_ok("test.pp", Dict{String,Any}("data" => "unitroot.csv", "col" => "stat"), ctx)
            _rt_exec_ok(
                "test.sadf",
                Dict{String,Any}("data" => "unitroot.csv", "col" => "stat", "lags" => 0, "n_sim" => 50),
                ctx,
            )
            _rt_exec_ok(
                "test.variance-ratio",
                Dict{String,Any}("data" => "unitroot.csv", "col" => "stat", "periods" => [2, 4], "n_boot" => 0),
                ctx,
            )

            # Cointegration: test.johansen & test.engle-granger
            _rt_exec_ok(
                "test.johansen",
                Dict{String,Any}("data" => "unitroot.csv", "cols" => ["yc", "xc"], "lags" => 2),
                ctx;
                save = "johansen.jld2",
            )
            @test Friedman.load_handle("johansen.jld2"; ctx = ctx, cache = nothing) isa _MEM.JohansenResult

            _rt_exec_ok(
                "test.engle-granger",
                Dict{String,Any}("data" => "unitroot.csv", "depvar" => "yc", "indepvars" => ["xc"], "lags" => "1"),
                ctx;
                save = "eg.jld2",
            )
            eg_obj = Friedman.load_handle("eg.jld2"; ctx = ctx, cache = nothing)
            @test eg_obj isa _MEM.EngleGrangerResult
            @test eg_obj.pvalue < 0.05
        end

        @testset "Diagnostics, forecast, panel, IV, and classical hypothesis tests" begin
            # VAR Granger causality
            _rt_exec_ok(
                "test.granger",
                Dict{String,Any}("handle" => "var_fit.jld2", "cause" => ["1"], "effect" => "2"),
                ctx,
            )

            # Normality, serial correlation, ARCH-LM, heteroskedasticity, and RESET on OLS handle
            _rt_exec_ok("test.jarque-bera", Dict{String,Any}("handle" => "ols.jld2"), ctx)
            _rt_exec_ok("test.ljung-box", Dict{String,Any}("handle" => "ols.jld2", "lags" => 6), ctx)
            _rt_exec_ok("test.arch-lm", Dict{String,Any}("handle" => "ols.jld2", "lags" => 4), ctx)
            _rt_exec_ok("test.breusch-pagan", Dict{String,Any}("handle" => "ols.jld2"), ctx)
            _rt_exec_ok("test.white", Dict{String,Any}("handle" => "ols.jld2"), ctx)
            _rt_exec_ok("test.reset", Dict{String,Any}("handle" => "ols.jld2"), ctx)

            # Diebold-Mariano forecast accuracy test
            rng_fc = Random.Xoshiro(306)
            n_fc = 100
            e1 = 0.5 .* randn(rng_fc, n_fc)
            e2 = 1.4 .* randn(rng_fc, n_fc)
            _rt_write_csv(joinpath(dir, "fc_err.csv"), (e1 = e1, e2 = e2))
            _rt_exec_ok(
                "test.diebold-mariano",
                Dict{String,Any}("data" => "fc_err.csv", "col1" => "e1", "col2" => "e2", "horizon" => 1),
                ctx,
            )

            # Panel unit-root (LLC, IPS) on balanced wide T x N matrix
            rng_pur = Random.Xoshiro(307)
            t_p, n_p = 40, 8
            pur_cols = NamedTuple{Tuple(Symbol("u$(j)") for j in 1:n_p)}(
                Tuple(
                    let v = zeros(Float64, t_p)
                        for t in 2:t_p
                            v[t] = 0.3 * v[t - 1] + randn(rng_pur)
                        end
                        v
                    end
                    for _ in 1:n_p
                ),
            )
            _rt_write_csv(joinpath(dir, "panel_ur.csv"), pur_cols)
            _rt_exec_ok("test.llc", Dict{String,Any}("data" => "panel_ur.csv", "lags" => "1"), ctx)
            _rt_exec_ok("test.ips", Dict{String,Any}("data" => "panel_ur.csv", "lags" => "1"), ctx)

            # Panel diagnostics: Hausman (FE vs RE) and Pesaran CD
            _rt_exec_ok(
                "test.hausman",
                Dict{String,Any}("handle1" => "panel_fe.jld2", "handle2" => "panel_re.jld2"),
                ctx,
            )
            _rt_exec_ok("test.pesaran-cd", Dict{String,Any}("handle" => "panel_fe.jld2"), ctx)

            # IV overidentification: Sargan test
            _, env_sarg = _rt_exec_ok("test.sargan", Dict{String,Any}("handle" => "iv.jld2"), ctx)
            @test env_sarg["tables"][1]["columns"]["valid"][1] === true
            @test Int(env_sarg["tables"][1]["columns"]["df"][1]) == 1

            # Classical tests: one-way ANOVA and two-sample t-test
            rng_cl = Random.Xoshiro(308)
            g_vec = vcat(fill(1, 30), fill(2, 30), fill(3, 30))
            val_vec = vcat(
                randn(rng_cl, 30),
                2.0 .+ randn(rng_cl, 30),
                4.0 .+ randn(rng_cl, 30),
            )
            _rt_write_csv(joinpath(dir, "anova.csv"), (y = val_vec, grp = g_vec))
            _rt_exec_ok(
                "test.anova",
                Dict{String,Any}("data" => "anova.csv", "value_col" => "y", "group_col" => "grp"),
                ctx,
            )

            s_a = randn(rng_cl, 40)
            s_b = 1.5 .+ randn(rng_cl, 40)
            _rt_write_csv(joinpath(dir, "ttest.csv"), (a = s_a, b = s_b))
            _rt_exec_ok("test.t", Dict{String,Any}("data" => "ttest.csv", "col1" => "a", "col2" => "b"), ctx)

            # CLI dispatch, JLD2 round-trip, and report parity
            code_reg, out_reg = Friedman.dispatch(
                ["estimate", "regression", "reg", "--data", "ols.csv", "--depvar", "y", "--indepvars", "x1,x2"];
                ctx = ctx,
            )
            @test code_reg == 0
            @test assert_envelope_v2(out_reg)["op"] == "estimate.regression.reg"

            ols_obj = Friedman.load_handle("ols.jld2"; ctx = ctx, cache = nothing)
            logit_obj = Friedman.load_handle("logit.jld2"; ctx = ctx, cache = nothing)
            panel_fe = Friedman.load_handle("panel_fe.jld2"; ctx = ctx, cache = nothing)
            @test assert_jld2_roundtrip(ols_obj, dir) isa _MEM.RegModel
            @test assert_jld2_roundtrip(logit_obj, dir) isa _MEM.LogitModel
            @test assert_jld2_roundtrip(panel_fe, dir) isa _MEM.PanelRegModel

            for (fname, target) in (("ols.jld2", ols_obj), ("logit.jld2", logit_obj), ("panel_fe.jld2", panel_fe))
                code_r, rep_txt = Friedman.dispatch(["report", "--handle", fname, "--format", "text"]; ctx = ctx)
                @test code_r == 0
                assert_report_parity(target, rep_txt; backend = :text)
            end
        end
    end
end
