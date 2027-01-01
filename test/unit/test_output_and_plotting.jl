# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using JLD2
using LinearAlgebra
using Tables
using MacroEconometricModels
using Friedman

const _MEM = MacroEconometricModels

function _has_type_stringification(views)::Bool
    for v in views
        for col in values(v.columns)
            for el in col
                el isa AbstractString || continue
                if occursin("Array{", el) || occursin("Matrix{", el) ||
                   occursin("Vector{", el) || occursin("Dict(", el)
                    return true
                end
            end
        end
    end
    return false
end

@testset "Output Streaming, Lossless JSON, Report Parity, and Headless Plotting" begin
    @testset "Tables.jl columnar vs rows vs NDJSON vs CSV streaming" begin
        var_fit = fixture_var_fit()
        @test Tables.istable(var_fit)

        # Columnar JSON layout (default 95% reconciled CIs)
        ctx_col = Friedman.ExecutionContext(; format = :json, table_layout = :columnar)
        env_col = Friedman.ok_envelope("test.var", var_fit, ctx_col)
        json_col_str = Friedman.render_output(env_col, ctx_col)
        parsed_col = assert_envelope_v2(json_col_str)
        @test parsed_col["tables"][1]["layout"] == "columnar"
        ct95 = _MEM.coef_table(var_fit; conf_level = 0.95)
        @test isapprox(Float64.(parsed_col["tables"][1]["columns"]["ci_lower"]), Float64.(ct95.ci_lower); atol = 1e-12, rtol = 1e-12)
        @test isapprox(Float64.(parsed_col["tables"][1]["columns"]["ci_upper"]), Float64.(ct95.ci_upper); atol = 1e-12, rtol = 1e-12)

        # Explicit 68% override matches upstream Tables.columntable(var_fit) exactly
        env_68 = Friedman.ok_envelope("test.var", var_fit, ctx_col; conf_level = 0.68)
        parsed_68 = assert_envelope_v2(Friedman.render_output(env_68, ctx_col))
        assert_tables_stream(var_fit, parsed_68["tables"]; conf_level = 0.68)

        # Row-oriented JSON layout
        ctx_rows = Friedman.ExecutionContext(; format = :json, table_layout = :rows)
        env_rows = Friedman.ok_envelope("test.var", var_fit, ctx_rows)
        json_rows_str = Friedman.render_output(env_rows, ctx_rows)
        parsed_rows = assert_envelope_v2(json_rows_str)
        @test parsed_rows["tables"][1]["layout"] == "rows"
        env_rows_68 = Friedman.ok_envelope("test.var", var_fit, ctx_rows; conf_level = 0.68)
        parsed_rows_68 = assert_envelope_v2(Friedman.render_output(env_rows_68, ctx_rows))
        assert_tables_stream(var_fit, parsed_rows_68["tables"]; conf_level = 0.68)

        # NDJSON streaming (one valid JSON object per row)
        ctx_nd = Friedman.ExecutionContext(; format = :ndjson)
        nd_str = Friedman.render_output(env_col, ctx_nd)
        nd_lines = filter(!isempty, split(nd_str, '\n'))
        @test length(nd_lines) == env_col.tables[1].nrows_returned
        first_row_obj = JSON3.read(nd_lines[1])
        @test Set(String[string(k) for k in keys(first_row_obj)]) ==
              Set(String[String(c) for c in keys(Tables.columntable(var_fit))])

        # CSV streaming via pure-Base RFC-4180 writer (single table succeeds)
        ctx_csv = Friedman.ExecutionContext(; format = :csv)
        csv_str = Friedman.render_output(env_col, ctx_csv)
        parsed_csv = Friedman.read_csv_columns(IOBuffer(csv_str))
        @test collect(keys(parsed_csv)) == collect(keys(Tables.columntable(var_fit)))
        @test length(first(values(parsed_csv))) == env_col.tables[1].nrows_returned
    end

    @testset "RFC 8259 null + nonfinite side-channel vs missing JSON encoding (#452)" begin
        nt = (
            label = ["finite", "nan_v", "pos_inf", "neg_inf", "miss_v"],
            val = Union{Missing,Float64}[1.25, NaN, Inf, -Inf, missing],
            opt = Any[10, nothing, missing, 40, -0.0],
        )
        ctx = Friedman.ExecutionContext(; format = :json, table_layout = :columnar)
        env = Friedman.ok_envelope("test.floats", nt, ctx)
        raw_json = Friedman.render_output(env, ctx)
        parsed = assert_envelope_v2(raw_json)
        cols = parsed["tables"][1]["columns"]

        @test cols["val"][1] == 1.25
        @test cols["val"][2] === nothing
        @test cols["val"][3] === nothing
        @test cols["val"][4] === nothing
        @test cols["val"][5] === nothing
        nf_val = Dict{String,String}(String(k) => String(v) for (k, v) in pairs(parsed["tables"][1]["nonfinite"]["val"]))
        @test nf_val == Dict("1" => "NaN", "2" => "Inf", "3" => "-Inf")

        @test cols["opt"][1] == 10
        @test cols["opt"][2] === nothing
        @test cols["opt"][3] === nothing
        @test cols["opt"][4] == 40
        @test cols["opt"][5] == 0.0

        # Direct write_json_value checks (default :null, opt-in :string) including wire_precision rounding
        @test sprint(io -> Friedman.write_json_value(io, NaN)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, Inf)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, -Inf)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, NaN; nonfinite = :string)) == "\"NaN\""
        @test sprint(io -> Friedman.write_json_value(io, Inf; nonfinite = :string)) == "\"Inf\""
        @test sprint(io -> Friedman.write_json_value(io, -Inf; nonfinite = :string)) == "\"-Inf\""
        @test sprint(io -> Friedman.write_json_value(io, missing)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, nothing)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, 3.14159; precision = 2)) == "3.14"
    end

    @testset "Exact MEM.report parity (95% coef default on VARModel + verbatim Economy)" begin
        var_fit = fixture_var_fit()
        huggett_econ = _MEM.Presets.huggett(; n_a = 20)
        @test huggett_econ isa _MEM.Economy

        for backend in (:text, :latex, :html)
            cli_var, warns_v = Friedman.render_report(var_fit; backend = backend)
            @test isempty(warns_v)
            ref_var = _MEM.with_display_backend(backend) do
                sprint(io -> _MEM.report(io, var_fit; conf_level = 0.95))
            end
            @test replace(cli_var, "\r\n" => "\n") == replace(ref_var, "\r\n" => "\n")
            @test occursin(backend === :latex ? "95\\%" : "95%", cli_var)

            cli_hug, warns_h = Friedman.render_report(huggett_econ; backend = backend)
            @test isempty(warns_h)
            assert_report_parity(huggett_econ, cli_hug; backend = backend)
        end

        # Verify unsupported report kwarg emits a clean warning without throwing
        rep_text, rep_warns = Friedman.render_report(huggett_econ; backend = :text, max_rows = 10)
        assert_report_parity(huggett_econ, rep_text; backend = :text)
        @test !isempty(rep_warns)

        # End-to-end CLI dispatch `report --handle ... --format text|latex|html`
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            Friedman.save_handle(var_fit, "var.jld2"; ctx = ctx)
            Friedman.save_handle(huggett_econ, "huggett.jld2"; ctx = ctx)

            for fmt_str in ("text", "latex", "html")
                bk = Symbol(fmt_str)
                code_v, rendered_v = Friedman.dispatch(["report", "--handle", "var.jld2", "--format", fmt_str]; ctx = ctx)
                @test code_v == 0
                ref_v = _MEM.with_display_backend(bk) do
                    sprint(io -> _MEM.report(io, var_fit; conf_level = 0.95))
                end
                @test replace(rendered_v, "\r\n" => "\n") == replace(ref_v, "\r\n" => "\n")

                code_h, rendered_h = Friedman.dispatch(["report", "--handle", "huggett.jld2", "--format", fmt_str]; ctx = ctx)
                @test code_h == 0
                assert_report_parity(huggett_econ, rendered_h; backend = bk)
            end
        end
    end

    @testset "0-based IRF horizon report normalization (#397)" begin
        var_fit = fixture_var_fit()
        irf_obj = _MEM.irf(var_fit, 10)
        fevd_obj = _MEM.fevd(var_fit, 10)

        for bk in (:text, :latex, :html)
            irf_rep, irf_w = Friedman.render_report(irf_obj; backend = bk)
            @test isempty(irf_w)
            @test occursin("h=0", irf_rep)
            @test occursin("h=4", irf_rep)
            @test occursin("h=9", irf_rep)
            @test !occursin("h=10", irf_rep)

            # FEVD is 1-based (horizon 1..10) and must NOT be shifted to h=0
            fevd_rep, fevd_w = Friedman.render_report(fevd_obj; backend = bk)
            @test isempty(fevd_w)
            @test occursin("h = 1", fevd_rep)
            @test !occursin("h = 0", fevd_rep)
        end

        # Direct normalization helper handles h = k spacing and preserves already-0-based reports
        @test Friedman.normalize_upstream_report(irf_obj, "Shock\n  h=1   h=4   h=10\n", :text) == "Shock\n  h=0   h=3    h=9\n"
        @test Friedman.normalize_upstream_report(irf_obj, "<th>h=1</th><th>h=10</th>", :html) == "<th>h=0</th><th>h=9</th>"
        @test Friedman.normalize_upstream_report(irf_obj, "\\textbf{h=1} & \\textbf{h=10}", :latex) == "\\textbf{h=0} & \\textbf{h=9}"
        @test Friedman.normalize_upstream_report(irf_obj, "Title: h = 1 and h = 4", :text) == "Title: h = 0 and h = 3"
        @test Friedman.normalize_upstream_report(irf_obj, "h=0  h=1  h=4", :text) == "h=0  h=1  h=4"
    end

    @testset "Consistent 95% --conf-level reconciliation across models (#397)" begin
        var_fit = fixture_var_fit()
        ts = fixture_ts_data()
        reg_fit = _MEM.estimate_reg(ts.data[:, 1], hcat(ones(size(ts.data, 1)), ts.data[:, 2:3]))
        irf_obj = _MEM.irf(var_fit, 6)
        huggett_econ = _MEM.Presets.huggett(; n_a = 20)

        @test Friedman.default_coef_conf_level(var_fit) === 0.95
        @test Friedman.default_coef_conf_level(reg_fit) === 0.95
        @test Friedman.default_coef_conf_level(irf_obj) === nothing
        @test Friedman.default_coef_conf_level(huggett_econ) === nothing

        # RegModel default JSON CIs reconciled to 95% (overriding MEM micro 90% default)
        t_reg95 = Friedman.extract_tables(reg_fit)[1].columns
        ci_reg95 = _MEM.confint(reg_fit; level = 0.95)
        @test isapprox(t_reg95.ci_lower, Float64.(ci_reg95[:, 1]); atol = 1e-12, rtol = 1e-12)
        @test isapprox(t_reg95.ci_upper, Float64.(ci_reg95[:, 2]); atol = 1e-12, rtol = 1e-12)

        # Explicit --conf-level 0.90 override on extract_tables & ok_envelope & render_report
        t_reg90 = Friedman.extract_tables(reg_fit; conf_level = 0.90)[1].columns
        ci_reg90 = _MEM.confint(reg_fit; level = 0.90)
        @test isapprox(t_reg90.ci_lower, Float64.(ci_reg90[:, 1]); atol = 1e-12, rtol = 1e-12)
        @test isapprox(t_reg90.ci_upper, Float64.(ci_reg90[:, 2]); atol = 1e-12, rtol = 1e-12)

        rep_reg95, w95 = Friedman.render_report(reg_fit; backend = :text)
        @test isempty(w95) && occursin("95%", rep_reg95)
        rep_reg90, w90 = Friedman.render_report(reg_fit; backend = :text, conf_level = 0.90)
        @test isempty(w90) && occursin("90%", rep_reg90)

        err_bad_cl = try Friedman.extract_tables(reg_fit; conf_level = 1.5); nothing catch ex; ex end
        @test err_bad_cl isa Friedman.FrdcError && err_bad_cl.code == "usage/out-of-range" && err_bad_cl.exit_code == 2
        err_bool_cl = try Friedman.extract_tables(reg_fit; conf_level = true); nothing catch ex; ex end
        @test err_bool_cl isa Friedman.FrdcError && err_bool_cl.code == "usage/invalid-type" && err_bool_cl.exit_code == 2
    end

    @testset "Zero type-stringification in extract_tables (#403)" begin
        var_fit = fixture_var_fit()

        # 1. plot --describe clean vector cells
        desc = Friedman.describe_plot_target(var_fit)
        desc_views = Friedman.extract_tables(desc)
        @test !_has_type_stringification(desc_views)
        desc_kv = Dict(k => v for (k, v) in zip(desc_views[1].columns.key, desc_views[1].columns.value))
        @test desc_kv["supported_formats"] == "svg, png, pdf, html"
        @test desc_kv["themes"] == "default, dark"

        # 2. Mixed Dict with nested dicts (handle.diff-manifests & bundle handle.info)
        diff_res = Friedman.diff_manifests(Dict("a" => 1, "b" => 2), Dict("a" => 1, "b" => 3))
        diff_views = Friedman.extract_tables(diff_res)
        @test !_has_type_stringification(diff_views)
        @test any(v -> v.name == "diffs", diff_views)
        d_tbl = first(filter(v -> v.name == "diffs", diff_views)).columns
        @test d_tbl.key == ["b"] && d_tbl.left == [2] && d_tbl.right == [3]

        mktempdir() do dir
            bctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            Friedman.save_handle(var_fit, "ws.jld2#m1"; ctx = bctx)
            Friedman.save_handle(fixture_ts_data(), "ws.jld2#m2"; ctx = bctx)
            binfo = Friedman.inspect_handle("ws.jld2"; ctx = bctx)
            binfo_views = Friedman.extract_tables(binfo)
            @test !_has_type_stringification(binfo_views)
            @test any(v -> v.name == "entries", binfo_views)
        end

        # 3. Non-Gaussian SVAR (ICASVARResult) preserves "result" view #1 + impact_matrix, W, Q cleanly
        ica_res = _MEM.identify_fastica(var_fit; seed = 42)
        ica_views = Friedman.extract_tables(ica_res)
        @test !_has_type_stringification(ica_views)
        ica_names = Set(String[v.name for v in ica_views])
        @test ica_views[1].name == "result"
        @test "impact_matrix" in ica_names && "W" in ica_names && "Q" in ica_names

        # 4. Single-vector, multi-length, matrix, vector-of-matrix, and dict structs
        ps = _MEM.panel_summary(fixture_panel_data())
        ps_views = Friedman.extract_tables(ps)
        @test !_has_type_stringification(ps_views) && any(v -> v.name == "varnames", ps_views)

        nw = _MEM.NegativeWeightResult{Float64}(true, 1, -0.25, [0.75, 0.5, -0.25], [(2000, 2001), (2000, 2002), (2001, 2002)])
        nw_views = Friedman.extract_tables(nw)
        @test !_has_type_stringification(nw_views) && nw_views[1].name == "result" && any(v -> v.name == "weights", nw_views)

        id_diag = _MEM.IdentificationDiagnostics{Float64}([:alpha, :beta], [0.36, 0.99], 2, 2, 4, 2, [1.2, 0.4, 0.1], 1e-8, zeros(2, 1), true)
        id_views = Friedman.extract_tables(id_diag)
        @test !_has_type_stringification(id_views)
        @test any(v -> v.name == "singular_values", id_views) && any(v -> v.name == "null_space", id_views)

        pr = _MEM.PolicyRule(; outcomes = [:y], instruments = [:r], A_x = [Matrix{Float64}(I, 2, 2)], A_z = [Matrix{Float64}(I, 2, 2)])
        pr_views = Friedman.extract_tables(pr)
        @test !_has_type_stringification(pr_views)
        @test any(v -> v.name == "A_x", pr_views) && any(v -> v.name == "A_z", pr_views)

        pat = _MEM.SVARPattern([1.0 0.0; NaN 1.0], [1.0 0.0; 0.0 1.0])
        pat_views = Friedman.extract_tables(pat)
        @test !_has_type_stringification(pat_views) && any(v -> v.name == "A", pat_views) && any(v -> v.name == "B", pat_views)

        dmap = _MEM.DeterminacyMap{Float64}([:phi], [[1.1, 1.5]], reshape([1, 1], 2, 1), ones(Int, 2, 1, 2), Dict{Tuple{Int,Int},String}(), Dict(:phi => 1.5), 1.0 + 1e-6, :gensys)
        dmap_views = Friedman.extract_tables(dmap)
        @test !_has_type_stringification(dmap_views)
        @test any(v -> v.name == "verdict", dmap_views) && any(v -> v.name == "axes", dmap_views) && any(v -> v.name == "base_values", dmap_views)

        brant = _MEM.BrantTestResult{Float64}(2.5, 0.28, 2, [1.1, 1.4], [0.2 0.3; 0.4 0.5])
        brant_views = Friedman.extract_tables(brant)
        @test !_has_type_stringification(brant_views)
        @test brant_views[1].name == "result"
        @test any(v -> v.name == "test", brant_views) && any(v -> v.name == "per_variable", brant_views) && any(v -> v.name == "binary_coefs", brant_views)

        dss = _MEM.DSGEStateSpace{Float64}([0.5 0.0; 0.1 0.4], reshape([1.0, 0.0], 2, 1), [1.0 0.0], [0.0], fill(0.01, 1, 1), fill(1.0, 1, 1))
        dss_views = Friedman.extract_tables(dss)
        @test !_has_type_stringification(dss_views)
        @test any(v -> v.name == "G1", dss_views) && any(v -> v.name == "Z", dss_views) && any(v -> v.name == "d", dss_views)
    end

    @testset "Readable fallback spill, DAG & format-aware spill, CSV guard, filters, batch keys & errors" begin
        mktempdir() do dir
            ws = joinpath(dir, "spill_io")
            mkpath(ws)

            # 1. Fallback table-spill .jld2 readable by inspect_handle, list_handle_keys, load_handle, handle.show, data.export
            ctx_sp = Friedman.ExecutionContext(; cwd = ws, data_root = ws, agent_id = "tester", max_output_bytes = 2048)
            big_nt = (idx = collect(1:200), x = Float64.(1:200), y = Float64.(201:400))
            big_env = Friedman.ok_envelope("test.big", big_nt, ctx_sp)
            sp_env = Friedman.apply_output_budget_spill(big_env, ctx_sp)
            sp_art = first(filter(a -> a.kind == "spill", sp_env.artifacts))
            @test isfile(sp_art.path)

            sp_info = Friedman.inspect_handle(sp_art.path; ctx = ctx_sp)
            @test sp_info["spill"] === true && sp_info["format_version"] == 2 && sp_info["op"] == "test.big"
            @test sp_info["table_names"] == ["result"]
            @test Friedman.list_handle_keys(sp_art.path; ctx = ctx_sp) == ["result"]

            sp_loaded = Friedman.load_handle(sp_art.path; ctx = ctx_sp)
            @test length(sp_loaded) == 1 && sp_loaded[1].name == "result" && length(sp_loaded[1].columns.idx) == 200
            sp_keyed = Friedman.load_handle(sp_art.path * "#result"; ctx = ctx_sp)
            @test length(sp_keyed) == 1 && sp_keyed[1].columns.x[1] == 1.0

            env_show = Friedman.execute_op("handle.show", Dict{String,Any}("handle" => sp_art.path, "view" => "result"), ctx_sp; select = "idx,x", max_rows = 5)
            @test env_show.status == "ok" && env_show.tables[1].nrows_returned == 5 && keys(env_show.tables[1].columns) == (:idx, :x)

            env_exp = Friedman.execute_op("data.export", Dict{String,Any}("handle" => sp_art.path, "out" => "spilled.csv", "view" => "result"), ctx_sp)
            @test env_exp.status == "ok" && isfile(joinpath(ws, "spilled.csv"))
            exp_cols = Friedman.read_csv_columns(joinpath(ws, "spilled.csv"))
            @test length(exp_cols.idx) == 200

            # 2. DAG spill (mode="dag") spills node tables & truncates inline node tables
            dag_nodes = Dict{String,Any}(
                "step1" => Dict{String,Any}(
                    "op" => "data.simulate",
                    "status" => "ok",
                    "emitted" => true,
                    "tables" => Dict{String,Any}[
                        Dict{String,Any}(
                            "name" => "result",
                            "layout" => "columnar",
                            "schema" => Dict{String,String}[Dict("name" => "t", "type" => "int64"), Dict("name" => "v", "type" => "float64")],
                            "nrows_total" => 250,
                            "nrows_returned" => 250,
                            "truncated" => false,
                            "columns" => Dict{String,Any}("t" => collect(1:250), "v" => Float64.(1:250)),
                        ),
                    ],
                ),
            )
            dag_env = Friedman.Envelope(
                2, "dag", "ok", "run", Dict{String,Any}("cli_version" => Friedman.FRDC_VERSION),
                Friedman.TablePayload[], Dict{String,String}(), Friedman.ArtifactPayload[],
                dag_nodes, String[], nothing,
            )
            ctx_dag_sp = Friedman.ExecutionContext(; cwd = ws, data_root = ws, max_output_bytes = 2048)
            dag_sp = Friedman.apply_output_budget_spill(dag_env, ctx_dag_sp)
            dag_json = Friedman.render_output(dag_sp, ctx_dag_sp)
            @test ncodeunits(dag_json) <= 2048
            dag_art = first(filter(a -> a.kind == "spill", dag_sp.artifacts))
            @test isfile(dag_art.path)
            @test Friedman.list_handle_keys(dag_art.path; ctx = ctx_dag_sp) == ["step1.result"]
            @test dag_sp.nodes["step1"]["tables"][1]["nrows_returned"] < 250
            @test dag_sp.nodes["step1"]["tables"][1]["truncated"] === true

            # 3. Format-aware spill preserves env.reports for :text, :latex, :html
            for fmt in (:text, :latex, :html)
                ctx_fmt = Friedman.ExecutionContext(; cwd = ws, data_root = ws, format = fmt, max_output_bytes = 256)
                env_rep = Friedman.ok_envelope("report", big_nt, ctx_fmt; reports = Dict(String(fmt) => "FORMATTED REPORT CONTENT"))
                kept = Friedman.apply_output_budget_spill(env_rep, ctx_fmt)
                @test kept === env_rep
                @test kept.reports[String(fmt)] == "FORMATTED REPORT CONTENT"
                @test isempty(kept.artifacts)
            end

            # 4. Multi-table CSV guard throws usage/ambiguous-view (exit 2)
            t1 = Friedman.TablePayload("t1", Dict{String,String}[Dict("name" => "a", "type" => "int64")], 1, 1, false, (a = [1],))
            t2 = Friedman.TablePayload("t2", Dict{String,String}[Dict("name" => "b", "type" => "int64")], 1, 1, false, (b = [2],))
            env_multi = Friedman.Envelope(2, "single", "ok", "test", Dict{String,Any}(), [t1, t2], Dict{String,String}(), Friedman.ArtifactPayload[], nothing, String[], nothing)
            err_csv = try Friedman.render_output(env_multi, Friedman.ExecutionContext(; format = :csv)); nothing catch ex; ex end
            @test err_csv isa Friedman.FrdcError && err_csv.code == "usage/ambiguous-view" && err_csv.exit_code == 2
            @test occursin("t1", err_csv.message) && occursin("t2", err_csv.message)

            # 5. Strict _parse_horizon_filter & accurate truncated flag after filtering
            for bad_h in ("bad", "1:0:5", "1:2:3:4", "a:5", true)
                eh = try Friedman._parse_horizon_filter(bad_h); nothing catch ex; ex end
                @test eh isa Friedman.FrdcError && eh.code == "usage/invalid-type" && eh.exit_code == 2
            end
            filtered_tp = Friedman.TablePayload("irf", Dict{String,String}[Dict("name" => "horizon", "type" => "int64")], 20, 3, false, (horizon = [0, 1, 4],))
            @test Friedman._truncate_table_head(filtered_tp, 100).truncated === false
            @test Friedman._truncate_table_head(filtered_tp, 2).truncated === true

            # 6. Hierarchical '/' bundle keys in save_bundle_batch! & data/not-serializable fix_hint
            ts = fixture_ts_data()
            b_arts = Friedman.save_bundle_batch!(["group/m1" => ts, "group/m2" => ts], "hier.jld2"; ctx = ctx_sp, mode = :replace)
            @test length(b_arts) == 2 && Set(Friedman.list_handle_keys("hier.jld2"; ctx = ctx_sp)) == Set(["group/m1", "group/m2"])
            @test Friedman.load_handle("hier.jld2#group/m1"; ctx = ctx_sp, cache = nothing) isa _MEM.TimeSeriesData

            err_ns = try Friedman.save_handle(Dict("a" => 1), "nope.jld2"; ctx = ctx_sp); nothing catch ex; ex end
            @test err_ns isa Friedman.FrdcError && err_ns.code == "data/not-serializable"
            @test occursin("--save", something(err_ns.fix_hint, "")) && occursin("data.export", something(err_ns.fix_hint, ""))

            # 7. LinearAlgebra singular/posdef/LAPACK mapping & op-aware ConvergenceError suggested_patch
            for lex in (LinearAlgebra.SingularException(2), LinearAlgebra.PosDefException(1), LinearAlgebra.LAPACKException(3))
                fe = Friedman.map_exception(lex; op = "estimate.multivariate.var")
                @test fe.code == "model/singular" && fe.exit_code == 5 && fe.retryable === false && fe.fixable_by_args === true
            end
            cex = _MEM.ConvergenceError("no conv"; iters = 50, max_iter = 50, residual = 1e-2, tol = 1e-8)
            fe_solve = Friedman.map_exception(cex; op = "structural.solve")
            @test fe_solve.suggested_patch == [Dict{String,Any}("op" => "add", "path" => "/params/solver_opts/max_iter", "value" => 2000)]
            fe_svar = Friedman.map_exception(cex; op = "estimate.multivariate.svar")
            @test fe_svar.suggested_patch == [Dict{String,Any}("op" => "add", "path" => "/params/max_iter", "value" => 2000)]
            fe_var = Friedman.map_exception(cex; op = "estimate.multivariate.var")
            @test fe_var.suggested_patch === nothing
        end
    end

    @testset "Headless .svg/.png/.pdf/.html plot export and --describe metadata" begin
        var_fit = fixture_var_fit()
        huggett_econ = _MEM.Presets.huggett(; n_a = 20)

        # describe_plot_target on plottable VARModel vs non-plottable Economy
        desc_var = Friedman.describe_plot_target(var_fit)
        @test desc_var["type"] == "VARModel"
        @test desc_var["plottable"] === true
        @test desc_var["supported_formats"] == ["svg", "png", "pdf", "html"]
        @test desc_var["themes"] == ["default", "dark"]
        @test desc_var["supported_kwargs"] isa Vector{String}

        desc_econ = Friedman.describe_plot_target(huggett_econ)
        @test desc_econ["type"] == "Economy"
        @test desc_econ["plottable"] === false

        mktempdir() do dir
            # Reusable harness verifies .svg, .png, .pdf, .html magic headers and SHA-256
            arts = assert_plot_export(var_fit, dir; formats = (:svg, :png, :pdf, :html))
            @test length(arts) == 4

            # Default vs dark theme SVG output differs
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            art_dark = Friedman.export_plot(var_fit, "figure_dark.svg"; ctx = ctx, theme = :dark)
            @test art_dark.sha256 != arts[:svg].sha256
            @test art_dark.meta["theme"] == "dark"

            # Non-plottable object throws typed spec/not-plottable (exit 4)
            err_np = try
                Friedman.export_plot(huggett_econ, "nope.svg"; ctx = ctx)
                nothing
            catch e
                e
            end
            @test err_np isa Friedman.FrdcError
            @test err_np.code == "spec/not-plottable"
            @test err_np.exit_code == 4

            # End-to-end CLI dispatch `plot --handle ... --describe` and `--out`
            Friedman.save_handle(var_fit, "var.jld2"; ctx = ctx)
            code_d, out_d = Friedman.dispatch(
                ["plot", "--handle", "var.jld2", "--describe"];
                ctx = ctx,
            )
            @test code_d == 0
            env_d = assert_envelope_v2(out_d)
            @test env_d["op"] == "plot"

            code_p, out_p = Friedman.dispatch(
                ["plot", "--handle", "var.jld2", "--out", "cli_plot.svg", "--theme", "dark"];
                ctx = ctx,
            )
            @test code_p == 0
            env_p = assert_envelope_v2(out_p)
            @test length(env_p["artifacts"]) == 1
            @test env_p["artifacts"][1]["format"] == "svg"
            @test isfile(joinpath(dir, "cli_plot.svg"))
        end
    end

    @testset "Reusable contract harness JLD2 round-trip on Economy and VARModel" begin
        mktempdir() do dir
            reloaded_var = assert_jld2_roundtrip(fixture_var_fit(), dir)
            @test reloaded_var isa _MEM.VARModel

            reloaded_rbc = assert_jld2_roundtrip(fixture_rbc_economy(), dir)
            @test reloaded_rbc isa _MEM.Economy
        end
    end

    @testset "Live --view plot round-trips, Hamilton overlay, zero REPL leak & batch int selectors (#415, HALL-15)" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir)
            ts = fixture_ts_data()
            pd = fixture_panel_data()
            var_fit = fixture_var_fit()
            pvar_fit = _MEM.estimate_pvar_feols(pd, 1; dependent_vars = ["y", "x1"])
            reg_fit = _MEM.estimate_reg(ts.data[:, 1], hcat(ones(size(ts.data, 1)), ts.data[:, 2:3]))
            preg_fit = _MEM.estimate_panel_reg(pd, "y", ["x1", "x2"]; model = :fe)

            # Build real ConstrainedOPPResult via registered ops
            Friedman.save_handle(var_fit, "v_rt.jld2"; ctx = ctx)
            e_irf = Friedman.execute_op("irf", Dict{String,Any}("handle" => "v_rt.jld2", "horizons" => 6, "method" => "cholesky"), ctx)
            @test e_irf.status == "ok"
            irf_obj = _MEM.irf(var_fit, 6)
            fc_obj = _MEM.forecast(var_fit, 6)
            Friedman.save_handle(irf_obj, "irf_rt.jld2"; ctx = ctx)
            Friedman.save_handle(fc_obj, "fc_rt.jld2"; ctx = ctx)
            e_ce = Friedman.execute_op("structural.policy.causal-effects", Dict{String,Any}(
                "handle" => "irf_rt.jld2", "policy_shocks" => ["3"],
                "outcomes" => ["y1", "y2"], "instruments" => ["y3"], "horizon" => 6,
            ), ctx; save = "ce_rt.jld2")
            @test e_ce.status == "ok"
            e_copp = Friedman.execute_op("structural.policy.opp", Dict{String,Any}(
                "action" => "constrained", "causal_effects" => "ce_rt.jld2", "forecast" => "fc_rt.jld2",
                "loss" => Dict("outcomes" => ["y1", "y2"], "lambda" => [1.0, 1.0], "horizon" => 6),
                "instrument_path" => Dict("y3" => fill(0.02, 6)),
                "constraints" => Any[Dict("instrument" => "y3", "floor" => -0.5, "horizons" => [1, 6])],
                "method" => "projection", "n_sim" => 8,
            ), ctx; save = "copp_rt.jld2")
            @test e_copp.status == "ok"
            copp_obj = Friedman.load_handle("copp_rt.jld2"; ctx = ctx)
            @test copp_obj isa _MEM.ConstrainedOPPResult

            # Round-trip every discovered view via CLI dispatch `plot --view <v>`
            targets = (
                ("ts", ts),
                ("var", var_fit),
                ("pvar", pvar_fit),
                ("reg", reg_fit),
                ("preg", preg_fit),
                ("copp", copp_obj),
            )
            repl_leak_re = r"PlotOutput\(|PanelSpec\(|Dict\{|Vector\{|NamedTuple|Any\[|\b(?:panels|title|ncols|profile|share_y)="
            for (label, obj) in targets
                hname = "$(label)_vw.jld2"
                Friedman.save_handle(obj, hname; ctx = ctx)
                desc = Friedman.describe_plot_target(obj)
                views = desc["views"]
                @test !isempty(views)
                for vw in views
                    out_svg = "$(label)_$(vw).svg"
                    cmd_args = vw == "binscatter" ?
                        ["plot", "--handle", hname, "--view", vw, "--x-var", "1", "--y-var", "2", "--out", out_svg] :
                        ["plot", "--handle", hname, "--view", vw, "--out", out_svg]
                    rc, out_s = Friedman.dispatch(cmd_args; ctx = ctx)
                    @test rc == 0
                    env = assert_envelope_v2(out_s)
                    @test env["status"] == "ok"
                    @test isfile(joinpath(dir, out_svg))
                    @test !isempty(env["artifacts"])
                    if !isempty(env["artifacts"])
                        fig_txt = JSON3.write(get(env["artifacts"][1]["meta"], "figure", Dict{String,Any}()))
                        @test !occursin(repl_leak_re, fig_txt)
                    end
                    if vw == "binscatter"
                        rc_bs, out_bs = Friedman.dispatch(["plot", "--handle", hname, "--view", vw, "--out", "$(label)_$(vw)_err.svg"]; ctx = ctx)
                        @test rc_bs != 0
                        env_bs = assert_envelope_v2(out_bs)
                        @test env_bs["status"] == "error"
                        @test occursin("binscatter", lowercase(String(env_bs["error"]["message"])))
                    end
                end
            end

            # HamiltonFilterResult original-series overlay & zero REPL leak in meta.figure
            ham = _MEM.filter_hamilton(ts.data[:, 1]; h = 4, p = 2)
            ham_out = joinpath(dir, "ham.html")
            ham_art = Friedman.export_plot(ham, ham_out; ctx = ctx)
            @test isfile(ham_out)
            ham_html = read(ham_out, String)
            @test occursin("original", lowercase(ham_html)) || occursin("series", lowercase(ham_html))
            @test ham_art.meta["figure"] isa AbstractDict && haskey(ham_art.meta["figure"], "panels")
            ham_fig = JSON3.write(ham_art.meta["figure"])
            @test !occursin(repl_leak_re, ham_fig)

            # HALL-15: plot --batch with integer var / shock selectors
            batch_json = JSON3.write(Any[
                Dict("out" => "batch_1.svg", "var" => 1, "shock" => 2),
                Dict("out" => "batch_2.svg", "var" => 2, "shock" => 1),
            ])
            rc_b, out_b = Friedman.dispatch(["plot", "--handle", "irf_rt.jld2", "--batch", batch_json]; ctx = ctx)
            @test rc_b == 0
            env_b = assert_envelope_v2(out_b)
            @test length(env_b["artifacts"]) == 2
            @test isfile(joinpath(dir, "batch_1.svg")) && isfile(joinpath(dir, "batch_2.svg"))
        end
    end
end
