# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
    ObjectArena

Thread-safe, reference-counted in-memory object store for zero-copy DAG intermediate
passing (`\$node_id` references), backed by `Base.Lockable`.
"""
struct ObjectArena
    store::Base.Lockable{Dict{String,Tuple{Any,Int}},ReentrantLock}
end

ObjectArena() = ObjectArena(Base.Lockable(Dict{String,Tuple{Any,Int}}(), ReentrantLock()))

"""
    arena_put!(arena::ObjectArena, id::AbstractString, val, refs::Int=1)

Store `val` under `id` with reference count `refs` and return `val`.
"""
function arena_put!(arena::ObjectArena, id::AbstractString, val, refs::Int = 1)
    if refs < 0
        throw(FrdcError(
            "internal/arena-refcount",
            "Arena reference count must be non-negative (got $(refs))";
            exit_code = 1,
            field = "refs",
            expected = ">= 0",
            got = string(refs),
        ))
    end
    key = String(id)
    lock(arena.store) do d
        d[key] = (val, refs)
    end
    return val
end

"""
    arena_get(arena::ObjectArena, id::AbstractString)

Retrieve the live object stored under `id` or throw `FrdcError("usage/dag-ref", ...)`.
"""
function arena_get(arena::ObjectArena, id::AbstractString)
    key = String(id)
    found = false
    val = nothing
    lock(arena.store) do d
        if haskey(d, key)
            val = d[key][1]
            found = true
        end
    end
    if !found
        throw(FrdcError(
            "usage/dag-ref",
            "Arena object '\$$(key)' was not found or has already been released";
            exit_code = 2,
            field = "ref",
            got = "\$" * key,
            fix_hint = "Ensure step '$(key)' exists, runs before this consumer, and succeeded.",
        ))
    end
    return val
end

"""
    arena_has(arena::ObjectArena, id::AbstractString) -> Bool

Return `true` if `id` is currently resident in `arena`.
"""
function arena_has(arena::ObjectArena, id::AbstractString)::Bool
    key = String(id)
    return lock(arena.store) do d
        return haskey(d, key)
    end
end

"""
    arena_refcount(arena::ObjectArena, id::AbstractString) -> Int

Return the remaining reference count for `id` (or `0` if absent).
"""
function arena_refcount(arena::ObjectArena, id::AbstractString)::Int
    key = String(id)
    return lock(arena.store) do d
        entry = get(d, key, nothing)
        return entry === nothing ? 0 : entry[2]
    end
end

"""
    arena_release!(arena::ObjectArena, id::AbstractString) -> Bool

Decrement the reference count of `id` by 1. Deletes the entry and returns `true`
when the reference count reaches zero; returns `false` otherwise.
"""
function arena_release!(arena::ObjectArena, id::AbstractString)::Bool
    key = String(id)
    return lock(arena.store) do d
        entry = get(d, key, nothing)
        entry === nothing && return false
        new_refs = entry[2] - 1
        if new_refs <= 0
            delete!(d, key)
            return true
        else
            d[key] = (entry[1], new_refs)
            return false
        end
    end
end

"""
    arena_keys(arena::ObjectArena) -> Vector{String}

Return a sorted snapshot of all keys currently held in `arena`.
"""
function arena_keys(arena::ObjectArena)::Vector{String}
    return lock(arena.store) do d
        return sort!(collect(keys(d)))
    end
end

"""
    arena_clear!(arena::ObjectArena) -> Nothing

Remove all entries from `arena`.
"""
function arena_clear!(arena::ObjectArena)::Nothing
    lock(arena.store) do d
        empty!(d)
    end
    return nothing
end
