# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _MIB_BYTES = 1048576.0
const _SCRATCH_POOL_OPS = (
    "estimate.multivariate.bvar",
    "structural.estimate",
    "estimate.multivariate.tvpvar",
    "estimate.multivariate.mfvar",
    "forecast",
    "forecast.run",
    "forecast.conditional",
    "estimate.timeseries.threshold",
    "estimate.multivariate.dfm",
    "estimate.multivariate.dynamic-factors",
)
const _HARD_CAP_HORIZONS = 10_000
const _HARD_CAP_DRAWS = 1_000_000
const _HARD_CAP_BURNIN = 1_000_000
const _HARD_CAP_BOOT = 100_000
const _HARD_CAP_GRID_B = 2_000
const _HARD_CAP_GRID_A = 10_000
const _HARD_CAP_PARTICLE_PROD = 5_000_000
const _HARD_CAP_DAG_NODES = 500
const _NESTED_OPT_KEYS = (:solver_opts, :options, :estimator_opts)

function _guardrail_cache_bytes()::Int
    st = cache_stats(GLOBAL_CACHE)
    return Int(get(st, "total_bytes", get(st, "bytes", 0)))
end

"""
    worker_memory_budget_mb(ctx::ExecutionContext = current_ctx()) -> Float64

Return the per-worker RAM budget in MiB. Honors positive `FRDC_WORKER_MEM_BUDGET_MB`
from `ctx.env` (falling back to `ENV`); otherwise derives a conservative host default
from `Sys.total_memory()`, clamped to at least `1024.0` MiB.
"""
function worker_memory_budget_mb(ctx::ExecutionContext = current_ctx())::Float64
    raw = strip(get(ctx.env, "FRDC_WORKER_MEM_BUDGET_MB", ""))
    isempty(raw) && (raw = strip(get(ENV, "FRDC_WORKER_MEM_BUDGET_MB", "")))
    if !isempty(raw)
        parsed = tryparse(Float64, raw)
        parsed !== nothing && isfinite(parsed) && parsed > 0.0 && return parsed
    end
    total_mb = Float64(Sys.total_memory()) / _MIB_BYTES
    return max(1024.0, min(0.50 * total_mb, max(1024.0, total_mb - 2048.0)))
end

"""
    max_op_memory_mb(ctx::ExecutionContext = current_ctx(); cache_bytes::Int = ...) -> Float64

Return the dynamic per-operation peak memory ceiling in MiB after subtracting
runtime overhead (`650 MiB`) and current resident handle cache bytes, clamped `>= 128.0`.
"""
function max_op_memory_mb(
    ctx::ExecutionContext = current_ctx();
    cache_bytes::Int = _guardrail_cache_bytes(),
)::Float64
    budget = worker_memory_budget_mb(ctx)
    cache_mb = Float64(max(0, cache_bytes)) / _MIB_BYTES
    return max(128.0, floor(0.50 * max(0.0, budget - 650.0 - cache_mb)))
end

function _parse_positive_int_like(val)::Tuple{Int,Bool}
    (val isa Bool || val === nothing) && return (0, false)
    val isa Integer && return (Int(val), false)
    (val isa AbstractFloat && isfinite(val)) && return (round(Int, val), false)
    if val isa AbstractString
        p = tryparse(Int, strip(String(val)))
        return p === nothing ? (0, false) : (p, false)
    elseif val isa AbstractVector
        isempty(val) && return (0, true)
        mx = length(val)
        for el in val
            if el isa Integer && !(el isa Bool) && Int(el) > mx
                mx = Int(el)
            end
        end
        return (mx, true)
    end
    return (0, false)
end

function _lookup_dict_param(d::AbstractDict, sym::Symbol)
    haskey(d, sym) && return (true, d[sym])
    sname = string(sym)
    haskey(d, sname) && return (true, d[sname])
    kebab = replace(sname, "_" => "-")
    (kebab != sname && haskey(d, kebab)) && return (true, d[kebab])
    return (false, nothing)
end

