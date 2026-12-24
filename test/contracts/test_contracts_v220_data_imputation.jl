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

const _V22D_MEM = MacroEconometricModels

function _v22d_ok(
    op_id::String,
    params::Dict{String,Any},
    ctx::Friedman.ExecutionContext;
    save = nothing,
    save_plot = nothing,
)
    env = Friedman.execute_op(op_id, params, ctx; save = save, save_plot = save_plot)
    env.status != "ok" && @warn "v220 data op failed" op_id params err = env.error
    @test env.status == "ok"
    @test env.op == op_id
    @test env.error === nothing
    parsed = assert_envelope_v2(Friedman.render_output(env, ctx))
    @test parsed["status"] == "ok"
    @test parsed["op"] == op_id
    return env, parsed
end

function _v22d_check_roundtrip(
    op_id::String,
    fname::String,
    @nospecialize(obj),
    dir::AbstractString,
    ctx::Friedman.ExecutionContext,
)
    if hasmethod(_V22D_MEM.report, Tuple{IO,typeof(obj)})
        env_r, _ = _v22d_ok("report", Dict{String,Any}("handle" => fname, "backend" => "text"), ctx)
        @test haskey(env_r.reports, "text")
        rep_ref = assert_report_parity(obj, env_r.reports["text"]; backend = :text)
        assert_jld2_roundtrip(obj, dir; expected_report = rep_ref)
    else
        assert_jld2_roundtrip(obj, dir; check_report = false)
    end
    assert_refs_catalog_parity(op_id, obj)
    return nothing
end

