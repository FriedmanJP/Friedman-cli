# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SOLVER_CANONICAL_NAMES = (
    "perturbation", "egm", "two_asset_egm", "dcegm", "howard_vfi", "upwind_hjb",
    "lifecycle_egm", "ssj", "reiter", "krusell_smith", "projection", "pfi",
    "vfi", "rational_inattention", "sticky_info", "dispersed_info",
)

const _ESTIMATOR_CANONICAL_NAMES = (
    "mle", "rwmh", "hmc", "nuts", "smc", "smc2", "dsge_var", "irf_matching",
    "smm", "analytical_gmm",
)

const _NONLINEAR_FILTER_CANONICAL_NAMES = (
    "inversion", "qkf", "ckf", "tpf",
)

const _MOMENT_WEIGHTING_SCHEMES = (
    :identity, :diagonal, :two_step, :optimal, :efficient,
)

function _jprior_num(item::AbstractDict, ks::Tuple, pvec, idx::Int, field::AbstractString)::Float64
    for k in ks
        v = _jget(item, k, nothing)
        v !== nothing && return _jfloat(v, field)
    end
    pvec isa AbstractVector && length(pvec) >= idx && return _jfloat(pvec[idx], field)
    throw(FrdcError("usage/invalid-prior", "Missing required parameter '$(field)'."; exit_code = 2, field = field))
end

