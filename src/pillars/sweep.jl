# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SWEEP_GRID_MODES = ["cartesian", "zip", "halton", "sobol"]
const _SWEEP_SHARD_MODES = ["auto", "local", "broker"]
const _SWEEP_BUNDLE_MODES = ["merge", "replace"]
const _SWEEP_PRIMES = (2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73, 79, 83, 89, 97)

_sw_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing, fix_hint = nothing) =
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got, fix_hint = fix_hint))

function _sw_radical_inverse(idx::Int, base::Int)::Float64
    f, r, n, inv_b = 1.0, 0.0, idx, 1.0 / Float64(base)
    while n > 0; f *= inv_b; r += f * Float64(n % base); n = div(n, base); end
    return r
end

function _sw_parse_axis(name::String, spec)::Tuple{Vector{Any},Union{Nothing,Tuple{Float64,Float64,Int}}}
    if spec isa AbstractDict
        raw_lo = get(spec, "min", get(spec, :min, nothing))
        raw_hi = get(spec, "max", get(spec, :max, nothing))
        raw_st = get(spec, "steps", get(spec, :steps, get(spec, "n", get(spec, :n, nothing))))
        (raw_lo === nothing || raw_hi === nothing || raw_st === nothing) &&
            _sw_err("usage/invalid-type", "Grid range for '$(name)' requires 'min', 'max', and 'steps'.", "grid.$(name)"; expected = "{\"min\":a,\"max\":b,\"steps\":n}")
        lo, hi, steps = Float64(raw_lo), Float64(raw_hi), Int(raw_st)
        (isfinite(lo) && isfinite(hi) && steps >= 1) ||
            _sw_err("usage/invalid-type", "Invalid linspace bounds or steps for '$(name)'.", "grid.$(name)"; expected = "finite min/max and steps >= 1")
        vals = steps == 1 ? Any[lo] : Any[Float64(x) for x in range(lo, hi; length = steps)]
        return (vals, (lo, hi, steps))
    elseif spec isa AbstractVector
        isempty(spec) && _sw_err("usage/invalid-type", "Grid axis '$(name)' cannot be empty.", "grid.$(name)")
        vals = Any[el for el in spec]
        bounds = all(x -> x isa Real && !(x isa Bool) && isfinite(Float64(x)), vals) ?
            (minimum(Float64[Float64(x) for x in vals]), maximum(Float64[Float64(x) for x in vals]), length(vals)) : nothing
        return (vals, bounds)
    end
    return (Any[spec], (spec isa Real && !(spec isa Bool) && isfinite(Float64(spec))) ? (Float64(spec), Float64(spec), 1) : nothing)
end

function _sw_expand_grid(grid_raw, mode::Symbol, homotopy::Bool, max_points::Int, seed::UInt64)::Tuple{Vector{String},Vector{Vector{Any}}}
    (grid_raw isa AbstractDict && !isempty(grid_raw)) ||
        _sw_err("usage/invalid-type", "Parameter '--grid' must be a non-empty JSON object mapping parameter names to value lists or ranges.", "grid")
    max_points >= 1 || _sw_err("usage/invalid-type", "Parameter '--max-points' must be >= 1.", "max_points"; got = string(max_points))
    pnames = sort!(String[string(k) for k in keys(grid_raw)])
    nd = length(pnames)
    axes = Vector{Vector{Any}}(undef, nd)
    ranges = Vector{Union{Nothing,Tuple{Float64,Float64,Int}}}(undef, nd)
    for (i, pn) in enumerate(pnames)
        raw_v = haskey(grid_raw, pn) ? grid_raw[pn] : grid_raw[Symbol(pn)]
        axes[i], ranges[i] = _sw_parse_axis(pn, raw_v)
    end
    if mode === :cartesian
        total = 1
        for ax in axes
            n_ax = length(ax)
            (n_ax > max_points || total > div(max_points, n_ax)) &&
                _sw_err("usage/resource-limit-exceeded", "Cartesian sweep exceeds --max-points=$(max_points).", "grid";
                    expected = "<= $(max_points) points", fix_hint = "Reduce grid size, use --grid-mode halton/zip, or increase --max-points.")
            total *= n_ax
        end
        strides, acc = Vector{Int}(undef, nd), 1
        for d in nd:-1:1; strides[d] = acc; acc *= length(axes[d]); end
        pts = Vector{Vector{Any}}(undef, total)
        for k in 0:(total - 1)
            row = Vector{Any}(undef, nd)
            for d in 1:nd
                n_d = length(axes[d]); q = div(k, strides[d]); r = q % n_d
                idx = (homotopy && d > 1 && isodd(div(q, n_d))) ? (n_d - r) : (r + 1)
                row[d] = axes[d][idx]
            end
            pts[k + 1] = row
        end
        return (pnames, pts)
    elseif mode === :zip
        lens = Int[length(ax) for ax in axes]
        n_pts = maximum(lens)
        all(l -> l == 1 || l == n_pts, lens) || _sw_err("usage/invalid-type", "Zip grid axes must have identical lengths (or length 1).", "grid"; got = string(lens))
        n_pts > max_points && _sw_err("usage/resource-limit-exceeded", "Zip sweep has $(n_pts) points > --max-points=$(max_points).", "grid")
        return (pnames, Vector{Any}[Any[length(axes[d]) == 1 ? axes[d][1] : axes[d][i] for d in 1:nd] for i in 1:n_pts])
    else
        nd > length(_SWEEP_PRIMES) && _sw_err("usage/out-of-range",
            "Shifted Halton sequence supports at most $(length(_SWEEP_PRIMES)) dimensions (got $(nd)).", "grid";
            exit_code = 2, expected = "<= $(length(_SWEEP_PRIMES)) grid dimensions", got = string(nd),
            fix_hint = "Reduce swept dimensions to <= $(length(_SWEEP_PRIMES)) or use --grid-mode cartesian/zip.")
        n_pts = maximum(length(ax) for ax in axes)
        mode_lbl = mode === :sobol ? "Sobol (shifted Halton alias)" : "Halton"
        n_pts > max_points && _sw_err("usage/resource-limit-exceeded", "$(mode_lbl) sweep has $(n_pts) points > --max-points=$(max_points).", "grid")
        rng = Random.Xoshiro(seed)
        shifts = Float64[rand(rng) for _ in 1:nd]
        pts = Vector{Vector{Any}}(undef, n_pts)
        for i in 1:n_pts
            row = Vector{Any}(undef, nd)
            for d in 1:nd
                u = mod(_sw_radical_inverse(i, _SWEEP_PRIMES[mod1(d, length(_SWEEP_PRIMES))]) + shifts[d], 1.0)
                rg = ranges[d]
                row[d] = rg !== nothing ? (rg[1] + u * (rg[2] - rg[1])) :
                    axes[d][clamp(floor(Int, u * length(axes[d])) + 1, 1, length(axes[d]))]
            end
            pts[i] = row
        end
        return (pnames, pts)
    end
