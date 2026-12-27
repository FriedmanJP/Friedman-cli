# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

struct _DslPriorsExpanded; expr::Any; end
struct _DslScope; bindings::Dict{Symbol,Any}; parent::Union{Nothing,_DslScope}; end
mutable struct _DslEvalState; steps::Int; in_priors::Bool; current_line::Int; end
_DslEvalState(steps::Int, in_priors::Bool) = _DslEvalState(steps, in_priors, 0)

@inline function _dsl_track_line!(state::_DslEvalState, node)::Nothing
    node isa LineNumberNode && node.line > 0 && (state.current_line = node.line)
    return nothing
end

function _dsl_stage1_parse_and_gate(code::AbstractString, filename::AbstractString)
    isvalid(code) || throw(_dsl_denied("DSL source must be valid UTF-8."))
    nbytes = ncodeunits(code)
    nbytes > _DSL_MAX_BYTES && throw(_dsl_denied("DSL source exceeds $(_DSL_MAX_BYTES) bytes (got $(nbytes))."; got = "$(nbytes) bytes"))

    ast = try
        Meta.parseall(String(code); filename = String(filename))
    catch ex
        ex isa StackOverflowError && throw(_dsl_denied("DSL source exceeds maximum AST nesting depth."))
        throw(_dsl_syntax_err("Failed to parse DSL source: $(sprint(showerror, ex))"))
    end

    node_count = 0
    stack = Tuple{Any,Int,Bool}[(ast, 0, false)]
    while !isempty(stack)
        node, depth, in_macro = pop!(stack)
        node_count += 1
        node_count > _DSL_MAX_NODES && throw(_dsl_denied("DSL AST exceeds $(_DSL_MAX_NODES) nodes."; got = "$(node_count) nodes"))
        depth > _DSL_MAX_DEPTH && throw(_dsl_denied("DSL AST exceeds nesting depth $(_DSL_MAX_DEPTH)."; got = "depth $(depth)"))

        if node isa Symbol
            node in _DSL_BANNED_SYMBOLS && throw(_dsl_denied("Forbidden identifier ':$(node)' in DSL source."; got = string(node)))
            continue
        elseif node isa GlobalRef
            throw(_dsl_denied("Forbidden global reference '$(node.mod).$(node.name)' in DSL source."; got = "$(node.mod).$(node.name)"))
        elseif !(node isa Expr)
            continue
        end

        h = node.head
        if h === :error || h === :incomplete
            throw(_dsl_syntax_err("DSL syntax error: $(isempty(node.args) ? "invalid expression" : string(node.args[1]))"))
        elseif h in _DSL_BANNED_HEADS
            throw(_dsl_denied("Forbidden syntax construct ':$(h)' in DSL source."; got = string(h)))
        elseif !(h in _DSL_STAGE1_ALLOWED_HEADS)
            throw(_dsl_denied("Unsupported expression head ':$(h)' in DSL source."; got = string(h)))
        end

        if h === :(=) && !in_macro && !isempty(node.args)
            lhs = node.args[1]
            lhs isa Expr && (lhs.head === :call || lhs.head === :where) &&
                throw(_dsl_denied("Function definitions are forbidden in DSL source."; got = string(lhs.head)))
        elseif h === :. && length(node.args) == 2
            rhs = node.args[2]
            rhs isa QuoteNode && rhs.value isa Symbol && rhs.value in _DSL_BANNED_SYMBOLS &&
                throw(_dsl_denied("Forbidden member access '.$(rhs.value)' in DSL source."; got = string(rhs.value)))
        elseif h === :macrocall
            isempty(node.args) && throw(_dsl_denied("Malformed macrocall in DSL source."))
            mod_sym, msym = _extract_macro_name(node.args[1])
            msym === nothing && throw(_dsl_denied("Unsupported macro target in DSL source."))
            if !in_macro
                mod_sym !== nothing && !(mod_sym in (:MEM, :MacroEconometricModels)) &&
                    throw(_dsl_denied("Macro qualifier '$(mod_sym).$(msym)' is forbidden."; got = "$(mod_sym).$(msym)"))
                msym in _DSL_TOP_MACROS || throw(_dsl_denied("Macro '$(msym)' is forbidden in DSL source."; got = string(msym)))
            elseif mod_sym !== nothing || !(msym in _DSL_SUB_MACROS)
                throw(_dsl_denied("Nested macro '$(msym)' is forbidden in DSL source."; got = string(msym)))
            end
            for idx in length(node.args):-1:2
                push!(stack, (node.args[idx], depth + 1, true))
            end
            continue
        end

        for idx in length(node.args):-1:1
            push!(stack, (node.args[idx], depth + 1, in_macro))
        end
    end
    return ast
