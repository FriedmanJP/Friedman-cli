# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
    CacheEntry

Doubly-linked LRU entry stored inside `ContentAddressableCache`.
"""
mutable struct CacheEntry
    key::String
    value::Any
    est_bytes::Int
    hits::Int
    last_access_ns::UInt64
    prev::Union{Nothing,CacheEntry}
    next::Union{Nothing,CacheEntry}
end

mutable struct _InFlightLoad
    done::Base.Event
    value::Any
    err::Any
    generation::UInt64
end

"""
    CacheState

Internal mutable state of `ContentAddressableCache`, always accessed under its
`Base.Lockable` mutex.
"""
mutable struct CacheState
    entries::Dict{String,CacheEntry}
    inflight::Dict{String,_InFlightLoad}
    head::Union{Nothing,CacheEntry}
    tail::Union{Nothing,CacheEntry}
    total_bytes::Int
    max_bytes::Int
    hits::Int
    misses::Int
    evictions::Int
    coalesced::Int
    generation::UInt64
end

"""
    ContentAddressableCache

Thread-safe, `Base.Lockable` SHA-256 content-addressed LRU cache with `Base.Event`
singleflight coalescing so concurrent callers load each key only once.
"""
struct ContentAddressableCache
    state::Base.Lockable{CacheState,ReentrantLock}
end

function ContentAddressableCache(; max_bytes::Int = 512 * 1024 * 1024)
    st = CacheState(
        Dict{String,CacheEntry}(),
        Dict{String,_InFlightLoad}(),
        nothing,
        nothing,
        0,
        max(0, max_bytes),
        0,
        0,
        0,
        0,
        UInt64(0),
    )
    return ContentAddressableCache(Base.Lockable(st, ReentrantLock()))
end

const GLOBAL_CACHE = ContentAddressableCache(; max_bytes = 512 * 1024 * 1024)

const _EST_MAX_DEPTH = 6
const _EST_MAX_ITEMS = 512

function _estimate_bytes_rec(val, depth::Int, max_depth::Int, seen::Base.IdSet{Any})::Int
    val === nothing && return 8
    val === missing && return 8
    val isa Symbol && return 16
    (val isa Module || val isa Type) && return 64
    T = typeof(val)
    if isbitstype(T)
        return max(8, sizeof(T))
    end
    if val isa AbstractString
        return 32 + ncodeunits(val)
    end
    if val in seen
        return 0
    end
    push!(seen, val)

    if val isa Array || val isa Memory
        if isbitstype(eltype(val))
            return 64 + sizeof(val)
        end
        n = length(val)
        acc = 64 + n * sizeof(Ptr{Cvoid})
        (depth >= max_depth || n == 0) && return acc
        if n <= _EST_MAX_ITEMS
            for i in eachindex(val)
                isassigned(val, i) || continue
                acc += _estimate_bytes_rec(val[i], depth + 1, max_depth, seen)
            end
        else
            step = max(1, fld(n, _EST_MAX_ITEMS))
            sampled = 0
            sample_sum = 0
            idx = firstindex(val)
            last_idx = lastindex(val)
            while idx <= last_idx && sampled < _EST_MAX_ITEMS
                if isassigned(val, idx)
                    sample_sum += _estimate_bytes_rec(val[idx], depth + 1, max_depth, seen)
                end
                sampled += 1
                idx += step
            end
            if sampled > 0
                acc += round(Int, Float64(sample_sum) * (Float64(n) / Float64(sampled)))
            end
        end
        return acc
    elseif val isa AbstractDict
        n = length(val)
        acc = 128 + n * 16
        (depth >= max_depth || n == 0) && return acc
        seen_items = 0
        sample_sum = 0
        for (k, v) in val
            sample_sum += _estimate_bytes_rec(k, depth + 1, max_depth, seen)
            sample_sum += _estimate_bytes_rec(v, depth + 1, max_depth, seen)
            seen_items += 1
            seen_items >= _EST_MAX_ITEMS && break
        end
        if seen_items > 0
            acc += seen_items < n ?
                round(Int, Float64(sample_sum) * (Float64(n) / Float64(seen_items))) :
                sample_sum
        end
        return acc
    elseif val isa AbstractSet
        n = length(val)
        acc = 96 + n * 8
        (depth >= max_depth || n == 0) && return acc
        seen_items = 0
        sample_sum = 0
        for el in val
            sample_sum += _estimate_bytes_rec(el, depth + 1, max_depth, seen)
            seen_items += 1
            seen_items >= _EST_MAX_ITEMS && break
        end
        if seen_items > 0
            acc += seen_items < n ?
                round(Int, Float64(sample_sum) * (Float64(n) / Float64(seen_items))) :
                sample_sum
        end
        return acc
    elseif val isa NamedTuple
        acc = 64
        depth >= max_depth && return acc + 32 * length(val)
        for v in values(val)
            acc += _estimate_bytes_rec(v, depth + 1, max_depth, seen)
        end
        return acc
    elseif val isa Tuple
        acc = 64
        depth >= max_depth && return acc + 32 * length(val)
        for v in val
            acc += _estimate_bytes_rec(v, depth + 1, max_depth, seen)
        end
        return acc
    end

    acc = 64
    nf = fieldcount(T)
    if depth >= max_depth
        return acc + 32 * nf
    end
    for i in 1:nf
        isdefined(val, i) || continue
        acc += _estimate_bytes_rec(getfield(val, i), depth + 1, max_depth, seen)
    end
    return acc
end

function _estimate_bytes(val; max_depth::Int = _EST_MAX_DEPTH)::Int
    val === nothing && return 64
    seen = Base.IdSet{Any}()
    return max(64, _estimate_bytes_rec(val, 0, max_depth, seen))
end

function _lru_detach!(st::CacheState, entry::CacheEntry)::Nothing
    p = entry.prev
    n = entry.next
    if p !== nothing
        p.next = n
    else
        st.head = n
    end
    if n !== nothing
        n.prev = p
    else
        st.tail = p
    end
    entry.prev = nothing
    entry.next = nothing
    return nothing
end

function _lru_push_front!(st::CacheState, entry::CacheEntry)::Nothing
    entry.prev = nothing
    entry.next = st.head
    if st.head !== nothing
        st.head.prev = entry
    else
        st.tail = entry
    end
    st.head = entry
    return nothing
end

function _lru_move_front!(st::CacheState, entry::CacheEntry)::Nothing
    st.head === entry && return nothing
    _lru_detach!(st, entry)
    _lru_push_front!(st, entry)
    return nothing
end

function _lru_evict_to_locked!(st::CacheState, target_bytes::Int)::Int
    evicted = 0
    while st.total_bytes > target_bytes && st.tail !== nothing
        victim = st.tail
        _lru_detach!(st, victim)
        delete!(st.entries, victim.key)
        st.total_bytes = max(0, st.total_bytes - victim.est_bytes)
        st.evictions += 1
        evicted += 1
    end
    return evicted
end

function _insert_or_update_locked!(st::CacheState, key::String, val, est_bytes::Int)::Nothing
    existing = get(st.entries, key, nothing)
    now_ns = time_ns()
    if existing !== nothing
        st.total_bytes = max(0, st.total_bytes - existing.est_bytes) + est_bytes
        existing.value = val
        existing.est_bytes = est_bytes
        existing.last_access_ns = now_ns
        _lru_move_front!(st, existing)
    else
        entry = CacheEntry(key, val, est_bytes, 0, now_ns, nothing, nothing)
        st.entries[key] = entry
        st.total_bytes += est_bytes
        _lru_push_front!(st, entry)
    end
    return nothing
end

"""
    cache_get(cache::ContentAddressableCache, key::AbstractString)

