# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

_tu_err(code::String, msg::String; field::Union{Nothing,String} = nothing, got = nothing) =
    throw(FrdcError(code, msg; field = field, got = got === nothing ? nothing : string(got)))

_tu_p(name::Symbol, ptype::Symbol; req::Bool = false, def = nothing, ch = nothing, desc::String = "", ukw::Union{Nothing,Symbol} = nothing) =
    ParamSpec(name; type = ptype, required = req, default = def, choices = ch, description = desc, upstream_kwarg = ukw)

function _tu_reg!(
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
    register_op!(OpSpec(id, handler; pillar = :teststat, summary = summary, params = params,
        upstream_fn = fn_sym, upstream_kwargs = ukw, accepts_handle = acc,
        produces_handle = prod, supports_plot = plot, tags = tags))
    return nothing
end

function _tu_parse_int_or_sym(raw::String, allowed::Tuple{Vararg{Symbol}}, field::String)
    s = lowercase(strip(raw))
    Symbol(s) in allowed && return Symbol(s)
    iv = tryparse(Int, s)
    iv !== nothing && return iv
    _tu_err("usage/invalid-choice", "Invalid $(field) '$(raw)': expected $(join(string.(allowed), ", ")) or an integer."; field = field, got = raw)
end

function _tu_parse_float_or_sym(raw::String, allowed::Tuple{Vararg{Symbol}}, field::String)
    s = lowercase(strip(raw))
    Symbol(s) in allowed && return Symbol(s)
    fv = tryparse(Float64, s)
    fv !== nothing && return fv
    _tu_err("usage/invalid-choice", "Invalid $(field) '$(raw)': expected $(join(string.(allowed), ", ")) or a number."; field = field, got = raw)
end

_tu_extract_dates(path::String, ctx::ExecutionContext)::Union{Nothing,Vector{String}} =
    _v220_extract_ts_dates(path, ctx)

function _tu_load_vec_dates(params::Dict{Symbol,Any}, ctx::ExecutionContext; want_dates::Bool = false)
    data_ref = params[:data]
    col_sel = params[:col]
    warns = String[]
    local y::Vector{Float64}
    if col_sel !== nothing
        y, _ = load_vector_input(data_ref; ctx = ctx, col = col_sel)
    else
        s = strip(String(data_ref))
        is_1d_json = false
        if startswith(s, "[")
            parsed = try
                JSON3.read(s)
            catch
                nothing
            end
            if parsed isa AbstractVector && (isempty(parsed) || !(parsed[1] isa AbstractVector))
                is_1d_json = true
            end
        end
        if is_1d_json
            y, _ = load_vector_input(data_ref; ctx = ctx, col = nothing)
        else
            mat, names = load_matrix_input(data_ref; ctx = ctx)
            y = vec(mat[:, 1])
            if size(mat, 2) > 1
                push!(warns, "--col omitted on $(size(mat, 2))-column dataset; auto-selected column 1 '$(names[1])' (available: $(join(names, ", "))). Pass --col to select a specific column.")
            end
        end
    end
    dts = want_dates ? _tu_extract_dates(data_ref, ctx) : nothing
    return (y, dts, warns)
end

_tu_wrap_result(res, warns::Vector{String}) = isempty(warns) ? res : HandlerResult(res; warnings = warns)

function _tu_find_col(names::Vector{String}, sel::AbstractString, field::String)::Int
    idx = findfirst(==(sel), names)
    idx !== nothing && return idx
    p = tryparse(Int, strip(sel))
    (p !== nothing && 1 <= p <= length(names)) && return p
    throw(FrdcError("data/missing-column", "Column '$(sel)' not found."; exit_code = 3, field = field, expected = join(names, ", "), got = sel))
end

function _tu_extract_yX_reg(params::Dict{Symbol,Any}, ctx::ExecutionContext; want_dates::Bool = false)
    mat, names = load_matrix_input(params[:data]; ctx = ctx)
    n, ncols = size(mat)
    ncols >= 2 || _tu_err("data/insufficient-columns", "Input requires >= 2 numeric columns (got $(ncols))."; field = "data")
    yi = _tu_find_col(names, params[:depvar], "depvar")
    x_idx = (params[:indepvars] === nothing || isempty(params[:indepvars])) ?
        Int[j for j in 1:ncols if j != yi] :
        Int[_tu_find_col(names, c, "indepvars") for c in params[:indepvars]]
    Xc = Matrix{Float64}(mat[:, x_idx])
    has_c = n > 1 && any(j -> all(==(Xc[1, j]), @view Xc[:, j]), 1:size(Xc, 2))
    X = (get(params, :intercept, true) === true && !has_c) ? hcat(ones(Float64, n), Xc) : Xc
    dts = want_dates ? _tu_extract_dates(params[:data], ctx) : nothing
    return (Vector{Float64}(mat[:, yi]), X, dts)
end

function _tu_extract_coint_yX(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, names = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    size(mat, 2) >= 2 || _tu_err("data/insufficient-columns", "Cointegration test requires >= 2 columns."; field = "data")
    yi = _tu_find_col(names, params[:depvar], "depvar")
    x_idx = (params[:indepvars] === nothing || isempty(params[:indepvars])) ?
        Int[j for j in 1:size(mat, 2) if j != yi] :
        Int[_tu_find_col(names, c, "indepvars") for c in params[:indepvars]]
    return (Vector{Float64}(mat[:, yi]), Matrix{Float64}(mat[:, x_idx]))
end

function _tu_vec_params()::Vector{ParamSpec}
    return ParamSpec[
        _tu_p(:data, :path; req = true, desc = "Univariate series (.csv, .tsv, .json, .jld2 TimeSeriesData, :example, inline JSON array, or \$node)."),
        _tu_p(:col, :string; desc = "Target column name or 1-based index (default: column 1)."),
    ]
end

function _tu_make_adf_like(fn::Function; has_trim::Bool = false, has_outlier::Bool = false, has_breaks::Bool = false, has_fmax::Bool = false, want_dates::Bool = false, allow_maic::Bool = false)
    lag_syms = allow_maic ? (:maic, :aic, :bic, :hqic) : (:aic, :bic, :hqic)
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        y, dts, warns = _tu_load_vec_dates(params, ctx; want_dates = want_dates)
        kw = Pair{Symbol,Any}[:trend => params[:trend], :lags => _tu_parse_int_or_sym(params[:lags], lag_syms, "lags")]
        params[:max_lags] !== nothing && push!(kw, :max_lags => params[:max_lags])
        has_trim && push!(kw, :trim => params[:trim])
        has_outlier && push!(kw, :outlier => params[:outlier])
        has_breaks && push!(kw, :breaks => params[:breaks])
        has_fmax && push!(kw, :fmax => params[:fmax])
        want_dates && dts !== nothing && push!(kw, :dates => dts)
        return _tu_wrap_result(fn(y; kw...), warns)
    end
end

function _tu_make_bw_unitroot(fn::Function)
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        y, _, warns = _tu_load_vec_dates(params, ctx)
        return _tu_wrap_result(fn(y; trend = params[:trend], bandwidth = _tu_parse_int_or_sym(params[:bandwidth], (:auto,), "bandwidth")), warns)
    end
end

function _tu_make_bubble(fn::Function)
    return function (params::Dict{Symbol,Any}, ctx::ExecutionContext)
        y, dts, warns = _tu_load_vec_dates(params, ctx; want_dates = true)
        kw = Pair{Symbol,Any}[
            :r0 => _tu_parse_float_or_sym(params[:r0], (:auto,), "r0"),
            :lags => params[:lags], :n_sim => params[:n_sim], :cv => params[:cv], :rng => ctx.rng,
        ]
        dts !== nothing && push!(kw, :dates => dts)
        return _tu_wrap_result(fn(y; kw...), warns)
    end
end

function _handle_fourier_kpss(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _, warns = _tu_load_vec_dates(params, ctx)
    kw = Pair{Symbol,Any}[:trend => params[:trend], :fmax => params[:fmax]]
    params[:bandwidth] !== nothing && push!(kw, :bandwidth => params[:bandwidth])
    return _tu_wrap_result(MEM.test_fourier_kpss(y; kw...), warns)
end

function _handle_hegy(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _, warns = _tu_load_vec_dates(params, ctx)
    return _tu_wrap_result(MEM.test_hegy(y; frequency = params[:frequency], trend = params[:trend],
        lags = _tu_parse_int_or_sym(params[:lags], (:auto, :aic, :bic), "lags")), warns)
end

function _handle_gph(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _, warns = _tu_load_vec_dates(params, ctx)
    return _tu_wrap_result(MEM.test_gph(y; m = _tu_parse_int_or_sym(params[:n_freq], (:default,), "n_freq"), trim = params[:trim]), warns)
end

function _handle_local_whittle(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _, warns = _tu_load_vec_dates(params, ctx)
    return _tu_wrap_result(MEM.test_local_whittle(y; m = _tu_parse_int_or_sym(params[:n_freq], (:default,), "n_freq"), max_iter = params[:max_iter]), warns)
end

function _handle_variance_ratio(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _, warns = _tu_load_vec_dates(params, ctx)
    return _tu_wrap_result(MEM.test_variance_ratio(y; q = params[:periods], method = params[:method],
        n_boot = params[:n_boot], robust = params[:robust], boot_weights = params[:boot_weights], rng = ctx.rng), warns)
end

function _handle_unit_root_summary(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, _, warns = _tu_load_vec_dates(params, ctx)
    return _tu_wrap_result(MEM.unit_root_summary(y; tests = Symbol[Symbol(t) for t in params[:tests]], trend = params[:trend]), warns)
end

_handle_stationarity_summary(params::Dict{Symbol,Any}, ctx::ExecutionContext) =
    MEM.stationarity_summary(_load_source_object(params[:handle], ctx))

function _handle_johansen(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, _ = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    return MEM.test_johansen(mat, params[:lags]; trend = params[:trend], alpha = params[:alpha], cv_source = params[:cv_source])
end

function _handle_engle_granger(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X = _tu_extract_coint_yX(params, ctx)
    kw = Pair{Symbol,Any}[:trend => params[:trend], :lags => _tu_parse_int_or_sym(params[:lags], (:aic, :bic, :hqic), "lags")]
    params[:max_lags] !== nothing && push!(kw, :max_lags => params[:max_lags])
    return MEM.test_engle_granger(y, X; kw...)
end

function _handle_phillips_ouliaris(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X = _tu_extract_coint_yX(params, ctx)
    bw = _tu_parse_float_or_sym(params[:bandwidth], (:auto, :nw), "bandwidth")
    return MEM.test_phillips_ouliaris(y, X; trend = params[:trend], kernel = params[:kernel], bandwidth = bw)
end

function _handle_gregory_hansen(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    mat, _ = load_matrix_input(params[:data]; ctx = ctx, cols = params[:cols])
    kw = Pair{Symbol,Any}[:trend => params[:trend], :lags => _tu_parse_int_or_sym(params[:lags], (:aic, :bic, :hqic), "lags"), :trim => params[:trim]]
    params[:max_lags] !== nothing && push!(kw, :max_lags => params[:max_lags])
    dts = _tu_extract_dates(params[:data], ctx)
    dts !== nothing && push!(kw, :dates => dts)
    return MEM.test_gregory_hansen(mat; kw...)
end

function _handle_bounds(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    kw = Pair{Symbol,Any}[:alpha => params[:alpha], :cv_source => params[:cv_source]]
    params[:case] !== nothing && push!(kw, :case => params[:case])
    return MEM.test_bounds(obj; kw...)
end

function _handle_andrews(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X, dts = _tu_extract_yX_reg(params, ctx; want_dates = true)
    kw = Pair{Symbol,Any}[:test => params[:test], :trimming => params[:trimming]]
    dts !== nothing && push!(kw, :dates => dts)
    return MEM.test_andrews(y, X; kw...)
end

function _handle_bai_perron(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    y, X, dts = _tu_extract_yX_reg(params, ctx; want_dates = true)
    kw = Pair{Symbol,Any}[:max_breaks => params[:max_breaks], :trimming => params[:trimming], :criterion => params[:criterion], :conf_level => params[:conf_level]]
    dts !== nothing && push!(kw, :dates => dts)
    return MEM.test_bai_perron(y, X; kw...)
end

function _handle_chow(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    br = params[:breaks]
    isempty(br) && _tu_err("usage/missing-required", "Specify at least one break index via --breaks."; field = "breaks")
    return MEM.test_chow(obj, length(br) == 1 ? br[1] : br; type = params[:type], alpha = params[:alpha])
end

_handle_nyblom(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.test_nyblom(load_handle(params[:handle]; ctx = ctx))
_handle_hansen_instability(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.test_hansen_instability(load_handle(params[:handle]; ctx = ctx))
_handle_cusum(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.test_cusum(load_handle(params[:handle]; ctx = ctx); alpha = params[:alpha])
_handle_cusumsq(params::Dict{Symbol,Any}, ctx::ExecutionContext) = MEM.test_cusumsq(load_handle(params[:handle]; ctx = ctx); alpha = params[:alpha])

function _handle_park_added(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    bw = _tu_parse_float_or_sym(params[:bandwidth], (:auto, :nw), "bandwidth")
    return MEM.test_park_added(obj; q_add = params[:q_add], kernel = params[:kernel], bandwidth = bw)
end

"""
    register_teststat_unitroot_coint_ops!()

Register unit-root, bubble, long-memory, cointegration, and structural-break
hypothesis tests under `:teststat`.
"""
function register_teststat_unitroot_coint_ops!()::Nothing
    _tu_reg!("test.adf", :test_adf, _tu_make_adf_like(MEM.test_adf), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:lags, :string; def = "aic", desc = "Lag length (integer or 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags for information-criterion selection.", ukw = :max_lags),
        _tu_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministic specification.", ukw = :trend),
    ]), "Augmented Dickey-Fuller (ADF) unit-root test (Cheung-Lai 1995 finite-sample lag-adjusted CVs; MacKinnon 1996 p-values).", ["test", "unit-root", "adf", "stationarity"])

    _tu_reg!("test.adf-2break", :test_adf_2break, _tu_make_adf_like(MEM.test_adf_2break; has_trim = true, want_dates = true), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :level, ch = ["level", "both"], desc = "Two-break deterministic specification.", ukw = :trend),
        _tu_p(:lags, :string; def = "aic", desc = "Lag length (integer or 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags for IC selection.", ukw = :max_lags),
        _tu_p(:trim, :float; def = 0.10, desc = "Boundary trimming fraction.", ukw = :trim),
    ]), "Two-break endogenous unit-root test (Narayan-Popp / Lumsdaine-Papell).",
        ["test", "unit-root", "adf", "breaks"]; extra_ukw = [:dates])

    _tu_reg!("test.kpss", :test_kpss, _tu_make_bw_unitroot(MEM.test_kpss), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :constant, ch = ["constant", "trend"], desc = "Stationarity null specification.", ukw = :trend),
        _tu_p(:bandwidth, :string; def = "auto", desc = "Newey-West bandwidth ('auto' or integer).", ukw = :bandwidth),
    ]), "KPSS stationarity test (H0: stationary).", ["test", "unit-root", "kpss", "stationarity"])

    _tu_reg!("test.pp", :test_pp, _tu_make_bw_unitroot(MEM.test_pp), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministic specification.", ukw = :trend),
        _tu_p(:bandwidth, :string; def = "auto", desc = "Newey-West bandwidth ('auto' or integer).", ukw = :bandwidth),
    ]), "Phillips-Perron (PP) nonparametric unit-root test (Cheung-Lai 1995 0-lag CVs; MacKinnon 1996 p-values).", ["test", "unit-root", "pp", "stationarity"])

    _tu_reg!("test.za", :test_za, _tu_make_adf_like(MEM.test_za; has_trim = true, has_outlier = true, want_dates = true), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :both, ch = ["constant", "trend", "both"], desc = "Break specification.", ukw = :trend),
        _tu_p(:trim, :float; def = 0.15, desc = "Trimming fraction.", ukw = :trim),
        _tu_p(:lags, :string; def = "aic", desc = "Lag length (integer or 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags.", ukw = :max_lags),
        _tu_p(:outlier, :symbol; def = :io, ch = ["io", "ao"], desc = "Innovational (io) or additive (ao) outlier break.", ukw = :outlier),
    ]), "Zivot-Andrews endogenous one-break unit-root test.", ["test", "unit-root", "za", "breaks"]; extra_ukw = [:dates])

    _tu_reg!("test.ng-perron", :test_ng_perron, _tu_make_adf_like(MEM.test_ng_perron; allow_maic = true), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :constant, ch = ["constant", "trend"], desc = "GLS detrending specification.", ukw = :trend),
        _tu_p(:lags, :string; def = "maic", desc = "Lag length (integer or 'maic', 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags for information-criterion selection.", ukw = :max_lags),
    ]), "Ng-Perron GLS-detrended M-class unit-root test suite.", ["test", "unit-root", "ng-perron"])

    _tu_reg!("test.dfgls", :test_dfgls, _tu_make_adf_like(MEM.test_dfgls; allow_maic = true), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :constant, ch = ["constant", "trend"], desc = "GLS detrending specification.", ukw = :trend),
        _tu_p(:lags, :string; def = "maic", desc = "Lag length (integer or 'maic', 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags.", ukw = :max_lags),
    ]), "Elliott-Rothenberg-Stock DF-GLS unit-root test.", ["test", "unit-root", "dfgls", "ers"])

    _tu_reg!("test.ers", :test_ers, _tu_make_adf_like(MEM.test_ers; allow_maic = true), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :constant, ch = ["constant", "trend"], desc = "GLS detrending specification.", ukw = :trend),
        _tu_p(:lags, :string; def = "maic", desc = "Lag length (integer or 'maic', 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags for information-criterion selection.", ukw = :max_lags),
    ]), "Elliott-Rothenberg-Stock feasible point-optimal P_T unit-root test.", ["test", "unit-root", "ers"])

    _tu_reg!("test.lm-unitroot", :test_lm_unitroot, _tu_make_adf_like(MEM.test_lm_unitroot; has_trim = true, has_breaks = true, want_dates = true), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:breaks, :int; def = 0, desc = "Number of structural breaks (0, 1, or 2).", ukw = :breaks),
        _tu_p(:trend, :symbol; def = :level, ch = ["level", "both"], desc = "Break specification.", ukw = :trend),
        _tu_p(:lags, :string; def = "aic", desc = "Lag length (integer or 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags.", ukw = :max_lags),
        _tu_p(:trim, :float; def = 0.15, desc = "Trimming fraction.", ukw = :trim),
    ]), "Schmidt-Phillips / Lee-Strazicich LM unit-root test with 0-2 breaks.",
        ["test", "unit-root", "lm", "breaks"]; extra_ukw = [:dates])

    _tu_reg!("test.fourier-adf", :test_fourier_adf, _tu_make_adf_like(MEM.test_fourier_adf; has_trim = true, has_fmax = true), vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :constant, ch = ["constant", "trend"], desc = "Deterministic specification.", ukw = :trend),
        _tu_p(:fmax, :int; def = 3, desc = "Maximum Fourier frequency (1..5).", ukw = :fmax),
        _tu_p(:lags, :string; def = "aic", desc = "Lag length (integer or 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum lags.", ukw = :max_lags),
        _tu_p(:trim, :float; def = 0.15, desc = "Trimming fraction.", ukw = :trim),
    ]), "Enders-Lee Fourier-ADF unit-root test for smooth nonlinear breaks.", ["test", "unit-root", "fourier", "adf"])

    _tu_reg!("test.fourier-kpss", :test_fourier_kpss, _handle_fourier_kpss, vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:trend, :symbol; def = :constant, ch = ["constant", "trend"], desc = "Stationarity null specification.", ukw = :trend),
        _tu_p(:fmax, :int; def = 3, desc = "Maximum Fourier frequency (1..3).", ukw = :fmax),
        _tu_p(:bandwidth, :int; desc = "Optional Newey-West bandwidth.", ukw = :bandwidth),
    ]), "Becker-Enders-Lee Fourier-KPSS stationarity test.", ["test", "unit-root", "fourier", "kpss"])

    _tu_reg!("test.hegy", :test_hegy, _handle_hegy, vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:frequency, :int; def = 4, desc = "Seasonal frequency (4=quarterly, 12=monthly).", ukw = :frequency),
        _tu_p(:trend, :symbol; def = :const_trend_seas, ch = ["none", "constant", "const_seas", "const_trend", "const_trend_seas"], desc = "Deterministic terms.", ukw = :trend),
        _tu_p(:lags, :string; def = "auto", desc = "Lag order ('auto', 'aic', 'bic', or integer).", ukw = :lags),
    ]), "HEGY seasonal unit-root test for quarterly or monthly series.", ["test", "unit-root", "seasonal", "hegy"])

    _tu_reg!("test.gph", :test_gph, _handle_gph, vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:n_freq, :string; def = "default", desc = "Fourier frequencies m ('default' or integer >= 2).", ukw = :m),
        _tu_p(:trim, :int; def = 0, desc = "Number of lowest frequencies to trim.", ukw = :trim),
    ]), "Geweke-Porter-Hudak (GPH) log-periodogram long-memory test.", ["test", "long-memory", "gph", "arfima"])

    _tu_reg!("test.local-whittle", :test_local_whittle, _handle_local_whittle, vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:n_freq, :string; def = "default", desc = "Fourier frequencies m ('default' or integer >= 2).", ukw = :m),
        _tu_p(:max_iter, :int; def = 1000, desc = "Maximum optimizer iterations.", ukw = :max_iter),
    ]), "Robinson (1995) semiparametric local Whittle long-memory test.", ["test", "long-memory", "whittle", "arfima"])

    bubble_params = vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:r0, :string; def = "auto", desc = "Minimum window fraction ('auto' or float in (0, 1)).", ukw = :r0),
        _tu_p(:lags, :int; def = 0, desc = "Recursive ADF lag order.", ukw = :lags),
        _tu_p(:n_sim, :int; def = 999, desc = "Monte Carlo / wild-bootstrap replications.", ukw = :n_sim),
        _tu_p(:cv, :symbol; def = :asymptotic, ch = ["asymptotic", "wildboot"], desc = "Critical value method.", ukw = :cv),
    ])
    _tu_reg!("test.sadf", :test_sadf, _tu_make_bubble(MEM.test_sadf), copy(bubble_params),
        "Phillips-Wu-Yu (2011) supremum ADF (SADF) explosive-bubble test.", ["test", "bubble", "sadf", "unit-root"]; extra_ukw = [:rng, :dates])
    _tu_reg!("test.gsadf", :test_gsadf, _tu_make_bubble(MEM.test_gsadf), copy(bubble_params),
        "Phillips-Shi-Yu (2015) generalized sup-ADF (GSADF) bubble test.", ["test", "bubble", "gsadf", "unit-root"]; extra_ukw = [:rng, :dates])

    _tu_reg!("test.variance-ratio", :test_variance_ratio, _handle_variance_ratio, vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:periods, :array_int; def = [2, 4, 8, 16], desc = "Holding periods q.", ukw = :q),
        _tu_p(:method, :symbol; def = :lomackinlay, ch = ["lomackinlay", "wright"], desc = "Variance-ratio test variant.", ukw = :method),
        _tu_p(:n_boot, :int; def = 0, desc = "Wild-bootstrap replications (0=asymptotic).", ukw = :n_boot),
        _tu_p(:robust, :bool; def = true, desc = "Heteroskedasticity-robust variance estimator.", ukw = :robust),
        _tu_p(:boot_weights, :symbol; def = :rademacher, ch = ["rademacher", "normal"], desc = "Wild-bootstrap weight distribution.", ukw = :boot_weights),
    ]), "Lo-MacKinlay / Wright variance-ratio random-walk test.", ["test", "random-walk", "variance-ratio"]; extra_ukw = [:rng])

    _tu_reg!("test.unit-root-summary", :unit_root_summary, _handle_unit_root_summary, vcat(_tu_vec_params(), ParamSpec[
        _tu_p(:tests, :array_string; def = ["adf", "kpss", "pp"], desc = "Battery of unit-root tests to execute.", ukw = :tests),
        _tu_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministic specification (maps 'none' to 'constant' for kpss, za, ng_perron, fourier_adf, and dfgls).", ukw = :trend),
    ]), "Run a combined unit-root test battery and synthesize a stationarity conclusion (ADF/PP: Cheung-Lai 1995 CVs, MacKinnon 1996 p-values; trend=:none falls back to :constant for tests without a no-constant mode).",
        ["test", "unit-root", "summary", "stationarity"]; prod = false, plot = false)

    _tu_reg!("test.stationarity-summary", :stationarity_summary, _handle_stationarity_summary, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated VARModel handle."),
    ], "Check VAR companion-matrix eigenvalues and dynamic stability.", ["test", "var", "stationarity", "stability"]; acc = true)

    _tu_reg!("test.johansen", :test_johansen, _handle_johansen, ParamSpec[
        _tu_p(:data, :path; req = true, desc = "Multivariate time-series dataset."),
        _tu_p(:cols, :array_string; desc = "Optional subset of variable columns."),
        _tu_p(:lags, :int; def = 2, desc = "VAR lag order p >= 1."),
        _tu_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "unrestricted_constant", "trend", "unrestricted_trend"], desc = "Johansen deterministic case.", ukw = :trend),
        _tu_p(:alpha, :float; def = 0.05, desc = "Significance level for rank selection.", ukw = :alpha),
        _tu_p(:cv_source, :symbol; def = :mackinnon, ch = ["mackinnon", "osterwald_lenum"], desc = "Critical value source (mackinnon Gamma or osterwald_lenum tables).", ukw = :cv_source),
    ], "Johansen trace and maximum-eigenvalue cointegration rank test.", ["test", "cointegration", "johansen", "vecm"])

    _tu_reg!("test.engle-granger", :test_engle_granger, _handle_engle_granger, ParamSpec[
        _tu_p(:data, :path; req = true, desc = "Multivariate time-series dataset."),
        _tu_p(:cols, :array_string; desc = "Optional subset of columns."),
        _tu_p(:depvar, :string; req = true, desc = "Dependent variable column name or 1-based index."),
        _tu_p(:indepvars, :array_string; desc = "Cointegrating regressor columns (default: remaining columns)."),
        _tu_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministic specification.", ukw = :trend),
        _tu_p(:lags, :string; def = "aic", desc = "Residual ADF lags (integer or 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum residual ADF lags.", ukw = :max_lags),
    ], "Engle-Granger two-step residual-based cointegration test.", ["test", "cointegration", "engle-granger"])

    _tu_reg!("test.phillips-ouliaris", :test_phillips_ouliaris, _handle_phillips_ouliaris, ParamSpec[
        _tu_p(:data, :path; req = true, desc = "Multivariate time-series dataset."),
        _tu_p(:cols, :array_string; desc = "Optional subset of columns."),
        _tu_p(:depvar, :string; req = true, desc = "Dependent variable column name or 1-based index."),
        _tu_p(:indepvars, :array_string; desc = "Cointegrating regressor columns (default: remaining columns)."),
        _tu_p(:trend, :symbol; def = :constant, ch = ["none", "constant", "trend"], desc = "Deterministic specification.", ukw = :trend),
        _tu_p(:kernel, :symbol; def = :bartlett, ch = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], desc = "HAC kernel for residual long-run variance (bartlett, parzen, qs, quadratic_spectral, tukey_hanning).", ukw = :kernel),
        _tu_p(:bandwidth, :string; def = "auto", desc = "HAC bandwidth ('auto', 'nw', or number).", ukw = :bandwidth),
    ], "Phillips-Ouliaris (1990) Z_t / Z_alpha residual cointegration test.", ["test", "cointegration", "phillips-ouliaris"])

    _tu_reg!("test.gregory-hansen", :test_gregory_hansen, _handle_gregory_hansen, ParamSpec[
        _tu_p(:data, :path; req = true, desc = "Multivariate time-series dataset (col 1 = dependent)."),
        _tu_p(:cols, :array_string; desc = "Optional ordered columns (first = dependent)."),
        _tu_p(:trend, :symbol; def = :const, ch = ["const", "const_trend", "regime_shift"], desc = "Structural shift model.", ukw = :trend),
        _tu_p(:lags, :string; def = "aic", desc = "Residual ADF lags (integer or 'aic', 'bic', 'hqic').", ukw = :lags),
        _tu_p(:max_lags, :int; desc = "Maximum residual ADF lags.", ukw = :max_lags),
        _tu_p(:trim, :float; def = 0.15, desc = "Break-search trimming fraction.", ukw = :trim),
    ], "Gregory-Hansen cointegration test allowing an endogenous regime shift.",
        ["test", "cointegration", "gregory-hansen", "breaks"]; extra_ukw = [:dates])

    _tu_reg!("test.bounds", :test_bounds, _handle_bounds, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated ARDLModel or NARDLModel handle."),
        _tu_p(:case, :int; desc = "Pesaran-Shin-Smith deterministics case (1..5; defaults to model case).", ukw = :case),
        _tu_p(:alpha, :float; def = 0.05, desc = "Significance level (0.10, 0.05, 0.025, or 0.01).", ukw = :alpha),
        _tu_p(:cv_source, :symbol; def = :pss, ch = ["pss", "narayan"], desc = "Critical value table source (pss or narayan).", ukw = :cv_source),
    ], "Pesaran-Shin-Smith (2001) ARDL bounds test for level cointegration.", ["test", "cointegration", "bounds", "ardl"]; acc = true)

    _tu_reg!("test.andrews", :test_andrews, _handle_andrews, ParamSpec[
        _tu_p(:data, :path; req = true, desc = "Regression time-series dataset."),
        _tu_p(:depvar, :string; req = true, desc = "Dependent variable column name or 1-based index."),
        _tu_p(:indepvars, :array_string; desc = "Regressor columns (default: remaining columns)."),
        _tu_p(:intercept, :bool; def = true, desc = "Include intercept column."),
        _tu_p(:test, :symbol; def = :supwald, ch = ["supwald", "suplr", "suplm", "expwald", "explr", "explm", "meanwald", "meanlr", "meanlm"], desc = "Andrews/Andrews-Ploberger statistic.", ukw = :test),
        _tu_p(:trimming, :float; def = 0.15, desc = "Sample boundary trimming fraction.", ukw = :trimming),
    ], "Andrews / Andrews-Ploberger unknown-date structural-break test.", ["test", "breaks", "andrews", "stability"]; extra_ukw = [:dates])

    _tu_reg!("test.bai-perron", :test_bai_perron, _handle_bai_perron, ParamSpec[
        _tu_p(:data, :path; req = true, desc = "Regression time-series dataset."),
        _tu_p(:depvar, :string; req = true, desc = "Dependent variable column name or 1-based index."),
        _tu_p(:indepvars, :array_string; desc = "Regressor columns (default: remaining columns)."),
        _tu_p(:intercept, :bool; def = true, desc = "Include intercept column."),
        _tu_p(:max_breaks, :int; def = 5, desc = "Maximum number of structural breaks.", ukw = :max_breaks),
        _tu_p(:trimming, :float; def = 0.15, desc = "Minimum segment fraction.", ukw = :trimming),
        _tu_p(:criterion, :symbol; def = :bic, ch = ["bic", "lwz"], desc = "Break-count selection criterion.", ukw = :criterion),
        _tu_p(:conf_level, :float; def = 0.68, desc = "Break-date confidence level (macro default 0.68).", ukw = :conf_level),
    ], "Bai-Perron multiple structural-change detection and estimation.", ["test", "breaks", "bai-perron", "stability"]; extra_ukw = [:dates])

    _tu_reg!("test.chow", :test_chow, _handle_chow, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated RegModel handle."),
        _tu_p(:breaks, :array_int; req = true, desc = "Known breakpoint observation index or indices."),
        _tu_p(:type, :symbol; def = :breakpoint, ch = ["breakpoint", "forecast"], desc = "Chow breakpoint or predictive-failure forecast test.", ukw = :type),
        _tu_p(:alpha, :float; def = 0.05, desc = "Significance level.", ukw = :alpha),
    ], "Chow (1960) known-breakpoint or predictive-failure structural stability test.", ["test", "breaks", "chow", "stability"]; acc = true)

    _tu_reg!("test.nyblom", :test_nyblom, _handle_nyblom, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated volatility model handle (ARCH/GARCH/EGARCH/GJR-GARCH)."),
    ], "Nyblom (1989) score-based parameter constancy test for volatility models.", ["test", "stability", "nyblom", "volatility"]; acc = true)

    _tu_reg!("test.hansen-instability", :test_hansen_instability, _handle_hansen_instability, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated CointRegModel handle (FMOLS/DOLS/CCR)."),
    ], "Hansen (1992) L_c cointegrating parameter instability test.", ["test", "cointegration", "stability", "hansen"]; acc = true)

    _tu_reg!("test.cusum", :test_cusum, _handle_cusum, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated RegModel handle."),
        _tu_p(:alpha, :float; def = 0.05, desc = "Significance level.", ukw = :alpha),
    ], "Brown-Durbin-Evans CUSUM recursive-residual parameter stability test.", ["test", "stability", "cusum", "regression"]; acc = true)

    _tu_reg!("test.cusumsq", :test_cusumsq, _handle_cusumsq, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated RegModel handle."),
        _tu_p(:alpha, :float; def = 0.05, desc = "Significance level.", ukw = :alpha),
    ], "Brown-Durbin-Evans CUSUM-of-Squares variance stability test.", ["test", "stability", "cusumsq", "regression"]; acc = true)

    _tu_reg!("test.park-added", :test_park_added, _handle_park_added, ParamSpec[
        _tu_p(:handle, :handle; req = true, desc = "Estimated CointRegModel handle (FMOLS/DOLS/CCR)."),
        _tu_p(:q_add, :int; def = 2, desc = "Number of superfluous polynomial time trends.", ukw = :q_add),
        _tu_p(:kernel, :symbol; def = :bartlett, ch = ["bartlett", "parzen", "qs", "quadratic_spectral", "tukey_hanning"], desc = "HAC kernel for long-run variance (bartlett, parzen, qs, quadratic_spectral, tukey_hanning).", ukw = :kernel),
        _tu_p(:bandwidth, :string; def = "auto", desc = "HAC bandwidth ('auto', 'nw', or number).", ukw = :bandwidth),
    ], "Park (1990/1992) variable-addition test of the cointegration null.", ["test", "cointegration", "park-added"]; acc = true)

    return nothing
end
