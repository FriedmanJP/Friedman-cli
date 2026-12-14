# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _DISTRIBUTED_UUID = Base.UUID("8ba89e20-285c-5b6f-9357-94700520ee1b")
const _DISTRIBUTED_PKGID = Base.PkgId(_DISTRIBUTED_UUID, "Distributed")
const _MEMS_UUID = Base.UUID("14a6ec33-bcac-448e-845f-2fb6769698f1")
const _MEMS_PKGID = Base.PkgId(_MEMS_UUID, "MacroEconometricModels")
const _DIST_MIN_HOST_RAM_MB = 32768.0
const _DIST_PER_WORKER_MB = 750.0

"""
    distributed_loaded() -> Bool

Return `true` if Julia's `Distributed` stdlib is currently loaded in this process.
Remains `false` by default because `Distributed` is deliberately excluded from
core `[deps]` to eliminate cold-start and memory overhead on small hosts.
"""
function distributed_loaded()::Bool
    return haskey(Base.loaded_modules, _DISTRIBUTED_PKGID)
end

function _explicit_worker_budget_mb(ctx::ExecutionContext)::Union{Nothing,Float64}
    raw = strip(get(ctx.env, "FRDC_WORKER_MEM_BUDGET_MB", ""))
    isempty(raw) && (raw = strip(get(ENV, "FRDC_WORKER_MEM_BUDGET_MB", "")))
    isempty(raw) && return nothing
    parsed = tryparse(Float64, raw)
    (parsed !== nothing && isfinite(parsed) && parsed > 0.0) && return parsed
    return nothing
end

function _load_distributed_module()::Module
    haskey(Base.loaded_modules, _DISTRIBUTED_PKGID) && return Base.loaded_modules[_DISTRIBUTED_PKGID]
    return try
        Base.require(_DISTRIBUTED_PKGID)
    catch ex
        throw(FrdcError(
            "env/distributed-unsupported",
            "Failed to dynamically load Julia Distributed stdlib: $(sprint(showerror, ex))";
            exit_code = 6,
            retryable = false,
            field = "parallel",
            fix_hint = "Pass --parallel threads or run in a Julia environment with Distributed stdlib available.",
        ))
    end
end

"""
    check_distributed_budget(dist_workers::Int, ctx::ExecutionContext = current_ctx()) -> Nothing

Validate host CPU and RAM ceilings before authorizing `Distributed` worker
processes. Unless `ctx.unsafe_allow_heavy === true`, requires:
- `1 <= dist_workers <= max(1, Sys.CPU_THREADS - 1)`, and
- either explicit `FRDC_WORKER_MEM_BUDGET_MB >= dist_workers * 750 MiB` or host
  physical RAM `>= 32768 MiB` with `worker_memory_budget_mb(ctx) >= dist_workers * 750 MiB`.

Throws `FrdcError("usage/resource-limit-exceeded"; exit_code = 2)` on breach.
"""
function check_distributed_budget(
    dist_workers::Int,
    ctx::ExecutionContext = current_ctx(),
)::Nothing
    if dist_workers < 1
        throw(FrdcError(
            "usage/invalid-type",
            "Parameter '--dist-workers' must be >= 1, got $(dist_workers).";
            exit_code = 2,
            retryable = true,
            field = "dist_workers",
            expected = ">= 1",
            got = string(dist_workers),
            fix_hint = "Pass --dist-workers >= 1 or use --parallel threads.",
        ))
    end
    ctx.unsafe_allow_heavy === true && return nothing

    max_workers = max(1, Int(Sys.CPU_THREADS) - 1)
    if dist_workers > max_workers
        throw(FrdcError(
            "usage/resource-limit-exceeded",
            "Requested --dist-workers $(dist_workers) exceeds host CPU ceiling $(max_workers).";
            exit_code = 2,
            retryable = true,
            field = "dist_workers",
            expected = "<= $(max_workers)",
            got = string(dist_workers),
            fix_hint = "Reduce --dist-workers, use --parallel threads, or pass --unsafe-allow-heavy on large servers.",
            suggested_patch = Dict{String,Any}[
                Dict{String,Any}("op" => "replace", "path" => "/params/dist_workers", "value" => max_workers),
            ],
        ))
    end

    needed_mb = Float64(dist_workers) * _DIST_PER_WORKER_MB
    explicit_mb = _explicit_worker_budget_mb(ctx)
    if explicit_mb !== nothing
        if explicit_mb < needed_mb
            safe_w = max(1, floor(Int, explicit_mb / _DIST_PER_WORKER_MB))
            throw(FrdcError(
                "usage/resource-limit-exceeded",
                "Requested $(dist_workers) Distributed workers (~$(round(Int, needed_mb)) MiB) exceeds FRDC_WORKER_MEM_BUDGET_MB ($(round(Int, explicit_mb)) MiB).";
                exit_code = 2,
                retryable = true,
                field = "dist_workers",
                expected = "<= $(safe_w) workers (budget $(round(Int, explicit_mb)) MiB)",
                got = "$(dist_workers) workers (~$(round(Int, needed_mb)) MiB)",
                fix_hint = "Reduce --dist-workers, use --parallel threads, or pass --unsafe-allow-heavy on large servers.",
                suggested_patch = Dict{String,Any}[
                    Dict{String,Any}("op" => "replace", "path" => "/params/dist_workers", "value" => safe_w),
                ],
            ))
        end
        return nothing
    end

    total_ram_mb = Float64(Sys.total_memory()) / _MIB_BYTES
    pool_budget_mb = worker_memory_budget_mb(ctx)
    if total_ram_mb < _DIST_MIN_HOST_RAM_MB || pool_budget_mb < needed_mb
        throw(FrdcError(
            "usage/resource-limit-exceeded",
            "Distributed burst mode requires >= $(round(Int, _DIST_MIN_HOST_RAM_MB)) MiB host RAM and >= $(round(Int, needed_mb)) MiB pool budget (detected $(round(Int, total_ram_mb)) MiB RAM, $(round(Int, pool_budget_mb)) MiB budget).";
            exit_code = 2,
            retryable = true,
            field = "dist_workers",
            expected = ">= $(round(Int, _DIST_MIN_HOST_RAM_MB)) MiB host RAM",
            got = "$(round(Int, total_ram_mb)) MiB RAM",
            fix_hint = "Reduce --dist-workers, use --parallel threads, or pass --unsafe-allow-heavy on large servers.",
        ))
    end
    return nothing
