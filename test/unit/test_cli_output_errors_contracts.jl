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
end
