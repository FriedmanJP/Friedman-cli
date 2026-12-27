# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SE_PREFILTERS = ["none", "demean", "first_diff", "hp", "hamilton", "bk"]
const _SE_ESTIMATORS = ["mle", "rwmh", "hmc", "nuts", "smc", "smc2", "dsge-var", "irf-matching", "smm", "analytical-gmm"]
const _SE_POST_ACTIONS = ["summary", "diagnostics", "table", "model-probs", "marginal-likelihood"]
const _SE_PRED_MODES = ["prior", "posterior", "check"]
const _SE_ID_ACTIONS = ["rank", "search-observables"]
const _SE_LIN_SOLVERS = ["gensys", "klein", "blanchard_kahn"]
const _SE_FILTERS = ["auto", "kalman", "inversion", "qkf", "ckf", "bootstrap", "tpf"]
const _SE_MUTATIONS = ["rwmh", "mala", "hmc"]
const _SE_DELAYED_ACC = ["false", "true", "pf", "kalman"]
const _SE_SCREEN_METHODS = ["pf", "kalman"]
const _SE_BLOCK_STRATEGIES = ["random", "partitioned"]
const _SE_ML_METHODS = ["auto", "stored", "bridge"]
const _SE_PARALLEL_MODES = ["auto", "threads", "distributed"]

function _se_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec
    return ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)
end

function _se_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing, fix_hint = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got, fix_hint = fix_hint))
end

function _se_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Union{Nothing,Symbol}, ukws::Vector{Symbol}, tags::Vector{String}; accepts::Bool = true, produces::Bool = true, plot::Bool = false)
    register_op!(OpSpec(id, handler; pillar = :structural, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = accepts, produces_handle = produces, supports_plot = plot, tags = tags))
    return nothing
end

function _se_json_dict(raw, field::String)::Dict{String,Any}
    raw === nothing && return Dict{String,Any}()
    raw isa AbstractDict || _se_err("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a JSON object.", field; expected = "JSON object")
    return Dict{String,Any}(string(k) => v for (k, v) in pairs(raw))
end

function _se_load_json_dict(spec_val, spec_file, ctx::ExecutionContext, field::String)::Dict{String,Any}
    if spec_file !== nothing && !isempty(strip(String(spec_file)))
        fpath = resolve_confined_path(String(spec_file), ctx)
        isfile(fpath) || _se_err("data/io-error", "JSON spec file not found: '$(spec_file)'.", field; exit_code = 3, got = String(spec_file))
        parsed = try
            _materialize_json(JSON3.read(read(fpath, String)))
        catch ex
            _se_err("usage/invalid-json", "Invalid JSON in '$(spec_file)': $(sprint(showerror, ex))", field)
        end
        return _se_json_dict(parsed, field)
    end
    return _se_json_dict(spec_val, field)
end

function _se_unwrap_typed(res, expected_type, label::String)
    if res isa expected_type
        return res
    elseif res isa AbstractDict
        for v in values(res)
            v isa expected_type && return v
        end
    end
    _se_err("spec/wrong-handle-type", "DSL source did not produce a $(label) (got $(nameof(typeof(res)))).", "dsl";
        exit_code = 4, expected = label, got = string(nameof(typeof(res))))
end

