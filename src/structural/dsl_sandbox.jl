# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _DSL_MAX_BYTES = 512 * 1024
const _DSL_MAX_NODES = 25_000
const _DSL_MAX_DEPTH = 64
const _DSL_MAX_EVAL_STEPS = 200_000
const _DSL_MAX_LOOP_ITERS = 10_000
const _DSL_MAX_ALLOC_LEN = 100_000
const _DSL_MAX_TUPLE_LEN = 1_024
const _DIST_MOD = MEM.Distributions

const _DSL_TOP_MACROS = (
    Symbol("@model"), Symbol("@block"), Symbol("@agent"),
    Symbol("@observe"), Symbol("@priors"),
)

const _DSL_SUB_MACROS = (
    Symbol("@inputs"), Symbol("@outputs"), Symbol("@parameters"), Symbol("@variables"),
    Symbol("@var"), Symbol("@shocks"), Symbol("@information"), Symbol("@equations"),
    Symbol("@steady_state"), Symbol("@calibrate"), Symbol("@constraints"), Symbol("@optimize"),
    Symbol("@objective"), Symbol("@choose"), Symbol("@subject_to"), Symbol("@time"),
    Symbol("@states"), Symbol("@state"), Symbol("@discrete"), Symbol("@controls"),
    Symbol("@transition"), Symbol("@drift"), Symbol("@terminal"), Symbol("@demographics"),
    Symbol("@aggregate"), Symbol("@prefilter"), Symbol("@covariance"),
)

const _DSL_BANNED_HEADS = (
    :function, Symbol("->"), :do, :ccall, :llvmcall, :cglobal,
    :import, :using, :module, :baremodule, :macro,
    :for, :while, :try, :global, :quote, :foreigncall,
    :struct, :mutable, :abstract, :primitive, :export, :public,
    :meta, :cfunction, :gc_preserve_begin, :gc_preserve_end,
    Symbol("\$"), :where, :const,
)

const _DSL_STAGE1_ALLOWED_HEADS = (
    :toplevel, :block, :let, :local, Symbol("="), Symbol(":="),
    :tuple, :vect, :vcat, :hcat, :ncat, :row, :nrow,
    :typed_vcat, :typed_hcat, :typed_ncat, :ref, :kw, :parameters,
    :call, :comparison, Symbol("&&"), Symbol("||"), :if, :elseif,
    :comprehension, :generator, :flatten, :curly, Symbol("."),
    :macrocall, Symbol("..."), :string, Symbol("'"),
)

const _DSL_BANNED_SYMBOLS = (
    :eval, :include, :include_string, :evalfile, :invokelatest,
    :open, :run, :read, :write, :rm, :mv, :cp, :mkdir, :mkpath, :touch,
    :download, :pipeline, :setenv, :withenv, :cd, :chmod, :chown, :symlink,
    :ccall, :llvmcall, :cglobal, :cfunction, :unsafe_load, :unsafe_store!,
    :unsafe_copyto!, :unsafe_wrap, :pointer, :pointer_from_objref,
    :ENV, :Main, :Base, :Core, :Sys, :Sockets, :Downloads, :Libdl,
    :InteractiveUtils, :Pkg, :GC, :Threads, :Distributed, :Task, :Channel,
    :getfield, :setfield!, :getglobal, :setglobal!, :exit, :atexit,
    :redirect_stdout, :redirect_stderr, :redirect_stdio, :spawn, :cmd,
)

const _DSL_DIST_ALLOWLIST = Dict{Symbol,Any}(
    :Normal => _DIST_MOD.Normal, :Beta => _DIST_MOD.Beta, :Gamma => _DIST_MOD.Gamma,
    :InverseGamma => _DIST_MOD.InverseGamma, :Uniform => _DIST_MOD.Uniform,
    :LogNormal => _DIST_MOD.LogNormal, :Exponential => _DIST_MOD.Exponential,
    :TDist => _DIST_MOD.TDist, :MvNormal => _DIST_MOD.MvNormal, :truncated => _DIST_MOD.truncated,
    :UnivariateDistribution => _DIST_MOD.UnivariateDistribution,
    :MultivariateDistribution => _DIST_MOD.MultivariateDistribution,
)