@testset "Contracts: MacroEconometricModels v2.2.0 Data, Imputation, MI, Transform & State-Space" begin
    mktempdir() do dir
        ctx = Friedman.ExecutionContext(;
            request_id = "v22d",
            cwd = dir,
            data_root = dir,
            seed = UInt64(22001),
            rng = Random.Xoshiro(22001),
        )

        # Shared real bundled micro datasets (trimmed copies keep runtime fast)
        den_full = _V22D_MEM.load_example(:denmark)
        den3 = _V22D_MEM.keep_vars(den_full, ["LRM", "LRY", "LPY"])
        Friedman.save_handle(den3, "den3.jld2"; ctx = ctx)

        den_nan_mat = copy(den3.data)
        den_nan_mat[6, 1] = NaN
        den_nan_mat[12, 2] = NaN
        den_nan_mat[20, 3] = NaN
        den_nan = _V22D_MEM.TimeSeriesData(
            den_nan_mat;
            varnames = copy(den3.varnames),
            frequency = den3.frequency,
            dates = copy(den3.dates),
            tcode = copy(den3.tcode),
        )
        Friedman.save_handle(den_nan, "den_nan.jld2"; ctx = ctx)

        sl = _V22D_MEM.load_example(:stackloss)
        Friedman.save_handle(sl, "sl.jld2"; ctx = ctx)
        sl_v1 = sl.varnames[1]

        mroz = _V22D_MEM.load_example(:mroz)
        mroz_sub = _V22D_MEM.subset_data(mroz, collect(1:60); vars = ["inlf", "kidslt6", "age", "educ"])
        Friedman.save_handle(mroz_sub, "mroz_sub.jld2"; ctx = ctx)

        grun = _V22D_MEM.load_example(:grunfeld)
        Friedman.save_handle(grun, "grun.jld2"; ctx = ctx)
        mpdta = _V22D_MEM.load_example(:mpdta)
        Friedman.save_handle(mpdta, "mpdta.jld2"; ctx = ctx)

        @testset "1. Data ergonomics & cross-section feature engineering (11 ops)" begin
            lbls = String["obs_$(i)" for i in 1:sl.N_obs]
            _v22d_ok("data.set-labels", Dict{String,Any}("handle" => "sl.jld2", "labels" => lbls), ctx; save = "sl_lbl.jld2")
            @test Friedman.load_handle("sl_lbl.jld2"; ctx = ctx).obs_labels == lbls
            _v22d_ok("data.set-labels", Dict{String,Any}("handle" => "sl_lbl.jld2", "labels" => String[]), ctx; save = "sl_unlbl.jld2")
            @test isempty(something(Friedman.load_handle("sl_unlbl.jld2"; ctx = ctx).obs_labels, String[]))

            wts = Float64[1.0 + 0.05 * i for i in 1:sl.N_obs]
            _v22d_ok("data.set-weights", Dict{String,Any}("handle" => "sl.jld2", "weights" => wts), ctx; save = "sl_wt.jld2")
            @test isapprox(Friedman.load_handle("sl_wt.jld2"; ctx = ctx).weights, wts; atol = 1e-12)
            _v22d_ok("data.set-weights", Dict{String,Any}("handle" => "sl_wt.jld2", "clear" => true), ctx; save = "sl_unwt.jld2")
            @test Friedman.load_handle("sl_unwt.jld2"; ctx = ctx).weights === nothing

            _v22d_ok("data.drop-missing", Dict{String,Any}("handle" => "den_nan.jld2"), ctx; save = "den_dropm.jld2")
            den_dropm = Friedman.load_handle("den_dropm.jld2"; ctx = ctx)
            @test den_dropm.T_obs == den3.T_obs - 3
            @test all(isfinite, den_dropm.data)

            _v22d_ok("data.subset", Dict{String,Any}(
                "handle" => "den3.jld2", "row_range" => [1, 20], "vars" => ["LRM", "LRY"],
            ), ctx; save = "den_sub_rr.jld2")
            @test size(Friedman.load_handle("den_sub_rr.jld2"; ctx = ctx).data) == (20, 2)

            _v22d_ok("data.subset", Dict{String,Any}("handle" => "den3.jld2", "rows" => [1, 3, 5, 7]), ctx; save = "den_sub_r.jld2")
            @test Friedman.load_handle("den_sub_r.jld2"; ctx = ctx).T_obs == 4

            _v22d_ok("data.subset", Dict{String,Any}(
                "handle" => "den3.jld2", "start_date" => "1975Q1", "end_date" => "1978Q4",
            ), ctx; save = "den_sub_dt.jld2")
            @test Friedman.load_handle("den_sub_dt.jld2"; ctx = ctx).T_obs == 16

            _v22d_ok("data.subset", Dict{String,Any}(
                "handle" => "grun.jld2", "kind" => "panel", "entities" => [grun.group_names[1], grun.group_names[2]],
            ), ctx; save = "grun_sub_e.jld2")
            @test Friedman.load_handle("grun_sub_e.jld2"; ctx = ctx).n_groups == 2

            _v22d_ok("data.keep-vars", Dict{String,Any}("handle" => "den3.jld2", "vars" => ["LRM", "LRY"]), ctx; save = "den_kv.jld2")
            @test Friedman.load_handle("den_kv.jld2"; ctx = ctx).varnames == ["LRM", "LRY"]

            _v22d_ok("data.drop-vars", Dict{String,Any}("handle" => "den3.jld2", "vars" => ["LPY"]), ctx; save = "den_dv.jld2")
            @test Friedman.load_handle("den_dv.jld2"; ctx = ctx).varnames == ["LRM", "LRY"]

            _v22d_ok("data.rename-vars", Dict{String,Any}(
                "handle" => "den_kv.jld2", "mapping" => Dict("LRM" => "m2", "LRY" => "gdp"),
            ), ctx; save = "den_ren_m.jld2")
            @test Friedman.load_handle("den_ren_m.jld2"; ctx = ctx).varnames == ["m2", "gdp"]

            _v22d_ok("data.rename-vars", Dict{String,Any}(
                "handle" => "den_kv.jld2", "names" => ["a", "b"],
            ), ctx; save = "den_ren_n.jld2")
            @test Friedman.load_handle("den_ren_n.jld2"; ctx = ctx).varnames == ["a", "b"]

            _v22d_ok("data.encode-dummies", Dict{String,Any}(
                "handle" => "mroz_sub.jld2", "kind" => "cross-section", "cols" => ["kidslt6"], "drop_first" => true,
            ), ctx; save = "mroz_dum.jld2")
            @test Friedman.load_handle("mroz_dum.jld2"; ctx = ctx).n_vars >= mroz_sub.n_vars

            _v22d_ok("data.add-interactions", Dict{String,Any}(
                "handle" => "den3.jld2", "pairs" => Any[Any["LRM", "LRY"], "LRY:LPY"], "center" => true,
            ), ctx; save = "den_int.jld2")
            @test Friedman.load_handle("den_int.jld2"; ctx = ctx).n_vars == 5

            _v22d_ok("data.add-polynomials", Dict{String,Any}(
                "handle" => "den3.jld2", "vars" => ["LRM"], "degree" => 2, "orthogonal" => true,
            ), ctx; save = "den_poly.jld2")
            @test Friedman.load_handle("den_poly.jld2"; ctx = ctx).n_vars == 4

            _v22d_ok("data.bin-quantiles", Dict{String,Any}(
                "handle" => "sl.jld2", "kind" => "cross-section", "var" => sl_v1, "n_bins" => 4, "labels" => "index",
            ), ctx; save = "sl_bin_idx.jld2")
            @test Friedman.load_handle("sl_bin_idx.jld2"; ctx = ctx).n_vars == sl.n_vars + 1
            _v22d_ok("data.bin-quantiles", Dict{String,Any}(
                "handle" => "sl.jld2", "kind" => "cross-section", "var" => sl_v1, "n_bins" => 4, "labels" => "midpoint",
            ), ctx; save = "sl_bin_mid.jld2")
            @test Friedman.load_handle("sl_bin_mid.jld2"; ctx = ctx).n_vars == sl.n_vars + 1
        end

        @testset "2. Panel ops (8 ops), data.balance (4 modes) & panel lag/lead/diff --step" begin
            p0 = string(first(grun.time_id))
            _v22d_ok("data.panel.slice", Dict{String,Any}("handle" => "grun.jld2", "period" => p0), ctx; save = "p_slice.jld2")
            @test Friedman.load_handle("p_slice.jld2"; ctx = ctx) isa _V22D_MEM.CrossSectionData

            _v22d_ok("data.panel.collapse", Dict{String,Any}(
                "handle" => "grun.jld2", "by" => "group", "stats" => ["mean", "std"],
            ), ctx; save = "p_col.jld2")
            @test Friedman.load_handle("p_col.jld2"; ctx = ctx).n_vars == 2 * grun.n_vars

            _v22d_ok("data.panel.within", Dict{String,Any}("handle" => "grun.jld2", "effect" => "twoway"), ctx; save = "p_wi.jld2")
            p_wi = Friedman.load_handle("p_wi.jld2"; ctx = ctx)
            @test p_wi isa _V22D_MEM.PanelData && abs(mean(p_wi.data[:, 1])) < 1e-8

            _v22d_ok("data.panel.between", Dict{String,Any}("handle" => "grun.jld2"), ctx; save = "p_bt.jld2")
            @test Friedman.load_handle("p_bt.jld2"; ctx = ctx) isa _V22D_MEM.CrossSectionData

            _v22d_ok("data.panel.fod", Dict{String,Any}("handle" => "grun.jld2"), ctx; save = "p_fod.jld2")
            @test Friedman.load_handle("p_fod.jld2"; ctx = ctx) isa _V22D_MEM.PanelData

            _v22d_ok("data.panel.mundlak", Dict{String,Any}("handle" => "grun.jld2"), ctx; save = "p_mun.jld2")
            @test Friedman.load_handle("p_mun.jld2"; ctx = ctx).n_vars == 2 * grun.n_vars

            _v22d_ok("data.panel.event-time", Dict{String,Any}("handle" => "mpdta.jld2"), ctx; save = "mp_et.jld2")
            @test "event_time" in Friedman.load_handle("mp_et.jld2"; ctx = ctx).varnames

            _v22d_ok("data.panel.event-indicators", Dict{String,Any}(
                "handle" => "mpdta.jld2", "window_start" => -2, "window_end" => 2, "ref" => -1,
            ), ctx; save = "mp_ei.jld2")
            @test Friedman.load_handle("mp_ei.jld2"; ctx = ctx).n_vars > mpdta.n_vars

            # Unbalanced panel derived from :grunfeld (drop row 1 from firm 1)
            grun_unb = _V22D_MEM.subset_data(grun, collect(2:grun.T_obs))
            Friedman.save_handle(grun_unb, "grun_unb.jld2"; ctx = ctx)
            for meth in ("intersect", "inner", "complete_groups", "pad_nan")
                sn = "grun_bal_$(meth).jld2"
                _v22d_ok("data.balance", Dict{String,Any}(
                    "handle" => "grun_unb.jld2", "kind" => "panel", "method" => meth,
                ), ctx; save = sn)
                @test Friedman.load_handle(sn; ctx = ctx) isa _V22D_MEM.PanelData
            end

            pv1 = grun.varnames[1]
            for st in ("unit", "auto")
                for op in ("data.panel.lag", "data.panel.lead", "data.panel.diff")
                    _v22d_ok(op, Dict{String,Any}(
                        "handle" => "grun.jld2", "var" => pv1, "order" => 1, "step" => st,
                    ), ctx)
                end
            end
        end

        @testset "3. Outliers, MissingDiagnostics, Imputation, MI, MCAR & Wald-MI (10 ops + plots)" begin
            den_out_mat = copy(den3.data)
            den_out_mat[10, 1] = den_out_mat[10, 1] + 50.0
            den_out = _V22D_MEM.TimeSeriesData(
                den_out_mat; varnames = copy(den3.varnames), frequency = den3.frequency, dates = copy(den3.dates),
            )
            Friedman.save_handle(den_out, "den_out.jld2"; ctx = ctx)

            _v22d_ok("data.outliers", Dict{String,Any}(
                "handle" => "den_out.jld2", "method" => "iqr", "threshold" => 3.0,
            ), ctx; save = "out_diag.jld2")
            out_diag = Friedman.load_handle("out_diag.jld2"; ctx = ctx)
            @test out_diag isa _V22D_MEM.OutlierDiagnostic
            _v22d_check_roundtrip("data.outliers", "out_diag.jld2", out_diag, dir, ctx)

            for act in ("clip", "nan", "median")
                _v22d_ok("data.clean-outliers", Dict{String,Any}(
                    "handle" => "den_out.jld2", "method" => "iqr", "threshold" => 3.0, "action" => act,
                ), ctx)
            end

            _v22d_ok("data.winsorize", Dict{String,Any}(
                "handle" => "den_out.jld2", "lower" => 0.05, "upper" => 0.95,
            ), ctx; save = "den_win.jld2")
            @test Friedman.load_handle("den_win.jld2"; ctx = ctx).data[10, 1] < den_out_mat[10, 1]

            _v22d_ok("data.trim", Dict{String,Any}(
                "handle" => "den_out.jld2", "lower" => 0.05, "upper" => 0.95, "drop_rows" => false,
            ), ctx; save = "den_trim.jld2")
            @test any(isnan, Friedman.load_handle("den_trim.jld2"; ctx = ctx).data)

            _v22d_ok("data.diagnose-missing", Dict{String,Any}("handle" => "den_nan.jld2"), ctx; save = "miss_diag.jld2")
            miss_diag = Friedman.load_handle("miss_diag.jld2"; ctx = ctx)
            @test miss_diag isa _V22D_MEM.MissingDiagnostic
            _v22d_check_roundtrip("data.diagnose-missing", "miss_diag.jld2", miss_diag, dir, ctx)
            md_plots = assert_plot_export(miss_diag, joinpath(dir, "plt_md"); formats = (:svg,))
            @test isfile(md_plots[:svg].path)
            _v22d_ok("plot", Dict{String,Any}("handle" => "miss_diag.jld2", "out" => "miss_diag.svg"), ctx)
            @test isfile(joinpath(dir, "miss_diag.svg"))

            _v22d_ok("data.impute", Dict{String,Any}(
                "handle" => "den_nan.jld2", "method" => "linear", "return_result" => true,
            ), ctx; save = "imp_res.jld2")
            imp_res = Friedman.load_handle("imp_res.jld2"; ctx = ctx)
            @test imp_res isa _V22D_MEM.ImputationResult
            @test all(isfinite, imp_res.data.data)
            _v22d_check_roundtrip("data.impute", "imp_res.jld2", imp_res, dir, ctx)
            ir_plots = assert_plot_export(imp_res, joinpath(dir, "plt_ir"); formats = (:svg,))
            @test isfile(ir_plots[:svg].path)
            _v22d_ok("plot", Dict{String,Any}("handle" => "imp_res.jld2", "out" => "imp_res.svg"), ctx)
            @test isfile(joinpath(dir, "imp_res.svg"))

            _v22d_ok("data.impute", Dict{String,Any}("handle" => "den_nan.jld2", "method" => "auto"), ctx; save = "imp_auto.jld2")
            @test Friedman.load_handle("imp_auto.jld2"; ctx = ctx) isa _V22D_MEM.TimeSeriesData

            _v22d_ok("data.impute-multiple", Dict{String,Any}(
                "handle" => "den_nan.jld2", "n_imputations" => 3, "method" => "hot_deck", "threaded" => false,
            ), ctx; save = "mi_res.jld2")
            mi_res = Friedman.load_handle("mi_res.jld2"; ctx = ctx)
            @test mi_res isa _V22D_MEM.MultipleImputationData && mi_res.m == 3
            _v22d_check_roundtrip("data.impute-multiple", "mi_res.jld2", mi_res, dir, ctx)

            mi_handles = String[]
            for i in 1:mi_res.m
                di = mi_res.datasets[i]
                X_i = hcat(ones(Float64, size(di.data, 1)), di.data[:, 2:3])
                reg_i = _V22D_MEM.estimate_reg(di.data[:, 1], X_i; varnames = ["const", "LRY", "LPY"])
                hn = "mi_reg_$(i).jld2"
                Friedman.save_handle(reg_i, hn; ctx = ctx)
                push!(mi_handles, hn)
            end
            _v22d_ok("data.pool-mi", Dict{String,Any}("handles" => mi_handles, "conf_level" => 0.95), ctx; save = "mi_pool.jld2")
            mi_pool = Friedman.load_handle("mi_pool.jld2"; ctx = ctx)
            @test mi_pool isa _V22D_MEM.MIPooledModel && length(mi_pool.beta) == 3
            _v22d_check_roundtrip("data.pool-mi", "mi_pool.jld2", mi_pool, dir, ctx)

            _v22d_ok("test.mcar", Dict{String,Any}("data" => "den_nan.jld2"), ctx; save = "mcar.jld2")
            _v22d_ok("test.mcar", Dict{String,Any}("handle" => "den_nan.jld2"), ctx)
            mcar_obj = Friedman.load_handle("mcar.jld2"; ctx = ctx)
            @test mcar_obj isa _V22D_MEM.MCARTestResult
            _v22d_check_roundtrip("test.mcar", "mcar.jld2", mcar_obj, dir, ctx)

            _v22d_ok("test.wald-mi", Dict{String,Any}("handle" => "mi_pool.jld2", "indices" => [2]), ctx; save = "wmi_idx.jld2")
            wmi_obj = Friedman.load_handle("wmi_idx.jld2"; ctx = ctx)
            @test wmi_obj isa _V22D_MEM.MIWaldTestResult
            _v22d_check_roundtrip("test.wald-mi", "wmi_idx.jld2", wmi_obj, dir, ctx)

            _v22d_ok("test.wald-mi", Dict{String,Any}(
                "handle" => "mi_pool.jld2",
                "restriction_matrix" => Any[Any[0.0, 1.0, 0.0]],
                "restriction_rhs" => [0.0],
            ), ctx; save = "wmi_R.jld2")
            @test Friedman.load_handle("wmi_R.jld2"; ctx = ctx) isa _V22D_MEM.MIWaldTestResult
        end

        @testset "4. Reversible DataTransform (incl. VARForecast & IRF invert) & TS features (16 ops)" begin
            _v22d_ok("data.scale", Dict{String,Any}(
                "handle" => "den3.jld2", "method" => "zscore", "save_transform" => "tr_scale.jld2",
            ), ctx; save = "den_scaled.jld2")
            tr_scale = Friedman.load_handle("tr_scale.jld2"; ctx = ctx)
            @test tr_scale isa _V22D_MEM.DataTransform
            _v22d_check_roundtrip("data.scale", "tr_scale.jld2", tr_scale, dir, ctx)

            _v22d_ok("data.scale", Dict{String,Any}(
                "handle" => "den3.jld2", "method" => "minmax", "return_transform" => true,
            ), ctx; save = "tr_mm.jld2")
            @test Friedman.load_handle("tr_mm.jld2"; ctx = ctx) isa _V22D_MEM.DataTransform

            _v22d_ok("data.demean", Dict{String,Any}(
                "handle" => "den3.jld2", "save_transform" => "tr_demean.jld2",
            ), ctx; save = "den_dm.jld2")
            _v22d_ok("data.detrend", Dict{String,Any}(
                "handle" => "den3.jld2", "degree" => 1, "save_transform" => "tr_detr.jld2",
            ), ctx; save = "den_detr.jld2")
            _v22d_ok("data.rebase", Dict{String,Any}(
                "handle" => "den3.jld2", "base" => "1", "base_value" => 100.0,
            ), ctx; save = "den_reb.jld2")
            @test all(x -> isapprox(x, 100.0; atol = 1e-10), Friedman.load_handle("den_reb.jld2"; ctx = ctx).data[1, :])

            _v22d_ok("data.transform-tcode", Dict{String,Any}(
                "handle" => "den3.jld2", "tcodes" => [2, 2, 2], "save_transform" => "tr_tc.jld2",
            ), ctx; save = "den_tc.jld2")

            _v22d_ok("data.compose-transforms", Dict{String,Any}(
                "transforms" => ["tr_demean.jld2", "tr_scale.jld2"],
            ), ctx; save = "tr_comp.jld2")
            @test Friedman.load_handle("tr_comp.jld2"; ctx = ctx) isa _V22D_MEM.DataTransform

            _v22d_ok("data.apply-transform", Dict{String,Any}(
                "handle" => "den3.jld2", "transform" => "tr_scale.jld2",
            ), ctx; save = "den_reapp.jld2")
            den_scaled = Friedman.load_handle("den_scaled.jld2"; ctx = ctx)
            @test isapprox(Friedman.load_handle("den_reapp.jld2"; ctx = ctx).data, den_scaled.data; atol = 1e-10)

            _v22d_ok("data.invert-transform", Dict{String,Any}(
                "handle" => "den_scaled.jld2", "transform" => "tr_scale.jld2",
            ), ctx; save = "den_inv.jld2")
            @test isapprox(Friedman.load_handle("den_inv.jld2"; ctx = ctx).data, den3.data; atol = 1e-10)

            vfit_sc = _V22D_MEM.estimate_var(den_scaled, 1)
            fc_sc = _V22D_MEM.forecast(vfit_sc, 4)
            irf_sc = _V22D_MEM.irf(vfit_sc, 4)
            Friedman.save_handle(fc_sc, "fc_sc.jld2"; ctx = ctx)
            Friedman.save_handle(irf_sc, "irf_sc.jld2"; ctx = ctx)

            _v22d_ok("data.invert-transform", Dict{String,Any}(
                "handle" => "fc_sc.jld2", "transform" => "tr_scale.jld2", "kind" => "levels",
            ), ctx; save = "fc_inv.jld2")
            @test Friedman.load_handle("fc_inv.jld2"; ctx = ctx) isa _V22D_MEM.VARForecast

            _v22d_ok("data.invert-transform", Dict{String,Any}(
                "handle" => "irf_sc.jld2", "transform" => "tr_scale.jld2", "kind" => "irf",
            ), ctx; save = "irf_inv.jld2")
            @test Friedman.load_handle("irf_inv.jld2"; ctx = ctx) isa _V22D_MEM.ImpulseResponse

            _v22d_ok("data.lag", Dict{String,Any}("handle" => "den3.jld2", "lags" => [1, 2]), ctx)
            _v22d_ok("data.lead", Dict{String,Any}("handle" => "den3.jld2", "leads" => [1]), ctx)
            _v22d_ok("data.diff", Dict{String,Any}("handle" => "den3.jld2", "lag" => 1, "order" => 1), ctx)
            _v22d_ok("data.growth", Dict{String,Any}("handle" => "den3.jld2", "growth_kind" => "pct"), ctx)
            _v22d_ok("data.rolling-stats", Dict{String,Any}("handle" => "den3.jld2", "window" => 4, "stat" => "mean"), ctx)
            _v22d_ok("data.rolling-corr", Dict{String,Any}(
                "handle" => "den3.jld2", "var1" => "LRM", "var2" => "LRY", "window" => 6,
            ), ctx)
            _v22d_ok("data.cumulate", Dict{String,Any}("handle" => "den3.jld2", "op" => "sum"), ctx)
            _v22d_ok("data.ratio", Dict{String,Any}("handle" => "den3.jld2", "num" => "LRM", "den" => "LRY"), ctx)
        end

        @testset "5. Frequency conversion, alignment & ragged-edge ops (7 ops)" begin
            nsa_m = _V22D_MEM.subset_data(_V22D_MEM.load_example(:us_nsa), collect(1:36))
            nsa_q = _V22D_MEM.subset_data(_V22D_MEM.load_example(:us_nsa; frequency = :quarterly), collect(1:16))
            Friedman.save_handle(nsa_m, "nsa_m.jld2"; ctx = ctx)
            Friedman.save_handle(nsa_q, "nsa_q.jld2"; ctx = ctx)

            _v22d_ok("data.aggregate-freq", Dict{String,Any}(
                "handle" => "nsa_m.jld2", "target" => "quarterly", "agg" => "mean",
            ), ctx; save = "agg_q.jld2")
            @test Friedman.load_handle("agg_q.jld2"; ctx = ctx).frequency == _V22D_MEM.Quarterly

            _v22d_ok("data.disaggregate-freq", Dict{String,Any}(
                "handle" => "nsa_q.jld2", "target" => "monthly", "method" => "denton_cholette",
            ), ctx; save = "disagg_m.jld2")
            @test Friedman.load_handle("disagg_m.jld2"; ctx = ctx).frequency == _V22D_MEM.Monthly

            den_a = _V22D_MEM.subset_data(den3, collect(1:20); vars = ["LRM"])
            den_b = _V22D_MEM.subset_data(den3, collect(5:25); vars = ["LRY"])
            Friedman.save_handle(den_a, "den_a.jld2"; ctx = ctx)
            Friedman.save_handle(den_b, "den_b.jld2"; ctx = ctx)
            _v22d_ok("data.align", Dict{String,Any}(
                "handles" => ["den_a.jld2", "den_b.jld2"], "join" => "inner",
            ), ctx; save = "den_al.jld2")
            @test Friedman.load_handle("den_al.jld2"; ctx = ctx).T_obs == 16

            rag_mat = copy(den3.data)
            rag_mat[1:2, 1] .= NaN
            rag_mat[15, 3] = NaN
            rag_mat[(end - 1):end, 2] .= NaN
            den_rag = _V22D_MEM.TimeSeriesData(
                rag_mat; varnames = copy(den3.varnames), frequency = den3.frequency, dates = copy(den3.dates),
            )
            Friedman.save_handle(den_rag, "den_rag.jld2"; ctx = ctx)

            _v22d_ok("data.ragged-edge", Dict{String,Any}("handle" => "den_rag.jld2"), ctx; save = "rag_sum.jld2")
            rag_sum = Friedman.load_handle("rag_sum.jld2"; ctx = ctx)
            @test rag_sum isa _V22D_MEM.RaggedEdgeSummary
            _v22d_check_roundtrip("data.ragged-edge", "rag_sum.jld2", rag_sum, dir, ctx)

            _v22d_ok("data.trim-ragged-edge", Dict{String,Any}("handle" => "den_rag.jld2", "mode" => "balanced_core"), ctx; save = "rag_bc.jld2")
            @test Friedman.load_handle("rag_bc.jld2"; ctx = ctx).T_obs == den3.T_obs - 4
            _v22d_ok("data.trim-ragged-edge", Dict{String,Any}("handle" => "den_rag.jld2", "mode" => "all_missing"), ctx)

            _v22d_ok("data.extract-balanced", Dict{String,Any}("handle" => "den_rag.jld2"), ctx; save = "rag_ex.jld2")
            @test all(isfinite, Friedman.load_handle("rag_ex.jld2"; ctx = ctx).data)

            _v22d_ok("data.pad-horizon", Dict{String,Any}("handle" => "den3.jld2", "horizon" => 4), ctx; save = "den_pad.jld2")
            den_pad = Friedman.load_handle("den_pad.jld2"; ctx = ctx)
            @test den_pad.T_obs == den3.T_obs + 4
            @test all(isnan, den_pad.data[(end - 3):end, :])
        end

        @testset "6. State-space v2.2.0 ops: estimate.timeseries.bsm & sim-smooth" begin
            nsa_q48 = _V22D_MEM.subset_data(_V22D_MEM.load_example(:us_nsa; frequency = :quarterly), collect(1:48))
            Friedman.save_handle(nsa_q48, "nsa_q48.jld2"; ctx = ctx)

            _v22d_ok("estimate.timeseries.bsm", Dict{String,Any}(
                "data" => "nsa_q48.jld2", "seasonal_period" => 4, "seasonal" => "dummy", "max_iter" => 100,
            ), ctx; save = "bsm.jld2")
            bsm_obj = Friedman.load_handle("bsm.jld2"; ctx = ctx)
            @test bsm_obj isa _V22D_MEM.StateSpaceModel
            _v22d_check_roundtrip("estimate.timeseries.bsm", "bsm.jld2", bsm_obj, dir, ctx)

            _, env_ss_h = _v22d_ok("estimate.timeseries.sim-smooth", Dict{String,Any}(
                "handle" => "bsm.jld2", "n_draws" => 3, "draw_obs" => true,
            ), ctx)
            tbl_names_h = String[String(t["name"]) for t in env_ss_h["tables"]]
            @test "states_mean" in tbl_names_h && "states_draw1" in tbl_names_h && "obs_mean" in tbl_names_h

            y_obs = Any[
                Any[1.0, 1.2, 1.4, 1.1, nothing, 1.3, 1.5, 1.6],
                Any[0.5, 0.7, nothing, 0.8, 0.9, 1.0, 0.8, 1.1],
            ]
            spec_ss = Dict{String,Any}(
                "Y" => y_obs,
                "Z" => Any[Any[1.0, 0.2], Any[0.0, 1.0]],
                "T" => Any[Any[0.7, 0.1], Any[0.0, 0.6]],
                "R" => Any[Any[1.0, 0.0], Any[0.0, 1.0]],
                "H" => Any[Any[0.3, 0.0], Any[0.0, 0.25]],
                "Q" => Any[Any[0.2, 0.0], Any[0.0, 0.15]],
                "a1" => [0.0, 0.0],
                "P1" => Any[Any[0.5, 0.0], Any[0.0, 0.5]],
            )
            _, env_ss_s = _v22d_ok("estimate.timeseries.sim-smooth", Dict{String,Any}(
                "spec" => spec_ss, "n_draws" => 3, "draw_obs" => true, "antithetic" => false,
            ), ctx)
            tbl_names_s = String[String(t["name"]) for t in env_ss_s["tables"]]
            @test "states_mean" in tbl_names_s && "obs_mean" in tbl_names_s
            obs_tbl = first(t for t in env_ss_s["tables"] if String(t["name"]) == "obs_mean")
            @test isapprox(Float64(obs_tbl["columns"]["mean"][1]), 1.0; atol = 1e-10)
        end
    end
end
