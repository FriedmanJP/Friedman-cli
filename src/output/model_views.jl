# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _make_view(
    name::String,
    columns::NamedTuple;
    conf_level::Union{Nothing,Real} = nothing,
    band_type::Union{Nothing,AbstractString} = nothing,
    crit_value::Union{Nothing,Real} = nothing,
)::_RichTableView
    syms = Symbol[:name, :columns]
    vals = Any[name, columns]
    if conf_level !== nothing && !(conf_level isa Bool)
        cl = Float64(conf_level)
        if isfinite(cl) && 0.0 < cl < 1.0
            push!(syms, :conf_level)
            push!(vals, cl)
        end
    end
    if band_type !== nothing
        bt = String(band_type)
        if !isempty(bt)
            push!(syms, :band_type)
            push!(vals, bt)
        end
    end
    if crit_value !== nothing && !(crit_value isa Bool)
        cv = Float64(crit_value)
        if isfinite(cv)
            push!(syms, :crit_value)
            push!(vals, cv)
        end
    end
    return NamedTuple{Tuple(syms)}(Tuple(vals))
end

_table_has_ci(ct::NamedTuple)::Bool = (:ci_lower in keys(ct)) && (:ci_upper in keys(ct))

function _float_vec_with_nan(col)::Vector{Float64}
    out = Vector{Float64}(undef, length(col))
    for i in eachindex(col)
        v = col[i]
        out[i] = (v === nothing || v isa Missing) ? NaN : Float64(v)
    end
    return out
end

function _enrich_omitted_and_se_guard(
    obj,
    ct::NamedTuple;
    skip_zero_se_mask::Union{Nothing,Vector{Bool}} = nothing,
)::NamedTuple
    cnames = keys(ct)
    isempty(cnames) && return ct
    nrows = length(getfield(ct, first(cnames)))
    nrows == 0 && return ct

    om_raw = _safe_getprop(obj, :omitted, nothing)
    has_om = om_raw isa AbstractVector && !isempty(om_raw) && length(om_raw) == nrows
    om = has_om ? Bool[Bool(x) for x in om_raw] : falses(nrows)

    mask_cols = (:estimate, :std_error, :stat, :p_value, :ci_lower, :ci_upper)
    col_map = Dict{Symbol,Any}(k => getfield(ct, k) for k in cnames)

    if has_om
        for mc in mask_cols
            haskey(col_map, mc) || continue
            fv = _float_vec_with_nan(col_map[mc])
            @inbounds for i in 1:nrows
                om[i] && (fv[i] = NaN)
            end
            col_map[mc] = fv
        end
    end

    if haskey(col_map, :std_error)
        se_vec = col_map[:std_error] isa Vector{Float64} ? col_map[:std_error] : _float_vec_with_nan(col_map[:std_error])
        zero_terms = String[]
        term_col = get(col_map, :term, nothing)
        stat_fv = haskey(col_map, :stat) ? (col_map[:stat] isa Vector{Float64} ? col_map[:stat] : _float_vec_with_nan(col_map[:stat])) : nothing
        pval_fv = haskey(col_map, :p_value) ? (col_map[:p_value] isa Vector{Float64} ? col_map[:p_value] : _float_vec_with_nan(col_map[:p_value])) : nothing
        changed_sp = false
        for i in 1:nrows
            om[i] && continue
            if skip_zero_se_mask !== nothing && i <= length(skip_zero_se_mask) && skip_zero_se_mask[i]
                continue
            end
            sv = se_vec[i]
            if isfinite(sv) && sv == 0.0
                lbl = (term_col !== nothing && i <= length(term_col)) ? string(term_col[i]) : "row_$(i)"
                push!(zero_terms, lbl)
                if stat_fv !== nothing && !isnan(stat_fv[i])
                    stat_fv[i] = NaN
                    changed_sp = true
                end
                if pval_fv !== nothing && !isnan(pval_fv[i])
                    pval_fv[i] = NaN
                    changed_sp = true
                end
            end
        end
        if changed_sp
            stat_fv !== nothing && (col_map[:stat] = stat_fv)
            pval_fv !== nothing && (col_map[:p_value] = pval_fv)
        end
        if !isempty(zero_terms)
            preview = length(zero_terms) <= 8 ? join(zero_terms, ", ") : (join(zero_terms[1:8], ", ") * ", ...")
            @warn "Zero standard error detected on active term(s) ($(preview)); confidence intervals collapsed."
        end
    end

    out_syms = Symbol[k for k in cnames]
    out_vals = Any[col_map[k] for k in out_syms]
    if has_om && !(:omitted in cnames)
        push!(out_syms, :omitted)
        push!(out_vals, Vector{Bool}(om))
    end
    return NamedTuple{Tuple(out_syms)}(Tuple(out_vals))
