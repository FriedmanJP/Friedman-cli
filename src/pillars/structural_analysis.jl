# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SA_SSS_METHODS = ["pruned", "fixed_point"]
const _SA_LIK_METHODS = ["kalman-gradient", "inversion", "qkf", "ckf", "tpf", "whittle"]
const _SA_LIN_SOLVERS = ("klein", "gensys", "blanchard_kahn", "bk", "sparse_klein")
const _SA_PARALLEL_MODES = ["auto", "threads", "distributed"]

function _sa_p(name::Symbol, type::Symbol = :string; required::Bool = false, default = nothing, choices = nothing, desc::String = "", uk::Union{Nothing,Symbol} = nothing)::ParamSpec
    return ParamSpec(name; type = type, required = required, default = default, choices = choices, description = desc, upstream_kwarg = uk)
end

function _sa_err(code::String, msg::String, field::String; exit_code::Int = exit_code_for(code), expected = nothing, got = nothing, fix_hint = nothing)
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = exit_code == 2, field = field, expected = expected, got = got, fix_hint = fix_hint))
end

function _sa_reg!(id::String, handler::Function, summary::String, params::Vector{ParamSpec}, ufn::Union{Nothing,Symbol}, ukws::Vector{Symbol}, tags::Vector{String}; accepts::Bool = true, produces::Bool = true, plot::Bool = false)
    register_op!(OpSpec(id, handler; pillar = :structural, summary = summary, params = params, upstream_fn = ufn, upstream_kwargs = ukws, accepts_handle = accepts, produces_handle = produces, supports_plot = plot, tags = tags))
    return nothing
end

function _sa_json_dict(raw, field::String)::Dict{String,Any}
    raw === nothing && return Dict{String,Any}()
    raw isa AbstractDict || _sa_err("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a JSON object.", field; expected = "JSON object")
    return Dict{String,Any}(string(k) => v for (k, v) in pairs(raw))
end

function _sa_load_json_file(spec_file::AbstractString, ctx::ExecutionContext, field::String)::Dict{String,Any}
    fpath = resolve_confined_path(spec_file, ctx)
    isfile(fpath) || _sa_err("data/io-error", "JSON spec file not found: '$(spec_file)'.", field; exit_code = 3, got = spec_file)
    parsed = try
        _materialize_json(JSON3.read(read(fpath, String)))
    catch ex
        _sa_err("usage/invalid-json", "Invalid JSON in '$(spec_file)': $(sprint(showerror, ex))", field)
    end
    return _sa_json_dict(parsed, field)
end

function _sa_unwrap_typed(res, expected_type, label::String, field::String)
    if res isa expected_type
        return res
    elseif res isa AbstractDict
        for v in values(res)
            v isa expected_type && return v
        end
    end
    _sa_err("spec/wrong-handle-type", "DSL source did not produce a $(label) (got $(nameof(typeof(res)))).", field;
        exit_code = 4, expected = label, got = string(nameof(typeof(res))))
end

function _sa_has_observe(val)::Bool
    val === nothing && return false
    val isa AbstractDict && return !isempty(val)
    val isa AbstractVector && return !isempty(val)
    return !isempty(strip(String(val)))
end

function _sa_resolve_observation(ref, fallback_vnames::Vector{String}, ctx::ExecutionContext)
    if ref === nothing
        return Symbol[Symbol(v) for v in fallback_vnames]
    elseif ref isa AbstractDict
        return build_observation_from_json(_sa_json_dict(ref, "observe"))
    elseif ref isa AbstractVector
        parts = Symbol[Symbol(strip(string(p))) for p in ref if !isempty(strip(string(p)))]
        isempty(parts) && _sa_err("usage/invalid-type", "Parameter '--observe' cannot be empty.", "observe")
        return parts
    end
    s = strip(String(ref))
    isempty(s) && return Symbol[Symbol(v) for v in fallback_vnames]
    if startswith(s, "{")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch ex
            _sa_err("usage/invalid-json", "Invalid JSON for '--observe': $(sprint(showerror, ex))", "observe")
        end
        return build_observation_from_json(_sa_json_dict(parsed, "observe"))
    elseif endswith(lowercase(s), ".json")
        return build_observation_from_json(_sa_load_json_file(s, ctx, "observe"))
    elseif endswith(lowercase(s), ".jl")
        return _sa_unwrap_typed(load_dsl_file(s; ctx = ctx), MEM.ObservationModel, "ObservationModel", "observe")
    elseif startswith(s, "\$") || endswith(lowercase(split(s, "#")[1]), ".jld2")
        obj = load_handle(s; ctx = ctx)
        obj isa MEM.ObservationModel && return obj
        _sa_err("spec/wrong-handle-type", "Handle '--observe' must be an ObservationModel, got $(nameof(typeof(obj))).", "observe";
            exit_code = 4, expected = "ObservationModel", got = string(nameof(typeof(obj))))
    end
    parts = Symbol[Symbol(strip(p)) for p in split(s, ",") if !isempty(strip(p))]
    isempty(parts) && _sa_err("usage/invalid-type", "Parameter '--observe' cannot be empty.", "observe")
    return parts
