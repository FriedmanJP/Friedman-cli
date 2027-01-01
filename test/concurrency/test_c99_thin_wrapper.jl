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

module _C99FastpathPack
    include(normpath(joinpath(@__DIR__, "..", "..", "tools", "gen_fastpath_pack.jl")))
end

function _c99_repo_root()::String
    return normpath(joinpath(@__DIR__, "..", ".."))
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
        Dict{String,Any}("jsonrpc" => "2.0", "id" => 1, "method" => "initialize", "params" => Dict{String,Any}("protocolVersion" => "2024-11-05", "clientInfo" => Dict{String,Any}("name" => "c99-tier3", "version" => "1.0"), "capabilities" => Dict{String,Any}())),
        Dict{String,Any}("jsonrpc" => "2.0", "method" => "notifications/initialized"),
        Dict{String,Any}("jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"),
        Dict{String,Any}("jsonrpc" => "2.0", "id" => 3, "method" => "tools/call", "params" => Dict{String,Any}("name" => "frdc_discover", "arguments" => Dict{String,Any}("search" => search_query))),
    )
    return join(String[JSON3.write(m) for m in msgs], "\n") * "\n"
end

function _c99_search_sig(obj)
    return [(String(m["op"]), Float64(m["score"]), String(m["match_tier"]), String(get(m, "concept", ""))) for m in obj["matches"]]
end

function _c99_p95(vals::Vector{Float64})::Float64
    s = sort(vals)
    return s[clamp(ceil(Int, 0.95 * length(s)), 1, length(s))]
end

