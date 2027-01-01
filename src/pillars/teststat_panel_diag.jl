# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

_tp_err(code::String, msg::String; field::Union{Nothing,String} = nothing, got = nothing, retryable::Bool = false, fix_hint::Union{Nothing,String} = nothing) =
    throw(FrdcError(code, msg; field = field, got = got === nothing ? nothing : string(got), retryable = retryable, fix_hint = fix_hint))

_tp_p(name::Symbol, ptype::Symbol; req::Bool = false, def = nothing, ch = nothing, desc::String = "", ukw::Union{Nothing,Symbol} = nothing) =
    ParamSpec(name; type = ptype, required = req, default = def, choices = ch, description = desc, upstream_kwarg = ukw)

function _tp_reg!(id::String, fn_sym::Symbol, handler::Function, params::Vector{ParamSpec}, summary::String, tags::Vector{String};
                  extra_ukw::Vector{Symbol} = Symbol[], acc::Bool = false, prod::Bool = true, plot::Bool = true)::Nothing
    ukw = Symbol[]
    for p in params; p.upstream_kwarg !== nothing && !(p.upstream_kwarg in ukw) && push!(ukw, p.upstream_kwarg); end
    for kw in extra_ukw; !(kw in ukw) && push!(ukw, kw); end
    register_op!(OpSpec(id, handler; pillar = :teststat, summary = summary, params = params, upstream_fn = fn_sym,
        upstream_kwargs = ukw, accepts_handle = acc, produces_handle = prod, supports_plot = plot, tags = tags))
    return nothing
end

function _tp_int_or_sym(raw::String, allowed::Tuple{Vararg{Symbol}}, field::String)
    s = lowercase(strip(raw))
    Symbol(s) in allowed && return Symbol(s)
    iv = tryparse(Int, s)
    iv !== nothing && return iv
    _tp_err("usage/invalid-choice", "Invalid $(field) '$(raw)': expected $(join(string.(allowed), ", ")) or int."; field = field, got = raw)
end

function _tp_find_col(names::Vector{String}, sel::AbstractString, field::String)::Int
    idx = findfirst(==(sel), names)
    idx !== nothing && return idx
    p = tryparse(Int, strip(sel))
    (p !== nothing && 1 <= p <= length(names)) && return p
    throw(FrdcError("data/missing-column", "Column '$(sel)' not found."; exit_code = 3, field = field, expected = join(names, ", "), got = sel))
end

function _tp_json_mat(raw, field::String)::Matrix{Float64}
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector) ||
        _tp_err("usage/invalid-type", "Expected 2D JSON matrix for '$(field)'."; field = field)
    nr, nc = length(raw), length(raw[1])
    M = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        length(raw[i]) == nc || _tp_err("usage/invalid-type", "Ragged row $(i) in '$(field)'."; field = field)
        for j in 1:nc; M[i, j] = Float64(raw[i][j]); end
    end
    return M
end

function _tp_panel_col_matrix(pd::MEM.PanelData, col)::Matrix{Float64}
    cidx = col === nothing ? 1 : _tp_find_col(String[String(v) for v in pd.varnames], String(col), "col")
    ug = sort!(unique(pd.group_id))
    ut = sort!(unique(pd.time_id))
    isempty(ug) && _tp_err("data/validation", "Panel dataset contains no panel units; cannot construct aligned panel matrix.")
    g_map = Dict{Int,Int}(g => j for (j, g) in enumerate(ug))
    t_map = Dict{Int,Int}(t => r for (r, t) in enumerate(ut))
    X = fill(NaN, length(ut), length(ug))
    for i in eachindex(pd.group_id)
        v = Float64(pd.data[i, cidx])
        isfinite(v) && (X[t_map[pd.time_id[i]], g_map[pd.group_id[i]]] = v)
    end
    keep = Int[r for r in 1:size(X, 1) if all(isfinite, @view X[r, :])]
    length(keep) < 3 && _tp_err("data/validation", "Panel units share fewer than 3 overlapping time periods; cannot construct aligned panel matrix.")
    return X[keep, :]
end

function _tp_load_panel_ur(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    if params[:id_col] !== nothing || params[:time_col] !== nothing
        return _tp_panel_col_matrix(load_panel_input(params[:data]; ctx = ctx, id_col = params[:id_col], time_col = params[:time_col]), params[:col])
    end
    s = strip(params[:data])
    if !startswith(s, "[")
        src = _load_source_object(s, ctx)
        src isa MEM.PanelData && return _tp_panel_col_matrix(src, params[:col])
    end
    return load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])[1]
end

function _tp_load_vec_or_resid(params::Dict{Symbol,Any}, ctx::ExecutionContext; allow_direct::Bool = false)
    if params[:handle] !== nothing
        obj = load_handle(params[:handle]; ctx = ctx)
        allow_direct && (obj isa MEM.AbstractVolatilityModel || obj isa MEM.AbstractARIMAModel) && return obj
        hasmethod(MEM.residuals, Tuple{typeof(obj)}) && return Float64.(vec(MEM.residuals(obj)))
        hasproperty(obj, :residuals) && return Float64.(vec(getproperty(obj, :residuals)))
        _tp_err("data/wrong-kind", "Handle $(nameof(typeof(obj))) does not expose residuals."; field = "handle")
    end
    params[:data] === nothing && _tp_err("usage/missing-required", "Specify either --data or --handle."; field = "data")
    return load_vector_input(params[:data]; ctx = ctx, col = params[:col])[1]
end

