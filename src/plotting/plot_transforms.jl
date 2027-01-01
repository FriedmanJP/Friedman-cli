# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Pre-render plot transforms, view overrides, DiD horizon filtering, CI title annotations, and relabeling.

const _RELABELABLE_PLOT_TYPES = Union{
    MEM.ImpulseResponse,
    MEM.BayesianImpulseResponse,
    MEM.LPImpulseResponse,
    MEM.FEVD,
    MEM.BayesianFEVD,
    MEM.HistoricalDecomposition,
    MEM.BayesianHistoricalDecomposition,
}

function _pt_unwrap_type(t)
    cur = t
    for _ in 1:8
        cur isa UnionAll ? (cur = cur.body) : break
    end
    return cur
end

function _matches_mem_type(t, base)::Bool
    tu = _pt_unwrap_type(t)
    bu = _pt_unwrap_type(base)
    (tu isa DataType && bu isa DataType && tu.name === bu.name) && return true
    return try t <: base catch; false end
end

"""
    _plot_view_override(T::Type) -> Union{Nothing,Tuple{Symbol,Vector{Symbol}}}

Return explicit `(default_view, sorted_views)` overrides for upstream wrappers
whose `plot_result` methods construct an intermediate `NowcastResult` (where
`:contributions` is specific to `NowcastDFM`).
"""
function _plot_view_override(@nospecialize(T::Type))::Union{Nothing,Tuple{Symbol,Vector{Symbol}}}
    _matches_mem_type(T, MEM.NowcastDFM) && return (:overview, Symbol[:contributions, :heatmap, :overview])
    (_matches_mem_type(T, MEM.NowcastBVAR) || _matches_mem_type(T, MEM.NowcastBridge)) &&
        return (:overview, Symbol[:heatmap, :overview])
    return nothing
end

_supports_var_labels_override(@nospecialize(T::Type))::Bool =
    try _pt_unwrap_type(T) <: _RELABELABLE_PLOT_TYPES catch; false end

function _parse_var_labels_spec(v)::Union{Nothing,Vector{String},Dict{String,String}}
    v === nothing && return nothing
    if v isa AbstractDict
        out = Dict{String,String}()
        for (k, val) in pairs(v)
            if !(val isa AbstractString || val isa Symbol || (val isa Real && !(val isa Bool)))
                throw(FrdcError(
                    "usage/invalid-type",
                    "Plot option 'var_labels' map values must be strings.";
                    exit_code = 2, retryable = true, field = "var_labels",
                    expected = "object mapping old variable names to string labels",
                    got = human_json_type(val),
                ))
            end
            out[string(k)] = string(val)
        end
        return out
    elseif v isa AbstractVector || v isa Tuple
        out = String[]
        for el in v
            if !(el isa AbstractString || el isa Symbol)
                throw(FrdcError(
                    "usage/invalid-type",
                    "Plot option 'var_labels' list entries must be strings.";
                    exit_code = 2, retryable = true, field = "var_labels",
                    expected = "array of strings",
                    got = human_json_type(el),
                ))
            end
            push!(out, string(el))
        end
        return out
    elseif v isa AbstractString
        s = strip(String(v))
        isempty(s) && return String[]
        if startswith(s, "{") || startswith(s, "[")
            parsed = try
                JSON3.read(s)
            catch
                throw(FrdcError(
                    "usage/invalid-json",
                    "Plot option 'var_labels' contains invalid JSON.";
                    exit_code = 2, retryable = true, field = "var_labels",
                    expected = "CSV string, JSON array of strings, or JSON rename map object",
                    got = s,
                ))
            end
            return _parse_var_labels_spec(parsed)
        end
        return String[strip(String(p)) for p in split(s, ",") if !isempty(strip(p))]
    end
    throw(FrdcError(
        "usage/invalid-type",
        "Plot option 'var_labels' must be a comma-separated string, JSON array of strings, or JSON rename map object.";
        exit_code = 2, retryable = true, field = "var_labels",
        expected = "comma-separated string, JSON array of strings, or {\"old\":\"new\"} object",
        got = human_json_type(v),
    ))
