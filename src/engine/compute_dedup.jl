# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _DEDUP_IGNORED_KEYS = ("save", "save_plot", "out", "overwrite")
const _DEDUP_HANDLE_ARRAY_NAMES = (:handles, :members, :forecasts, :models, :paths, :files)
const _DEDUP_DIRECT_HASH_MAX_BYTES = 4 * 1024 * 1024
const _FILE_DIGEST_CACHE_MAX = 4096
const _FILE_DIGEST_CACHE = Base.Lockable(Dict{Tuple{String,String},String}(), ReentrantLock())

function _stat_file_digest(resolved::String)::String
    filesize(resolved) <= _DEDUP_DIRECT_HASH_MAX_BYTES && return _file_sha256(resolved)
    ck = (resolved, _stat_fingerprint(resolved))
    cached = lock(d -> get(d, ck, nothing), _FILE_DIGEST_CACHE)
    cached !== nothing && return cached
    digest = _file_sha256(resolved)
    lock(_FILE_DIGEST_CACHE) do d
        length(d) >= _FILE_DIGEST_CACHE_MAX && empty!(d)
        d[ck] = digest
    end
    return digest
end

mutable struct _DedupEntry
    key::String
    value::Any
    stderr_text::String
    warnings::Vector{String}
    est_bytes::Int
    created_ns::UInt64
    last_access_ns::UInt64
    hits::Int
    prev::Union{Nothing,_DedupEntry}
    next::Union{Nothing,_DedupEntry}
end

mutable struct _ComputeFlight
    done::Base.Event
    active_waiters::Int
    flight_cancel::CancellationToken
    result::Any
    err::Any
    stderr_text::String
    warnings::Vector{String}
    has_result::Bool
    generation::UInt64
end

mutable struct _DedupState
    entries::Dict{String,_DedupEntry}
    inflight::Dict{String,_ComputeFlight}
    head::Union{Nothing,_DedupEntry}
    tail::Union{Nothing,_DedupEntry}
    total_bytes::Int
    max_bytes::Int
    ttl_ns::UInt64
    hits::Int
    misses::Int
    coalesced::Int
    evictions::Int
    generation::UInt64
end

"""
    ComputeDedupCache(; max_bytes = 128 * 1024 * 1024, ttl_seconds = 60.0)

Thread-safe, `Base.Lockable` semantic compute singleflight table and bounded
TTL+LRU memo ring for pure econometric computations.
"""
struct ComputeDedupCache
    state::Base.Lockable{_DedupState,ReentrantLock}
end

function ComputeDedupCache(; max_bytes::Int = 128 * 1024 * 1024, ttl_seconds::Float64 = 60.0)
    ttl_ns = ttl_seconds <= 0.0 ? UInt64(0) : round(UInt64, ttl_seconds * 1.0e9)
    st = _DedupState(
        Dict{String,_DedupEntry}(), Dict{String,_ComputeFlight}(),
        nothing, nothing, 0, max(0, max_bytes), ttl_ns, 0, 0, 0, 0, UInt64(0),
    )
    return ComputeDedupCache(Base.Lockable(st, ReentrantLock()))
end

const GLOBAL_COMPUTE_DEDUP = ComputeDedupCache(; max_bytes = 128 * 1024 * 1024, ttl_seconds = 60.0)

function _dedup_detach!(st::_DedupState, e::_DedupEntry)::Nothing
    p, n = e.prev, e.next
    p !== nothing ? (p.next = n) : (st.head = n)
    n !== nothing ? (n.prev = p) : (st.tail = p)
    e.prev = nothing; e.next = nothing
    return nothing
end

function _dedup_push_front!(st::_DedupState, e::_DedupEntry)::Nothing
    e.prev = nothing; e.next = st.head
    st.head !== nothing ? (st.head.prev = e) : (st.tail = e)
    st.head = e
    return nothing
end

function _dedup_move_front!(st::_DedupState, e::_DedupEntry)::Nothing
    st.head === e && return nothing
    _dedup_detach!(st, e); _dedup_push_front!(st, e)
    return nothing
