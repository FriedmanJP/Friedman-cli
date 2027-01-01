# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Post-estimation determinacy, RNG/narrative forwarding, and multi-equation prediction helpers.

function _pe_supports_rng(fn, obj, argtypes::DataType, explicit::Set{Symbol}, has_slurp::Bool)::Bool
    :rng in explicit && return true
    has_slurp || return false
    if fn === MEM.irf
        return obj isa Union{MEM.FAVARModel,MEM.BayesianFAVARPosterior,MEM.MFVARPosterior,MEM.VECMModel,MEM.LPModel,MEM.SVARModel,MEM.SVECResult,MEM.LanneLuotoGMMResult,MEM.DSGEVARPosterior}
    elseif fn === MEM.fevd
        return obj isa Union{MEM.FAVARModel,MEM.BayesianFAVARPosterior,MEM.MFVARPosterior,MEM.VECMModel,MEM.SVARModel,MEM.SVECResult,MEM.LanneLuotoGMMResult,MEM.DSGEVARPosterior}
    elseif fn === MEM.historical_decomposition
        return obj isa Union{MEM.FAVARModel,MEM.BayesianFAVARPosterior,MEM.MFVARPosterior,MEM.VECMModel,MEM.SVARModel,MEM.SVECResult,MEM.LanneLuotoGMMResult}
    elseif fn === MEM.forecast
        return obj isa Union{MEM.FAVARModel,MEM.QuantileFactorGrid,MEM.MFVARPosterior}
    end
    return false
end

function _pe_q_kw_ok(method::Symbol, k::Symbol, is_bayes::Bool)::Bool
    method === :arias && return (!is_bayes && k === :n_draws)
    method === :narrative && return k === :n_narrative_sims
    return method === :proxy && k === :normalize
end

function _pe_indet_kw(obj, params::Dict{Symbol,Any})::Union{Nothing,Bool}
    val = get(params, :allow_indeterminate, false)
    return (obj isa MEM.DSGESolution || val === true) ? Bool(val) : nothing
end

function _pe_load_system_newdata(ref::AbstractString, ctx::ExecutionContext)::Vector{Matrix{Float64}}
    raw = strip(String(ref))
    parsed = if startswith(raw, "[")
        try
            JSON3.read(raw)
        catch ex
            throw(FrdcError(
                "usage/invalid-type",
                "Failed to parse '--newdata' as JSON array of 2D matrices: $(sprint(showerror, ex))";
                exit_code = 2,
                retryable = true,
                field = "newdata",
                expected = "JSON array of 2D numeric matrices (one per equation)",
            ))
        end
    elseif startswith(raw, "\$") || endswith(lowercase(split(raw, "#")[1]), ".jld2")
        obj = load_handle(raw; ctx = ctx)
        if obj isa AbstractVector && !isempty(obj) && all(x -> x isa AbstractMatrix, obj)
            return Matrix{Float64}[Matrix{Float64}(m) for m in obj]
        end
        throw(FrdcError(
            "data/wrong-kind",
            "Handle '$(raw)' for multi-equation '--newdata' must contain a non-empty vector of numeric matrices.";
            exit_code = 3,
            field = "newdata",
            expected = "non-empty array of 2D numeric matrices",
            got = string(nameof(typeof(obj))),
        ))
    else
        resolved = resolve_confined_path(raw, ctx)
        isfile(resolved) || _throw_input_not_found(raw, resolved; param_field = "newdata")
        if lowercase(splitext(resolved)[2]) == ".json"
            try
                JSON3.read(read(resolved, String))
            catch ex
                throw(FrdcError(
                    "usage/invalid-type",
                    "Failed to parse JSON file '$(resolved)' for '--newdata': $(sprint(showerror, ex))";
                    exit_code = 2,
                    retryable = true,
                    field = "newdata",
                    expected = "JSON array of 2D numeric matrices (one per equation)",
                ))
            end
        else
            throw(FrdcError(
                "usage/invalid-type",
                "Multi-equation predict '--newdata' expects a JSON array of 2D numeric matrices (one per equation), or a .json/.jld2 source.";
                exit_code = 2,
                retryable = true,
                field = "newdata",
                expected = "[[[...]], [[...]]]",
                got = raw,
            ))
        end
    end

    if !(parsed isa AbstractVector) || isempty(parsed) || !all(el -> el isa AbstractVector && !isempty(el) && el[1] isa AbstractVector, parsed)
        throw(FrdcError(
            "usage/invalid-type",
            "Multi-equation predict '--newdata' must be a non-empty JSON array of 2D numeric matrices (one per equation).";
            exit_code = 2,
            retryable = true,
            field = "newdata",
            expected = "[[[...]], [[...]]]",
        ))
    end
    return Matrix{Float64}[
        _parse_json_2d_matrix(el; field = "newdata[$(i)]", error_code = "usage/invalid-type", exit_code = 2)
        for (i, el) in enumerate(parsed)
    ]
