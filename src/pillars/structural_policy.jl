# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SP_LIN_SOLVERS = ["gensys", "klein", "blanchard_kahn"]
const _SP_NORM_CHOICES = ["none", "instrument_impact"]
const _SP_CF_ACTIONS = ["rule", "forecast", "history", "moments"]
const _SP_CF_METHODS = ["auto", "exact", "ls"]
const _SP_DRAWS_CHOICES = ["auto", "on", "off"]
const _SP_BASE_DRAWS = ["fixed", "match"]
const _SP_ADD_BACK = ["forecast", "none"]
const _SP_DRAW_SRC = ["ce", "wold", "both"]
const _SP_OPP_ACTIONS = ["opp", "constrained", "sensitivity", "loss"]
const _SP_OPP_METHODS = ["auto", "slsqp", "projection"]
const _SP_MA_ACTIONS = ["average", "compare-svar"]
const _SP_SVAR_IDS = ["best_rotation", "cholesky", "long_run"]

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
            val = v isa Integer ? Int(v) : String(v)
            push!(out, Symbol(k) => val)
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
                v = el[2] isa Integer ? Int(el[2]) : String(el[2])
                push!(out, Symbol(el[1]) => v)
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

function _sp_parse_shock_vec(raw::Union{Nothing,Vector{String}})
    (raw === nothing || isempty(raw)) && return nothing
    out = Any[]
    for s in raw
        t = strip(s)
        p = tryparse(Int, t)
        push!(out, p === nothing ? t : p)
    end
    return out
end

function _sp_build_rule(raw, H::Int, def_out::Vector{Symbol}, def_ins::Vector{Symbol})
    raw isa AbstractDict || _sp_err("usage/invalid-type", "Parameter '--rule' must be a JSON object.", "rule")
    rtype = lowercase(strip(string(get(raw, "type", get(raw, "kind", "taylor")))))
    outs = haskey(raw, "outcomes") ? Symbol[Symbol(x) for x in raw["outcomes"]] : copy(def_out)
    inss = haskey(raw, "instruments") ? Symbol[Symbol(x) for x in raw["instruments"]] : copy(def_ins)
    if rtype in ("rate_peg", "peg")
        return MEM.rate_peg_rule(H; outcomes = outs, instruments = inss)
    elseif rtype == "rate_target"
        path = Float64[Float64(x) for x in get(raw, "path", zeros(Float64, H))]
        return MEM.rate_target_rule(H, path; outcomes = outs, instruments = inss)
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
            pi_var = pi_v, y_var = y_v, outcomes = outs, instruments = inss)
    end
    _sp_err("usage/invalid-choice", "Unknown policy rule type '$(rtype)'.", "rule";
        expected = "taylor, rate_peg, rate_target, inflation_target, output_gap, ngdp", got = rtype)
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
        parsed = try
            _materialize_json(JSON3.read(s))
        catch ex
            _sp_err("usage/invalid-json", "Invalid JSON for '--forecast': $(sprint(showerror, ex))", "forecast")
        end
        return _sp_resolve_forecast(parsed, ce_opt, params, ctx)
    end
    obj = load_handle(s; ctx = ctx)
    obj isa MEM.PolicyForecast && return obj
    if obj isa MEM.VARForecast || obj isa MEM.BVARForecast
        out_pairs = if params[:outcomes] !== nothing && !isempty(params[:outcomes])
            Pair{Symbol,Any}[Symbol(strip(x)) => strip(x) for x in params[:outcomes]]
        elseif ce_opt !== nothing
            Pair{Symbol,Any}[sym => string(sym) for sym in ce_opt.outcomes]
        else
            Pair{Symbol,Any}[Symbol(v) => v for v in obj.varnames]
        end
        tgts = Pair{Symbol,Any}[]
        if params[:targets] isa AbstractDict
            for (k, v) in pairs(params[:targets])
                push!(tgts, Symbol(k) => (v isa AbstractVector ? Float64[Float64(x) for x in v] : Float64(v)))
            end
        end
        H_use = params[:horizon] !== nothing ? params[:horizon] : (ce_opt !== nothing ? ce_opt.H : obj.horizon)
        return MEM.policy_forecast(obj, out_pairs; targets = tgts, H = H_use)
    end
    _sp_err("spec/wrong-handle-type", "Handle '--forecast' must be PolicyForecast, VARForecast, BVARForecast, or JSON object.", "forecast"; exit_code = 4)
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
        hr_range = if hrs isa AbstractVector && length(hrs) == 2
            Int(hrs[1]):Int(hrs[2])
        else
            1:H
        end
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
    obj = load_handle(params[:handle]; ctx = ctx)
    econ = obj isa MEM.Economy ? obj : (obj isa MEM.EconomySteadyState ? obj.economy : nothing)
    econ === nothing && _sp_err("spec/wrong-handle-type", "structural.policy.news-matrix requires an Economy handle, got $(nameof(typeof(obj))).", "handle"; exit_code = 4, expected = "Economy")
    outs = _sp_sym_pairs(params[:outcomes], "outcomes"; required = true)
    inss = _sp_sym_pairs(params[:instruments], "instruments")
    return MEM.policy_news_matrix(econ, params[:policy_shock], outs, inss;
        H = params[:horizon], solver = params[:solver], chunk = params[:chunk])
