# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SIM_DGP_SPECS = (
    (name = "ar2_peak", mems = "dgp_ar2_peak", container = "timeseries", fn = MEM.dgp_ar2_peak, kwargs = (:period, :modulus, :sigma, :T, :burn)),
    (name = "ardl", mems = "dgp_ardl", container = "timeseries", fn = MEM.dgp_ardl, kwargs = (:phi, :beta0, :beta1, :rho_x, :c, :T, :burn)),
    (name = "arima", mems = "dgp_arima", container = "timeseries", fn = MEM.dgp_arima, kwargs = (:phi, :theta, :d, :Phi, :Theta, :s, :c, :sigma, :T, :burn)),
    (name = "cointreg", mems = "dgp_cointreg", container = "timeseries", fn = MEM.dgp_cointreg, kwargs = (:beta, :T, :endog_rho, :sigma_u, :spurious)),
    (name = "cross_section", mems = "dgp_cross_section", container = "cross-section", fn = MEM.dgp_cross_section, kwargs = (:kind, :beta, :N, :hetero, :cluster_rho, :G, :endog_rho, :pi1, :overid_k, :invalid_k, :cutpoints, :dispersion, :censor, :select_rho, :iia_rho)),
    (name = "dsge_observed", mems = "dgp_dsge_observed", container = "timeseries", fn = MEM.dgp_dsge_observed, kwargs = (:H, :trends)),
    (name = "dynamic_factors", mems = "dgp_dynamic_factors", container = "timeseries", fn = MEM.dgp_dynamic_factors, kwargs = (:A, :Lambda, :r, :p, :N, :T, :Sigma_F, :idio, :idio_ar, :idio_sd, :signal_share, :blocks, :burn)),
    (name = "garch_family", mems = "dgp_garch_family", container = "timeseries", fn = MEM.dgp_garch_family, kwargs = (:kind, :omega, :alpha, :beta, :gamma, :delta, :d, :theta, :mu, :dist, :nu, :T, :burn)),
    (name = "gmm", mems = "dgp_gmm", container = "cross-section", fn = MEM.dgp_gmm, kwargs = (:kind, :beta, :N, :hetero, :overid_k, :invalid_k, :pi1)),
    (name = "hac", mems = "dgp_hac", container = "timeseries", fn = MEM.dgp_hac, kwargs = (:rho, :T, :k, :x_first)),
    (name = "heteroskedastic_var", mems = "dgp_heteroskedastic_var", container = "timeseries", fn = MEM.dgp_heteroskedastic_var, kwargs = (:A, :B0, :kind, :Lambda, :T, :burn, :P, :garch_a, :garch_b, :gamma, :break_at)),
    (name = "infinite_gdfm", mems = "dgp_infinite_gdfm", container = "timeseries", fn = MEM.dgp_infinite_gdfm, kwargs = (:T, :N, :q, :a_coef, :b_coef, :n_permanent, :signal_share, :idio_ar, :burn)),
    (name = "lagged_pair", mems = "dgp_lagged_pair", container = "timeseries", fn = MEM.dgp_lagged_pair, kwargs = (:d, :gain, :T, :burn)),
    (name = "lp_iv", mems = "dgp_lp_iv", container = "timeseries", fn = MEM.dgp_lp_iv, kwargs = (:T, :pi1, :theta)),
    (name = "mgarch", mems = "dgp_mgarch", container = "timeseries", fn = MEM.dgp_mgarch, kwargs = (:kind, :n_vars, :T, :R, :a, :b, :C, :A, :B, :burn)),
    (name = "midas", mems = "dgp_midas", container = "timeseries", fn = MEM.dgp_midas, kwargs = (:m, :K, :T, :theta, :kind, :beta, :rho, :sigma)),
    (name = "mixed_frequency_panel", mems = "dgp_mixed_frequency_panel", container = "timeseries", fn = MEM.dgp_mixed_frequency_panel, kwargs = (:A, :Lambda_M, :Lambda_Q, :r, :nM, :nQ, :T, :idio_ar, :blocks, :ragged, :ragged_target, :burn)),
    (name = "nardl", mems = "dgp_nardl", container = "timeseries", fn = MEM.dgp_nardl, kwargs = (:phi, :beta_pos, :beta_neg, :rho_x, :T, :burn)),
    (name = "nongaussian_var", mems = "dgp_nongaussian_var", container = "timeseries", fn = MEM.dgp_nongaussian_var, kwargs = (:A, :B0, :dist, :nu, :T, :burn)),
    (name = "panel", mems = "dgp_panel", container = "panel", fn = MEM.dgp_panel, kwargs = (:N, :T, :beta, :sigma_u, :sigma_e, :corr_alpha_x, :rho_ar, :common_shock, :hetero, :dynamic_rho, :kind)),
    (name = "panel_var", mems = "dgp_panel_var", container = "panel", fn = MEM.dgp_panel_var, kwargs = (:A1, :N, :T, :mu_sd, :Sigma, :burn)),
    (name = "pce_draws", mems = "dgp_pce_draws", container = "cross-section", fn = MEM.dgp_pce_draws, kwargs = (:sd, :corr, :n_draws)),
    (name = "pmg", mems = "dgp_pmg", container = "panel", fn = MEM.dgp_pmg, kwargs = (:theta, :N, :T, :homogeneous, :burn)),
    (name = "propensity", mems = "dgp_propensity", container = "cross-section", fn = MEM.dgp_propensity, kwargs = (:beta_ps, :tau, :gamma_y, :confounding, :N)),
    (name = "qfavar", mems = "dgp_qfavar", container = "timeseries", fn = MEM.dgp_qfavar, kwargs = (:T, :N, :r, :p, :n_key, :nu, :tail_amplification, :burn)),
    (name = "quantile_factors", mems = "dgp_quantile_factors", container = "timeseries", fn = MEM.dgp_quantile_factors, kwargs = (:T, :N, :location_factors, :scale_factors, :asym_factors, :nu, :idio_scale, :loadings_scale, :r)),
    (name = "regime_switching", mems = "dgp_regime_switching", container = "timeseries", fn = MEM.dgp_regime_switching, kwargs = (:kind, :T, :burn, :mu, :phi, :sigma, :P, :phi_lo, :phi_hi, :c, :d, :gamma, :c_lo, :c_hi)),
    (name = "ssvarma", mems = "dgp_ssvarma", container = "timeseries", fn = MEM.dgp_ssvarma, kwargs = (:T, :mu, :Phi, :Theta, :C, :dist, :nu, :skew, :burn, :tol)),
    (name = "staggered_did", mems = "dgp_staggered_did", container = "panel", fn = MEM.dgp_staggered_did, kwargs = (:cohorts, :tau, :never_treated_share, :N, :T, :violate_pt, :covariate_effect, :cluster_rho)),
    (name = "state_dependent_var", mems = "dgp_state_dependent_var", container = "timeseries", fn = MEM.dgp_state_dependent_var, kwargs = (:A_exp, :A_rec, :B0, :gamma, :T, :burn, :H)),
    (name = "state_space", mems = "dgp_state_space", container = "timeseries", fn = MEM.dgp_state_space, kwargs = (:Z, :H, :T_mat, :Q, :d, :c, :a1, :T)),
    (name = "sv", mems = "dgp_sv", container = "timeseries", fn = MEM.dgp_sv, kwargs = (:mu, :phi, :sigma_eta, :rho_lev, :nu, :T, :burn)),
    (name = "trend_cycle", mems = "dgp_trend_cycle", container = "timeseries", fn = MEM.dgp_trend_cycle, kwargs = (:trend, :drift, :period, :rho, :sigma_trend, :sigma_cycle, :sigma_noise, :T)),
    (name = "unit_root_pair", mems = "dgp_unit_root_pair", container = "timeseries", fn = MEM.dgp_unit_root_pair, kwargs = (:kind, :T, :phi, :break_at, :deterministic, :rho, :N, :csd)),
    (name = "var", mems = "dgp_var", container = "timeseries", fn = MEM.dgp_var, kwargs = (:A, :B0, :Sigma, :c, :T, :burn)),
    (name = "vecm", mems = "dgp_vecm", container = "timeseries", fn = MEM.dgp_vecm, kwargs = (:alpha, :beta, :Gamma, :mu, :Sigma, :T, :burn)),
)