end

"""
    resolve_parallel_mode(parallel::Symbol, dist_workers::Int, ctx::ExecutionContext = current_ctx())
        -> NamedTuple{(:mode, :workers, :mems_ext_available),Tuple{Symbol,Int,Bool}}

Resolve the requested parallel execution backend without ever loading `Distributed`
for `:auto` or `:threads`. Under `:distributed`, enforces `check_distributed_budget`,
dynamically loads `Distributed`, and verifies `MacroEconometricModelsDistributedExt`.
"""
function resolve_parallel_mode(
    parallel::Symbol,
    dist_workers::Int,
    ctx::ExecutionContext = current_ctx(),
)::NamedTuple{(:mode, :workers, :mems_ext_available),Tuple{Symbol,Int,Bool}}
    if parallel === :threads || parallel === :auto
        return (mode = :threads, workers = 0, mems_ext_available = false)
    elseif parallel !== :distributed
        throw(FrdcError(
            "usage/invalid-choice",
            "Invalid parallel mode ':$(parallel)'.";
            exit_code = 2,
            retryable = true,
            field = "parallel",
            expected = "auto, threads, distributed",
            got = string(parallel),
            fix_hint = "Pass --parallel auto, --parallel threads, or --parallel distributed.",
        ))
    end

    eff_workers = dist_workers > 0 ? dist_workers : 2
    check_distributed_budget(eff_workers, ctx)
    _load_distributed_module()

    ext_avail = Base.get_extension(MEM, :MacroEconometricModelsDistributedExt) !== nothing
    if !ext_avail
        throw(FrdcError(
            "env/distributed-unsupported",
            "MacroEconometricModelsDistributedExt is not available in MEMs $(MEMS_VERSION); upgrade to MEMs v2.1.1+ or use --parallel threads.";
            exit_code = 6,
            retryable = false,
            field = "parallel",
            expected = "threads or MEMs v2.1.1+ Distributed extension",
            got = "distributed (MEMs $(MEMS_VERSION))",
            fix_hint = "Pass --parallel threads or upgrade MacroEconometricModels.jl to v2.1.1+.",
        ))
    end
    return (mode = :distributed, workers = eff_workers, mems_ext_available = true)
end

"""
    serve_dist_worker() -> Int

Entry point for `frdc-engine __dist-worker`. Dynamically loads `Distributed` and
starts a Julia distributed worker loop serving the parent burst coordinator.
"""
function serve_dist_worker()::Int
    dist_mod = _load_distributed_module()
    start_fn = getproperty(dist_mod, :start_worker)
    Base.invokelatest(start_fn)
    return 0
end

"""
    with_distributed_burst(f::Function, dist_workers::Int, ctx::ExecutionContext = current_ctx(); exeflags = String[])

Spawn a temporary Overwatch-budgeted `Distributed` worker burst after verifying
budget ceilings and `MacroEconometricModelsDistributedExt`, execute `f(pids)` (or
`f()`), and deterministically terminate all spawned workers in `finally`.
"""
function with_distributed_burst(
    f::Function,
    dist_workers::Int,
    ctx::ExecutionContext = current_ctx();
    exeflags::Vector{String} = String[],
)
    info = resolve_parallel_mode(:distributed, dist_workers, ctx)
    dist_mod = _load_distributed_module()
    eff_flags = isempty(exeflags) ?
        String["--startup-file=no", "--threads=1", "--project=$(Base.active_project())"] :
        copy(exeflags)
    worker_env = Pair{String,String}[
        "OPENBLAS_NUM_THREADS" => "1",
        "JULIA_NUM_THREADS" => "1",
        "JULIA_OBJCACHE" => "0",
    ]
    add_fn = getproperty(dist_mod, :addprocs)
    pids = Int[Int(p) for p in Base.invokelatest(add_fn, info.workers; exeflags = eff_flags, env = worker_env)]
    try
        rc_fn = getproperty(dist_mod, :remotecall_fetch)
        for pid in pids
            Base.invokelatest(rc_fn, Base.require, pid, _MEMS_PKGID)
        end
        return applicable(f, pids) ? Base.invokelatest(f, pids) : Base.invokelatest(f)
    finally
        if !isempty(pids)
            try
                rm_fn = getproperty(dist_mod, :rmprocs)
                Base.invokelatest(rm_fn, pids)
            catch
            end
        end
    end
end
