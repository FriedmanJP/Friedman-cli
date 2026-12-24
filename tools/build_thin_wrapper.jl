# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Cross-platform C99 thin-wrapper & libfrdc_sqlite builder for Friedman-cli.
#
# Compiles vendored SQLite 3.55.0 (FTS5-enabled, hardened read-only catalog
# profile) once per target triple into build/objcache/<triple>/sqlite3.o without
# -Werror, compiles all first-party C99 sources (including search_sqlite.c) with
# strict -std=c99 -Wall -Wextra -Werror, links bin/frdc(.exe) and
# lib/libfrdc_sqlite.{so,dylib,dll}, generates FRDCACHE v3 cli_cache.bin (and
# frdc_search.sqlite when tools/gen_search_db.jl is present), and installs a
# sibling dev engine shim unless --no-shim or --wrapper-only is passed.
#
# Usage:
#   julia --startup-file=no --project=. tools/build_thin_wrapper.jl \
#       [--output-dir <dir>] [--strict|--werror|--no-strict] [--sanitize] \
#       [--cc <compiler>] [--skip-pack] [--no-compress] [--source-stamp <uint64>] \
#       [--wrapper-only] [--no-shim|--skip-shim] [--obj-cache-dir <dir>]

using SHA
using TOML

const _ROOT = normpath(joinpath(@__DIR__, ".."))
const _WRAPPER_DIR = joinpath(_ROOT, "packaging", "thin_wrapper")
const _GEN_SCRIPT = joinpath(_ROOT, "tools", "gen_fastpath_pack.jl")
const _GEN_SEARCH_DB_SCRIPT = joinpath(_ROOT, "tools", "gen_search_db.jl")

const _WRAPPER_SOURCES = (
    "frdc_thin.c",
    "daemon_client.c",
    "mcp_proxy.c",
    "overwatch_core.c",
    "overwatch_jobs.c",
    "search_sqlite.c",
    "yyjson.c",
)

const _SQLITE_DEFINES = (
    "-DSQLITE_ENABLE_FTS5",
    "-DSQLITE_OMIT_LOAD_EXTENSION",
    "-DSQLITE_OMIT_DEPRECATED",
    "-DSQLITE_OMIT_PROGRESS_CALLBACK",
    "-DSQLITE_OMIT_SHARED_CACHE",
    "-DSQLITE_DEFAULT_MEMSTATUS=0",
    "-DSQLITE_DQS=0",
    "-DSQLITE_LIKE_DOESNT_MATCH_BLOBS",
    "-DSQLITE_THREADSAFE=1",
)

function _read_build_versions(root::String)
    proj_path = joinpath(root, "Project.toml")
    proj = isfile(proj_path) ? TOML.parsefile(proj_path) : Dict{String,Any}()
    cli_ver = string(get(proj, "version", "2.1.0"))

    mems_ver = ""
    mf_path = joinpath(root, "Manifest.toml")
    if isfile(mf_path)
        mf = TOML.parsefile(mf_path)
        deps = get(mf, "deps", Dict{String,Any}())
        entries = get(deps, "MacroEconometricModels", nothing)
        if entries isa AbstractVector && !isempty(entries) && entries[1] isa AbstractDict
            v = get(entries[1], "version", nothing)
            v !== nothing && (mems_ver = string(v))
        end
    end
    if isempty(mems_ver)
        compat = get(proj, "compat", Dict{String,Any}())
        raw = string(get(compat, "MacroEconometricModels", "=2.2.0"))
        mems_ver = lstrip(raw, ['=', '~', '^', ' ', '>'])
        isempty(mems_ver) && (mems_ver = "2.2.0")
    end

    ver_file = joinpath(root, "VERSION")
    jl_ver = isfile(ver_file) ? strip(read(ver_file, String)) : string(VERSION)
    isempty(jl_ver) && (jl_ver = string(VERSION))

    return (cli = cli_ver, mems = mems_ver, julia = jl_ver)
end

function _latest_source_mtime(root::String)::UInt64
    proj = joinpath(root, "Project.toml")
    best = isfile(proj) ? floor(UInt64, mtime(proj)) : UInt64(0)
    src_dir = joinpath(root, "src")
    if isdir(src_dir)
        for (dir, _, files) in walkdir(src_dir)
            for f in files
                t = floor(UInt64, mtime(joinpath(dir, f)))
                t > best && (best = t)
            end
        end
    end
    return best