end

function _sw_extract_irf_metric(
    sol, path::String, irf_ref::Base.RefValue{Any}, irf_err_ref::Base.RefValue{Union{Nothing,String}}, max_h::Int,
)::Float64
    irf_obj = irf_ref[]
    if irf_obj === nothing && irf_err_ref[] === nothing
        try
            irf_obj = MEM.irf(sol, max(max_h + 1, 1))
            irf_ref[] = irf_obj
        catch ex
            irf_err_ref[] = sprint(showerror, ex)
        end
    end
    irf_obj === nothing && return NaN
    vals = _safe_getprop(irf_obj, :values, nothing)
    (vals isa AbstractArray && ndims(vals) == 3) || return NaN
    nh, nv, ns = size(vals)
    vnames = String[string(x) for x in something(_safe_getprop(irf_obj, :variables, _safe_getprop(irf_obj, :varnames, String[])), String[])]
    snames = String[string(x) for x in something(_safe_getprop(irf_obj, :shocks, _safe_getprop(irf_obj, :shock_names, String[])), String[])]
    segs = split(path, ".")
    if length(segs) == 2
        h = tryparse(Int, segs[2])
        (h !== nothing && 0 <= h < nh && nv >= 1 && ns >= 1) && return Float64(vals[h + 1, 1, 1])
    elseif length(segs) == 3
        vi = something(tryparse(Int, segs[2]), findfirst(==(String(segs[2])), vnames), 0)
        h = tryparse(Int, segs[3])
        (1 <= vi <= nv && h !== nothing && 0 <= h < nh && ns >= 1) && return Float64(vals[h + 1, vi, 1])
    elseif length(segs) >= 4
        vi = something(tryparse(Int, segs[2]), findfirst(==(String(segs[2])), vnames), 0)
        si = something(tryparse(Int, segs[3]), findfirst(==(String(segs[3])), snames), 0)
        h = tryparse(Int, segs[4])
        (1 <= vi <= nv && 1 <= si <= ns && h !== nothing && 0 <= h < nh) && return Float64(vals[h + 1, vi, si])
    end
    return NaN
end

function _sw_max_irf_horizon(metrics::Vector{String})::Int
    mh = 0
    for m in metrics
        startswith(m, "irf.") || continue
        h = tryparse(Int, last(split(m, ".")))
        h !== nothing && h > mh && (mh = h)
    end
    return mh
end

function _sw_is_determined(sol)::Bool
    hasmethod(MEM.is_determined, Tuple{typeof(sol)}) && return Bool(MEM.is_determined(sol))
    eu = _safe_getprop(sol, :eu, nothing)
    (eu isa AbstractVector && length(eu) >= 2) && return (eu[1] == 1 && eu[2] == 1)
    return true
end