const _SIM_DGP_CHOICES = String[s.name for s in _SIM_DGP_SPECS]

const _TRUTH_SPECS = (
    (name = "var_irf", mems = "true_var_irf", inputs = "A (matrix or lag list), B0 (matrix), horizon (int)"),
    (name = "var_fevd", mems = "true_var_fevd", inputs = "A (matrix or lag list), B0 (matrix), horizon (int)"),
    (name = "var_hd", mems = "true_var_hd", inputs = "A (matrix or lag list), B0 (matrix), eps (T x n matrix), optional c (vector)"),
    (name = "lyapunov_gamma0", mems = "true_lyapunov_gamma0", inputs = "A (k x k matrix), Sigma (k x k matrix)"),
    (name = "arma_spectrum", mems = "true_arma_spectrum", inputs = "phi (vector), theta (vector), sigma (float), freqs (vector or n_freqs)"),
    (name = "logit_ame", mems = "true_logit_ame", inputs = "X (N x k matrix), beta (length-k vector)"),
    (name = "probit_ame", mems = "true_probit_ame", inputs = "X (N x k matrix), beta (length-k vector)"),
    (name = "mm_aggregate", mems = "true_mm_aggregate", inputs = "F (T x r matrix), Lambda_Q (nQ x r matrix), optional weights (length-5 vector)"),
)

const _TRUTH_CHOICES = String[t.name for t in _TRUTH_SPECS]

const _SIM_INT_KEYS = (
    :T, :N, :burn, :r, :p, :q, :k, :G, :s, :m, :K, :H, :nM, :nQ,
    :n_vars, :n_key, :n_draws, :overid_k, :invalid_k, :ragged,
    :location_factors, :scale_factors, :asym_factors, :n_permanent,
)
const _SIM_SYM_KEYS = (:kind, :dist, :idio, :trend, :deterministic)
const _SIM_BOOL_KEYS = (
    :spurious, :hetero, :x_first, :ragged_target, :common_shock,
    :homogeneous, :confounding, :csd,
)

function _sim_find_spec(name::AbstractString)
    s = String(name)
    for spec in _SIM_DGP_SPECS
        spec.name == s && return spec
    end
    return nothing
end

function _sim_to_matrix(raw, field_name::String)::Matrix{Float64}
    raw isa AbstractVector || throw(FrdcError(
        "usage/invalid-type",
        "Expected 2D JSON array for '$(field_name)'.";
        exit_code = 2,
        retryable = true,
        field = field_name,
    ))
    isempty(raw) && throw(FrdcError(
        "usage/invalid-type",
        "Matrix '$(field_name)' cannot be empty.";
        exit_code = 2,
        retryable = true,
        field = field_name,
    ))
    if !(raw[1] isa AbstractVector)
        v = Float64[_coerce_json_float(x) for x in raw]
        return reshape(v, length(v), 1)
    end
    nr = length(raw)
    nc = length(raw[1])
    M = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        length(raw[i]) == nc || throw(FrdcError(
            "usage/invalid-type",
            "Ragged 2D JSON array for '$(field_name)' at row $(i).";
            exit_code = 2,
            retryable = true,
            field = field_name,
        ))
        for j in 1:nc
            M[i, j] = _coerce_json_float(raw[i][j])
        end
    end
    return M