function _build_univariate_prior(item::AbstractDict, field::AbstractString)
    dist_raw = _jget(item, :dist, _jget(item, :distribution, nothing))
    dist_raw === nothing && throw(FrdcError("usage/invalid-prior", "Prior '$(field)' requires a 'dist' field."; exit_code = 2, field = field))
    dkey = lowercase(replace(strip(string(dist_raw)), "-" => "_"))
    pvec = _jget(item, :params, nothing)
    lo_raw, hi_raw = _jget(item, :lower, nothing), _jget(item, :upper, nothing)
    if _jhas(item, :bounds)
        lo_b, hi_b = _jbounds(_jget(item, :bounds), -Inf, Inf, "$(field).bounds")
        lo_raw === nothing && (lo_raw = lo_b)
        hi_raw === nothing && (hi_raw = hi_b)
    end

    if dkey in ("normalms", "normal_ms")
        m, s = _jprior_num(item, (:mean, :mu), pvec, 1, "$(field).mean"), _jprior_num(item, (:std, :sigma), pvec, 2, "$(field).std")
        return MEM.NormalMS(m, s; lower = lo_raw === nothing ? -Inf : _jfloat(lo_raw, "$(field).lower"), upper = hi_raw === nothing ? Inf : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey in ("betams", "beta_ms")
        m, s = _jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std")
        has_explicit = (lo_raw !== nothing || hi_raw !== nothing)
        lo_v = lo_raw === nothing ? 0.0 : _jfloat(lo_raw, "$(field).lower")
        hi_v = hi_raw === nothing ? 1.0 : _jfloat(hi_raw, "$(field).upper")
        if has_explicit && !(isfinite(lo_v) && isfinite(hi_v) && lo_v < hi_v && lo_v < m < hi_v)
            throw(FrdcError(
                "spec/invalid-prior",
                "BetaMS mean=$(m) must lie strictly inside (lower=$(lo_v), upper=$(hi_v)).";
                exit_code = 4, field = "priors",
            ))
        end
        return has_explicit ? MEM.BetaMS(m, s; lower = lo_v, upper = hi_v) : MEM.BetaMS(m, s)
    elseif dkey in ("gammams", "gamma_ms")
        m, s = _jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std")
        lo_v = (lo_raw === nothing || !isfinite(_jfloat(lo_raw, "$(field).lower"))) ? 0.0 : _jfloat(lo_raw, "$(field).lower")
        return MEM.GammaMS(m, s; lower = lo_v, upper = hi_raw === nothing ? Inf : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey in ("invgamma1ms", "inv_gamma1_ms", "inverse_gamma1_ms")
        return MEM.InvGamma1MS(_jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std"))
    elseif dkey in ("invgamma2ms", "inv_gamma2_ms", "inverse_gamma2_ms")
        return MEM.InvGamma2MS(_jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std"))
    elseif dkey in ("uniformms", "uniform_ms")
        _jhas(item, :mean) && _jhas(item, :std) && return MEM.UniformMS(; mean = _jfloat(_jget(item, :mean), "$(field).mean"), std = _jfloat(_jget(item, :std), "$(field).std"))
        return MEM.UniformMS(lo_raw === nothing ? _jprior_num(item, (:a,), pvec, 1, "$(field).lower") : _jfloat(lo_raw, "$(field).lower"), hi_raw === nothing ? _jprior_num(item, (:b,), pvec, 2, "$(field).upper") : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey == "normal"
        return _DIST_MOD.Normal(_jprior_num(item, (:mean, :mu), pvec, 1, "$(field).mean"), _jprior_num(item, (:std, :sigma), pvec, 2, "$(field).std"))
    elseif dkey == "beta"
        return _DIST_MOD.Beta(_jprior_num(item, (:alpha, :a), pvec, 1, "$(field).alpha"), _jprior_num(item, (:beta, :b), pvec, 2, "$(field).beta"))
    elseif dkey == "gamma"
        return _DIST_MOD.Gamma(_jprior_num(item, (:shape, :alpha, :k), pvec, 1, "$(field).shape"), _jprior_num(item, (:scale, :theta), pvec, 2, "$(field).scale"))
    elseif dkey in ("inversegamma", "inverse_gamma", "inv_gamma")
        return _DIST_MOD.InverseGamma(_jprior_num(item, (:shape, :alpha), pvec, 1, "$(field).shape"), _jprior_num(item, (:scale, :beta), pvec, 2, "$(field).scale"))
    elseif dkey in ("inversegamma1", "inverse_gamma1", "inv_gamma1")
        return MEM.InverseGamma1(_jprior_num(item, (:s, :scale), pvec, 1, "$(field).s"), _jprior_num(item, (:nu, :df), pvec, 2, "$(field).nu"))
    elseif dkey == "uniform"
        return _DIST_MOD.Uniform(lo_raw === nothing ? _jprior_num(item, (:a,), pvec, 1, "$(field).lower") : _jfloat(lo_raw, "$(field).lower"), hi_raw === nothing ? _jprior_num(item, (:b,), pvec, 2, "$(field).upper") : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey in ("lognormal", "log_normal")
        return _DIST_MOD.LogNormal(_jprior_num(item, (:mu, :mean), pvec, 1, "$(field).mu"), _jprior_num(item, (:sigma, :std), pvec, 2, "$(field).sigma"))
    elseif dkey == "exponential"
        return _DIST_MOD.Exponential(_jprior_num(item, (:theta, :scale), pvec, 1, "$(field).theta"))
    elseif dkey in ("tdist", "t_dist", "t")
        return _DIST_MOD.TDist(_jprior_num(item, (:df, :nu), pvec, 1, "$(field).df"))
    end
    throw(FrdcError("usage/invalid-prior-dist", "Unsupported prior distribution '$(dist_raw)'."; exit_code = 2, field = "$(field).dist", got = string(dist_raw)))
end

function _build_joint_prior_item(item::AbstractDict, field::AbstractString)::MEM.JointPrior{Float64}
    raw_ps = _jget(item, :params, _jget(item, :param_names, nothing))
    (raw_ps isa AbstractVector && !isempty(raw_ps)) || throw(FrdcError("usage/invalid-prior", "Joint prior '$(field)' requires non-empty 'params'."; exit_code = 2, field = "$(field).params"))
    pnames = Symbol[Symbol(strip(string(x))) for x in raw_ps]
    dkey = lowercase(replace(strip(string(_jget(item, :dist, _jget(item, :distribution, "MvNormal")))), "-" => "_"))
    dkey in ("mvnormal", "mv_normal") || throw(FrdcError("usage/invalid-prior-dist", "Unsupported multivariate prior '$(dkey)'."; exit_code = 2, field = "$(field).dist", expected = "MvNormal", got = dkey))
    mu_raw = _jget(item, :mean, _jget(item, :mu, nothing))
    mu_raw isa AbstractVector || throw(FrdcError("usage/invalid-prior", "MvNormal prior '$(field)' requires 'mean' vector."; exit_code = 2, field = "$(field).mean"))
    mu = Float64[_jfloat(x, "$(field).mean") for x in mu_raw]
    cov_m = _jmatrix_float(_jget(item, :cov, _jget(item, :Sigma, nothing)), "$(field).cov")
    lo_raw, hi_raw = _jget(item, :lower, nothing), _jget(item, :upper, nothing)
    lo = lo_raw === nothing ? nothing : (lo_raw isa Real ? fill(Float64(lo_raw), length(pnames)) : Float64[_jfloat(x, "$(field).lower") for x in lo_raw])
    hi = hi_raw === nothing ? nothing : (hi_raw isa Real ? fill(Float64(hi_raw), length(pnames)) : Float64[_jfloat(x, "$(field).upper") for x in hi_raw])
    return MEM.JointPrior(pnames, _DIST_MOD.MvNormal(mu, cov_m); lower = lo, upper = hi)
end

function _record_prior_bounds!(lowers::Dict{Symbol,Float64}, uppers::Dict{Symbol,Float64}, pnm::Symbol, item::AbstractDict, field::AbstractString)::Nothing
    if _jhas(item, :bounds)
        lo, hi = _jbounds(_jget(item, :bounds), -Inf, Inf, "$(field).bounds")
        isfinite(lo) && (lowers[pnm] = lo)
        isfinite(hi) && (uppers[pnm] = hi)
    end
    _jhas(item, :lower) && _jget(item, :lower) !== nothing && (lowers[pnm] = _jfloat(_jget(item, :lower), "$(field).lower"))
    _jhas(item, :upper) && _jget(item, :upper) !== nothing && (uppers[pnm] = _jfloat(_jget(item, :upper), "$(field).upper"))
    return nothing
end

"""
    build_priors_from_json(spec::AbstractDict) -> MEM.PriorSpec{Float64} (or MEM.JointPrior{Float64})

Construct a `MacroEconometricModels.PriorSpec{Float64}` combining univariate
marginals (with exact truncation bounds) and optional multivariate `JointPrior`
blocks from pure JSON. Returns `MEM.JointPrior{Float64}` when `"kind": "joint"`.
"""
function build_priors_from_json(spec::AbstractDict)
    return try
        lowercase(strip(string(_jget(spec, :kind, "")))) == "joint" && return _build_joint_prior_item(spec, "priors")
        entries = Pair{Symbol,_DIST_MOD.UnivariateDistribution}[]
        lowers, uppers = Dict{Symbol,Float64}(), Dict{Symbol,Float64}()
        joints = MEM.JointPrior{Float64}[]
        if _jhas(spec, :marginals) || _jhas(spec, :priors) || _jhas(spec, :joints)
            raw_m = _jget(spec, :marginals, _jget(spec, :priors, Any[]))
            raw_m isa AbstractVector || throw(FrdcError("usage/invalid-prior", "'marginals'/'priors' must be a JSON array."; exit_code = 2, field = "marginals"))
            for (i, item) in enumerate(raw_m)
                item isa AbstractDict || throw(FrdcError("usage/invalid-prior", "Marginal prior #$(i) must be an object."; exit_code = 2, field = "marginals[$(i)]"))
                pnm = _jreq_sym(item, (:param, :name), "marginals[$(i)].param")
                push!(entries, pnm => _build_univariate_prior(item, "marginals[$(i)]"))
                _record_prior_bounds!(lowers, uppers, pnm, item, "marginals[$(i)]")
            end
            for (i, jitem) in enumerate(something(_jget(spec, :joints, nothing), Any[]))
                jitem isa AbstractDict || throw(FrdcError("usage/invalid-prior", "Joint prior #$(i) must be an object."; exit_code = 2, field = "joints[$(i)]"))
                push!(joints, _build_joint_prior_item(jitem, "joints[$(i)]"))
            end
        else
            for k in sort!(String[string(kk) for kk in keys(spec)])
                item = haskey(spec, k) ? spec[k] : spec[Symbol(k)]
                item isa AbstractDict || throw(FrdcError("usage/invalid-prior", "Prior for '$(k)' must be an object."; exit_code = 2, field = "priors.$(k)"))
                pnm = Symbol(strip(k))
                push!(entries, pnm => _build_univariate_prior(item, "priors.$(k)"))
                _record_prior_bounds!(lowers, uppers, pnm, item, "priors.$(k)")
            end
        end
        MEM.PriorSpec(entries; lower = lowers, upper = uppers, joints = joints)
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.priors"))
    end
end

function _validate_and_coerce_opts(
    opts::AbstractDict, valid_kws::Tuple, prefix::AbstractString,
    sym_keys::Tuple, int_keys::Tuple, bool_keys::Tuple,
    symvec_keys::Tuple = (), custom_hints::Dict{Symbol,Tuple{String,String}} = Dict{Symbol,Tuple{String,String}}();
    user_opts::AbstractDict = opts,
)::Vector{Pair{Symbol,Any}}
    out = Pair{Symbol,Any}[]
    for (raw_k, raw_v) in opts
        ksym = Symbol(strip(string(raw_k)))
        if !(ksym in valid_kws)
            bad_key = _escape_json_pointer_token(string(raw_k))
            if haskey(custom_hints, ksym)
                target_kw, hint_msg = custom_hints[ksym]
                patch = if !_jhas(user_opts, Symbol(target_kw))
                    Dict{String,Any}[
                        Dict{String,Any}(
                            "op" => "move",
                            "from" => "/params/$(prefix)_opts/$(bad_key)",
                            "path" => "/params/$(prefix)_opts/$(_escape_json_pointer_token(target_kw))",
                        ),
                    ]
                else
                    Dict{String,Any}[Dict{String,Any}("op" => "remove", "path" => "/params/$(prefix)_opts/$(bad_key)")]
                end
                throw(FrdcError("usage/invalid-$(prefix)-option", hint_msg; exit_code = 2, retryable = true, field = "$(prefix)_opts.$(ksym)", expected = target_kw, got = string(ksym), fix_hint = hint_msg, suggested_patch = patch))
            end
            raw_best = _closest_candidate(string(ksym), valid_kws)
            best = (raw_best !== nothing && _edit_distance(string(ksym), raw_best) <= max(3, cld(length(string(ksym)), 2))) ? raw_best : nothing
            patch = if best !== nothing && !_jhas(user_opts, Symbol(best))
                Dict{String,Any}[
                    Dict{String,Any}(
                        "op" => "move",
                        "from" => "/params/$(prefix)_opts/$(bad_key)",
                        "path" => "/params/$(prefix)_opts/$(_escape_json_pointer_token(best))",
                    ),
                ]
            else
                Dict{String,Any}[Dict{String,Any}("op" => "remove", "path" => "/params/$(prefix)_opts/$(bad_key)")]
            end
            throw(FrdcError("usage/invalid-$(prefix)-option", "Unsupported $(prefix) option ':$(ksym)'."; exit_code = 2, retryable = true, field = "$(prefix)_opts.$(ksym)", expected = join(string.(valid_kws), ", "), got = string(ksym), fix_hint = best === nothing ? "Valid options: $(join(string.(valid_kws), ", "))." : "Did you mean '$(best)'? Valid options: $(join(string.(valid_kws), ", ")).", suggested_patch = patch))
        end
        val = if raw_v === nothing
            nothing
        elseif ksym in sym_keys
            Symbol(lowercase(replace(strip(string(raw_v)), "-" => "_")))
        elseif ksym in int_keys
            _jint(raw_v, "$(prefix)_opts.$(ksym)")
        elseif ksym in bool_keys
            _jbool(raw_v, "$(prefix)_opts.$(ksym)")
        elseif ksym in symvec_keys
            raw_v isa AbstractVector || throw(FrdcError("usage/invalid-$(prefix)-option", "Option ':$(ksym)' must be an array of strings."; exit_code = 2, field = "$(prefix)_opts.$(ksym)"))
            Symbol[Symbol(strip(string(x))) for x in raw_v]
        elseif ksym === :lambda && raw_v isa AbstractString
            lowercase(strip(String(raw_v))) == "auto" ? :auto : _jfloat(raw_v, "$(prefix)_opts.lambda")
        elseif ksym === :strategic_complementarity && raw_v isa AbstractVector
            Float64[_jfloat(x, "$(prefix)_opts.strategic_complementarity[$(i)]") for (i, x) in enumerate(raw_v)]
        else
            _jfloat(raw_v, "$(prefix)_opts.$(ksym)")
        end
        push!(out, ksym => val)
    end
    return out
end

"""
    build_solver(name::AbstractString, opts::AbstractDict=Dict{String,Any}()) -> MEM.AbstractSolver

Construct one of the 16 exported `MacroEconometricModels` v2.2.0 structural
solvers with strict option validation.
"""
function build_solver(name::AbstractString, opts::AbstractDict = Dict{String,Any}(); user_opts::AbstractDict = opts)::MEM.AbstractSolver
    key = lowercase(replace(strip(String(name)), "-" => "_"))
    return try
        if key in ("perturbation", "gensys", "klein", "blanchard_kahn", "bk", "sparse_klein")
            kws = _validate_and_coerce_opts(opts, (:order, :method), "solver", (:method,), (:order,), (); user_opts = user_opts)
            key != "perturbation" && !any(p -> p.first === :method, kws) && push!(kws, :method => (key == "bk" ? :blanchard_kahn : Symbol(key)))
            MEM.Perturbation(; kws...)
        elseif key == "egm"
            MEM.EGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol), "solver", (), (:max_iter,), (); user_opts = user_opts)...)
        elseif key == "two_asset_egm"
            MEM.TwoAssetEGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :howard_steps), "solver", (), (:max_iter, :howard_steps), (); user_opts = user_opts)...)
        elseif key == "dcegm"
            MEM.DCEGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol), "solver", (), (:max_iter,), (); user_opts = user_opts)...)
        elseif key == "howard_vfi"
            MEM.HowardVFI(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :howard_steps), "solver", (), (:max_iter, :howard_steps), (); user_opts = user_opts)...)
        elseif key in ("upwind_hjb", "hjb")
            MEM.UpwindHJB(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :dt), "solver", (), (:max_iter,), (); user_opts = user_opts)...)
        elseif key == "lifecycle_egm"
            MEM.LifeCycleEGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol), "solver", (), (:max_iter,), (); user_opts = user_opts)...)
        elseif key == "ssj"
            MEM.SSJ(; _validate_and_coerce_opts(opts, (:T_horizon, :n_reduced, :unknowns, :targets, :shocks, :eps, :endogenous_gain, :ri_tol, :ri_max_iter), "solver", (), (:T_horizon, :n_reduced, :ri_max_iter), (:endogenous_gain,), (:unknowns, :targets, :shocks); user_opts = user_opts)...)
        elseif key in ("reiter", "winberry")
            kws = _validate_and_coerce_opts(opts, (:n_reduced, :hh_solver, :distribution, :n_moments, :n_quad), "solver", (:hh_solver, :distribution), (:n_reduced, :n_moments, :n_quad), (); user_opts = user_opts)
            key == "winberry" && !any(p -> p.first === :distribution, kws) && push!(kws, :distribution => :winberry)
            MEM.Reiter(; kws...)
        elseif key in ("krusell_smith", "ks")
            tb_sym = Symbol("T_" * "burn")
            norm_opts = Dict{Symbol,Any}()
            for (k, v) in opts
                ks = Symbol(strip(string(k)))
                norm_opts[(ks === :burnin || ks === :burn) ? tb_sym : ks] = v
            end
            MEM.KrusellSmith(; _validate_and_coerce_opts(norm_opts, (:T_sim, tb_sym, :max_outer, :seed), "solver", (), (:T_sim, tb_sym, :max_outer, :seed), ())...)
        elseif key in ("projection", "chebyshev")
            MEM.Projection(; _validate_and_coerce_opts(opts, (:degree, :max_iter, :tol), "solver", (), (:degree, :max_iter), (); user_opts = user_opts)...)
        elseif key in ("pfi", "time_iteration")
            MEM.PFI(; _validate_and_coerce_opts(opts, (:degree, :damping, :max_iter, :tol), "solver", (), (:degree, :max_iter), (); user_opts = user_opts)...)
        elseif key == "vfi"
            MEM.VFI(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :howard_steps), "solver", (), (:max_iter, :howard_steps), (); user_opts = user_opts)...)
        elseif key in ("rational_inattention", "ri")
            MEM.RationalInattention(; _validate_and_coerce_opts(opts, (:strategic_complementarity, :horizon, :method, :ma_trunc, :tol, :max_iter, :anderson_m), "solver", (:method,), (:horizon, :ma_trunc, :max_iter, :anderson_m), (); user_opts = user_opts)...)
        elseif key in ("sticky_info", "stickyinfo")
            MEM.StickyInfo(; _validate_and_coerce_opts(opts, (:method, :max_lag, :state_trunc, :trunc, :likelihood, :fire_method), "solver", (:method, :likelihood, :fire_method), (:max_lag, :state_trunc, :trunc), (); user_opts = user_opts)...)
        elseif key in ("dispersed_info", "dispersedinfo")
            MEM.DispersedInfo(; _validate_and_coerce_opts(opts, (:ma_trunc, :tol, :max_iter, :anderson_m, :fire_method), "solver", (:fire_method,), (:ma_trunc, :max_iter, :anderson_m), (); user_opts = user_opts)...)
        else
            best = _closest_candidate(key, _SOLVER_CANONICAL_NAMES)
            patch = best === nothing ? nothing : Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/solver", "value" => best)]
            throw(FrdcError("usage/unknown-solver", "Unknown structural solver '$(name)'."; exit_code = 2, retryable = true, field = "solver", expected = join(_SOLVER_CANONICAL_NAMES, ", "), got = String(name), fix_hint = best === nothing ? "Specify a valid structural solver." : "Did you mean '$(best)'?", suggested_patch = patch))
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.solve"))
    end
