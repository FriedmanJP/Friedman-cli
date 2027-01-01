# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Cross-platform standalone release builder for Friedman-cli (frdc) v2.1.2.
#
# Supported release targets:
#   - Linux x86_64 (.tar.gz via GitHub Releases)
#   - Linux ARM64 (.tar.gz via GitHub Releases)
#   - Windows x86_64 & ARM64 (Microsoft Store MSIX via packaging/msix/pack_msix.ps1)
#
# Produces build/frdc/ with:
#   - bin/frdc(.exe): pure C99 thin wrapper (fast-path CLI, SQLite+FTS5, MCP proxy, daemon IPC)
#   - bin/frdc-engine(.exe): PackageCompiler standalone app with frdc_driver.c
#   - lib/libfrdc_sqlite.{so,dylib,dll}: shared SQLite+FTS5 builder library
#   - lib/julia/sys.{so,dll,dylib}: compressed sysimage
#   - share/frdc/{cli_cache.bin,frdc_search.sqlite,build_info.json}: deterministic catalogs & build stamp
#   - share/mems/{data,assets}: relocated MacroEconometricModels datasets, tables, D3.js & fonts
#   - LICENSE, SOURCE_OFFER.txt, share/licenses/*: GPL-3.0-only SBOM & notices
#
# Also stages flat release attachments in build/ and executes a relocated
# EMPTY_DEPOT offline smoke test verifying search, alias self-healing, bundled
# datasets, references.toml citations, and .svg/.png/.pdf/.html plotting.

using Pkg
using TOML

const _PROJECT_DIR = @__DIR__
const _BUILD_DIR = joinpath(_PROJECT_DIR, "build")
const _BUILD_PROJECT_DIR = joinpath(_PROJECT_DIR, "build_env")
const _APP_DIR = joinpath(_BUILD_DIR, "frdc")
const _C_DRIVER_PROGRAM = joinpath(_PROJECT_DIR, "packaging", "c_driver", "frdc_driver.c")
const _PACK_GEN_SCRIPT = joinpath(_PROJECT_DIR, "tools", "gen_fastpath_pack.jl")
const _SEARCH_DB_GEN_SCRIPT = joinpath(_PROJECT_DIR, "tools", "gen_search_db.jl")
const _WRAPPER_BUILD_SCRIPT = joinpath(_PROJECT_DIR, "tools", "build_thin_wrapper.jl")
const _LIC_BUNDLE_SCRIPT = joinpath(_PROJECT_DIR, "tools", "gen_license_bundle.jl")
const _PRECOMPILE_SCRIPT = joinpath(_PROJECT_DIR, "tools", "precompile_app.jl")
const _FFTW_UUID = Base.UUID("7a1cc6ca-52ef-59f5-83cd-3a7055c09341")

const _EXPECTED_DATASETS = (
    "bea_io.toml", "ddcg.toml", "denmark.toml", "frb_daily.toml", "fred_md.toml",
    "fred_qd.toml", "gnp_hamilton.toml", "grunfeld.toml", "head_start_rd.toml",
    "mp_shocks.toml", "mpdta.toml", "mroz.toml", "nile.toml", "nls_wages.toml",
    "pwt.toml", "stackloss.toml", "us_counties.toml", "us_nsa.toml",
    "wiod_mrio.toml", "wiot.toml", "critical_values.toml", "references.toml",
)

const _FORBIDDEN_MANIFEST_EXACT = Set{String}([
    "ipopt", "ipopt_jll", "mumps", "mumps_seq_jll", "spral", "spral_jll",
    "metis", "metis_jll", "asl", "asl_jll", "hsl", "hsl_jll",
    "pathsolver", "pathsolver_jll", "path_jll", "linear" * "solve",
])

const _FORBIDDEN_MANIFEST_SUBSTRINGS = ("ipopt", "mumps", "spral", "metis", "pathsolver")

const _FORBIDDEN_ARTIFACT_TOKENS = (
    "libmkl", "mkl_", "libiomp", "intelopenmp", "libtbb", "onetbb",
    "ipopt", "mumps", "spral", "metis", "libasl", "asl_", "libhsl", "hsl_",
    "pathsolver", "libpath",
)

for req_file in (_C_DRIVER_PROGRAM, _PACK_GEN_SCRIPT, _SEARCH_DB_GEN_SCRIPT, _WRAPPER_BUILD_SCRIPT, _LIC_BUNDLE_SCRIPT, _PRECOMPILE_SCRIPT)
    isfile(req_file) || error("Missing required build file: $(req_file)")
end

function _parse_cmd_env(cmd::Cmd)::Dict{String,String}
    out = Dict{String,String}()
    cmd.env === nothing && return out
    for entry in cmd.env
        idx = findfirst('=', entry)
        idx === nothing && continue
        out[entry[1:(idx - 1)]] = entry[(idx + 1):end]
    end
    return out
end

function _resolve_mems_pkgdir(manifest_path::String)::String
    found = Base.find_package("MacroEconometricModels")
    if found !== nothing && isfile(found)
        root = normpath(joinpath(dirname(found), ".."))
        isdir(joinpath(root, "data")) && return root
    end
    manifest = TOML.parsefile(manifest_path)
    deps = get(manifest, "deps", Dict{String,Any}())
    entries = get(deps, "MacroEconometricModels", Any[])
    for entry in entries
        tree_sha = get(entry, "git-tree-sha1", nothing)
        uuid_str = get(entry, "uuid", nothing)
        (tree_sha === nothing || uuid_str === nothing) && continue
        slug = Base.version_slug(Base.UUID(String(uuid_str)), Base.SHA1(String(tree_sha)))
        for depot in DEPOT_PATH
            cand = joinpath(depot, "packages", "MacroEconometricModels", slug)
            isdir(joinpath(cand, "data")) && return cand
        end
    end
    error("Could not locate installed MacroEconometricModels package directory")
end

function _check_manifest_denylist(manifest_path::String)::Nothing
    isfile(manifest_path) || error("Missing resolved manifest: $(manifest_path)")
    deps = get(TOML.parsefile(manifest_path), "deps", Dict{String,Any}())
    for pkg_name in keys(deps)
        lp = lowercase(String(pkg_name))
        if (lp in _FORBIDDEN_MANIFEST_EXACT) || any(tok -> occursin(tok, lp), _FORBIDDEN_MANIFEST_SUBSTRINGS)
            error("Forbidden GPL-incompatible dependency found in $(manifest_path): $(pkg_name)")
        end
    end
    return nothing