end

function _sim_to_mat_or_mats(raw, field_name::String)
    if raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector &&
       !isempty(raw[1]) && raw[1][1] isa AbstractVector
        return Matrix{Float64}[_sim_to_matrix(el, field_name) for el in raw]
    end
    return _sim_to_matrix(raw, field_name)
end

function _sim_coerce_kwarg(dgp_name::String, key::Symbol, val)
    val === nothing && return nothing
    if key === :tau && dgp_name == "staggered_did"
        v = Float64(val)
        return (g, e) -> v
    elseif key === :mu && dgp_name == "regime_switching" && val isa AbstractVector
        return Tuple(Float64(_coerce_json_float(x)) for x in val)
    elseif key === :d && dgp_name in ("arima", "lagged_pair", "regime_switching")
        return Int(val)
    elseif key === :d && dgp_name == "garch_family"
        return Float64(val)
    elseif key === :H && dgp_name == "state_dependent_var"
        return Int(val)
    elseif key === :H && dgp_name == "dsge_observed" && val isa AbstractVector
        return Float64[_coerce_json_float(x) for x in val]
    elseif key === :H && dgp_name == "state_space"
        return _sim_to_matrix(val, "H")
    elseif key === :cohorts && val isa AbstractVector
        return Int[Int(x) for x in val]
    elseif key === :blocks && val isa AbstractDict
        return Dict{Int,Vector{Int}}(parse(Int, string(k)) => Int[Int(x) for x in v] for (k, v) in pairs(val))
    elseif key === :dist && dgp_name == "ssvarma" && val isa AbstractVector
        return Symbol[Symbol(strip(string(x))) for x in val]
    elseif key in _SIM_SYM_KEYS
        return Symbol(strip(string(val)))
    elseif key in _SIM_BOOL_KEYS
        return Bool(val)
    elseif key in _SIM_INT_KEYS
        return Int(val)
    elseif val isa AbstractVector
        isempty(val) && return Float64[]
        if val[1] isa AbstractVector
            return _sim_to_mat_or_mats(val, string(key))
        end
        return Float64[_coerce_json_float(x) for x in val]
    elseif val isa Real
        return Float64(val)
    end
    return val
end

function _sim_build_panel_from_df(df_obj, dgp_name::String)
    ct = Tables.columntable(df_obj)
    gid = Int[Int(x) for x in ct.id]
    tid = Int[Int(x) for x in ct.time]
    cid = haskey(ct, :cohort) ? Int[Int(x) for x in ct.cohort] : nothing
    exclude = Set{Symbol}([:id, :time, :cohort])
    vsyms = Symbol[k for k in keys(ct) if !(k in exclude)]
    vnames = String[String(k) for k in vsyms]
    nrows = length(gid)
    nvars = length(vsyms)
    mat = Matrix{Float64}(undef, nrows, nvars)
    for (j, sym) in enumerate(vsyms)
        col = getfield(ct, sym)
        for i in 1:nrows
            mat[i, j] = Float64(col[i])
        end
    end
    uniq_g = sort!(unique(gid))
    g_map = Dict{Int,Int}(g => idx for (idx, g) in enumerate(uniq_g))
    gid_norm = Int[g_map[g] for g in gid]
    gnames = String["unit_$(g)" for g in uniq_g]
    ng = length(uniq_g)
    obs_per_g = Int[count(==(g), gid_norm) for g in 1:ng]
    bal = isempty(obs_per_g) ? true : all(==(obs_per_g[1]), obs_per_g)
    return MEM.PanelData{Float64}(
        mat,
        vnames,
        MEM.Other,
        ones(Int, nvars),
        gid_norm,
        tid,
        cid,
        gnames,
        ng,
        nvars,
        nrows,
        bal,
        "Simulated via dgp_$(dgp_name)",
        Dict{String,String}(),
        Symbol[],
        nothing,
    )
end

function _sim_arm_to_cols(arm, prefix::String)::Tuple{Matrix{Float64},Vector{String}}
    if arm isa AbstractMatrix
        M = Matrix{Float64}(arm)
        return (M, String["$(prefix)_$(j)" for j in 1:size(M, 2)])
    elseif arm isa Tuple
        cols = Vector{Float64}[Float64[Float64(x) for x in v] for v in arm]
        M = hcat(cols...)
        return (M, String["$(prefix)_$(j)" for j in 1:size(M, 2)])
    end
    v = Float64[Float64(x) for x in arm]
    return (reshape(v, length(v), 1), String[prefix])
end