end

function _validate_weighting_opt(kws::Vector{Pair{Symbol,Any}})::Nothing
    for (k, v) in kws
        if k === :weighting && !(v in _MOMENT_WEIGHTING_SCHEMES)
            best = _closest_candidate(string(v), _MOMENT_WEIGHTING_SCHEMES)
            patch = best === nothing ? nothing : Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/estimator_opts/weighting", "value" => best)]
            throw(FrdcError(
                "usage/invalid-estimator-option",
                "Unsupported weighting scheme ':$(v)'.";
                exit_code = 2,
                retryable = true,
                field = "estimator_opts.weighting",
                expected = join(string.(_MOMENT_WEIGHTING_SCHEMES), ", "),
                got = string(v),
                fix_hint = "Valid weighting schemes: $(join(string.(_MOMENT_WEIGHTING_SCHEMES), ", ")).",
                suggested_patch = patch,
            ))
        end
    end
    return nothing
end

"""
    build_estimator(name::AbstractString, opts::AbstractDict=Dict{String,Any}()) -> MEM.AbstractEstimator

Construct one of the 10 exported `MacroEconometricModels` v2.2.0 structural
estimators, honoring `HMC` / `NUTS` (`burnin`), `SMC` (`n_smc`), `SMC2`
(`n_smc`, `n_particles`), and `DSGEVAR` (`n_particles`).
"""
function build_estimator(name::AbstractString, opts::AbstractDict = Dict{String,Any}())::MEM.AbstractEstimator
    key = lowercase(replace(strip(String(name)), "-" => "_"))
    return try
        if key == "mle"
            MEM.MLE(; _validate_and_coerce_opts(opts, (:optimizer, :transform, :f_reltol, :max_iter), "estimator", (:optimizer,), (:max_iter,), (:transform,))...)
        elseif key in ("rwmh", "mh")
            MEM.RWMH(; _validate_and_coerce_opts(opts, (:n_draws, :burnin, :n_chains, :keep_burnin, :proposal, :proposal_scale, :adapt_interval, :transform), "estimator", (:proposal,), (:n_draws, :burnin, :n_chains, :adapt_interval), (:keep_burnin, :transform))...)
        elseif key == "hmc"
            hints = Dict{Symbol,Tuple{String,String}}(:n_warmup => ("burnin", "HMC uses 'burnin' for warmup draws (replace 'n_warmup' with 'burnin')."))
            MEM.HMC(; _validate_and_coerce_opts(opts, (:n_draws, :burnin, :n_chains, :step_size, :n_leapfrog, :adapt_step_size, :adapt_delta, :mass_matrix, :keep_burnin), "estimator", (:mass_matrix,), (:n_draws, :burnin, :n_chains, :n_leapfrog), (:adapt_step_size, :keep_burnin), (), hints)...)
        elseif key == "nuts"
            hints = Dict{Symbol,Tuple{String,String}}(:n_warmup => ("burnin", "NUTS uses 'burnin' for warmup draws (replace 'n_warmup' with 'burnin')."))
            MEM.NUTS(; _validate_and_coerce_opts(opts, (:n_draws, :burnin, :n_chains, :step_size, :adapt_delta, :max_tree_depth, :mass_matrix, :keep_burnin), "estimator", (:mass_matrix,), (:n_draws, :burnin, :n_chains, :max_tree_depth), (:keep_burnin,), (), hints)...)
        elseif key == "smc"
            hints = Dict{Symbol,Tuple{String,String}}(:n_particles => ("n_smc", "SMC uses 'n_smc' (not 'n_particles'); use 'smc2' for nested particle filtering."))
            MEM.SMC(; _validate_and_coerce_opts(opts, (:n_smc, :n_mh_steps, :ess_target, :n_blocks, :max_stages, :min_dphi), "estimator", (), (:n_smc, :n_mh_steps, :n_blocks, :max_stages), (), (), hints)...)
        elseif key == "smc2"
            MEM.SMC2(; _validate_and_coerce_opts(opts, (:n_smc, :n_particles, :n_mh_steps, :ess_target, :n_blocks, :delayed_acceptance, :n_screen, :max_stages, :min_dphi), "estimator", (), (:n_smc, :n_particles, :n_mh_steps, :n_blocks, :n_screen, :max_stages), (:delayed_acceptance,))...)
        elseif key in ("dsge_var", "dsgevar")
            hints = Dict{Symbol,Tuple{String,String}}(:n_smc => ("n_particles", "DSGEVAR uses 'n_particles' (not 'n_smc') when method=:smc."))
            MEM.DSGEVAR(; _validate_and_coerce_opts(opts, (:p, :lambda, :method, :include_intercept, :measurement_jitter, :n_draws, :burnin, :n_particles, :step_scale), "estimator", (:method,), (:p, :n_draws, :burnin, :n_particles), (:include_intercept,), (), hints)...)
        elseif key in ("irf_matching", "irfmatching")
            kws = _validate_and_coerce_opts(opts, (:horizon, :weighting, :optimizer, :max_iter), "estimator", (:weighting, :optimizer), (:horizon, :max_iter), ())
            _validate_weighting_opt(kws)
            MEM.IRFMatching(; kws...)
        elseif key == "smm"
            kws = _validate_and_coerce_opts(opts, (:n_sim, :T_sim, :n_lags, :burn, :weighting, :optimizer, :max_iter), "estimator", (:weighting, :optimizer), (:n_sim, :T_sim, :n_lags, :burn, :max_iter), ())
            _validate_weighting_opt(kws)
            MEM.SMM(; kws...)
        elseif key in ("analytical_gmm", "analyticalgmm", "gmm")
            kws = _validate_and_coerce_opts(opts, (:n_lags, :weighting, :optimizer, :max_iter), "estimator", (:weighting, :optimizer), (:n_lags, :max_iter), ())
            _validate_weighting_opt(kws)
            MEM.AnalyticalGMM(; kws...)
        else
            best = _closest_candidate(key, _ESTIMATOR_CANONICAL_NAMES)
            patch = best === nothing ? nothing : Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/estimator", "value" => best)]
            throw(FrdcError("usage/unknown-estimator", "Unknown structural estimator '$(name)'."; exit_code = 2, retryable = true, field = "estimator", expected = join(_ESTIMATOR_CANONICAL_NAMES, ", "), got = String(name), fix_hint = best === nothing ? "Specify a valid structural estimator." : "Did you mean '$(best)'?", suggested_patch = patch))
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.estimate"))
    end