end

function _dsl_stage2_expand(node)
    node isa Expr || return node
    if node.head === :macrocall
        _, msym = _extract_macro_name(node.args[1])
        (msym !== nothing && msym in _DSL_TOP_MACROS) || throw(_dsl_denied("Unexpected macro '$(msym)' during expansion."))
        expanded = try
            macroexpand(MEM, Expr(:macrocall, msym, node.args[2:end]...); recursive = false)
        catch ex
            ex isa FrdcError && rethrow()
            throw(map_exception(ex; op = "structural.build"))
        end
        return msym === Symbol("@priors") ? _DslPriorsExpanded(expanded) : expanded
    end
    return Expr(node.head, Any[_dsl_stage2_expand(a) for a in node.args]...)
end

function _scope_find(scope::_DslScope, k::Symbol)
    cur = scope
    while cur !== nothing
        haskey(cur.bindings, k) && return cur
        cur = cur.parent
    end
    return nothing
end

function _dsl_bind_pattern!(scope::_DslScope, lhs, val; force_local::Bool = false, line::Int = 0)
    if lhs isa Symbol
        owner = force_local ? nothing : _scope_find(scope, lhs)
        (owner === nothing ? scope : owner).bindings[lhs] = val
        return val
    elseif lhs isa Expr && lhs.head === :tuple
        items = collect(val)
        if length(items) != length(lhs.args)
            line_tag = line > 0 ? " at line $(line)" : ""
            throw(FrdcError(
                "usage/dsl-eval-error",
                "Tuple destructuring mismatch$(line_tag): expected $(length(lhs.args)), got $(length(items)).";
                exit_code = 2,
                retryable = true,
                field = "dsl",
                fix_hint = "If this came from comma-separated assignments inside @parameters, @observe, or @priors (e.g. 'a = 1.0, b = 2.0'), use space-separated assignments or a 'begin ... end' block (e.g. '@parameters begin ... end').",
            ))
        end
        for (sym_ex, item) in zip(lhs.args, items)
            _dsl_bind_pattern!(scope, sym_ex, item; force_local = force_local, line = line)
        end
        return val
    end
    throw(_dsl_denied("Unsupported assignment target in DSL."))
end

function _dsl_unwrap_loop_iter(iter)
    if iter isa Expr && iter.head === :block
        stmts = Any[a for a in iter.args if !(a isa LineNumberNode)]
        length(stmts) == 1 && (iter = stmts[1])
    end
    (iter isa Expr && iter.head === :(=) && length(iter.args) == 2) || throw(_dsl_denied("Unsupported loop header in DSL."))
    return iter
end

function _dsl_eval_vcat(args::Vector{Any}, scope::_DslScope, state::_DslEvalState; typed = nothing)
    if any(a -> a isa Expr && a.head === :row, args)
        row_lens, flat = Int[], Any[]
        for a in args
            if a isa Expr && a.head === :row
                push!(row_lens, length(a.args))
                for el in a.args; push!(flat, _dsl_eval(el, scope, state)); end
            else
                push!(row_lens, 1); push!(flat, _dsl_eval(a, scope, state))
            end
        end
        _dsl_check_concat_len(flat)
        return typed === nothing ? Base.hvcat(Tuple(row_lens), flat...) : Base.typed_hvcat(typed, Tuple(row_lens), flat...)
    end
    vals = Any[_dsl_eval(a, scope, state) for a in args]
    _dsl_check_concat_len(vals)
    return typed === nothing ? vcat(vals...) : Base.typed_vcat(typed, vals...)
end

