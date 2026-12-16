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
    @lock _REGISTRY begin
        reg = _REGISTRY[]
        if haskey(reg, spec.id)
            throw(FrdcError(
                "spec/duplicate-op",
                "Operation '$(spec.id)' is already registered.";
                exit_code = 4,
                field = "id",
                got = spec.id,
            ))
        end
        reg[spec.id] = spec
    end
    return spec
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

function _tokenize_search(text::AbstractString)::Vector{String}
    return String[
        String(t) for t in split(lowercase(String(text)), r"[^a-z0-9]+") if !isempty(t)
    ]
end

"""
    search_ops(query::AbstractString; pillar_mask::UInt16=PILLAR_ALL_MASK, limit::Int=15) -> Vector{Dict{String,Any}}

Rank operations visible under `pillar_mask` using deterministic BM25 + field
weight scoring across operation IDs, path tokens, tags, parameters, and summaries.
"""
function search_ops(
    query::AbstractString;
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
    limit::Int = 15,
)::Vector{Dict{String,Any}}
    candidates = list_ops(; pillar_mask = pillar_mask)
    limit <= 0 && return Dict{String,Any}[]
    q_trimmed = lowercase(strip(String(query)))
    q_tokens = unique(_tokenize_search(q_trimmed))

    if isempty(q_tokens)
        top_n = min(limit, length(candidates))
        return Dict{String,Any}[
            Dict{String,Any}(
                "op" => s.id,
                "path" => s.path,
                "pillar" => string(s.pillar),
                "summary" => s.summary,
                "tags" => s.tags,
                "score" => 1.0,
            )
            for s in candidates[1:top_n]
        ]
    end

    n_docs = length(candidates)
    n_docs == 0 && return Dict{String,Any}[]

    doc_tokens = Vector{Vector{String}}(undef, n_docs)
    df = Dict{String,Int}()
    total_len = 0
    for (i, s) in enumerate(candidates)
        toks = _tokenize_search(
            s.id * " " * string(s.pillar) * " " * s.summary * " " * join(s.tags, " ") * " " *
            join([string(p.name) * " " * p.description for p in s.params], " "),
        )
        doc_tokens[i] = toks
        total_len += length(toks)
        for t in unique(toks)
            df[t] = get(df, t, 0) + 1
        end
    end
    avg_dl = max(1.0, total_len / n_docs)
    k1 = 1.5
    b = 0.75

    scored = Tuple{Float64,OpSpec}[]
    for (i, s) in enumerate(candidates)
        score = 0.0
        id_low = lowercase(s.id)
        if id_low == q_trimmed
            score += 20.0
        elseif startswith(id_low, q_trimmed)
            score += 10.0
        elseif contains(id_low, q_trimmed)
            score += 5.0
        end

        path_toks = _tokenize_search(join(s.path, " "))
        tag_toks = _tokenize_search(join(s.tags, " "))
        param_toks = _tokenize_search(join([string(p.name) for p in s.params], " "))
        pillar_str = lowercase(string(s.pillar))
        dl = max(1, length(doc_tokens[i]))

        for qt in q_tokens
            # Exact and substring field boosts
            if qt in path_toks
                score += 6.0
            elseif any(t -> contains(t, qt), path_toks)
                score += 2.5
            end
            if qt == pillar_str
                score += 3.5
            end
            if qt in tag_toks
                score += 5.0
            elseif any(t -> contains(t, qt), tag_toks)
                score += 2.0
            end
            if qt in param_toks
                score += 2.0
            end

            # BM25 term frequency over full document tokens
            tf = count(==(qt), doc_tokens[i])
            if tf > 0
                doc_freq = get(df, qt, 0)
                idf = log(1.0 + (n_docs - doc_freq + 0.5) / (doc_freq + 0.5))
                score += idf * (tf * (k1 + 1.0)) / (tf + k1 * (1.0 - b + b * dl / avg_dl))
            else
                # Partial prefix/substring fallback on full tokens
                if any(t -> startswith(t, qt), doc_tokens[i])
                    score += 0.75
                end
            end
        end

        if score > 0.0
            push!(scored, (score, s))
        end
    end

    sort!(scored; by = pair -> (-pair[1], pair[2].id))
    top_k = min(limit, length(scored))
    results = Vector{Dict{String,Any}}(undef, top_k)
    for i in 1:top_k
        sc, s = scored[i]
        results[i] = Dict{String,Any}(
            "op" => s.id,
            "path" => s.path,
            "pillar" => string(s.pillar),
            "summary" => s.summary,
            "tags" => s.tags,
            "score" => round(sc; digits = 4),
        )
    end
    return results
end

"""
    clear_registry!()

Remove all registered operations from the registry. Intended for isolated unit tests.
"""
function clear_registry!()::Nothing
    @lock _REGISTRY empty!(_REGISTRY[])
    return nothing
end