end

"""
    build_nonlinear_filter(name::AbstractString, opts::AbstractDict=Dict{String,Any}())

Construct one of the 4 exported `MacroEconometricModels` v2.2.0 nonlinear DSGE
likelihood filters (`InversionFilter`, `QuadraticKalmanFilter`,
`CubicKalmanFilter`, `TemperedParticleFilter`) with strict option validation.
"""
function build_nonlinear_filter(name::AbstractString, opts::AbstractDict = Dict{String,Any}())
    key = lowercase(replace(strip(String(name)), "-" => "_"))
    return try
        if key in ("inversion", "inversion_filter")
            MEM.InversionFilter(; _validate_and_coerce_opts(opts, (:tol, :max_iter, :damping, :init_state), "filter", (:init_state,), (:max_iter,), ())...)
        elseif key in ("qkf", "quadratic_kalman", "quadratic_kalman_filter")
            MEM.QuadraticKalmanFilter(; _validate_and_coerce_opts(opts, (:init, :jitter), "filter", (:init,), (), ())...)
        elseif key in ("ckf", "cubic_kalman", "cubic_kalman_filter")
            MEM.CubicKalmanFilter(; _validate_and_coerce_opts(opts, (:init, :n_gh, :jitter), "filter", (:init,), (:n_gh,), ())...)
        elseif key in ("tpf", "tempered_particle", "tempered_particle_filter")
            MEM.TemperedParticleFilter(; _validate_and_coerce_opts(opts, (:n_particles, :r_star, :n_mh_steps, :c_init, :target_acc, :max_stages), "filter", (), (:n_particles, :n_mh_steps, :max_stages), ())...)
        else
            best = _closest_candidate(key, _NONLINEAR_FILTER_CANONICAL_NAMES)
            patch = best === nothing ? nothing : Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/filter", "value" => best)]
            throw(FrdcError("usage/unknown-filter", "Unknown nonlinear DSGE filter '$(name)'."; exit_code = 2, retryable = true, field = "filter", expected = join(_NONLINEAR_FILTER_CANONICAL_NAMES, ", "), got = String(name), fix_hint = best === nothing ? "Specify a valid nonlinear filter (inversion, qkf, ckf, tpf)." : "Did you mean '$(best)'?", suggested_patch = patch))
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.filter"))
    end