end

function _check_bundled_artifacts_denylist(app_dir::String)::Int
    art_dir = joinpath(app_dir, "share", "julia", "artifacts")
    n_art = isdir(art_dir) ? count(p -> isdir(joinpath(art_dir, p)), readdir(art_dir)) : 0
    for scan_dir in (art_dir, joinpath(app_dir, "lib"))
        isdir(scan_dir) || continue
        for (root, _, files) in walkdir(scan_dir)
            for fn in files
                lf = lowercase(fn)
                if any(tok -> occursin(tok, lf), _FORBIDDEN_ARTIFACT_TOKENS)
                    error("Forbidden GPL-incompatible binary artifact bundled: $(joinpath(root, fn))")
                end
            end
        end
    end
    return n_art
end

function _stage_mems_resources(mems_root::String, app_dir::String)::Nothing
    src_data = joinpath(mems_root, "data")
    src_assets = joinpath(mems_root, "src", "plotting", "assets")
    isdir(src_data) || error("Missing MacroEconometricModels data directory: $(src_data)")
    isdir(src_assets) || error("Missing MacroEconometricModels plotting assets directory: $(src_assets)")

    dst_data = joinpath(app_dir, "share", "mems", "data")
    dst_assets = joinpath(app_dir, "share", "mems", "assets")
    rm(dst_data; force = true, recursive = true)
    rm(dst_assets; force = true, recursive = true)
    mkpath(dirname(dst_data))
    cp(src_data, dst_data; force = true)
    cp(src_assets, dst_assets; force = true)

    for fn in _EXPECTED_DATASETS
        p = joinpath(dst_data, fn)
        (isfile(p) && filesize(p) > 0) || error("Missing staged MacroEconometricModels data file: $(p)")
    end
    for rel in ("d3.v7.min.js", joinpath("fonts", "DejaVuSans.ttf"), joinpath("fonts", "DejaVuSans-Bold.ttf"))
        p = joinpath(dst_assets, rel)
        (isfile(p) && filesize(p) > 0) || error("Missing staged MacroEconometricModels asset file: $(p)")
    end
    println("Staged MacroEconometricModels data ($(length(_EXPECTED_DATASETS)) verified files) and plotting assets.")
    return nothing
end

function _json_escape_str(s::AbstractString)::String
    io = IOBuffer()
    for ch in String(s)
        ch == '"' ? write(io, "\\\"") : ch == '\\' ? write(io, "\\\\") :
        ch == '\n' ? write(io, "\\n") : ch == '\r' ? write(io, "\\r") :
        ch == '\t' ? write(io, "\\t") : UInt32(ch) < 0x20 ?
            write(io, "\\u", lpad(string(UInt32(ch); base = 16), 4, '0')) : write(io, ch)
    end
    return String(take!(io))
end

function _resolve_cli_git_sha(repo_dir::String)::String
    try
        if ispath(joinpath(repo_dir, ".git"))
            s = strip(read(pipeline(`git -C $repo_dir rev-parse --short=12 HEAD`; stderr = devnull), String))
            (7 <= ncodeunits(s) <= 40 && occursin(r"^[0-9a-fA-F]+$", s)) && return lowercase(String(s))
        end
    catch
    end
    env_sha = strip(get(ENV, "FRDC_BUILD_GIT_SHA", ""))
    (isempty(env_sha) || lowercase(env_sha) == "unknown") && return "unknown"
    return occursin(r"^[0-9a-fA-F]+$", env_sha) ? lowercase(first(env_sha, min(12, ncodeunits(env_sha)))) : String(env_sha)
end

function _resolve_mems_manifest_info(manifest_path::String)::Tuple{String,String}
    mems_ver, tree_sha1 = "2.2.3", ""
    isfile(manifest_path) || return (mems_ver, tree_sha1)
    entries = get(get(TOML.parsefile(manifest_path), "deps", Dict{String,Any}()), "MacroEconometricModels", Any[])
    if entries isa AbstractVector && !isempty(entries) && entries[1] isa AbstractDict
        get(entries[1], "version", nothing) !== nothing && (mems_ver = string(entries[1]["version"]))
        get(entries[1], "git-tree-sha1", nothing) !== nothing && (tree_sha1 = lowercase(strip(string(entries[1]["git-tree-sha1"]))))
    end
    return (mems_ver, tree_sha1)
end

function _write_build_info_json(dest_path::String; cli_version::String, cli_git_sha::String, mems_version::String, mems_tree_sha1::String, julia_version::String, cpu_target::String)::Nothing
    mkpath(dirname(dest_path))
    pairs = (("cli_git_sha", cli_git_sha), ("cli_version", cli_version), ("cpu_target", cpu_target), ("julia_version", julia_version), ("mems_tree_sha1", mems_tree_sha1), ("mems_version", mems_version))
    open(dest_path, "w") do io
        println(io, "{")
        for (i, (k, v)) in enumerate(pairs)
            println(io, "  \"$(k)\": \"$(_json_escape_str(v))\"", i < length(pairs) ? "," : "")
        end
        println(io, "}")
    end
    return nothing
end

function _smoke_table_kv(env_obj::Dict{String,Any})::Dict{String,Any}
    out = Dict{String,Any}()
    tbls = get(env_obj, "tables", Any[])
    (tbls isa AbstractVector && !isempty(tbls) && tbls[1] isa Dict{String,Any}) || return out
    cols = get(tbls[1], "columns", Dict{String,Any}())
    ks, vs = get(cols, "key", Any[]), get(cols, "value", Any[])
    if cols isa Dict{String,Any} && ks isa AbstractVector && vs isa AbstractVector && length(ks) == length(vs)
        for (k, v) in zip(ks, vs); out[string(k)] = v; end
    end
    return out
end

