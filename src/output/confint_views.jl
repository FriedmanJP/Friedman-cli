# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _DEFAULT_CLI_COEF_CONF_LEVEL = 0.95
const _COEF_TABLE_REQUIRED_COLS = (:estimate, :std_error, :ci_lower, :ci_upper)
const _REPORT_CONF_LEVEL_CACHE = Base.Lockable(Dict{DataType,Bool}(), ReentrantLock())

function _report_supports_conf_level(::Type{T})::Bool where {T}
    cached = lock(_REPORT_CONF_LEVEL_CACHE) do tbl
        get(tbl, T, nothing)
    end
    cached !== nothing && return cached

    supported = false
    if hasmethod(MEM.report, Tuple{IO,T})
        try
            m = which(MEM.report, Tuple{IO,T})
            kws = Base.kwarg_decl(m)
            supported = (:conf_level in kws) || any(k -> endswith(string(k), "..."), kws)
        catch
            supported = false
        end
    end
    lock(_REPORT_CONF_LEVEL_CACHE) do tbl
        tbl[T] = supported
    end
    return supported
end

function _is_excluded_from_default_coef_ci(obj)::Bool
    obj === nothing && return true
    obj isa Union{Number,AbstractString,Symbol,Bool,Dates.AbstractTime,AbstractArray,AbstractDict,NamedTuple,Tuple} && return true
    obj isa Union{
        MEM.ImpulseResponse,
        MEM.BayesianImpulseResponse,
        MEM.LPImpulseResponse,
        MEM.StructuralLP,
        MEM.AbstractForecastResult,
        MEM.BVARPosterior,
        MEM.BayesianFAVARPosterior,
        MEM.MFVARPosterior,
        MEM.TVPVARPosterior,
        MEM.DSGEVARPosterior,
        MEM.BayesianDSGE,
    } && return true
    # Preserve explicit estimation-time confidence levels stored on causal/derived results
    obj isa Union{
        MEM.DIDResult,
        MEM.EventStudyLP,
        MEM.LPDiDResult,
        MEM.RDDResult,
        MEM.MarginalEffects,
        MEM.MultinomialMarginalEffects,
        MEM.OddsRatio,
        MEM.ThresholdModel,
        MEM.MIPooledModel,
    } && return true
    return false
end

function _table_column_names(obj)::Union{Nothing,Tuple{Vararg{Symbol}}}
    Tables.istable(obj) || return nothing
    return try
        sch = Tables.schema(obj)
        if sch !== nothing
            return Tuple(Symbol(n) for n in sch.names)
        end
        cols = Tables.columns(obj)
        return Tuple(Symbol(n) for n in Tables.columnnames(cols))
    catch
        nothing
    end
end

"""
    default_coef_conf_level(obj) -> Union{Nothing,Float64}

Return `0.95` for frequentist coefficient-table models that support `MEM.confint`
and expose `(:estimate, :std_error, :ci_lower, :ci_upper)` via `Tables.jl`
(such as `VARModel`, `RegModel`, `PanelRegModel`, `RobustRegModel`,
`QuantileRegModel`, `TruncRegModel`, `TobitModel`, `LogitModel`, etc.), and
`nothing` for IRFs, forecasts, Bayesian posteriors, stored-level causal results,
and non-coefficient tables.
"""
function default_coef_conf_level(obj)::Union{Nothing,Float64}
    _is_excluded_from_default_coef_ci(obj) && return nothing
    _report_supports_conf_level(typeof(obj)) || return nothing
    hasmethod(MEM.confint, Tuple{typeof(obj)}) || return nothing
    cnames = _table_column_names(obj)
    cnames === nothing && return nothing
    for req in _COEF_TABLE_REQUIRED_COLS
        (req in cnames) || return nothing
    end
    return _DEFAULT_CLI_COEF_CONF_LEVEL
end

function effective_coef_conf_level(obj, conf_level::Union{Nothing,Real})::Union{Nothing,Float64}
    conf_level !== nothing && return _validate_cli_conf_level(conf_level)
    d = default_coef_conf_level(obj)
    d !== nothing && return d
    if isdefined(MEM, :default_ci_level)
        lv = try
            Float64(MEM.default_ci_level(obj))
        catch
            NaN
        end
        (isfinite(lv) && 0.0 < lv < 1.0) && return lv
    end
    return nothing
