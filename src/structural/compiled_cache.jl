# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

mutable struct _CompiledCacheState
    entries::Dict{String,Tuple{UInt64,MEM.CompiledEconomy{MEM.TapeKernel}}}
    clock::UInt64
    max_entries::Int
    hits::Int
    misses::Int
    evictions::Int
end

"""
    CompiledEconomyCache(; max_entries = 64)

Thread-safe `Base.Lockable` LRU cache of `MEM.CompiledEconomy` objects keyed by
parameter-value-invariant structural IR SHA-256 digests.
"""
struct CompiledEconomyCache
    state::Base.Lockable{_CompiledCacheState,ReentrantLock}
end

CompiledEconomyCache(; max_entries::Int = 64) = CompiledEconomyCache(
    Base.Lockable(_CompiledCacheState(Dict{String,Tuple{UInt64,MEM.CompiledEconomy{MEM.TapeKernel}}}(), UInt64(0), max(1, max_entries), 0, 0, 0), ReentrantLock()),
)

const GLOBAL_COMPILED_CACHE = CompiledEconomyCache(; max_entries = 64)

function _cc_hash_sym!(sha::SHA.SHA256_CTX, se::MEM.SymExpr)::Nothing
    _sha_tag!(sha, 0x31); _sha_str!(sha, String(se.kind))
    v = se.val
    if v isa MEM.ExpectationNode
        _sha_tag!(sha, 0x32); _sha_str!(sha, String(v.info)); _sha_val!(sha, v.vintage); _sha_str!(sha, String(v.mode))
    else
        _sha_val!(sha, v)
    end
    _sha_u64!(sha, UInt64(length(se.args)))
    for a in se.args; _cc_hash_sym!(sha, a); end
    return nothing
end

function _cc_hash_decls!(sha::SHA.SHA256_CTX, params, vars, shocks, infos, cons, ss_exprs, cals)::Nothing
    _sha_u64!(sha, UInt64(length(params)))
    for p in params
        _sha_str!(sha, String(p.name)); _sha_val!(sha, p.bounds); _sha_str!(sha, String(p.role))
        p.derived_expr === nothing ? _sha_tag!(sha, 0x00) : (_sha_tag!(sha, 0x01); _cc_hash_sym!(sha, p.derived_expr))
    end
    _sha_u64!(sha, UInt64(length(vars)))
    for v in vars; _sha_str!(sha, String(v.name)); _sha_val!(sha, v.bounds); _sha_str!(sha, String(v.scale)); _sha_val!(sha, v.auxiliary); end
    _sha_u64!(sha, UInt64(length(shocks)))
    for s in shocks; _sha_str!(sha, String(s.name)); _sha_val!(sha, s.std); _sha_str!(sha, String(s.distribution)); _sha_val!(sha, s.std_param); end
    _sha_u64!(sha, UInt64(length(infos)))
    for inf in infos
        _sha_str!(sha, String(inf.name)); _sha_str!(sha, String(inf.kind))
        _sha_str!(sha, inf.structure === nothing ? "nothing" : repr(inf.structure)); _sha_str!(sha, String(inf.noise))
        for (k, ex) in inf.param_bindings; _sha_str!(sha, String(k)); _cc_hash_sym!(sha, ex); end
        inf.discount !== nothing && _cc_hash_sym!(sha, inf.discount)
        for (k, ex) in inf.blocks; _sha_str!(sha, String(k)); _cc_hash_sym!(sha, ex); end
    end
    _sha_u64!(sha, UInt64(length(cons)))
    for c in cons
        _sha_str!(sha, String(c.label)); _sha_str!(sha, String(c.kind)); _sha_str!(sha, String(c.op))
        _cc_hash_sym!(sha, c.lhs); _cc_hash_sym!(sha, c.rhs); _sha_val!(sha, c.target_eq)
    end
    _sha_u64!(sha, UInt64(length(ss_exprs)))
    for (k, ex) in ss_exprs; _sha_str!(sha, String(k)); _cc_hash_sym!(sha, ex); end
    _sha_u64!(sha, UInt64(length(cals)))
    for cal in cals; _sha_str!(sha, String(cal.param)); _cc_hash_sym!(sha, cal.expr); end
    return nothing
end

