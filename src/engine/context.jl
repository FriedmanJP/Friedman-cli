# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _REQ_COUNTER = Threads.Atomic{UInt64}(0)

function _next_request_id()::String
    n = Threads.atomic_add!(_REQ_COUNTER, UInt64(1)) + UInt64(1)
    return "req-" * string(n)
end

function _normalize_seed(seed::Integer)::UInt64
    return seed < 0 ? reinterpret(UInt64, Int64(seed)) : UInt64(seed)
end

function _normalize_data_root(raw::Union{Nothing,AbstractString})::Union{Nothing,String}
    raw === nothing && return nothing
    s = strip(String(raw))
    return isempty(s) ? nothing : s
end

function _sanitize_agent_id(raw::AbstractString)::String
    cleaned = replace(strip(String(raw)), r"[^A-Za-z0-9_.-]" => "_")
    cleaned = replace(cleaned, ".." => "_")
    cleaned = lstrip(cleaned, '.')
    isempty(cleaned) && return "default"
    return ncodeunits(cleaned) > 48 ? String(first(cleaned, 48)) : cleaned
end

function _default_agent_id(env::AbstractDict)::String
    raw = get(env, "FRDC_AGENT_ID", "")
    s = strip(String(raw))
    return isempty(s) ? "default" : _sanitize_agent_id(s)
end

function _safe_pwd()::String
    try
        return pwd()
    catch
        if Sys.iswindows()
            try
                return homedir()
            catch
            end
        end
        return "/"
    end
end

"""
    ExecutionContext

Immutable per-request runtime state propagated across tasks via `Base.ScopedValues`.
Eliminates all process-global mutable flags, stdio redirection, `cd()`, `ENV` mutation,
and global RNG seeding.
"""
struct ExecutionContext
    request_id::String
    stdout_io::IOBuffer
    stderr_io::IOBuffer
    rng::Random.Xoshiro
    seed::UInt64
    cwd::String
    data_root::Union{Nothing,String}
    env::Dict{String,String}
    cancel::CancellationToken
    arena::ObjectArena
    format::Symbol
    table_layout::Symbol
    detail::Symbol
    wire_precision::Union{Nothing,Int}
    pillar_mask::UInt16
    log_level::Logging.LogLevel
    started_ns::UInt64
    agent_id::String
    max_output_bytes::Union{Nothing,Int}
    unsafe_allow_heavy::Bool
    progress_cb::Union{Nothing,Function}
end

function ExecutionContext(;
    request_id::AbstractString = _next_request_id(),
    stdout_io::IOBuffer = IOBuffer(),
    stderr_io::IOBuffer = IOBuffer(),
    seed::Integer = UInt64(42),
    rng::Union{Nothing,Random.Xoshiro} = nothing,
    cwd::AbstractString = _safe_pwd(),
    data_root::Union{Nothing,AbstractString} = get(ENV, "FRDC_DATA_ROOT", nothing),
    env::AbstractDict{<:AbstractString,<:AbstractString} = ENV,
    cancel::CancellationToken = CancellationToken(),
    arena::ObjectArena = ObjectArena(),
    format::Symbol = :json,
    table_layout::Symbol = :columnar,
    detail::Symbol = :full,
    wire_precision::Union{Nothing,Int} = nothing,
    pillar_mask::UInt16 = UInt16(0x0fff),
    log_level::Logging.LogLevel = Logging.Warn,
    started_ns::UInt64 = time_ns(),
    agent_id::AbstractString = _default_agent_id(env),
    max_output_bytes::Union{Nothing,Int} = nothing,
    unsafe_allow_heavy::Bool = false,
    progress_cb::Union{Nothing,Function} = nothing,
)
    seed_u64 = _normalize_seed(seed)
    task_rng = rng === nothing ? Random.Xoshiro(seed_u64) : rng
    env_snap = Dict{String,String}(String(k) => String(v) for (k, v) in env)
    eff_agent = isempty(strip(String(agent_id))) ? "default" : String(agent_id)
    return ExecutionContext(
        String(request_id),
        stdout_io,
        stderr_io,
        task_rng,
        seed_u64,
        String(cwd),
        _normalize_data_root(data_root),
        env_snap,
        cancel,
        arena,
        format,
        table_layout,
        detail,
        wire_precision,
        pillar_mask,
        log_level,
        started_ns,
        eff_agent,
        max_output_bytes,
        unsafe_allow_heavy,
        progress_cb,
    )