function _se_resolve_observation(ref, ts_data, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    if ref === nothing
        return Symbol[Symbol(v) for v in ts_data.varnames]
    elseif ref isa AbstractDict
        return build_observation_from_json(_se_json_dict(ref, "observe"))
    elseif ref isa AbstractVector
        parts = Symbol[Symbol(strip(string(p))) for p in ref if !isempty(strip(string(p)))]
        isempty(parts) && _se_err("usage/invalid-type", "Parameter '--observe' cannot be empty.", "observe")
        return parts
    end
    s = strip(String(ref))
    isempty(s) && return Symbol[Symbol(v) for v in ts_data.varnames]
    if startswith(s, "{")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch ex
            _se_err("usage/invalid-json", "Invalid JSON for '--observe': $(sprint(showerror, ex))", "observe")
        end
        return build_observation_from_json(_se_json_dict(parsed, "observe"))
    elseif endswith(lowercase(s), ".json")
        return build_observation_from_json(_se_load_json_dict(nothing, s, ctx, "observe"))
    elseif endswith(lowercase(s), ".jl")
        return _se_unwrap_typed(load_dsl_file(s; ctx = ctx), MEM.ObservationModel, "ObservationModel")
    elseif startswith(s, "\$") || endswith(lowercase(split(s, "#")[1]), ".jld2")
        obj = load_handle(s; ctx = ctx)
        obj isa MEM.ObservationModel && return obj
        _se_err("spec/wrong-handle-type", "Handle '--observe' must be an ObservationModel, got $(nameof(typeof(obj))).", "observe"; exit_code = 4, expected = "ObservationModel")
    end
    parts = Symbol[Symbol(strip(p)) for p in split(s, ",") if !isempty(strip(p))]
    isempty(parts) && _se_err("usage/invalid-type", "Parameter '--observe' cannot be empty.", "observe")
    return parts
end

function _se_resolve_priors(ref, ctx::ExecutionContext)
    ref === nothing && return nothing
    if ref isa AbstractDict
        return build_priors_from_json(_se_json_dict(ref, "priors"))
    end
    s = strip(String(ref))
    isempty(s) && return nothing
    if startswith(s, "{") || startswith(s, "[")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch ex
            _se_err("usage/invalid-json", "Invalid JSON for '--priors': $(sprint(showerror, ex))", "priors")
        end
        return build_priors_from_json(_se_json_dict(parsed, "priors"))
    elseif endswith(lowercase(s), ".json")
        return build_priors_from_json(_se_load_json_dict(nothing, s, ctx, "priors"))
    elseif endswith(lowercase(s), ".jl")
        return _se_unwrap_typed(load_dsl_file(s; ctx = ctx), MEM.AbstractPrior, "PriorSpec")
    end
    obj = load_handle(s; ctx = ctx)
    obj isa MEM.AbstractPrior && return obj
    _se_err("spec/wrong-handle-type", "Handle '--priors' must be a PriorSpec or JointPrior, got $(nameof(typeof(obj))).", "priors"; exit_code = 4, expected = "PriorSpec")
end

function _se_prior_dict(pr)
    pr isa AbstractDict && return pr
    if pr isa MEM.PriorSpec
        DT = Base.typesplit(eltype(pr.marginals), Nothing)
        d = Dict{Symbol,DT}()
        for (pn, m) in zip(pr.param_names, pr.marginals)
            m !== nothing && (d[pn] = m)
        end
        isempty(d) && _se_err("spec/invalid-priors", "PriorSpec has no marginal distributions.", "priors"; exit_code = 4)
        return d
    end
    _se_err("spec/wrong-handle-type", "Expected a PriorSpec handle, got $(nameof(typeof(pr))).", "priors"; exit_code = 4)
end

function _se_extract_me(params::Dict{Symbol,Any}, obs::MEM.ObservationModel)
    params[:measurement_error] !== nothing && return Float64[Float64(x) for x in params[:measurement_error]]
    obs.cov_mode === :auto && return :auto
    if obs.cov_mode === :diagonal && !isempty(obs.equations)
        sds = Float64[]
        for eq in obs.equations
            sd = eq.noise_sd
            if sd === nothing
                push!(sds, 0.0)
            elseif sd isa MEM.SymExpr && sd.kind === :const && sd.val isa Real
                push!(sds, Float64(sd.val))
            else
                return nothing
            end
        end
        return any(>(0.0), sds) ? sds : nothing
    end
    return nothing
end

function _se_bayes_solver(prob::MEM.EstimationProblem)
    slv = prob.solver
    if slv isa MEM.Perturbation
        return slv.order > 1 ? (:perturbation, (order = slv.order,)) : (slv.method, NamedTuple())
    elseif slv isa MEM.Projection
        return (:projection, (degree = slv.degree, max_iter = slv.max_iter, tol = slv.tol))
    elseif slv isa MEM.PFI
        return (:pfi, (degree = slv.degree, damping = slv.damping, max_iter = slv.max_iter, tol = slv.tol))
    elseif slv isa MEM.VFI
        return (:vfi, (max_iter = slv.max_iter, tol = slv.tol, howard_steps = slv.howard_steps))
    elseif slv isa MEM.SSJ
        return (:ssj, (T_horizon = slv.T_horizon, n_reduced = slv.n_reduced))
    end
    return (:gensys, NamedTuple())
end

function _se_run_estimate_dsge_bayes(prob::MEM.EstimationProblem, est, params::Dict{Symbol,Any}, ctx::ExecutionContext)
    prob.priors === nothing && _se_err("usage/missing-required", "Bayesian estimation with filter/mutation/blocking options requires --priors.", "priors")
    pr_dict = _se_prior_dict(prob.priors)
    if prob.priors isa MEM.PriorSpec && length(pr_dict) != length(prob.priors.param_names)
        _se_err("spec/unsupported-model", "Direct Bayesian filter/mutation/blocking options require univariate marginal priors for all estimated parameters.", "priors"; exit_code = 4)
    end
    da_raw = params[:delayed_acceptance]
    da_val = if da_raw === nothing
        est isa MEM.SMC2 ? est.delayed_acceptance : false
    else
        low = lowercase(strip(da_raw))
        low == "false" ? false : (low == "true" ? true : Symbol(low))
    end
    fblocks_raw = params[:fixed_blocks]
    fb_val = if fblocks_raw === nothing
        nothing
    elseif fblocks_raw isa AbstractVector
        try
            Vector{Int}[Int[Int(x) for x in blk] for blk in fblocks_raw]
        catch
            _se_err("usage/invalid-type", "Parameter '--fixed-blocks' must be a JSON array of 1-based integer arrays.", "fixed_blocks")
        end
    else
        _se_err("usage/invalid-type", "Parameter '--fixed-blocks' must be a JSON array of 1-based integer arrays.", "fixed_blocks")
    end
    slv_sym, slv_kw = _se_bayes_solver(prob)
    me_arg = _se_extract_me(params, prob.observation)
    theta0_dict = Dict{Symbol,Float64}(pn => Float64(prob.theta0[i]) for (i, pn) in enumerate(prob.param_names))
    kws = Pair{Symbol,Any}[
        :priors => pr_dict,
        :observables => Symbol[prob.observation.obs_names...],
        :filter => params[:filter],
        :mutation => params[:mutation],
        :delayed_acceptance => da_val,
        :solver => slv_sym,
        :solver_kwargs => slv_kw,
        :prefilter => :none,
        :rng => ctx.rng,
    ]
    params[:screen_method] !== nothing && push!(kws, :screen_method => params[:screen_method])
    params[:block_strategy] !== nothing && push!(kws, :block_strategy => params[:block_strategy])
    fb_val !== nothing && push!(kws, :fixed_blocks => fb_val)
    me_arg !== nothing && push!(kws, :measurement_error => me_arg)
    if est isa MEM.SMC
        append!(kws, Pair{Symbol,Any}[
            :method => :smc, :n_draws => est.n_smc, :n_mh_steps => est.n_mh_steps,
            :ess_target => est.ess_target, :n_blocks => est.n_blocks,
            :max_stages => est.max_stages, :min_dphi => est.min_dphi,
        ])
    elseif est isa MEM.SMC2
        append!(kws, Pair{Symbol,Any}[
            :method => :smc2, :n_draws => est.n_smc, :n_particles => est.n_particles,
            :n_mh_steps => est.n_mh_steps, :ess_target => est.ess_target,
            :n_blocks => est.n_blocks, :n_screen => est.n_screen,
            :max_stages => est.max_stages, :min_dphi => est.min_dphi,
        ])
    elseif est isa MEM.RWMH
        append!(kws, Pair{Symbol,Any}[
            :method => :rwmh, :n_draws => est.n_draws, :burnin => est.burnin,
            :n_chains => est.n_chains, :keep_burnin => est.keep_burnin,
            :proposal => est.proposal, :transform => est.transform,
        ])
    elseif est isa MEM.HMC
        append!(kws, Pair{Symbol,Any}[
            :method => :hmc, :n_draws => est.n_draws, :burnin => est.burnin,
            :n_chains => est.n_chains, :step_size => est.step_size,
            :n_leapfrog => est.n_leapfrog, :adapt_delta => est.adapt_delta,
            :mass_matrix => est.mass_matrix, :keep_burnin => est.keep_burnin,
        ])
    elseif est isa MEM.NUTS
        append!(kws, Pair{Symbol,Any}[
            :method => :nuts, :n_draws => est.n_draws, :burnin => est.burnin,
            :n_chains => est.n_chains, :step_size => est.step_size,
            :adapt_delta => est.adapt_delta, :max_tree_depth => est.max_tree_depth,
            :mass_matrix => est.mass_matrix, :keep_burnin => est.keep_burnin,
        ])
    else
        _se_err("usage/conflicting-options", "Options --filter, --mutation, --delayed-acceptance, --screen-method, --block-strategy, and --fixed-blocks require a Bayesian estimator (smc, smc2, rwmh, hmc, nuts).", "estimator")
    end
    return MEM.estimate_dsge_bayes(prob.model, Matrix{Float64}(prob.data'), theta0_dict; kws...)
end

function _se_load_model_bank(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    members = MEM.ModelBankMember[]
    if params[:members] !== nothing && !isempty(params[:members])
        for ref in params[:members]
            obj = load_handle(ref; ctx = ctx)
            if obj isa MEM.ModelBankMember
                push!(members, obj)
            elseif obj isa AbstractVector
                for el in obj
                    el isa MEM.ModelBankMember || _se_err("spec/wrong-handle-type", "Element in '$(ref)' is not a ModelBankMember.", "members"; exit_code = 4)
                    push!(members, el)
                end
            else
                _se_err("spec/wrong-handle-type", "Handle '$(ref)' is not a ModelBankMember.", "members"; exit_code = 4)
            end
        end
    elseif params[:handle] !== nothing
        obj = load_handle(params[:handle]; ctx = ctx)
        if obj isa AbstractVector
            for el in obj
                el isa MEM.ModelBankMember || _se_err("spec/wrong-handle-type", "Handle element is not a ModelBankMember.", "handle"; exit_code = 4)
                push!(members, el)
            end
        elseif obj isa MEM.ModelBankMember
            push!(members, obj)
        else
            _se_err("spec/wrong-handle-type", "Expected ModelBankMember vector handle, got $(nameof(typeof(obj))).", "handle"; exit_code = 4)
        end
    end
    isempty(members) && _se_err("usage/missing-required", "Specify --members or --handle containing ModelBankMember handles.", "members")
    return members
end

function _se_pp_table(pp_med::AbstractMatrix, pp_q::AbstractArray, q_vec::AbstractVector, vnames::Vector{String})
    n_per, n_obs = size(pp_med)
    t_col, v_col, med_col = Int[], String[], Float64[]
    q_cols = [Float64[] for _ in eachindex(q_vec)]
    for j in 1:n_obs, t in 1:n_per
        push!(t_col, t)
        push!(v_col, j <= length(vnames) ? vnames[j] : "obs_$(j)")
        push!(med_col, Float64(pp_med[t, j]))
        for iq in eachindex(q_vec)
            push!(q_cols[iq], Float64(pp_q[t, j, iq]))
        end
    end
    syms = Symbol[:period, :variable, :median]
    vecs = Any[t_col, v_col, med_col]
    for (iq, q) in enumerate(q_vec)
        push!(syms, Symbol("q", round(Int, 100 * Float64(q))))
        push!(vecs, q_cols[iq])
    end
    return NamedTuple{Tuple(syms)}(Tuple(vecs))
end

# --- Handlers ---

function _handle_structural_observe(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    has_dsl = params[:dsl] !== nothing && !isempty(strip(params[:dsl]))
    has_code = params[:code] !== nothing && !isempty(strip(params[:code]))
    has_spec = params[:spec] !== nothing
    has_file = params[:spec_file] !== nothing && !isempty(strip(params[:spec_file]))
    has_obs = params[:observables] !== nothing && !isempty(params[:observables])
    n_src = Int(has_dsl) + Int(has_code) + Int(has_spec) + Int(has_file) + Int(has_obs)
    n_src == 0 && _se_err("usage/missing-required", "Specify one of --dsl, --code, --spec, --spec-file, or --observables.", "observables")
    n_src > 1 && _se_err("usage/conflicting-options", "Specify only one input source for structural.observe.", "spec")
    if has_dsl
        return _se_unwrap_typed(load_dsl_file(params[:dsl]; ctx = ctx), MEM.ObservationModel, "ObservationModel")
    elseif has_code
        return _se_unwrap_typed(eval_dsl_string(params[:code]; filename = "observe.jl"), MEM.ObservationModel, "ObservationModel")
    elseif has_obs
        obs_syms = Symbol[Symbol(strip(s)) for s in params[:observables]]
        return MEM.ObservationModel(obs_syms; measurement_error = params[:measurement_error],
            prefilter = params[:prefilter], hp_lambda = params[:hp_lambda])
    end
    return build_observation_from_json(_se_load_json_dict(params[:spec], params[:spec_file], ctx, "spec"))
end

function _handle_structural_priors(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    has_dsl = params[:dsl] !== nothing && !isempty(strip(params[:dsl]))
    has_code = params[:code] !== nothing && !isempty(strip(params[:code]))
    has_spec = params[:spec] !== nothing
    has_file = params[:spec_file] !== nothing && !isempty(strip(params[:spec_file]))
    n_src = Int(has_dsl) + Int(has_code) + Int(has_spec) + Int(has_file)
    n_src == 0 && _se_err("usage/missing-required", "Specify one of --dsl, --code, --spec, or --spec-file for structural.priors.", "spec")
    n_src > 1 && _se_err("usage/conflicting-options", "Specify only one input source for structural.priors.", "spec")
    if has_dsl
        return _se_unwrap_typed(load_dsl_file(params[:dsl]; ctx = ctx), MEM.AbstractPrior, "PriorSpec")
    elseif has_code
        return _se_unwrap_typed(eval_dsl_string(params[:code]; filename = "priors.jl"), MEM.AbstractPrior, "PriorSpec")
    end
    return build_priors_from_json(_se_load_json_dict(params[:spec], params[:spec_file], ctx, "spec"))
end

function _se_extract_checkpoint_theta(ckpt)::Dict{Symbol,Float64}
    if ckpt isa MEM.BayesianDSGE
        n_p = size(ckpt.theta_draws, 2)
        return Dict{Symbol,Float64}(ckpt.param_names[j] => Float64(mean(@view(ckpt.theta_draws[:, j]))) for j in 1:n_p)
    elseif hasproperty(ckpt, :theta) && hasproperty(ckpt, :param_names)
        th, pns = getproperty(ckpt, :theta), getproperty(ckpt, :param_names)
        if th isa AbstractVector && pns isa AbstractVector && length(th) == length(pns)
            return Dict{Symbol,Float64}(Symbol(pns[j]) => Float64(th[j]) for j in eachindex(pns))
        end
    elseif ckpt isa MEM.EstimationProblem
        return Dict{Symbol,Float64}(ckpt.param_names[j] => Float64(ckpt.theta0[j]) for j in eachindex(ckpt.param_names))
    end
    _se_err("spec/wrong-handle-type",
        "Checkpoint '--resume-from' must be a BayesianDSGE, DSGEEstimation, or EstimationProblem handle, got $(nameof(typeof(ckpt))).",
        "resume_from"; exit_code = 4, expected = "BayesianDSGE, DSGEEstimation, or EstimationProblem")
end

function _se_apply_scout_budget!(opts::Dict{String,Any}, est_name::String)::String
    key = lowercase(replace(strip(est_name), "-" => "_"))
    if key in ("rwmh", "mh", "hmc", "nuts")
        nd = clamp(Int(get(opts, "n_draws", 40)), 6, 40)
        bi = clamp(Int(get(opts, "burnin", 10)), 0, min(10, nd - 2))
        opts["n_draws"] = nd; opts["burnin"] = bi; opts["n_chains"] = 1
        return "n_draws=2000, burnin=500, n_chains=2"
    elseif key == "smc"
        opts["n_smc"] = clamp(Int(get(opts, "n_smc", 40)), 8, 40)
        opts["max_stages"] = clamp(Int(get(opts, "max_stages", 8)), 1, 8)
        return "n_smc=500, n_mh_steps=2, ess_target=0.5"
    elseif key == "smc2"
        opts["n_smc"] = clamp(Int(get(opts, "n_smc", 32)), 8, 32)
        opts["n_particles"] = clamp(Int(get(opts, "n_particles", 64)), 8, 64)
        opts["max_stages"] = clamp(Int(get(opts, "max_stages", 6)), 1, 6)
        return "n_smc=200, n_particles=200, delayed_acceptance=true"
    elseif key in ("dsge_var", "dsgevar")
        nd = clamp(Int(get(opts, "n_draws", 40)), 6, 40)
        bi = clamp(Int(get(opts, "burnin", 10)), 0, min(10, nd - 2))
        opts["n_draws"] = nd; opts["burnin"] = bi
        opts["n_particles"] = clamp(Int(get(opts, "n_particles", 40)), 8, 40)
        return "n_draws=1000, burnin=250, n_particles=200"
    elseif key == "smm"
        opts["max_iter"] = clamp(Int(get(opts, "max_iter", 20)), 1, 20)
        opts["n_sim"] = clamp(Int(get(opts, "n_sim", 2)), 1, 2)
        opts["T_sim"] = clamp(Int(get(opts, "T_sim", 100)), 20, 100)
        return "max_iter=500, n_sim=5, T_sim=500"
    end
    opts["max_iter"] = clamp(Int(get(opts, "max_iter", 25)), 1, 25)
    return "max_iter=500, f_reltol=1e-8"
end

function _se_extract_scout_loglik(res, prob::MEM.EstimationProblem)::Float64
    if res isa MEM.BayesianDSGE
        isfinite(res.log_marginal_likelihood) && return Float64(res.log_marginal_likelihood)
        !isempty(res.log_posterior) && return Float64(maximum(res.log_posterior))
    end
    for prop in (:loglik, :log_likelihood, :log_marginal_likelihood)
        v = _safe_getprop(res, prop, nothing)
        (v isa Real && !(v isa Bool) && isfinite(Float64(v))) && return Float64(v)
    end
    return try
        pl = MEM.PartitionedLikelihood(prob)
        Float64(MEM.kalman_loglik_gradient(pl, Float64.(prob.theta0))[1])
    catch
        NaN
    end
end

function _handle_structural_estimate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    par_info = resolve_parallel_mode(params[:parallel], params[:dist_workers], ctx)
    resume_theta = if params[:resume_from] !== nothing && !isempty(strip(String(params[:resume_from])))
        rf = strip(String(params[:resume_from]))
        startswith(rf, "\$") || resolve_confined_path(split(rf, "#")[1], ctx)
        _se_extract_checkpoint_theta(load_handle(rf; ctx = ctx))
    else
        nothing
    end
    econ_obj = load_handle(params[:economy]; ctx = ctx)
    est_opts_pre = _se_json_dict(params[:estimator_opts], "estimator_opts")
    _se_should_use_estimate_ri(econ_obj, params, est_opts_pre) && return _se_run_estimate_ri(econ_obj, params, est_opts_pre, ctx)
    mom_arg = _resolve_estimation_moments(params[:moments], ctx)
    mvcov_arg = _resolve_estimation_moments(params[:moments_vcov], ctx; matrix_only = true, field = "moments_vcov")
    prob = if econ_obj isa MEM.EstimationProblem
        if resume_theta !== nothing || mom_arg !== nothing || mvcov_arg !== nothing
            T_p = eltype(econ_obj.theta0)
            new_th0 = resume_theta === nothing ? econ_obj.theta0 : T_p[let cand = get(resume_theta, pn, Float64(econ_obj.theta0[i]))
                T_p(isfinite(cand) ? cand : Float64(econ_obj.theta0[i]))
            end for (i, pn) in enumerate(econ_obj.param_names)]
            eff_mvcov = if mvcov_arg === nothing
                econ_obj.moments_vcov
            else
                (size(mvcov_arg, 1) == size(mvcov_arg, 2) && size(mvcov_arg, 1) >= 1 && all(isfinite, mvcov_arg)) ||
                    _se_err("usage/invalid-type", "Parameter '--moments-vcov' must be a finite square matrix.", "moments_vcov")
                Matrix{T_p}(0.5 .* (mvcov_arg .+ mvcov_arg'))
            end
            typeof(econ_obj)(
                econ_obj.model, econ_obj.observation, econ_obj.data, econ_obj.raw_data,
                econ_obj.dates, econ_obj.priors, mom_arg === nothing ? econ_obj.moments : mom_arg, econ_obj.prefilter,
                econ_obj.solver, new_th0, econ_obj.param_names, econ_obj.partition,
                econ_obj.ri_param_builder, econ_obj.ri_estimate_param, eff_mvcov,
            )
        else
            econ_obj
        end
    else
        params[:data] === nothing && _se_err("usage/missing-required", "Parameter '--data' is required unless --economy is an EstimationProblem.", "data")
        ts_data = load_timeseries_input(params[:data]; ctx = ctx, cols = params[:cols])
        obs_arg = _se_resolve_observation(params[:observe], ts_data, params, ctx)
        pr_arg = _se_resolve_priors(params[:priors], ctx)
        slv_arg = if params[:solver] !== nothing && !isempty(strip(params[:solver]))
            build_solver(strip(params[:solver]), _se_json_dict(params[:solver_opts], "solver_opts"))
        else
            nothing
        end
        th0 = if params[:theta0] === nothing
            resume_theta
        elseif params[:theta0] isa AbstractDict
            Dict{Symbol,Float64}(Symbol(k) => Float64(v) for (k, v) in pairs(params[:theta0]))
        elseif params[:theta0] isa AbstractVector
            Float64[Float64(x) for x in params[:theta0]]
        else
            _se_err("usage/invalid-type", "Parameter '--theta0' must be a JSON object or numeric array.", "theta0")
        end
        pnames = params[:param_names] === nothing ? nothing : Symbol[Symbol(strip(s)) for s in params[:param_names]]
        MEM.EstimationProblem(
            econ_obj, obs_arg, ts_data;
            priors = pr_arg, moments = mom_arg, moments_vcov = mvcov_arg,
            solver = slv_arg, theta0 = th0, param_names = pnames,
            prefilter = params[:prefilter], hp_lambda = params[:hp_lambda],
            measurement_error = params[:measurement_error],
        )
    end
    params[:problem_only] && return prob
    est_opts = _se_json_dict(params[:estimator_opts], "estimator_opts")
    is_scout = params[:scout] === true
    rec_str = is_scout ? _se_apply_scout_budget!(est_opts, string(params[:estimator])) : ""
    est = build_estimator(string(params[:estimator]), est_opts)
    use_bayes_direct = (params[:filter] !== :auto) || (params[:mutation] !== :rwmh) ||
                       (params[:delayed_acceptance] !== nothing) || (params[:screen_method] !== nothing) ||
                       (params[:block_strategy] !== nothing) || (params[:fixed_blocks] !== nothing)
    ctx.progress_cb !== nothing && try ctx.progress_cb(0, 1, is_scout ? "scout started" : "estimation started") catch; end
    t0 = time_ns()
    dist_ok = par_info.mode === :distributed && !use_bayes_direct &&
              (est isa Union{MEM.RWMH,MEM.HMC,MEM.NUTS,MEM.SMC,MEM.SMC2})
    res = if dist_ok
        with_distributed_burst(par_info.workers, ctx) do pids
            MEM.estimate(prob, est; rng = ctx.rng, parallel = :distributed, workers = pids)
        end
    elseif use_bayes_direct
        _se_run_estimate_dsge_bayes(prob, est, params, ctx)
    else
        MEM.estimate(prob, est; rng = ctx.rng)
    end
    dt_ms = Float64(time_ns() - t0) / 1.0e6
    arts = ArtifactPayload[]
    ckpt_to = params[:checkpoint_to]
    if ckpt_to !== nothing && !isempty(strip(String(ckpt_to)))
        push!(arts, save_handle(res, strip(String(ckpt_to)); ctx = ctx))
    end
    if is_scout
        ll = _se_extract_scout_loglik(res, prob)
        ctx.progress_cb !== nothing && try ctx.progress_cb(1, 1, "scout complete") catch; end
        tbl = (
            scout = Bool[true], estimator = String[string(params[:estimator])],
            n_params = Int[length(prob.param_names)], n_obs = Int[size(prob.data, 1)],
            n_periods = Int[size(prob.data, 2)], loglik = Float64[ll],
            finite_loglik = Bool[isfinite(ll)], elapsed_ms = Float64[dt_ms],
            recommended_params = String[rec_str],
        )
        return isempty(arts) ? tbl : HandlerResult(tbl; artifacts = arts)
    end
    ctx.progress_cb !== nothing && try ctx.progress_cb(1, 1, "estimation complete") catch; end
    return isempty(arts) ? res : HandlerResult(res; artifacts = arts)
end

function _handle_structural_posterior_summary(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    act = params[:action]
    if act === Symbol("model-probs")
        members = _se_load_model_bank(params, ctx)
        pw = params[:prior_weights]
        probs = pw === nothing ? MEM.posterior_model_probs(members) : MEM.posterior_model_probs(members; prior = pw)
        prior_vec = pw === nothing ? fill(1.0 / length(members), length(members)) : Float64[Float64(x) / sum(pw) for x in pw]
        return (
            model = String[m.name for m in members],
            log_marglik = Float64[Float64(m.log_marglik) for m in members],
            prior_prob = prior_vec,
            posterior_prob = Float64[Float64(p) for p in probs],
        )
    end
    params[:handle] === nothing && _se_err("usage/missing-required", "Action '$(act)' requires a BayesianDSGE --handle.", "handle")
    post = load_handle(params[:handle]; ctx = ctx)
    post isa MEM.BayesianDSGE || _se_err("spec/wrong-handle-type", "Action '$(act)' requires a BayesianDSGE handle, got $(nameof(typeof(post))).", "handle"; exit_code = 4, expected = "BayesianDSGE")
    if act === :diagnostics
        return MEM.mcmc_diagnostics(post)
    elseif act === :table
        return MEM.prior_posterior_table(post; conf_level = params[:conf_level], min_ess = params[:min_ess])
    elseif act === Symbol("marginal-likelihood")
        eff_ml = (params[:ml_method] === nothing || params[:ml_method] === :auto) ? :stored : params[:ml_method]
        if post.method === :smc2 && params[:ml_method] === nothing
            eff_ml = :stored
        end
        lml = eff_ml === :bridge ?
            MEM.marginal_likelihood(post; method = :bridge, rng = ctx.rng) :
            MEM.marginal_likelihood(post; method = :stored)
        return (
            method = String[string(post.method)],
            ml_method = String[string(eff_ml)],
            log_marginal_likelihood = Float64[Float64(lml)],
        )
    end
    ps = MEM.posterior_summary(post; conf_level = params[:conf_level], min_ess = params[:min_ess])
    pnames = post.param_names
    has_ess = !isempty(pnames) && haskey(ps[pnames[1]], :ess_bulk)
    if has_ess
        return (
            param = String[string(p) for p in pnames],
            mean = Float64[Float64(ps[p][:mean]) for p in pnames],
            median = Float64[Float64(ps[p][:median]) for p in pnames],
            std = Float64[Float64(ps[p][:std]) for p in pnames],
            ci_lower = Float64[Float64(ps[p][:ci_lower]) for p in pnames],
            ci_upper = Float64[Float64(ps[p][:ci_upper]) for p in pnames],
            ess_bulk = Float64[Float64(ps[p][:ess_bulk]) for p in pnames],
            low_ess = Bool[ps[p][:low_ess] == 1 for p in pnames],
        )
    end
    return (
        param = String[string(p) for p in pnames],
        mean = Float64[Float64(ps[p][:mean]) for p in pnames],
        median = Float64[Float64(ps[p][:median]) for p in pnames],
        std = Float64[Float64(ps[p][:std]) for p in pnames],
        ci_lower = Float64[Float64(ps[p][:ci_lower]) for p in pnames],
        ci_upper = Float64[Float64(ps[p][:ci_upper]) for p in pnames],
    )
end

function _handle_structural_predictive(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    mode = params[:mode]
    if mode === :prior
        pr_obj = _se_resolve_priors(params[:priors], ctx)
        pr_obj === nothing && _se_err("usage/missing-required", "Mode 'prior' requires --priors (PriorSpec handle or JSON).", "priors")
        pr_dict = _se_prior_dict(pr_obj)
        obs_syms = params[:observables] === nothing ? Symbol[] : Symbol[Symbol(strip(s)) for s in params[:observables]]
        return MEM.prior_predictive(obj, pr_dict; n_draws = params[:n_draws], n_periods = max(params[:periods], 1),
            observables = obs_syms, solver = params[:solver], rng = ctx.rng)
    end
    obj isa MEM.BayesianDSGE || _se_err("spec/wrong-handle-type", "Mode '$(mode)' requires a BayesianDSGE handle, got $(nameof(typeof(obj))).", "handle"; exit_code = 4, expected = "BayesianDSGE")
    if mode === :check
        data_mat = if params[:data] !== nothing && !isempty(strip(params[:data]))
            cols_req = params[:cols]
            if cols_req !== nothing && !isempty(cols_req)
                M, _ = load_matrix_input(params[:data]; ctx = ctx, cols = cols_req)
                M
            else
                M, vnames = load_matrix_input(params[:data]; ctx = ctx)
                if !isempty(obj.observables)
                    obs_names = String[string(s) for s in obj.observables]
                    idxs = Int[]
                    missing_obs = String[]
                    for os in obs_names
                        pos = findfirst(==(os), vnames)
                        if pos === nothing
                            push!(missing_obs, os)
                        else
                            push!(idxs, pos)
                        end
                    end
                    if isempty(missing_obs)
                        M = Matrix{Float64}(M[:, idxs])
                    else
                        is_auto = (vnames == String["x$(j)" for j in eachindex(vnames)] ||
                                   vnames == String["col_$(j)" for j in eachindex(vnames)] ||
                                   vnames == String["c$(j)" for j in eachindex(vnames)]) &&
                                  size(M, 2) == length(obs_names)
                        is_auto || _se_err("data/missing-column",
                            "Dataset is missing model observables: $(join(missing_obs, ", ")). Available columns: $(join(vnames, ", ")).",
                            "cols"; exit_code = 3, expected = join(obs_names, ", "), got = join(vnames, ", "))
                    end
                end
                M
            end
        else
            nothing
        end
        return MEM.posterior_predictive_check(obj; data = data_mat, n_draws = params[:n_draws], rng = ctx.rng)
    end
    # mode == :posterior
    q_vec = Float64[Float64(q) for q in params[:quantiles]]
    if obj.state_space !== nothing
        pp = MEM.posterior_predictive(obj; n_draws = params[:n_draws], h = max(params[:periods], 0), quantiles = q_vec, rng = ctx.rng)
        return _se_pp_table(pp.point_estimate, pp.quantiles, q_vec, String[string(v) for v in pp.variables])
    end
    arr = MEM.posterior_predictive(obj, params[:n_draws]; n_periods = max(params[:periods], 1), rng = ctx.rng)
    _, n_per, n_v = size(arr)
    med = Matrix{Float64}(undef, n_per, n_v)
    q_arr = Array{Float64,3}(undef, n_per, n_v, length(q_vec))
    for j in 1:n_v, t in 1:n_per
        v = filter(isfinite, @view(arr[:, t, j]))
        med[t, j] = isempty(v) ? NaN : Float64(median(v))
        for (iq, q) in enumerate(q_vec)
            q_arr[t, j, iq] = isempty(v) ? NaN : Float64(quantile(v, q))
        end
    end
    vnames = !isempty(obj.observables) ? String[string(s) for s in obj.observables] : String["v$(j)" for j in 1:n_v]
    return _se_pp_table(med, q_arr, q_vec, vnames)
end

function _handle_structural_identification(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    if params[:action] === Symbol("search-observables")
        kws = Pair{Symbol,Any}[:max_combinations => params[:max_combinations]]
        params[:candidates] !== nothing && !isempty(params[:candidates]) && push!(kws, :candidates => Symbol[Symbol(strip(s)) for s in params[:candidates]])
        params[:must_include] !== nothing && !isempty(params[:must_include]) && push!(kws, :must_include => Symbol[Symbol(strip(s)) for s in params[:must_include]])
        return params[:k_obs] === nothing ?
            MEM.search_invertible_observables(obj; kws...) :
            MEM.search_invertible_observables(obj, params[:k_obs]; kws...)
    end
    if obj isa MEM.EstimationProblem
        return params[:theta] === nothing ?
            MEM.identification_diagnostics(obj; n_lags = params[:n_lags], tol_rel = params[:tol_rel]) :
            MEM.identification_diagnostics(obj; theta = params[:theta], n_lags = params[:n_lags], tol_rel = params[:tol_rel])
    end
    econ_ref = obj isa MEM.Economy ? obj : (obj isa MEM.EconomySteadyState ? obj.economy : nothing)
    econ_ref === nothing && _se_err("spec/wrong-handle-type", "Action 'rank' requires Economy, EconomySteadyState, or EstimationProblem, got $(nameof(typeof(obj))).", "handle"; exit_code = 4)
    pnames = if params[:param_names] !== nothing && !isempty(params[:param_names])
        Symbol[Symbol(strip(s)) for s in params[:param_names]]
    else
        collect_free_economy_param_names(econ_ref)
    end
    isempty(pnames) && _se_err("usage/missing-required", "Specify --param-names for identification_diagnostics.", "param_names")
    obs_syms = params[:observables] === nothing ? Symbol[] : Symbol[Symbol(strip(s)) for s in params[:observables]]
    return MEM.identification_diagnostics(obj, pnames; theta = params[:theta], observables = obs_syms,
        n_lags = params[:n_lags], tol_rel = params[:tol_rel], solver = params[:solver])
end

# --- Registration ---

function register_structural_empirical_ops!()::Nothing
    _se_reg!("structural.observe", _handle_structural_observe,
        "Build a declarative ObservationModel from @observe .jl DSL, JSON specification, or observable variable list.",
        ParamSpec[
            _se_p(:dsl, :path; desc = "Path to a .jl @observe DSL file."),
            _se_p(:code, :string; desc = "Inline .jl @observe DSL code string."),
            _se_p(:spec, :json; desc = "Inline declarative JSON observation specification."),
            _se_p(:spec_file, :path; desc = "Path to a JSON observation specification file."),
            _se_p(:observables, :array_string; desc = "Shorthand list of observed endogenous variable names."),
            _se_p(:measurement_error, :array_float; desc = "Optional diagonal measurement-error standard deviations."),
            _se_p(:prefilter, :symbol; default = :none, choices = _SE_PREFILTERS, desc = "Data prefilter applied on binding."),
            _se_p(:hp_lambda, :float; default = 1600.0, desc = "HP filter smoothing parameter when --prefilter hp."),
        ], nothing, Symbol[], ["structural", "observe", "measurement"]; accepts = false)

    _se_reg!("structural.priors", _handle_structural_priors,
        "Build a structural PriorSpec or JointPrior from @priors .jl DSL or declarative JSON.",
        ParamSpec[
            _se_p(:dsl, :path; desc = "Path to a .jl @priors DSL file."),
            _se_p(:code, :string; desc = "Inline .jl @priors DSL code string."),
            _se_p(:spec, :json; desc = "Inline declarative JSON prior specification."),
            _se_p(:spec_file, :path; desc = "Path to a JSON prior specification file."),
        ], nothing, Symbol[], ["structural", "priors", "bayesian"]; accepts = false)

    _se_reg!("structural.estimate", _handle_structural_estimate,
        "Estimate a structural Economy via MLE, RWMH, HMC, NUTS, SMC, SMC2, DSGE-VAR, IRF-matching, SMM, or analytical GMM.",
        ParamSpec[
            _se_p(:economy, :handle; required = true, desc = "Economy (including @information Shannon RI economies), EstimationProblem, or RationalInattentionProblem handle."),
            _se_p(:data, :handle; desc = "Observed time-series data (.csv, .tsv, .json, .jld2, :example, or \$node)."),
            _se_p(:cols, :array_string; desc = "Optional ordered subset of data columns."),
            _se_p(:observe, :handle_or_json; desc = "ObservationModel handle, JSON spec, .jl file, or comma-separated variable names."),
            _se_p(:priors, :handle_or_json; desc = "PriorSpec/JointPrior handle, JSON spec, or .jl file."),
            _se_p(:moments, :handle_or_json; desc = "Optional empirical target moments (ImpulseResponse/LPImpulseResponse/BayesianImpulseResponse handle or JSON array) for irf-matching, smm, or analytical-gmm."),
            _se_p(:moments_vcov, :handle_or_json; desc = "Optional empirical covariance matrix (Matrix handle, CSV/TSV, or 2D JSON array) of target moments."),
            _se_p(:estimator, :symbol; default = :mle, choices = _SE_ESTIMATORS, desc = "Structural estimator family."),
            _se_p(:estimator_opts, :json; desc = "Optional JSON object of estimator constructor options."),
            _se_p(:filter, :symbol; default = :auto, choices = _SE_FILTERS, desc = "Likelihood filter for Bayesian DSGE estimation."),
            _se_p(:mutation, :symbol; default = :rwmh, choices = _SE_MUTATIONS, desc = "SMC mutation kernel (rwmh, mala, hmc)."),
            _se_p(:delayed_acceptance, :string; choices = _SE_DELAYED_ACC, desc = "Delayed-acceptance screening mode for SMC2 (false, true, pf, kalman)."),
            _se_p(:screen_method, :symbol; choices = _SE_SCREEN_METHODS, desc = "Delayed-acceptance screening likelihood (pf or kalman)."),
            _se_p(:block_strategy, :symbol; choices = _SE_BLOCK_STRATEGIES, desc = "SMC parameter blocking strategy (random or partitioned)."),
            _se_p(:fixed_blocks, :json; desc = "Optional JSON array of 1-based parameter-index blocks for fixed SMC blocking."),
            _se_p(:solver, :string; desc = "Optional structural solver name forwarded to EstimationProblem."),
            _se_p(:solver_opts, :json; desc = "Optional JSON object of solver constructor options."),
            _se_p(:param_names, :array_string; desc = "Optional list of estimated parameter names."),
            _se_p(:theta0, :json; desc = "Optional JSON object or array of initial parameter values."),
            _se_p(:prefilter, :symbol; choices = _SE_PREFILTERS, desc = "Optional prefilter override."),
            _se_p(:hp_lambda, :float; default = 1600.0, desc = "HP filter smoothing parameter."),
            _se_p(:measurement_error, :array_float; desc = "Optional diagonal measurement-error SDs."),
            _se_p(:problem_only, :bool; default = false, desc = "Return the EstimationProblem handle without running estimation."),
            _se_p(:scout, :bool; default = false, desc = "Run a fast pilot budget estimation and return compact diagnostic summary."),
            _se_p(:checkpoint_to, :path; desc = "Optional .jld2 path to atomically persist estimation checkpoint results."),
            _se_p(:resume_from, :path; desc = "Optional .jld2 checkpoint path to warm-start theta0 from prior estimation."),
            _se_p(:parallel, :symbol; default = :auto, choices = _SE_PARALLEL_MODES, desc = "Parallel execution backend (auto, threads, distributed)."),
            _se_p(:dist_workers, :int; default = 0, desc = "Distributed worker count when --parallel distributed (0 = auto)."),
        ], :estimate, [:rng], ["structural", "estimate", "bayesian", "mle", "hmc", "nuts", "smc"]; plot = true)

    _se_reg!("structural.posterior-summary", _handle_structural_posterior_summary,
        "Inspect Bayesian DSGE posterior summaries, MCMC diagnostics, prior-posterior tables, marginal likelihoods, or model probabilities.",
        ParamSpec[
            _se_p(:action, :symbol; default = :summary, choices = _SE_POST_ACTIONS, desc = "Posterior diagnostic action."),
            _se_p(:handle, :handle; desc = "BayesianDSGE handle (or ModelBankMember vector handle for model-probs)."),
            _se_p(:members, :array_string; desc = "ModelBankMember handle references for model-probs."),
            _se_p(:prior_weights, :array_float; desc = "Optional nonnegative prior model weights for model-probs."),
            _se_p(:ml_method, :symbol; choices = _SE_ML_METHODS, desc = "Marginal likelihood estimator (auto, stored, bridge; defaults to stored for smc2)."),
            _se_p(:conf_level, :float; default = 0.68, desc = "Credible interval level in (0, 1).", uk = :conf_level),
            _se_p(:min_ess, :float; default = 400.0, desc = "Minimum bulk ESS warning threshold.", uk = :min_ess),
        ], :posterior_summary, [:conf_level, :min_ess], ["structural", "posterior", "mcmc", "diagnostics"]; produces = false, plot = true)

    _se_reg!("structural.predictive", _handle_structural_predictive,
        "Run prior predictive simulation, posterior predictive path fans, or Gelman-Meng-Stern posterior predictive checks.",
        ParamSpec[
            _se_p(:handle, :handle; required = true, desc = "Economy (mode=prior) or BayesianDSGE (mode=posterior/check) handle."),
            _se_p(:mode, :symbol; default = :check, choices = _SE_PRED_MODES, desc = "Predictive mode (prior, posterior, check)."),
            _se_p(:priors, :handle_or_json; desc = "PriorSpec handle or JSON prior specification (required for mode=prior)."),
            _se_p(:data, :handle; desc = "Optional observed data override for mode=check."),
            _se_p(:cols, :array_string; desc = "Optional ordered subset of data columns for mode=check."),
            _se_p(:n_draws, :int; default = 100, desc = "Number of predictive draws.", uk = :n_draws),
            _se_p(:periods, :int; default = 100, desc = "Simulation length (prior) or horizon h (posterior; 0 = in-sample)."),
            _se_p(:observables, :array_string; desc = "Optional observable variable names for prior predictive."),
            _se_p(:quantiles, :array_float; default = [0.16, 0.5, 0.84], desc = "Predictive fan quantiles for mode=posterior."),
            _se_p(:solver, :symbol; default = :gensys, choices = _SE_LIN_SOLVERS, desc = "Linear solver for prior predictive."),
        ], :posterior_predictive_check, [:n_draws, :rng], ["structural", "predictive", "bayesian"]; produces = false, plot = true)

    _se_reg!("structural.identification", _handle_structural_identification,
        "Run Iskrev (2010) local-identification rank diagnostics or search for invertible observable subsets.",
        ParamSpec[
            _se_p(:handle, :handle; required = true, desc = "Economy, EconomySteadyState, EstimationProblem, or solved DSGE/ABCD handle."),
            _se_p(:action, :symbol; default = :rank, choices = _SE_ID_ACTIONS, desc = "Identification action (rank or search-observables)."),
            _se_p(:param_names, :array_string; desc = "Parameters to test in Iskrev rank check (defaults to free economy parameters)."),
            _se_p(:theta, :array_float; desc = "Optional evaluation point vector."),
            _se_p(:observables, :array_string; desc = "Observed variable names for rank check.", uk = :observables),
            _se_p(:n_lags, :int; default = 2, desc = "Autocovariance lags in Iskrev moment vector.", uk = :n_lags),
            _se_p(:tol_rel, :float; default = 1e-8, desc = "Relative singular-value rank tolerance.", uk = :tol_rel),
            _se_p(:solver, :symbol; default = :gensys, choices = _SE_LIN_SOLVERS, desc = "Linear solver for Iskrev check.", uk = :solver),
            _se_p(:k_obs, :int; desc = "Target observable count k for search-observables."),
            _se_p(:candidates, :array_string; desc = "Candidate observable names for search-observables."),
            _se_p(:must_include, :array_string; desc = "Required observable names for search-observables."),
            _se_p(:max_combinations, :int; default = 500, desc = "Maximum observable subsets to search."),
        ], :identification_diagnostics, [:n_lags, :observables, :tol_rel, :solver], ["structural", "identification", "iskrev", "abcd"]; produces = false, plot = true)

    return nothing
end
