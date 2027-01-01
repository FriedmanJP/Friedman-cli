# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SP_LIN_SOLVERS = ["gensys", "klein", "blanchard_kahn"]
const _SP_NORM_CHOICES = ["none", "instrument_impact", "unit"]
const _SP_CF_ACTIONS = ["rule", "forecast", "history", "moments", "behavioral"]
const _SP_CF_METHODS = ["auto", "exact", "ls", "minnorm"]
const _SP_CF_MODES = ["news", "surprise"]
const _SP_DRAWS_CHOICES = ["auto", "on", "off"]
const _SP_BASE_DRAWS = ["fixed", "match"]
const _SP_ADD_BACK = ["forecast", "none"]
const _SP_DRAW_SRC = ["ce", "wold", "both"]
const _SP_OPP_ACTIONS = ["opp", "constrained", "sensitivity", "loss"]
const _SP_OPP_METHODS = ["auto", "slsqp", "projection"]
const _SP_MA_ACTIONS = ["average", "compare-svar"]
const _SP_SVAR_IDS = ["best_rotation", "cholesky", "long_run"]
const _SP_REDUCTION_CHOICES = ["predetermined", "minimal", "none"]
const _SP_REGIMES = ["expansion", "recession"]
const _SP_CLOSURES = ["administered", "market"]
const _SP_NEWS_FROM = ["deterministic_ss", "stochastic_ss"]
const _SP_CI_METHODS = ["none", "bootstrap", "theoretical"]
const _SP_FC_CI_METHODS = ["none", "bootstrap", "analytic"]

function _sp_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec
    return ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)
end

function _sp_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing, fix_hint = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got, fix_hint = fix_hint))
end

function _sp_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Union{Nothing,Symbol}, ukws::Vector{Symbol}, tags::Vector{String}; accepts::Bool = true, produces::Bool = true, plot::Bool = true)
    register_op!(OpSpec(id, handler; pillar = :structural, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = accepts, produces_handle = produces, supports_plot = plot, tags = tags))
    return nothing
end

function _sp_sym_pairs(raw, field::String; required::Bool = false)::Vector{Pair{Symbol,Symbol}}
    if raw === nothing
        required && _sp_err("usage/missing-required", "Parameter '--$(field)' is required.", field)
        return Pair{Symbol,Symbol}[]
    end
    out = Pair{Symbol,Symbol}[]
    if raw isa AbstractDict
        for (k, v) in pairs(raw); push!(out, Symbol(k) => Symbol(v)); end
    elseif raw isa AbstractVector
        for el in raw
            if el isa AbstractString
                s = strip(String(el))
                if occursin("=>", s)
                    a, b = split(s, "=>"; limit = 2)
                    push!(out, Symbol(strip(a)) => Symbol(strip(b)))
                else
                    push!(out, Symbol(s) => Symbol(s))
                end
            elseif el isa AbstractVector && length(el) == 2
                push!(out, Symbol(el[1]) => Symbol(el[2]))
            else
                _sp_err("usage/invalid-type", "Invalid mapping entry in '$(field)'.", field)
            end
        end
    else
        _sp_err("usage/invalid-type", "Parameter '--$(field)' must be a JSON object or array.", field)
    end
    required && isempty(out) && _sp_err("usage/missing-required", "Parameter '--$(field)' cannot be empty.", field)
    return out
end

function _sp_var_pairs(raw, field::String; required::Bool = false)::Vector{Pair{Symbol,Any}}
    if raw === nothing
        required && _sp_err("usage/missing-required", "Parameter '--$(field)' is required.", field)
        return Pair{Symbol,Any}[]
    end
    out = Pair{Symbol,Any}[]
    if raw isa AbstractDict
        for (k, v) in pairs(raw)
            push!(out, Symbol(k) => (v isa Integer ? Int(v) : String(v)))
        end
    elseif raw isa AbstractVector
        for el in raw
            if el isa AbstractString
                s = strip(String(el))
                if occursin("=>", s)
                    a, b = split(s, "=>"; limit = 2)
                    bv = tryparse(Int, strip(b))
                    push!(out, Symbol(strip(a)) => (bv === nothing ? String(strip(b)) : bv))
                else
                    push!(out, Symbol(s) => s)
                end
            elseif el isa AbstractVector && length(el) == 2
                push!(out, Symbol(el[1]) => (el[2] isa Integer ? Int(el[2]) : String(el[2])))
            else
                _sp_err("usage/invalid-type", "Invalid mapping entry in '$(field)'.", field)
            end
        end
    else
        _sp_err("usage/invalid-type", "Parameter '--$(field)' must be a JSON object or array.", field)
    end
    required && isempty(out) && _sp_err("usage/missing-required", "Parameter '--$(field)' cannot be empty.", field)
    return out
end

_sp_as_sym_pairs(ps::Vector{Pair{Symbol,Any}})::Vector{Pair{Symbol,Symbol}} =
    Pair{Symbol,Symbol}[p.first => Symbol(p.second) for p in ps]

function _sp_parse_shock_vec(raw::Union{Nothing,Vector{String}})
    (raw === nothing || isempty(raw)) && return nothing
    out = Any[]
    for s in raw
        t = strip(s); p = tryparse(Int, t)
        push!(out, p === nothing ? t : p)
    end
    return out
end

function _sp_parse_mat_list(raw, field::String)::Vector{Matrix{Float64}}
    raw isa AbstractVector || _sp_err("usage/invalid-type", "Field '$(field)' in custom rule must be a JSON array of 2D matrices.", field)
    return Matrix{Float64}[_jmatrix_float(m, field) for m in raw]
end