function _sw_eval_struct_point(
    base_econ::MEM.Economy, preset_name::Union{Nothing,AbstractString}, compilable::Bool, free_set::Set{Symbol},
    base_p::Dict{String,Any}, pnames::Vector{String}, pt::Vector{Any}, solve_order::Int, metrics::Vector{String},
    max_irf_h::Int, prev_guess::Union{Nothing,Vector{Float64}}, ctx::ExecutionContext,
)
    t0 = time_ns()
    check_cancelled!(ctx.cancel)
    try
        eff_ov = copy(base_p)
        for (pn, pv) in zip(pnames, pt)
            eff_ov[pn] = pv
        end
        ov_syms = Dict{Symbol,Float64}()
        bad_keys = String[]
        all_free = compilable
        for (pn, pv) in pairs(eff_ov)
            psym = Symbol(pn)
            if pv isa Real && !(pv isa Bool) && isfinite(Float64(pv))
                ov_syms[psym] = Float64(pv)
                (psym in free_set) || (all_free = false)
            else
                all_free = false
                push!(bad_keys, pn)
            end
        end
        pt_econ = if all_free
            _update_economy_params_cached(base_econ, ov_syms)
        elseif preset_name !== nothing
            e_new = build_preset(preset_name; overrides = eff_ov)
            (e_new isa MEM.Economy && isempty(e_new.ir.agents) && all(b -> b isa MEM.EquationBlock, e_new.blocks)) ?
                MEM.Economy(e_new.name, e_new.blocks, e_new.ir, compiled_cache_get_or_compile(e_new)) : e_new
        else
            if !isempty(bad_keys)
                sort!(bad_keys)
                throw(FrdcError("usage/invalid-type",
                    "Non-numeric or non-finite sweep parameter value for '$(bad_keys[1])'.";
                    exit_code = 2, field = "grid", schema_ref = "frdc://schema/sweep"))
            end
            MEM.update_params(base_econ, ov_syms)
        end
        ss_res = try
            prev_guess === nothing ? MEM.steady_state(pt_econ) : MEM.steady_state(pt_econ; initial_guess = prev_guess)
        catch
            prev_guess === nothing ? rethrow() : MEM.steady_state(pt_econ)
        end
        sol = MEM.solve(pt_econ; order = solve_order, ss = ss_res)
        next_guess = (ss_res isa MEM.EconomySteadyState && ss_res.converged) ? copy(ss_res.values) : nothing
        conv = ss_res isa MEM.EconomySteadyState ? ss_res.converged : Bool(_safe_getprop(ss_res, :converged, true))
        rnorm = ss_res isa MEM.EconomySteadyState ? Float64(ss_res.residual_norm) : Float64(_safe_getprop(ss_res, :residual_norm, NaN))
        det = _sw_is_determined(sol)
        mvals = Vector{Float64}(undef, length(metrics))
        irf_ref = Ref{Any}(nothing)
        irf_err_ref = Ref{Union{Nothing,String}}(nothing)
        for (mi, mp) in enumerate(metrics)
            mvals[mi] = if startswith(mp, "irf.")
                _sw_extract_irf_metric(sol, mp, irf_ref, irf_err_ref, max_irf_h)
            elseif mp == "determined" || mp == "is_determined"; det ? 1.0 : 0.0
            elseif mp == "converged"; conv ? 1.0 : 0.0
            elseif mp == "residual_norm"; rnorm
            else; _extract_metric_path(sol, mp; ss = ss_res)
            end
        end
        return (ok = true, status = "ok", converged = conv, determined = det, residual_norm = rnorm,
            metrics = mvals, elapsed_ms = Float64(time_ns() - t0) / 1.0e6, obj = sol, next_guess = next_guess, warn = irf_err_ref[])
    catch ex
        ex isa FrdcError && ex.code == "env/cancelled" && rethrow()
        return (ok = false, status = "error", converged = false, determined = false, residual_norm = NaN,
            metrics = fill(NaN, length(metrics)), elapsed_ms = Float64(time_ns() - t0) / 1.0e6,
            obj = nothing, next_guess = nothing, warn = sprint(showerror, ex))
    end
end

function _sw_eval_struct_scoped(
    base_econ::MEM.Economy, preset_name::Union{Nothing,AbstractString}, compilable::Bool, free_set::Set{Symbol},
    base_p::Dict{String,Any}, pnames::Vector{String}, pt::Vector{Any}, solve_order::Int, metrics::Vector{String},
    max_irf_h::Int, pg::Union{Nothing,Vector{Float64}}, pt_ctx::ExecutionContext,
)
    res = with_execution_context(pt_ctx) do
        with_compute_slot(() -> _sw_eval_struct_point(base_econ, preset_name, compilable, free_set, base_p, pnames, pt,
            solve_order, metrics, max_irf_h, pg, pt_ctx))
    end
    pt_warns = take_warnings!(pt_ctx)
    return merge(res, (warnings = pt_warns, stderr_text = take_stderr_string!(pt_ctx)))
end

function _sw_run_struct_chunk!(
    results::Vector{Any}, idxs::UnitRange{Int},
    base_econ::MEM.Economy, preset_name::Union{Nothing,AbstractString}, compilable::Bool, free_set::Set{Symbol},
    base_p::Dict{String,Any}, pnames::Vector{String}, pts::Vector{Vector{Any}}, solve_order::Int, homotopy::Bool,
    metrics::Vector{String}, max_irf_h::Int, done_cnt::Threads.Atomic{Int}, n_pts::Int, ctx::ExecutionContext,
)::Nothing
    prev_guess::Union{Nothing,Vector{Float64}} = nothing
    for idx in idxs
        pt_ctx = child_context(ctx; request_id = "$(ctx.request_id):pt$(idx)", seed = hash(ctx.seed, UInt64(idx)))
        pg = homotopy ? prev_guess : nothing
        res = _sw_eval_struct_scoped(base_econ, preset_name, compilable, free_set, base_p, pnames, pts[idx],
            solve_order, metrics, max_irf_h, pg, pt_ctx)
        results[idx] = res
        homotopy && (prev_guess = res.next_guess)
        d = Threads.atomic_add!(done_cnt, 1) + 1
        ctx.progress_cb !== nothing && try ctx.progress_cb(d, n_pts, "sweep $(d)/$(n_pts)") catch; end
    end
    return nothing
