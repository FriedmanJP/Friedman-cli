# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SP_OPT_ACTIONS = ["policy", "rule"]

function _sp_parse_floor(raw)
    raw === nothing && return nothing
    raw isa Real && !(raw isa Bool) && return _jfloat(raw, "floor")
    raw isa AbstractVector && return Float64[_jfloat(x, "floor") for x in raw]
    if raw isa AbstractDict
        return Pair{Symbol,Any}[
            Symbol(k) => (v isa AbstractVector ? Float64[_jfloat(x, "floor.$(k)") for x in v] : _jfloat(v, "floor.$(k)"))
            for (k, v) in pairs(raw)
        ]
    end
    _sp_err("usage/invalid-type", "Parameter '--floor' must be a scalar, array, or {instrument: floor} JSON object.", "floor"; got = human_json_type(raw))
end

function _sp_parse_opt_weight(raw, field::String)
    raw === nothing && return nothing
    raw isa Real && !(raw isa Bool) && return _jfloat(raw, field)
    if raw isa AbstractVector
        isempty(raw) && _sp_err("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' cannot be empty.", field)
        return raw[1] isa AbstractVector ? _jmatrix_float(raw, field) : Float64[_jfloat(x, field) for x in raw]
    end
    _sp_err("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a scalar, vector, or 2D matrix.", field; got = human_json_type(raw))
end

function _sp_parse_targets(raw)
    raw === nothing && return nothing
    raw isa AbstractDict || _sp_err("usage/invalid-type", "Parameter '--targets' must be a JSON object {outcome: value_or_path}.", "targets"; got = human_json_type(raw))
    return Pair{Symbol,Any}[
        Symbol(k) => (v isa AbstractVector ? Float64[_jfloat(x, "targets.$(k)") for x in v] : _jfloat(v, "targets.$(k)"))
        for (k, v) in pairs(raw)
    ]
end

function _sp_parse_dates(raw)
    raw === nothing && return nothing
    raw isa AbstractVector || _sp_err("usage/invalid-type", "Parameter '--dates' must be a JSON array of strings or labels.", "dates"; got = human_json_type(raw))
    return String[string(x) for x in raw]
end

function _sp_parse_frequencies(raw::String)
    freq_str = lowercase(strip(raw))
    freq_str == "none" && return :none
    freq_str == "business_cycle" && return :business_cycle
    ps = split(freq_str, ",")
    length(ps) == 2 || _sp_err("usage/invalid-type", "Parameter '--frequencies' must be 'none', 'business_cycle', or 'lo,hi'.", "frequencies"; got = raw)
    lo_f, hi_f = tryparse(Float64, strip(ps[1])), tryparse(Float64, strip(ps[2]))
    (lo_f !== nothing && hi_f !== nothing && isfinite(lo_f) && isfinite(hi_f)) ||
        _sp_err("usage/invalid-type", "Parameter '--frequencies' bounds must be finite numbers ('lo,hi'), got '$(raw)'.", "frequencies"; expected = "'none', 'business_cycle', or 'lo,hi'", got = raw)
    return (lo_f, hi_f)
end

function _sp_load_data_preserving_ts(ref::String, ctx::ExecutionContext)
    s = strip(ref)
    if startswith(s, "\$") || startswith(s, ":") || endswith(lowercase(split(s, "#")[1]), ".jld2")
        obj = try load_handle(s; ctx = ctx) catch; nothing end
        obj isa MEM.TimeSeriesData && return obj
        obj isa AbstractMatrix{<:Real} && return Matrix{Float64}(obj)
    end
    ts = try load_timeseries_input(s; ctx = ctx) catch; nothing end
    ts !== nothing && return ts
    mat, _ = load_matrix_input(s; ctx = ctx)
    return mat
end