end

const _OCCBIN_PARAM_BOUND_RE = r"^([-+]?)([A-Za-z_][A-Za-z0-9_]*)$"

function _parse_occbin_bound_rhs(raw)
    (raw isa Real && !(raw isa Bool) && isfinite(Float64(raw))) && return Float64(raw)
    if raw isa AbstractString
        s = strip(String(raw)); low = lowercase(s)
        if !(low in ("inf", "+inf", "-inf", "nan", "+nan", "-nan"))
            num = tryparse(Float64, s)
            num !== nothing && isfinite(num) && return num
            m = match(_OCCBIN_PARAM_BOUND_RE, s)
            m !== nothing && return (m.captures[1] == "-" ? Expr(:call, :-, Symbol(m.captures[2])) : Symbol(m.captures[2]))
        end
    end
    throw(FrdcError("usage/invalid-type", "Constraint bound '$(raw)' must be a finite number or parameter name.";
        exit_code = 2, retryable = true, field = "constraint", got = string(raw)))
end

function _se_json_num_array(arr, field::String; matrix_only::Bool = false)
    if !(arr isa AbstractVector) || isempty(arr)
        throw(FrdcError("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a non-empty numeric array.";
            exit_code = 2, retryable = true, field = field))
    end
    if arr[1] isa AbstractVector
        if arr[1][1] isa AbstractVector
            matrix_only && throw(FrdcError("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a 2D numeric matrix.";
                exit_code = 2, retryable = true, field = field))
            return Float64[Float64(arr[i][j][k]) for i in 1:length(arr), j in 1:length(arr[1]), k in 1:length(arr[1][1])]
        end
        return Float64[Float64(arr[i][j]) for i in 1:length(arr), j in 1:length(arr[1])]
    end
    matrix_only && throw(FrdcError("usage/invalid-type", "Parameter '--$(replace(field, "_" => "-"))' must be a 2D numeric matrix.";
        exit_code = 2, retryable = true, field = field))
    return Float64[Float64(x) for x in arr]
end