end

function _handle_policy_causal_effects(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    outs = _sp_var_pairs(params[:outcomes], "outcomes"; required = true)
    inss = _sp_var_pairs(params[:instruments], "instruments")
    shks = _sp_parse_shock_vec(params[:policy_shocks])
    if obj isa MEM.VARModel || obj isa MEM.BVARPosterior
        h_irf = params[:horizon] === nothing ? 20 : params[:horizon]
        obj = MEM.irf(obj, h_irf)
    end
    if obj isa MEM.LPImpulseResponse || obj isa MEM.LPModel || obj isa MEM.LPIVModel
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :n_draws => params[:n_draws], :rng => ctx.rng]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, outs, inss; kws...)
    elseif obj isa MEM.StructuralLP
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for StructuralLP.", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize], :n_draws => params[:n_draws], :rng => ctx.rng]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    elseif obj isa MEM.ImpulseResponse || obj isa MEM.BayesianImpulseResponse || obj isa MEM.SignIdentifiedSet
        shks === nothing && _sp_err("usage/missing-required", "Specify --policy-shocks for $(nameof(typeof(obj))).", "policy_shocks")
        kws = Pair{Symbol,Any}[:normalize => params[:normalize]]
        params[:horizon] !== nothing && push!(kws, :H => params[:horizon])
        return MEM.policy_causal_effects(obj, shks, outs, inss; kws...)
    end
    _sp_err("spec/unsupported-model", "structural.policy.causal-effects does not support '$(nameof(typeof(obj)))'.", "handle"; exit_code = 4)
end

