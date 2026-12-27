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

const _TSTF_MEM = MacroEconometricModels

function _tstf_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save::Union{Nothing,String} = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    env.status != "ok" && @warn "TSTF op failed" op_id params err = env.error
    @test env.status == "ok"
    return env
end

function _tstf_err(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext, expected_code::String)
    env = Friedman.execute_op(op_id, params, ctx)
    @test env.status == "error"
    env.error !== nothing && @test env.error.code == expected_code
    return env
end

@testset "Wave 5D: Unit-Root, Cointegration, Structural Break, Panel & Diagnostic TestStat Full Contracts" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(; request_id = "tstf", cwd = dir, data_root = dir, seed = UInt64(20260423), format = :json)
        rng = Random.Xoshiro(20260423)

        # Reusable micro-fixtures across all 93 teststat ops
        T_s = 80
        y_st = zeros(T_s); for t in 2:T_s; y_st[t] = 0.4 * y_st[t - 1] + randn(rng); end
        y_seas = [10.0 + 3.0 * sin(2pi * t / 4) + 0.5 * randn(rng) for t in 1:60]
        x_reg = randn(rng, T_s); q_thr = randn(rng, T_s)
        y_reg = 1.0 .+ 0.8 .* x_reg .+ 0.5 .* randn(rng, T_s)
        fc1 = y_reg .+ 0.3 .* randn(rng, T_s); fc2 = y_reg .+ 0.4 .* randn(rng, T_s)
        Friedman.save_handle(_TSTF_MEM.TimeSeriesData(reshape(y_st, :, 1); varnames = ["y"]), "y_st.jld2"; ctx = ctx)
        Friedman.save_handle(_TSTF_MEM.TimeSeriesData(reshape(y_seas, :, 1); varnames = ["ys"]), "y_seas.jld2"; ctx = ctx)
        Friedman.save_handle(_TSTF_MEM.TimeSeriesData(hcat(y_reg, x_reg, q_thr); varnames = ["y", "x", "q"]), "reg3.jld2"; ctx = ctx)
        Friedman.save_handle(_TSTF_MEM.TimeSeriesData(hcat(y_reg, fc1, fc2); varnames = ["act", "f1", "f2"]), "fc3.jld2"; ctx = ctx)

        # Cointegrated 2-var series + ARDL/NARDL + CointReg
        cr_sim = _TSTF_MEM.dgp_cointreg(rng; T = 80)
        cr_mat = hcat(Float64.(cr_sim.y), Matrix{Float64}(cr_sim.X))
        ts_coint = _TSTF_MEM.TimeSeriesData(cr_mat; varnames = vcat(["y"], ["x$j" for j in 1:(size(cr_mat, 2) - 1)]))
        Friedman.save_handle(ts_coint, "coint2.jld2"; ctx = ctx)
        Friedman.save_handle(_TSTF_MEM.estimate_cointreg(Float64.(cr_sim.y), Matrix{Float64}(cr_sim.X)), "coint_m.jld2"; ctx = ctx)
        Friedman.save_handle(_TSTF_MEM.estimate_ardl(Float64.(cr_sim.y), Matrix{Float64}(cr_sim.X); p = 1, q = 1), "ardl_m.jld2"; ctx = ctx)
        Friedman.save_handle(_TSTF_MEM.estimate_nardl(Float64.(cr_sim.y), Matrix{Float64}(cr_sim.X); p = 1, q = 1), "nardl_m.jld2"; ctx = ctx)

        # RegModel (OLS + IV), MLogit, VAR (lag 1 & lag 2), Non-Gaussian SVAR, VECM, Lanne-Luoto GMM
        reg_ols = _TSTF_MEM.estimate_reg(y_reg, hcat(ones(T_s), x_reg, q_thr); varnames = ["c", "x", "q"])
        reg_res = _TSTF_MEM.estimate_reg(y_reg, hcat(ones(T_s), x_reg); varnames = ["c", "x"])
        Friedman.save_handle(reg_ols, "reg_ols.jld2"; ctx = ctx)
        Friedman.save_handle(reg_res, "reg_res.jld2"; ctx = ctx)

        z1 = randn(rng, T_s); z2 = randn(rng, T_s); u_iv = randn(rng, T_s)
        xe = 0.7 .* z1 .+ 0.5 .* z2 .+ 0.4 .* u_iv
        y_iv = 1.0 .+ 0.5 .* x_reg .+ 1.2 .* xe .+ u_iv
        iv_m = _TSTF_MEM.estimate_iv(y_iv, hcat(ones(T_s), x_reg, xe), hcat(ones(T_s), x_reg, z1, z2); endogenous = [3], varnames = ["c", "x", "xe"])
        Friedman.save_handle(iv_m, "iv_m.jld2"; ctx = ctx)

        y_cat = Int[clamp(floor(Int, 2.0 + 0.8 * x_reg[i] + 0.5 * randn(rng)) + 1, 1, 4) for i in 1:T_s]
        ml_m = _TSTF_MEM.estimate_mlogit(y_cat, hcat(ones(T_s), x_reg); varnames = ["c", "x"])
        Friedman.save_handle(ml_m, "ml_m.jld2"; ctx = ctx)
        cl_ml = Int[mod1(i, 8) for i in 1:T_s]
        ml_cl = _TSTF_MEM.estimate_mlogit(y_cat, hcat(ones(T_s), x_reg); cov_type = :cluster, clusters = cl_ml, varnames = ["c", "x"])
        Friedman.save_handle(ml_cl, "ml_cl.jld2"; ctx = ctx)

        g_sim = _TSTF_MEM.dgp_garch_family(rng; kind = :garch, T = 120)
        Friedman.save_handle(_TSTF_MEM.estimate_garch(g_sim.y, 1, 1), "garch_m.jld2"; ctx = ctx)

        ng_sim = _TSTF_MEM.dgp_nongaussian_var(rng; T = 100, burn = 20)
        ts_v2 = _TSTF_MEM.TimeSeriesData(Matrix{Float64}(ng_sim.Y[:, 1:2]); varnames = ["y1", "y2"])
        v1 = _TSTF_MEM.estimate_var(ts_v2, 1); v2 = _TSTF_MEM.estimate_var(ts_v2, 2)
        Friedman.save_handle(ts_v2, "v2_ts.jld2"; ctx = ctx)
        Friedman.save_handle(v1, "v1.jld2"; ctx = ctx)
        Friedman.save_handle(v2, "v2.jld2"; ctx = ctx)
        ica_id = _TSTF_MEM.identify_fastica(v1; max_iter = 50, rng = rng)
        Friedman.save_handle(ica_id, "ica_id.jld2"; ctx = ctx)
        lms_id = _TSTF_MEM.estimate_lms_svar(v1; n_starts = 1, max_iter = 30, rng = rng)
        Friedman.save_handle(lms_id, "lms_id.jld2"; ctx = ctx)
        ll_gmm = _TSTF_MEM.estimate_lanne_luoto_gmm(v1; n_starts = 1, max_iter = 40, rng = rng)
        Friedman.save_handle(ll_gmm, "ll_gmm.jld2"; ctx = ctx)
        vecm_m = _TSTF_MEM.estimate_vecm(_TSTF_MEM.load_example(:denmark), 2; rank = 1)
        Friedman.save_handle(vecm_m, "vecm_m.jld2"; ctx = ctx)
        z_lp1 = ts_v2.data[:, 1] .+ 0.3 .* randn(rng, size(ts_v2.data, 1))
        z_lp2 = 0.5 .* ts_v2.data[:, 1] .+ 0.5 .* randn(rng, size(ts_v2.data, 1))
        lpiv_over = _TSTF_MEM.estimate_lp_iv(ts_v2, 1, hcat(z_lp1, z_lp2), 2; lags = 1)
        Friedman.save_handle(lpiv_over, "lpiv_over.jld2"; ctx = ctx)

        @testset "1. Unit-Root, Long-Memory, Bubble, Cointegration & Structural-Break Tests" begin
            _tstf_ok("test.adf-2break", Dict{String,Any}("data" => "y_st.jld2", "lags" => "1"), ctx)
            _tstf_ok("test.ng-perron", Dict{String,Any}("data" => "y_st.jld2"), ctx)
            _tstf_ok("test.dfgls", Dict{String,Any}("data" => "y_st.jld2", "lags" => "1"), ctx)
            _tstf_ok("test.ers", Dict{String,Any}("data" => "y_st.jld2"), ctx)
            _tstf_ok("test.lm-unitroot", Dict{String,Any}("data" => "y_st.jld2", "breaks" => 0, "lags" => "1"), ctx)
            _tstf_ok("test.fourier-adf", Dict{String,Any}("data" => "y_st.jld2", "fmax" => 2, "lags" => "1"), ctx)
            _tstf_ok("test.fourier-kpss", Dict{String,Any}("data" => "y_st.jld2", "fmax" => 2, "bandwidth" => 4), ctx)
            _tstf_ok("test.hegy", Dict{String,Any}("data" => "y_seas.jld2", "frequency" => 4, "lags" => "1"), ctx)
            _tstf_ok("test.gph", Dict{String,Any}("data" => "y_st.jld2"), ctx)
            _tstf_ok("test.local-whittle", Dict{String,Any}("data" => "y_st.jld2"), ctx)
            _tstf_ok("test.sadf", Dict{String,Any}("data" => "y_st.jld2", "n_sim" => 20, "lags" => 1), ctx)
            _tstf_ok("test.gsadf", Dict{String,Any}("data" => "y_st.jld2", "n_sim" => 20, "lags" => 1), ctx)
            _tstf_ok("test.variance-ratio", Dict{String,Any}("data" => "y_st.jld2", "periods" => [2, 4], "n_boot" => 20), ctx)
            _tstf_ok("test.unit-root-summary", Dict{String,Any}("data" => "y_st.jld2", "tests" => ["adf", "kpss"]), ctx)
            _tstf_ok("test.stationarity-summary", Dict{String,Any}("handle" => "v1.jld2"), ctx)
            _tstf_err("test.adf", Dict{String,Any}("data" => "y_st.jld2", "lags" => "bogus"), ctx, "usage/invalid-choice")

            _tstf_ok("test.engle-granger", Dict{String,Any}("data" => "coint2.jld2", "depvar" => "y", "lags" => "1"), ctx)
            _tstf_ok("test.phillips-ouliaris", Dict{String,Any}("data" => "coint2.jld2", "depvar" => "y", "bandwidth" => "nw"), ctx)
            _tstf_err("test.engle-granger", Dict{String,Any}("data" => "coint2.jld2", "lags" => "1"), ctx, "usage/missing-required")
            _tstf_err("test.phillips-ouliaris", Dict{String,Any}("data" => "coint2.jld2"), ctx, "usage/missing-required")
            _tstf_ok("test.gregory-hansen", Dict{String,Any}("data" => "coint2.jld2", "lags" => "1"), ctx)
            _tstf_ok("test.bounds", Dict{String,Any}("handle" => "ardl_m.jld2"), ctx)
            _tstf_ok("test.bounds", Dict{String,Any}("handle" => "nardl_m.jld2"), ctx)
            _tstf_ok("test.bounds", Dict{String,Any}("handle" => "nardl_m.jld2", "cv_source" => "narayan"), ctx)

            _tstf_ok("test.andrews", Dict{String,Any}("data" => "reg3.jld2", "depvar" => "y", "indepvars" => ["x"]), ctx)
            _tstf_err("test.andrews", Dict{String,Any}("data" => "reg3.jld2"), ctx, "usage/missing-required")
            _tstf_ok("test.bai-perron", Dict{String,Any}("data" => "reg3.jld2", "depvar" => "y", "indepvars" => ["x"], "max_breaks" => 2), ctx)
            _tstf_err("test.bai-perron", Dict{String,Any}("data" => "reg3.jld2"), ctx, "usage/missing-required")

            # Univariate test.*.col emits auto-selection warning when --col omitted on multi-column data
            env_adf_warn = _tstf_ok("test.adf", Dict{String,Any}("data" => "reg3.jld2", "lags" => "1"), ctx)
            @test !isempty(env_adf_warn.warnings) && any(w -> occursin("y", w), env_adf_warn.warnings)
            env_kpss_warn = _tstf_ok("test.kpss", Dict{String,Any}("data" => "reg3.jld2"), ctx)
            @test !isempty(env_kpss_warn.warnings) && any(w -> occursin("y", w), env_kpss_warn.warnings)
            env_vr_warn = _tstf_ok("test.variance-ratio", Dict{String,Any}("data" => "reg3.jld2", "periods" => [2, 4]), ctx)
            @test !isempty(env_vr_warn.warnings)
            env_adf_1col = _tstf_ok("test.adf", Dict{String,Any}("data" => "y_st.jld2", "lags" => "1"), ctx)
            @test isempty(env_adf_1col.warnings)
            env_adf_exp = _tstf_ok("test.adf", Dict{String,Any}("data" => "reg3.jld2", "col" => "x", "lags" => "1"), ctx)
            @test isempty(env_adf_exp.warnings)
            _tstf_ok("test.chow", Dict{String,Any}("handle" => "reg_ols.jld2", "breaks" => [40]), ctx)
            _tstf_err("test.chow", Dict{String,Any}("handle" => "reg_ols.jld2", "breaks" => Int[]), ctx, "usage/missing-required")
            _tstf_ok("test.nyblom", Dict{String,Any}("handle" => "garch_m.jld2"), ctx)
            _tstf_ok("test.hansen-instability", Dict{String,Any}("handle" => "coint_m.jld2"), ctx)
            _tstf_ok("test.cusum", Dict{String,Any}("handle" => "reg_ols.jld2"), ctx)
            _tstf_ok("test.cusumsq", Dict{String,Any}("handle" => "reg_ols.jld2"), ctx)
            _tstf_ok("test.park-added", Dict{String,Any}("handle" => "coint_m.jld2", "bandwidth" => "nw"), ctx)
        end

        @testset "2. Panel Unit-Root, Panel Coint/Causality, Model Diagnostics, Factor & Classical Tests" begin
            # Panel unit-root (all 9 ops) using :grunfeld PanelData
            for (op, extra) in (
                ("test.llc", Dict{String,Any}("lags" => "1")),
                ("test.ips", Dict{String,Any}("lags" => "1")),
                ("test.hadri", Dict{String,Any}()),
                ("test.hadri", Dict{String,Any}("kernel" => "bartlett", "bandwidth" => 2)),
                ("test.breitung", Dict{String,Any}("lags" => 1)),
                ("test.fisher-panel", Dict{String,Any}("lags" => "1")),
                ("test.pesaran-cips", Dict{String,Any}("lags" => "1")),
                ("test.moon-perron", Dict{String,Any}("n_factors" => "1")),
                ("test.moon-perron", Dict{String,Any}("n_factors" => "1", "trend" => "trend")),
                ("test.panic", Dict{String,Any}("n_factors" => "1")),
                ("test.panic", Dict{String,Any}("n_factors" => "1", "lags" => 1, "trend" => "trend")),
                ("test.panel-unit-root-summary", Dict{String,Any}("n_factors" => "1", "lags" => "1")),
            )
                _tstf_ok(op, merge(Dict{String,Any}("data" => ":grunfeld", "col" => "invest"), extra), ctx)
            end

            # Unbalanced panel time_id alignment & <3 overlap guard
            unbal_csv = joinpath(dir, "unbal_panel.csv")
            open(unbal_csv, "w") do io
                println(io, "id,year,val")
                for yr in 1981:1995; println(io, "1,$(yr),$(Float64(yr) + 0.1)"); end
                for yr in 1986:2000; println(io, "2,$(yr),$(Float64(yr) + 0.2)"); end
                for yr in 1984:1998; println(io, "3,$(yr),$(Float64(yr) + 0.3)"); end
            end
            pd_unbal = Friedman.load_panel_input(unbal_csv; ctx = ctx, id_col = "id", time_col = "year")
            aligned_X = Friedman._tp_panel_col_matrix(pd_unbal, "val")
            @test size(aligned_X) == (10, 3)
            @test aligned_X[1, :] ≈ [1986.1, 1986.2, 1986.3]
            @test aligned_X[end, :] ≈ [1995.1, 1995.2, 1995.3]

            disjoint_csv = joinpath(dir, "disjoint_panel.csv")
            open(disjoint_csv, "w") do io
                println(io, "id,year,val")
                for yr in 1981:1990; println(io, "1,$(yr),$(Float64(yr))"); end
                for yr in 2006:2015; println(io, "2,$(yr),$(Float64(yr))"); end
            end
            _tstf_err("test.llc", Dict{String,Any}("data" => disjoint_csv, "id_col" => "id", "time_col" => "year", "col" => "val"), ctx, "data/validation")
            _tstf_err("test.ips", Dict{String,Any}("data" => disjoint_csv, "id_col" => "id", "time_col" => "year", "col" => "val"), ctx, "data/validation")

            # Panel cointegration, causality & negative weights
            _tstf_ok("test.pedroni", Dict{String,Any}("data" => ":grunfeld", "depvar" => "invest", "indepvars" => ["value"]), ctx)
            _tstf_ok("test.kao", Dict{String,Any}("data" => ":grunfeld", "depvar" => "invest", "indepvars" => ["value"]), ctx)
            _tstf_ok("test.westerlund", Dict{String,Any}("data" => ":grunfeld", "depvar" => "invest", "indepvars" => ["value"], "n_boot" => 15), ctx)
            _tstf_ok("test.fisher-johansen", Dict{String,Any}("data" => ":grunfeld", "cols" => ["invest", "value"], "lags" => 1), ctx)
            _tstf_ok("test.dh-causality", Dict{String,Any}("data" => ":grunfeld", "cause" => "value", "effect" => "invest", "lags" => 1, "n_boot" => 15), ctx)

            _tstf_ok("data.simulate", Dict{String,Any}("dgp" => "staggered_did", "n_obs" => 8, "n_units" => 14, "dgp_params" => Dict("cohorts" => [4, 6])), ctx; save = "sd_nw.jld2")
            sd_obj = Friedman.load_handle("sd_nw.jld2"; ctx = ctx)
            tr_idx = findfirst(v -> occursin("treat", lowercase(v)) || v == "D" || v == "d", sd_obj.varnames)
            _tstf_ok("test.negative-weights", Dict{String,Any}("data" => "sd_nw.jld2", "treatment" => sd_obj.varnames[something(tr_idx, 2)]), ctx)

            # Hausman, LR, LM, Arellano-Bond AR, Granger, RESET, IV & SVAR diagnostics
            pd_g = _TSTF_MEM.load_example(:grunfeld)
            Friedman.save_handle(_TSTF_MEM.estimate_panel_reg(pd_g, "invest", ["value", "capital"]; model = :fe), "p_fe.jld2"; ctx = ctx)
            Friedman.save_handle(_TSTF_MEM.estimate_panel_reg(pd_g, "invest", ["value", "capital"]; model = :re), "p_re.jld2"; ctx = ctx)
            Friedman.save_handle(_TSTF_MEM.estimate_panel_reg(pd_g, "invest", ["value"]; model = :ab, collapse = true), "p_ab.jld2"; ctx = ctx)
            _tstf_ok("test.hausman", Dict{String,Any}("handle1" => "p_fe.jld2", "handle2" => "p_re.jld2"), ctx)
            _tstf_ok("test.lr", Dict{String,Any}("handle1" => "reg_res.jld2", "handle2" => "reg_ols.jld2"), ctx)
            _tstf_ok("test.lm", Dict{String,Any}("handle1" => "v1.jld2", "handle2" => "v2.jld2"), ctx)
            _tstf_ok("test.arellano-bond-ar", Dict{String,Any}("handle" => "p_ab.jld2", "order" => 1), ctx)
            _tstf_ok("test.granger", Dict{String,Any}("handle" => "v1.jld2", "cause" => ["1"], "effect" => "2"), ctx)
            _tstf_ok("test.granger", Dict{String,Any}("handle" => "v1.jld2", "cause" => ["y1"], "effect" => "y2"), ctx)
            _tstf_ok("test.granger", Dict{String,Any}("handle" => "vecm_m.jld2", "cause" => ["LRM"], "effect" => "LRY"), ctx)
            _tstf_err("test.granger", Dict{String,Any}("handle" => "v1.jld2", "cause" => String[], "effect" => "2"), ctx, "usage/missing-required")
            _tstf_err("test.granger", Dict{String,Any}("handle" => "v1.jld2", "cause" => ["no_such"], "effect" => "y2"), ctx, "data/missing-column")
            _tstf_ok("test.reset", Dict{String,Any}("handle" => "reg_ols.jld2"), ctx)
            _tstf_ok("test.sargan", Dict{String,Any}("handle" => "iv_m.jld2"), ctx)
            _tstf_ok("test.sargan", Dict{String,Any}("handle" => "lpiv_over.jld2", "horizon" => 1), ctx)
            _tstf_ok("test.sargan", Dict{String,Any}("handle" => "lpiv_over.jld2", "horizon" => 1, "response" => 2), ctx)
            _tstf_ok("test.anderson-rubin", Dict{String,Any}("handle" => "iv_m.jld2", "beta0" => [1.0]), ctx)
            # M222-16: twoway & driscoll_kraay require PanelIVModel time_ids
            N_ar, T_ar = 10, 6
            gid_ar = repeat(collect(1:N_ar); inner = T_ar)
            tid_ar = repeat(collect(1:T_ar); outer = N_ar)
            px_ar = randn(rng, N_ar * T_ar); pz_ar = randn(rng, N_ar * T_ar); pu_ar = randn(rng, N_ar * T_ar)
            pe_ar = 0.7 .* pz_ar .+ 0.4 .* pu_ar
            py_ar = 0.5 .* px_ar .+ 1.2 .* pe_ar .+ pu_ar
            pd_ar = _TSTF_MEM.PanelData{Float64}(
                hcat(py_ar, px_ar, pe_ar, pz_ar), ["y", "x", "e", "z"], _TSTF_MEM.Yearly,
                ones(Int, 4), gid_ar, tid_ar, nothing, ["u$i" for i in 1:N_ar], N_ar, 4, N_ar * T_ar, true, "piv_ar", Dict{String,String}(), Symbol[], nothing,
            )
            Friedman.save_handle(pd_ar, "pd_ar.jld2"; ctx = ctx)
            _tstf_ok("estimate.regression.panel-iv", Dict{String,Any}("data" => "pd_ar.jld2", "depvar" => "y", "exog" => ["x"], "endog" => ["e"], "instruments" => ["z"], "model" => "fe"), ctx; save = "piv_m.jld2")
            _tstf_ok("test.anderson-rubin", Dict{String,Any}("handle" => "piv_m.jld2", "beta0" => [1.2], "cov_type" => "driscoll_kraay"), ctx)
            _tstf_ok("test.anderson-rubin", Dict{String,Any}("handle" => "piv_m.jld2", "beta0" => [1.2], "cov_type" => "twoway"), ctx)
            _tstf_ok("test.weak-instruments", Dict{String,Any}("handle" => "iv_m.jld2"), ctx)
            _tstf_ok("test.weak-instruments", Dict{String,Any}("f_stats" => [15.2, 4.1]), ctx)
            _tstf_err("test.weak-instruments", Dict{String,Any}(), ctx, "usage/missing-required")
            _tstf_ok("test.overidentification", Dict{String,Any}("handle" => "ica_id.jld2", "var_handle" => "v1.jld2", "n_boot" => 15), ctx)
            _tstf_ok("test.hausman-iia", Dict{String,Any}("handle" => "ml_m.jld2", "omit_category" => 4), ctx)
            _tstf_ok("test.hausman-iia", Dict{String,Any}("handle" => "ml_cl.jld2", "omit_category" => 4, "clusters" => cl_ml), ctx)
            _tstf_err("test.hausman-iia", Dict{String,Any}("handle" => "ml_cl.jld2", "omit_category" => 4), ctx, "spec/invalid")
            _tstf_ok("test.shock-independence", Dict{String,Any}("handle" => "ica_id.jld2", "max_lag" => 3), ctx)
            ctx_g1 = Friedman.ExecutionContext(; request_id = "gng1", cwd = dir, data_root = dir, seed = UInt64(9911), rng = Random.Xoshiro(9911), format = :json)
            ctx_g2 = Friedman.ExecutionContext(; request_id = "gng2", cwd = dir, data_root = dir, seed = UInt64(9911), rng = Random.Xoshiro(9911), format = :json)
            gng1 = _tstf_ok("test.gaussian-vs-nongaussian", Dict{String,Any}("handle" => "v1.jld2"), ctx_g1)
            gng2 = _tstf_ok("test.gaussian-vs-nongaussian", Dict{String,Any}("handle" => "v1.jld2"), ctx_g2)
            @test isequal(gng1.tables[1].columns, gng2.tables[1].columns)
            _tstf_ok("test.fundamentalness", Dict{String,Any}("handle" => "v1.jld2", "max_lag" => 2, "n_boot" => 15), ctx)

            # Normality (5 ops: via VAR handle, RegModel handle, raw data, error)
            for op in ("test.jarque-bera", "test.doornik-hansen", "test.mardia", "test.henze-zirkler", "test.normality-summary")
                _tstf_ok(op, Dict{String,Any}("handle" => "v1.jld2"), ctx)
            end
            _tstf_ok("test.jarque-bera", Dict{String,Any}("handle" => "reg_ols.jld2"), ctx)
            _tstf_ok("test.jarque-bera", Dict{String,Any}("data" => "v2_ts.jld2"), ctx)
            _tstf_err("test.jarque-bera", Dict{String,Any}(), ctx, "usage/missing-required")

            # Serial / ARCH / BDS / White Noise (8 ops)
            for (op, extra) in (
                ("test.ljung-box", Dict{String,Any}("lags" => 4)),
                ("test.ljung-box-squared", Dict{String,Any}("lags" => 4)),
                ("test.box-pierce", Dict{String,Any}("lags" => 4)),
                ("test.arch-lm", Dict{String,Any}("lags" => 2)),
                ("test.durbin-watson", Dict{String,Any}()),
                ("test.sign-bias", Dict{String,Any}()),
                ("test.bds", Dict{String,Any}("embed_dims" => [2], "n_boot" => 15)),
                ("test.bartlett-white-noise", Dict{String,Any}()),
            )
                _tstf_ok(op, merge(Dict{String,Any}("handle" => "reg_ols.jld2"), extra), ctx)
            end
            _tstf_err("test.ljung-box", Dict{String,Any}(), ctx, "usage/missing-required")

            # Regression heteroskedasticity / autocorrelation diagnostics (5 ops, handle + raw data)
            for op in ("test.breusch-godfrey", "test.breusch-pagan", "test.white", "test.glejser", "test.harvey")
                _tstf_ok(op, Dict{String,Any}("handle" => "reg_ols.jld2"), ctx)
            end
            _tstf_ok("test.breusch-pagan", Dict{String,Any}("data" => "reg3.jld2", "resid_col" => "y", "indepvars" => ["x"]), ctx)
            for op in ("test.breusch-godfrey", "test.breusch-pagan", "test.white")
                _tstf_err(op, Dict{String,Any}("data" => "reg3.jld2"), ctx, "usage/missing-required")
            end
            _tstf_err("test.white", Dict{String,Any}(), ctx, "usage/missing-required")

            # Linearity & Forecast evaluation tests (6 ops)
            _tstf_ok("test.hansen-linearity", Dict{String,Any}("data" => "reg3.jld2", "depvar" => "y", "indepvars" => ["x"], "threshold_var" => "q", "n_boot" => 15), ctx)
            _tstf_err("test.hansen-linearity", Dict{String,Any}("data" => "reg3.jld2", "threshold_var" => "q", "n_boot" => 15), ctx, "usage/missing-required")
            _tstf_ok("test.star-linearity", Dict{String,Any}("data" => "reg3.jld2", "col" => "y", "ar_order" => 1, "transition_var" => "x"), ctx)
            _tstf_ok("test.diebold-mariano", Dict{String,Any}("data" => "fc3.jld2", "actual" => "act", "fc1" => "f1", "fc2" => "f2"), ctx)
            _tstf_err("test.diebold-mariano", Dict{String,Any}("data" => "fc3.jld2", "actual" => "act", "fc1" => "f1"), ctx, "usage/missing-required")
            _tstf_err("test.diebold-mariano", Dict{String,Any}("data" => "fc3.jld2"), ctx, "usage/missing-required")
            _tstf_ok("test.clark-west", Dict{String,Any}("data" => "fc3.jld2", "col1" => "f1", "col2" => "f2"), ctx)
            _tstf_err("test.clark-west", Dict{String,Any}("data" => "fc3.jld2", "actual" => "act"), ctx, "usage/missing-required")
            _tstf_err("test.clark-west", Dict{String,Any}("data" => "fc3.jld2"), ctx, "usage/missing-required")
            _tstf_ok("test.mincer-zarnowitz", Dict{String,Any}("data" => "fc3.jld2", "actual" => "act", "forecast" => "f1"), ctx)
            _tstf_ok("test.encompassing", Dict{String,Any}("data" => "fc3.jld2", "actual" => "act", "fc1" => "f1", "fc2" => "f2"), ctx)

            # VECM weak-exogeneity, SVAR hypotheses, Factor/QFM diagnostics
            _tstf_ok("test.weak-exogeneity", Dict{String,Any}("handle" => "vecm_m.jld2", "variables" => ["1"]), ctx)
            _tstf_err("test.weak-exogeneity", Dict{String,Any}("handle" => "vecm_m.jld2", "variables" => String[]), ctx, "usage/missing-required")
            _tstf_ok("test.svar-hypothesis", Dict{String,Any}("handle" => "lms_id.jld2", "hypothesis" => "recursiveness", "n_boot" => 15), ctx)
            _tstf_ok("test.svar-hypothesis", Dict{String,Any}("handle" => "lms_id.jld2", "hypothesis" => "impact_zero", "zeros" => [[1, 2]], "n_boot" => 15), ctx)
            _tstf_err("test.svar-hypothesis", Dict{String,Any}("handle" => "lms_id.jld2", "hypothesis" => "impact_zero", "zeros" => [[1]], "n_boot" => 15), ctx, "usage/invalid-type")
            _tstf_err("test.svar-hypothesis", Dict{String,Any}("handle" => "lms_id.jld2", "hypothesis" => "horizon_irf", "zeros" => [[1, 2]], "n_boot" => 15), ctx, "usage/invalid-type")
            _tstf_ok("test.svar-hypothesis", Dict{String,Any}("handle" => "ll_gmm.jld2", "hypothesis" => "matrix", "restrictions" => [[0.0, 1.0, 0.0, 0.0]], "rhs" => [0.0]), ctx)

            fac_sim = _TSTF_MEM.dgp_dynamic_factors(rng; N = 6, r = 2, p = 1, T = 100, burn = 10)
            ts_fac = _TSTF_MEM.TimeSeriesData(Matrix{Float64}(fac_sim.X); varnames = ["x$i" for i in 1:6])
            Friedman.save_handle(ts_fac, "fac6.jld2"; ctx = ctx)
            pca_m = _TSTF_MEM.estimate_factors(ts_fac, 2)
            qfm_m = _TSTF_MEM.estimate_qfm(ts_fac, 1, [0.25, 0.75]; n_starts = 1, max_iter = 25, rng = rng)
            Friedman.save_handle(pca_m, "pca_m.jld2"; ctx = ctx)
            Friedman.save_handle(qfm_m, "qfm_m.jld2"; ctx = ctx)
            _tstf_ok("test.qfm-spanning", Dict{String,Any}("handle" => "qfm_m.jld2", "pca_handle" => "pca_m.jld2"), ctx)
            _tstf_ok("test.qfm-loading-constancy", Dict{String,Any}("handle" => "qfm_m.jld2", "tau1" => 0.25, "tau2" => 0.75, "n_boot" => 15), ctx)
            _tstf_ok("test.factor-break", Dict{String,Any}("handle" => "pca_m.jld2"), ctx)
            _tstf_ok("test.factor-break", Dict{String,Any}("data" => "fac6.jld2", "n_factors" => 2), ctx)
            _tstf_ok("test.sufficient-information", Dict{String,Any}("handle" => "v1.jld2", "factor_handle" => "pca_m.jld2"), ctx)

            # Classical tests: anova, t (1-sample, 2-col, 2-file), cor (2-col, 2-file), equality
            g_col = Float64[mod1(i, 2) for i in 1:T_s]
            Friedman.save_handle(_TSTF_MEM.CrossSectionData(hcat(y_reg, g_col, x_reg); varnames = ["val", "grp", "x"]), "cls3.jld2"; ctx = ctx)
            _tstf_ok("test.anova", Dict{String,Any}("data" => "cls3.jld2", "value_col" => "val", "group_col" => "grp"), ctx)
            _tstf_ok("test.t", Dict{String,Any}("data" => "cls3.jld2", "col1" => "val", "mu" => 0.0), ctx)
            t2_0 = _tstf_ok("test.t", Dict{String,Any}("data" => "cls3.jld2", "col1" => "val", "col2" => "x"), ctx)
            t2_1 = _tstf_ok("test.t", Dict{String,Any}("data" => "cls3.jld2", "col1" => "val", "col2" => "x", "mu" => 1.0), ctx)
            @test t2_0.tables[1].columns != t2_1.tables[1].columns
            tp_0 = _tstf_ok("test.t", Dict{String,Any}("data" => "cls3.jld2", "col1" => "val", "data2" => "cls3.jld2", "col2" => "x", "paired" => true), ctx)
            tp_1 = _tstf_ok("test.t", Dict{String,Any}("data" => "cls3.jld2", "col1" => "val", "data2" => "cls3.jld2", "col2" => "x", "paired" => true, "mu" => 0.5), ctx)
            @test tp_0.tables[1].columns != tp_1.tables[1].columns
            _tstf_ok("test.cor", Dict{String,Any}("data" => "cls3.jld2", "col1" => "val", "col2" => "x"), ctx)
            _tstf_ok("test.cor", Dict{String,Any}("data" => "cls3.jld2", "col1" => "val", "data2" => "cls3.jld2", "col2" => "x", "method" => "spearman"), ctx)
            _tstf_ok("test.equality", Dict{String,Any}("data" => "cls3.jld2", "value_col" => "val", "group_col" => "grp", "test" => "mann_whitney"), ctx)
            bad_na_csv = joinpath(dir, "anova_na.csv")
            write(bad_na_csv, "val,grp\n1.0,A\nNA,A\n2.0,B\n3.0,B\n")
            _tstf_err("test.anova", Dict{String,Any}("data" => bad_na_csv, "value_col" => "val", "group_col" => "grp"), ctx, "data/validation")
            bad_str_csv = joinpath(dir, "eq_str.csv")
            write(bad_str_csv, "val,grp\n1.0,A\noops,A\n2.0,B\n3.0,B\n")
            _tstf_err("test.equality", Dict{String,Any}("data" => bad_str_csv, "value_col" => "val", "group_col" => "grp", "test" => "mann_whitney"), ctx, "data/validation")
        end
    end
end