end

function _apply_label_spec(
    orig::Vector{String},
    spec,
    tname::String,
    role::String,
)::Vector{String}
    if spec isa AbstractDict
        return String[get(spec, nm, nm) for nm in orig]
    end
    if length(spec) != length(orig)
        throw(FrdcError(
            "usage/invalid-length",
            "Plot option 'var_labels' has length $(length(spec)); expected $(length(orig)) $(role) for $(tname).";
            exit_code = 2, retryable = true, field = "var_labels",
            expected = "$(length(orig)) labels", got = "$(length(spec)) labels",
            schema_ref = schema_uri("plot"),
        ))
    end
    return String[String(x) for x in spec]
end

function _build_name_map(old_names::Vector{String}, new_names::Vector{String})::Dict{String,String}
    mp = Dict{String,String}()
    for i in eachindex(old_names)
        mp[old_names[i]] = new_names[i]
    end
    return mp
end

function _relabel_var_shock_pair(
    vars::Vector{String},
    shocks::Vector{String},
    spec,
    tname::String,
)::Tuple{Vector{String},Vector{String},Dict{String,String},Dict{String,String}}
    new_vars = _apply_label_spec(vars, spec, tname, "variables")
    new_shocks = if spec isa AbstractDict
        String[get(spec, nm, nm) for nm in shocks]
    elseif shocks == vars
        copy(new_vars)
    else
        copy(shocks)
    end
    return (new_vars, new_shocks, _build_name_map(vars, new_vars), _build_name_map(shocks, new_shocks))
end

function _relabel_plot_object(obj::MEM.ImpulseResponse{T}, spec) where {T}
    nv, ns, vm, sm = _relabel_var_shock_pair(obj.variables, obj.shocks, spec, "ImpulseResponse")
    cp = MEM.ImpulseResponse{T}(
        obj.values, obj.ci_lower, obj.ci_upper, obj.horizon, nv, ns,
        obj.ci_type, obj._draws, obj._conf_level, obj.manifest,
    )
    return (cp, vm, sm)
end

function _relabel_plot_object(obj::MEM.BayesianImpulseResponse{T}, spec) where {T}
    nv, ns, vm, sm = _relabel_var_shock_pair(obj.variables, obj.shocks, spec, "BayesianImpulseResponse")
    cp = MEM.BayesianImpulseResponse{T}(
        obj.quantiles, obj.point_estimate, obj.horizon, nv, ns, obj.quantile_levels,
        obj._draws, obj.n_requested, obj.n_effective, obj.n_failed, obj._weights, obj._draw_indices,
    )
    return (cp, vm, sm)
end

function _relabel_plot_object(obj::MEM.LPImpulseResponse{T}, spec) where {T}
    new_resp = _apply_label_spec(obj.response_vars, spec, "LPImpulseResponse", "response variables")
    new_shock = spec isa AbstractDict ? get(spec, obj.shock_var, obj.shock_var) : obj.shock_var
    vm = _build_name_map(obj.response_vars, new_resp)
    sm = Dict{String,String}(obj.shock_var => new_shock)
    cp = MEM.LPImpulseResponse{T}(
        obj.values, obj.ci_lower, obj.ci_upper, obj.se, obj.horizon, new_resp, new_shock,
        obj.cov_type, obj.conf_level, obj._cross_cov,
    )
    return (cp, vm, sm)
end

function _relabel_plot_object(obj::MEM.FEVD{T}, spec) where {T}
    nv, ns, vm, sm = _relabel_var_shock_pair(obj.variables, obj.shocks, spec, "FEVD")
    return (MEM.FEVD{T}(obj.decomposition, obj.proportions, nv, ns, obj.n_effective), vm, sm)
end

