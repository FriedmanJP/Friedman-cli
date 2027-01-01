# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Logging
using Dates
using JSON3
using MacroEconometricModels
using Friedman

@testset "Unit: Registry Cold-Boot, Param Coercion, CLI Parser, Dispatch, Output & Errors" begin
    @testset "1. Cold-Boot Registry Determinism (_register_all_ops!)" begin
        before_ids = String[op.id for op in Friedman.list_ops()]
        @test length(before_ids) >= 390
        try
            Friedman.clear_registry!()
            @test isempty(Friedman.list_ops())
            Friedman.__init__()
            after_ids = String[op.id for op in Friedman.list_ops()]
            @test after_ids == before_ids
            @test Friedman.get_op_by_path(String["estimate", "multivariate", "var"]).id == "estimate.multivariate.var"
            @test !isempty(Friedman.search_ops("johansen"; limit = 5))
            @test Friedman.parse_pillar_mask("all") === Friedman.PILLAR_ALL_MASK
            @test Friedman.parse_pillar_mask("structural,multivariate") ==
                  (Friedman.PILLAR_BITS[:structural] | Friedman.PILLAR_BITS[:multivariate] | Friedman.PILLAR_BITS[:control])
            err_pm = try Friedman.parse_pillar_mask("not_a_pillar"); nothing catch ex; ex end
            @test err_pm isa Friedman.FrdcError && err_pm.exit_code == 2
        finally
            if isempty(Friedman.list_ops())
                Friedman._register_all_ops!()
            end
        end
    end

    @testset "2. Param Coercion & Type/Range Validation (src/registry/spec.jl)" begin
        spec = Friedman.OpSpec(
            "test.coerce",
            (p, c) -> p;
            pillar = :core,
            summary = "Coercion contract spec.",
            params = Friedman.ParamSpec[
                Friedman.ParamSpec(:s; type = :string, default = nothing),
                Friedman.ParamSpec(:sym; type = :symbol, default = nothing, choices = ["a", "b"]),
                Friedman.ParamSpec(:i; type = :int, default = nothing),
                Friedman.ParamSpec(:f; type = :float, default = nothing),
                Friedman.ParamSpec(:b; type = :bool, default = nothing),
                Friedman.ParamSpec(:j; type = :json, default = nothing),
                Friedman.ParamSpec(:as; type = :array_string, default = nothing),
                Friedman.ParamSpec(:af; type = :array_float, default = nothing),
                Friedman.ParamSpec(:ai; type = :array_int, default = nothing),
            ],
        )

        ok = Friedman.coerce_and_validate_params(spec, Dict{String,Any}(
            "s" => :hello,
            "sym" => :a,
            "i" => 4.0,
            "f" => "3.25",
            "b" => "yes",
            "j" => "{\"k\":[1,2]}",
            "as" => Any[:x, "y"],
            "af" => Any[1, "2.5"],
            "ai" => Any[1, 2.0, "4:2:8"],
        ))
        @test ok[:s] == "hello" && ok[:sym] === :a && ok[:i] == 4 && ok[:f] ≈ 3.25
        @test ok[:b] === true && ok[:j]["k"] == Any[1, 2]
        @test ok[:as] == String["x", "y"] && ok[:af] == Float64[1.0, 2.5] && ok[:ai] == Int[1, 2, 4, 6, 8]

        ok2 = Friedman.coerce_and_validate_params(spec, Dict{String,Any}(
            "b" => "no",
            "as" => "p, q",
            "af" => "1.5, 2.5",
            "ai" => "1:3, 10",
            "j" => Dict("a" => 1),
        ))
        @test ok2[:b] === false && ok2[:as] == String["p", "q"] && ok2[:af] == Float64[1.5, 2.5] && ok2[:ai] == Int[1, 2, 3, 10]

        ok_empty = Friedman.coerce_and_validate_params(spec, Dict{String,Any}("as" => "", "af" => "", "ai" => ""))
        @test isempty(ok_empty[:as]) && isempty(ok_empty[:af]) && isempty(ok_empty[:ai])

        # Every invalid-type rejection emits exit_code=2 with suggested_patch
        bad_cases = [
            Dict{String,Any}("s" => 123),
            Dict{String,Any}("sym" => ""),
            Dict{String,Any}("sym" => 42),
            Dict{String,Any}("i" => true),
            Dict{String,Any}("i" => 2.5),
            Dict{String,Any}("i" => "abc"),
            Dict{String,Any}("i" => [1]),
            Dict{String,Any}("f" => false),
            Dict{String,Any}("f" => "nope"),
            Dict{String,Any}("f" => Dict()),
            Dict{String,Any}("b" => "maybe"),
            Dict{String,Any}("b" => 123),
            Dict{String,Any}("j" => "{bad json"),
            Dict{String,Any}("j" => :sym),
            Dict{String,Any}("as" => Any[123]),
            Dict{String,Any}("as" => 99),
            Dict{String,Any}("af" => Any[true]),
            Dict{String,Any}("af" => Any["bad"]),
            Dict{String,Any}("af" => Any[Dict()]),
            Dict{String,Any}("af" => "1.0,bad"),
            Dict{String,Any}("af" => 99),
            Dict{String,Any}("ai" => Any[true]),
            Dict{String,Any}("ai" => Any["1:0:5"]),
            Dict{String,Any}("ai" => Any[Dict()]),
            Dict{String,Any}("ai" => "1:2:3:4"),
            Dict{String,Any}("ai" => 99),
        ]
        for bc in bad_cases
            err = try Friedman.coerce_and_validate_params(spec, bc); nothing catch ex; ex end
            @test err isa Friedman.FrdcError && err.code == "usage/invalid-type" && err.exit_code == 2
            @test err.suggested_patch !== nothing && !isempty(err.suggested_patch)
        end
    end

    @testset "3. CLI Parser Global Flags, Positional Shorthands & Errors (src/cli/parser.jl)" begin
        mktempdir() do dir
            pfile = joinpath(dir, "params.json")
            write(pfile, "{\"lags\": 2}")

            pc = Friedman.parse_cli_args(String[
                "estimate", "multivariate", "var",
                "--data", ":denmark",
                "--params", "@$(pfile)",
                "--format", "json",
                "--table-layout", "rows",
                "--detail", "summary",
                "--select", "a,b",
                "--horizons", "0:2:6,8",
                "--shocks", "y1,y2",
                "--vars", "y1",
                "--max-rows", "10",
                "--precision", "4",
                "--seed", "1234",
                "--save", "out.jld2",
                "--save-plot", "fig.svg",
                "--plot-theme", "dark",
                "--log-level", "debug",
                "--view", "summary",
                "--max-output-bytes", "32768",
                "--agent-id", "agent-01",
                "--wait-ms", "250",
                "--budget-wall-ms", "5000",
                "--budget-ram-mb", "1024",
            ])
            @test pc.op_id == "estimate.multivariate.var"
            @test pc.raw_params["lags"] == 2
            @test pc.globals.table_layout === :rows && pc.globals.detail === :summary
            @test pc.globals.select == String["a", "b"] && pc.globals.horizons == Int[0, 2, 4, 6, 8]
            @test pc.globals.shocks == String["y1", "y2"] && pc.globals.vars == String["y1"]
            @test pc.globals.max_rows == 10 && pc.globals.precision == 4 && pc.globals.seed == UInt64(1234)
            @test pc.globals.save == "out.jld2" && pc.globals.save_plot == "fig.svg" && pc.globals.plot_theme === :dark
            @test pc.globals.log_level == Logging.Debug && pc.globals.view == "summary"
            @test pc.globals.max_output_bytes == 32768 && pc.globals.agent_id == "agent-01"
            @test pc.globals.wait_ms == 250 && pc.globals.budget_wall_ms == 5000 && pc.globals.budget_ram_mb == 1024

            @test Friedman._parse_log_level("info") == Logging.Info
            @test Friedman._parse_log_level("warning") == Logging.Warn
            @test Friedman._parse_log_level("error") == Logging.Error
            @test Friedman._parse_bool_str("--flag", "1") === true
            @test Friedman._parse_bool_str("--flag", "no") === false
            @test Friedman.parse_cli_args(String["data", "example", "--precision", "exact"]).globals.precision === nothing

            # Positional shorthands
            @test Friedman.parse_cli_args(String["run", "@pipe.json"]).raw_params["spec"] == "@pipe.json"
            @test Friedman.parse_cli_args(String["job", "status", "j-1"]).raw_params["job_id"] == "j-1"
            @test Friedman.parse_cli_args(String["job", "wait", "j-1", "j-2"]).raw_params["job_ids"] == String["j-1", "j-2"]
            @test Friedman.parse_cli_args(String["schema", "multivariate"]).raw_params["pillar"] == "multivariate"
            @test Friedman.parse_cli_args(String["schema", "estimate", "multivariate", "var"]).raw_params["op"] == "estimate.multivariate.var"

            # Parser error contracts
            bad_argvs = [
                (String["-v"], "usage/short-flag-unsupported"),
                (String["data", "example", "--format", "xml"], "usage/invalid-choice"),
                (String["data", "example", "--table-layout", "wide"], "usage/invalid-choice"),
                (String["data", "example", "--detail", "brief"], "usage/invalid-choice"),
                (String["data", "example", "--plot-theme", "neon"], "usage/invalid-choice"),
                (String["data", "example", "--log-level", "verbose"], "usage/invalid-choice"),
                (String["data", "example", "--horizons", "bad"], "usage/invalid-type"),
                (String["data", "example", "--max-rows", "-1"], "usage/invalid-type"),
                (String["data", "example", "--precision", "99"], "usage/invalid-type"),
                (String["data", "example", "--seed", "-5"], "usage/invalid-type"),
                (String["data", "example", "--max-output-bytes", "-2"], "usage/invalid-type"),
                (String["data", "example", "--dataset"], "usage/missing-value"),
                (String["data", "example", "--dataset", "--format", "json"], "usage/missing-value"),
                (String["data", "example", "--params", "@$(joinpath(dir, "missing.json"))"], "data/io-error"),
                (String["data", "example", "extra_pos"], "usage/unexpected-positional"),
            ]
            for (av, exp_code) in bad_argvs
                err = try Friedman.parse_cli_args(av); nothing catch ex; ex end
                @test err isa Friedman.FrdcError && err.code == exp_code
            end
            err_b = try Friedman._parse_bool_str("--flag", "maybe"); nothing catch ex; ex end
            @test err_b isa Friedman.FrdcError && err_b.code == "usage/invalid-type"
        end
    end

    @testset "4. Dispatch Meta Actions, Pillar Scoping, Save+Plot & Partial Exit Codes (src/cli/dispatch.jl)" begin
        mktempdir() do dir
            ctx_json = Friedman.ExecutionContext(; request_id = "d-j", cwd = dir, data_root = dir, format = :json)
            ctx_text = Friedman.ExecutionContext(; request_id = "d-t", cwd = dir, data_root = dir, format = :text)

            for flag in ("--version", "--warranty", "--conditions")
                ec_j, out_j = Friedman.dispatch(String[flag]; ctx = ctx_json)
                @test ec_j == 0 && JSON3.read(out_j)["status"] == "ok"
                ec_t, out_t = Friedman.dispatch(String[flag]; ctx = ctx_text)
                @test ec_t == 0 && !isempty(strip(out_t))
            end

            ec_hj, out_hj = Friedman.dispatch(String["--help"]; ctx = ctx_json)
            hj = JSON3.read(out_hj)
            @test ec_hj == 0 && Int(hj["depth"]) == 0 && hj["pillars"] isa AbstractVector && !isempty(hj["pillars"])
            ec_ht, out_ht = Friedman.dispatch(String["--help"]; ctx = ctx_text)
            @test ec_ht == 0 && !isempty(strip(out_ht))

            ec_h, out_h = Friedman.dispatch(String["estimate", "multivariate", "var", "--help"]; ctx = ctx_json)
            jh = JSON3.read(out_h)
            @test ec_h == 0 && Int(jh["depth"]) == 2 && String(jh["op"]) == "estimate.multivariate.var" && jh["json_schema"] isa AbstractDict

            # Unknown op fuzzy hint & pillar denial
            env_unk = Friedman.execute_op("estimate.multivariate.var_typo", Dict{String,Any}(), ctx_json)
            @test env_unk.status == "error" && env_unk.error.code == "usage/unknown-op"
            @test occursin("Did you mean", something(env_unk.error.fix_hint, ""))

            ctx_scoped = Friedman.ExecutionContext(;
                request_id = "d-sc", cwd = dir, data_root = dir,
                pillar_mask = Friedman.parse_pillar_mask("data"),
            )
            env_den = Friedman.execute_op("io.leontief", Dict{String,Any}("handle" => ":wiot"), ctx_scoped)
            @test env_den.status == "error" && env_den.error.code == "usage/pillar-denied"

            # Combined --save + --save-plot + :text report generation
            ec_sp, out_sp = Friedman.dispatch(String[
                "estimate", "multivariate", "var",
                "--data", ":denmark", "--lags", "2",
                "--save", "v.jld2", "--save-plot", "v.svg", "--plot-theme", "dark",
                "--format", "text",
            ]; ctx = ctx_text)
            @test ec_sp == 0 && isfile(joinpath(dir, "v.jld2")) && isfile(joinpath(dir, "v.svg")) && !isempty(strip(out_sp))

            # Partial DAG worst exit code calculation
            partial_env = Friedman.Envelope(
                2, "dag", "partial", "run", Dict{String,Any}(),
                Friedman.TablePayload[], Dict{String,String}(), Friedman.ArtifactPayload[],
                Dict{String,Any}(
                    "n1" => Dict{String,Any}("status" => "ok"),
                    "n2" => Dict{String,Any}("status" => "error", "error" => Dict{String,Any}("exit_code" => 4)),
                ),
                String[], nothing,
            )
            @test Friedman._envelope_exit_code(partial_env) == 4

            # Schema depth queries (pillar, op, search)
            @test Friedman.build_schema_response(Dict{Symbol,Any}(:pillar => "io"), ctx_json)["depth"] == 1
            @test Friedman.build_schema_response(Dict{Symbol,Any}(:op => "estimate.multivariate.var"), ctx_json)["depth"] == 2
            @test Friedman.build_schema_response(Dict{Symbol,Any}(:search => "johansen"), ctx_json)["depth"] == "search"
        end
    end

    @testset "5. Envelope Slicing, Multi-Format Rendering & Exception Taxonomy (src/output/*)" begin
        cols = (
            horizon = Int[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
            shock = String[i <= 6 ? "s1" : "s2" for i in 1:12],
            variable = String[isodd(i) ? "y1" : "y2" for i in 1:12],
            value = Float64.(1:12),
        )
        sl1, n1, tr1 = Friedman.slice_columns(cols; horizons = "0:2:6,8", shocks = "s1", vars = ["y1"], select = "horizon,value")
        @test n1 == 12 && !tr1 && keys(sl1) == (:horizon, :value) && sl1.horizon == Int[0, 2, 4]

        sl2, _, tr2 = Friedman.slice_columns(cols; horizons = 2)
        @test !tr2 && sl2.horizon == Int[2]
        sl3, _, _ = Friedman.slice_columns(cols; horizons = Any[1, "3"], shocks = :s1, vars = :y2, select = :value)
        @test keys(sl3) == (:value,) && sl3.value == Float64[2.0, 4.0]
        sl4, _, tr4 = Friedman.slice_columns(cols; detail = :summary)
        @test tr4 && length(sl4.horizon) == 10
        sl5, _, tr5 = Friedman.slice_columns(cols; max_rows = 3)
        @test tr5 && length(sl5.horizon) == 3

        err_col = try Friedman.slice_columns(cols; select = "missing_col"); nothing catch ex; ex end
        @test err_col isa Friedman.FrdcError && err_col.code == "usage/unknown-column"

        # render_report backends, unsupported backend & option warnings, non-reportable fallback
        vfit = fixture_var_fit()
        for bk in (:text, :latex, :html)
            txt, ws = Friedman.render_report(vfit; backend = bk, conf_level = 0.9, repro = true, max_rows = 5)
            @test !isempty(strip(txt)) && ws isa Vector{String}
        end
        txt_fb, ws_fb = Friedman.render_report(Dict("x" => 1); backend = :text, max_rows = 5)
        @test occursin("x", txt_fb) && !isempty(ws_fb)
        err_bk = try Friedman.render_report(vfit; backend = :pdf); nothing catch ex; ex end
        @test err_bk isa Friedman.FrdcError && err_bk.code == "usage/invalid-backend"

        # render_output across json(rows), ndjson (multi-table + error), csv (table + error), text fallback (table + error + empty)
        ctx_nd = Friedman.ExecutionContext(; format = :ndjson, wire_precision = 3)
        ctx_csv = Friedman.ExecutionContext(; format = :csv)
        ctx_txt = Friedman.ExecutionContext(; format = :text)
        ctx_rows = Friedman.ExecutionContext(; format = :json, table_layout = :rows, wire_precision = 3)

        t1 = Friedman.TablePayload("t1", Dict{String,String}[Dict("name" => "a", "type" => "float")], 2, 2, false, (a = [1.23456, 2.5],))
        t2 = Friedman.TablePayload("t2", Dict{String,String}[Dict("name" => "b", "type" => "string")], 3, 1, true, (b = ["x"],))
        env_multi = Friedman.Envelope(2, "single", "ok", "test", Dict{String,Any}(), [t1, t2], Dict{String,String}(), Friedman.ArtifactPayload[], nothing, String[], nothing)
        nd_out = Friedman.render_output(env_multi, ctx_nd)
        @test occursin("\"_table\":\"t1\"", nd_out) && occursin("\"_table\":\"t2\"", nd_out)
        env_single = Friedman.Envelope(2, "single", "ok", "test", Dict{String,Any}(), [t1], Dict{String,String}(), Friedman.ArtifactPayload[], nothing, String[], nothing)
        @test occursin("a\n", Friedman.render_output(env_single, ctx_csv))
        err_csv_multi = try Friedman.render_output(env_multi, ctx_csv); nothing catch ex; ex end
        @test err_csv_multi isa Friedman.FrdcError && err_csv_multi.code == "usage/ambiguous-view" && err_csv_multi.exit_code == 2
        txt_fb_out = Friedman.render_output(env_multi, ctx_txt)
        @test occursin("# t1", txt_fb_out) && occursin("truncated", txt_fb_out)
        rows_out = JSON3.read(Friedman.render_output(env_multi, ctx_rows))
        @test rows_out["tables"][1]["layout"] == "rows"

        env_empty = Friedman.Envelope(2, "single", "ok", "test", Dict{String,Any}(), Friedman.TablePayload[], Dict{String,String}(), Friedman.ArtifactPayload[], nothing, String[], nothing)
        @test occursin("status: ok", Friedman.render_output(env_empty, ctx_txt))
        @test occursin("\"status\":\"ok\"", Friedman.render_output(env_empty, ctx_nd))
        @test Friedman.render_output(env_empty, ctx_csv) == ""

        err_obj = Friedman.FrdcError("usage/bad", "bad input"; fix_hint = "try again")
        @test occursin("hint: try again", sprint(showerror, err_obj))
        env_err = Friedman.error_envelope("test", err_obj, ctx_txt)
        @test occursin("ERROR [usage/bad]", Friedman.render_output(env_err, ctx_txt))
        @test occursin("usage/bad", Friedman.render_output(env_err, ctx_csv))
        @test occursin("usage/bad", Friedman.render_output(env_err, ctx_nd))
        err_fmt = try Friedman.render_output(env_empty, Friedman.ExecutionContext(; format = :xml)); nothing catch ex; ex end
        @test err_fmt isa Friedman.FrdcError && err_fmt.code == "usage/invalid-format"

        # Exception taxonomy (exit_code_for, error_exit_class, map_exception across all MacroModelError subtypes)
        @test Friedman.exit_code_for("spec/x") == 4 && Friedman.exit_code_for("model/x") == 5 && Friedman.exit_code_for("env/x") == 6 && Friedman.exit_code_for("other") == 1
        @test Friedman.error_exit_class(MacroEconometricModels.DataValidationError) == 3
        @test Friedman.error_exit_class(MacroEconometricModels.SerializationError) == 3
        @test Friedman.error_exit_class(MacroEconometricModels.SpecificationError) == 4
        @test Friedman.error_exit_class(MacroEconometricModels.ConvergenceError) == 5
        @test Friedman.error_exit_class(MacroEconometricModels.IdentificationError) == 5
        @test Friedman.error_exit_class(MacroEconometricModels.SingularSystemError) == 5
        @test Friedman.error_exit_class(MacroEconometricModels.DSGESolveError) == 5
        @test Friedman.error_exit_class(MacroEconometricModels.StochasticSingularityError) == 5

        mapped_cases = [
            (MacroEconometricModels.DataValidationError("missing vals"; columns = ["y1"], n_missing = 3), "data/validation", 3),
            (MacroEconometricModels.SerializationError("corrupt"), "data/serialization", 3),
            (MacroEconometricModels.SpecificationError("bad lags"; context = "var"), "spec/invalid", 4),
            (MacroEconometricModels.ConvergenceError("no conv"; iters = 50, max_iter = 50, residual = 1e-2, tol = 1e-8), "model/convergence", 5),
            (MacroEconometricModels.IdentificationError("rank deficient"; rank = 1, required_rank = 2), "model/identification", 5),
            (MacroEconometricModels.SingularSystemError("collinear"; collinear_vars = ["x1"], cond = 1e16), "model/singular", 5),
            (MacroEconometricModels.DSGESolveError("bk fail"), "model/dsge-solve", 5),
            (MacroEconometricModels.StochasticSingularityError("too many obs"), "model/stochastic-singularity", 5),
            (ArgumentError("Requires Ipopt package"), "env/missing-optional-dep", 6),
            (ArgumentError("invalid lag"), "spec/invalid", 4),
            (DomainError(-1.0, "negative"), "model/domain", 5),
            (DimensionMismatch("3 vs 4"), "spec/dimension-mismatch", 4),
            (SystemError("missing file", 2), "data/io-error", 3),
            (ErrorException("boom"), "internal/unexpected", 1),
        ]
        for (ex, exp_code, exp_ec) in mapped_cases
            fe = Friedman.map_exception(ex; op = "estimate.multivariate.var")
            @test fe.code == exp_code && fe.exit_code == exp_ec
            @test fe.schema_ref == "frdc://schema/estimate.multivariate.var"
        end
    end

    @testset "6. v2.1.1 Regression Gates (UX-05/06/09..12, UX-15, UX-17, M222-06/07)" begin
        mktempdir() do dir
            ctx = Friedman.ExecutionContext(; request_id = "v211", cwd = dir, data_root = dir, format = :json)
            ctx_t = Friedman.ExecutionContext(; request_id = "v211-t", cwd = dir, data_root = dir, format = :text)

            # UX-05: JSON-array CLI flags preserve native types & reject malformed bracketed JSON
            pc_th = Friedman.parse_cli_args(String["data", "truth", "--truth", "arma_spectrum", "--theta", "[0.1,-0.05]"]; ctx = ctx)
            @test pc_th.raw_params["theta"] == Any[0.1, -0.05]
            pc_tc = Friedman.parse_cli_args(String["data", "transform-tcode", "--data", ":fred_md", "--tcodes", "[5,5,1,1]"]; ctx = ctx)
            @test pc_tc.raw_params["tcodes"] == Any[5, 5, 1, 1]
            pc_cl = Friedman.parse_cli_args(String["estimate", "multivariate", "var", "--data", ":denmark", "--cols", "[\"LRM\",\"LRY\"]"]; ctx = ctx)
            @test pc_cl.raw_params["cols"] == String["LRM", "LRY"]
            err_bad_arr = try Friedman.parse_cli_args(String["data", "truth", "--truth", "arma_spectrum", "--theta", "[bad]"]; ctx = ctx); nothing catch ex; ex end
            @test err_bad_arr isa Friedman.FrdcError && err_bad_arr.code == "usage/invalid-type"

            # UX-06: -h hint, root text help global-flag choices & FRDC_FORMAT via ctx.env (zero ENV mutation)
            err_h = try Friedman.parse_cli_args(String["-h"]; ctx = ctx); nothing catch ex; ex end
            @test err_h isa Friedman.FrdcError && occursin("--help --out-format text", something(err_h.fix_hint, ""))
            ec_rh, out_rh = Friedman.dispatch(String["--help"]; ctx = ctx_t)
            @test ec_rh == 0 && occursin("{json|ndjson|csv|text|latex|html}", out_rh)
            ctx_ef = Friedman.ExecutionContext(; request_id = "ef", cwd = dir, data_root = dir, env = Dict{String,String}("FRDC_FORMAT" => "text"))
            @test Friedman.parse_cli_args(String["data", "example", "--dataset", "denmark"]; ctx = ctx_ef).globals.format === :text
            @test Friedman.parse_cli_args(String["data", "example", "--dataset", "denmark", "--out-format", "json"]; ctx = ctx_ef).globals.format === :json
            ctx_ef_bad = Friedman.ExecutionContext(; request_id = "efb", cwd = dir, data_root = dir, env = Dict{String,String}("FRDC_FORMAT" => "bogus"))
            err_ef = try Friedman.parse_cli_args(String["data", "example"]; ctx = ctx_ef_bad); nothing catch ex; ex end
            @test err_ef isa Friedman.FrdcError && err_ef.code == "usage/invalid-choice"

            # UX-09: 2D numeric JSON matrix on math.safe-cholesky
            ec_chol, out_chol = Friedman.dispatch(String[
                "math", "safe-cholesky", "--matrix", "[[2.0,0.5],[0.5,1.0]]",
            ]; ctx = ctx)
            @test ec_chol == 0 && JSON3.read(out_chol)["status"] == "ok"

            # UX-10: --out-format text report --backend latex|html emits full body (matching report.refs)
            vfit = fixture_var_fit()
            Friedman.save_handle(vfit, "var_ux.jld2"; ctx = ctx)
            for bk in ("latex", "html")
                ec_r, out_r = Friedman.dispatch(String[
                    "--out-format", "text", "report", "--handle", "var_ux.jld2", "--backend", bk,
                ]; ctx = ctx)
                @test ec_r == 0 && length(out_r) > 200
                @test (bk == "latex" ? occursin("\\begin", out_r) : occursin("<", out_r))
            end
            ec_rr, out_rr = Friedman.dispatch(String[
                "--out-format", "text", "report", "refs", "--key", "johansen", "--format", "bibtex",
            ]; ctx = ctx)
            @test ec_rr == 0 && occursin("@article", lowercase(out_rr))

            # UX-11: columnar NamedTuple row-oriented text tables (zero Bool[1], zero >6-row '…' truncation)
            big_nt = (id = collect(1:10), status = [i <= 8 ? "ok" : "error" for i in 1:10], flag = [isodd(i) for i in 1:10])
            big_txt, _ = Friedman.render_report(big_nt; backend = :text, max_rows = 20)
            @test !occursin("…", big_txt) && occursin("10", big_txt)
            one_nt = (ok = [true], kernel = ["bartlett"])
            one_txt, _ = Friedman.render_report(one_nt; backend = :text)
            @test occursin("true", one_txt) && !occursin("Bool[", one_txt) && occursin("bartlett", one_txt)

            # UX-11: >=7-point sweep with failing + indeterminate phi_pi points emits warnings[] and error column
            nk_dsl = """
            @model TinySweepNK begin
                @parameters begin
                    beta = 0.99; kappa = 0.15; sigma = 1.0; phi_pi = 1.5; rho_a = 0.8
                end
                @variables y, pi_inf, r, a
                @shocks eps_a
                @equations begin
                    :is => y[t] = 𝔼[y[t + 1]] - (1 / sigma) * (r[t] - 𝔼[pi_inf[t + 1]]) + a[t]
                    :nkpc => pi_inf[t] = beta * 𝔼[pi_inf[t + 1]] + kappa * y[t]
                    :tr => r[t] = phi_pi * pi_inf[t]
                    :ex => a[t] = rho_a * a[t - 1] + eps_a[t]
                end
                @steady_state begin y = 0.0; pi_inf = 0.0; r = 0.0; a = 0.0 end
            end
            """
            env_nk = Friedman.execute_op("structural.build", Dict{String,Any}("code" => nk_dsl), ctx; save = "nk_sw.jld2")
            @test env_nk.status == "ok"
            env_sw = Friedman.execute_op("sweep", Dict{String,Any}(
                "handle" => "nk_sw.jld2",
                "grid" => Dict("phi_pi" => Any[0.5, 0.7, 0.9, 1.2, 1.5, 2.0, "bad"]),
                "metrics" => ["determined", "irf.y.0"],
            ), ctx)
            @test env_sw.status == "ok" && !isempty(env_sw.warnings)
            @test hasproperty(env_sw.tables[1].columns, :error)
            @test count(!=("ok"), env_sw.tables[1].columns[:status]) >= 1

            # UX-12: export_julia_script normalizes "unknown" -> MEMS_VERSION, live BLAS config & seed=none (deterministic)
            sc_norm = Friedman.export_julia_script(Dict{String,Any}(
                "type" => "VARModel", "path" => "var_ux.jld2",
                "manifest" => Dict{String,Any}("package_version" => "unknown", "blas_config" => "unknown", "seed" => nothing),
            ))
            @test occursin("v$(Friedman.MEMS_VERSION)", sc_norm) && !occursin("(unknown)", sc_norm) && occursin("seed=none (deterministic)", sc_norm)

            # UX-15, M222-07: bare example dataset patch, @parameters comma hint, E_expect hint, VARModel residuals hint
            env_bare = Friedman.execute_op("estimate.multivariate.var", Dict{String,Any}("data" => "denmark", "lags" => 2), ctx)
            @test env_bare.status == "error" && env_bare.error.code == "data/not-found" && env_bare.error.retryable === false && env_bare.error.fixable_by_args === true
            @test env_bare.error.suggested_patch !== nothing && env_bare.error.suggested_patch[1]["value"] == ":denmark"

            bad_comma_dsl = "@model BadC begin\n@parameters a = 1.0, b = 2.0\n@variables y\n@shocks e\n@equations begin y[t] = a * b + e[t] end\nend"
            env_cm = Friedman.execute_op("structural.build", Dict{String,Any}("code" => bad_comma_dsl), ctx)
            @test env_cm.status == "error" && env_cm.error.exit_code in (2, 4)
            @test occursin("begin", something(env_cm.error.fix_hint, ""))

            bad_eexp_dsl = "@model BadE begin\n@parameters rho = 0.5\n@variables y\n@shocks e\n@equations begin y[t] = E_expect(y[t+1]) + e[t] end\nend"
            env_ee = Friedman.execute_op("structural.build", Dict{String,Any}("code" => bad_eexp_dsl), ctx)
            @test env_ee.status == "error" && env_ee.error.code == "spec/invalid" && env_ee.error.exit_code == 4
            @test occursin("𝔼", something(env_ee.error.fix_hint, ""))

            env_lb = Friedman.execute_op("test.ljung-box", Dict{String,Any}("data" => "var_ux.jld2"), ctx)
            @test env_lb.status == "error" && occursin("residuals", something(env_lb.error.fix_hint, ""))

            # UX-17: cross-pillar synonyms (--depvar on did, --horizons on hamilton)
            env_syn_did = Friedman.execute_op("estimate.regression.did", Dict{String,Any}("data" => ":mpdta", "depvar" => "lemp", "treatment" => "first_treat"), ctx)
            @test env_syn_did.status == "error" && env_syn_did.error.retryable === false && env_syn_did.error.fixable_by_args === true && env_syn_did.error.suggested_patch !== nothing
            @test any(p -> p["path"] == "/params/outcome", env_syn_did.error.suggested_patch)
            env_syn_ham = Friedman.execute_op("filter.hamilton", Dict{String,Any}("data" => ":gnp_hamilton", "horizons" => 8), ctx)
            @test env_syn_ham.status == "error" && env_syn_ham.error.retryable === false && env_syn_ham.error.fixable_by_args === true && env_syn_ham.error.suggested_patch !== nothing
            @test any(p -> p["path"] == "/params/horizon", env_syn_ham.error.suggested_patch)

            # M222-06: indeterminate DSGESolution fails irf/fevd/structural.simulate without --allow-indeterminate, succeeds with it
            env_nk_u = Friedman.execute_op("structural.update-params", Dict{String,Any}(
                "handle" => "nk_sw.jld2", "overrides" => Dict("phi_pi" => 0.8),
            ), ctx; save = "nk_ind_econ.jld2")
            @test env_nk_u.status == "ok"
            env_ind = Friedman.execute_op("structural.solve", Dict{String,Any}(
                "handle" => "nk_ind_econ.jld2", "solver" => "perturbation", "order" => 1,
                "solver_opts" => Dict("allow_indeterminate" => true, "silent" => true),
            ), ctx; save = "nk_ind.jld2")
            @test env_ind.status == "ok"
            for op_ind in ("irf", "fevd", "structural.simulate")
                kw_ind = op_ind == "structural.simulate" ? Dict{String,Any}("handle" => "nk_ind.jld2", "periods" => 10) : Dict{String,Any}("handle" => "nk_ind.jld2", "horizons" => 4)
                e_fail = Friedman.execute_op(op_ind, kw_ind, ctx)
                @test e_fail.status == "error" && e_fail.error.code == "model/dsge-solve"
                @test occursin("allow-indeterminate", something(e_fail.error.fix_hint, ""))
                kw_ok = merge(kw_ind, Dict{String,Any}("allow_indeterminate" => true))
                @test Friedman.execute_op(op_ind, kw_ok, ctx).status == "ok"
            end
        end
    end
end
