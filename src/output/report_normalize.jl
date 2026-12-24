# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _HORIZON_ZERO_RE = r"(?<![A-Za-z0-9_\\])h(\s*=\s*)0(?![0-9])"
const _HORIZON_ONE_RE = r"(?<![A-Za-z0-9_\\])h(\s*=\s*)1(?![0-9])"
const _HORIZON_POS_RE = r"(?<![A-Za-z0-9_\\])h(\s*=\s*)([1-9][0-9]*)(?![0-9])"

function _has_zero_based_horizon_table(obj)::Bool
    Tables.istable(obj) || return false
    return try
        cols = Tables.columns(obj)
        cnames = Tables.columnnames(cols)
        (:horizon in cnames) || return false
        hcol = Tables.getcolumn(cols, :horizon)
        isempty(hcol) && return false
        min_h::Union{Nothing,Int} = nothing
        for h in hcol
            h isa Integer || return false
            hi = Int(h)
            if min_h === nothing || hi < min_h
                min_h = hi
            end
        end
        return min_h === 0
    catch
        false
    end
end

function _is_zero_based_irf_object(obj)::Bool
    obj === nothing && return false
    if obj isa Union{MEM.ImpulseResponse,MEM.BayesianImpulseResponse,MEM.StructuralLP}
        return true
    end
    return _has_zero_based_horizon_table(obj)
end

"""
    normalize_upstream_report(obj, text::AbstractString, backend::Symbol=:text) -> String

Ensure 0-based horizon labels (`h=0`, `h = 0..H-1`) across `:text`, `:latex`, and
`:html` reports on 0-based IRF/LP objects (whose tabular `:horizon` starts at `0`,
such as `ImpulseResponse`, `BayesianImpulseResponse`, `StructuralLP`,
`QuantileImpulseResponse`, `OccBinIRF`, `PolicyCausalEffects`, and
`WoldRepresentation`). Reports that already include `h=0` or `h = 0` (emitted
natively in `MacroEconometricModels` `v2.2.0+`, including `PolicyCausalEffects`
and `WoldRepresentation`) return verbatim; any residual 1-based `h=1` column
headers are shifted to 0-based `h=0`.
"""
function normalize_upstream_report(
    obj,
    text::AbstractString,
    backend::Symbol = :text,
)::String
    s = String(text)
    isempty(s) && return s
    _is_zero_based_irf_object(obj) || return s
    occursin(_HORIZON_ZERO_RE, s) && return s
    occursin(_HORIZON_ONE_RE, s) || return s

    return replace(s, _HORIZON_POS_RE => function (matched)
        m = match(r"^h(\s*=\s*)([1-9][0-9]*)$", matched)
        m === nothing && return matched
        sep = m.captures[1]
        num_str = m.captures[2]
        k = parse(Int, num_str)
        new_num = string(k - 1)
        pad = if backend === :text && sep == "=" && ncodeunits(new_num) < ncodeunits(num_str)
            " "^(ncodeunits(num_str) - ncodeunits(new_num))
        else
            ""
        end
        return pad * "h" * sep * new_num
    end)
end
