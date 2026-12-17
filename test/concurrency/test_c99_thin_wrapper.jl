# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Random
using SHA
using Sockets
using JSON3
using MacroEconometricModels
using Friedman

function _c99_repo_root()::String
    return normpath(joinpath(@__DIR__, "..", ".."))
end

function _c99_find_compiler()::Union{Nothing,String}
    if Sys.isapple() && isfile("/usr/bin/cc")
        return "/usr/bin/cc"
    end
    for cand in ("cc", "gcc", "clang")
        found = Sys.which(cand)
        found !== nothing && return found
    end
    return nothing
end

function _c99_rd_u32_le(buf::Vector{UInt8}, offset::Int)::UInt32
    return UInt32(buf[offset]) |
           (UInt32(buf[offset + 1]) << 8) |
           (UInt32(buf[offset + 2]) << 16) |
           (UInt32(buf[offset + 3]) << 24)
end

function _c99_rd_u64_le(buf::Vector{UInt8}, offset::Int)::UInt64
    lo = UInt64(_c99_rd_u32_le(buf, offset))
    hi = UInt64(_c99_rd_u32_le(buf, offset + 4))
    return lo | (hi << 32)
end

function _c99_run_cmd(
    exe::AbstractString,
    args::Vector{String};
    env_pairs::Vector{Pair{String,String}} = Pair{String,String}[],
    stdin_str::Union{Nothing,String} = nothing,
)
    out_buf = IOBuffer()
    err_buf = IOBuffer()
    base_cmd = Cmd(vcat(String[String(exe)], args))
    cmd = isempty(env_pairs) ? base_cmd : addenv(base_cmd, env_pairs...)
    t0 = time_ns()
    proc = if stdin_str === nothing
        run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = out_buf, stderr = err_buf))
    else
        run(pipeline(ignorestatus(cmd); stdin = IOBuffer(stdin_str), stdout = out_buf, stderr = err_buf))
    end
    elapsed_ms = Float64(time_ns() - t0) / 1.0e6
    return (
        exit_code = Int(proc.exitcode),
        termsignal = Int(proc.termsignal),
        stdout = String(take!(out_buf)),
        stderr = String(take!(err_buf)),
        elapsed_ms = elapsed_ms,
    )
end

function _c99_generate_pack(
    repo_root::String,
    out_path::String,
    source_stamp::UInt64,
)
    gen_script = joinpath(repo_root, "tools", "gen_fastpath_pack.jl")
    jl_exe = Base.julia_cmd().exec[1]
    jl_cmd = `$(jl_exe) --startup-file=no --project=$(repo_root) $(gen_script) --output $(out_path) --source-stamp $(string(source_stamp))`
    out_buf = IOBuffer()
    err_buf = IOBuffer()
    proc = run(pipeline(ignorestatus(jl_cmd); stdin = devnull, stdout = out_buf, stderr = err_buf))
    return (
        exit_code = Int(proc.exitcode),
        termsignal = Int(proc.termsignal),
        stdout = String(take!(out_buf)),
        stderr = String(take!(err_buf)),
    )
end

function _c99_compile_wrapper(
    compiler::String,
    repo_root::String,
    exe_path::String,
)
    wrapper_dir = joinpath(repo_root, "packaging", "thin_wrapper")
    sys_src = Sys.iswindows() ? "sys_win32.c" : (Sys.isapple() ? "sys_macos.c" : "sys_linux.c")
    sources = String[
        joinpath(wrapper_dir, "frdc_thin.c"),
        joinpath(wrapper_dir, "daemon_client.c"),
        joinpath(wrapper_dir, "mcp_proxy.c"),
        joinpath(wrapper_dir, "overwatch_core.c"),
        joinpath(wrapper_dir, "overwatch_jobs.c"),
        joinpath(wrapper_dir, sys_src),
        joinpath(wrapper_dir, "yyjson.c"),
    ]
    flags = String["-std=c99", "-O2", "-Wall", "-Wextra", "-Werror", "-I$(wrapper_dir)"]
    link_libs = String[]
    if Sys.iswindows()
        push!(flags, "-municode")
        push!(link_libs, "-ladvapi32")
    else
        push!(link_libs, "-lm")
    end
    cmd = `$compiler $flags $sources -o $exe_path $link_libs`
    out_buf = IOBuffer()
    err_buf = IOBuffer()
    proc = run(pipeline(ignorestatus(cmd); stdin = devnull, stdout = out_buf, stderr = err_buf))
    return (
        exit_code = Int(proc.exitcode),
        termsignal = Int(proc.termsignal),
        stdout = String(take!(out_buf)),
        stderr = String(take!(err_buf)),
    )