end

function _sa_resolve_priors(ref, ctx::ExecutionContext)
    ref === nothing && return nothing
    if ref isa AbstractDict
        return build_priors_from_json(_sa_json_dict(ref, "priors"))
    end
    s = strip(String(ref))
    isempty(s) && return nothing
    if startswith(s, "{") || startswith(s, "[")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch ex
            _sa_err("usage/invalid-json", "Invalid JSON for '--priors': $(sprint(showerror, ex))", "priors")
        end
        return build_priors_from_json(_sa_json_dict(parsed, "priors"))
    elseif endswith(lowercase(s), ".json")
        return build_priors_from_json(_sa_load_json_file(s, ctx, "priors"))
    elseif endswith(lowercase(s), ".jl")
        return _sa_unwrap_typed(load_dsl_file(s; ctx = ctx), MEM.AbstractPrior, "PriorSpec", "priors")
    end
    obj = load_handle(s; ctx = ctx)
    obj isa MEM.AbstractPrior && return obj
    _sa_err("spec/wrong-handle-type", "Handle '--priors' must be a PriorSpec or JointPrior, got $(nameof(typeof(obj))).", "priors";
        exit_code = 4, expected = "PriorSpec", got = string(nameof(typeof(obj))))
end

function _sa_align_obs_matrix(Y_Tk::Matrix{Float64}, vnames::Vector{String}, obs_syms::Vector{Symbol}, cols_explicit::Bool)::Matrix{Float64}
    (cols_explicit || isempty(obs_syms)) && return Y_Tk
    obs_strs = String[string(s) for s in obs_syms]
    idxs = Int[]
    for os in obs_strs
        pos = findfirst(==(os), vnames)
        pos === nothing && return Y_Tk
        push!(idxs, pos)
    end
    return Matrix{Float64}(Y_Tk[:, idxs])
end

function _sa_resolve_obs_syms(params::Dict{Symbol,Any}, vnames::Vector{String}, ctx::ExecutionContext)::Vector{Symbol}
    if params[:observables] !== nothing && !isempty(params[:observables])
        return Symbol[Symbol(strip(s)) for s in params[:observables]]
    elseif haskey(params, :observe) && _sa_has_observe(params[:observe])
        resolved = _sa_resolve_observation(params[:observe], vnames, ctx)
        return resolved isa MEM.ObservationModel ? copy(resolved.obs_names) : resolved
    end
    return Symbol[Symbol(v) for v in vnames]
end

function _sa_build_estimation_problem(obj, params::Dict{Symbol,Any}, ctx::ExecutionContext)::MEM.EstimationProblem
    obj isa MEM.EstimationProblem && return obj
    econ = obj isa MEM.EconomySteadyState ? obj.economy : obj
    econ isa MEM.Economy || _sa_err(
        "spec/wrong-handle-type",
        "Method 'kalman-gradient' requires an EstimationProblem or Economy handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "EstimationProblem or Economy", got = string(nameof(typeof(obj))),
    )
    params[:data] === nothing && _sa_err("usage/missing-required", "Parameter '--data' is required unless --handle is an EstimationProblem.", "data")
    ts_data = load_timeseries_input(params[:data]; ctx = ctx, cols = params[:cols])
    obs_arg = if _sa_has_observe(params[:observe])
        _sa_resolve_observation(params[:observe], ts_data.varnames, ctx)
    elseif params[:observables] !== nothing && !isempty(params[:observables])
        Symbol[Symbol(strip(s)) for s in params[:observables]]
    else
        Symbol[Symbol(v) for v in ts_data.varnames]
    end
    pr_arg = _sa_resolve_priors(params[:priors], ctx)
    slv_arg = if params[:solver] !== nothing && !isempty(strip(String(params[:solver])))
        build_solver(strip(String(params[:solver])))
    else
        nothing
    end
    pnames = if params[:param_names] !== nothing && !isempty(params[:param_names])
        Symbol[Symbol(strip(s)) for s in params[:param_names]]
    elseif pr_arg === nothing
        free_ps = collect_free_economy_param_names(econ)
        isempty(free_ps) ? nothing : free_ps
    else
        nothing
    end
    obs_names = obs_arg isa MEM.ObservationModel ? obs_arg.obs_names : obs_arg
    all_named = all(nm -> string(nm) in ts_data.varnames, obs_names)
    data_arg = (all_named || size(ts_data.data, 2) != length(obs_names)) ? ts_data : ts_data.data
    return MEM.EstimationProblem(
        econ, obs_arg, data_arg;
        priors = pr_arg,
        solver = slv_arg,
        theta0 = params[:theta],
        param_names = pnames,
        measurement_error = params[:measurement_error],
    )
