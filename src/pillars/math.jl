# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _math_matrix_table(
    M::AbstractMatrix,
    labels::Vector{String},
)::NamedTuple
    nr, nc = size(M)
    rnames = length(labels) == nr ? copy(labels) : String["x$(i)" for i in 1:nr]
    cnames = length(labels) == nc ? copy(labels) : String["x$(j)" for j in 1:nc]
    used = Set{String}(["row"])
    col_syms = Symbol[:row]
    col_vecs = Any[rnames]
    for j in 1:nc
        base = isempty(strip(cnames[j])) ? "col_$(j)" : String(strip(cnames[j]))
        nm = base in used ? "col_$(j)_$(base)" : base
        while nm in used
            nm = nm * "_"
        end
        push!(used, nm)
        push!(col_syms, Symbol(nm))
        push!(col_vecs, Float64[Float64(M[i, j]) for i in 1:nr])
    end
    return NamedTuple{Tuple(col_syms)}(Tuple(col_vecs))
end

function _math_parse_lrv_bandwidth(raw::String)
    s = lowercase(strip(raw))
    s == "andrews" && return :andrews
    s == "nw94" && return :nw94
    v = tryparse(Float64, s)
    if v === nothing || !isfinite(v) || v < 0.0
        throw(FrdcError(
            "usage/invalid-choice",
            "Invalid bandwidth '$(raw)': expected 'andrews', 'nw94', or a non-negative number.";
            exit_code = 2,
            retryable = true,
            field = "bandwidth",
            expected = "andrews, nw94, or number >= 0",
            got = raw,
            fix_hint = "Pass --bandwidth andrews, --bandwidth nw94, or a non-negative lag such as --bandwidth 4.",
        ))
    end
    return v
end

function _math_is_inline_1d_json(spec::AbstractString)::Bool
    s = strip(String(spec))
    startswith(s, "[") || return false
    parsed = try
        JSON3.read(s)
    catch
        return false
    end
    return parsed isa AbstractVector && !isempty(parsed) && !(parsed[1] isa AbstractVector)
end

function _math_load_cluster_vector(raw::String, ctx::ExecutionContext)::Vector{Any}
    trimmed = strip(raw)
    if startswith(trimmed, "[")
        parsed = try
            JSON3.read(trimmed)
        catch ex
            throw(FrdcError(
                "usage/invalid-json",
                "Failed to parse cluster vector JSON: $(sprint(showerror, ex))";
                exit_code = 2,
                retryable = true,
                field = "clusters",
            ))
        end
        parsed isa AbstractVector || throw(FrdcError(
            "usage/invalid-type",
            "Cluster JSON must be a 1D array.";
            exit_code = 2,
            retryable = true,
            field = "clusters",
        ))
        return Any[(x isa AbstractString ? String(x) : x) for x in parsed]
    end
    vec_f, _ = load_vector_input(trimmed; ctx = ctx)
    return Any[x for x in vec_f]
end