end

function _prepend_result_rich(
    obj,
    conf_level::Union{Nothing,Real},
    extra_views::Vector{_RichTableView};
    band_type::Union{Nothing,AbstractString} = nothing,
    crit_value::Union{Nothing,Real} = nothing,
    enrich_omitted::Bool = false,
)::Vector{_RichTableView}
    ct = reconcile_table_confint(obj, Tables.columntable(obj), conf_level)
    enrich_omitted && (ct = _enrich_omitted_and_se_guard(obj, ct))
    eff_cl = _table_has_ci(ct) ? effective_coef_conf_level(obj, conf_level) : nothing
    views = _RichTableView[_make_view(
        "result",
        _sanitize_namedtuple_columns(ct);
        conf_level = eff_cl,
        band_type = band_type,
        crit_value = crit_value,
    )]
    seen = Set{String}(["result"])
    for v in extra_views
        v.name in seen && continue
        push!(seen, v.name)
        push!(views, v)
    end
    return views
end

function _row_kv_view(name::String, pairs_vec::Vector{Pair{Symbol,Any}})::_RichTableView
    syms = Tuple(p.first for p in pairs_vec)
    vals = Tuple(Any[_to_scalar_cell(p.second)] for p in pairs_vec)
    return _make_view(name, NamedTuple{syms}(vals))
end

function _wide_regime_probs_view(name::String, M::AbstractMatrix, k_regimes::Int)::_RichTableView
    nr, nc = size(M)
    by_col = (nc == k_regimes) || (nr != k_regimes && nc <= nr)
    n_t = by_col ? nr : nc
    k = by_col ? nc : nr
    syms = vcat([:t], Symbol[Symbol("regime_$(r)") for r in 1:k])
    vecs = Any[collect(1:n_t)]
    for r in 1:k
        col = by_col ? Float64[Float64(M[t, r]) for t in 1:n_t] : Float64[Float64(M[r, t]) for t in 1:n_t]
        push!(vecs, col)
    end
    return _make_view(name, NamedTuple{Tuple(syms)}(Tuple(vecs)))
end