end

function _sa_solve_economy_for_filter(econ::MEM.Economy, solver_raw, default_order::Int)
    if solver_raw !== nothing && !isempty(strip(String(solver_raw)))
        return MEM.solve(econ, build_solver(strip(String(solver_raw))))
    end
    return MEM.solve(econ, MEM.Perturbation(; order = default_order))
end

# --- Handlers ---

function _handle_structural_stochastic_steady_state(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    params[:tol] > 0.0 || _sa_err("usage/invalid-type", "Parameter '--tol' must be strictly positive.", "tol"; got = string(params[:tol]))
    params[:max_iter] >= 1 || _sa_err("usage/invalid-type", "Parameter '--max-iter' must be >= 1.", "max_iter"; got = string(params[:max_iter]))
    if obj isa MEM.Economy
        params[:order] >= 1 || _sa_err("usage/invalid-type", "Parameter '--order' must be >= 1.", "order"; got = string(params[:order]))
        ss_obj = params[:steady_state] === nothing ? nothing : load_handle(params[:steady_state]; ctx = ctx)
        return MEM.stochastic_steady_state(
            obj;
            order = params[:order],
            ss = ss_obj,
            method = params[:method],
            tol = params[:tol],
            max_iter = params[:max_iter],
        )
    elseif obj isa MEM.PerturbationSolution || obj isa MEM.DSGESolution
        return MEM.stochastic_steady_state(
            obj;
            method = params[:method],
            tol = params[:tol],
            max_iter = params[:max_iter],
        )
    end
    _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.stochastic-steady-state' requires an Economy, PerturbationSolution, or DSGESolution handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "Economy, PerturbationSolution, or DSGESolution", got = string(nameof(typeof(obj))),
    )
end

function _handle_structural_asset_pricing(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    resolve_parallel_mode(params[:parallel], params[:dist_workers], ctx)
    obj = load_handle(params[:handle]; ctx = ctx)
    params[:annualization] >= 1 || _sa_err("usage/invalid-type", "Parameter '--annualization' must be >= 1.", "annualization"; got = string(params[:annualization]))
    params[:n_gh] >= 1 || _sa_err("usage/invalid-type", "Parameter '--n-gh' must be >= 1.", "n_gh"; got = string(params[:n_gh]))
    params[:n_periods] >= 20 || _sa_err("usage/invalid-type", "Parameter '--n-periods' must be >= 20.", "n_periods"; got = string(params[:n_periods]))
    params[:burnin] >= 0 || _sa_err("usage/invalid-type", "Parameter '--burnin' must be >= 0.", "burnin"; got = string(params[:burnin]))
    kws = Pair{Symbol,Any}[
        :leverage => params[:leverage],
        :annualization => params[:annualization],
        :n_gh => params[:n_gh],
        :n_periods => params[:n_periods],
        :burnin => params[:burnin],
        :rng => ctx.rng,
    ]
    for k in (:sdf, :risk_free, :equity_return, :consumption_growth, :dividend_growth, :inflation)
        params[k] !== nothing && push!(kws, k => params[k])
    end
    if params[:maturities] !== nothing
        all(>=(1), params[:maturities]) || _sa_err("usage/invalid-type", "All entries in '--maturities' must be >= 1.", "maturities")
        push!(kws, :maturities => params[:maturities])
    end
    if obj isa MEM.Economy
        params[:order] >= 1 || _sa_err("usage/invalid-type", "Parameter '--order' must be >= 1.", "order"; got = string(params[:order]))
        ss_obj = params[:steady_state] === nothing ? nothing : load_handle(params[:steady_state]; ctx = ctx)
        push!(kws, :order => params[:order])
        ss_obj !== nothing && push!(kws, :ss => ss_obj)
        return MEM.asset_pricing_moments(obj; kws...)
    elseif obj isa MEM.PerturbationSolution || obj isa MEM.DSGESolution
        return MEM.asset_pricing_moments(obj; kws...)
    end
    _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.asset-pricing' requires an Economy, PerturbationSolution, or DSGESolution handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "Economy, PerturbationSolution, or DSGESolution", got = string(nameof(typeof(obj))),
    )
end

function _handle_structural_sticky_truncate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    obj isa MEM.Economy || _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.sticky-truncate' requires an Economy handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "Economy", got = string(nameof(typeof(obj))),
    )
    params[:trunc] >= 1 || _sa_err("usage/invalid-type", "Parameter '--trunc' must be >= 1.", "trunc"; got = string(params[:trunc]))
    return MEM.lower_sticky_truncation(obj; trunc = params[:trunc])