function _extract_int_param(params::AbstractDict, names::Tuple{Vararg{Symbol}})::Tuple{Union{Nothing,String},Int,Bool}
    for nm in names
        found, raw = _lookup_dict_param(params, nm)
        if found && raw !== nothing
            val, is_vec = _parse_positive_int_like(raw)
            val > 0 && return ("/params/" * string(nm), val, is_vec)
        end
    end
    for parent in _NESTED_OPT_KEYS
        pfound, sub = _lookup_dict_param(params, parent)
        if pfound && sub isa AbstractDict
            for nm in names
                found, raw = _lookup_dict_param(sub, nm)
                if found && raw !== nothing
                    val, is_vec = _parse_positive_int_like(raw)
                    val > 0 && return ("/params/" * string(parent) * "/" * string(nm), val, is_vec)
                end
            end
        end
    end
    return (nothing, 0, false)
end

function _extract_dag_nodes_count(params::AbstractDict)::Tuple{Union{Nothing,String},Int}
    found, raw = _lookup_dict_param(params, :nodes)
    (found && raw isa AbstractVector) && return ("/params/nodes", length(raw))
    sfound, sraw = _lookup_dict_param(params, :spec)
    if sfound && sraw isa AbstractDict
        nfound, nraw = _lookup_dict_param(sraw, :nodes)
        (nfound && nraw isa AbstractVector) && return ("/params/spec/nodes", length(nraw))
    elseif sfound && sraw isa AbstractString
        st = strip(String(sraw))
        if startswith(st, "{")
            parsed = try JSON3.read(st) catch; nothing end
            if parsed isa AbstractDict
                nfound, nraw = _lookup_dict_param(parsed, :nodes)
                (nfound && nraw isa AbstractVector) && return ("/params/spec/nodes", length(nraw))
            end
        end
    end
    return (nothing, 0)
end

function _grid_cost_mb(n_a::Int, n_b::Int, n_z::Int, n_y::Int, n_grid::Int, n_k::Int, thread_mult::Float64)::Float64
    mb = if n_b > 0
        ny_eff = n_y > 0 ? n_y : (n_z > 0 ? n_z : 21)
        n_a > 0 ?
            (Float64(n_a) * Float64(n_b) * Float64(ny_eff) * 64.0 / _MIB_BYTES) :
            (Float64(n_b) * Float64(n_b) * Float64(ny_eff) * 32.0 / _MIB_BYTES)
    elseif n_a > 0 || n_grid > 0 || n_k > 0
        g1 = max(n_a, n_grid, n_k)
        g2 = n_z > 0 ? n_z : (n_y > 0 ? n_y : 7)
        Float64(g1) * Float64(g1) * Float64(g2) * 16.0 / _MIB_BYTES
    elseif n_z > 0 || n_y > 0
        g = max(n_z, n_y)
        Float64(g) * Float64(g) * 16.0 / _MIB_BYTES
    else
        0.0
    end
    return mb * thread_mult
end

function _eval_dynamic_mb(
    per_draw_mb::Float64, thread_mult::Float64, nt::Int,
    n_draws::Int, burnin::Int, n_boot::Int, n_horiz::Int,
    n_part::Int, n_smc::Int, has_part::Bool, has_smc::Bool,
    n_a::Int, n_b::Int, n_z::Int, n_y::Int, n_grid::Int, n_k::Int, n_nodes::Int,
)::NTuple{7,Float64}
    draws_mb = Float64(n_draws) * per_draw_mb * thread_mult
    burn_mb = Float64(burnin) * (0.25 * per_draw_mb) * thread_mult
    boot_mb = Float64(n_boot) * 0.02 * thread_mult
    horiz_mb = Float64(n_horiz) * 0.05 * thread_mult
    part_prod = (has_part && has_smc) ? (Float64(n_part) * Float64(n_smc)) :
        ((has_part || has_smc) ? Float64(max(n_part, n_smc)) : 0.0)
    part_mb = part_prod * 0.0008 * thread_mult
    grid_mb = _grid_cost_mb(n_a, n_b, n_z, n_y, n_grid, n_k, thread_mult)
    nodes_mb = n_nodes > 0 ? (Float64(min(n_nodes, nt)) * 16.0 + Float64(n_nodes) * 2.0) : 0.0
    return (draws_mb, burn_mb, boot_mb, horiz_mb, part_mb, grid_mb, nodes_mb)
end