end

function _c99_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    if Sys.iswindows()
        return ("\\\\.\\pipe\\frdc-c99-$(getpid())-$(tag)-$(time_ns())", nothing)
    end
    cand = joinpath(String(dir), "$(tag).sock")
    if ncodeunits(cand) <= 90
        return (cand, nothing)
    end
    short_dir = mktempdir("/tmp")
    return (joinpath(short_dir, "$(tag).sock"), short_dir)
end

function _c99_wait_daemon_ready(sock_path::AbstractString; timeout_s::Float64 = 15.0)::Dict{String,Any}
    deadline = time() + timeout_s
    last_err = nothing
    while time() < deadline
        try
            return Friedman.daemon_ping(sock_path)
        catch ex
            last_err = ex
            sleep(0.02)
        end
    end
    throw(ErrorException("Daemon at '$(sock_path)' did not become ready within $(timeout_s)s: $(last_err)"))
end

function _c99_mcp_stdin_payload(search_query::String)::String
    msgs = (
        Dict{String,Any}(
            "jsonrpc" => "2.0",
            "id" => 1,
            "method" => "initialize",
            "params" => Dict{String,Any}(
                "protocolVersion" => "2024-11-05",
                "clientInfo" => Dict{String,Any}("name" => "c99-tier3", "version" => "1.0"),
                "capabilities" => Dict{String,Any}(),
            ),
        ),
        Dict{String,Any}("jsonrpc" => "2.0", "method" => "notifications/initialized"),
        Dict{String,Any}("jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"),
        Dict{String,Any}(
            "jsonrpc" => "2.0",
            "id" => 3,
            "method" => "tools/call",
            "params" => Dict{String,Any}(
                "name" => "frdc_discover",
                "arguments" => Dict{String,Any}("search" => search_query),
            ),
        ),
    )
    return join(String[JSON3.write(m) for m in msgs], "\n") * "\n"
end