end

function _handle_structural_autocovariance(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    obj isa MEM.StickyInfoSolution || _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.autocovariance' requires a StickyInfoSolution handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "StickyInfoSolution", got = string(nameof(typeof(obj))),
    )
    params[:max_lag] >= 0 || _sa_err("usage/invalid-type", "Parameter '--max-lag' must be >= 0.", "max_lag"; got = string(params[:max_lag]))
    G = MEM.autocovariance(obj; max_lag = params[:max_lag])
    n_vars = size(G, 1)
    n_lags = size(G, 3)
    raw_names = obj.varnames
    vnames = String[i <= length(raw_names) ? String(raw_names[i]) : "v$(i)" for i in 1:n_vars]
    total = n_vars * n_vars * n_lags
    lag_col = Vector{Int}(undef, total)
    vi_col = Vector{String}(undef, total)
    vj_col = Vector{String}(undef, total)
    val_col = Vector{Float64}(undef, total)
    idx = 0
    @inbounds for h in 0:(n_lags - 1), i in 1:n_vars, j in 1:n_vars
        idx += 1
        lag_col[idx] = h
        vi_col[idx] = vnames[i]
        vj_col[idx] = vnames[j]
        val_col[idx] = Float64(G[i, j, h + 1])
    end
    return (lag = lag_col, var_i = vi_col, var_j = vj_col, value = val_col)
end

