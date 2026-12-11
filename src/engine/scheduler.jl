# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _BLAS_INIT = Base.OncePerProcess{Bool}(() -> (LinearAlgebra.BLAS.set_num_threads(1); true))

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
    with_compute_slot(f)

Execute compute workload `f()` under single-threaded BLAS pinning and dynamic
`MacroEconometricModels._IN_PARALLEL_REGION` coordination (`false` when solo, `true`
when 2 or more compute tasks overlap).
"""
function with_compute_slot(f)
    _BLAS_INIT()
    active = lock(GLOBAL_SCHEDULER) do st
        st.active_compute += 1
        st.total_requests += 1
        return st.active_compute
    end
    try
        if _has_scoped_parallel_region()
            return Base.ScopedValues.@with MEM._IN_PARALLEL_REGION => (active >= 2) begin
                f()
            end
        else
            return f()
        end
    finally
        lock(GLOBAL_SCHEDULER) do st
            st.active_compute = max(0, st.active_compute - 1)
        end
    end
end

"""
    scheduler_stats() -> Dict{String,Any}

Return a snapshot of scheduler activity and threadpool configuration.
"""
function scheduler_stats()::Dict{String,Any}
    return lock(GLOBAL_SCHEDULER) do st
        return Dict{String,Any}(
            "active_compute" => st.active_compute,
            "total_requests" => st.total_requests,
            "max_concurrent" => st.max_concurrent,
            "default_threads" => Threads.nthreads(:default),
            "interactive_threads" => Threads.nthreads(:interactive),
            "blas_threads" => LinearAlgebra.BLAS.get_num_threads(),
        )
    end
end