function _run_captured(
    exe::String,
    args::Vector{String};
    env_pairs::Vector{Pair{String,Union{Nothing,String}}},
    stdin_str::Union{Nothing,String} = nothing,
)
    out_buf = IOBuffer()
    err_buf = IOBuffer()
    in_io = stdin_str === nothing ? devnull : IOBuffer(stdin_str)
    cmd = ignorestatus(`$exe $args`)
    t0 = time_ns()
    proc = withenv(env_pairs...) do
        run(pipeline(cmd; stdin = in_io, stdout = out_buf, stderr = err_buf))
    end
    elapsed_ms = (time_ns() - t0) / 1.0e6
    return (
        exit_code = proc.exitcode,
        stdout = String(take!(out_buf)),
        stderr = String(take!(err_buf)),
        elapsed_ms = elapsed_ms,
    )
end

const _JSON_ESC_MAP = Dict{UInt8,UInt8}(0x22 => 0x22, 0x5c => 0x5c, 0x2f => 0x2f, 0x62 => 0x08, 0x66 => 0x0c, 0x6e => 0x0a, 0x72 => 0x0d, 0x74 => 0x09)

function _json_skip_ws(b::Base.CodeUnits{UInt8,String}, i::Int)::Int
    while i <= length(b) && (b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0a || b[i] == 0x0d); i += 1; end
    return i
end

function _json_scan_digits(b::Base.CodeUnits{UInt8,String}, i::Int)::Int
    while i <= length(b) && 0x30 <= b[i] <= 0x39; i += 1; end
    return i
end

function _json_hex4(b::Base.CodeUnits{UInt8,String}, i::Int)::UInt32
    i + 3 <= length(b) || error("Truncated \\u escape in JSON at offset $(i)")
    s = String(b[i:(i + 3)])
    all(isxdigit, s) || error("Invalid hex in JSON \\u escape: $(s)")
    return parse(UInt32, s; base = 16)
end

function _json_parse_string(b::Base.CodeUnits{UInt8,String}, i::Int)::Tuple{String,Int}
    n = length(b); (i <= n && b[i] == 0x22) || error("Expected '\"' in JSON at offset $(i)")
    i += 1; io = IOBuffer()
    while i <= n
        c = b[i]
        c == 0x22 && return (String(take!(io)), i + 1)
        c < 0x20 && error("Unescaped control byte in JSON string at offset $(i)")
        if c == 0x5c
            i += 1; i <= n || error("Unterminated JSON string escape")
            esc = b[i]
            if haskey(_JSON_ESC_MAP, esc)
                write(io, _JSON_ESC_MAP[esc]); i += 1
            elseif esc == 0x75
                cp = _json_hex4(b, i + 1); i += 5
                if 0xd800 <= cp <= 0xdbff
                    (i + 5 <= n && b[i] == 0x5c && b[i + 1] == 0x75) || error("Missing JSON low surrogate")
                    lo = _json_hex4(b, i + 2); (0xdc00 <= lo <= 0xdfff) || error("Invalid JSON low surrogate")
                    cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00); i += 6
                elseif 0xdc00 <= cp <= 0xdfff
                    error("Unpaired JSON low surrogate")
                end
                write(io, Char(cp))
            else
                error("Invalid JSON escape byte at offset $(i)")
            end
        else
            write(io, c); i += 1
        end
    end
    error("Unterminated JSON string")
end

function _json_parse_number(b::Base.CodeUnits{UInt8,String}, i::Int)::Tuple{Any,Int}
    n = length(b); s0 = i
    (i <= n && b[i] == 0x2d) && (i += 1)
    (i <= n && 0x30 <= b[i] <= 0x39) || error("Invalid JSON number at offset $(s0)")
    i = b[i] == 0x30 ? i + 1 : _json_scan_digits(b, i)
    is_flt = (i <= n && b[i] == 0x2e)
    if is_flt
        i += 1; (i <= n && 0x30 <= b[i] <= 0x39) || error("Invalid JSON fraction")
        i = _json_scan_digits(b, i)
    end
    if i <= n && (b[i] == 0x65 || b[i] == 0x45)
        is_flt = true; i += 1
        (i <= n && (b[i] == 0x2b || b[i] == 0x2d)) && (i += 1)
        (i <= n && 0x30 <= b[i] <= 0x39) || error("Invalid JSON exponent")
        i = _json_scan_digits(b, i)
    end
    s = String(b[s0:(i - 1)])
    iv = is_flt ? nothing : tryparse(Int64, s)
    return (iv === nothing ? parse(Float64, s) : iv, i)
end

function _json_parse_value(b::Base.CodeUnits{UInt8,String}, i::Int)::Tuple{Any,Int}
    n = length(b); i = _json_skip_ws(b, i)
    i <= n || error("Unexpected end of JSON input")
    c = b[i]
    if c == 0x7b
        i = _json_skip_ws(b, i + 1); obj = Dict{String,Any}()
        (i <= n && b[i] == 0x7d) && return (obj, i + 1)
        while true
            k, i = _json_parse_string(b, _json_skip_ws(b, i)); i = _json_skip_ws(b, i)
            (i <= n && b[i] == 0x3a) || error("Expected ':' in JSON object")
            v, i = _json_parse_value(b, i + 1); obj[k] = v; i = _json_skip_ws(b, i)
            i <= n || error("Unterminated JSON object")
            b[i] == 0x7d && return (obj, i + 1)
            b[i] == 0x2c || error("Expected ',' or '}' in JSON object")
            i += 1
        end
    elseif c == 0x5b
        i = _json_skip_ws(b, i + 1); arr = Any[]
        (i <= n && b[i] == 0x5d) && return (arr, i + 1)
        while true
            v, i = _json_parse_value(b, i); push!(arr, v); i = _json_skip_ws(b, i)
            i <= n || error("Unterminated JSON array")
            b[i] == 0x5d && return (arr, i + 1)
            b[i] == 0x2c || error("Expected ',' or ']' in JSON array")
            i += 1
        end
    elseif c == 0x22
        return _json_parse_string(b, i)
    elseif c == 0x74 && i + 3 <= n && String(b[i:(i + 3)]) == "true"
        return (true, i + 4)
    elseif c == 0x66 && i + 4 <= n && String(b[i:(i + 4)]) == "false"
        return (false, i + 5)
    elseif c == 0x6e && i + 3 <= n && String(b[i:(i + 3)]) == "null"
        return (nothing, i + 4)
    elseif c == 0x2d || (0x30 <= c <= 0x39)
        return _json_parse_number(b, i)
    end
    error("Unexpected JSON token at offset $(i)")
end

