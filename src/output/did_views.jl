# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _DID_VIEW_OPTS_CAP = 64
const _DID_VIEW_OPTS = Base.Lockable(Vector{Tuple{WeakRef,NamedTuple}}(), ReentrantLock())
const _CS_NO_SE_NOTE = "Point estimate only; DR influence-function SEs require upstream MEM#1184 aggte()."

function register_did_view_opts!(res::MEM.DIDResult, opts::NamedTuple)::Nothing
    wr = WeakRef(res.att)
    lock(_DID_VIEW_OPTS) do entries
        filter!(e -> e[1].value !== nothing && e[1].value !== res.att, entries)
        while length(entries) >= _DID_VIEW_OPTS_CAP
            popfirst!(entries)
        end
        push!(entries, (wr, opts))
    end
    return nothing
end

function _lookup_did_view_opts(res::MEM.DIDResult)::Union{Nothing,NamedTuple}
    return lock(_DID_VIEW_OPTS) do entries
        filter!(e -> e[1].value !== nothing, entries)
        for (wr, opts) in entries
            wr.value === res.att && return opts
        end
        return nothing
    end
end

_did_norm_z(conf_level::Float64)::Float64 = Float64(MEM._conf_z(conf_level))

function _did_norm_twosided_pval(z::Float64)::Float64
    isfinite(z) || return NaN
    return 2.0 * Float64(MEM.ccdf(MEM.Normal(), abs(z)))
end

function _did_extract_timing(pd::MEM.PanelData, treat_col::Int)::Dict{Int,Int}
    gmap = Dict{Int,Vector{Int}}()
    for i in eachindex(pd.group_id)
        push!(get!(gmap, pd.group_id[i], Int[]), i)
    end
    timing = Dict{Int,Int}()
    for g in 1:pd.n_groups
        idx = get(gmap, g, nothing)
        if pd.cohort_id !== nothing && idx !== nothing && !isempty(idx)
            timing[g] = Int(pd.cohort_id[idx[1]])
            continue
        end
        t_val = 0
        if idx !== nothing
            for i in idx
                v = pd.data[i, treat_col]
                if isfinite(v) && v > 0
                    t_val = round(Int, v)
                    break
                end
            end
        end
        timing[g] = t_val
    end
    return timing
end

function _compute_cs_cell_ng(
    pd::MEM.PanelData,
    treat_var::String,
    cohorts::Vector{Int},
    all_times::Vector{Int};
    covariates::AbstractVector{<:AbstractString} = String[],
    base_period::Symbol = :varying,
)::Dict{Tuple{Int,Int},Int}
    treat_col = findfirst(==(treat_var), pd.varnames)
    cell_ng = Dict{Tuple{Int,Int},Int}()
    treat_col === nothing && return cell_ng
    cov_cols = Int[]
    for c in covariates
        ci = findfirst(==(String(c)), pd.varnames)
        ci !== nothing && push!(cov_cols, ci)
    end

    timing = _did_extract_timing(pd, treat_col)
    n_times = length(all_times)
    tpos = Dict{Int,Int}(tv => k for (k, tv) in enumerate(all_times))
    present = falses(pd.n_groups, n_times)
    cov_ok = isempty(cov_cols) ? nothing : trues(pd.n_groups, n_times)
    for i in 1:pd.T_obs
        g = pd.group_id[i]
        kt = get(tpos, pd.time_id[i], nothing)
        kt === nothing && continue
        present[g, kt] = true
        if cov_ok !== nothing
            ok = true
            for cc in cov_cols
                if !isfinite(pd.data[i, cc])
                    ok = false
                    break
                end
            end
            cov_ok[g, kt] = ok
        end
    end

    for (ci, g_time) in enumerate(cohorts)
        cohort_units = Int[g for (g, t) in timing if t == g_time]
        pre_pos = findlast(<(g_time), all_times)
        pre_pos === nothing && continue
        universal_base = all_times[pre_pos]
        for (ti, t) in enumerate(all_times)
            if base_period === :varying && t < g_time
                ti <= 1 && continue
                base_t = all_times[ti - 1]
            else
                base_t = universal_base
            end
            kt = tpos[t]
            kb = tpos[base_t]
            cnt = 0
            for u in cohort_units
                if present[u, kt] && present[u, kb] && (cov_ok === nothing || cov_ok[u, kb])
                    cnt += 1
                end
            end
            cnt > 0 && (cell_ng[(ci, ti)] = cnt)
        end
    end
    return cell_ng
