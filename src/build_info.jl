# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _BuildInfoTuple = NamedTuple{
    (:cli_version, :cli_git_sha, :mems_version, :mems_tree_sha1, :julia_version, :cpu_target),
    NTuple{6,String},
}

_bi_is_known(s::AbstractString)::Bool = (t = strip(String(s)); !isempty(t) && lowercase(t) != "unknown")

function _bi_clean_field(val, fallback::String)::String
    val === nothing && return fallback
    s = strip(string(val))
    return _bi_is_known(s) ? s : fallback
end

_bi_jget(d::AbstractDict, k::Symbol) = haskey(d, k) ? d[k] : get(d, String(k), nothing)

function _bi_parse_mems_tree_sha1(manifest_path::String)::String
    isfile(manifest_path) || return ""
    try
        in_mems = false
        for raw_line in eachline(manifest_path)
            line = strip(raw_line)
            if startswith(line, '[')
                in_mems = (line == "[[deps.MacroEconometricModels]]")
                continue
            end
            if in_mems
                m = match(r"^git-tree-sha1\s*=\s*\"([0-9a-fA-F]{40})\"", line)
                m !== nothing && return lowercase(String(m.captures[1]))
            end
        end
    catch
    end
    return ""
end

function _bi_find_repo_root()::Union{Nothing,String}
    pdir = try
        pkgdir(@__MODULE__)
    catch
        nothing
    end
    if pdir isa AbstractString && !isempty(pdir) && isfile(joinpath(pdir, "Project.toml"))
        return String(pdir)
    end
    cand = normpath(joinpath(@__DIR__, ".."))
    return isfile(joinpath(cand, "Project.toml")) ? cand : nothing
end

function _bi_resolve_git_sha(repo_root::String)::String
    ispath(joinpath(repo_root, ".git")) || return "unknown"
    try
        s = strip(read(pipeline(`git -C $repo_root rev-parse --short=12 HEAD`; stderr = devnull), String))
        if 7 <= ncodeunits(s) <= 40 && occursin(r"^[0-9a-fA-F]+$", s)
            return lowercase(String(s))
        end
    catch
    end
    return "unknown"
end

function _bi_read_stamp_file(path::String)::Union{Nothing,_BuildInfoTuple}
    isfile(path) || return nothing
    try
        raw = JSON3.read(read(path, String))
        raw isa AbstractDict || return nothing
        cli_ver = _bi_clean_field(_bi_jget(raw, :cli_version), FRDC_VERSION)
        cli_sha = _bi_clean_field(_bi_jget(raw, :cli_git_sha), "unknown")
        mems_ver = _bi_clean_field(_bi_jget(raw, :mems_version), MEMS_VERSION)
        raw_tree = _bi_jget(raw, :mems_tree_sha1)
        mems_tree = raw_tree === nothing ? "" : lowercase(strip(string(raw_tree)))
        _bi_is_known(mems_tree) || (mems_tree = "")
        jl_ver = _bi_clean_field(_bi_jget(raw, :julia_version), string(VERSION))
        raw_cpu = _bi_jget(raw, :cpu_target)
        cpu_tgt = raw_cpu === nothing ? "" : strip(string(raw_cpu))
        return (
            cli_version = cli_ver,
            cli_git_sha = cli_sha,
            mems_version = mems_ver,
            mems_tree_sha1 = mems_tree,
            julia_version = jl_ver,
            cpu_target = cpu_tgt,
        )
    catch
        return nothing
    end
end

function _resolve_frdc_build_info()::_BuildInfoTuple
    # 1. Standalone relocated bundle: <app>/bin/frdc-engine -> <app>/share/frdc/build_info.json
    for rel in (
        joinpath("..", "share", "frdc", "build_info.json"),
        joinpath("share", "frdc", "build_info.json"),
    )
        st = _bi_read_stamp_file(normpath(joinpath(Sys.BINDIR, rel)))
        st !== nothing && return st
    end

    # 2. Staged build_env (during PackageCompiler.create_app precompile) or dev repo checkout
    rroot = _bi_find_repo_root()
    if rroot !== nothing
        st = _bi_read_stamp_file(joinpath(rroot, "share", "frdc", "build_info.json"))
        st !== nothing && return st
        return (
            cli_version = FRDC_VERSION,
            cli_git_sha = _bi_resolve_git_sha(rroot),
            mems_version = MEMS_VERSION,
            mems_tree_sha1 = _bi_parse_mems_tree_sha1(joinpath(rroot, "Manifest.toml")),
            julia_version = string(VERSION),
            cpu_target = "",
        )
    end

    # 3. Last-resort fallback when neither build_info.json nor a repo checkout is present
    return (
        cli_version = FRDC_VERSION,
        cli_git_sha = "unknown",
        mems_version = MEMS_VERSION,
        mems_tree_sha1 = "",
        julia_version = string(VERSION),
        cpu_target = "",
    )
end

const _FRDC_BUILD_INFO_CACHE = Base.OncePerProcess{_BuildInfoTuple}() do
    return _resolve_frdc_build_info()
end

"""
    frdc_build_info() -> NamedTuple

Return deterministic process-cached build provenance (`cli_version`, `cli_git_sha`,
`mems_version`, `mems_tree_sha1`, `julia_version`, `cpu_target`), reading
`share/frdc/build_info.json` relative to `Sys.BINDIR` in standalone bundles and
falling back to the repository checkout (`git` + `Manifest.toml`).
"""
frdc_build_info()::_BuildInfoTuple = _FRDC_BUILD_INFO_CACHE()