function _parse_smoke_json(src::AbstractString)
    b = codeunits(String(src))
    val, next_i = _json_parse_value(b, 1)
    _json_skip_ws(b, next_i) > length(b) || error("Trailing content after JSON value")
    return val
end

function _verify_relocated_offline_smoke(
    app_dir::String,
    expected_version::String;
    expect_okf::Bool = false,
    expected_mems_version::String = "2.2.3",
)::Nothing
    println("Running relocated EMPTY_DEPOT offline smoke test...")
    exe_ext = Sys.iswindows() ? ".exe" : ""
    smoke_root = mktempdir(; prefix = "frdc_relocated_smoke_")
    try
        reloc_dir = joinpath(smoke_root, "bundle")
        empty_depot = joinpath(smoke_root, "empty_depot")
        objcache_dir = joinpath(smoke_root, "objcache")
        work_dir = joinpath(smoke_root, "work")
        mkpath(empty_depot)
        mkpath(work_dir)
        cp(app_dir, reloc_dir; follow_symlinks = false)

        frdc_exe = joinpath(reloc_dir, "bin", "frdc" * exe_ext)
        isfile(frdc_exe) || error("Relocated frdc binary missing: $(frdc_exe)")

        env_pairs = Pair{String,Union{Nothing,String}}[
            "JULIA_DEPOT_PATH" => empty_depot,
            "JULIA_LOAD_PATH" => nothing,
            "MEMS_DATA_DIR" => nothing,
            "MEMS_ASSETS_DIR" => nothing,
            "FRDC_CACHE_DIR" => objcache_dir,
            "FRDC_SEARCH_DB" => nothing,
            "FRDC_SQLITE_LIB" => nothing,
            "FRDC_NO_AUTOSTART" => "1",
            "FRDC_DAEMON" => "0",
        ]

        # 1. frdc --version (< 50 ms after warm-up)
        w0 = _run_captured(frdc_exe, ["--version"]; env_pairs = env_pairs)
        w0.exit_code == 0 || error("Smoke --version warm-up failed (rc=$(w0.exit_code)): $(w0.stderr)")
        ver_times = Float64[]
        ver_out = ""
        for _ in 1:3
            r = _run_captured(frdc_exe, ["--version"]; env_pairs = env_pairs)
            r.exit_code == 0 || error("Smoke --version failed (rc=$(r.exit_code)): $(r.stderr)")
            isempty(strip(r.stderr)) || error("Smoke --version emitted unexpected stderr: $(r.stderr)")
            push!(ver_times, r.elapsed_ms)
            ver_out = r.stdout
        end
        best_ver_ms = minimum(ver_times)
        occursin("\"status\":\"ok\"", ver_out) || error("Smoke --version missing ok status: $(ver_out)")
        occursin("\"cli_version\":\"$(expected_version)\"", ver_out) ||
            error("Smoke --version missing version $(expected_version): $(ver_out)")
        best_ver_ms < 50.0 || error("Smoke --version exceeded 50 ms budget: $(round(best_ver_ms; digits = 2)) ms")
        println("  [OK] frdc --version ($(round(best_ver_ms; digits = 2)) ms)")

        # 2. Tier-1/2 SQLite+FTS5 search & alias RFC 6902 self-healing
        for (q, must_op) in (("huggett", nothing), ("did", "estimate.regression.did"), ("lp", "estimate.multivariate.lp"))
            sr = _run_captured(frdc_exe, ["schema", "--search", q]; env_pairs = env_pairs)
            sr.exit_code == 0 || error("Smoke schema --search $(q) failed (rc=$(sr.exit_code)): $(sr.stderr)")
            occursin("\"depth\":\"search\"", sr.stdout) || error("Smoke schema missing search depth for $(q)")
            occursin("\"query\":\"$(q)\"", sr.stdout) || error("Smoke schema missing query $(q)")
            must_op === nothing || occursin(must_op, sr.stdout) || error("Smoke schema --search $(q) missing $(must_op)")
        end
        ar = _run_captured(frdc_exe, ["schema", "--op", "test.dm"]; env_pairs = env_pairs)
        ar.exit_code == 2 || error("Smoke schema --op test.dm expected rc=2, got $(ar.exit_code)")
        ar_json = _parse_smoke_json(ar.stdout)
        ar_err = ar_json isa Dict{String,Any} ? get(ar_json, "error", nothing) : nothing
        ar_patches = ar_err isa Dict{String,Any} ? get(ar_err, "suggested_patch", nothing) : nothing
        has_dm = ar_patches isa AbstractVector && any(p -> p isa Dict{String,Any} && get(p, "value", "") == "test.diebold-mariano", ar_patches)
        has_dm || error("Smoke schema --op test.dm missing test.diebold-mariano in suggested_patch: $(ar.stdout)")
        println("  [OK] SQLite+FTS5 search (huggett/did/lp) & alias self-heal (test.dm)")
        if expect_okf
            osr = _run_captured(frdc_exe, ["schema", "--search", "leontief ghosh", "--okf"]; env_pairs = env_pairs)
            osr.exit_code == 0 || error("Smoke schema --okf failed (rc=$(osr.exit_code)): $(osr.stderr)")
            occursin("\"io/classical\"", osr.stdout) || error("Smoke schema --okf missing io/classical: $(osr.stdout)")
            ocr = _run_captured(frdc_exe, ["schema", "--concept", "io/classical"]; env_pairs = env_pairs)
            ocr.exit_code == 0 || error("Smoke schema --concept io/classical failed (rc=$(ocr.exit_code)): $(ocr.stderr)")
            occursin("LeontiefModel", ocr.stdout) || error("Smoke schema --concept missing LeontiefModel: $(ocr.stdout)")
            println("  [OK] OKF v0.3 search & concept lookup (io/classical)")
        end

        # 3. frdc serve --mcp --mode all (initialize + tools/list = 18 tools)
        mcp_payload =
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"clientInfo\":{\"name\":\"smoke\",\"version\":\"1.0\"},\"capabilities\":{}}}\n" *
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n" *
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}\n"
        mr = _run_captured(frdc_exe, ["serve", "--mcp", "--mode", "all"]; env_pairs = env_pairs, stdin_str = mcp_payload)
        mr.exit_code == 0 || error("Smoke serve --mcp failed (rc=$(mr.exit_code)): $(mr.stderr)")
        mlines = filter(!isempty, String[strip(l) for l in split(mr.stdout, '\n')])
        length(mlines) == 2 || error("Smoke serve --mcp expected 2 response lines, got $(length(mlines))")
        occursin("\"protocolVersion\":\"2024-11-05\"", mlines[1]) || error("Smoke MCP initialize invalid: $(mlines[1])")
        tool_count = length(collect(eachmatch(r"\"inputSchema\"\s*:", mlines[2])))
        tool_count == 18 || error("Smoke MCP tools/list expected 18 tools, got $(tool_count)")
        println("  [OK] frdc serve --mcp --mode all (18 tools, $(round(mr.elapsed_ms; digits = 2)) ms)")

        # 4. data example --dataset denmark (relocated MEMS_DATA_DIR, strict empty stderr)
        d_path = joinpath(work_dir, "d.jld2")
        dr = _run_captured(
            frdc_exe,
            ["--log-level", "error", "data", "example", "--dataset", "denmark", "--save", d_path];
            env_pairs = env_pairs,
        )
        dr.exit_code == 0 || error("Smoke data example failed (rc=$(dr.exit_code)): $(dr.stderr)\n$(dr.stdout)")
        isempty(strip(dr.stderr)) || error("Smoke data example emitted non-empty stderr: $(dr.stderr)")
        (isfile(d_path) && filesize(d_path) > 0) || error("Smoke data example did not create $(d_path)")
        occursin("\"status\":\"ok\"", dr.stdout) || error("Smoke data example missing ok status")
        println("  [OK] data example --dataset denmark (empty stderr, $(filesize(d_path)) B)")

        # 5. estimate multivariate var
        v_path = joinpath(work_dir, "v.jld2")
        vr = _run_captured(
            frdc_exe,
            ["--log-level", "error", "estimate", "multivariate", "var", "--data", d_path, "--lags", "2", "--save", v_path];
            env_pairs = env_pairs,
        )
        vr.exit_code == 0 || error("Smoke estimate multivariate var failed (rc=$(vr.exit_code)): $(vr.stderr)\n$(vr.stdout)")
        (isfile(v_path) && filesize(v_path) > 0) || error("Smoke estimate var did not create $(v_path)")
        println("  [OK] estimate multivariate var --lags 2 ($(filesize(v_path)) B)")

        # 6. irf
        irf_path = joinpath(work_dir, "irf.jld2")
        ir = _run_captured(
            frdc_exe,
            ["--log-level", "error", "irf", "--handle", v_path, "--horizons", "8", "--save", irf_path];
            env_pairs = env_pairs,
        )
        ir.exit_code == 0 || error("Smoke irf failed (rc=$(ir.exit_code)): $(ir.stderr)\n$(ir.stdout)")
        (isfile(irf_path) && filesize(irf_path) > 0) || error("Smoke irf did not create $(irf_path)")
        println("  [OK] irf --horizons 8 ($(filesize(irf_path)) B)")

        # 7. Headless plot export across all 4 formats (.svg, .png, .pdf, .html) via MEMS_ASSETS_DIR
        for ext in ("svg", "png", "pdf", "html")
            out_file = joinpath(work_dir, "irf." * ext)
            pr = _run_captured(
                frdc_exe,
                ["--log-level", "error", "plot", "--handle", irf_path, "--out", out_file];
                env_pairs = env_pairs,
            )
            pr.exit_code == 0 || error("Smoke plot .$(ext) failed (rc=$(pr.exit_code)): $(pr.stderr)\n$(pr.stdout)")
            (isfile(out_file) && filesize(out_file) > 0) || error("Smoke plot .$(ext) produced empty/missing file: $(out_file)")
            raw_head = read(out_file, min(Int(filesize(out_file)), 4096))
            if ext == "png"
                (length(raw_head) >= 8 && raw_head[1:4] == UInt8[0x89, 0x50, 0x4e, 0x47]) ||
                    error("Smoke plot .png missing PNG magic header")
            elseif ext == "pdf"
                startswith(String(raw_head), "%PDF-") || error("Smoke plot .pdf missing %PDF- header")
            elseif ext == "svg"
                occursin("<svg", String(raw_head)) || error("Smoke plot .svg missing <svg element")
            elseif ext == "html"
                occursin("<html", lowercase(String(raw_head))) || occursin("<!doctype html", lowercase(String(raw_head))) ||
                    error("Smoke plot .html missing HTML document header")
            end
            println("  [OK] plot .$(ext) ($(filesize(out_file)) B)")
        end

        # 8. report refs --key johansen (relocated references.toml via MEMS_DATA_DIR)
        rr = _run_captured(
            frdc_exe,
            ["--log-level", "error", "report", "refs", "--key", "johansen"];
            env_pairs = env_pairs,
        )
        rr.exit_code == 0 || error("Smoke report refs --key johansen failed (rc=$(rr.exit_code)): $(rr.stderr)\n$(rr.stdout)")
        !isempty(strip(rr.stdout)) || error("Smoke report refs --key johansen produced empty output")
        rr_json = _parse_smoke_json(rr.stdout)
        rr_json isa Dict{String,Any} || error("Smoke report refs --key johansen did not emit a JSON object")
        get(rr_json, "status", nothing) == "ok" ||
            error("Smoke report refs --key johansen missing ok status: $(rr.stdout)")
        get(rr_json, "op", nothing) == "report.refs" ||
            error("Smoke report refs --key johansen unexpected op: $(get(rr_json, "op", nothing))")
        rr_reports = get(rr_json, "reports", nothing)
        rr_text = rr_reports isa Dict{String,Any} ? string(get(rr_reports, "text", "")) : ""
        !isempty(strip(rr_text)) || error("Smoke report refs --key johansen returned empty citation text")
        println("  [OK] report refs --key johansen ($(ncodeunits(rr_text)) B)")

        # 9. handle info & handle export-script provenance (#454)
        hi = _run_captured(frdc_exe, ["--log-level", "error", "handle", "info", "--handle", v_path]; env_pairs = env_pairs)
        hi.exit_code == 0 || error("Smoke handle info failed (rc=$(hi.exit_code)): $(hi.stderr)\n$(hi.stdout)")
        hi_json = _parse_smoke_json(hi.stdout)
        (hi_json isa Dict{String,Any} && get(hi_json, "status", nothing) == "ok") || error("Smoke handle info invalid envelope: $(hi.stdout)")
        hi_kv = _smoke_table_kv(hi_json)
        hi_pkg, hi_sha, hi_cli = string(get(hi_kv, "package_version", "unknown")), string(get(hi_kv, "cli_git_sha", "unknown")), string(get(hi_kv, "cli_version", "unknown"))
        (hi_pkg == expected_mems_version && lowercase(hi_pkg) != "unknown") || error("Smoke handle info package_version=$(repr(hi_pkg)) (expected $(expected_mems_version))")
        (!isempty(strip(hi_sha)) && lowercase(strip(hi_sha)) != "unknown") || error("Smoke handle info cli_git_sha missing/unknown: $(repr(hi_sha))")
        hi_cli == expected_version || error("Smoke handle info cli_version=$(repr(hi_cli)) (expected $(expected_version))")

        ex = _run_captured(frdc_exe, ["--log-level", "error", "handle", "export-script", "--handle", v_path]; env_pairs = env_pairs)
        ex.exit_code == 0 || error("Smoke handle export-script failed (rc=$(ex.exit_code)): $(ex.stderr)\n$(ex.stdout)")
        ex_json = _parse_smoke_json(ex.stdout)
        (ex_json isa Dict{String,Any} && get(ex_json, "status", nothing) == "ok") || error("Smoke handle export-script invalid envelope: $(ex.stdout)")
        ex_script = (r = get(ex_json, "reports", nothing); r isa Dict{String,Any} ? string(get(r, "text", "")) : "")
        (!isempty(strip(ex_script)) && occursin("MacroEconometricModels v$(expected_mems_version)", ex_script) &&
         occursin("# CLI Build: frdc v$(expected_version) ($(hi_sha))", ex_script) && !occursin("unknown", lowercase(ex_script))) ||
            error("Smoke handle export-script provenance check failed:\n$(ex_script)")
        println("  [OK] handle info & export-script provenance (MEMs v$(hi_pkg), frdc v$(hi_cli) $(hi_sha))")

        isempty(readdir(empty_depot)) || error("Smoke test wrote unexpectedly to EMPTY_DEPOT: $(readdir(empty_depot))")
        println("Relocated EMPTY_DEPOT offline smoke test PASSED!")
    finally
        rm(smoke_root; force = true, recursive = true)
    end
    return nothing
