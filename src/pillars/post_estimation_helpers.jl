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