function _resolve_estimation_moments(ref, ctx::ExecutionContext; matrix_only::Bool = false, field::String = "moments")
    ref === nothing && return nothing
    ref isa AbstractDict && return _se_json_num_array(get(ref, "values", get(ref, "matrix", nothing)), field; matrix_only = matrix_only)
    s = strip(String(ref))
    isempty(s) && return nothing
    if startswith(s, "[") || startswith(s, "{")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch ex
            throw(FrdcError("usage/invalid-json", "Invalid JSON for '--$(replace(field, "_" => "-"))': $(sprint(showerror, ex))";
                exit_code = 2, retryable = true, field = field))
        end
        return _se_json_num_array(parsed isa AbstractDict ? get(parsed, "values", get(parsed, "matrix", nothing)) : parsed, field; matrix_only = matrix_only)
    elseif matrix_only && any(ext -> endswith(lowercase(s), ext), (".csv", ".tsv", ".json"))
        return load_matrix_input(s; ctx = ctx)[1]
    end
    obj = load_handle(s; ctx = ctx)
    if matrix_only
        obj isa AbstractMatrix{<:Real} && return Matrix{Float64}(obj)
        obj isa MEM.TimeSeriesData && return Matrix{Float64}(obj.data)
        throw(FrdcError("spec/wrong-handle-type", "Handle '--moments-vcov' must be a numeric Matrix, got $(nameof(typeof(obj))).";
            exit_code = 4, retryable = false, field = field))
    end
    (obj isa MEM.ImpulseResponse || obj isa MEM.LPImpulseResponse || obj isa MEM.BayesianImpulseResponse) && return obj
    obj isa AbstractArray{<:Real} && return Float64.(obj)
    obj isa MEM.TimeSeriesData && return Matrix{Float64}(obj.data)
    throw(FrdcError("spec/wrong-handle-type",
        "Handle '--moments' must be an ImpulseResponse, LPImpulseResponse, BayesianImpulseResponse, or numeric Array, got $(nameof(typeof(obj))).";
        exit_code = 4, retryable = false, field = field))
end

# --- Shared structural v2.2.0 helpers (keeps structural_{solve,empirical}.jl <= 800 LOC) ---

function _ss_build_solver_desc()::String
    return "Solver name: linear shortcuts (auto, gensys, klein, blanchard_kahn), alias (ri), and all 16 canonical solvers (" *
           join(_SOLVER_CANONICAL_NAMES, ", ") * ")."
end

function _ss_parse_sc_param(raw)
    raw === nothing && return nothing
    raw isa Real && !(raw isa Bool) && return _jfloat(raw, "strategic_complementarity")
    if raw isa AbstractVector
        isempty(raw) && throw(FrdcError("usage/invalid-type", "Parameter '--strategic-complementarity' cannot be empty."; exit_code = 2, field = "strategic_complementarity"))
        return Float64[_jfloat(x, "strategic_complementarity[$(i)]") for (i, x) in enumerate(raw)]
    elseif raw isa AbstractString
        s = strip(String(raw))
        isempty(s) && return nothing
        if startswith(s, "[")
            parsed = try _materialize_json(JSON3.read(s)) catch ex
                throw(FrdcError("usage/invalid-json", "Invalid JSON for '--strategic-complementarity': $(sprint(showerror, ex))"; exit_code = 2, field = "strategic_complementarity"))
            end
            return _ss_parse_sc_param(parsed)
        end
        return _jfloat(s, "strategic_complementarity")
    end
    throw(FrdcError("usage/invalid-type", "Parameter '--strategic-complementarity' must be a number or numeric JSON array."; exit_code = 2, field = "strategic_complementarity", got = human_json_type(raw)))
end

function _ss_validate_simulate_flags(obj, params::Dict{Symbol,Any}, n_per::Int, burn::Int)::Vector{String}
    warns = String[]
    tname = string(nameof(typeof(obj)))
    if obj isa MEM.DynamicRISolution
        n_per != 100 && push!(warns, "--periods=$(n_per) is ignored for DynamicRISolution (uses transition horizon).")
        burn != 0 && push!(warns, "--burn=$(burn) is ignored for DynamicRISolution.")
    elseif obj isa MEM.BayesianDSGE
        burn != 0 && push!(warns, "--burn=$(burn) is ignored for BayesianDSGE.")
    end
    if params[:antithetic] === true && !(obj isa MEM.PerturbationSolution)
        push!(warns, "--antithetic is only supported on PerturbationSolution; ignored for $(tname).")
    end
    is_info_sol = obj isa MEM.StickyInfoSolution || obj isa MEM.DispersedInfoSolution || obj isa MEM.GERISolution
    if params[:levels] === true && !is_info_sol
        push!(warns, "--levels is only supported on Sticky/Dispersed/GE-RI solutions; ignored for $(tname).")
    end
    return warns
end

_se_is_ri_econ(obj)::Bool = obj isa MEM.Economy && isempty(obj.ir.agents) && (try MEM._has_ri_spec(obj) catch; false end)

function _se_should_use_estimate_ri(econ_obj, params::Dict{Symbol,Any}, est_opts::Dict{String,Any})::Bool
    _se_is_ri_econ(econ_obj) || return false
    params[:observe] !== nothing && return false
    params[:moments] !== nothing && return false
    params[:problem_only] === true && return false
    params[:estimator] in (:mle, :rwmh) || return false
    has_ri_kw = any(k -> haskey(est_opts, k), ("estimate_param", "extra_params_init", "extra_param_names", "cov_type", "init_param"))
    return has_ri_kw || params[:priors] === nothing
end

function _se_run_estimate_ri(econ_obj::MEM.Economy, params::Dict{Symbol,Any}, est_opts::Dict{String,Any}, ctx::ExecutionContext)
    params[:data] === nothing && throw(FrdcError("usage/missing-required", "Parameter '--data' is required for direct RI estimation."; exit_code = 2, field = "data"))
    ts_data = load_timeseries_input(params[:data]; ctx = ctx, cols = params[:cols])
    kws = Pair{Symbol,Any}[
        :method => (params[:estimator] === :rwmh ? :bayes : :mle),
        :rng => ctx.rng,
    ]
    params[:measurement_error] !== nothing && push!(kws, :measurement_error => params[:measurement_error])
    for (k, v) in pairs(est_opts)
        ks = Symbol(replace(k, "-" => "_"))
        if ks in (:estimate_param, :cov_type) && v isa AbstractString
            push!(kws, ks => Symbol(lowercase(strip(v))))
        elseif ks in (:extra_params_init,) && v isa AbstractVector
            push!(kws, ks => Float64[_jfloat(x, "estimator_opts.$(ks)") for x in v])
        elseif ks === :extra_param_names && v isa AbstractVector
            push!(kws, ks => String[string(x) for x in v])
        elseif ks in (:n_draws, :burnin)
            push!(kws, ks => _jint(v, "estimator_opts.$(ks)"))
        elseif ks in (:init_param, :step_scale)
            push!(kws, ks => _jfloat(v, "estimator_opts.$(ks)"))
        elseif ks === :observables && v isa AbstractVector
            push!(kws, ks => String[string(x) for x in v])
        end
    end
    params[:theta0] isa AbstractVector && !any(p -> p.first === :extra_params_init, kws) &&
        push!(kws, :extra_params_init => Float64[_jfloat(x, "theta0") for x in params[:theta0]])
    params[:param_names] !== nothing && !any(p -> p.first === :extra_param_names, kws) &&
        push!(kws, :extra_param_names => String[strip(s) for s in params[:param_names]])
    params[:priors] !== nothing && push!(kws, :priors => _se_resolve_priors(params[:priors], ctx))
    return MEM.estimate_ri(econ_obj, ts_data; kws...)