function _handle_structural_likelihood(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    meth = params[:method]
    if meth === Symbol("kalman-gradient")
        prob = _sa_build_estimation_problem(obj, params, ctx)
        pl = MEM.PartitionedLikelihood(prob)
        theta_vec = params[:theta] === nothing ?
            Float64[Float64(x) for x in prob.theta0] :
            Float64[Float64(x) for x in params[:theta]]
        length(theta_vec) == length(prob.param_names) || _sa_err(
            "usage/invalid-type",
            "Parameter '--theta' length ($(length(theta_vec))) must match estimated parameter count ($(length(prob.param_names))).",
            "theta"; expected = "$(length(prob.param_names)) floats", got = "$(length(theta_vec)) floats",
        )
        ll, grad = MEM.kalman_loglik_gradient(pl, theta_vec)
        return [
            (name = "summary", columns = (
                method = String["kalman-gradient"],
                loglik = Float64[Float64(ll)],
                n_params = Int[length(prob.param_names)],
                n_obs = Int[size(prob.data, 1)],
                n_periods = Int[size(prob.data, 2)],
            )),
            (name = "gradient", columns = (
                parameter = String[string(p) for p in prob.param_names],
                theta = theta_vec,
                gradient = Float64[Float64(g) for g in grad],
            )),
        ]
    end

    params[:data] === nothing && _sa_err("usage/missing-required", "Method '$(meth)' requires '--data'.", "data")
    Y_raw, vnames = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    cols_explicit = params[:cols] !== nothing && !isempty(params[:cols])

    if meth === :whittle
        obj isa MEM.StickyInfoSolution || _sa_err(
            "spec/wrong-handle-type",
            "Method 'whittle' requires a StickyInfoSolution handle, got $(nameof(typeof(obj))).",
            "handle"; exit_code = 4, expected = "StickyInfoSolution", got = string(nameof(typeof(obj))),
        )
        obs_model = if _sa_has_observe(params[:observe])
            resolved = _sa_resolve_observation(params[:observe], vnames, ctx)
            resolved isa MEM.ObservationModel ? resolved : MEM.ObservationModel(resolved; measurement_error = params[:measurement_error])
        else
            obs_syms = _sa_resolve_obs_syms(params, vnames, ctx)
            MEM.ObservationModel(obs_syms; measurement_error = params[:measurement_error])
        end
        Y_Tk = _sa_align_obs_matrix(Y_raw, vnames, obs_model.obs_names, cols_explicit)
        Y_kT = Matrix{Float64}(permutedims(Y_Tk))
        ll = MEM.whittle_loglikelihood(obj, obs_model, Y_kT)
        return (
            method = String["whittle"],
            loglik = Float64[Float64(ll)],
            n_obs = Int[size(Y_kT, 1)],
            n_periods = Int[size(Y_kT, 2)],
        )
    end

    obs_syms = _sa_resolve_obs_syms(params, vnames, ctx)
    Y_mat = _sa_align_obs_matrix(Y_raw, vnames, obs_syms, cols_explicit)
    fopts = _sa_json_dict(params[:filter_opts], "filter_opts")

    ll = if meth === :inversion
        sol = obj isa MEM.Economy ? _sa_solve_economy_for_filter(obj, params[:solver], 2) : obj
        (sol isa MEM.PerturbationSolution || sol isa MEM.ProjectionSolution) || _sa_err(
            "spec/wrong-handle-type",
            "Method 'inversion' requires PerturbationSolution, ProjectionSolution, or Economy, got $(nameof(typeof(sol))).",
            "handle"; exit_code = 4, expected = "PerturbationSolution, ProjectionSolution, or Economy", got = string(nameof(typeof(sol))),
        )
        flt = build_nonlinear_filter("inversion", fopts)
        MEM.inversion_filter_loglik(sol, Y_mat, obs_syms; filter = flt)
    elseif meth === :qkf
        sol = obj isa MEM.Economy ? _sa_solve_economy_for_filter(obj, params[:solver], 2) : obj
        sol isa MEM.PerturbationSolution || _sa_err(
            "spec/wrong-handle-type",
            "Method 'qkf' requires PerturbationSolution or Economy, got $(nameof(typeof(sol))).",
            "handle"; exit_code = 4, expected = "PerturbationSolution or Economy", got = string(nameof(typeof(sol))),
        )
        flt = build_nonlinear_filter("qkf", fopts)
        MEM.quadratic_kalman_loglik(sol, Y_mat, obs_syms; measurement_error = params[:measurement_error], filter = flt)
    elseif meth === :ckf
        sol = obj isa MEM.Economy ? _sa_solve_economy_for_filter(obj, params[:solver], 3) : obj
        sol isa MEM.PerturbationSolution || _sa_err(
            "spec/wrong-handle-type",
            "Method 'ckf' requires PerturbationSolution or Economy, got $(nameof(typeof(sol))).",
            "handle"; exit_code = 4, expected = "PerturbationSolution or Economy", got = string(nameof(typeof(sol))),
        )
        flt = build_nonlinear_filter("ckf", fopts)
        MEM.cubic_kalman_loglik(sol, Y_mat, obs_syms; measurement_error = params[:measurement_error], filter = flt)
    else
        # meth === :tpf
        me_arg = params[:measurement_error]
        if me_arg === nothing || isempty(me_arg)
            _sa_err(
                "usage/missing-required-param",
                "Method 'tpf' requires explicit positive '--measurement-error' standard deviations.",
                "measurement_error";
                exit_code = 2,
                expected = "array_float",
                got = "missing",
                fix_hint = "Pass --measurement-error with strictly positive standard deviations for each observable.",
            )
        end
        sol = obj isa MEM.Economy ? _sa_solve_economy_for_filter(obj, params[:solver], 2) : obj
        (sol isa MEM.PerturbationSolution || sol isa MEM.DSGESolution || sol isa MEM.ProjectionSolution) || _sa_err(
            "spec/wrong-handle-type",
            "Method 'tpf' requires PerturbationSolution, DSGESolution, ProjectionSolution, or Economy, got $(nameof(typeof(sol))).",
            "handle"; exit_code = 4, expected = "PerturbationSolution, DSGESolution, ProjectionSolution, or Economy", got = string(nameof(typeof(sol))),
        )
        flt = build_nonlinear_filter("tpf", fopts)
        MEM.tempered_particle_filter_loglik(sol, Y_mat, obs_syms; measurement_error = me_arg, filter = flt, rng = ctx.rng)
    end

    return (
        method = String[string(meth)],
        loglik = Float64[Float64(ll)],
        n_obs = Int[length(obs_syms)],
        n_periods = Int[size(Y_mat, 1)],
    )
end

function _handle_structural_smoother(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    if obj isa MEM.EstimationProblem
        return params[:theta] === nothing ? MEM.smoother(obj) : MEM.smoother(obj; theta = params[:theta])
    end
    params[:data] === nothing && _sa_err("usage/missing-required", "Parameter '--data' is required unless --handle is an EstimationProblem.", "data")
    Y_raw, vnames = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    ts_dates = params[:data] isa MEM.TimeSeriesData ?
        _v220_format_ts_dates(params[:data]) :
        _v220_extract_ts_dates(string(params[:data]), ctx)
    if ts_dates !== nothing && length(ts_dates) != size(Y_raw, 1)
        ts_dates = nothing
    end
    cols_explicit = params[:cols] !== nothing && !isempty(params[:cols])
    if obj isa MEM.DSGEStateSpace
        return ts_dates === nothing ? MEM.smoother(obj, Y_raw) : MEM.smoother(obj, Y_raw; dates = ts_dates)
    end
    sol = if obj isa MEM.Economy
        slv_name = lowercase(replace(strip(String(params[:solver])), "-" => "_"))
        if slv_name in _SA_LIN_SOLVERS
            m_sym = slv_name == "bk" ? :blanchard_kahn : Symbol(slv_name)
            MEM.solve(obj; method = m_sym, order = 1)
        else
            MEM.solve(obj, build_solver(slv_name))
        end
    else
        obj
    end
    sol isa MEM.DSGESolution || _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.smoother' requires a DSGESolution, EstimationProblem, Economy, or DSGEStateSpace handle, got $(nameof(typeof(sol))).",
        "handle"; exit_code = 4, expected = "DSGESolution, EstimationProblem, Economy, or DSGEStateSpace", got = string(nameof(typeof(sol))),
    )
    obs_syms = _sa_resolve_obs_syms(params, vnames, ctx)
    Y_mat = _sa_align_obs_matrix(Y_raw, vnames, obs_syms, cols_explicit)
    return ts_dates === nothing ?
        MEM.smoother(sol, Y_mat, obs_syms; measurement_error = params[:measurement_error]) :
        MEM.smoother(sol, Y_mat, obs_syms; measurement_error = params[:measurement_error], dates = ts_dates)
end

function _handle_structural_sovereign_moments(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    resolve_parallel_mode(params[:parallel], params[:dist_workers], ctx)
    obj = load_handle(params[:handle]; ctx = ctx)
    obj isa MEM.SovereignDefaultSolution || _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.sovereign-moments' requires a SovereignDefaultSolution handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "SovereignDefaultSolution", got = string(nameof(typeof(obj))),
    )
    params[:t_sim] >= 10 || _sa_err("usage/invalid-type", "Parameter '--t-sim' must be >= 10.", "t_sim"; got = string(params[:t_sim]))
    params[:burnin] >= 0 || _sa_err("usage/invalid-type", "Parameter '--burnin' must be >= 0.", "burnin"; got = string(params[:burnin]))
    params[:n_paths] >= 1 || _sa_err("usage/invalid-type", "Parameter '--n-paths' must be >= 1.", "n_paths"; got = string(params[:n_paths]))
    return MEM.sovereign_moments(
        obj;
        T_sim = params[:t_sim],
        burnin = params[:burnin],
        n_paths = params[:n_paths],
        rng = ctx.rng,
        seed = nothing,
    )
end

function _handle_structural_debt_laffer(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    obj isa MEM.SovereignDefaultSolution || _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.debt-laffer' requires a SovereignDefaultSolution handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "SovereignDefaultSolution", got = string(nameof(typeof(obj))),
    )
    params[:y_idx] === nothing && return MEM.debt_laffer_curve(obj)
    ny = length(obj.block.income.states)
    (1 <= params[:y_idx] <= ny) || _sa_err(
        "usage/invalid-choice",
        "Parameter '--y-idx' must lie in 1..$(ny), got $(params[:y_idx]).",
        "y_idx"; expected = "1..$(ny)", got = string(params[:y_idx]),
    )
    return MEM.debt_laffer_curve(obj, params[:y_idx])
end

function _handle_structural_default_event_study(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    obj isa MEM.SovereignDefaultSolution || _sa_err(
        "spec/wrong-handle-type",
        "Operation 'structural.default-event-study' requires a SovereignDefaultSolution handle, got $(nameof(typeof(obj))).",
        "handle"; exit_code = 4, expected = "SovereignDefaultSolution", got = string(nameof(typeof(obj))),
    )
    params[:pre_window] >= 1 || _sa_err("usage/invalid-type", "Parameter '--pre-window' must be >= 1.", "pre_window"; got = string(params[:pre_window]))
    params[:post_window] >= 1 || _sa_err("usage/invalid-type", "Parameter '--post-window' must be >= 1.", "post_window"; got = string(params[:post_window]))
    params[:t_sim] >= 10 || _sa_err("usage/invalid-type", "Parameter '--t-sim' must be >= 10.", "t_sim"; got = string(params[:t_sim]))
    params[:burnin] >= 0 || _sa_err("usage/invalid-type", "Parameter '--burnin' must be >= 0.", "burnin"; got = string(params[:burnin]))
    return MEM.default_event_study(
        obj;
        pre_window = params[:pre_window],
        post_window = params[:post_window],
        T_sim = params[:t_sim],
        burnin = params[:burnin],
        rng = ctx.rng,
        seed = nothing,
    )
end

# --- Registration ---

function register_structural_analysis_ops!()::Nothing
    _sa_reg!("structural.stochastic-steady-state", _handle_structural_stochastic_steady_state,
        "Compute the stochastic (risky) steady state and precautionary shifts for a perturbation DSGE model.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "Economy, PerturbationSolution, or DSGESolution handle."),
            _sa_p(:method, :symbol; default = :pruned, choices = _SA_SSS_METHODS, desc = "Risky steady-state algorithm (pruned or fixed_point).", uk = :method),
            _sa_p(:order, :int; default = 3, desc = "Perturbation order used when --handle is an Economy.", uk = :order),
            _sa_p(:tol, :float; default = 1e-10, desc = "Convergence tolerance on stochastic steady-state residuals.", uk = :tol),
            _sa_p(:max_iter, :int; default = 200, desc = "Maximum nonlinear fixed-point iterations for fixed_point method.", uk = :max_iter),
            _sa_p(:steady_state, :handle; desc = "Optional precomputed steady-state handle when --handle is an Economy.", uk = :ss),
        ], :stochastic_steady_state, [:method, :order, :tol, :max_iter, :ss],
        ["structural", "stochastic-steady-state", "perturbation", "epstein-zin"])

    _sa_reg!("structural.asset-pricing", _handle_structural_asset_pricing,
        "Compute annualized asset-pricing moments, Hansen-Jagannathan bound, and real/nominal yield curves.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "Economy, PerturbationSolution, or DSGESolution handle."),
            _sa_p(:sdf, :symbol; desc = "Real stochastic discount factor variable name.", uk = :sdf),
            _sa_p(:risk_free, :symbol; desc = "Risk-free rate variable name.", uk = :risk_free),
            _sa_p(:equity_return, :symbol; desc = "Equity return variable name.", uk = :equity_return),
            _sa_p(:consumption_growth, :symbol; desc = "Consumption or consumption-growth variable name.", uk = :consumption_growth),
            _sa_p(:dividend_growth, :symbol; desc = "Dividend-growth variable name.", uk = :dividend_growth),
            _sa_p(:inflation, :symbol; desc = "Inflation variable name for nominal yield curve pricing.", uk = :inflation),
            _sa_p(:leverage, :float; default = 1.0, desc = "Leverage multiplier for synthetic dividend claim.", uk = :leverage),
            _sa_p(:maturities, :array_int; desc = "Zero-coupon bond maturities in model periods (defaults to 1:40).", uk = :maturities),
            _sa_p(:annualization, :int; default = 4, desc = "Model periods per year (4 = quarterly, 12 = monthly, 1 = annual).", uk = :annualization),
            _sa_p(:n_gh, :int; default = 5, desc = "Gauss-Hermite quadrature nodes per structural shock.", uk = :n_gh),
            _sa_p(:n_periods, :int; default = 10_000, desc = "Ergodic simulation length after burn-in.", uk = :n_periods),
            _sa_p(:burnin, :int; default = 500, desc = "Initial simulation burn-in periods to discard.", uk = :burnin),
            _sa_p(:order, :int; default = 3, desc = "Perturbation order used when --handle is an Economy.", uk = :order),
            _sa_p(:steady_state, :handle; desc = "Optional precomputed steady-state handle when --handle is an Economy.", uk = :ss),
            _sa_p(:parallel, :symbol; default = :auto, choices = _SA_PARALLEL_MODES, desc = "Parallel execution backend (auto, threads, distributed)."),
            _sa_p(:dist_workers, :int; default = 0, desc = "Distributed worker count when --parallel distributed (0 = auto)."),
        ], :asset_pricing_moments,
        [:sdf, :risk_free, :equity_return, :consumption_growth, :dividend_growth, :inflation,
         :leverage, :maturities, :annualization, :n_gh, :n_periods, :burnin, :order, :ss, :rng],
        ["structural", "asset-pricing", "epstein-zin", "yield-curve"])

    _sa_reg!("structural.sticky-truncate", _handle_structural_sticky_truncate,
        "Lower a sticky-information Economy to a finite cohort-truncation rational-expectations Economy.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "Economy handle containing sticky-information declarations."),
            _sa_p(:trunc, :int; default = 40, desc = "Finite cohort truncation horizon J >= 1."),
        ], nothing, Symbol[],
        ["structural", "sticky-info", "truncation"])

    _sa_reg!("structural.autocovariance", _handle_structural_autocovariance,
        "Compute exact theoretical MA(infinity) population autocovariances from a StickyInfoSolution handle.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "StickyInfoSolution handle."),
            _sa_p(:max_lag, :int; default = 20, desc = "Maximum autocovariance lag horizon (>= 0).", uk = :max_lag),
        ], :autocovariance, [:max_lag],
        ["structural", "sticky-info", "autocovariance"]; produces = false)

    _sa_reg!("structural.likelihood", _handle_structural_likelihood,
        "Evaluate structural DSGE log-likelihoods and exact Kalman gradients across linear, nonlinear, and Whittle filters.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "EstimationProblem, Economy, PerturbationSolution, ProjectionSolution, DSGESolution, or StickyInfoSolution handle."),
            _sa_p(:method, :symbol; required = true, choices = _SA_LIK_METHODS, desc = "Likelihood evaluator (kalman-gradient, inversion, qkf, ckf, tpf, whittle)."),
            _sa_p(:data, :handle; desc = "Observed time-series data (.csv, .tsv, .json, .jld2, :example, or \$node)."),
            _sa_p(:cols, :array_string; desc = "Optional ordered subset of data columns."),
            _sa_p(:observables, :array_string; desc = "Observed endogenous variable names."),
            _sa_p(:observe, :handle_or_json; desc = "ObservationModel handle, JSON spec, .jl file, or comma-separated variable names."),
            _sa_p(:priors, :handle_or_json; desc = "Optional PriorSpec/JointPrior handle, JSON spec, or .jl file for kalman-gradient."),
            _sa_p(:param_names, :array_string; desc = "Optional parameter names for kalman-gradient."),
            _sa_p(:theta, :array_float; desc = "Optional parameter vector for kalman-gradient evaluation."),
            _sa_p(:measurement_error, :array_float; desc = "Diagonal measurement-error SDs (required for tpf; optional for qkf, ckf, kalman-gradient, whittle)."),
            _sa_p(:filter_opts, :json; desc = "Optional JSON object of nonlinear filter constructor options."),
            _sa_p(:solver, :string; desc = "Optional structural solver name when --handle is an Economy."),
        ], nothing, Symbol[],
        ["structural", "likelihood", "filter", "gradient", "whittle"]; produces = false)

    _sa_reg!("structural.smoother", _handle_structural_smoother,
        "Run the Durbin-Koopman Rauch-Tung-Striebel Kalman state and shock smoother on a linear DSGE model.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "DSGESolution, EstimationProblem, Economy, or DSGEStateSpace handle."),
            _sa_p(:data, :handle; desc = "Observed time-series data (required unless --handle is an EstimationProblem)."),
            _sa_p(:cols, :array_string; desc = "Optional ordered subset of data columns."),
            _sa_p(:observables, :array_string; desc = "Observed endogenous variable names for DSGESolution or Economy."),
            _sa_p(:measurement_error, :array_float; desc = "Optional diagonal measurement-error standard deviations.", uk = :measurement_error),
            _sa_p(:theta, :array_float; desc = "Optional parameter evaluation vector when --handle is an EstimationProblem.", uk = :theta),
            _sa_p(:solver, :string; default = "klein", desc = "Linear solver used when --handle is an Economy (klein, gensys, blanchard_kahn)."),
        ], :smoother, [:measurement_error, :theta],
        ["structural", "smoother", "kalman", "state-space"]; plot = true)

    _sa_reg!("structural.sovereign-moments", _handle_structural_sovereign_moments,
        "Simulate ergodic sovereign business-cycle, default-frequency, and bond-spread moments.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "SovereignDefaultSolution handle."),
            _sa_p(:t_sim, :int; default = 20_000, desc = "Post-burn-in simulated periods per path (forwarded as T_sim).", uk = :T_sim),
            _sa_p(:burnin, :int; default = 1_000, desc = "Burn-in periods discarded per simulation path.", uk = :burnin),
            _sa_p(:n_paths, :int; default = 4, desc = "Number of independent simulation paths.", uk = :n_paths),
            _sa_p(:parallel, :symbol; default = :auto, choices = _SA_PARALLEL_MODES, desc = "Parallel execution backend (auto, threads, distributed)."),
            _sa_p(:dist_workers, :int; default = 0, desc = "Distributed worker count when --parallel distributed (0 = auto)."),
        ], :sovereign_moments, [:T_sim, :burnin, :n_paths, :rng, :seed],
        ["structural", "sovereign", "moments", "default"])

    _sa_reg!("structural.debt-laffer", _handle_structural_debt_laffer,
        "Evaluate the sovereign debt-issuance Laffer curve and peak revenue across the debt grid.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "SovereignDefaultSolution handle."),
            _sa_p(:y_idx, :int; desc = "Optional 1-based income grid index (defaults to median income state)."),
        ], :debt_laffer_curve, Symbol[],
        ["structural", "sovereign", "debt-laffer", "default"])

    _sa_reg!("structural.default-event-study", _handle_structural_default_event_study,
        "Compute averaged macroeconomic and spread trajectories around simulated sovereign default episodes.",
        ParamSpec[
            _sa_p(:handle, :handle; required = true, desc = "SovereignDefaultSolution handle."),
            _sa_p(:pre_window, :int; default = 12, desc = "Quarters prior to default (>= 1).", uk = :pre_window),
            _sa_p(:post_window, :int; default = 8, desc = "Quarters following default (>= 1).", uk = :post_window),
            _sa_p(:t_sim, :int; default = 50_000, desc = "Post-burn-in simulated quarters (forwarded as T_sim).", uk = :T_sim),
            _sa_p(:burnin, :int; default = 1_000, desc = "Burn-in quarters discarded before event collection.", uk = :burnin),
        ], :default_event_study, [:pre_window, :post_window, :T_sim, :burnin, :rng, :seed],
        ["structural", "sovereign", "event-study", "default"])

    return nothing
end