end

function _dedup_evict_to_locked!(st::_DedupState, target_bytes::Int)::Int
    evicted = 0
    while st.total_bytes > target_bytes && st.tail !== nothing
        victim = st.tail
        _dedup_detach!(st, victim)
        delete!(st.entries, victim.key)
        st.total_bytes = max(0, st.total_bytes - victim.est_bytes)
        st.evictions += 1; evicted += 1
    end
    return evicted
end

function _dedup_insert_locked!(
    st::_DedupState, key::String, val, stderr_text::String, warnings::Vector{String}, est_bytes::Int,
)::Nothing
    existing = get(st.entries, key, nothing)
    now_ns = time_ns()
    if existing !== nothing
        st.total_bytes = max(0, st.total_bytes - existing.est_bytes) + est_bytes
        existing.value = val; existing.stderr_text = stderr_text; existing.warnings = warnings; existing.est_bytes = est_bytes
        existing.created_ns = now_ns; existing.last_access_ns = now_ns
        _dedup_move_front!(st, existing)
    else
        entry = _DedupEntry(key, val, stderr_text, warnings, est_bytes, now_ns, now_ns, 0, nothing, nothing)
        st.entries[key] = entry; st.total_bytes += est_bytes
        _dedup_push_front!(st, entry)
    end
    return nothing
end

_dedup_insert_locked!(st::_DedupState, key::String, val, stderr_text::String, est_bytes::Int)::Nothing =
    _dedup_insert_locked!(st, key, val, stderr_text, String[], est_bytes)

_dedup_insert_locked!(st::_DedupState, key::String, val, est_bytes::Int)::Nothing =
    _dedup_insert_locked!(st, key, val, "", String[], est_bytes)