end

function _ss_run_ri_transition(econ::MEM.Economy, sp, ss_obj, n_per::Int, opts::Dict{String,Any})
    kws = Pair{Symbol,Any}[:n_periods => n_per]
    ss_obj !== nothing && push!(kws, :ss => ss_obj)
    for (k, v) in pairs(opts)
        ks = Symbol(replace(k, "-" => "_"))
        ks in (:omega_path, :capacity_path, :tol, :max_iter, :damping) && push!(kws, ks => v)
    end
    return MEM.solve_ri_transition(econ, Matrix{Float64}(sp); kws...)
end

function _ss_sov_sim_table(res::NamedTuple)
    nr, np = res.y isa AbstractVector ? (length(res.y), 1) : size(res.y)
    return (t = repeat(collect(1:nr), np), path = repeat(collect(1:np); inner = nr),
            y = Float64.(vec(res.y)), c = Float64.(vec(res.c)), b = Float64.(vec(res.b)),
            q = Float64.(vec(res.q)), spread = Float64.(vec(res.spread)), tb_y = Float64.(vec(res.tb_y)),
            default_event = Bool.(vec(res.default_event)), in_autarky = Bool.(vec(res.in_autarky)))
end

function _ss_ri_sim_to_ts(nt::NamedTuple)
    mats, vnames = Matrix{Float64}[], String[]
    for (fld, prefix) in ((:states, "state"), (:beliefs, "belief"), (:actions, "action"))
        hasproperty(nt, fld) || continue
        M = getproperty(nt, fld)
        if M isa AbstractMatrix && size(M, 2) > 0
            push!(mats, Matrix{Float64}(M)); append!(vnames, String["$(prefix)_$(j)" for j in 1:size(M, 2)])
        end
    end
    return isempty(mats) ? nt : MEM.TimeSeriesData(hcat(mats...); varnames = vnames)
end

function _ss_collect_shannon(econ::MEM.Economy)
    names_c, units_c, bits_c, cost_c, noise_c = String[], String[], Any[], Any[], String[]
    seen = Set{Tuple{String,Symbol}}()
    function _add(lbl::String, info_obj)
        (info_obj isa MEM.Shannon && !((lbl, info_obj.units) in seen)) || return
        push!(seen, (lbl, info_obj.units)); push!(names_c, lbl); push!(units_c, string(info_obj.units))
        push!(bits_c, MEM.information_capacity_bits(info_obj)); push!(cost_c, info_obj.cost); push!(noise_c, string(info_obj.noise))
    end
    for d in econ.ir.information; _add(string(d.name), d.structure); end
    for b in econ.ir.blocks, d in b.information; _add(string(b.name, ".", d.name), d.structure); end
    for blk in econ.blocks
        bname = string(MEM.block_name(blk))
        hasproperty(blk, :info) && _add(bname, getproperty(blk, :info))
        hasproperty(blk, :information) && _add(bname, getproperty(blk, :information))
        if hasproperty(blk, :block)
            inner = getproperty(blk, :block)
            hasproperty(inner, :info) && _add(bname, getproperty(inner, :info))
            hasproperty(inner, :information) && _add(bname, getproperty(inner, :information))
        end
    end
    return (name = names_c, units = units_c, capacity_bits = bits_c, cost = cost_c, noise = noise_c)
end

function _ss_parse_constraint(item, econ, ss_obj)
    expr = if item isa AbstractString
        m = match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:\[\s*t\s*\])?\s*(>=|<=)\s*([-+]?(?:[0-9]*\.?[0-9]+(?:[eE][-+]?[0-9]+)?|[A-Za-z_][A-Za-z0-9_]*))\s*$", String(item))
        m === nothing && throw(FrdcError("usage/invalid-type", "Constraint '$(item)' must match '<var>[t] >= <bound>' or '<var>[t] <= <bound>'."; exit_code = 2, field = "constraint", got = String(item)))
        Expr(:call, m.captures[2] == ">=" ? :(>=) : :(<=), Expr(:ref, Symbol(m.captures[1]), :t), _parse_occbin_bound_rhs(m.captures[3]))
    elseif item isa AbstractDict
        v_raw, b_raw = get(item, "variable", get(item, "var", nothing)), get(item, "bound", nothing)
        op_raw = lowercase(strip(string(get(item, "op", get(item, "direction", ">=")))))
        (v_raw === nothing || b_raw === nothing) && throw(FrdcError("usage/missing-required", "Constraint object requires 'variable' and 'bound'."; exit_code = 2, field = "constraint"))
        op_s = op_raw in (">=", "geq", "ge", "floor") ? :(>=) : op_raw in ("<=", "leq", "le", "ceiling") ? :(<=) :
               throw(FrdcError("usage/invalid-choice", "Invalid constraint operator '$(op_raw)'."; exit_code = 2, field = "constraint", expected = ">=, <=, geq, leq", got = op_raw))
        Expr(:call, op_s, Expr(:ref, Symbol(v_raw), :t), _parse_occbin_bound_rhs(b_raw))
    else
        throw(FrdcError("usage/invalid-type", "Constraint entry must be a JSON object or '<var>[t] >= <bound>' string."; exit_code = 2, field = "constraint"))
    end
    return ss_obj === nothing ? MEM.parse_constraint(expr, econ) : MEM.parse_constraint(expr, econ; ss = ss_obj)
end

const _SS_LINEAR_DET_BOOL_OPTS = ("allow_indeterminate", "check_determinacy", "strict", "silent")
const _SS_CAPITAL_TIMING_CHOICES = ("auto", "end_of_period", "predetermined")