function _sp_resolve_baseline(ref, ce::MEM.PolicyCausalEffects, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ref === nothing && _sp_err("usage/missing-required", "Parameter '--baseline' is required.", "baseline")
    b_str = strip(String(ref))
    if startswith(b_str, "{")
        b_obj = try _materialize_json(JSON3.read(b_str)) catch ex
            _sp_err("usage/invalid-json", "Invalid JSON for '--baseline': $(sprint(showerror, ex))", "baseline")
        end
        (b_obj isa AbstractDict && haskey(b_obj, "x")) ||
            _sp_err("usage/missing-required", "JSON '--baseline' must be an object containing key 'x'.", "baseline"; expected = "{\"x\": [[...]]}")
        outs_b = Symbol[Symbol(x) for x in get(b_obj, "outcomes", ce.outcomes)]
        inss_b = Symbol[Symbol(x) for x in get(b_obj, "instruments", ce.instruments)]
        raw_x = b_obj["x"]
        (raw_x isa AbstractVector && all(r -> r isa AbstractVector, raw_x)) ||
            _sp_err("usage/invalid-type", "Baseline key 'x' must be a 2D numeric JSON array.", "baseline")
        xb = try Vector{Float64}[Float64[Float64(v) for v in row] for row in raw_x] catch
            _sp_err("usage/invalid-type", "Baseline key 'x' must contain numeric entries.", "baseline")
        end
        raw_z = get(b_obj, "z", Any[])
        (raw_z isa AbstractVector && all(r -> r isa AbstractVector, raw_z)) ||
            _sp_err("usage/invalid-type", "Baseline key 'z' must be a 2D numeric JSON array.", "baseline")
        zb = try Vector{Float64}[Float64[Float64(v) for v in row] for row in raw_z] catch
            _sp_err("usage/invalid-type", "Baseline key 'z' must contain numeric entries.", "baseline")
        end
        return MEM.BaselinePath{Float64}(outs_b, inss_b, xb, zb, nothing, nothing, ce.H, string(get(b_obj, "label", "baseline")))
    end
    bobj = load_handle(b_str; ctx = ctx)
    bobj isa MEM.BaselinePath && return bobj
    if bobj isa MEM.ImpulseResponse || bobj isa MEM.BayesianImpulseResponse
        shk_raw = params[:shock] === nothing ? 1 : (tryparse(Int, strip(params[:shock])) !== nothing ? parse(Int, strip(params[:shock])) : strip(params[:shock]))
        opairs = params[:outcomes] !== nothing ? _sp_var_pairs(params[:outcomes], "outcomes") : Pair{Symbol,Any}[s => string(s) for s in ce.outcomes]
        ipairs = params[:instruments] !== nothing ? _sp_var_pairs(params[:instruments], "instruments") : Pair{Symbol,Any}[s => string(s) for s in ce.instruments]
        return MEM.baseline_path(bobj, shk_raw, opairs, ipairs; H = ce.H, negate = get(params, :negate, false))
    end
    _sp_err("spec/wrong-handle-type", "Handle '--baseline' must be BaselinePath, ImpulseResponse, BayesianImpulseResponse, or JSON.", "baseline"; exit_code = 4)
end

function _sp_resolve_policy(ce::MEM.PolicyCausalEffects, params::Dict{Symbol,Any}, ctx::ExecutionContext; allow_loss::Bool = true)
    ph = get(params, :policy_handle, get(params, :policy, nothing))
    if ph !== nothing && !isempty(strip(String(ph)))
        return load_handle(strip(String(ph)); ctx = ctx)
    elseif allow_loss && get(params, :loss, nothing) !== nothing
        return _sp_build_loss(params[:loss], ce.H, ce.outcomes, Dict{Symbol,Any}(:outcomes => nothing, :lambda => nothing, :horizon => ce.H, :beta => 1.0))
    elseif get(params, :rule, nothing) !== nothing
        return _sp_build_rule(params[:rule], ce.H, ce.outcomes, ce.instruments)
    end
    _sp_err("usage/missing-required", allow_loss ? "Specify --rule JSON, --loss JSON, or --policy-handle/--policy." : "Specify --rule JSON or --policy-handle.", "rule")
end

function _sp_run_behavioral(ce::MEM.PolicyCausalEffects, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    dec = params[:decouple]
    if params[:policy_handle] !== nothing && !isempty(strip(params[:policy_handle]))
        info_obj = load_handle(strip(params[:policy_handle]); ctx = ctx)
        return MEM.apply_behavioral(ce, info_obj; decouple = dec)
    elseif params[:info] !== nothing
        info_obj = build_info_structure(params[:info])
        return MEM.apply_behavioral(ce, info_obj; decouple = dec)
    end
    return MEM.apply_behavioral(ce; m = params[:cognitive_discount], theta = params[:theta],
        ri_gain = params[:ri_gain], ri_rho = params[:ri_rho], decouple = dec)
end

# --- Handlers for the 4 new v2.2.0 policy counterfactual ops ---

function _handle_policy_optimal(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ce = _sp_load_ce(params[:causal_effects], ctx)
    loss = (params[:loss_handle] !== nothing && !isempty(strip(params[:loss_handle]))) ?
        load_handle(strip(params[:loss_handle]); ctx = ctx) :
        _sp_build_loss(params[:loss], ce.H, ce.outcomes, params)
    loss isa MEM.PolicyLoss || _sp_err("spec/wrong-handle-type", "Expected a PolicyLoss handle, got $(nameof(typeof(loss))).", "loss_handle"; exit_code = 4)
    zw = _sp_parse_z_wedge(params[:z_wedge])
    if params[:action] === :rule
        return MEM.optimal_rule(ce, loss; z_wedge = zw)
    end
    base = _sp_resolve_baseline(params[:baseline], ce, params, ctx)
    flr = _sp_parse_floor(params[:floor])
    rw = _sp_parse_opt_weight(params[:ridge_weights], "ridge_weights")
    return MEM.optimal_policy(base, ce, loss;
        z_wedge = zw, mode = params[:mode], floor = flr,
        ridge = params[:ridge], ridge_weights = rw,
        draws = params[:draws], baseline_draws = params[:baseline_draws],
        quantiles = Tuple(params[:quantiles]))
end

function _handle_policy_modesty(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    scov = params[:shock_cov] === nothing ? nothing : _jmatrix_float(params[:shock_cov], "shock_cov")
    vmap = params[:var_map] === nothing ? nothing : _sp_var_pairs(params[:var_map], "var_map")
    if params[:handle] !== nothing && !isempty(strip(params[:handle]))
        pc = load_handle(strip(params[:handle]); ctx = ctx)
        pc isa MEM.PolicyCounterfactual || _sp_err("spec/wrong-handle-type", "Handle '--handle' must be a PolicyCounterfactual, got $(nameof(typeof(pc))).", "handle"; exit_code = 4)
        params[:benchmark] === nothing && _sp_err("usage/missing-required", "2-handle modesty form requires --benchmark.", "benchmark")
        bm_raw = params[:benchmark]
        bm = (bm_raw isa AbstractString && !startswith(strip(bm_raw), "[")) ? load_handle(strip(bm_raw); ctx = ctx) :
             (bm_raw isa AbstractVector && !isempty(bm_raw) && bm_raw[1] isa AbstractVector ? _jmatrix_float(bm_raw, "benchmark") :
              Float64[_jfloat(x, "benchmark") for x in bm_raw])
        return MEM.test_modesty(pc, bm; threshold = params[:threshold], shock_cov = scov, var_map = vmap)
    end
    params[:causal_effects] === nothing && _sp_err("usage/missing-required", "Specify either --handle + --benchmark or --baseline + --causal-effects + --policy/--rule/--loss.", "causal_effects")
    ce = _sp_load_ce(params[:causal_effects], ctx)
    base = _sp_resolve_baseline(params[:baseline], ce, params, ctx)
    policy = _sp_resolve_policy(ce, params, ctx; allow_loss = true)
    bm = if params[:benchmark] === nothing
        ce
    else
        bm_raw = params[:benchmark]
        (bm_raw isa AbstractString && !startswith(strip(bm_raw), "[")) ? load_handle(strip(bm_raw); ctx = ctx) :
        (bm_raw isa AbstractVector && !isempty(bm_raw) && bm_raw[1] isa AbstractVector ? _jmatrix_float(bm_raw, "benchmark") :
         Float64[_jfloat(x, "benchmark") for x in bm_raw])
    end
    flr = _sp_parse_floor(params[:floor])
    rw = _sp_parse_opt_weight(params[:ridge_weights], "ridge_weights")
    rule_w = _sp_parse_opt_weight(params[:rule_weights], "rule_weights")
    return MEM.test_modesty(base, ce, policy, bm;
        threshold = params[:threshold], shock_cov = scov, var_map = vmap,
        mode = params[:mode], floor = flr, ridge = params[:ridge],
        ridge_weights = rw, rule_weights = rule_w)
end

function _handle_policy_lucas_wedge(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ce = _sp_load_ce(params[:causal_effects], ctx)
    base = _sp_resolve_baseline(params[:baseline], ce, params, ctx)
    rule = _sp_resolve_policy(ce, params, ctx; allow_loss = false)
    rule isa MEM.PolicyRule || _sp_err("spec/wrong-handle-type", "structural.policy.lucas-wedge requires a PolicyRule, got $(nameof(typeof(rule))).", "rule"; exit_code = 4)
    flr = _sp_parse_floor(params[:floor])
    rw = _sp_parse_opt_weight(params[:ridge_weights], "ridge_weights")
    rule_w = _sp_parse_opt_weight(params[:rule_weights], "rule_weights")
    return MEM.lucas_wedge_decomposition(base, ce, rule;
        floor = flr, method = params[:method], rule_weights = rule_w,
        ridge = params[:ridge], ridge_weights = rw)
end

function _handle_policy_spanning(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ce_emp = _sp_load_ce(params[:causal_effects_emp], ctx, "causal_effects_emp")
    ce_full = _sp_load_ce(params[:causal_effects_full], ctx, "causal_effects_full")
    base = _sp_resolve_baseline(params[:baseline], ce_full, params, ctx)
    policy = _sp_resolve_policy(ce_full, params, ctx; allow_loss = true)
    return MEM.spanning_diagnostic(base, ce_emp, ce_full, policy;
        draws = params[:draws], tol = params[:tol], n_sim = params[:n_sim],
        quantiles = Tuple(params[:quantiles]), rng = ctx.rng)
end

"""
    register_structural_policy_ext_ops!() -> Nothing

Register the 4 `MacroEconometricModels` v2.2.0 policy counterfactual operations:
`structural.policy.optimal`, `structural.policy.modesty`,
`structural.policy.lucas-wedge`, and `structural.policy.spanning`.
"""
function register_structural_policy_ext_ops!()::Nothing
    _sp_reg!("structural.policy.optimal", _handle_policy_optimal,
        "Compute optimal policy paths (MEM.optimal_policy) or implied optimal targeting rules (MEM.optimal_rule).",
        ParamSpec[
            _sp_p(:action, :symbol; default = :policy, choices = _SP_OPT_ACTIONS, desc = "Action: policy (optimal_policy) or rule (optimal_rule)."),
            _sp_p(:causal_effects, :handle; required = true, desc = "PolicyCausalEffects handle."),
            _sp_p(:baseline, :handle; desc = "BaselinePath handle, IRF handle, or JSON baseline (required for action=policy)."),
            _sp_p(:loss, :json; desc = "PolicyLoss JSON specification (quadratic or ait)."),
            _sp_p(:loss_handle, :handle; desc = "Optional saved PolicyLoss handle."),
            _sp_p(:outcomes, :array_string; desc = "Outcome variable symbols (shorthand for PolicyLoss or IRF baseline)."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping when adapting an IRF baseline."),
            _sp_p(:shock, :string; desc = "Non-policy shock index/name when adapting an IRF baseline."),
            _sp_p(:negate, :bool; default = false, desc = "Negate shock sign when building baseline_path."),
            _sp_p(:lambda, :array_float; desc = "Per-outcome loss weights."),
            _sp_p(:beta, :float; default = 1.0, desc = "Per-period loss discount factor."),
            _sp_p(:horizon, :int; desc = "Policy horizon H."),
            _sp_p(:z_wedge, :json; desc = "Optional instrument smoothing-penalty linear wedge vectors [[...]].", uk = :z_wedge),
            _sp_p(:mode, :symbol; default = :news, choices = _SP_CF_MODES, desc = "Expectation regime (news or surprise).", uk = :mode),
            _sp_p(:floor, :json; desc = "Optional ZLB/lower-bound floor (scalar, length-H array, or {inst: floor}).", uk = :floor),
            _sp_p(:ridge, :float; default = 0.0, desc = "Non-negative Tikhonov ridge penalty scalar.", uk = :ridge),
            _sp_p(:ridge_weights, :json; desc = "Optional ridge penalty scalar, vector, or symmetric PSD matrix.", uk = :ridge_weights),
            _sp_p(:draws, :symbol; default = :auto, choices = _SP_DRAWS_CHOICES, desc = "Uncertainty draw propagation mode.", uk = :draws),
            _sp_p(:baseline_draws, :symbol; default = :fixed, choices = _SP_BASE_DRAWS, desc = "Baseline draw pairing mode.", uk = :baseline_draws),
            _sp_p(:quantiles, :array_float; default = [0.16, 0.5, 0.84], desc = "Credible band quantiles.", uk = :quantiles),
        ], :optimal_policy, [:z_wedge, :mode, :floor, :ridge, :ridge_weights, :draws, :baseline_draws, :quantiles], ["structural", "policy", "optimal-policy", "targeting-rule"])

    _sp_reg!("structural.policy.modesty", _handle_policy_modesty,
        "Run the Leeper-Zha (2003) modesty diagnostic (ModestyDiagnostic) against forecast-error SEs and Mahalanobis shock test.",
        ParamSpec[
            _sp_p(:handle, :handle; desc = "PolicyCounterfactual handle (2-handle form with --benchmark)."),
            _sp_p(:baseline, :handle; desc = "BaselinePath handle, IRF handle, or JSON baseline (3/4-handle form)."),
            _sp_p(:causal_effects, :handle; desc = "PolicyCausalEffects handle (3/4-handle form)."),
            _sp_p(:policy, :handle; desc = "Saved PolicyRule or PolicyLoss handle (3/4-handle form)."),
            _sp_p(:rule, :json; desc = "PolicyRule JSON specification (3/4-handle form)."),
            _sp_p(:loss, :json; desc = "PolicyLoss JSON specification (3/4-handle form)."),
            _sp_p(:benchmark, :handle_or_json; desc = "Benchmark handle (PolicyCausalEffects, Wold, DSGE, SSJ, VAR/BVAR/VECM, Economy) or SE matrix/vector."),
            _sp_p(:outcomes, :json; desc = "Optional outcome mapping when adapting an IRF baseline."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping when adapting an IRF baseline."),
            _sp_p(:shock, :string; desc = "Non-policy shock index/name when adapting an IRF baseline."),
            _sp_p(:negate, :bool; default = false, desc = "Negate shock sign when building baseline_path."),
            _sp_p(:threshold, :float; default = 2.0, desc = "Leeper-Zha modesty threshold in standard errors.", uk = :threshold),
            _sp_p(:shock_cov, :json; desc = "Optional (n_s x n_s) policy-shock covariance matrix.", uk = :shock_cov),
            _sp_p(:var_map, :json; desc = "Optional mapping aligning counterfactual variables to benchmark columns.", uk = :var_map),
            _sp_p(:mode, :symbol; default = :news, choices = _SP_CF_MODES, desc = "Expectation regime (news or surprise).", uk = :mode),
            _sp_p(:floor, :json; desc = "Optional ZLB/lower-bound floor.", uk = :floor),
            _sp_p(:ridge, :float; default = 0.0, desc = "Non-negative Tikhonov ridge penalty scalar.", uk = :ridge),
            _sp_p(:ridge_weights, :json; desc = "Optional ridge penalty scalar, vector, or symmetric PSD matrix.", uk = :ridge_weights),
            _sp_p(:rule_weights, :json; desc = "Optional equation/horizon weight vector or PSD matrix.", uk = :rule_weights),
        ], :test_modesty, [:threshold, :shock_cov, :var_map, :mode, :floor, :ridge, :ridge_weights, :rule_weights], ["structural", "policy", "modesty", "leeper-zha"])

    _sp_reg!("structural.policy.lucas-wedge", _handle_policy_lucas_wedge,
        "Decompose a policy-rule counterfactual into Sims-Zha :surprise and McKay-Wolf :news anticipation wedge (LucasWedgeDecomposition).",
        ParamSpec[
            _sp_p(:baseline, :handle; required = true, desc = "BaselinePath handle, IRF handle, or JSON baseline object."),
            _sp_p(:causal_effects, :handle; required = true, desc = "PolicyCausalEffects handle."),
            _sp_p(:rule, :json; desc = "PolicyRule JSON specification."),
            _sp_p(:policy_handle, :handle; desc = "Optional saved PolicyRule handle."),
            _sp_p(:outcomes, :json; desc = "Optional outcome mapping when adapting an IRF baseline."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping when adapting an IRF baseline."),
            _sp_p(:shock, :string; desc = "Non-policy shock index/name when adapting an IRF baseline."),
            _sp_p(:negate, :bool; default = false, desc = "Negate shock sign when building baseline_path."),
            _sp_p(:floor, :json; desc = "Optional ZLB/lower-bound floor.", uk = :floor),
            _sp_p(:method, :symbol; default = :auto, choices = _SP_CF_METHODS, desc = "Projection solver method.", uk = :method),
            _sp_p(:rule_weights, :json; desc = "Optional equation/horizon weight vector or PSD matrix.", uk = :rule_weights),
            _sp_p(:ridge, :float; default = 0.0, desc = "Non-negative Tikhonov ridge penalty scalar.", uk = :ridge),
            _sp_p(:ridge_weights, :json; desc = "Optional ridge penalty scalar, vector, or symmetric PSD matrix.", uk = :ridge_weights),
        ], :lucas_wedge_decomposition, [:floor, :method, :rule_weights, :ridge, :ridge_weights], ["structural", "policy", "lucas-wedge", "counterfactual"])

    _sp_reg!("structural.policy.spanning", _handle_policy_spanning,
        "Compare empirical vs square full-model counterfactuals to quantify causal-menu spanning (SpanningDiagnostic).",
        ParamSpec[
            _sp_p(:baseline, :handle; required = true, desc = "BaselinePath handle, IRF handle, or JSON baseline object."),
            _sp_p(:causal_effects_emp, :handle; required = true, desc = "Empirical PolicyCausalEffects handle."),
            _sp_p(:causal_effects_full, :handle; required = true, desc = "Square model-implied PolicyCausalEffects handle."),
            _sp_p(:rule, :json; desc = "PolicyRule JSON specification."),
            _sp_p(:loss, :json; desc = "PolicyLoss JSON specification."),
            _sp_p(:policy_handle, :handle; desc = "Optional saved PolicyRule or PolicyLoss handle."),
            _sp_p(:outcomes, :json; desc = "Optional outcome mapping when adapting an IRF baseline."),
            _sp_p(:instruments, :json; desc = "Optional instrument mapping when adapting an IRF baseline."),
            _sp_p(:shock, :string; desc = "Non-policy shock index/name when adapting an IRF baseline."),
            _sp_p(:negate, :bool; default = false, desc = "Negate shock sign when building baseline_path."),
            _sp_p(:draws, :symbol; default = :auto, choices = _SP_DRAWS_CHOICES, desc = "Uncertainty draw propagation mode.", uk = :draws),
            _sp_p(:tol, :float; default = 0.1, desc = "Spanning gap tolerance.", uk = :tol),
            _sp_p(:n_sim, :int; default = 200, desc = "Pairwise resampling draws when both containers have draws.", uk = :n_sim),
            _sp_p(:quantiles, :array_float; default = [0.16, 0.5, 0.84], desc = "Gap uncertainty band quantiles.", uk = :quantiles),
        ], :spanning_diagnostic, [:draws, :tol, :n_sim, :quantiles, :rng], ["structural", "policy", "spanning", "diagnostic"])

    return nothing
end