function _dsl_eval_tuple(args::Vector{Any}, scope::_DslScope, state::_DslEvalState)
    if !isempty(args) && args[1] isa Expr && args[1].head === :parameters
        ks, vs = Symbol[], Any[]
        for p in args[1].args
            if p isa Expr && (p.head === :kw || p.head === :(=)) && p.args[1] isa Symbol
                push!(ks, p.args[1]::Symbol); push!(vs, _dsl_eval(p.args[2], scope, state))
            elseif p isa Symbol
                push!(ks, p); push!(vs, _dsl_eval(p, scope, state))
            else
                throw(_dsl_denied("Unsupported named-tuple field in DSL."))
            end
        end
        length(ks) > _DSL_MAX_TUPLE_LEN && throw(_dsl_denied("NamedTuple length exceeds DSL limit."))
        return NamedTuple{Tuple(ks)}(Tuple(vs))
    elseif !isempty(args) && all(a -> a isa Expr && a.head === :(=) && a.args[1] isa Symbol, args)
        length(args) > _DSL_MAX_TUPLE_LEN && throw(_dsl_denied("NamedTuple length exceeds DSL limit."))
        return NamedTuple{Tuple(Symbol[a.args[1]::Symbol for a in args])}(Tuple(Any[_dsl_eval(a.args[2], scope, state) for a in args]))
    end
    vals = Any[]
    for a in args
        if a isa Expr && a.head === :...
            _dsl_safe_splat!(vals, _dsl_eval(a.args[1], scope, state), _DSL_MAX_TUPLE_LEN)
        else
            length(vals) >= _DSL_MAX_TUPLE_LEN && throw(_dsl_denied("Tuple length exceeds DSL limit ($(_DSL_MAX_TUPLE_LEN))."))
            push!(vals, _dsl_eval(a, scope, state))
        end
    end
    return Tuple(vals)
end

function _dsl_eval_call(ex::Expr, scope::_DslScope, state::_DslEvalState)
    callee = ex.args[1]
    if callee isa Symbol && haskey(_DSL_BROADCAST_OPS, callee)
        bargs = Any[_dsl_eval(a, scope, state) for a in ex.args[2:end]]
        _dsl_check_broadcast_bounds(bargs)
        return broadcast(_DSL_BROADCAST_OPS[callee], bargs...)
    end

    fn = _dsl_eval(callee, scope, state)
    _dsl_is_allowed_callable(fn, state.in_priors) ||
        throw(_dsl_denied("Call target '$(callee)' is not permitted in DSL sandbox."; got = string(callee)))

    pos, kws = Any[], Pair{Symbol,Any}[]
    for a in ex.args[2:end]
        if a isa Expr && a.head === :parameters
            for p in a.args
                if p isa Expr && (p.head === :kw || p.head === :(=)) && p.args[1] isa Symbol
                    push!(kws, (p.args[1]::Symbol) => _dsl_eval(p.args[2], scope, state))
                elseif p isa Symbol
                    push!(kws, p => _dsl_eval(p, scope, state))
                elseif p isa Expr && p.head === :...
                    for (k, v) in pairs(_dsl_eval(p.args[1], scope, state))
                        length(kws) >= _DSL_MAX_TUPLE_LEN && throw(_dsl_denied("Keyword splat exceeds DSL limit."))
                        push!(kws, Symbol(k) => v)
                    end
                else
                    throw(_dsl_denied("Unsupported keyword argument form in DSL."))
                end
            end
        elseif a isa Expr && a.head === :kw && a.args[1] isa Symbol
            push!(kws, (a.args[1]::Symbol) => _dsl_eval(a.args[2], scope, state))
        elseif a isa Expr && a.head === :...
            _dsl_safe_splat!(pos, _dsl_eval(a.args[1], scope, state), _DSL_MAX_ALLOC_LEN)
        else
            push!(pos, _dsl_eval(a, scope, state))
        end
    end
    _dsl_check_alloc_bounds(fn, pos)
    if fn === MEM.compile && isempty(kws) && length(pos) == 1 && (pos[1] isa MEM.Economy || pos[1] isa MEM.EconomyIR)
        return compiled_cache_get_or_compile(pos[1])
    elseif fn === MEM.Economy
        c_idx = findlast(p -> p.first === :compile_now, kws)
        if c_idx !== nothing && kws[c_idx].second === true
            kws_noc = Pair{Symbol,Any}[(p.first === :compile_now ? (:compile_now => false) : p) for p in kws]
            econ = fn(pos...; kws_noc...)
            if econ isa MEM.Economy
                ce = compiled_cache_get_or_compile(econ.ir)
                return MEM.Economy(econ.name, econ.blocks, econ.ir, ce)
            end
            return econ
        end
    elseif fn === MEM.update_params && length(pos) >= 1 && pos[1] isa MEM.Economy
        if length(pos) == 2 && pos[2] isa AbstractDict && isempty(kws)
            return _update_economy_params_cached(pos[1], Dict{Symbol,Float64}(Symbol(k) => Float64(v) for (k, v) in pairs(pos[2])))
        elseif length(pos) == 1 && !isempty(kws)
            return _update_economy_params_cached(pos[1], Dict{Symbol,Float64}(k => Float64(v) for (k, v) in kws))
        end
    end
    return isempty(kws) ? fn(pos...) : fn(pos...; kws...)