end

# --- Step 1: Set up temporary build environment (never mutates root Project/Manifest) ---
println("Setting up temporary build environment...")
rm(_BUILD_PROJECT_DIR; force = true, recursive = true)
mkpath(_BUILD_PROJECT_DIR)

cp(joinpath(_PROJECT_DIR, "src"), joinpath(_BUILD_PROJECT_DIR, "src"))
cp(joinpath(_PROJECT_DIR, "schema"), joinpath(_BUILD_PROJECT_DIR, "schema"))
mkpath(joinpath(_BUILD_PROJECT_DIR, "docs", "src")); mkpath(joinpath(_BUILD_PROJECT_DIR, "skills"))
for f in ("quickref.md", "footguns-and-recovery.md", "recipes.md"); cp(joinpath(_PROJECT_DIR, "docs", "src", f), joinpath(_BUILD_PROJECT_DIR, "docs", "src", f)); end
cp(joinpath(_PROJECT_DIR, "skills", "friedman-cli"), joinpath(_BUILD_PROJECT_DIR, "skills", "friedman-cli"))

const _ORIGINAL_TOML = TOML.parsefile(joinpath(_PROJECT_DIR, "Project.toml"))
const _CLI_VERSION = string(get(_ORIGINAL_TOML, "version", "2.1.2"))
const _CLI_GIT_SHA = _resolve_cli_git_sha(_PROJECT_DIR)
delete!(_ORIGINAL_TOML, "weakdeps")
delete!(_ORIGINAL_TOML, "extensions")
_ORIGINAL_TOML["deps"]["FFTW"] = string(_FFTW_UUID)