function _sim_to_container(name::String, res)
    desc_s = "Simulated via dgp_$(name)"
    if hasproperty(res, :df)
        return _sim_build_panel_from_df(res.df, name)
    elseif name == "panel_var"
        Y = Matrix{Float64}(res.Y)
        gid = Int[Int(x) for x in res.id]
        tid = Int[Int(x) for x in res.time]
        ng = maximum(gid)
        vnames = String["y$(j)" for j in 1:size(Y, 2)]
        obs_per_g = Int[count(==(g), gid) for g in 1:ng]
        bal = isempty(obs_per_g) ? true : all(==(obs_per_g[1]), obs_per_g)
        return MEM.PanelData{Float64}(
            Y,
            vnames,
            MEM.Other,
            ones(Int, size(Y, 2)),
            gid,
            tid,
            nothing,
            String["unit_$(g)" for g in 1:ng],
            ng,
            size(Y, 2),
            size(Y, 1),
            bal,
            desc_s,
            Dict{String,String}(),
            Symbol[],
            nothing,
        )
    elseif name == "pmg"
        mat = hcat(Float64.(res.Y), Float64.(res.X))
        gid = Int[Int(x) for x in res.id]
        ng = maximum(gid)
        nrows = size(mat, 1)
        t_per = max(1, nrows ÷ ng)
        tid = repeat(collect(1:t_per), outer = ng)
        return MEM.PanelData{Float64}(
            mat,
            ["y", "x"],
            MEM.Other,
            [1, 1],
            gid,
            tid,
            nothing,
            String["unit_$(g)" for g in 1:ng],
            ng,
            2,
            nrows,
            true,
            desc_s,
            Dict{String,String}(),
            Symbol[],
            nothing,
        )
    elseif name == "cross_section"
        X = Matrix{Float64}(res.X)
        mat = hcat(Float64.(res.y), X)
        vnames = vcat(["y"], String["x$(j)" for j in 1:size(X, 2)])
        if hasproperty(res, :cluster) && length(res.cluster) == size(mat, 1)
            mat = hcat(mat, Float64.(res.cluster))
            push!(vnames, "cluster")
        end
        return MEM.CrossSectionData(mat; varnames = vnames, desc = desc_s)
    elseif name == "gmm"
        X = Matrix{Float64}(res.X)
        Z = Matrix{Float64}(res.Z)
        mat = hcat(Float64.(res.y), X, Z)
        vnames = vcat(["y"], String["x$(j)" for j in 1:size(X, 2)], String["z$(j)" for j in 1:size(Z, 2)])
        return MEM.CrossSectionData(mat; varnames = vnames, desc = desc_s)
    elseif name == "propensity"
        X = Matrix{Float64}(res.X)
        mat = hcat(Float64.(res.Y), Float64.(res.D), X, Float64.(res.ps))
        vnames = vcat(["y", "d"], String["x$(j)" for j in 1:size(X, 2)], ["ps"])
        return MEM.CrossSectionData(mat; varnames = vnames, desc = desc_s)
    elseif name == "pce_draws"
        draws = res.draws
        nd = size(draws, 1)
        mat = Matrix{Float64}(reshape(draws, nd, :))
        vnames = String["p$(j)" for j in 1:size(mat, 2)]
        return MEM.CrossSectionData(mat; varnames = vnames, desc = desc_s)
    elseif name == "unit_root_pair"
        m0, n0 = _sim_arm_to_cols(res.h0, "h0")
        m1, n1 = _sim_arm_to_cols(res.h1, "h1")
        return MEM.TimeSeriesData(hcat(m0, m1); varnames = vcat(n0, n1), desc = desc_s)
    elseif name == "dsge_observed"
        Y = Matrix{Float64}(res.y_obs)
        return MEM.TimeSeriesData(Y; varnames = String["y$(j)" for j in 1:size(Y, 2)], desc = desc_s)
    elseif name == "lp_iv"
        Y = Matrix{Float64}(res.Y)
        Z = Matrix{Float64}(res.Z)
        return MEM.TimeSeriesData(
            hcat(Y, Z);
            varnames = vcat(["s", "y", "x2"], String["z$(j)" for j in 1:size(Z, 2)]),
            desc = desc_s,
        )
    elseif name == "state_dependent_var"
        Y = Matrix{Float64}(res.Y)
        mat = hcat(Y, Float64.(res.z), Float64.(res.G))
        vnames = vcat(String["y$(j)" for j in 1:size(Y, 2)], ["z", "G"])
        return MEM.TimeSeriesData(mat; varnames = vnames, desc = desc_s)
    elseif name == "hac"
        X = Matrix{Float64}(res.X)
        mat = hcat(Float64.(res.u), X)
        vnames = vcat(["u"], String["x$(j)" for j in 1:size(X, 2)])
        return MEM.TimeSeriesData(mat; varnames = vnames, desc = desc_s)
    elseif name == "trend_cycle"
        mat = hcat(Float64.(res.y), Float64.(res.trend), Float64.(res.cycle))
        return MEM.TimeSeriesData(mat; varnames = ["y", "trend", "cycle"], desc = desc_s)
    elseif name == "lagged_pair"
        mat = hcat(Float64.(res.x), Float64.(res.y))
        return MEM.TimeSeriesData(mat; varnames = ["x", "y"], desc = desc_s)
    elseif name == "ardl"
        mat = hcat(Float64.(res.y), Float64.(res.x))
        return MEM.TimeSeriesData(mat; varnames = ["y", "x"], desc = desc_s)
    elseif name == "nardl"
        mat = hcat(Float64.(res.y), Float64.(res.x), Float64.(res.xp), Float64.(res.xn))
        return MEM.TimeSeriesData(mat; varnames = ["y", "x", "xp", "xn"], desc = desc_s)
    elseif name == "cointreg"
        X = Matrix{Float64}(res.X)
        mat = hcat(Float64.(res.y), X)
        return MEM.TimeSeriesData(mat; varnames = vcat(["y"], String["x$(j)" for j in 1:size(X, 2)]), desc = desc_s)
    elseif name == "garch_family" || name == "sv"
        mat = hcat(Float64.(res.y), Float64.(res.h))
        return MEM.TimeSeriesData(mat; varnames = ["y", "h"], desc = desc_s)
    elseif name == "regime_switching"
        yv = Float64.(res.y)
        if hasproperty(res, :s)
            return MEM.TimeSeriesData(hcat(yv, Float64.(res.s)); varnames = ["y", "state"], desc = desc_s)
        elseif hasproperty(res, :regime)
            return MEM.TimeSeriesData(hcat(yv, Float64.(res.regime)); varnames = ["y", "regime"], desc = desc_s)
        elseif hasproperty(res, :G)
            return MEM.TimeSeriesData(hcat(yv, Float64.(res.G)); varnames = ["y", "G"], desc = desc_s)
        end
        return MEM.TimeSeriesData(reshape(yv, :, 1); varnames = ["y"], desc = desc_s)
    elseif hasproperty(res, :Y) && res.Y isa AbstractMatrix
        Y = Matrix{Float64}(res.Y)
        return MEM.TimeSeriesData(Y; varnames = String["y$(j)" for j in 1:size(Y, 2)], desc = desc_s)
    elseif hasproperty(res, :X) && res.X isa AbstractMatrix
        X = Matrix{Float64}(res.X)
        return MEM.TimeSeriesData(X; varnames = String["x$(j)" for j in 1:size(X, 2)], desc = desc_s)
    elseif hasproperty(res, :y) && res.y isa AbstractMatrix
        Y = Matrix{Float64}(res.y)
        return MEM.TimeSeriesData(Y; varnames = String["y$(j)" for j in 1:size(Y, 2)], desc = desc_s)
    end
    yv = Float64.(res.y)
    return MEM.TimeSeriesData(reshape(yv, :, 1); varnames = ["y"], desc = desc_s)
