# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using Friedman

const _VALID_OP_ID_RE = r"^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*){0,2}$"
const _VALID_CLI_FLAG_RE = r"^--[a-z][a-z0-9-]+$"
const _VALID_SCHEMA_REF_RE = r"^frdc://(schema/[a-z0-9._-]+|docs/(quickref|footguns|recipes|skill))$"
const _PROSE_FLAG_RE = r"(?<![A-Za-z0-9_])(--[a-z][a-z0-9-]+)"
const _RAW_JULIA_TYPE_TOKENS = ("Vector{", "Matrix{", "Array{", "Dict{", "NamedTuple", "JSON3.")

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
    spec.cost_class in (:fast, :standard, :heavy) ||
        push!(errs, "$(spec.id): invalid cost_class :$(spec.cost_class)")
    spec.base_mem_mb > 0 ||
        push!(errs, "$(spec.id): base_mem_mb must be > 0 (got $(spec.base_mem_mb))")
    spec.pure_compute isa Bool ||
        push!(errs, "$(spec.id): pure_compute must be Bool")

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
        if p.min_val !== nothing && p.max_val !== nothing && p.min_val > p.max_val
            push!(errs, "$(spec.id): param :$(p.name) has min_val $(p.min_val) > max_val $(p.max_val)")
        end
        if p.exclusive_min !== nothing && p.exclusive_max !== nothing && p.exclusive_min >= p.exclusive_max
            push!(errs, "$(spec.id): param :$(p.name) has exclusive_min $(p.exclusive_min) >= exclusive_max $(p.exclusive_max)")
        end
        if Friedman._has_any_bounds(p) && p.default isa Real && !(p.default isa Bool)
            if !Friedman._bounds_satisfied(p, p.default)
                push!(errs, "$(spec.id): param :$(p.name) default $(p.default) violates declared bounds")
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
            else
                prop = props[k]
                p.min_val !== nothing && !haskey(prop, "minimum") &&
                    push!(errs, "$(spec.id): param '$(k)' missing JSON Schema 'minimum'")
                p.max_val !== nothing && !haskey(prop, "maximum") &&
                    push!(errs, "$(spec.id): param '$(k)' missing JSON Schema 'maximum'")
                p.exclusive_min !== nothing && !haskey(prop, "exclusiveMinimum") &&
                    push!(errs, "$(spec.id): param '$(k)' missing JSON Schema 'exclusiveMinimum'")
                p.exclusive_max !== nothing && !haskey(prop, "exclusiveMaximum") &&
                    push!(errs, "$(spec.id): param '$(k)' missing JSON Schema 'exclusiveMaximum'")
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

function _func_call_name(sig)
    while sig isa Expr && sig.head in (:(::), :where) && !isempty(sig.args)
        sig = sig.args[1]
    end
    return (sig isa Expr && sig.head === :call && !isempty(sig.args)) ? sig.args[1] : nothing
end

function _lint_fastpath_pack_cost_keys(rel::String, raw::String)::Vector{String}
    errs = String[]
    ast = Meta.parseall(raw; filename = rel)
    found_fn = false
    emitted = Set{String}()

    function _collect_keys(ex)
        ex isa Expr || return
        if ex.head === :call && length(ex.args) == 3 && ex.args[1] === :(=>) && ex.args[2] isa String
            push!(emitted, ex.args[2])
        end
        for a in ex.args
            _collect_keys(a)
        end
    end

    function _find_pack_fn(ex)
        ex isa Expr || return
        if ex.head in (:function, :(=)) && length(ex.args) == 2 && _func_call_name(ex.args[1]) === :_pack_op_dict
            found_fn = true
            _collect_keys(ex.args[2])
            return
        end
        for a in ex.args
            _find_pack_fn(a)
        end
    end

    _find_pack_fn(ast)
    if !found_fn
        push!(errs, "$(rel): missing _pack_op_dict definition")
        return errs
    end
    for req_key in ("cost_class", "base_mem_mb", "pure_compute")
        req_key in emitted || push!(errs, "$(rel): _pack_op_dict must emit \"$(req_key)\"")
    end
    return errs
end

function _walk_wrapper_c_files(root::AbstractString)::Vector{String}
    base = joinpath(root, "packaging", "thin_wrapper")
    isdir(base) || return String[]
    skip = Set(["sqlite3.c", "sqlite3.h", "yyjson.c", "yyjson.h", "miniz_tinfl.h"])
    out = String[]
    for f in sort!(readdir(base))
        (endswith(f, ".c") || endswith(f, ".h")) || continue
        f in skip && continue
        push!(out, "packaging/thin_wrapper/" * f)
    end
    return out