end

function _dsl_eval_dot(node::Expr, scope::_DslScope, state::_DslEvalState)
    if length(node.args) == 2 && node.args[2] isa Expr && node.args[2].head === :tuple
        fn = _dsl_eval(node.args[1], scope, state)
        _dsl_is_allowed_callable(fn, state.in_priors) || throw(_dsl_denied("Broadcast target is not permitted in DSL."))
        bargs = Any[_dsl_eval(a, scope, state) for a in node.args[2].args]
        _dsl_check_broadcast_bounds(bargs)
        return broadcast(fn, bargs...)
    elseif length(node.args) == 2 && node.args[2] isa QuoteNode && node.args[2].value isa Symbol
        obj = _dsl_eval(node.args[1], scope, state)
        prop = node.args[2].value::Symbol
        obj isa Module && return _dsl_resolve_module_attr(obj, prop, state.in_priors)
        if obj isa NamedTuple || obj isa Union{
            MEM.Economy, MEM.EquationBlock, MEM.AgentBlock,
            MEM.EndogenousPricingBlock, MEM.EndogenousMarkovHAAgentBlock,
            MEM.BlockIR, MEM.AgentBlockIR, MEM.EconomyIR, MEM.OptimizeIR,
            MEM.EpsteinZin, MEM.EpsteinZinIR, MEM.TwoStateEmployment,
            MEM.ArellanoCost, MEM.QuadraticCost, MEM.ProportionalCost,
            MEM.RiskNeutralLender, MEM.RiskAverseLender,
            MEM.ObservationModel, MEM.PriorSpec, MEM.JointPrior,
        }
            prop in (:kernel_cache, :ss_plan_cache) &&
                throw(_dsl_denied("Property access '.$(prop)' is not permitted on $(typeof(obj))."; got = string(prop)))
            return getproperty(obj, prop)
        end
        throw(_dsl_denied("Property access '.$(prop)' is not permitted on $(typeof(obj))."; got = string(prop)))
    end
    throw(_dsl_denied("Unsupported dot expression in DSL."))
end

function _dsl_eval_ref(node::Expr, scope::_DslScope, state::_DslEvalState)
    target = _dsl_eval(node.args[1], scope, state)
    if target isa Type
        _dsl_is_allowed_type(target) || throw(_dsl_denied("Forbidden element type '$(target)' in typed vector."))
        els = Any[]
        for a in node.args[2:end]
            a isa Expr && a.head === :... ? _dsl_safe_splat!(els, _dsl_eval(a.args[1], scope, state), _DSL_MAX_ALLOC_LEN) : push!(els, _dsl_eval(a, scope, state))
        end
        out = Vector{target}(undef, length(els))
        for i in eachindex(els)
            out[i] = els[i]
        end
        return out
    elseif target isa Union{AbstractArray,Tuple,NamedTuple,AbstractDict,AbstractString,AbstractRange}
        return getindex(target, Any[_dsl_eval(a, scope, state) for a in node.args[2:end]]...)
    end
    throw(_dsl_denied("Indexing not permitted on value of type $(typeof(target))."))