const _DSL_VALUE_ALLOWLIST = Dict{Symbol,Any}(
    :Inf => Inf, :NaN => NaN, :pi => pi, :π => π, :nothing => nothing, Symbol("true") => true, Symbol("false") => false,
    :Float64 => Float64, :Int => Int, :Int64 => Int64, :Real => Real, :Bool => Bool, :Symbol => Symbol, :String => String,
    :Any => Any, :Nothing => Nothing, :Union => Union, :Tuple => Tuple, :Pair => Pair, :UnitRange => UnitRange,
    :Vector => Vector, :Matrix => Matrix, :Dict => Dict, :NamedTuple => NamedTuple, :I => I, :Diagonal => Diagonal,
    :MEM => MEM, :MacroEconometricModels => MEM, :Presets => MEM.Presets, :Distributions => _DIST_MOD,
    Symbol("+") => Base.:(+), Symbol("-") => Base.:(-), Symbol("*") => Base.:(*), Symbol("/") => Base.:(/), Symbol("\\") => Base.:(\), Symbol("^") => Base.:(^),
    :div => div, :rem => rem, :mod => mod, :log => log, :log10 => log10, :log2 => log2, :exp => exp, :expm1 => expm1,
    :sqrt => sqrt, :cbrt => cbrt, :abs => abs, :sign => sign, :sin => sin, :cos => cos, :tan => tan, :tanh => tanh, :sinh => sinh, :cosh => cosh,
    :min => min, :max => max, :clamp => clamp, :ifelse => ifelse, :round => round, :floor => floor, :ceil => ceil, :isfinite => isfinite, :isnan => isnan, :isinf => isinf,
    Symbol("==") => Base.:(==), Symbol("!=") => Base.:(!=), Symbol("≠") => Base.:(≠), Symbol("<") => Base.:(<), Symbol("<=") => Base.:(<=), Symbol("≤") => Base.:(≤),
    Symbol(">") => Base.:(>), Symbol(">=") => Base.:(>=), Symbol("≥") => Base.:(≥), Symbol("===") => Core.:(===), Symbol("!==") => Base.:(!==), Symbol("!") => Base.:(!),
    :isa => Core.isa, :in => Base.in, :∈ => Base.in, Symbol("=>") => Pair, Symbol(":") => Colon(),
    :range => range, :collect => collect, :fill => fill, :zeros => zeros, :ones => ones, :vcat => vcat, :hcat => hcat, :length => length, :size => size, :sum => sum, :prod => prod, :mean => Statistics.mean,
    :InverseGamma1 => MEM.InverseGamma1, :Economy => MEM.Economy, :EquationBlock => MEM.EquationBlock, :AgentBlock => MEM.AgentBlock,
    :BlockIR => MEM.BlockIR, :AgentBlockIR => MEM.AgentBlockIR, :EconomyIR => MEM.EconomyIR, :ParameterDecl => MEM.ParameterDecl,
    :VariableDecl => MEM.VariableDecl, :ShockDecl => MEM.ShockDecl, :InformationDecl => MEM.InformationDecl, :EquationIR => MEM.EquationIR,
    :ConstraintIR => MEM.ConstraintIR, :CalibrationTargetIR => MEM.CalibrationTargetIR, :OptimizeIR => MEM.OptimizeIR, :AgentStateDecl => MEM.AgentStateDecl,
    :SymExpr => MEM.SymExpr, :ExpectationNode => MEM.ExpectationNode, :parse_symexpr => MEM.parse_symexpr, :sym_const => MEM.sym_const,
    :sym_var => MEM.sym_var, :sym_shock => MEM.sym_shock, :sym_param => MEM.sym_param, :sym_ident => MEM.sym_ident,
    :sym_ref => MEM.sym_ref, :sym_call => MEM.sym_call, :sym_expect => MEM.sym_expect, :compile => MEM.compile,
    :with_information => MEM.with_information, :update_params => MEM.update_params, :combine_blocks => MEM.combine_blocks,
    :FullInformation => MEM.FullInformation, :Shannon => MEM.Shannon, :StickyInformation => MEM.StickyInformation, :CognitiveDiscounting => MEM.CognitiveDiscounting,
    :NoisyChannel => MEM.NoisyChannel, :ShannonEntropy => MEM.ShannonEntropy, :AbstractGrid => MEM.AbstractGrid, :DoubleExpGrid => MEM.DoubleExpGrid,
    :GeometricGrid => MEM.GeometricGrid, :UniformGrid => MEM.UniformGrid, :PowerGrid => MEM.PowerGrid, :build_grid => MEM.build_grid,
    :HAGrid => MEM.HAGrid, :IncomeProcess => MEM.IncomeProcess, :AbstractStochasticProcess => MEM.AbstractStochasticProcess, :Rouwenhorst => MEM.Rouwenhorst,
    :Tauchen => MEM.Tauchen, :RouwenhorstProcess => MEM.RouwenhorstProcess, :TauchenProcess => MEM.TauchenProcess, :PoissonJump => MEM.PoissonJump,
    :DiscreteMarkov => MEM.DiscreteMarkov, :UniformProcess => MEM.UniformProcess, :_grid_symbol => MEM._grid_symbol, :_grid_npoints => MEM._grid_npoints,
    :ObservationModel => MEM.ObservationModel, :ObsEquationIR => MEM.ObsEquationIR, :PriorSpec => MEM.PriorSpec, :JointPrior => MEM.JointPrior,
    :NormalMS => MEM.NormalMS, :BetaMS => MEM.BetaMS, :GammaMS => MEM.GammaMS, :InvGamma1MS => MEM.InvGamma1MS,
    :InvGamma2MS => MEM.InvGamma2MS, :UniformMS => MEM.UniformMS, :EstimationProblem => MEM.EstimationProblem, :PrefilterSpec => MEM.PrefilterSpec,
    :EGM => MEM.EGM, :TwoAssetEGM => MEM.TwoAssetEGM, :DCEGM => MEM.DCEGM, :HowardVFI => MEM.HowardVFI,
    :UpwindHJB => MEM.UpwindHJB, :LifeCycleEGM => MEM.LifeCycleEGM, :SSJ => MEM.SSJ, :Reiter => MEM.Reiter,
    :KrusellSmith => MEM.KrusellSmith, :Perturbation => MEM.Perturbation, :Projection => MEM.Projection, :PFI => MEM.PFI,
    :VFI => MEM.VFI, :RationalInattention => MEM.RationalInattention, :MLE => MEM.MLE, :RWMH => MEM.RWMH,
    :SMC => MEM.SMC, :SMC2 => MEM.SMC2, :DSGEVAR => MEM.DSGEVAR, :IRFMatching => MEM.IRFMatching, :SMM => MEM.SMM, :AnalyticalGMM => MEM.AnalyticalGMM,
)

