# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _RC_CALENDAR_COLS = ("date", "dates", "year", "quarter", "month", "time", "period")

_rc_err(code::String, msg::String; field::Union{Nothing,String} = nothing, got = nothing, exit_code::Int = exit_code_for(code), retryable::Bool = exit_code == 2) =
    throw(FrdcError(code, msg; exit_code = exit_code, retryable = retryable, field = field, got = got === nothing ? nothing : string(got)))

function _rc_strict_int(v, field::String)::Int
    if v isa Real && !(v isa Bool) && isfinite(v) && isinteger(v)
        return Int(v)
    end
    throw(FrdcError("data/validation", "Expected finite integer values for '$(field)', got $(repr(v)).";
        exit_code = 3, retryable = false, field = field, expected = "finite integer", got = string(v)))
end

function _rc_check_conf_level(params::Dict{Symbol,Any})::Nothing
    cl = get(params, :conf_level, nothing)
    if cl !== nothing && (!isfinite(cl) || !(0.0 < cl < 1.0))
        throw(FrdcError("usage/out-of-range", "Parameter '--conf-level' must lie strictly in (0, 1) (got $(cl)).";
            exit_code = 2, retryable = true, field = "conf_level", expected = "0 < conf_level < 1", got = string(cl)))
    end
    return nothing
end

function _rc_check_cluster_req(params::Dict{Symbol,Any})::Nothing
    if params[:cov_type] === :cluster && (params[:clusters] === nothing || isempty(strip(String(params[:clusters]))))
        throw(FrdcError("usage/missing-required", "Parameter '--clusters' is required when --cov-type cluster.";
            exit_code = 2, retryable = true, field = "clusters"))
    end
    return nothing
end

_rc_p(name::Symbol, ptype::Symbol; req::Bool = false, def = nothing, ch = nothing, desc::String = "", ukw::Union{Nothing,Symbol} = nothing) =
    ParamSpec(name; type = ptype, required = req, default = def, choices = ch, description = desc, upstream_kwarg = ukw)

function _rc_reg!(
    id::String, fn_sym::Symbol, handler::Function, params::Vector{ParamSpec},
    summary::String, tags::Vector{String};
    extra_ukw::Vector{Symbol} = Symbol[], produces_handle::Bool = true, supports_plot::Bool = true,
)::Nothing
    ukw = Symbol[]
    for p in params
        p.upstream_kwarg !== nothing && !(p.upstream_kwarg in ukw) && push!(ukw, p.upstream_kwarg)
    end
    for kw in extra_ukw
        !(kw in ukw) && push!(ukw, kw)
    end
    register_op!(OpSpec(id, handler; pillar = :regression, summary = summary, params = params,
        upstream_fn = fn_sym, upstream_kwargs = ukw, produces_handle = produces_handle,
        supports_plot = supports_plot, tags = tags))
    return nothing
end

function _rc_find_col(names::Vector{String}, sel::AbstractString, field::String)::Int
    idx = findfirst(==(sel), names)
    idx !== nothing && return idx
    p = tryparse(Int, strip(sel))
    (p !== nothing && 1 <= p <= length(names)) && return p
    throw(FrdcError("data/missing-column", "Column '$(sel)' not found in input data.";
        exit_code = 3, field = field, expected = join(names, ", "), got = sel))
end

function _rc_extract_yX(params::Dict{Symbol,Any}, ctx::ExecutionContext; exclude_cols::Vector{String} = String[])
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    n, ncols = size(mat)
    ncols >= 2 || _rc_err("data/insufficient-columns", "Regression input requires >= 2 numeric columns (got $(ncols))."; field = "data")
    dep_sel = get(params, :depvar, nothing)
    y_idx = dep_sel === nothing ? 1 : _rc_find_col(names, String(dep_sel), "depvar")
    excl = Set{Int}([y_idx])
    for ec in exclude_cols
        ei = findfirst(==(ec), names)
        ei !== nothing && push!(excl, ei)
    end
    indep_sel = get(params, :indepvars, nothing)
    x_idxs = if indep_sel === nothing || isempty(indep_sel)
        cand = Int[j for j in 1:ncols if !(j in excl)]
        filtered = Int[j for j in cand if !(lowercase(strip(names[j])) in _RC_CALENDAR_COLS)]
        isempty(filtered) ? cand : filtered
    else
        Int[_rc_find_col(names, String(c), "indepvars") for c in indep_sel]
    end
    isempty(x_idxs) && _rc_err("data/missing-column", "No independent regressor columns selected."; field = "indepvars")
    X_core = Matrix{Float64}(mat[:, x_idxs])
    x_names = String[names[j] for j in x_idxs]
    has_const = n > 1 && any(j -> all(==(X_core[1, j]), @view X_core[:, j]), 1:size(X_core, 2))
    if get(params, :intercept, true) === true && !has_const
        return (Vector{Float64}(mat[:, y_idx]), hcat(ones(Float64, n), X_core), vcat(["(Intercept)"], x_names), names[y_idx], mat, names)
    end
    return (Vector{Float64}(mat[:, y_idx]), X_core, x_names, names[y_idx], mat, names)
end

function _rc_resolve_vec(raw, mat::Matrix{Float64}, names::Vector{String}, field::String)::Union{Nothing,Vector{Float64}}
    raw === nothing && return nothing
    s = strip(String(raw))
    isempty(s) && return nothing
    if startswith(s, "[")
        parsed = JSON3.read(s)
        parsed isa AbstractVector || _rc_err("usage/invalid-type", "Expected JSON array for $(field)."; field = field)
        return Float64[Float64(v) for v in parsed]
    end
    return Vector{Float64}(mat[:, _rc_find_col(names, s, field)])
end

function _rc_resolve_clusters(raw, path::String, ctx::ExecutionContext, mat::Matrix{Float64}, names::Vector{String})
    raw === nothing && return nothing
    s = strip(String(raw))
    isempty(s) && return nothing
    if startswith(s, "[")
        parsed = JSON3.read(s)
        parsed isa AbstractVector || _rc_err("usage/invalid-type", "Expected JSON array for clusters."; field = "clusters")
        return [el isa Real ? _rc_strict_int(el, "clusters") : string(el) for el in parsed]
    end
    idx = findfirst(==(s), names)
    idx !== nothing && return Int[_rc_strict_int(v, "clusters") for v in mat[:, idx]]
    src = _load_source_object(path, ctx)
    (src isa NamedTuple && hasproperty(src, Symbol(s))) && return collect(getproperty(src, Symbol(s)))
    _rc_err("data/missing-column", "Cluster column '$(s)' not found."; field = "clusters", got = s)
end

function _rc_parse_lambda(raw::String)
    s = lowercase(strip(raw))
    s == "cv" && return :cv
    if occursin(",", s)
        vals = Float64[]
        for tok in split(s, ",")
            t = strip(tok)
            isempty(t) && continue
            v = tryparse(Float64, t)
            v === nothing && _rc_err("usage/invalid-type", "Invalid lambda value '$(t)'."; field = "lambda", got = t)
            push!(vals, v)
        end
        isempty(vals) && _rc_err("usage/invalid-type", "Empty lambda grid."; field = "lambda")
        return vals
    end
    v = tryparse(Float64, s)
    v === nothing && _rc_err("usage/invalid-type", "Lambda must be 'cv', a float, or comma-separated floats."; field = "lambda", got = raw)
    return v