function _handle_policy_counterfactual_rule(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ce = _sp_load_ce(params[:causal_effects], ctx)
    policy = if params[:policy_handle] !== nothing && !isempty(strip(params[:policy_handle]))
        load_handle(params[:policy_handle]; ctx = ctx)
    elseif params[:loss] !== nothing
        _sp_build_loss(params[:loss], ce.H, ce.outcomes, Dict{Symbol,Any}(:outcomes => nothing, :lambda => nothing, :horizon => ce.H, :beta => 1.0))
    elseif params[:rule] !== nothing
        _sp_build_rule(params[:rule], ce.H, ce.outcomes, ce.instruments)
    else
        _sp_err("usage/missing-required", "Specify --rule JSON, --loss JSON, or --policy-handle.", "rule")
    end

    act = params[:action]
    if act === :rule
        policy isa MEM.PolicyRule || _sp_err("spec/wrong-handle-type", "Action 'rule' requires a PolicyRule.", "rule"; exit_code = 4)
        params[:baseline] === nothing && _sp_err("usage/missing-required", "Action 'rule' requires --baseline.", "baseline")
        b_str = strip(params[:baseline])
        base = if startswith(b_str, "{")
            b_obj = try
                _materialize_json(JSON3.read(b_str))
            catch ex
                _sp_err("usage/invalid-json", "Invalid JSON for '--baseline': $(sprint(showerror, ex))", "baseline")
            end
            (b_obj isa AbstractDict && haskey(b_obj, "x")) ||
                _sp_err("usage/missing-required", "JSON '--baseline' must be an object containing key 'x'.", "baseline"; expected = "{\"x\": [[...]]}")
            outs_b = Symbol[Symbol(x) for x in get(b_obj, "outcomes", ce.outcomes)]
            inss_b = Symbol[Symbol(x) for x in get(b_obj, "instruments", ce.instruments)]
            raw_x = b_obj["x"]
            (raw_x isa AbstractVector && all(r -> r isa AbstractVector, raw_x)) ||
                _sp_err("usage/invalid-type", "Baseline key 'x' must be a 2D numeric JSON array.", "baseline")
            xb = try
                Vector{Float64}[Float64[Float64(v) for v in row] for row in raw_x]
            catch
                _sp_err("usage/invalid-type", "Baseline key 'x' must contain numeric entries.", "baseline")
            end
            raw_z = get(b_obj, "z", Any[])
            (raw_z isa AbstractVector && all(r -> r isa AbstractVector, raw_z)) ||
                _sp_err("usage/invalid-type", "Baseline key 'z' must be a 2D numeric JSON array.", "baseline")
            zb = try
                Vector{Float64}[Float64[Float64(v) for v in row] for row in raw_z]
            catch
                _sp_err("usage/invalid-type", "Baseline key 'z' must contain numeric entries.", "baseline")
            end
            MEM.BaselinePath{Float64}(outs_b, inss_b, xb, zb, nothing, nothing, ce.H, string(get(b_obj, "label", "baseline")))
        else
            bobj = load_handle(b_str; ctx = ctx)
            if bobj isa MEM.BaselinePath
                bobj
            elseif bobj isa MEM.ImpulseResponse || bobj isa MEM.BayesianImpulseResponse
                shk_raw = params[:shock] === nothing ? 1 : (tryparse(Int, strip(params[:shock])) !== nothing ? parse(Int, strip(params[:shock])) : strip(params[:shock]))
                opairs = params[:outcomes] !== nothing ? _sp_var_pairs(params[:outcomes], "outcomes") : Pair{Symbol,Any}[s => string(s) for s in ce.outcomes]
                ipairs = params[:instruments] !== nothing ? _sp_var_pairs(params[:instruments], "instruments") : Pair{Symbol,Any}[s => string(s) for s in ce.instruments]
                MEM.baseline_path(bobj, shk_raw, opairs, ipairs; H = ce.H, negate = params[:negate])
            else
                _sp_err("spec/wrong-handle-type", "Handle '--baseline' must be BaselinePath, ImpulseResponse, or JSON.", "baseline"; exit_code = 4)
            end
        end
        return MEM.counterfactual_rule(base, ce, policy;
            method = params[:method], draws = params[:draws], baseline_draws = params[:baseline_draws],
            quantiles = Tuple(params[:quantiles]), spanned_tol = params[:spanned_tol])
    end

    params[:model] === nothing && _sp_err("usage/missing-required", "Action '$(act)' requires --model.", "model")
    mod = load_handle(params[:model]; ctx = ctx)
    opairs = params[:outcomes] !== nothing ? _sp_var_pairs(params[:outcomes], "outcomes") : Pair{Symbol,Any}[s => string(s) for s in ce.outcomes]
    ipairs = params[:instruments] !== nothing ? _sp_var_pairs(params[:instruments], "instruments") : Pair{Symbol,Any}[s => string(s) for s in ce.instruments]

    if act === :moments
        wold = mod isa MEM.WoldRepresentation ? mod : MEM.wold_representation(mod; H = ce.H)
        freq_str = lowercase(strip(params[:frequencies]))
        freq_arg = if freq_str == "none"
            :none
        elseif freq_str == "business_cycle"
            :business_cycle
        else
            ps = split(freq_str, ",")
            length(ps) == 2 || _sp_err("usage/invalid-type", "Parameter '--frequencies' must be 'none', 'business_cycle', or 'lo,hi'.", "frequencies"; got = params[:frequencies])
            lo_f = tryparse(Float64, strip(ps[1]))
            hi_f = tryparse(Float64, strip(ps[2]))
            (lo_f !== nothing && hi_f !== nothing && isfinite(lo_f) && isfinite(hi_f)) ||
                _sp_err("usage/invalid-type", "Parameter '--frequencies' bounds must be finite numbers ('lo,hi'), got '$(params[:frequencies])'.", "frequencies"; expected = "'none', 'business_cycle', or 'lo,hi'", got = params[:frequencies])
            (lo_f, hi_f)
        end
        return MEM.counterfactual_moments(wold, ce, policy; outcomes = opairs, instruments = ipairs,
            draws = params[:draws], draw_source = params[:draw_source], quantiles = Tuple(params[:quantiles]),
            frequencies = freq_arg, warn_invertibility = false)
    end
    params[:data] === nothing && _sp_err("usage/missing-required", "Action '$(act)' requires --data.", "data")
    mat, _ = load_matrix_input(params[:data]; ctx = ctx)
    if act === :forecast
        return MEM.counterfactual_forecast(mod, mat, ce, policy; outcomes = opairs, instruments = ipairs,
            H = ce.H, draws = params[:draws], add_back = params[:add_back])
    end
    t0 = params[:t_start] === nothing ? (mod isa MEM.VARModel ? mod.p + 1 : 5) : params[:t_start]
    t1 = params[:t_end] === nothing ? min(size(mat, 1), t0 + ce.H - 2) : params[:t_end]
    return MEM.counterfactual_history(mod, mat, t0:t1, ce, policy; outcomes = opairs, instruments = ipairs,
        H = ce.H, draws = params[:draws], quantiles = Tuple(params[:quantiles]))
end

function _handle_policy_opp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    act = params[:action]
    if act === :loss
        H_l = params[:horizon] === nothing ? 20 : params[:horizon]
        return _sp_build_loss(params[:loss], H_l, Symbol[], params)
    end
    params[:causal_effects] === nothing && _sp_err("usage/missing-required", "Action '$(act)' requires --causal-effects.", "causal_effects")
    ce = _sp_load_ce(params[:causal_effects], ctx)
    loss = if params[:loss_handle] !== nothing && !isempty(strip(params[:loss_handle]))
        load_handle(params[:loss_handle]; ctx = ctx)
    else
        _sp_build_loss(params[:loss], ce.H, ce.outcomes, params)
    end
    if act === :sensitivity
        (params[:forecasts] isa AbstractVector && !isempty(params[:forecasts])) || _sp_err("usage/missing-required", "Action 'sensitivity' requires --forecasts JSON array.", "forecasts")
        (params[:lambda_grid] !== nothing && !isempty(params[:lambda_grid])) || _sp_err("usage/missing-required", "Action 'sensitivity' requires --lambda-grid.", "lambda_grid")
        fcs = Any[_sp_resolve_forecast(f, ce, params, ctx) for f in params[:forecasts]]
        base_lam = copy(loss.lambda)
        v_idx = params[:vary_outcome]
        (1 <= v_idx <= length(base_lam)) || _sp_err("usage/out-of-range",
            "--vary-outcome must lie in 1..$(length(base_lam)), got $(v_idx).",
            "vary_outcome"; exit_code = 2, expected = "1..$(length(base_lam))", got = string(v_idx))
        seqs = MEM.opp_sensitivity(fcs, ce, ce.H; lambda_grid = params[:lambda_grid],
            build_loss = lam -> begin
                lv = copy(base_lam); lv[v_idx] = Float64(lam)
                MEM.policy_loss(loss.outcomes, ce.H; lambda = lv, beta = loss.beta, name = "lambda=$(lam)")
            end)
        return (
            lambda = Float64[Float64(l) for l in params[:lambda_grid]],
            mean_abs_delta = Float64[Float64(mean(abs, s.delta)) for s in seqs],
            n_dates = Int[length(s.dates) for s in seqs],
        )
    end
    fc = _sp_resolve_forecast(params[:forecast], ce, params, ctx)
    ip = _sp_parse_inst_path(params[:instrument_path])
    zw = _sp_parse_z_wedge(params[:z_wedge])
    if act === :constrained
        cons = _sp_parse_opp_constraints(params[:constraints], ce.H)
        res = MEM.constrained_opp(fc, ce, loss, cons; instrument_path = ip, z_wedge = zw,
            method = params[:method], multistart = params[:multistart], n_sim = params[:n_sim], rng = ctx.rng)
        return res.result
    end
    return MEM.opp(fc, ce, loss; instrument_path = ip, z_wedge = zw)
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
    if obs_syms !== nothing && !(sol isa MEM.ABCDSystem)
        return MEM.compare_dsge_svar_irf(sol, obs_syms, params[:lags], params[:horizon]; kws...)
    end
    obs_syms !== nothing && push!(kws, :observables => obs_syms)
    return MEM.compare_dsge_svar_irf(sol, params[:lags], params[:horizon]; kws...)
end

# --- Registration ---

function register_structural_policy_ops!()::Nothing
    _sp_reg!("structural.policy.news-matrix", _handle_policy_news_matrix,
        "Assemble a square McKay-Wolf policy news matrix (PolicyCausalEffects) from a structural Economy.",
        ParamSpec[
            _sp_p(:handle, :handle; required = true, desc = "Structural Economy or EconomySteadyState handle."),
            _sp_p(:policy_shock, :symbol; required = true, desc = "Policy shock symbol in the Economy."),
            _sp_p(:outcomes, :json; required = true, desc = "Outcome mapping JSON object {label: var} or array ['var1', ...]."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping JSON object or array."),
            _sp_p(:horizon, :int; default = 40, desc = "Square news-matrix horizon H >= 1.", uk = :H),
            _sp_p(:solver, :symbol; default = :gensys, choices = _SP_LIN_SOLVERS, desc = "Linear DSGE solver.", uk = :solver),
            _sp_p(:chunk, :int; default = 0, desc = "Optional news-horizon chunk size (0 = monolithic).", uk = :chunk),
        ], :policy_news_matrix, [:H, :solver, :chunk], ["structural", "policy", "news-matrix", "counterfactual"])

    _sp_reg!("structural.policy.causal-effects", _handle_policy_causal_effects,
        "Construct empirical PolicyCausalEffects from VAR/BVAR IRFs, sign-identified sets, or local projections.",
        ParamSpec[
            _sp_p(:handle, :handle; required = true, desc = "ImpulseResponse, BayesianImpulseResponse, SignIdentifiedSet, LP/LPIV/StructuralLP, or VAR/BVAR handle."),
            _sp_p(:policy_shocks, :array_string; desc = "Policy shock indices or names (for multi-shock IRF handles)."),
            _sp_p(:outcomes, :json; required = true, desc = "Outcome mapping JSON object or array."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping JSON object or array."),
            _sp_p(:horizon, :int; desc = "Truncation horizon H.", uk = :H),
            _sp_p(:normalize, :symbol; default = :none, choices = _SP_NORM_CHOICES, desc = "Impact normalization mode.", uk = :normalize),
            _sp_p(:n_draws, :int; default = 500, desc = "Normal uncertainty draws for LP handles.", uk = :n_draws),
        ], :policy_causal_effects, [:H, :normalize, :n_draws, :rng], ["structural", "policy", "causal-effects", "counterfactual"])

    _sp_reg!("structural.policy.counterfactual-rule", _handle_policy_counterfactual_rule,
        "Compute Lucas-robust McKay-Wolf rule counterfactuals, counterfactual forecasts, historical evolutions, or second moments.",
        ParamSpec[
            _sp_p(:action, :symbol; default = :rule, choices = _SP_CF_ACTIONS, desc = "Counterfactual action (rule, forecast, history, moments)."),
            _sp_p(:causal_effects, :handle; required = true, desc = "PolicyCausalEffects handle."),
            _sp_p(:baseline, :handle; desc = "BaselinePath handle, IRF handle, or JSON baseline object (for action=rule)."),
            _sp_p(:model, :handle; desc = "VARModel, BVARPosterior, or WoldRepresentation handle (for forecast/history/moments)."),
            _sp_p(:data, :handle; desc = "Observed data handle (for forecast/history)."),
            _sp_p(:rule, :json; desc = "PolicyRule JSON specification (taylor, rate_peg, rate_target, inflation_target, output_gap, ngdp)."),
            _sp_p(:policy_handle, :handle; desc = "Optional saved PolicyRule or PolicyLoss handle."),
            _sp_p(:loss, :json; desc = "Optional PolicyLoss JSON specification (for forecast/history/moments)."),
            _sp_p(:shock, :string; desc = "Non-policy shock index or name when --baseline is an IRF handle."),
            _sp_p(:negate, :bool; default = false, desc = "Negate shock sign when building baseline_path."),
            _sp_p(:outcomes, :json; desc = "Optional outcome mapping."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping."),
            _sp_p(:t_start, :int; desc = "Start observation index for action=history."),
            _sp_p(:t_end, :int; desc = "End observation index for action=history."),
            _sp_p(:method, :symbol; default = :auto, choices = _SP_CF_METHODS, desc = "Projection solver method.", uk = :method),
            _sp_p(:draws, :symbol; default = :auto, choices = _SP_DRAWS_CHOICES, desc = "Uncertainty draw propagation mode.", uk = :draws),
            _sp_p(:baseline_draws, :symbol; default = :fixed, choices = _SP_BASE_DRAWS, desc = "Baseline draw pairing mode.", uk = :baseline_draws),
            _sp_p(:quantiles, :array_float; default = [0.16, 0.5, 0.84], desc = "Credible band quantiles.", uk = :quantiles),
            _sp_p(:spanned_tol, :float; default = 0.05, desc = "Relative-residual spanning threshold.", uk = :spanned_tol),
            _sp_p(:add_back, :symbol; default = :forecast, choices = _SP_ADD_BACK, desc = "Revision add-back mode for forecast."),
            _sp_p(:draw_source, :symbol; default = :ce, choices = _SP_DRAW_SRC, desc = "Uncertainty draw source for moments."),
            _sp_p(:frequencies, :string; default = "none", desc = "Frequency band ('none', 'business_cycle', or 'lo,hi') for moments."),
        ], :counterfactual_rule, [:method, :draws, :baseline_draws, :quantiles, :spanned_tol], ["structural", "policy", "counterfactual"])

    _sp_reg!("structural.policy.opp", _handle_policy_opp,
        "Compute Barnichon-Mesters Optimal Policy Perturbations (unconstrained, ZLB-constrained, sensitivity, or PolicyLoss).",
        ParamSpec[
            _sp_p(:action, :symbol; default = :opp, choices = _SP_OPP_ACTIONS, desc = "OPP action (opp, constrained, sensitivity, loss)."),
            _sp_p(:causal_effects, :handle; desc = "PolicyCausalEffects handle (required for opp, constrained, sensitivity)."),
            _sp_p(:forecast, :handle; desc = "PolicyForecast handle, VARForecast/BVARForecast handle, or JSON forecast object."),
            _sp_p(:forecasts, :json; desc = "JSON array of forecast objects/handles for action=sensitivity."),
            _sp_p(:loss, :json; desc = "PolicyLoss JSON specification (quadratic or ait)."),
            _sp_p(:loss_handle, :handle; desc = "Optional pre-built PolicyLoss handle."),
            _sp_p(:outcomes, :array_string; desc = "Outcome variable symbols (shorthand for loss/forecast)."),
            _sp_p(:targets, :json; desc = "Optional target levels {outcome: val} when adapting VAR/BVAR forecasts."),
            _sp_p(:lambda, :array_float; desc = "Per-outcome loss weights."),
            _sp_p(:beta, :float; default = 1.0, desc = "Per-period loss discount factor."),
            _sp_p(:horizon, :int; desc = "Policy horizon H."),
            _sp_p(:instrument_path, :json; desc = "Announced baseline instrument paths {instrument: [...]}.", uk = :instrument_path),
            _sp_p(:z_wedge, :json; desc = "Optional instrument target wedges [[...]].", uk = :z_wedge),
            _sp_p(:constraints, :json; desc = "JSON array of path-floor/ZLB constraints for action=constrained."),
            _sp_p(:method, :symbol; default = :auto, choices = _SP_OPP_METHODS, desc = "Constrained OPP solver method."),
            _sp_p(:multistart, :int; default = 1, desc = "Number of optimization starts for constrained OPP."),
            _sp_p(:n_sim, :int; default = 0, desc = "Resampling draw count for constrained OPP."),
            _sp_p(:lambda_grid, :array_float; desc = "Preference-weight grid for action=sensitivity."),
            _sp_p(:vary_outcome, :int; default = 2, desc = "1-based outcome index varied across --lambda-grid."),
        ], :opp, [:instrument_path, :z_wedge], ["structural", "policy", "opp", "optimal-policy"])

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
            _sp_p(:reduction, :symbol; desc = "Optional ABCD reduction method.", uk = :reduction),
        ], :compare_dsge_svar_irf, [:identification, :observables, :reduction, :rng], ["structural", "policy", "model-average", "svar"])

    return nothing
end