open(joinpath(_BUILD_PROJECT_DIR, "Project.toml"), "w") do io
    TOML.print(io, _ORIGINAL_TOML)
end
open(joinpath(_BUILD_PROJECT_DIR, "LocalPreferences.toml"), "w") do io
    write(io, """
[FFTW]
provider = "fftw"
""")
end

const _SRC_MANIFEST = joinpath(_PROJECT_DIR, "Manifest.toml")
_seeded_manifest = false
if isfile(_SRC_MANIFEST)
    manifest_toml = TOML.parsefile(_SRC_MANIFEST)
    manifest_jver_str = get(manifest_toml, "julia_version", "")
    manifest_matches = try
        jv = VersionNumber(manifest_jver_str)
        (jv.major, jv.minor) == (VERSION.major, VERSION.minor)
    catch
        false
    end
    if manifest_matches
        println("Seeding Manifest.toml (julia_version=$(manifest_jver_str))...")
        cp(_SRC_MANIFEST, joinpath(_BUILD_PROJECT_DIR, "Manifest.toml"))
        _seeded_manifest = true
    else
        println("Resolving fresh Manifest inside build_env for Julia $(VERSION.major).$(VERSION.minor)...")
    end
end

Pkg.activate(_BUILD_PROJECT_DIR)
withenv("JULIA_PKG_PRECOMPILE_AUTO" => "0") do
    _seeded_manifest && Pkg.resolve()
    Pkg.instantiate()
end

const _FFTW_PREFS = Base.get_preferences(_FFTW_UUID)
get(_FFTW_PREFS, "provider", nothing) == "fftw" ||
    error("Expected FFTW.provider=\"fftw\" in build_env, got: $(_FFTW_PREFS)")
println("Verified build_env preferences: FFTW.provider=fftw")

const _BUILD_MANIFEST = joinpath(_BUILD_PROJECT_DIR, "Manifest.toml")
_check_manifest_denylist(_BUILD_MANIFEST)
const _MEMS_VERSION, _MEMS_TREE_SHA1 = _resolve_mems_manifest_info(_BUILD_MANIFEST)
const _MEMS_PKG_DIR = _resolve_mems_pkgdir(_BUILD_MANIFEST)
println("Resolved MacroEconometricModels v$(_MEMS_VERSION) (tree=$(_MEMS_TREE_SHA1)) at $(_MEMS_PKG_DIR)")