function _tp_load_val_grp(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    src = _load_source_object(params[:data], ctx)
    if src isa MEM.CrossSectionData || src isa MEM.PanelData || src isa MEM.TimeSeriesData
        vn = String[String(v) for v in src.varnames]
        length(vn) >= 2 || _tp_err("data/insufficient-columns", "Grouped test requires >= 2 columns."; field = "data")
        vi = params[:value_col] === nothing ? 1 : _tp_find_col(vn, params[:value_col], "value_col")
        gi = params[:group_col] === nothing ? (vi == 1 ? 2 : 1) : _tp_find_col(vn, params[:group_col], "group_col")
        yv = Float64.(src.data[:, vi])
        gv = Float64.(src.data[:, gi])
        hint_na = "Clean missing/non-finite rows via data.dropna before running grouped tests."
        all(isfinite, yv) || _tp_err("data/validation", "Value column '$(vn[vi])' contains missing or non-finite values."; field = "value_col", fix_hint = hint_na)
        all(isfinite, gv) || _tp_err("data/validation", "Group column '$(vn[gi])' contains missing or non-finite values."; field = "group_col", fix_hint = hint_na)
        return (yv, gv)
    elseif src isa NamedTuple
        av = String[String(k) for k in keys(src)]
        length(av) >= 2 || _tp_err("data/insufficient-columns", "Grouped test requires >= 2 columns."; field = "data")
        vi = params[:value_col] === nothing ? 1 : _tp_find_col(av, params[:value_col], "value_col")
        gi = params[:group_col] === nothing ? (vi == 1 ? 2 : 1) : _tp_find_col(av, params[:group_col], "group_col")
        raw_v, raw_g = getfield(src, Symbol(av[vi])), getfield(src, Symbol(av[gi]))
        hint_na = "Clean missing rows via data.dropna before running grouped tests."
        yv = Vector{Float64}(undef, length(raw_v))
        for (i, x) in enumerate(raw_v)
            (x === missing || x === nothing) && _tp_err("data/validation", "Value column '$(av[vi])' contains missing values."; field = "value_col", fix_hint = hint_na)
            (!(x isa Real) || x isa Bool) && _tp_err("data/validation", "Value column '$(av[vi])' contains non-numeric value $(repr(x))."; field = "value_col", got = x)
            fv = Float64(x)
            isfinite(fv) || _tp_err("data/validation", "Value column '$(av[vi])' contains non-finite values."; field = "value_col")
            yv[i] = fv
        end
        for x in raw_g
            (x === missing || x === nothing) && _tp_err("data/validation", "Group column '$(av[gi])' contains missing values."; field = "group_col", fix_hint = hint_na)
            (x isa AbstractFloat && !isfinite(x)) && _tp_err("data/validation", "Group column '$(av[gi])' contains non-finite values."; field = "group_col")
        end
        return (yv, [x for x in raw_g])
    end
    _tp_err("data/wrong-kind", "Unsupported input $(nameof(typeof(src))) for grouped test."; field = "data")
end

_tp_h1(fn::Function) = (p::Dict{Symbol,Any}, c::ExecutionContext) -> fn(load_handle(p[:handle]; ctx = c))
_tp_h2(fn::Function) = (p::Dict{Symbol,Any}, c::ExecutionContext) -> fn(load_handle(p[:handle1]; ctx = c), load_handle(p[:handle2]; ctx = c))
_tp_vecm_mat(fn::Function) = (p::Dict{Symbol,Any}, c::ExecutionContext) -> fn(load_handle(p[:handle]; ctx = c), _tp_json_mat(p[:matrix], "matrix"))
_tp_port(fn::Function) = (p::Dict{Symbol,Any}, c::ExecutionContext) -> fn(_tp_load_vec_or_resid(p, c); lags = p[:lags], fitdf = p[:fitdf])

function _tp_make_panel_ur1(fn::Function)
    return function (p::Dict{Symbol,Any}, c::ExecutionContext)
        kw = Pair{Symbol,Any}[:trend => p[:trend], :lags => _tp_int_or_sym(p[:lags], (:auto,), "lags"), :criterion => p[:criterion], :cs_demean => p[:cs_demean]]
        p[:max_lags] !== nothing && push!(kw, :max_lags => p[:max_lags])
        return fn(_tp_load_panel_ur(p, c); kw...)
    end
end

function _tp_make_norm(fn::Function; opt_key::Union{Nothing,Symbol} = nothing)
    return function (p::Dict{Symbol,Any}, c::ExecutionContext)
        kw = opt_key === nothing ? Pair{Symbol,Any}[] : Pair{Symbol,Any}[opt_key => p[opt_key]]
        if p[:handle] !== nothing
            obj = load_handle(p[:handle]; ctx = c)
            obj isa MEM.VARModel && return fn(obj; kw...)
            if hasmethod(MEM.residuals, Tuple{typeof(obj)})
                r = MEM.residuals(obj)
                return fn(r isa AbstractVector ? reshape(Float64.(r), :, 1) : Matrix{Float64}(r); kw...)
            end
            _tp_err("data/wrong-kind", "Handle $(nameof(typeof(obj))) is not a VARModel and exposes no residuals."; field = "handle")
        end
        p[:data] === nothing && _tp_err("usage/missing-required", "Specify either --handle or --data."; field = "data")
        return fn(load_matrix_input(p[:data]; ctx = c, cols = p[:cols])[1]; kw...)
    end
end

function _tp_make_reg_diag(fn::Function; mode::Symbol = :plain)
    return function (p::Dict{Symbol,Any}, c::ExecutionContext)
        kw = Pair{Symbol,Any}[]
        mode == :bg && push!(kw, :lags => p[:lags])
        mode == :bp && push!(kw, :studentized => p[:studentized])
        mode == :white && push!(kw, :cross_terms => p[:cross_terms])
        if mode == :bp && p[:het_regressors] !== nothing
            push!(kw, :het_regressors => load_matrix_input(p[:het_regressors]; ctx = c)[1])
        end
        p[:handle] !== nothing && return fn(load_handle(p[:handle]; ctx = c); kw...)
        p[:data] === nothing && _tp_err("usage/missing-required", "Specify either --handle (RegModel) or --data."; field = "handle")
        p[:resid_col] === nothing && _tp_err("usage/missing-required",
            "Specify --resid-col when running residual diagnostic tests on raw --data (or pass an estimated regression --handle).";
            field = "resid_col", retryable = true)
        mat, names = load_matrix_input(p[:data]; ctx = c)
        size(mat, 2) >= 2 || _tp_err("data/insufficient-columns", "Diagnostic requires residual and regressor columns."; field = "data")
        ri = _tp_find_col(names, p[:resid_col], "resid_col")
        xi = (p[:indepvars] === nothing || isempty(p[:indepvars])) ? Int[j for j in 1:size(mat, 2) if j != ri] : Int[_tp_find_col(names, s, "indepvars") for s in p[:indepvars]]
        return fn(Vector{Float64}(mat[:, ri]), Matrix{Float64}(mat[:, xi]); kw...)
    end
end

_h_tp_hadri(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_hadri(_tp_load_panel_ur(p, c); trend = p[:trend], hetero = p[:hetero], cs_demean = p[:cs_demean], kernel = p[:kernel], bandwidth = p[:bandwidth] === nothing ? :auto : p[:bandwidth])
_h_tp_breitung(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_breitung(_tp_load_panel_ur(p, c); trend = p[:trend], lags = p[:lags], cs_demean = p[:cs_demean])
_h_tp_fisher_panel(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_fisher_panel(_tp_load_panel_ur(p, c); base = p[:base], combine = p[:combine], lags = _tp_int_or_sym(p[:lags], (:auto, :aic, :bic, :hqic), "lags"), trend = p[:trend], cs_demean = p[:cs_demean])
_h_tp_cips(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_pesaran_cips(_tp_load_panel_ur(p, c); lags = _tp_int_or_sym(p[:lags], (:auto,), "lags"), trend = p[:trend])
_h_tp_moon_perron(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_moon_perron(_tp_load_panel_ur(p, c); r = _tp_int_or_sym(p[:n_factors], (:auto,), "n_factors"), trend = p[:trend])
_h_tp_panic(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_panic(_tp_load_panel_ur(p, c); r = _tp_int_or_sym(p[:n_factors], (:auto,), "n_factors"), method = p[:method], lags = p[:lags] === nothing ? :auto : p[:lags], trend = p[:trend])
_h_tp_panel_ur_sum(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.panel_unit_root_summary(_tp_load_panel_ur(p, c); r = _tp_int_or_sym(p[:n_factors], (:auto,), "n_factors"), lags = _tp_int_or_sym(p[:lags], (:auto,), "lags"))
_h_tp_ab_ar(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_arellano_bond_ar(load_handle(p[:handle]; ctx = c); order = p[:order])
_h_tp_reset(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_reset(load_handle(p[:handle]; ctx = c); powers = p[:powers])
_h_tp_hausman_iia(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_hausman_iia(load_handle(p[:handle]; ctx = c); omit_category = p[:omit_category], clusters = p[:clusters])
_h_tp_shock_indep(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_shock_independence(load_handle(p[:handle]; ctx = c); max_lag = p[:max_lag], rng = c.rng)
_h_tp_gauss_ng(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_gaussian_vs_nongaussian(load_handle(p[:handle]; ctx = c); distribution = p[:distribution], rng = c.rng)
_h_tp_fund(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_fundamentalness(load_handle(p[:handle]; ctx = c); max_lag = p[:max_lag], moments = Symbol[Symbol(m) for m in p[:moments]], n_boot = p[:n_boot], rng = c.rng)
_h_tp_lb_sq(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_ljung_box_squared(_tp_load_vec_or_resid(p, c; allow_direct = true); lags = p[:lags])
_h_tp_arch_lm(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_arch_lm(_tp_load_vec_or_resid(p, c; allow_direct = true), p[:lags])
_h_tp_dw(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_durbin_watson(_tp_load_vec_or_resid(p, c))
_h_tp_sign_bias(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_sign_bias(_tp_load_vec_or_resid(p, c; allow_direct = true))
_h_tp_bartlett_wn(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_bartlett_white_noise(_tp_load_vec_or_resid(p, c))
_h_tp_bds(p::Dict{Symbol,Any}, c::ExecutionContext) = MEM.test_bds(_tp_load_vec_or_resid(p, c; allow_direct = true); m = p[:embed_dims], eps_frac = length(p[:eps_frac]) == 1 ? p[:eps_frac][1] : p[:eps_frac], n_boot = p[:n_boot], rng = c.rng)

function _h_tp_pedroni(p::Dict{Symbol,Any}, c::ExecutionContext)
    pd = load_panel_input(p[:data]; ctx = c, id_col = p[:id_col], time_col = p[:time_col])
    xs = isempty(p[:indepvars]) ? String[v for v in pd.varnames if v != p[:depvar]] : p[:indepvars]
    return MEM.test_pedroni(pd, p[:depvar], xs; trend = p[:trend], bandwidth = _tp_int_or_sym(p[:bandwidth], (:auto,), "bandwidth"), lags = p[:lags])
end

function _h_tp_kao(p::Dict{Symbol,Any}, c::ExecutionContext)
    pd = load_panel_input(p[:data]; ctx = c, id_col = p[:id_col], time_col = p[:time_col])
    xs = isempty(p[:indepvars]) ? String[v for v in pd.varnames if v != p[:depvar]] : p[:indepvars]
    return MEM.test_kao(pd, p[:depvar], xs; lags = _tp_int_or_sym(p[:lags], (:auto,), "lags"), bandwidth = _tp_int_or_sym(p[:bandwidth], (:auto,), "bandwidth"))
end

function _h_tp_westerlund(p::Dict{Symbol,Any}, c::ExecutionContext)
    pd = load_panel_input(p[:data]; ctx = c, id_col = p[:id_col], time_col = p[:time_col])
    xs = isempty(p[:indepvars]) ? String[v for v in pd.varnames if v != p[:depvar]] : p[:indepvars]
    return MEM.test_westerlund(pd, p[:depvar], xs; trend = p[:trend], lags = p[:lags], leads = p[:leads], bandwidth = p[:bandwidth], n_boot = p[:n_boot], rng = c.rng)
end

function _h_tp_fisher_joh(p::Dict{Symbol,Any}, c::ExecutionContext)
    pd = load_panel_input(p[:data]; ctx = c, id_col = p[:id_col], time_col = p[:time_col])
    ys = isempty(p[:cols]) ? String[String(v) for v in pd.varnames] : p[:cols]
    return MEM.test_fisher_johansen(pd, ys; trend = p[:trend], lags = p[:lags], combine = p[:combine])
end

function _h_tp_dh(p::Dict{Symbol,Any}, c::ExecutionContext)
    pd = load_panel_input(p[:data]; ctx = c, id_col = p[:id_col], time_col = p[:time_col])
    return MEM.test_dh_causality(pd, p[:cause], p[:effect]; lags = p[:lags], n_boot = p[:n_boot], rng = c.rng)
end

function _h_tp_neg_w(p::Dict{Symbol,Any}, c::ExecutionContext)
    pd = load_panel_input(p[:data]; ctx = c, id_col = p[:id_col], time_col = p[:time_col], cohort_col = p[:cohort_col])
    return MEM.test_negative_weights(pd, p[:treatment])
end

function _h_tp_granger(p::Dict{Symbol,Any}, c::ExecutionContext)
    obj = load_handle(p[:handle]; ctx = c)
    cv = p[:cause]
    isempty(cv) && throw(FrdcError("usage/missing-required", "Specify >= 1 cause variable name or index via --cause.";
        exit_code = 2, retryable = true, field = "cause"))
    vnames = if hasproperty(obj, :varnames)
        String[String(v) for v in getproperty(obj, :varnames)]
    elseif hasmethod(MEM.nvars, Tuple{typeof(obj)})
        String["y$(i)" for i in 1:MEM.nvars(obj)]
    else
        throw(FrdcError("data/wrong-kind", "Handle $(nameof(typeof(obj))) does not expose variables for Granger testing (expected VARModel or VECMModel).";
            exit_code = 3, field = "handle"))
    end
    cidxs = Int[_tp_find_col(vnames, String(s), "cause") for s in cv]
    eidx = _tp_find_col(vnames, String(p[:effect]), "effect")
    if obj isa MEM.VECMModel && length(cidxs) > 1
        throw(FrdcError("usage/invalid-type", "VECM Granger test accepts a single --cause variable (got $(length(cidxs))).";
            exit_code = 2, retryable = true, field = "cause"))
    end
    return MEM.test_granger(obj, length(cidxs) == 1 ? cidxs[1] : cidxs, eidx)
end

function _h_tp_sargan(p::Dict{Symbol,Any}, c::ExecutionContext)
    obj = load_handle(p[:handle]; ctx = c)
    if obj isa MEM.RegModel || obj isa MEM.PanelIVModel
        df = obj.Z === nothing ? 0 : max(0, size(obj.Z, 2) - length(obj.beta))
        return obj.sargan_stat === nothing ? (J_stat = NaN, p_value = NaN, df = df, valid = false) :
            (J_stat = Float64(obj.sargan_stat), p_value = Float64(obj.sargan_pval), df = df, valid = true)
    end
    return MEM.test_sargan(obj, p[:horizon]; response = p[:response])
end

function _h_tp_ar(p::Dict{Symbol,Any}, c::ExecutionContext)
    kw = Pair{Symbol,Any}[]
    p[:cov_type] !== nothing && push!(kw, :cov_type => p[:cov_type])
    p[:clusters] !== nothing && push!(kw, :clusters => p[:clusters])
    b0 = p[:beta0]
    return MEM.test_anderson_rubin(load_handle(p[:handle]; ctx = c), length(b0) == 1 ? b0[1] : b0; kw...)
end

function _h_tp_weak_iv(p::Dict{Symbol,Any}, c::ExecutionContext)
    if p[:handle] !== nothing
        obj = load_handle(p[:handle]; ctx = c)
        (obj isa MEM.RegModel && obj.first_stage_f !== nothing) && return MEM.test_weak_instruments(Float64[Float64(obj.first_stage_f)]; threshold = p[:threshold])
        return MEM.test_weak_instruments(obj; threshold = p[:threshold])
    end
    p[:f_stats] === nothing && _tp_err("usage/missing-required", "Specify --handle or --f-stats."; field = "handle")
    return MEM.test_weak_instruments(p[:f_stats]; threshold = p[:threshold])
end

function _h_tp_overid(p::Dict{Symbol,Any}, c::ExecutionContext)
    res = load_handle(p[:handle]; ctx = c)
    kw = Pair{Symbol,Any}[:n_boot => p[:n_boot], :rng => c.rng]
    p[:restrictions] !== nothing && push!(kw, :restrictions => _tp_json_mat(p[:restrictions], "restrictions"))
    return p[:var_handle] !== nothing ? MEM.test_overidentification(load_handle(p[:var_handle]; ctx = c), res; kw...) : MEM.test_overidentification(res; kw...)
end

function _h_tp_hansen_lin(p::Dict{Symbol,Any}, c::ExecutionContext)
    mat, names = load_matrix_input(p[:data]; ctx = c)
    n, nc = size(mat)
    nc >= 3 || _tp_err("data/insufficient-columns", "Hansen linearity test needs y, X, and threshold variable."; field = "data")
    yi = _tp_find_col(names, p[:depvar], "depvar")
    qi = p[:threshold_var] === nothing ? nc : _tp_find_col(names, p[:threshold_var], "threshold_var")
    xi = (p[:indepvars] === nothing || isempty(p[:indepvars])) ? Int[j for j in 1:nc if j != yi && j != qi] : Int[_tp_find_col(names, s, "indepvars") for s in p[:indepvars]]
    Xc = Matrix{Float64}(mat[:, xi])
    has_c = n > 1 && any(j -> all(==(Xc[1, j]), @view Xc[:, j]), 1:size(Xc, 2))
    return MEM.test_hansen_linearity(Vector{Float64}(mat[:, yi]), (p[:intercept] && !has_c) ? hcat(ones(Float64, n), Xc) : Xc, Vector{Float64}(mat[:, qi]); trim = p[:trim], n_boot = p[:n_boot], rng = c.rng)
end

function _h_tp_star_lin(p::Dict{Symbol,Any}, c::ExecutionContext)
    y = load_vector_input(p[:data]; ctx = c, col = p[:col])[1]
    kw = Pair{Symbol,Any}[:d => p[:delay]]
    p[:transition_var] !== nothing && push!(kw, :s => load_vector_input(p[:data]; ctx = c, col = p[:transition_var])[1])
    return MEM.test_star_linearity(y, p[:ar_order]; kw...)
end

function _tp_make_fc_pair(fn::Function, has_loss::Bool)
    return function (p::Dict{Symbol,Any}, c::ExecutionContext)
        mat, names = load_matrix_input(p[:data]; ctx = c)
        kw = Pair{Symbol,Any}[:h => p[:horizon], :kernel => p[:kernel], :alternative => p[:alternative]]
        has_loss && push!(kw, :loss => p[:loss], :hln => p[:hln])
        has_any_fc3 = (p[:actual] !== nothing) || (p[:fc1] !== nothing) || (p[:fc2] !== nothing)
        has_all_fc3 = (p[:actual] !== nothing) && (p[:fc1] !== nothing) && (p[:fc2] !== nothing)
        if has_any_fc3 && !has_all_fc3
            miss = String[k for k in ("actual", "fc1", "fc2") if p[Symbol(k)] === nothing]
            _tp_err("usage/missing-required", "Specify all three of --actual, --fc1, and --fc2 (missing: $(join(miss, ", "))).";
                field = miss[1], retryable = true)
        end
        if has_all_fc3
            return fn(Vector{Float64}(mat[:, _tp_find_col(names, p[:actual], "actual")]),
                      Vector{Float64}(mat[:, _tp_find_col(names, p[:fc1], "fc1")]),
                      Vector{Float64}(mat[:, _tp_find_col(names, p[:fc2], "fc2")]); kw...)
        end
        size(mat, 2) >= 2 || _tp_err("data/insufficient-columns", "Forecast comparison requires >= 2 columns."; field = "data")
        if size(mat, 2) >= 3 && (p[:col1] === nothing || p[:col2] === nothing)
            _tp_err("usage/missing-required",
                "Dataset has $(size(mat, 2)) columns; specify both --col1 and --col2 (forecast errors) or all three of --actual, --fc1, and --fc2.";
                field = p[:col1] === nothing ? "col1" : "col2", retryable = true)
        end
        i1 = p[:col1] === nothing ? 1 : _tp_find_col(names, p[:col1], "col1")
        i2 = p[:col2] === nothing ? (i1 == 1 ? 2 : 1) : _tp_find_col(names, p[:col2], "col2")
        return fn(Vector{Float64}(mat[:, i1]), Vector{Float64}(mat[:, i2]); kw...)
    end
end

function _h_tp_mz(p::Dict{Symbol,Any}, c::ExecutionContext)
    mat, names = load_matrix_input(p[:data]; ctx = c)
    size(mat, 2) >= 2 || _tp_err("data/insufficient-columns", "Mincer-Zarnowitz requires >= 2 columns."; field = "data")
    ia = p[:actual] === nothing ? 1 : _tp_find_col(names, p[:actual], "actual")
    if1 = p[:forecast] === nothing ? (ia == 1 ? 2 : 1) : _tp_find_col(names, p[:forecast], "forecast")
    return MEM.test_mincer_zarnowitz(Vector{Float64}(mat[:, ia]), Vector{Float64}(mat[:, if1]); lags = p[:lags], kernel = p[:kernel])
end

function _h_tp_encomp(p::Dict{Symbol,Any}, c::ExecutionContext)
    mat, names = load_matrix_input(p[:data]; ctx = c)
    size(mat, 2) >= 3 || _tp_err("data/insufficient-columns", "Encompassing test requires >= 3 columns."; field = "data")
    ia = p[:actual] === nothing ? 1 : _tp_find_col(names, p[:actual], "actual")
    i1 = p[:fc1] === nothing ? 2 : _tp_find_col(names, p[:fc1], "fc1")
    i2 = p[:fc2] === nothing ? 3 : _tp_find_col(names, p[:fc2], "fc2")
    return MEM.test_encompassing(Vector{Float64}(mat[:, ia]), Vector{Float64}(mat[:, i1]), Vector{Float64}(mat[:, i2]); lags = p[:lags], kernel = p[:kernel])
end

function _h_tp_weak_exog(p::Dict{Symbol,Any}, c::ExecutionContext)
    isempty(p[:variables]) && _tp_err("usage/missing-required", "Specify >= 1 variable via --variables."; field = "variables")
    vars_arg = Any[let v = tryparse(Int, strip(s)); v === nothing ? String(s) : v end for s in p[:variables]]
    return MEM.test_weak_exogeneity(load_handle(p[:handle]; ctx = c), vars_arg)
end

function _tp_zero_int(v, idx::Int, arity::Int)::Int
    !(v isa Bool) && v isa Integer && return Int(v)
    v isa AbstractFloat && isfinite(v) && isinteger(v) && return Int(v)
    throw(FrdcError("usage/invalid-type", "Invalid --zeros entry #$(idx): expected $(arity)-element integer array, got $(repr(v)).";
        exit_code = 2, retryable = true, field = "zeros", got = string(v)))
end

function _tp_build_svar_hyp(kind::Symbol, n::Int, p::Dict{Symbol,Any})
    if kind == :recursiveness
        return p[:ordering] === nothing ? MEM.recursiveness_hypothesis(n) : MEM.recursiveness_hypothesis(n; ordering = p[:ordering])
    elseif kind == :impact_zero || kind == :long_run
        raw = p[:zeros]
        (raw isa AbstractVector && !isempty(raw)) || _tp_err("usage/missing-required", "Specify --zeros JSON array of [i,j] pairs."; field = "zeros")
        z = Tuple{Int,Int}[]
        for (idx, q) in enumerate(raw)
            (q isa AbstractVector && length(q) == 2) || throw(FrdcError("usage/invalid-type",
                "Invalid --zeros entry #$(idx): expected 2-element [i, j] pair, got $(repr(q)).";
                exit_code = 2, retryable = true, field = "zeros", got = string(q)))
            push!(z, (_tp_zero_int(q[1], idx, 2), _tp_zero_int(q[2], idx, 2)))
        end
        return kind == :impact_zero ? MEM.impact_zero_hypothesis(n, z) : MEM.long_run_hypothesis(n, z)
    elseif kind == :impact_linear
        R = _tp_json_mat(p[:restrictions], "restrictions")
        return MEM.impact_linear_hypothesis(R, p[:rhs] === nothing ? zeros(Float64, size(R, 1)) : p[:rhs])
    elseif kind == :horizon_irf
        raw = p[:zeros]
        (raw isa AbstractVector && !isempty(raw)) || _tp_err("usage/missing-required", "Specify --zeros JSON array of [i,j,h] triples."; field = "zeros")
        z = Tuple{Int,Int,Int}[]
        for (idx, q) in enumerate(raw)
            (q isa AbstractVector && length(q) == 3) || throw(FrdcError("usage/invalid-type",
                "Invalid --zeros entry #$(idx): expected 3-element [i, j, h] triple, got $(repr(q)).";
                exit_code = 2, retryable = true, field = "zeros", got = string(q)))
            push!(z, (_tp_zero_int(q[1], idx, 3), _tp_zero_int(q[2], idx, 3), _tp_zero_int(q[3], idx, 3)))
        end
        return MEM.horizon_irf_hypothesis(n, z)
    end
    _tp_err("usage/invalid-choice", "Unsupported hypothesis ':$(kind)'."; field = "hypothesis", got = string(kind))
end

function _h_tp_svar_hyp(p::Dict{Symbol,Any}, c::ExecutionContext)
    res = load_handle(p[:handle]; ctx = c)
    n = hasproperty(res, :B) ? size(res.B, 1) : size(res.B0, 1)
    if res isa MEM.LanneLuotoGMMResult
        kw = Pair{Symbol,Any}[:max_iter => p[:max_iter], :tol => p[:tol], :rng => c.rng]
        p[:method] !== nothing && push!(kw, :method => p[:method])
        if p[:hypothesis] == :matrix
            R = _tp_json_mat(p[:restrictions], "restrictions")
            return p[:rhs] === nothing ? MEM.test_svar_hypothesis(res, R; kw...) : MEM.test_svar_hypothesis(res, R, p[:rhs]; kw...)
        end
        return MEM.test_svar_hypothesis(res, _tp_build_svar_hyp(p[:hypothesis], n, p); kw...)
    end
    kw = Pair{Symbol,Any}[:bootstrap => p[:bootstrap], :n_boot => p[:n_boot], :max_iter => p[:max_iter], :g_tol => p[:g_tol], :rng => c.rng]
    p[:method] !== nothing && push!(kw, :method => p[:method])
    p[:cov_type] !== nothing && push!(kw, :cov_type => p[:cov_type])
    return MEM.test_svar_hypothesis(res, _tp_build_svar_hyp(p[:hypothesis], n, p); kw...)
end

function _h_tp_qfm_span(p::Dict{Symbol,Any}, c::ExecutionContext)
    qfm = load_handle(p[:handle]; ctx = c)
    p[:pca_handle] !== nothing && return MEM.test_qfm_spanning(qfm, load_handle(p[:pca_handle]; ctx = c); threshold = p[:threshold])
    kw = Pair{Symbol,Any}[:r_pca => _tp_int_or_sym(p[:r_pca], (:auto,), "r_pca"), :criterion => p[:criterion], :threshold => p[:threshold]]
    p[:r_max] !== nothing && push!(kw, :r_max => p[:r_max])
    p[:standardize] !== nothing && push!(kw, :standardize => p[:standardize])
    return p[:data] !== nothing ? MEM.test_qfm_spanning(qfm, load_matrix_input(p[:data]; ctx = c, cols = p[:cols])[1]; kw...) : MEM.test_qfm_spanning(qfm; kw...)
end

function _h_tp_qfm_const(p::Dict{Symbol,Any}, c::ExecutionContext)
    kw = Pair{Symbol,Any}[:n_boot => p[:n_boot], :block_length => p[:block_length], :bootstrap => p[:bootstrap], :threaded => p[:threaded], :max_iter => p[:max_iter], :tol => p[:tol], :rng => c.rng]
    p[:handle] !== nothing && return MEM.test_qfm_loading_constancy(load_handle(p[:handle]; ctx = c), p[:tau1], p[:tau2]; kw...)
    p[:data] === nothing && _tp_err("usage/missing-required", "Specify --handle (QuantileFactorGrid) or --data."; field = "handle")
    push!(kw, :r => _tp_int_or_sym(p[:n_factors], (:auto,), "n_factors"))
    return MEM.test_qfm_loading_constancy(load_matrix_input(p[:data]; ctx = c, cols = p[:cols])[1], p[:tau1], p[:tau2]; kw...)
end

function _h_tp_factor_break(p::Dict{Symbol,Any}, c::ExecutionContext)
    p[:handle] !== nothing && return MEM.test_factor_break(load_handle(p[:handle]; ctx = c); method = p[:method])
    p[:data] === nothing && _tp_err("usage/missing-required", "Specify --handle (FactorModel) or --data."; field = "data")
    mat = load_matrix_input(p[:data]; ctx = c, cols = p[:cols])[1]
    dts = _v220_extract_ts_dates(p[:data], c)
    dkw = (dts !== nothing && length(dts) == size(mat, 1)) ? (; dates = dts) : (;)
    return p[:n_factors] === nothing ? MEM.test_factor_break(mat; method = p[:method], dkw...) : MEM.test_factor_break(mat, p[:n_factors]; method = p[:method], dkw...)
end

function _h_tp_suff_info(p::Dict{Symbol,Any}, c::ExecutionContext)
    a1 = p[:handle] !== nothing ? load_handle(p[:handle]; ctx = c) :
         (p[:data] !== nothing ? load_matrix_input(p[:data]; ctx = c, cols = p[:cols])[1] : _tp_err("usage/missing-required", "Specify --handle or --data."; field = "handle"))
    a2 = p[:factor_handle] !== nothing ? load_handle(p[:factor_handle]; ctx = c) :
         (p[:panel_data] !== nothing ? load_matrix_input(p[:panel_data]; ctx = c)[1] : _tp_err("usage/missing-required", "Specify --factor-handle or --panel-data."; field = "panel_data"))
    return MEM.test_sufficient_information(a1, a2; r_max = p[:r_max], p_f = p[:p_f])
end

_h_tp_anova(p::Dict{Symbol,Any}, c::ExecutionContext) = let (y, g) = _tp_load_val_grp(p, c); MEM.test_anova(y, g; equal_var = p[:equal_var]) end
_h_tp_equality(p::Dict{Symbol,Any}, c::ExecutionContext) = let (y, g) = _tp_load_val_grp(p, c); MEM.test_equality(y, g; test = p[:test], equal_var = p[:equal_var], mu = p[:mu], alpha = p[:alpha]) end

function _h_tp_t(p::Dict{Symbol,Any}, c::ExecutionContext)
    x = load_vector_input(p[:data]; ctx = c, col = p[:col1])[1]
    if p[:data2] !== nothing
        return MEM.test_t(x, load_vector_input(p[:data2]; ctx = c, col = p[:col2])[1]; paired = p[:paired], equal_var = p[:equal_var], mu = p[:mu])
    elseif p[:col2] !== nothing
        return MEM.test_t(x, load_vector_input(p[:data]; ctx = c, col = p[:col2])[1]; paired = p[:paired], equal_var = p[:equal_var], mu = p[:mu])
    end
    return MEM.test_t(x; mu = p[:mu])
end

function _h_tp_cor(p::Dict{Symbol,Any}, c::ExecutionContext)
    kw = Pair{Symbol,Any}[:method => p[:method], :alpha => p[:alpha]]
    p[:conf_level] !== nothing && push!(kw, :conf_level => p[:conf_level])
    x = load_vector_input(p[:data]; ctx = c, col = p[:col1])[1]
    y = if p[:data2] !== nothing
        load_vector_input(p[:data2]; ctx = c, col = p[:col2])[1]
    else
        mat, names = load_matrix_input(p[:data]; ctx = c)
        size(mat, 2) >= 2 || _tp_err("data/insufficient-columns", "Correlation test requires 2 variables."; field = "data")
        c1 = p[:col1] === nothing ? 1 : _tp_find_col(names, p[:col1], "col1")
        Vector{Float64}(mat[:, p[:col2] === nothing ? (c1 == 1 ? 2 : 1) : _tp_find_col(names, p[:col2], "col2")])
    end
    return MEM.test_cor(x, y; kw...)
end

"""
    register_teststat_panel_diag_ops!()

Register panel unit-root/cointegration/causality/diagnostic tests and normality,
serial, heteroskedasticity, linearity, forecast, IV, VAR/SVAR, factor, and
classical hypothesis tests under `:teststat`.
"""
function register_teststat_panel_diag_ops!()::Nothing
    pur_p = () -> ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Wide T x N matrix or PanelData."), _tp_p(:id_col, :string; desc = "Panel entity column."),
        _tp_p(:time_col, :string; desc = "Panel time column."), _tp_p(:col, :string; desc = "Panel variable column."), _tp_p(:cols, :array_string; desc = "Matrix columns."),
    ]
    pc_p = () -> ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Panel dataset."), _tp_p(:id_col, :string; desc = "Entity column."), _tp_p(:time_col, :string; desc = "Time column."),
    ]
    h1_p = () -> ParamSpec[_tp_p(:handle, :handle; req = true, desc = "Estimated model or result handle.")]
    h2_p = () -> ParamSpec[_tp_p(:handle1, :handle; req = true, desc = "First model handle."), _tp_p(:handle2, :handle; req = true, desc = "Second model handle.")]
    norm_p = () -> ParamSpec[_tp_p(:handle, :handle; desc = "VARModel or residual-exposing handle."), _tp_p(:data, :path; desc = "Residual matrix (if --handle omitted)."), _tp_p(:cols, :array_string; desc = "Optional columns.")]
    ser_p = () -> ParamSpec[_tp_p(:data, :path; desc = "Univariate series (if --handle omitted)."), _tp_p(:col, :string; desc = "Series column."), _tp_p(:handle, :handle; desc = "Model handle.")]
    rx_p = () -> ParamSpec[_tp_p(:handle, :handle; desc = "RegModel handle."), _tp_p(:data, :path; desc = "Data with residuals and X."), _tp_p(:resid_col, :string; desc = "Residual column."), _tp_p(:indepvars, :array_string; desc = "Regressor columns.")]

    # Panel unit-root tests (9 ops)
    for (id, sym, fn, tr_ch, sm) in (
        ("test.llc", :test_llc, MEM.test_llc, ["none", "constant", "trend"], "Levin-Lin-Chu (2002) panel unit-root test."),
        ("test.ips", :test_ips, MEM.test_ips, ["constant", "trend"], "Im-Pesaran-Shin (2003) heterogeneous panel unit-root test."),
    )
        _tp_reg!(id, sym, _tp_make_panel_ur1(fn), vcat(pur_p(), ParamSpec[
            _tp_p(:trend, :symbol; def = :constant, ch = tr_ch, desc = "Deterministics.", ukw = :trend), _tp_p(:lags, :string; def = "auto", desc = "Lags ('auto'/int).", ukw = :lags),
            _tp_p(:max_lags, :int; desc = "Max lags.", ukw = :max_lags), _tp_p(:criterion, :symbol; def = :aic, ch = ["aic", "bic", "hqic"], desc = "Lag IC.", ukw = :criterion),
            _tp_p(:cs_demean, :bool; def = false, desc = "Cross-sectional demean.", ukw = :cs_demean),
        ]), sm, ["test", "panel", "unit-root"]; plot = true)
    end
    _tp_reg!("test.hadri", :test_hadri, _h_tp_hadri, vcat(pur_p(), ParamSpec[
        _tp_p(:trend, :symbol; def = :constant, ch = ["constant", "trend"], desc = "Deterministics.", ukw = :trend),
        _tp_p(:hetero, :bool; def = true, desc = "Heteroskedastic LRV.", ukw = :hetero), _tp_p(:cs_demean, :bool; def = false, desc = "CS demean.", ukw = :cs_demean),
        _tp_p(:kernel, :symbol; def = :qs, ch = ["qs", "bartlett"], desc = "LRV kernel (qs or bartlett).", ukw = :kernel),
        _tp_p(:bandwidth, :int; desc = "Optional non-negative LRV bandwidth (omit for automatic).", ukw = :bandwidth),
    ]), "Hadri (2000) LM panel stationarity test.", ["test", "panel", "unit-root", "hadri"]; plot = true)
    _tp_reg!("test.breitung", :test_breitung, _h_tp_breitung, vcat(pur_p(), ParamSpec[
        _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministics.", ukw = :trend),
        _tp_p(:lags, :int; def = 0, desc = "Augmenting lags.", ukw = :lags), _tp_p(:cs_demean, :bool; def = false, desc = "CS demean.", ukw = :cs_demean),
    ]), "Breitung (2000) pooled panel unit-root test.", ["test", "panel", "unit-root", "breitung"]; plot = true)
    _tp_reg!("test.fisher-panel", :test_fisher_panel, _h_tp_fisher_panel, vcat(pur_p(), ParamSpec[
        _tp_p(:base, :symbol; def = :adf, ch = ["adf", "pp"], desc = "Base test.", ukw = :base), _tp_p(:combine, :symbol; def = :mw, ch = ["mw", "choi", "logit", "pm"], desc = "Combination rule.", ukw = :combine),
        _tp_p(:lags, :string; def = "auto", desc = "Lags ('auto', 'aic', 'bic', 'hqic', or integer).", ukw = :lags), _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministics.", ukw = :trend),
        _tp_p(:cs_demean, :bool; def = false, desc = "CS demean.", ukw = :cs_demean),
    ]), "Maddala-Wu / Choi Fisher panel unit-root test.", ["test", "panel", "unit-root", "fisher"]; plot = true)
    _tp_reg!("test.pesaran-cips", :test_pesaran_cips, _h_tp_cips, vcat(pur_p(), ParamSpec[
        _tp_p(:lags, :string; def = "auto", desc = "CADF lags ('auto'/int).", ukw = :lags), _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministics.", ukw = :trend),
    ]), "Pesaran (2007) CIPS panel unit-root test.", ["test", "panel", "unit-root", "cips"]; plot = true)
    _tp_reg!("test.moon-perron", :test_moon_perron, _h_tp_moon_perron, vcat(pur_p(), ParamSpec[
        _tp_p(:n_factors, :string; def = "auto", desc = "Factors r ('auto'/int).", ukw = :r),
        _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministics.", ukw = :trend),
    ]), "Moon-Perron (2004) factor-defactored panel unit-root test.", ["test", "panel", "unit-root", "moon-perron"]; plot = true)
    _tp_reg!("test.panic", :test_panic, _h_tp_panic, vcat(pur_p(), ParamSpec[
        _tp_p(:n_factors, :string; def = "auto", desc = "Factors r ('auto'/int).", ukw = :r), _tp_p(:method, :symbol; def = :pooled, ch = ["pooled", "individual"], desc = "PANIC mode.", ukw = :method),
        _tp_p(:lags, :int; desc = "Optional non-negative ADF lag order (omit for automatic).", ukw = :lags),
        _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministics.", ukw = :trend),
    ]), "Bai-Ng (2004) PANIC panel unit-root test.", ["test", "panel", "unit-root", "panic"]; plot = true)
    _tp_reg!("test.panel-unit-root-summary", :panel_unit_root_summary, _h_tp_panel_ur_sum, vcat(pur_p(), ParamSpec[
        _tp_p(:n_factors, :string; def = "auto", desc = "Factors r ('auto'/int).", ukw = :r), _tp_p(:lags, :string; def = "auto", desc = "Lags ('auto'/int).", ukw = :lags),
    ]), "Comprehensive 1st- and 2nd-generation panel unit-root battery.", ["test", "panel", "unit-root", "summary"])

    # Panel cointegration, causality & DiD (6 ops)
    _tp_reg!("test.pedroni", :test_pedroni, _h_tp_pedroni, vcat(pc_p(), ParamSpec[
        _tp_p(:depvar, :string; req = true, desc = "Dependent column."), _tp_p(:indepvars, :array_string; def = String[], desc = "Regressors."),
        _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministics.", ukw = :trend),
        _tp_p(:bandwidth, :string; def = "auto", desc = "NW bandwidth ('auto'/int).", ukw = :bandwidth), _tp_p(:lags, :int; def = 2, desc = "Residual ADF lags.", ukw = :lags),
    ]), "Pedroni (1999, 2004) 7-statistic panel cointegration test.", ["test", "panel", "cointegration", "pedroni"])
    _tp_reg!("test.kao", :test_kao, _h_tp_kao, vcat(pc_p(), ParamSpec[
        _tp_p(:depvar, :string; req = true, desc = "Dependent column."), _tp_p(:indepvars, :array_string; def = String[], desc = "Regressors."),
        _tp_p(:lags, :string; def = "auto", desc = "ADF lags ('auto'/int).", ukw = :lags), _tp_p(:bandwidth, :string; def = "auto", desc = "LRV bandwidth ('auto'/int).", ukw = :bandwidth),
    ]), "Kao (1999) homogeneous panel cointegration test.", ["test", "panel", "cointegration", "kao"])
    _tp_reg!("test.westerlund", :test_westerlund, _h_tp_westerlund, vcat(pc_p(), ParamSpec[
        _tp_p(:depvar, :string; req = true, desc = "Dependent column."), _tp_p(:indepvars, :array_string; def = String[], desc = "Regressors (1..6)."),
        _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministics.", ukw = :trend), _tp_p(:lags, :int; def = 1, desc = "ECM lags.", ukw = :lags),
        _tp_p(:leads, :int; def = 0, desc = "ECM leads.", ukw = :leads), _tp_p(:bandwidth, :int; def = 2, desc = "Bandwidth.", ukw = :bandwidth), _tp_p(:n_boot, :int; def = 0, desc = "Bootstrap reps.", ukw = :n_boot),
    ]), "Westerlund (2007) ECM panel cointegration test.", ["test", "panel", "cointegration", "westerlund"]; extra_ukw = [:rng])
    _tp_reg!("test.fisher-johansen", :test_fisher_johansen, _h_tp_fisher_joh, vcat(pc_p(), ParamSpec[
        _tp_p(:cols, :array_string; def = String[], desc = "Variables (>= 2)."),
        _tp_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "unrestricted_constant", "trend", "unrestricted_trend"], desc = "Deterministics.", ukw = :trend),
        _tp_p(:lags, :int; def = 2, desc = "VAR lags.", ukw = :lags), _tp_p(:combine, :symbol; def = :mw, ch = ["mw", "choi"], desc = "Combination rule.", ukw = :combine),
    ]), "Maddala-Wu Fisher-Johansen panel cointegration test.", ["test", "panel", "cointegration", "johansen"])
    _tp_reg!("test.dh-causality", :test_dh_causality, _h_tp_dh, vcat(pc_p(), ParamSpec[
        _tp_p(:cause, :string; req = true, desc = "Cause column."), _tp_p(:effect, :string; req = true, desc = "Effect column."),
        _tp_p(:lags, :int; def = 1, desc = "Lags >= 1.", ukw = :lags), _tp_p(:n_boot, :int; def = 0, desc = "Bootstrap reps.", ukw = :n_boot),
    ]), "Dumitrescu-Hurlin (2012) panel Granger non-causality test.", ["test", "panel", "causality"]; extra_ukw = [:rng])
    _tp_reg!("test.negative-weights", :test_negative_weights, _h_tp_neg_w, vcat(pc_p(), ParamSpec[
        _tp_p(:cohort_col, :string; desc = "Optional cohort column."), _tp_p(:treatment, :string; req = true, desc = "Treatment column."),
    ]), "de Chaisemartin-D'Haultfoeuille TWFE negative-weights diagnostic.", ["test", "did", "panel", "negative-weights"])

    # Single-handle & dual-handle zero-kwarg diagnostics (15 ops)
    for (id, sym, fn, desc, tags) in (
        ("test.pesaran-cd", :test_pesaran_cd, MEM.test_pesaran_cd, "Pesaran (2004) cross-sectional dependence test.", ["test", "panel", "pesaran-cd"]),
        ("test.fixed-effects", :test_fixed_effects, MEM.test_fixed_effects, "F-test for panel entity fixed effects.", ["test", "panel", "fixed-effects"]),
        ("test.breusch-pagan-lm", :test_breusch_pagan_lm, MEM.test_breusch_pagan_lm, "Breusch-Pagan LM test for random effects.", ["test", "panel", "random-effects"]),
        ("test.wooldridge-ar", :test_wooldridge_ar, MEM.test_wooldridge_ar, "Wooldridge (2002) panel serial correlation test.", ["test", "panel", "serial"]),
        ("test.modified-wald", :test_modified_wald, MEM.test_modified_wald, "Modified Wald groupwise heteroskedasticity test.", ["test", "panel", "heteroskedasticity"]),
        ("test.granger-all", :test_granger_all, MEM.test_granger_all, "All pairwise Granger non-causality tests for VARModel.", ["test", "var", "granger"]),
        ("test.hansen-j", :test_hansen_j, MEM.test_hansen_j, "Hansen J-test for overidentifying restrictions (GMM/SMM/PVAR).", ["test", "gmm", "overidentification"]),
        ("test.dispersion", :test_dispersion, MEM.test_dispersion, "Cameron-Trivedi overdispersion test for PoissonModel.", ["test", "count", "dispersion"]),
        ("test.brant", :test_brant, MEM.test_brant, "Brant parallel-lines test for OrderedLogitModel.", ["test", "ordered", "brant"]),
        ("test.pretrend", :test_pretrend, MEM.test_pretrend, "Joint pre-treatment parallel-trends test for DiD / LP-DiD.", ["test", "did", "pretrend"]),
        ("test.shock-gaussianity", :test_shock_gaussianity, MEM.test_shock_gaussianity, "Test recovered SVAR shocks for non-Gaussianity.", ["test", "svar", "nongaussian"]),
        ("test.symmetry", :test_symmetry, MEM.test_symmetry, "Long-run and short-run asymmetry Wald tests for NARDLModel.", ["test", "nardl", "symmetry"]),
    )
        _tp_reg!(id, sym, _tp_h1(fn), h1_p(), desc, tags; acc = true, prod = (id != "test.granger-all"), plot = (id != "test.granger-all"))
    end
    _tp_reg!("test.hausman", :test_hausman, _tp_h2(MEM.test_hausman), h2_p(), "Hausman specification test (FE vs RE, or PMG vs MG).", ["test", "panel", "hausman"]; acc = true)
    _tp_reg!("test.lr", :test_lr, _tp_h2(MEM.test_lr), h2_p(), "Likelihood-ratio (LR) test for nested models.", ["test", "comparison", "lr"]; acc = true)
    _tp_reg!("test.lm", :test_lm, _tp_h2(MEM.test_lm), h2_p(), "Lagrange-multiplier (Rao score) test for nested models.", ["test", "comparison", "lm"]; acc = true)

    # Parameterized handle diagnostics (11 ops)
    _tp_reg!("test.arellano-bond-ar", :test_arellano_bond_ar, _h_tp_ab_ar, vcat(h1_p(), [_tp_p(:order, :int; def = 2, desc = "AR order (1 or 2).", ukw = :order)]),
        "Arellano-Bond AR(1)/AR(2) test on dynamic panel or PVARModel residuals.", ["test", "panel", "arellano-bond"]; acc = true)
    _tp_reg!("test.granger", :test_granger, _h_tp_granger, vcat(h1_p(), ParamSpec[
        _tp_p(:cause, :array_string; req = true, desc = "Cause variable name(s) or 1-based index(es)."),
        _tp_p(:effect, :string; req = true, desc = "Effect variable name or 1-based index."),
    ]), "Pairwise or block Granger non-causality test (VAR/VECM).", ["test", "var", "vecm", "granger"]; acc = true)
    _tp_reg!("test.reset", :test_reset, _h_tp_reset, vcat(h1_p(), [_tp_p(:powers, :array_int; def = [2, 3, 4], desc = "Fitted powers >= 2.", ukw = :powers)]),
        "Ramsey RESET functional-form misspecification test.", ["test", "regression", "reset"]; acc = true)
    _tp_reg!("test.sargan", :test_sargan, _h_tp_sargan, vcat(h1_p(), ParamSpec[
        _tp_p(:horizon, :int; def = 0, desc = "LP-IV horizon h."),
        _tp_p(:response, :int; desc = "Optional 1-based LP-IV response index.", ukw = :response),
    ]), "Sargan-Hansen J-test for overidentifying IV restrictions.", ["test", "iv", "sargan"]; acc = true, prod = false, plot = false)
    _tp_reg!("test.anderson-rubin", :test_anderson_rubin, _h_tp_ar, vcat(h1_p(), ParamSpec[
        _tp_p(:beta0, :array_float; req = true, desc = "Hypothesized endogenous slope(s)."),
        _tp_p(:cov_type, :symbol; ch = ["ols", "hc0", "hc1", "hc2", "hc3", "cluster", "twoway", "driscoll_kraay"], desc = "Covariance override.", ukw = :cov_type),
        _tp_p(:clusters, :array_int; desc = "Cluster ids.", ukw = :clusters),
    ]), "Anderson-Rubin weak-instrument-robust test.", ["test", "iv", "anderson-rubin"]; acc = true)
    _tp_reg!("test.weak-instruments", :test_weak_instruments, _h_tp_weak_iv, ParamSpec[
        _tp_p(:handle, :handle; desc = "LPIVModel or IV RegModel handle."), _tp_p(:f_stats, :array_float; desc = "First-stage F vector."),
        _tp_p(:threshold, :float; def = 10.0, desc = "Staiger-Stock rule-of-thumb first-stage F threshold (default 10.0).", ukw = :threshold),
    ], "Staiger-Stock rule-of-thumb weak-instrument F diagnostic (default threshold 10.0; not tabulated Stock-Yogo critical values).", ["test", "iv", "weak-instruments"]; acc = true, prod = false, plot = false)
    _tp_reg!("test.overidentification", :test_overidentification, _h_tp_overid, ParamSpec[
        _tp_p(:handle, :handle; req = true, desc = "SVAR/ICA/non-Gaussian identification handle."), _tp_p(:var_handle, :handle; desc = "Parent VARModel handle."),
        _tp_p(:restrictions, :json; desc = "Optional restriction matrix.", ukw = :restrictions), _tp_p(:n_boot, :int; def = 999, desc = "Bootstrap reps.", ukw = :n_boot),
    ], "Overidentification test for structural SVAR/SVEC models.", ["test", "svar", "overidentification"]; acc = true, extra_ukw = [:rng])
    _tp_reg!("test.hausman-iia", :test_hausman_iia, _h_tp_hausman_iia, vcat(h1_p(), ParamSpec[
        _tp_p(:omit_category, :int; req = true, desc = "Category to omit.", ukw = :omit_category),
        _tp_p(:clusters, :array_int; desc = "Optional cluster IDs (required for clustered models).", ukw = :clusters),
    ]), "Hausman-McFadden IIA test for multinomial logit.", ["test", "mlogit", "iia"]; acc = true)
    _tp_reg!("test.shock-independence", :test_shock_independence, _h_tp_shock_indep, vcat(h1_p(), [_tp_p(:max_lag, :int; def = 10, desc = "Max lag.", ukw = :max_lag)]),
        "Portmanteau and distance-covariance shock independence test.", ["test", "svar", "independence"]; acc = true, extra_ukw = [:rng])
    _tp_reg!("test.gaussian-vs-nongaussian", :test_gaussian_vs_nongaussian, _h_tp_gauss_ng, vcat(h1_p(), [
        _tp_p(:distribution, :symbol; def = :student_t, ch = ["student_t", "mixture_normal", "mixture_normal_asym", "pml", "skew_normal"], desc = "Non-Gaussian family.", ukw = :distribution),
    ]), "LR test of Gaussian vs non-Gaussian SVAR shocks.", ["test", "svar", "nongaussian"]; acc = true, extra_ukw = [:rng])
    _tp_reg!("test.fundamentalness", :test_fundamentalness, _h_tp_fund, vcat(h1_p(), ParamSpec[
        _tp_p(:max_lag, :int; def = 6, desc = "Max lead/lag.", ukw = :max_lag), _tp_p(:moments, :array_string; def = ["skew", "kurt"], desc = "Moments.", ukw = :moments),
        _tp_p(:n_boot, :int; def = 499, desc = "Bootstrap reps.", ukw = :n_boot),
    ]), "Higher-order moment test of structural shock fundamentalness.", ["test", "svar", "fundamentalness"]; acc = true, extra_ukw = [:rng])

    # Normality tests (5 ops)
    _tp_reg!("test.jarque-bera", :test_jarque_bera, _tp_make_norm(MEM.test_jarque_bera; opt_key = :method),
        vcat(norm_p(), [_tp_p(:method, :symbol; def = :multivariate, ch = ["multivariate", "component"], desc = "JB variant.", ukw = :method)]),
        "Multivariate or componentwise Jarque-Bera normality test.", ["test", "normality", "jarque-bera"]; acc = true)
    _tp_reg!("test.doornik-hansen", :test_doornik_hansen, _tp_make_norm(MEM.test_doornik_hansen), norm_p(), "Doornik-Hansen multivariate normality test.", ["test", "normality", "doornik-hansen"]; acc = true)
    _tp_reg!("test.mardia", :test_mardia, _tp_make_norm(MEM.test_mardia; opt_key = :type),
        vcat(norm_p(), [_tp_p(:type, :symbol; def = :both, ch = ["both", "skewness", "kurtosis"], desc = "Mardia component.", ukw = :type)]),
        "Mardia multivariate skewness and kurtosis test.", ["test", "normality", "mardia"]; acc = true)
    _tp_reg!("test.henze-zirkler", :test_henze_zirkler, _tp_make_norm(MEM.test_henze_zirkler), norm_p(), "Henze-Zirkler multivariate normality test.", ["test", "normality", "henze-zirkler"]; acc = true)
    _tp_reg!("test.normality-summary", :normality_summary, _tp_make_norm(MEM.normality_summary), norm_p(), "Full 7-test multivariate normality battery.", ["test", "normality", "summary"]; acc = true)

    # Serial, ARCH, white-noise & BDS tests (8 ops)
    port_p = () -> vcat(ser_p(), ParamSpec[_tp_p(:lags, :int; def = 0, desc = "Lags (0=auto).", ukw = :lags), _tp_p(:fitdf, :int; def = 0, desc = "Fitted df.", ukw = :fitdf)])
    _tp_reg!("test.ljung-box", :test_ljung_box, _tp_port(MEM.test_ljung_box), port_p(), "Ljung-Box Q serial correlation test.", ["test", "serial", "ljung-box"]; acc = true)
    _tp_reg!("test.ljung-box-squared", :test_ljung_box_squared, _h_tp_lb_sq, vcat(ser_p(), [_tp_p(:lags, :int; def = 10, desc = "Lags >= 1.", ukw = :lags)]),
        "McLeod-Li Ljung-Box test on squared series/residuals.", ["test", "volatility", "arch"]; acc = true, plot = false)
    _tp_reg!("test.box-pierce", :test_box_pierce, _tp_port(MEM.test_box_pierce), port_p(), "Box-Pierce portmanteau serial correlation test.", ["test", "serial", "box-pierce"]; acc = true)
    _tp_reg!("test.arch-lm", :test_arch_lm, _h_tp_arch_lm, vcat(ser_p(), [_tp_p(:lags, :int; def = 5, desc = "ARCH lag order q >= 1.")]),
        "Engle (1982) ARCH-LM conditional heteroskedasticity test.", ["test", "volatility", "arch-lm"]; acc = true, plot = false)
    _tp_reg!("test.durbin-watson", :test_durbin_watson, _h_tp_dw, ser_p(), "Durbin-Watson first-order autocorrelation test.", ["test", "serial", "durbin-watson"]; acc = true)
    _tp_reg!("test.sign-bias", :test_sign_bias, _h_tp_sign_bias, ser_p(), "Engle-Ng sign and size bias asymmetry test.", ["test", "volatility", "sign-bias"]; acc = true)
    _tp_reg!("test.bds", :test_bds, _h_tp_bds, vcat(ser_p(), ParamSpec[
        _tp_p(:embed_dims, :array_int; def = [2, 3, 4, 5, 6], desc = "Embedding dimensions m.", ukw = :m),
        _tp_p(:eps_frac, :array_float; def = [0.7], desc = "Distance threshold(s).", ukw = :eps_frac), _tp_p(:n_boot, :int; def = 0, desc = "Bootstrap reps.", ukw = :n_boot),
    ]), "BDS test for i.i.d. and nonlinear dependence.", ["test", "nonlinear", "bds"]; acc = true, extra_ukw = [:rng])
    _tp_reg!("test.bartlett-white-noise", :test_bartlett_white_noise, _h_tp_bartlett_wn, ser_p(), "Bartlett cumulative periodogram white-noise test.", ["test", "spectral", "white-noise"]; acc = true)

    # Regression residual diagnostics (5 ops)
    _tp_reg!("test.breusch-godfrey", :test_breusch_godfrey, _tp_make_reg_diag(MEM.test_breusch_godfrey; mode = :bg),
        vcat(rx_p(), [_tp_p(:lags, :int; def = 1, desc = "Lag order.", ukw = :lags)]), "Breusch-Godfrey LM serial correlation test.", ["test", "serial", "breusch-godfrey"]; acc = true)
    _tp_reg!("test.breusch-pagan", :test_breusch_pagan, _tp_make_reg_diag(MEM.test_breusch_pagan; mode = :bp), vcat(rx_p(), ParamSpec[
        _tp_p(:studentized, :bool; def = true, desc = "Koenker studentized variant.", ukw = :studentized), _tp_p(:het_regressors, :path; desc = "Optional auxiliary variance X.", ukw = :het_regressors),
    ]), "Breusch-Pagan / Koenker heteroskedasticity test.", ["test", "heteroskedasticity", "breusch-pagan"]; acc = true)
    _tp_reg!("test.white", :test_white, _tp_make_reg_diag(MEM.test_white; mode = :white),
        vcat(rx_p(), [_tp_p(:cross_terms, :bool; def = true, desc = "Include cross-products.", ukw = :cross_terms)]), "White general heteroskedasticity test.", ["test", "heteroskedasticity", "white"]; acc = true)
    _tp_reg!("test.glejser", :test_glejser, _tp_make_reg_diag(MEM.test_glejser), rx_p(), "Glejser absolute-residual heteroskedasticity test.", ["test", "heteroskedasticity", "glejser"]; acc = true)
    _tp_reg!("test.harvey", :test_harvey, _tp_make_reg_diag(MEM.test_harvey), rx_p(), "Harvey multiplicative heteroskedasticity test.", ["test", "heteroskedasticity", "harvey"]; acc = true)

    # Nonlinearity & forecast evaluation (6 ops)
    _tp_reg!("test.hansen-linearity", :test_hansen_linearity, _h_tp_hansen_lin, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Dataset with y, X, threshold."), _tp_p(:depvar, :string; req = true, desc = "Response variable column name or 1-based index."),
        _tp_p(:indepvars, :array_string; desc = "Regressors."), _tp_p(:threshold_var, :string; desc = "Threshold column."), _tp_p(:intercept, :bool; def = true, desc = "Include intercept."),
        _tp_p(:trim, :float; def = 0.15, desc = "Trimming fraction.", ukw = :trim), _tp_p(:n_boot, :int; def = 1000, desc = "Bootstrap reps.", ukw = :n_boot),
    ], "Hansen sup-LM bootstrap threshold linearity test.", ["test", "nonlinear", "threshold"]; extra_ukw = [:rng])
    _tp_reg!("test.star-linearity", :test_star_linearity, _h_tp_star_lin, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Series dataset."), _tp_p(:col, :string; desc = "Series column."), _tp_p(:ar_order, :int; req = true, desc = "AR order p >= 1."),
        _tp_p(:transition_var, :string; desc = "Exogenous transition column.", ukw = :s), _tp_p(:delay, :int; def = 1, desc = "Transition delay d.", ukw = :d),
    ], "Luukkonen-Saikkonen-Terasvirta STAR linearity test.", ["test", "nonlinear", "star"])

    fc_p = (has_loss, alt_def) -> begin
        ps = ParamSpec[
            _tp_p(:data, :path; req = true, desc = "Forecast errors (e1, e2) or (actual, fc1, fc2)."), _tp_p(:col1, :string; desc = "Error 1 column."),
            _tp_p(:col2, :string; desc = "Error 2 column."), _tp_p(:actual, :string; desc = "Actual column."), _tp_p(:fc1, :string; desc = "Forecast 1 column."),
            _tp_p(:fc2, :string; desc = "Forecast 2 column."), _tp_p(:horizon, :int; def = 1, desc = "Horizon h >= 1.", ukw = :h),
            _tp_p(:kernel, :symbol; def = :rectangular, ch = ["rectangular", "bartlett"], desc = "LRV kernel.", ukw = :kernel),
            _tp_p(:alternative, :symbol; def = alt_def, ch = ["two_sided", "less", "greater"], desc = "Alternative.", ukw = :alternative),
        ]
        has_loss && append!(ps, ParamSpec[_tp_p(:loss, :symbol; def = :se, ch = ["se", "ad"], desc = "Loss.", ukw = :loss), _tp_p(:hln, :bool; def = true, desc = "HLN adjustment.", ukw = :hln)])
        ps
    end
    _tp_reg!("test.diebold-mariano", :test_diebold_mariano, _tp_make_fc_pair(MEM.test_diebold_mariano, true), fc_p(true, :two_sided),
        "Diebold-Mariano / HLN equal predictive accuracy test.", ["test", "forecast", "diebold-mariano"])
    _tp_reg!("test.clark-west", :test_clark_west, _tp_make_fc_pair(MEM.test_clark_west, false), fc_p(false, :greater),
        "Clark-West (2007) nested-model forecast accuracy test.", ["test", "forecast", "clark-west"])
    _tp_reg!("test.mincer-zarnowitz", :test_mincer_zarnowitz, _h_tp_mz, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Dataset with actual and forecast."), _tp_p(:actual, :string; desc = "Actual column."), _tp_p(:forecast, :string; desc = "Forecast column."),
        _tp_p(:lags, :int; def = 0, desc = "HAC lags.", ukw = :lags), _tp_p(:kernel, :symbol; def = :bartlett, ch = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], desc = "HAC kernel (bartlett, parzen, qs, quadratic_spectral, tukey_hanning).", ukw = :kernel),
    ], "Mincer-Zarnowitz forecast unbiasedness test.", ["test", "forecast", "mincer-zarnowitz"])
    _tp_reg!("test.encompassing", :test_encompassing, _h_tp_encomp, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Dataset with actual, fc1, fc2."), _tp_p(:actual, :string; desc = "Actual column."), _tp_p(:fc1, :string; desc = "Forecast 1."),
        _tp_p(:fc2, :string; desc = "Forecast 2."), _tp_p(:lags, :int; def = 0, desc = "HAC lags.", ukw = :lags), _tp_p(:kernel, :symbol; def = :bartlett, ch = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], desc = "HAC kernel (bartlett, parzen, qs, quadratic_spectral, tukey_hanning).", ukw = :kernel),
    ], "Chong-Hendry / HLN forecast encompassing test.", ["test", "forecast", "encompassing"])

    # VECM, SVAR hypothesis & factor tests (8 ops)
    for (id, sym, fn, desc) in (
        ("test.beta-restriction", :test_beta_restriction, MEM.test_beta_restriction, "Johansen LR test of linear beta restrictions."),
        ("test.alpha-restriction", :test_alpha_restriction, MEM.test_alpha_restriction, "Johansen LR test of linear alpha restrictions."),
    )
        _tp_reg!(id, sym, _tp_vecm_mat(fn), vcat(h1_p(), [_tp_p(:matrix, :json; req = true, desc = "2D JSON restriction matrix.")]), desc, ["test", "vecm", "cointegration"]; acc = true)
    end
    _tp_reg!("test.weak-exogeneity", :test_weak_exogeneity, _h_tp_weak_exog, vcat(h1_p(), [_tp_p(:variables, :array_string; req = true, desc = "Weakly exogenous variable names/indices.")]),
        "Johansen LR test of weak exogeneity.", ["test", "vecm", "weak-exogeneity"]; acc = true)
    _tp_reg!("test.svar-hypothesis", :test_svar_hypothesis, _h_tp_svar_hyp, ParamSpec[
        _tp_p(:handle, :handle; req = true, desc = "LMSSVARResult or LanneLuotoGMMResult handle."),
        _tp_p(:hypothesis, :symbol; def = :recursiveness, ch = ["recursiveness", "impact_zero", "impact_linear", "long_run", "horizon_irf", "matrix"], desc = "Hypothesis family."),
        _tp_p(:zeros, :json; desc = "Zero index pairs [i,j] or triples [i,j,h]."), _tp_p(:restrictions, :json; desc = "2D linear restriction matrix R."),
        _tp_p(:rhs, :array_float; desc = "Linear restriction RHS r."), _tp_p(:ordering, :array_int; desc = "Recursiveness ordering."),
        _tp_p(:method, :symbol; ch = ["wald", "lr", "lm", "gmm_lr"], desc = "Test family.", ukw = :method), _tp_p(:bootstrap, :symbol; def = :none, ch = ["none", "iid", "wild"], desc = "Bootstrap.", ukw = :bootstrap),
        _tp_p(:n_boot, :int; def = 499, desc = "Bootstrap reps.", ukw = :n_boot), _tp_p(:max_iter, :int; def = 500, desc = "Max iterations.", ukw = :max_iter),
        _tp_p(:tol, :float; def = 1e-8, desc = "Tolerance.", ukw = :tol), _tp_p(:g_tol, :float; def = 1e-7, desc = "Gradient tol.", ukw = :g_tol),
        _tp_p(:cov_type, :symbol; ch = ["hessian", "sandwich", "opg"], desc = "Covariance override.", ukw = :cov_type),
    ], "Structural hypothesis test on non-Gaussian SVAR models.", ["test", "svar", "hypothesis"]; acc = true, extra_ukw = [:rng])
    _tp_reg!("test.qfm-spanning", :test_qfm_spanning, _h_tp_qfm_span, ParamSpec[
        _tp_p(:handle, :handle; req = true, desc = "QuantileFactorModel/Grid handle."), _tp_p(:pca_handle, :handle; desc = "Optional PCA FactorModel handle."),
        _tp_p(:data, :path; desc = "Optional data matrix."), _tp_p(:cols, :array_string; desc = "Columns."), _tp_p(:r_pca, :string; def = "auto", desc = "PCA factors.", ukw = :r_pca),
        _tp_p(:r_max, :int; desc = "Max PCA factors.", ukw = :r_max), _tp_p(:criterion, :symbol; def = :ic2, ch = ["ic1", "ic2", "ic3"], desc = "Bai-Ng IC.", ukw = :criterion),
        _tp_p(:standardize, :bool; desc = "Standardize data.", ukw = :standardize), _tp_p(:threshold, :float; def = 0.5, desc = "Spanning threshold.", ukw = :threshold),
    ], "Test whether quantile factors are spanned by PCA factors.", ["test", "factors", "quantile"]; acc = true)
    _tp_reg!("test.qfm-loading-constancy", :test_qfm_loading_constancy, _h_tp_qfm_const, ParamSpec[
        _tp_p(:handle, :handle; desc = "QuantileFactorGrid handle."), _tp_p(:data, :path; desc = "Panel matrix (if --handle omitted)."), _tp_p(:cols, :array_string; desc = "Columns."),
        _tp_p(:tau1, :float; req = true, desc = "First quantile in (0,1)."), _tp_p(:tau2, :float; req = true, desc = "Second quantile in (0,1)."),
        _tp_p(:n_factors, :string; def = "auto", desc = "Factors r ('auto'/int).", ukw = :r), _tp_p(:n_boot, :int; def = 299, desc = "Bootstrap reps.", ukw = :n_boot),
        _tp_p(:block_length, :int; def = 0, desc = "Block length.", ukw = :block_length), _tp_p(:bootstrap, :symbol; def = :block, ch = ["block", "iid", "wild"], desc = "Bootstrap.", ukw = :bootstrap),
        _tp_p(:threaded, :bool; def = true, desc = "Threaded bootstrap.", ukw = :threaded), _tp_p(:max_iter, :int; def = 60, desc = "Max IQR iters.", ukw = :max_iter),
        _tp_p(:tol, :float; def = 1e-5, desc = "Tolerance.", ukw = :tol),
    ], "Bootstrap test of quantile-factor loading constancy across quantiles.", ["test", "factors", "quantile"]; acc = true, extra_ukw = [:rng])
    _tp_reg!("test.factor-break", :test_factor_break, _h_tp_factor_break, ParamSpec[
        _tp_p(:handle, :handle; desc = "FactorModel handle."), _tp_p(:data, :path; desc = "Panel matrix."), _tp_p(:cols, :array_string; desc = "Columns."),
        _tp_p(:n_factors, :int; desc = "Factor count r."), _tp_p(:method, :symbol; def = :breitung_eickmeier, ch = ["breitung_eickmeier", "chen_dolado_gonzalo", "han_inoue"], desc = "Break test.", ukw = :method),
    ], "Test for structural breaks in factor model loadings.", ["test", "factors", "breaks"]; acc = true, extra_ukw = [:dates])
    _tp_reg!("test.sufficient-information", :test_sufficient_information, _h_tp_suff_info, ParamSpec[
        _tp_p(:handle, :handle; desc = "VAR/SVARMA/SVAR handle."), _tp_p(:data, :path; desc = "Recovered shocks matrix."), _tp_p(:cols, :array_string; desc = "Columns."),
        _tp_p(:panel_data, :path; desc = "Large info panel."), _tp_p(:factor_handle, :handle; desc = "FactorModel handle."),
        _tp_p(:r_max, :int; def = 4, desc = "Max panel factors.", ukw = :r_max), _tp_p(:p_f, :int; def = 4, desc = "Factor lags.", ukw = :p_f),
    ], "Forni-Gambetti (2014) sufficient-information test.", ["test", "svar", "factors"]; acc = true)

    # Classical statistical tests (4 ops)
    _tp_reg!("test.anova", :test_anova, _h_tp_anova, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Dataset with response and group."), _tp_p(:value_col, :string; desc = "Response column."),
        _tp_p(:group_col, :string; desc = "Group column."), _tp_p(:equal_var, :bool; def = true, desc = "Equal-variance vs Welch.", ukw = :equal_var),
    ], "One-way classical or Welch ANOVA.", ["test", "classical", "anova"])
    _tp_reg!("test.t", :test_t, _h_tp_t, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Dataset/vector for sample 1."), _tp_p(:col1, :string; desc = "Sample 1 column."), _tp_p(:col2, :string; desc = "Optional sample 2 column."),
        _tp_p(:data2, :path; desc = "Optional separate sample 2."), _tp_p(:mu, :float; def = 0.0, desc = "Null mean / difference.", ukw = :mu),
        _tp_p(:paired, :bool; def = false, desc = "Paired t-test.", ukw = :paired), _tp_p(:equal_var, :bool; def = true, desc = "Equal-variance vs Welch.", ukw = :equal_var),
    ], "Student's one-sample, paired, or two-sample t-test.", ["test", "classical", "t-test"])
    _tp_reg!("test.cor", :test_cor, _h_tp_cor, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Dataset/vector for variable 1."), _tp_p(:col1, :string; desc = "Variable 1 column."), _tp_p(:col2, :string; desc = "Variable 2 column."),
        _tp_p(:data2, :path; desc = "Optional variable 2 source."), _tp_p(:method, :symbol; def = :pearson, ch = ["pearson", "spearman", "kendall"], desc = "Correlation type.", ukw = :method),
        _tp_p(:alpha, :float; def = 0.05, desc = "Significance level.", ukw = :alpha), _tp_p(:conf_level, :float; desc = "Confidence level override.", ukw = :conf_level),
    ], "Pearson, Spearman, or Kendall correlation test.", ["test", "classical", "correlation"])
    _tp_reg!("test.equality", :test_equality, _h_tp_equality, ParamSpec[
        _tp_p(:data, :path; req = true, desc = "Dataset with response and group."), _tp_p(:value_col, :string; desc = "Response column."), _tp_p(:group_col, :string; desc = "Group column."),
        _tp_p(:test, :symbol; req = true, ch = ["t", "ttest", "anova", "mann_whitney", "wilcoxon", "kruskal_wallis", "van_der_waerden", "median", "f", "bartlett", "levene", "brown_forsythe", "siegel_tukey"], desc = "Equality test.", ukw = :test),
        _tp_p(:equal_var, :bool; def = true, desc = "Equal group variances.", ukw = :equal_var), _tp_p(:mu, :float; def = 0.0, desc = "Null shift.", ukw = :mu), _tp_p(:alpha, :float; def = 0.05, desc = "Alpha.", ukw = :alpha),
    ], "Unified group location and variance equality tests.", ["test", "classical", "equality"])

    return nothing
end