end

function _lint_schema_ref_literals(rel::String, raw::String)::Vector{String}
    errs = String[]
    for (lineno, line) in enumerate(eachsplit(raw, '\n'))
        for m in eachmatch(r"schema_ref\s*=\s*\"([^\"]+)\"", line)
            v = String(m.captures[1])
            occursin("\$(", v) && continue
            occursin(_VALID_SCHEMA_REF_RE, v) ||
                push!(errs, "$(rel):$(lineno): invalid schema_ref '$(v)'")
        end
        for m in eachmatch(r"\"(frdc://schema/[^\"]*)\"", line)
            v = String(m.captures[1])
            (occursin("\$(", v) || occursin("%s", v) || v == "frdc://schema/" || v == "frdc://schema/{op_id}") && continue
            occursin(_VALID_SCHEMA_REF_RE, v) ||
                push!(errs, "$(rel):$(lineno): invalid schema URI '$(v)'")
        end
    end
    return errs
end

function _collect_static_strings!(out::Vector{String}, ex)::Nothing
    if ex isa String
        push!(out, ex)
    elseif ex isa Expr && ex.head === :string
        for a in ex.args
            a isa String && push!(out, a)
        end
    end
    return nothing
end

function _lint_error_prose_ast(rel::String, raw::String)::Vector{String}
    errs = String[]
    ast = Meta.parseall(raw; filename = rel)
    checked_kws = (:fix_hint, :expected, :got)
    function _walk(ex)
        ex isa Expr || return
        if ex.head === :kw && length(ex.args) == 2 && ex.args[1] in checked_kws
            kname = ex.args[1]
            strs = String[]
            _collect_static_strings!(strs, ex.args[2])
            for s in strs
                for tok in _RAW_JULIA_TYPE_TOKENS
                    if occursin(tok, s)
                        push!(errs, "$(rel): $(kname) leaks raw Julia type '$(tok)' in $(repr(s))")
                    end
                end
                if occursin("`plot --", s) || occursin("`handle ", s)
                    push!(errs, "$(rel): $(kname) contains bare backticked subcommand in $(repr(s))")
                end
                if occursin("frdc --pillars", s)
                    push!(errs, "$(rel): $(kname) contains unexecutable leading 'frdc --pillars' in $(repr(s))")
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

function _global_and_meta_flags()::Set{String}
    flags = Set{String}()
    for f in Friedman._GLOBAL_VALUE_FLAGS
        push!(flags, f)
    end
    for f in Friedman._GLOBAL_ALIAS_FLAGS
        push!(flags, f)
    end
    for f in Friedman._GLOBAL_BOOL_FLAGS
        push!(flags, f)
        startswith(f, "--") && push!(flags, "--no-" * f[3:end])
    end
    for f in Friedman._META_FLAGS
        push!(flags, f)
    end
    return flags
end

function _lint_intra_op_flags(spec::Friedman.OpSpec, gflags::Set{String})::Vector{String}
    valid = copy(gflags)
    for p in spec.params
        push!(valid, p.cli_flag)
        if p.type === :bool && startswith(p.cli_flag, "--")
            push!(valid, "--no-" * p.cli_flag[3:end])
        end
    end
    errs = String[]
    for (src, text) in vcat(
        Tuple{String,String}[("summary", spec.summary)],
        Tuple{String,String}[("param:$(p.name)", p.description) for p in spec.params],
    )
        for m in eachmatch(_PROSE_FLAG_RE, text)
            fl = String(m.captures[1])
            (fl in valid) || push!(errs, "$(spec.id) $(src): cites unknown flag '$(fl)'")
        end
    end
    return errs
end

function _dummy_value_for_param(p::Friedman.ParamSpec)::String
    if p.choices !== nothing && !isempty(p.choices)
        return String(p.choices[1])
    end
    t = p.type
    t === :handle && return "m.jld2"
    t === :path && return "x.csv"
    t === :handle_or_json && return "m.jld2"
    t === :int && return string(p.min_val !== nothing ? max(1, ceil(Int, p.min_val)) : 1)
    t === :float && return string(p.exclusive_min !== nothing ? (Float64(p.exclusive_min) + 0.5) : (p.min_val !== nothing ? Float64(p.min_val) : 0.5))
    t === :json && return "{}"
    t === :array_string && return "a,b"
    t === :array_float && return "0.5,1.0"
    t === :array_int && return "1,2"
    return "val"
