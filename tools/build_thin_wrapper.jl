# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Cross-platform C99 thin-wrapper builder for Friedman-cli 2.0.2.
#
# Builds the native C99 front-end binary (`bin/frdc`), generates the FRDCACHE v3
# metadata pack (`share/frdc/cli_cache.bin`), and installs a sibling dev engine
# shim (`bin/frdc-engine` on POSIX, `bin/frdc-engine.cmd` on Windows).
#
# Usage:
#   julia --startup-file=no --project=. tools/build_thin_wrapper.jl \
#       [--output-dir <dir>] [--strict|--werror|--no-strict] [--sanitize] \
#       [--cc <compiler>] [--skip-pack] [--no-compress] [--source-stamp <uint64>]

const _ROOT = normpath(joinpath(@__DIR__, ".."))
const _WRAPPER_DIR = joinpath(_ROOT, "packaging", "thin_wrapper")
const _GEN_SCRIPT = joinpath(_ROOT, "tools", "gen_fastpath_pack.jl")

const _WRAPPER_SOURCES = (
    "frdc_thin.c",
    "daemon_client.c",
    "mcp_proxy.c",
    "overwatch_core.c",
    "overwatch_jobs.c",
    "yyjson.c",
)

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
        if isfile(cand)
            return cand
        end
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

function _sh_escape_dquote(s::AbstractString)::String
    return replace(String(s), "\\" => "\\\\", "\"" => "\\\"", "\$" => "\\\$", "`" => "\\`")
end

function _write_engine_shim(bin_dir::String, root::String)::String
    if Sys.iswindows()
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

"""
    build_thin_wrapper(; output_dir, strict, sanitize, cc, skip_pack, no_compress, source_stamp)

Build the native C99 `frdc` thin wrapper, optional `FRDCACHE v3` catalog pack,
and sibling `frdc-engine` dev shim under `output_dir`.
"""
function build_thin_wrapper(;
    output_dir::AbstractString = joinpath(_ROOT, "build", "dev-wrapper"),
    strict::Bool = true,
    sanitize::Bool = false,
    cc::Union{Nothing,String} = nothing,
    skip_pack::Bool = false,
    no_compress::Bool = false,
    source_stamp::Union{Nothing,UInt64} = nothing,
)
    out_dir = abspath(String(output_dir))
    bin_dir = joinpath(out_dir, "bin")
    share_dir = joinpath(out_dir, "share", "frdc")
    mkpath(bin_dir)
    mkpath(share_dir)

    cache_path = joinpath(share_dir, "cli_cache.bin")
    if skip_pack
        isfile(cache_path) || error("--skip-pack was passed but pack does not exist at $(cache_path)")
    else
        stamp = source_stamp === nothing ? _latest_source_mtime(_ROOT) : source_stamp
        pack_args = String["--output", cache_path, "--source-stamp", string(stamp)]
        no_compress && push!(pack_args, "--no-compress")
        println("Generating FRDCACHE v3 pack (source_stamp=$(stamp))...")
        run(`$(Base.julia_cmd()) --startup-file=no --project=$(_ROOT) $(_GEN_SCRIPT) $pack_args`)
        (isfile(cache_path) && filesize(cache_path) >= 48) ||
            error("Pack generator failed to create valid FRDCACHE v3 at $(cache_path)")
    end

    sys_src = Sys.iswindows() ? "sys_win32.c" : (Sys.isapple() ? "sys_macos.c" : "sys_linux.c")
    srcs = String[]
    for name in (_WRAPPER_SOURCES..., sys_src)
        p = joinpath(_WRAPPER_DIR, name)
        isfile(p) || error("Missing C99 thin-wrapper source file: $(p)")
        push!(srcs, p)
    end

    compiler = _find_cc(cc)
    ext = Sys.iswindows() ? ".exe" : ""
    exe_path = joinpath(bin_dir, "frdc" * ext)

    opt_flag = sanitize ? "-O1" : "-O2"
    flags = String["-std=c99", opt_flag, "-Wall", "-Wextra", "-I$(_WRAPPER_DIR)"]
    strict && push!(flags, "-Werror")
    if sanitize
        append!(flags, ["-fsanitize=address,undefined", "-fno-omit-frame-pointer", "-g"])
    end

    link_libs = String[]
    if Sys.iswindows()
        push!(flags, "-municode")
        push!(link_libs, "-ladvapi32")
    else
        push!(link_libs, "-lm")
    end

    compile_cmd = `$compiler $flags $srcs -o $exe_path $link_libs`
    println("Compiling C99 thin wrapper: $(compile_cmd)")
    run(compile_cmd)

    shim_path = _write_engine_shim(bin_dir, _ROOT)

    println("Built Friedman-cli 2.0.2 thin wrapper:")
    println("  Wrapper: $(exe_path) ($(round(filesize(exe_path) / 1024; digits = 1)) KiB)")
    println("  Engine:  $(shim_path)")
    println("  Pack:    $(cache_path) ($(round(filesize(cache_path) / 1024; digits = 1)) KiB)")
    println("  Run:     $(exe_path) --version")

    return (
        wrapper = exe_path,
        engine = shim_path,
        pack = cache_path,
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
        else
            error(
                "Unknown argument '$(a)'. Usage: julia --startup-file=no --project=. " *
                "tools/build_thin_wrapper.jl [--output-dir <dir>] [--strict|--werror|--no-strict] " *
                "[--sanitize] [--cc <compiler>] [--skip-pack] [--no-compress] [--source-stamp <uint64>]",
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
    )
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