@inline _sha_tag!(ctx::SHA.SHA256_CTX, tag::UInt8) = (SHA.update!(ctx, UInt8[tag]); nothing)
@inline _sha_u64!(ctx::SHA.SHA256_CTX, v::UInt64) = (SHA.update!(ctx, UInt8[(v >> 56) & 0xff, (v >> 48) & 0xff, (v >> 40) & 0xff, (v >> 32) & 0xff, (v >> 24) & 0xff, (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff]); nothing)

function _sha_str!(ctx::SHA.SHA256_CTX, s::AbstractString)::Nothing
    bytes = codeunits(String(s))
    _sha_u64!(ctx, UInt64(length(bytes)))
    isempty(bytes) || SHA.update!(ctx, Vector{UInt8}(bytes))
    return nothing
end

function _sha_val!(ctx::SHA.SHA256_CTX, val)::Nothing
    if val === nothing
        _sha_tag!(ctx, 0x00)
    elseif val isa Missing
        _sha_tag!(ctx, 0x01)
    elseif val isa Bool
        _sha_tag!(ctx, 0x02); _sha_tag!(ctx, val ? 0x01 : 0x00)
    elseif val isa Integer
        _sha_tag!(ctx, 0x03); _sha_str!(ctx, string(val))
    elseif val isa AbstractFloat
        xf = Float64(val)
        bits = isnan(xf) ? UInt64(0x7ff8000000000000) : reinterpret(UInt64, xf == 0.0 ? 0.0 : xf)
        _sha_tag!(ctx, 0x04); _sha_u64!(ctx, bits)
    elseif val isa AbstractString
        _sha_tag!(ctx, 0x05); _sha_str!(ctx, val)
    elseif val isa Symbol
        _sha_tag!(ctx, 0x06); _sha_str!(ctx, String(val))
    elseif val isa AbstractVector || val isa Tuple
        _sha_tag!(ctx, 0x07); _sha_u64!(ctx, UInt64(length(val)))
        for el in val; _sha_val!(ctx, el); end
    elseif val isa AbstractDict
        _sha_tag!(ctx, 0x08)
        items = sort!(Tuple{String,Any}[(string(k), v) for (k, v) in pairs(val)]; by = first)
        _sha_u64!(ctx, UInt64(length(items)))
        for (k, v) in items; _sha_str!(ctx, k); _sha_val!(ctx, v); end
    elseif val isa NamedTuple
        _sha_tag!(ctx, 0x09)
        ks = sort!(String[string(k) for k in keys(val)])
        _sha_u64!(ctx, UInt64(length(ks)))
        for k in ks; _sha_str!(ctx, k); _sha_val!(ctx, getfield(val, Symbol(k))); end
    else
        _sha_tag!(ctx, 0x0a); _sha_str!(ctx, string(typeof(val))); _sha_str!(ctx, string(val))
    end
    return nothing
end

function _looks_like_file_or_ref(raw_str::AbstractString)::Bool
    s = strip(String(raw_str))
    isempty(s) && return false
    (startswith(s, "\$") || startswith(s, ":")) && return true
    (contains(s, '#') || contains(s, '/') || contains(s, '\\')) && return true
    low = lowercase(s)
    return any(ext -> endswith(low, ext), (".jld2", ".csv", ".tsv", ".json", ".jl", ".txt", ".parquet"))
end

function _dedup_input_digest(ptype::Symbol, raw_str::AbstractString, ctx::ExecutionContext)::Union{Nothing,String}
    s = strip(String(raw_str))
    isempty(s) && return "lit:"
    startswith(s, ":") && return "lit:" * s
    if startswith(s, "\$")
        body = ncodeunits(s) >= 2 ? s[2:end] : ""
        isempty(body) && return nothing
        dot_idx = findfirst('.', body)
        base_id = dot_idx === nothing ? body : String(body[1:prevind(body, dot_idx)])
        isempty(base_id) && return nothing
        found, val = lock(ctx.arena.store) do d
            entry = get(d, base_id, nothing)
            entry === nothing ? (false, nothing) : (true, entry[1])
        end
        found || return nothing
        return "arena:" * string(objectid(ctx.arena); base = 16) * ":" *
            string(objectid(val); base = 16) * ":" * s
    end
    path_part, key_part = s, nothing
    if ptype === :handle
        hash_idx = findfirst('#', s)
        if hash_idx !== nothing
            path_part = String(s[1:prevind(s, hash_idx)])
            key_part = String(s[nextind(s, hash_idx):end])
        end
    end
    resolved = try resolve_confined_path(path_part, ctx) catch; return nothing end
    isfile(resolved) || return nothing
    return try
        _with_file_read_lock(resolved) do
            isfile(resolved) || return nothing
            if ptype === :handle && key_part !== nothing && endswith(lowercase(resolved), ".jld2")
                info = _cached_model_info(resolved, _stat_fingerprint(resolved))
                ed = _extract_entry_digest(info, key_part)
                return isempty(ed) ? nothing : ("entry:" * key_part * ":" * ed)
            end
            return "file:" * _stat_file_digest(resolved)
        end
    catch
        return nothing
    end
end

"""
    compute_dedup_key(spec::OpSpec, params::AbstractDict, ctx::ExecutionContext) -> Union{Nothing,String}

Compute a deterministic SHA-256 semantic cache key for pure compute operation `spec`,
hashing `spec.id`, canonical sorted parameters (excluding output-only keys `save`,
`save_plot`, `out`, `overwrite`), `ctx.cwd`, `ctx.data_root`, `ctx.seed`, input
`:handle`/`:path`/handle-array content digests (including live `ctx.arena` identity),
`FRDC_VERSION`, and `MEMS_VERSION`. Returns `nothing` when `!spec.pure_compute` or an
input file/handle/arena reference cannot be resolved.
"""
function compute_dedup_key(spec::OpSpec, params::AbstractDict, ctx::ExecutionContext)::Union{Nothing,String}
    spec.pure_compute || return nothing
    param_specs = Dict{String,ParamSpec}()
    for p in spec.params
        sname = string(p.name)
        param_specs[sname] = p
        param_specs[replace(sname, "_" => "-")] = p
    end

    entries = Tuple{String,Any}[]
    for (k, v) in pairs(params)
        canon = replace(string(k), "-" => "_")
        canon in _DEDUP_IGNORED_KEYS && continue
        push!(entries, (canon, v))
    end
    sort!(entries; by = first)

    sha_ctx = SHA.SHA256_CTX()
    _sha_str!(sha_ctx, "v1"); _sha_str!(sha_ctx, spec.id)
    _sha_str!(sha_ctx, FRDC_VERSION); _sha_str!(sha_ctx, MEMS_VERSION)
    _sha_str!(sha_ctx, ctx.cwd); _sha_str!(sha_ctx, something(ctx.data_root, ""))
    _sha_u64!(sha_ctx, ctx.seed); _sha_u64!(sha_ctx, UInt64(length(entries)))

    for (k, v) in entries
        _sha_str!(sha_ctx, k)
        ps = get(param_specs, k, nothing)
        if ps !== nothing && ps.type in (:handle, :path) && v isa AbstractString
            dig = _dedup_input_digest(ps.type, v, ctx)
            dig === nothing && return nothing
            _sha_tag!(sha_ctx, 0x20); _sha_str!(sha_ctx, dig)
        elseif ps !== nothing && ps.type === :handle_or_json && v isa AbstractString
            dig = _dedup_input_digest(:handle, v, ctx)
            if dig !== nothing
                _sha_tag!(sha_ctx, 0x20); _sha_str!(sha_ctx, dig)
            elseif startswith(strip(String(v)), "\$")
                return nothing
            else
                _sha_val!(sha_ctx, v)
            end
        elseif ps !== nothing && ps.type === :array_string && (v isa AbstractVector || v isa Tuple)
            is_handle_arr = ps.name in _DEDUP_HANDLE_ARRAY_NAMES
            _sha_tag!(sha_ctx, 0x21); _sha_u64!(sha_ctx, UInt64(length(v)))
            for el in v
                if el isa AbstractString
                    if is_handle_arr
                        dig = _dedup_input_digest(:handle, el, ctx)
                        dig === nothing && return nothing
                        _sha_tag!(sha_ctx, 0x20); _sha_str!(sha_ctx, dig)
                    elseif _looks_like_file_or_ref(el)
                        dig = _dedup_input_digest(:handle, el, ctx)
                        if dig !== nothing
                            _sha_tag!(sha_ctx, 0x20); _sha_str!(sha_ctx, dig)
                        elseif startswith(strip(String(el)), "\$")
                            return nothing
                        else
                            _sha_val!(sha_ctx, el)
                        end
                    else
                        _sha_val!(sha_ctx, el)
                    end
                else
                    _sha_val!(sha_ctx, el)
                end
            end
        elseif ps !== nothing && ps.type === :json && (ps.name in _DEDUP_HANDLE_ARRAY_NAMES) && (v isa AbstractVector || v isa Tuple)
            _sha_tag!(sha_ctx, 0x21); _sha_u64!(sha_ctx, UInt64(length(v)))
            for el in v
                if el isa AbstractString && _looks_like_file_or_ref(el)
                    dig = _dedup_input_digest(:handle, el, ctx)
                    if dig !== nothing
                        _sha_tag!(sha_ctx, 0x20); _sha_str!(sha_ctx, dig)
                    elseif startswith(strip(String(el)), "\$")
                        return nothing
                    else
                        _sha_val!(sha_ctx, el)
                    end
                else
                    _sha_val!(sha_ctx, el)
                end
            end
        else
            _sha_val!(sha_ctx, v)
        end
    end
    return "cdedup:" * bytes2hex(SHA.digest!(sha_ctx))
end

@inline _invoke_dedup_fn(f::Function, run_ctx::ExecutionContext) =
    applicable(f, run_ctx) ? f(run_ctx) : f()

function _dedup_write_stderr!(ctx::ExecutionContext, text::String)::Nothing
    isempty(text) && return nothing
    lock(_stderr_lock_for(ctx.stderr_io)) do
        write(ctx.stderr_io, text)
    end
    return nothing
end

function _dedup_replay_warnings!(ctx::ExecutionContext, warns::Vector{String}, stderr_text::String)::Nothing
    for w in warns
        record_warning!(ctx, w)
    end
    _dedup_write_stderr!(ctx, stderr_text)
    return nothing
end

function _run_dedup_flight!(
    dedup::ComputeDedupCache, key::String, flight::_ComputeFlight,
    f::Function, flight_ctx::ExecutionContext,
)::Nothing
    try
        val = with_execution_context(flight_ctx) do
            return _invoke_dedup_fn(f, flight_ctx)
        end
        flight_warns = take_warnings!(flight_ctx; strip_stderr = false)
        stderr_text = take_stderr_string!(flight_ctx)
        is_err_env = (val isa Envelope && val.status == "error")
        should_cache = !is_err_env && !_is_cancel_error(val) && !is_cancelled(flight.flight_cancel)
        warns_bytes = isempty(flight_warns) ? 0 : sum(sizeof, flight_warns)
        sz = should_cache ? max(1, _estimate_bytes(val) + sizeof(stderr_text) + warns_bytes) : 0
        lock(dedup.state) do st
            get(st.inflight, key, nothing) === flight && delete!(st.inflight, key)
            if should_cache && flight.generation == st.generation && st.max_bytes > 0 && sz <= st.max_bytes
                _dedup_insert_locked!(st, key, val, stderr_text, flight_warns, sz)
                _dedup_evict_to_locked!(st, st.max_bytes)
            end
            flight.result = val; flight.stderr_text = stderr_text; flight.warnings = flight_warns; flight.has_result = true
            notify(flight.done)
        end
    catch ex
        flight_warns = try take_warnings!(flight_ctx; strip_stderr = false) catch; String[] end
        stderr_text = try take_stderr_string!(flight_ctx) catch; "" end
        lock(dedup.state) do st
            get(st.inflight, key, nothing) === flight && delete!(st.inflight, key)
            flight.err = ex; flight.stderr_text = stderr_text; flight.warnings = flight_warns
            notify(flight.done)
        end
    end
    return nothing
end

function _leave_flight_cancelled!(dedup::ComputeDedupCache, key::String, flight::_ComputeFlight, ctx::ExecutionContext)::Nothing
    should_cancel = lock(dedup.state) do st
        flight.active_waiters = max(0, flight.active_waiters - 1)
        if flight.active_waiters == 0
            get(st.inflight, key, nothing) === flight && delete!(st.inflight, key)
            return true
        end
        return false
    end
    if should_cancel
        reason = cancel_reason(ctx.cancel)
        cancel!(flight.flight_cancel, isempty(reason) ? "all waiters cancelled" : reason)
    end
    return nothing
end

function _wait_for_flight(dedup::ComputeDedupCache, key::String, flight::_ComputeFlight, ctx::ExecutionContext)
    if is_cancelled(ctx.cancel)
        _leave_flight_cancelled!(dedup, key, flight, ctx); check_cancelled!(ctx.cancel)
    end
    if !flight.done.set
        wake = Base.Event(true)
        relay = Threads.@spawn (wait(flight.done); notify(wake))
        while !flight.done.set
            if is_cancelled(ctx.cancel)
                _leave_flight_cancelled!(dedup, key, flight, ctx); check_cancelled!(ctx.cancel)
            end
            timer = Timer(_ -> notify(wake), 0.005)
            try
                (!flight.done.set && !is_cancelled(ctx.cancel)) && wait(wake)
            finally
                close(timer)
            end
        end
        try wait(relay) catch; end
    end
    _dedup_replay_warnings!(ctx, flight.warnings, flight.stderr_text)
    flight.err !== nothing && throw(flight.err)
    return flight.result
end

"""
    with_compute_dedup(f::Function, spec::OpSpec, params::AbstractDict, ctx::ExecutionContext; dedup = GLOBAL_COMPUTE_DEDUP)

Execute pure compute `f(run_ctx)` (or `f()`) with semantic singleflight coalescing,
waiter-refcounted cancellation isolation, and bounded TTL+LRU memoization.
Non-pure operations bypass deduplication and run directly.
"""
function with_compute_dedup(
    f::Function, spec::OpSpec, params::AbstractDict, ctx::ExecutionContext;
    dedup::ComputeDedupCache = GLOBAL_COMPUTE_DEDUP,
)
    key = compute_dedup_key(spec, params, ctx)
    key === nothing && return _invoke_dedup_fn(f, ctx)
    check_cancelled!(ctx.cancel)

    status, cached_val, cached_stderr, cached_warns, flight = lock(dedup.state) do st
        entry = get(st.entries, key, nothing)
        if entry !== nothing
            now_ns = time_ns()
            if st.ttl_ns > UInt64(0) && (now_ns - entry.created_ns) > st.ttl_ns
                _dedup_detach!(st, entry); delete!(st.entries, key)
                st.total_bytes = max(0, st.total_bytes - entry.est_bytes); st.evictions += 1
            else
                entry.hits += 1; entry.last_access_ns = now_ns
                _dedup_move_front!(st, entry); st.hits += 1
                return (:hit, entry.value, entry.stderr_text, entry.warnings, nothing)
            end
        end
        existing = get(st.inflight, key, nothing)
        if existing !== nothing && existing.active_waiters > 0 && !is_cancelled(existing.flight_cancel)
            existing.active_waiters += 1; st.coalesced += 1; st.hits += 1
            return (:join, nothing, "", String[], existing)
        end
        st.misses += 1
        nf = _ComputeFlight(Base.Event(), 1, CancellationToken(), nothing, nothing, "", String[], false, st.generation)
        st.inflight[key] = nf
        return (:lead, nothing, "", String[], nf)
    end

    if status === :hit
        _dedup_replay_warnings!(ctx, cached_warns, cached_stderr)
        return cached_val
    end
    fl = flight::_ComputeFlight
    if status === :lead
        flight_ctx = child_context(ctx; cancel = fl.flight_cancel)
        try
            Threads.@spawn _run_dedup_flight!(dedup, key, fl, f, flight_ctx)
        catch ex
            lock(dedup.state) do st
                get(st.inflight, key, nothing) === fl && delete!(st.inflight, key)
                fl.err = ex; notify(fl.done)
            end
            rethrow()
        end
    end
    return _wait_for_flight(dedup, key, fl, ctx)
end

with_compute_dedup(
    spec::OpSpec, params::AbstractDict, ctx::ExecutionContext, f::Function;
    dedup::ComputeDedupCache = GLOBAL_COMPUTE_DEDUP,
) = with_compute_dedup(f, spec, params, ctx; dedup = dedup)

"""
    compute_dedup_stats(dedup::ComputeDedupCache = GLOBAL_COMPUTE_DEDUP) -> Dict{String,Any}

Return a thread-safe telemetry snapshot of the semantic compute deduplication cache.
"""
function compute_dedup_stats(dedup::ComputeDedupCache = GLOBAL_COMPUTE_DEDUP)::Dict{String,Any}
    return lock(dedup.state) do st
        total = st.hits + st.misses
        return Dict{String,Any}(
            "entries" => length(st.entries), "inflight" => length(st.inflight),
            "total_bytes" => st.total_bytes, "bytes" => st.total_bytes,
            "max_bytes" => st.max_bytes, "ttl_seconds" => Float64(st.ttl_ns) / 1.0e9,
            "hits" => st.hits, "misses" => st.misses,
            "coalesced" => st.coalesced, "evictions" => st.evictions,
            "hit_rate" => total > 0 ? Float64(st.hits) / Float64(total) : 0.0,
        )
    end
end

"""
    compute_dedup_clear!(dedup::ComputeDedupCache = GLOBAL_COMPUTE_DEDUP) -> Nothing

Clear all memoized entries from `dedup` while leaving live in-flight computes intact.
"""
function compute_dedup_clear!(dedup::ComputeDedupCache = GLOBAL_COMPUTE_DEDUP)::Nothing
    lock(dedup.state) do st
        empty!(st.entries); st.head = nothing; st.tail = nothing
        st.total_bytes = 0; st.generation += UInt64(1)
    end
    return nothing
end