Look up `key` in `cache`, promoting it to MRU on hit or returning `nothing` on miss.
"""
function cache_get(cache::ContentAddressableCache, key::AbstractString)
    k = String(key)
    return lock(cache.state) do st
        entry = get(st.entries, k, nothing)
        if entry === nothing
            st.misses += 1
            return nothing
        end
        entry.hits += 1
        entry.last_access_ns = time_ns()
        _lru_move_front!(st, entry)
        st.hits += 1
        return entry.value
    end
end

"""
    cache_put!(cache::ContentAddressableCache, key::AbstractString, val; est_bytes=_estimate_bytes(val))

Insert or update `key => val` in `cache`, evicting LRU entries if `max_bytes` is exceeded.
"""
function cache_put!(
    cache::ContentAddressableCache,
    key::AbstractString,
    val;
    est_bytes::Int = _estimate_bytes(val),
)
    k = String(key)
    sz = max(1, est_bytes)
    lock(cache.state) do st
        if st.max_bytes > 0 && sz <= st.max_bytes
            _insert_or_update_locked!(st, k, val, sz)
            _lru_evict_to_locked!(st, st.max_bytes)
        end
    end
    return val
end

function _is_cancel_error(ex)::Bool
    return ex isa FrdcError && ex.code == "env/cancelled"
end

"""
    cache_get_or_load(cache::ContentAddressableCache, key::AbstractString, loader::Function)