function _relabel_plot_object(obj::MEM.BayesianFEVD{T}, spec) where {T}
    nv, ns, vm, sm = _relabel_var_shock_pair(obj.variables, obj.shocks, spec, "BayesianFEVD")
    cp = MEM.BayesianFEVD{T}(
        obj.quantiles, obj.point_estimate, obj.horizon, nv, ns, obj.quantile_levels,
        obj.n_requested, obj.n_effective, obj.n_failed,
    )
    return (cp, vm, sm)
end

function _relabel_plot_object(obj::MEM.HistoricalDecomposition{T}, spec) where {T}
    nv, ns, vm, sm = _relabel_var_shock_pair(obj.variables, obj.shock_names, spec, "HistoricalDecomposition")
    cp = MEM.HistoricalDecomposition{T}(
        obj.contributions, obj.initial_conditions, obj.actual, obj.shocks, obj.T_eff,
        nv, ns, obj.method, obj.n_effective, obj.dates,
    )
    return (cp, vm, sm)
end

function _relabel_plot_object(obj::MEM.BayesianHistoricalDecomposition{T}, spec) where {T}
    nv, ns, vm, sm = _relabel_var_shock_pair(obj.variables, obj.shock_names, spec, "BayesianHistoricalDecomposition")
    cp = MEM.BayesianHistoricalDecomposition{T}(
        obj.quantiles, obj.point_estimate, obj.initial_quantiles, obj.initial_point_estimate,
        obj.shocks_point_estimate, obj.actual, obj.T_eff, nv, ns, obj.quantile_levels,
        obj.method, obj.n_requested, obj.n_effective, obj.n_failed, obj.dates, obj.manifest,
    )
    return (cp, vm, sm)
end

_relabel_plot_object(obj, spec) = (obj, Dict{String,String}(), Dict{String,String}())

function _remap_plot_selector(sel, name_map::Dict{String,String})
    isempty(name_map) && return sel
    sel isa AbstractString && return get(name_map, strip(String(sel)), sel)
    return sel
end

function _remap_plot_vars(vs, name_map::Dict{String,String})
    (vs === nothing || isempty(name_map)) && return vs
    return String[get(name_map, string(x), string(x)) for x in vs]
end

"""
    _strip_unestimated_did_horizons(obj)

Drop unestimated `DIDResult` event horizons (marked in `did.omitted`, non-finite
`att`/`se`, or legacy zero-padded `iszero(se) && iszero(att)`, excluding the omitted
universal reference period) before rendering so empty cells do not appear as spurious
points with missing whiskers.
"""
function _strip_unestimated_did_horizons(did::MEM.DIDResult{T}) where {T}
    n = length(did.event_times)
    (n == 0 || length(did.att) != n || length(did.se) != n ||
     length(did.ci_lower) != n || length(did.ci_upper) != n) && return did
    has_omitted = hasproperty(did, :omitted) && length(did.omitted) == n
    keep = Bool[
        (did.event_times[i] == did.reference_period && did.base_period != :varying) ||
        !(
            (has_omitted && Bool(did.omitted[i])) ||
            (!isfinite(did.att[i]) && !isfinite(did.se[i])) ||
            (iszero(did.se[i]) && iszero(did.att[i]))
        )
        for i in 1:n
    ]
    (all(keep) || !any(keep)) && return did
    vcov_k = (did.att_vcov isa AbstractMatrix && size(did.att_vcov) == (n, n)) ?
        did.att_vcov[keep, keep] : did.att_vcov
    omit_k = length(did.omitted) == n ? did.omitted[keep] : did.omitted
    return MEM.DIDResult{T}(
        did.att[keep], did.se[keep], did.ci_lower[keep], did.ci_upper[keep],
        did.event_times[keep], did.reference_period, did.group_time_att, did.cohorts,
        did.overall_att, did.overall_se, did.n_obs, did.n_groups, did.n_treated,
        did.n_control, did.method, did.outcome_var, did.treatment_var,
        did.control_group, did.cluster, did.conf_level, vcov_k,
        did.base_period, omit_k, did.depvar, did.manifest,
    )
end

_strip_unestimated_did_horizons(obj) = obj