end

function _dsl_eval(node, scope::_DslScope, state::_DslEvalState)
    state.steps += 1
    state.steps > _DSL_MAX_EVAL_STEPS && throw(_dsl_denied("DSL evaluation exceeded step budget ($(_DSL_MAX_EVAL_STEPS))."))

    if node isa _DslPriorsExpanded
        prev = state.in_priors
        state.in_priors = true
        try
            return _dsl_eval(node.expr, scope, state)
        finally
            state.in_priors = prev
        end
    elseif node isa LineNumberNode
        _dsl_track_line!(state, node)
        return nothing
    elseif node isa QuoteNode
        return node.value
    elseif node isa Union{Number,AbstractString,Char,Bool,Nothing,Missing}
        return node
    elseif node isa Vector{Symbol}
        return copy(node)
    elseif node isa Module
        (node === MEM || node === MEM.Presets || node === _DIST_MOD) && return node
        throw(_dsl_denied("Module '$(node)' is forbidden in DSL."; got = string(node)))
    elseif node isa GlobalRef
        return _dsl_resolve_module_attr(node.mod, node.name, state.in_priors)
    elseif node isa Symbol
        owner = _scope_find(scope, node)
        owner !== nothing && return owner.bindings[node]
        haskey(_DSL_VALUE_ALLOWLIST, node) && return _DSL_VALUE_ALLOWLIST[node]
        haskey(_DSL_DIST_ALLOWLIST, node) && return _DSL_DIST_ALLOWLIST[node]
        state.in_priors && haskey(_DSL_PRIORS_EXTRA_ALLOWLIST, node) && return _DSL_PRIORS_EXTRA_ALLOWLIST[node]
        if node === :E_expect
            throw(FrdcError(
                "usage/dsl-sandbox-denied",
                "Symbol ':E_expect' is not supported in Mode B .jl DSL source.";
                exit_code = 2,
                retryable = true,
                field = "dsl",
                got = "E_expect",
                fix_hint = "Use Unicode '𝔼[...]' in Mode B .jl DSL files (for example '𝔼[y[t+1]]'), or use Mode A JSON (--spec) where 'E_expect(...)' is supported.",
            ))
        end
        throw(_dsl_denied("Undefined or forbidden DSL symbol ':$(node)'."; got = string(node)))
    elseif node isa Function || node isa Type
        (_dsl_is_allowed_callable(node, state.in_priors) || _dsl_is_allowed_type(node)) && return node
        throw(_dsl_denied("Forbidden literal callable/type in DSL."))
    elseif !(node isa Expr)
        return node
    end

    h = node.head
    if h === :block || h === :toplevel
        last_val = nothing
        for st in node.args
            if st isa LineNumberNode
                _dsl_track_line!(state, st)
                continue
            end
            last_val = _dsl_eval(st, scope, state)
        end
        return last_val
    elseif h === :let
        child = _DslScope(Dict{Symbol,Any}(), scope)
        hdr = node.args[1]
        for b in (hdr isa Expr && hdr.head === :block ? hdr.args : Any[hdr])
            if b isa LineNumberNode
                _dsl_track_line!(state, b)
                continue
            end
            b isa Expr && b.head === :(=) ? _dsl_bind_pattern!(child, b.args[1], _dsl_eval(b.args[2], child, state); force_local = true, line = state.current_line) :
                (b isa Symbol && (child.bindings[b] = nothing))
        end
        return _dsl_eval(node.args[2], child, state)
    elseif h === :local
        state.in_priors || throw(_dsl_denied("Local declarations are not permitted outside @priors."))
        last_val = nothing
        for a in node.args
            last_val = a isa Expr && a.head === :(=) ? _dsl_bind_pattern!(scope, a.args[1], _dsl_eval(a.args[2], scope, state); force_local = true, line = state.current_line) :
                (a isa Symbol ? (scope.bindings[a] = nothing) : last_val)
        end
        return last_val
    elseif h === :(=)
        return _dsl_bind_pattern!(scope, node.args[1], _dsl_eval(node.args[2], scope, state); force_local = false, line = state.current_line)
    elseif h === :if || h === :elseif
        cond = _dsl_eval(node.args[1], scope, state)
        cond isa Bool || throw(FrdcError("usage/dsl-eval-error", "Condition in DSL must evaluate to Bool."; exit_code = 2, field = "dsl"))
        return cond ? _dsl_eval(node.args[2], scope, state) : (length(node.args) == 3 ? _dsl_eval(node.args[3], scope, state) : nothing)
    elseif h === :&&
        lhs = _dsl_eval(node.args[1], scope, state)
        lhs isa Bool || throw(FrdcError("usage/dsl-eval-error", "Left operand of && must be Bool."; exit_code = 2, field = "dsl"))
        return lhs ? _dsl_eval(node.args[2], scope, state) : false
    elseif h === :||
        lhs = _dsl_eval(node.args[1], scope, state)
        lhs isa Bool || throw(FrdcError("usage/dsl-eval-error", "Left operand of || must be Bool."; exit_code = 2, field = "dsl"))
        return lhs ? true : _dsl_eval(node.args[2], scope, state)
    elseif h === :for
        state.in_priors || throw(_dsl_denied("Loops are forbidden in DSL source."))
        iter = _dsl_unwrap_loop_iter(node.args[1])
        coll = _dsl_eval(iter.args[2], scope, state)
        hasmethod(length, Tuple{typeof(coll)}) && length(coll) > _DSL_MAX_LOOP_ITERS &&
            throw(_dsl_denied("Loop iteration limit exceeded in DSL."))
        count = 0
        for item in coll
            count += 1
            count > _DSL_MAX_LOOP_ITERS && throw(_dsl_denied("Loop iteration limit exceeded in DSL."))
            lscope = _DslScope(Dict{Symbol,Any}(), scope)
            _dsl_bind_pattern!(lscope, iter.args[1], item; force_local = true, line = state.current_line)
            _dsl_eval(node.args[2], lscope, state)
        end
        return nothing
    elseif h === :string
        return string(Any[_dsl_eval(a, scope, state) for a in node.args]...)
    elseif h === :tuple
        return _dsl_eval_tuple(node.args, scope, state)
    elseif h === :vect
        vals = Any[]
        for a in node.args
            a isa Expr && a.head === :... ? _dsl_safe_splat!(vals, _dsl_eval(a.args[1], scope, state), _DSL_MAX_ALLOC_LEN) : push!(vals, _dsl_eval(a, scope, state))
        end
        return Base.vect(vals...)
    elseif h === :vcat
        return _dsl_eval_vcat(node.args, scope, state)
    elseif h === :hcat
        vals = Any[_dsl_eval(a, scope, state) for a in node.args]
        _dsl_check_concat_len(vals)
        return hcat(vals...)
    elseif h === :typed_vcat
        T = _dsl_eval(node.args[1], scope, state)
        _dsl_is_allowed_type(T) || throw(_dsl_denied("Forbidden element type in typed array literal."))
        return _dsl_eval_vcat(node.args[2:end], scope, state; typed = T)
    elseif h === :typed_hcat
        T = _dsl_eval(node.args[1], scope, state)
        _dsl_is_allowed_type(T) || throw(_dsl_denied("Forbidden element type in typed array literal."))
        vals = Any[_dsl_eval(a, scope, state) for a in node.args[2:end]]
        _dsl_check_concat_len(vals)
        return Base.typed_hcat(T, vals...)
    elseif h === :curly
        return _dsl_apply_curly(_dsl_eval(node.args[1], scope, state), Any[_dsl_eval(a, scope, state) for a in node.args[2:end]])
    elseif h === :ref
        return _dsl_eval_ref(node, scope, state)
    elseif h === :.
        return _dsl_eval_dot(node, scope, state)
    elseif h === :comparison
        cur = _dsl_eval(node.args[1], scope, state)
        for i in 2:2:length(node.args)
            op = _dsl_eval(node.args[i], scope, state)
            _dsl_is_allowed_callable(op, state.in_priors) || throw(_dsl_denied("Forbidden comparison operator."))
            nxt = _dsl_eval(node.args[i + 1], scope, state)
            op(cur, nxt) || return false
            cur = nxt
        end
        return true
    elseif h === :comprehension
        gen = node.args[1]
        (gen isa Expr && gen.head === :generator && length(gen.args) == 2) || throw(_dsl_denied("Unsupported comprehension form."))
        iter = _dsl_unwrap_loop_iter(gen.args[2])
        coll = _dsl_eval(iter.args[2], scope, state)
        hasmethod(length, Tuple{typeof(coll)}) && length(coll) > _DSL_MAX_LOOP_ITERS &&
            throw(_dsl_denied("Comprehension exceeded iteration limit."))
        results = Any[]
        for item in coll
            length(results) >= _DSL_MAX_LOOP_ITERS && throw(_dsl_denied("Comprehension exceeded iteration limit."))
            cscope = _DslScope(Dict{Symbol,Any}(), scope)
            _dsl_bind_pattern!(cscope, iter.args[1], item; force_local = true, line = state.current_line)
            push!(results, _dsl_eval(gen.args[1], cscope, state))
        end
        return Base.vect(results...)
    elseif h === :call
        return _dsl_eval_call(node, scope, state)
    end
    throw(_dsl_denied("Unsupported AST head ':$(h)' during DSL evaluation."; got = string(h)))
