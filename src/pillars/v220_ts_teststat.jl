# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _v220_format_ts_dates(ts::MEM.TimeSeriesData)::Union{Nothing,Vector{String}}
    if !isempty(ts.dates)
        out = Vector{String}(undef, length(ts.dates))
        freq = ts.frequency
        for (i, d) in enumerate(ts.dates)
            if d isa Dates.Date
                y = Dates.year(d)
                m = Dates.month(d)
                out[i] = if freq == MEM.Quarterly
                    "$(y)Q$(cld(m, 3))"
                elseif freq == MEM.SemiAnnual
                    "$(y)H$(cld(m, 6))"
                elseif freq == MEM.Monthly
                    Printf.@sprintf("%04d-%02d", y, m)
                elseif freq == MEM.Yearly
                    string(y)
                else
                    Dates.format(d, "yyyy-mm-dd")
                end
            elseif d isa Dates.DateTime
                if freq in (MEM.Quarterly, MEM.SemiAnnual, MEM.Monthly, MEM.Yearly, MEM.Daily, MEM.Weekly)
                    dd = Dates.Date(d)
                    y = Dates.year(dd)
                    m = Dates.month(dd)
                    out[i] = if freq == MEM.Quarterly
                        "$(y)Q$(cld(m, 3))"
                    elseif freq == MEM.SemiAnnual
                        "$(y)H$(cld(m, 6))"
                    elseif freq == MEM.Monthly
                        Printf.@sprintf("%04d-%02d", y, m)
                    elseif freq == MEM.Yearly
                        string(y)
                    else
                        Dates.format(dd, "yyyy-mm-dd")
                    end
                else
                    out[i] = Dates.Time(d) == Dates.Time(0) ? Dates.format(Dates.Date(d), "yyyy-mm-dd") : string(d)
                end
            else
                out[i] = string(d)
            end
        end
        return out
    elseif !isempty(ts.time_index) && (ts.frequency == MEM.Yearly || all(y -> 1000 <= y <= 3000, ts.time_index))
        return String[string(y) for y in ts.time_index]
    end
    return nothing
end

function _v220_extract_ts_dates(ref::AbstractString, ctx::ExecutionContext)::Union{Nothing,Vector{String}}
    s = strip(String(ref))
    (isempty(s) || startswith(s, "[") || startswith(s, "{")) && return nothing
    try
        src = _load_source_object(s, ctx)
        src isa MEM.TimeSeriesData && return _v220_format_ts_dates(src)
    catch
        return nothing
    end
    return nothing
end

function _v220_parse_2d_matrix(raw, field::String; op_id::String = "")::Matrix{Float64}
    sref = isempty(op_id) ? "" : "frdc://schema/$(op_id)"
    (raw isa AbstractVector && !isempty(raw) && raw[1] isa AbstractVector) || throw(FrdcError(
        "usage/invalid-type",
        "Parameter '$(field)' must be a non-empty 2D numeric JSON array.";
        exit_code = 2,
        retryable = true,
        field = field,
        expected = "2D array of numbers",
        got = human_json_type(raw),
        schema_ref = sref,
    ))
    nr = length(raw)
    nc = length(raw[1])
    nc >= 1 || throw(FrdcError(
        "usage/invalid-type",
        "Parameter '$(field)' rows cannot be empty.";
        exit_code = 2,
        retryable = true,
        field = field,
        expected = "non-empty rows",
        got = "0 columns",
        schema_ref = sref,
    ))
    M = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        row = raw[i]
        (row isa AbstractVector && length(row) == nc) || throw(FrdcError(
            "usage/invalid-type",
            "Ragged 2D array for '$(field)' at row $(i).";
            exit_code = 2,
            retryable = true,
            field = field,
            expected = "$(nc) columns",
            got = row isa AbstractVector ? "$(length(row)) columns" : human_json_type(row),
            schema_ref = sref,
        ))
        for j in 1:nc
            el = row[j]
            (el isa Bool || !(el isa Real || el === nothing)) && throw(FrdcError(
                "usage/invalid-type",
                "Non-numeric entry in '$(field)' at ($(i), $(j)).";
                exit_code = 2,
                retryable = true,
                field = field,
                expected = "number",
                got = human_json_type(el),
                schema_ref = sref,
            ))
            M[i, j] = el === nothing ? NaN : Float64(el)
        end
    end
    return M
end