const _DSL_PRIORS_EXTRA_ALLOWLIST = Dict{Symbol,Any}(
    :push! => push!, :enumerate => enumerate, :throw => throw,
    :ArgumentError => ArgumentError, :string => string, :typeof => typeof,
    :_apply_truncation => MEM._apply_truncation, :_infer_prior_bounds => MEM._infer_prior_bounds,
)

const _DSL_BROADCAST_OPS = Dict{Symbol,Any}(
    Symbol(".+") => Base.:(+), Symbol(".-") => Base.:(-),
    Symbol(".*") => Base.:(*), Symbol("./") => Base.:(/), Symbol(".^") => Base.:(^),
)

const _DSL_ALLOWED_EXACT_TYPES = (
    Union, Any, Nothing, Bool, Int, Int64, Float64, Real, Symbol, String,
    Tuple, Pair, UnitRange, Vector, Matrix, Dict, NamedTuple, ArgumentError,
    _DIST_MOD.UnivariateDistribution, _DIST_MOD.MultivariateDistribution,
)

const _DSL_ALLOWED_SUPERTYPES = (
    MEM.PriorSpec, MEM.JointPrior, MEM.ObservationModel, MEM.ParameterDecl,
    MEM.VariableDecl, MEM.ShockDecl, MEM.InformationDecl, MEM.EquationIR,
    MEM.ConstraintIR, MEM.CalibrationTargetIR, MEM.OptimizeIR, MEM.AgentStateDecl,
    MEM.SymExpr, MEM.ExpectationNode, MEM.BlockIR, MEM.AgentBlockIR, MEM.EconomyIR,
    MEM.AbstractBlock, MEM.Economy, MEM.AbstractInformationStructure, MEM.AbstractGrid,
    MEM.AbstractStochasticProcess, MEM.AbstractSolver, MEM.AbstractEstimator,
    MEM.ObsEquationIR, MEM.InverseGamma1, MEM.EstimationProblem, MEM.PrefilterSpec,
    Pair, Tuple, UnitRange, Vector, Matrix, Dict,
)

