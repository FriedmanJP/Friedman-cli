# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

_rp_err(code::String, msg::String; field::Union{Nothing,String} = nothing, got = nothing, exit_code::Int = exit_code_for(code), retryable::Bool = exit_code == 2) =
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = retryable, field = field, got = got === nothing ? nothing : string(got)))

function _rp_check_conf_level(params::Dict{Symbol,Any})::Nothing
    cl = get(params, :conf_level, nothing)
    if cl !== nothing && (!isfinite(cl) || !(0.0 < cl < 1.0))
        throw(FrdcError("usage/out-of-range", "Parameter '--conf-level' must lie strictly in (0, 1) (got $(cl)).";
            exit_code = 2, retryable = true, field = "conf_level", expected = "0 < conf_level < 1", got = string(cl)))
    end
    return nothing
end

_rp_p(name::Symbol, ptype::Symbol; req::Bool = false, def = nothing, ch = nothing, desc::String = "", ukw::Union{Nothing,Symbol} = nothing) =
    ParamSpec(name; type = ptype, required = req, default = def, choices = ch, description = desc, upstream_kwarg = ukw)

function _rp_reg!(
    id::String, fn_sym::Symbol, handler::Function, params::Vector{ParamSpec},
    summary::String, tags::Vector{String};
    extra_ukw::Vector{Symbol} = Symbol[], acc::Bool = false, prod::Bool = true, plot::Bool = true,
)::Nothing
    ukw = Symbol[]
    for p in params
        p.upstream_kwarg !== nothing && !(p.upstream_kwarg in ukw) && push!(ukw, p.upstream_kwarg)
    end
    for kw in extra_ukw
        !(kw in ukw) && push!(ukw, kw)
    end
    register_op!(OpSpec(id, handler; pillar = :regression, summary = summary, params = params,
        upstream_fn = fn_sym, upstream_kwargs = ukw, accepts_handle = acc,
        produces_handle = prod, supports_plot = plot, tags = tags))
    return nothing
end

function _rp_load_panel(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return load_panel_input(params[:data]; ctx = ctx, id_col = params[:id_col],
        time_col = params[:time_col], cohort_col = get(params, :cohort_col, nothing))
end

function _rp_panel_params(; with_cohort::Bool = false)::Vector{ParamSpec}
    ps = ParamSpec[
        _rp_p(:data, :path; req = true, desc = "Panel dataset (.csv, .tsv, .json, .jld2 PanelData, :example, or \$node)."),
        _rp_p(:id_col, :string; desc = "Panel entity/group identifier column (inferred if omitted)."),
        _rp_p(:time_col, :string; desc = "Panel time identifier column (inferred if omitted)."),
    ]
    with_cohort && push!(ps, _rp_p(:cohort_col, :string; desc = "Optional treatment cohort column."))
    return ps
end

function _rp_parse_bounds(raw)::Union{Nothing,MEM.ParameterTransform}
    raw === nothing && return nothing
    (raw isa AbstractDict && haskey(raw, "lower") && haskey(raw, "upper")) ||
        _rp_err("usage/invalid-type", "Parameter '--bounds' must be a JSON object {\"lower\":[...],\"upper\":[...]}."; field = "bounds")
    _num(v, inf_val) = (v === nothing ? inf_val : (v isa AbstractString ? (lowercase(strip(v)) == "-inf" ? -Inf : (lowercase(strip(v)) == "inf" ? Inf : parse(Float64, strip(v)))) : Float64(v)))
    lo = Float64[_num(v, -Inf) for v in raw["lower"]]
    hi = Float64[_num(v, Inf) for v in raw["upper"]]
    return MEM.ParameterTransform(lo, hi)
end

function _rp_parse_pairs(raw, field::String)
    raw === nothing && return nothing
    raw isa AbstractString && lowercase(strip(raw)) == "auto" && return :auto
    raw isa AbstractVector || _rp_err("usage/invalid-type", "Expected array of [i, j] pairs for '$(field)'."; field = field)
    out = Tuple{Int,Int}[]
    for item in raw
        (item isa AbstractVector && length(item) == 2) || _rp_err("usage/invalid-type", "Each entry in '$(field)' must be a 2-element integer pair."; field = field)
        push!(out, (Int(item[1]), Int(item[2])))
    end
    return out
end

function _rp_parse_bw_auto(raw::String)
    s = lowercase(strip(raw))
    s == "auto" && return :auto
    iv = tryparse(Int, s)
    iv !== nothing && return iv
    fv = tryparse(Float64, s)
    fv !== nothing && return fv
    _rp_err("usage/invalid-type", "Bandwidth must be 'auto' or a number; got '$(raw)'."; field = "bandwidth", got = raw)
end

function _rp_json_mat(raw, field::String)::Matrix{Float64}
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector) ||
        _rp_err("usage/invalid-type", "Expected 2D JSON matrix for '$(field)'."; field = field)
    nr, nc = length(raw), length(raw[1])
    M = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        length(raw[i]) == nc || _rp_err("usage/invalid-type", "Ragged row $(i) in '$(field)'."; field = field)
        for j in 1:nc; M[i, j] = Float64(raw[i][j]); end
    end
    return M
end

function _rp_find_col(names::Vector{String}, sel::AbstractString, field::String)::Int
    idx = findfirst(==(sel), names)
    idx !== nothing && return idx
    p = tryparse(Int, strip(sel))
    (p !== nothing && 1 <= p <= length(names)) && return p
    throw(FrdcError("data/missing-column", "Column '$(sel)' not found."; exit_code = 3, field = field, expected = join(names, ", "), got = sel))
end

function _handle_panel_reg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rp_check_conf_level(params)
    pd = _rp_load_panel(params, ctx)
    indep = isempty(params[:indepvars]) ? String[v for v in pd.varnames if v != params[:depvar]] : params[:indepvars]
    if !isempty(indep)
        x_idx = Int[_rp_find_col(pd.varnames, c, "indepvars") for c in indep]
        raw_X = Matrix{Float64}(pd.data[:, x_idx])
        good = Bool[all(isfinite, @view raw_X[i, :]) for i in 1:size(raw_X, 1)]
        X_chk = count(good) == size(raw_X, 1) ? raw_X : raw_X[good, :]
        size(X_chk, 1) >= 2 && check_design_conditioning(X_chk, indep, params[:collinearity]; op = "estimate.regression.panel-reg")
    end
    kw = Pair{Symbol,Any}[
        :model => params[:model], :twoway => params[:twoway],
        :absorb => Symbol[Symbol(a) for a in params[:absorb]],
        :hdfe_tol => params[:hdfe_tol], :hdfe_maxiter => params[:hdfe_maxiter],
        :hdfe_accel => params[:hdfe_accel], :collinearity => params[:collinearity],
        :drop_singletons => params[:drop_singletons], :cov_type => params[:cov_type],
        :pcse_unbalanced => params[:pcse_unbalanced], :ar1 => params[:ar1],
        :collapse => params[:collapse], :min_lag_endo => params[:min_lag_endo],
        :max_lag_endo => params[:max_lag_endo], :pca_instruments => params[:pca_instruments],
        :pca_max_components => params[:pca_max_components],
    ]
    params[:bandwidth] !== nothing && push!(kw, :bandwidth => params[:bandwidth])
    res = MEM.estimate_panel_reg(pd, params[:depvar], indep; kw...)
    warn_omitted_collinear_terms!(res, hasproperty(res, :varnames) ? res.varnames : indep; op = "estimate.regression.panel-reg")
    return res
