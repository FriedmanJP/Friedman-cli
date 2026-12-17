# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _eir_unwrap_ir(obj)
    cur = obj
    if cur isa MEM.AbstractBlock && hasproperty(cur, :block)
        inner = getproperty(cur, :block)
        inner isa MEM.AbstractBlock && (cur = inner)
    end
    return hasproperty(cur, :ir) ? getproperty(cur, :ir) : cur
end

function _eir_push_block_params!(
    out::Vector{MEM.ParameterDecl},
    seen::Set{Symbol},
    blk::MEM.AbstractBlock,
)::Nothing
    bp = MEM.block_parameters(blk)
    bp isa AbstractDict || return nothing
    for k in sort!(Symbol[Symbol(kk) for kk in keys(bp)]; by = string)
        k in seen && continue
        v = haskey(bp, k) ? bp[k] : bp[string(k)]
        push!(seen, k)
        push!(out, MEM.ParameterDecl(k, Float64(v)))
    end
    return nothing
end

"""
    collect_economy_parameters(obj) -> Vector{MEM.ParameterDecl}

Aggregate deduplicated parameter declarations from an `Economy`, `CompiledEconomy`,
`EconomyIR`, `BlockIR`, `AgentBlockIR`, or `AbstractBlock`, preserving declaration
order (`ir.parameters`, `ir.blocks`, `ir.agents`) with deterministic fallback to
`MEM.block_parameters(b)` for non-`EquationBlock` blocks (such as heterogeneous-agent
and sovereign-default blocks).
"""
function collect_economy_parameters(obj)::Vector{MEM.ParameterDecl}
    out = MEM.ParameterDecl[]
    seen = Set{Symbol}()

    function _push_param!(p::MEM.ParameterDecl)
        p.name in seen && return nothing
        push!(seen, p.name)
        push!(out, p)
        return nothing
    end

    ir = _eir_unwrap_ir(obj)
    if hasproperty(ir, :parameters)
        ps = getproperty(ir, :parameters)
        if ps isa AbstractVector || ps isa Tuple
            for p in ps
                p isa MEM.ParameterDecl && _push_param!(p)
            end
        end
    end
    if hasproperty(ir, :blocks)
        blks = getproperty(ir, :blocks)
        if blks isa AbstractVector || blks isa Tuple
            for b in blks
                if hasproperty(b, :parameters)
                    for p in getproperty(b, :parameters)
                        p isa MEM.ParameterDecl && _push_param!(p)
                    end
                end
            end
        end
    end
    if hasproperty(ir, :agents)
        ags = getproperty(ir, :agents)
        if ags isa AbstractVector || ags isa Tuple
            for a in ags
                if hasproperty(a, :parameters)
                    for p in getproperty(a, :parameters)
                        p isa MEM.ParameterDecl && _push_param!(p)
                    end
                end
            end
        end
    end

    if hasproperty(obj, :blocks)
        eb = getproperty(obj, :blocks)
        if eb isa Tuple || eb isa AbstractVector
            for b in eb
                b isa MEM.AbstractBlock && _eir_push_block_params!(out, seen, b)
            end
        end
    elseif obj isa MEM.AbstractBlock
        _eir_push_block_params!(out, seen, obj)
    end

    return out
end

"""
    collect_free_economy_param_names(obj) -> Vector{Symbol}

Return deduplicated free (non-derived) parameter names across top-level and block
declarations of `obj`.
"""
function collect_free_economy_param_names(obj)::Vector{Symbol}
    return Symbol[p.name for p in collect_economy_parameters(obj) if p.derived_expr === nothing]
end

"""
    collect_economy_variables(obj) -> Vector{MEM.VariableDecl}

Aggregate deduplicated endogenous variable declarations from top-level `ir.variables`
and all constituent `ir.blocks`.
"""
function collect_economy_variables(obj)::Vector{MEM.VariableDecl}
    out = MEM.VariableDecl[]
    seen = Set{Symbol}()

    function _push_var!(v::MEM.VariableDecl)
        v.name in seen && return nothing
        push!(seen, v.name)
        push!(out, v)
        return nothing
    end

    ir = _eir_unwrap_ir(obj)
    if hasproperty(ir, :variables)
        vs = getproperty(ir, :variables)
        if vs isa AbstractVector || vs isa Tuple
            for v in vs
                v isa MEM.VariableDecl && _push_var!(v)
            end
        end
    end
    if hasproperty(ir, :blocks)
        blks = getproperty(ir, :blocks)
        if blks isa AbstractVector || blks isa Tuple
            for b in blks
                if hasproperty(b, :variables)
                    for v in getproperty(b, :variables)
                        v isa MEM.VariableDecl && _push_var!(v)
                    end
                end
            end
        end
    end
    return out
end

"""
    collect_economy_shocks(obj) -> Vector{MEM.ShockDecl}

Aggregate deduplicated exogenous shock declarations from top-level `ir.shocks`,
all `ir.blocks`, and all `ir.agents`.
"""
function collect_economy_shocks(obj)::Vector{MEM.ShockDecl}
    out = MEM.ShockDecl[]
    seen = Set{Symbol}()

    function _push_shock!(s::MEM.ShockDecl)
        s.name in seen && return nothing
        push!(seen, s.name)
        push!(out, s)
        return nothing
    end

    ir = _eir_unwrap_ir(obj)
    if hasproperty(ir, :shocks)
        ss = getproperty(ir, :shocks)
        if ss isa AbstractVector || ss isa Tuple
            for s in ss
                s isa MEM.ShockDecl && _push_shock!(s)
            end
        end
    end
    if hasproperty(ir, :blocks)
        blks = getproperty(ir, :blocks)
        if blks isa AbstractVector || blks isa Tuple
            for b in blks
                if hasproperty(b, :shocks)
                    for s in getproperty(b, :shocks)
                        s isa MEM.ShockDecl && _push_shock!(s)
                    end
                end
            end
        end
    end
    if hasproperty(ir, :agents)
        ags = getproperty(ir, :agents)
        if ags isa AbstractVector || ags isa Tuple
            for a in ags
                if hasproperty(a, :shocks)
                    for s in getproperty(a, :shocks)
                        s isa MEM.ShockDecl && _push_shock!(s)
                    end
                end
            end
        end
    end
    return out
end

"""
    collect_economy_equations(obj) -> Vector{MEM.EquationIR}

Aggregate equation declarations from a `BlockIR`/`EquationBlock` or all constituent
`ir.blocks` of an `Economy`/`CompiledEconomy`/`EconomyIR` without touching
non-existent top-level `EconomyIR.equations`.
"""
function collect_economy_equations(obj)::Vector{MEM.EquationIR}
    out = MEM.EquationIR[]
    ir = _eir_unwrap_ir(obj)
    if hasproperty(ir, :equations)
        eqs = getproperty(ir, :equations)
        if eqs isa AbstractVector || eqs isa Tuple
            for eq in eqs
                eq isa MEM.EquationIR && push!(out, eq)
            end
        end
    end
    if hasproperty(ir, :blocks)
        blks = getproperty(ir, :blocks)
        if blks isa AbstractVector || blks isa Tuple
            for b in blks
                if hasproperty(b, :equations)
                    for eq in getproperty(b, :equations)
                        eq isa MEM.EquationIR && push!(out, eq)
                    end
                end
            end
        end
    end
    return out
end