"""
    compiled_cache_key(ir::MEM.EconomyIR) -> String
    compiled_cache_key(econ::MEM.Economy) -> String

Compute a SHA-256 structural IR digest (equations, variables, parameter signatures,
shocks, constraints, information, metadata, `MEMS_VERSION`), invariant to free parameter values.
"""
function compiled_cache_key(ir::MEM.EconomyIR)::String
    sha = SHA.SHA256_CTX()
    _sha_str!(sha, "cir-v1"); _sha_str!(sha, MEMS_VERSION); _sha_str!(sha, String(ir.name))
    _sha_u64!(sha, UInt64(length(ir.blocks)))
    for b in ir.blocks
        _sha_str!(sha, String(b.name)); _sha_val!(sha, b.inputs); _sha_val!(sha, b.outputs)
        _cc_hash_decls!(sha, b.parameters, b.variables, b.shocks, b.information, b.constraints, b.steady_state_exprs, b.calibrations)
        _sha_u64!(sha, UInt64(length(b.equations)))
        for eq in b.equations
            _sha_str!(sha, String(eq.label)); _cc_hash_sym!(sha, eq.lhs); _cc_hash_sym!(sha, eq.rhs)
            _sha_val!(sha, eq.defines); _sha_val!(sha, eq.auxiliary)
            for (rk, (rl, rr)) in eq.regimes; _sha_str!(sha, String(rk)); _cc_hash_sym!(sha, rl); _cc_hash_sym!(sha, rr); end
        end
        _sha_str!(sha, b.optimize === nothing ? "none" : repr(b.optimize))
    end
    for a in ir.agents; _sha_str!(sha, String(a.name)); _sha_str!(sha, String(a.clock)); _sha_str!(sha, String(a.horizon)); end
    _cc_hash_decls!(sha, ir.parameters, ir.variables, ir.shocks, ir.information, ir.constraints, ir.steady_state_exprs, ir.calibrations)
    for (s1, s2, val) in ir.shock_correlations
        _sha_str!(sha, String(s1)); _sha_str!(sha, String(s2))
        val isa MEM.SymExpr ? _cc_hash_sym!(sha, val) : _sha_val!(sha, val)
    end
    for (mk, mv) in sort!(Tuple{String,String}[(String(k), repr(v)) for (k, v) in ir.metadata]; by = first); _sha_str!(sha, mk); _sha_str!(sha, mv); end
    return "cir:" * bytes2hex(SHA.digest!(sha))
end

compiled_cache_key(econ::MEM.Economy)::String = compiled_cache_key(econ.ir)
compiled_cache_key(ce::MEM.CompiledEconomy)::String = compiled_cache_key(ce.ir)

function _cc_collect_free_params(ir::MEM.EconomyIR)::Dict{Symbol,Float64}
    out = Dict{Symbol,Float64}()
    for p in ir.parameters; p.derived_expr === nothing && !haskey(out, p.name) && (out[p.name] = Float64(p.value)); end
    for blk in ir.blocks, p in blk.parameters; p.derived_expr === nothing && !haskey(out, p.name) && (out[p.name] = Float64(p.value)); end
    for ag in ir.agents, p in ag.parameters; p.derived_expr === nothing && !haskey(out, p.name) && (out[p.name] = Float64(p.value)); end
    return out
end

_cc_rewrite_params(ps::Vector{MEM.ParameterDecl}, upd::Dict{Symbol,Float64}) = MEM.ParameterDecl[
    (p.derived_expr === nothing && haskey(upd, p.name)) ?
        MEM.ParameterDecl(p.name, upd[p.name]; bounds = p.bounds, role = p.role, description = p.description) : p
    for p in ps
]

_cc_clone_block(b::MEM.BlockIR, upd::Dict{Symbol,Float64}) = MEM.BlockIR(
    b.name; inputs = copy(b.inputs), outputs = copy(b.outputs), parameters = _cc_rewrite_params(b.parameters, upd),
    variables = copy(b.variables), shocks = copy(b.shocks), information = copy(b.information),
    equations = copy(b.equations), constraints = copy(b.constraints),
    steady_state_exprs = copy(b.steady_state_exprs), calibrations = copy(b.calibrations), optimize = b.optimize,
)

_cc_clone_ir(ir::MEM.EconomyIR, blks::Vector{MEM.BlockIR}, ps::Vector{MEM.ParameterDecl}) = MEM.EconomyIR(
    ir.name; blocks = blks, agents = ir.agents, parameters = ps, variables = ir.variables, shocks = ir.shocks,
    shock_correlations = ir.shock_correlations, information = ir.information, constraints = ir.constraints,
    steady_state_exprs = ir.steady_state_exprs, calibrations = ir.calibrations, metadata = ir.metadata,
)

