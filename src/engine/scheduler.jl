# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _BLAS_INIT = Base.OncePerProcess{Bool}(() -> (LinearAlgebra.BLAS.set_num_threads(1); true))
const _COMPUTE_SEM = Base.OncePerProcess{Base.Semaphore}(
    () -> Base.Semaphore(max(1, Threads.nthreads(:default))),
)
const _IN_COMPUTE_SLOT = Base.ScopedValues.ScopedValue(false)
const _SOLO_PARALLEL_HINT = Base.ScopedValues.ScopedValue{Union{Nothing,Bool}}(nothing)

"""
    SchedulerState

Synchronized counters tracking active compute tasks and total executed requests.
"""
mutable struct SchedulerState
    active_compute::Int
    total_requests::Int
    max_concurrent::Int
end

const GLOBAL_SCHEDULER = Base.Lockable(
    SchedulerState(0, 0, max(1, Threads.nthreads(:default))),
    ReentrantLock(),
)

function _has_scoped_parallel_region()::Bool
    isdefined(MEM, :_IN_PARALLEL_REGION) || return false
    return getfield(MEM, :_IN_PARALLEL_REGION) isa Base.ScopedValues.ScopedValue
end

"""
    with_compute_slot(f; solo_parallel=nothing)

Execute compute workload `f()` under single-threaded BLAS pinning, bounded admission
control sized to the `:default` threadpool, reentrant nesting protection, and dynamic
`MacroEconometricModels._IN_PARALLEL_REGION` coordination:
- `solo_parallel === true` (or scoped `_SOLO_PARALLEL_HINT` is `true`): binds
  `MEM._IN_PARALLEL_REGION => (active >= 2)`, permitting solo multi-threaded bursts.
- `solo_parallel === false` (or scoped `_SOLO_PARALLEL_HINT` is `false`): binds
  `MEM._IN_PARALLEL_REGION => true` to prevent cross-worker CPU oversubscription.
- `solo_parallel === nothing` (default): preserves `active >= 2` when no hint is active.
"""
function with_compute_slot(f; solo_parallel::Union{Nothing,Bool} = nothing)
    _BLAS_INIT()
    if _IN_COMPUTE_SLOT[]
        return f()
    end
    sem = _COMPUTE_SEM()
    Base.acquire(sem)
    try
        max_conc = max(1, Threads.nthreads(:default))
        active = lock(GLOBAL_SCHEDULER) do st
            st.active_compute += 1
            st.total_requests += 1
            st.max_concurrent = max_conc
            return st.active_compute
        end
        eff_solo = solo_parallel === nothing ? _SOLO_PARALLEL_HINT[] : solo_parallel
        in_parallel = eff_solo === false ? true : (active >= 2)
        try
            return Base.ScopedValues.@with _IN_COMPUTE_SLOT => true begin
                if _has_scoped_parallel_region()
                    Base.ScopedValues.@with MEM._IN_PARALLEL_REGION => in_parallel begin
                        f()
                    end
                else
                    f()
                end
            end
        finally
            lock(GLOBAL_SCHEDULER) do st
                st.active_compute = max(0, st.active_compute - 1)
            end
        end
    finally
        Base.release(sem)
    end
end

"""
    scheduler_stats() -> Dict{String,Any}

Return a snapshot of scheduler activity and threadpool configuration.
"""
function scheduler_stats()::Dict{String,Any}
    max_conc = max(1, Threads.nthreads(:default))
    return lock(GLOBAL_SCHEDULER) do st
        st.max_concurrent = max_conc
        return Dict{String,Any}(
            "active_compute" => st.active_compute,
            "total_requests" => st.total_requests,
            "max_concurrent" => max_conc,
            "default_threads" => Threads.nthreads(:default),
            "interactive_threads" => Threads.nthreads(:interactive),
            "blas_threads" => LinearAlgebra.BLAS.get_num_threads(),
        )
    end
end