struct _DslPriorsExpanded; expr::Any; end
struct _DslScope; bindings::Dict{Symbol,Any}; parent::Union{Nothing,_DslScope}; end
mutable struct _DslEvalState; steps::Int; in_priors::Bool; end

function _dsl_denied(msg::AbstractString; got::Union{Nothing,AbstractString} = nothing)::FrdcError
    return FrdcError(
        "usage/dsl-sandbox-denied", msg; exit_code = 2, field = "dsl", got = got,
        fix_hint = "Use only declarative MacroEconometricModels DSL constructs (@model, @block, @agent, @observe, @priors, Economy, Presets).",
    )
end

_dsl_syntax_err(msg::AbstractString) =
    FrdcError("usage/dsl-syntax-error", msg; exit_code = 2, field = "dsl", fix_hint = "Fix Julia syntax in the DSL specification.")

function _extract_macro_name(head)::Tuple{Union{Nothing,Symbol},Union{Nothing,Symbol}}
    head isa Symbol && return (nothing, head)
    head isa GlobalRef && return (nameof(head.mod), head.name)
    if head isa Expr && head.head === :. && length(head.args) == 2 &&
       head.args[2] isa QuoteNode && head.args[2].value isa Symbol
        return (head.args[1] isa Symbol ? head.args[1] : nothing, head.args[2].value)
    end
    return (nothing, nothing)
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

function _dsl_bind_pattern!(scope::_DslScope, lhs, val; force_local::Bool = false)
    if lhs isa Symbol
        owner = force_local ? nothing : _scope_find(scope, lhs)
        (owner === nothing ? scope : owner).bindings[lhs] = val
        return val
    elseif lhs isa Expr && lhs.head === :tuple
        items = collect(val)
        length(items) == length(lhs.args) || throw(FrdcError(
            "usage/dsl-eval-error", "Tuple destructuring mismatch: expected $(length(lhs.args)), got $(length(items)).";
            exit_code = 2, field = "dsl",
        ))
        for (sym_ex, item) in zip(lhs.args, items)
            _dsl_bind_pattern!(scope, sym_ex, item; force_local = force_local)
        end
        return val
    end
    throw(_dsl_denied("Unsupported assignment target in DSL."))
end

function _dsl_resolve_module_attr(mod::Module, sym::Symbol, in_priors::Bool)
    if mod === MEM
        haskey(_DSL_VALUE_ALLOWLIST, sym) && return _DSL_VALUE_ALLOWLIST[sym]
        haskey(_DSL_DIST_ALLOWLIST, sym) && return _DSL_DIST_ALLOWLIST[sym]
        in_priors && haskey(_DSL_PRIORS_EXTRA_ALLOWLIST, sym) && return _DSL_PRIORS_EXTRA_ALLOWLIST[sym]
        throw(_dsl_denied("Forbidden MacroEconometricModels member ':$(sym)'."; got = string(sym)))
    elseif mod === MEM.Presets
        haskey(_PRESET_REGISTRY, sym) && return _PRESET_REGISTRY[sym]
        throw(_dsl_denied("Unknown or forbidden preset 'Presets.$(sym)'."; got = string(sym)))
    elseif mod === _DIST_MOD
        haskey(_DSL_DIST_ALLOWLIST, sym) && return _DSL_DIST_ALLOWLIST[sym]
        throw(_dsl_denied("Forbidden Distributions member ':$(sym)'."; got = string(sym)))
    elseif mod === Base || mod === Core
        if haskey(_DSL_VALUE_ALLOWLIST, sym)
            v = _DSL_VALUE_ALLOWLIST[sym]
            !(v isa Module) && return v
        end
        in_priors && haskey(_DSL_PRIORS_EXTRA_ALLOWLIST, sym) && return _DSL_PRIORS_EXTRA_ALLOWLIST[sym]
        throw(_dsl_denied("Forbidden reference '$(mod).$(sym)'."; got = "$(mod).$(sym)"))
    end
    throw(_dsl_denied("Access to module '$(mod)' is forbidden in DSL."; got = string(mod)))
end