end

function _sw_spawn_bounded(fn::Function, n_items::Int, max_conc::Int)::Vector{Any}
    sem = Base.Semaphore(min(max(1, max_conc), max(1, n_items)))
    tasks = Vector{Task}(undef, n_items)
    for i in 1:n_items
        Base.acquire(sem)
        tasks[i] = try
            let k = i
                Threads.@spawn try fn(k) finally Base.release(sem) end
            end
        catch; Base.release(sem); rethrow() end
    end
    return Any[fetch(t) for t in tasks]
end

function _sw_run_structural(
    params::Dict{Symbol,Any}, pnames::Vector{String}, pts::Vector{Vector{Any}},
    metrics::Vector{String}, done_cnt::Threads.Atomic{Int}, extra_warns::Vector{String}, ctx::ExecutionContext,
)::Vector{Any}
    params[:shard] === :broker && push!(extra_warns, "Broker sharding (--shard broker) is not supported in structural sweep mode; executed locally.")
    base_p = params[:base_params] === nothing ? Dict{String,Any}() :
             (params[:base_params] isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in pairs(params[:base_params])) :
              _sw_err("usage/invalid-type", "Parameter '--base-params' must be a JSON object.", "base_params"))
    max_irf_h = _sw_max_irf_horizon(metrics)
    solve_spec = get_op("structural.solve")
    solve_spec === nothing && (solve_spec = get_op("sweep"))
    if solve_spec !== nothing
        for pt in pts
            eff_ov = copy(base_p)
            for (pn, pv) in zip(pnames, pt); eff_ov[pn] = pv; end
            max_irf_h > 0 && !haskey(eff_ov, "horizons") && !haskey(eff_ov, "horizon") && (eff_ov["horizons"] = max_irf_h)
            check_preflight_guardrails!(solve_spec, eff_ov, ctx)
        end
    end
    has_preset = params[:preset] !== nothing && !isempty(strip(String(params[:preset])))
    has_dsl = params[:dsl] !== nothing && !isempty(strip(String(params[:dsl])))
    preset_nm = has_preset ? strip(String(params[:preset])) : nothing
    raw_econ = if has_preset
        build_preset(preset_nm)
    elseif has_dsl
        res_dsl = load_dsl_file(String(params[:dsl]); ctx = ctx)
        res_dsl isa AbstractDict ? begin ev = nothing; for v in values(res_dsl); v isa MEM.Economy && (ev = v; break); end; ev end : res_dsl
    else
        obj_h = load_handle(String(params[:handle]); ctx = ctx)
        obj_h isa MEM.EconomySteadyState ? obj_h.economy : obj_h
    end
    raw_econ isa MEM.Economy || _sw_err("spec/wrong-handle-type", "Structural sweep requires an Economy (got $(nameof(typeof(raw_econ)))).", "handle"; exit_code = 4)
    compilable = isempty(raw_econ.ir.agents) && all(b -> b isa MEM.EquationBlock, raw_econ.blocks)
    base_econ = compilable ? MEM.Economy(raw_econ.name, raw_econ.blocks, raw_econ.ir, compiled_cache_get_or_compile(raw_econ)) : raw_econ
    free_set = compilable ? Set{Symbol}(base_econ.compiled.partition.free_params) : Set{Symbol}()
    n_pts, nt = length(pts), max(1, Threads.nthreads(:default))
    results = Vector{Any}(undef, n_pts)
    homotopy, solve_order = params[:homotopy]::Bool, params[:solve_order]::Int
    if (homotopy && n_pts <= 16) || nt == 1 || n_pts == 1
        _sw_run_struct_chunk!(results, 1:n_pts, base_econ, preset_nm, compilable, free_set,
            base_p, pnames, pts, solve_order, homotopy, metrics, max_irf_h, done_cnt, n_pts, ctx)
        return results
    end
    n_chunks = homotopy ? min(nt, cld(n_pts, 8)) : min(nt, n_pts)
    csz = cld(n_pts, n_chunks)
    ranges = UnitRange{Int}[((c - 1) * csz + 1):min(n_pts, c * csz) for c in 1:n_chunks if (c - 1) * csz + 1 <= n_pts]
    _sw_spawn_bounded(length(ranges), nt) do ci
        _sw_run_struct_chunk!(results, ranges[ci], base_econ, preset_nm, compilable, free_set,
            base_p, pnames, pts, solve_order, homotopy, metrics, max_irf_h, done_cnt, n_pts, ctx)
    end
    return results
end