function _views_for_ms_model(m::MEM.MSModel, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    K = Int(_safe_getprop(m, :k_regimes, 0))
    extra = _RichTableView[]
    P = _safe_getprop(m, :P, nothing)
    if P isa AbstractMatrix && !isempty(P)
        nr, nc = size(P)
        syms = vcat([:from_regime], Symbol[Symbol("to_regime_$(j)") for j in 1:nc])
        vecs = Any[String["regime_$(i)" for i in 1:nr]]
        for j in 1:nc
            push!(vecs, Float64[Float64(P[i, j]) for i in 1:nr])
        end
        push!(extra, _make_view("transition", NamedTuple{Tuple(syms)}(Tuple(vecs))))
    end
    erg = _safe_getprop(m, :ergodic, nothing)
    dur = _safe_getprop(m, :expected_durations, nothing)
    if (erg isa AbstractVector && !isempty(erg)) || (dur isa AbstractVector && !isempty(dur))
        n_r = erg isa AbstractVector ? length(erg) : length(dur)
        push!(extra, _make_view("regime_dynamics", (
            regime = collect(1:n_r),
            ergodic_prob = _float_col(erg, n_r),
            expected_duration = _float_col(dur, n_r),
        )))
    end
    push!(extra, _row_kv_view("fit", Pair{Symbol,Any}[
        :model_type => string(_safe_getprop(m, :model_type, :ms)),
        :loglik => Float64(_safe_getprop(m, :loglik, NaN)),
        :aic => Float64(_safe_getprop(m, :aic, NaN)),
        :bic => Float64(_safe_getprop(m, :bic, NaN)),
        :nobs => Int(_safe_getprop(m, :n, 0)),
        :n_params => Int(_safe_getprop(m, :n_params, 0)),
        :ar_order => Int(_safe_getprop(m, :p, 0)),
        :n_regimes => K,
        :switching_ar => Bool(_safe_getprop(m, :switching_ar, false)),
        :switching_variance => Bool(_safe_getprop(m, :switching_var, false)),
        :converged => Bool(_safe_getprop(m, :converged, false)),
        :iterations => Int(_safe_getprop(m, :iterations, 0)),
    ]))
    sp = _safe_getprop(m, :smoothed_prob, nothing)
    (sp isa AbstractMatrix && !isempty(sp)) && push!(extra, _wide_regime_probs_view("smoothed_probs", sp, K))
    fp = _safe_getprop(m, :filtered_prob, nothing)
    (fp isa AbstractMatrix && !isempty(fp)) && push!(extra, _wide_regime_probs_view("filtered_probs", fp, K))
    return _prepend_result_rich(m, conf_level, extra)
end

function _views_for_star_model(m::MEM.STARModel, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    extra = _RichTableView[_row_kv_view("fit", Pair{Symbol,Any}[
        :trans_type => string(_safe_getprop(m, :trans_type, :unknown)),
        :gamma => Float64(_safe_getprop(m, :gamma, NaN)),
        :ssr => Float64(_safe_getprop(m, :ssr, NaN)),
        :sigma2 => Float64(_safe_getprop(m, :sigma2, NaN)),
        :aic => Float64(_safe_getprop(m, :aic, NaN)),
        :bic => Float64(_safe_getprop(m, :bic, NaN)),
        :nobs => Int(_safe_getprop(m, :n, 0)),
        :p => Int(_safe_getprop(m, :p, 0)),
        :d => Int(_safe_getprop(m, :d, 0)),
        :k => Int(_safe_getprop(m, :k, 0)),
        :sigma_s => Float64(_safe_getprop(m, :sigma_s, NaN)),
        :lm3_stat => Float64(_safe_getprop(m, :lm3_stat, NaN)),
        :lm3_pvalue => Float64(_safe_getprop(m, :lm3_pvalue, NaN)),
        :lm3_fstat => Float64(_safe_getprop(m, :lm3_fstat, NaN)),
        :lm3_fpvalue => Float64(_safe_getprop(m, :lm3_fpvalue, NaN)),
        :converged => Bool(_safe_getprop(m, :converged, false)),
    ])]
    c_vec = _safe_getprop(m, :c, nothing)
    se_c = _safe_getprop(m, :se_c, nothing)
    if c_vec isa AbstractVector && !isempty(c_vec)
        nc = length(c_vec)
        push!(extra, _make_view("thresholds", (
            index = collect(1:nc),
            c = Float64[Float64(x) for x in c_vec],
            se_c = _float_col(se_c, nc),
        )))
    end
    G = _safe_getprop(m, :G, nothing)
    s = _safe_getprop(m, :s, nothing)
    if G isa AbstractVector && !isempty(G)
        ng = length(G)
        push!(extra, _make_view("transition_weights", (
            t = collect(1:ng),
            G = Float64[Float64(x) for x in G],
            s = _float_col(s, ng),
        )))
    end
    return _prepend_result_rich(m, conf_level, extra)
end

function _views_for_threshold_model(m::MEM.ThresholdModel, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    gci = _safe_getprop(m, :gamma_ci, (NaN, NaN))
    ci_lo = gci isa Tuple && length(gci) >= 1 ? Float64(gci[1]) : NaN
    ci_hi = gci isa Tuple && length(gci) >= 2 ? Float64(gci[2]) : NaN
    lin = _safe_getprop(m, :linearity, nothing)
    lin_stat = lin === nothing ? NaN : Float64(_safe_getprop(lin, :sup_lm, _safe_getprop(lin, :statistic, NaN)))
    lin_pval = lin === nothing ? NaN : Float64(_safe_getprop(lin, :pvalue_lm, _safe_getprop(lin, :pvalue, NaN)))
    extra = _RichTableView[
        _row_kv_view("thresholds", Pair{Symbol,Any}[
            :gamma => Float64(_safe_getprop(m, :gamma, NaN)),
            :ci_lower => ci_lo,
            :ci_upper => ci_hi,
            :ci_level => Float64(_safe_getprop(m, :gamma_ci_level, NaN)),
            :is_setar => Bool(_safe_getprop(m, :is_setar, false)),
            :delay => Int(_safe_getprop(m, :d, 0)),
            :trim => Float64(_safe_getprop(m, :trim, NaN)),
        ]),
        _row_kv_view("fit", Pair{Symbol,Any}[
            :ssr1 => Float64(_safe_getprop(m, :ssr1, NaN)),
            :ssr2 => Float64(_safe_getprop(m, :ssr2, NaN)),
            :ssr => Float64(_safe_getprop(m, :ssr, NaN)),
            :sigma2 => Float64(_safe_getprop(m, :sigma2, NaN)),
            :aic => Float64(_safe_getprop(m, :aic, NaN)),
            :bic => Float64(_safe_getprop(m, :bic, NaN)),
            :nobs => Int(_safe_getprop(m, :n, 0)),
            :n1 => Int(_safe_getprop(m, :n1, 0)),
            :n2 => Int(_safe_getprop(m, :n2, 0)),
            :k => Int(_safe_getprop(m, :k, 0)),
            :p => Int(_safe_getprop(m, :p, 0)),
            :d => Int(_safe_getprop(m, :d, 0)),
            :linearity_stat => lin_stat,
            :linearity_pvalue => lin_pval,
        ]),
    ]
    return _prepend_result_rich(m, conf_level, extra)
end

function _views_for_statespace_model(m::MEM.StateSpaceModel, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    n_st = Int(_safe_getprop(m, :n_state, 0))
    T_obs = Int(_safe_getprop(m, :T_obs, 0))
    extra = _RichTableView[_row_kv_view("fit", Pair{Symbol,Any}[
        :method => string(_safe_getprop(m, :method, :unknown)),
        :init_mode => string(_safe_getprop(m, :init_mode, :unknown)),
        :loglik => Float64(_safe_getprop(m, :loglik, NaN)),
        :n_obs => Int(_safe_getprop(m, :n_obs, 0)),
        :n_state => n_st,
        :T_obs => T_obs,
        :converged => Bool(_safe_getprop(m, :converged, false)),
    ])]
    for (vname, sym) in (("smoothed_state", :smoothed_state), ("filtered_state", :filtered_state))
        M = _safe_getprop(m, sym, nothing)
        if M isa AbstractMatrix && !isempty(M)
            nr, nc = size(M)
            by_row = (nc != n_st && nr == n_st && (T_obs == 0 || nc == T_obs))
            ns = by_row ? nr : nc
            nt = by_row ? nc : nr
            syms = vcat([:t], Symbol[Symbol("state_$(i)") for i in 1:ns])
            vecs = Any[collect(1:nt)]
            for i in 1:ns
                col = by_row ? Float64[Float64(M[i, t]) for t in 1:nt] : Float64[Float64(M[t, i]) for t in 1:nt]
                push!(vecs, col)
            end
            push!(extra, _make_view(vname, NamedTuple{Tuple(syms)}(Tuple(vecs))))
        end
    end
    return _prepend_result_rich(m, conf_level, extra)
end

function _views_for_gmm_or_smm(m, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    nm = Int(_safe_getprop(m, :n_moments, 0))
    np = Int(_safe_getprop(m, :n_params, 0))
    overid = Int(_safe_getprop(m, :j_df, max(nm - np, 0)))
    kvs = Pair{Symbol,Any}[
        :n_moments => nm,
        :n_params => np,
        :n_obs => Int(_safe_getprop(m, :n_obs, 0)),
        :j_stat => Float64(_safe_getprop(m, :J_stat, NaN)),
        :j_pvalue => Float64(_safe_getprop(m, :J_pvalue, NaN)),
        :overid_df => overid,
        :converged => Bool(_safe_getprop(m, :converged, false)),
        :iterations => Int(_safe_getprop(m, :iterations, 0)),
    ]
    hasproperty(m, :first_stage_F) && push!(kvs, :first_stage_f => Float64(_safe_getprop(m, :first_stage_F, NaN)))
    hasproperty(m, :sim_ratio) && push!(kvs, :sim_ratio => Int(_safe_getprop(m, :sim_ratio, 0)))
    return _prepend_result_rich(m, conf_level, _RichTableView[_row_kv_view("fit", kvs)])
end

function _views_for_rdd_result(r::MEM.RDDResult, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    nl = Int(_safe_getprop(r, :n_left, 0))
    nr = Int(_safe_getprop(r, :n_right, 0))
    kvs = Pair{Symbol,Any}[
        :design => string(_safe_getprop(r, :design, :sharp)),
        :kernel => string(_safe_getprop(r, :kernel, :triangular)),
        :cutoff => Float64(_safe_getprop(r, :cutoff, NaN)),
        :poly_order => Int(_safe_getprop(r, :p, 1)),
        :bandwidth_h => Float64(_safe_getprop(r, :h, NaN)),
        :bandwidth_b => Float64(_safe_getprop(r, :b, NaN)),
        :n_left => nl,
        :n_right => nr,
        :effective_n => nl + nr,
        :z_robust => Float64(_safe_getprop(r, :z_robust, NaN)),
        :pvalue_robust => Float64(_safe_getprop(r, :pvalue_robust, NaN)),
        :level => Float64(_safe_getprop(r, :level, NaN)),
        :first_stage => _safe_getprop(r, :first_stage, nothing) === nothing ? NaN : Float64(_safe_getprop(r, :first_stage, NaN)),
    ]
    hasproperty(r, :mccrary_pvalue) && push!(kvs, :mccrary_pvalue => Float64(_safe_getprop(r, :mccrary_pvalue, NaN)))
    return _prepend_result_rich(r, conf_level, _RichTableView[_row_kv_view("fit", kvs)])
end

function _views_for_vecm_model(m::MEM.VECMModel, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    extra = _RichTableView[]
    beta = _safe_getprop(m, :beta, nothing)
    alpha = _safe_getprop(m, :alpha, nothing)
    vnames = _safe_getprop(m, :varnames, nothing)
    if (beta isa AbstractMatrix && !isempty(beta)) || (alpha isa AbstractMatrix && !isempty(alpha))
        b_col = String[]
        v_col = String[]
        e_col = Int[]
        val_col = Float64[]
        for (lbl, M) in (("beta", beta), ("alpha", alpha))
            M isa AbstractMatrix && !isempty(M) || continue
            nv, rk = size(M)
            rl = _safe_str_labels(vnames, nv, "y")
            for j in 1:rk, i in 1:nv
                push!(b_col, lbl); push!(v_col, rl[i]); push!(e_col, j); push!(val_col, Float64(M[i, j]))
            end
        end
        push!(extra, _make_view("cointegration", (block = b_col, variable = v_col, ec_vector = e_col, value = val_col)))
    end
    Y = _safe_getprop(m, :Y, nothing)
    push!(extra, _row_kv_view("fit", Pair{Symbol,Any}[
        :p => Int(_safe_getprop(m, :p, 0)),
        :rank => Int(_safe_getprop(m, :rank, 0)),
        :deterministic => string(_safe_getprop(m, :deterministic, :unknown)),
        :method => string(_safe_getprop(m, :method, :unknown)),
        :loglik => Float64(_safe_getprop(m, :loglik, NaN)),
        :aic => Float64(_safe_getprop(m, :aic, NaN)),
        :bic => Float64(_safe_getprop(m, :bic, NaN)),
        :hqic => Float64(_safe_getprop(m, :hqic, NaN)),
        :nobs => Y isa AbstractMatrix ? size(Y, 1) : 0,
    ]))
    return _prepend_result_rich(m, conf_level, extra)
end

function _views_for_johansen_result(r::MEM.JohansenResult, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    extra = _RichTableView[]
    for (vname, sym) in (("eigenvectors", :eigenvectors), ("weights", :adjustment))
        M = _safe_getprop(r, sym, nothing)
        if M isa AbstractMatrix && !isempty(M)
            nv, nc = size(M)
            syms = vcat([:variable], Symbol[Symbol("cv_$(j)") for j in 1:nc])
            vecs = Any[String["y_$(i)" for i in 1:nv]]
            for j in 1:nc
                push!(vecs, Float64[Float64(M[i, j]) for i in 1:nv])
            end
            push!(extra, _make_view(vname, NamedTuple{Tuple(syms)}(Tuple(vecs))))
        end
    end
    evals = _safe_getprop(r, :eigenvalues, nothing)
    if evals isa AbstractVector && !isempty(evals)
        push!(extra, _make_view("eigenvalues", (rank = collect(1:length(evals)), eigenvalue = Float64[Float64(x) for x in evals])))
    end
    push!(extra, _row_kv_view("fit", Pair{Symbol,Any}[
        :rank => Int(_safe_getprop(r, :rank, 0)),
        :deterministic => string(_safe_getprop(r, :deterministic, :unknown)),
        :lags => Int(_safe_getprop(r, :lags, 0)),
        :nobs => Int(_safe_getprop(r, :nobs, 0)),
    ]))
    return _prepend_result_rich(r, conf_level, extra)
end

function _views_for_bai_perron(r::MEM.BaiPerronResult, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    extra = _RichTableView[]
    bd = _safe_getprop(r, :break_dates, Int[])
    bci = _safe_getprop(r, :break_cis, Tuple{Int,Int}[])
    dts = _safe_getprop(r, :dates, nothing)
    if bd isa AbstractVector && !isempty(bd)
        nb = length(bd)
        labels = String[(dts isa AbstractVector && 1 <= Int(bd[i]) <= length(dts)) ? string(dts[Int(bd[i])]) : string(bd[i]) for i in 1:nb]
        lo = Int[(bci isa AbstractVector && i <= length(bci)) ? Int(bci[i][1]) : 0 for i in 1:nb]
        hi = Int[(bci isa AbstractVector && i <= length(bci)) ? Int(bci[i][2]) : 0 for i in 1:nb]
        push!(extra, _make_view("segments", (break_index = collect(1:nb), break_pos = Int[Int(x) for x in bd], break_date = labels, ci_lower = lo, ci_upper = hi)))
    end
    rc = _safe_getprop(r, :regime_coefs, nothing)
    rs = _safe_getprop(r, :regime_ses, nothing)
    if rc isa AbstractVector && !isempty(rc)
        reg_c = Int[]; idx_c = Int[]; est_c = Float64[]; se_c = Float64[]
        for (ri, v) in enumerate(rc)
            v isa AbstractVector || continue
            sv = (rs isa AbstractVector && ri <= length(rs) && rs[ri] isa AbstractVector) ? rs[ri] : nothing
            for j in eachindex(v)
                push!(reg_c, ri); push!(idx_c, j); push!(est_c, Float64(v[j]))
                push!(se_c, (sv !== nothing && j <= length(sv)) ? Float64(sv[j]) : NaN)
            end
        end
        isempty(reg_c) || push!(extra, _make_view("regime_coefs", (regime = reg_c, term_index = idx_c, estimate = est_c, std_error = se_c)))
    end
    push!(extra, _row_kv_view("fit", Pair{Symbol,Any}[
        :n_breaks => Int(_safe_getprop(r, :n_breaks, 0)),
        :trimming => Float64(_safe_getprop(r, :trimming, NaN)),
        :nobs => Int(_safe_getprop(r, :nobs, 0)),
        :conf_level => Float64(_safe_getprop(r, :conf_level, NaN)),
    ]))
    return _prepend_result_rich(r, conf_level, extra)
end

function _views_for_factor_model(m, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    src = hasproperty(m, :factor_model) ? m.factor_model : m
    extra = _RichTableView[]
    ev = _safe_getprop(src, :eigenvalues, nothing)
    ex = _safe_getprop(src, :explained_variance, nothing)
    cv = _safe_getprop(src, :cumulative_variance, nothing)
    nf = maximum((ev isa AbstractVector ? length(ev) : 0, ex isa AbstractVector ? length(ex) : 0, cv isa AbstractVector ? length(cv) : 0))
    if nf > 0
        push!(extra, _make_view("variance_explained", (
            factor = collect(1:nf),
            eigenvalue = _float_col(ev, nf),
            explained_variance = _float_col(ex, nf),
            cumulative_variance = _float_col(cv, nf),
        )))
    end
    kvs = Pair{Symbol,Any}[
        :n_factors => Int(_safe_getprop(m, :r, _safe_getprop(m, :n_factors, 0))),
        :standardized => Bool(_safe_getprop(src, :standardized, false)),
    ]
    for sym in (:p, :n_key, :method, :converged, :iterations, :loglik, :aic, :bic)
        hasproperty(m, sym) && push!(kvs, sym => _safe_getprop(m, sym, nothing))
    end
    push!(extra, _row_kv_view("fit", kvs))
    return _prepend_result_rich(m, conf_level, extra)
end

function _views_for_vol_model(m, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    kvs = Pair{Symbol,Any}[]
    for (out_k, sym) in ((:model, :kind), (:correction, :correction), (:bekk_kind, :bekk_kind),
                        (:dist, :dist), (:leverage, :leverage), (:n_samples, :n_samples),
                        (:loglik, :loglik), (:aic, :aic), (:bic, :bic), (:nobs, :n),
                        (:converged, :converged), (:iterations, :iterations))
        hasproperty(m, sym) && push!(kvs, out_k => _safe_getprop(m, sym, nothing))
    end
    extra = isempty(kvs) ? _RichTableView[] : _RichTableView[_row_kv_view("fit", kvs)]
    return _prepend_result_rich(m, conf_level, extra)
end

function _views_for_irf_band(obj, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    ct = _sanitize_namedtuple_columns(Tables.columntable(obj))
    bt = nothing
    cl = nothing
    if obj isa MEM.ImpulseResponse
        ci_t = _safe_getprop(obj, :ci_type, :none)
        bt = ci_t === :none ? "none" : String(ci_t)
        cl = ci_t === :none ? nothing : Float64(_safe_getprop(obj, :_conf_level, NaN))
    elseif obj isa MEM.LPImpulseResponse
        bt = "pointwise"
        cl = Float64(_safe_getprop(obj, :conf_level, NaN))
    elseif obj isa MEM.BayesianImpulseResponse
        ql = _safe_getprop(obj, :quantile_levels, Float64[])
        if ql isa AbstractVector && length(ql) >= 2
            bt = "credible"
            spread = round(Float64(maximum(ql) - minimum(ql)); digits = 6)
            cl = (isfinite(spread) && 0.0 < spread < 1.0) ? spread : nothing
        else
            bt = "none"
        end
    elseif obj isa MEM.QuantileImpulseResponse
        ci_t = _safe_getprop(obj, :ci_type, :none)
        bt = ci_t === :none ? "none" : String(ci_t)
        cl = ci_t === :none ? nothing : Float64(_safe_getprop(obj, :conf_level, NaN))
    end
    return _RichTableView[_make_view("result", ct; conf_level = cl, band_type = bt)]
end

function _views_for_enriched_table(obj, conf_level::Union{Nothing,Real})::Union{Nothing,Vector{_RichTableView}}
    if obj isa MEM.DIDResult
        return _views_for_did_result(obj, conf_level)
    elseif obj isa MEM.LPDiDResult
        return _views_for_lp_did(obj, conf_level)
    elseif obj isa MEM.EventStudyLP
        return _views_for_event_study_lp(obj, conf_level)
    elseif obj isa Union{MEM.RegModel,MEM.PanelRegModel,MEM.ARDLModel}
        ct = reconcile_table_confint(obj, Tables.columntable(obj), conf_level)
        ct = _enrich_omitted_and_se_guard(obj, ct)
        eff_cl = _table_has_ci(ct) ? effective_coef_conf_level(obj, conf_level) : nothing
        return _RichTableView[_make_view("result", _sanitize_namedtuple_columns(ct); conf_level = eff_cl)]
    elseif obj isa MEM.MSModel
        return _views_for_ms_model(obj, conf_level)
    elseif obj isa MEM.STARModel
        return _views_for_star_model(obj, conf_level)
    elseif obj isa MEM.ThresholdModel
        return _views_for_threshold_model(obj, conf_level)
    elseif obj isa MEM.StateSpaceModel
        return _views_for_statespace_model(obj, conf_level)
    elseif obj isa MEM.GMMModel || obj isa MEM.SMMModel
        return _views_for_gmm_or_smm(obj, conf_level)
    elseif obj isa MEM.RDDResult
        return _views_for_rdd_result(obj, conf_level)
    elseif obj isa MEM.VECMModel
        return _views_for_vecm_model(obj, conf_level)
    elseif obj isa MEM.JohansenResult
        return _views_for_johansen_result(obj, conf_level)
    elseif obj isa MEM.BaiPerronResult
        return _views_for_bai_perron(obj, conf_level)
    elseif obj isa MEM.HonestDiDResult
        rest = string(_safe_getprop(obj, :restriction, :rm))
        fit_v = _row_kv_view("fit", Pair{Symbol,Any}[
            :restriction => rest,
            :method => string(_safe_getprop(obj, :method, :unknown)),
            :Mbar => Float64(_safe_getprop(obj, :Mbar, NaN)),
            :M => Float64(_safe_getprop(obj, :M, NaN)),
            :breakdown_value => Float64(_safe_getprop(obj, :breakdown_value, NaN)),
            :conf_level => Float64(_safe_getprop(obj, :conf_level, NaN)),
        ])
        ct = _sanitize_namedtuple_columns(Tables.columntable(obj))
        return _RichTableView[_make_view("result", ct; conf_level = Float64(obj.conf_level), band_type = "robust_" * rest), fit_v]
    elseif obj isa MEM.FactorModel || obj isa MEM.DynamicFactorModel || obj isa MEM.FAVARModel
        return _views_for_factor_model(obj, conf_level)
    elseif obj isa MEM.AbstractVolatilityModel || obj isa MEM.AbstractMGARCHModel
        return _views_for_vol_model(obj, conf_level)
    elseif obj isa MEM.ARDLBoundsTest
        fit_v = _row_kv_view("fit", Pair{Symbol,Any}[
            :fstat => Float64(_safe_getprop(obj, :fstat, NaN)),
            :tstat => Float64(_safe_getprop(obj, :tstat, NaN)),
            :k => Int(_safe_getprop(obj, :k, 0)),
            :case => Int(_safe_getprop(obj, :case, 0)),
            :cv_source => string(_safe_getprop(obj, :cv_source, :unknown)),
            :level => Float64(_safe_getprop(obj, :level, NaN)),
            :f_decision => string(_safe_getprop(obj, :f_decision, :unknown)),
            :t_decision => string(_safe_getprop(obj, :t_decision, :unknown)),
            :nobs => Int(_safe_getprop(obj, :n, 0)),
        ])
        return _prepend_result_rich(obj, conf_level, _RichTableView[fit_v])
    elseif obj isa Union{MEM.ImpulseResponse,MEM.LPImpulseResponse,MEM.BayesianImpulseResponse,MEM.QuantileImpulseResponse}
        return _views_for_irf_band(obj, conf_level)
    end
    return nothing
end
