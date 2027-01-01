# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _query_sqlite_suggest_or_nothing(
    attempted::AbstractString;
    pillar_mask::Integer = PILLAR_ALL_MASK,
)::Union{Nothing,Dict{String,Any}}
    ccall(:jl_generating_output, Cint, ()) == Cint(1) && return nothing
    return try
        sqlite_suggest_op(attempted; pillar_mask = UInt32(pillar_mask))
    catch ex
        if ex isa FrdcError &&
           ex.code in ("env/search-db-missing", "env/sqlite-lib-missing", "env/sqlite-symbol-missing")
            return nothing
        end
        rethrow()
    end
end

function _normalize_suggested_patch(raw)::Union{Nothing,Vector{Dict{String,Any}}}
    raw isa AbstractVector || return nothing
    out = Dict{String,Any}[]
    for item in raw
        item isa AbstractDict || continue
        push!(out, Dict{String,Any}(string(k) => v for (k, v) in pairs(item)))
    end
    return isempty(out) ? nothing : out
end

"""
    search_ops(query::AbstractString; pillar_mask::UInt16=PILLAR_ALL_MASK, limit::Int=15) -> Vector{Dict{String,Any}}

Rank operations visible under `pillar_mask` by delegating exclusively to the
unified SQLite+FTS5 C ABI (`frdc_search_query_json` via `sqlite_search_query`).
Contains zero SQL, zero scoring weights, and zero fallback scorer in Julia.
"""
function search_ops(
    query::AbstractString;
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
    limit::Int = 15,
)::Vector{Dict{String,Any}}
    limit <= 0 && return Dict{String,Any}[]
    ccall(:jl_generating_output, Cint, ()) == Cint(1) && return Dict{String,Any}[]
    resp = sqlite_search_query(query; pillar_mask = UInt32(pillar_mask), limit = limit)
    raw_matches = get(resp, "matches", Any[])
    raw_matches isa AbstractVector || return Dict{String,Any}[]
    return Dict{String,Any}[
        m isa Dict{String,Any} ? m : Dict{String,Any}(string(k) => v for (k, v) in pairs(m))
        for m in raw_matches if m isa AbstractDict
    ]
end

"""
    suggest_unknown_op_error(attempted; pillar_mask=PILLAR_ALL_MASK, op_context="schema")

Query `libfrdc_sqlite` (`frdc_search_suggest_op_json`) to produce alias-aware
self-healing error metadata `(fix_hint, suggested_patch, retryable, fixable_by_args)`.
Returns a graceful non-scoring hint if `frdc_search.sqlite` has not yet been
built during bootstrap pack generation.
"""
function suggest_unknown_op_error(
    attempted::AbstractString;
    pillar_mask::Integer = PILLAR_ALL_MASK,
    op_context::AbstractString = "schema",
)::NamedTuple{
    (:fix_hint, :suggested_patch, :retryable, :fixable_by_args),
    Tuple{String,Union{Nothing,Vector{Dict{String,Any}}},Bool,Bool},
}
    _ = op_context
    pol = error_policy("usage/unknown-op")
    resp = _query_sqlite_suggest_or_nothing(attempted; pillar_mask = pillar_mask)
    if resp === nothing
        return (
            fix_hint = "Run 'frdc schema' to inspect enabled pillars and operations.",
            suggested_patch = nothing,
            retryable = pol.retryable,
            fixable_by_args = pol.fixable_by_args,
        )
    end
    hint_raw = get(resp, "fix_hint", nothing)
    hint = (hint_raw isa AbstractString && !isempty(strip(String(hint_raw)))) ?
        String(hint_raw) :
        "Run 'frdc schema' to inspect enabled pillars and operations."
    patch = _normalize_suggested_patch(get(resp, "suggested_patch", nothing))
    return (
        fix_hint = hint,
        suggested_patch = patch,
        retryable = pol.retryable,
        fixable_by_args = pol.fixable_by_args,
    )
end

function _suggest_unknown_op(
    attempted::AbstractString,
    cmd_tokens::Vector{String};
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
)::Tuple{Union{Nothing,String},Vector{String}}
    query = isempty(strip(String(attempted))) ? join(cmd_tokens, ".") : String(attempted)
    resp = _query_sqlite_suggest_or_nothing(query; pillar_mask = pillar_mask)
    resp === nothing && return (nothing, String[])
    top_raw = get(resp, "top_op", nothing)
    top_op = (top_raw isa AbstractString && !isempty(String(top_raw))) ? String(top_raw) : nothing
    raw_suggs = get(resp, "suggestions", Any[])
    suggs = raw_suggs isa AbstractVector ?
        String[String(s) for s in raw_suggs if s isa AbstractString] :
        String[]
    return (top_op, suggs)
end