function _ss_compatible_solvers(obj)::Tuple{Vector{String},String}
    if obj isa MEM.Economy
        if any(b -> b isa MEM.EndogenousPricingBlock, obj.blocks)
            return (String["howard_vfi"], "howard_vfi")
        elseif any(b -> b isa MEM.AbstractAgentBlock, obj.blocks)
            return (String["ssj", "reiter", "krusell_smith"], "ssj")
        elseif _se_is_ri_econ(obj)
            return (String["rational_inattention"], "rational_inattention")
        elseif (try MEM._has_sticky_info_spec(obj) catch; false end)
            return (String["sticky_info"], "sticky_info")
        elseif (try MEM._has_dispersed_info_spec(obj) catch; false end)
            return (String["dispersed_info"], "dispersed_info")
        elseif (try MEM._has_ge_ri_spec(obj) catch; false end)
            return (String["rational_inattention"], "rational_inattention")
        end
        return (String["gensys", "klein", "blanchard_kahn", "perturbation", "projection", "pfi", "vfi"], "perturbation")
    end
    return (String["auto"], "auto")
end

function _ss_check_solver_compat(obj, slv_raw::AbstractString, solver::MEM.AbstractSolver)::Nothing
    hasmethod(MEM.solve, Tuple{typeof(obj),typeof(solver)}) && return nothing
    valid_solvers, rec = _ss_compatible_solvers(obj)
    expected_str = join(valid_solvers, ", ")
    tname = string(nameof(typeof(obj)))
    throw(FrdcError(
        "spec/invalid",
        "Solver '$(slv_raw)' is not compatible with $(tname).";
        exit_code = 4,
        retryable = true,
        field = "solver",
        expected = expected_str,
        got = String(slv_raw),
        fix_hint = "Use a compatible solver for $(tname) (recommended: --solver $(rec); valid: $(expected_str)).",
        suggested_patch = Dict{String,Any}[
            Dict{String,Any}("op" => "replace", "path" => "/params/solver", "value" => rec),
        ],
        schema_ref = "frdc://schema/structural.solve",
    ))
end

const _SS_PERTURBATION_ALIASES = ("perturbation", "gensys", "klein", "blanchard_kahn", "bk", "sparse_klein")

function _ss_extract_solve_extra!(
    slv_opts::Dict{String,Any}, slv_raw::AbstractString, obj, sc_val, params::Dict{Symbol,Any},
)::Dict{String,Any}
    extra = Dict{String,Any}()
    if slv_raw in _SS_PERTURBATION_ALIASES
        slv_raw == "perturbation" && !haskey(slv_opts, "order") && (slv_opts["order"] = params[:order])
        eff_order = haskey(slv_opts, "order") ? _jint(slv_opts["order"], "solver_opts.order") : 1
        if eff_order == 1
            for k in _SS_LINEAR_DET_BOOL_OPTS
                haskey(slv_opts, k) && (extra[k] = _jbool(pop!(slv_opts, k), "solver_opts.$(k)"))
            end
        end
    elseif slv_raw in ("reiter", "winberry")
        if haskey(slv_opts, "capital_timing")
            ct_raw = pop!(slv_opts, "capital_timing")
            if !(ct_raw isa AbstractString || ct_raw isa Symbol)
                throw(FrdcError(
                    "usage/invalid-solver-option",
                    "Option ':capital_timing' must be one of: $(join(_SS_CAPITAL_TIMING_CHOICES, ", ")).";
                    exit_code = 2, retryable = true, field = "solver_opts.capital_timing",
                    expected = join(_SS_CAPITAL_TIMING_CHOICES, ", "), got = human_json_type(ct_raw),
                    schema_ref = "frdc://schema/structural.solve",
                ))
            end
            ct_str = lowercase(replace(strip(string(ct_raw)), "-" => "_"))
            if !(ct_str in _SS_CAPITAL_TIMING_CHOICES)
                best = _closest_candidate(ct_str, _SS_CAPITAL_TIMING_CHOICES)
                patch = best === nothing ? nothing : Dict{String,Any}[
                    Dict{String,Any}("op" => "replace", "path" => "/params/solver_opts/capital_timing", "value" => best),
                ]
                throw(FrdcError(
                    "usage/invalid-solver-option",
                    "Invalid 'capital_timing' value '$(ct_raw)' for Reiter solver.";
                    exit_code = 2, retryable = true, field = "solver_opts.capital_timing",
                    expected = join(_SS_CAPITAL_TIMING_CHOICES, ", "), got = string(ct_raw),
                    fix_hint = best === nothing ?
                        "Valid capital_timing values: $(join(_SS_CAPITAL_TIMING_CHOICES, ", "))." :
                        "Did you mean '$(best)'? Valid values: $(join(_SS_CAPITAL_TIMING_CHOICES, ", ")).",
                    suggested_patch = patch,
                    schema_ref = "frdc://schema/structural.solve",
                ))
            end
            extra["capital_timing"] = Symbol(ct_str)
        end
    elseif slv_raw in ("rational_inattention", "ri")
        sc_val !== nothing && !haskey(slv_opts, "strategic_complementarity") && (slv_opts["strategic_complementarity"] = sc_val)
        params[:horizon] !== nothing && !haskey(slv_opts, "horizon") && (slv_opts["horizon"] = params[:horizon])
    elseif slv_raw == "ssj"
        params[:horizon] !== nothing && !haskey(slv_opts, "T_horizon") && (slv_opts["T_horizon"] = params[:horizon])
        for k in ("observables", "exogenous", "params", "rho", "sigma")
            haskey(slv_opts, k) && (extra[k] = pop!(slv_opts, k))
        end
    elseif obj isa MEM.Economy && any(b -> b isa MEM.EndogenousPricingBlock, obj.blocks) && slv_raw == "howard_vfi"
        for k in ("mode", "damping", "init_horizon", "threaded")
            haskey(slv_opts, k) && (extra[k] = pop!(slv_opts, k))
        end
    end
    return extra
end

function _ss_solve_with_builder(obj, slv_raw::AbstractString, opts::Dict{String,Any}, sc_val, ss_obj, params::Dict{Symbol,Any})
    slv_opts = copy(opts)
    extra = _ss_extract_solve_extra!(slv_opts, slv_raw, obj, sc_val, params)
    solver = build_solver(slv_raw, slv_opts; user_opts = opts)
    _ss_check_solver_compat(obj, slv_raw, solver)
    kws = ss_obj === nothing ? Pair{Symbol,Any}[] : Pair{Symbol,Any}[:ss => ss_obj]
    !isempty(extra) && _ss_append_opts!(kws, extra)
    return MEM.solve(obj, solver; kws...)
end
