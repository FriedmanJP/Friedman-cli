# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _REGISTRY = Base.Lockable(Dict{String,OpSpec}())

const _OP_ID_REGEX = r"^[a-z][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*){0,2}$"
const _CLI_FLAG_REGEX = r"^--[a-z][a-z0-9-]+$"

"""
    validate_op_spec(spec::OpSpec)

Verify that `spec` satisfies canonical operation ID, path, pillar, summary, and
long-only `--kebab-case` parameter invariants.
"""
function validate_op_spec(spec::OpSpec)::Nothing
    if !occursin(_OP_ID_REGEX, spec.id)
        throw(FrdcError(
            "spec/invalid-op",
            "Invalid operation id '$(spec.id)': expected 1 to 3 dot-separated lowercase kebab tokens.";
            exit_code = 4,
            field = "id",
            expected = "lowercase dot-separated kebab tokens (depth 1..3)",
            got = spec.id,
        ))
    end
    expected_path = String[String(t) for t in split(spec.id, ".")]
    if spec.path != expected_path
        throw(FrdcError(
            "spec/invalid-op",
            "Operation '$(spec.id)' path $(spec.path) does not match dot-split $(expected_path).";
            exit_code = 4,
            field = "path",
            expected = join(expected_path, " "),
            got = join(spec.path, " "),
        ))
    end
    if !(spec.pillar in PILLAR_ORDER || spec.pillar == :control)
        throw(FrdcError(
            "spec/invalid-op",
            "Operation '$(spec.id)' has invalid pillar ':$(spec.pillar)'.";
            exit_code = 4,
            field = "pillar",
            expected = join(string.(PILLAR_ORDER), ", ") * ", control",
            got = string(spec.pillar),
        ))
    end
    if isempty(strip(spec.summary))
        throw(FrdcError(
            "spec/invalid-op",
            "Operation '$(spec.id)' must provide a non-empty summary.";
            exit_code = 4,
            field = "summary",
        ))
    end
    seen_names = Set{Symbol}()
    seen_flags = Set{String}()
    for p in spec.params
        if !(p.type in VALID_PARAM_TYPES)
            throw(FrdcError(
                "spec/invalid-op",
                "Parameter '$(p.name)' in '$(spec.id)' has invalid type ':$(p.type)'.";
                exit_code = 4,
                field = string(p.name),
                expected = join(string.(VALID_PARAM_TYPES), ", "),
                got = string(p.type),
            ))
        end
        if !occursin(_CLI_FLAG_REGEX, p.cli_flag)
            throw(FrdcError(
                "usage/short-flag-unsupported",
                "Parameter '$(p.name)' in '$(spec.id)' has non-canonical flag '$(p.cli_flag)'.";
                exit_code = 2,
                field = string(p.name),
                expected = "--<kebab-case-flag>",
                got = p.cli_flag,
                fix_hint = "Use a canonical multi-character --kebab-case flag.",
            ))
        end
        if p.name in seen_names
            throw(FrdcError(
                "spec/duplicate-param",
                "Duplicate parameter name '$(p.name)' in operation '$(spec.id)'.";
                exit_code = 4,
                field = string(p.name),
            ))
        end
        if p.cli_flag in seen_flags
            throw(FrdcError(
                "spec/duplicate-param",
                "Duplicate CLI flag '$(p.cli_flag)' in operation '$(spec.id)'.";
                exit_code = 4,
                field = p.cli_flag,
            ))
        end
        push!(seen_names, p.name)
        push!(seen_flags, p.cli_flag)
    end
    return nothing
end

"""
    register_op!(spec::OpSpec) -> OpSpec

Validate and register an `OpSpec` in the thread-safe operation registry.
Rejects duplicate IDs and non-canonical flags.
"""
function register_op!(spec::OpSpec)::OpSpec
    validate_op_spec(spec)
    bounded_params = ParamSpec[apply_default_param_bounds(spec.id, p) for p in spec.params]
    bounded_spec = OpSpec(
        spec.id,
        spec.path,
        spec.pillar,
        spec.summary,
        bounded_params,
        spec.handler,
        spec.upstream_fn,
        spec.upstream_kwargs,
        spec.accepts_handle,
        spec.produces_handle,
        spec.supports_plot,
        spec.tags,
        spec.pure_compute,
        spec.cost_class,
        spec.base_mem_mb,
    )
    @lock _REGISTRY begin
        reg = _REGISTRY[]
        if haskey(reg, bounded_spec.id)
            throw(FrdcError(
                "spec/duplicate-op",
                "Operation '$(bounded_spec.id)' is already registered.";
                exit_code = 4,
                field = "id",
                got = bounded_spec.id,
            ))
        end
        reg[bounded_spec.id] = bounded_spec
    end
    return bounded_spec
end

"""
    get_op(id::AbstractString) -> Union{Nothing,OpSpec}

Look up a registered operation by canonical dot-ID.
"""
function get_op(id::AbstractString)::Union{Nothing,OpSpec}
    return @lock _REGISTRY get(_REGISTRY[], String(id), nothing)
end

"""
    get_op_by_path(tokens::AbstractVector{<:AbstractString}) -> Union{Nothing,OpSpec}

Look up a registered operation by its CLI path tokens (1 to 3 segments).
"""
function get_op_by_path(tokens::AbstractVector{<:AbstractString})::Union{Nothing,OpSpec}
    isempty(tokens) && return nothing
    return get_op(join(tokens, "."))
end

"""
    list_ops(; pillar_mask::UInt16=PILLAR_ALL_MASK, pillar::Union{Nothing,Symbol}=nothing) -> Vector{OpSpec}

Return registered operations visible under `pillar_mask` (and optional `pillar`
filter), sorted deterministically by canonical `id`.
"""
function list_ops(;
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
    pillar::Union{Nothing,Symbol} = nothing,
)::Vector{OpSpec}
    ops = OpSpec[]
    @lock _REGISTRY begin
        for spec in values(_REGISTRY[])
            pillar_enabled(spec.pillar, pillar_mask) || continue
            if pillar !== nothing && spec.pillar != pillar
                continue
            end
            push!(ops, spec)
        end
    end
    sort!(ops; by = s -> s.id)
    return ops
end

"""
    clear_registry!()

Remove all registered operations from the registry. Intended for isolated unit tests.
"""
function clear_registry!()::Nothing
    @lock _REGISTRY empty!(_REGISTRY[])
    return nothing
end
