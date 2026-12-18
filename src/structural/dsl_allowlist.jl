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
    :MarkovTransition, :CallableDefaultCost, :kernel_cache, :ss_plan_cache,
)

function _dsl_expm1_div(x::Real, p::Real)
    T = float(promote_type(typeof(x), typeof(p)))
    return MEM._expm1_div(T(x), T(p))
end
_dsl_expm1_div(x::MEM.SymExpr, p::MEM.SymExpr) = MEM.sym_call(:expm1_div, x, p)
_dsl_expm1_div(x::MEM.SymExpr, p::Real) = MEM.sym_call(:expm1_div, x, MEM.sym_const(p))
_dsl_expm1_div(x::Real, p::MEM.SymExpr) = MEM.sym_call(:expm1_div, MEM.sym_const(x), p)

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
    :div => div, :rem => rem, :mod => mod, :log => log, :log10 => log10, :log2 => log2, :exp => exp, :expm1 => expm1, :expm1_div => _dsl_expm1_div,
    :sqrt => sqrt, :cbrt => cbrt, :abs => abs, :sign => sign, :sin => sin, :cos => cos, :tan => tan, :tanh => tanh, :sinh => sinh, :cosh => cosh,
    :min => min, :max => max, :clamp => clamp, :ifelse => ifelse, :round => round, :floor => floor, :ceil => ceil, :isfinite => isfinite, :isnan => isnan, :isinf => isinf,
    Symbol("==") => Base.:(==), Symbol("!=") => Base.:(!=), Symbol("≠") => Base.:(≠), Symbol("<") => Base.:(<), Symbol("<=") => Base.:(<=), Symbol("≤") => Base.:(≤),
    Symbol(">") => Base.:(>), Symbol(">=") => Base.:(>=), Symbol("≥") => Base.:(≥), Symbol("===") => Core.:(===), Symbol("!==") => Base.:(!==), Symbol("!") => Base.:(!),
    :isa => Core.isa, :in => Base.in, :∈ => Base.in, Symbol("=>") => Pair, Symbol(":") => Colon(),
    :range => range, :collect => collect, :fill => fill, :zeros => zeros, :ones => ones, :vcat => vcat, :hcat => hcat, :length => length, :size => size, :sum => sum, :prod => prod, :mean => Statistics.mean,
    :InverseGamma1 => MEM.InverseGamma1, :Economy => MEM.Economy, :AbstractBlock => MEM.AbstractBlock, :AbstractAgentBlock => MEM.AbstractAgentBlock,
    :EquationBlock => MEM.EquationBlock, :AgentBlock => MEM.AgentBlock, :EndogenousPricingBlock => MEM.EndogenousPricingBlock,
    :EndogenousMarkovHAAgentBlock => MEM.EndogenousMarkovHAAgentBlock,
    :BlockIR => MEM.BlockIR, :AgentBlockIR => MEM.AgentBlockIR, :EconomyIR => MEM.EconomyIR, :ParameterDecl => MEM.ParameterDecl,
    :VariableDecl => MEM.VariableDecl, :ShockDecl => MEM.ShockDecl, :InformationDecl => MEM.InformationDecl, :EquationIR => MEM.EquationIR,
    :ConstraintIR => MEM.ConstraintIR, :CalibrationTargetIR => MEM.CalibrationTargetIR, :OptimizeIR => MEM.OptimizeIR,
    :EpsteinZin => MEM.EpsteinZin, :EpsteinZinIR => MEM.EpsteinZinIR, :AgentStateDecl => MEM.AgentStateDecl,
    :SymExpr => MEM.SymExpr, :ExpectationNode => MEM.ExpectationNode, :parse_symexpr => MEM.parse_symexpr, :sym_const => MEM.sym_const,
    :sym_var => MEM.sym_var, :sym_shock => MEM.sym_shock, :sym_param => MEM.sym_param, :sym_ident => MEM.sym_ident,
    :sym_ref => MEM.sym_ref, :sym_call => MEM.sym_call, :sym_expect => MEM.sym_expect, :compile => MEM.compile,
    :with_information => MEM.with_information, :update_params => MEM.update_params, :combine_blocks => MEM.combine_blocks,
    :FullInformation => MEM.FullInformation, :Shannon => MEM.Shannon, :StickyInformation => MEM.StickyInformation, :CognitiveDiscounting => MEM.CognitiveDiscounting,
    :NoisyChannel => MEM.NoisyChannel, :ShannonEntropy => MEM.ShannonEntropy, :AbstractGrid => MEM.AbstractGrid, :DoubleExpGrid => MEM.DoubleExpGrid,
    :GeometricGrid => MEM.GeometricGrid, :UniformGrid => MEM.UniformGrid, :PowerGrid => MEM.PowerGrid, :build_grid => MEM.build_grid,
    :HAGrid => MEM.HAGrid, :IncomeProcess => MEM.IncomeProcess, :AbstractStochasticProcess => MEM.AbstractStochasticProcess,
    :AbstractEndogenousProcess => MEM.AbstractEndogenousProcess, :TwoStateEmployment => MEM.TwoStateEmployment, :Rouwenhorst => MEM.Rouwenhorst,
    :Tauchen => MEM.Tauchen, :RouwenhorstProcess => MEM.RouwenhorstProcess, :TauchenProcess => MEM.TauchenProcess, :PoissonJump => MEM.PoissonJump,
    :DiscreteMarkov => MEM.DiscreteMarkov, :UniformProcess => MEM.UniformProcess, :_grid_symbol => MEM._grid_symbol, :_grid_npoints => MEM._grid_npoints,
    :cobb_douglas_matching_block => MEM.cobb_douglas_matching_block, :drw_matching_block => MEM.drw_matching_block,
    :dmp_labor_flow_block => MEM.dmp_labor_flow_block, :dmp_job_creation_block => MEM.dmp_job_creation_block,
    :nash_wage_block => MEM.nash_wage_block, :hall_wage_norm_block => MEM.hall_wage_norm_block,
    :gertler_trigari_wage_block => MEM.gertler_trigari_wage_block, :cet_alternating_offer_wage_block => MEM.cet_alternating_offer_wage_block,
    :check_matching_probabilities => MEM.check_matching_probabilities,
    :AbstractDefaultCost => MEM.AbstractDefaultCost, :ArellanoCost => MEM.ArellanoCost, :QuadraticCost => MEM.QuadraticCost,
    :ProportionalCost => MEM.ProportionalCost, :AbstractLenderKernel => MEM.AbstractLenderKernel,
    :RiskNeutralLender => MEM.RiskNeutralLender, :RiskAverseLender => MEM.RiskAverseLender, :default_output => MEM.default_output,
    :ObservationModel => MEM.ObservationModel, :ObsEquationIR => MEM.ObsEquationIR, :PriorSpec => MEM.PriorSpec, :JointPrior => MEM.JointPrior,
    :NormalMS => MEM.NormalMS, :BetaMS => MEM.BetaMS, :GammaMS => MEM.GammaMS, :InvGamma1MS => MEM.InvGamma1MS,
    :InvGamma2MS => MEM.InvGamma2MS, :UniformMS => MEM.UniformMS, :EstimationProblem => MEM.EstimationProblem, :PrefilterSpec => MEM.PrefilterSpec,
    :EGM => MEM.EGM, :TwoAssetEGM => MEM.TwoAssetEGM, :DCEGM => MEM.DCEGM, :HowardVFI => MEM.HowardVFI,
    :UpwindHJB => MEM.UpwindHJB, :LifeCycleEGM => MEM.LifeCycleEGM, :SSJ => MEM.SSJ, :Reiter => MEM.Reiter,
    :KrusellSmith => MEM.KrusellSmith, :Perturbation => MEM.Perturbation, :Projection => MEM.Projection, :PFI => MEM.PFI,
    :VFI => MEM.VFI, :RationalInattention => MEM.RationalInattention, :StickyInfo => MEM.StickyInfo, :DispersedInfo => MEM.DispersedInfo,
    :MLE => MEM.MLE, :RWMH => MEM.RWMH, :HMC => MEM.HMC, :NUTS => MEM.NUTS,
    :SMC => MEM.SMC, :SMC2 => MEM.SMC2, :DSGEVAR => MEM.DSGEVAR, :IRFMatching => MEM.IRFMatching, :SMM => MEM.SMM, :AnalyticalGMM => MEM.AnalyticalGMM,
    :InversionFilter => MEM.InversionFilter, :QuadraticKalmanFilter => MEM.QuadraticKalmanFilter,
    :CubicKalmanFilter => MEM.CubicKalmanFilter, :TemperedParticleFilter => MEM.TemperedParticleFilter,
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

