# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using Friedman

const _VALID_OP_ID_RE = r"^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*){0,2}$"
const _VALID_CLI_FLAG_RE = r"^--[a-z][a-z0-9-]+$"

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

function _lint_op_spec(spec::Friedman.OpSpec)::Vector{String}
    errs = String[]
    occursin(_VALID_OP_ID_RE, spec.id) ||
        push!(errs, "$(spec.id): invalid canonical dot id")
    expected_path = String[String(s) for s in split(spec.id, ".")]
    spec.path == expected_path ||
        push!(errs, "$(spec.id): path $(spec.path) does not match dot-split $(expected_path)")
    (spec.pillar in Friedman.PILLAR_ORDER || spec.pillar === :control) ||
        push!(errs, "$(spec.id): invalid pillar :$(spec.pillar)")
    isempty(strip(spec.summary)) &&
        push!(errs, "$(spec.id): summary must be non-empty")

    seen_names = Set{Symbol}()
    seen_flags = Set{String}()
    for p in spec.params
        if !(p.type in Friedman.VALID_PARAM_TYPES)
            push!(errs, "$(spec.id): param :$(p.name) has invalid type :$(p.type)")
        end
        if !occursin(_VALID_CLI_FLAG_RE, p.cli_flag)
            push!(errs, "$(spec.id): param :$(p.name) has non-canonical flag '$(p.cli_flag)'")
        end
        if p.name in seen_names
            push!(errs, "$(spec.id): duplicate param name :$(p.name)")
        end
        if p.cli_flag in seen_flags
            push!(errs, "$(spec.id): duplicate cli_flag '$(p.cli_flag)'")
        end
        push!(seen_names, p.name)
        push!(seen_flags, p.cli_flag)

        if p.default isa AbstractFloat && !isfinite(p.default)
            push!(errs, "$(spec.id): param :$(p.name) has non-finite default $(p.default)")
        end
        if p.choices !== nothing && p.default !== nothing
            if !(string(p.default) in p.choices)
                push!(errs, "$(spec.id): param :$(p.name) default '$(p.default)' not in choices $(p.choices)")
            end
        end
    end

    # Validate Draft 2020-12 JSON Schema generation
    js = Friedman.op_json_schema(spec)
    get(js, "\$schema", nothing) == "https://json-schema.org/draft/2020-12/schema" ||
        push!(errs, "$(spec.id): op_json_schema missing Draft 2020-12 \$schema URI")
    get(js, "type", nothing) == "object" ||
        push!(errs, "$(spec.id): op_json_schema root type must be 'object'")
    get(js, "additionalProperties", nothing) === false ||
        push!(errs, "$(spec.id): op_json_schema must set additionalProperties=false")
    props = get(js, "properties", nothing)
    reqs = get(js, "required", nothing)
    if !(props isa AbstractDict) || !(reqs isa AbstractVector)
        push!(errs, "$(spec.id): op_json_schema missing properties/required")
    else
        for p in spec.params
            k = string(p.name)
            if !haskey(props, k)
                push!(errs, "$(spec.id): param '$(k)' absent from op_json_schema properties")
            end
            if p.required && !(k in reqs)
                push!(errs, "$(spec.id): required param '$(k)' absent from op_json_schema required")
            end
        end
    end

    # Validate handler method signature (must accept (Dict{Symbol,Any}, ExecutionContext), zero kwargs slurp)
    if !hasmethod(spec.handler, Tuple{Dict{Symbol,Any},Friedman.ExecutionContext})
        push!(errs, "$(spec.id): handler lacks (Dict{Symbol,Any}, ExecutionContext) method")
    end
    for m in methods(spec.handler)
        for kw in Base.kwarg_decl(m)
            if endswith(string(kw), "...")
                push!(errs, "$(spec.id): handler uses forbidden untyped '; $(kw)' absorber")
            end
        end
    end

    return errs
end

