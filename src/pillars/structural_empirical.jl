# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SE_PREFILTERS = ["none", "demean", "first_diff", "hp", "hamilton", "bk"]
const _SE_ESTIMATORS = ["mle", "rwmh", "smc", "smc2", "dsge-var", "irf-matching", "smm", "analytical-gmm"]
const _SE_POST_ACTIONS = ["summary", "diagnostics", "table", "model-probs"]
const _SE_PRED_MODES = ["prior", "posterior", "check"]
const _SE_ID_ACTIONS = ["rank", "search-observables"]
const _SE_LIN_SOLVERS = ["gensys", "klein", "blanchard_kahn"]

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
    if ref === nothing || isempty(strip(String(ref)))
        return Symbol[Symbol(v) for v in ts_data.varnames]
    end
    s = strip(String(ref))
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
        isempty(d) && _se_err("spec/invalid-priors", "PriorSpec has no marginal distributions for prior_predictive.", "priors"; exit_code = 4)
        return d
    end
    _se_err("spec/wrong-handle-type", "Expected a PriorSpec handle for prior_predictive, got $(nameof(typeof(pr))).", "priors"; exit_code = 4)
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

function _handle_structural_estimate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    econ_obj = load_handle(params[:economy]; ctx = ctx)
    prob = if econ_obj isa MEM.EstimationProblem
        econ_obj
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
            nothing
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
            priors = pr_arg, solver = slv_arg, theta0 = th0, param_names = pnames,
            prefilter = params[:prefilter], hp_lambda = params[:hp_lambda],
            measurement_error = params[:measurement_error],
        )
    end
    params[:problem_only] && return prob
    est_opts = _se_json_dict(params[:estimator_opts], "estimator_opts")
    est = build_estimator(string(params[:estimator]), est_opts)
    return MEM.estimate(prob, est; rng = ctx.rng)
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
            M, _ = load_matrix_input(params[:data]; ctx = ctx)
            M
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
        return MEM.identification_diagnostics(obj; theta = params[:theta], n_lags = params[:n_lags], tol_rel = params[:tol_rel])
    end
    econ_ref = obj isa MEM.Economy ? obj : (obj isa MEM.EconomySteadyState ? obj.economy : nothing)
    econ_ref === nothing && _se_err("spec/wrong-handle-type", "Action 'rank' requires Economy, EconomySteadyState, or EstimationProblem, got $(nameof(typeof(obj))).", "handle"; exit_code = 4)
    pnames = if params[:param_names] !== nothing && !isempty(params[:param_names])
        Symbol[Symbol(strip(s)) for s in params[:param_names]]
    else
        Symbol[p.name for p in econ_ref.ir.parameters if p.derived_expr === nothing]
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
        "Estimate a structural Economy via MLE, RWMH, SMC, SMC2, DSGE-VAR, IRF-matching, SMM, or analytical GMM.",
        ParamSpec[
            _se_p(:economy, :handle; required = true, desc = "Economy, EstimationProblem, or RationalInattentionProblem handle."),
            _se_p(:data, :handle; desc = "Observed time-series data (.csv, .tsv, .json, .jld2, :example, or \$node)."),
            _se_p(:cols, :array_string; desc = "Optional ordered subset of data columns."),
            _se_p(:observe, :handle; desc = "ObservationModel handle, JSON spec, .jl file, or comma-separated variable names."),
            _se_p(:priors, :handle; desc = "PriorSpec/JointPrior handle, JSON spec, or .jl file."),
            _se_p(:estimator, :symbol; default = :mle, choices = _SE_ESTIMATORS, desc = "Structural estimator family."),
            _se_p(:estimator_opts, :json; desc = "Optional JSON object of estimator constructor options."),
            _se_p(:solver, :string; desc = "Optional structural solver name forwarded to EstimationProblem."),
            _se_p(:solver_opts, :json; desc = "Optional JSON object of solver constructor options."),
            _se_p(:param_names, :array_string; desc = "Optional list of estimated parameter names."),
            _se_p(:theta0, :json; desc = "Optional JSON object or array of initial parameter values."),
            _se_p(:prefilter, :symbol; choices = _SE_PREFILTERS, desc = "Optional prefilter override."),
            _se_p(:hp_lambda, :float; default = 1600.0, desc = "HP filter smoothing parameter."),
            _se_p(:measurement_error, :array_float; desc = "Optional diagonal measurement-error SDs."),
            _se_p(:problem_only, :bool; default = false, desc = "Return the EstimationProblem handle without running estimation."),
        ], :estimate, [:rng], ["structural", "estimate", "bayesian", "mle", "smc"]; plot = true)

    _se_reg!("structural.posterior-summary", _handle_structural_posterior_summary,
        "Inspect Bayesian DSGE posterior summaries, MCMC diagnostics, prior-posterior tables, or posterior model probabilities.",
        ParamSpec[
            _se_p(:action, :symbol; default = :summary, choices = _SE_POST_ACTIONS, desc = "Posterior diagnostic action."),
            _se_p(:handle, :handle; desc = "BayesianDSGE handle (or ModelBankMember vector handle for model-probs)."),
            _se_p(:members, :array_string; desc = "ModelBankMember handle references for model-probs."),
            _se_p(:prior_weights, :array_float; desc = "Optional nonnegative prior model weights for model-probs."),
            _se_p(:conf_level, :float; default = 0.68, desc = "Credible interval level in (0, 1).", uk = :conf_level),
            _se_p(:min_ess, :float; default = 400.0, desc = "Minimum bulk ESS warning threshold.", uk = :min_ess),
        ], :posterior_summary, [:conf_level, :min_ess], ["structural", "posterior", "mcmc", "diagnostics"]; produces = false, plot = true)

    _se_reg!("structural.predictive", _handle_structural_predictive,
        "Run prior predictive simulation, posterior predictive path fans, or Gelman-Meng-Stern posterior predictive checks.",
        ParamSpec[
            _se_p(:handle, :handle; required = true, desc = "Economy (mode=prior) or BayesianDSGE (mode=posterior/check) handle."),
            _se_p(:mode, :symbol; default = :check, choices = _SE_PRED_MODES, desc = "Predictive mode (prior, posterior, check)."),
            _se_p(:priors, :handle; desc = "PriorSpec handle or JSON prior specification (required for mode=prior)."),
            _se_p(:data, :handle; desc = "Optional observed data override for mode=check."),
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