end

function child_context(
    ctx::ExecutionContext;
    request_id::AbstractString = ctx.request_id,
    seed::Integer = ctx.seed,
    cancel::CancellationToken = ctx.cancel,
    arena::ObjectArena = ctx.arena,
    format::Symbol = ctx.format,
    table_layout::Symbol = ctx.table_layout,
    detail::Symbol = ctx.detail,
    wire_precision::Union{Nothing,Int} = ctx.wire_precision,
    pillar_mask::UInt16 = ctx.pillar_mask,
    log_level::Logging.LogLevel = ctx.log_level,
    agent_id::AbstractString = ctx.agent_id,
    max_output_bytes::Union{Nothing,Int} = ctx.max_output_bytes,
    unsafe_allow_heavy::Bool = ctx.unsafe_allow_heavy,
    progress_cb::Union{Nothing,Function} = ctx.progress_cb,
)::ExecutionContext
    seed_u64 = _normalize_seed(seed)
    eff_agent = isempty(strip(String(agent_id))) ? "default" : String(agent_id)
    return ExecutionContext(
        String(request_id),
        IOBuffer(),
        IOBuffer(),
        Random.Xoshiro(seed_u64),
        seed_u64,
        ctx.cwd,
        ctx.data_root,
        ctx.env,
        cancel,
        arena,
        format,
        table_layout,
        detail,
        wire_precision,
        pillar_mask,
        log_level,
        time_ns(),
        eff_agent,
        max_output_bytes,
        unsafe_allow_heavy,
        progress_cb,
    )
end

const ACTIVE_CTX = Base.ScopedValues.ScopedValue{Union{Nothing,ExecutionContext}}(nothing)

"""
    current_ctx() -> ExecutionContext

Return the active task-scoped `ExecutionContext`, or construct a fresh default context
when called outside `with_execution_context`.
"""
function current_ctx()::ExecutionContext
    ctx = ACTIVE_CTX[]
    return ctx === nothing ? ExecutionContext() : ctx
end

const _STDERR_LOCKS = ntuple(_ -> ReentrantLock(), 32)

@inline function _stderr_lock_for(io::IOBuffer)::ReentrantLock
    return _STDERR_LOCKS[Int(mod1(objectid(io), UInt(32)))]
end

struct _ContextLogger <: Logging.AbstractLogger
    ctx::ExecutionContext
end

Logging.min_enabled_level(l::_ContextLogger) = l.ctx.log_level
Logging.shouldlog(l::_ContextLogger, level, _mod, _grp, _id) = level >= l.ctx.log_level
Logging.catch_exceptions(::_ContextLogger) = true

function Logging.handle_message(
    l::_ContextLogger,
    level::Logging.LogLevel,
    msg,
    _mod,
    _grp,
    _id,
    _file,
    _line;
    kwargs...,
)
    s = strip(string(msg))
    isempty(s) && return nothing
    prefix = level >= Logging.Error ? "Error: " : (level >= Logging.Warn ? "Warning: " : "")
    lock(_stderr_lock_for(l.ctx.stderr_io)) do
        print(l.ctx.stderr_io, prefix, s, '\n')
    end
    return nothing
end

"""
    take_stderr_string!(ctx::ExecutionContext) -> String

Synchronously drain and return buffered stderr output from `ctx.stderr_io`.
"""
function take_stderr_string!(ctx::ExecutionContext)::String
    return lock(_stderr_lock_for(ctx.stderr_io)) do
        return String(take!(ctx.stderr_io))
    end
end

"""
    with_execution_context(f, ctx::ExecutionContext)

Bind `ACTIVE_CTX => ctx`, `MacroEconometricModels.with_log_level(ctx.log_level)`, and
a task-local stderr logger for the dynamic extent of `f`.
"""
function with_execution_context(f, ctx::ExecutionContext)
    return Base.ScopedValues.@with ACTIVE_CTX => ctx begin
        MEM.with_log_level(ctx.log_level) do
            Logging.with_logger(_ContextLogger(ctx)) do
                if applicable(f)
                    f()
                else
                    f(ctx)
                end
            end
        end
    end
end

"""
    elapsed_ms(ctx::ExecutionContext) -> Float64

Return elapsed wall-clock milliseconds since `ctx.started_ns`.
"""
function elapsed_ms(ctx::ExecutionContext)::Float64
    return Float64(time_ns() - ctx.started_ns) / 1.0e6
end