function _dsl_is_allowed_type(@nospecialize(T))::Bool
    T isa Type || return false
    any(E -> T === E, _DSL_ALLOWED_EXACT_TYPES) && return true
    any(S -> T <: S, _DSL_ALLOWED_SUPERTYPES) && return true
    return T isa Union && _dsl_is_allowed_type(T.a) && _dsl_is_allowed_type(T.b)
end

function _dsl_is_allowed_callable(@nospecialize(fn), in_priors::Bool)::Bool
    for tbl in (_DSL_VALUE_ALLOWLIST, _PRESET_REGISTRY, _DSL_DIST_ALLOWLIST)
        for v in values(tbl)
            fn === v && return true
        end
    end
    if in_priors
        for v in values(_DSL_PRIORS_EXTRA_ALLOWLIST)
            fn === v && return true
        end
    end
    return fn isa Type && _dsl_is_allowed_type(fn) && (fn !== ArgumentError || in_priors)
end

function _dsl_apply_curly(base_t, targs::Vector{Any})
    base_t === Union && return Union{targs...}
    base_t === Tuple && return Tuple{targs...}
    base_t === Pair && length(targs) == 2 && return Pair{targs[1],targs[2]}
    base_t === UnitRange && length(targs) == 1 && return UnitRange{targs[1]}
    base_t === Vector && length(targs) == 1 && return Vector{targs[1]}
    base_t === Matrix && length(targs) == 1 && return Matrix{targs[1]}
    base_t === Dict && length(targs) == 2 && return Dict{targs[1],targs[2]}
    base_t === MEM.PriorSpec && length(targs) == 1 && return MEM.PriorSpec{targs[1]}
    base_t === MEM.JointPrior && length(targs) == 1 && return MEM.JointPrior{targs[1]}
    base_t === MEM.ObservationModel && length(targs) == 1 && return MEM.ObservationModel{targs[1]}
    throw(_dsl_denied("Type parameterization not permitted for $(base_t)."))
end

function _dsl_safe_splat!(dst::Vector{Any}, val, limit::Int)::Nothing
    hasmethod(length, Tuple{typeof(val)}) && length(val) + length(dst) > limit &&
        throw(_dsl_denied("Splat length exceeds DSL limit ($(limit))."))
    for item in val
        length(dst) >= limit && throw(_dsl_denied("Splat length exceeds DSL limit ($(limit))."))
        push!(dst, item)
    end
    return nothing
end

function _dsl_check_concat_len(vals::Vector{Any})::Nothing
    total = 0
    for v in vals
        n = (v isa AbstractArray || v isa Tuple) ? length(v) : 1
        (n > _DSL_MAX_ALLOC_LEN || total + n > _DSL_MAX_ALLOC_LEN) && throw(_dsl_denied("Concatenation size exceeds DSL limit ($(_DSL_MAX_ALLOC_LEN))."))
        total += n
    end
    return nothing
end

function _dsl_check_broadcast_bounds(bargs::Vector{Any})::Nothing
    max_nd = 0
    for a in bargs
        if a isa AbstractArray || a isa Tuple
            length(a) > _DSL_MAX_ALLOC_LEN && throw(_dsl_denied("Broadcast operand length $(length(a)) exceeds DSL limit."))
            max_nd = max(max_nd, a isa AbstractArray ? ndims(a) : 1)
        end
    end
    max_nd == 0 && return nothing
    total = 1
    for d in 1:max_nd
        dim_d = 1
        for a in bargs
            da = a isa AbstractArray ? size(a, d) : (a isa Tuple && d == 1 ? length(a) : 1)
            da > dim_d && (dim_d = da)
        end
        (dim_d > _DSL_MAX_ALLOC_LEN || total > div(_DSL_MAX_ALLOC_LEN, max(1, dim_d))) && throw(_dsl_denied("Broadcast result size exceeds DSL limit ($(_DSL_MAX_ALLOC_LEN))."))
        total *= dim_d
    end
    return nothing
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