end

# --- Fail-closed enum & per-handle-type post-estimation validation (#446, Class A) ---

const _PE_ID_METHODS = String[
    "cholesky", "long_run", "sign", "narrative",
    "fastica", "jade", "sobi", "dcov", "hsic", "cvm",
    "student_t", "mixture_normal", "mixture_normal_asym", "pml", "skew_normal", "nongaussian_ml", "lms",
    "gmm_moments", "lewis_tvv", "sv_em",
    "markov_switching", "garch", "smooth_transition", "external_volatility",
    "arias", "uhlig", "proxy", "ab", "svar", "max_share", "svec",
]
const _PE_IRF_METHODS = vcat(_PE_ID_METHODS, String["oirf", "girf", "analytical", "simulation", "dsge_qr"])
const _PE_IRF_CI_METHODS = String["none", "bootstrap", "theoretical", "analytical", "credible"]
const _PE_IRF_REGIMES = String["both", "expansion", "recession", "difference"]
const _PE_FEVD_METHODS = vcat(_PE_ID_METHODS, String["dsge_qr", "r2", "lp_a", "lp_b"])
const _PE_FEVD_CI_METHODS = String["none"]
const _PE_HD_METHODS = vcat(_PE_ID_METHODS, String["dsge_qr"])
const _PE_HD_CI_METHODS = String["none", "bootstrap"]
const _PE_FC_METHODS = String["ar", "one_sided", "spectral"]
const _PE_FC_CI_METHODS = String["none", "bootstrap", "analytic", "analytical", "theoretical", "simulation"]
const _PE_PREDICT_KINDS = String["auto", "conditional", "unconditional"]
const _PE_RESID_KINDS = String["response", "pearson", "deviance"]

const _PE_DSGEVAR_METHODS = vcat(String["dsge_qr"], _PE_ID_METHODS)

function _pe_check_enum_for_handle(
    op_id::String,
    field::String,
    val,
    global_choices::Vector{String},
    handle_choices::Vector{String},
    tname::String;
    extra_ctx::String = "",
)::Nothing
    val === nothing && return nothing
    sval = string(val)
    flag = "--" * replace(field, "_" => "-")
    sref = "frdc://schema/$(op_id)"
    if !(sval in global_choices)
        exp_g = join(global_choices, ", ")
        nearest = _nearest_candidate(sval, global_choices)
        pval = nearest === nothing ? global_choices[1] : nearest
        throw(FrdcError(
            "usage/invalid-choice",
            "Invalid value '$(sval)' for parameter '$(field)' ($(flag)) in '$(op_id)'.";
            exit_code = 2,
            field = field,
            expected = exp_g,
            got = sval,
            fix_hint = nearest === nothing ?
                "Allowed values: $(exp_g)." :
                "Did you mean '$(nearest)'? Allowed values: $(exp_g).",
            suggested_patch = Dict{String,Any}[
                Dict{String,Any}("op" => "replace", "path" => "/params/$(json_pointer_escape(field))", "value" => pval),
            ],
            schema_ref = sref,
        ))
    end
    if !(sval in handle_choices)
        exp_h = isempty(handle_choices) ? "(not supported)" : join(handle_choices, ", ")
        ctx_msg = isempty(extra_ctx) ? tname : "$(tname) $(extra_ctx)"
        throw(FrdcError(
            "spec/unsupported-model",
            "'$(flag) $(sval)' is not supported for $(ctx_msg); valid choices for this handle: $(exp_h).";
            exit_code = 4,
            field = field,
            expected = exp_h,
            got = sval,
            fix_hint = isempty(handle_choices) ?
                "Omit $(flag) when calling $(op_id) on $(tname)." :
                "Use one of: $(exp_h) for $(ctx_msg).",
            schema_ref = sref,
        ))
    end
    return nothing
end

function _pe_irf_allowed_methods(obj)::Vector{String}
    obj isa MEM.PVARModel && return String["oirf", "girf"]
    obj isa Union{MEM.QuantileVARModel,MEM.QuantileFAVAR,MEM.VBQuantileFAVARPosterior} && return String["analytical", "simulation"]
    obj isa MEM.DSGEVARPosterior && return _PE_DSGEVAR_METHODS
    obj isa Union{MEM.VARModel,MEM.VECMModel,MEM.FAVARModel,MEM.BVARPosterior,MEM.BayesianFAVARPosterior,MEM.MFVARPosterior} && return _PE_ID_METHODS
    return String[]
end