end

function _rc_parse_bw(raw::String, allowed::Tuple{Vararg{Symbol}})
    s = lowercase(strip(raw))
    Symbol(s) in allowed && return Symbol(s)
    v = tryparse(Float64, s)
    v !== nothing && return v
    _rc_err("usage/invalid-choice", "Invalid bandwidth '$(raw)': expected $(join(string.(allowed), ", ")) or a number."; field = "bw", got = raw)
end

function _rc_json_mat(raw, field::String)::Matrix{Float64}
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector) ||
        _rc_err("usage/invalid-type", "Expected 2D JSON matrix for '$(field)'."; field = field)
    nr, nc = length(raw), length(raw[1])
    M = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        length(raw[i]) == nc || _rc_err("usage/invalid-type", "Ragged row $(i) in '$(field)'."; field = field)
        for j in 1:nc
            M[i, j] = Float64(raw[i][j])
        end
    end
    return M
end

function _rc_json_arr3(raw, field::String)::Array{Float64,3}
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector && !isempty(raw[1]) && raw[1][1] isa AbstractVector) ||
        _rc_err("usage/invalid-type", "Expected 3D JSON array (J x S x M) for '$(field)'."; field = field)
    d1, d2, d3 = length(raw), length(raw[1]), length(raw[1][1])
    A = Array{Float64,3}(undef, d1, d2, d3)
    for i in 1:d1, j in 1:d2, k in 1:d3; A[i, j, k] = Float64(raw[i][j][k]); end
    return A
end

function _rc_json_arr4(raw, field::String)::Array{Float64,4}
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector && !isempty(raw[1]) &&
     raw[1][1] isa AbstractVector && !isempty(raw[1][1]) && raw[1][1][1] isa AbstractVector) ||
        _rc_err("usage/invalid-type", "Expected 4D JSON array (J x S x K x M) for '$(field)'."; field = field)
    d1, d2, d3, d4 = length(raw), length(raw[1]), length(raw[1][1]), length(raw[1][1][1])
    A = Array{Float64,4}(undef, d1, d2, d3, d4)
    for i in 1:d1, j in 1:d2, k in 1:d3, l in 1:d4; A[i, j, k, l] = Float64(raw[i][j][k][l]); end
    return A
end