end

"""
    eval_dsl_string(code::AbstractString; filename="dsl.jl", return_bindings=false)

Evaluate a `MacroEconometricModels` v2.2.0 declarative DSL snippet (`@model`,
`@block`, `@agent`, `@observe`, `@priors`, `Economy(...)`, `Presets.*`) via a
zero-`eval` 3-stage capability-bound AST interpreter with zero world-age churn.
"""
function eval_dsl_string(code::AbstractString; filename::AbstractString = "dsl.jl", return_bindings::Bool = false)
    ast = _dsl_stage1_parse_and_gate(code, filename)
    expanded = _dsl_stage2_expand(ast)
    root = _DslScope(Dict{Symbol,Any}(), nothing)
    state = _DslEvalState(0, false, 0)
    raw_stmts = expanded isa Expr && expanded.head === :toplevel ? expanded.args : Any[expanded]
    any(a -> !(a isa LineNumberNode), raw_stmts) || throw(FrdcError("usage/empty-dsl", "DSL source contains no expressions."; exit_code = 2, field = "dsl"))
    last_val, last_is_assign = nothing, false
    try
        for st in raw_stmts
            if st isa LineNumberNode
                _dsl_track_line!(state, st)
                continue
            end
            last_is_assign = (st isa Expr && st.head === :(=))
            last_val = _dsl_eval(st, root, state)
        end
    catch ex
        ex isa FrdcError && rethrow()
        ex isa MEM.MacroModelError && throw(map_exception(ex; op = "structural.build"))
        rethrow()
    end
    return_bindings && return copy(root.bindings)
    if last_is_assign && length(root.bindings) > 1
        struct_vals = Any[v for v in values(root.bindings) if _is_structural_artifact(v)]
        if length(struct_vals) > 1
            if last_val isa MEM.Economy
                has_peer = any(v -> v !== last_val && !(v isa MEM.AbstractBlock), struct_vals)
                return has_peer ? copy(root.bindings) : last_val
            end
            return copy(root.bindings)
        end
    end
    return last_val
end

"""
    load_dsl_file(path::AbstractString; ctx=current_ctx(), return_bindings=false)

Load and evaluate a confined `.jl` structural DSL file through the zero-`eval`
AST sandbox interpreter.
"""
function load_dsl_file(path::AbstractString; ctx::ExecutionContext = current_ctx(), return_bindings::Bool = false)
    resolved = resolve_confined_path(path, ctx)
    isfile(resolved) || throw(FrdcError("data/file-not-found", "DSL file not found: '$(path)'."; exit_code = 3, field = "dsl", got = String(path), fix_hint = "Verify the .jl DSL file path exists and is readable."))
    sz = filesize(resolved)
    sz > _DSL_MAX_BYTES && throw(_dsl_denied("DSL file '$(path)' exceeds $(_DSL_MAX_BYTES) bytes (got $(sz))."; got = "$(sz) bytes"))
    return eval_dsl_string(read(resolved, String); filename = basename(resolved), return_bindings = return_bindings)
end