function _push_clamp!(clamps::Vector{Dict{String,Any}}, path::Union{Nothing,String}, orig::Int, safe::Int, is_vec::Bool = false)::Nothing
    (path === nothing || safe >= orig) && return nothing
    val = is_vec ? collect(1:max(1, safe)) : max(1, safe)
    push!(clamps, Dict{String,Any}("op" => "replace", "path" => path, "value" => val))
    return nothing
end

"""
    estimate_op_memory_mb(spec::OpSpec, params::AbstractDict; nthreads = max(1, Threads.nthreads(:default)), limit_mb = max_op_memory_mb())

Fast (`< 0.5 ms`) pure pre-flight peak memory estimator for `spec` with `params`.
Accounts for thread-local scratch pools on multi-threaded econometric operations,
draws/burnin, bootstrap reps, horizons, particle/SMC products, grid sizes, and DAG nodes.
Returns `(est_mb, clamps, reason)` with RFC 6902 patch entries satisfying `limit_mb`.
"""
function estimate_op_memory_mb(
    spec::OpSpec,
    params::AbstractDict;
    nthreads::Int = max(1, Threads.nthreads(:default)),
    limit_mb::Float64 = max_op_memory_mb(),
)::NamedTuple{(:est_mb, :clamps, :reason),Tuple{Float64,Vector{Dict{String,Any}},String}}
    nt = max(1, nthreads)
    is_scratch = spec.id in _SCRATCH_POOL_OPS
    thread_mult = is_scratch ? (1.0 + 0.25 * Float64(nt - 1)) : 1.0
    per_thread_base = is_scratch ? min(64.0, 4.0 * Float64(nt - 1)) : 0.0
    fixed_mb = Float64(spec.base_mem_mb) + per_thread_base
    per_draw_mb = spec.cost_class === :heavy ? 0.016 : 0.004

    p_draws, n_draws, _ = _extract_int_param(params, (:n_draws, :draws))
    p_burn, burnin, _ = _extract_int_param(params, (:burnin, :burn, :n_burn))
    p_boot, n_boot, _ = _extract_int_param(params, (:n_boot, :reps, :bootstrap_reps))
    p_horiz, n_horiz, horiz_vec = _extract_int_param(params, (:horizons, :horizon, :h))
    p_part, n_part, _ = _extract_int_param(params, (:n_particles, :n_particles_state))
    p_smc, n_smc, _ = _extract_int_param(params, (:n_smc,))
    p_a, n_a, _ = _extract_int_param(params, (:n_a,))
    p_b, n_b, _ = _extract_int_param(params, (:n_b,))
    p_z, n_z, _ = _extract_int_param(params, (:n_z,))
    p_y, n_y, _ = _extract_int_param(params, (:n_y,))
    p_grid, n_grid, _ = _extract_int_param(params, (:n_grid,))
    p_k, n_k, _ = _extract_int_param(params, (:n_k,))
    _, n_nodes = _extract_dag_nodes_count(params)

    has_part, has_smc = (p_part !== nothing), (p_smc !== nothing)
    dyn = _eval_dynamic_mb(
        per_draw_mb, thread_mult, nt, n_draws, burnin, n_boot, n_horiz,
        n_part, n_smc, has_part, has_smc, n_a, n_b, n_z, n_y, n_grid, n_k, n_nodes,
    )
    est_mb = fixed_mb + sum(dyn)

    reasons = String[]
    s_draws, s_burn, s_boot, s_horiz = n_draws, burnin, n_boot, n_horiz
    s_part, s_smc = n_part, n_smc
    s_a, s_b, s_z, s_y, s_grid, s_k = n_a, n_b, n_z, n_y, n_grid, n_k

    # 1. Hard pathological caps (independent of host RAM)
    if s_horiz > _HARD_CAP_HORIZONS
        s_horiz = _HARD_CAP_HORIZONS
        push!(reasons, "horizons=$(n_horiz) exceeds hard cap $(_HARD_CAP_HORIZONS)")
    end
    if s_draws > _HARD_CAP_DRAWS
        s_draws = _HARD_CAP_DRAWS
        push!(reasons, "n_draws=$(n_draws) exceeds hard cap $(_HARD_CAP_DRAWS)")
    end
    if s_burn > _HARD_CAP_BURNIN
        s_burn = _HARD_CAP_BURNIN
        push!(reasons, "burnin=$(burnin) exceeds hard cap $(_HARD_CAP_BURNIN)")
    end
    if s_boot > _HARD_CAP_BOOT
        s_boot = _HARD_CAP_BOOT
        push!(reasons, "n_boot=$(n_boot) exceeds hard cap $(_HARD_CAP_BOOT)")
    end
    if s_b > _HARD_CAP_GRID_B
        s_b = _HARD_CAP_GRID_B
        push!(reasons, "n_b=$(n_b) exceeds hard cap $(_HARD_CAP_GRID_B)")
    end
    if s_a > _HARD_CAP_GRID_A
        s_a = _HARD_CAP_GRID_A
        push!(reasons, "n_a=$(n_a) exceeds hard cap $(_HARD_CAP_GRID_A)")
    end
    if s_grid > _HARD_CAP_GRID_A
        s_grid = _HARD_CAP_GRID_A
        push!(reasons, "n_grid=$(n_grid) exceeds hard cap $(_HARD_CAP_GRID_A)")
    end
    if s_k > _HARD_CAP_GRID_A
        s_k = _HARD_CAP_GRID_A
        push!(reasons, "n_k=$(n_k) exceeds hard cap $(_HARD_CAP_GRID_A)")
    end
    if has_part && has_smc && (Float64(s_part) * Float64(s_smc) > Float64(_HARD_CAP_PARTICLE_PROD))
        sc = sqrt(Float64(_HARD_CAP_PARTICLE_PROD) / (Float64(s_part) * Float64(s_smc)))
        s_part = max(1, floor(Int, Float64(s_part) * sc))
        s_smc = max(1, floor(Int, Float64(s_smc) * sc))
        push!(reasons, "n_particles*n_smc=$(n_part * n_smc) exceeds hard cap $(_HARD_CAP_PARTICLE_PROD)")
    elseif has_part && s_part > _HARD_CAP_PARTICLE_PROD
        s_part = _HARD_CAP_PARTICLE_PROD
        push!(reasons, "n_particles=$(n_part) exceeds hard cap $(_HARD_CAP_PARTICLE_PROD)")
    elseif has_smc && s_smc > _HARD_CAP_PARTICLE_PROD
        s_smc = _HARD_CAP_PARTICLE_PROD
        push!(reasons, "n_smc=$(n_smc) exceeds hard cap $(_HARD_CAP_PARTICLE_PROD)")
    end
    if n_nodes > _HARD_CAP_DAG_NODES
        push!(reasons, "DAG nodes=$(n_nodes) exceeds hard cap $(_HARD_CAP_DAG_NODES)")
    end

    est_mb > limit_mb && pushfirst!(reasons, "estimated $(round(Int, est_mb)) MiB exceeds budget $(round(Int, limit_mb)) MiB")

    # 2. Budget-aware dynamic clamping so patched estimate stays strictly <= limit_mb
    for _ in 1:4
        cd, cbr, cbt, ch, cpt, cg, cnd = _eval_dynamic_mb(
            per_draw_mb, thread_mult, nt, s_draws, s_burn, s_boot, s_horiz,
            s_part, s_smc, has_part, has_smc, s_a, s_b, s_z, s_y, s_grid, s_k, n_nodes,
        )
        cur_var = cd + cbr + cbt + ch + cpt + cg
        (fixed_mb + cur_var + cnd <= limit_mb || cur_var <= 0.0) && break

        avail = max(1.0, 0.80 * max(0.0, limit_mb - fixed_mb - cnd))
        ratio = clamp(avail / cur_var, 0.0, 0.90)
        sq = sqrt(ratio)
        (s_draws > 1 && cd > 0.0) && (s_draws = max(1, floor(Int, Float64(s_draws) * ratio)))
        (s_burn > 1 && cbr > 0.0) && (s_burn = max(1, floor(Int, Float64(s_burn) * ratio)))
        (s_boot > 1 && cbt > 0.0) && (s_boot = max(1, floor(Int, Float64(s_boot) * ratio)))
        (s_horiz > 1 && ch > 0.0) && (s_horiz = max(1, floor(Int, Float64(s_horiz) * ratio)))
        if has_part && has_smc && cpt > 0.0
            s_part = max(1, floor(Int, Float64(s_part) * sq))
            s_smc = max(1, floor(Int, Float64(s_smc) * sq))
        elseif has_part && s_part > 1 && cpt > 0.0
            s_part = max(1, floor(Int, Float64(s_part) * ratio))
        elseif has_smc && s_smc > 1 && cpt > 0.0
            s_smc = max(1, floor(Int, Float64(s_smc) * ratio))
        end
        if cg > 0.0
            s_b > 1 && (s_b = max(1, floor(Int, Float64(s_b) * sq)))
            s_a > 1 && (s_a = max(1, floor(Int, Float64(s_a) * sq)))
            s_grid > 1 && (s_grid = max(1, floor(Int, Float64(s_grid) * sq)))
            s_k > 1 && (s_k = max(1, floor(Int, Float64(s_k) * sq)))
            if s_b == 0 && s_a == 0 && s_grid == 0 && s_k == 0
                s_z > 1 && (s_z = max(1, floor(Int, Float64(s_z) * sq)))
                s_y > 1 && (s_y = max(1, floor(Int, Float64(s_y) * sq)))
            end
        end
    end

    clamps = Dict{String,Any}[]
    _push_clamp!(clamps, p_draws, n_draws, s_draws)
    _push_clamp!(clamps, p_burn, burnin, s_burn)
    _push_clamp!(clamps, p_boot, n_boot, s_boot)
    _push_clamp!(clamps, p_horiz, n_horiz, s_horiz, horiz_vec)
    _push_clamp!(clamps, p_part, n_part, s_part)
    _push_clamp!(clamps, p_smc, n_smc, s_smc)
    _push_clamp!(clamps, p_a, n_a, s_a)
    _push_clamp!(clamps, p_b, n_b, s_b)
    _push_clamp!(clamps, p_z, n_z, s_z)
    _push_clamp!(clamps, p_y, n_y, s_y)
    _push_clamp!(clamps, p_grid, n_grid, s_grid)
    _push_clamp!(clamps, p_k, n_k, s_k)

    return (est_mb = est_mb, clamps = clamps, reason = isempty(reasons) ? "" : join(reasons, "; "))