end

function _find_cc(override::Union{Nothing,String} = nothing)::String
    if override !== nothing && !isempty(strip(override))
        cand = strip(override)
        isfile(cand) && return cand
        found = Sys.which(cand)
        found !== nothing && return found
        error("Specified C compiler not found: $(cand)")
    end
    if Sys.isapple() && isfile("/usr/bin/cc")
        return "/usr/bin/cc"
    end
    for c in ("cc", "gcc", "clang")
        p = Sys.which(c)
        p !== nothing && return p
    end
    error("No C compiler found on PATH (tried cc, gcc, clang)")
end

function _compiler_triple(compiler::String)::String
    raw = try
        strip(read(`$compiler -dumpmachine`, String))
    catch
        string(Sys.MACHINE)
    end
    sanitized = replace(raw, r"[^A-Za-z0-9._-]" => "_")
    return isempty(sanitized) ? string(Sys.MACHINE) : sanitized
end

function _is_windows_target(triple::String)::Bool
    low = lowercase(triple)
    return occursin("mingw", low) || occursin("windows", low) || Sys.iswindows()
end

function _is_apple_target(triple::String)::Bool
    low = lowercase(triple)
    return occursin("darwin", low) || occursin("apple", low) ||
           (!occursin("mingw", low) && !occursin("linux", low) && Sys.isapple())
end

function _sqlite_lib_name(triple::String)::String
    if _is_windows_target(triple)
        return "libfrdc_sqlite.dll"
    elseif _is_apple_target(triple)
        return "libfrdc_sqlite.dylib"
    else
        return "libfrdc_sqlite.so"
    end
end

function _file_sha256_hex(path::String)::String
    return open(path, "r") do io
        bytes2hex(sha256(io))
    end
end

function _ensure_sqlite_obj(
    compiler::String,
    triple::String,
    cache_dir::String,
)::String
    mkpath(cache_dir)
    sqlite_c = joinpath(_WRAPPER_DIR, "sqlite3.c")
    sqlite_h = joinpath(_WRAPPER_DIR, "sqlite3.h")
    (isfile(sqlite_c) && isfile(sqlite_h)) ||
        error("Missing vendored SQLite amalgamation at $(_WRAPPER_DIR)/sqlite3.{c,h}")

    obj_path = joinpath(cache_dir, "sqlite3.o")
    stamp_path = joinpath(cache_dir, "sqlite3.stamp")

    is_win = _is_windows_target(triple)
    is_mac = _is_apple_target(triple)

    flags = String["-c", "-O2", "-I$(_WRAPPER_DIR)"]
    !is_win && push!(flags, "-fPIC")
    if !is_win && !is_mac
        append!(flags, ["-D_POSIX_C_SOURCE=200809L", "-D_DEFAULT_SOURCE"])
    end
    append!(flags, _SQLITE_DEFINES)

    stamp_payload = join([
        "compiler=$(compiler)",
        "triple=$(triple)",
        "flags=$(join(flags, ' '))",
        "sqlite3.c=$(_file_sha256_hex(sqlite_c))",
        "sqlite3.h=$(_file_sha256_hex(sqlite_h))",
    ], "\n") * "\n"
    expected_stamp = bytes2hex(sha256(stamp_payload))

    if isfile(obj_path) && isfile(stamp_path) && strip(read(stamp_path, String)) == expected_stamp
        println("Reusing cached sqlite3.o: $(obj_path)")
        return obj_path
    end

    tmp_obj = obj_path * ".tmp"
    cmd = `$compiler $flags $sqlite_c -o $tmp_obj`
    println("Compiling vendored SQLite amalgamation (no -Werror): $(cmd)")
    run(cmd)
    mv(tmp_obj, obj_path; force = true)
    write(stamp_path, expected_stamp * "\n")
    return obj_path
end

function _sh_escape_dquote(s::AbstractString)::String
    return replace(String(s), "\\" => "\\\\", "\"" => "\\\"", "\$" => "\\\$", "`" => "\\`")
end