function _sp_build_rule(raw, H::Int, def_out::Vector{Symbol}, def_ins::Vector{Symbol})
    raw isa AbstractDict || _sp_err("usage/invalid-type", "Parameter '--rule' must be a JSON object.", "rule")
    rtype = lowercase(strip(string(get(raw, "type", get(raw, "kind", "taylor")))))
    if rtype in ("stack", "stacked")
        raw_rs = get(raw, "rules", nothing)
        (raw_rs isa AbstractVector && length(raw_rs) >= 1) ||
            _sp_err("usage/missing-required", "Stacked rule requires a non-empty 'rules' JSON array.", "rule")
        built = MEM.PolicyRule[_sp_build_rule(r, H, def_out, def_ins) for r in raw_rs]
        nm = haskey(raw, "name") && raw["name"] !== nothing ? string(raw["name"]) : nothing
        return length(built) == 1 ? built[1] : MEM.stack_rules(built[1], built[2:end]...; name = nm)
    end
    outs = haskey(raw, "outcomes") ? Symbol[Symbol(x) for x in raw["outcomes"]] : copy(def_out)
    inss = haskey(raw, "instruments") ? Symbol[Symbol(x) for x in raw["instruments"]] : copy(def_ins)
    inst_sel = haskey(raw, "instrument") && raw["instrument"] !== nothing ? Symbol(raw["instrument"]) : nothing
    if rtype == "custom"
        ax = _sp_parse_mat_list(get(raw, "A_x", nothing), "rule.A_x")
        az = _sp_parse_mat_list(get(raw, "A_z", nothing), "rule.A_z")
        w_raw = get(raw, "wedge", nothing)
        w = w_raw === nothing ? nothing : Float64[Float64(x) for x in w_raw]
        nm = string(get(raw, "name", "custom"))
        return MEM.custom_rule(ax, az; outcomes = outs, instruments = inss, wedge = w, name = nm)
    elseif rtype in ("rate_peg", "peg")
        return MEM.rate_peg_rule(H; outcomes = outs, instruments = inss, instrument = inst_sel)
    elseif rtype == "rate_target"
        path = Float64[Float64(x) for x in get(raw, "path", zeros(Float64, H))]
        return MEM.rate_target_rule(H, path; outcomes = outs, instruments = inss, instrument = inst_sel)
    elseif rtype in ("inflation_target", "strict_inflation")
        pi_v = Symbol(get(raw, "pi_var", isempty(outs) ? :infl : outs[1]))
        return MEM.inflation_target_rule(H; pi_var = pi_v, outcomes = outs, instruments = inss)
    elseif rtype in ("output_gap", "ygap")
        y_v = Symbol(get(raw, "y_var", length(outs) >= 2 ? outs[2] : outs[1]))
        return MEM.output_gap_rule(H; y_var = y_v, outcomes = outs, instruments = inss)
    elseif rtype == "ngdp"
        pi_v = Symbol(get(raw, "pi_var", outs[1]))
        y_v = Symbol(get(raw, "y_var", length(outs) >= 2 ? outs[2] : outs[1]))
        return MEM.ngdp_rule(H; pi_var = pi_v, y_var = y_v, outcomes = outs, instruments = inss)
    elseif rtype == "taylor"
        pi_v = Symbol(get(raw, "pi_var", outs[1]))
        y_v = Symbol(get(raw, "y_var", length(outs) >= 2 ? outs[2] : outs[1]))
        return MEM.taylor_rule(H;
            rho = Float64(get(raw, "rho", 0.5)), phi_pi = Float64(get(raw, "phi_pi", 1.5)),
            phi_y = Float64(get(raw, "phi_y", 1.0)), z_lag = Float64(get(raw, "z_lag", 0.0)),
            pi_var = pi_v, y_var = y_v, outcomes = outs, instruments = inss, instrument = inst_sel)
    end
    _sp_err("usage/invalid-choice", "Unknown policy rule type '$(rtype)'.", "rule";
        expected = "taylor, rate_peg, rate_target, inflation_target, output_gap, ngdp, custom, stack", got = rtype)
end

function _sp_build_loss(raw, H_default::Int, def_out::Vector{Symbol}, params::Dict{Symbol,Any})
    if raw isa AbstractDict
        ltype = lowercase(strip(string(get(raw, "type", get(raw, "kind", "quadratic")))))
        H = Int(get(raw, "horizon", get(raw, "H", H_default)))
        if ltype == "ait"
            return MEM.ait_loss(H;
                beta = Float64(get(raw, "beta", 1.0 / 1.01)),
                lambda_avg = Float64(get(raw, "lambda_avg", 0.6)),
                lambda_t = Float64(get(raw, "lambda_t", 0.4)),
                lambda_y = Float64(get(raw, "lambda_y", 1.0)),
                delta = Float64(get(raw, "delta", 0.1)),
                K = Int(get(raw, "K", 19)),
                pi_var = Symbol(get(raw, "pi_var", isempty(def_out) ? :infl : def_out[1])),
                y_var = Symbol(get(raw, "y_var", length(def_out) >= 2 ? def_out[2] : :ygap)))
        end
        outs = haskey(raw, "outcomes") ? Symbol[Symbol(x) for x in raw["outcomes"]] : copy(def_out)
        lam = haskey(raw, "lambda") ? Float64[Float64(x) for x in raw["lambda"]] : ones(Float64, length(outs))
        beta = Float64(get(raw, "beta", 1.0))
        nm = string(get(raw, "name", "discounted diagonal"))
        return MEM.policy_loss(outs, H; lambda = lam, beta = beta, name = nm)
    end
    outs = params[:outcomes] !== nothing ? Symbol[Symbol(strip(s)) for s in params[:outcomes]] : copy(def_out)
    isempty(outs) && _sp_err("usage/missing-required", "Specify --loss JSON or --outcomes for PolicyLoss.", "loss")
    lam = params[:lambda] !== nothing ? params[:lambda] : ones(Float64, length(outs))
    H = params[:horizon] === nothing ? H_default : params[:horizon]
    return MEM.policy_loss(outs, H; lambda = lam, beta = params[:beta])
end

function _sp_load_ce(ref::String, ctx::ExecutionContext, field::String = "causal_effects")
    obj = load_handle(ref; ctx = ctx)
    obj isa MEM.PolicyCausalEffects && return obj
    _sp_err("spec/wrong-handle-type", "Expected a PolicyCausalEffects handle, got $(nameof(typeof(obj))).", field;
        exit_code = 4, expected = "PolicyCausalEffects", got = string(nameof(typeof(obj))))
end