# --- Step 2: Load PackageCompiler ---
println("Loading PackageCompiler...")
Pkg.activate(; temp = true)
Pkg.add("PackageCompiler")
using PackageCompiler
Pkg.activate(_BUILD_PROJECT_DIR)

# --- Step 3: Stage deterministic build_info.json (precompile uses tracked tools/precompile_app.jl) ---
const _SYS_EXT = Sys.iswindows() ? "dll" : Sys.isapple() ? "dylib" : "so"
const _EXE_EXT = Sys.iswindows() ? ".exe" : ""
const _CACHE_PATH = joinpath(_APP_DIR, "share", "frdc", "cli_cache.bin")
const _BUILD_INFO_PATH = joinpath(_APP_DIR, "share", "frdc", "build_info.json")
const _EXE_PATH = joinpath(_APP_DIR, "bin", "frdc" * _EXE_EXT)
const _ENGINE_EXE_PATH = joinpath(_APP_DIR, "bin", "frdc-engine" * _EXE_EXT)
const _SQLITE_LIB_PATH = joinpath(_APP_DIR, "lib", "libfrdc_sqlite.$(_SYS_EXT)")
const _SEARCH_DB_PATH = joinpath(_APP_DIR, "share", "frdc", "frdc_search.sqlite")

const _DEFAULT_CPU_TARGET = Sys.isapple() && Sys.ARCH === :aarch64 ? "apple-m1" : "generic"
const _CPU_TARGET = get(ENV, "FRDC_CPU_TARGET", _DEFAULT_CPU_TARGET)
const _COMPRESS_SYSIMAGE = lowercase(strip(get(ENV, "FRDC_COMPRESS_SYSIMAGE", "true"))) in ("1", "true", "yes", "on")
const _OKF_DIR = strip(get(ENV, "FRDC_OKF_DIR", ""))
const _HAS_OKF_BUNDLE = !isempty(_OKF_DIR)
if !haskey(ENV, "JULIA_IMAGE_THREADS") || isempty(strip(ENV["JULIA_IMAGE_THREADS"]))
    ENV["JULIA_IMAGE_THREADS"] = "1"
end

const _STAGED_BUILD_INFO = joinpath(_BUILD_PROJECT_DIR, "share", "frdc", "build_info.json")
_write_build_info_json(
    _STAGED_BUILD_INFO;
    cli_version = _CLI_VERSION,
    cli_git_sha = _CLI_GIT_SHA,
    mems_version = _MEMS_VERSION,
    mems_tree_sha1 = _MEMS_TREE_SHA1,
    julia_version = string(VERSION),
    cpu_target = _CPU_TARGET,
)
println("Wrote build stamp: cli=v$(_CLI_VERSION) ($(_CLI_GIT_SHA)), mems=v$(_MEMS_VERSION), julia=$(VERSION), cpu_target=$(_CPU_TARGET)")

# --- Step 4: Stage pack/C99/SQLite catalog, compile standalone frdc-engine, assemble bundle ---

let wrapper_stage = mktempdir(; prefix = "frdc_wrapper_stage_")
    try
        # Pre-build pack, C99 wrapper, libfrdc_sqlite, and search DB so precompile_app.jl exercises SQLite search.
        stage_cache = joinpath(wrapper_stage, "share", "frdc", "cli_cache.bin")
        stage_search_db = joinpath(wrapper_stage, "share", "frdc", "frdc_search.sqlite")
        built_wrapper = joinpath(wrapper_stage, "bin", "frdc" * _EXE_EXT)
        built_sqlite_lib = joinpath(wrapper_stage, "lib", "libfrdc_sqlite.$(_SYS_EXT)")
        mkpath(dirname(stage_cache))
        println("Generating deterministic FRDCACHE v3 metadata pack (staged): $(stage_cache)...")
        withenv("JULIA_PKG_PRECOMPILE_AUTO" => "0") do
            run(`$(Base.julia_cmd()) --startup-file=no --project=$(_BUILD_PROJECT_DIR) $(_PACK_GEN_SCRIPT) --output $(stage_cache) --source-stamp 0`)
        end
        (isfile(stage_cache) && filesize(stage_cache) >= 48) || error("Failed to generate cli_cache.bin at $(stage_cache)")

        builder_args = String["--output-dir", wrapper_stage, "--strict", "--skip-pack"]
        extra_env = Dict{String,String}("JULIA_PKG_PRECOMPILE_AUTO" => "0")
        if isdefined(PackageCompiler, :get_compiler_cmd)
            cc_cmd = PackageCompiler.get_compiler_cmd()
            !isempty(cc_cmd.exec) && push!(builder_args, "--cc", cc_cmd.exec[1])
            merge!(extra_env, _parse_cmd_env(cc_cmd))
        end
        println("Building pure C99 thin wrapper & libfrdc_sqlite via tools/build_thin_wrapper.jl...")
        withenv(extra_env...) do
            run(`$(Base.julia_cmd()) --startup-file=no --project=$(_BUILD_PROJECT_DIR) $(_WRAPPER_BUILD_SCRIPT) $builder_args`)
        end
        isfile(built_wrapper) || error("Thin wrapper binary not produced at $(built_wrapper)")
        isfile(built_sqlite_lib) || error("SQLite shared library not produced at $(built_sqlite_lib)")

        search_db_args = String["--output", stage_search_db, "--source-stamp", "0"]
        if _HAS_OKF_BUNDLE
            isdir(_OKF_DIR) || error("FRDC_OKF_DIR does not exist: $(_OKF_DIR)")
            append!(search_db_args, ["--okf-dir", _OKF_DIR])
        end
        println("Generating deterministic SQLite+FTS5 catalog (staged): $(stage_search_db)...")
        withenv("JULIA_PKG_PRECOMPILE_AUTO" => "0", "FRDC_SQLITE_LIB" => built_sqlite_lib) do
            run(`$(Base.julia_cmd()) --startup-file=no --project=$(_BUILD_PROJECT_DIR) $(_SEARCH_DB_GEN_SCRIPT) $search_db_args`)
        end
        min_db_bytes = _HAS_OKF_BUNDLE ? 1_500_001 : 1
        (isfile(stage_search_db) && filesize(stage_search_db) >= min_db_bytes) ||
            error("Failed to generate frdc_search.sqlite at $(stage_search_db) (size=$(isfile(stage_search_db) ? filesize(stage_search_db) : -1))")

        println("Building standalone frdc-engine via PackageCompiler.create_app()...")
        println("  version=$(_CLI_VERSION), cpu_target=$(_CPU_TARGET), compress_sysimage=$(_COMPRESS_SYSIMAGE), JULIA_IMAGE_THREADS=$(get(ENV, "JULIA_IMAGE_THREADS", "default"))")
        withenv("FRDC_SQLITE_LIB" => built_sqlite_lib, "FRDC_SEARCH_DB" => stage_search_db) do
            create_app(
                _BUILD_PROJECT_DIR,
                _APP_DIR;
                executables = ["frdc-engine" => "julia_main"],
                precompile_execution_file = _PRECOMPILE_SCRIPT,
                incremental = true,
                filter_stdlibs = false,
                force = true,
                c_driver_program = _C_DRIVER_PROGRAM,
                cpu_target = _CPU_TARGET,
                include_lazy_artifacts = false,
                include_transitive_dependencies = false,
                include_preferences = true,
                sysimage_build_args = `-O1 --strip-metadata`,
                compress_sysimage = _COMPRESS_SYSIMAGE,
            )
        end

        # --- Step 5: Stage share/mems/{data,assets} and copy prebuilt C99/SQLite/pack artifacts ---
        isfile(_ENGINE_EXE_PATH) || error("Expected PackageCompiler engine executable not found at $(_ENGINE_EXE_PATH)")
        _stage_mems_resources(_MEMS_PKG_DIR, _APP_DIR)
        mkpath(dirname(_CACHE_PATH)); mkpath(dirname(_SQLITE_LIB_PATH))
        cp(stage_cache, _CACHE_PATH; force = true)
        cp(_STAGED_BUILD_INFO, _BUILD_INFO_PATH; force = true)
        cp(built_wrapper, _EXE_PATH; force = true)
        cp(built_sqlite_lib, _SQLITE_LIB_PATH; force = true)
        cp(stage_search_db, _SEARCH_DB_PATH; force = true)
        Sys.iswindows() || chmod(_EXE_PATH, 0o755)
    finally
        rm(wrapper_stage; force = true, recursive = true)
    end