const _DSL_DENIED_TYPES = (
    MEM.MarkovTransition,
    MEM.CallableDefaultCost,
)

const _DSL_ALLOWED_SUPERTYPES = (
    MEM.PriorSpec, MEM.JointPrior, MEM.ObservationModel, MEM.ParameterDecl,
    MEM.VariableDecl, MEM.ShockDecl, MEM.InformationDecl, MEM.EquationIR,
    MEM.ConstraintIR, MEM.CalibrationTargetIR, MEM.OptimizeIR, MEM.EpsteinZin,
    MEM.EpsteinZinIR, MEM.AgentStateDecl, MEM.SymExpr, MEM.ExpectationNode,
    MEM.BlockIR, MEM.AgentBlockIR, MEM.EconomyIR, MEM.AbstractBlock,
    MEM.AbstractAgentBlock, MEM.Economy, MEM.AbstractInformationStructure,
    MEM.AbstractGrid, MEM.AbstractStochasticProcess, MEM.AbstractEndogenousProcess,
    MEM.AbstractDefaultCost, MEM.AbstractLenderKernel, MEM.AbstractSolver,
    MEM.AbstractEstimator, MEM.InversionFilter, MEM.QuadraticKalmanFilter,
    MEM.CubicKalmanFilter, MEM.TemperedParticleFilter, MEM.ObsEquationIR,
    MEM.InverseGamma1, MEM.EstimationProblem, MEM.PrefilterSpec,
    Pair, Tuple, UnitRange, Vector, Matrix, Dict,
)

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
    T isa Union && return _dsl_is_allowed_type(T.a) && _dsl_is_allowed_type(T.b)
    any(D -> T <: D, _DSL_DENIED_TYPES) && return false
    any(E -> T === E, _DSL_ALLOWED_EXACT_TYPES) && return true
    any(S -> T <: S, _DSL_ALLOWED_SUPERTYPES) && return true
    return false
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

function _is_structural_artifact(x)::Bool
    return x isa Union{
        MEM.Economy, MEM.AbstractBlock, MEM.AbstractAgentBlock,
        MEM.EndogenousPricingBlock, MEM.EndogenousMarkovHAAgentBlock,
        MEM.ObservationModel, MEM.PriorSpec, MEM.JointPrior, MEM.EstimationProblem,
    }
end