function _handle_math_lrvar(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    bw = _math_parse_lrv_bandwidth(params[:bandwidth])
    kern = params[:kernel]
    prew = params[:prewhiten]
    dem = params[:demean]
    data_ref = params[:data]
    col = params[:col]
    cols = params[:cols]

    if col !== nothing || (cols === nothing && _math_is_inline_1d_json(data_ref))
        v, vname = load_vector_input(data_ref; ctx = ctx, col = col)
        val = MEM.lrvar(v; kernel = kern, bandwidth = bw, prewhiten = prew, demean = dem)
        return (
            variable = String[vname],
            lrvar = Float64[Float64(val)],
            kernel = String[string(kern)],
            bandwidth = String[string(bw)],
            prewhiten = Bool[prew],
            demean = Bool[dem],
        )
    end

    mat, names = load_matrix_input(data_ref; ctx = ctx, cols = cols)
    if size(mat, 2) == 1
        val = MEM.lrvar(vec(mat[:, 1]); kernel = kern, bandwidth = bw, prewhiten = prew, demean = dem)
        return (
            variable = String[names[1]],
            lrvar = Float64[Float64(val)],
            kernel = String[string(kern)],
            bandwidth = String[string(bw)],
            prewhiten = Bool[prew],
            demean = Bool[dem],
        )
    end
    omega = MEM.lrvar(mat; kernel = kern, bandwidth = bw, prewhiten = prew, demean = dem)
    return _math_matrix_table(omega, names)
end

function _handle_math_lrcov(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    bw = _math_parse_lrv_bandwidth(params[:bandwidth])
    mat, names = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    omega = if params[:oneside]
        MEM.lrcov_oneside(
            mat;
            kernel = params[:kernel],
            bandwidth = bw,
            prewhiten = params[:prewhiten],
            demean = params[:demean],
        )
    else
        MEM.lrcov(
            mat;
            kernel = params[:kernel],
            bandwidth = bw,
            prewhiten = params[:prewhiten],
            demean = params[:demean],
        )
    end
    return _math_matrix_table(omega, names)
end

function _math_extract_vcov_inputs(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    handle_ref = params[:handle]
    if handle_ref !== nothing
        obj = _load_source_object(handle_ref, ctx)
        if hasproperty(obj, :X) && hasproperty(obj, :residuals)
            X = Matrix{Float64}(getproperty(obj, :X))
            u_raw = getproperty(obj, :residuals)
            u = u_raw isa AbstractMatrix ? Matrix{Float64}(u_raw) : Vector{Float64}(u_raw)
            vnames = if hasproperty(obj, :varnames)
                String[string(v) for v in getproperty(obj, :varnames)]
            else
                String["x$(j)" for j in 1:size(X, 2)]
            end
            return (X, u, vnames)
        end
        throw(FrdcError(
            "data/wrong-kind",
            "Handle of type $(nameof(typeof(obj))) does not expose design matrix X and residuals.";
            exit_code = 3,
            field = "handle",
            got = string(nameof(typeof(obj))),
            fix_hint = "Pass a fitted regression handle or supply --design and --residuals directly.",
        ))
    end

    design_ref = params[:design]
    resid_ref = params[:residuals]
    if design_ref === nothing || resid_ref === nothing
        throw(FrdcError(
            "usage/missing-required",
            "Specify either --handle or both --design and --residuals for math.vcov.";
            exit_code = 2,
            retryable = true,
            field = design_ref === nothing ? "design" : "residuals",
            fix_hint = "Provide --handle <reg.jld2> or both --design <X> and --residuals <u>.",
            schema_ref = "frdc://schema/math.vcov",
        ))
    end
    X, xnames = load_matrix_input(design_ref; ctx = ctx)
    if _math_is_inline_1d_json(resid_ref)
        u_vec, _ = load_vector_input(resid_ref; ctx = ctx)
        return (X, u_vec, xnames)
    end
    u_mat, _ = load_matrix_input(resid_ref; ctx = ctx)
    if size(u_mat, 2) == 1
        return (X, vec(u_mat[:, 1]), xnames)
    end
    return (X, u_mat, xnames)
end

function _handle_math_vcov(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    method = params[:method]
    if method === :varhac
        U, names = if params[:design] !== nothing && params[:residuals] !== nothing
            X, xnames = load_matrix_input(params[:design]; ctx = ctx)
            u_vec = if _math_is_inline_1d_json(params[:residuals])
                load_vector_input(params[:residuals]; ctx = ctx)[1]
            else
                u_mat, _ = load_matrix_input(params[:residuals]; ctx = ctx)
                size(u_mat, 2) == 1 || throw(FrdcError(
                    "spec/dimension-mismatch",
                    "VARHAC with both --design and --residuals requires a single residual column (got $(size(u_mat, 2))).";
                    exit_code = 4,
                    retryable = true,
                    field = "residuals",
                ))
                vec(u_mat[:, 1])
            end
            size(X, 1) == length(u_vec) || throw(FrdcError(
                "spec/dimension-mismatch",
                "Row count mismatch between --design ($(size(X, 1))) and --residuals ($(length(u_vec))).";
                exit_code = 4,
                retryable = true,
                field = "residuals",
            ))
            (X .* vec(u_vec), xnames)
        elseif params[:residuals] !== nothing
            if _math_is_inline_1d_json(params[:residuals])
                uv, unm = load_vector_input(params[:residuals]; ctx = ctx)
                (reshape(uv, :, 1), String[unm])
            else
                load_matrix_input(params[:residuals]; ctx = ctx)
            end
        elseif params[:design] !== nothing
            load_matrix_input(params[:design]; ctx = ctx)
        elseif params[:handle] !== nothing
            obj = _load_source_object(params[:handle], ctx)
            if obj isa MEM.TimeSeriesData || obj isa MEM.PanelData || obj isa MEM.CrossSectionData
                (Matrix{Float64}(obj.data), String[String(v) for v in obj.varnames])
            elseif hasproperty(obj, :X) && hasproperty(obj, :residuals)
                X = Matrix{Float64}(getproperty(obj, :X))
                u = getproperty(obj, :residuals)
                u_vec = u isa AbstractMatrix ? vec(u[:, 1]) : Vector{Float64}(u)
                vn = hasproperty(obj, :varnames) ? String[string(v) for v in getproperty(obj, :varnames)] :
                     String["x$(j)" for j in 1:size(X, 2)]
                (X .* u_vec, vn)
            else
                throw(FrdcError(
                    "data/wrong-kind",
                    "Cannot extract moment matrix for VARHAC from $(nameof(typeof(obj))).";
                    exit_code = 3,
                    field = "handle",
                ))
            end
        else
            throw(FrdcError(
                "usage/missing-required",
                "VARHAC requires --residuals, --design, or --handle.";
                exit_code = 2,
                retryable = true,
                field = "residuals",
            ))
        end
        mlag = params[:max_lag] === nothing ? :auto : params[:max_lag]
        vh_demean = params[:demean] === nothing ? true : params[:demean]
        V = MEM.varhac(U; ic = params[:ic], max_lag = mlag, demean = vh_demean)
        return _math_matrix_table(V, names)
    end

    X, u, xnames = _math_extract_vcov_inputs(params, ctx)
    V = if method === :driscoll_kraay
        dk_demean = params[:demean] === nothing ? false : params[:demean]
        MEM.driscoll_kraay(X, u; bandwidth = params[:bandwidth], kernel = params[:kernel], demean = dk_demean)
    elseif method === :newey_west
        MEM.robust_vcov(X, u, MEM.NeweyWestEstimator(;
            bandwidth = params[:bandwidth], kernel = params[:kernel], prewhiten = params[:prewhiten]))
    else
        MEM.robust_vcov(X, u, MEM.WhiteEstimator(; variant = params[:variant]))
    end
    labels = if u isa AbstractMatrix && size(u, 2) > 1
        String["eq$(eq)_$(nm)" for eq in 1:size(u, 2) for nm in xnames]
    else
        xnames
    end
    return _math_matrix_table(V, labels)
end

function _handle_math_conley_se(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = _load_source_object(params[:handle], ctx)
    obj isa MEM.RegModel || throw(FrdcError(
        "data/wrong-kind",
        "math.conley-se requires a RegModel handle, got $(nameof(typeof(obj))).";
        exit_code = 3,
        field = "handle",
        expected = "RegModel",
        got = string(nameof(typeof(obj))),
    ))
    coords_mat, _ = load_matrix_input(params[:coords]; ctx = ctx)
    time_vec = if params[:time] === nothing
        nothing
    else
        tv, _ = load_vector_input(params[:time]; ctx = ctx)
        tv
    end
    res = MEM.conley_se(
        obj;
        coords = coords_mat,
        cutoff = params[:cutoff],
        kernel = params[:kernel],
        metric = params[:metric],
        time = time_vec,
        time_cutoff = params[:time_cutoff],
        time_kernel = params[:time_kernel],
        psd = params[:psd],
    )
    vnames = String[string(v) for v in obj.varnames]
    se_vals = Float64[Float64(x) for x in res.se]
    return NamedTuple{(:name, :columns),Tuple{String,NamedTuple}}[
        (
            name = "std_errors",
            columns = (
                variable = vnames,
                std_error = se_vals,
                adjusted = fill(Bool(res.adjusted), length(vnames)),
            ),
        ),
        (
            name = "vcov",
            columns = _math_matrix_table(res.vcov, vnames),
        ),
    ]
end

function _handle_math_wild_cluster(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = _load_source_object(params[:handle], ctx)
    (obj isa MEM.RegModel || obj isa MEM.PanelRegModel) || throw(FrdcError(
        "data/wrong-kind",
        "math.wild-cluster requires a RegModel or PanelRegModel handle, got $(nameof(typeof(obj))).";
        exit_code = 3,
        field = "handle",
        expected = "RegModel or PanelRegModel",
        got = string(nameof(typeof(obj))),
    ))
    coef_str = String(strip(params[:coefficient]))
    parsed_idx = tryparse(Int, coef_str)
    coef_arg = parsed_idx === nothing ? coef_str : parsed_idx

    clusters_vec = if params[:clusters] === nothing
        if obj isa MEM.RegModel
            throw(FrdcError(
                "usage/missing-required",
                "Parameter '--clusters' is required when running math.wild-cluster on a RegModel.";
                exit_code = 2,
                retryable = true,
                field = "clusters",
                fix_hint = "Pass --clusters with a JSON array or path to cluster identifiers.",
            ))
        end
        nothing
    else
        _math_load_cluster_vector(params[:clusters], ctx)
    end

    return MEM.wild_cluster_bootstrap(
        obj,
        coef_arg,
        params[:null_value];
        clusters = clusters_vec,
        n_boot = params[:n_boot],
        weights = params[:weights],
        imposenull = params[:imposenull],
        ci = params[:ci],
        conf_level = params[:conf_level],
        ci_gridpoints = params[:ci_gridpoints],
        enumerate = params[:enumerate],
        rng = ctx.rng,
    )
end

function _handle_math_midas_weights(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    handle_ref = params[:handle]
    w = if handle_ref !== nothing
        obj = _load_source_object(handle_ref, ctx)
        obj isa MEM.MIDASModel || throw(FrdcError(
            "data/wrong-kind",
            "math.midas-weights --handle requires a MIDASModel, got $(nameof(typeof(obj))).";
            exit_code = 3,
            field = "handle",
            expected = "MIDASModel",
            got = string(nameof(typeof(obj))),
        ))
        MEM.midas_weights(obj)
    else
        k_lags = params[:n_lags]
        if k_lags === nothing || k_lags < 1
            throw(FrdcError(
                "usage/missing-required",
                "Specify --n-lags >= 1 (or pass a MIDASModel via --handle).";
                exit_code = 2,
                retryable = true,
                field = "n_lags",
                expected = "integer >= 1",
                fix_hint = "Pass --n-lags 12 --theta '-0.1,-0.02' --kind expalmon.",
            ))
        end
        kind = params[:kind]
        theta = params[:theta]
        if theta === nothing || isempty(theta)
            if kind === :umidas
                theta = Float64[1.0]
            else
                throw(FrdcError(
                    "usage/missing-required",
                    "Parameter '--theta' is required for MIDAS weight kind '$(kind)'.";
                    exit_code = 2,
                    retryable = true,
                    field = "theta",
                    fix_hint = "Supply --theta as comma-separated floats (e.g. --theta '-0.1,-0.02').",
                ))
            end
        end
        MEM.midas_weights(theta, k_lags; kind = kind)
    end
    w_vec = Float64[Float64(x) for x in w]
    return (lag = collect(1:length(w_vec)), weight = w_vec)
end

function _handle_math_news_impact(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = _load_source_object(params[:handle], ctx)
    obj isa MEM.AbstractVolatilityModel || throw(FrdcError(
        "data/wrong-kind",
        "math.news-impact requires an AbstractVolatilityModel handle, got $(nameof(typeof(obj))).";
        exit_code = 3,
        field = "handle",
        expected = "AbstractVolatilityModel",
        got = string(nameof(typeof(obj))),
    ))
    rb = params[:range]
    if length(rb) != 2 || !(rb[1] < rb[2])
        throw(FrdcError(
            "usage/invalid-choice",
            "Parameter '--range' must have exactly two increasing bounds [lo, hi].";
            exit_code = 2,
            retryable = true,
            field = "range",
            expected = "2 floats with lo < hi",
            got = string(rb),
        ))
    end
    res = MEM.news_impact_curve(obj; range = (rb[1], rb[2]), n_points = params[:n_points])
    return (
        shock = Float64[Float64(x) for x in res.shocks],
        variance = Float64[Float64(x) for x in res.variance],
    )
end

function _handle_math_robust_inv(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    A, names = load_matrix_input(params[:matrix]; ctx = ctx)
    size(A, 1) == size(A, 2) || throw(FrdcError(
        "spec/dimension-mismatch",
        "math.robust-inv requires a square matrix, got $(size(A, 1))x$(size(A, 2)).";
        exit_code = 4,
        retryable = true,
        field = "matrix",
    ))
    Ainv = if params[:rcond_tol] === nothing
        MEM.robust_inv(A; silent = params[:silent])
    else
        MEM.robust_inv(A; silent = params[:silent], rcond_tol = params[:rcond_tol])
    end
    return _math_matrix_table(Matrix{Float64}(Ainv), names)
end

function _handle_math_safe_cholesky(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    A, names = load_matrix_input(params[:matrix]; ctx = ctx)
    size(A, 1) == size(A, 2) || throw(FrdcError(
        "spec/dimension-mismatch",
        "math.safe-cholesky requires a square matrix, got $(size(A, 1))x$(size(A, 2)).";
        exit_code = 4,
        retryable = true,
        field = "matrix",
    ))
    L = MEM.safe_cholesky(A; rel_jitter = params[:rel_jitter], silent = params[:silent])
    return _math_matrix_table(Matrix{Float64}(L), names)
end

"""
    register_math_ops!()

Register all `:math` covariance, spatial-HAC, bootstrap, weight, and numerical
linear algebra operations.
"""
function register_math_ops!()::Nothing
    register_op!(OpSpec(
        "math.lrvar",
        _handle_math_lrvar;
        pillar = :math,
        summary = "Estimate kernel HAC two-sided long-run variance (univariate) or covariance (multivariate).",
        params = [
            ParamSpec(:data; type = :path, required = true, description = "Input series/matrix path, handle, :example, or inline JSON array."),
            ParamSpec(:col; type = :string, default = nothing, description = "Optional single column selector for scalar long-run variance."),
            ParamSpec(:cols; type = :array_string, default = nothing, description = "Optional subset of columns for multivariate long-run variance."),
            ParamSpec(:kernel; type = :symbol, default = :bartlett, choices = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], description = "HAC kernel function.", upstream_kwarg = :kernel),
            ParamSpec(:bandwidth; type = :string, default = "andrews", description = "Bandwidth rule ('andrews', 'nw94') or non-negative numeric lag.", upstream_kwarg = :bandwidth),
            ParamSpec(:prewhiten; type = :bool, default = false, description = "Apply Andrews-Monahan VAR(1) prewhitening and recoloring.", upstream_kwarg = :prewhiten),
            ParamSpec(:demean; type = :bool, default = true, description = "Subtract sample means before autocovariance accumulation.", upstream_kwarg = :demean),
        ],
        upstream_fn = :lrvar,
        upstream_kwargs = [:kernel, :bandwidth, :prewhiten, :demean],
        accepts_handle = true,
        tags = ["math", "lrvar", "hac", "long-run-variance", "kernel"],
    ))

    register_op!(OpSpec(
        "math.lrcov",
        _handle_math_lrcov;
        pillar = :math,
        summary = "Estimate two-sided (or one-sided) long-run covariance matrix with PSD projection.",
        params = [
            ParamSpec(:data; type = :path, required = true, description = "Input matrix path, handle, :example, or inline JSON 2D array."),
            ParamSpec(:cols; type = :array_string, default = nothing, description = "Optional subset of columns."),
            ParamSpec(:kernel; type = :symbol, default = :bartlett, choices = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], description = "HAC kernel function.", upstream_kwarg = :kernel),
            ParamSpec(:bandwidth; type = :string, default = "andrews", description = "Bandwidth rule ('andrews', 'nw94') or non-negative numeric lag.", upstream_kwarg = :bandwidth),
            ParamSpec(:prewhiten; type = :bool, default = false, description = "Apply Andrews-Monahan VAR(1) prewhitening.", upstream_kwarg = :prewhiten),
            ParamSpec(:demean; type = :bool, default = true, description = "Demean columns before accumulation.", upstream_kwarg = :demean),
            ParamSpec(:oneside; type = :bool, default = false, description = "Return one-sided long-run covariance matrix via lrcov_oneside."),
        ],
        upstream_fn = :lrcov,
        upstream_kwargs = [:kernel, :bandwidth, :prewhiten, :demean],
        accepts_handle = true,
        tags = ["math", "lrcov", "hac", "covariance", "kernel"],
    ))

    register_op!(OpSpec(
        "math.vcov",
        _handle_math_vcov;
        pillar = :math,
        summary = "Compute robust covariance matrix via Newey-West, White HC0-HC3, Driscoll-Kraay, or VARHAC.",
        params = [
            ParamSpec(:method; type = :symbol, default = :newey_west, choices = ["newey_west", "white", "driscoll_kraay", "varhac"], description = "Robust covariance estimator."),
            ParamSpec(:handle; type = :handle, default = nothing, description = "Optional fitted regression or data handle."),
            ParamSpec(:design; type = :path, default = nothing, description = "Design matrix X (path, handle, or inline JSON 2D array)."),
            ParamSpec(:residuals; type = :path, default = nothing, description = "Residual vector/matrix u or VARHAC moment matrix U."),
            ParamSpec(:bandwidth; type = :int, default = 0, description = "Truncation lag (0 selects automatic Andrews bandwidth)."),
            ParamSpec(:kernel; type = :symbol, default = :bartlett, choices = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], description = "HAC kernel for Newey-West or Driscoll-Kraay."),
            ParamSpec(:prewhiten; type = :bool, default = false, description = "Apply Andrews-Monahan prewhitening (Newey-West)."),
            ParamSpec(:variant; type = :symbol, default = :hc1, choices = ["hc0", "hc1", "hc2", "hc3"], description = "Heteroskedasticity-consistent variant (White)."),
            ParamSpec(:ic; type = :symbol, default = :aic, choices = ["aic", "bic"], description = "VARHAC lag selection information criterion."),
            ParamSpec(:max_lag; type = :int, default = nothing, description = "VARHAC maximum lag order (omit for automatic floor(T^(1/3)))."),
            ParamSpec(:demean; type = :bool, default = nothing, description = "Demean moment series (defaults to true for varhac, false for driscoll_kraay)."),
        ],
        upstream_fn = :robust_vcov,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["math", "vcov", "newey-west", "white", "driscoll-kraay", "varhac", "hac"],
    ))

    register_op!(OpSpec(
        "math.conley-se",
        _handle_math_conley_se;
        pillar = :math,
        summary = "Compute Conley (1999) spatial-HAC covariance and standard errors for a RegModel handle.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Fitted RegModel handle."),
            ParamSpec(:coords; type = :path, required = true, description = "n x d coordinate matrix (lat/lon degrees for haversine).", upstream_kwarg = :coords),
            ParamSpec(:cutoff; type = :float, required = true, description = "Spatial distance cutoff (km for haversine).", upstream_kwarg = :cutoff),
            ParamSpec(:kernel; type = :symbol, default = :bartlett, choices = ["bartlett", "uniform"], description = "Spatial kernel.", upstream_kwarg = :kernel),
            ParamSpec(:metric; type = :symbol, default = :euclidean, choices = ["euclidean", "haversine"], description = "Spatial distance metric.", upstream_kwarg = :metric),
            ParamSpec(:time; type = :path, default = nothing, description = "Optional time index vector for spatial-panel HAC.", upstream_kwarg = :time),
            ParamSpec(:time_cutoff; type = :int, default = 0, description = "Temporal truncation cutoff.", upstream_kwarg = :time_cutoff),
            ParamSpec(:time_kernel; type = :symbol, default = :bartlett, choices = ["bartlett", "uniform"], description = "Temporal kernel.", upstream_kwarg = :time_kernel),
            ParamSpec(:psd; type = :bool, default = true, description = "Project covariance meat onto PSD cone.", upstream_kwarg = :psd),
        ],
        upstream_fn = :conley_se,
        upstream_kwargs = [:coords, :cutoff, :kernel, :metric, :time, :time_cutoff, :time_kernel, :psd],
        accepts_handle = true,
        tags = ["math", "conley", "spatial", "hac", "vcov", "standard-errors"],
    ))

    register_op!(OpSpec(
        "math.wild-cluster",
        _handle_math_wild_cluster;
        pillar = :math,
        summary = "Run Cameron-Gelbach-Miller wild cluster bootstrap inference on a RegModel or PanelRegModel.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Fitted RegModel or PanelRegModel (fe) handle."),
            ParamSpec(:coefficient; type = :string, required = true, description = "Coefficient name or 1-based column index to test."),
            ParamSpec(:null_value; type = :float, default = 0.0, description = "Hypothesized null value r in H0: beta_j = r."),
            ParamSpec(:clusters; type = :path, default = nothing, description = "Cluster assignment vector (required for RegModel).", upstream_kwarg = :clusters),
            ParamSpec(:n_boot; type = :int, default = 999, description = "Number of bootstrap replications."),
            ParamSpec(:weights; type = :symbol, default = :rademacher, choices = ["rademacher", "webb"], description = "Wild bootstrap weight distribution."),
            ParamSpec(:imposenull; type = :bool, default = true, description = "Impose null hypothesis in DGP (WCR vs WCU)."),
            ParamSpec(:ci; type = :bool, default = true, description = "Compute inverted-test confidence interval."),
            ParamSpec(:conf_level; type = :float, default = 0.90, description = "Confidence interval coverage level."),
            ParamSpec(:ci_gridpoints; type = :int, default = 25, description = "Grid resolution for bracketing CI endpoints."),
            ParamSpec(:enumerate; type = :bool, default = nothing, description = "Force or disable exact 2^G Rademacher enumeration."),
        ],
        upstream_fn = :wild_cluster_bootstrap,
        upstream_kwargs = [:clusters],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["math", "wild-cluster", "bootstrap", "inference", "clusters"],
    ))

    register_op!(OpSpec(
        "math.midas-weights",
        _handle_math_midas_weights;
        pillar = :math,
        summary = "Evaluate normalized MIDAS lag weights from parameters or a fitted MIDASModel handle.",
        params = [
            ParamSpec(:handle; type = :handle, default = nothing, description = "Optional fitted MIDASModel handle."),
            ParamSpec(:theta; type = :array_float, default = nothing, description = "Weight parameter vector."),
            ParamSpec(:n_lags; type = :int, default = nothing, description = "Number of high-frequency lags K >= 1."),
            ParamSpec(:kind; type = :symbol, default = :expalmon, choices = ["expalmon", "beta2", "beta3", "almon", "umidas"], description = "MIDAS weight parameterization.", upstream_kwarg = :kind),
        ],
        upstream_fn = :midas_weights,
        upstream_kwargs = [:kind],
        accepts_handle = true,
        tags = ["math", "midas", "weights", "mixed-frequency"],
    ))

    register_op!(OpSpec(
        "math.news-impact",
        _handle_math_news_impact;
        pillar = :math,
        summary = "Compute the news impact curve mapping lagged shocks to conditional variance for GARCH-family models.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Fitted volatility model handle (ARCH/GARCH/EGARCH/GJR/IGARCH/APARCH/CGARCH/FIGARCH/FIEGARCH)."),
            ParamSpec(:range; type = :array_float, default = [-3.0, 3.0], description = "Lower and upper shock bounds in unconditional std multiples.", upstream_kwarg = :range),
            ParamSpec(:n_points; type = :int, default = 200, description = "Number of grid points along shock range.", upstream_kwarg = :n_points),
        ],
        upstream_fn = :news_impact_curve,
        upstream_kwargs = [:range, :n_points],
        accepts_handle = true,
        tags = ["math", "news-impact", "garch", "volatility"],
    ))

    register_op!(OpSpec(
        "math.robust-inv",
        _handle_math_robust_inv;
        pillar = :math,
        summary = "Compute matrix inverse with condition-number guard and Moore-Penrose pseudoinverse fallback.",
        params = [
            ParamSpec(:matrix; type = :path, required = true, description = "Square input matrix (inline JSON 2D array, CSV/JSON file, or handle)."),
            ParamSpec(:rcond_tol; type = :float, default = nothing, description = "Reciprocal condition-number threshold (0 disables guard)."),
            ParamSpec(:silent; type = :bool, default = true, description = "Suppress near-singularity warnings."),
        ],
        upstream_fn = nothing,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["math", "robust-inv", "inverse", "linear-algebra"],
    ))

    register_op!(OpSpec(
        "math.safe-cholesky",
        _handle_math_safe_cholesky;
        pillar = :math,
        summary = "Compute lower Cholesky factor with automatic scale-relative diagonal jitter regularization.",
        params = [
            ParamSpec(:matrix; type = :path, required = true, description = "Square symmetric matrix (inline JSON 2D array, CSV/JSON file, or handle)."),
            ParamSpec(:rel_jitter; type = :float, default = 1.0e-10, description = "Scale-relative base jitter coefficient."),
            ParamSpec(:silent; type = :bool, default = true, description = "Suppress jitter warnings."),
        ],
        upstream_fn = nothing,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["math", "cholesky", "safe-cholesky", "linear-algebra"],
    ))

    return nothing
end