end

# --- Step 6: Enforce artifact denylist, generate license SBOM, stage flat release notices ---
const _ARTIFACT_COUNT = _check_bundled_artifacts_denylist(_APP_DIR)

println("Generating GPL-3.0-only license bundle & SBOM...")
withenv("JULIA_PKG_PRECOMPILE_AUTO" => "0") do
    run(`$(Base.julia_cmd()) --startup-file=no --project=$(_BUILD_PROJECT_DIR) $(_LIC_BUNDLE_SCRIPT) --app-dir $(_APP_DIR) --manifest $(_BUILD_MANIFEST) --version $(_CLI_VERSION) --git-sha $(_CLI_GIT_SHA)`)
end

for req_lic in (
    joinpath(_APP_DIR, "LICENSE"),
    joinpath(_APP_DIR, "SOURCE_OFFER.txt"),
    joinpath(_APP_DIR, "share", "licenses", "THIRD_PARTY_LICENSES.md"),
    joinpath(_APP_DIR, "share", "licenses", "sbom-licenses.json"),
    joinpath(_APP_DIR, "share", "licenses", "DATA_LICENSES.md"),
    joinpath(_APP_DIR, "share", "licenses", "julia", "LICENSE.md"),
    joinpath(_APP_DIR, "share", "licenses", "julia", "THIRDPARTY.md"),
)
    (isfile(req_lic) && filesize(req_lic) > 0) || error("Missing/empty required license notice: $(req_lic)")
end

# Stage flat release attachments directly under build/ for clean GitHub Release upload
cp(_BUILD_MANIFEST, joinpath(_BUILD_DIR, "Manifest-release.toml"); force = true)
cp(joinpath(_APP_DIR, "SOURCE_OFFER.txt"), joinpath(_BUILD_DIR, "SOURCE_OFFER.txt"); force = true)
cp(joinpath(_APP_DIR, "share", "licenses", "THIRD_PARTY_LICENSES.md"), joinpath(_BUILD_DIR, "THIRD_PARTY_LICENSES.md"); force = true)
cp(joinpath(_APP_DIR, "share", "licenses", "sbom-licenses.json"), joinpath(_BUILD_DIR, "sbom-licenses.json"); force = true)
cp(joinpath(_APP_DIR, "share", "licenses", "DATA_LICENSES.md"), joinpath(_BUILD_DIR, "DATA_LICENSES.md"); force = true)

const _SYS_PATH = joinpath(_APP_DIR, "lib", "julia", "sys.$(_SYS_EXT)")
for req_out in (_EXE_PATH, _ENGINE_EXE_PATH, _CACHE_PATH, _BUILD_INFO_PATH, _SEARCH_DB_PATH, _SQLITE_LIB_PATH, _SYS_PATH)
    (isfile(req_out) && filesize(req_out) > 0) || error("Missing/empty standalone output: $(req_out)")
end

rm(_BUILD_PROJECT_DIR; force = true, recursive = true)

# --- Step 7: Relocated EMPTY_DEPOT offline smoke test ---
_verify_relocated_offline_smoke(_APP_DIR, _CLI_VERSION; expect_okf = _HAS_OKF_BUNDLE, expected_mems_version = _MEMS_VERSION)

println("\nDone! Wrapper: $(_EXE_PATH) ($(round(filesize(_EXE_PATH) / 1024; digits = 1)) KiB), " *
        "Engine: $(_ENGINE_EXE_PATH) ($(round(filesize(_ENGINE_EXE_PATH) / 1024; digits = 1)) KiB)")
println("Pack: $(_CACHE_PATH) ($(round(filesize(_CACHE_PATH) / 1024; digits = 1)) KiB), " *
        "SearchDB: $(_SEARCH_DB_PATH) ($(round(filesize(_SEARCH_DB_PATH) / 1024; digits = 1)) KiB), " *
        "SQLiteLib: $(_SQLITE_LIB_PATH) ($(round(filesize(_SQLITE_LIB_PATH) / 1024; digits = 1)) KiB)")
println("Sysimage: $(_SYS_PATH) ($(round(filesize(_SYS_PATH) / 1024^2; digits = 1)) MiB), " *
        "Bundled artifacts: $(_ARTIFACT_COUNT)")