function _sw_preload_arena_handles!(
    base_p::Dict{String,Any}, spec::OpSpec, pnames::Vector{String}, n_pts::Int, ctx::ExecutionContext,
)::Vector{String}
    loaded = String[]
    swept = Set{String}(pnames)
    pinfo = Dict{String,Tuple{Symbol,Symbol}}()
    for p in spec.params
        sn = string(p.name)
        pinfo[sn] = (p.name, p.type)
        pinfo[replace(sn, "_" => "-")] = (p.name, p.type)
    end
    for (k, v) in collect(pairs(base_p))
        (v isa AbstractString && !(k in swept) && !(replace(k, "-" => "_") in swept)) || continue
        info = get(pinfo, k, nothing)
        info === nothing && continue
        pname, ptype = info
        s = strip(String(v))
        (isempty(s) || startswith(s, "\$") || startswith(s, "[") || startswith(s, "{")) && continue
        base_file = split(s, "#")[1]
        ext = lowercase(splitext(base_file)[2])
        is_jld2 = (ext == ".jld2")
        is_data_key = (pname === :data || pname === :path)
        if ptype in (:handle, :handle_or_json) && is_jld2
            aid = "__sweep_pre_" * string(pname) * "_" * string(length(loaded) + 1) * "_" * string(time_ns())
            arena_put!(ctx.arena, aid, load_handle(s; ctx = ctx), 1)
            base_p[k] = "\$" * aid
            push!(loaded, aid)
        elseif is_data_key && ptype in (:handle, :handle_or_json, :path, :string)
            if spec.id == "data.load" && (
                (lowercase(string(get(base_p, "kind", "timeseries"))) == "io" && !is_jld2 && !startswith(s, ":")) ||
                haskey(base_p, "delimiter") || ("delimiter" in swept)
            )
                continue
            end
            if startswith(s, ":") || ext in (".jld2", ".csv", ".tsv", ".txt", ".json")
                aid = "__sweep_pre_" * string(pname) * "_" * string(length(loaded) + 1) * "_" * string(time_ns())
                arena_put!(ctx.arena, aid, _load_source_object(s, ctx), 1)
                base_p[k] = "\$" * aid
                push!(loaded, aid)
            end
        elseif ptype in (:handle, :handle_or_json) && startswith(s, ":")
            aid = "__sweep_pre_" * string(pname) * "_" * string(length(loaded) + 1) * "_" * string(time_ns())
            arena_put!(ctx.arena, aid, _load_source_object(s, ctx), 1)
            base_p[k] = "\$" * aid
            push!(loaded, aid)
        end
    end
    return loaded
end

function _sw_eval_op_point(
    idx::Int, spec::OpSpec, base_p::Dict{String,Any}, pnames::Vector{String}, pt::Vector{Any},
    metrics::Vector{String}, done_cnt::Threads.Atomic{Int}, n_pts::Int, ctx::ExecutionContext,
)
    t0 = time_ns()
    check_cancelled!(ctx.cancel)
    pt_ctx = child_context(ctx; request_id = "$(ctx.request_id):pt$(idx)", seed = hash(ctx.seed, UInt64(idx)))
    raw_p = copy(base_p)
    for (pn, pv) in zip(pnames, pt); raw_p[pn] = pv; end
    out = try
        coerced = coerce_and_validate_params(spec, raw_p)
        raw_res = with_execution_context(pt_ctx) do
            with_compute_slot(() -> (check_cancelled!(pt_ctx.cancel); spec.handler(coerced, pt_ctx)))
        end
        obj = raw_res isa HandlerResult ? raw_res.value : raw_res
        cmap = Dict{String,Float64}(_extract_scalar_metrics(obj))
        mvals = Float64[_extract_metric_path(obj, mp; canon = cmap) for mp in metrics]
        pt_warns = String[]
        raw_res isa HandlerResult && _append_unique_warnings!(pt_warns, raw_res.warnings)
        _append_unique_warnings!(pt_warns, take_warnings!(pt_ctx))
        (ok = true, status = "ok", metrics = mvals, canon = cmap,
            elapsed_ms = Float64(time_ns() - t0) / 1.0e6, obj = obj, warn = nothing,
            warnings = pt_warns, stderr_text = take_stderr_string!(pt_ctx))
    catch ex
        ex isa FrdcError && ex.code == "env/cancelled" && rethrow()
        pt_warns = try take_warnings!(pt_ctx) catch; String[] end
        (ok = false, status = "error", metrics = fill(NaN, length(metrics)), canon = Dict{String,Float64}(),
            elapsed_ms = Float64(time_ns() - t0) / 1.0e6, obj = nothing, warn = sprint(showerror, ex),
            warnings = pt_warns, stderr_text = (try take_stderr_string!(pt_ctx) catch; "" end))
    end
    d = Threads.atomic_add!(done_cnt, 1) + 1
    ctx.progress_cb !== nothing && try ctx.progress_cb(d, n_pts, "sweep $(d)/$(n_pts)") catch; end
    return out
end

function _sw_try_float(val)::Union{Nothing,Float64}
    fv = _hc_try_float(val)
    fv !== nothing && return fv
    if val isa AbstractString
        s = strip(String(val))
        s == "NaN" && return NaN
        s == "Inf" && return Inf
        s == "-Inf" && return -Inf
        return tryparse(Float64, s)
    end
    return nothing
end