end

function _hint_roundtrip_argv(spec::Friedman.OpSpec)::Vector{String}
    hint = Friedman.cli_invocation_hint(spec.id)
    toks = String[String(t) for t in split(hint)]
    if !isempty(toks) && toks[1] == "frdc"
        popfirst!(toks)
    end
    by_flag = Dict{String,Friedman.ParamSpec}(p.cli_flag => p for p in spec.params)
    out = String[]
    i = 1
    while i <= length(toks)
        tok = toks[i]
        if startswith(tok, "<") && endswith(tok, ">") && i > 1 && haskey(by_flag, toks[i - 1])
            push!(out, _dummy_value_for_param(by_flag[toks[i - 1]]))
        else
            push!(out, tok)
        end
        i += 1
    end
    return out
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

        bounded_count = sum(count(Friedman._has_any_bounds, s.params) for s in ops)
        @test bounded_count >= 400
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

    @testset "2.3 tools/gen_fastpath_pack.jl emits cost_class, base_mem_mb, and pure_compute" begin
        pack_rel = "tools/gen_fastpath_pack.jl"
        pack_path = joinpath(_repo_root(), pack_rel)
        @test isfile(pack_path)
        @test isempty(_lint_fastpath_pack_cost_keys(pack_rel, read(pack_path, String)))
    end

    @testset "2.4 Negative-injection self-tests" begin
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

        bad_bound_default = Friedman.OpSpec(
            "lint.badbound",
            good_handler;
            pillar = :core,
            summary = "Synthetic default-violates-bound test.",
            params = [Friedman.ParamSpec(:lags; type = :int, default = 0, min_val = 1.0)],
        )
        @test !isempty(_lint_op_spec(bad_bound_default))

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

        bad_cost = Friedman.OpSpec(
            "lint.badcost", ["lint", "badcost"], :core, "Synthetic invalid cost metadata.",
            Friedman.ParamSpec[], good_handler, nothing, Symbol[], false, false, false,
            String[], true, :invalid_cost, 0,
        )
        @test length(_lint_op_spec(bad_cost)) >= 2

        bad_pack = _lint_fastpath_pack_cost_keys(
            "tools/gen_fastpath_pack.jl",
            "function _pack_op_dict(spec)::Dict{String,Any}\n    return Dict{String,Any}(\"id\" => spec.id)\nend\n",
        )
        @test length(bad_pack) == 3

        @test !isempty(_lint_schema_ref_literals("src/fake.jl", "schema_ref = \"docs/bad.md\"\n"))
        @test !isempty(_lint_schema_ref_literals("src/fake.jl", "schema_ref = \"frdc://schema/BAD URI\"\n"))
        @test !isempty(_lint_error_prose_ast("src/fake.jl", "FrdcError(\"e\", \"m\"; fix_hint = \"pass Vector{Int}\")\n"))
        @test !isempty(_lint_error_prose_ast("src/fake.jl", "FrdcError(\"e\", \"m\"; fix_hint = \"run `plot --describe`\")\n"))
        @test !isempty(_lint_error_prose_ast("src/fake.jl", "FrdcError(\"e\", \"m\"; fix_hint = \"run frdc --pillars core schema\")\n"))
        bad_flag_spec = Friedman.OpSpec(
            "lint.badflag", good_handler; pillar = :core,
            summary = "Uses --definitely-not-a-flag for testing.",
        )
        @test !isempty(_lint_intra_op_flags(bad_flag_spec, _global_and_meta_flags()))
    end

    @testset "2.5 100% schema_ref URI gate & zero raw-type/bare-subcommand error prose (#415)" begin
        root = _repo_root()
        sref_errs = String[]
        prose_errs = String[]
        for rel in _walk_jl_files(root, "src")
            raw = read(joinpath(root, rel), String)
            append!(sref_errs, _lint_schema_ref_literals(rel, raw))
            append!(prose_errs, _lint_error_prose_ast(rel, raw))
        end
        for rel in _walk_wrapper_c_files(root)
            raw = read(joinpath(root, rel), String)
            append!(sref_errs, _lint_schema_ref_literals(rel, raw))
        end
        @test isempty(sref_errs)
        @test isempty(prose_errs)
    end

    @testset "2.6 Intra-op --flag reference gate across all registered OpSpecs (#415)" begin
        gflags = _global_and_meta_flags()
        flag_errs = String[]
        for spec in Friedman.list_ops()
            append!(flag_errs, _lint_intra_op_flags(spec, gflags))
        end
        @test isempty(flag_errs)
    end

    @testset "2.7 schema/dag-v2.json vs parse_dag_spec & validate_dag parity (HALL-03)" begin
        dag_schema_path = joinpath(_repo_root(), "schema", "dag-v2.json")
        @test isfile(dag_schema_path)
        ds = JSON3.read(read(dag_schema_path, String))

        # dag_version == 2 accepted alongside schema_version == 2; invalid version rejected
        @test Int(ds["properties"]["schema_version"]["const"]) == 2
        @test Int(ds["properties"]["dag_version"]["const"]) == 2
        norm_dv = Friedman.parse_dag_spec(Dict{String,Any}(
            "dag_version" => 2,
            "nodes" => Any[Dict{String,Any}("id" => "step_1", "op" => "data.example")],
        ))
        @test Int(norm_dv["dag_version"]) == 2
        err_dv = try
            Friedman.parse_dag_spec(Dict{String,Any}(
                "dag_version" => 1,
                "nodes" => Any[Dict{String,Any}("id" => "step_1", "op" => "data.example")],
            ))
            nothing
        catch ex
            ex
        end
        @test err_dv isa Friedman.FrdcError && err_dv.code == "usage/invalid-dag"

        # HALL-03: node id pattern rejects dots both in schema and in validate_dag
        id_pat = Regex(String(ds["\$defs"]["DagNode"]["properties"]["id"]["pattern"]))
        @test occursin(id_pat, "step_1") && occursin(id_pat, "step-1")
        @test !occursin(id_pat, "step.1")
        err_dot = try
            Friedman.validate_dag(Dict{String,Any}(
                "schema_version" => 2,
                "nodes" => Any[Dict{String,Any}("id" => "step.1", "op" => "data.example")],
            ))
            nothing
        catch ex
            ex
        end
        @test err_dot isa Friedman.FrdcError && err_dot.code == "usage/invalid-dag"

        # PlotSpec.path alias present alongside out
        plot_obj = first(b for b in ds["\$defs"]["PlotSpec"]["oneOf"] if get(b, "type", "") == "object")
        @test haskey(plot_obj["properties"], :path) && haskey(plot_obj["properties"], :out)
        @test any(req -> "path" in String[String(x) for x in req["required"]], plot_obj["anyOf"])

        # max_rows: 0 allowed in ReportSpec and EmitSpec
        rep_obj = first(b for b in ds["\$defs"]["ReportSpec"]["oneOf"] if get(b, "type", "") == "object")
        emit_obj = first(b for b in ds["\$defs"]["EmitSpec"]["oneOf"] if get(b, "type", "") == "object")
        @test Int(rep_obj["properties"]["max_rows"]["minimum"]) == 0
        @test Int(emit_obj["properties"]["max_rows"]["minimum"]) == 0
    end

    @testset "2.8 Generative cli_invocation_hint -> parse_cli_args round-trip (#417)" begin
        rt_errs = String[]
        for spec in Friedman.list_ops()
            argv = _hint_roundtrip_argv(spec)
            try
                parsed = Friedman.parse_cli_args(argv)
                if parsed.op_id != spec.id
                    push!(rt_errs, "$(spec.id): argv $(argv) parsed to '$(parsed.op_id)'")
                end
            catch ex
                push!(rt_errs, "$(spec.id): argv $(argv) threw $(typeof(ex)): $(sprint(showerror, ex))")
            end
        end
        @test isempty(rt_errs)
    end

    @testset "2.9 schema/envelope-v2.json supports move patch, fixable_by_args & TablePayload nonfinite (#451-#453)" begin
        env_schema_path = joinpath(_repo_root(), "schema", "envelope-v2.json")
        @test isfile(env_schema_path)
        es = JSON3.read(read(env_schema_path, String))
        defs = es["\$defs"]

        jp = defs["JsonPatchOp"]
        @test "move" in String[String(x) for x in jp["properties"]["op"]["enum"]]
        @test haskey(jp["properties"], :from)

        ep = defs["ErrorPayload"]
        @test "fixable_by_args" in String[String(x) for x in ep["required"]]
        @test String(ep["properties"]["fixable_by_args"]["type"]) == "boolean"

        tp_props = defs["TablePayload"]["properties"]
        for k in (:nonfinite, :conf_level, :band_type, :crit_value)
            @test haskey(tp_props, k)
        end
    end
end
