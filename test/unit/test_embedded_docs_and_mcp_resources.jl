# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using Friedman

function _ed_repo_root()::String
    return normpath(joinpath(@__DIR__, "..", ".."))
end

function _ed_build_raw_v3_pack(payload::Vector{UInt8})::Vector{UInt8}
    io = IOBuffer()
    write(io, UInt8[0x46, 0x52, 0x44, 0x43, 0x41, 0x43, 0x48, 0x45])
    write(io, htol(UInt32(3)))
    write(io, htol(UInt32(0)))
    write(io, htol(UInt32(0)))
    write(io, htol(UInt32(length(payload))))
    write(io, htol(UInt32(length(payload))))
    write(io, htol(UInt64(0)))
    write(io, htol(UInt32(0)))
    write(io, htol(UInt32(0)))
    write(io, htol(UInt32(0)))
    write(io, payload)
    return take!(io)
end

@testset "Unit: Embedded Docs, MCP Resources & Offline Skill Operations" begin
    @testset "1. MCP_BOOTSTRAP_INSTRUCTIONS Budget & Lowering Helper" begin
        instr = Friedman.MCP_BOOTSTRAP_INSTRUCTIONS
        @test instr isa String && !isempty(strip(instr))
        @test ncodeunits(instr) <= 1400
        @test ceil(Int, ncodeunits(instr) / 4) <= 350
        for needle in ("frdc://docs/", "frdc://schema/", "suggested_patch", "--scout", "--horizons", "sweep")
            @test occursin(needle, instr)
        end

        raw_md = """
        # [My Title](@id my_slug)

        See [Other Guide](@ref other_slug) and [Plain Ref](@ref).

        <!-- BEGIN GENERATED: PILLAR_TABLE -->
        | A | B |
        | :--- | :--- |
        | 1 | 2 |
        <!-- END GENERATED: PILLAR_TABLE -->

        ```@raw html
        <!-- frdc-dag-smoke -->
        ```

        ```bash
        frdc schema
        ```
        """
        lowered = Friedman._lower_embedded_doc(raw_md)
        @test occursin("# My Title", lowered)
        @test occursin("See Other Guide and Plain Ref.", lowered)
        @test occursin("frdc schema", lowered)
        @test !occursin("(@id", lowered)
        @test !occursin("(@ref", lowered)
        @test !occursin("```@raw", lowered)
        @test !occursin("BEGIN GENERATED", lowered)
        @test !occursin("END GENERATED", lowered)
        @test !occursin("frdc-dag-smoke", lowered)
    end

    @testset "2. MCP initialize, resources/list, resources/templates/list & resources/read" begin
        reqs = Dict{String,Any}[
            Dict{String,Any}(
                "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
                "params" => Dict{String,Any}(
                    "protocolVersion" => "2024-11-05",
                    "capabilities" => Dict{String,Any}(),
                    "clientInfo" => Dict{String,Any}("name" => "unit-test", "version" => "1.0"),
                ),
            ),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 2, "method" => "resources/list", "params" => Dict{String,Any}()),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 3, "method" => "resources/templates/list", "params" => Dict{String,Any}()),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 4, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://docs/quickref")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 5, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://docs/footguns")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 6, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://docs/recipes")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 7, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://docs/skill")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 8, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://schema/estimate.multivariate.var")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 9, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://schema/skill.install")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 10, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://docs/nonexistent")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 11, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://schema/nonexistent.op")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 12, "method" => "resources/read", "params" => Dict{String,Any}()),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 13, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "   ")),
            Dict{String,Any}("jsonrpc" => "2.0", "id" => 14, "method" => "resources/read", "params" => "not-an-object"),
        ]
        in_buf = IOBuffer(join((JSON3.write(r) for r in reqs), "\n") * "\n")
        out_buf = IOBuffer()
        Friedman.serve_mcp(in_buf, out_buf; mode = :all, pillar_mask = Friedman.PILLAR_ALL_MASK)

        resps = Dict{Int,Any}()
        for line in split(String(take!(out_buf)), '\n')
            s = strip(line)
            isempty(s) && continue
            obj = JSON3.read(s)
            resps[Int(obj["id"])] = obj
        end
        @test length(resps) == length(reqs)

        # initialize: instructions + capabilities.tools + capabilities.resources
        init_res = resps[1]["result"]
        @test String(init_res["instructions"]) == Friedman.MCP_BOOTSTRAP_INSTRUCTIONS
        @test haskey(init_res["capabilities"], :tools) || haskey(init_res["capabilities"], "tools")
        @test haskey(init_res["capabilities"], :resources) || haskey(init_res["capabilities"], "resources")
        @test init_res["capabilities"]["resources"]["subscribe"] === false
        @test init_res["capabilities"]["resources"]["listChanged"] === false

        # resources/list: exact 4 frdc://docs/* metadata entries (no inline text)
        expected_uris = String[
            "frdc://docs/quickref",
            "frdc://docs/footguns",
            "frdc://docs/recipes",
            "frdc://docs/skill",
        ]
        listed = resps[2]["result"]["resources"]
        @test length(listed) == 4
        @test String[String(r["uri"]) for r in listed] == expected_uris
        for r in listed
            @test String(r["mimeType"]) == "text/markdown"
            @test !isempty(String(r["name"])) && !isempty(String(r["description"]))
            @test !haskey(r, :text) && !haskey(r, "text")
        end

        # resources/templates/list: frdc://schema/{op_id} + frdc://okf/{concept_id} (#420)
        tpls = resps[3]["result"]["resourceTemplates"]
        @test length(tpls) == 2
        @test String(tpls[1]["uriTemplate"]) == "frdc://schema/{op_id}"
        @test String(tpls[1]["mimeType"]) == "application/json"
        @test String(tpls[2]["uriTemplate"]) == "frdc://okf/{concept_id}"
        @test String(tpls[2]["mimeType"]) == "text/markdown"

        # resources/read for all 4 docs: non-empty Markdown with zero Documenter syntax leaks
        doc_anchors = ("Invocation Grammar", "RFC 6902", "estimate multivariate var", "name: friedman-cli")
        for (idx, (uri, anchor)) in enumerate(zip(expected_uris, doc_anchors))
            contents = resps[3 + idx]["result"]["contents"]
            @test length(contents) == 1
            @test String(contents[1]["uri"]) == uri
            @test String(contents[1]["mimeType"]) == "text/markdown"
            txt = String(contents[1]["text"])
            @test !isempty(strip(txt)) && occursin(anchor, txt)
            @test !occursin("(@id", txt)
            @test !occursin("(@ref", txt)
            @test !occursin("```@raw", txt)
            @test !occursin("BEGIN GENERATED", txt)
            @test !occursin("END GENERATED", txt)
            @test !occursin("<!-- frdc-dag-smoke", txt)
        end

        # resources/read for frdc://schema/<op_id>
        for (rid, exp_op) in ((8, "estimate.multivariate.var"), (9, "skill.install"))
            c = resps[rid]["result"]["contents"][1]
            @test String(c["uri"]) == "frdc://schema/" * exp_op
            @test String(c["mimeType"]) == "application/json"
            sch = JSON3.read(String(c["text"]))
            @test Int(sch["depth"]) == 2
            @test String(sch["op"]) == exp_op
            @test !isempty(sch["cli_flags"])
            @test sch["json_schema"]["additionalProperties"] === false
        end

        # Unknown URIs -> -32002; invalid/missing params.uri -> -32602
        @test Int(resps[10]["error"]["code"]) == -32002
        @test Int(resps[11]["error"]["code"]) == -32002
        @test Int(resps[12]["error"]["code"]) == -32602
        @test Int(resps[13]["error"]["code"]) == -32602
        @test Int(resps[14]["error"]["code"]) == -32602
    end

    @testset "3. skill.print CLI Dispatch (JSON, Text, Aliases & Validation)" begin
        root = _ed_repo_root()
        ref_skill = read(joinpath(root, "skills", "friedman-cli", "SKILL.md"), String)
        ref_recipes = read(joinpath(root, "skills", "friedman-cli", "references", "recipes.md"), String)

        ec_j, out_j = Friedman.dispatch(String["skill", "print"])
        @test ec_j == 0
        env_j = assert_envelope_v2(out_j)
        @test env_j["status"] == "ok" && env_j["op"] == "skill.print"
        cols_j = env_j["tables"][1]["columns"]
        @test String(cols_j["file"][1]) == "SKILL.md"
        @test Int(cols_j["bytes"][1]) == ncodeunits(ref_skill)
        @test String(cols_j["content"][1]) == ref_skill

        ec_t, out_t = Friedman.dispatch(String["--format", "text", "skill", "print"])
        @test ec_t == 0 && out_t == ref_skill

        ec_rj, out_rj = Friedman.dispatch(String["skill", "print", "--file", "recipes"])
        @test ec_rj == 0
        env_rj = assert_envelope_v2(out_rj)
        @test String(env_rj["tables"][1]["columns"]["file"][1]) == "references/recipes.md"
        @test String(env_rj["tables"][1]["columns"]["content"][1]) == ref_recipes

        ec_rt, out_rt = Friedman.dispatch(String["--format", "text", "skill", "print", "--file", "recipes"])
        @test ec_rt == 0 && out_rt == ref_recipes

        for (alias, expected_rel) in (
            ("skill", "SKILL.md"),
            ("recipes", "references/recipes.md"),
            ("structural-dsl", "references/structural-dsl.md"),
            ("error-recovery", "references/error-recovery.md"),
            ("overwatch-env", "references/overwatch-env.md"),
        )
            rel, txt = Friedman.read_skill_file(alias)
            @test rel == expected_rel && !isempty(strip(txt))
        end

        ec_bad, out_bad = Friedman.dispatch(String["skill", "print", "--file", "no_such_file"])
        @test ec_bad == 2
        env_bad = assert_envelope_v2(out_bad)
        @test env_bad["status"] == "error"
        @test String(env_bad["error"]["code"]) == "usage/invalid-choice"
        @test env_bad["error"]["retryable"] === false && env_bad["error"]["fixable_by_args"] === true
        @test String(env_bad["error"]["field"]) == "file"
    end

    @testset "4. skill.install CLI Dispatch (Target, Overwrite Guard, Agents & Confinement)" begin
        root = _ed_repo_root()
        mktempdir() do dir
            ws = joinpath(dir, "workspace")
            mkpath(ws)
            ctx = Friedman.ExecutionContext(; cwd = ws, data_root = ws)

            ec1, out1 = Friedman.dispatch(String["skill", "install", "--target", "my_skills"]; ctx = ctx)
            @test ec1 == 0
            env1 = assert_envelope_v2(out1)
            @test env1["status"] == "ok" && env1["op"] == "skill.install"
            c1 = env1["tables"][1]["columns"]
            dest = String(c1["dest"][1])
            @test Int(c1["files_written"][1]) == 5 && Int(c1["total_bytes"][1]) > 0
            @test basename(dest) == "friedman-cli"
            for rel in Friedman.SKILL_BUNDLE_FILES
                installed = joinpath(dest, split(rel, "/")...)
                canonical = joinpath(root, "skills", "friedman-cli", split(rel, "/")...)
                @test isfile(installed)
                @test read(installed, String) == read(canonical, String)
            end

            # Refuse overwrite without --force (exit 3 + data/already-exists + suggested_patch)
            ec2, out2 = Friedman.dispatch(String["skill", "install", "--target", "my_skills"]; ctx = ctx)
            @test ec2 == 3
            env2 = assert_envelope_v2(out2)
            @test env2["status"] == "error"
            @test String(env2["error"]["code"]) == "data/already-exists"
            @test Int(env2["error"]["exit_code"]) == 3
            @test env2["error"]["retryable"] === false && env2["error"]["fixable_by_args"] === true
            @test String(env2["error"]["field"]) == "force"
            patches = env2["error"]["suggested_patch"]
            @test patches isa AbstractVector && !isempty(patches)
            @test String(patches[1]["op"]) == "add"
            @test String(patches[1]["path"]) == "/params/force"
            @test patches[1]["value"] === true

            # Overwrite cleanly with --force
            write(joinpath(dest, "SKILL.md"), "sentinel-overwrite-check")
            ec3, out3 = Friedman.dispatch(String["skill", "install", "--target", "my_skills", "--force"]; ctx = ctx)
            @test ec3 == 0
            @test read(joinpath(dest, "SKILL.md"), String) == read(joinpath(root, "skills", "friedman-cli", "SKILL.md"), String)

            # Target whose basename is already "friedman-cli" does not nest a second folder
            ec4, out4 = Friedman.dispatch(String["skill", "install", "--target", "direct/friedman-cli"]; ctx = ctx)
            @test ec4 == 0
            dest4 = String(assert_envelope_v2(out4)["tables"][1]["columns"]["dest"][1])
            @test isfile(joinpath(dest4, "SKILL.md"))
            @test !isdir(joinpath(dest4, "friedman-cli"))

            # FRDC_DATA_ROOT confinement blocks escaping --target
            ec_esc, out_esc = Friedman.dispatch(String["skill", "install", "--target", "../outside"]; ctx = ctx)
            @test ec_esc == 2
            env_esc = assert_envelope_v2(out_esc)
            @test String(env_esc["error"]["code"]) == "usage/path-denied"

            # Default agent directories resolve under HOME / USERPROFILE
            fake_home = joinpath(dir, "fake_home")
            mkpath(fake_home)
            home_ctx = Friedman.ExecutionContext(;
                cwd = ws,
                data_root = nothing,
                env = Dict{String,String}("HOME" => fake_home, "USERPROFILE" => fake_home),
            )
            for (agent_str, expected_dotdir) in (("generic", ".agents"), ("claude", ".claude"), ("cursor", ".cursor"))
                ec_a, out_a = Friedman.dispatch(String["skill", "install", "--agent", agent_str]; ctx = home_ctx)
                @test ec_a == 0
                d_a = String(assert_envelope_v2(out_a)["tables"][1]["columns"]["dest"][1])
                @test d_a == normpath(joinpath(fake_home, expected_dotdir, "skills", "friedman-cli"))
                @test isfile(joinpath(d_a, "SKILL.md"))
            end
        end
    end

    @testset "5. FRDCACHE v3 Embedded Pack Reader Fallback" begin
        mktempdir() do dir
            pack_obj = Dict{String,Any}(
                "mcp_resources" => Any[
                    Dict{String,Any}("uri" => "frdc://docs/quickref", "text" => "# Embedded Quickref\n"),
                ],
                "skill_bundle" => Dict{String,Any}("SKILL.md" => "---\nname: friedman-cli\n---\n"),
            )
            pack_path = joinpath(dir, "cli_cache.bin")
            write(pack_path, _ed_build_raw_v3_pack(Vector{UInt8}(codeunits(JSON3.write(pack_obj)))))
            loaded = Friedman._read_embedded_from_pack(pack_path)
            @test loaded !== nothing
            @test loaded.docs["frdc://docs/quickref"] == "# Embedded Quickref\n"
            @test loaded.skills["SKILL.md"] == "---\nname: friedman-cli\n---\n"

            bad_path = joinpath(dir, "bad.bin")
            write(bad_path, Vector{UInt8}(codeunits("NOT_A_VALID_PACK")))
            @test Friedman._read_embedded_from_pack(bad_path) === nothing
        end
    end
end