function _v220_parse_1d_vector(raw, field::String; op_id::String = "")::Vector{Float64}
    sref = isempty(op_id) ? "" : "frdc://schema/$(op_id)"
    (raw isa AbstractVector && !isempty(raw)) || throw(FrdcError(
        "usage/invalid-type",
        "Parameter '$(field)' must be a non-empty 1D numeric JSON array.";
        exit_code = 2,
        retryable = true,
        field = field,
        expected = "1D array of numbers",
        got = human_json_type(raw),
        schema_ref = sref,
    ))
    v = Vector{Float64}(undef, length(raw))
    for (i, el) in enumerate(raw)
        (el isa Bool || !(el isa Real || el === nothing)) && throw(FrdcError(
            "usage/invalid-type",
            "Non-numeric entry in '$(field)' at index $(i).";
            exit_code = 2,
            retryable = true,
            field = field,
            expected = "number",
            got = human_json_type(el),
            schema_ref = sref,
        ))
        v[i] = el === nothing ? NaN : Float64(el)
    end
    return v
end

function _v220_sim_smooth_tables(
    states_t::Array{Float64,3},
    obs_t::Union{Nothing,Array{Float64,3}},
    period_labels::Vector{String},
    var_labels::Union{Nothing,Vector{String}},
)::Vector{_TableView}
    t_obs, n_state, n_draws = size(states_t)
    plabs = length(period_labels) == t_obs ? period_labels : String[string(t) for t in 1:t_obs]
    s_labels = String["state_$(j)" for j in 1:n_state]

    n_st_rows = t_obs * n_state
    p_col = Vector{String}(undef, n_st_rows)
    s_col = Vector{String}(undef, n_st_rows)
    mean_col = Vector{Float64}(undef, n_st_rows)
    std_col = Vector{Float64}(undef, n_st_rows)
    d1_col = Vector{Float64}(undef, n_st_rows)
    idx = 0
    for j in 1:n_state, t in 1:t_obs
        idx += 1
        p_col[idx] = plabs[t]
        s_col[idx] = s_labels[j]
        draws = @view states_t[t, j, :]
        mean_col[idx] = mean(draws)
        std_col[idx] = n_draws > 1 ? std(draws) : NaN
        d1_col[idx] = draws[1]
    end

    views = _TableView[
        (name = "states_mean", columns = (period = p_col, state = s_col, mean = mean_col, std = std_col)),
        (name = "states_draw1", columns = (period = copy(p_col), state = copy(s_col), value = d1_col)),
    ]

    if obs_t !== nothing
        _, n_obs, n_odraws = size(obs_t)
        v_labels = (var_labels !== nothing && length(var_labels) == n_obs) ?
            var_labels : String["y$(j)" for j in 1:n_obs]
        n_ob_rows = t_obs * n_obs
        op_col = Vector{String}(undef, n_ob_rows)
        ov_col = Vector{String}(undef, n_ob_rows)
        om_col = Vector{Float64}(undef, n_ob_rows)
        os_col = Vector{Float64}(undef, n_ob_rows)
        oidx = 0
        for j in 1:n_obs, t in 1:t_obs
            oidx += 1
            op_col[oidx] = plabs[t]
            ov_col[oidx] = v_labels[j]
            draws = @view obs_t[t, j, :]
            om_col[oidx] = mean(draws)
            os_col[oidx] = n_odraws > 1 ? std(draws) : NaN
        end
        push!(views, (name = "obs_mean", columns = (period = op_col, variable = ov_col, mean = om_col, std = os_col)))
    end
    return views
end

function _handle_test_mcar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d_ref = params[:data]
    h_ref = params[:handle]
    if d_ref === nothing && h_ref === nothing
        throw(FrdcError(
            "usage/missing-required",
            "Specify --data or --handle for test.mcar.";
            exit_code = 2,
            retryable = true,
            field = "data",
            expected = "CrossSectionData, TimeSeriesData, or PanelData handle",
            got = "missing",
            fix_hint = "Run 'frdc test mcar --data <path_or_handle>'.",
            schema_ref = "frdc://schema/test.mcar",
        ))
    elseif d_ref !== nothing && h_ref !== nothing
        throw(FrdcError(
            "usage/conflicting-options",
            "Specify either --data or --handle for test.mcar, not both.";
            exit_code = 2,
            retryable = true,
            field = "handle",
            fix_hint = "Remove either --data or --handle.",
            schema_ref = "frdc://schema/test.mcar",
        ))
    end
    ref = d_ref !== nothing ? String(d_ref) : String(h_ref)
    d = _data_load_macro(ref, ctx; kind = params[:kind])
    (d isa MEM.CrossSectionData || d isa MEM.TimeSeriesData || d isa MEM.PanelData) ||
        _data_wrong_kind("test.mcar", "CrossSectionData, TimeSeriesData, or PanelData", d; field = d_ref !== nothing ? "data" : "handle")
    return MEM.test_mcar(d; max_iter = params[:max_iter], tol = params[:tol], ridge = params[:ridge])