function _infer_ci_pct_label(obj)::Union{Nothing,String}
    if obj isa MEM.DIDResult
        lv = Float64(obj.conf_level)
        (isfinite(lv) && 0.0 < lv < 1.0) && return "$(round(Int, 100 * lv))% CI"
    elseif obj isa MEM.ImpulseResponse
        if obj.ci_type != :none && obj.ci_type != :identified_set
            lv = Float64(obj._conf_level)
            (isfinite(lv) && 0.0 < lv < 1.0) && return "$(round(Int, 100 * lv))% CI"
        end
    elseif obj isa MEM.StructuralLP
        return _infer_ci_pct_label(obj.irf)
    elseif obj isa MEM.LPImpulseResponse
        lv = Float64(obj.conf_level)
        (isfinite(lv) && 0.0 < lv < 1.0) && return "$(round(Int, 100 * lv))% CI"
    elseif obj isa Union{MEM.BayesianImpulseResponse,MEM.BayesianFEVD,MEM.BayesianHistoricalDecomposition}
        if hasproperty(obj, :quantile_levels)
            qs = obj.quantile_levels
            if qs isa AbstractVector && length(qs) >= 2
                lo = Float64(minimum(qs))
                hi = Float64(maximum(qs))
                if isfinite(lo) && isfinite(hi) && hi > lo && (hi - lo) < 1.0
                    return "$(round(Int, 100 * (hi - lo)))% CI"
                end
            end
        end
    elseif hasproperty(obj, :conf_level) && !(obj isa Union{MEM.FEVD,MEM.HistoricalDecomposition})
        lv = getproperty(obj, :conf_level)
        if lv isa Real && !(lv isa Bool)
            lf = Float64(lv)
            (isfinite(lf) && 0.0 < lf < 1.0) && return "$(round(Int, 100 * lf))% CI"
        end
    end
    return nothing
end

function _format_title_with_ci(old_t::String, ci_label::String)::String
    endswith(old_t, " CI)") && return old_t[1:(end - 4)] * ", $(ci_label))"
    if occursin('(', old_t) && endswith(old_t, ")")
        return old_t[1:(end - 1)] * ", $(ci_label))"
    end
    return old_t * " ($(ci_label))"
end

function _apply_default_title_transforms(obj, plot_out, explicit_title::Bool)
    spec = hasproperty(plot_out, :spec) ? getproperty(plot_out, :spec) : nothing
    spec === nothing && return plot_out
    all(f -> hasproperty(spec, f), (:panels, :title, :subtitle, :ncols, :source, :note, :profile, :share_y)) || return plot_out
    (hasproperty(plot_out, :html) && hasproperty(plot_out, :fragment)) || return plot_out

    old_t = string(spec.title)
    new_t = old_t
    if !explicit_title && !isempty(old_t) && !occursin('%', old_t)
        ci_lbl = _infer_ci_pct_label(obj)
        ci_lbl !== nothing && (new_t = _format_title_with_ci(old_t, ci_lbl))
    end

    pairs_rep = Tuple{String,String}[]
    new_t != old_t && push!(pairs_rep, (old_t, new_t))

    orig_panels = spec.panels
    new_panels = similar(orig_panels)
    is_did = obj isa MEM.DIDResult && startswith(old_t, "DiD Event Study")
    for i in eachindex(orig_panels)
        pan = orig_panels[i]
        if is_did && all(f -> hasproperty(pan, f), (:id, :title, :js, :spec)) && string(pan.title) == "Event Study"
            new_pt = "ATT by Event Time"
            push!(pairs_rep, ("Event Study", new_pt))
            new_panels[i] = typeof(pan)(pan.id, new_pt, pan.js, pan.spec)
        else
            new_panels[i] = pan
        end
    end

    isempty(pairs_rep) && return plot_out
    new_html, new_frag = string(plot_out.html), string(plot_out.fragment)
    for (o, n) in pairs_rep
        if o == "Event Study"
            new_html = replace(new_html, r"(?<!DiD )Event Study" => n)
            new_frag = replace(new_frag, r"(?<!DiD )Event Study" => n)
        else
            new_html = _replace_prose_variants(new_html, o, n)
            new_frag = _replace_prose_variants(new_frag, o, n)
        end
    end
    new_fig = typeof(spec)(new_panels, new_t, spec.subtitle, spec.ncols, spec.source, spec.note, spec.profile, spec.share_y)
    return typeof(plot_out)(new_html, new_frag, new_fig)
