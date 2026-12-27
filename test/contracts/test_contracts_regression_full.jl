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

const _REGF_MEM = MacroEconometricModels

function _regf_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save::Union{Nothing,String} = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    env.status != "ok" && @warn "REGF op failed" op_id params err = env.error
    @test env.status == "ok"
    return env
end

function _regf_err(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext, expected_code::String)
    env = Friedman.execute_op(op_id, params, ctx)
    @test env.status == "error"
    env.error !== nothing && @test env.error.code == expected_code
    return env
end

@testset "Wave 5C: Cross-Section, Panel, DiD, GMM/SMM & Post-Estimation Regression Full Contracts" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(; request_id = "regf", cwd = dir, data_root = dir, seed = UInt64(20260422), format = :json)
        rng = Random.Xoshiro(20260422)

        N = 80
        x1 = randn(rng, N); x2 = randn(rng, N); z1 = randn(rng, N); z2 = randn(rng, N)
        u_end = randn(rng, N)
        x_end = 0.7 .* z1 .+ 0.5 .* z2 .+ 0.5 .* u_end
        y_lin = 1.0 .+ 1.5 .* x1 .- 0.8 .* x2 .+ 1.2 .* x_end .+ u_end
        y2_lin = 0.5 .- 0.6 .* x1 .+ 0.9 .* x2 .+ 0.5 .* x_end .+ randn(rng, N)
        w_vec = 1.0 .+ 0.5 .* rand(rng, N)
        cl_vec = Float64[mod1(i, 8) for i in 1:N]
        c_lat = rand(rng, N); c_lon = rand(rng, N); t_col = Float64[mod1(i, 10) for i in 1:N]
        y_bin = Float64.((0.5 .* x1 .- 0.4 .* x2 .+ randn(rng, N)) .> 0.0)
        y_ord = Float64[clamp(floor(Int, 1.5 + 0.6 * x1[i] + 0.4 * randn(rng)) + 1, 1, 3) for i in 1:N]
        y_cnt = Float64[max(0, round(Int, exp(0.4 + 0.3 * x1[i] + 0.2 * randn(rng)))) for i in 1:N]
        y_pos = max.(0.0, y_lin)
        y_tr = abs.(y_lin) .+ 0.2
        s_sel = Float64.((0.4 .* z1 .+ 0.5 .* x1 .+ randn(rng, N)) .> 0.0)
        r_run = randn(rng, N)
        y_rdd = 2.0 .* (r_run .>= 0.0) .+ 0.5 .* r_run .+ 0.4 .* randn(rng, N)
        d_fuz = Float64.(((r_run .>= 0.0) .& (rand(rng, N) .< 0.85)) .| (rand(rng, N) .< 0.1))
        off_v = fill(0.1, N); exp_v = fill(2.0, N)

        cs_mat = hcat(y_lin, x1, x2, x_end, z1, z2, y2_lin, w_vec, cl_vec, c_lat, c_lon, t_col, y_bin, y_ord, y_cnt, y_pos, y_tr, s_sel, r_run, y_rdd, d_fuz, off_v, exp_v)
        cs_names = ["y", "x1", "x2", "x_end", "z1", "z2", "y2", "w", "cl", "lat", "lon", "t", "y_bin", "y_ord", "y_cnt", "y_pos", "y_tr", "s_sel", "run", "y_rdd", "d_fuz", "off", "exp"]
        Friedman.save_handle(_REGF_MEM.CrossSectionData(cs_mat; varnames = cs_names), "cs.jld2"; ctx = ctx)

        @testset "1. Cross-Sectional, Censored, Count, System, Discrete & Nonparametric Estimators" begin
            _regf_ok("estimate.regression.reg", Dict{String,Any}(
                "data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"],
                "weights" => "w", "clusters" => "cl", "cov_type" => "cluster",
            ), ctx; save = "reg1.jld2")
            _regf_ok("estimate.regression.reg", Dict{String,Any}(
                "data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"],
                "coords" => ["lat", "lon"], "cutoff" => 0.5, "time_col" => "t", "time_cutoff" => 2, "cov_type" => "conley",
            ), ctx)
            _regf_ok("estimate.regression.reg", Dict{String,Any}(
                "data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"],
                "clusters" => JSON3.write(Int.(cl_vec)), "cov_type" => "cluster",
            ), ctx)
            _regf_err("estimate.regression.reg", Dict{String,Any}("data" => "cs.jld2", "depvar" => "nope"), ctx, "data/missing-column")

            _regf_ok("estimate.regression.iv", Dict{String,Any}(
                "data" => "cs.jld2", "depvar" => "y", "exog" => ["x1"], "endog" => ["x_end"], "instruments" => ["z1", "z2"], "method" => "2sls",
            ), ctx; save = "iv1.jld2")
            _regf_ok("estimate.regression.iv", Dict{String,Any}(
                "data" => "cs.jld2", "depvar" => "y", "exog" => ["x1"], "endog" => ["x_end"], "instruments" => ["z1", "z2"], "method" => "kclass", "k_class" => 1.0,
            ), ctx)
            _regf_err("estimate.regression.iv", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "endog" => String[], "instruments" => ["z1"]), ctx, "usage/missing-required")

            _regf_ok("estimate.regression.qreg", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"], "tau" => [0.25, 0.5, 0.75], "n_boot" => 15), ctx)
            _regf_ok("estimate.regression.rdd", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_rdd", "running" => "run", "cutoff" => 0.0), ctx)
            _regf_ok("estimate.regression.rdd", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_rdd", "running" => "run", "cutoff" => 0.0, "fuzzy" => "d_fuz"), ctx)

            _regf_ok("estimate.regression.ridge", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"], "lambda" => "0.1,0.5"), ctx)
            _regf_ok("estimate.regression.lasso", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"], "lambda" => "0.05", "adaptive" => true), ctx)
            _regf_ok("estimate.regression.elastic-net", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"], "lambda" => "cv", "nfolds" => 3, "alpha" => 0.5), ctx)
            _regf_err("estimate.regression.lasso", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1"], "lambda" => "not_num"), ctx, "usage/invalid-type")

            _regf_ok("estimate.regression.robust", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2"], "psi" => "huber", "tuning_k" => 1.345, "tol" => 1e-5), ctx; save = "robust1.jld2")
            _regf_ok("predict", Dict{String,Any}("handle" => "robust1.jld2", "newdata" => "[[1.0, 0.5, -0.5], [1.0, -0.2, 0.4]]"), ctx)
            _regf_ok("estimate.regression.tobit", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_pos", "indepvars" => ["x1", "x2"], "lower" => 0.0), ctx; save = "tobit1.jld2")
            _regf_ok("estimate.regression.truncreg", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_tr", "indepvars" => ["x1", "x2"], "lower" => 0.0), ctx)
            _regf_ok("estimate.regression.heckman", Dict{String,Any}(
                "data" => "cs.jld2", "depvar" => "y", "outcome_vars" => ["x1"], "select_var" => "s_sel", "select_vars" => ["x1", "z1"], "method" => "two_step",
            ), ctx)
            _regf_ok("estimate.regression.poisson", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_cnt", "indepvars" => ["x1"], "offset" => "off"), ctx; save = "pois1.jld2")
            _regf_ok("estimate.regression.negbin", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_cnt", "indepvars" => ["x1"], "exposure" => "exp"), ctx)

            eqs = [
                Dict("name" => "eq1", "depvar" => "y", "indepvars" => ["x1", "x_end"]),
                Dict("name" => "eq2", "depvar" => "y2", "indepvars" => ["x2", "x_end"]),
            ]
            _regf_ok("estimate.regression.sur", Dict{String,Any}(
                "data" => "cs.jld2", "equations" => eqs,
                "restrict" => Dict("R" => [[0.0, 1.0, 0.0, 0.0, -1.0, 0.0]], "q" => [0.0]),
            ), ctx; save = "sur1.jld2")
            _regf_err("estimate.regression.sur", Dict{String,Any}("data" => "cs.jld2", "equations" => eqs, "restrict" => Dict("R" => [[1.0]])), ctx, "usage/invalid-type")
            _regf_ok("estimate.regression.3sls", Dict{String,Any}("data" => "cs.jld2", "equations" => eqs, "instruments" => "common", "instrument_cols" => ["x1", "x2", "z1", "z2"]), ctx; save = "tsls1.jld2")
            # M222-16: multi-matrix predict on SURModel & ThreeSLSModel
            sys_new = JSON3.write([[[1.0, 0.2, -0.1], [1.0, -0.3, 0.4]], [[1.0, 0.1, 0.3], [1.0, 0.5, -0.2]]])
            _regf_ok("predict", Dict{String,Any}("handle" => "sur1.jld2", "newdata" => sys_new), ctx)
            _regf_ok("predict", Dict{String,Any}("handle" => "tsls1.jld2", "newdata" => sys_new), ctx)
            _regf_ok("estimate.regression.3sls", Dict{String,Any}("data" => "cs.jld2", "equations" => eqs, "instruments" => "perequation", "instrument_cols" => [["x1", "z1", "z2"], ["x2", "z1", "z2"]]), ctx)
            _regf_err("estimate.regression.3sls", Dict{String,Any}("data" => "cs.jld2", "equations" => eqs, "instruments" => "perequation", "instrument_cols" => [["x1"]]), ctx, "usage/invalid-type")

            _regf_ok("estimate.regression.logit", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_bin", "indepvars" => ["x1", "x2"]), ctx; save = "logit1.jld2")
            _regf_ok("estimate.regression.probit", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_bin", "indepvars" => ["x1", "x2"]), ctx; save = "probit1.jld2")
            _regf_ok("estimate.regression.ologit", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_ord", "indepvars" => ["x1", "x2"]), ctx)
            _regf_ok("estimate.regression.oprobit", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_ord", "indepvars" => ["x1", "x2"]), ctx)
            _regf_ok("estimate.regression.mlogit", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_ord", "indepvars" => ["x1", "x2"]), ctx; save = "mlogit1.jld2")

            # Rational-Inattention Logit (base_payoff & menu_attributes & missing error)
            ch_ri = [mod1(i, 2) for i in 1:20]
            st_ri = [mod1(i, 2) for i in 1:20]
            bp_ri = [[[1.0], [0.0]], [[0.0], [1.0]]] # J=2 x S=2 x M=1
            _regf_ok("estimate.regression.ri-logit", Dict{String,Any}("choices" => ch_ri, "base_payoff" => bp_ri, "state_id" => st_ri, "priors" => "\"empirical\"", "max_iter" => 40), ctx)
            menu_ri = [[[[1.0]], [[0.2]]], [[[0.1]], [[1.0]]]] # J=2 x S=2 x K=1 x M=1
            _regf_ok("estimate.regression.ri-logit", Dict{String,Any}("choices" => ch_ri, "menu_attributes" => menu_ri, "state_id" => st_ri, "max_iter" => 40), ctx)
            _regf_err("estimate.regression.ri-logit", Dict{String,Any}("choices" => ch_ri), ctx, "usage/missing-required")

            _regf_ok("estimate.regression.propensity-score", Dict{String,Any}("data" => "cs.jld2", "treatment" => "y_bin", "covariates" => ["x1", "x2"]), ctx)
            # M222-14: strict binary {0, 1} treatment rejects 2.0 (data/validation, exit 3)
            bad_tr_mat = copy(cs_mat)
            bad_tr_mat[1, 13] = 2.0
            Friedman.save_handle(_REGF_MEM.CrossSectionData(bad_tr_mat; varnames = cs_names), "cs_bad_tr.jld2"; ctx = ctx)
            env_bad_tr = _regf_err("estimate.regression.propensity-score", Dict{String,Any}("data" => "cs_bad_tr.jld2", "treatment" => "y_bin", "covariates" => ["x1", "x2"]), ctx, "data/validation")
            @test env_bad_tr.error.exit_code == 3
            _regf_ok("estimate.regression.kde", Dict{String,Any}("data" => "cs.jld2", "col" => "x1", "bw" => "silverman", "npoints" => 32), ctx)
            _regf_ok("estimate.regression.kde", Dict{String,Any}("data" => "cs.jld2", "col" => "x1", "bw" => "0.5", "npoints" => 32), ctx)
            _regf_err("estimate.regression.kde", Dict{String,Any}("data" => "cs.jld2", "col" => "x1", "bw" => "bad_bw"), ctx, "usage/invalid-choice")
            _regf_ok("estimate.regression.kernel-reg", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvar" => "x1", "bw" => "0.8"), ctx)
            _regf_ok("estimate.regression.lowess", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvar" => "x1", "span" => 0.6), ctx)
        end

        @testset "2. Panel Reg/IV/LDV, DiD/EventStudy/DiD-LP, GMM/SMM/LL-GMM & Regression Post-Est" begin
            # Panel IV + binary Panel LDV fixtures
            N_p, T_p = 10, 6
            gid_p = repeat(collect(1:N_p); inner = T_p)
            tid_p = repeat(collect(1:T_p); outer = N_p)
            px = randn(rng, N_p * T_p); pz = randn(rng, N_p * T_p); pu = randn(rng, N_p * T_p)
            pe = 0.7 .* pz .+ 0.4 .* pu
            py = 0.5 .* px .+ 1.2 .* pe .+ pu
            pyb = Float64.((0.6 .* px .+ randn(rng, N_p * T_p)) .> 0.0)
            pd_piv = _REGF_MEM.PanelData{Float64}(
                hcat(py, px, pe, pz, pyb), ["y", "x", "e", "z", "yb"], _REGF_MEM.Yearly,
                ones(Int, 5), gid_p, tid_p, nothing, ["u$i" for i in 1:N_p], N_p, 5, N_p * T_p, true, "piv", Dict{String,String}(), Symbol[], nothing,
            )
            Friedman.save_handle(pd_piv, "piv.jld2"; ctx = ctx)

            _regf_ok("estimate.regression.panel-reg", Dict{String,Any}("data" => ":grunfeld", "depvar" => "invest", "indepvars" => ["value", "capital"], "model" => "fe", "twoway" => true), ctx)
            _regf_ok("estimate.regression.panel-iv", Dict{String,Any}("data" => "piv.jld2", "depvar" => "y", "exog" => ["x"], "endog" => ["e"], "instruments" => ["z"], "model" => "fe"), ctx)
            _regf_ok("estimate.regression.panel-logit", Dict{String,Any}("data" => "piv.jld2", "depvar" => "yb", "indepvars" => ["x"], "model" => "pooled", "n_quadrature" => 4), ctx; save = "plogit.jld2")
            _regf_ok("estimate.regression.panel-probit", Dict{String,Any}("data" => "piv.jld2", "depvar" => "yb", "indepvars" => ["x"], "model" => "pooled", "n_quadrature" => 4), ctx)

            # Staggered DiD, Event Study, DiD-LP, Bacon, Honest-DiD
            _regf_ok("data.simulate", Dict{String,Any}("dgp" => "staggered_did", "n_obs" => 9, "n_units" => 18, "dgp_params" => Dict("tau" => 1.5, "cohorts" => [5, 7])), ctx; save = "sdid.jld2")
            sdid_obj = Friedman.load_handle("sdid.jld2"; ctx = ctx)
            sd_y = sdid_obj.varnames[1]
            sd_d = findfirst(v -> occursin("treat", lowercase(v)) || v == "D" || v == "d", sdid_obj.varnames)
            sd_tr = sd_d === nothing ? sdid_obj.varnames[2] : sdid_obj.varnames[sd_d]

            _regf_ok("estimate.regression.did", Dict{String,Any}("data" => "sdid.jld2", "outcome" => sd_y, "treatment" => sd_tr, "method" => "callaway_santanna", "leads" => 2, "horizon" => 2, "n_boot" => 20), ctx; save = "did_res.jld2")
            _regf_ok("estimate.regression.did-event-study", Dict{String,Any}("data" => "sdid.jld2", "outcome" => sd_y, "treatment" => sd_tr, "horizon" => 2, "leads" => 2), ctx)
            _regf_ok("estimate.regression.did-lp", Dict{String,Any}(
                "data" => "sdid.jld2", "outcome" => sd_y, "treatment" => sd_tr, "horizon" => 2, "leads" => 2,
                "pre_mean_diff" => "1", "post_pooled" => [0, 2],
            ), ctx; save = "lpdid_res.jld2")
            _regf_err("estimate.regression.did-lp", Dict{String,Any}("data" => "sdid.jld2", "outcome" => sd_y, "treatment" => sd_tr, "post_pooled" => [0]), ctx, "usage/invalid-type")

            _regf_ok("regression.bacon", Dict{String,Any}("data" => "sdid.jld2", "outcome" => sd_y, "treatment" => sd_tr), ctx)
            _regf_ok("test.pretrend", Dict{String,Any}("handle" => "lpdid_res.jld2"), ctx)
            _regf_ok("regression.honest-did", Dict{String,Any}("handle" => "did_res.jld2", "restriction" => "sd", "m_bound" => 0.1), ctx)
            _regf_ok("regression.honest-did", Dict{String,Any}("handle" => "lpdid_res.jld2", "restriction" => "sd", "m_bound" => 0.1), ctx)
            _regf_ok("regression.honest-did", Dict{String,Any}(
                "betahat" => [0.05, 0.8, 1.1],
                "sigma" => [[0.04, 0.0, 0.0], [0.0, 0.05, 0.01], [0.0, 0.01, 0.06]],
                "num_pre" => 1, "num_post" => 2, "l_vec" => [0.5, 0.5],
            ), ctx)
            _regf_err("regression.honest-did", Dict{String,Any}(), ctx, "usage/missing-required")

            # GMM (all 4 moment_specs + bounds), SMM (all 3 models), Lanne-Luoto GMM (handle & data)
            _regf_ok("estimate.regression.gmm", Dict{String,Any}(
                "data" => "cs.jld2", "depvar" => "y", "moment_spec" => "mean_var",
                "bounds" => Dict("lower" => ["-inf", 1e-4], "upper" => ["inf", "inf"]),
            ), ctx)
            _regf_ok("estimate.regression.gmm", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x_end"], "instruments" => ["x1", "z1", "z2"], "moment_spec" => "linear_iv"), ctx)
            _regf_ok("estimate.regression.gmm", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_cnt", "indepvars" => ["x1"], "moment_spec" => "poisson", "max_iter" => 50), ctx)
            _regf_ok("estimate.regression.gmm", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y_bin", "indepvars" => ["x1"], "moment_spec" => "logit", "max_iter" => 50), ctx)

            _regf_ok("estimate.regression.smm", Dict{String,Any}("data" => ":nile", "model" => "normal_iid", "sim_ratio" => 2, "max_iter" => 30), ctx)
            _regf_ok("estimate.regression.smm", Dict{String,Any}("data" => ":nile", "model" => "ma1", "sim_ratio" => 2, "max_iter" => 30), ctx)
            _regf_ok("estimate.regression.smm", Dict{String,Any}("data" => ":nile", "model" => "ar1", "sim_ratio" => 2, "max_iter" => 30), ctx)

            ng_sim = _REGF_MEM.dgp_nongaussian_var(rng; T = 100, burn = 20)
            ts2 = _REGF_MEM.TimeSeriesData(Matrix{Float64}(ng_sim.Y[:, 1:2]); varnames = ["y1", "y2"])
            Friedman.save_handle(ts2, "ll_ts.jld2"; ctx = ctx)
            Friedman.save_handle(_REGF_MEM.estimate_var(ts2, 1), "ll_var.jld2"; ctx = ctx)
            _regf_ok("estimate.regression.lanne-luoto-gmm", Dict{String,Any}("handle" => "ll_var.jld2", "bandwidth" => "2", "n_starts" => 1, "max_iter" => 40), ctx)
            _regf_ok("estimate.regression.lanne-luoto-gmm", Dict{String,Any}("data" => "ll_ts.jld2", "lags" => 1, "asym_pairs" => [[1, 2]], "n_starts" => 1, "max_iter" => 40), ctx)
            _regf_err("estimate.regression.lanne-luoto-gmm", Dict{String,Any}(), ctx, "usage/missing-required")

            # Post-estimation & selection ops
            _regf_ok("regression.marginal-effects", Dict{String,Any}("handle" => "logit1.jld2", "type" => "mer", "at" => Dict("x1" => 0.0, "x2" => 0.0)), ctx)
            _regf_ok("regression.marginal-effects", Dict{String,Any}("handle" => "tobit1.jld2"), ctx)
            _regf_ok("regression.marginal-effects", Dict{String,Any}("handle" => "plogit.jld2"), ctx)
            _regf_err("regression.marginal-effects", Dict{String,Any}("handle" => "logit1.jld2", "at" => [1.0]), ctx, "usage/invalid-type")
            _regf_ok("regression.vif", Dict{String,Any}("handle" => "reg1.jld2"), ctx)
            _regf_ok("regression.odds-ratio", Dict{String,Any}("handle" => "logit1.jld2"), ctx)
            _regf_ok("regression.irr", Dict{String,Any}("handle" => "pois1.jld2"), ctx)
            _regf_ok("regression.influence", Dict{String,Any}("handle" => "reg1.jld2"), ctx)

            _regf_ok("select.variables", Dict{String,Any}("data" => "cs.jld2", "depvar" => "y", "indepvars" => ["x1", "x2", "z1", "z2"], "method" => "forward"), ctx)
            _regf_ok("select.gmm-moments", Dict{String,Any}("handle" => "ll_var.jld2", "n_starts" => 1, "max_iter" => 30), ctx)
            _regf_ok("select.gmm-moments", Dict{String,Any}("data" => "ll_ts.jld2", "lags" => 1, "n_starts" => 1, "max_iter" => 30), ctx)
            _regf_err("select.gmm-moments", Dict{String,Any}(), ctx, "usage/missing-required")

            _regf_ok("data.simulate", Dict{String,Any}("dgp" => "panel_var", "n_obs" => 12, "n_units" => 8, "burn" => 5), ctx; save = "pvar_mmsc.jld2")
            _regf_ok("estimate.multivariate.pvar", Dict{String,Any}("data" => "pvar_mmsc.jld2", "lags" => 1, "collapse" => true), ctx; save = "pvar_fit.jld2")
            _regf_ok("select.gmm-mmsc", Dict{String,Any}("handle" => "pvar_fit.jld2"), ctx)
        end
    end
end
