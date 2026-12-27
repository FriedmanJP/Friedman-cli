# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Dates
using JSON3
using MacroEconometricModels
using Friedman

@testset "Unit: IO Containers, Repro/Core Handle Ops, Batch Plotting & Bibliographic Reporting" begin
    @testset "1. IO Container Loaders: JSON, TSV, Frequencies & Error Contracts (src/io/*)" begin
        for (s, exp_f) in (
            ("daily", MacroEconometricModels.Daily),
            ("d", MacroEconometricModels.Daily),
            ("monthly", MacroEconometricModels.Monthly),
            ("m", MacroEconometricModels.Monthly),
            ("quarterly", MacroEconometricModels.Quarterly),
            ("q", MacroEconometricModels.Quarterly),
            ("yearly", MacroEconometricModels.Yearly),
            ("annual", MacroEconometricModels.Yearly),
            ("mixed", MacroEconometricModels.Mixed),
            ("other", MacroEconometricModels.Other),
        )
            @test Friedman._parse_frequency(s) === exp_f
        end
        err_fr = try Friedman._parse_frequency("weekly_bogus"); nothing catch ex; ex end
        @test err_fr isa Friedman.FrdcError && err_fr.code == "usage/invalid-frequency"

        @test Friedman._normalize_col_list("a, b") == String["a", "b"]
        @test Friedman._normalize_col_list(:x) == String["x"]
        @test Friedman._normalize_col_list((:a, "b")) == String["a", "b"]
        err_nc = try Friedman._normalize_col_list(123); nothing catch ex; ex end
        @test err_nc isa Friedman.FrdcError && err_nc.code == "usage/invalid-param"

        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "io-u", cwd = dir, data_root = dir)

            # Columnar JSON with ints, nullable ints, floats with NaN/Inf/-Inf, nullable floats, strings & nullable strings
            col_json = joinpath(dir, "cols.json")
            write(col_json, JSON3.write(Dict(
                "i" => Any[1, 2, 3, 4],
                "ni" => Any[1, nothing, 3, 4],
                "f" => Any[1.5, "NaN", "Inf", "-Inf"],
                "nf" => Any[1.5, nothing, 3.5, 4.5],
                "s" => Any["a", "b", "c", "d"],
                "ns" => Any["a", nothing, "c", "d"],
            )))
            nt_col = Friedman._json_to_columns(JSON3.read(read(col_json, String)))
            @test nt_col.i == Int64[1, 2, 3, 4]
            @test ismissing(nt_col.ni[2]) && nt_col.ni[1] == 1
            @test isnan(nt_col.f[2]) && isinf(nt_col.f[3]) && nt_col.f[4] == -Inf
            @test ismissing(nt_col.nf[2]) && nt_col.nf[3] == 3.5
            @test nt_col.s == String["a", "b", "c", "d"] && ismissing(nt_col.ns[2])

            # Row-oriented JSON + Envelope-wrapped JSON
            row_json = joinpath(dir, "rows.json")
            write(row_json, JSON3.write([
                Dict("y1" => 1.0, "y2" => 2.0),
                Dict("y1" => 1.5, "y2" => 2.5),
                Dict("y1" => 2.0, "y2" => 3.0),
                Dict("y1" => 2.5, "y2" => 3.5),
            ]))
            ts_row = Friedman.load_timeseries_input(row_json; ctx = ctx, frequency = :quarterly)
            @test size(ts_row.data) == (4, 2) && ts_row.varnames == ["y1", "y2"]

            env_json = joinpath(dir, "env_table.json")
            write(env_json, JSON3.write(Dict("tables" => [Dict("columns" => Dict("y1" => [1.0, 2.0, 3.0], "y2" => [4.0, 5.0, 6.0]))])))
            mat_env, nms_env = Friedman.load_matrix_input(env_json; ctx = ctx)
            @test size(mat_env) == (3, 2) && length(nms_env) == 2

            # TSV input + CrossSection + Vector loaders
            tsv_path = joinpath(dir, "sample.tsv")
            write(tsv_path, "x1\tx2\n1.0\t10.0\n2.0\t20.0\n3.0\t30.0\n4.0\t40.0\n")
            cs = Friedman.load_crosssection_input(tsv_path; ctx = ctx)
            @test size(cs.data) == (4, 2)
            vec, vname = Friedman.load_vector_input(tsv_path; ctx = ctx, col = "x2")
            @test vec == Float64[10.0, 20.0, 30.0, 40.0] && vname == "x2"

            # Panel CSV with id/time inference
            panel_csv = joinpath(dir, "panel.csv")
            write(panel_csv, "id,time,y,x\n1,1,1.0,0.5\n1,2,1.2,0.6\n2,1,2.0,0.7\n2,2,2.2,0.8\n")
            pd = Friedman.load_panel_input(panel_csv; ctx = ctx)
            @test pd.n_groups == 2 && pd.T_obs == 4

            # Malformed JSON & unsupported extension errors
            @test_throws Friedman.FrdcError Friedman._json_to_columns(Dict("a" => [1, 2], "b" => [1]))
            @test_throws Friedman.FrdcError Friedman._json_to_columns(Dict("a" => 123))
            @test_throws Friedman.FrdcError Friedman._json_to_columns(Dict{String,Any}())
            @test_throws Friedman.FrdcError Friedman._json_to_columns(Any[])
            @test_throws Friedman.FrdcError Friedman._json_to_columns(42)

            bad_ext = joinpath(dir, "bad.parquet")
            write(bad_ext, "nope")
            err_ext = try Friedman.load_matrix_input(bad_ext; ctx = ctx); nothing catch ex; ex end
            @test err_ext isa Friedman.FrdcError && err_ext.code == "data/unsupported-format"
            err_nf = try Friedman.load_matrix_input(joinpath(dir, "does_not_exist.csv"); ctx = ctx); nothing catch ex; ex end
            @test err_nf isa Friedman.FrdcError && err_nf.code == "data/not-found"
        end
    end

    @testset "2. Core Handle Ops, Reproducibility Manifests & Julia Script Export" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "core-u", cwd = dir, data_root = dir, seed = UInt64(77))
            ts = fixture_ts_data()
            vfit = fixture_var_fit()
            bvar = fixture_bvar_fit()

            Friedman.save_handle(ts, "ts.jld2"; ctx = ctx)
            Friedman.save_handle(vfit, "var.jld2"; ctx = ctx)
            Friedman.save_handle(bvar, "bvar.jld2"; ctx = ctx)
            Friedman.save_handle(vfit, "bundle.jld2#m1"; ctx = ctx)
            Friedman.save_handle(bvar, "bundle.jld2#m2"; ctx = ctx)

            # handle.keys, handle.show (plain & view), handle.manifest (with & without manifest)
            env_keys = Friedman.execute_op("handle.keys", Dict{String,Any}("handle" => "bundle.jld2"), ctx)
            @test env_keys.status == "ok" && Set(env_keys.tables[1].columns[:key]) == Set(["m1", "m2"])

            env_show = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => "var.jld2"), ctx)
            @test env_show.status == "ok"
            v_name = first(Friedman.list_views(vfit))
            env_show_v = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => "var.jld2", "view" => v_name), ctx)
            @test env_show_v.status == "ok"

            env_man_b = Friedman.execute_op("handle.manifest", Dict{String,Any}("handle" => "bvar.jld2"), ctx)
            @test env_man_b.status == "ok"
            env_man_ts = Friedman.execute_op("handle.manifest", Dict{String,Any}("handle" => "ts.jld2"), ctx)
            @test env_man_ts.status == "ok"

            # handle.diff-manifests & recursive diff_manifests
            env_diff = Friedman.execute_op("handle.diff-manifests", Dict{String,Any}(
                "left" => "var.jld2", "right" => "bvar.jld2", "include_timestamp" => true,
            ), ctx)
            @test env_diff.status == "ok"

            d1 = Dict("a" => :sym, "ver" => v"2.1.3", "dt" => DateTime(2026, 1, 1), "nested" => Dict("x" => 1, "y" => (2, missing)), "timestamp" => "t1")
            d2 = Dict("a" => :sym, "ver" => v"2.1.3", "dt" => DateTime(2026, 1, 1), "nested" => Dict("x" => 2, "y" => (2, missing)), "timestamp" => "t2")
            dm_no_ts = Friedman.diff_manifests(d1, d2; include_timestamp = false)
            @test !dm_no_ts["matched"] && dm_no_ts["n_diffs"] == 1 && haskey(dm_no_ts["diffs"], "nested.x")
            dm_ts = Friedman.diff_manifests(d1, d2; include_timestamp = true)
            @test dm_ts["n_diffs"] == 2 && haskey(dm_ts["diffs"], "timestamp")
            @test Friedman.manifest_to_dict(nothing) == Dict{String,Any}()

            # handle.reproduce & handle.export-script (inline + --out file + bundle key)
            env_rep = Friedman.execute_op("handle.reproduce", Dict{String,Any}("handle" => "var.jld2"), ctx)
            @test env_rep.status == "ok"

            env_exp_inline = Friedman.execute_op("handle.export-script", Dict{String,Any}("handle" => "bvar.jld2"), ctx)
            @test env_exp_inline.status == "ok" && haskey(env_exp_inline.reports, "text")
            @test occursin("load_model(", env_exp_inline.reports["text"])
            @test Meta.parseall(env_exp_inline.reports["text"]) isa Expr

            env_exp_file = Friedman.execute_op("handle.export-script", Dict{String,Any}(
                "handle" => "bundle.jld2#m2", "out" => "repro.jl",
            ), ctx)
            @test env_exp_file.status == "ok" && isfile(joinpath(dir, "repro.jl"))
            script_txt = read(joinpath(dir, "repro.jl"), String)
            @test occursin("\"m2\"", script_txt) && Meta.parseall(script_txt) isa Expr

            # cache.clear
            env_cc = Friedman.execute_op("cache.clear", Dict{String,Any}(), ctx)
            @test env_cc.status == "ok"
        end
    end

    @testset "3. Headless Plotting (single, --describe, --batch & errors) & Reporting / Refs" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "pr-u", cwd = dir, data_root = dir)
            vfit = fixture_var_fit()
            irf_res = MacroEconometricModels.irf(vfit, 6)
            Friedman.save_handle(vfit, "var.jld2"; ctx = ctx)
            Friedman.save_handle(irf_res, "irf.jld2"; ctx = ctx)

            # plot --describe
            env_desc = Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "describe" => true), ctx)
            @test env_desc.status == "ok"

            # plot single export (dark theme, title, width, height)
            env_p1 = Friedman.execute_op("plot", Dict{String,Any}(
                "handle" => "irf.jld2", "out" => "irf_dark.svg", "theme" => "dark",
                "title" => "VAR IRF", "width" => 640, "height" => 400,
            ), ctx)
            @test env_p1.status == "ok" && isfile(joinpath(dir, "irf_dark.svg")) && filesize(joinpath(dir, "irf_dark.svg")) > 100

            # plot --batch with mixed option types (string int, array/csv vars on TimeSeriesData)
            Friedman.save_handle(fixture_ts_data(), "ts_plot.jld2"; ctx = ctx)
            env_pb = Friedman.execute_op("plot", Dict{String,Any}(
                "handle" => "ts_plot.jld2",
                "batch" => Any[
                    Dict{String,Any}("out" => "b1.svg", "theme" => "default", "width" => "600", "height" => 360, "title" => "B1", "vars" => ["y1", "y2"]),
                    Dict{String,Any}("out" => "b2.html", "theme" => "dark", "vars" => "y1,y2"),
                ],
            ), ctx)
            @test env_pb.status == "ok" && length(env_pb.artifacts) == 2
            @test isfile(joinpath(dir, "b1.svg")) && isfile(joinpath(dir, "b2.html"))

            # plot error contracts
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2"), ctx).error.code == "usage/missing-required"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Dict("a" => 1)), ctx).error.code == "usage/invalid-type"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Any[42]), ctx).error.code == "usage/invalid-type"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Any[Dict("theme" => "dark")]), ctx).error.code == "usage/missing-required"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Any[Dict("out" => "x.svg", "theme" => "neon")]), ctx).error.code == "usage/invalid-choice"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Any[Dict("out" => "x.svg", "width" => true)]), ctx).error.code == "usage/invalid-type"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Any[Dict("out" => "x.svg", "width" => "nope")]), ctx).error.code == "usage/invalid-type"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Any[Dict("out" => "x.svg", "width" => 1.5)]), ctx).error.code == "usage/invalid-type"
            @test Friedman.execute_op("plot", Dict{String,Any}("handle" => "irf.jld2", "batch" => Any[Dict("out" => "x.svg", "vars" => 99)]), ctx).error.code == "usage/invalid-type"

            # report op (explicit backends + implicit ctx.format)
            for bk in ("text", "latex", "html")
                env_r = Friedman.execute_op("report", Dict{String,Any}("handle" => "var.jld2", "backend" => bk), ctx)
                @test env_r.status == "ok" && haskey(env_r.reports, bk) && !isempty(strip(env_r.reports[bk]))
            end
            ctx_ltx = Friedman.ExecutionContext(; request_id = "pr-ltx", cwd = dir, data_root = dir, format = :latex)
            env_r_imp = Friedman.execute_op("report", Dict{String,Any}("handle" => "var.jld2"), ctx_ltx)
            @test env_r_imp.status == "ok" && haskey(env_r_imp.reports, "latex")

            # report.refs (--key, --handle, all formats, missing/conflicting/unknown errors)
            for fmt in ("text", "bibtex", "latex", "html")
                env_rk = Friedman.execute_op("report.refs", Dict{String,Any}("key" => "johansen", "format" => fmt), ctx)
                @test env_rk.status == "ok" && haskey(env_rk.reports, fmt) && !isempty(strip(env_rk.reports[fmt]))
                fmt == "bibtex" && @test haskey(env_rk.reports, "text")
            end
            env_rh = Friedman.execute_op("report.refs", Dict{String,Any}("handle" => "var.jld2", "format" => "bibtex"), ctx)
            @test env_rh.status == "ok" && !isempty(strip(env_rh.reports["bibtex"]))

            @test Friedman.execute_op("report.refs", Dict{String,Any}(), ctx).error.code == "usage/missing-required"
            @test Friedman.execute_op("report.refs", Dict{String,Any}("handle" => "var.jld2", "key" => "johansen"), ctx).error.code == "usage/conflicting-options"
            @test Friedman.execute_op("report.refs", Dict{String,Any}("key" => "definitely_unknown_ref_xyz"), ctx).error.code == "data/unknown-ref"

            # UX-14 & M222-05: DIDResult unestimated horizon stripping + CI%, ImpulseResponse var_labels dict, plot --alpha
            env_did = Friedman.execute_op("estimate.regression.did", Dict{String,Any}(
                "data" => ":mpdta", "outcome" => "lemp", "treatment" => "first_treat",
                "method" => "callaway_santanna", "n_boot" => 20,
            ), ctx; save = "did_mp.jld2")
            @test env_did.status == "ok"
            did_obj = Friedman.load_handle("did_mp.jld2"; ctx = ctx)
            did_stripped = Friedman._strip_unestimated_did_horizons(did_obj)
            @test length(did_stripped.event_times) < length(did_obj.event_times)
            @test !(4 in did_stripped.event_times) && !(5 in did_stripped.event_times)
            env_did_p = Friedman.execute_op("plot", Dict{String,Any}("handle" => "did_mp.jld2", "out" => "did_mp.svg"), ctx)
            @test env_did_p.status == "ok" && isfile(joinpath(dir, "did_mp.svg"))
            did_svg = read(joinpath(dir, "did_mp.svg"), String)
            @test occursin("90% CI", did_svg)

            irf_desc = Friedman.describe_plot_target_for_type(typeof(irf_res))
            @test "var_labels" in irf_desc["supported_kwargs"]
            v1_orig = irf_res.variables[1]
            env_vl = Friedman.execute_op("plot", Dict{String,Any}(
                "handle" => "irf.jld2", "out" => "irf_lbl.svg",
                "var_labels" => Dict{String,Any}(v1_orig => "Log Real Money"),
            ), ctx)
            @test env_vl.status == "ok" && isfile(joinpath(dir, "irf_lbl.svg"))
            @test occursin("Log Real Money", read(joinpath(dir, "irf_lbl.svg"), String))

            env_dfg = Friedman.execute_op("test.dfgls", Dict{String,Any}("data" => ":denmark", "col" => "LRM"), ctx; save = "dfgls.jld2")
            @test env_dfg.status == "ok"
            env_dfg_p = Friedman.execute_op("plot", Dict{String,Any}("handle" => "dfgls.jld2", "alpha" => 0.01, "out" => "dfgls.svg"), ctx)
            @test env_dfg_p.status == "ok" && isfile(joinpath(dir, "dfgls.svg")) && filesize(joinpath(dir, "dfgls.svg")) > 100
            env_ac = Friedman.execute_op("plot", Dict{String,Any}("handle" => "dfgls.jld2", "alpha" => 0.05, "conf_level" => 0.95, "out" => "dfg_err.svg"), ctx)
            @test env_ac.status == "error" && env_ac.error.code == "usage/conflicting-options" && env_ac.error.exit_code == 2
        end
    end
end