function _sw_broker_shard_op(
    op_str::AbstractString, base_p::Dict{String,Any}, pnames::Vector{String}, pts::Vector{Vector{Any}},
    metrics::Vector{String}, extra_warns::Vector{String}, ctx::ExecutionContext;
    strict::Bool = false,
)::Union{Nothing,Vector{Any}}
    eff_sock = get(ctx.env, "FRDC_SOCKET", nothing)
    sock_path = daemon_socket_path(; socket = eff_sock)
    if !_daemon_socket_connectable(sock_path)
        strict && throw(FrdcError(
            "env/overwatch-required",
            "Broker sharding (--shard broker) requires a live Overwatch socket at '$(sock_path)'.";
            exit_code = 6, retryable = true, field = "shard",
            fix_hint = "Start Overwatch, set FRDC_SOCKET, or pass --shard local / --shard auto.",
        ))
        return nothing
    end
    n_pts = length(pts); job_ids = Vector{String}(undef, n_pts)
    try
        for i in 1:n_pts
            raw_p = copy(base_p); for (pn, pv) in zip(pnames, pts[i]); raw_p[pn] = pv; end
            sub_req = Dict{String,Any}("action" => "submit", "op" => op_str, "params" => raw_p,
                "cwd" => ctx.cwd, "agent_id" => ctx.agent_id,
                "seed" => Int(hash(ctx.seed, UInt64(i)) & UInt64(0x7fffffffffffffff)))
            ctx.data_root !== nothing && (sub_req["data_root"] = ctx.data_root)
            mtype, sbody = _overwatch_job_query(sub_req, ctx)
            if !(mtype == MSG_JOB_ACCEPTED && get(sbody, "job_id", nothing) isa AbstractString)
                strict && throw(FrdcError(
                    "env/overwatch-required",
                    "Broker rejected sweep job submission for point $(i) (msg_type=$(mtype)).";
                    exit_code = 6, retryable = true, field = "shard",
                ))
                push!(extra_warns, "Broker rejected sweep job submission for point $(i); fell back to local execution.")
                return nothing
            end
            job_ids[i] = String(sbody["job_id"])
        end
        _, wbody = _overwatch_job_query(Dict{String,Any}("action" => "wait", "job_ids" => job_ids, "mode" => "all", "timeout_ms" => 120_000, "emit_result" => true), ctx)
        jmap = Dict{String,Any}(string(get(j, "job_id", "")) => j for j in get(wbody, "jobs", Any[]) if j isa AbstractDict)
        out = Vector{Any}(undef, n_pts)
        for i in 1:n_pts
            rec = get(jmap, job_ids[i], Dict{String,Any}())
            ok = (string(get(rec, "state", "failed")) == "succeeded")
            res_raw = get(rec, "result", nothing)
            res_dict = res_raw isa AbstractString && !isempty(res_raw) ? (try _dag_materialize(JSON3.read(res_raw)) catch; nothing end) : res_raw
            cmap = Dict{String,Float64}()
            if res_dict isa AbstractDict
                for tbl in get(res_dict, "tables", Any[])
                    cols = tbl isa AbstractDict ? get(tbl, "columns", nothing) : nothing
                    cols isa AbstractDict || continue
                    kcol = get(cols, "metric", get(cols, "field", get(cols, "key", nothing)))
                    vcol = get(cols, "value", nothing)
                    if kcol isa AbstractVector && vcol isa AbstractVector && length(kcol) == length(vcol)
                        for (kk, vv) in zip(kcol, vcol)
                            ks = string(kk); fv = _sw_try_float(vv)
                            (!isempty(ks) && fv !== nothing && !haskey(cmap, ks)) && (cmap[ks] = fv)
                        end
                    end
                    for (ck, cv) in pairs(cols)
                        (cv isa AbstractVector && length(cv) == 1) || continue
                        fv = _sw_try_float(cv[1]); fv !== nothing && (cmap[string(ck)] = fv)
                    end
                end
            end
            raw_el = get(rec, "elapsed_ms", nothing)
            el_ms = raw_el isa Real ? Float64(max(0, raw_el)) : Float64(max(0, Int(get(rec, "finished_ms", 0)) - Int(get(rec, "started_ms", 0))))
            raw_st = get(rec, "stderr", "")
            raw_ws = res_dict isa AbstractDict ? get(res_dict, "warnings", Any[]) : Any[]
            pt_ws = raw_ws isa AbstractVector ? String[string(w) for w in raw_ws] : String[]
            out[i] = (ok = ok, status = ok ? "ok" : "error", metrics = Float64[get(cmap, mp, NaN) for mp in metrics],
                canon = cmap, elapsed_ms = el_ms, obj = nothing, warn = ok ? nothing : string(get(rec, "error_code", "broker_job_failed")),
                warnings = pt_ws, stderr_text = raw_st isa AbstractString ? String(raw_st) : "")
        end
        return out
    catch ex
        ex isa FrdcError && ex.code == "env/cancelled" && rethrow()
        if strict
            ex isa FrdcError && rethrow()
            throw(FrdcError(
                "env/overwatch-required",
                "Broker sharding failed: $(sprint(showerror, ex))";
                exit_code = 6, retryable = true, field = "shard",
            ))
        end
        push!(extra_warns, "Broker sharding failed ($(sprint(showerror, ex))); fell back to local execution.")
        return nothing
    end
end

