# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using Tables
using MacroEconometricModels
using Friedman

const _MEM = MacroEconometricModels

@testset "Output Streaming, Lossless JSON, Report Parity, and Headless Plotting" begin
    @testset "Tables.jl columnar vs rows vs NDJSON vs CSV streaming" begin
        var_fit = fixture_var_fit()
        @test Tables.istable(var_fit)

        # Columnar JSON layout
        ctx_col = Friedman.ExecutionContext(; format = :json, table_layout = :columnar)
        env_col = Friedman.ok_envelope("test.var", var_fit, ctx_col)
        json_col_str = Friedman.render_output(env_col, ctx_col)
        parsed_col = assert_envelope_v2(json_col_str)
        @test parsed_col["tables"][1]["layout"] == "columnar"
        assert_tables_stream(var_fit, parsed_col["tables"])

        # Row-oriented JSON layout
        ctx_rows = Friedman.ExecutionContext(; format = :json, table_layout = :rows)
        env_rows = Friedman.ok_envelope("test.var", var_fit, ctx_rows)
        json_rows_str = Friedman.render_output(env_rows, ctx_rows)
        parsed_rows = assert_envelope_v2(json_rows_str)
        @test parsed_rows["tables"][1]["layout"] == "rows"
        assert_tables_stream(var_fit, parsed_rows["tables"])

        # NDJSON streaming (one valid JSON object per row)
        ctx_nd = Friedman.ExecutionContext(; format = :ndjson)
        nd_str = Friedman.render_output(env_col, ctx_nd)
        nd_lines = filter(!isempty, split(nd_str, '\n'))
        @test length(nd_lines) == env_col.tables[1].nrows_returned
        first_row_obj = JSON3.read(nd_lines[1])
        @test Set(String[string(k) for k in keys(first_row_obj)]) ==
              Set(String[String(c) for c in keys(Tables.columntable(var_fit))])

        # CSV streaming via pure-Base RFC-4180 writer
        ctx_csv = Friedman.ExecutionContext(; format = :csv)
        csv_str = Friedman.render_output(env_col, ctx_csv)
        parsed_csv = Friedman.read_csv_columns(IOBuffer(csv_str))
        @test collect(keys(parsed_csv)) == collect(keys(Tables.columntable(var_fit)))
        @test length(first(values(parsed_csv))) == env_col.tables[1].nrows_returned
    end

    @testset "Lossless \"NaN\"/\"Inf\"/\"-Inf\" vs null JSON encoding" begin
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
        @test cols["val"][2] == "NaN"
        @test cols["val"][3] == "Inf"
        @test cols["val"][4] == "-Inf"
        @test cols["val"][5] === nothing

        @test cols["opt"][1] == 10
        @test cols["opt"][2] === nothing
        @test cols["opt"][3] === nothing
        @test cols["opt"][4] == 40
        @test cols["opt"][5] == 0.0

        # Direct write_json_value checks including wire_precision rounding
        @test sprint(io -> Friedman.write_json_value(io, NaN)) == "\"NaN\""
        @test sprint(io -> Friedman.write_json_value(io, Inf)) == "\"Inf\""
        @test sprint(io -> Friedman.write_json_value(io, -Inf)) == "\"-Inf\""
        @test sprint(io -> Friedman.write_json_value(io, missing)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, nothing)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, 3.14159; precision = 2)) == "3.14"
    end

    @testset "Exact byte-for-byte MEM.report parity on VARModel and Presets.huggett() Economy" begin
        var_fit = fixture_var_fit()
        huggett_econ = _MEM.Presets.huggett(; n_a = 20)
        @test huggett_econ isa _MEM.Economy

        for target in (var_fit, huggett_econ)
            for backend in (:text, :latex, :html)
                cli_text, warns = Friedman.render_report(target; backend = backend)
                @test isempty(warns)
                assert_report_parity(target, cli_text; backend = backend)
            end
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

            for (fname, target) in (("var.jld2", var_fit), ("huggett.jld2", huggett_econ))
                for fmt_str in ("text", "latex", "html")
                    code, rendered = Friedman.dispatch(
                        ["report", "--handle", fname, "--format", fmt_str];
                        ctx = ctx,
                    )
                    @test code == 0
                    assert_report_parity(target, rendered; backend = Symbol(fmt_str))
                end
            end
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
end