end

function _validate_cli_conf_level(level::Real)::Float64
    if level isa Bool
        throw(FrdcError(
            "usage/invalid-type",
            "Confidence level must be a real number in (0, 1), got Bool ($(level)).";
            exit_code = 2,
            retryable = true,
            field = "conf_level",
            expected = "float in (0, 1)",
            got = string(level),
        ))
    end
    lv = Float64(level)
    if !isfinite(lv) || !(0.0 < lv < 1.0)
        throw(FrdcError(
            "usage/out-of-range",
            "Confidence level must lie strictly in (0, 1), got $(level).";
            exit_code = 2,
            retryable = true,
            field = "conf_level",
            expected = "0 < conf_level < 1",
            got = string(level),
        ))
    end
    return lv
end

function _replace_ci_columns(ct::NamedTuple, lo::Vector{Float64}, hi::Vector{Float64})::NamedTuple
    cnames = keys(ct)
    vecs = Tuple(
        k === :ci_lower ? lo : (k === :ci_upper ? hi : getfield(ct, k))
        for k in cnames
    )
    return NamedTuple{cnames}(vecs)
end

"""
    reconcile_table_confint(obj, ct::NamedTuple, conf_level::Union{Nothing,Real}) -> NamedTuple

Reconcile `ci_lower` and `ci_upper` columns in a `Tables.jl` coefficient table `ct`
to `eff_conf = something(conf_level, default_coef_conf_level(obj))` so JSON tables
match `eff_conf` (`0.95` default on frequentist models, or an explicit `--conf-level`)
to full `Float64` precision.
"""
function reconcile_table_confint(
    obj,
    ct::NamedTuple,
    conf_level::Union{Nothing,Real},
)::NamedTuple
    eff_raw = conf_level !== nothing ? conf_level : default_coef_conf_level(obj)
    eff_raw === nothing && return ct

    cnames = keys(ct)
    isempty(cnames) && return ct
    (:ci_lower in cnames && :ci_upper in cnames) || return ct

    lv = _validate_cli_conf_level(eff_raw)
    nrows = length(getfield(ct, first(cnames)))
    nrows == 0 && return ct

    # Prefer MEM.coef_table when upstream _coef_nt supports `level` so row ordering
    # (e.g. PVARModel row-major) and auxiliary rows (e.g. sigma/alpha on Tobit/TruncReg/NegBin)
    # match the exact table schema to full Float64 precision.
    if isdefined(MEM, :coef_table) &&
       ((isdefined(MEM, :_coef_nt) && hasmethod(MEM._coef_nt, Tuple{typeof(obj)}, (:level,))) ||
        (obj isa MEM.QuantileFactorPanelModel))
        ct_lv = try
            MEM.coef_table(obj; conf_level = lv)
        catch
            nothing
        end
        if ct_lv isa NamedTuple &&
           keys(ct_lv) == cnames &&
           length(getfield(ct_lv, :ci_lower)) == nrows &&
           length(getfield(ct_lv, :ci_upper)) == nrows
            lo = Float64[(x === missing || x === nothing) ? NaN : Float64(x) for x in getfield(ct_lv, :ci_lower)]
            hi = Float64[(x === missing || x === nothing) ? NaN : Float64(x) for x in getfield(ct_lv, :ci_upper)]
            return _replace_ci_columns(ct, lo, hi)
        end
    end

    if hasmethod(MEM.confint, Tuple{typeof(obj)})
        ci_mat = try
            MEM.confint(obj; level = lv)
        catch
            nothing
        end
        if ci_mat isa AbstractMatrix && size(ci_mat, 2) == 2 && size(ci_mat, 1) == nrows
            lo = Float64[(ci_mat[i, 1] === missing || ci_mat[i, 1] === nothing) ? NaN : Float64(ci_mat[i, 1]) for i in 1:nrows]
            hi = Float64[(ci_mat[i, 2] === missing || ci_mat[i, 2] === nothing) ? NaN : Float64(ci_mat[i, 2]) for i in 1:nrows]
            return _replace_ci_columns(ct, lo, hi)
        end
    end

    if conf_level !== nothing
        @warn "Confidence level $(lv) is not supported for $(nameof(typeof(obj))); retaining native table intervals."
    end
    return ct
end