end

function _handle_panel_iv(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _rp_load_panel(params, ctx)
    return MEM.estimate_panel_iv(pd, params[:depvar], params[:exog], params[:endog], params[:instruments];
        model = params[:model], cov_type = params[:cov_type],
        time_invariant_exog = params[:time_invariant_exog],
        time_invariant_endog = params[:time_invariant_endog])
end

function _make_panel_ldv_handler(fn::Function)
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        pd = _rp_load_panel(params, ctx)
        indep = isempty(params[:indepvars]) ? String[v for v in pd.varnames if v != params[:depvar]] : params[:indepvars]
        kw = Pair{Symbol,Any}[:model => params[:model], :cov_type => params[:cov_type], :max_iter => params[:max_iter], :n_quadrature => params[:n_quadrature]]
        params[:tol] !== nothing && push!(kw, :tol => params[:tol])
        return fn(pd, params[:depvar], indep; kw...)
    end
end

function _handle_did(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _rp_load_panel(params, ctx)
    res = MEM.estimate_did(pd, params[:outcome], params[:treatment];
        method = params[:method], leads = params[:leads], horizon = params[:horizon],
        covariates = params[:covariates], control_group = params[:control_group],
        cluster = params[:cluster], conf_level = params[:conf_level], n_boot = params[:n_boot],
        base_period = params[:base_period], collinearity = params[:collinearity], rng = ctx.rng)
    cband = Bool(params[:cband])
    agg = params[:aggregate]::Symbol
    warns = String[]
    if res.method === :callaway_santanna
        all_times = sort!(unique(Int.(pd.time_id)))
        if agg !== :dynamic
            cell_ng, agg_views = compute_cs_aggregates(pd, params[:treatment], res, all_times, agg;
                covariates = params[:covariates], base_period = params[:base_period])
            register_did_view_opts!(res, (cband = cband, aggregate = agg, all_times = all_times, cell_ng = cell_ng, aggregates = agg_views))
            push!(warns, "CS aggregate view(s) ($(agg)) provide cohort-size-weighted point estimates only; std_error/p_value/CIs are null (upstream MEM#1184 adds DR influence-function SEs).")
        else
            register_did_view_opts!(res, (cband = cband, aggregate = agg, all_times = all_times))
        end
        if !cband
            push!(warns, "--cband false renders pointwise normal CIs in JSON output; any --save .jld2 artifact retains MacroEconometricModels' fitted DIDResult (simultaneous bands).")
        end
    else
        res.method === :bjs && register_did_view_opts!(res, (cband = true, aggregate = :dynamic, all_times = sort!(unique(Int.(pd.time_id)))))
        !cband && push!(warns, "--cband false has no effect for method '$(res.method)'; this estimator already reports pointwise normal intervals.")
        agg !== :dynamic && push!(warns, "--aggregate $(agg) is only supported for method 'callaway_santanna'; returning dynamic event-time view for '$(res.method)'.")
    end
    return isempty(warns) ? res : HandlerResult(res; warnings = warns)
end

function _handle_did_event_study(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _rp_load_panel(params, ctx)
    return MEM.estimate_did_event_study(pd, params[:outcome], params[:treatment];
        horizon = params[:horizon], leads = params[:leads], lags = params[:lags],
        covariates = params[:covariates], cluster = params[:cluster], conf_level = params[:conf_level])
end

function _handle_did_lp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    pd = _rp_load_panel(params, ctx)
    kw = Pair{Symbol,Any}[
        :horizon => params[:horizon], :leads => params[:leads], :y_lags => params[:y_lags],
        :dy_lags => params[:dy_lags], :covariates => params[:covariates],
        :control_group => params[:control_group], :treatment_type => params[:treatment_type],
        :first_treat_only => params[:first_treat_only], :reweight => params[:reweight],
        :balanced_composition => params[:balanced_composition], :cluster => params[:cluster],
        :conf_level => params[:conf_level], :output => params[:output],
    ]
    params[:stabilization_window] !== nothing && push!(kw, :stabilization_window => params[:stabilization_window])
    if params[:pre_mean_diff] !== nothing
        s = lowercase(strip(params[:pre_mean_diff]))
        iv = tryparse(Int, s)
        push!(kw, :pre_mean_diff => (iv !== nothing ? iv : Symbol(s)))
    end
    for (k, uk) in ((:post_pooled, :post_pooled), (:pre_pooled, :pre_pooled))
        v = params[k]
        if v !== nothing
            length(v) == 2 || _rp_err("usage/invalid-type", "Parameter '--$(replace(string(k), "_" => "-"))' requires exactly 2 integers [lo, hi]."; field = string(k))
            push!(kw, uk => (Int(v[1]), Int(v[2])))
        end
    end
    return MEM.estimate_did_lp(pd, params[:outcome], params[:treatment]; kw...)
end

function _handle_gmm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rp_check_conf_level(params)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    n, ncols = size(mat)
    yi = params[:depvar] === nothing ? 1 : _rp_find_col(names, params[:depvar], "depvar")
    y = Vector{Float64}(mat[:, yi])
    spec = params[:moment_spec]
    bounds = _rp_parse_bounds(params[:bounds])
    kw = Pair{Symbol,Any}[:weighting => params[:weighting], :max_iter => params[:max_iter], :hac => params[:hac], :bandwidth => params[:bandwidth]]
    params[:tol] !== nothing && push!(kw, :tol => params[:tol])
    bounds !== nothing && push!(kw, :bounds => bounds)

    if spec == :mean_var
        th0 = params[:theta0] === nothing ? Float64[mean(y), max(var(y), 1e-4)] : params[:theta0]
        mfn = (th, d) -> hcat(d .- th[1], (d .- th[1]) .^ 2 .- th[2])
        return MEM.estimate_gmm(mfn, th0, y; kw...)
    end

    x_idx = (params[:indepvars] === nothing || isempty(params[:indepvars])) ?
        Int[j for j in 1:ncols if j != yi] :
        Int[_rp_find_col(names, c, "indepvars") for c in params[:indepvars]]
    isempty(x_idx) && _rp_err("data/missing-column", "GMM requires at least one regressor column."; field = "indepvars")
    Xc = Matrix{Float64}(mat[:, x_idx])
    has_cx = n > 1 && any(j -> all(==(Xc[1, j]), @view Xc[:, j]), 1:size(Xc, 2))
    X = (params[:intercept] && !has_cx) ? hcat(ones(Float64, n), Xc) : Xc
    Z = if params[:instruments] === nothing || isempty(params[:instruments])
        X
    else
        z_idx = Int[_rp_find_col(names, c, "instruments") for c in params[:instruments]]
        Zc = Matrix{Float64}(mat[:, z_idx])
        has_cz = n > 1 && any(j -> all(==(Zc[1, j]), @view Zc[:, j]), 1:size(Zc, 2))
        (params[:intercept] && !has_cz) ? hcat(ones(Float64, n), Zc) : Zc
    end
    th0 = params[:theta0] === nothing ? Vector{Float64}(X \ y) : params[:theta0]
    mfn = if spec == :linear_iv
        (th, d) -> d.Z .* (d.y .- d.X * th)
    elseif spec == :poisson
        (th, d) -> d.Z .* (d.y .- exp.(clamp.(d.X * th, -30.0, 30.0)))
    else
        (th, d) -> d.Z .* (d.y .- (1.0 ./ (1.0 .+ exp.(-clamp.(d.X * th, -30.0, 30.0)))))
    end
    push!(kw, :X => X, :Z => Z)
    params[:endogenous] !== nothing && !isempty(params[:endogenous]) && push!(kw, :endogenous => params[:endogenous])
    return MEM.estimate_gmm(mfn, th0, (y = y, X = X, Z = Z); kw...)
end

function _handle_smm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, _ = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    model = params[:model]
    mlags = params[:moment_lags]
    bounds = _rp_parse_bounds(params[:bounds])
    local sim_fn, mom_fn, contrib_fn, def_th0
    if model == :normal_iid
        y1 = vec(mat[:, 1])
        def_th0 = Float64[mean(y1), max(std(y1), 0.1)]
        sim_fn = (th, n_sim, n_burn; rng = ctx.rng) -> reshape(th[1] .+ abs(th[2]) .* randn(rng, n_sim + n_burn)[(n_burn + 1):end], n_sim, 1)
        mom_fn = d -> Float64[mean(d[:, 1]), mean((d[:, 1] .- mean(d[:, 1])) .^ 2)]
        contrib_fn = d -> begin
            v = vec(d[:, 1]); mu = mean(v)
            hcat(v, (v .- mu) .^ 2)
        end
    elseif model == :ma1
        y1 = vec(mat[:, 1])
        def_th0 = Float64[mean(y1), 0.3, max(std(y1), 0.1)]
        sim_fn = (th, n_sim, n_burn; rng = ctx.rng) -> begin
            tot = n_sim + n_burn + 1
            eps = abs(th[3]) .* randn(rng, tot)
            out = Float64[th[1] + eps[t] + th[2] * eps[t - 1] for t in 2:tot]
            reshape(out[(n_burn + 1):end], n_sim, 1)
        end
        mom_fn = d -> MEM.autocovariance_moments(d; lags = mlags)
        contrib_fn = d -> MEM.autocovariance_moment_contributions(d; lags = mlags)
    else
        y1 = vec(mat[:, 1])
        def_th0 = Float64[mean(y1) * 0.5, 0.5, max(std(y1) * 0.5, 0.1)]
        sim_fn = (th, n_sim, n_burn; rng = ctx.rng) -> begin
            tot = n_sim + n_burn
            phi = clamp(th[2], -0.99, 0.99)
            sig = max(abs(th[3]), 1e-6)
            xs = Vector{Float64}(undef, tot)
            xs[1] = th[1] / max(1.0 - phi, 1e-3)
            for t in 2:tot; xs[t] = th[1] + phi * xs[t - 1] + sig * randn(rng); end
            reshape(xs[(n_burn + 1):end], n_sim, 1)
        end
        mom_fn = d -> MEM.autocovariance_moments(d; lags = mlags)
        contrib_fn = d -> MEM.autocovariance_moment_contributions(d; lags = mlags)
    end
    th0 = params[:theta0] === nothing ? def_th0 : params[:theta0]
    kw = Pair{Symbol,Any}[
        :sim_ratio => params[:sim_ratio], :burn => params[:burn], :weighting => params[:weighting],
        :contributions_fn => contrib_fn, :hac => params[:hac], :bandwidth => params[:bandwidth],
        :max_iter => params[:max_iter], :rng => ctx.rng,
    ]
    params[:tol] !== nothing && push!(kw, :tol => params[:tol])
    bounds !== nothing && push!(kw, :bounds => bounds)
    return MEM.estimate_smm(sim_fn, mom_fn, th0, mat; kw...)
end

function _handle_lanne_luoto_gmm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    (params[:handle] === nothing && params[:data] === nothing) &&
        _rp_err("usage/missing-required", "Specify either --handle (VARModel) or --data (matrix/TimeSeriesData)."; field = "handle")
    kw = Pair{Symbol,Any}[
        :form => params[:form], :weighting => params[:weighting],
        :moment_selection => params[:moment_selection], :kernel => params[:kernel],
        :bandwidth => _rp_parse_bw_auto(params[:bandwidth]), :max_iter => params[:max_iter],
        :tol => params[:tol], :n_starts => params[:n_starts], :rng => ctx.rng,
    ]
    params[:shock_names] !== nothing && push!(kw, :shock_names => params[:shock_names])
    ap = _rp_parse_pairs(params[:asym_pairs], "asym_pairs")
    ap !== nothing && push!(kw, :asym_pairs => ap)
    sp = _rp_parse_pairs(params[:sym_pairs], "sym_pairs")
    sp !== nothing && push!(kw, :sym_pairs => sp)
    if params[:handle] !== nothing
        return MEM.estimate_lanne_luoto_gmm(load_handle(params[:handle]; ctx = ctx); kw...)
    end
    mat, names = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    push!(kw, :check_stability => params[:check_stability], :varnames => names)
    return MEM.estimate_lanne_luoto_gmm(mat, params[:lags]; kw...)
end

function _handle_marginal_effects(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    cl = params[:conf_level]
    if !(obj isa MEM.TobitModel || obj isa MEM.LogitModel || obj isa MEM.ProbitModel)
        if params[:at] !== nothing || (params[:type] !== nothing && params[:type] !== :ame)
            throw(FrdcError(
                "usage/conflicting-options",
                "--at and --type=$(params[:type]) are not supported for $(nameof(typeof(obj))) marginal effects (only sample-average --type ame is supported).";
                exit_code = 2, retryable = true, field = params[:at] !== nothing ? "at" : "type",
            ))
        end
        if obj isa MEM.PanelLogitModel || obj isa MEM.PanelProbitModel
            return MEM.marginal_effects(obj; conf_level = cl, n_quadrature = params[:n_quadrature])
        end
        return MEM.marginal_effects(obj; conf_level = cl)
    end
    at_dict = if params[:at] !== nothing
        params[:at] isa AbstractDict || _rp_err("usage/invalid-type", "Parameter '--at' must be a JSON object mapping variable names or 1-based indices to values."; field = "at")
        vnames = hasproperty(obj, :varnames) ? String[String(v) for v in getproperty(obj, :varnames)] : String[]
        d_int = Dict{Int,Float64}()
        for (k, v) in pairs(params[:at])
            ks = string(k)
            idx = isempty(vnames) ? (let p = tryparse(Int, strip(ks)); p === nothing ? _rp_err("usage/invalid-type", "Key '$(ks)' in '--at' must be a 1-based column index."; field = "at") : p end) : _rp_find_col(vnames, ks, "at")
            d_int[idx] = Float64(v)
        end
        d_int
    else
        nothing
    end
    if obj isa MEM.TobitModel
        return MEM.marginal_effects(obj; type = params[:type], target = params[:target], at = at_dict, conf_level = cl)
    end
    return MEM.marginal_effects(obj; type = params[:type], at = at_dict, conf_level = cl)
end

_handle_vif(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.vif(load_handle(params[:handle]; ctx = ctx))
_handle_odds_ratio(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.odds_ratio(load_handle(params[:handle]; ctx = ctx); conf_level = params[:conf_level])
_handle_irr(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.incidence_rate_ratio(load_handle(params[:handle]; ctx = ctx); conf_level = params[:conf_level])
_handle_influence(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.influence_stats(load_handle(params[:handle]; ctx = ctx))
_handle_gmm_mmsc(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.select_gmm_mmsc(load_handle(params[:handle]; ctx = ctx); hq_criterion = params[:hq_criterion])

function _handle_bacon(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.bacon_decomposition(_rp_load_panel(params, ctx), params[:outcome], params[:treatment])
end

function _handle_honest_did(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    kw = Pair{Symbol,Any}[:restriction => params[:restriction], :Mbar => params[:m_bar], :M => params[:m_bound], :conf_level => params[:conf_level]]
    params[:l_vec] !== nothing && push!(kw, :l_vec => params[:l_vec])
    if params[:handle] !== nothing
        obj = load_handle(params[:handle]; ctx = ctx)
        if params[:l_vec] !== nothing && (obj isa MEM.DIDResult || obj isa MEM.EventStudyLP || obj isa MEM.LPDiDResult)
            att = obj isa MEM.DIDResult ? obj.att : obj.coefficients
            se, et, ref_p = obj.se, obj.event_times, obj.reference_period
            vc = obj isa MEM.DIDResult ? obj.att_vcov : nothing
            valid = Int[i for i in eachindex(att) if isfinite(att[i]) && et[i] != ref_p]
            pre_idx = Int[i for i in valid if et[i] < ref_p]
            post_idx = Int[i for i in valid if et[i] > ref_p]
            (isempty(pre_idx) || isempty(post_idx)) && _rp_err("data/validation", "Handle lacks pre- and/or post-treatment coefficients for HonestDiD."; field = "handle", exit_code = 3, retryable = false)
            ord = vcat(pre_idx, post_idx)
            bh = Float64[Float64(att[i]) for i in ord]
            sig = vc === nothing ? Matrix{Float64}(Diagonal(Float64[Float64(se[i])^2 for i in ord])) : Matrix{Float64}(vc[ord, ord])
            push!(kw, :num_pre => length(pre_idx), :num_post => length(post_idx))
            return MEM.sensitivity_honest_did(bh, sig; kw...)
        end
        return MEM.sensitivity_honest_did(obj; kw...)
    end
    (params[:betahat] !== nothing && params[:sigma] !== nothing && params[:num_pre] !== nothing && params[:num_post] !== nothing) ||
        _rp_err("usage/missing-required", "Specify --handle (DIDResult/EventStudyLP) OR --betahat, --sigma, --num-pre, --num-post."; field = "handle")
    push!(kw, :num_pre => params[:num_pre], :num_post => params[:num_post])
    return MEM.sensitivity_honest_did(params[:betahat], _rp_json_mat(params[:sigma], "sigma"); kw...)
end

function _handle_select_variables(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    n, ncols = size(mat)
    ncols >= 2 || _rp_err("data/insufficient-columns", "Variable selection requires >= 2 numeric columns."; field = "data")
    yi = params[:depvar] === nothing ? 1 : _rp_find_col(names, params[:depvar], "depvar")
    x_idx = (params[:indepvars] === nothing || isempty(params[:indepvars])) ?
        Int[j for j in 1:ncols if j != yi] :
        Int[_rp_find_col(names, c, "indepvars") for c in params[:indepvars]]
    Xc, xnames = Matrix{Float64}(mat[:, x_idx]), String[names[j] for j in x_idx]
    has_c = n > 1 && any(j -> all(==(Xc[1, j]), @view Xc[:, j]), 1:size(Xc, 2))
    X, vnames = (params[:intercept] && !has_c) ? (hcat(ones(Float64, n), Xc), vcat(["(Intercept)"], xnames)) : (Xc, xnames)
    kw = Pair{Symbol,Any}[
        :method => params[:method], :criterion => params[:criterion], :p_enter => params[:p_enter],
        :p_remove => params[:p_remove], :p_gets => params[:p_gets], :diag_level => params[:diag_level],
        :bg_lags => params[:bg_lags], :varnames => vnames,
    ]
    params[:keep] !== nothing && push!(kw, :keep => params[:keep])
    return MEM.select_variables(Vector{Float64}(mat[:, yi]), X; kw...)
end

function _handle_select_gmm_moments(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    (params[:handle] === nothing && params[:data] === nothing) &&
        _rp_err("usage/missing-required", "Specify either --handle (VARModel) or --data (matrix/TimeSeriesData)."; field = "handle")
    kw = Pair{Symbol,Any}[
        :form => params[:form], :weighting => params[:weighting], :method => params[:method],
        :kernel => params[:kernel], :bandwidth => _rp_parse_bw_auto(params[:bandwidth]),
        :alpha => params[:alpha], :max_iter => params[:max_iter], :tol => params[:tol],
        :n_starts => params[:n_starts], :rng => ctx.rng,
    ]
    fs = _rp_parse_pairs(params[:fixed_sym_pairs], "fixed_sym_pairs")
    fs isa Vector && push!(kw, :fixed_sym_pairs => fs)
    fa = _rp_parse_pairs(params[:fixed_asym_pairs], "fixed_asym_pairs")
    fa isa Vector && push!(kw, :fixed_asym_pairs => fa)
    if params[:handle] !== nothing
        return MEM.select_gmm_moments(load_handle(params[:handle]; ctx = ctx); kw...)
    end
    mat, names = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    push!(kw, :check_stability => params[:check_stability], :varnames => names)
    return MEM.select_gmm_moments(mat, params[:lags]; kw...)
end

"""
    register_regression_panel_gmm_ops!()

Register panel, DiD, GMM/SMM estimators and regression post-estimation &
variable/moment selection operations under `:regression`.
"""
function register_regression_panel_gmm_ops!()::Nothing
    _rp_reg!("estimate.regression.panel-reg", :estimate_panel_reg, _handle_panel_reg, vcat(_rp_panel_params(), ParamSpec[
        _rp_p(:depvar, :string; req = true, desc = "Dependent variable column."),
        _rp_p(:indepvars, :array_string; def = String[], desc = "Regressor columns (default: all other panel variables)."),
        _rp_p(:model, :symbol; def = :fe, ch = ["fe", "re", "fd", "between", "cre", "ab", "bb"], desc = "Panel estimator.", ukw = :model),
        _rp_p(:twoway, :bool; def = false, desc = "Include entity and time fixed effects.", ukw = :twoway),
        _rp_p(:absorb, :array_string; def = String[], desc = "High-dimensional fixed-effect dimensions to absorb.", ukw = :absorb),
        _rp_p(:hdfe_tol, :float; def = 1e-8, desc = "HDFE alternating-projections tolerance.", ukw = :hdfe_tol),
        _rp_p(:hdfe_maxiter, :int; def = 1000, desc = "HDFE maximum iterations.", ukw = :hdfe_maxiter),
        _rp_p(:hdfe_accel, :bool; def = true, desc = "Enable HDFE acceleration.", ukw = :hdfe_accel),
        _rp_p(:collinearity, :symbol; def = :omit, ch = ["omit", "error"], desc = "Collinear regressor policy.", ukw = :collinearity),
        _rp_p(:drop_singletons, :bool; def = true, desc = "Drop singleton HDFE groups.", ukw = :drop_singletons),
        _rp_p(:cov_type, :symbol; def = :cluster, ch = ["ols", "cluster", "twoway", "driscoll_kraay", "pcse"], desc = "Covariance estimator.", ukw = :cov_type),
        _rp_p(:bandwidth, :int; desc = "Driscoll-Kraay lag bandwidth.", ukw = :bandwidth),
        _rp_p(:pcse_unbalanced, :symbol; def = :casewise, ch = ["casewise", "pairwise"], desc = "Unbalanced panel PCSE mode.", ukw = :pcse_unbalanced),
        _rp_p(:ar1, :symbol; def = :none, ch = ["none", "common", "panel_specific"], desc = "Prais-Winsten AR(1) FGLS mode.", ukw = :ar1),
        _rp_p(:collapse, :bool; def = false, desc = "Collapse Arellano-Bond/Blundell-Bond instrument matrix.", ukw = :collapse),
        _rp_p(:min_lag_endo, :int; def = 2, desc = "Minimum endogenous GMM lag (AB/BB).", ukw = :min_lag_endo),
        _rp_p(:max_lag_endo, :int; def = 99, desc = "Maximum endogenous GMM lag (AB/BB).", ukw = :max_lag_endo),
        _rp_p(:pca_instruments, :bool; def = false, desc = "Compress AB/BB instruments via PCA.", ukw = :pca_instruments),
        _rp_p(:pca_max_components, :int; def = 0, desc = "Maximum PCA instrument components (0=auto).", ukw = :pca_max_components),
        _rp_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ]), "Estimate linear panel regression (FE, RE, FD, Between, CRE, Arellano-Bond, Blundell-Bond, HDFE).",
        ["regression", "panel", "fe", "re", "hdfe", "estimate"])

    _rp_reg!("estimate.regression.panel-iv", :estimate_panel_iv, _handle_panel_iv, vcat(_rp_panel_params(), ParamSpec[
        _rp_p(:depvar, :string; req = true, desc = "Dependent variable column."),
        _rp_p(:exog, :array_string; def = String[], desc = "Exogenous time-varying regressors."),
        _rp_p(:endog, :array_string; req = true, desc = "Endogenous time-varying regressors."),
        _rp_p(:instruments, :array_string; def = String[], desc = "Excluded instrument columns."),
        _rp_p(:model, :symbol; def = :fe, ch = ["fe", "re", "fd", "hausman_taylor"], desc = "Panel IV estimator.", ukw = :model),
        _rp_p(:cov_type, :symbol; def = :cluster, ch = ["ols", "cluster", "twoway", "driscoll_kraay"], desc = "Covariance estimator.", ukw = :cov_type),
        _rp_p(:time_invariant_exog, :array_string; def = String[], desc = "Time-invariant exogenous regressors (Hausman-Taylor).", ukw = :time_invariant_exog),
        _rp_p(:time_invariant_endog, :array_string; def = String[], desc = "Time-invariant endogenous regressors (Hausman-Taylor).", ukw = :time_invariant_endog),
    ]), "Estimate panel instrumental-variables regression (FE-IV, RE-IV, FD-IV, Hausman-Taylor).",
        ["regression", "panel", "iv", "hausman-taylor", "estimate"])

    _rp_reg!("estimate.regression.panel-logit", :estimate_panel_logit, _make_panel_ldv_handler(MEM.estimate_panel_logit), vcat(_rp_panel_params(), ParamSpec[
        _rp_p(:depvar, :string; req = true, desc = "Binary dependent variable column (0/1)."),
        _rp_p(:indepvars, :array_string; def = String[], desc = "Regressor columns."),
        _rp_p(:model, :symbol; def = :pooled, ch = ["pooled", "fe", "re", "cre"], desc = "Panel logit estimator.", ukw = :model),
        _rp_p(:cov_type, :symbol; def = :cluster, ch = ["ols", "mle", "cluster"], desc = "Covariance estimator.", ukw = :cov_type),
        _rp_p(:max_iter, :int; def = 2000, desc = "Maximum MLE iterations.", ukw = :max_iter),
        _rp_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rp_p(:n_quadrature, :int; def = 12, desc = "Gauss-Hermite quadrature nodes (RE/CRE).", ukw = :n_quadrature),
    ]), "Estimate panel binary logit (pooled, conditional FE, RE, Mundlak CRE).",
        ["regression", "panel", "logit", "discrete", "estimate"])

    _rp_reg!("estimate.regression.panel-probit", :estimate_panel_probit, _make_panel_ldv_handler(MEM.estimate_panel_probit), vcat(_rp_panel_params(), ParamSpec[
        _rp_p(:depvar, :string; req = true, desc = "Binary dependent variable column (0/1)."),
        _rp_p(:indepvars, :array_string; def = String[], desc = "Regressor columns."),
        _rp_p(:model, :symbol; def = :pooled, ch = ["pooled", "re", "cre"], desc = "Panel probit estimator.", ukw = :model),
        _rp_p(:cov_type, :symbol; def = :cluster, ch = ["ols", "mle", "cluster"], desc = "Covariance estimator.", ukw = :cov_type),
        _rp_p(:max_iter, :int; def = 200, desc = "Maximum MLE iterations.", ukw = :max_iter),
        _rp_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rp_p(:n_quadrature, :int; def = 12, desc = "Gauss-Hermite quadrature nodes (RE/CRE).", ukw = :n_quadrature),
    ]), "Estimate panel binary probit (pooled, RE, Mundlak CRE).",
        ["regression", "panel", "probit", "discrete", "estimate"])

    _rp_reg!("estimate.regression.did", :estimate_did, _handle_did, vcat(_rp_panel_params(; with_cohort = true), ParamSpec[
        _rp_p(:outcome, :string; req = true, desc = "Outcome variable column."),
        _rp_p(:treatment, :string; req = true, desc = "Treatment indicator or timing column."),
        _rp_p(:method, :symbol; def = :twfe, ch = ["twfe", "callaway_santanna", "sun_abraham", "bjs", "did_multiplegt"], desc = "DiD estimator.", ukw = :method),
        _rp_p(:leads, :int; def = 0, desc = "Number of pre-treatment lead periods.", ukw = :leads),
        _rp_p(:horizon, :int; def = 5, desc = "Maximum post-treatment horizon.", ukw = :horizon),
        _rp_p(:covariates, :array_string; def = String[], desc = "Control covariate columns.", ukw = :covariates),
        _rp_p(:control_group, :symbol; def = :never_treated, ch = ["never_treated", "not_yet_treated"], desc = "Comparison control group.", ukw = :control_group),
        _rp_p(:cluster, :symbol; def = :unit, ch = ["unit", "time", "twoway"], desc = "Cluster SE dimension.", ukw = :cluster),
        _rp_p(:conf_level, :float; def = 0.90, desc = "Confidence level (micro default 0.90).", ukw = :conf_level),
        _rp_p(:n_boot, :int; def = 200, desc = "Bootstrap replications (callaway_santanna simultaneous uniform bands and did_multiplegt SEs).", ukw = :n_boot),
        _rp_p(:base_period, :symbol; def = :varying, ch = ["varying", "universal"], desc = "Callaway-Sant'Anna base period.", ukw = :base_period),
        _rp_p(:collinearity, :symbol; def = :omit, ch = ["omit", "error"], desc = "Collinearity policy.", ukw = :collinearity),
        _rp_p(:cband, :bool; def = true, desc = "Emit simultaneous sup-t uniform bands for callaway_santanna (false = pointwise normal z-bands)."),
        _rp_p(:aggregate, :symbol; def = :dynamic, ch = ["dynamic", "simple", "group", "calendar", "all"], desc = "Callaway-Sant'Anna aggregation view(s): dynamic (event-time), simple, group, calendar, or all."),
    ]), "Estimate staggered Difference-in-Differences (TWFE, CS, SA, BJS, dCDH).",
        ["regression", "did", "causal", "panel", "estimate"]; extra_ukw = [:rng])

    _rp_reg!("estimate.regression.did-event-study", :estimate_did_event_study, _handle_did_event_study, vcat(_rp_panel_params(; with_cohort = true), ParamSpec[
        _rp_p(:outcome, :string; req = true, desc = "Outcome variable column."),
        _rp_p(:treatment, :string; req = true, desc = "Treatment column."),
        _rp_p(:horizon, :int; def = 5, desc = "Post-treatment horizon.", ukw = :horizon),
        _rp_p(:leads, :int; def = 3, desc = "Pre-treatment lead periods.", ukw = :leads),
        _rp_p(:lags, :int; def = 4, desc = "Lagged outcome controls.", ukw = :lags),
        _rp_p(:covariates, :array_string; def = String[], desc = "Control covariate columns.", ukw = :covariates),
        _rp_p(:cluster, :symbol; def = :unit, ch = ["unit", "time", "twoway"], desc = "Cluster SE dimension.", ukw = :cluster),
        _rp_p(:conf_level, :float; def = 0.90, desc = "Confidence level (micro default 0.90).", ukw = :conf_level),
    ]), "Estimate dynamic DiD event-study local-projection regressions.", ["regression", "did", "event-study", "causal", "estimate"])

    _rp_reg!("estimate.regression.did-lp", :estimate_did_lp, _handle_did_lp, vcat(_rp_panel_params(; with_cohort = true), ParamSpec[
        _rp_p(:outcome, :string; req = true, desc = "Outcome variable column."),
        _rp_p(:treatment, :string; req = true, desc = "Treatment column."),
        _rp_p(:horizon, :int; def = 5, desc = "Post-treatment window.", ukw = :horizon),
        _rp_p(:leads, :int; def = 3, desc = "Pre-treatment window.", ukw = :leads),
        _rp_p(:y_lags, :int; def = 0, desc = "Lagged outcome level controls.", ukw = :y_lags),
        _rp_p(:dy_lags, :int; def = 0, desc = "Lagged outcome difference controls.", ukw = :dy_lags),
        _rp_p(:covariates, :array_string; def = String[], desc = "Control covariate columns.", ukw = :covariates),
        _rp_p(:control_group, :symbol; def = :all, ch = ["all", "never_treated", "not_yet_treated"], desc = "Clean control group.", ukw = :control_group),
        _rp_p(:treatment_type, :symbol; def = :absorbing, ch = ["absorbing", "non_absorbing", "one_off"], desc = "Treatment dynamics.", ukw = :treatment_type),
        _rp_p(:stabilization_window, :int; desc = "Stabilization window for non-absorbing/one-off treatment.", ukw = :stabilization_window),
        _rp_p(:first_treat_only, :bool; def = false, desc = "Restrict to first treatment event.", ukw = :first_treat_only),
        _rp_p(:pre_mean_diff, :string; desc = "Pre-treatment mean differencing window (int or symbol).", ukw = :pre_mean_diff),
        _rp_p(:reweight, :bool; def = false, desc = "Apply Dube-Girardi-Jorda-Taylor variance reweighting.", ukw = :reweight),
        _rp_p(:balanced_composition, :bool; def = false, desc = "Enforce balanced composition across horizons.", ukw = :balanced_composition),
        _rp_p(:cluster, :symbol; def = :unit, ch = ["unit", "time", "twoway"], desc = "Cluster SE dimension.", ukw = :cluster),
        _rp_p(:conf_level, :float; def = 0.90, desc = "Confidence level.", ukw = :conf_level),
        _rp_p(:output, :symbol; def = :both, ch = ["both", "event", "pooled"], desc = "Event/pooled output mode.", ukw = :output),
        _rp_p(:post_pooled, :array_int; desc = "2-element post-treatment pooled window [h1, h2].", ukw = :post_pooled),
        _rp_p(:pre_pooled, :array_int; desc = "2-element pre-treatment pooled window [l1, l2].", ukw = :pre_pooled),
    ]), "Estimate Local Projections Difference-in-Differences (LP-DiD).", ["regression", "did", "lp-did", "causal", "estimate"])

    _rp_reg!("estimate.regression.gmm", :estimate_gmm, _handle_gmm, ParamSpec[
        _rp_p(:data, :path; req = true, desc = "Input dataset (.csv, .tsv, .json, .jld2, :example, or \$node)."),
        _rp_p(:moment_spec, :symbol; def = :linear_iv, ch = ["linear_iv", "poisson", "logit", "mean_var"], desc = "Built-in moment condition family."),
        _rp_p(:depvar, :string; req = true, desc = "Dependent variable column."),
        _rp_p(:indepvars, :array_string; desc = "Regressor columns (default: remaining numeric columns)."),
        _rp_p(:instruments, :array_string; desc = "Instrument columns (defaults to regressors)."),
        _rp_p(:intercept, :bool; def = true, desc = "Include intercept column."),
        _rp_p(:theta0, :array_float; desc = "Optional initial parameter vector."),
        _rp_p(:weighting, :symbol; def = :two_step, ch = ["identity", "optimal", "two_step", "iterated", "cue"], desc = "GMM weighting scheme.", ukw = :weighting),
        _rp_p(:max_iter, :int; def = 100, desc = "Maximum optimizer/iterated GMM steps.", ukw = :max_iter),
        _rp_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rp_p(:hac, :bool; def = true, desc = "Use HAC covariance for weighting matrix.", ukw = :hac),
        _rp_p(:bandwidth, :int; def = 0, desc = "HAC bandwidth (0=Andrews auto).", ukw = :bandwidth),
        _rp_p(:bounds, :json; desc = "Optional {\"lower\":[...],\"upper\":[...]} parameter bounds.", ukw = :bounds),
        _rp_p(:endogenous, :array_int; desc = "1-based endogenous regressor indices for first-stage F.", ukw = :endogenous),
        _rp_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ], "Estimate Generalized Method of Moments (1-step, 2-step, iterated, CUE).",
        ["regression", "gmm", "iv", "moments", "estimate"]; extra_ukw = [:X, :Z])

    _rp_reg!("estimate.regression.smm", :estimate_smm, _handle_smm, ParamSpec[
        _rp_p(:data, :path; req = true, desc = "Observed data matrix or time series."),
        _rp_p(:cols, :array_string; desc = "Optional subset of columns."),
        _rp_p(:model, :symbol; def = :ar1, ch = ["ar1", "ma1", "normal_iid"], desc = "Built-in simulator family."),
        _rp_p(:moment_lags, :int; def = 2, desc = "Autocovariance moment lags (ar1/ma1)."),
        _rp_p(:theta0, :array_float; desc = "Optional initial parameter guess."),
        _rp_p(:sim_ratio, :int; def = 5, desc = "Simulated-to-observed sample length ratio.", ukw = :sim_ratio),
        _rp_p(:burn, :int; def = 100, desc = "Simulator burn-in periods.", ukw = :burn),
        _rp_p(:weighting, :symbol; def = :two_step, ch = ["identity", "two_step", "iterated"], desc = "SMM weighting scheme.", ukw = :weighting),
        _rp_p(:bounds, :json; desc = "Optional {\"lower\":[...],\"upper\":[...]} parameter bounds.", ukw = :bounds),
        _rp_p(:hac, :bool; def = true, desc = "Use HAC covariance for weighting matrix.", ukw = :hac),
        _rp_p(:bandwidth, :int; def = 0, desc = "HAC bandwidth (0=auto).", ukw = :bandwidth),
        _rp_p(:max_iter, :int; def = 1000, desc = "Maximum optimizer iterations.", ukw = :max_iter),
        _rp_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
    ], "Estimate Simulated Method of Moments (SMM) with common random numbers.",
        ["regression", "smm", "simulation", "moments", "estimate"]; extra_ukw = [:contributions_fn, :rng])

    _rp_reg!("estimate.regression.lanne-luoto-gmm", :estimate_lanne_luoto_gmm, _handle_lanne_luoto_gmm, ParamSpec[
        _rp_p(:handle, :handle; desc = "Estimated VARModel handle."),
        _rp_p(:data, :path; desc = "Multivariate time-series dataset (used if --handle omitted)."),
        _rp_p(:cols, :array_string; desc = "Optional columns when loading --data."),
        _rp_p(:lags, :int; desc = "VAR lag order when loading --data (auto BIC if omitted)."),
        _rp_p(:check_stability, :bool; def = true, desc = "Check VAR stability when loading --data.", ukw = :check_stability),
        _rp_p(:form, :symbol; def = :b_model, ch = ["b_model", "a_model"], desc = "Structural parameterization.", ukw = :form),
        _rp_p(:weighting, :symbol; def = :two_step, ch = ["two_step", "iterated", "cue"], desc = "GMM weighting scheme.", ukw = :weighting),
        _rp_p(:asym_pairs, :json; desc = "'auto' or JSON array of [i,j] asymmetric moment pairs.", ukw = :asym_pairs),
        _rp_p(:sym_pairs, :json; desc = "'auto' or JSON array of [i,j] symmetric moment pairs.", ukw = :sym_pairs),
        _rp_p(:moment_selection, :symbol; def = :msc_rmsc, ch = ["msc_rmsc", "rmsc_seq", "none"], desc = "Moment selection rule.", ukw = :moment_selection),
        _rp_p(:kernel, :symbol; def = :bartlett, ch = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], desc = "HAC kernel.", ukw = :kernel),
        _rp_p(:bandwidth, :string; def = "auto", desc = "HAC bandwidth ('auto' or number).", ukw = :bandwidth),
        _rp_p(:max_iter, :int; def = 100, desc = "Maximum optimizer iterations.", ukw = :max_iter),
        _rp_p(:tol, :float; def = 1e-7, desc = "Convergence tolerance.", ukw = :tol),
        _rp_p(:n_starts, :int; def = 5, desc = "Number of random multi-starts.", ukw = :n_starts),
        _rp_p(:shock_names, :array_string; desc = "Optional structural shock labels.", ukw = :shock_names),
    ], "Estimate Lanne-Luoto non-Gaussian SVAR by higher-order moment GMM.",
        ["regression", "gmm", "svar", "nongaussian", "estimate"]; acc = true, extra_ukw = [:varnames, :rng])

    _rp_reg!("regression.marginal-effects", :marginal_effects, _handle_marginal_effects, ParamSpec[
        _rp_p(:handle, :handle; req = true, desc = "Fitted discrete-choice, count, Tobit, or panel LDV model handle."),
        _rp_p(:type, :symbol; def = :ame, ch = ["ame", "mem", "mer"], desc = "Marginal effect type (logit/probit/tobit).", ukw = :type),
        _rp_p(:target, :symbol; def = :unconditional, ch = ["unconditional", "conditional", "probability"], desc = "Tobit target quantity.", ukw = :target),
        _rp_p(:at, :json; desc = "Representative values map for type=mer.", ukw = :at),
        _rp_p(:conf_level, :float; def = 0.90, desc = "Confidence level (micro default 0.90).", ukw = :conf_level),
        _rp_p(:n_quadrature, :int; def = 12, desc = "Quadrature nodes (panel logit/probit).", ukw = :n_quadrature),
    ], "Compute average/mean/representative marginal effects with delta-method SEs.",
        ["regression", "marginal-effects", "ame", "post-estimation"]; acc = true)

    _rp_reg!("regression.vif", :vif, _handle_vif, ParamSpec[
        _rp_p(:handle, :handle; req = true, desc = "Fitted RegModel handle."),
    ], "Compute Variance Inflation Factors (VIF) for multicollinearity diagnostics.",
        ["regression", "vif", "collinearity", "diagnostics"]; acc = true, prod = false, plot = false)

    _rp_reg!("regression.odds-ratio", :odds_ratio, _handle_odds_ratio, ParamSpec[
        _rp_p(:handle, :handle; req = true, desc = "Fitted LogitModel handle."),
        _rp_p(:conf_level, :float; def = 0.90, desc = "Confidence level (micro default 0.90).", ukw = :conf_level),
    ], "Compute logit odds ratios with delta-method standard errors and CIs.",
        ["regression", "odds-ratio", "logit", "post-estimation"]; acc = true, plot = false)

    _rp_reg!("regression.irr", :incidence_rate_ratio, _handle_irr, ParamSpec[
        _rp_p(:handle, :handle; req = true, desc = "Fitted PoissonModel or NegBinModel handle."),
        _rp_p(:conf_level, :float; def = 0.90, desc = "Confidence level (micro default 0.90).", ukw = :conf_level),
    ], "Compute count-model Incidence Rate Ratios (IRR) with delta-method CIs.",
        ["regression", "irr", "poisson", "negbin", "post-estimation"]; acc = true, plot = false)

    _rp_reg!("regression.bacon", :bacon_decomposition, _handle_bacon, vcat(_rp_panel_params(; with_cohort = true), ParamSpec[
        _rp_p(:outcome, :string; req = true, desc = "Outcome variable column."),
        _rp_p(:treatment, :string; req = true, desc = "Treatment column."),
    ]), "Compute Goodman-Bacon (2021) decomposition of staggered TWFE DiD weights.",
        ["regression", "did", "bacon", "decomposition", "causal"])

    _rp_reg!("regression.honest-did", :sensitivity_honest_did, _handle_honest_did, ParamSpec[
        _rp_p(:handle, :handle; desc = "Fitted DIDResult or EventStudyLP handle."),
        _rp_p(:betahat, :array_float; desc = "Event-study coefficient vector (if --handle omitted)."),
        _rp_p(:sigma, :json; desc = "Event-study covariance matrix (if --handle omitted)."),
        _rp_p(:num_pre, :int; desc = "Number of pre-treatment coefficients (raw mode).", ukw = :num_pre),
        _rp_p(:num_post, :int; desc = "Number of post-treatment coefficients (raw mode).", ukw = :num_post),
        _rp_p(:l_vec, :array_float; desc = "Linear contrast vector over post-treatment periods.", ukw = :l_vec),
        _rp_p(:restriction, :symbol; def = :rm, ch = ["rm", "sd"], desc = "Relative magnitudes (rm) or smoothness (sd).", ukw = :restriction),
        _rp_p(:m_bar, :float; def = 1.0, desc = "Relative-magnitudes bound Mbar.", ukw = :Mbar),
        _rp_p(:m_bound, :float; def = 0.0, desc = "Smoothness second-difference bound M.", ukw = :M),
        _rp_p(:conf_level, :float; def = 0.90, desc = "Confidence level (micro default 0.90).", ukw = :conf_level),
    ], "Compute Rambachan-Roth HonestDiD robust confidence sets for parallel-trends violations.",
        ["regression", "did", "honest-did", "sensitivity", "causal"]; acc = true)

    _rp_reg!("regression.influence", :influence_stats, _handle_influence, ParamSpec[
        _rp_p(:handle, :handle; req = true, desc = "Fitted RegModel handle."),
    ], "Compute Belsley-Kuh-Welsch leverage, studentized residuals, DFFITS, Cook's D, and DFBETAS.",
        ["regression", "influence", "leverage", "outliers", "diagnostics"]; acc = true)

    _rp_reg!("select.variables", :select_variables, _handle_select_variables, ParamSpec[
        _rp_p(:data, :path; req = true, desc = "Input dataset containing response and candidate regressors."),
        _rp_p(:depvar, :string; req = true, desc = "Dependent variable column."),
        _rp_p(:indepvars, :array_string; desc = "Candidate regressor columns (default: remaining numeric columns)."),
        _rp_p(:intercept, :bool; def = true, desc = "Include intercept column."),
        _rp_p(:method, :symbol; def = :bidirectional, ch = ["forward", "backward", "bidirectional", "best_subset", "gets"], desc = "Selection strategy.", ukw = :method),
        _rp_p(:criterion, :symbol; def = :pvalue, ch = ["pvalue", "aic", "bic"], desc = "Selection criterion.", ukw = :criterion),
        _rp_p(:p_enter, :float; def = 0.05, desc = "Forward entry p-value threshold.", ukw = :p_enter),
        _rp_p(:p_remove, :float; def = 0.10, desc = "Backward removal p-value threshold.", ukw = :p_remove),
        _rp_p(:p_gets, :float; def = 0.05, desc = "GETS path significance threshold.", ukw = :p_gets),
        _rp_p(:diag_level, :float; def = 0.05, desc = "GETS diagnostic check level.", ukw = :diag_level),
        _rp_p(:bg_lags, :int; def = 1, desc = "Breusch-Godfrey lag order for GETS checks.", ukw = :bg_lags),
        _rp_p(:keep, :array_int; desc = "1-based regressor indices forced into all candidate models.", ukw = :keep),
    ], "Perform forward, backward, stepwise, best-subset, or Hendry GETS variable selection.",
        ["regression", "select", "variables", "gets", "stepwise"]; extra_ukw = [:varnames])

    _rp_reg!("select.gmm-moments", :select_gmm_moments, _handle_select_gmm_moments, ParamSpec[
        _rp_p(:handle, :handle; desc = "Estimated VARModel handle."),
        _rp_p(:data, :path; desc = "Multivariate time-series dataset (used if --handle omitted)."),
        _rp_p(:cols, :array_string; desc = "Optional columns when loading --data."),
        _rp_p(:lags, :int; desc = "VAR lag order when loading --data (auto BIC if omitted)."),
        _rp_p(:check_stability, :bool; def = true, desc = "Check VAR stability when loading --data.", ukw = :check_stability),
        _rp_p(:form, :symbol; def = :b_model, ch = ["b_model", "a_model"], desc = "Structural parameterization.", ukw = :form),
        _rp_p(:weighting, :symbol; def = :two_step, ch = ["two_step", "iterated", "cue"], desc = "GMM weighting scheme.", ukw = :weighting),
        _rp_p(:method, :symbol; def = :msc_rmsc, ch = ["msc_rmsc", "rmsc_seq"], desc = "Moment selection criterion.", ukw = :method),
        _rp_p(:kernel, :symbol; def = :bartlett, ch = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], desc = "HAC kernel.", ukw = :kernel),
        _rp_p(:bandwidth, :string; def = "auto", desc = "HAC bandwidth ('auto' or number).", ukw = :bandwidth),
        _rp_p(:alpha, :float; def = 0.05, desc = "Significance level for sequential RMSC.", ukw = :alpha),
        _rp_p(:max_iter, :int; def = 100, desc = "Maximum iterations.", ukw = :max_iter),
        _rp_p(:tol, :float; def = 1e-7, desc = "Convergence tolerance.", ukw = :tol),
        _rp_p(:n_starts, :int; def = 5, desc = "Number of random multi-starts.", ukw = :n_starts),
        _rp_p(:fixed_sym_pairs, :json; desc = "Optional JSON array of fixed [i,j] symmetric moment pairs.", ukw = :fixed_sym_pairs),
        _rp_p(:fixed_asym_pairs, :json; desc = "Optional JSON array of fixed [i,j] asymmetric moment pairs.", ukw = :fixed_asym_pairs),
    ], "Select informative non-Gaussian SVAR GMM moment conditions (MSC/RMSC).",
        ["regression", "select", "gmm", "moments", "svar"]; acc = true, extra_ukw = [:varnames, :rng])

    _rp_reg!("select.gmm-mmsc", :select_gmm_mmsc, _handle_gmm_mmsc, ParamSpec[
        _rp_p(:handle, :handle; req = true, desc = "Fitted PVARModel handle."),
        _rp_p(:hq_criterion, :float; def = 2.1, desc = "Andrews-Lu HQ penalty scaling Q > 2.", ukw = :hq_criterion),
    ], "Compute Andrews-Lu Moment and Model Selection Criteria (MMSC-AIC/BIC/HQIC) for PVAR.",
        ["regression", "select", "gmm", "mmsc", "pvar"]; acc = true, prod = false, plot = false)

    return nothing
end