Return cached value for `key`, coalescing concurrent misses behind a single `Base.Event`
so `loader()` executes strictly once outside the cache lock. Cancellation errors are
never cached and live in-flight loads survive concurrent `cache_clear!` calls cleanly.
"""
function cache_get_or_load(cache::ContentAddressableCache, key::AbstractString, loader::Function)
    k = String(key)
    cancel_retries = 0
    while true
        found = false
        cached_val = nothing
        flight = nothing
        is_owner = false

        lock(cache.state) do st
            entry = get(st.entries, k, nothing)
            if entry !== nothing
                entry.hits += 1
                entry.last_access_ns = time_ns()
                _lru_move_front!(st, entry)
                st.hits += 1
                cached_val = entry.value
                found = true
            elseif haskey(st.inflight, k)
                flight = st.inflight[k]
                st.coalesced += 1
                st.hits += 1
            else
                st.misses += 1
                flight = _InFlightLoad(Base.Event(), nothing, nothing, st.generation)
                st.inflight[k] = flight
                is_owner = true
            end
        end

        found && return cached_val

        if !is_owner
            wait(flight.done)
            if flight.err !== nothing
                if _is_cancel_error(flight.err) && cancel_retries < 8
                    ctx = ACTIVE_CTX[]
                    ctx !== nothing && check_cancelled!(ctx.cancel)
                    cancel_retries += 1
                    continue
                end
                throw(flight.err)
            end
            return flight.value
        end

        local val
        local sz
        try
            val = loader()
            sz = max(1, _estimate_bytes(val))
        catch ex
            lock(cache.state) do st
                if get(st.inflight, k, nothing) === flight
                    delete!(st.inflight, k)
                end
                flight.err = ex
                notify(flight.done)
            end
            rethrow()
        end

        lock(cache.state) do st
            if get(st.inflight, k, nothing) === flight
                delete!(st.inflight, k)
            end
            if !_is_cancel_error(val) &&
               flight.generation == st.generation &&
               st.max_bytes > 0 &&
               sz <= st.max_bytes
                _insert_or_update_locked!(st, k, val, sz)
                _lru_evict_to_locked!(st, st.max_bytes)
            end
            flight.value = val
            notify(flight.done)
        end
        return val
    end
end

cache_get_or_load(loader::Function, cache::ContentAddressableCache, key::AbstractString) =
    cache_get_or_load(cache, key, loader)

"""
    cache_evict_to!(cache::ContentAddressableCache, max_bytes::Int) -> Int

Evict least-recently-used entries until resident bytes are at most `max_bytes`.
"""
function cache_evict_to!(cache::ContentAddressableCache, max_bytes::Int)::Int
    target = max(0, max_bytes)
    return lock(cache.state) do st
        return _lru_evict_to_locked!(st, target)
    end
end

cache_evict_to!(max_bytes::Int)::Int = cache_evict_to!(GLOBAL_CACHE, max_bytes)

"""
    cache_clear!(cache::ContentAddressableCache=GLOBAL_CACHE) -> Nothing

Remove all cached entries from `cache` while keeping live in-flight singleflight loads intact.
"""
function cache_clear!(cache::ContentAddressableCache = GLOBAL_CACHE)::Nothing
    lock(cache.state) do st
        empty!(st.entries)
        st.head = nothing
        st.tail = nothing
        st.total_bytes = 0
        st.generation += UInt64(1)
    end
    return nothing
end

"""
    cache_stats(cache::ContentAddressableCache=GLOBAL_CACHE) -> Dict{String,Any}

Return a thread-safe snapshot of cache utilization and hit/miss counters.
"""
function cache_stats(cache::ContentAddressableCache = GLOBAL_CACHE)::Dict{String,Any}
    return lock(cache.state) do st
        total = st.hits + st.misses
        return Dict{String,Any}(
            "entries" => length(st.entries),
            "inflight" => length(st.inflight),
            "total_bytes" => st.total_bytes,
            "max_bytes" => st.max_bytes,
            "hits" => st.hits,
            "misses" => st.misses,
            "evictions" => st.evictions,
            "coalesced" => st.coalesced,
            "hit_rate" => total > 0 ? Float64(st.hits) / Float64(total) : 0.0,
        )
    end
end