function _sw_run_general_op(
    params::Dict{Symbol,Any}, pnames::Vector{String}, pts::Vector{Vector{Any}},
    metrics::Vector{String}, done_cnt::Threads.Atomic{Int}, extra_warns::Vector{String}, ctx::ExecutionContext,
)::Vector{Any}
    op_str = String(strip(String(params[:op])))
    spec = get_op(op_str)
    spec === nothing && _sw_err("usage/unknown-op", "Unknown sweep target operation '$(op_str)'.", "op"; got = op_str)
    pillar_enabled(spec.pillar, ctx.pillar_mask) || _sw_err("usage/pillar-denied", "Operation '$(op_str)' belongs to disabled pillar '$(spec.pillar)'.", "op"; got = op_str)
    base_p = params[:base_params] === nothing ? Dict{String,Any}() :
             (params[:base_params] isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in pairs(params[:base_params])) :
              _sw_err("usage/invalid-type", "Parameter '--base-params' must be a JSON object.", "base_params"))
    for (idx, pt) in enumerate(pts)
        raw_pt = copy(base_p)
        for (pn, pv) in zip(pnames, pt); raw_pt[pn] = pv; end
        pt_params = if idx == 1
            coerce_and_validate_params(spec, raw_pt)
        else
            try
                coerce_and_validate_params(spec, raw_pt)
            catch ex
                ex isa FrdcError && ex.code == "env/cancelled" && rethrow()
                raw_pt
            end
        end
        check_preflight_guardrails!(spec, pt_params, ctx)
    end

    n_pts = length(pts)
    want_bundle = params[:save_bundle] !== nothing && !isempty(strip(String(params[:save_bundle])))
    if params[:shard] === :broker && !want_bundle
        sharded = _sw_broker_shard_op(op_str, base_p, pnames, pts, metrics, extra_warns, ctx; strict = true)
        sharded !== nothing && (ctx.progress_cb !== nothing && try ctx.progress_cb(n_pts, n_pts, "sweep $(n_pts)/$(n_pts)") catch; end; return sharded)
    elseif params[:shard] === :broker && want_bundle
        push!(extra_warns, "Broker sharding does not support --save-bundle; executed locally.")
    end

    loaded_aids = _sw_preload_arena_handles!(base_p, spec, pnames, n_pts, ctx)
    try
        nt = max(1, Threads.nthreads(:default))
        if nt == 1 || n_pts == 1
            return Any[_sw_eval_op_point(i, spec, base_p, pnames, pts[i], metrics, done_cnt, n_pts, ctx) for i in 1:n_pts]
        end
        return _sw_spawn_bounded(n_pts, nt) do i
            _sw_eval_op_point(i, spec, base_p, pnames, pts[i], metrics, done_cnt, n_pts, ctx)
        end
    finally
        for aid in loaded_aids; arena_release!(ctx.arena, aid); end
    end
end

function _sw_typed_param_col(pts::Vector{Vector{Any}}, d::Int)
    vals = Any[pts[i][d] for i in eachindex(pts)]
    all(v -> v isa Bool, vals) && return Bool[v for v in vals]
    all(v -> v isa Integer && !(v isa Bool), vals) && return Int[Int(v) for v in vals]
    all(v -> v isa Real && !(v isa Bool), vals) && return Float64[Float64(v) for v in vals]
    return String[string(v) for v in vals]
end

function _sw_build_table(pnames::Vector{String}, pts::Vector{Vector{Any}}, metrics::Vector{String}, results::Vector{Any}, is_struct::Bool)
    n_pts = length(pts)
    col_syms, col_vecs = Symbol[:point], Any[collect(1:n_pts)]
    for d in eachindex(pnames)
        push!(col_syms, Symbol(pnames[d])); push!(col_vecs, _sw_typed_param_col(pts, d))
    end
    push!(col_syms, :status); push!(col_vecs, String[r.status for r in results])
    if is_struct && isempty(metrics)
        push!(col_syms, :converged); push!(col_vecs, Bool[r.converged for r in results])
        push!(col_syms, :determined); push!(col_vecs, Bool[r.determined for r in results])
        push!(col_syms, :residual_norm); push!(col_vecs, Float64[r.residual_norm for r in results])
    elseif !is_struct && isempty(metrics)
        for k in ("loglik", "aic", "bic", "hqic", "nobs", "r2")
            if any(r -> haskey(r.canon, k) && isfinite(r.canon[k]), results)
                push!(col_syms, Symbol(k)); push!(col_vecs, Float64[get(r.canon, k, NaN) for r in results])
            end
        end
    else
        for (mi, mp) in enumerate(metrics)
            push!(col_syms, Symbol(mp)); push!(col_vecs, Float64[r.metrics[mi] for r in results])
        end
    end
    if any(r -> r.status != "ok" || r.warn !== nothing, results)
        push!(col_syms, :error)
        push!(col_vecs, String[r.warn === nothing ? "" : String(r.warn) for r in results])
    end
    push!(col_syms, :elapsed_ms); push!(col_vecs, Float64[r.elapsed_ms for r in results])
    return NamedTuple{Tuple(col_syms)}(Tuple(col_vecs))
end