function _write_engine_shim(bin_dir::String, root::String, is_win::Bool)::String
    if is_win
        shim_path = joinpath(bin_dir, "frdc-engine.cmd")
        content =
            "@echo off\r\n" *
            "setlocal\r\n" *
            "if defined FRDC_JULIA (\r\n" *
            "  set \"JULIA_BIN=%FRDC_JULIA%\"\r\n" *
            ") else (\r\n" *
            "  set \"JULIA_BIN=julia\"\r\n" *
            ")\r\n" *
            "\"%JULIA_BIN%\" --startup-file=no --project=\"$(root)\" -m Friedman %*\r\n" *
            "exit /b %ERRORLEVEL%\r\n"
        write(shim_path, content)
        return shim_path
    else
        shim_path = joinpath(bin_dir, "frdc-engine")
        escaped_root = _sh_escape_dquote(root)
        content =
            "#!/bin/sh\n" *
            "set -eu\n" *
            "JULIA_BIN=\"\${FRDC_JULIA:-julia}\"\n" *
            "exec \"\${JULIA_BIN}\" --startup-file=no --project=\"$(escaped_root)\" -m Friedman \"\$@\"\n"
        write(shim_path, content)
        chmod(shim_path, 0o755)
        return shim_path
    end
end

function _version_defines(vers)::Vector{String}
    return String[
        "-DFRDC_CLI_VERSION=\"$(vers.cli)\"",
        "-DFRDC_MEMS_VERSION=\"$(vers.mems)\"",
        "-DFRDC_JULIA_VERSION=\"$(vers.julia)\"",
    ]
end