function _cc_rebind_compiled(base_ce::MEM.CompiledEconomy{K}, ir::MEM.EconomyIR)::MEM.CompiledEconomy{K} where {K}
    pdict = _cc_collect_free_params(ir)
    fnames = base_ce.partition.free_params
    th_free = Float64[get(pdict, fnames[i], base_ce.param_values[i]) for i in eachindex(fnames)]
    new_pvals = isdefined(MEM, :_build_full_params) ? Vector{Float64}(MEM._build_full_params(base_ce, th_free)) : copy(th_free)
    if length(new_pvals) == length(base_ce.param_values) &&
       all(i -> (isnan(new_pvals[i]) && isnan(base_ce.param_values[i])) || (new_pvals[i] == base_ce.param_values[i]), eachindex(new_pvals))
        return base_ce
    end
    ol = base_ce.lowered_ir
    new_lir = _cc_clone_ir(ol, MEM.BlockIR[_cc_clone_block(b, pdict) for b in ol.blocks], _cc_rewrite_params(ol.parameters, pdict))
    return MEM.CompiledEconomy{K}(
        ir, new_lir, base_ce.original_endog, base_ce.endog, base_ce.exog, base_ce.is_auxiliary,
        base_ce.scale, base_ce.forward_indices, base_ce.max_lag, base_ce.max_lead, base_ce.partition,
        base_ce.sparsity, new_pvals, base_ce.param_index, base_ce.endog_index, base_ce.exog_index,
        base_ce.information, base_ce.expectation_aux, base_ce.kernel, base_ce.derived_kernel,
        base_ce.derived_target_indices, base_ce.ss_override_kernel, base_ce.ss_override_var_indices,
        base_ce.optimize, base_ce.foc_labels, base_ce.ss_plan_cache,
    )
end

function compiled_cache_get_or_compile(
    target::Union{MEM.Economy,MEM.EconomyIR}; cache::CompiledEconomyCache = GLOBAL_COMPILED_CACHE,
)::MEM.CompiledEconomy{MEM.TapeKernel}
    ir = target isa MEM.Economy ? target.ir : target
    key = compiled_cache_key(ir)
    cached = lock(cache.state) do st
        entry = get(st.entries, key, nothing)
        if entry !== nothing
            st.clock += UInt64(1); st.entries[key] = (st.clock, entry[2]); st.hits += 1
            return entry[2]
        end
        st.misses += 1
        return nothing
    end
    cached !== nothing && return _cc_rebind_compiled(cached, ir)
    compiled = (target isa MEM.Economy && target.compiled !== nothing) ? target.compiled : MEM.compile(ir)
    lock(cache.state) do st
        st.clock += UInt64(1); st.entries[key] = (st.clock, compiled)
        while length(st.entries) > st.max_entries
            vk, vts = "", typemax(UInt64)
            for (ek, (ts, _)) in st.entries; ts < vts && (vts = ts; vk = ek); end
            delete!(st.entries, vk); st.evictions += 1
        end
    end
    return compiled
end

compiled_cache_get_or_compile(cache::CompiledEconomyCache, target::Union{MEM.Economy,MEM.EconomyIR})::MEM.CompiledEconomy{MEM.TapeKernel} =
    compiled_cache_get_or_compile(target; cache = cache)

function _update_economy_params_cached(
    econ::MEM.Economy, updates::AbstractDict{Symbol,<:Real}; cache::CompiledEconomyCache = GLOBAL_COMPILED_CACHE,
)::MEM.Economy
    upd = Dict{Symbol,Float64}(Symbol(k) => Float64(v) for (k, v) in updates)
    new_blocks, new_blk_irs = MEM.AbstractBlock[], MEM.BlockIR[]
    for blk in econ.blocks
        if blk isa MEM.EquationBlock
            nb = _cc_clone_block(blk.ir, upd); push!(new_blocks, MEM.EquationBlock(nb, blk.kernel_cache)); push!(new_blk_irs, nb)
        else
            push!(new_blocks, blk)
        end
    end
    new_ir = _cc_clone_ir(econ.ir, isempty(new_blk_irs) ? econ.ir.blocks : new_blk_irs, _cc_rewrite_params(econ.ir.parameters, upd))
    ce_new = (isempty(econ.ir.agents) && all(b -> b isa MEM.EquationBlock, new_blocks)) ?
        compiled_cache_get_or_compile(new_ir; cache = cache) : nothing
    return MEM.Economy(econ.name, new_blocks, new_ir, ce_new)
end

function compiled_cache_stats(cache::CompiledEconomyCache = GLOBAL_COMPILED_CACHE)::Dict{String,Any}
    return lock(cache.state) do st
        tot = st.hits + st.misses
        Dict{String,Any}("entries" => length(st.entries), "max_entries" => st.max_entries,
            "hits" => st.hits, "misses" => st.misses, "evictions" => st.evictions,
            "hit_rate" => tot > 0 ? Float64(st.hits) / Float64(tot) : 0.0)
    end
end

function compiled_cache_clear!(cache::CompiledEconomyCache = GLOBAL_COMPILED_CACHE)::Nothing
    lock(st -> (empty!(st.entries); st.clock = UInt64(0); st.hits = 0; st.misses = 0; st.evictions = 0), cache.state)
    return nothing
end
