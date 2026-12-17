# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using MacroEconometricModels
using TOML

const _TOML = TOML

const _REQUIRED_HEADER_LINES = (
    "# Friedman-cli",
    "# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>",
    "# Licensed under GPL-3.0-only. See LICENSE for details.",
)

const _BANNED_LICENSE_TAG = "GPL-3.0-" * "or-later"

const _EXPECTED_NON_STDLIB_DEPS = Set{String}([
    "JLD2",
    "JSON3",
    "MacroEconometricModels",
    "Tables",
])

const _JULIA_STDLIBS = Set{String}([
    "Artifacts", "Base64", "CRC32c", "Dates", "DelimitedFiles", "Distributed",
    "Downloads", "FileWatching", "Future", "InteractiveUtils", "LibCURL",
    "LibGit2", "Libdl", "LinearAlgebra", "Logging", "Markdown", "Mmap",
    "NetworkOptions", "Pkg", "Printf", "Profile", "REPL", "Random", "SHA",
    "Serialization", "Sockets", "SparseArrays", "Statistics", "SuiteSparse",
    "TOML", "Tar", "Test", "UUIDs", "Unicode",
])

const _FORBIDDEN_MANIFEST_DEPS = Set{String}([
    "Ipopt_jll",
    "MUMPS_seq_jll",
    "SPRAL_jll",
    "METIS_jll",
    "ASL_jll",
    "HSL_jll",
    "PATH_jll",
    "Linear" * "Solve",
])

const _LEGACY_PATTERNS = (
    ("legacy-ext-1", Regex("\\." * "fmod\\b")),
    ("legacy-ext-2", Regex("\\." * "jls\\b")),
    ("legacy-envelope", Regex("\\b" * "Frdc" * "JlsEnvelope\\b")),
    ("legacy-wave", Regex("\\b(?:PERF|STORAGE|FASTPATH|DISPLAY|ABBREV|CARD|CI)-" * "W\\d+\\b")),
)

function _repo_root()::String
    return normpath(joinpath(@__DIR__, "..", ".."))
end

function _walk_jl_files(root::AbstractString, subdir::AbstractString)::Vector{String}
    base = joinpath(root, subdir)
    isdir(base) || return String[]
    out = String[]
    for (dir, _, files) in walkdir(base)
        for f in files
            endswith(f, ".jl") || continue
            rel = replace(relpath(joinpath(dir, f), root), '\\' => '/')
            push!(out, rel)
        end
    end
    return sort!(out)
end

function _lint_license_header(rel::String, raw::String)::Vector{String}
    errs = String[]
    head = first(raw, min(ncodeunits(raw), 500))
    for req in _REQUIRED_HEADER_LINES
        if !occursin(req, head)
            push!(errs, "$(rel): missing required header line '$(req)'")
        end
    end
    if occursin(_BANNED_LICENSE_TAG, raw)
        push!(errs, "$(rel): contains forbidden license tag '$(_BANNED_LICENSE_TAG)'")
    end
    return errs
end

function _lint_project_toml(proj::AbstractDict)::Vector{String}
    errs = String[]
    get(proj, "version", nothing) == "2.0.1" ||
        push!(errs, "Project.toml: version must be \"2.0.1\" (got $(repr(get(proj, "version", nothing))))")
    compat = get(proj, "compat", nothing)
    if !(compat isa AbstractDict) || get(compat, "MacroEconometricModels", nothing) != "=2.1.3"
        push!(errs, "Project.toml: [compat] must pin MacroEconometricModels = \"=2.1.3\"")
    end
    deps = get(proj, "deps", Dict{String,Any}())
    non_stdlib = Set{String}(String[k for k in keys(deps) if !(k in _JULIA_STDLIBS)])
    if non_stdlib != _EXPECTED_NON_STDLIB_DEPS
        push!(errs, "Project.toml: non-stdlib [deps] must be exactly $(sort!(collect(_EXPECTED_NON_STDLIB_DEPS))), got $(sort!(collect(non_stdlib)))")
    end
    return errs
end

function _lint_local_preferences(prefs::AbstractDict, raw::String)::Vector{String}
    errs = String[]
    fftw = get(prefs, "FFTW", nothing)
    if !(fftw isa AbstractDict) || get(fftw, "provider", nothing) != "fftw"
        push!(errs, "LocalPreferences.toml: must pin [FFTW] provider = \"fftw\"")
    end
    ls_key = "Linear" * "Solve"
    if haskey(prefs, ls_key) || occursin(ls_key, raw)
        push!(errs, "LocalPreferences.toml: forbidden $(ls_key) reference")
    end
    return errs
end

function _lint_manifest_deps(manifest::AbstractDict)::Vector{String}
    errs = String[]
    deps = get(manifest, "deps", nothing)
    deps isa AbstractDict || return errs
    for forbidden in _FORBIDDEN_MANIFEST_DEPS
        if haskey(deps, forbidden)
            push!(errs, "Manifest.toml: forbidden GPL-incompatible dependency '$(forbidden)'")
        end
    end
    return errs
end