end

function _handle_data_simulate(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    if params[:list]
        return (
            dgp = String[s.name for s in _SIM_DGP_SPECS],
            mems_fn = String[s.mems for s in _SIM_DGP_SPECS],
            container = String[s.container for s in _SIM_DGP_SPECS],
            kwargs = String[join(string.(s.kwargs), ", ") for s in _SIM_DGP_SPECS],
            param_flag = fill("--dgp-params", length(_SIM_DGP_SPECS)),
        )
    end
    dgp_name = params[:dgp]
    if dgp_name === nothing || isempty(strip(dgp_name))
        throw(FrdcError(
            "usage/missing-required",
            "Specify --dgp <name> or pass --list to enumerate all 36 DGPs.";
            exit_code = 2,
            retryable = true,
            field = "dgp",
            expected = join(_SIM_DGP_CHOICES, ", "),
            got = "missing",
            fix_hint = "Example: frdc data simulate --dgp var --n-obs 200 (or pass --list).",
            schema_ref = "frdc://schema/data.simulate",
        ))
    end
    spec = _sim_find_spec(String(strip(dgp_name)))
    spec === nothing && throw(FrdcError(
        "usage/invalid-choice",
        "Unknown DGP '$(dgp_name)'.";
        exit_code = 2,
        retryable = true,
        field = "dgp",
        expected = join(_SIM_DGP_CHOICES, ", "),
        got = dgp_name,
    ))

    kw_dict = Dict{Symbol,Any}()
    sim_warns = String[]
    n_obs, n_units, n_vars = params[:n_obs], params[:n_units], params[:n_vars]

    if n_obs !== nothing && n_units !== nothing && !(:T in spec.kwargs) && (:N in spec.kwargs)
        throw(FrdcError("usage/conflicting-options", "DGP '$(spec.name)' only accepts sample size N (no time dimension T); pass either --n-obs or --n-units, not both.";
            exit_code = 2, retryable = true, field = "n_units", fix_hint = "Remove --n-units or --n-obs."))
    end
    if n_obs !== nothing
        if :T in spec.kwargs; kw_dict[:T] = n_obs
        elseif :N in spec.kwargs; kw_dict[:N] = n_obs
        elseif :n_draws in spec.kwargs; kw_dict[:n_draws] = n_obs
        end
    end
    if n_units !== nothing
        if :N in spec.kwargs; kw_dict[:N] = n_units
        elseif :n_vars in spec.kwargs; kw_dict[:n_vars] = n_units
        else; push!(sim_warns, "Ignored --n-units=$(n_units): DGP '$(spec.name)' does not accept N or n_vars.")
        end
    end
    var_resize_k = nothing
    if n_vars !== nothing
        if n_vars < 1
            throw(FrdcError("usage/out-of-range", "Parameter '--n-vars' must be >= 1 (got $(n_vars)).";
                exit_code = 2, retryable = true, field = "n_vars", expected = ">= 1", got = string(n_vars)))
        elseif :n_vars in spec.kwargs; kw_dict[:n_vars] = n_vars
        elseif :k in spec.kwargs; kw_dict[:k] = n_vars
        elseif :r in spec.kwargs; kw_dict[:r] = n_vars
        elseif :q in spec.kwargs; kw_dict[:q] = n_vars
        elseif spec.name == "var"; var_resize_k = n_vars
        elseif !(spec.name in ("pce_draws", "dsge_observed"))
            throw(FrdcError("usage/conflicting-options", "DGP '$(spec.name)' has fixed dimension and does not accept --n-vars=$(n_vars).";
                exit_code = 2, retryable = true, field = "n_vars"))
        end
    end
    if params[:burn] !== nothing
        if :burn in spec.kwargs; kw_dict[:burn] = params[:burn]
        else; push!(sim_warns, "Ignored --burn=$(params[:burn]): DGP '$(spec.name)' does not accept burn-in.")
        end
    end
    if params[:kind] !== nothing
        if :kind in spec.kwargs; kw_dict[:kind] = params[:kind]
        else; push!(sim_warns, "Ignored --kind=$(params[:kind]): DGP '$(spec.name)' does not accept kind.")
        end
    end

    pos_override = nothing
    overrides = params[:dgp_params]
    if overrides !== nothing
        overrides isa AbstractDict || throw(FrdcError(
            "usage/invalid-type",
            "Parameter '--dgp-params' must be a JSON object.";
            exit_code = 2,
            retryable = true,
            field = "dgp_params",
        ))
        for (k_raw, v_raw) in pairs(overrides)
            ks = string(k_raw)
            if ks == "seed"
                throw(FrdcError(
                    "usage/invalid-param",
                    "Pass deterministic seeds via global '--seed' rather than inside '--dgp-params'.";
                    exit_code = 2,
                    retryable = true,
                    field = "dgp_params.seed",
                    fix_hint = "Remove 'seed' from --dgp-params and pass --seed <uint>.",
                ))
            elseif (spec.name == "pce_draws" && ks == "ce_point") ||
                   (spec.name == "dsge_observed" && ks == "y_clean")
                pos_override = _sim_to_matrix(v_raw, ks)
                continue
            end
            ksym = Symbol(ks)
            if !(ksym in spec.kwargs)
                throw(FrdcError(
                    "usage/unknown-param",
                    "Unknown DGP parameter '$(ks)' for '$(spec.name)'.";
                    exit_code = 2,
                    retryable = true,
                    field = "dgp_params.$(ks)",
                    expected = join(string.(spec.kwargs), ", "),
                    got = ks,
                ))
            end
            kw_dict[ksym] = _sim_coerce_kwarg(spec.name, ksym, v_raw)
        end
    end

    if var_resize_k !== nothing
        if !haskey(kw_dict, :A) && !haskey(kw_dict, :B0) && !haskey(kw_dict, :Sigma)
            kw_dict[:A] = 0.4 * Matrix{Float64}(I, var_resize_k, var_resize_k)
            kw_dict[:Sigma] = Matrix{Float64}(I, var_resize_k, var_resize_k)
        else
            for mk in (:A, :B0, :Sigma)
                haskey(kw_dict, mk) || continue
                mv = kw_dict[mk]
                dim = mv isa AbstractMatrix ? size(mv, 1) : (mv isa AbstractVector && !isempty(mv) && mv[1] isa AbstractMatrix ? size(mv[1], 1) : var_resize_k)
                if dim != var_resize_k
                    throw(FrdcError(
                        "usage/conflicting-options",
                        "Parameter --n-vars=$(var_resize_k) conflicts with $(mk) dimension $(dim) in --dgp-params.";
                        exit_code = 2,
                        retryable = true,
                        field = "n_vars",
                    ))
                end
            end
        end
    end

    kw_pairs = Pair{Symbol,Any}[k => v for (k, v) in pairs(kw_dict)]
    res = if spec.name == "pce_draws"
        ce_pt = pos_override === nothing ? zeros(Float64, max(1, something(n_vars, 2))) : pos_override
        MEM.dgp_pce_draws(ctx.rng, ce_pt; kw_pairs...)
    elseif spec.name == "dsge_observed"
        y_cl = if pos_override !== nothing
            pos_override
        else
            nr = max(2, something(n_obs, 100))
            nc = max(1, something(n_vars, 2))
            cumsum(0.1 .* randn(ctx.rng, nr, nc), dims = 1)
        end
        MEM.dgp_dsge_observed(ctx.rng, y_cl; kw_pairs...)
    else
        spec.fn(ctx.rng; kw_pairs...)
    end
    if n_vars !== nothing && pos_override !== nothing && (spec.name in ("pce_draws", "dsge_observed"))
        push!(sim_warns, "Ignored --n-vars=$(n_vars): overridden by explicit matrix in --dgp-params.")
    end
    out_c = _sim_to_container(spec.name, res)
    return isempty(sim_warns) ? out_c : HandlerResult(out_c; warnings = sim_warns)
end

function _truth_get_spec_dict(params::Dict{Symbol,Any})::Dict{String,Any}
    sp = params[:spec]
    sp === nothing && return Dict{String,Any}()
    sp isa AbstractDict || throw(FrdcError(
        "usage/invalid-type",
        "Parameter '--spec' must be a JSON object.";
        exit_code = 2,
        retryable = true,
        field = "spec",
    ))
    return Dict{String,Any}(string(k) => v for (k, v) in pairs(sp))
end

function _truth_require(d::AbstractDict, keys_try::Tuple, label::String)
    for k in keys_try
        haskey(d, k) && d[k] !== nothing && return d[k]
    end
    throw(FrdcError(
        "usage/missing-required",
        "Missing required input '$(label)' in '--spec' for data.truth.";
        exit_code = 2,
        retryable = true,
        field = label,
        fix_hint = "Supply '$(label)' inside --spec JSON.",
        schema_ref = "frdc://schema/data.truth",
    ))
end

function _truth_3d_table(arr::Array{Float64,3}, time_col::Symbol, val_col::Symbol, zero_based::Bool)::NamedTuple
    nt, nv, ns = size(arr)
    t_out = Int[]
    v_out = String[]
    s_out = String[]
    val_out = Float64[]
    for s in 1:ns, v in 1:nv, t in 1:nt
        push!(t_out, zero_based ? (t - 1) : t)
        push!(v_out, "v$(v)")
        push!(s_out, "s$(s)")
        push!(val_out, arr[t, v, s])
    end
    return NamedTuple{(time_col, :variable, :shock, val_col)}((t_out, v_out, s_out, val_out))
end

function _truth_check_dup(cli_set::Bool, sp::AbstractDict, spec_keys::Tuple, field::String)::Bool
    has_sp = any(k -> haskey(sp, k) && sp[k] !== nothing, spec_keys)
    if cli_set && has_sp
        throw(FrdcError("usage/conflicting-options", "Parameter '--$(replace(field, "_" => "-"))' was supplied both via CLI flag and inside --spec; specify only one.";
            exit_code = 2, retryable = true, field = field, schema_ref = "frdc://schema/data.truth"))
    end
    return has_sp
end

function _handle_data_truth(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    if params[:list]
        return (
            truth = String[t.name for t in _TRUTH_SPECS],
            mems_fn = String[t.mems for t in _TRUTH_SPECS],
            inputs = String[t.inputs for t in _TRUTH_SPECS],
        )
    end
    tname = params[:truth]
    if tname === nothing || isempty(strip(tname))
        throw(FrdcError(
            "usage/missing-required",
            "Specify --truth <name> or pass --list to enumerate all 8 analytical truth oracles.";
            exit_code = 2, retryable = true, field = "truth", expected = join(_TRUTH_CHOICES, ", "), got = "missing",
            fix_hint = "Example: frdc data truth --truth arma_spectrum --phi 0.7 --sigma 1.0.",
            schema_ref = "frdc://schema/data.truth",
        ))
    end
    sp = _truth_get_spec_dict(params)
    t = String(strip(tname))

    if t == "var_irf"
        A = _sim_to_mat_or_mats(_truth_require(sp, ("A", "a"), "A"), "A")
        B0 = _sim_to_matrix(_truth_require(sp, ("B0", "b0"), "B0"), "B0")
        spec_has_h = _truth_check_dup(params[:horizon] !== nothing, sp, ("H", "horizon"), "horizon")
        H = params[:horizon] !== nothing ? params[:horizon] : (spec_has_h ? Int(haskey(sp, "H") ? sp["H"] : sp["horizon"]) : 12)
        H >= 1 || throw(FrdcError("usage/out-of-range", "Parameter '--horizon' must be >= 1 for var_irf (got $(H)).";
            exit_code = 2, retryable = true, field = "horizon", expected = ">= 1", got = string(H)))
        return _truth_3d_table(MEM.true_var_irf(A, B0, H), :horizon, :value, true)
    elseif t == "var_fevd"
        A = _sim_to_mat_or_mats(_truth_require(sp, ("A", "a"), "A"), "A")
        B0 = _sim_to_matrix(_truth_require(sp, ("B0", "b0"), "B0"), "B0")
        spec_has_h = _truth_check_dup(params[:horizon] !== nothing, sp, ("H", "horizon"), "horizon")
        H = params[:horizon] !== nothing ? params[:horizon] : (spec_has_h ? Int(haskey(sp, "H") ? sp["H"] : sp["horizon"]) : 12)
        H >= 1 || throw(FrdcError("usage/out-of-range", "Parameter '--horizon' must be >= 1 for var_fevd (got $(H)).";
            exit_code = 2, retryable = true, field = "horizon", expected = ">= 1", got = string(H)))
        return _truth_3d_table(MEM.true_var_fevd(A, B0, H), :horizon, :share, false)
    elseif t == "var_hd"
        A = _sim_to_mat_or_mats(_truth_require(sp, ("A", "a"), "A"), "A")
        B0 = _sim_to_matrix(_truth_require(sp, ("B0", "b0"), "B0"), "B0")
        eps_m = _sim_to_matrix(_truth_require(sp, ("eps", "shocks"), "eps"), "eps")
        c_raw = get(sp, "c", nothing)
        c_vec = c_raw === nothing ? nothing : Float64[_coerce_json_float(x) for x in c_raw]
        return _truth_3d_table(MEM.true_var_hd(A, B0, eps_m; c = c_vec), :period, :contribution, false)
    elseif t == "lyapunov_gamma0"
        A = _sim_to_matrix(_truth_require(sp, ("A", "a"), "A"), "A")
        S = _sim_to_matrix(_truth_require(sp, ("Sigma", "sigma"), "Sigma"), "Sigma")
        G0 = MEM.true_lyapunov_gamma0(A, S)
        nr, nc = size(G0)
        syms = vcat([:row], Symbol[Symbol("x$(j)") for j in 1:nc])
        vecs = Any[String["x$(i)" for i in 1:nr]]
        for j in 1:nc; push!(vecs, Float64[G0[i, j] for i in 1:nr]); end
        return NamedTuple{Tuple(syms)}(Tuple(vecs))
    elseif t == "arma_spectrum"
        has_phi = _truth_check_dup(params[:phi] !== nothing, sp, ("phi",), "phi")
        has_theta = _truth_check_dup(params[:theta] !== nothing, sp, ("theta",), "theta")
        has_sig = _truth_check_dup(params[:sigma] !== nothing, sp, ("sigma",), "sigma")
        has_freqs = _truth_check_dup(params[:freqs] !== nothing, sp, ("freqs",), "freqs")
        phi = params[:phi] !== nothing ? params[:phi] : (has_phi ? Float64[_coerce_json_float(x) for x in sp["phi"]] : Float64[])
        theta = params[:theta] !== nothing ? params[:theta] : (has_theta ? Float64[_coerce_json_float(x) for x in sp["theta"]] : Float64[])
        sig = params[:sigma] !== nothing ? Float64(params[:sigma]) : (has_sig ? Float64(sp["sigma"]) : 1.0)
        freqs = if params[:freqs] !== nothing && !isempty(params[:freqs]); params[:freqs]
        elseif has_freqs; Float64[_coerce_json_float(x) for x in sp["freqs"]]
        else
            nf = max(2, Int(get(sp, "n_freqs", params[:n_freqs])))
            collect(Base.range(0.0, Float64(pi); length = nf))
        end
        dens = MEM.true_arma_spectrum(phi, theta, sig, freqs)
        return (freq = Float64[Float64(f) for f in freqs], density = Float64[Float64(d) for d in dens])
    elseif t == "logit_ame" || t == "probit_ame"
        _truth_check_dup(params[:design] !== nothing, sp, ("X", "design"), "design")
        _truth_check_dup(params[:beta] !== nothing, sp, ("beta",), "beta")
        X, xnames = if params[:design] !== nothing
            load_matrix_input(params[:design]; ctx = ctx)
        else
            Xm = _sim_to_matrix(_truth_require(sp, ("X", "design"), "X"), "X")
            (Xm, String["x$(j)" for j in 1:size(Xm, 2)])
        end
        beta = (params[:beta] !== nothing && !isempty(params[:beta])) ? params[:beta] :
               Float64[_coerce_json_float(x) for x in _truth_require(sp, ("beta",), "beta")]
        vals = t == "logit_ame" ? MEM.true_logit_ame(X, beta) : MEM.true_probit_ame(X, beta)
        return (variable = xnames, ame = Float64[Float64(v) for v in vals])
    elseif t == "mm_aggregate"
        F_mat = _sim_to_matrix(_truth_require(sp, ("F", "factors"), "F"), "F")
        Lq = _sim_to_matrix(_truth_require(sp, ("Lambda_Q", "loadings"), "Lambda_Q"), "Lambda_Q")
        has_w = _truth_check_dup(params[:weights] !== nothing, sp, ("weights",), "weights")
        w = (params[:weights] !== nothing && !isempty(params[:weights])) ? params[:weights] :
            (has_w ? Float64[_coerce_json_float(x) for x in sp["weights"]] : Float64[1.0, 2.0, 3.0, 2.0, 1.0])
        agg = MEM.true_mm_aggregate(F_mat, Lq; weights = w)
        nr, nc = size(agg)
        syms = vcat([:period], Symbol[Symbol("q$(j)") for j in 1:nc])
        vecs = Any[collect(1:nr)]
        for j in 1:nc; push!(vecs, Float64[agg[i, j] for i in 1:nr]); end
        return NamedTuple{Tuple(syms)}(Tuple(vecs))
    end

    throw(FrdcError(
        "usage/invalid-choice",
        "Unknown truth oracle '$(t)'.";
        exit_code = 2,
        retryable = true,
        field = "truth",
        expected = join(_TRUTH_CHOICES, ", "),
        got = t,
    ))
end

"""
    register_data_simulate_ops!()

Register deterministic DGP simulation (`data.simulate`) and closed-form
analytical truth oracle (`data.truth`) operations under the `:data` pillar.
"""
function register_data_simulate_ops!()::Nothing
    register_op!(OpSpec(
        "data.simulate",
        _handle_data_simulate;
        pillar = :data,
        summary = "Simulate synthetic datasets across all 36 MacroEconometricModels DGPs using deterministic context RNG.",
        params = [
            ParamSpec(:dgp; type = :string, default = nothing, choices = _SIM_DGP_CHOICES, description = "DGP name (required unless --list is set)."),
            ParamSpec(:list; type = :bool, default = false, description = "Enumerate all 36 supported DGPs, upstream functions, and kwargs."),
            ParamSpec(:n_obs; type = :int, default = nothing, description = "Sample length T (or cross-section size N / n_draws when DGP has no T)."),
            ParamSpec(:n_units; type = :int, default = nothing, description = "Cross-sectional units / panel width N."),
            ParamSpec(:n_vars; type = :int, default = nothing, description = "Variable, regressor, or factor count (k, n_vars, r, or q)."),
            ParamSpec(:burn; type = :int, default = nothing, description = "Burn-in observations discarded before retaining sample."),
            ParamSpec(:kind; type = :symbol, default = nothing, description = "Subtype selector for multi-kind DGPs (e.g. ols, garch, ms, adf)."),
            ParamSpec(:dgp_params; type = :json, default = nothing, upstream_bag = true, description = "JSON object of DGP-specific keyword overrides (use global --seed for RNG)."),
        ],
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "simulate", "dgp", "synthetic", "monte-carlo"],
    ))

    register_op!(OpSpec(
        "data.truth",
        _handle_data_truth;
        pillar = :data,
        summary = "Evaluate closed-form analytical population truth oracles across all 8 MacroEconometricModels true_* functions.",
        params = [
            ParamSpec(:truth; type = :string, default = nothing, choices = _TRUTH_CHOICES, description = "Analytical truth oracle name (required unless --list is set)."),
            ParamSpec(:list; type = :bool, default = false, description = "Enumerate all 8 supported analytical truth oracles and their inputs."),
            ParamSpec(:spec; type = :json, default = nothing, description = "JSON object supplying oracle inputs (A, B0, Sigma, eps, F, Lambda_Q, etc.)."),
            ParamSpec(:horizon; type = :int, default = nothing, description = "Horizon count H >= 1 for var_irf (0..H-1) and var_fevd (1..H); defaults to 12 when omitted in both flag and --spec."),
            ParamSpec(:phi; type = :array_float, default = nothing, description = "AR polynomial coefficients for arma_spectrum."),
            ParamSpec(:theta; type = :array_float, default = nothing, description = "MA polynomial coefficients for arma_spectrum."),
            ParamSpec(:sigma; type = :float, default = nothing, description = "Innovation standard deviation for arma_spectrum; defaults to 1.0 when omitted in both flag and --spec."),
            ParamSpec(:freqs; type = :array_float, default = nothing, description = "Evaluation angular frequencies in [0, pi] for arma_spectrum."),
            ParamSpec(:n_freqs; type = :int, default = 64, description = "Number of grid frequencies when --freqs is omitted."),
            ParamSpec(:design; type = :path, default = nothing, description = "Design matrix X (inline JSON, file, or handle) for logit_ame / probit_ame."),
            ParamSpec(:beta; type = :array_float, default = nothing, description = "Coefficient vector beta for logit_ame / probit_ame."),
            ParamSpec(:weights; type = :array_float, default = nothing, description = "Length-5 Mariano-Murasawa weights for mm_aggregate."),
        ],
        tags = ["data", "truth", "oracle", "analytical", "irf", "fevd", "spectrum"],
    ))

    return nothing
end
