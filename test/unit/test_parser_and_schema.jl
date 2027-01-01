# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using Friedman

@testset "Parser, pillar masks, and progressive schema" begin
    @testset "parse_pillar_mask and mask_to_pillars" begin
        all_mask = Friedman.parse_pillar_mask("all")
        @test all_mask == Friedman.PILLAR_ALL_MASK
        @test Friedman.mask_to_pillars(all_mask) == collect(Friedman.PILLAR_ORDER)

        struct_mask = Friedman.parse_pillar_mask("structural")
        expected_struct = Friedman.PILLAR_BITS[:structural] | Friedman.PILLAR_BITS[:control]
        @test struct_mask == expected_struct
        @test Friedman.mask_to_pillars(struct_mask) == [:structural]
        @test Friedman.pillar_enabled(:structural, struct_mask)
        @test Friedman.pillar_enabled(:control, struct_mask)
        @test !Friedman.pillar_enabled(:multivariate, struct_mask)

        multi_mask = Friedman.parse_pillar_mask(" Core , Reporting , PLOTTING ")
        @test Friedman.mask_to_pillars(multi_mask) == [:core, :reporting, :plotting]

        err_empty = try
            Friedman.parse_pillar_mask("   ")
            nothing
        catch e
            e
        end
        @test err_empty isa Friedman.FrdcError
        @test err_empty.code == "usage/invalid-pillar"
        @test err_empty.exit_code == 2

        err_unknown = try
            Friedman.parse_pillar_mask("structurl")
            nothing
        catch e
            e
        end
        @test err_unknown isa Friedman.FrdcError
        @test err_unknown.code == "usage/invalid-pillar"
        @test err_unknown.exit_code == 2
        @test err_unknown.fix_hint !== nothing
        @test occursin("structural", err_unknown.fix_hint)
    end

    @testset "Long-only parser and single-letter flag rejection" begin
        empty_cmd = Friedman.parse_cli_args(String[])
        @test empty_cmd.meta_action === :help

        ver_cmd = Friedman.parse_cli_args(["--version"])
        @test ver_cmd.meta_action === :version

        help_cmd = Friedman.parse_cli_args(["report", "--help"])
        @test help_cmd.meta_action === :help
        @test help_cmd.op_id == "report"

        dot_cmd = Friedman.parse_cli_args(["handle.info", "--handle", "model.jld2"])
        @test dot_cmd.op_id == "handle.info"
        @test dot_cmd.raw_params["handle"] == "model.jld2"

        space_cmd = Friedman.parse_cli_args([
            "handle", "show",
            "--handle=model.jld2",
            "--no-verify-integrity",
            "--format", "json",
            "--table-layout", "rows",
            "--seed", "99",
        ])
        @test space_cmd.op_id == "handle.show"
        @test space_cmd.raw_params["handle"] == "model.jld2"
        @test space_cmd.raw_params["verify_integrity"] === false
        @test space_cmd.globals.format === :json
        @test space_cmd.globals.table_layout === :rows
        @test space_cmd.globals.seed == UInt64(99)

        # Negative numeric literals must not be confused with short flags
        neg_cmd = Friedman.parse_cli_args(["plot", "--handle", "m.jld2", "--title", "-1.5"])
        @test neg_cmd.op_id == "plot"
        @test neg_cmd.raw_params["title"] == "-1.5"

        # Single-letter short flags rejected everywhere with usage/short-flag-unsupported
        for bad_argv in (
            ["-h"],
            ["-v"],
            ["report", "-h"],
            ["report", "-f", "latex", "--handle", "m.jld2"],
            ["handle", "info", "-p", "m.jld2"],
        )
            caught = try
                Friedman.parse_cli_args(bad_argv)
                nothing
            catch e
                e
            end
            @test caught isa Friedman.FrdcError
            @test caught.code == "usage/short-flag-unsupported"
            @test caught.exit_code == 2
            @test caught.fix_hint !== nothing
            @test !isempty(caught.fix_hint)
        end
    end

    @testset "--params JSON, @file.json, stdin, and CLI conflict rejection" begin
        inline_cmd = Friedman.parse_cli_args([
            "report",
            "--params",
            """{"handle":"m.jld2","backend":"latex","max_rows":25}""",
        ])
        @test inline_cmd.op_id == "report"
        @test inline_cmd.raw_params["handle"] == "m.jld2"
        @test inline_cmd.raw_params["backend"] == "latex"
        @test inline_cmd.raw_params["max_rows"] == 25

        mktempdir() do dir
            pfile = joinpath(dir, "params.json")
            write(pfile, """{"handle":"from_file.jld2","backend":"html","repro":true}""")
            file_cmd = Friedman.parse_cli_args(["report", "--params", "@" * pfile])
            @test file_cmd.raw_params["handle"] == "from_file.jld2"
            @test file_cmd.raw_params["backend"] == "html"
            @test file_cmd.raw_params["repro"] === true
        end

        stdin_buf = IOBuffer("""{"handle":"from_stdin.jld2","backend":"text"}""")
        stdin_cmd = Friedman.parse_cli_args(["report", "--params", "-"]; stdin_io = stdin_buf)
        @test stdin_cmd.raw_params["handle"] == "from_stdin.jld2"
        @test stdin_cmd.raw_params["backend"] == "text"

        # Conflict between --params and explicit CLI flag (including kebab vs snake spelling)
        for conflict_argv in (
            ["report", "--handle", "a.jld2", "--params", """{"handle":"b.jld2"}"""],
            ["report", "--handle", "a.jld2", "--conf-level", "0.9", "--params", """{"conf_level":0.68}"""],
        )
            caught = try
                Friedman.parse_cli_args(conflict_argv)
                nothing
            catch e
                e
            end
            @test caught isa Friedman.FrdcError
            @test caught.code == "usage/conflicting-options"
            @test caught.exit_code == 2
            @test caught.suggested_patch !== nothing
        end

        # Non-object JSON or malformed JSON rejected with usage/invalid-json
        for bad_json in ("{not valid", "[1, 2, 3]")
            caught = try
                Friedman.parse_cli_args(["report", "--params", bad_json])
                nothing
            catch e
                e
            end
            @test caught isa Friedman.FrdcError
            @test caught.code == "usage/invalid-json"
            @test caught.exit_code == 2
        end
    end

    @testset "--params @file FRDC_DATA_ROOT confinement, ctx.cwd resolution & error scrubbing" begin
        mktempdir() do base_dir
            safe_root = joinpath(base_dir, "safe_root")
            work_sub = joinpath(safe_root, "nested_cwd")
            outside_dir = joinpath(base_dir, "outside")
            mkpath(work_sub)
            mkpath(outside_dir)

            outside_secret = joinpath(outside_dir, "secret.txt")
            write(outside_secret, "SUPER_SECRET_CANARY_LINE:x:0:0:root\n")
            escape_file = joinpath(base_dir, "escape.json")
            write(escape_file, "SUPER_SECRET_CANARY_LINE_REL\n")
            valid_file = joinpath(work_sub, "valid.json")
            write(valid_file, """{"dataset":"denmark"}""")
            bad_file = joinpath(work_sub, "bad.json")
            write(bad_file, """{"SECRET_LINE_NEVER_LEAK": broken_token}""")
            bad_esc_file = joinpath(work_sub, "bad_esc.json")
            write(bad_esc_file, "{\"k\":\"\\qSECRET_LINE_NEVER_LEAK\"}")

            ctx = Friedman.ExecutionContext(; cwd = work_sub, data_root = safe_root)
            ctx_root = Friedman.ExecutionContext(; cwd = safe_root, data_root = safe_root)

            # 1. Outside absolute file blocked before read with zero canary disclosure
            ec_abs, out_abs = Friedman.dispatch(["data", "example", "--params", "@" * outside_secret]; ctx = ctx)
            @test ec_abs == 2
            env_abs = JSON3.read(out_abs)
            @test Int(env_abs["schema_version"]) == 2
            @test env_abs["status"] == "error"
            @test env_abs["error"]["code"] == "usage/path-denied"
            @test Int(env_abs["error"]["exit_code"]) == 2
            @test !occursin("SUPER_SECRET_CANARY_LINE", out_abs)

            if !Sys.iswindows() && isfile("/etc/passwd")
                ec_pw, out_pw = Friedman.dispatch(["data", "example", "--params", "@/etc/passwd"]; ctx = ctx)
                @test ec_pw == 2
                env_pw = JSON3.read(out_pw)
                @test Int(env_pw["schema_version"]) == 2
                @test env_pw["status"] == "error"
                @test env_pw["error"]["code"] == "usage/path-denied"
                @test !occursin("root:", out_pw)
            end

            # 2. Relative traversal escapes blocked
            ec_rel, out_rel = Friedman.dispatch(["data", "example", "--params", "@../escape.json"]; ctx = ctx_root)
            @test ec_rel == 2
            @test JSON3.read(out_rel)["error"]["code"] == "usage/path-denied"
            @test !occursin("SUPER_SECRET_CANARY_LINE_REL", out_rel)

            ec_rel2, out_rel2 = Friedman.dispatch(["data", "example", "--params", "@../../escape.json"]; ctx = ctx)
            @test ec_rel2 == 2
            @test JSON3.read(out_rel2)["error"]["code"] == "usage/path-denied"
            @test !occursin("SUPER_SECRET_CANARY_LINE_REL", out_rel2)

            # 3. Symlink-to-outside blocked with zero content disclosure
            link_path = joinpath(work_sub, "link.json")
            sym_ok = try
                symlink(outside_secret, link_path)
                true
            catch
                false
            end
            if sym_ok
                ec_sym, out_sym = Friedman.dispatch(["data", "example", "--params", "@link.json"]; ctx = ctx)
                @test ec_sym == 2
                @test JSON3.read(out_sym)["error"]["code"] == "usage/path-denied"
                @test !occursin("SUPER_SECRET_CANARY_LINE", out_sym)
            end

            # 4. Direct parse_cli_args enforces ctx.data_root and ENV["FRDC_DATA_ROOT"]
            err_ctx = try
                Friedman.parse_cli_args(["data", "example", "--params", "@" * outside_secret]; ctx = ctx)
                nothing
            catch e
                e
            end
            @test err_ctx isa Friedman.FrdcError && err_ctx.code == "usage/path-denied" && err_ctx.exit_code == 2

            withenv("FRDC_DATA_ROOT" => safe_root) do
                err_env = try
                    Friedman.parse_cli_args(["data", "example", "--params", "@" * outside_secret])
                    nothing
                catch e
                    e
                end
                @test err_env isa Friedman.FrdcError && err_env.code == "usage/path-denied" && err_env.exit_code == 2
            end

            # 5. Relative @valid.json resolves against ctx.cwd (not worker pwd()) inside FRDC_DATA_ROOT
            parsed_rel = Friedman.parse_cli_args(["data", "example", "--params", "@valid.json"]; ctx = ctx)
            @test parsed_rel.raw_params["dataset"] == "denmark"
            ec_ok, out_ok = Friedman.dispatch(["data", "example", "--params", "@valid.json"]; ctx = ctx)
            @test ec_ok == 0
            env_ok = JSON3.read(out_ok)
            @test env_ok["status"] == "ok"
            @test env_ok["op"] == "data.example"
            @test Int(env_ok["tables"][1]["nrows_total"]) == 55

            # 6. Malformed confined @bad.json returns usage/invalid-json without leaking raw file lines
            for bad_arg in ("@bad.json", "@bad_esc.json")
                ec_bad, out_bad = Friedman.dispatch(["data", "example", "--params", bad_arg]; ctx = ctx)
                @test ec_bad == 2
                env_bad = JSON3.read(out_bad)
                @test Int(env_bad["schema_version"]) == 2
                @test env_bad["status"] == "error"
                @test env_bad["error"]["code"] == "usage/invalid-json"
                @test Int(env_bad["error"]["exit_code"]) == 2
                @test !occursin("SECRET_LINE_NEVER_LEAK", String(env_bad["error"]["message"]))
                @test !occursin("SECRET_LINE_NEVER_LEAK", out_bad)
            end

            # 7. CLI conflict detection still fires on deferred @file resolution in dispatch
            ec_conf, out_conf = Friedman.dispatch(
                ["data", "example", "--dataset", "denmark", "--params", "@valid.json"];
                ctx = ctx,
            )
            @test ec_conf == 2
            env_conf = JSON3.read(out_conf)
            @test env_conf["error"]["code"] == "usage/conflicting-options"
            @test env_conf["error"]["suggested_patch"] !== nothing
        end
    end

    @testset "coerce_and_validate_params self-healing diagnostics" begin
        spec = Friedman.get_op("report")
        @test spec !== nothing

        coerced = Friedman.coerce_and_validate_params(
            spec,
            Dict{String,Any}("handle" => "x.jld2", "backend" => "latex", "max-rows" => "15"),
        )
        @test coerced[:handle] == "x.jld2"
        @test coerced[:backend] === :latex
        @test coerced[:max_rows] === 15

        err_missing = try
            Friedman.coerce_and_validate_params(spec, Dict{String,Any}())
            nothing
        catch e
            e
        end
        @test err_missing isa Friedman.FrdcError
        @test err_missing.code == "usage/missing-required"
        @test err_missing.field == "handle"

        err_choice = try
            Friedman.coerce_and_validate_params(
                spec,
                Dict{String,Any}("handle" => "x.jld2", "backend" => "markdown"),
            )
            nothing
        catch e
            e
        end
        @test err_choice isa Friedman.FrdcError
        @test err_choice.code == "usage/invalid-choice"
        @test err_choice.field == "backend"

        err_unknown = try
            Friedman.coerce_and_validate_params(
                spec,
                Dict{String,Any}("handle" => "x.jld2", "backnd" => "text"),
            )
            nothing
        catch e
            e
        end
        @test err_unknown isa Friedman.FrdcError
        @test err_unknown.code == "usage/unknown-param"
        @test err_unknown.fix_hint !== nothing
        @test occursin("backend", err_unknown.fix_hint)
    end

    @testset "Progressive schema discovery depths 0, 1, 2, and --search" begin
        ctx = Friedman.ExecutionContext()

        # Depth 0: list enabled pillars + counts
        d0 = Friedman.build_schema_response(Dict{Symbol,Any}(), ctx)
        @test d0["depth"] == 0
        @test d0["total_ops"] == length(Friedman.list_ops())
        @test !isempty(d0["pillars"])
        pillar_names = Set(String[p["pillar"] for p in d0["pillars"]])
        @test "core" in pillar_names
        @test "reporting" in pillar_names
        @test "plotting" in pillar_names

        # Depth 0 scoped via pillars filter
        d0_scoped = Friedman.build_schema_response(
            Dict{Symbol,Any}(:pillars => "core,reporting"),
            ctx,
        )
        scoped_names = Set(String[p["pillar"] for p in d0_scoped["pillars"]])
        @test "core" in scoped_names
        @test "reporting" in scoped_names
        @test !("plotting" in scoped_names)

        # Depth 1: ops in a single pillar
        d1 = Friedman.build_schema_response(Dict{Symbol,Any}(:pillar => "core"), ctx)
        @test d1["depth"] == 1
        @test d1["pillar"] == "core"
        @test d1["count"] == length(d1["operations"])
        @test d1["count"] >= 7
        op_ids = Set(String[o["op"] for o in d1["operations"]])
        @test "handle.info" in op_ids
        @test "handle.manifest" in op_ids

        # Depth 1 respects pillar_mask denial
        restricted_ctx = Friedman.ExecutionContext(;
            pillar_mask = Friedman.parse_pillar_mask("core"),
        )
        err_denied = try
            Friedman.build_schema_response(Dict{Symbol,Any}(:pillar => "plotting"), restricted_ctx)
            nothing
        catch e
            e
        end
        @test err_denied isa Friedman.FrdcError
        @test err_denied.code == "usage/pillar-denied"
        @test err_denied.exit_code == 2

        # Depth 2: full Draft 2020-12 schema for a single op
        d2 = Friedman.build_schema_response(Dict{Symbol,Any}(:op => "report"), ctx)
        @test d2["depth"] == 2
        @test d2["op"] == "report"
        @test d2["pillar"] == "reporting"
        @test !isempty(d2["cli_flags"])
        js = d2["json_schema"]
        @test js["\$schema"] == "https://json-schema.org/draft/2020-12/schema"
        @test js["type"] == "object"
        @test js["additionalProperties"] === false
        @test haskey(js["properties"], "handle")
        @test "handle" in js["required"]

        # Search mode
        ds = Friedman.build_schema_response(Dict{Symbol,Any}(:search => "manifest"), ctx)
        @test ds["depth"] == "search"
        @test ds["count"] >= 1
        found_ops = Set(String[m["op"] for m in ds["matches"]])
        @test "handle.manifest" in found_ops

        # End-to-end dispatch preserves full nested JSON (parity with C99 FRDCACHE v3 & MCP)
        code0, rendered0 = Friedman.dispatch(["schema"]; ctx = ctx)
        @test code0 == 0
        j0 = JSON3.read(rendered0)
        @test Int(j0["depth"]) == 0
        @test j0["pillars"] isa AbstractVector
        @test !isempty(j0["pillars"])
        @test "core" in Set(String[String(p["pillar"]) for p in j0["pillars"]])
        @test j0["next_hints"] isa AbstractDict

        code1, rendered1 = Friedman.dispatch(["schema", "--pillar", "core"]; ctx = ctx)
        @test code1 == 0
        j1 = JSON3.read(rendered1)
        @test Int(j1["depth"]) == 1
        @test j1["pillar"] == "core"
        @test j1["operations"] isa AbstractVector
        @test "handle.info" in Set(String[String(o["op"]) for o in j1["operations"]])

        code2, rendered2 = Friedman.dispatch(["schema", "--op", "estimate.multivariate.var"]; ctx = ctx)
        @test code2 == 0
        j2 = JSON3.read(rendered2)
        @test Int(j2["depth"]) == 2
        @test j2["op"] == "estimate.multivariate.var"
        @test j2["cli_flags"] isa AbstractVector
        @test !isempty(j2["cli_flags"])
        @test j2["json_schema"] isa AbstractDict
        @test j2["json_schema"]["\$schema"] == "https://json-schema.org/draft/2020-12/schema"
        @test haskey(j2["json_schema"]["properties"], :data) || haskey(j2["json_schema"]["properties"], "data")

        code_s, rendered_s = Friedman.dispatch(["schema", "--search", "plot"]; ctx = ctx)
        @test code_s == 0
        js_search = JSON3.read(rendered_s)
        @test js_search["depth"] == "search"
        @test js_search["query"] == "plot"
        @test js_search["matches"] isa AbstractVector
        @test "plot" in Set(String[String(m["op"]) for m in js_search["matches"]])

        code_h, rendered_h = Friedman.dispatch(["estimate.multivariate.var", "--help"]; ctx = ctx)
        @test code_h == 0
        jh = JSON3.read(rendered_h)
        @test Int(jh["depth"]) == 2
        @test jh["op"] == "estimate.multivariate.var"
        @test jh["cli_flags"] isa AbstractVector
        @test jh["json_schema"] isa AbstractDict

        # Unknown op under `schema` still returns structured Envelope v2 error (exit 2)
        code_err, rendered_err = Friedman.dispatch(["schema", "--op", "nonexistent.op"]; ctx = ctx)
        @test code_err == 2
        jerr = JSON3.read(rendered_err)
        @test jerr["status"] == "error"
        @test jerr["op"] == "schema"
        @test jerr["error"]["code"] == "usage/unknown-op"

        # Programmatic execute_op("schema", ...) stays Envelope v2 for DAG/API callers
        env_schema = Friedman.execute_op("schema", Dict{String,Any}(), ctx)
        @test env_schema isa Friedman.Envelope
        @test env_schema.status == "ok"
        @test env_schema.op == "schema"
    end

    @testset "RFC 6901/6902 suggested_patch hardening and schema_ref parity" begin
        @test Friedman.json_pointer_escape("plain") == "plain"
        @test Friedman.json_pointer_escape("a/b~c") == "a~1b~0c"

        # Comma-separated pillar typos preserve valid tokens and use custom pointer_path
        err_pm = try
            Friedman.parse_pillar_mask("data,strctural"; pointer_path = "/params/pillars")
            nothing
        catch e
            e
        end
        @test err_pm isa Friedman.FrdcError && err_pm.code == "usage/invalid-pillar"
        @test err_pm.suggested_patch == Dict{String,Any}[
            Dict{String,Any}("op" => "replace", "path" => "/params/pillars", "value" => "data,structural"),
        ]

        ctx = Friedman.ExecutionContext()
        ec_p, out_p = Friedman.dispatch(["schema", "--pillars", "data,strctural"]; ctx = ctx)
        @test ec_p == 2
        ep_json = JSON3.read(out_p)
        @test ep_json["error"]["suggested_patch"][1]["path"] == "/params/pillars"
        @test ep_json["error"]["suggested_patch"][1]["value"] == "data,structural"

        # Valueless unknown CLI flag must NOT propose adding `true` to a non-:bool param
        irf_spec = Friedman.get_op("irf")
        parsed_handl = Friedman.parse_cli_args(["irf", "--handl"])
        err_handl = try
            Friedman.coerce_and_validate_params(irf_spec, parsed_handl.raw_params)
            nothing
        catch e
            e
        end
        @test err_handl isa Friedman.FrdcError && err_handl.code == "usage/unknown-param"
        @test err_handl.schema_ref == "frdc://schema/irf"
        @test occursin("handle", err_handl.fix_hint)
        @test err_handl.suggested_patch == Dict{String,Any}[
            Dict{String,Any}("op" => "remove", "path" => "/params/handl"),
        ]

        # Valueless unknown CLI flag DOES propose adding `true` when candidate is :bool
        ex_spec = Friedman.get_op("data.example")
        err_lst = try
            Friedman.coerce_and_validate_params(ex_spec, Dict{String,Any}("lst" => true))
            nothing
        catch e
            e
        end
        @test err_lst isa Friedman.FrdcError && err_lst.suggested_patch == Dict{String,Any}[
            Dict{String,Any}("op" => "move", "from" => "/params/lst", "path" => "/params/list"),
        ]

        # Valued unknown param emits RFC 6902 "move" patch when compatible and target is absent
        err_horz = try
            Friedman.coerce_and_validate_params(irf_spec, Dict{String,Any}("handle" => "m.jld2", "horzons" => "20"))
            nothing
        catch e
            e
        end
        @test err_horz isa Friedman.FrdcError && err_horz.suggested_patch == Dict{String,Any}[
            Dict{String,Any}("op" => "move", "from" => "/params/horzons", "path" => "/params/horizons"),
        ]

        err_out = try
            Friedman.coerce_and_validate_params(ex_spec, Dict{String,Any}("out" => "x.csv"))
            nothing
        catch e
            e
        end
        @test err_out isa Friedman.FrdcError && err_out.suggested_patch == Dict{String,Any}[
            Dict{String,Any}("op" => "remove", "path" => "/params/out"),
        ]

        # Skip "add" when candidate param is already present in raw
        err_dup = try
            Friedman.coerce_and_validate_params(irf_spec, Dict{String,Any}("handle" => "m.jld2", "horizons" => 12, "horzons" => "20"))
            nothing
        catch e
            e
        end
        @test err_dup isa Friedman.FrdcError && err_dup.suggested_patch == Dict{String,Any}[
            Dict{String,Any}("op" => "remove", "path" => "/params/horzons"),
        ]

        # RFC 6901 escaping on keys containing '/' and '~'
        err_esc = try
            Friedman.coerce_and_validate_params(ex_spec, Dict{String,Any}("bad/key~1" => "x"))
            nothing
        catch e
            e
        end
        @test err_esc isa Friedman.FrdcError
        @test err_esc.suggested_patch[1]["path"] == "/params/bad~1key~01"

        # Array choice validation targets 0-based offending element index
        arr_spec = Friedman.OpSpec(
            "test.arr-choice-demo",
            (p, c) -> nothing;
            pillar = :core,
            summary = "Synthetic array choice op.",
            params = [Friedman.ParamSpec(:tests; type = :array_string, choices = ["adf", "kpss", "pp"])],
        )
        err_arr = try
            Friedman.coerce_and_validate_params(arr_spec, Dict{String,Any}("tests" => ["adf", "bogus"]))
            nothing
        catch e
            e
        end
        @test err_arr isa Friedman.FrdcError && err_arr.code == "usage/invalid-choice"
        @test err_arr.schema_ref == "frdc://schema/test.arr-choice-demo"
        @test err_arr.suggested_patch[1]["path"] == "/params/tests/1"

        # Unknown command attaches replace /op suggested_patch when clear top suggestion exists
        err_cmd = try
            Friedman.parse_cli_args(["estimate", "regression", "ols"])
            nothing
        catch e
            e
        end
        @test err_cmd isa Friedman.FrdcError && err_cmd.code == "usage/unknown-command"
        @test err_cmd.suggested_patch == Dict{String,Any}[
            Dict{String,Any}("op" => "replace", "path" => "/op", "value" => "estimate.regression.reg"),
        ]
    end

    @testset "Draft 2020-12 numeric bounds validation and schema emission" begin
        irf_spec = Friedman.get_op("irf")
        irf_js = Friedman.op_json_schema(irf_spec)
        @test irf_js["properties"]["horizons"]["minimum"] === 1
        @test irf_js["properties"]["conf_level"]["exclusiveMinimum"] == 0.0
        @test irf_js["properties"]["conf_level"]["exclusiveMaximum"] == 1.0

        err_h0 = try
            Friedman.coerce_and_validate_params(irf_spec, Dict{String,Any}("handle" => "m.jld2", "horizons" => 0))
            nothing
        catch e
            e
        end
        @test err_h0 isa Friedman.FrdcError && err_h0.code == "usage/out-of-range" && err_h0.exit_code == 2
        @test err_h0.field == "horizons" && err_h0.schema_ref == "frdc://schema/irf"

        err_cl = try
            Friedman.coerce_and_validate_params(irf_spec, Dict{String,Any}("handle" => "m.jld2", "conf_level" => 1.5))
            nothing
        catch e
            e
        end
        @test err_cl isa Friedman.FrdcError && err_cl.code == "usage/out-of-range" && err_cl.field == "conf_level"

        var_spec = Friedman.get_op("estimate.multivariate.var")
        err_vlag = try
            Friedman.coerce_and_validate_params(var_spec, Dict{String,Any}("data" => ":denmark", "lags" => 0))
            nothing
        catch e
            e
        end
        @test err_vlag isa Friedman.FrdcError && err_vlag.code == "usage/out-of-range"

        # 0-valid parameters remain accepted (test.* lags, elastic-net alpha in [0, 1])
        sadf_c = Friedman.coerce_and_validate_params(Friedman.get_op("test.sadf"), Dict{String,Any}("data" => ":nile", "lags" => 0))
        @test sadf_c[:lags] === 0
        enet_spec = Friedman.get_op("estimate.regression.elastic-net")
        enet_0 = Friedman.coerce_and_validate_params(enet_spec, Dict{String,Any}("data" => ":stackloss", "depvar" => "stack_loss", "alpha" => 0.0))
        enet_1 = Friedman.coerce_and_validate_params(enet_spec, Dict{String,Any}("data" => ":stackloss", "depvar" => "stack_loss", "alpha" => 1.0))
        @test enet_0[:alpha] == 0.0 && enet_1[:alpha] == 1.0

        # Non-negative :ridge on all 5 structural.policy.* ops (minimum 0.0, accepts 0.0, rejects < 0)
        for (op_id, base) in (
            ("structural.policy.counterfactual-rule", Dict{String,Any}("causal_effects" => "ce.jld2")),
            ("structural.policy.opp", Dict{String,Any}()),
            ("structural.policy.optimal", Dict{String,Any}("causal_effects" => "ce.jld2")),
            ("structural.policy.modesty", Dict{String,Any}()),
            ("structural.policy.lucas-wedge", Dict{String,Any}("baseline" => "b.jld2", "causal_effects" => "ce.jld2")),
        )
            pspec = Friedman.get_op(op_id)
            @test pspec !== nothing
            pjs = Friedman.op_json_schema(pspec)
            @test pjs["properties"]["ridge"]["minimum"] == 0.0
            @test !haskey(pjs["properties"]["ridge"], "exclusiveMinimum")
            ok_p = Friedman.coerce_and_validate_params(pspec, merge(base, Dict{String,Any}("ridge" => 0.0)))
            @test ok_p[:ridge] == 0.0
            p_neg = Friedman.parse_cli_args([op_id, "--ridge", "-0.5"])
            err_neg = try
                Friedman.coerce_and_validate_params(pspec, merge(base, p_neg.raw_params))
                nothing
            catch e
                e
            end
            @test err_neg isa Friedman.FrdcError && err_neg.code == "usage/out-of-range" && err_neg.exit_code == 2
            @test err_neg.field == "ridge" && err_neg.schema_ref == "frdc://schema/$(op_id)"
        end
    end

    @testset "Collision-free global aliases, GlobalOpts.seen, and serve --no-mcp" begin
        # Trailing aliases bypass op-param shadowing (--horizons, --format, --view, --agent-id)
        p_tr = Friedman.parse_cli_args([
            "irf", "--handle", "m.jld2", "--horizons", "20",
            "--slice-horizons", "0,1,4", "--slice-shocks", "s1", "--slice-vars", "y1",
            "--slice-view", "mean", "--slice-max-rows", "5",
            "--out-format", "text", "--caller-agent-id", "bot1",
        ])
        @test p_tr.raw_params["horizons"] == "20"
        @test p_tr.globals.horizons == [0, 1, 4]
        @test p_tr.globals.shocks == ["s1"]
        @test p_tr.globals.vars == ["y1"]
        @test p_tr.globals.view == "mean"
        @test p_tr.globals.max_rows === 5
        @test p_tr.globals.format === :text
        @test p_tr.globals.agent_id == "bot1"
        @test :format in p_tr.globals.seen && :horizons in p_tr.globals.seen

        # Leading aliases also accepted
        p_ld = Friedman.parse_cli_args(["--out-format", "csv", "--slice-horizons", "0:2", "--caller-agent-id", "bot2", "data", "example", "--list"])
        @test p_ld.globals.format === :csv && p_ld.globals.horizons == [0, 1, 2] && p_ld.globals.agent_id == "bot2"

        # Simultaneous legacy flag + alias rejected with usage/conflicting-options
        for bad_pair in (
            ["--format", "text", "data", "example", "--list", "--out-format", "json"],
            ["--horizons", "0,1", "data", "example", "--list", "--slice-horizons", "4"],
        )
            err_c = try
                Friedman.parse_cli_args(bad_pair)
                nothing
            catch e
                e
            end
            @test err_c isa Friedman.FrdcError && err_c.code == "usage/conflicting-options" && err_c.exit_code == 2
        end

        # Explicit default-resetting flags override non-default base_ctx via GlobalOpts.seen
        base_ctx = Friedman.ExecutionContext(;
            seed = UInt64(99), format = :text, table_layout = :rows, detail = :summary, wire_precision = 4,
        )
        p_reset = Friedman.parse_cli_args([
            "--seed", "42", "--format", "json", "--table-layout", "columnar",
            "--detail", "full", "--precision", "exact", "data", "example", "--list",
        ])
        eff = Friedman._build_effective_ctx(base_ctx, p_reset.globals)
        @test eff.seed == UInt64(42)
        @test eff.format === :json
        @test eff.table_layout === :columnar
        @test eff.detail === :full
        @test eff.wire_precision === nothing

        # serve --no-mcp returns Envelope v2 JSON status instead of blocking on MCP stdin
        ec_srv, out_srv = Friedman.dispatch(["serve", "--no-mcp", "--pillars", "core"]; ctx = Friedman.ExecutionContext())
        @test ec_srv == 0
        js_srv = JSON3.read(out_srv)
        @test js_srv["status"] == "ok" && js_srv["op"] == "serve"
    end

    @testset "Canonical econometric discovery search rankings via SQLite+FTS5" begin
        r_ols = Friedman.search_ops("ols"; limit = 5)
        @test !isempty(r_ols) && r_ols[1]["op"] == "estimate.regression.reg"
        r_sw = Friedman.search_ops("smets"; limit = 5)
        @test !isempty(r_sw) && r_sw[1]["op"] == "structural.preset"
        s_ols = Friedman.suggest_unknown_op_error("estimate.regression.ols")
        @test s_ols.retryable === false && s_ols.fixable_by_args === true && s_ols.suggested_patch !== nothing
        @test any(p -> get(p, "value", "") == "estimate.regression.reg", s_ols.suggested_patch)
        canonical_cases = (
            ("ols", "estimate.regression.reg"),
            ("ordinary least squares", "estimate.regression.reg"),
            ("linear regression", "estimate.regression.reg"),
            ("weighted least squares", "estimate.regression.reg"),
            ("wls", "estimate.regression.reg"),
            ("2sls", "estimate.regression.iv"),
            ("two stage least squares", "estimate.regression.iv"),
            ("instrumental variables", "estimate.regression.iv"),
            ("fixed effects", "estimate.regression.panel-reg"),
            ("random effects", "estimate.regression.panel-reg"),
            ("panel regression", "estimate.regression.panel-reg"),
            ("arellano bond", "estimate.regression.panel-iv"),
            ("difference in differences", "estimate.regression.did"),
            ("callaway santanna", "estimate.regression.did"),
            ("event study", "estimate.regression.did-event-study"),
            ("local projections", "estimate.multivariate.lp"),
            ("jorda", "estimate.multivariate.lp"),
            ("vector autoregression", "estimate.multivariate.var"),
            ("bayesian var", "estimate.multivariate.bvar"),
            ("minnesota prior", "estimate.multivariate.bvar"),
            ("error correction", "estimate.multivariate.vecm"),
            ("cointegration", "test.johansen"),
            ("forecasts", "forecast.run"),
            ("phillips perron", "test.pp"),
            ("stationarity", "test.kpss"),
            ("unit root", "test.adf"),
            ("structural break", "test.bai-perron"),
            ("granger causality", "test.granger"),
            ("serial correlation", "test.breusch-godfrey"),
            ("heteroskedasticity", "test.white"),
            ("baxter king", "filter.baxter-king"),
            ("principal components", "estimate.multivariate.factors"),
            ("dynamic factor model", "estimate.multivariate.dynamic-factors"),
            ("markov switching", "estimate.timeseries.ms"),
            ("stochastic volatility", "estimate.timeseries.sv"),
            ("smets wouters", "structural.preset"),
            ("aiyagari", "structural.preset"),
            ("hank", "structural.preset"),
            ("krusell smith", "structural.preset"),
            ("rbc", "structural.preset"),
            ("new keynesian", "structural.preset"),
            ("sovereign default", "structural.sovereign-moments"),
            ("input output", "io.leontief"),
            ("leontief inverse", "io.leontief"),
        )
        for (q, expected_op) in canonical_cases
            res = Friedman.search_ops(q; limit = 5)
            @test !isempty(res) && res[1]["op"] == expected_op
        end
    end
end