end

function compute_cs_aggregates(
    pd::MEM.PanelData,
    treat_var::String,
    r::MEM.DIDResult,
    all_times::Vector{Int},
    agg::Symbol;
    covariates::AbstractVector{<:AbstractString} = String[],
    base_period::Symbol = :varying,
)::Tuple{Dict{Tuple{Int,Int},Int},Vector{_RichTableView}}
    M = r.group_time_att
    cohorts = r.cohorts
    if !(M isa AbstractMatrix && cohorts isa AbstractVector && !isempty(M) && length(cohorts) == size(M, 1) && length(all_times) == size(M, 2))
        return (Dict{Tuple{Int,Int},Int}(), _RichTableView[])
    end
    cell_ng = _compute_cs_cell_ng(pd, treat_var, Int.(cohorts), all_times; covariates = covariates, base_period = base_period)
    nc, nt = size(M)
    want_simple = agg in (:simple, :all)
    want_group = agg in (:group, :all)
    want_cal = agg in (:calendar, :all)

    views = _RichTableView[]
    if want_simple
        w_sum = 0.0
        est_sum = 0.0
        n_cells = 0
        for ci in 1:nc, ti in 1:nt
            all_times[ti] >= cohorts[ci] || continue
            v = Float64(M[ci, ti])
            isfinite(v) || continue
            ng = get(cell_ng, (ci, ti), 0)
            ng > 0 || continue
            w_sum += ng
            est_sum += ng * v
            n_cells += 1
        end
        est = w_sum > 0.0 ? (est_sum / w_sum) : NaN
        push!(views, _make_view("simple", (
            estimate = Float64[est],
            std_error = Float64[NaN],
            stat = Float64[NaN],
            p_value = Float64[NaN],
            ci_lower = Float64[NaN],
            ci_upper = Float64[NaN],
            n_cohort = Int[round(Int, w_sum)],
            n_cells = Int[n_cells],
            note = String[_CS_NO_SE_NOTE],
        )))
    end
    if want_group
        g_col = Int[]; est_c = Float64[]; ng_c = Int[]; nc_c = Int[]
        for ci in 1:nc
            w_sum = 0.0; est_sum = 0.0; n_cells = 0
            for ti in 1:nt
                all_times[ti] >= cohorts[ci] || continue
                v = Float64(M[ci, ti])
                isfinite(v) || continue
                ng = get(cell_ng, (ci, ti), 0)
                ng > 0 || continue
                w_sum += ng; est_sum += ng * v; n_cells += 1
            end
            if n_cells > 0
                push!(g_col, Int(cohorts[ci]))
                push!(est_c, est_sum / w_sum)
                push!(ng_c, round(Int, w_sum))
                push!(nc_c, n_cells)
            end
        end
        k = length(g_col)
        k > 0 && push!(views, _make_view("group", (
            cohort = g_col,
            estimate = est_c,
            std_error = fill(NaN, k),
            stat = fill(NaN, k),
            p_value = fill(NaN, k),
            ci_lower = fill(NaN, k),
            ci_upper = fill(NaN, k),
            n_cohort = ng_c,
            n_cells = nc_c,
            note = fill(_CS_NO_SE_NOTE, k),
        )))
    end
    if want_cal
        t_col = Int[]; est_c = Float64[]; ng_c = Int[]; nc_c = Int[]
        for ti in 1:nt
            w_sum = 0.0; est_sum = 0.0; n_cells = 0
            for ci in 1:nc
                all_times[ti] >= cohorts[ci] || continue
                v = Float64(M[ci, ti])
                isfinite(v) || continue
                ng = get(cell_ng, (ci, ti), 0)
                ng > 0 || continue
                w_sum += ng; est_sum += ng * v; n_cells += 1
            end
            if n_cells > 0
                push!(t_col, Int(all_times[ti]))
                push!(est_c, est_sum / w_sum)
                push!(ng_c, round(Int, w_sum))
                push!(nc_c, n_cells)
            end
        end
        k = length(t_col)
        k > 0 && push!(views, _make_view("calendar", (
            calendar_time = t_col,
            estimate = est_c,
            std_error = fill(NaN, k),
            stat = fill(NaN, k),
            p_value = fill(NaN, k),
            ci_lower = fill(NaN, k),
            ci_upper = fill(NaN, k),
            n_cohort = ng_c,
            n_cells = nc_c,
            note = fill(_CS_NO_SE_NOTE, k),
        )))
    end
    return (cell_ng, views)
