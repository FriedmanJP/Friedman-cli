# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using LinearAlgebra
using Friedman
using MacroEconometricModels

const _DMI_MEM = MacroEconometricModels

function _dmi_ctx(dir::String; seed::UInt64 = UInt64(20260410))
    return Friedman.ExecutionContext(; request_id = "dmi", cwd = dir, data_root = dir, seed = seed, format = :json)
end

function _dmi_ok(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext; save::Union{Nothing,String} = nothing)
    env = Friedman.execute_op(op_id, params, ctx; save = save)
    env.status != "ok" && @warn "DMI op failed" op_id params err = env.error
    @test env.status == "ok"
    return env
end

function _dmi_err(op_id::String, params::Dict{String,Any}, ctx::Friedman.ExecutionContext, expected_code::String)
    env = Friedman.execute_op(op_id, params, ctx)
    @test env.status == "error"
    env.error !== nothing && @test env.error.code == expected_code
    return env
end

function _dmi_make_mrio_iodata()
    Z = Float64[
        10.0  4.0  2.0  1.0;
         3.0 12.0  1.0  2.0;
         2.0  1.0 11.0  3.0;
         1.0  2.0  4.0 10.0
    ]
    Y = Float64[
        20.0  3.0;
        15.0  4.0;
         2.0 22.0;
         3.0 18.0
    ]
    x = vec(sum(Z, dims = 2)) .+ vec(sum(Y, dims = 2))
    va = reshape(x .- vec(sum(Z, dims = 1)), 1, 4)
    return _DMI_MEM.IOData(
        Z, Y, x;
        va = va,
        sectors = ["R1_Ag", "R1_Mfg", "R2_Ag", "R2_Mfg"],
        regions = ["R1", "R2"],
        fd_cats = ["R1_FD", "R2_FD"],
        va_cats = ["VA"],
        unit = "USD",
        year = 2024,
        source = "test-mrio",
    )
end