end

function _validate_plot_alpha_conf_level(alpha, conf_level)::Nothing
    if alpha !== nothing && conf_level !== nothing
        throw(FrdcError(
            "usage/conflicting-options",
            "Cannot specify both '--alpha' and '--conf-level' on plot.";
            exit_code = 2, retryable = true, field = "alpha",
            fix_hint = "Use --alpha for significance-level test plots or --conf-level for CI-level plots, not both.",
            schema_ref = schema_uri("plot"),
        ))
    end
    if alpha !== nothing
        af = Float64(alpha)
        if !isfinite(af) || !(0.0 < af < 1.0)
            throw(FrdcError(
                "usage/out-of-range",
                "Plot option 'alpha' must lie strictly in (0, 1), got $(alpha).";
                exit_code = 2, retryable = true, field = "alpha",
                expected = "0 < alpha < 1", got = string(alpha),
                schema_ref = schema_uri("plot"),
            ))
        end
    end
    return nothing
end

function _prepare_plot_target_and_labels(obj, supported_kws::Vector{Symbol}, has_varargs::Bool, var_labels)
    label_spec = var_labels === nothing ? nothing : _parse_var_labels_spec(var_labels)
    plot_obj = _strip_unestimated_did_horizons(obj)
    var_name_map = Dict{String,String}()
    shock_name_map = Dict{String,String}()
    eff_var_labels = nothing
    meta_var_labels = nothing
    if label_spec !== nothing && _supports_var_labels_override(typeof(obj))
        plot_obj, var_name_map, shock_name_map = _relabel_plot_object(plot_obj, label_spec)
        meta_var_labels = label_spec
    elseif label_spec !== nothing
        if label_spec isa AbstractDict
            obj isa MEM.KalmanSmootherResult || throw(FrdcError(
                "usage/invalid-type",
                "Object map form for 'var_labels' is not supported by $(nameof(typeof(obj))).";
                exit_code = 2, retryable = true, field = "var_labels",
                expected = "ordered list of variable labels", got = "object",
                schema_ref = schema_uri("plot"),
            ))
            n_states = size(obj.smoothed_states, 1)
            eff_var_labels = String[get(label_spec, "state_$(i)", "state_$(i)") for i in 1:n_states]
        else
            eff_var_labels = label_spec
        end
        meta_var_labels = eff_var_labels
    elseif has_varargs || (:var_labels in supported_kws)
        eff_var_labels = _default_var_labels_for(obj)
        meta_var_labels = eff_var_labels
    end
    if obj isa MEM.KalmanSmootherResult && eff_var_labels !== nothing
        n_states = size(obj.smoothed_states, 1)
        if length(eff_var_labels) != n_states
            throw(FrdcError(
                "usage/invalid-length",
                "Plot option 'var_labels' has length $(length(eff_var_labels)); expected $(n_states) for KalmanSmootherResult.";
                exit_code = 2, retryable = true, field = "var_labels",
                expected = "$(n_states) labels", got = "$(length(eff_var_labels)) labels",
                schema_ref = schema_uri("plot"),
            ))
        end
    end
    return (plot_obj, eff_var_labels, meta_var_labels, var_name_map, shock_name_map)
end

function _register_var_labels_cap!(T::Type, cli_kws::Vector{String}, cli_flags::Vector{String})::Nothing
    _supports_var_labels_override(T) || return nothing
    if !("var_labels" in cli_kws)
        push!(cli_kws, "var_labels")
        sort!(cli_kws)
    end
    if !("--var-labels" in cli_flags)
        push!(cli_flags, "--var-labels")
        sort!(cli_flags)
    end
    return nothing
end