end

function _views_for_did_result(r::MEM.DIDResult, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    ct = reconcile_table_confint(r, Tables.columntable(r), conf_level)
    eff_lv = conf_level !== nothing ? _validate_cli_conf_level(conf_level) : Float64(r.conf_level)
    z_pw = _did_norm_z(eff_lv)

    et = r.event_times
    ref_mask = Bool[et[i] == r.reference_period for i in eachindex(et)]
    ct = _enrich_omitted_and_se_guard(r, ct; skip_zero_se_mask = ref_mask)

    opts = _lookup_did_view_opts(r)
    cband = opts === nothing ? true : Bool(get(opts, :cband, true))

    est = _float_vec_with_nan(ct.estimate)
    se = _float_vec_with_nan(ct.std_error)
    lo = _float_vec_with_nan(ct.ci_lower)
    hi = _float_vec_with_nan(ct.ci_upper)
    om = hasproperty(ct, :omitted) ? Bool[Bool(x) for x in ct.omitted] : falses(length(est))

    crit_val = z_pw
    band_type = "pointwise"
    if !cband && r.method === :callaway_santanna
        lo = Float64[(om[i] || !isfinite(est[i]) || !isfinite(se[i])) ? NaN : (est[i] - z_pw * se[i]) for i in eachindex(est)]
        hi = Float64[(om[i] || !isfinite(est[i]) || !isfinite(se[i])) ? NaN : (est[i] + z_pw * se[i]) for i in eachindex(est)]
        ct = _replace_ci_columns(ct, lo, hi)
        crit_val = z_pw
        band_type = "pointwise"
    else
        ratios = Float64[]
        for i in eachindex(est)
            om[i] && continue
            (i <= length(ref_mask) && ref_mask[i]) && continue
            if isfinite(est[i]) && isfinite(se[i]) && se[i] > 0.0 && isfinite(lo[i]) && isfinite(hi[i])
                push!(ratios, (hi[i] - lo[i]) / (2.0 * se[i]))
            end
        end
        if !isempty(ratios)
            crit_val = Float64(median(ratios))
        end
        band_type = (r.method === :callaway_santanna && abs(crit_val - z_pw) > 1e-3) ? "uniform" : "pointwise"
    end

    views = _RichTableView[_make_view(
        "result",
        _sanitize_namedtuple_columns(ct);
        conf_level = eff_lv,
        band_type = band_type,
        crit_value = crit_val,
    )]

    ov_att = Float64(r.overall_att)
    ov_se = Float64(r.overall_se)
    ov_stat = (isfinite(ov_att) && isfinite(ov_se) && ov_se > 0.0) ? (ov_att / ov_se) : NaN
    ov_p = _did_norm_twosided_pval(ov_stat)
    ov_lo = (isfinite(ov_att) && isfinite(ov_se)) ? (ov_att - z_pw * ov_se) : NaN
    ov_hi = (isfinite(ov_att) && isfinite(ov_se)) ? (ov_att + z_pw * ov_se) : NaN
    push!(views, _make_view("overall", (
        overall_att = Float64[ov_att],
        overall_se = Float64[ov_se],
        stat = Float64[ov_stat],
        p_value = Float64[ov_p],
        ci_lower = Float64[ov_lo],
        ci_upper = Float64[ov_hi],
        n_obs = Int[r.n_obs],
        n_groups = Int[r.n_groups],
        n_treated = Int[r.n_treated],
        n_control = Int[r.n_control],
        method = String[String(r.method)],
        base_period = String[String(r.base_period)],
        control_group = String[String(r.control_group)],
        cluster = String[String(r.cluster)],
        reference_period = Int[r.reference_period],
    ); conf_level = eff_lv, band_type = "pointwise", crit_value = z_pw))

    gt = r.group_time_att
    if gt isa AbstractMatrix && !isempty(gt)
        nc, nt = size(gt)
        coh = (r.cohorts isa AbstractVector && length(r.cohorts) == nc) ? Int[Int(c) for c in r.cohorts] : collect(1:nc)
        is_cal = r.method in (:callaway_santanna, :bjs)
        axis_sym = is_cal ? :calendar_time : :event_time
        t_vals = if is_cal
            (opts !== nothing && haskey(opts, :all_times) && opts.all_times isa AbstractVector && length(opts.all_times) == nt) ?
                Int[Int(x) for x in opts.all_times] : collect(1:nt)
        else
            length(r.event_times) == nt ? Int[Int(x) for x in r.event_times] : collect(1:nt)
        end
        c_ng = (opts !== nothing && haskey(opts, :cell_ng)) ? opts.cell_ng : nothing
        coh_out = Int[]; ax_out = Int[]; att_out = Float64[]; ng_out = Int[]
        for ci in 1:nc, ti in 1:nt
            push!(coh_out, coh[ci])
            push!(ax_out, t_vals[ti])
            push!(att_out, Float64(gt[ci, ti]))
            c_ng !== nothing && push!(ng_out, get(c_ng, (ci, ti), 0))
        end
        gt_cols = c_ng !== nothing ?
            NamedTuple{(:cohort, axis_sym, :att, :n_cohort)}((coh_out, ax_out, att_out, ng_out)) :
            NamedTuple{(:cohort, axis_sym, :att)}((coh_out, ax_out, att_out))
        push!(views, _make_view("group_time_att", gt_cols))
    end

    if opts !== nothing && haskey(opts, :aggregates)
        for av in opts.aggregates
            push!(views, av)
        end
    end
    return views
end

function _views_for_lp_did(r::MEM.LPDiDResult, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    eff_lv = conf_level !== nothing ? _validate_cli_conf_level(conf_level) : Float64(r.conf_level)
    z_pw = _did_norm_z(eff_lv)
    extra = _RichTableView[]
    p_labels = String[]; coef_c = Float64[]; se_c = Float64[]; lo_c = Float64[]; hi_c = Float64[]; n_c = Int[]
    for (lbl, nt) in (("post", _safe_getprop(r, :pooled_post, nothing)), ("pre", _safe_getprop(r, :pooled_pre, nothing)))
        nt === nothing && continue
        push!(p_labels, lbl)
        push!(coef_c, Float64(nt.coef)); push!(se_c, Float64(nt.se))
        push!(lo_c, Float64(nt.ci_lower)); push!(hi_c, Float64(nt.ci_upper))
        push!(n_c, Int(nt.nobs))
    end
    !isempty(p_labels) && push!(extra, _make_view("pooled", (
        window = p_labels, estimate = coef_c, std_error = se_c,
        ci_lower = lo_c, ci_upper = hi_c, nobs = n_c,
    ); conf_level = eff_lv, band_type = "pointwise", crit_value = z_pw))
    push!(extra, _row_kv_view("fit", Pair{Symbol,Any}[
        :specification => string(_safe_getprop(r, :specification, :unknown)),
        :reweight => Bool(_safe_getprop(r, :reweight, false)),
        :nocomp => Bool(_safe_getprop(r, :nocomp, false)),
        :T_obs => Int(_safe_getprop(r, :T_obs, 0)),
        :n_groups => Int(_safe_getprop(r, :n_groups, 0)),
        :cluster => string(_safe_getprop(r, :cluster, :unit)),
        :reference_period => Int(_safe_getprop(r, :reference_period, -1)),
    ]))
    return _prepend_result_rich(r, conf_level, extra; band_type = "pointwise", crit_value = z_pw)
end

function _views_for_event_study_lp(r::MEM.EventStudyLP, conf_level::Union{Nothing,Real})::Vector{_RichTableView}
    eff_lv = conf_level !== nothing ? _validate_cli_conf_level(conf_level) : Float64(r.conf_level)
    z_pw = _did_norm_z(eff_lv)
    fit_v = _row_kv_view("fit", Pair{Symbol,Any}[
        :n_obs => Int(_safe_getprop(r, :n_obs, 0)),
        :n_groups => Int(_safe_getprop(r, :n_groups, 0)),
        :lags => Int(_safe_getprop(r, :lags, 0)),
        :leads => Int(_safe_getprop(r, :leads, 0)),
        :horizon => Int(_safe_getprop(r, :horizon, 0)),
        :clean_controls => Bool(_safe_getprop(r, :clean_controls, false)),
        :cluster => string(_safe_getprop(r, :cluster, :unit)),
        :reference_period => Int(_safe_getprop(r, :reference_period, -1)),
    ])
    return _prepend_result_rich(r, conf_level, _RichTableView[fit_v]; band_type = "pointwise", crit_value = z_pw)
end