function _sp_resolve_forecast(ref, ce_opt, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ref === nothing && _sp_err("usage/missing-required", "Parameter '--forecast' is required.", "forecast")
    if ref isa AbstractDict
        d = ref
        outs = Symbol[Symbol(x) for x in get(d, "outcomes", ce_opt === nothing ? Symbol[] : ce_opt.outcomes)]
        vals = Vector{Float64}[Float64[Float64(x) for x in row] for row in d["values"]]
        sd_raw = get(d, "sd", nothing)
        sd_v = sd_raw === nothing ? nothing : Vector{Float64}[Float64[Float64(x) for x in row] for row in sd_raw]
        return MEM.policy_forecast(outs, vals; sd = sd_v, rho = Float64(get(d, "rho", 0.9)),
            n_draws = Int(get(d, "n_draws", 200)), origin = string(get(d, "origin", "")), rng = ctx.rng)
    end
    s = strip(String(ref))
    if startswith(s, "{")
        parsed = try _materialize_json(JSON3.read(s)) catch ex
            _sp_err("usage/invalid-json", "Invalid JSON for '--forecast': $(sprint(showerror, ex))", "forecast")
        end
        return _sp_resolve_forecast(parsed, ce_opt, params, ctx)
    end
    obj = load_handle(s; ctx = ctx)
    obj isa MEM.PolicyForecast && return obj
    if obj isa MEM.VARForecast || obj isa MEM.BVARForecast || obj isa MEM.VARModel || obj isa MEM.BVARPosterior || obj isa MEM.VECMModel
        out_pairs = if params[:outcomes] !== nothing && !isempty(params[:outcomes])
            Pair{Symbol,Any}[Symbol(strip(x)) => strip(x) for x in params[:outcomes]]
        elseif ce_opt !== nothing
            Pair{Symbol,Any}[sym => string(sym) for sym in ce_opt.outcomes]
        else
            Pair{Symbol,Any}[Symbol(v) => v for v in obj.varnames]
        end
        tgts = _sp_parse_targets(params[:targets])
        H_use = params[:horizon] !== nothing ? params[:horizon] : (ce_opt !== nothing ? ce_opt.H : (hasproperty(obj, :horizon) ? obj.horizon : 12))
        if obj isa MEM.VARModel || obj isa MEM.VECMModel
            return MEM.policy_forecast(obj, out_pairs; targets = tgts === nothing ? Pair{Symbol,Float64}[] : tgts, H = H_use,
                ci_method = get(params, :ci_method, :none), n_boot = get(params, :n_boot, 500), rng = ctx.rng)
        elseif obj isa MEM.BVARPosterior
            return MEM.policy_forecast(obj, out_pairs; targets = tgts === nothing ? Pair{Symbol,Float64}[] : tgts, H = H_use,
                store_draws = get(params, :store_draws, true), rng = ctx.rng)
        end
        return MEM.policy_forecast(obj, out_pairs; targets = tgts === nothing ? Pair{Symbol,Float64}[] : tgts, H = H_use)
    end
    _sp_err("spec/wrong-handle-type", "Handle '--forecast' must be PolicyForecast, VARForecast, BVARForecast, VARModel, BVARPosterior, VECMModel, or JSON object.", "forecast"; exit_code = 4)
end

function _sp_parse_inst_path(raw)
    raw === nothing && return nothing
    raw isa AbstractDict || _sp_err("usage/invalid-type", "Parameter '--instrument-path' must be a JSON object {instrument: [values...]}.", "instrument_path")
    return Pair{Symbol,Vector{Float64}}[Symbol(k) => Float64[Float64(x) for x in v] for (k, v) in pairs(raw)]
end

function _sp_parse_z_wedge(raw)
    raw === nothing && return nothing
    raw isa AbstractVector || _sp_err("usage/invalid-type", "Parameter '--z-wedge' must be a 2D JSON array.", "z_wedge")
    return Vector{Float64}[Float64[Float64(x) for x in row] for row in raw]
end

function _sp_parse_opp_constraints(raw, H::Int)::Vector{MEM.OPPConstraint}
    (raw isa AbstractVector && !isempty(raw)) || _sp_err("usage/missing-required", "Action 'constrained' requires a non-empty JSON array for --constraints.", "constraints")
    out = MEM.OPPConstraint[]
    for item in raw
        item isa AbstractDict || _sp_err("usage/invalid-type", "Each constraint must be a JSON object.", "constraints")
        inst = Symbol(get(item, "instrument", :rate))
        flr = Float64(get(item, "floor", 0.0))
        hrs = get(item, "horizons", nothing)
        hr_range = (hrs isa AbstractVector && length(hrs) == 2) ? (Int(hrs[1]):Int(hrs[2])) : (1:H)
        push!(out, MEM.zlb_constraint(; floor = flr, instrument = inst, horizons = hr_range))
    end
    return out
end

function _sp_load_members(params::Dict{Symbol,Any}, ctx::ExecutionContext)::Vector{MEM.ModelBankMember}
    members = MEM.ModelBankMember[]
    if params[:members] !== nothing && !isempty(params[:members])
        for ref in params[:members]
            obj = load_handle(ref; ctx = ctx)
            if obj isa MEM.ModelBankMember
                push!(members, obj)
            elseif obj isa AbstractVector
                for el in obj; push!(members, el::MEM.ModelBankMember); end
            else
                _sp_err("spec/wrong-handle-type", "Handle '$(ref)' is not a ModelBankMember.", "members"; exit_code = 4)
            end
        end
    elseif params[:handle] !== nothing
        obj = load_handle(params[:handle]; ctx = ctx)
        if obj isa AbstractVector
            for el in obj; push!(members, el::MEM.ModelBankMember); end
        elseif obj isa MEM.ModelBankMember
            push!(members, obj)
        else
            _sp_err("spec/wrong-handle-type", "Expected ModelBankMember handle(s).", "handle"; exit_code = 4)
        end
    end
    isempty(members) && _sp_err("usage/missing-required", "Specify --members or --handle with ModelBankMember handles.", "members")
    return members
end

# --- Handlers ---

function _handle_policy_news_matrix(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    has_one = params[:policy_shock] !== nothing
    has_many = params[:policy_shocks] !== nothing && !isempty(params[:policy_shocks])
    (has_one && has_many) && _sp_err("usage/conflicting-options", "Specify either --policy-shock or --policy-shocks, not both.", "policy_shock")
    (!has_one && !has_many) && _sp_err("usage/missing-required", "Specify --policy-shock or --policy-shocks.", "policy_shock")
    pshock = has_many ? Symbol[Symbol(strip(s)) for s in params[:policy_shocks]] : params[:policy_shock]

    obj = load_handle(params[:handle]; ctx = ctx)
    outs = _sp_sym_pairs(params[:outcomes], "outcomes"; required = true)
    inss = _sp_sym_pairs(params[:instruments], "instruments")
    if obj isa MEM.DSGESolution
        return MEM.policy_news_matrix(obj, pshock, outs, inss; H = params[:horizon], chunk = params[:chunk])
    elseif obj isa MEM.SSJEconomySolution
        return MEM.policy_news_matrix(obj, pshock, outs, inss; H = params[:horizon])
    elseif obj isa MEM.PerturbationSolution
        kws = Pair{Symbol,Any}[:H => params[:horizon], :solver => params[:solver], :from => params[:from]]
        params[:state] !== nothing && push!(kws, :state => params[:state])
        return MEM.policy_news_matrix(obj, pshock, outs, inss; kws...)
    elseif obj isa MEM.BayesianDSGE
        return MEM.policy_news_matrix(obj, pshock, outs, inss; H = params[:horizon], solver = params[:solver], rng = ctx.rng)
    end
    econ = obj isa MEM.Economy ? obj : (obj isa MEM.EconomySteadyState ? obj.economy : nothing)
    econ === nothing && _sp_err("spec/wrong-handle-type", "structural.policy.news-matrix requires an Economy, EconomySteadyState, DSGESolution, PerturbationSolution, BayesianDSGE, or SSJEconomySolution handle, got $(nameof(typeof(obj))).", "handle"; exit_code = 4)
    kws = Pair{Symbol,Any}[:H => params[:horizon], :solver => params[:solver], :chunk => params[:chunk]]
    params[:t_horizon] !== nothing && push!(kws, :T_horizon => params[:t_horizon])
    params[:sticky_trunc] !== nothing && push!(kws, :sticky_trunc => params[:sticky_trunc])
    return MEM.policy_news_matrix(econ, pshock, outs, inss; kws...)
end

function _handle_policy_causal_effects(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    outs = _sp_var_pairs(params[:outcomes], "outcomes"; required = true)
    inss = _sp_var_pairs(params[:instruments], "instruments")
    shks = _sp_parse_shock_vec(params[:policy_shocks])
    tname = string(nameof(typeof(obj)))
    if obj isa MEM.MultiBlockSteadyState
        kws = Pair{Symbol,Any}[:outcomes => _sp_as_sym_pairs(outs), :rule_closure => params[:rule_closure]]
        !isempty(inss) && push!(kws, :instruments => _sp_as_sym_pairs(inss))
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        params[:t_horizon] !== nothing && push!(kws, :T_horizon => params[:t_horizon])
        params[:dx] !== nothing && push!(kws, :dx => params[:dx])
        return MEM.policy_causal_effects(obj.economy, obj; kws...)
    elseif obj isa MEM.SSJEconomySolution
        if shks !== nothing
            kws = Pair{Symbol,Any}[]
            params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
            return MEM.policy_causal_effects(obj, shks, _sp_as_sym_pairs(outs), _sp_as_sym_pairs(inss); kws...)
        end
        kws = Pair{Symbol,Any}[:outcomes => _sp_as_sym_pairs(outs), :rule_closure => params[:rule_closure]]
        !isempty(inss) && push!(kws, :instruments => _sp_as_sym_pairs(inss))
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj; kws...)
    elseif obj isa MEM.Economy
        if shks !== nothing
            kws = Pair{Symbol,Any}[]
            params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
            params[:t_horizon] !== nothing && push!(kws, :T_horizon => params[:t_horizon])
            return MEM.policy_causal_effects(obj, shks, _sp_as_sym_pairs(outs), _sp_as_sym_pairs(inss); kws...)
        end
        kws = Pair{Symbol,Any}[:outcomes => _sp_as_sym_pairs(outs), :rule_closure => params[:rule_closure]]
        !isempty(inss) && push!(kws, :instruments => _sp_as_sym_pairs(inss))
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        params[:t_horizon] !== nothing && push!(kws, :T_horizon => params[:t_horizon])
        params[:dx] !== nothing && push!(kws, :dx => params[:dx])
        return MEM.policy_causal_effects(obj; kws...)
    elseif obj isa MEM.EconomySteadyState || obj isa MEM.DSGESolution || obj isa MEM.PerturbationSolution || obj isa MEM.BayesianDSGE || obj isa MEM.HADSGESolution
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(tname).", "policy_shocks")
        kws = Pair{Symbol,Any}[]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        obj isa MEM.BayesianDSGE && push!(kws, :rng => ctx.rng)
        return MEM.policy_causal_effects(obj, shks, _sp_as_sym_pairs(outs), _sp_as_sym_pairs(inss); kws...)
    elseif obj isa MEM.OccBinIRF
        kws = Pair{Symbol,Any}[:normalize => params[:normalize]]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, outs, inss; kws...)
    elseif obj isa MEM.LPImpulseResponse || obj isa MEM.LPModel || obj isa MEM.LPIVModel || obj isa MEM.SmoothLPModel || obj isa MEM.PropensityLPModel
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :n_draws => params[:n_draws], :rng => ctx.rng]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, outs, inss; kws...)
    elseif obj isa MEM.StateLPModel
        kws = Pair{Symbol,Any}[:regime => params[:regime], :normalize => params[:normalize], :n_draws => params[:n_draws], :rng => ctx.rng]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, outs, inss; kws...)
    elseif obj isa MEM.StructuralLP || obj isa MEM.AriasSVARResult || obj isa MEM.BayesianSetIdentifiedSVAR
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(tname).", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :n_draws => params[:n_draws], :rng => ctx.rng]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    elseif obj isa MEM.SVARModel || obj isa MEM.VARModel || obj isa MEM.VECMModel
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(tname).", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :ci_method => params[:ci_method], :n_boot => params[:n_boot], :rng => ctx.rng]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        if obj isa MEM.SVARModel && params[:var_model] !== nothing
            push!(kws, :var_model => load_handle(params[:var_model]; ctx = ctx))
        end
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    elseif obj isa MEM.ProxySVARResult || obj isa MEM.MaxShareResult || obj isa MEM.AbstractNonGaussianSVAR
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(tname).", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :n_boot => params[:n_boot], :rng => ctx.rng]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        if params[:var_model] !== nothing
            return MEM.policy_causal_effects(load_handle(params[:var_model]; ctx = ctx), obj, shks, outs, inss; kws...)
        end
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    elseif obj isa MEM.RobustBayesResult
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(tname).", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :n_draws => max(2, params[:n_draws])]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    elseif obj isa MEM.TVPVARPosterior
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(tname).", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :n_draws => min(params[:n_draws], size(obj.B_draws, 1))]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    elseif obj isa MEM.ImpulseResponse || obj isa MEM.BayesianImpulseResponse || obj isa MEM.SignIdentifiedSet || obj isa MEM.UhligSVARResult || obj isa MEM.BVARPosterior || obj isa MEM.SVARMAModel
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(tname).", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize]]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    end
    _sp_err("spec/unsupported-model", "structural.policy.causal-effects does not support '$(tname)'.", "handle"; exit_code = 4)