function _handle_sweep(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    has_preset = params[:preset] !== nothing && !isempty(strip(String(params[:preset])))
    has_dsl = params[:dsl] !== nothing && !isempty(strip(String(params[:dsl])))
    has_handle = params[:handle] !== nothing && !isempty(strip(String(params[:handle])))
    has_op = params[:op] !== nothing && !isempty(strip(String(params[:op])))
    n_struct = Int(has_preset) + Int(has_dsl) + Int(has_handle)
    (n_struct == 0 && !has_op) && _sw_err("usage/missing-required", "Specify one of --preset, --dsl, --handle, or --op.", "op")
    (n_struct > 1 || (n_struct >= 1 && has_op)) && _sw_err("usage/conflicting-options", "Specify either one structural source (--preset/--dsl/--handle) or --op, not both.", "op")
    params[:solve_order] >= 1 || _sw_err("usage/invalid-type", "Parameter '--solve-order' must be >= 1.", "solve_order"; got = string(params[:solve_order]))

    pnames, pts = _sw_expand_grid(params[:grid], params[:grid_mode], params[:homotopy], params[:max_points], ctx.seed)
    metrics = String[strip(m) for m in params[:metrics] if !isempty(strip(m))]
    done_cnt = Threads.Atomic{Int}(0)
    is_struct = !has_op
    extra_warns = String[]
    results = is_struct ? _sw_run_structural(params, pnames, pts, metrics, done_cnt, extra_warns, ctx) :
                          _sw_run_general_op(params, pnames, pts, metrics, done_cnt, extra_warns, ctx)
    warns = copy(extra_warns)
    for r in results
        st = hasproperty(r, :stderr_text) ? r.stderr_text : ""
        if !isempty(st)
            lock(_stderr_lock_for(ctx.stderr_io)) do
                write(ctx.stderr_io, st)
            end
        end
        hasproperty(r, :warnings) && _append_unique_warnings!(warns, r.warnings)
    end

    tbl = _sw_build_table(pnames, pts, metrics, results, is_struct)
    n_fail = count(r -> r.status != "ok", results)
    n_irf_warn = count(r -> r.status == "ok" && r.warn !== nothing, results)
    n_fail > 0 && push!(warns, "$(n_fail)/$(length(results)) sweep point(s) failed; see the 'error' column for per-point reasons.")
    n_irf_warn > 0 && push!(warns, "$(n_irf_warn)/$(length(results)) sweep point(s) failed to compute requested irf.* metric(s) (indeterminate or solve error); values set to NaN.")
    detail_idxs = Int[i for i in eachindex(results) if results[i].warn !== nothing]
    for i in detail_idxs[1:min(length(detail_idxs), 10)]
        push!(warns, "point $(i): $(results[i].warn)")
    end
    length(detail_idxs) > 10 && push!(warns, "... ($(length(detail_idxs) - 10) more point warning(s); inspect the 'error' column).")
    _append_unique_warnings!(warns, take_warnings!(ctx))
    arts = ArtifactPayload[]
    if params[:save_bundle] !== nothing && !isempty(strip(String(params[:save_bundle])))
        pairs_b = Pair{String,Any}["pt_$(lpad(i, 4, '0'))" => results[i].obj for i in eachindex(results) if results[i].obj !== nothing]
        bmode = Symbol(get(params, :bundle_mode, :merge))
        !isempty(pairs_b) && append!(arts, save_bundle_batch!(pairs_b, strip(String(params[:save_bundle])); ctx = ctx, mode = bmode))
    end
    return (isempty(arts) && isempty(warns)) ? tbl : HandlerResult(tbl; artifacts = arts, warnings = warns)
end

"""
    register_sweep_ops!() -> Nothing

Register the `:control` native parameter sweep operation (`sweep`).
"""
function register_sweep_ops!()::Nothing
    register_op!(OpSpec(
        "sweep", _handle_sweep;
        pillar = :control,
        summary = "Run native multi-point parameter sweeps with CompiledEconomy IR caching, homotopy continuation, and atomic batch bundle persistence.",
        params = ParamSpec[
            ParamSpec(:preset; type = :string, description = "Structural preset name for DSGE parameter sweeps."),
            ParamSpec(:dsl; type = :path, description = "Path to a .jl structural DSL file for parameter sweeps."),
            ParamSpec(:handle; type = :handle, description = "Saved Economy or EconomySteadyState handle for parameter sweeps."),
            ParamSpec(:op; type = :string, description = "Target econometric operation dot-ID for general op sweeps."),
            ParamSpec(:base_params; type = :json, description = "Base JSON parameter object merged with each grid point in op mode."),
            ParamSpec(:grid; type = :json, required = true, description = "JSON object mapping parameter names to value arrays or {min, max, steps} ranges."),
            ParamSpec(:grid_mode; type = :symbol, default = :cartesian, choices = _SWEEP_GRID_MODES, description = "Grid expansion mode: cartesian, zip, or Cranley-Patterson shifted Halton low-discrepancy sequence on first 25 primes ('sobol' accepted as legacy alias)."),
            ParamSpec(:metrics; type = :array_string, default = String[], description = "Dot-path scalar metrics to extract per grid point."),
            ParamSpec(:solve_order; type = :int, default = 1, description = "Perturbation solve order for structural sweeps (>= 1)."),
            ParamSpec(:homotopy; type = :bool, default = true, description = "Chain steady states as warm starts in structural mode and traverse Cartesian grids in snake order (snake-order traversal only in --op mode)."),
            ParamSpec(:save_bundle; type = :path, description = "Optional .jld2 bundle path saving all succeeded point results in one atomic batch (merges into existing bundles by default)."),
            ParamSpec(:bundle_mode; type = :symbol, default = :merge, choices = _SWEEP_BUNDLE_MODES, description = "Write mode when --save-bundle targets an existing .jld2 archive (merge preserves sibling keys, replace overwrites)."),
            ParamSpec(:shard; type = :symbol, default = :auto, choices = _SWEEP_SHARD_MODES, description = "Execution sharding policy (auto [currently local], local, broker [op mode without --save-bundle only])."),
            ParamSpec(:max_points; type = :int, default = 512, description = "Maximum permitted grid points (>= 1)."),
        ],
        accepts_handle = true, produces_handle = false, pure_compute = false,
        cost_class = :heavy, base_mem_mb = 128,
        tags = ["sweep", "grid", "homotopy", "sensitivity", "control"],
    ))
    return nothing
end