function _dsl_check_alloc_bounds(fn, pos::Vector{Any})::Nothing
    if fn === zeros || fn === ones || fn === fill
        dims = fn === fill ? pos[2:end] : (length(pos) >= 1 && pos[1] isa Type ? pos[2:end] : pos)
        total = 1
        for d in dims, sub in (d isa Tuple ? d : (d,))
            sub isa Integer || continue
            v = max(0, Int(sub))
            (v > _DSL_MAX_ALLOC_LEN || (v > 0 && total > div(_DSL_MAX_ALLOC_LEN, v))) &&
                throw(_dsl_denied("Array allocation size exceeds DSL limit ($(_DSL_MAX_ALLOC_LEN))."))
            total *= v
        end
    elseif fn === collect && !isempty(pos) && hasmethod(length, Tuple{typeof(pos[1])})
        length(pos[1]) > _DSL_MAX_ALLOC_LEN && throw(_dsl_denied("Collection length exceeds DSL limit."))
    elseif fn === vcat || fn === hcat
        _dsl_check_concat_len(pos)
    elseif fn === Diagonal && !isempty(pos) && pos[1] isa AbstractArray
        length(pos[1]) > _DSL_MAX_ALLOC_LEN && throw(_dsl_denied("Diagonal size exceeds DSL limit."))
    end
    return nothing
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
            MEM.Economy, MEM.EquationBlock, MEM.AgentBlock, MEM.BlockIR, MEM.AgentBlockIR,
            MEM.EconomyIR, MEM.ObservationModel, MEM.PriorSpec, MEM.JointPrior,
        }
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
            st isa LineNumberNode && continue
            last_val = _dsl_eval(st, scope, state)
        end
        return last_val
    elseif h === :let
        child = _DslScope(Dict{Symbol,Any}(), scope)
        hdr = node.args[1]
        for b in (hdr isa Expr && hdr.head === :block ? hdr.args : Any[hdr])
            b isa LineNumberNode && continue
            b isa Expr && b.head === :(=) ? _dsl_bind_pattern!(child, b.args[1], _dsl_eval(b.args[2], child, state); force_local = true) :
                (b isa Symbol && (child.bindings[b] = nothing))
        end
        return _dsl_eval(node.args[2], child, state)
    elseif h === :local
        state.in_priors || throw(_dsl_denied("Local declarations are not permitted outside @priors."))
        last_val = nothing
        for a in node.args
            last_val = a isa Expr && a.head === :(=) ? _dsl_bind_pattern!(scope, a.args[1], _dsl_eval(a.args[2], scope, state); force_local = true) :
                (a isa Symbol ? (scope.bindings[a] = nothing) : last_val)
        end
        return last_val
    elseif h === :(=)
        return _dsl_bind_pattern!(scope, node.args[1], _dsl_eval(node.args[2], scope, state); force_local = false)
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
            _dsl_bind_pattern!(lscope, iter.args[1], item; force_local = true)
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
            _dsl_bind_pattern!(cscope, iter.args[1], item; force_local = true)
            push!(results, _dsl_eval(gen.args[1], cscope, state))
        end
        return Base.vect(results...)
    elseif h === :call
        return _dsl_eval_call(node, scope, state)
    end
    throw(_dsl_denied("Unsupported AST head ':$(h)' during DSL evaluation."; got = string(h)))
end

function _is_structural_artifact(x)::Bool
    return x isa Union{MEM.Economy,MEM.AbstractBlock,MEM.ObservationModel,MEM.PriorSpec,MEM.JointPrior,MEM.EstimationProblem}
end

"""
    eval_dsl_string(code::AbstractString; filename="dsl.jl", return_bindings=false)

Evaluate a `MacroEconometricModels` v2.0.1 declarative DSL snippet (`@model`,
`@block`, `@agent`, `@observe`, `@priors`, `Economy(...)`, `Presets.*`) via a
zero-`eval` 3-stage capability-bound AST interpreter with zero world-age churn.
"""
function eval_dsl_string(code::AbstractString; filename::AbstractString = "dsl.jl", return_bindings::Bool = false)
    ast = _dsl_stage1_parse_and_gate(code, filename)
    expanded = _dsl_stage2_expand(ast)
    root = _DslScope(Dict{Symbol,Any}(), nothing)
    state = _DslEvalState(0, false)
    stmts = expanded isa Expr && expanded.head === :toplevel ? Any[a for a in expanded.args if !(a isa LineNumberNode)] : Any[expanded]
    isempty(stmts) && throw(FrdcError("usage/empty-dsl", "DSL source contains no expressions."; exit_code = 2, field = "dsl"))
    last_val, last_is_assign = nothing, false
    try
        for st in stmts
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