function _rc_build_eqs(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    n = size(mat, 1)
    raw_eqs = params[:equations]
    (raw_eqs isa AbstractVector && !isempty(raw_eqs)) ||
        _rc_err("usage/invalid-type", "Parameter '--equations' must be a non-empty JSON array."; field = "equations")
    want_int = params[:intercept] === true
    eqs = Tuple{Vector{Float64},Matrix{Float64},Vector{String}}[]
    inferred = String[]
    for (idx, item) in enumerate(raw_eqs)
        item isa AbstractDict || _rc_err("usage/invalid-type", "Equation #$(idx) must be a JSON object."; field = "equations")
        dep, indep = get(item, "depvar", nothing), get(item, "indepvars", nothing)
        (dep !== nothing && indep isa AbstractVector && !isempty(indep)) ||
            _rc_err("usage/missing-required", "Equation #$(idx) requires 'depvar' and 'indepvars'."; field = "equations")
        yi = _rc_find_col(names, String(dep), "equations")
        xis = Int[_rc_find_col(names, String(c), "equations") for c in indep]
        Xc, vns = Matrix{Float64}(mat[:, xis]), String[names[j] for j in xis]
        has_c = n > 1 && any(j -> all(==(Xc[1, j]), @view Xc[:, j]), 1:size(Xc, 2))
        if get(item, "intercept", want_int) === true && !has_c
            Xc, vns = hcat(ones(Float64, n), Xc), vcat(["(Intercept)"], vns)
        end
        push!(eqs, (Vector{Float64}(mat[:, yi]), Xc, vns))
        push!(inferred, string(get(item, "name", names[yi])))
    end
    return (eqs, inferred, mat, names)
end

function _handle_est_reg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rc_check_conf_level(params)
    _rc_check_cluster_req(params)
    if params[:cov_type] === :conley
        (params[:coords] === nothing || isempty(params[:coords])) &&
            throw(FrdcError("usage/missing-required", "Parameter '--coords' is required when --cov-type conley."; exit_code = 2, retryable = true, field = "coords"))
        (params[:cutoff] === nothing || !isfinite(params[:cutoff]) || !(params[:cutoff] > 0.0)) &&
            throw(FrdcError("usage/out-of-range", "Parameter '--cutoff' must be > 0 when --cov-type conley (got $(params[:cutoff]))."; exit_code = 2, retryable = true, field = "cutoff", expected = "> 0", got = string(params[:cutoff])))
    end
    excl = String[strip(params[k]) for k in (:weights, :clusters, :time_col) if params[k] !== nothing && !startswith(strip(params[k]), "[")]
    params[:coords] !== nothing && append!(excl, params[:coords])
    y, X, vnames, dep_name, mat, names = _rc_extract_yX(params, ctx; exclude_cols = excl)
    kw = Pair{Symbol,Any}[
        :cov_type => params[:cov_type], :varnames => vnames, :depvar => dep_name,
        :collinearity => params[:collinearity], :cutoff => params[:cutoff],
        :conley_kernel => params[:conley_kernel], :conley_metric => params[:conley_metric],
        :time_cutoff => params[:time_cutoff], :conley_psd => params[:conley_psd],
    ]
    w = _rc_resolve_vec(params[:weights], mat, names, "weights"); w !== nothing && push!(kw, :weights => w)
    cl = _rc_resolve_clusters(params[:clusters], params[:data], ctx, mat, names); cl !== nothing && push!(kw, :clusters => cl)
    (params[:coords] !== nothing && !isempty(params[:coords])) &&
        push!(kw, :coords => Matrix{Float64}(mat[:, Int[_rc_find_col(names, c, "coords") for c in params[:coords]]]))
    tv = _rc_resolve_vec(params[:time_col], mat, names, "time_col"); tv !== nothing && push!(kw, :time => Int[_rc_strict_int(v, "time_col") for v in tv])
    X_chk = (w !== nothing && length(w) == size(X, 1) && all(x -> isfinite(x) && x >= 0.0, w)) ? (sqrt.(w) .* X) : X
    return _rc_guarded_fit(() -> MEM.estimate_reg(y, X; kw...), X_chk, vnames, params[:collinearity]; op = "estimate.regression.reg")
end

function _handle_est_iv(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rc_check_conf_level(params)
    _rc_check_cluster_req(params)
    (params[:method] === :kclass && params[:k_class] === nothing) &&
        throw(FrdcError("usage/missing-required", "Parameter '--k-class' is required when --method kclass."; exit_code = 2, retryable = true, field = "k_class"))
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    n, yi = size(mat, 1), _rc_find_col(names, params[:depvar], "depvar")
    ex_i, en_i, iv_i = Int[_rc_find_col(names, c, "exog") for c in params[:exog]], Int[_rc_find_col(names, c, "endog") for c in params[:endog]], Int[_rc_find_col(names, c, "instruments") for c in params[:instruments]]
    isempty(en_i) && _rc_err("usage/missing-required", "IV requires >= 1 endogenous column."; field = "endog")
    isempty(iv_i) && _rc_err("usage/missing-required", "IV requires >= 1 instrument column."; field = "instruments")
    Xc, Zc, xnames = Matrix{Float64}(mat[:, vcat(ex_i, en_i)]), Matrix{Float64}(mat[:, vcat(ex_i, iv_i)]), String[names[j] for j in vcat(ex_i, en_i)]
    X, Z, vnames, off = params[:intercept] ? (hcat(ones(Float64, n), Xc), hcat(ones(Float64, n), Zc), vcat(["(Intercept)"], xnames), 1) : (Xc, Zc, xnames, 0)
    endog_pos = collect((off + length(ex_i) + 1):(off + length(ex_i) + length(en_i)))
    kw = Pair{Symbol,Any}[:endogenous => endog_pos, :method => params[:method], :fuller_a => params[:fuller_a], :cov_type => params[:cov_type], :varnames => vnames, :depvar => names[yi]]
    params[:k_class] !== nothing && push!(kw, :k => params[:k_class])
    cl = _rc_resolve_clusters(params[:clusters], params[:data], ctx, mat, names); cl !== nothing && push!(kw, :clusters => cl)
    return _rc_guarded_fit(() -> MEM.estimate_iv(Vector{Float64}(mat[:, yi]), X, Z; kw...), X, vnames, :omit; op = "estimate.regression.iv")
end

function _handle_est_qreg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rc_check_conf_level(params)
    y, X, vnames, _, _, _ = _rc_extract_yX(params, ctx)
    tv = params[:tau]
    isempty(tv) && _rc_err("usage/invalid-type", "Parameter '--tau' must be non-empty."; field = "tau")
    kw = Pair{Symbol,Any}[
        :cov_type => params[:cov_type], :solver => params[:solver], :varnames => vnames,
        :n_boot => params[:n_boot], :conf_level => params[:conf_level], :rng => ctx.rng,
    ]
    params[:max_iter] !== nothing && push!(kw, :max_iter => params[:max_iter])
    return _rc_guarded_fit(() -> MEM.estimate_qreg(y, X, length(tv) == 1 ? tv[1] : tv; kw...), X, vnames, :omit; op = "estimate.regression.qreg")
end

function _handle_est_rdd(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    size(mat, 2) >= 2 || _rc_err("data/insufficient-columns", "RDD requires >= 2 columns."; field = "data")
    yi = params[:depvar] === nothing ? 1 : _rc_find_col(names, params[:depvar], "depvar")
    ri = params[:running] === nothing ? (yi == 1 ? 2 : 1) : _rc_find_col(names, params[:running], "running")
    kw = Pair{Symbol,Any}[:cutoff => params[:cutoff], :kernel => params[:kernel], :p => params[:poly_order], :conf_level => params[:conf_level]]
    params[:bandwidth] !== nothing && push!(kw, :h => params[:bandwidth])
    params[:bias_bandwidth] !== nothing && push!(kw, :b => params[:bias_bandwidth])
    fv = _rc_resolve_vec(params[:fuzzy], mat, names, "fuzzy")
    fv !== nothing && push!(kw, :fuzzy => fv)
    return MEM.estimate_rdd(Vector{Float64}(mat[:, yi]), Vector{Float64}(mat[:, ri]); kw...)
end

function _make_penalized_handler(fn::Function, is_enet::Bool)
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        y, X, vnames, dep_name, _, _ = _rc_extract_yX(params, ctx)
        kw = Pair{Symbol,Any}[
            :lambda => _rc_parse_lambda(params[:lambda]), :nlambda => params[:nlambda],
            :lambda_min_ratio => params[:lambda_min_ratio], :select => params[:selection],
            :cv => params[:cv], :nfolds => params[:nfolds], :standardize => params[:standardize],
            :varnames => vnames, :depvar => dep_name, :tol => params[:tol], :maxit => params[:maxit], :rng => ctx.rng,
        ]
        is_enet && push!(kw, :alpha => params[:alpha])
        if haskey(params, :adaptive)
            push!(kw, :adaptive => params[:adaptive], :adaptive_gamma => params[:adaptive_gamma], :post => params[:post])
        end
        return fn(y, X; kw...)
    end
end

function _handle_est_robust(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rc_check_conf_level(params)
    y, X, vnames, dep_name, _, _ = _rc_extract_yX(params, ctx)
    kw = Pair{Symbol,Any}[
        :psi => params[:psi], :method => params[:method], :max_iter => params[:max_iter],
        :scale_update => params[:scale_update], :n_resample => params[:n_resample],
        :varnames => vnames, :depvar => dep_name, :rng => ctx.rng,
    ]
    params[:tuning_k] !== nothing && push!(kw, :k => params[:tuning_k])
    params[:tol] !== nothing && push!(kw, :tol => params[:tol])
    return MEM.estimate_robust(y, X; kw...)
end

function _make_censored_handler(fn::Function, has_dist::Bool)
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        _rc_check_conf_level(params)
        _rc_check_cluster_req(params)
        excl = (params[:clusters] !== nothing && !startswith(strip(params[:clusters]), "[")) ? String[strip(params[:clusters])] : String[]
        y, X, vnames, dep_name, mat, names = _rc_extract_yX(params, ctx; exclude_cols = excl)
        kw = Pair{Symbol,Any}[
            :lower => params[:lower] === nothing ? -Inf : params[:lower],
            :upper => params[:upper] === nothing ? Inf : params[:upper],
            :cov_type => params[:cov_type], :varnames => vnames, :max_iter => params[:max_iter], :depvar => dep_name,
        ]
        has_dist && push!(kw, :dist => params[:dist])
        params[:tol] !== nothing && push!(kw, :tol => params[:tol])
        cl = _rc_resolve_clusters(params[:clusters], params[:data], ctx, mat, names)
        cl !== nothing && push!(kw, :clusters => cl)
        return fn(y, X; kw...)
    end
end

function _handle_est_heckman(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rc_check_cluster_req(params)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    n = size(mat, 1)
    yi, si = _rc_find_col(names, params[:depvar], "depvar"), _rc_find_col(names, params[:select_var], "select_var")
    ox = Int[_rc_find_col(names, c, "outcome_vars") for c in params[:outcome_vars]]
    sx = Int[_rc_find_col(names, c, "select_vars") for c in params[:select_vars]]
    Xc, onames = Matrix{Float64}(mat[:, ox]), String[names[j] for j in ox]
    Zc, snames = Matrix{Float64}(mat[:, sx]), String[names[j] for j in sx]
    if params[:intercept]
        Xc, onames = hcat(ones(Float64, n), Xc), vcat(["(Intercept)"], onames)
        Zc, snames = hcat(ones(Float64, n), Zc), vcat(["(Intercept)"], snames)
    end
    kw = Pair{Symbol,Any}[:method => params[:method], :cov_type => params[:cov_type], :outcome_names => onames, :select_names => snames, :max_iter => params[:max_iter], :depvar => names[yi]]
    params[:tol] !== nothing && push!(kw, :tol => params[:tol])
    cl = _rc_resolve_clusters(params[:clusters], params[:data], ctx, mat, names)
    cl !== nothing && push!(kw, :clusters => cl)
    return MEM.estimate_heckman(Vector{Float64}(mat[:, yi]), Xc, Vector{Float64}(mat[:, si]), Zc; kw...)
end

function _make_count_handler(fn::Function)
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        _rc_check_conf_level(params)
        _rc_check_cluster_req(params)
        excl = String[]
        for k in (:offset, :exposure, :clusters)
            v = params[k]
            v !== nothing && !startswith(strip(v), "[") && push!(excl, strip(v))
        end
        y, X, vnames, dep_name, mat, names = _rc_extract_yX(params, ctx; exclude_cols = excl)
        kw = Pair{Symbol,Any}[:cov_type => params[:cov_type], :varnames => vnames, :max_iter => params[:max_iter], :depvar => dep_name]
        off = _rc_resolve_vec(params[:offset], mat, names, "offset")
        off !== nothing && push!(kw, :offset => off)
        expv = _rc_resolve_vec(params[:exposure], mat, names, "exposure")
        expv !== nothing && push!(kw, :exposure => expv)
        params[:tol] !== nothing && push!(kw, :tol => params[:tol])
        cl = _rc_resolve_clusters(params[:clusters], params[:data], ctx, mat, names)
        cl !== nothing && push!(kw, :clusters => cl)
        return fn(y, X; kw...)
    end
end

function _handle_est_sur(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rc_check_conf_level(params)
    eqs, inferred, _, _ = _rc_build_eqs(params, ctx)
    kw = Pair{Symbol,Any}[:iterate => params[:iterate], :max_iter => params[:max_iter], :eqnames => params[:eqnames] === nothing ? inferred : params[:eqnames]]
    params[:tol] !== nothing && push!(kw, :tol => params[:tol])
    if params[:restrict] !== nothing
        r = params[:restrict]
        (r isa AbstractDict && haskey(r, "R") && haskey(r, "q")) || _rc_err("usage/invalid-type", "Parameter '--restrict' requires keys 'R' and 'q'."; field = "restrict")
        push!(kw, :restrict => (_rc_json_mat(r["R"], "restrict.R"), Float64[Float64(v) for v in r["q"]]))
    end
    return MEM.estimate_sur(eqs; kw...)
end

function _handle_est_3sls(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    _rc_check_conf_level(params)
    eqs, inferred, mat, names = _rc_build_eqs(params, ctx)
    n, ic, mode, want_int = size(mat, 1), params[:instrument_cols], params[:instruments], params[:intercept] === true
    _mk_z(cols) = begin
        Zc = Matrix{Float64}(mat[:, Int[_rc_find_col(names, String(c), "instrument_cols") for c in cols]])
        has_c = n > 1 && any(j -> all(==(Zc[1, j]), @view Zc[:, j]), 1:size(Zc, 2))
        (want_int && !has_c) ? hcat(ones(Float64, n), Zc) : Zc
    end
    Z_arg = if mode == :common
        ic isa AbstractVector || _rc_err("usage/invalid-type", "Common instruments must be a JSON array of column names."; field = "instrument_cols")
        _mk_z(ic)
    else
        (ic isa AbstractVector && length(ic) == length(eqs)) ||
            _rc_err("usage/invalid-type", "Per-equation instruments must have length $(length(eqs))."; field = "instrument_cols")
        Matrix{Float64}[_mk_z(cj) for cj in ic]
    end
    return MEM.estimate_3sls(eqs, Z_arg; instruments = mode, eqnames = params[:eqnames] === nothing ? inferred : params[:eqnames])
end

function _make_discrete_handler(fn::Function, integer_y::Bool, op_id::String = "")
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        _rc_check_conf_level(params)
        _rc_check_cluster_req(params)
        excl = (params[:clusters] !== nothing && !startswith(strip(params[:clusters]), "[")) ? String[strip(params[:clusters])] : String[]
        y, X, vnames, dep_name, mat, names = _rc_extract_yX(params, ctx; exclude_cols = excl)
        y_arg = integer_y ? Int[_rc_strict_int(v, "depvar") for v in y] : y
        kw = Pair{Symbol,Any}[:cov_type => params[:cov_type], :varnames => vnames, :max_iter => params[:max_iter], :depvar => dep_name]
        get(params, :info_type, nothing) !== nothing && push!(kw, :info_type => params[:info_type])
        params[:tol] !== nothing && push!(kw, :tol => params[:tol])
        cl = _rc_resolve_clusters(params[:clusters], params[:data], ctx, mat, names)
        cl !== nothing && push!(kw, :clusters => cl)
        return _rc_guarded_fit(() -> fn(y_arg, X; kw...), X, vnames, :omit; op = op_id)
    end
end

function _handle_est_ri_logit(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    choices = params[:choices]
    kw = Pair{Symbol,Any}[:cov_type => params[:cov_type], :tol => params[:tol], :max_iter => params[:max_iter]]
    params[:state_id] !== nothing && push!(kw, :state_id => params[:state_id])
    params[:varnames] !== nothing && push!(kw, :varnames => params[:varnames])
    if params[:priors] !== nothing
        pr = params[:priors]
        push!(kw, :priors => (pr isa AbstractString ? Symbol(strip(pr)) : _rc_json_mat(pr, "priors")))
    end
    params[:normalize] !== nothing && push!(kw, :normalize => params[:normalize])
    if params[:menu_attributes] !== nothing
        menu = _rc_json_arr4(params[:menu_attributes], "menu_attributes")
        env = params[:env_id] === nothing ? ones(Int, length(choices)) : params[:env_id]
        params[:base_payoff] !== nothing && push!(kw, :base_payoff => _rc_json_arr3(params[:base_payoff], "base_payoff"))
        return MEM.estimate_ri_logit(choices, menu, env; kw...)
    elseif params[:base_payoff] !== nothing
        bp = _rc_json_arr3(params[:base_payoff], "base_payoff")
        return params[:env_id] === nothing ? MEM.estimate_ri_logit(choices, bp; kw...) : MEM.estimate_ri_logit(choices, bp, params[:env_id]; kw...)
    end
    _rc_err("usage/missing-required", "Specify --menu-attributes or --base-payoff for estimate.regression.ri-logit."; field = "menu_attributes")
end

function _handle_est_propensity(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    size(mat, 2) >= 2 || _rc_err("data/insufficient-columns", "Propensity score requires >= 2 columns."; field = "data")
    ti = params[:treatment] === nothing ? 1 : _rc_find_col(names, params[:treatment], "treatment")
    tr = _strict_binary_treatment(@view(mat[:, ti]), "treatment")
    cidx = (params[:covariates] === nothing || isempty(params[:covariates])) ?
        Int[j for j in 1:size(mat, 2) if j != ti] :
        Int[_rc_find_col(names, c, "covariates") for c in params[:covariates]]
    return MEM.estimate_propensity_score(tr, Matrix{Float64}(mat[:, cidx]); method = params[:method])
end

function _handle_est_kde(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    warns = String[]
    y = if params[:col] === nothing
        data_str = strip(String(params[:data]))
        is_2d = false
        if startswith(data_str, "[")
            parsed = try; JSON3.read(data_str); catch; nothing; end
            is_2d = parsed isa AbstractVector && !isempty(parsed) && parsed[1] isa AbstractVector
        end
        if startswith(data_str, "[") && !is_2d
            load_vector_input(params[:data]; ctx = ctx)[1]
        else
            mat, names = load_matrix_input(params[:data]; ctx = ctx)
            if size(mat, 2) > 1
                push!(warns, "Parameter '--col' was omitted on $(size(mat, 2))-column input; auto-selected column 1 ('$(names[1])').")
            end
            vec(mat[:, 1])
        end
    else
        load_vector_input(params[:data]; ctx = ctx, col = params[:col])[1]
    end
    res = MEM.estimate_kde(y; kernel = params[:kernel], bw = _rc_parse_bw(params[:bw], (:silverman, :sj)), npoints = params[:npoints], cut = params[:cut])
    return isempty(warns) ? res : HandlerResult(res; warnings = warns)
end

function _handle_est_kernel_reg(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    size(mat, 2) >= 2 || _rc_err("data/insufficient-columns", "Kernel regression requires >= 2 columns."; field = "data")
    yi = params[:depvar] === nothing ? 1 : _rc_find_col(names, params[:depvar], "depvar")
    xi = params[:indepvar] === nothing ? (yi == 1 ? 2 : 1) : _rc_find_col(names, params[:indepvar], "indepvar")
    return MEM.estimate_kernel_reg(Vector{Float64}(mat[:, yi]), Vector{Float64}(mat[:, xi]);
        method = params[:method], degree = params[:degree], bw = _rc_parse_bw(params[:bw], (:cv, :rot)), kernel = params[:kernel])
end

function _handle_est_lowess(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    size(mat, 2) >= 2 || _rc_err("data/insufficient-columns", "LOWESS requires >= 2 columns."; field = "data")
    yi = params[:depvar] === nothing ? 1 : _rc_find_col(names, params[:depvar], "depvar")
    xi = params[:indepvar] === nothing ? (yi == 1 ? 2 : 1) : _rc_find_col(names, params[:indepvar], "indepvar")
    kw = Pair{Symbol,Any}[:f => params[:span], :iter => params[:iter]]
    params[:delta] !== nothing && push!(kw, :delta => params[:delta])
    return MEM.estimate_lowess(Vector{Float64}(mat[:, yi]), Vector{Float64}(mat[:, xi]); kw...)
end

function _rc_yX_params(; int_def::Bool = true, dep_ukw::Union{Nothing,Symbol} = :depvar, int_ukw::Union{Nothing,Symbol} = :intercept)::Vector{ParamSpec}
    return ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input dataset (.csv, .tsv, .json, .jld2 CrossSectionData, :example, or \$node)."),
        _rc_p(:depvar, :string; req = true, desc = "Dependent variable column name or 1-based index.", ukw = dep_ukw),
        _rc_p(:indepvars, :array_string; desc = "Independent regressor column names (default: remaining numeric columns, excluding calendar/time index columns when other regressors exist)."),
        _rc_p(:intercept, :bool; def = int_def, desc = "Prepend an intercept column when absent.", ukw = int_ukw),
    ]
end

function _rc_penalized_params(; is_enet::Bool, with_adaptive::Bool, explicit_ukw::Bool)::Vector{ParamSpec}
    uk(s) = explicit_ukw ? s : nothing
    ps = _rc_yX_params(; int_def = false, dep_ukw = uk(:depvar), int_ukw = :intercept)
    is_enet && push!(ps, _rc_p(:alpha, :float; def = 0.5, desc = "Elastic-net mixing weight in [0, 1].", ukw = uk(:alpha)))
    append!(ps, ParamSpec[
        _rc_p(:lambda, :string; def = "cv", desc = "Penalty ('cv', float, or comma-separated grid).", ukw = uk(:lambda)),
        _rc_p(:nlambda, :int; def = 100, desc = "Lambda path length.", ukw = uk(:nlambda)),
        _rc_p(:lambda_min_ratio, :float; def = 1e-4, desc = "Min/max lambda ratio.", ukw = uk(:lambda_min_ratio)),
        _rc_p(:selection, :symbol; def = :cv, ch = ["cv", "aic", "bic", "ebic"], desc = "Penalty selection rule.", ukw = uk(:select)),
        _rc_p(:cv, :symbol; def = :kfold, ch = ["kfold", "timeseries"], desc = "CV split scheme.", ukw = uk(:cv)),
        _rc_p(:nfolds, :int; def = 10, desc = "Number of CV folds.", ukw = uk(:nfolds)),
        _rc_p(:standardize, :bool; def = true, desc = "Standardize predictors.", ukw = uk(:standardize)),
        _rc_p(:tol, :float; def = 1e-9, desc = "Coordinate-descent tolerance.", ukw = uk(:tol)),
        _rc_p(:maxit, :int; def = 100_000, desc = "Maximum coordinate-descent iterations.", ukw = uk(:maxit)),
    ])
    if with_adaptive
        append!(ps, ParamSpec[
            _rc_p(:adaptive, :bool; def = false, desc = "Adaptive LASSO weighting.", ukw = uk(:adaptive)),
            _rc_p(:adaptive_gamma, :float; def = 1.0, desc = "Adaptive exponent.", ukw = uk(:adaptive_gamma)),
            _rc_p(:post, :bool; def = false, desc = "Refit unpenalized OLS on active set.", ukw = uk(:post)),
        ])
    end
    return ps
end

function _rc_censored_params(has_dist::Bool)::Vector{ParamSpec}
    ps = vcat(_rc_yX_params(), ParamSpec[
        _rc_p(:lower, :float; def = 0.0, desc = has_dist ? "Lower censoring limit." : "Lower truncation limit.", ukw = :lower),
        _rc_p(:upper, :float; desc = has_dist ? "Upper censoring limit (unbounded if omitted)." : "Upper truncation limit (unbounded if omitted).", ukw = :upper),
    ])
    has_dist && push!(ps, _rc_p(:dist, :symbol; def = :normal, ch = ["normal", "logistic", "extreme_value"], desc = "Error distribution.", ukw = :dist))
    return append!(ps, ParamSpec[
        _rc_p(:cov_type, :symbol; def = :mle, ch = ["mle", "ols", "hc0", "hc1", "cluster"], desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:clusters, :string; desc = "Cluster column or JSON array.", ukw = :clusters),
        _rc_p(:max_iter, :int; def = 1000, desc = "Maximum MLE iterations.", ukw = :max_iter),
        _rc_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ])
end

function _rc_count_params(cov_def::Symbol, cov_ch::Vector{String}, max_it::Int)::Vector{ParamSpec}
    return vcat(_rc_yX_params(), ParamSpec[
        _rc_p(:offset, :string; desc = "Offset column or JSON vector.", ukw = :offset),
        _rc_p(:exposure, :string; desc = "Exposure column or JSON vector.", ukw = :exposure),
        _rc_p(:cov_type, :symbol; def = cov_def, ch = cov_ch, desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:clusters, :string; desc = "Cluster column or JSON array.", ukw = :clusters),
        _rc_p(:max_iter, :int; def = max_it, desc = "Maximum optimizer iterations.", ukw = :max_iter),
        _rc_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ])
end

function _rc_discrete_params(cov_ch::Vector{String}; int_def::Bool = true, max_it::Int = 100)::Vector{ParamSpec}
    return vcat(_rc_yX_params(; int_def = int_def), ParamSpec[
        _rc_p(:cov_type, :symbol; def = :ols, ch = cov_ch, desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:clusters, :string; desc = "Cluster column or JSON array.", ukw = :clusters),
        _rc_p(:max_iter, :int; def = max_it, desc = "Maximum MLE iterations.", ukw = :max_iter),
        _rc_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ])
end

"""
    register_regression_cross_ops!()

Register cross-section, IV, quantile, RDD, penalized, robust, censored/selection,
count, system (SUR/3SLS), discrete-choice, propensity-score, and nonparametric
estimators under `:regression`.
"""
function register_regression_cross_ops!()::Nothing
    _rc_reg!("estimate.regression.reg", :estimate_reg, _handle_est_reg, vcat(_rc_yX_params(), ParamSpec[
        _rc_p(:cov_type, :symbol; def = :hc1, ch = ["ols", "hc0", "hc1", "hc2", "hc3", "cluster", "conley"], desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:weights, :string; desc = "WLS weight column or JSON vector.", ukw = :weights),
        _rc_p(:clusters, :string; desc = "Cluster column or JSON array.", ukw = :clusters),
        _rc_p(:coords, :array_string; desc = "Spatial coordinate columns for Conley SEs.", ukw = :coords),
        _rc_p(:cutoff, :float; def = 0.0, desc = "Conley distance cutoff.", ukw = :cutoff),
        _rc_p(:conley_kernel, :symbol; def = :bartlett, ch = ["bartlett", "uniform"], desc = "Conley spatial kernel.", ukw = :conley_kernel),
        _rc_p(:conley_metric, :symbol; def = :euclidean, ch = ["euclidean", "haversine"], desc = "Conley metric.", ukw = :conley_metric),
        _rc_p(:time_col, :string; desc = "Time column for Conley spatial-temporal HAC.", ukw = :time),
        _rc_p(:time_cutoff, :int; def = 0, desc = "Temporal lag cutoff for Conley SEs.", ukw = :time_cutoff),
        _rc_p(:conley_psd, :bool; def = true, desc = "Enforce PSD Conley covariance.", ukw = :conley_psd),
        _rc_p(:collinearity, :symbol; def = :omit, ch = ["omit", "error"], desc = "Collinear regressor policy.", ukw = :collinearity),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ]), "Estimate OLS/WLS regression with classical, HC0-HC3, clustered, or Conley SEs.",
        ["regression", "ols", "wls", "linear", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.iv", :estimate_iv, _handle_est_iv, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input cross-sectional dataset."),
        _rc_p(:depvar, :string; req = true, desc = "Dependent variable column.", ukw = :depvar),
        _rc_p(:exog, :array_string; def = String[], desc = "Exogenous control columns."),
        _rc_p(:endog, :array_string; req = true, desc = "Endogenous regressor columns.", ukw = :endogenous),
        _rc_p(:instruments, :array_string; req = true, desc = "Excluded instrument columns."),
        _rc_p(:intercept, :bool; def = true, desc = "Include intercept.", ukw = :intercept),
        _rc_p(:method, :symbol; def = :tsls, ch = ["tsls", "2sls", "liml", "fuller", "kclass"], desc = "IV estimator.", ukw = :method),
        _rc_p(:k_class, :float; desc = "k-class scalar (for method=kclass).", ukw = :k),
        _rc_p(:fuller_a, :float; def = 1.0, desc = "Fuller modification constant.", ukw = :fuller_a),
        _rc_p(:cov_type, :symbol; def = :hc1, ch = ["ols", "hc0", "hc1", "hc2", "hc3", "cluster"], desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:clusters, :string; desc = "Cluster column or JSON array.", ukw = :clusters),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ], "Estimate instrumental-variables regression (2SLS, LIML, Fuller, k-class).",
        ["regression", "iv", "2sls", "liml", "instruments", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.qreg", :estimate_qreg, _handle_est_qreg, vcat(_rc_yX_params(; dep_ukw = nothing), ParamSpec[
        _rc_p(:tau, :array_float; def = [0.5], desc = "Quantile level(s) in (0, 1)."),
        _rc_p(:cov_type, :symbol; def = :iid, ch = ["iid", "sandwich", "bootstrap"], desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:solver, :symbol; def = :ipm, ch = ["ipm", "irls"], desc = "Quantile solver.", ukw = :solver),
        _rc_p(:n_boot, :int; def = 500, desc = "Bootstrap replications.", ukw = :n_boot),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1).", ukw = :conf_level),
        _rc_p(:max_iter, :int; desc = "Maximum solver iterations.", ukw = :max_iter),
    ]), "Estimate linear quantile regression at one or multiple quantiles.",
        ["regression", "quantile", "qreg", "estimate"]; extra_ukw = [:varnames, :rng])

    _rc_reg!("estimate.regression.rdd", :estimate_rdd, _handle_est_rdd, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input dataset with outcome and running variable."),
        _rc_p(:depvar, :string; req = true, desc = "Outcome column."),
        _rc_p(:running, :string; desc = "Running variable column (default: column 2)."),
        _rc_p(:cutoff, :float; def = 0.0, desc = "Discontinuity cutoff.", ukw = :cutoff),
        _rc_p(:fuzzy, :string; desc = "Optional treatment column or JSON vector for fuzzy RDD.", ukw = :fuzzy),
        _rc_p(:kernel, :symbol; def = :triangular, ch = ["triangular", "epanechnikov", "uniform"], desc = "Local polynomial kernel.", ukw = :kernel),
        _rc_p(:poly_order, :int; def = 1, desc = "Local polynomial order p >= 1.", ukw = :p),
        _rc_p(:bandwidth, :float; desc = "Main bandwidth h.", ukw = :h),
        _rc_p(:bias_bandwidth, :float; desc = "Bias-correction bandwidth b.", ukw = :b),
        _rc_p(:conf_level, :float; def = 0.90, desc = "Confidence level (micro default 0.90).", ukw = :conf_level),
    ], "Estimate sharp or fuzzy Regression Discontinuity Design.", ["regression", "rdd", "causal", "estimate"])

    _rc_reg!("estimate.regression.ridge", :estimate_ridge, _make_penalized_handler(MEM.estimate_ridge, false),
        _rc_penalized_params(; is_enet = false, with_adaptive = false, explicit_ukw = false),
        "Estimate L2-penalized ridge regression.", ["regression", "ridge", "penalized", "estimate"])

    _rc_reg!("estimate.regression.lasso", :estimate_lasso, _make_penalized_handler(MEM.estimate_lasso, false),
        _rc_penalized_params(; is_enet = false, with_adaptive = true, explicit_ukw = false),
        "Estimate L1-penalized LASSO regression.", ["regression", "lasso", "penalized", "sparse", "estimate"])

    _rc_reg!("estimate.regression.elastic-net", :estimate_elastic_net, _make_penalized_handler(MEM.estimate_elastic_net, true),
        _rc_penalized_params(; is_enet = true, with_adaptive = true, explicit_ukw = true),
        "Estimate elastic-net penalized regression.", ["regression", "elastic-net", "penalized", "estimate"]; extra_ukw = [:varnames, :rng])

    _rc_reg!("estimate.regression.robust", :estimate_robust, _handle_est_robust, vcat(_rc_yX_params(), ParamSpec[
        _rc_p(:psi, :symbol; def = :huber, ch = ["huber", "bisquare"], desc = "Psi loss function.", ukw = :psi),
        _rc_p(:method, :symbol; def = :m, ch = ["m", "mm"], desc = "Robust method (M or MM).", ukw = :method),
        _rc_p(:tuning_k, :float; desc = "Psi tuning constant.", ukw = :k),
        _rc_p(:max_iter, :int; def = 50, desc = "Maximum IRLS iterations.", ukw = :max_iter),
        _rc_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rc_p(:scale_update, :symbol; def = :mad, ch = ["mad", "proposal2"], desc = "Scale estimator.", ukw = :scale_update),
        _rc_p(:n_resample, :int; def = 500, desc = "Initial S-estimator resamples.", ukw = :n_resample),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ]), "Estimate Huber or Tukey bisquare M/MM robust regression.", ["regression", "robust", "estimate"]; extra_ukw = [:varnames, :rng])

    _rc_reg!("estimate.regression.tobit", :estimate_tobit, _make_censored_handler(MEM.estimate_tobit, true), _rc_censored_params(true),
        "Estimate censored Tobit regression via MLE.", ["regression", "tobit", "censored", "ldv", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.truncreg", :estimate_truncreg, _make_censored_handler(MEM.estimate_truncreg, false), _rc_censored_params(false),
        "Estimate truncated-normal regression (Hausman-Wise).", ["regression", "truncreg", "truncated", "ldv", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.heckman", :estimate_heckman, _handle_est_heckman, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input cross-sectional dataset."),
        _rc_p(:depvar, :string; req = true, desc = "Outcome variable column.", ukw = :depvar),
        _rc_p(:outcome_vars, :array_string; req = true, desc = "Outcome equation regressors."),
        _rc_p(:select_var, :string; req = true, desc = "Binary selection indicator column."),
        _rc_p(:select_vars, :array_string; req = true, desc = "Selection equation regressors."),
        _rc_p(:intercept, :bool; def = true, desc = "Prepend intercepts.", ukw = :intercept),
        _rc_p(:method, :symbol; def = :two_step, ch = ["two_step", "mle"], desc = "Estimation method.", ukw = :method),
        _rc_p(:cov_type, :symbol; def = :mle, ch = ["mle", "ols", "hc0", "hc1", "cluster"], desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:clusters, :string; desc = "Cluster column or JSON array.", ukw = :clusters),
        _rc_p(:max_iter, :int; def = 1000, desc = "Maximum MLE iterations.", ukw = :max_iter),
        _rc_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
    ], "Estimate Heckman sample-selection model (two-step or MLE).",
        ["regression", "heckman", "selection", "ldv", "estimate"]; extra_ukw = [:outcome_names, :select_names])

    _rc_reg!("estimate.regression.poisson", :estimate_poisson, _make_count_handler(MEM.estimate_poisson),
        _rc_count_params(:hc0, ["mle", "ols", "hc0", "hc1", "hc2", "hc3", "cluster"], 100),
        "Estimate Poisson count-data regression.", ["regression", "poisson", "count", "glm", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.negbin", :estimate_negbin, _make_count_handler(MEM.estimate_negbin),
        _rc_count_params(:mle, ["mle", "ols", "hc0", "hc1", "cluster"], 1000),
        "Estimate Negative-Binomial-2 count-data regression.", ["regression", "negbin", "count", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.sur", :estimate_sur, _handle_est_sur, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input dataset containing system variables."),
        _rc_p(:equations, :json; req = true, desc = "JSON array of {depvar, indepvars, name?, intercept?} objects."),
        _rc_p(:intercept, :bool; def = true, desc = "Prepend intercept to equations."),
        _rc_p(:iterate, :bool; def = false, desc = "Iterate FGLS to MLE.", ukw = :iterate),
        _rc_p(:max_iter, :int; def = 100, desc = "Maximum iterated-SUR steps.", ukw = :max_iter),
        _rc_p(:tol, :float; desc = "Convergence tolerance.", ukw = :tol),
        _rc_p(:restrict, :json; desc = "Optional cross-equation restriction {\"R\":[[...]],\"q\":[...]}.", ukw = :restrict),
        _rc_p(:eqnames, :array_string; desc = "Optional equation names.", ukw = :eqnames),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ], "Estimate Zellner Seemingly Unrelated Regressions (SUR).", ["regression", "sur", "system", "estimate"])

    _rc_reg!("estimate.regression.3sls", :estimate_3sls, _handle_est_3sls, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input dataset containing system variables and instruments."),
        _rc_p(:equations, :json; req = true, desc = "JSON array of {depvar, indepvars, name?, intercept?} objects."),
        _rc_p(:instrument_cols, :json; req = true, desc = "JSON array of common instrument columns, or per-equation arrays."),
        _rc_p(:intercept, :bool; def = true, desc = "Prepend intercept to equations and instruments."),
        _rc_p(:instruments, :symbol; def = :common, ch = ["common", "perequation"], desc = "Instrument sharing mode.", ukw = :instruments),
        _rc_p(:eqnames, :array_string; desc = "Optional equation names.", ukw = :eqnames),
        _rc_p(:conf_level, :float; def = 0.95, desc = "Confidence level in (0, 1) for reported intervals."),
    ], "Estimate simultaneous equations via Three-Stage Least Squares (3SLS).", ["regression", "3sls", "system", "iv", "estimate"])

    _rc_reg!("estimate.regression.logit", :estimate_logit, _make_discrete_handler(MEM.estimate_logit, false, "estimate.regression.logit"),
        _rc_discrete_params(["ols", "hc0", "hc1", "hc2", "hc3", "cluster"]),
        "Estimate binary logistic regression via MLE.", ["regression", "logit", "binary", "discrete", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.probit", :estimate_probit, _make_discrete_handler(MEM.estimate_probit, false, "estimate.regression.probit"),
        vcat(_rc_discrete_params(["ols", "hc0", "hc1", "hc2", "hc3", "cluster"]), ParamSpec[
            _rc_p(:info_type, :symbol; def = :eim, ch = ["eim", "oim"], desc = "Information matrix (expected eim or observed oim).", ukw = :info_type),
        ]),
        "Estimate binary probit regression via MLE.", ["regression", "probit", "binary", "discrete", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.ologit", :estimate_ologit, _make_discrete_handler(MEM.estimate_ologit, true, "estimate.regression.ologit"),
        _rc_discrete_params(["ols", "hc0", "hc1", "cluster"]; int_def = false, max_it = 200),
        "Estimate ordered logistic regression via MLE.", ["regression", "ologit", "ordered", "discrete", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.oprobit", :estimate_oprobit, _make_discrete_handler(MEM.estimate_oprobit, true, "estimate.regression.oprobit"),
        _rc_discrete_params(["ols", "hc0", "hc1", "cluster"]; int_def = false, max_it = 200),
        "Estimate ordered probit regression via MLE.", ["regression", "oprobit", "ordered", "discrete", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.mlogit", :estimate_mlogit, _make_discrete_handler(MEM.estimate_mlogit, true, "estimate.regression.mlogit"),
        _rc_discrete_params(["ols", "hc0", "hc1", "cluster"]; int_def = true, max_it = 200),
        "Estimate multinomial logistic regression via MLE.", ["regression", "mlogit", "multinomial", "discrete", "estimate"]; extra_ukw = [:varnames])

    _rc_reg!("estimate.regression.ri-logit", :estimate_ri_logit, _handle_est_ri_logit, ParamSpec[
        _rc_p(:choices, :array_int; req = true, desc = "Observed alternative indices in 1..J."),
        _rc_p(:menu_attributes, :json; desc = "4D nested JSON array (J x S x K x M) of menu attributes."),
        _rc_p(:base_payoff, :json; desc = "3D nested JSON array (J x S x M) of known base payoffs.", ukw = :base_payoff),
        _rc_p(:env_id, :array_int; desc = "Environment index vector in 1..M."),
        _rc_p(:state_id, :array_int; desc = "Optional state index vector in 1..S.", ukw = :state_id),
        _rc_p(:priors, :json; desc = "State prior matrix (S x M) or 'empirical'.", ukw = :priors),
        _rc_p(:normalize, :symbol; ch = ["none", "omega_one", "first_coef"], desc = "Scale normalization.", ukw = :normalize),
        _rc_p(:cov_type, :symbol; def = :hessian, ch = ["hessian", "sandwich", "robust"], desc = "Covariance estimator.", ukw = :cov_type),
        _rc_p(:varnames, :array_string; desc = "Attribute parameter names.", ukw = :varnames),
        _rc_p(:tol, :float; def = 1e-10, desc = "Convergence tolerance.", ukw = :tol),
        _rc_p(:max_iter, :int; def = 400, desc = "Maximum MLE iterations.", ukw = :max_iter),
    ], "Estimate Matejka-McKay rationally inattentive discrete-choice logit model.", ["regression", "ri-logit", "discrete", "estimate"])

    _rc_reg!("estimate.regression.propensity-score", :estimate_propensity_score, _handle_est_propensity, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input dataset with binary treatment and covariates."),
        _rc_p(:treatment, :string; req = true, desc = "Binary treatment column."),
        _rc_p(:covariates, :array_string; desc = "Covariate columns (default: remaining numeric columns)."),
        _rc_p(:method, :symbol; def = :logit, ch = ["logit", "probit"], desc = "Propensity link model.", ukw = :method),
    ], "Estimate treatment propensity scores via logit or probit.",
        ["regression", "propensity-score", "causal", "estimate"]; produces_handle = false, supports_plot = false)

    _rc_reg!("estimate.regression.kde", :estimate_kde, _handle_est_kde, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input data file, handle, or inline JSON array."),
        _rc_p(:col, :string; desc = "Target column (default: column 1, emits warning on multi-column data)."),
        _rc_p(:kernel, :symbol; def = :gaussian, ch = ["gaussian", "epanechnikov", "triangular", "uniform"], desc = "Kernel.", ukw = :kernel),
        _rc_p(:bw, :string; def = "silverman", desc = "Bandwidth ('silverman', 'sj', or positive float).", ukw = :bw),
        _rc_p(:npoints, :int; def = 512, desc = "Evaluation grid size.", ukw = :npoints),
        _rc_p(:cut, :float; def = 3.0, desc = "Grid extension in bandwidth multiples.", ukw = :cut),
    ], "Estimate univariate nonparametric kernel density (KDE).", ["regression", "kde", "nonparametric", "estimate"])

    _rc_reg!("estimate.regression.kernel-reg", :estimate_kernel_reg, _handle_est_kernel_reg, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input dataset containing y and x."),
        _rc_p(:depvar, :string; req = true, desc = "Response column."),
        _rc_p(:indepvar, :string; desc = "Regressor column (default: column 2)."),
        _rc_p(:method, :symbol; def = :ll, ch = ["nw", "ll", "lp"], desc = "Estimator (nw, ll, lp).", ukw = :method),
        _rc_p(:degree, :int; def = 1, desc = "Local polynomial degree (for method=lp).", ukw = :degree),
        _rc_p(:bw, :string; def = "cv", desc = "Bandwidth ('cv', 'rot', or positive float).", ukw = :bw),
        _rc_p(:kernel, :symbol; def = :gaussian, ch = ["gaussian", "epanechnikov", "triangular", "uniform"], desc = "Kernel.", ukw = :kernel),
    ], "Estimate nonparametric kernel regression (NW, local linear, local polynomial).", ["regression", "kernel-reg", "nonparametric", "estimate"])

    _rc_reg!("estimate.regression.lowess", :estimate_lowess, _handle_est_lowess, ParamSpec[
        _rc_p(:data, :path; req = true, desc = "Input dataset containing y and x."),
        _rc_p(:depvar, :string; req = true, desc = "Response column."),
        _rc_p(:indepvar, :string; desc = "Regressor column (default: column 2)."),
        _rc_p(:span, :float; def = 2.0 / 3.0, desc = "Smoothing span fraction f in (0, 1].", ukw = :f),
        _rc_p(:iter, :int; def = 3, desc = "Robustness iterations.", ukw = :iter),
        _rc_p(:delta, :float; desc = "Interpolation spacing delta.", ukw = :delta),
    ], "Estimate Cleveland locally weighted scatterplot smoothing (LOWESS).", ["regression", "lowess", "nonparametric", "estimate"])

    return nothing
end