function _pe_irf_allowed_ci_methods(obj, eff_method::Union{Nothing,Symbol}, space::Union{Nothing,Symbol}, norm_sym::Union{Nothing,Symbol}, stationary_only::Bool)::Tuple{Vector{String},String}
    if obj isa MEM.LPModel
        return (String["analytical", "bootstrap"], "")
    elseif obj isa MEM.SVECResult
        return (String["none"], "")
    elseif obj isa MEM.VECMModel
        m = eff_method === nothing ? :cholesky : eff_method
        (m === :svec || m === :long_run) && return (String["none"], "with '--method $(m)'")
        if m === :cholesky && !stationary_only && norm_sym !== :unit_effect
            return (String["none", "bootstrap", "theoretical"], "")
        end
        ctx = m !== :cholesky ? "with '--method $(m)'" : (stationary_only ? "with stationary_only=true" : "with '--normalize unit_effect'")
        return (String["none", "bootstrap"], ctx)
    elseif obj isa Union{MEM.VARModel,MEM.FAVARModel}
        m = eff_method === nothing ? :cholesky : eff_method
        if m === :cholesky && !stationary_only && norm_sym !== :unit_effect
            return (String["none", "bootstrap", "theoretical"], "")
        end
        ctx = m !== :cholesky ? "with '--method $(m)'" : (stationary_only ? "with stationary_only=true" : "with '--normalize unit_effect'")
        return (String["none", "bootstrap"], ctx)
    elseif obj isa Union{MEM.SVARModel,MEM.LanneLuotoGMMResult,MEM.PVARModel,MEM.QuantileVARModel,MEM.QuantileFAVAR}
        return (String["none", "bootstrap"], "")
    elseif obj isa MEM.VBQuantileFAVARPosterior
        return (String["none", "bootstrap", "credible"], "")
    elseif obj isa MEM.StructuralDFM
        return space === :factor ? (String["none"], "with '--space factor'") : (String["none", "bootstrap"], "")
    end
    return (String["none"], "")
end

function _pe_validate_irf_options!(obj, eff_method::Union{Nothing,Symbol}, params::Dict{Symbol,Any}, cands::Vector{Pair{Symbol,Any}})::Nothing
    tname = string(nameof(typeof(obj)))
    if eff_method !== nothing
        _pe_check_enum_for_handle("irf", "method", eff_method, _PE_IRF_METHODS, _pe_irf_allowed_methods(obj), tname)
    end
    if params[:regime] !== nothing
        allowed_reg = obj isa MEM.StateLPModel ? _PE_IRF_REGIMES : String[]
        _pe_check_enum_for_handle("irf", "regime", params[:regime], _PE_IRF_REGIMES, allowed_reg, tname)
    end
    if params[:ci_method] !== nothing
        stat_only = false
        for (ck, cv) in cands
            ck === :stationary_only && cv === true && (stat_only = true)
        end
        allowed_ci, ctx_note = _pe_irf_allowed_ci_methods(obj, eff_method, params[:space], params[:normalize], stat_only)
        _pe_check_enum_for_handle("irf", "ci_method", params[:ci_method], _PE_IRF_CI_METHODS, allowed_ci, tname; extra_ctx = ctx_note)
    end
    return nothing
end

function _pe_fevd_normalize(gen::Bool, raw_norm)
    raw_norm === nothing && return nothing
    low = lowercase(strip(string(raw_norm)))
    if gen
        low in ("true", "1", "yes") && return true
        low in ("false", "0", "no") && return false
        throw(FrdcError(
            "usage/invalid-choice",
            "Invalid value '$(raw_norm)' for '--normalize' with '--generalized' FEVD.";
            exit_code = 2, field = "normalize", expected = "true, false", got = string(raw_norm),
            fix_hint = "For --generalized FEVD, pass --normalize true or --normalize false.",
            schema_ref = "frdc://schema/fevd",
        ))
    end
    if !(low in ("unit_variance", "unit_effect"))
        nearest = _nearest_candidate(low, String["unit_variance", "unit_effect"])
        pval = nearest === nothing ? "unit_variance" : nearest
        throw(FrdcError(
            "usage/invalid-choice",
            "Invalid value '$(raw_norm)' for '--normalize' in 'fevd'.";
            exit_code = 2, field = "normalize", expected = "unit_variance, unit_effect", got = string(raw_norm),
            fix_hint = nearest === nothing ? "Allowed values: unit_variance, unit_effect." : "Did you mean '$(nearest)'? Allowed values: unit_variance, unit_effect.",
            suggested_patch = Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/normalize", "value" => pval)],
            schema_ref = "frdc://schema/fevd",
        ))
    end
    return Symbol(low)
end