end

function _handle_test_wald_mi(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    obj isa MEM.MIPooledModel || _data_wrong_kind("test.wald-mi", "MIPooledModel", obj)
    idxs = params[:indices]
    R_raw = params[:restriction_matrix]
    r_raw = params[:restriction_rhs]
    if idxs === nothing && R_raw === nothing
        throw(FrdcError(
            "usage/missing-required",
            "Specify either --indices or --restriction-matrix for test.wald-mi.";
            exit_code = 2,
            retryable = true,
            field = "indices",
            expected = "--indices or --restriction-matrix",
            got = "missing",
            fix_hint = "Pass --indices 1,2 or --restriction-matrix '[[1,0]]'.",
            schema_ref = "frdc://schema/test.wald-mi",
        ))
    elseif idxs !== nothing && R_raw !== nothing
        throw(FrdcError(
            "usage/conflicting-options",
            "Specify either --indices or --restriction-matrix for test.wald-mi, not both.";
            exit_code = 2,
            retryable = true,
            field = "restriction_matrix",
            fix_hint = "Remove either --indices or --restriction-matrix.",
            schema_ref = "frdc://schema/test.wald-mi",
        ))
    elseif idxs !== nothing && r_raw !== nothing
        throw(FrdcError(
            "usage/conflicting-options",
            "Parameter '--restriction-rhs' can only be used with '--restriction-matrix', not '--indices'.";
            exit_code = 2,
            retryable = true,
            field = "restriction_rhs",
            fix_hint = "Remove --restriction-rhs or replace --indices with --restriction-matrix.",
            schema_ref = "frdc://schema/test.wald-mi",
        ))
    end
    if idxs !== nothing
        return MEM.test_wald_mi(obj, idxs)
    end
    R = _v220_parse_2d_matrix(R_raw, "restriction_matrix"; op_id = "test.wald-mi")
    if r_raw === nothing
        return MEM.test_wald_mi(obj, R)
    end
    return MEM.test_wald_mi(obj, R, r_raw)
end

function _handle_estimate_bsm(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    data_ref = params[:data]
    col_sel = params[:col]
    s_eff = params[:seasonal_period]
    dts = nothing
    raw_src = try
        s_trim = strip(data_ref)
        (isempty(s_trim) || startswith(s_trim, "[") || startswith(s_trim, "{")) ? nothing : _load_source_object(s_trim, ctx)
    catch
        nothing
    end
    if raw_src isa MEM.TimeSeriesData
        dts = _v220_format_ts_dates(raw_src)
        if s_eff === nothing
            f = raw_src.frequency
            s_eff = f == MEM.Monthly ? 12 : (f == MEM.Quarterly ? 4 : (f == MEM.SemiAnnual ? 2 : nothing))
        end
        if col_sel === nothing && size(raw_src.data, 2) == 1
            kw = Pair{Symbol,Any}[
                :s => s_eff,
                :seasonal => params[:seasonal],
                :init_mode => params[:init_mode],
                :kappa => params[:kappa],
                :max_iter => params[:max_iter],
                :tol => params[:tol],
            ]
            return MEM.estimate_basic_structural(raw_src; kw...)
        end
    end
    y, _ = load_vector_input(data_ref; ctx = ctx, col = col_sel)
    dts_fwd = (dts !== nothing && length(dts) == length(y)) ? dts : nothing
    return MEM.estimate_basic_structural(
        y;
        s = s_eff,
        seasonal = params[:seasonal],
        init_mode = params[:init_mode],
        kappa = params[:kappa],
        max_iter = params[:max_iter],
        tol = params[:tol],
        dates = dts_fwd,
    )
end

function _handle_estimate_sim_smooth(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    h_ref = params[:handle]
    sp = params[:spec]
    if h_ref === nothing && sp === nothing
        throw(FrdcError(
            "usage/missing-required",
            "Specify either --handle (StateSpaceModel/NowcastDFM) or --spec for estimate.timeseries.sim-smooth.";
            exit_code = 2,
            retryable = true,
            field = "handle",
            expected = "--handle or --spec",
            got = "missing",
            fix_hint = "Pass --handle <ssm.jld2> or --spec '{\"Y\":...,\"Z\":...,\"T\":...,\"R\":...,\"H\":...,\"Q\":...,\"a1\":...,\"P1\":...}'.",
            schema_ref = "frdc://schema/estimate.timeseries.sim-smooth",
        ))
    elseif h_ref !== nothing && sp !== nothing
        throw(FrdcError(
            "usage/conflicting-options",
            "Specify either --handle or --spec for estimate.timeseries.sim-smooth, not both.";
            exit_code = 2,
            retryable = true,
            field = "spec",
            fix_hint = "Remove either --handle or --spec.",
            schema_ref = "frdc://schema/estimate.timeseries.sim-smooth",
        ))
    end

    n_draws = params[:n_draws]
    draw_obs = params[:draw_obs]
    antithetic = params[:antithetic]
    threaded = params[:threaded]

    if h_ref !== nothing
        obj = load_handle(h_ref; ctx = ctx)
        (obj isa MEM.StateSpaceModel || obj isa MEM.NowcastDFM) ||
            _data_wrong_kind("estimate.timeseries.sim-smooth", "StateSpaceModel or NowcastDFM", obj)
        res = MEM.kalman_simulation_smoother(
            obj;
            n_draws = n_draws,
            draw_obs = draw_obs,
            antithetic = antithetic,
            rng = ctx.rng,
            threaded = threaded,
        )
        states_t = draw_obs ? Array{Float64,3}(res.states) : Array{Float64,3}(res)
        obs_t = draw_obs ? Array{Float64,3}(res.obs) : nothing
        plabs = (obj.dates !== nothing && length(obj.dates) == size(states_t, 1)) ?
            String[string(d) for d in obj.dates] : String[string(t) for t in 1:size(states_t, 1)]
        vlabs = obj isa MEM.NowcastDFM ? obj.varnames : nothing
        return _v220_sim_smooth_tables(states_t, obs_t, plabs, vlabs)
    end

    sp isa AbstractDict || throw(FrdcError(
        "usage/invalid-type",
        "Parameter '--spec' must be a JSON object with Y, Z, T, R, H, Q, a1, P1.";
        exit_code = 2,
        retryable = true,
        field = "spec",
        expected = "JSON object",
        got = human_json_type(sp),
        schema_ref = "frdc://schema/estimate.timeseries.sim-smooth",
    ))
    for req in ("Y", "Z", "R", "H", "Q", "a1", "P1")
        haskey(sp, req) || throw(FrdcError(
            "usage/missing-required",
            "Missing required key '$(req)' in --spec for estimate.timeseries.sim-smooth.";
            exit_code = 2,
            retryable = true,
            field = "spec.$(req)",
            schema_ref = "frdc://schema/estimate.timeseries.sim-smooth",
        ))
    end
    t_raw = haskey(sp, "T") ? sp["T"] : (haskey(sp, "T_mat") ? sp["T_mat"] : get(sp, "Tt", nothing))
    t_raw === nothing && throw(FrdcError(
        "usage/missing-required",
        "Missing required key 'T' (or 'T_mat' / 'Tt') in --spec for estimate.timeseries.sim-smooth.";
        exit_code = 2,
        retryable = true,
        field = "spec.T",
        schema_ref = "frdc://schema/estimate.timeseries.sim-smooth",
    ))

    Y = _v220_parse_2d_matrix(sp["Y"], "spec.Y"; op_id = "estimate.timeseries.sim-smooth")
    Z = _v220_parse_2d_matrix(sp["Z"], "spec.Z"; op_id = "estimate.timeseries.sim-smooth")
    T_mat = _v220_parse_2d_matrix(t_raw, "spec.T"; op_id = "estimate.timeseries.sim-smooth")
    R = _v220_parse_2d_matrix(sp["R"], "spec.R"; op_id = "estimate.timeseries.sim-smooth")
    H = _v220_parse_2d_matrix(sp["H"], "spec.H"; op_id = "estimate.timeseries.sim-smooth")
    Q = _v220_parse_2d_matrix(sp["Q"], "spec.Q"; op_id = "estimate.timeseries.sim-smooth")
    a1 = _v220_parse_1d_vector(sp["a1"], "spec.a1"; op_id = "estimate.timeseries.sim-smooth")
    P1 = _v220_parse_2d_matrix(sp["P1"], "spec.P1"; op_id = "estimate.timeseries.sim-smooth")

    c_vec = get(sp, "c", nothing) === nothing ? nothing : _v220_parse_1d_vector(sp["c"], "spec.c"; op_id = "estimate.timeseries.sim-smooth")
    d_vec = get(sp, "d", nothing) === nothing ? nothing : _v220_parse_1d_vector(sp["d"], "spec.d"; op_id = "estimate.timeseries.sim-smooth")
    G_mat = get(sp, "G", nothing) === nothing ? nothing : _v220_parse_2d_matrix(sp["G"], "spec.G"; op_id = "estimate.timeseries.sim-smooth")
    pf_raw = get(sp, "predict_first", false)
    pf_raw isa Bool || throw(FrdcError(
        "usage/invalid-type",
        "Optional key 'predict_first' in --spec must be a boolean.";
        exit_code = 2,
        retryable = true,
        field = "spec.predict_first",
        expected = "boolean",
        got = human_json_type(pf_raw),
        schema_ref = "frdc://schema/estimate.timeseries.sim-smooth",
    ))

    res = MEM.kalman_simulation_smoother(
        Y, Z, T_mat, R, H, Q, a1, P1;
        c = c_vec,
        d = d_vec,
        G = G_mat,
        predict_first = pf_raw,
        n_draws = n_draws,
        draw_obs = draw_obs,
        antithetic = antithetic,
        rng = ctx.rng,
        threaded = threaded,
    )
    states_t = draw_obs ? Array{Float64,3}(permutedims(res.states, (2, 1, 3))) : Array{Float64,3}(permutedims(res, (2, 1, 3)))
    obs_t = draw_obs ? Array{Float64,3}(permutedims(res.obs, (2, 1, 3))) : nothing
    plabs = String[string(t) for t in 1:size(states_t, 1)]
    return _v220_sim_smooth_tables(states_t, obs_t, plabs, nothing)
end

"""
    register_v220_ts_teststat_ops!()

Register MacroEconometricModels v2.2.0 missingness/MI hypothesis tests (`test.mcar`,
`test.wald-mi`) and state-space operations (`estimate.timeseries.bsm`,
`estimate.timeseries.sim-smooth`).
"""
function register_v220_ts_teststat_ops!()::Nothing
    register_op!(OpSpec(
        "test.mcar",
        _handle_test_mcar;
        pillar = :teststat,
        summary = "Run Little's (1988) EM chi-squared test for Missing Completely at Random (MCAR).",
        params = ParamSpec[
            ParamSpec(:data; type = :handle, default = nothing, description = "Input dataset container (.csv, .tsv, .json, .jld2, :example, or \$node)."),
            ParamSpec(:handle; type = :handle, default = nothing, description = "Alias for --data when passing a saved container handle."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = ["timeseries", "panel", "cross-section"], description = "Container kind when loading a raw tabular file."),
            ParamSpec(:max_iter; type = :int, default = 500, min_val = 1.0, upstream_kwarg = :max_iter, description = "Maximum EM iterations."),
            ParamSpec(:tol; type = :float, default = 1.0e-8, exclusive_min = 0.0, upstream_kwarg = :tol, description = "EM convergence tolerance (> 0)."),
            ParamSpec(:ridge; type = :float, default = 1.0e-8, min_val = 0.0, upstream_kwarg = :ridge, description = "Covariance ridge regularization (>= 0)."),
        ],
        upstream_fn = :test_mcar,
        upstream_kwargs = [:max_iter, :tol, :ridge],
        accepts_handle = true,
        produces_handle = true,
        tags = ["test", "mcar", "missing", "em", "little"],
    ))

    register_op!(OpSpec(
        "test.wald-mi",
        _handle_test_wald_mi;
        pillar = :teststat,
        summary = "Run Li-Raghunathan-Rubin (1991) pooled multivariate Wald D1 test on a MIPooledModel.",
        params = ParamSpec[
            ParamSpec(:handle; type = :handle, required = true, description = "MIPooledModel handle (.jld2, bundle#key, or \$node)."),
            ParamSpec(:indices; type = :array_int, default = nothing, description = "1-based parameter indices for joint zero test (mutually exclusive with --restriction-matrix)."),
            ParamSpec(:restriction_matrix; type = :json, default = nothing, description = "2D restriction matrix R (k x K) for H0: R*beta = r (mutually exclusive with --indices)."),
            ParamSpec(:restriction_rhs; type = :array_float, default = nothing, description = "Optional length-k RHS vector r for --restriction-matrix (defaults to zeros)."),
        ],
        upstream_fn = :test_wald_mi,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        tags = ["test", "wald", "mi", "imputation", "rubin"],
    ))

    register_op!(OpSpec(
        "estimate.timeseries.bsm",
        _handle_estimate_bsm;
        pillar = :timeseries,
        summary = "Estimate Harvey's (1989) Basic Structural Model (level + slope + seasonal + irregular) via MLE.",
        params = ParamSpec[
            ParamSpec(:data; type = :string, required = true, description = "Input univariate series (.csv, .tsv, .json, .jld2, :example, \$node, or inline JSON array)."),
            ParamSpec(:col; type = :string, default = nothing, description = "Optional column name (defaults to first numeric column)."),
            ParamSpec(:seasonal_period; type = :int, default = nothing, min_val = 2.0, upstream_kwarg = :s, description = "Seasonal period s >= 2 (auto-inferred from monthly/quarterly/semiannual TimeSeriesData when omitted)."),
            ParamSpec(:seasonal; type = :symbol, default = :dummy, choices = ["dummy", "trigonometric"], upstream_kwarg = :seasonal, description = "Seasonal component form: dummy or trigonometric."),
            ParamSpec(:init_mode; type = :symbol, default = :kappa, choices = ["kappa", "diffuse"], upstream_kwarg = :init_mode, description = "State initialization mode: kappa or diffuse."),
            ParamSpec(:kappa; type = :float, default = 1.0e6, exclusive_min = 0.0, upstream_kwarg = :kappa, description = "Diffuse variance scale when init_mode=kappa."),
            ParamSpec(:max_iter; type = :int, default = 1000, min_val = 1.0, upstream_kwarg = :max_iter, description = "Maximum L-BFGS optimization iterations."),
            ParamSpec(:tol; type = :float, default = nothing, exclusive_min = 0.0, upstream_kwarg = :tol, description = "Optional gradient convergence tolerance (> 0)."),
        ],
        upstream_fn = :estimate_basic_structural,
        upstream_kwargs = [:s, :seasonal, :init_mode, :kappa, :max_iter, :tol, :dates],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["estimate", "timeseries", "bsm", "seasonal", "statespace", "harvey"],
    ))

    register_op!(OpSpec(
        "estimate.timeseries.sim-smooth",
        _handle_estimate_sim_smooth;
        pillar = :timeseries,
        summary = "Draw posterior state (and optional completed observation) paths via Durbin-Koopman (2002) simulation smoothing.",
        params = ParamSpec[
            ParamSpec(:handle; type = :handle, default = nothing, description = "Fitted StateSpaceModel or NowcastDFM handle (mutually exclusive with --spec)."),
            ParamSpec(:spec; type = :json, default = nothing, description = "JSON state-space spec {Y, Z, T, R, H, Q, a1, P1, [c, d, G, predict_first]} (mutually exclusive with --handle)."),
            ParamSpec(:n_draws; type = :int, default = 1, min_val = 1.0, upstream_kwarg = :n_draws, description = "Number of posterior simulation smoother draws (>= 1)."),
            ParamSpec(:draw_obs; type = :bool, default = false, upstream_kwarg = :draw_obs, description = "Also draw completed observations preserving observed entries bit-exact."),
            ParamSpec(:antithetic; type = :bool, default = false, upstream_kwarg = :antithetic, description = "Generate paired antithetic draws for lower Monte Carlo variance."),
            ParamSpec(:threaded; type = :bool, default = false, upstream_kwarg = :threaded, description = "Enable multi-threaded trajectory sampling (default false for RAM safety)."),
        ],
        upstream_fn = :kalman_simulation_smoother,
        upstream_kwargs = [:n_draws, :draw_obs, :antithetic, :rng, :threaded],
        accepts_handle = true,
        produces_handle = false,
        tags = ["estimate", "timeseries", "sim-smooth", "statespace", "kalman", "durbin-koopman"],
    ))

    return nothing
end
