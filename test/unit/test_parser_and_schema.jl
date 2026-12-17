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
end