function _pe_validate_fevd_options!(obj, gen::Bool, params::Dict{Symbol,Any})::Nothing
    tname = string(nameof(typeof(obj)))
    if params[:method] !== nothing
        allowed_m = if gen
            String[]
        elseif obj isa MEM.StructuralLP
            String["r2", "lp_a", "lp_b"]
        elseif obj isa MEM.DSGEVARPosterior
            _PE_DSGEVAR_METHODS
        elseif obj isa Union{MEM.VARModel,MEM.VECMModel,MEM.FAVARModel,MEM.BVARPosterior,MEM.BayesianFAVARPosterior,MEM.MFVARPosterior}
            _PE_ID_METHODS
        else
            String[]
        end
        _pe_check_enum_for_handle("fevd", "method", params[:method], _PE_FEVD_METHODS, allowed_m, tname; extra_ctx = gen ? "with '--generalized'" : "")
    end
    if params[:ci_method] !== nothing
        _pe_check_enum_for_handle("fevd", "ci_method", params[:ci_method], _PE_FEVD_CI_METHODS, String["none"], tname)
    end
    return nothing
end

function _pe_validate_hd_options!(obj, params::Dict{Symbol,Any})::Nothing
    tname = string(nameof(typeof(obj)))
    if params[:method] !== nothing
        allowed_m = if obj isa MEM.DSGEVARPosterior
            _PE_DSGEVAR_METHODS
        elseif obj isa Union{MEM.VARModel,MEM.VECMModel,MEM.FAVARModel,MEM.BVARPosterior,MEM.BayesianFAVARPosterior,MEM.MFVARPosterior}
            _PE_ID_METHODS
        else
            String[]
        end
        _pe_check_enum_for_handle("hd", "method", params[:method], _PE_HD_METHODS, allowed_m, tname)
    end
    if params[:ci_method] !== nothing
        allowed_ci = obj isa MEM.SVARModel ? String["none", "bootstrap"] : String["none"]
        _pe_check_enum_for_handle("hd", "ci_method", params[:ci_method], _PE_HD_CI_METHODS, allowed_ci, tname)
    end
    return nothing
end

function _pe_fc_allowed_ci_methods(obj)::Vector{String}
    obj isa Union{MEM.VARModel,MEM.FAVARModel} && return String["none", "bootstrap", "analytic"]
    obj isa Union{MEM.LPModel,MEM.StructuralLP} && return String["none", "bootstrap", "analytical"]
    obj isa MEM.VECMModel && return String["none", "bootstrap", "simulation"]
    obj isa MEM.DynamicFactorModel && return String["none", "theoretical", "bootstrap", "simulation"]
    obj isa Union{MEM.GeneralizedDynamicFactorModel,MEM.CointegratedGDFM,MEM.FactorModel} && return String["none", "theoretical", "bootstrap"]
    obj isa Union{MEM.QuantileFactorModel,MEM.QuantileFactorGrid,MEM.StructuralDFM} && return String["none", "bootstrap"]
    return String["none"]
end

function _pe_validate_forecast_options!(obj, params::Dict{Symbol,Any})::Nothing
    tname = string(nameof(typeof(obj)))
    if params[:ci_method] !== nothing
        _pe_check_enum_for_handle("forecast.run", "ci_method", params[:ci_method], _PE_FC_CI_METHODS, _pe_fc_allowed_ci_methods(obj), tname)
    end
    if params[:method] !== nothing
        allowed_m = obj isa MEM.GeneralizedDynamicFactorModel ? _PE_FC_METHODS : String[]
        _pe_check_enum_for_handle("forecast.run", "method", params[:method], _PE_FC_METHODS, allowed_m, tname)
    end
    return nothing
end

function _pe_validate_predict_options!(obj, params::Dict{Symbol,Any})::Nothing
    if params[:kind] !== nothing
        allowed_k = obj isa MEM.RILogitModel ? _PE_PREDICT_KINDS : String[]
        _pe_check_enum_for_handle("predict", "kind", params[:kind], _PE_PREDICT_KINDS, allowed_k, string(nameof(typeof(obj))))
    end
    return nothing
end

function _pe_validate_residuals_options!(obj, params::Dict{Symbol,Any})::Nothing
    if params[:kind] !== nothing
        allowed_k = if obj isa Union{MEM.OrderedLogitModel,MEM.OrderedProbitModel,MEM.MultinomialLogitModel}
            _PE_RESID_KINDS
        elseif obj isa MEM.RILogitModel
            String["response"]
        else
            String[]
        end
        _pe_check_enum_for_handle("residuals", "kind", params[:kind], _PE_RESID_KINDS, allowed_k, string(nameof(typeof(obj))))
    end
    return nothing
end