@testset "Concurrency Tier 3: FRDCACHE v3 Pack Determinism & C99 Thin-Wrapper Integration" begin
    repo_root = _c99_repo_root()
    rng_seed = Random.Xoshiro(UInt64(202604))
    fixed_stamp = UInt64(1700000000) + (rand(rng_seed, UInt64) & UInt64(0x0000ffff))

    mktempdir() do dir
        pack_path_a = joinpath(dir, "cli_cache_a.bin")
        pack_path_b = joinpath(dir, "cli_cache_b.bin")
        pack_path_cli = joinpath(dir, "cli_cache_cli.bin")

        @testset "1. FRDCACHE v3 pack generation & 100% byte-for-byte determinism" begin
            stats_a = _C99FastpathPack.generate_fastpath_pack(pack_path_a; source_stamp = fixed_stamp)
            stats_b = _C99FastpathPack.generate_fastpath_pack(pack_path_b; source_stamp = fixed_stamp)
            @test isfile(pack_path_a) && isfile(pack_path_b)
            @test stats_a.crc32 == stats_b.crc32 && stats_a.total_bytes == stats_b.total_bytes
            bytes_a = read(pack_path_a)
            @test length(bytes_a) >= 48 && bytes_a == read(pack_path_b) && SHA.sha256(bytes_a) == SHA.sha256(read(pack_path_b))
            gen_cli = _c99_generate_pack(repo_root, pack_path_cli, fixed_stamp)
            @test gen_cli.termsignal == 0 && gen_cli.exit_code == 0 && isfile(pack_path_cli) && read(pack_path_cli) == bytes_a
            @test String(bytes_a[1:8]) == "FRDCACHE" && _c99_rd_u32_le(bytes_a, 9) == UInt32(3)
            raw_len, comp_len = _c99_rd_u32_le(bytes_a, 21), _c99_rd_u32_le(bytes_a, 25)
            @test raw_len > UInt32(0) && comp_len > UInt32(0) && length(bytes_a) == 48 + Int(comp_len)
            @test _c99_rd_u64_le(bytes_a, 29) == fixed_stamp && Int(_c99_rd_u32_le(bytes_a, 37)) == length(Friedman.list_ops())
            @test Int(_c99_rd_u32_le(bytes_a, 41)) == 12 && _c99_rd_u32_le(bytes_a, 45) == UInt32(0)
        end

        built = fixture_c99_thin_wrapper()
        if built === nothing
            @testset "2. C99 thin-wrapper compilation skipped (no C compiler on PATH)" begin @test built === nothing end
        else
            frdc_exe = built.wrapper
            base_env = Pair{String,String}["FRDC_NO_AUTOSTART" => "1", "FRDC_DAEMON" => "0"]
            search_db = joinpath(built.stage_dir, "share", "frdc", "frdc_search.sqlite")

            @testset "2. Strict C99 compilation (-std=c99 -O2 -Wall -Wextra -Werror)" begin
                built.exit_code != 0 && @error "C99 thin-wrapper compilation failed" compiler = built.compiler stderr = built.stderr stdout = built.stdout
                @test built.termsignal == 0 && built.exit_code == 0
                @test isfile(frdc_exe) && filesize(frdc_exe) > 0 && isfile(built.pack) && filesize(built.pack) >= 48
            end

            @testset "3. Native C99 fast paths (zero Julia boot): --version, --help, -v, and progressive schema" begin
                warm0 = _c99_run_cmd(frdc_exe, String["--version"]; env_pairs = base_env)
                @test warm0.termsignal == 0 && warm0.exit_code == 0
                ver_res = _c99_run_cmd(frdc_exe, String["--version"]; env_pairs = base_env)
                ver_env = assert_envelope_v2(ver_res.stdout)
                @test ver_res.termsignal == 0 && ver_res.exit_code == 0 && ver_env["status"] == "ok" && ver_env["op"] == "version"
                @test ver_env["meta"]["cli_version"] == Friedman.FRDC_VERSION && ver_env["meta"]["mems_version"] == Friedman.MEMS_VERSION
                @test ver_res.elapsed_ms < 100.0 && Float64(ver_env["meta"]["elapsed_ms"]) < 100.0
                # DOC-B1: --version works without loading FRDCACHE pack
                nopack_env = vcat(base_env, Pair{String,String}["FRDC_CACHE_PACK" => joinpath(dir, "missing_pack.bin")])
                ver_np = _c99_run_cmd(frdc_exe, String["--version"]; env_pairs = nopack_env)
                ver_np_env = assert_envelope_v2(ver_np.stdout)
                @test ver_np.termsignal == 0 && ver_np.exit_code == 0 && ver_np_env["meta"]["cli_version"] == Friedman.FRDC_VERSION && ver_np_env["meta"]["mems_version"] == Friedman.MEMS_VERSION
                # --help lists all 11 domain pillars as valid JSON
                help_res = _c99_run_cmd(frdc_exe, String["--help"]; env_pairs = base_env)
                help_json = JSON3.read(help_res.stdout)
                @test help_res.termsignal == 0 && help_res.exit_code == 0 && help_json["cli_version"] == Friedman.FRDC_VERSION && help_json["mems_version"] == Friedman.MEMS_VERSION
                @test Int(help_json["total_ops"]) == length(Friedman.list_ops())
                help_pillars = Set(String[String(p["name"]) for p in help_json["pillars"]])
                for p in Friedman.PILLAR_ORDER; @test string(p) in help_pillars; end
                # -v short flag rejected immediately with exit 2 and usage/short-flag-unsupported
                short_res = _c99_run_cmd(frdc_exe, String["-v"]; env_pairs = base_env)
                short_env = assert_envelope_v2(short_res.stdout)
                @test short_res.termsignal == 0 && short_res.exit_code == 2 && short_env["status"] == "error"
                @test String(short_env["error"]["code"]) == "usage/short-flag-unsupported" && Int(short_env["error"]["exit_code"]) == 2
                # Depth 0, 1, 2 & search
                s0 = _c99_run_cmd(frdc_exe, String["schema"]; env_pairs = base_env)
                j0 = JSON3.read(s0.stdout)
                @test s0.termsignal == 0 && s0.exit_code == 0 && Int(j0["depth"]) == 0 && j0["cli_version"] == Friedman.FRDC_VERSION && Int(j0["total_ops"]) == length(Friedman.list_ops())
                s0_pillars = Set(String[String(p["pillar"]) for p in j0["pillars"]])
                for p in Friedman.PILLAR_ORDER; @test string(p) in s0_pillars; end
                exp_struct = count(s -> s.pillar === :structural, Friedman.list_ops())
                s1 = _c99_run_cmd(frdc_exe, String["schema", "--pillar", "structural"]; env_pairs = base_env)
                j1 = JSON3.read(s1.stdout)
                @test s1.termsignal == 0 && s1.exit_code == 0 && Int(j1["depth"]) == 1 && j1["pillar"] == "structural" && Int(j1["count"]) == exp_struct && length(j1["operations"]) == exp_struct
                s2 = _c99_run_cmd(frdc_exe, String["schema", "--op", "estimate.multivariate.var"]; env_pairs = base_env)
                j2 = JSON3.read(s2.stdout)
                js = j2["json_schema"]
                @test s2.termsignal == 0 && s2.exit_code == 0 && Int(j2["depth"]) == 2 && j2["op"] == "estimate.multivariate.var" && j2["pillar"] == "multivariate"
                @test js["\$schema"] == "https://json-schema.org/draft/2020-12/schema" && js["type"] == "object" && js["additionalProperties"] === false && haskey(js, :properties)
                sh = _c99_run_cmd(frdc_exe, String["schema", "--search", "huggett"]; env_pairs = base_env)
                jh = JSON3.read(sh.stdout)
                @test sh.termsignal == 0 && sh.exit_code == 0 && jh["depth"] == "search" && jh["query"] == "huggett" && jh["matches"] isa AbstractVector && Int(jh["count"]) == length(jh["matches"])
                sb = _c99_run_cmd(frdc_exe, String["schema", "--search", "bvar"]; env_pairs = base_env)
                jb = JSON3.read(sb.stdout)
                @test sb.termsignal == 0 && sb.exit_code == 0 && jb["depth"] == "search" && jb["query"] == "bvar" && Int(jb["count"]) >= 1
                @test "estimate.multivariate.bvar" in String[String(m["op"]) for m in jb["matches"]]
            end

            @testset "4. Native C99 MCP proxy (zero Julia boot): all, structural, minimal & flat io modes" begin
                mcp_cases = (
                    (args = String["serve", "--mcp", "--mode", "all"], search = "bvar", expected_op = "estimate.multivariate.bvar", exact_count = 18, expected_names = nothing),
                    (args = String["serve", "--mcp", "--mode", "all", "--pillars", "structural"], search = "hank", expected_op = "structural.preset", exact_count = 6, expected_names = Set(["frdc_discover", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep", "frdc_structural"])),
                    (args = String["serve", "--mcp", "--mode", "minimal"], search = "bvar", expected_op = "estimate.multivariate.bvar", exact_count = 6, expected_names = Set(["frdc_discover", "frdc_exec", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep"])),
                    (args = String["serve", "--mcp", "--mode", "flat", "--pillars", "io"], search = "leontief", expected_op = "io.leontief", exact_count = nothing, expected_names = nothing),
                )
                for tc in mcp_cases
                    res = _c99_run_cmd(frdc_exe, tc.args; env_pairs = base_env, stdin_str = _c99_mcp_stdin_payload(tc.search))
                    @test res.termsignal == 0 && res.exit_code == 0
                    lines = filter(!isempty, String[strip(l) for l in split(res.stdout, '\n')])
                    @test length(lines) == 3
                    r_init, r_list, r_disc = JSON3.read(lines[1]), JSON3.read(lines[2]), JSON3.read(lines[3])
                    @test r_init["jsonrpc"] == "2.0" && r_init["id"] == 1 && r_init["result"]["protocolVersion"] == "2024-11-05" && r_init["result"]["serverInfo"]["version"] == Friedman.FRDC_VERSION
                    tools = r_list["result"]["tools"]
                    tnames = Set(String[String(t["name"]) for t in tools])
                    tc.exact_count !== nothing ? (@test length(tools) == tc.exact_count) : (@test 24 <= length(tools) <= 64 && "frdc_io_leontief" in tnames)
                    tc.expected_names !== nothing && @test tnames == tc.expected_names
                    disc_inner = JSON3.read(String(r_disc["result"]["content"][1]["text"]))
                    @test r_disc["result"]["isError"] === false && disc_inner["depth"] == "search" && disc_inner["query"] == tc.search && Int(disc_inner["count"]) >= 1
                    @test tc.expected_op in String[String(m["op"]) for m in disc_inner["matches"]]
                end
            end

            @testset "4b. Native C99 MCP instructions, resources/* & offline skill CLI (zero Julia boot)" begin
                res_msgs = (
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 1, "method" => "initialize", "params" => Dict{String,Any}("protocolVersion" => "2024-11-05", "clientInfo" => Dict{String,Any}("name" => "c99-res", "version" => "1.0"), "capabilities" => Dict{String,Any}())),
                    Dict{String,Any}("jsonrpc" => "2.0", "method" => "notifications/initialized"),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 2, "method" => "resources/list"),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 3, "method" => "resources/templates/list"),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 4, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://docs/quickref")),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 5, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://schema/estimate.multivariate.var")),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 6, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://docs/nonexistent")),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 7, "method" => "resources/read", "params" => Dict{String,Any}()),
                    Dict{String,Any}("jsonrpc" => "2.0", "id" => 8, "method" => "resources/read", "params" => Dict{String,Any}("uri" => "frdc://schema/does.not.exist")),
                )
                mcp_r = _c99_run_cmd(frdc_exe, String["serve", "--mcp", "--mode", "all"]; env_pairs = base_env, stdin_str = join(String[JSON3.write(m) for m in res_msgs], "\n") * "\n")
                rlines = filter(!isempty, String[strip(l) for l in split(mcp_r.stdout, '\n')])
                @test mcp_r.termsignal == 0 && mcp_r.exit_code == 0 && length(rlines) == 8
                r_init, r_list, r_tpl = JSON3.read(rlines[1]), JSON3.read(rlines[2]), JSON3.read(rlines[3])
                @test r_init["result"]["capabilities"]["resources"]["subscribe"] === false && r_init["result"]["capabilities"]["resources"]["listChanged"] === false
                @test String(r_init["result"]["instructions"]) == Friedman.MCP_BOOTSTRAP_INSTRUCTIONS
                res_items = r_list["result"]["resources"]
                @test Set(String[String(x["uri"]) for x in res_items]) == Set(["frdc://docs/quickref", "frdc://docs/footguns", "frdc://docs/recipes", "frdc://docs/skill"])
                for x in res_items; @test !("text" in String[string(k) for k in keys(x)]); end
                tpls = r_tpl["result"]["resourceTemplates"]
                @test length(tpls) == 2 && tpls[1]["uriTemplate"] == "frdc://schema/{op_id}" && tpls[1]["mimeType"] == "application/json"
                @test tpls[2]["uriTemplate"] == "frdc://okf/{concept_id}" && tpls[2]["mimeType"] == "text/markdown"
                doc_c = JSON3.read(rlines[4])["result"]["contents"][1]
                doc_txt = String(doc_c["text"])
                @test doc_c["uri"] == "frdc://docs/quickref" && doc_c["mimeType"] == "text/markdown" && !isempty(doc_txt)
                @test !occursin("(@id", doc_txt) && !occursin("(@ref", doc_txt) && !occursin("```@raw", doc_txt)
                sch_c = JSON3.read(rlines[5])["result"]["contents"][1]
                sch_obj = JSON3.read(String(sch_c["text"]))
                @test sch_c["uri"] == "frdc://schema/estimate.multivariate.var" && sch_c["mimeType"] == "application/json" && sch_obj["op"] == "estimate.multivariate.var" && !isempty(sch_obj["cli_flags"]) && sch_obj["json_schema"]["type"] == "object"
                @test Int(JSON3.read(rlines[6])["error"]["code"]) == -32002 && Int(JSON3.read(rlines[7])["error"]["code"]) == -32602 && Int(JSON3.read(rlines[8])["error"]["code"]) == -32002

                sp_txt = _c99_run_cmd(frdc_exe, String["--format", "text", "skill", "print"]; env_pairs = base_env)
                @test sp_txt.termsignal == 0 && sp_txt.exit_code == 0 && occursin("name: friedman-cli", sp_txt.stdout)
                sp_json = _c99_run_cmd(frdc_exe, String["skill", "print", "--file", "recipes"]; env_pairs = base_env)
                sp_env = assert_envelope_v2(sp_json.stdout)
                @test sp_json.exit_code == 0 && sp_env["status"] == "ok" && sp_env["op"] == "skill.print"
                @test String(sp_env["tables"][1]["columns"]["file"][1]) == "references/recipes.md" && Int(sp_env["tables"][1]["columns"]["bytes"][1]) > 0 && !isempty(String(sp_env["tables"][1]["columns"]["content"][1]))
                sp_bad = _c99_run_cmd(frdc_exe, String["skill", "print", "--file", "nonexistent"]; env_pairs = base_env)
                @test sp_bad.exit_code == 2 && String(assert_envelope_v2(sp_bad.stdout)["error"]["code"]) == "usage/invalid-choice"

                skill_target = joinpath(dir, "skill_install_tmp")
                inst1 = _c99_run_cmd(frdc_exe, String["skill", "install", "--target", skill_target]; env_pairs = base_env)
                inst1_env = assert_envelope_v2(inst1.stdout)
                @test inst1.exit_code == 0 && inst1_env["status"] == "ok" && Int(inst1_env["tables"][1]["columns"]["files_written"][1]) == 5 && Int(inst1_env["tables"][1]["columns"]["total_bytes"][1]) > 0
                inst_dest = String(inst1_env["tables"][1]["columns"]["dest"][1])
                for rel in ("SKILL.md", joinpath("references", "recipes.md"), joinpath("references", "structural-dsl.md"), joinpath("references", "error-recovery.md"), joinpath("references", "overwatch-env.md"))
                    @test isfile(joinpath(inst_dest, rel))
                end
                @test read(joinpath(inst_dest, "SKILL.md"), String) == read(joinpath(repo_root, "skills", "friedman-cli", "SKILL.md"), String)
                inst2 = _c99_run_cmd(frdc_exe, String["skill", "install", "--target", skill_target]; env_pairs = base_env)
                inst2_env = assert_envelope_v2(inst2.stdout)
                @test inst2.exit_code == 3 && String(inst2_env["error"]["code"]) == "data/already-exists" && inst2_env["error"]["retryable"] === false && inst2_env["error"]["fixable_by_args"] === true && String(inst2_env["error"]["suggested_patch"][1]["path"]) == "/params/force"
                inst3 = _c99_run_cmd(frdc_exe, String["skill", "install", "--target", skill_target, "--force"]; env_pairs = base_env)
                @test inst3.exit_code == 0 && Int(assert_envelope_v2(inst3.stdout)["tables"][1]["columns"]["files_written"][1]) == 5
                inst_sf = _c99_run_cmd(frdc_exe, String["skill", "install", "--force", "-x"]; env_pairs = base_env)
                @test inst_sf.exit_code == 2 && String(assert_envelope_v2(inst_sf.stdout)["error"]["code"]) == "usage/short-flag-unsupported"
                confined_root, outside_dir = joinpath(dir, "skill_confined"), joinpath(dir, "skill_outside")
                mkpath(confined_root); mkpath(outside_dir)
                conf_env = vcat(base_env, Pair{String,String}["FRDC_DATA_ROOT" => confined_root])
                inst_esc = _c99_run_cmd(frdc_exe, String["skill", "install", "--target", outside_dir]; env_pairs = conf_env)
                @test inst_esc.exit_code == 2 && String(assert_envelope_v2(inst_esc.stdout)["error"]["code"]) == "usage/path-denied"
                if !Sys.iswindows()
                    symlink(outside_dir, joinpath(confined_root, "friedman-cli"))
                    inst_sym = _c99_run_cmd(frdc_exe, String["skill", "install", "--target", confined_root]; env_pairs = conf_env)
                    @test inst_sym.exit_code == 2 && String(assert_envelope_v2(inst_sym.stdout)["error"]["code"]) == "usage/path-denied" && !isfile(joinpath(outside_dir, "SKILL.md"))
                end
            end

            @testset "5. End-to-end C99 frdc -> live Julia serve_daemon over FRDIPC v2 socket" begin
                sock_path, extra_dir = _c99_short_socket(dir, "c99")
                !Sys.iswindows() && @test ncodeunits(sock_path) <= 90
                daemon_task = Threads.@spawn Friedman.serve_daemon(; socket = sock_path, idle_seconds = 0, soft_rss_mb = 32768, hard_rss_mb = 65536)
                stopped = false
                try
                    @test _c99_wait_daemon_ready(sock_path)["ok"] === true
                    ipc_env = Pair{String,String}["FRDC_SOCKET" => sock_path, "FRDC_DAEMON" => "1", "FRDC_NO_AUTOSTART" => "1"]
                    cli_res = _c99_run_cmd(frdc_exe, String["data", "example", "--dataset", "denmark"]; env_pairs = ipc_env)
                    cli_env = assert_envelope_v2(cli_res.stdout)
                    @test cli_res.termsignal == 0 && cli_res.exit_code == 0 && cli_env["status"] == "ok" && cli_env["op"] == "data.example" && Int(cli_env["tables"][1]["nrows_total"]) == 55
                    # BUG-A8: Structured multi-table daemon.status parity (C99 & Julia)
                    st_c99 = _c99_run_cmd(frdc_exe, String["daemon", "status", "--socket", sock_path]; env_pairs = ipc_env)
                    st_c99_env = assert_envelope_v2(st_c99.stdout)
                    st_jl_rc, st_jl_out = Friedman.dispatch(String["daemon", "status", "--socket", sock_path])
                    st_jl_env = assert_envelope_v2(st_jl_out)
                    @test st_c99.exit_code == 0 && st_jl_rc == 0
                    @test String[String(t["name"]) for t in st_c99_env["tables"]] == String["summary", "scheduler", "cache", "compute_dedup"]
                    @test String[String(t["name"]) for t in st_jl_env["tables"]] == String["summary", "scheduler", "cache", "compute_dedup"]
                    for env_st in (st_c99_env, st_jl_env)
                        skv = Dict{String,Any}(String(k) => v for (k, v) in zip(env_st["tables"][1]["columns"]["key"], env_st["tables"][1]["columns"]["value"]))
                        @test skv["running"] === true && Int(skv["pid"]) == getpid()
                        @test !occursin("Dict(", JSON3.write(env_st["tables"])) && !occursin("Vector{Any}(", JSON3.write(env_st["tables"]))
                        @test "active_compute" in String[String(m) for m in env_st["tables"][2]["columns"]["metric"]]
                    end
                    mcp_compute_in = JSON3.write(Dict{String,Any}("jsonrpc" => "2.0", "id" => 42, "method" => "tools/call", "params" => Dict{String,Any}("name" => "frdc_data", "arguments" => Dict{String,Any}("op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark"))))) * "\n"
                    mcp_res = _c99_run_cmd(frdc_exe, String["serve", "--mcp", "--mode", "all"]; env_pairs = ipc_env, stdin_str = mcp_compute_in)
                    mcp_lines = filter(!isempty, String[strip(l) for l in split(mcp_res.stdout, '\n')])
                    @test mcp_res.termsignal == 0 && mcp_res.exit_code == 0 && length(mcp_lines) == 1
                    mcp_resp = JSON3.read(mcp_lines[1])
                    mcp_env = assert_envelope_v2(String(mcp_resp["result"]["content"][1]["text"]))
                    @test mcp_resp["id"] == 42 && mcp_resp["result"]["isError"] === false && mcp_env["status"] == "ok" && Int(mcp_env["tables"][1]["nrows_total"]) == 55
                    stop_resp = Friedman.daemon_stop(sock_path)
                    @test stop_resp["ok"] === true && stop_resp["stopping"] === true
                    wait(daemon_task); stopped = true
                    !Sys.iswindows() && @test !ispath(sock_path)
                finally
                    if !stopped
                        try Friedman.daemon_stop(sock_path) catch; end
                        try wait(daemon_task) catch; end
                    end
                    extra_dir !== nothing && isdir(extra_dir) && rm(extra_dir; recursive = true, force = true)
                end
            end

            @testset "6. One-ABI byte parity (C99 CLI == C99 MCP == Julia), DB size & honest latency (#422)" begin
                try
                    @test isfile(search_db)
                    @test filesize(search_db) <= 1_572_864
                    p_env = vcat(base_env, Pair{String,String}["FRDC_SEARCH_DB" => search_db])
                    for (q, pillars) in (("bvar", nothing), ("did", nothing), ("output gap", nothing), ("hank", "structural"))
                        c_args = pillars === nothing ? String["schema", "--search", q] : String["schema", "--search", q, "--pillars", pillars]
                        m_args = pillars === nothing ? String["serve", "--mcp", "--mode", "all"] : String["serve", "--mcp", "--mode", "all", "--pillars", pillars]
                        rc_c = _c99_run_cmd(frdc_exe, c_args; env_pairs = p_env)
                        @test rc_c.termsignal == 0 && rc_c.exit_code == 0
                        rc_m = _c99_run_cmd(frdc_exe, m_args; env_pairs = p_env, stdin_str = _c99_mcp_stdin_payload(q))
                        mlines = filter(!isempty, String[strip(l) for l in split(rc_m.stdout, '\n')])
                        @test rc_m.exit_code == 0 && length(mlines) == 3
                        mcp_text = String(JSON3.read(mlines[3])["result"]["content"][1]["text"])
                        @test strip(rc_c.stdout) == strip(mcp_text)
                        jl_mask = pillars === nothing ? Friedman.PILLAR_ALL_MASK : Friedman.parse_pillar_mask(pillars)
                        jl_res = Friedman.sqlite_search_query(q; pillar_mask = UInt32(jl_mask), limit = 15, db_path = search_db)
                        cj = JSON3.read(rc_c.stdout)
                        @test Int(cj["count"]) == Int(jl_res["count"]) && _c99_search_sig(cj) == _c99_search_sig(jl_res)
                    end

                    # Honest latency: warm up then measure in-process p95 (< 2 ms) & cold-process p95 (< 10 ms POSIX / < 35 ms Windows / < 50 ms ASan) in separate loops
                    bench_qs = ("bvar", "did", "output gap", "ramsey reset", "fe")
                    for _ in 1:3
                        Friedman.sqlite_search_query("bvar"; db_path = search_db)
                    end
                    inproc_ms = Float64[]
                    for i in 1:20
                        q = bench_qs[mod1(i, length(bench_qs))]
                        t0 = time_ns()
                        Friedman.sqlite_search_query(q; db_path = search_db)
                        push!(inproc_ms, Float64(time_ns() - t0) / 1.0e6)
                    end
                    for _ in 1:3
                        _c99_run_cmd(frdc_exe, String["schema", "--search", "bvar"]; env_pairs = p_env)
                    end
                    cold_ms = Float64[]
                    for i in 1:20
                        q = bench_qs[mod1(i, length(bench_qs))]
                        r = _c99_run_cmd(frdc_exe, String["schema", "--search", q]; env_pairs = p_env)
                        @test r.exit_code == 0
                        push!(cold_ms, r.elapsed_ms)
                    end
                    in_p95, cold_p95 = _c99_p95(inproc_ms), _c99_p95(cold_ms)
                    is_asan = occursin("/san/", replace(frdc_exe, '\\' => '/')) || occursin("asan", lowercase(frdc_exe))
                    cold_cap = is_asan ? 50.0 : (Sys.iswindows() ? 35.0 : 10.0)
                    println("[search_latency] inproc_p95=$(round(in_p95; digits=3))ms cold_p95=$(round(cold_p95; digits=3))ms cap=$(cold_cap)ms db_bytes=$(filesize(search_db))")
                    @test in_p95 < 2.0
                    @test cold_p95 < cold_cap
                finally
                    # Release cached read-only sqlite3* handles so Windows mktempdir() cleanup never hits EBUSY
                    lock(Friedman._SQLITE_LIB_HANDLES) do cache
                        for h in values(cache)
                            h == C_NULL && continue
                            fn = Base.Libc.Libdl.dlsym(h, :frdc_search_reset_cache; throw_error = false)
                            (fn !== nothing && fn != C_NULL) && ccall(fn, Cvoid, ())
                        end
                    end
                end
            end

            @testset "7. C99-vs-Julia --help / --version parity & MCP --pillars schema enforcement (#415)" begin
                # Top-level --help parity (JSON + text)
                ch_j = _c99_run_cmd(frdc_exe, String["--help"]; env_pairs = base_env)
                jh_ec, jh_out = Friedman.dispatch(String["--help"])
                @test ch_j.exit_code == 0 && jh_ec == 0
                c_top, j_top = JSON3.read(ch_j.stdout), JSON3.read(jh_out)
                @test Int(c_top["total_ops"]) == Int(j_top["total_ops"]) == length(Friedman.list_ops())
                @test String[String(x) for x in c_top["commands"]] == String[String(x) for x in j_top["commands"]]
                @test String[String(x) for x in c_top["global_flags"]] == String[String(x) for x in j_top["global_flags"]]
                @test String[String(p["name"]) for p in c_top["pillars"]] == String[String(p["name"]) for p in j_top["pillars"]]
                ch_t = _c99_run_cmd(frdc_exe, String["--format", "text", "--help"]; env_pairs = base_env)
                jt_ec, jt_out = Friedman.dispatch(String["--format", "text", "--help"])
                @test ch_t.exit_code == 0 && jt_ec == 0 && !isempty(strip(ch_t.stdout)) && rstrip(first(split(ch_t.stdout, '\n')), '\r') == rstrip(first(split(jt_out, '\n')), '\r')
                # <prefix> --help parity
                cp_r = _c99_run_cmd(frdc_exe, String["estimate", "multivariate", "--help"]; env_pairs = base_env)
                jp_ec, jp_out = Friedman.dispatch(String["estimate", "multivariate", "--help"])
                @test cp_r.exit_code == 0 && jp_ec == 0
                cp_j, jp_j = JSON3.read(cp_r.stdout), JSON3.read(jp_out)
                @test String(cp_j["prefix"]) == String(jp_j["prefix"]) == "estimate.multivariate"
                @test Int(cp_j["count"]) == Int(jp_j["count"])
                @test String[String(o["op"]) for o in cp_j["operations"]] == String[String(o["op"]) for o in jp_j["operations"]]
                # <unknown> --help and --bogus --help -> exit 2 in both C99 and Julia
                for bad_args in (String["definitelynotacommand", "--help"], String["--bogus", "--help"])
                    c_bad = _c99_run_cmd(frdc_exe, bad_args; env_pairs = base_env)
                    j_ec, _ = Friedman.dispatch(bad_args)
                    @test c_bad.exit_code == 2 && j_ec == 2
                end
                # #451: --data -> --handle alias parity on data/io ops with --help
                for alias_args in (String["data", "describe", "--data", ":fred_md", "--help"], String["io", "leontief", "--data", ":wiot", "--help"])
                    c_al = _c99_run_cmd(frdc_exe, alias_args; env_pairs = base_env)
                    j_al_ec, _ = Friedman.dispatch(alias_args)
                    @test c_al.termsignal == 0 && c_al.exit_code == 0 && j_al_ec == 0
                end
                # --version text parity
                cv_t = _c99_run_cmd(frdc_exe, String["--format", "text", "--version"]; env_pairs = base_env)
                jv_ec, jv_out = Friedman.dispatch(String["--format", "text", "--version"])
                @test cv_t.exit_code == 0 && jv_ec == 0 && strip(cv_t.stdout) == strip(jv_out)
                # MCP --pillars enforcement on frdc://schema/{op_id}
                pil_stdin = join(String[
                    JSON3.write(Dict("jsonrpc" => "2.0", "id" => 1, "method" => "resources/read", "params" => Dict("uri" => "frdc://schema/structural.preset"))),
                    JSON3.write(Dict("jsonrpc" => "2.0", "id" => 2, "method" => "resources/read", "params" => Dict("uri" => "frdc://schema/io.leontief"))),
                ], "\n") * "\n"
                pm_r = _c99_run_cmd(frdc_exe, String["serve", "--mcp", "--pillars", "structural"]; env_pairs = base_env, stdin_str = pil_stdin)
                plines = filter(!isempty, String[strip(l) for l in split(pm_r.stdout, '\n')])
                @test pm_r.exit_code == 0 && length(plines) == 2
                p_ok, p_den = JSON3.read(plines[1]), JSON3.read(plines[2])
                @test haskey(p_ok, :result) && JSON3.read(String(p_ok["result"]["contents"][1]["text"]))["op"] == "structural.preset"
                @test haskey(p_den, :error) && Int(p_den["error"]["code"]) == -32602
            end

            @testset "8. v2.1.1 UX-01..09 & Optional Tier-3 OKF Search (#420)" begin
                # UX-03 & UX-08: bare incomplete prefix exits 2 without spawning Overwatch; schema_ref populated
                nosock, extra_ns = _c99_short_socket(dir, "ux03")
                try
                    ns_env = Pair{String,String}["FRDC_SOCKET" => nosock, "FRDC_DAEMON" => "1", "FRDC_NO_AUTOSTART" => "0"]
                    p_res = _c99_run_cmd(frdc_exe, String["estimate"]; env_pairs = ns_env)
                    p_env = assert_envelope_v2(p_res.stdout)
                    @test p_res.termsignal == 0 && p_res.exit_code == 2
                    @test String(p_env["error"]["code"]) == "usage/unknown-command"
                    @test startswith(String(p_env["error"]["schema_ref"]), "frdc://")
                    !Sys.iswindows() && @test !ispath(nosock)
                finally
                    extra_ns !== nothing && isdir(extra_ns) && rm(extra_ns; recursive = true, force = true)
                end

                # UX-06 & UX-08: -h fix_hint, root text help enum choices, error schema_ref
                h_res = _c99_run_cmd(frdc_exe, String["-h"]; env_pairs = base_env)
                h_env = assert_envelope_v2(h_res.stdout)
                @test h_res.exit_code == 2 && occursin("--help --out-format text", String(h_env["error"]["fix_hint"]))
                @test startswith(String(h_env["error"]["schema_ref"]), "frdc://")
                rh_txt = _c99_run_cmd(frdc_exe, String["--out-format", "text", "--help"]; env_pairs = base_env)
                @test rh_txt.exit_code == 0 && occursin("{json|ndjson|csv|text|latex|html}", rh_txt.stdout)

                # UX-09: unscoped MCP --mode flat fails eagerly at startup with usage/mcp-flat-cap (exit 2)
                flat_r = _c99_run_cmd(frdc_exe, String["serve", "--mcp", "--mode", "flat"]; env_pairs = base_env, stdin_str = "")
                flat_env = assert_envelope_v2(flat_r.stdout)
                @test flat_r.termsignal == 0 && flat_r.exit_code == 2 && String(flat_env["error"]["code"]) == "usage/mcp-flat-cap"

                # UX-07: C99 schema --out-format text fastpath (< 50 ms)
                st_sch = _c99_run_cmd(frdc_exe, String["schema", "--op", "estimate.multivariate.var", "--out-format", "text"]; env_pairs = base_env)
                @test st_sch.termsignal == 0 && st_sch.exit_code == 0 && st_sch.elapsed_ms < 50.0
                @test occursin("estimate.multivariate.var", st_sch.stdout) && !occursin("# result", st_sch.stdout)

                # UX-04: stale unheld .lock pruning skips recently created / locked files safely
                lock_dir = joinpath(dir, "ux04_locks")
                mkpath(lock_dir)
                stale_lf = joinpath(lock_dir, "stale.lock")
                write(stale_lf, "")
                sleep(0.05)
                @test Friedman._prune_stale_lockfiles!(lock_dir; max_age_s = 0.01, force = true) >= 1
                @test !isfile(stale_lf)
                held_lf = joinpath(lock_dir, "held.lock")
                write(held_lf, "")
                if !Sys.iswindows()
                    io_h = open(held_lf, "r+")
                    try
                        @test ccall(:flock, Cint, (Cint, Cint), Base.fd(io_h), Cint(2 | 4)) == 0
                        @test Friedman._prune_stale_lockfiles!(lock_dir; max_age_s = 0.0, force = true) == 0
                        @test isfile(held_lf)
                    finally
                        try ccall(:flock, Cint, (Cint, Cint), Base.fd(io_h), Cint(8)) catch; end
                        close(io_h)
                    end
                end

                # UX-01 & UX-02: detached idempotent daemon start, standalone hijack refusal, C99 text status (< 50 ms)
                dsock, extra_ds = _c99_short_socket(dir, "ux01")
                ds_state = joinpath(dir, "ux01_state")
                mkpath(ds_state)
                ds_env = Pair{String,String}[
                    "FRDC_SOCKET" => dsock, "FRDC_STATE_DIR" => ds_state,
                    "FRDC_JULIA" => Base.julia_cmd().exec[1], "FRDC_IDLE_SECONDS" => "120",
                    "FRDC_DAEMON" => "1", "FRDC_NO_AUTOSTART" => "0", "OPENBLAS_NUM_THREADS" => "1",
                ]
                try
                    t_start = time_ns()
                    d1 = _c99_run_cmd(frdc_exe, String["daemon", "start", "--socket", dsock]; env_pairs = ds_env)
                    dt_s = Float64(time_ns() - t_start) / 1.0e9
                    d1_env = assert_envelope_v2(d1.stdout)
                    @test d1.termsignal == 0 && d1.exit_code == 0 && d1_env["status"] == "ok" && dt_s < 30.0
                    d1_kv = Dict{String,Any}(String(k) => v for (k, v) in zip(d1_env["tables"][1]["columns"]["key"], d1_env["tables"][1]["columns"]["value"]))
                    @test d1_kv["overwatch"] === true && Int(d1_kv["pid"]) > 0
                    pid1 = Int(d1_kv["pid"])

                    # Idempotent 2nd daemon start preserves PID and sets already_running = true
                    d2 = _c99_run_cmd(frdc_exe, String["daemon", "start", "--socket", dsock]; env_pairs = ds_env)
                    d2_env = assert_envelope_v2(d2.stdout)
                    d2_kv = Dict{String,Any}(String(k) => v for (k, v) in zip(d2_env["tables"][1]["columns"]["key"], d2_env["tables"][1]["columns"]["value"]))
                    @test d2.exit_code == 0 && Int(d2_kv["pid"]) == pid1 && d2_kv["already_running"] === true

                    # Standalone Julia serve_daemon refuses to hijack live Overwatch socket
                    err_hijack = try
                        Friedman.serve_daemon(; socket = dsock, idle_seconds = 5, soft_rss_mb = 32768, hard_rss_mb = 65536)
                        nothing
                    catch ex
                        ex
                    end
                    @test err_hijack isa Friedman.FrdcError && err_hijack.code == "env/daemon-already-running" && err_hijack.exit_code == 6

                    # UX-02: C99 --out-format text daemon status fastpath (< 50 ms, human-readable text)
                    dst = _c99_run_cmd(frdc_exe, String["daemon", "status", "--socket", dsock, "--out-format", "text"]; env_pairs = ds_env)
                    @test dst.termsignal == 0 && dst.exit_code == 0 && dst.elapsed_ms < 50.0
                    @test occursin("running", lowercase(dst.stdout)) && !occursin("# result", dst.stdout)
                finally
                    _c99_run_cmd(frdc_exe, String["daemon", "stop", "--socket", dsock]; env_pairs = ds_env)
                    extra_ds !== nothing && isdir(extra_ds) && rm(extra_ds; recursive = true, force = true)
                end

                # #420: optional Tier-3 OKF v0.3 ingestion -> schema --search --okf, --concept & MCP frdc://okf/{id}
                okf_dir = joinpath(dir, "okf_tmp")
                mkpath(joinpath(okf_dir, "timeseries"))
                mkpath(joinpath(okf_dir, "multivariate"))
                write(joinpath(okf_dir, "timeseries", "okf-demo-alpha.md"),
                    "---\ntype: Feature\ntitle: \"OKF Demo Alpha\"\ndescription: \"Synthetic alpha card for zqxokfalpha testing.\"\nresource: \"https://example.invalid/alpha\"\ntags: [zqxokfalpha, arima]\nstatus: stable\n---\n\nAlpha card referencing `estimate.timeseries.arima`.\n")
                write(joinpath(okf_dir, "multivariate", "okf-demo-beta.md"),
                    "---\ntype: Feature\ntitle: \"OKF Demo Beta\"\ndescription: \"Synthetic beta card for zqxokfbeta testing.\"\nresource: \"https://example.invalid/beta\"\ntags: [zqxokfbeta, var]\nstatus: stable\n---\n\nBeta card referencing `estimate.multivariate.var`.\n")
                okf_db = joinpath(dir, "okf_search.sqlite")
                gen_okf = run(pipeline(ignorestatus(
                    `$(Base.julia_cmd().exec[1]) --startup-file=no --project=$(repo_root) $(joinpath(repo_root, "tools", "gen_search_db.jl")) --output $(okf_db) --okf-dir $(okf_dir)`
                ); stdin = devnull, stdout = IOBuffer(), stderr = IOBuffer()))
                @test gen_okf.exitcode == 0 && isfile(okf_db)
                okf_env = vcat(base_env, Pair{String,String}["FRDC_SEARCH_DB" => okf_db])
                try
                    sr_okf = _c99_run_cmd(frdc_exe, String["schema", "--search", "zqxokfalpha", "--okf"]; env_pairs = okf_env)
                    @test sr_okf.exit_code == 0
                    sr_j = JSON3.read(sr_okf.stdout)
                    @test haskey(sr_j, :okf_matches) && any(m -> String(m["okf_id"]) == "timeseries/okf-demo-alpha", sr_j["okf_matches"])

                    cc_okf = _c99_run_cmd(frdc_exe, String["schema", "--concept", "timeseries/okf-demo-alpha"]; env_pairs = okf_env)
                    @test cc_okf.exit_code == 0 && occursin("OKF Demo Alpha", cc_okf.stdout)

                    okf_mcp_in = join(String[
                        JSON3.write(Dict("jsonrpc" => "2.0", "id" => 1, "method" => "resources/templates/list")),
                        JSON3.write(Dict("jsonrpc" => "2.0", "id" => 2, "method" => "resources/read", "params" => Dict("uri" => "frdc://okf/timeseries/okf-demo-alpha"))),
                    ], "\n") * "\n"
                    om_r = _c99_run_cmd(frdc_exe, String["serve", "--mcp", "--mode", "all"]; env_pairs = okf_env, stdin_str = okf_mcp_in)
                    olines = filter(!isempty, String[strip(l) for l in split(om_r.stdout, '\n')])
                    @test om_r.exit_code == 0 && length(olines) == 2
                    tpls_okf = JSON3.read(olines[1])["result"]["resourceTemplates"]
                    @test any(t -> String(t["uriTemplate"]) == "frdc://okf/{concept_id}", tpls_okf)
                    okf_c = JSON3.read(olines[2])["result"]["contents"][1]
                    @test String(okf_c["mimeType"]) == "text/markdown" && occursin("estimate.timeseries.arima", String(okf_c["text"]))
                finally
                    lock(Friedman._SQLITE_LIB_HANDLES) do cache
                        for h in values(cache)
                            h == C_NULL && continue
                            fn = Base.Libc.Libdl.dlsym(h, :frdc_search_reset_cache; throw_error = false)
                            (fn !== nothing && fn != C_NULL) && ccall(fn, Cvoid, ())
                        end
                    end
                end
            end
        end
    end
end