function _lint_pillar_source(rel::String, raw::String)::Vector{String}
    errs = String[]
    ast = Meta.parseall(raw; filename = rel)
    function _walk(ex)
        ex isa Expr || return
        if ex.head === :call && !isempty(ex.args)
            callee = ex.args[1]
            if callee === :wrap_legacy || (callee isa Expr && callee.head === :. &&
                length(callee.args) == 2 && callee.args[2] == QuoteNode(:wrap_legacy))
                push!(errs, "$(rel): forbidden wrap_legacy call")
            end
        elseif ex.head === :function && !isempty(ex.args)
            sig = ex.args[1]
            if sig isa Expr && sig.head === :call
                if sig.args[1] === :wrap_legacy
                    push!(errs, "$(rel): forbidden wrap_legacy definition")
                end
                for arg in sig.args[2:end]
                    if arg isa Expr && arg.head === :parameters
                        for kw in arg.args
                            if kw isa Expr && kw.head === :...
                                push!(errs, "$(rel): forbidden untyped '; $(kw)' handler absorber in $(sig.args[1])")
                            end
                        end
                    end
                end
            end
        end
        for a in ex.args
            _walk(a)
        end
    end
    _walk(ast)
    return errs
end

@testset "Law C2: OpSpec & Handler Signature Bijection Lint" begin
    @testset "2.1 All registered OpSpecs satisfy canonical metadata, flags, schema, and uniqueness" begin
        ops = Friedman.list_ops()
        @test !isempty(ops)

        seen_ids = Set{String}()
        seen_paths = Set{Vector{String}}()
        violations = String[]

        for spec in ops
            if spec.id in seen_ids
                push!(violations, "duplicate id: $(spec.id)")
            end
            if spec.path in seen_paths
                push!(violations, "duplicate path: $(spec.path)")
            end
            push!(seen_ids, spec.id)
            push!(seen_paths, spec.path)
            Friedman.get_op_by_path(spec.path) === spec ||
                push!(violations, "$(spec.id): get_op_by_path did not resolve back to spec")
            append!(violations, _lint_op_spec(spec))
        end

        @test isempty(violations)
    end

    @testset "2.2 Zero wrap_legacy or untyped '; kwargs...' absorbers in src/pillars/" begin
        root = _repo_root()
        violations = String[]
        for rel in _walk_jl_files(root, "src/pillars")
            raw = read(joinpath(root, rel), String)
            append!(violations, _lint_pillar_source(rel, raw))
        end
        @test isempty(violations)
    end

    @testset "2.3 Negative-injection self-tests" begin
        good_handler(params::Dict{Symbol,Any}, ctx::Friedman.ExecutionContext) = nothing
        slurp_handler(params::Dict{Symbol,Any}, ctx::Friedman.ExecutionContext; kwargs...) = nothing

        bad_short_flag = Friedman.OpSpec(
            "lint.short",
            good_handler;
            pillar = :core,
            summary = "Synthetic single-letter flag test.",
            params = [Friedman.ParamSpec(:h; cli_flag = "-h")],
        )
        @test !isempty(_lint_op_spec(bad_short_flag))

        bad_onechar_long = Friedman.OpSpec(
            "lint.onechar",
            good_handler;
            pillar = :core,
            summary = "Synthetic single-letter long flag test.",
            params = [Friedman.ParamSpec(:x; cli_flag = "--x")],
        )
        @test !isempty(_lint_op_spec(bad_onechar_long))

        bad_pillar = Friedman.OpSpec(
            "lint.badpillar",
            good_handler;
            pillar = :nonexistent_pillar,
            summary = "Synthetic bad pillar test.",
        )
        @test !isempty(_lint_op_spec(bad_pillar))

        bad_nan = Friedman.OpSpec(
            "lint.nan",
            good_handler;
            pillar = :core,
            summary = "Synthetic NaN default test.",
            params = [Friedman.ParamSpec(:alpha; type = :float, default = NaN)],
        )
        @test !isempty(_lint_op_spec(bad_nan))

        bad_slurp = Friedman.OpSpec(
            "lint.slurp",
            slurp_handler;
            pillar = :core,
            summary = "Synthetic kwargs slurp handler.",
        )
        @test !isempty(_lint_op_spec(bad_slurp))

        bad_src_legacy = _lint_pillar_source("src/pillars/fake.jl", "h = wrap_legacy(foo)\n")
        @test !isempty(bad_src_legacy)

        bad_src_kw = _lint_pillar_source(
            "src/pillars/fake.jl",
            "function _bad_handler(params::Dict{Symbol,Any}, ctx; kwargs...)\n    return nothing\nend\n",
        )
        @test !isempty(bad_src_kw)
    end
end