"""
    build_thin_wrapper(; output_dir, strict, sanitize, cc, skip_pack,
                       no_compress, source_stamp, wrapper_only, no_shim,
                       obj_cache_dir)

Build the native C99 `frdc` thin wrapper, cached `sqlite3.o`, shared
`libfrdc_sqlite.{so,dylib,dll}` (unless `wrapper_only`), optional
`FRDCACHE v3` catalog pack and `frdc_search.sqlite`, and sibling dev engine
shim (unless `no_shim` or `wrapper_only`).
"""
function build_thin_wrapper(;
    output_dir::AbstractString = joinpath(_ROOT, "build", "dev-wrapper"),
    strict::Bool = true,
    sanitize::Bool = false,
    cc::Union{Nothing,String} = nothing,
    skip_pack::Bool = false,
    no_compress::Bool = false,
    source_stamp::Union{Nothing,UInt64} = nothing,
    wrapper_only::Bool = false,
    no_shim::Bool = false,
    obj_cache_dir::Union{Nothing,String} = nothing,
)
    out_dir = abspath(String(output_dir))
    bin_dir = joinpath(out_dir, "bin")
    lib_dir = joinpath(out_dir, "lib")
    share_dir = joinpath(out_dir, "share", "frdc")
    mkpath(bin_dir)
    mkpath(share_dir)
    !wrapper_only && mkpath(lib_dir)

    vers = _read_build_versions(_ROOT)
    stamp = source_stamp === nothing ? _latest_source_mtime(_ROOT) : source_stamp

    cache_path = joinpath(share_dir, "cli_cache.bin")
    search_db_path = nothing
    if skip_pack
        isfile(cache_path) || error("--skip-pack was passed but pack does not exist at $(cache_path)")
        cand_db = joinpath(share_dir, "frdc_search.sqlite")
        isfile(cand_db) && (search_db_path = cand_db)
    else
        pack_args = String["--output", cache_path, "--source-stamp", string(stamp)]
        no_compress && push!(pack_args, "--no-compress")
        println("Generating FRDCACHE v3 pack (source_stamp=$(stamp))...")
        run(`$(Base.julia_cmd()) --startup-file=no --project=$(_ROOT) $(_GEN_SCRIPT) $pack_args`)
        (isfile(cache_path) && filesize(cache_path) >= 48) ||
            error("Pack generator failed to create valid FRDCACHE v3 at $(cache_path)")
    end

    compiler = _find_cc(cc)
    triple = _compiler_triple(compiler)
    is_win = _is_windows_target(triple)
    is_mac = _is_apple_target(triple)
    eff_obj_cache = obj_cache_dir === nothing ?
        joinpath(_ROOT, "build", "objcache", triple) :
        abspath(obj_cache_dir)

    sqlite_obj = _ensure_sqlite_obj(compiler, triple, eff_obj_cache)

    sys_src = is_win ? "sys_win32.c" : (is_mac ? "sys_macos.c" : "sys_linux.c")
    srcs = String[]
    for name in (_WRAPPER_SOURCES..., sys_src)
        p = joinpath(_WRAPPER_DIR, name)
        isfile(p) || error("Missing C99 thin-wrapper source file: $(p)")
        push!(srcs, p)
    end

    ver_defs = _version_defines(vers)
    ext = is_win ? ".exe" : ""
    exe_path = joinpath(bin_dir, "frdc" * ext)

    opt_flag = sanitize ? "-O1" : "-O2"
    flags = String["-std=c99", opt_flag, "-Wall", "-Wextra", "-I$(_WRAPPER_DIR)"]
    append!(flags, ver_defs)
    strict && push!(flags, "-Werror")
    if sanitize
        append!(flags, ["-fsanitize=address,undefined", "-fno-omit-frame-pointer", "-g"])
    end

    link_libs = String[]
    if is_win
        push!(flags, "-municode")
        push!(link_libs, "-ladvapi32")
    elseif is_mac
        push!(link_libs, "-lm")
    else
        append!(link_libs, ["-lpthread", "-ldl", "-lm"])
    end

    compile_cmd = `$compiler $flags $srcs $sqlite_obj -o $exe_path $link_libs`
    println("Compiling C99 thin wrapper: $(compile_cmd)")
    run(compile_cmd)

    # Build libfrdc_sqlite without ASan/UBSan so Julia can dlopen it directly.
    sqlite_lib_path = nothing
    if !wrapper_only
        sqlite_lib_path = joinpath(lib_dir, _sqlite_lib_name(triple))
        sh_work = mktempdir()
        try
            sh_base_flags = String["-c", "-std=c99", "-O2", "-Wall", "-Wextra", "-I$(_WRAPPER_DIR)"]
            !is_win && push!(sh_base_flags, "-fPIC")
            append!(sh_base_flags, ver_defs)
            strict && push!(sh_base_flags, "-Werror")

            search_sh_obj = joinpath(sh_work, "search_sqlite.o")
            yyjson_sh_obj = joinpath(sh_work, "yyjson.o")
            search_src = joinpath(_WRAPPER_DIR, "search_sqlite.c")
            yyjson_src = joinpath(_WRAPPER_DIR, "yyjson.c")

            sh_search_cmd = `$compiler $sh_base_flags -DFRDC_SQLITE_BUILD_SHARED $search_src -o $search_sh_obj`
            sh_yyjson_cmd = `$compiler $sh_base_flags $yyjson_src -o $yyjson_sh_obj`
            println("Compiling libfrdc_sqlite objects: $(sh_search_cmd)")
            run(sh_search_cmd)
            run(sh_yyjson_cmd)

            sh_link_flags = if is_win
                String["-shared"]
            elseif is_mac
                String["-dynamiclib", "-install_name", "@rpath/libfrdc_sqlite.dylib"]
            else
                String["-shared"]
            end
            sh_link_libs = is_win ? String[] : (is_mac ? String["-lm"] : String["-lpthread", "-ldl", "-lm"])
            sh_link_cmd = `$compiler $sh_link_flags $search_sh_obj $yyjson_sh_obj $sqlite_obj -o $sqlite_lib_path $sh_link_libs`
            println("Linking libfrdc_sqlite: $(sh_link_cmd)")
            run(sh_link_cmd)
        finally
            rm(sh_work; recursive = true, force = true)
        end
    end

    if !skip_pack && !wrapper_only && isfile(_GEN_SEARCH_DB_SCRIPT)
        cand_db = joinpath(share_dir, "frdc_search.sqlite")
        db_args = String["--output", cand_db, "--source-stamp", string(stamp)]
        println("Generating frdc_search.sqlite catalog (source_stamp=$(stamp))...")
        withenv("FRDC_SQLITE_LIB" => sqlite_lib_path) do
            run(`$(Base.julia_cmd()) --startup-file=no --project=$(_ROOT) $(_GEN_SEARCH_DB_SCRIPT) $db_args`)
        end
        (isfile(cand_db) && filesize(cand_db) > 0) ||
            error("Search DB generator failed to create valid catalog at $(cand_db)")
        search_db_path = cand_db
    end

    shim_path = (no_shim || wrapper_only) ? nothing : _write_engine_shim(bin_dir, _ROOT, is_win)

    println("Built Friedman-cli $(vers.cli) thin wrapper (MEMs $(vers.mems), Julia $(vers.julia), target $(triple)):")
    println("  Wrapper: $(exe_path) ($(round(filesize(exe_path) / 1024; digits = 1)) KiB)")
    sqlite_lib_path !== nothing &&
        println("  SQLite:  $(sqlite_lib_path) ($(round(filesize(sqlite_lib_path) / 1024; digits = 1)) KiB)")
    shim_path !== nothing && println("  Engine:  $(shim_path)")
    println("  Pack:    $(cache_path) ($(round(filesize(cache_path) / 1024; digits = 1)) KiB)")
    search_db_path !== nothing &&
        println("  Search:  $(search_db_path) ($(round(filesize(search_db_path) / 1024; digits = 1)) KiB)")
    println("  ObjDir:  $(eff_obj_cache)")
    println("  Run:     $(exe_path) --version")

    return (
        wrapper = exe_path,
        engine = shim_path,
        pack = cache_path,
        sqlite_lib = sqlite_lib_path,
        search_db = search_db_path,
        obj_cache_dir = eff_obj_cache,
        triple = triple,
        cli_version = vers.cli,
        mems_version = vers.mems,
        julia_version = vers.julia,
        compiler = compiler,
        strict = strict,
        sanitize = sanitize,
    )