end

function _handle_policy_counterfactual_rule(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ce = _sp_load_ce(params[:causal_effects], ctx)
    act = params[:action]
    if act === :behavioral
        return _sp_run_behavioral(ce, params, ctx)
    end
    policy = _sp_resolve_policy(ce, params, ctx; allow_loss = true)
    floor_v = _sp_parse_floor(params[:floor])
    ridge_w = _sp_parse_opt_weight(params[:ridge_weights], "ridge_weights")
    rule_w = _sp_parse_opt_weight(params[:rule_weights], "rule_weights")
    shared_kws = Pair{Symbol,Any}[
        :mode => params[:mode], :floor => floor_v, :ridge => params[:ridge],
        :ridge_weights => ridge_w, :rule_weights => rule_w,
    ]
    if act === :rule
        policy isa MEM.PolicyRule || _sp_err("spec/wrong-handle-type", "Action 'rule' requires a PolicyRule.", "rule"; exit_code = 4)
        base = _sp_resolve_baseline(params[:baseline], ce, params, ctx)
        return MEM.counterfactual_rule(base, ce, policy;
            method = params[:method], draws = params[:draws], baseline_draws = params[:baseline_draws],
            quantiles = Tuple(params[:quantiles]), spanned_tol = params[:spanned_tol], shared_kws...)
    end
    params[:model] === nothing && _sp_err("usage/missing-required", "Action '$(act)' requires --model.", "model")
    mod = load_handle(params[:model]; ctx = ctx)
    opairs = params[:outcomes] !== nothing ? _sp_var_pairs(params[:outcomes], "outcomes") : Pair{Symbol,Any}[s => string(s) for s in ce.outcomes]
    ipairs = params[:instruments] !== nothing ? _sp_var_pairs(params[:instruments], "instruments") : Pair{Symbol,Any}[s => string(s) for s in ce.instruments]
    if act === :moments
        wold = mod isa MEM.WoldRepresentation ? mod : MEM.wold_representation(mod; H = ce.H)
        freq_arg = _sp_parse_frequencies(params[:frequencies])
        return MEM.counterfactual_moments(wold, ce, policy; outcomes = opairs, instruments = ipairs,
            draws = params[:draws], draw_source = params[:draw_source], quantiles = Tuple(params[:quantiles]),
            frequencies = freq_arg, warn_invertibility = false, shared_kws...)
    end
    params[:data] === nothing && _sp_err("usage/missing-required", "Action '$(act)' requires --data.", "data")
    data_obj = _sp_load_data_preserving_ts(params[:data], ctx)
    tgts = _sp_parse_targets(params[:targets])
    if act === :forecast
        return MEM.counterfactual_forecast(mod, data_obj, ce, policy; outcomes = opairs, instruments = ipairs,
            H = ce.H, targets = tgts, draws = params[:draws], add_back = params[:add_back], shared_kws...)
    end
    nr = data_obj isa MEM.TimeSeriesData ? size(data_obj.data, 1) : size(data_obj, 1)
    t0 = params[:t_start] === nothing ? (mod isa MEM.VARModel ? mod.p + 1 : 5) : params[:t_start]
    t1 = params[:t_end] === nothing ? min(nr, t0 + ce.H - 2) : params[:t_end]
    dts = _sp_parse_dates(params[:dates])
    return MEM.counterfactual_history(mod, data_obj, t0:t1, ce, policy; outcomes = opairs, instruments = ipairs,
        H = ce.H, dates = dts, targets = tgts, draws = params[:draws], var_boot = params[:var_boot],
        quantiles = Tuple(params[:quantiles]), rng = ctx.rng, shared_kws...)
end

function _handle_policy_opp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    act = params[:action]
    if act === :loss
        return _sp_build_loss(params[:loss], params[:horizon] === nothing ? 20 : params[:horizon], Symbol[], params)
    end
    params[:causal_effects] === nothing && _sp_err("usage/missing-required", "Action '$(act)' requires --causal-effects.", "causal_effects")
    ce = _sp_load_ce(params[:causal_effects], ctx)
    loss = (params[:loss_handle] !== nothing && !isempty(strip(params[:loss_handle]))) ?
        load_handle(params[:loss_handle]; ctx = ctx) : _sp_build_loss(params[:loss], ce.H, ce.outcomes, params)
    if act === :sensitivity
        (params[:forecasts] isa AbstractVector && !isempty(params[:forecasts])) || _sp_err("usage/missing-required", "Action 'sensitivity' requires --forecasts JSON array.", "forecasts")
        (params[:lambda_grid] !== nothing && !isempty(params[:lambda_grid])) || _sp_err("usage/missing-required", "Action 'sensitivity' requires --lambda-grid.", "lambda_grid")
        fcs = Any[_sp_resolve_forecast(f, ce, params, ctx) for f in params[:forecasts]]
        base_lam = copy(loss.lambda); v_idx = params[:vary_outcome]
        (1 <= v_idx <= length(base_lam)) || _sp_err("usage/out-of-range", "--vary-outcome must lie in 1..$(length(base_lam)), got $(v_idx).", "vary_outcome"; exit_code = 2, expected = "1..$(length(base_lam))", got = string(v_idx))
        seqs = MEM.opp_sensitivity(fcs, ce, ce.H; lambda_grid = params[:lambda_grid],
            build_loss = lam -> (lv = copy(base_lam); lv[v_idx] = Float64(lam); MEM.policy_loss(loss.outcomes, ce.H; lambda = lv, beta = loss.beta, name = "lambda=$(lam)")))
        return (lambda = Float64[Float64(l) for l in params[:lambda_grid]], mean_abs_delta = Float64[Float64(mean(abs, s.delta)) for s in seqs], n_dates = Int[length(s.dates) for s in seqs])
    end
    fc = _sp_resolve_forecast(params[:forecast], ce, params, ctx)
    ip = _sp_parse_inst_path(params[:instrument_path])
    zw = _sp_parse_z_wedge(params[:z_wedge])
    if act === :constrained
        cons = _sp_parse_opp_constraints(params[:constraints], ce.H)
        return MEM.constrained_opp(fc, ce, loss, cons; instrument_path = ip, z_wedge = zw,
            method = params[:method], multistart = params[:multistart], n_sim = params[:n_sim], rng = ctx.rng)
    end
    ridge_w = _sp_parse_opt_weight(params[:ridge_weights], "ridge_weights")
    return MEM.opp(fc, ce, loss; instrument_path = ip, z_wedge = zw, ridge = params[:ridge], ridge_weights = ridge_w)
end

function _handle_policy_model_average(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    if params[:action] === :average
        members = _sp_load_members(params, ctx)
        probs = params[:probs] === nothing ? MEM.posterior_model_probs(members) : params[:probs]
        return MEM.model_average(members, probs; n_pool = params[:n_pool], subset = params[:subset], rng = ctx.rng)
    end
    params[:handle] === nothing && _sp_err("usage/missing-required", "Action 'compare-svar' requires --handle.", "handle")
    obj = load_handle(params[:handle]; ctx = ctx)
    sol = obj isa MEM.Economy ? MEM.solve(obj) : obj
    obs_raw = params[:observables]
    obs_syms = (obs_raw === nothing || isempty(obs_raw)) ? nothing : Symbol[Symbol(strip(s)) for s in obs_raw]
    kws = Pair{Symbol,Any}[:identification => params[:identification], :rng => ctx.rng]
    params[:reduction] !== nothing && !(sol isa MEM.ABCDSystem) && push!(kws, :reduction => params[:reduction])
    (obs_syms !== nothing && !(sol isa MEM.ABCDSystem)) && return MEM.compare_dsge_svar_irf(sol, obs_syms, params[:lags], params[:horizon]; kws...)
    obs_syms !== nothing && push!(kws, :observables => obs_syms)
    return MEM.compare_dsge_svar_irf(sol, params[:lags], params[:horizon]; kws...)
end

# --- Registration ---

function register_structural_policy_ops!()::Nothing
    _sp_reg!("structural.policy.news-matrix", _handle_policy_news_matrix,
        "Assemble a square McKay-Wolf policy news matrix (PolicyCausalEffects) from DSGE, perturbation, Bayesian DSGE, SSJ, or Economy models.",
        ParamSpec[
            _sp_p(:handle, :handle; required = true, desc = "Economy, EconomySteadyState, DSGESolution, PerturbationSolution, BayesianDSGE, or SSJEconomySolution handle."),
            _sp_p(:policy_shock, :symbol; desc = "Single policy shock symbol (omit when using --policy-shocks)."),
            _sp_p(:policy_shocks, :array_string; desc = "Multi-shock policy shock symbols (omit when using --policy-shock)."),
            _sp_p(:outcomes, :json; required = true, desc = "Outcome mapping JSON object {label: var} or array ['var1', ...]."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping JSON object or array."),
            _sp_p(:horizon, :int; default = 40, desc = "Square news-matrix horizon H >= 1.", uk = :H),
            _sp_p(:solver, :symbol; default = :gensys, choices = _SP_LIN_SOLVERS, desc = "Linear DSGE solver.", uk = :solver),
            _sp_p(:chunk, :int; default = 0, desc = "Optional news-horizon chunk size (0 = monolithic).", uk = :chunk),
            _sp_p(:t_horizon, :int; desc = "Sequence-space truncation horizon for SSJ/Economy models.", uk = :T_horizon),
            _sp_p(:sticky_trunc, :int; desc = "Sticky-information cohort truncation horizon for Economy models.", uk = :sticky_trunc),
            _sp_p(:from, :symbol; default = :deterministic_ss, choices = _SP_NEWS_FROM, desc = "Linearization point for PerturbationSolution.", uk = :from),
            _sp_p(:state, :array_float; desc = "Optional custom linearization state vector for PerturbationSolution.", uk = :state),
        ], :policy_news_matrix, [:H, :solver, :chunk, :T_horizon, :sticky_trunc, :from, :state], ["structural", "policy", "news-matrix", "counterfactual"])

    _sp_reg!("structural.policy.causal-effects", _handle_policy_causal_effects,
        "Construct PolicyCausalEffects from 15+ empirical (VAR/BVAR/SVAR/LP/VECM/TVPVAR/SVARMA), DSGE, HANK/SSJ, or OccBin models.",
        ParamSpec[
            _sp_p(:handle, :handle; required = true, desc = "Model or IRF handle (VAR/BVAR/SVAR/Arias/Uhlig/RobustBayes/Proxy/MaxShare/NonGaussian/VECM/TVPVAR/SVARMA/LP*/StructuralLP/DSGE/SSJ/HANK/OccBin/Economy)."),
            _sp_p(:policy_shocks, :array_string; desc = "Policy shock indices or names (optional for rate-wedge Economy/SSJ/MultiBlockSteadyState and LP handles)."),
            _sp_p(:outcomes, :json; required = true, desc = "Outcome mapping JSON object or array."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping JSON object or array."),
            _sp_p(:horizon, :int; desc = "Truncation horizon H.", uk = :H),
            _sp_p(:normalize, :symbol; default = :none, choices = _SP_NORM_CHOICES, desc = "Impact normalization mode (none, instrument_impact, or alias unit for empirical handles).", uk = :normalize),
            _sp_p(:n_draws, :int; default = 500, desc = "Uncertainty draws for LP/Arias/RobustBayes/TVPVAR handles.", uk = :n_draws),
            _sp_p(:regime, :symbol; default = :expansion, choices = _SP_REGIMES, desc = "State regime for StateLPModel.", uk = :regime),
            _sp_p(:rule_closure, :symbol; default = :market, choices = _SP_CLOSURES, desc = "Rate-wedge closure mode for Economy/SSJ/MultiBlockSteadyState.", uk = :rule_closure),
            _sp_p(:t_horizon, :int; desc = "Sequence-space truncation horizon for Economy/MultiBlockSteadyState.", uk = :T_horizon),
            _sp_p(:dx, :float; desc = "Finite-difference step size for Economy/MultiBlockSteadyState rate-wedge Jacobians.", uk = :dx),
            _sp_p(:ci_method, :symbol; default = :none, choices = _SP_CI_METHODS, desc = "Bootstrap/CI method for VAR/SVAR/VECM.", uk = :ci_method),
            _sp_p(:n_boot, :int; default = 200, desc = "Bootstrap replications for VAR/SVAR/VECM/paired SVAR.", uk = :n_boot),
            _sp_p(:var_model, :handle; desc = "Companion VARModel handle for standalone Proxy/MaxShare/NonGaussian/SVAR handles.", uk = :var_model),
        ], :policy_causal_effects, [:H, :normalize, :n_draws, :regime, :rule_closure, :T_horizon, :dx, :ci_method, :n_boot, :var_model, :rng], ["structural", "policy", "causal-effects", "counterfactual"])

    _sp_reg!("structural.policy.counterfactual-rule", _handle_policy_counterfactual_rule,
        "Compute McKay-Wolf (:news) or Sims-Zha (:surprise) rule counterfactuals, forecasts, historical paths, moments, or behavioral transforms.",
        ParamSpec[
            _sp_p(:action, :symbol; default = :rule, choices = _SP_CF_ACTIONS, desc = "Counterfactual action (rule, forecast, history, moments, behavioral)."),
            _sp_p(:causal_effects, :handle; required = true, desc = "PolicyCausalEffects handle."),
            _sp_p(:baseline, :handle; desc = "BaselinePath handle, IRF handle, or JSON baseline object (for action=rule)."),
            _sp_p(:model, :handle; desc = "VARModel, BVARPosterior, VECMModel, or WoldRepresentation handle (for forecast/history/moments)."),
            _sp_p(:data, :handle; desc = "Observed data handle (TimeSeriesData preserved for forecast/history)."),
            _sp_p(:rule, :json; desc = "PolicyRule JSON spec (taylor, rate_peg, rate_target, inflation_target, output_gap, ngdp, custom, stack)."),
            _sp_p(:policy_handle, :handle; desc = "Optional saved PolicyRule, PolicyLoss, or info/RI handle (for behavioral)."),
            _sp_p(:loss, :json; desc = "Optional PolicyLoss JSON specification (for forecast/history/moments)."),
            _sp_p(:shock, :string; desc = "Non-policy shock index or name when --baseline is an IRF handle."),
            _sp_p(:negate, :bool; default = false, desc = "Negate shock sign when building baseline_path."),
            _sp_p(:outcomes, :json; desc = "Optional outcome mapping."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping."),
            _sp_p(:t_start, :int; desc = "Start observation index for action=history."),
            _sp_p(:t_end, :int; desc = "End observation index for action=history."),
            _sp_p(:targets, :json; desc = "Optional target path/level map for forecast/history."),
            _sp_p(:dates, :json; desc = "Optional date labels array for action=history."),
            _sp_p(:var_boot, :int; default = 0, desc = "Bootstrap replications for VAR parameter uncertainty on action=history."),
            _sp_p(:mode, :symbol; default = :news, choices = _SP_CF_MODES, desc = "Expectation regime (news or surprise).", uk = :mode),
            _sp_p(:floor, :json; desc = "Optional ZLB/lower-bound floor (scalar, length-H array, or {inst: floor}).", uk = :floor),
            _sp_p(:ridge, :float; default = 0.0, desc = "Non-negative Tikhonov ridge penalty scalar.", uk = :ridge),
            _sp_p(:ridge_weights, :json; desc = "Optional ridge penalty scalar, vector, or symmetric PSD matrix.", uk = :ridge_weights),
            _sp_p(:rule_weights, :json; desc = "Optional equation/horizon weight vector or PSD matrix.", uk = :rule_weights),
            _sp_p(:method, :symbol; default = :auto, choices = _SP_CF_METHODS, desc = "Projection solver method (auto, exact, ls, minnorm).", uk = :method),
            _sp_p(:draws, :symbol; default = :auto, choices = _SP_DRAWS_CHOICES, desc = "Uncertainty draw propagation mode.", uk = :draws),
            _sp_p(:baseline_draws, :symbol; default = :fixed, choices = _SP_BASE_DRAWS, desc = "Baseline draw pairing mode.", uk = :baseline_draws),
            _sp_p(:quantiles, :array_float; default = [0.16, 0.5, 0.84], desc = "Credible band quantiles.", uk = :quantiles),
            _sp_p(:spanned_tol, :float; default = 0.05, desc = "Relative-residual spanning threshold.", uk = :spanned_tol),
            _sp_p(:add_back, :symbol; default = :forecast, choices = _SP_ADD_BACK, desc = "Revision add-back mode for forecast."),
            _sp_p(:draw_source, :symbol; default = :ce, choices = _SP_DRAW_SRC, desc = "Uncertainty draw source for moments."),
            _sp_p(:frequencies, :string; default = "none", desc = "Frequency band ('none', 'business_cycle', or 'lo,hi') for moments."),
            _sp_p(:info, :json; desc = "Optional information structure JSON for action=behavioral."),
            _sp_p(:cognitive_discount, :float; default = 1.0, desc = "Cognitive discounting factor m for action=behavioral."),
            _sp_p(:theta, :float; default = 0.0, desc = "Sticky expectations parameter for action=behavioral."),
            _sp_p(:ri_gain, :float; desc = "Optional RI Kalman gain in [0, 1] for action=behavioral."),
            _sp_p(:ri_rho, :float; default = 0.8, desc = "RI persistence parameter for action=behavioral."),
            _sp_p(:decouple, :bool; default = true, desc = "Decouple behavioral attenuation across outcomes/instruments on action=behavioral."),
        ], :counterfactual_rule, [:mode, :floor, :ridge, :ridge_weights, :rule_weights, :method, :draws, :baseline_draws, :quantiles, :spanned_tol], ["structural", "policy", "counterfactual"])

    _sp_reg!("structural.policy.opp", _handle_policy_opp,
        "Compute Barnichon-Mesters Optimal Policy Perturbations (unconstrained, ZLB-constrained ConstrainedOPPResult, sensitivity, or PolicyLoss).",
        ParamSpec[
            _sp_p(:action, :symbol; default = :opp, choices = _SP_OPP_ACTIONS, desc = "OPP action (opp, constrained, sensitivity, loss)."),
            _sp_p(:causal_effects, :handle; desc = "PolicyCausalEffects handle (required for opp, constrained, sensitivity)."),
            _sp_p(:forecast, :handle; desc = "PolicyForecast, VARForecast, BVARForecast, VARModel, BVARPosterior, VECMModel handle, or JSON forecast object."),
            _sp_p(:forecasts, :json; desc = "JSON array of forecast objects/handles for action=sensitivity."),
            _sp_p(:loss, :json; desc = "PolicyLoss JSON specification (quadratic or ait)."),
            _sp_p(:loss_handle, :handle; desc = "Optional pre-built PolicyLoss handle."),
            _sp_p(:outcomes, :array_string; desc = "Outcome variable symbols (shorthand for loss/forecast)."),
            _sp_p(:targets, :json; desc = "Optional target levels {outcome: val} when adapting VAR/BVAR/VECM forecasts."),
            _sp_p(:lambda, :array_float; desc = "Per-outcome loss weights."),
            _sp_p(:beta, :float; default = 1.0, desc = "Per-period loss discount factor."),
            _sp_p(:horizon, :int; desc = "Policy horizon H."),
            _sp_p(:instrument_path, :json; desc = "Announced baseline instrument paths {instrument: [...]}.", uk = :instrument_path),
            _sp_p(:z_wedge, :json; desc = "Optional instrument target wedges [[...]].", uk = :z_wedge),
            _sp_p(:ridge, :float; default = 0.0, desc = "Non-negative Tikhonov ridge penalty scalar.", uk = :ridge),
            _sp_p(:ridge_weights, :json; desc = "Optional ridge penalty scalar, vector, or symmetric PSD matrix.", uk = :ridge_weights),
            _sp_p(:constraints, :json; desc = "JSON array of path-floor/ZLB constraints for action=constrained."),
            _sp_p(:method, :symbol; default = :auto, choices = _SP_OPP_METHODS, desc = "Constrained OPP solver method."),
            _sp_p(:multistart, :int; default = 1, desc = "Number of optimization starts for constrained OPP."),
            _sp_p(:n_sim, :int; default = 0, desc = "Resampling draw count for constrained OPP."),
            _sp_p(:lambda_grid, :array_float; desc = "Preference-weight grid for action=sensitivity."),
            _sp_p(:vary_outcome, :int; default = 2, desc = "1-based outcome index varied across --lambda-grid."),
            _sp_p(:ci_method, :symbol; default = :none, choices = _SP_FC_CI_METHODS, desc = "Forecast CI method when adapting VARModel/VECMModel."),
            _sp_p(:n_boot, :int; default = 500, desc = "Bootstrap replications when adapting VARModel/VECMModel with ci_method=bootstrap."),
            _sp_p(:store_draws, :bool; default = true, desc = "Retain posterior forecast draws when adapting BVARPosterior."),
        ], :opp, [:instrument_path, :z_wedge, :ridge, :ridge_weights], ["structural", "policy", "opp", "optimal-policy"])

    _sp_reg!("structural.policy.model-average", _handle_policy_model_average,
        "Pool a bank of structural PolicyCausalEffects across models or audit DSGE vs population SVAR IRFs.",
        ParamSpec[
            _sp_p(:action, :symbol; default = :average, choices = _SP_MA_ACTIONS, desc = "Action: average (model_average) or compare-svar (compare_dsge_svar_irf)."),
            _sp_p(:members, :array_string; desc = "ModelBankMember handle references for action=average."),
            _sp_p(:probs, :array_float; desc = "Optional model weights (defaults to posterior_model_probs)."),
            _sp_p(:n_pool, :int; default = 1000, desc = "Number of pooled model-parameter draws."),
            _sp_p(:subset, :array_int; desc = "Optional 1-based subset of member indices."),
            _sp_p(:handle, :handle; desc = "DSGE/ABCD/Economy handle (compare-svar) or ModelBankMember vector handle (average)."),
            _sp_p(:observables, :array_string; desc = "Observable variable names for compare-svar.", uk = :observables),
            _sp_p(:horizon, :int; default = 20, desc = "IRF comparison horizon for compare-svar."),
            _sp_p(:lags, :int; default = 4, desc = "Population SVAR lag order p for compare-svar."),
            _sp_p(:identification, :symbol; default = :best_rotation, choices = _SP_SVAR_IDS, desc = "SVAR identification scheme.", uk = :identification),
            _sp_p(:reduction, :symbol; choices = _SP_REDUCTION_CHOICES, desc = "Optional ABCD reduction method (predetermined, minimal, none).", uk = :reduction),
        ], :compare_dsge_svar_irf, [:identification, :observables, :reduction, :rng], ["structural", "policy", "model-average", "svar"])

    return nothing
end