end

"""
    check_preflight_guardrails!(spec::OpSpec, params::AbstractDict, ctx::ExecutionContext) -> Nothing

Enforce dynamic pre-flight memory and hard parameter safety caps before entering
compute admission control. Immediately returns `nothing` when `ctx.unsafe_allow_heavy`
is `true`. On breach, throws `FrdcError("usage/resource-limit-exceeded", ...; exit_code=2)`
with machine-applicable RFC 6902 `suggested_patch` clamps.
"""
function check_preflight_guardrails!(
    spec::OpSpec,
    params::AbstractDict,
    ctx::ExecutionContext,
)::Nothing
    ctx.unsafe_allow_heavy === true && return nothing
    limit_mb = max_op_memory_mb(ctx)
    est = estimate_op_memory_mb(spec, params; limit_mb = limit_mb)
    (est.est_mb > limit_mb || !isempty(est.clamps) || !isempty(est.reason)) || return nothing

    first_field = if !isempty(est.clamps)
        p = String(get(est.clamps[1], "path", ""))
        startswith(p, "/params/") ? p[9:end] : (isempty(p) ? nothing : p)
    else
        nothing
    end
    detail = isempty(est.reason) ?
        "estimated $(round(Int, est.est_mb)) MiB exceeds budget $(round(Int, limit_mb)) MiB" :
        est.reason
    throw(FrdcError(
        "usage/resource-limit-exceeded",
        "Pre-flight memory guardrail rejected '$(spec.id)': $(detail).";
        exit_code = 2,
        retryable = true,
        field = first_field,
        expected = "<= $(round(Int, limit_mb)) MiB",
        got = "$(round(Int, est.est_mb)) MiB",
        suggested_patch = isempty(est.clamps) ? nothing : est.clamps,
        fix_hint = "Apply suggested_patch or pass --unsafe-allow-heavy to bypass pre-flight memory guardrails.",
        schema_ref = _schema_ref_for(spec.id),
    ))
end