end

function _parse_builder_args(args::Vector{String})
    output_dir = joinpath(_ROOT, "build", "dev-wrapper")
    strict = true
    sanitize = false
    cc = nothing
    skip_pack = false
    no_compress = false
    source_stamp = nothing
    wrapper_only = false
    no_shim = false
    obj_cache_dir = nothing

    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--output-dir"
            i + 1 <= length(args) || error("--output-dir requires a directory path")
            output_dir = args[i + 1]
            i += 2
        elseif startswith(a, "--output-dir=")
            output_dir = a[14:end]
            i += 1
        elseif a == "--strict" || a == "--werror"
            strict = true
            i += 1
        elseif a == "--no-strict" || a == "--no-werror"
            strict = false
            i += 1
        elseif a == "--sanitize"
            sanitize = true
            i += 1
        elseif a == "--cc"
            i + 1 <= length(args) || error("--cc requires a compiler path or name")
            cc = args[i + 1]
            i += 2
        elseif startswith(a, "--cc=")
            cc = a[6:end]
            i += 1
        elseif a == "--skip-pack"
            skip_pack = true
            i += 1
        elseif a == "--no-compress"
            no_compress = true
            i += 1
        elseif a == "--source-stamp"
            i + 1 <= length(args) || error("--source-stamp requires an unsigned integer")
            source_stamp = parse(UInt64, args[i + 1])
            i += 2
        elseif startswith(a, "--source-stamp=")
            source_stamp = parse(UInt64, a[16:end])
            i += 1
        elseif a == "--wrapper-only"
            wrapper_only = true
            i += 1
        elseif a == "--no-shim" || a == "--skip-shim"
            no_shim = true
            i += 1
        elseif a == "--obj-cache-dir"
            i + 1 <= length(args) || error("--obj-cache-dir requires a directory path")
            obj_cache_dir = args[i + 1]
            i += 2
        elseif startswith(a, "--obj-cache-dir=")
            obj_cache_dir = a[17:end]
            i += 1
        else
            error(
                "Unknown argument '$(a)'. Usage: julia --startup-file=no --project=. " *
                "tools/build_thin_wrapper.jl [--output-dir <dir>] [--strict|--werror|--no-strict] " *
                "[--sanitize] [--cc <compiler>] [--skip-pack] [--no-compress] " *
                "[--source-stamp <uint64>] [--wrapper-only] [--no-shim|--skip-shim] [--obj-cache-dir <dir>]",
            )
        end
    end

    return (
        output_dir = output_dir,
        strict = strict,
        sanitize = sanitize,
        cc = cc,
        skip_pack = skip_pack,
        no_compress = no_compress,
        source_stamp = source_stamp,
        wrapper_only = wrapper_only,
        no_shim = no_shim,
        obj_cache_dir = obj_cache_dir,
    )
end

function main(args::Vector{String} = ARGS)
    opts = _parse_builder_args(args)
    return build_thin_wrapper(;
        output_dir = opts.output_dir,
        strict = opts.strict,
        sanitize = opts.sanitize,
        cc = opts.cc,
        skip_pack = opts.skip_pack,
        no_compress = opts.no_compress,
        source_stamp = opts.source_stamp,
        wrapper_only = opts.wrapper_only,
        no_shim = opts.no_shim,
        obj_cache_dir = opts.obj_cache_dir,
    )
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