@testset "Wave 4A: Data, Simulate, Truth, Math & IO Full Contracts" begin
    mktempdir() do dir
        ctx = _dmi_ctx(dir)

        @testset "data.* full cleaning, panel, JSON IO & export contracts" begin
            @test Friedman._data_parse_delimiter(nothing, ',') == ','
            @test Friedman._data_parse_delimiter("\\t", ',') == '\t'
            @test Friedman._data_parse_delimiter("tab", ',') == '\t'
            @test Friedman._data_parse_delimiter(";", ',') == ';'
            @test_throws Friedman.FrdcError Friedman._data_parse_delimiter("::", ',')

            ex_list = _dmi_ok("data.example", Dict{String,Any}("list" => true), ctx)
            @test length(ex_list.tables[1].columns.dataset) == 23
            _dmi_err("data.example", Dict{String,Any}(), ctx, "usage/missing-required")

            # v2.2.0 bundled dataset round-trip smoke checks
            for (ds_params, save_name, expected_type) in (
                (Dict{String,Any}("dataset" => "bea_io", "year" => 2017), "ex_bea17.jld2", _DMI_MEM.IOData),
                (Dict{String,Any}("dataset" => "wiod_mrio"), "ex_wiod.jld2", _DMI_MEM.IOData),
                (Dict{String,Any}("dataset" => "frb_daily"), "ex_frb.jld2", _DMI_MEM.TimeSeriesData),
                (Dict{String,Any}("dataset" => "us_nsa", "frequency" => "quarterly"), "ex_nsaq.jld2", _DMI_MEM.TimeSeriesData),
                (Dict{String,Any}("dataset" => "head_start_rd"), "ex_hs.jld2", _DMI_MEM.CrossSectionData),
                (Dict{String,Any}("dataset" => "us_counties"), "ex_cnty.jld2", _DMI_MEM.CrossSectionData),
                (Dict{String,Any}("dataset" => "nls_wages"), "ex_nls.jld2", _DMI_MEM.PanelData),
            )
                _dmi_ok("data.example", ds_params, ctx; save = save_name)
                @test Friedman.load_handle(save_name; ctx = ctx) isa expected_type
            end
            @test Friedman.load_handle("ex_bea17.jld2"; ctx = ctx).year == 2017
            @test Friedman.load_handle("ex_nsaq.jld2"; ctx = ctx).frequency == _DMI_MEM.Quarterly

            # IOData JSON loading (with x, with 2D va, auto x, and error paths)
            io_json_x = joinpath(dir, "io_x.json")
            write(io_json_x, JSON3.write(Dict(
                "Z" => [[10.0, 4.0], [3.0, 12.0]],
                "Y" => [[20.0], [25.0]],
                "x" => [34.0, 40.0],
                "va" => [21.0, 24.0],
                "sectors" => ["Ag", "Mfg"],
                "regions" => ["Dom"],
                "fd_cats" => ["Cons"],
                "va_cats" => ["Labor"],
                "unit" => "MUSD",
                "year" => 2025,
                "source" => "unit",
            )))
            _dmi_ok("data.load", Dict{String,Any}("path" => io_json_x, "kind" => "io"), ctx; save = "io_x.jld2")
            @test Friedman.load_handle("io_x.jld2"; ctx = ctx).sectors == ["Ag", "Mfg"]

            io_json_va = joinpath(dir, "io_va.json")
            write(io_json_va, JSON3.write(Dict(
                "Z" => [[10.0, 4.0], [3.0, 12.0]],
                "f" => [20.0, 25.0],
                "va" => [[21.0, 24.0]],
                "sectors" => ["Ag", "Mfg"],
            )))
            _dmi_ok("data.load", Dict{String,Any}("path" => io_json_va, "kind" => "io"), ctx; save = "io_va.jld2")
            @test Friedman.load_handle("io_va.jld2"; ctx = ctx) isa _DMI_MEM.IOData

            io_json_auto = joinpath(dir, "io_auto.json")
            write(io_json_auto, JSON3.write(Dict("Z" => [[5.0, 2.0], [1.0, 6.0]], "Y" => [[10.0], [12.0]])))
            _dmi_ok("data.load", Dict{String,Any}("path" => io_json_auto, "kind" => "io"), ctx)

            _dmi_ok("data.load", Dict{String,Any}("path" => ":wiot", "kind" => "io"), ctx)
            _dmi_err("data.load", Dict{String,Any}("path" => ":nile", "kind" => "io"), ctx, "data/wrong-kind")
            _dmi_err("data.load", Dict{String,Any}("path" => joinpath(dir, "missing.json"), "kind" => "io"), ctx, "data/not-found")
            bad_json = joinpath(dir, "bad_io.json")
            write(bad_json, "{not valid json")
            _dmi_err("data.load", Dict{String,Any}("path" => bad_json, "kind" => "io"), ctx, "data/invalid-json-table")
            write(bad_json, "[1, 2, 3]")
            _dmi_err("data.load", Dict{String,Any}("path" => bad_json, "kind" => "io"), ctx, "data/invalid-json-table")
            write(bad_json, JSON3.write(Dict("Z" => [[1.0, 2.0], [3.0]])))
            _dmi_err("data.load", Dict{String,Any}("path" => bad_json, "kind" => "io"), ctx, "data/invalid-json-table")
            write(bad_json, JSON3.write(Dict("Z" => [[1.0, 2.0], [3.0]], "Y" => [[1.0], [2.0]])))
            _dmi_err("data.load", Dict{String,Any}("path" => bad_json, "kind" => "io"), ctx, "data/invalid-matrix")

            # data.load panel & cross-section
            _dmi_ok("data.load", Dict{String,Any}("path" => ":grunfeld", "kind" => "panel"), ctx)
            _dmi_ok("data.load", Dict{String,Any}("path" => ":stackloss", "kind" => "cross-section"), ctx)

            # data.transform forward + inverse on TimeSeriesData (1D x_prev) & PanelData (dict x_prev)
            ts_1d = _DMI_MEM.TimeSeriesData(reshape(Float64[10.0, 12.0, 15.0, 19.0, 24.0, 30.0], :, 1); varnames = ["y"])
            Friedman.save_handle(ts_1d, "ts1d.jld2"; ctx = ctx)
            _dmi_ok("data.transform", Dict{String,Any}("handle" => "ts1d.jld2", "tcode" => [2]), ctx; save = "ts1d_diff.jld2")
            _dmi_ok("data.transform", Dict{String,Any}(
                "handle" => "ts1d_diff.jld2", "tcode" => [2], "inverse" => true, "x_prev" => Any[10.0],
            ), ctx; save = "ts1d_inv.jld2")
            @test isapprox(Friedman.load_handle("ts1d_inv.jld2"; ctx = ctx).data[end, 1], 30.0; atol = 1e-8)
            _dmi_err("data.transform", Dict{String,Any}(
                "handle" => "ts1d_diff.jld2", "tcode" => [2], "inverse" => true, "x_prev" => Any[],
            ), ctx, "usage/invalid-type")

            p_raw = _DMI_MEM.load_example(:grunfeld)
            _dmi_ok("data.transform", Dict{String,Any}("handle" => ":grunfeld", "kind" => "panel", "tcode" => [2]), ctx; save = "grunfeld_tr.jld2")
            xp_map = Dict{String,Any}()
            for (gi, gname) in enumerate(p_raw.group_names)
                first_row = findfirst(==(gi), p_raw.group_id)
                key_use = gi == 1 ? string(gi) : gname
                xp_map[key_use] = Any[Float64(p_raw.data[first_row, j]) for j in 1:p_raw.n_vars]
            end
            _dmi_ok("data.transform", Dict{String,Any}(
                "handle" => "grunfeld_tr.jld2", "kind" => "panel", "tcode" => [2], "inverse" => true, "x_prev" => xp_map,
            ), ctx)
            _dmi_err("data.transform", Dict{String,Any}(
                "handle" => "grunfeld_tr.jld2", "kind" => "panel", "tcode" => [2], "inverse" => true, "x_prev" => Any[1.0, 2.0],
            ), ctx, "usage/invalid-type")

            # data.fix, data.dropna, data.balance, data.keeprows
            mat_nan = Float64[1.0 2.0 3.0; 2.0 NaN 4.0; 3.0 5.0 5.0; 4.0 6.0 6.0; 5.0 8.0 7.0; 6.0 9.0 8.0; 7.0 11.0 9.0; 8.0 12.0 10.0; 9.0 14.0 11.0; 10.0 15.0 12.0; 11.0 17.0 13.0; 12.0 18.0 14.0]
            Friedman.save_handle(_DMI_MEM.TimeSeriesData(mat_nan; varnames = ["x1", "x2", "x3"]), "ts_nan.jld2"; ctx = ctx)
            _dmi_ok("data.fix", Dict{String,Any}("handle" => "ts_nan.jld2", "method" => "interpolate"), ctx; save = "ts_fix.jld2")
            @test all(isfinite, Friedman.load_handle("ts_fix.jld2"; ctx = ctx).data)
            _dmi_ok("data.fix", Dict{String,Any}("handle" => "ts_nan.jld2", "method" => "mean"), ctx)
            _dmi_ok("data.dropna", Dict{String,Any}("handle" => "ts_nan.jld2", "vars" => ["x2"]), ctx; save = "ts_drop.jld2")
            @test size(Friedman.load_handle("ts_drop.jld2"; ctx = ctx).data, 1) == size(mat_nan, 1) - 1
            _dmi_ok("data.balance", Dict{String,Any}("handle" => "ts_nan.jld2", "factors" => 1, "lags" => 1, "kind" => "timeseries"), ctx; save = "ts_bal.jld2")
            @test all(isfinite, Friedman.load_handle("ts_bal.jld2"; ctx = ctx).data)
            _dmi_err("data.balance", Dict{String,Any}("handle" => ":wiot"), ctx, "data/wrong-kind")
            _dmi_err("data.fix", Dict{String,Any}("handle" => ":wiot"), ctx, "data/wrong-kind")
            _dmi_err("data.dropna", Dict{String,Any}("handle" => ":wiot"), ctx, "data/wrong-kind")
            _dmi_err("data.describe", Dict{String,Any}("handle" => ":wiot"), ctx, "data/wrong-kind")

            # Panel balance on PanelData with single NaN
            p_copy = deepcopy(p_raw)
            p_copy.data[5, 1] = NaN
            Friedman.save_handle(p_copy, "p_nan.jld2"; ctx = ctx)
            _dmi_ok("data.balance", Dict{String,Any}("handle" => "p_nan.jld2", "factors" => 1, "lags" => 1, "kind" => "panel"), ctx; save = "p_bal.jld2")
            @test all(isfinite, Friedman.load_handle("p_bal.jld2"; ctx = ctx).data)

            # data.keeprows across TS, CrossSection, explicit rows, range, and errors
            _dmi_ok("data.keeprows", Dict{String,Any}("handle" => ":denmark", "rows" => [1, 3, 5]), ctx; save = "kr_ts.jld2")
            @test Friedman.load_handle("kr_ts.jld2"; ctx = ctx).T_obs == 3
            _dmi_ok("data.keeprows", Dict{String,Any}("handle" => ":stackloss", "kind" => "cross-section", "start_row" => 2, "end_row" => 8), ctx; save = "kr_cs.jld2")
            @test Friedman.load_handle("kr_cs.jld2"; ctx = ctx).N_obs == 7
            _dmi_err("data.keeprows", Dict{String,Any}("handle" => ":denmark", "start_row" => 999), ctx, "usage/invalid-choice")
            _dmi_err("data.keeprows", Dict{String,Any}("handle" => ":denmark"), ctx, "usage/missing-required")
            _dmi_err("data.keeprows", Dict{String,Any}("handle" => ":wiot", "rows" => [1]), ctx, "data/wrong-kind")

            # Panel utilities: summary, lag, lead, diff + wrong-kind
            _dmi_ok("data.panel.summary", Dict{String,Any}("handle" => ":grunfeld"), ctx)
            _dmi_ok("data.panel.lag", Dict{String,Any}("handle" => ":grunfeld", "var" => p_raw.varnames[1], "order" => 1), ctx; save = "p_lag.jld2")
            @test Friedman.load_handle("p_lag.jld2"; ctx = ctx).n_vars == p_raw.n_vars + 1
            _dmi_ok("data.panel.lead", Dict{String,Any}("handle" => ":grunfeld", "var" => "1", "order" => 1), ctx; save = "p_lead.jld2")
            @test Friedman.load_handle("p_lead.jld2"; ctx = ctx).n_vars == p_raw.n_vars + 1
            _dmi_ok("data.panel.diff", Dict{String,Any}("handle" => ":grunfeld", "var" => p_raw.varnames[1]), ctx; save = "p_diff.jld2")
            @test Friedman.load_handle("p_diff.jld2"; ctx = ctx).n_vars == p_raw.n_vars + 1
            _dmi_err("data.panel.summary", Dict{String,Any}("handle" => ":nile"), ctx, "data/wrong-kind")

            # data.export to CSV, TSV, JSON
            for (fname, ef) in (("out.csv", nothing), ("out.tsv", nothing), ("out.json", "json"))
                dest = joinpath(dir, fname)
                p = Dict{String,Any}("handle" => ":denmark", "out" => dest)
                ef !== nothing && (p["export_format"] = ef)
                env_e = _dmi_ok("data.export", p, ctx)
                @test isfile(dest)
                @test length(env_e.artifacts) == 1
                @test env_e.artifacts[1].bytes == filesize(dest)
            end
        end

        @testset "data.simulate (all DGP families & coercions) + data.truth (all 8 oracles)" begin
            r_list = _dmi_ok("data.simulate", Dict{String,Any}("list" => true), ctx)
            @test length(r_list.tables[1].columns.dgp) == 36

            dgp_cases = [
                ("ar2_peak", Dict{String,Any}("n_obs" => 40, "burn" => 10)),
                ("ardl", Dict{String,Any}("n_obs" => 40, "burn" => 10)),
                ("arima", Dict{String,Any}("n_obs" => 40, "dgp_params" => Dict("d" => 1, "phi" => [0.4]))),
                ("cointreg", Dict{String,Any}("n_obs" => 40, "dgp_params" => Dict("spurious" => false))),
                ("cross_section", Dict{String,Any}("n_obs" => 40, "kind" => "cluster", "dgp_params" => Dict("G" => 4))),
                ("dsge_observed", Dict{String,Any}("n_obs" => 30, "n_vars" => 2, "dgp_params" => Dict("H" => [0.05, 0.05]))),
                ("dynamic_factors", Dict{String,Any}("n_obs" => 40, "n_units" => 4, "n_vars" => 1, "dgp_params" => Dict("blocks" => Dict("1" => [1, 2, 3, 4])))),
                ("garch_family", Dict{String,Any}("n_obs" => 40, "kind" => "garch")),
                ("gmm", Dict{String,Any}("n_obs" => 40)),
                ("hac", Dict{String,Any}("n_obs" => 40, "n_vars" => 2, "dgp_params" => Dict("x_first" => true))),
                ("heteroskedastic_var", Dict{String,Any}("n_obs" => 40, "burn" => 10)),
                ("infinite_gdfm", Dict{String,Any}("n_obs" => 40, "n_units" => 4, "n_vars" => 1)),
                ("lagged_pair", Dict{String,Any}("n_obs" => 40, "dgp_params" => Dict("d" => 2))),
                ("lp_iv", Dict{String,Any}("n_obs" => 40)),
                ("mgarch", Dict{String,Any}("n_obs" => 40, "n_units" => 2)),
                ("midas", Dict{String,Any}("n_obs" => 30, "dgp_params" => Dict("m" => 3, "K" => 6))),
                ("mixed_frequency_panel", Dict{String,Any}("n_obs" => 36, "dgp_params" => Dict("nM" => 2, "nQ" => 1, "r" => 1))),
                ("nardl", Dict{String,Any}("n_obs" => 40, "burn" => 10)),
                ("nongaussian_var", Dict{String,Any}("n_obs" => 40, "burn" => 10)),
                ("panel", Dict{String,Any}("n_obs" => 10, "n_units" => 5)),
                ("panel_var", Dict{String,Any}("n_obs" => 10, "n_units" => 5, "burn" => 5)),
                ("pce_draws", Dict{String,Any}("n_obs" => 20, "n_vars" => 2)),
                ("pmg", Dict{String,Any}("n_obs" => 15, "n_units" => 4, "burn" => 5)),
                ("propensity", Dict{String,Any}("n_obs" => 40)),
                ("qfavar", Dict{String,Any}("n_obs" => 40, "n_units" => 4, "n_vars" => 1)),
                ("quantile_factors", Dict{String,Any}("n_obs" => 40, "n_units" => 4, "n_vars" => 1)),
                ("regime_switching", Dict{String,Any}("n_obs" => 40, "kind" => "ms", "dgp_params" => Dict("mu" => [0.0, 1.0]))),
                ("regime_switching", Dict{String,Any}("n_obs" => 40, "kind" => "setar", "dgp_params" => Dict("d" => 1))),
                ("regime_switching", Dict{String,Any}("n_obs" => 40, "kind" => "lstar")),
                ("ssvarma", Dict{String,Any}("n_obs" => 40, "dgp_params" => Dict("dist" => ["normal", "normal"]))),
                ("staggered_did", Dict{String,Any}("n_obs" => 8, "n_units" => 10, "dgp_params" => Dict("tau" => 1.5, "cohorts" => [4, 6]))),
                ("state_dependent_var", Dict{String,Any}("n_obs" => 40, "dgp_params" => Dict("H" => 2))),
                ("state_space", Dict{String,Any}("n_obs" => 40, "dgp_params" => Dict("H" => [[0.5]]))),
                ("sv", Dict{String,Any}("n_obs" => 40, "burn" => 10)),
                ("trend_cycle", Dict{String,Any}("n_obs" => 40)),
                ("unit_root_pair", Dict{String,Any}("n_obs" => 40)),
                ("var", Dict{String,Any}("n_obs" => 40, "dgp_params" => Dict("A" => [[[0.4, 0.0], [0.1, 0.3]]], "B0" => [[1.0, 0.0], [0.0, 1.0]]))),
                ("vecm", Dict{String,Any}("n_obs" => 40, "burn" => 10)),
            ]
            for (dname, p) in dgp_cases
                env = _dmi_ok("data.simulate", merge(Dict{String,Any}("dgp" => dname), p), ctx)
                @test !isempty(env.tables)
            end
            _dmi_ok("data.simulate", Dict{String,Any}("dgp" => "pce_draws", "n_obs" => 10, "dgp_params" => Dict("ce_point" => [0.5, -0.5])), ctx)
            _dmi_ok("data.simulate", Dict{String,Any}("dgp" => "dsge_observed", "dgp_params" => Dict("y_clean" => [[0.1, 0.2], [0.2, 0.3], [0.3, 0.4]])), ctx)

            _dmi_err("data.simulate", Dict{String,Any}(), ctx, "usage/missing-required")
            _dmi_err("data.simulate", Dict{String,Any}("dgp" => "var", "dgp_params" => Dict("seed" => 1)), ctx, "usage/invalid-param")
            _dmi_err("data.simulate", Dict{String,Any}("dgp" => "var", "dgp_params" => Dict("no_such_kw" => 1)), ctx, "usage/unknown-param")
            _dmi_err("data.simulate", Dict{String,Any}("dgp" => "var", "dgp_params" => [1, 2]), ctx, "usage/invalid-type")
            @test_throws Friedman.FrdcError Friedman._sim_to_matrix(Any[], "A")
            @test_throws Friedman.FrdcError Friedman._sim_to_matrix(Any[Any[1.0, 2.0], Any[3.0]], "A")

            # data.truth: --list + all 8 analytical oracles + mathematical identities
            t_list = _dmi_ok("data.truth", Dict{String,Any}("list" => true), ctx)
            @test length(t_list.tables[1].columns.truth) == 8

            A2 = [[0.5, 0.1], [0.0, 0.4]]
            B02 = [[1.0, 0.0], [0.2, 1.0]]
            r_irf = _dmi_ok("data.truth", Dict{String,Any}("truth" => "var_irf", "spec" => Dict("A" => A2, "B0" => B02), "horizon" => 4), ctx)
            @test r_irf.tables[1].nrows_total == 4 * 2 * 2
            @test sort!(unique(Int[Int(h) for h in r_irf.tables[1].columns[:horizon]])) == collect(0:3)
            r_fevd = _dmi_ok("data.truth", Dict{String,Any}("truth" => "var_fevd", "spec" => Dict("A" => A2, "B0" => B02), "horizon" => 4), ctx)
            fc = r_fevd.tables[1].columns
            @test sort!(unique(Int[Int(h) for h in fc.horizon])) == collect(1:4)
            h4_v1 = [fc.share[i] for i in eachindex(fc.share) if fc.horizon[i] == 4 && fc.variable[i] == "v1"]
            @test isapprox(sum(h4_v1), 1.0; atol = 1e-8)

            eps_hd = [[0.5, -0.2], [0.1, 0.3], [-0.4, 0.2], [0.2, -0.1]]
            r_hd = _dmi_ok("data.truth", Dict{String,Any}("truth" => "var_hd", "spec" => Dict("A" => A2, "B0" => B02, "eps" => eps_hd, "c" => [0.1, 0.0])), ctx)
            @test r_hd.tables[1].nrows_total == 4 * 2 * 2

            r_lyap = _dmi_ok("data.truth", Dict{String,Any}("truth" => "lyapunov_gamma0", "spec" => Dict("A" => A2, "Sigma" => [[1.0, 0.2], [0.2, 1.0]])), ctx)
            lc = r_lyap.tables[1].columns
            G0 = hcat(lc.x1, lc.x2)
            A_m = Float64[0.5 0.1; 0.0 0.4]
            S_m = Float64[1.0 0.2; 0.2 1.0]
            @test isapprox(G0, A_m * G0 * A_m' + S_m; atol = 1e-8)

            r_spec = _dmi_ok("data.truth", Dict{String,Any}("truth" => "arma_spectrum", "phi" => [0.5], "theta" => [0.2], "sigma" => 1.5, "freqs" => [0.0, 0.5, 1.0]), ctx)
            @test all(>(0.0), r_spec.tables[1].columns.density)
            r_spec2 = _dmi_ok("data.truth", Dict{String,Any}("truth" => "arma_spectrum", "spec" => Dict("phi" => [0.5], "n_freqs" => 8, "sigma" => 1.0)), ctx)
            @test r_spec2.tables[1].nrows_total == 8

            X_ame = [[1.0, 0.5], [1.0, -0.5], [1.0, 1.2], [1.0, -1.0]]
            r_lame = _dmi_ok("data.truth", Dict{String,Any}("truth" => "logit_ame", "spec" => Dict("X" => X_ame, "beta" => [0.1, 0.8])), ctx)
            @test r_lame.tables[1].columns.ame[2] > 0.0
            r_pame = _dmi_ok("data.truth", Dict{String,Any}("truth" => "probit_ame", "design" => JSON3.write(X_ame), "beta" => [0.1, 0.8]), ctx)
            @test r_pame.tables[1].columns.ame[2] > 0.0

            F_mm = [[Float64(t), Float64(t) * 0.5] for t in 1:12]
            Lq_mm = [[0.7, 0.3]]
            r_mm = _dmi_ok("data.truth", Dict{String,Any}("truth" => "mm_aggregate", "spec" => Dict("F" => F_mm, "Lambda_Q" => Lq_mm)), ctx)
            @test r_mm.tables[1].nrows_total > 0

            _dmi_err("data.truth", Dict{String,Any}(), ctx, "usage/missing-required")
            _dmi_err("data.truth", Dict{String,Any}("truth" => "var_irf", "spec" => Dict("A" => A2)), ctx, "usage/missing-required")
            _dmi_err("data.truth", Dict{String,Any}("truth" => "var_irf", "spec" => [1, 2]), ctx, "usage/invalid-type")
        end

        @testset "math.* full coverage (lrvar, lrcov, vcov, conley, wild-cluster, midas, news-impact, linalg)" begin
            cs_sim = _DMI_MEM.dgp_cross_section(ctx.rng; kind = :ols, N = 40)
            reg_obj = _DMI_MEM.estimate_reg(cs_sim.y, hcat(cs_sim.X, randn(ctx.rng, 40)); varnames = ["const", "x1", "x2"])
            Friedman.save_handle(reg_obj, "reg.jld2"; ctx = ctx)

            pd_g = _DMI_MEM.load_example(:grunfeld)
            preg_obj = _DMI_MEM.estimate_panel_reg(pd_g, pd_g.varnames[1], pd_g.varnames[2:3]; model = :fe)
            Friedman.save_handle(preg_obj, "preg.jld2"; ctx = ctx)

            garch_sim = _DMI_MEM.dgp_garch_family(ctx.rng; kind = :garch, T = 120)
            garch_obj = _DMI_MEM.estimate_garch(garch_sim.y, 1, 1)
            Friedman.save_handle(garch_obj, "garch.jld2"; ctx = ctx)

            midas_sim = _DMI_MEM.dgp_midas(ctx.rng; m = 3, K = 6, T = 40)
            midas_obj = _DMI_MEM.estimate_midas(midas_sim.y, midas_sim.x_hf; m = 3, K = 6, weights = :expalmon)
            Friedman.save_handle(midas_obj, "midas.jld2"; ctx = ctx)

            r_lrv1 = _dmi_ok("math.lrvar", Dict{String,Any}("data" => "[1.0, 1.5, 0.8, 1.2, 1.9, 1.1, 0.9, 1.4]", "bandwidth" => "nw94"), ctx)
            @test r_lrv1.tables[1].columns.lrvar[1] > 0.0
            r_lrv2 = _dmi_ok("math.lrvar", Dict{String,Any}("data" => ":nile", "bandwidth" => "4", "prewhiten" => true), ctx)
            @test r_lrv2.tables[1].columns.lrvar[1] > 0.0
            r_lrv3 = _dmi_ok("math.lrvar", Dict{String,Any}("data" => ":denmark", "cols" => ["LRM", "LRY"]), ctx)
            @test r_lrv3.tables[1].nrows_total == 2
            _dmi_err("math.lrvar", Dict{String,Any}("data" => ":nile", "bandwidth" => "not-a-bw"), ctx, "usage/invalid-choice")

            r_lrc1 = _dmi_ok("math.lrcov", Dict{String,Any}("data" => ":denmark", "cols" => ["LRM", "LRY"], "oneside" => false), ctx)
            r_lrc2 = _dmi_ok("math.lrcov", Dict{String,Any}("data" => ":denmark", "cols" => ["LRM", "LRY"], "oneside" => true), ctx)
            @test r_lrc1.tables[1].nrows_total == 2 && r_lrc2.tables[1].nrows_total == 2

            for meth in ("newey_west", "white", "driscoll_kraay", "varhac")
                rv = _dmi_ok("math.vcov", Dict{String,Any}("method" => meth, "handle" => "reg.jld2"), ctx)
                @test rv.tables[1].nrows_total == 3
            end
            _dmi_ok("math.vcov", Dict{String,Any}("method" => "varhac", "handle" => ":denmark"), ctx)
            X_raw = JSON3.write([[1.0, Float64(i)] for i in 1:12])
            u_raw = JSON3.write([0.1 * sin(i) for i in 1:12])
            u_mat = JSON3.write([[0.1 * sin(i), 0.1 * cos(i)] for i in 1:12])
            _dmi_ok("math.vcov", Dict{String,Any}("method" => "varhac", "residuals" => X_raw, "max_lag" => 2), ctx)
            _dmi_ok("math.vcov", Dict{String,Any}("method" => "varhac", "design" => X_raw), ctx)
            _dmi_ok("math.vcov", Dict{String,Any}("method" => "newey_west", "design" => X_raw, "residuals" => u_raw), ctx)
            rv_multi = _dmi_ok("math.vcov", Dict{String,Any}("method" => "white", "design" => X_raw, "residuals" => u_mat), ctx)
            @test rv_multi.tables[1].nrows_total == 4
            _dmi_err("math.vcov", Dict{String,Any}("method" => "varhac"), ctx, "usage/missing-required")
            _dmi_err("math.vcov", Dict{String,Any}("method" => "varhac", "handle" => ":wiot"), ctx, "data/wrong-kind")
            _dmi_err("math.vcov", Dict{String,Any}("method" => "white", "handle" => ":wiot"), ctx, "data/wrong-kind")
            _dmi_err("math.vcov", Dict{String,Any}("method" => "white"), ctx, "usage/missing-required")

            coords = JSON3.write([[Float64(i), Float64(i % 5)] for i in 1:40])
            tvec = JSON3.write(collect(1:40))
            r_con = _dmi_ok("math.conley-se", Dict{String,Any}(
                "handle" => "reg.jld2", "coords" => coords, "cutoff" => 2.5, "time" => tvec, "time_cutoff" => 2,
            ), ctx)
            @test length(r_con.tables) == 2
            @test all(>(0.0), r_con.tables[1].columns.std_error)
            _dmi_err("math.conley-se", Dict{String,Any}("handle" => ":nile", "coords" => coords, "cutoff" => 1.0), ctx, "data/wrong-kind")

            cl_vec = [mod1(i, 5) for i in 1:40]
            cl_csv = joinpath(dir, "clusters.csv")
            write(cl_csv, "cl\n" * join(string.(cl_vec), "\n") * "\n")
            _dmi_ok("math.wild-cluster", Dict{String,Any}(
                "handle" => "reg.jld2", "coefficient" => "x1", "clusters" => JSON3.write(cl_vec),
                "n_boot" => 99, "ci" => true, "ci_gridpoints" => 7,
            ), ctx; save = "wc1.jld2")
            @test 0.0 <= Friedman.load_handle("wc1.jld2"; ctx = ctx).p_value <= 1.0
            _dmi_ok("math.wild-cluster", Dict{String,Any}(
                "handle" => "reg.jld2", "coefficient" => "2", "clusters" => cl_csv, "n_boot" => 49, "ci" => false,
            ), ctx)
            _dmi_ok("math.wild-cluster", Dict{String,Any}(
                "handle" => "preg.jld2", "coefficient" => "1", "n_boot" => 49, "ci" => false,
            ), ctx)
            _dmi_err("math.wild-cluster", Dict{String,Any}("handle" => "reg.jld2", "coefficient" => "x1"), ctx, "usage/missing-required")
            _dmi_err("math.wild-cluster", Dict{String,Any}("handle" => ":nile", "coefficient" => "1"), ctx, "data/wrong-kind")

            r_mw1 = _dmi_ok("math.midas-weights", Dict{String,Any}("n_lags" => 6, "theta" => [-0.1, -0.02], "kind" => "expalmon"), ctx)
            @test isapprox(sum(r_mw1.tables[1].columns.weight), 1.0; atol = 1e-8)
            r_mw2 = _dmi_ok("math.midas-weights", Dict{String,Any}("n_lags" => 4, "kind" => "umidas"), ctx)
            @test length(r_mw2.tables[1].columns.weight) == 4
            r_mw3 = _dmi_ok("math.midas-weights", Dict{String,Any}("handle" => "midas.jld2"), ctx)
            @test length(r_mw3.tables[1].columns.weight) == 6
            _dmi_err("math.midas-weights", Dict{String,Any}("handle" => "reg.jld2"), ctx, "data/wrong-kind")
            _dmi_err("math.midas-weights", Dict{String,Any}("theta" => [-0.1]), ctx, "usage/missing-required")
            _dmi_err("math.midas-weights", Dict{String,Any}("n_lags" => 4, "kind" => "expalmon"), ctx, "usage/missing-required")

            r_nic = _dmi_ok("math.news-impact", Dict{String,Any}("handle" => "garch.jld2", "range" => [-2.0, 2.0], "n_points" => 21), ctx)
            @test length(r_nic.tables[1].columns.variance) == 21 && all(>(0.0), r_nic.tables[1].columns.variance)
            _dmi_err("math.news-impact", Dict{String,Any}("handle" => "reg.jld2"), ctx, "data/wrong-kind")
            _dmi_err("math.news-impact", Dict{String,Any}("handle" => "garch.jld2", "range" => [2.0, -2.0]), ctx, "usage/invalid-choice")

            A_spd = [[4.0, 1.0], [1.0, 3.0]]
            r_inv = _dmi_ok("math.robust-inv", Dict{String,Any}("matrix" => JSON3.write(A_spd), "rcond_tol" => 1e-10), ctx)
            Ainv = hcat(r_inv.tables[1].columns.x1, r_inv.tables[1].columns.x2)
            @test isapprox(Float64[4.0 1.0; 1.0 3.0] * Ainv, I(2); atol = 1e-10)
            _dmi_err("math.robust-inv", Dict{String,Any}("matrix" => "[[1,2,3],[4,5,6]]"), ctx, "spec/dimension-mismatch")

            r_chol = _dmi_ok("math.safe-cholesky", Dict{String,Any}("matrix" => JSON3.write(A_spd)), ctx)
            L = hcat(r_chol.tables[1].columns.x1, r_chol.tables[1].columns.x2)
            @test isapprox(L * L', Float64[4.0 1.0; 1.0 3.0]; atol = 1e-10)
            _dmi_err("math.safe-cholesky", Dict{String,Any}("matrix" => "[[1,2,3],[4,5,6]]"), ctx, "spec/dimension-mismatch")
        end

        @testset "io.* full Leontief, Ghosh, SDA, MRIO, Footprint & Baqaee-Farhi contracts" begin
            _dmi_ok("io.build", Dict{String,Any}(
                "flows" => "[[10, 4], [3, 12]]", "final_demand" => "[20, 25]", "sectors" => ["Ag", "Mfg"],
            ), ctx; save = "io0.jld2")
            _dmi_ok("io.build", Dict{String,Any}(
                "spec" => Dict("Z" => [[11.0, 5.0], [3.5, 13.0]], "Y" => [[24.0], [28.0]], "va" => [25.5, 26.5], "sectors" => ["Ag", "Mfg"], "unit" => "MUSD", "year" => 2025),
            ), ctx; save = "io1.jld2")
            _dmi_err("io.build", Dict{String,Any}("spec" => [1, 2]), ctx, "usage/invalid-type")
            _dmi_err("io.build", Dict{String,Any}(), ctx, "usage/missing-required")

            r_leo = _dmi_ok("io.leontief", Dict{String,Any}("handle" => "io0.jld2"), ctx)
            r_gho = _dmi_ok("io.ghosh", Dict{String,Any}("handle" => "io0.jld2"), ctx)
            @test !isempty(r_leo.tables) && !isempty(r_gho.tables)
            r_tec = _dmi_ok("io.direct-coefficients", Dict{String,Any}("handle" => "io0.jld2", "side" => "technical"), ctx)
            r_all = _dmi_ok("io.direct-coefficients", Dict{String,Any}("handle" => "io0.jld2", "side" => "allocation"), ctx)
            A_mat = hcat(r_tec.tables[1].columns.Ag, r_tec.tables[1].columns.Mfg)
            B_mat = hcat(r_all.tables[1].columns.Ag, r_all.tables[1].columns.Mfg)
            io0_obj = Friedman.load_handle("io0.jld2"; ctx = ctx)
            @test isapprox(_DMI_MEM.leontief(io0_obj).L * (I(2) - A_mat), I(2); atol = 1e-10)
            @test isapprox(_DMI_MEM.ghosh(io0_obj).G * (I(2) - B_mat), I(2); atol = 1e-10)

            _dmi_ok("io.multipliers", Dict{String,Any}("handle" => "io0.jld2", "kind" => "output"), ctx)
            _dmi_ok("io.linkages", Dict{String,Any}("handle" => "io0.jld2", "forward" => "ghosh"), ctx)
            _dmi_ok("io.key-sectors", Dict{String,Any}("handle" => "io0.jld2"), ctx)
            _dmi_ok("io.key-sectors", Dict{String,Any}("handle" => "io0.jld2", "forward" => "leontief"), ctx)
            _dmi_ok("io.network-stats", Dict{String,Any}("handle" => "io0.jld2"), ctx)

            _dmi_ok("io.hypothetical-extraction", Dict{String,Any}("handle" => "io0.jld2", "sectors" => ["1"], "mode" => "complete"), ctx)
            _dmi_ok("io.hypothetical-extraction", Dict{String,Any}("handle" => "io0.jld2", "sectors" => ["Ag"], "mode" => "partial", "share" => 0.5), ctx)
            _dmi_err("io.hypothetical-extraction", Dict{String,Any}("handle" => "io0.jld2"), ctx, "usage/missing-required")

            _dmi_ok("io.sda", Dict{String,Any}("base" => "io0.jld2", "compare" => "io1.jld2", "method" => "additive"), ctx)
            _dmi_ok("io.sda", Dict{String,Any}("base" => "io0.jld2", "compare" => "io1.jld2", "method" => "multiplicative", "factors" => ["technology", "final_demand"]), ctx)

            _dmi_ok("io.impact", Dict{String,Any}("handle" => "io0.jld2", "shock" => [10.0, 0.0], "kind" => "output"), ctx; save = "imp.jld2")
            @test Friedman.load_handle("imp.jld2"; ctx = ctx).total > 10.0
            _dmi_ok("io.impact", Dict{String,Any}("handle" => "io0.jld2", "shock" => Dict("Ag" => 5.0), "fix" => Dict("Mfg" => 0.0)), ctx)
            _dmi_err("io.impact", Dict{String,Any}("handle" => "io0.jld2", "shock" => [1.0, 0.0], "fix" => [1.0]), ctx, "usage/invalid-type")
            _dmi_ok("io.price-model", Dict{String,Any}("handle" => "io0.jld2", "dva" => Dict("1" => 0.1), "mode" => "leontief"), ctx)

            _dmi_ok("io.footprint", Dict{String,Any}("handle" => ":wiot", "extension" => "CO2", "by" => "sector"), ctx)
            _dmi_ok("io.balance", Dict{String,Any}("handle" => "io0.jld2", "method" => "ras"), ctx)
            _dmi_ok("io.balance", Dict{String,Any}("handle" => "io0.jld2", "method" => "gras"), ctx)

            mrio = _dmi_make_mrio_iodata()
            Friedman.save_handle(mrio, "mrio.jld2"; ctx = ctx)
            _dmi_ok("io.aggregate", Dict{String,Any}(
                "handle" => "mrio.jld2",
                "sector_map" => Dict("R1_Ag" => "All", "R1_Mfg" => "All", "R2_Ag" => "All", "R2_Mfg" => "All"),
            ), ctx)
            _dmi_err("io.aggregate", Dict{String,Any}("handle" => "mrio.jld2", "region_map" => [1, 2]), ctx, "usage/invalid-type")
            _dmi_ok("io.export-decomp", Dict{String,Any}("handle" => "mrio.jld2", "region" => "R1"), ctx)
            _dmi_ok("io.vertical-spec", Dict{String,Any}("handle" => "mrio.jld2", "region" => "R1"), ctx)

            _dmi_ok("io.bf.network", Dict{String,Any}(
                "handle" => "io0.jld2", "theta" => [0.8, 0.8], "sigma" => 1.2, "mu" => [1.15, 1.0], "nests" => "single",
            ), ctx; save = "pn.jld2")
            _dmi_ok("io.bf.domar", Dict{String,Any}("handle" => "io0.jld2"), ctx)
            r_dom_pn = _dmi_ok("io.bf.domar", Dict{String,Any}("handle" => "pn.jld2"), ctx)
            @test length(r_dom_pn.tables[1].columns.cost_domar) == 2
            _dmi_err("io.bf.domar", Dict{String,Any}("handle" => ":nile"), ctx, "data/wrong-kind")
            _dmi_err("io.leontief", Dict{String,Any}("handle" => ":nile"), ctx, "data/wrong-kind")
            _dmi_err("io.bf.hulten", Dict{String,Any}("handle" => ":nile"), ctx, "data/wrong-kind")

            _dmi_ok("io.bf.equilibrium", Dict{String,Any}("handle" => "pn.jld2", "dlog_a" => [0.05, 0.0]), ctx; save = "bfeq.jld2")
            @test isfinite(Friedman.load_handle("bfeq.jld2"; ctx = ctx).dlogY)
            _dmi_ok("io.bf.shock", Dict{String,Any}("handle" => "pn.jld2", "sector" => "1", "range" => [-0.1, 0.1], "n_points" => 5), ctx)
            _dmi_err("io.bf.shock", Dict{String,Any}("handle" => "pn.jld2", "sector" => "1", "range" => [0.2, -0.2]), ctx, "usage/invalid-choice")
            _dmi_ok("io.bf.hulten", Dict{String,Any}("handle" => "pn.jld2"), ctx)
            _dmi_ok("io.bf.misallocation", Dict{String,Any}("handle" => "pn.jld2", "point" => "efficient"), ctx)
            _dmi_ok("io.bf.wedge-decomp", Dict{String,Any}("handle" => "pn.jld2", "dlog_a" => [0.05, 0.0], "dlog_mu" => [0.02, 0.0]), ctx)
        end
    end
end