@testset "Concurrency Tier 3: FRDCACHE v3 Pack Determinism & C99 Thin-Wrapper Integration" begin
    repo_root = _c99_repo_root()
    rng_seed = Random.Xoshiro(UInt64(202604))
    fixed_stamp = UInt64(1700000000) + (rand(rng_seed, UInt64) & UInt64(0x0000ffff))

    mktempdir() do dir
        bin_dir = joinpath(dir, "bin")
        share_dir = joinpath(dir, "share", "frdc")
        mkpath(bin_dir)
        mkpath(share_dir)

        pack_path_a = joinpath(share_dir, "cli_cache.bin")
        pack_path_b = joinpath(dir, "cli_cache_repeat.bin")

        @testset "1. FRDCACHE v3 pack generation & 100% byte-for-byte determinism" begin
            gen_a = _c99_generate_pack(repo_root, pack_path_a, fixed_stamp)
            @test gen_a.termsignal == 0
            @test gen_a.exit_code == 0
            @test isfile(pack_path_a)

            gen_b = _c99_generate_pack(repo_root, pack_path_b, fixed_stamp)
            @test gen_b.termsignal == 0
            @test gen_b.exit_code == 0
            @test isfile(pack_path_b)

            bytes_a = read(pack_path_a)
            bytes_b = read(pack_path_b)
            @test length(bytes_a) >= 48
            @test bytes_a == bytes_b
            @test SHA.sha256(bytes_a) == SHA.sha256(bytes_b)

            # Verify exact 48-byte little-endian FRDCACHE v3 binary header
            @test String(bytes_a[1:8]) == "FRDCACHE"
            @test _c99_rd_u32_le(bytes_a, 9) == UInt32(3)
            raw_len = _c99_rd_u32_le(bytes_a, 21)
            comp_len = _c99_rd_u32_le(bytes_a, 25)
            stamp_hdr = _c99_rd_u64_le(bytes_a, 29)
            op_count = _c99_rd_u32_le(bytes_a, 37)
            pillar_count = _c99_rd_u32_le(bytes_a, 41)
            reserved = _c99_rd_u32_le(bytes_a, 45)

            @test raw_len > UInt32(0)
            @test comp_len > UInt32(0)
            @test length(bytes_a) == 48 + Int(comp_len)
            @test stamp_hdr == fixed_stamp
            @test Int(op_count) == length(Friedman.list_ops())
            @test Int(pillar_count) == 12
            @test reserved == UInt32(0)
        end

        compiler = _c99_find_compiler()
        if compiler === nothing
            @testset "2. C99 thin-wrapper compilation skipped (no C compiler on PATH)" begin
                @test compiler === nothing
            end
        else
            exe_ext = Sys.iswindows() ? ".exe" : ""
            frdc_exe = joinpath(bin_dir, "frdc" * exe_ext)
            base_env = Pair{String,String}[
                "FRDC_NO_AUTOSTART" => "1",
                "FRDC_DAEMON" => "0",
            ]

            @testset "2. Strict C99 compilation (-std=c99 -O2 -Wall -Wextra -Werror)" begin
                comp = _c99_compile_wrapper(compiler, repo_root, frdc_exe)
                if comp.exit_code != 0
                    @error "C99 thin-wrapper compilation failed" compiler stderr = comp.stderr stdout = comp.stdout
                end
                @test comp.termsignal == 0
                @test comp.exit_code == 0
                @test isfile(frdc_exe)
                @test filesize(frdc_exe) > 0
            end

            @testset "3. Native C99 fast paths (zero Julia boot): --version, --help, -v, and progressive schema" begin
                # Warm up binary once, then assert warm --version latency < 100 ms
                warm0 = _c99_run_cmd(frdc_exe, String["--version"]; env_pairs = base_env)
                @test warm0.termsignal == 0
                @test warm0.exit_code == 0

                ver_res = _c99_run_cmd(frdc_exe, String["--version"]; env_pairs = base_env)
                @test ver_res.termsignal == 0
                @test ver_res.exit_code == 0
                ver_env = assert_envelope_v2(ver_res.stdout)
                @test ver_env["status"] == "ok"
                @test ver_env["op"] == "version"
                @test ver_env["meta"]["cli_version"] == Friedman.FRDC_VERSION
                @test ver_env["meta"]["mems_version"] == Friedman.MEMS_VERSION
                @test ver_res.elapsed_ms < 100.0
                @test Float64(ver_env["meta"]["elapsed_ms"]) < 100.0

                # DOC-B1: --version works without loading FRDCACHE pack (even when FRDC_CACHE_PACK points nowhere)
                nopack_env = vcat(base_env, Pair{String,String}["FRDC_CACHE_PACK" => joinpath(dir, "missing_pack.bin")])
                ver_np = _c99_run_cmd(frdc_exe, String["--version"]; env_pairs = nopack_env)
                @test ver_np.termsignal == 0 && ver_np.exit_code == 0
                ver_np_env = assert_envelope_v2(ver_np.stdout)
                @test ver_np_env["meta"]["cli_version"] == Friedman.FRDC_VERSION && ver_np_env["meta"]["mems_version"] == Friedman.MEMS_VERSION

                # --help lists all 11 domain pillars as valid JSON
                help_res = _c99_run_cmd(frdc_exe, String["--help"]; env_pairs = base_env)
                @test help_res.termsignal == 0
                @test help_res.exit_code == 0
                help_json = JSON3.read(help_res.stdout)
                @test help_json["cli_version"] == Friedman.FRDC_VERSION
                @test help_json["mems_version"] == Friedman.MEMS_VERSION
                @test Int(help_json["total_ops"]) == length(Friedman.list_ops())
                help_pillars = Set(String[String(p["name"]) for p in help_json["pillars"]])
                for p in Friedman.PILLAR_ORDER
                    @test string(p) in help_pillars
                end

                # -v short flag rejected immediately with exit 2 and usage/short-flag-unsupported
                short_res = _c99_run_cmd(frdc_exe, String["-v"]; env_pairs = base_env)
                @test short_res.termsignal == 0
                @test short_res.exit_code == 2
                short_env = assert_envelope_v2(short_res.stdout)
                @test short_env["status"] == "error"
                @test String(short_env["error"]["code"]) == "usage/short-flag-unsupported"
                @test Int(short_env["error"]["exit_code"]) == 2

                # Depth 0: frdc schema
                s0 = _c99_run_cmd(frdc_exe, String["schema"]; env_pairs = base_env)
                @test s0.termsignal == 0
                @test s0.exit_code == 0
                j0 = JSON3.read(s0.stdout)
                @test Int(j0["depth"]) == 0
                @test j0["cli_version"] == Friedman.FRDC_VERSION
                @test Int(j0["total_ops"]) == length(Friedman.list_ops())
                s0_pillars = Set(String[String(p["pillar"]) for p in j0["pillars"]])
                for p in Friedman.PILLAR_ORDER
                    @test string(p) in s0_pillars
                end

                # Depth 1: frdc schema --pillar structural (exact C99-vs-Julia registry parity)
                expected_structural_ops = count(s -> s.pillar === :structural, Friedman.list_ops())
                s1 = _c99_run_cmd(frdc_exe, String["schema", "--pillar", "structural"]; env_pairs = base_env)
                @test s1.termsignal == 0
                @test s1.exit_code == 0
                j1 = JSON3.read(s1.stdout)
                @test Int(j1["depth"]) == 1
                @test j1["pillar"] == "structural"
                @test Int(j1["count"]) == expected_structural_ops
                @test length(j1["operations"]) == expected_structural_ops

                # Depth 2: frdc schema --op estimate.multivariate.var (Draft 2020-12 JSON Schema)
                s2 = _c99_run_cmd(
                    frdc_exe,
                    String["schema", "--op", "estimate.multivariate.var"];
                    env_pairs = base_env,
                )
                @test s2.termsignal == 0
                @test s2.exit_code == 0
                j2 = JSON3.read(s2.stdout)
                @test Int(j2["depth"]) == 2
                @test j2["op"] == "estimate.multivariate.var"
                @test j2["pillar"] == "multivariate"
                js = j2["json_schema"]
                @test js["\$schema"] == "https://json-schema.org/draft/2020-12/schema"
                @test js["type"] == "object"
                @test js["additionalProperties"] === false
                @test haskey(js, :properties)

                # Search: frdc schema --search huggett and --search bvar
                sh = _c99_run_cmd(frdc_exe, String["schema", "--search", "huggett"]; env_pairs = base_env)
                @test sh.termsignal == 0
                @test sh.exit_code == 0
                jh = JSON3.read(sh.stdout)
                @test jh["depth"] == "search"
                @test jh["query"] == "huggett"
                @test jh["matches"] isa AbstractVector
                @test Int(jh["count"]) == length(jh["matches"])

                sb = _c99_run_cmd(frdc_exe, String["schema", "--search", "bvar"]; env_pairs = base_env)
                @test sb.termsignal == 0
                @test sb.exit_code == 0
                jb = JSON3.read(sb.stdout)
                @test jb["depth"] == "search"
                @test jb["query"] == "bvar"
                @test Int(jb["count"]) >= 1
                @test "estimate.multivariate.bvar" in String[String(m["op"]) for m in jb["matches"]]
            end

            @testset "4. Native C99 MCP proxy (zero Julia boot): all, structural, minimal & flat io modes" begin
                mcp_cases = (
                    (
                        label = "all",
                        args = String["serve", "--mcp", "--mode", "all"],
                        search = "bvar",
                        expected_op = "estimate.multivariate.bvar",
                        exact_count = 18,
                        expected_names = nothing,
                    ),
                    (
                        label = "structural",
                        args = String["serve", "--mcp", "--mode", "all", "--pillars", "structural"],
                        search = "hank",
                        expected_op = "structural.preset",
                        exact_count = 6,
                        expected_names = Set(["frdc_discover", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep", "frdc_structural"]),
                    ),
                    (
                        label = "minimal",
                        args = String["serve", "--mcp", "--mode", "minimal"],
                        search = "bvar",
                        expected_op = "estimate.multivariate.bvar",
                        exact_count = 6,
                        expected_names = Set(["frdc_discover", "frdc_exec", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep"]),
                    ),
                    (
                        label = "flat-io",
                        args = String["serve", "--mcp", "--mode", "flat", "--pillars", "io"],
                        search = "leontief",
                        expected_op = "io.leontief",
                        exact_count = nothing,
                        expected_names = nothing,
                    ),
                )

                for tc in mcp_cases
                    stdin_payload = _c99_mcp_stdin_payload(tc.search)
                    res = _c99_run_cmd(
                        frdc_exe,
                        tc.args;
                        env_pairs = base_env,
                        stdin_str = stdin_payload,
                    )
                    @test res.termsignal == 0
                    @test res.exit_code == 0

                    lines = filter(!isempty, String[strip(l) for l in split(res.stdout, '\n')])
                    @test length(lines) == 3

                    r_init = JSON3.read(lines[1])
                    @test r_init["jsonrpc"] == "2.0"
                    @test r_init["id"] == 1
                    @test r_init["result"]["protocolVersion"] == "2024-11-05"
                    @test r_init["result"]["serverInfo"]["version"] == Friedman.FRDC_VERSION

                    r_list = JSON3.read(lines[2])
                    @test r_list["jsonrpc"] == "2.0"
                    @test r_list["id"] == 2
                    tools = r_list["result"]["tools"]
                    tnames = Set(String[String(t["name"]) for t in tools])
                    if tc.exact_count !== nothing
                        @test length(tools) == tc.exact_count
                    else
                        @test 24 <= length(tools) <= 64
                        @test "frdc_io_leontief" in tnames
                    end
                    if tc.expected_names !== nothing
                        @test tnames == tc.expected_names
                    end

                    r_disc = JSON3.read(lines[3])
                    @test r_disc["jsonrpc"] == "2.0"
                    @test r_disc["id"] == 3
                    @test r_disc["result"]["isError"] === false
                    disc_inner = JSON3.read(String(r_disc["result"]["content"][1]["text"]))
                    @test disc_inner["depth"] == "search"
                    @test disc_inner["query"] == tc.search
                    @test Int(disc_inner["count"]) >= 1
                    @test tc.expected_op in String[String(m["op"]) for m in disc_inner["matches"]]
                end
            end

            @testset "4b. Native C99 MCP instructions, resources/* & offline skill CLI (zero Julia boot)" begin
                res_msgs = (
                    Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 1,
                        "method" => "initialize",
                        "params" => Dict{String,Any}(
                            "protocolVersion" => "2024-11-05",
                            "clientInfo" => Dict{String,Any}("name" => "c99-res", "version" => "1.0"),
                            "capabilities" => Dict{String,Any}(),
                        ),
                    ),
                    Dict{String,Any}("jsonrpc" => "2.0", "method" => "notifications/initialized"),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 2, "method" => "resources/list"),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 3, "method" => "resources/templates/list"),
                    Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 4,
                        "method" => "resources/read",
                        "params" => Dict{String,Any}("uri" => "frdc://docs/quickref"),
                    ),
                    Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 5,
                        "method" => "resources/read",
                        "params" => Dict{String,Any}("uri" => "frdc://schema/estimate.multivariate.var"),
                    ),
                    Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 6,
                        "method" => "resources/read",
                        "params" => Dict{String,Any}("uri" => "frdc://docs/nonexistent"),
                    ),
                    Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 7,
                        "method" => "resources/read",
                        "params" => Dict{String,Any}(),
                    ),
                    Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 8,
                        "method" => "resources/read",
                        "params" => Dict{String,Any}("uri" => "frdc://schema/does.not.exist"),
                    ),
                )
                res_stdin = join(String[JSON3.write(m) for m in res_msgs], "\n") * "\n"
                mcp_r = _c99_run_cmd(
                    frdc_exe,
                    String["serve", "--mcp", "--mode", "all"];
                    env_pairs = base_env,
                    stdin_str = res_stdin,
                )
                @test mcp_r.termsignal == 0
                @test mcp_r.exit_code == 0

                rlines = filter(!isempty, String[strip(l) for l in split(mcp_r.stdout, '\n')])
                @test length(rlines) == 8

                r_init = JSON3.read(rlines[1])
                @test r_init["id"] == 1
                @test r_init["result"]["capabilities"]["resources"]["subscribe"] === false
                @test r_init["result"]["capabilities"]["resources"]["listChanged"] === false
                @test String(r_init["result"]["instructions"]) == Friedman.MCP_BOOTSTRAP_INSTRUCTIONS

                r_list = JSON3.read(rlines[2])
                @test r_list["id"] == 2
                res_items = r_list["result"]["resources"]
                res_uris = Set(String[String(x["uri"]) for x in res_items])
                @test res_uris == Set([
                    "frdc://docs/quickref",
                    "frdc://docs/footguns",
                    "frdc://docs/recipes",
                    "frdc://docs/skill",
                ])
                for x in res_items
                    @test !("text" in String[string(k) for k in keys(x)])
                end

                r_tpl = JSON3.read(rlines[3])
                @test r_tpl["id"] == 3
                tpls = r_tpl["result"]["resourceTemplates"]
                @test length(tpls) == 1
                @test tpls[1]["uriTemplate"] == "frdc://schema/{op_id}"
                @test tpls[1]["mimeType"] == "application/json"

                r_doc = JSON3.read(rlines[4])
                @test r_doc["id"] == 4
                doc_c = r_doc["result"]["contents"][1]
                @test doc_c["uri"] == "frdc://docs/quickref"
                @test doc_c["mimeType"] == "text/markdown"
                doc_txt = String(doc_c["text"])
                @test !isempty(doc_txt)
                @test !occursin("(@id", doc_txt)
                @test !occursin("(@ref", doc_txt)
                @test !occursin("```@raw", doc_txt)

                r_sch = JSON3.read(rlines[5])
                @test r_sch["id"] == 5
                sch_c = r_sch["result"]["contents"][1]
                @test sch_c["uri"] == "frdc://schema/estimate.multivariate.var"
                @test sch_c["mimeType"] == "application/json"
                sch_obj = JSON3.read(String(sch_c["text"]))
                @test sch_obj["op"] == "estimate.multivariate.var"
                @test !isempty(sch_obj["cli_flags"])
                @test sch_obj["json_schema"]["type"] == "object"

                r_nf = JSON3.read(rlines[6])
                @test r_nf["id"] == 6
                @test Int(r_nf["error"]["code"]) == -32002

                r_bad = JSON3.read(rlines[7])
                @test r_bad["id"] == 7
                @test Int(r_bad["error"]["code"]) == -32602

                r_nf_op = JSON3.read(rlines[8])
                @test r_nf_op["id"] == 8
                @test Int(r_nf_op["error"]["code"]) == -32002

                # frdc --format text skill print
                sp_txt = _c99_run_cmd(
                    frdc_exe,
                    String["--format", "text", "skill", "print"];
                    env_pairs = base_env,
                )
                @test sp_txt.termsignal == 0
                @test sp_txt.exit_code == 0
                @test occursin("name: friedman-cli", sp_txt.stdout)

                # frdc skill print --file recipes (Envelope v2)
                sp_json = _c99_run_cmd(
                    frdc_exe,
                    String["skill", "print", "--file", "recipes"];
                    env_pairs = base_env,
                )
                @test sp_json.termsignal == 0
                @test sp_json.exit_code == 0
                sp_env = assert_envelope_v2(sp_json.stdout)
                @test sp_env["status"] == "ok"
                @test sp_env["op"] == "skill.print"
                @test String(sp_env["tables"][1]["columns"]["file"][1]) == "references/recipes.md"
                @test Int(sp_env["tables"][1]["columns"]["bytes"][1]) > 0
                @test !isempty(String(sp_env["tables"][1]["columns"]["content"][1]))

                # Invalid --file rejected with usage/invalid-choice (exit 2)
                sp_bad = _c99_run_cmd(
                    frdc_exe,
                    String["skill", "print", "--file", "nonexistent"];
                    env_pairs = base_env,
                )
                @test sp_bad.termsignal == 0
                @test sp_bad.exit_code == 2
                @test String(assert_envelope_v2(sp_bad.stdout)["error"]["code"]) == "usage/invalid-choice"

                # frdc skill install --target <tmp>: writes all 5 files, guards overwrite, allows --force
                skill_target = joinpath(dir, "skill_install_tmp")
                inst1 = _c99_run_cmd(
                    frdc_exe,
                    String["skill", "install", "--target", skill_target];
                    env_pairs = base_env,
                )
                @test inst1.termsignal == 0
                @test inst1.exit_code == 0
                inst1_env = assert_envelope_v2(inst1.stdout)
                @test inst1_env["status"] == "ok"
                @test inst1_env["op"] == "skill.install"
                @test Int(inst1_env["tables"][1]["columns"]["files_written"][1]) == 5
                @test Int(inst1_env["tables"][1]["columns"]["total_bytes"][1]) > 0
                inst_dest = String(inst1_env["tables"][1]["columns"]["dest"][1])
                for rel in (
                    "SKILL.md",
                    joinpath("references", "recipes.md"),
                    joinpath("references", "structural-dsl.md"),
                    joinpath("references", "error-recovery.md"),
                    joinpath("references", "overwatch-env.md"),
                )
                    @test isfile(joinpath(inst_dest, rel))
                end
                @test read(joinpath(inst_dest, "SKILL.md"), String) ==
                      read(joinpath(repo_root, "skills", "friedman-cli", "SKILL.md"), String)

                # Overwrite without --force -> exit 3, data/already-exists + RFC 6902 patch
                inst2 = _c99_run_cmd(
                    frdc_exe,
                    String["skill", "install", "--target", skill_target];
                    env_pairs = base_env,
                )
                @test inst2.termsignal == 0
                @test inst2.exit_code == 3
                inst2_env = assert_envelope_v2(inst2.stdout)
                @test inst2_env["status"] == "error"
                @test String(inst2_env["error"]["code"]) == "data/already-exists"
                @test inst2_env["error"]["retryable"] === true
                @test !isempty(inst2_env["error"]["suggested_patch"])
                @test String(inst2_env["error"]["suggested_patch"][1]["path"]) == "/params/force"

                # Overwrite with --force -> exit 0
                inst3 = _c99_run_cmd(
                    frdc_exe,
                    String["skill", "install", "--target", skill_target, "--force"];
                    env_pairs = base_env,
                )
                @test inst3.termsignal == 0
                @test inst3.exit_code == 0
                inst3_env = assert_envelope_v2(inst3.stdout)
                @test inst3_env["status"] == "ok"
                @test Int(inst3_env["tables"][1]["columns"]["files_written"][1]) == 5

                # Short flag rejected after --force, and FRDC_DATA_ROOT escape rejected
                inst_sf = _c99_run_cmd(
                    frdc_exe,
                    String["skill", "install", "--force", "-x"];
                    env_pairs = base_env,
                )
                @test inst_sf.exit_code == 2
                @test String(assert_envelope_v2(inst_sf.stdout)["error"]["code"]) == "usage/short-flag-unsupported"

                confined_root = joinpath(dir, "skill_confined")
                outside_dir = joinpath(dir, "skill_outside")
                mkpath(confined_root)
                mkpath(outside_dir)
                conf_env = vcat(base_env, Pair{String,String}["FRDC_DATA_ROOT" => confined_root])
                inst_esc = _c99_run_cmd(
                    frdc_exe,
                    String["skill", "install", "--target", outside_dir];
                    env_pairs = conf_env,
                )
                @test inst_esc.exit_code == 2
                @test String(assert_envelope_v2(inst_esc.stdout)["error"]["code"]) == "usage/path-denied"

                if !Sys.iswindows()
                    symlink(outside_dir, joinpath(confined_root, "friedman-cli"))
                    inst_sym = _c99_run_cmd(
                        frdc_exe,
                        String["skill", "install", "--target", confined_root];
                        env_pairs = conf_env,
                    )
                    @test inst_sym.exit_code == 2
                    @test String(assert_envelope_v2(inst_sym.stdout)["error"]["code"]) == "usage/path-denied"
                    @test !isfile(joinpath(outside_dir, "SKILL.md"))
                end
            end

            @testset "5. End-to-end C99 frdc -> live Julia serve_daemon over FRDIPC v2 socket" begin
                sock_path, extra_dir = _c99_short_socket(dir, "c99")
                if !Sys.iswindows()
                    @test ncodeunits(sock_path) <= 90
                end

                daemon_task = Threads.@spawn Friedman.serve_daemon(;
                    socket = sock_path,
                    idle_seconds = 0,
                    soft_rss_mb = 32768,
                    hard_rss_mb = 65536,
                )
                stopped = false

                try
                    ping_ok = _c99_wait_daemon_ready(sock_path)
                    @test ping_ok["ok"] === true

                    ipc_env = Pair{String,String}[
                        "FRDC_SOCKET" => sock_path,
                        "FRDC_DAEMON" => "1",
                        "FRDC_NO_AUTOSTART" => "1",
                    ]

                    # Direct CLI execution routed from C99 frdc -> Julia daemon over FRDIPC v2
                    cli_res = _c99_run_cmd(
                        frdc_exe,
                        String["data", "example", "--dataset", "denmark"];
                        env_pairs = ipc_env,
                    )
                    @test cli_res.termsignal == 0
                    @test cli_res.exit_code == 0
                    cli_env = assert_envelope_v2(cli_res.stdout)
                    @test cli_env["status"] == "ok"
                    @test cli_env["op"] == "data.example"
                    @test Int(cli_env["tables"][1]["nrows_total"]) == 55

                    # BUG-A8: Structured multi-table daemon.status parity (C99 & Julia) against live Julia serve_daemon
                    st_c99 = _c99_run_cmd(frdc_exe, String["daemon", "status", "--socket", sock_path]; env_pairs = ipc_env)
                    @test st_c99.termsignal == 0 && st_c99.exit_code == 0
                    st_c99_env = assert_envelope_v2(st_c99.stdout)
                    st_jl_rc, st_jl_out = Friedman.dispatch(String["daemon", "status", "--socket", sock_path])
                    @test st_jl_rc == 0
                    st_jl_env = assert_envelope_v2(st_jl_out)
                    @test String[String(t["name"]) for t in st_c99_env["tables"]] == String["summary", "scheduler", "cache", "compute_dedup"]
                    @test String[String(t["name"]) for t in st_jl_env["tables"]] == String["summary", "scheduler", "cache", "compute_dedup"]
                    for env_st in (st_c99_env, st_jl_env)
                        skv = Dict{String,Any}(String(k) => v for (k, v) in zip(env_st["tables"][1]["columns"]["key"], env_st["tables"][1]["columns"]["value"]))
                        @test skv["running"] === true && Int(skv["pid"]) == getpid()
                        @test !occursin("Dict(", JSON3.write(env_st["tables"])) && !occursin("Vector{Any}(", JSON3.write(env_st["tables"]))
                        @test "active_compute" in String[String(m) for m in env_st["tables"][2]["columns"]["metric"]]
                    end

                    # MCP compute forwarding from C99 mcp_proxy -> Julia daemon over FRDIPC v2 MSG_MCP_CALL
                    mcp_compute_in = JSON3.write(Dict{String,Any}(
                        "jsonrpc" => "2.0",
                        "id" => 42,
                        "method" => "tools/call",
                        "params" => Dict{String,Any}(
                            "name" => "frdc_data",
                            "arguments" => Dict{String,Any}(
                                "op" => "data.example",
                                "params" => Dict{String,Any}("dataset" => "denmark"),
                            ),
                        ),
                    )) * "\n"
                    mcp_res = _c99_run_cmd(
                        frdc_exe,
                        String["serve", "--mcp", "--mode", "all"];
                        env_pairs = ipc_env,
                        stdin_str = mcp_compute_in,
                    )
                    @test mcp_res.termsignal == 0
                    @test mcp_res.exit_code == 0
                    mcp_lines = filter(!isempty, String[strip(l) for l in split(mcp_res.stdout, '\n')])
                    @test length(mcp_lines) == 1
                    mcp_resp = JSON3.read(mcp_lines[1])
                    @test mcp_resp["jsonrpc"] == "2.0"
                    @test mcp_resp["id"] == 42
                    @test mcp_resp["result"]["isError"] === false
                    mcp_env = assert_envelope_v2(String(mcp_resp["result"]["content"][1]["text"]))
                    @test mcp_env["status"] == "ok"
                    @test mcp_env["op"] == "data.example"
                    @test Int(mcp_env["tables"][1]["nrows_total"]) == 55

                    # Stop daemon cleanly and verify socket cleanup
                    stop_resp = Friedman.daemon_stop(sock_path)
                    @test stop_resp["ok"] === true
                    @test stop_resp["stopping"] === true
                    wait(daemon_task)
                    stopped = true
                    if !Sys.iswindows()
                        @test !ispath(sock_path)
                    end
                finally
                    if !stopped
                        try
                            Friedman.daemon_stop(sock_path)
                        catch
                        end
                        try
                            wait(daemon_task)
                        catch
                        end
                    end
                    if extra_dir !== nothing && isdir(extra_dir)
                        rm(extra_dir; recursive = true, force = true)
                    end
                end
            end
        end
    end
end