function _lint_src_legacy_clean(rel::String, raw::String)::Vector{String}
    errs = String[]
    for (label, rx) in _LEGACY_PATTERNS
        if occursin(rx, raw)
            push!(errs, "$(rel): forbidden legacy token ($(label))")
        end
    end
    return errs
end

function _validate_json_schema_file(path::AbstractString)::Vector{String}
    errs = String[]
    if !isfile(path)
        return String["missing schema file: $(path)"]
    end
    parsed = try
        JSON3.read(read(path, String))
    catch ex
        return String["$(path): invalid JSON ($(sprint(showerror, ex)))"]
    end
    parsed isa AbstractDict || return String["$(path): schema root must be a JSON object"]
    get(parsed, "\$schema", nothing) == "https://json-schema.org/draft/2020-12/schema" ||
        push!(errs, "$(path): \$schema must be Draft 2020-12")
    get(parsed, "type", nothing) == "object" ||
        push!(errs, "$(path): root type must be \"object\"")
    get(parsed, "additionalProperties", nothing) === false ||
        push!(errs, "$(path): additionalProperties must be false")
    props = get(parsed, "properties", nothing)
    reqs = get(parsed, "required", nothing)
    (props isa AbstractDict && !isempty(props)) ||
        push!(errs, "$(path): properties must be a non-empty object")
    (reqs isa AbstractVector && !isempty(reqs)) ||
        push!(errs, "$(path): required must be a non-empty array")
    return errs
end

@testset "Law C5: Clean History, GPL-3.0-only License, Dependencies & Schema Lint" begin
    root = _repo_root()
    src_files = _walk_jl_files(root, "src")
    test_files = _walk_jl_files(root, "test")

    @testset "4.1 100% GPL-3.0-only headers across src/ and test/" begin
        @test !isempty(src_files)
        @test !isempty(test_files)
        errs = String[]
        for rel in vcat(src_files, test_files)
            raw = read(joinpath(root, rel), String)
            append!(errs, _lint_license_header(rel, raw))
        end
        @test isempty(errs)
    end

    @testset "4.2 Project.toml version, MEMs pin, and exact 4 non-stdlib deps" begin
        proj = _TOML.parsefile(joinpath(root, "Project.toml"))
        errs = _lint_project_toml(proj)
        @test isempty(errs)
    end

    @testset "4.3 LocalPreferences.toml pins open-source FFTW with zero forbidden entries" begin
        lp_path = joinpath(root, "LocalPreferences.toml")
        @test isfile(lp_path)
        raw = read(lp_path, String)
        prefs = _TOML.parsefile(lp_path)
        @test isempty(_lint_local_preferences(prefs, raw))
    end

    @testset "4.4 Manifest.toml (when present) contains zero forbidden GPL-incompatible deps" begin
        mf_path = joinpath(root, "Manifest.toml")
        if isfile(mf_path)
            manifest = _TOML.parsefile(mf_path)
            @test isempty(_lint_manifest_deps(manifest))
        else
            @test true
        end
    end

    @testset "4.5 Zero legacy format or wave-tag archaeology in src/" begin
        errs = String[]
        for rel in src_files
            raw = read(joinpath(root, rel), String)
            append!(errs, _lint_src_legacy_clean(rel, raw))
        end
        @test isempty(errs)
    end

    @testset "4.6 Draft 2020-12 JSON schemas parse cleanly" begin
        @test isempty(_validate_json_schema_file(joinpath(root, "schema", "envelope-v2.json")))
        @test isempty(_validate_json_schema_file(joinpath(root, "schema", "dag-v2.json")))
    end

    @testset "4.7 Negative-injection self-tests" begin
        bad_lic = "# Friedman-cli\n# Licensed under " * _BANNED_LICENSE_TAG * "\n"
        @test !isempty(_lint_license_header("src/fake.jl", bad_lic))

        bad_proj = Dict{String,Any}(
            "version" => "1.9.0",
            "compat" => Dict{String,Any}("MacroEconometricModels" => "=1.0.0"),
            "deps" => Dict{String,Any}(
                "JLD2" => "x",
                "JSON3" => "x",
                "MacroEconometricModels" => "x",
                "Tables" => "x",
                "DataFrames" => "x",
            ),
        )
        @test length(_lint_project_toml(bad_proj)) == 3

        bad_prefs = Dict{String,Any}("FFTW" => Dict{String,Any}("provider" => "mkl"))
        @test !isempty(_lint_local_preferences(bad_prefs, "[FFTW]\nprovider = \"mkl\"\n"))

        bad_manifest = Dict{String,Any}("deps" => Dict{String,Any}("Ipopt_jll" => Any[]))
        @test !isempty(_lint_manifest_deps(bad_manifest))

        bad_legacy_src = "ext = \"" * "." * "fmod\"\n"
        @test !isempty(_lint_src_legacy_clean("src/fake.jl", bad_legacy_src))

        bad_wave_src = "# " * "STORAGE" * "-W1 note\n"
        @test !isempty(_lint_src_legacy_clean("src/fake.jl", bad_wave_src))
    end
end
