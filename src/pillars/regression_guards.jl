# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
    check_design_conditioning(X, col_names, collinearity; op="", max_cond=1e7) -> Union{Nothing,String}

Column-equilibrate design matrix `X` and check its 2-norm condition number via SVD.
Rejects with `FrdcError("model/singular", ...; exit_code=5)` when `cond_eq > max_cond`
and `collinearity === :error`; otherwise emits a `@warn` (routed to `envelope.warnings`)
and returns the warning message. Returns `nothing` when well-conditioned or non-finite.
"""
function check_design_conditioning(
    X::AbstractMatrix{<:Real},
    col_names::AbstractVector{<:AbstractString},
    collinearity::Symbol;
    op::String = "",
    max_cond::Float64 = 1e7,
)::Union{Nothing,String}
    n, k = size(X)
    (n == 0 || k == 0) && return nothing
    all(isfinite, X) || return nothing

    zero_cols = String[]
    cond_eq = Inf
    if n >= k
        X_eq = Matrix{Float64}(undef, n, k)
        for j in 1:k
            col = @view X[:, j]
            c_norm = LinearAlgebra.norm(col)
            if !(c_norm > 0.0)
                push!(zero_cols, j <= length(col_names) ? String(col_names[j]) : "col_$(j)")
            else
                X_eq[:, j] = Float64.(col) ./ c_norm
            end
        end
        if isempty(zero_cols)
            sv = LinearAlgebra.svdvals(X_eq)
            cond_eq = (isempty(sv) || sv[end] <= 0.0) ? Inf : (sv[1] / sv[end])
        end
    end

    if cond_eq > max_cond
        cond_str = isfinite(cond_eq) ? string(round(cond_eq; sigdigits = 4)) : "Inf"
        zero_note = isempty(zero_cols) ? "" : " (zero column(s): $(join(zero_cols, ", ")))"
        if collinearity === :error
            throw(FrdcError(
                "model/singular",
                "Near-singular design matrix (equilibrated cond ≈ $(cond_str) > $(max_cond))$(zero_note); rejected under --collinearity error.";
                exit_code = 5,
                retryable = false,
                field = "collinearity",
                expected = "equilibrated cond(X) <= $(max_cond)",
                got = cond_str,
                fix_hint = "Remove or rescale collinear regressors, or pass --collinearity omit.",
                schema_ref = isempty(op) ? nothing : _schema_ref_for(op),
            ))
        end
        msg = "Near-singular design matrix (equilibrated cond ≈ $(cond_str))$(zero_note); estimates and standard errors may be numerically unstable."
        @warn msg
        return msg
    end
    return nothing
end

"""
    warn_omitted_collinear_terms!(model, term_names; op="") -> Union{Nothing,String}

Emit a `@warn` naming any collinear regressors dropped by an upstream model whose
`omitted` flag vector contains `true` entries (replacing dropped upstream `@info` logs).
"""
function warn_omitted_collinear_terms!(
    model,
    term_names::AbstractVector{<:AbstractString};
    op::String = "",
)::Union{Nothing,String}
    hasproperty(model, :omitted) || return nothing
    om = getproperty(model, :omitted)
    (om isa AbstractVector && any(Bool, om)) || return nothing
    dropped = String[
        (i <= length(term_names) ? String(term_names[i]) : "col_$(i)")
        for (i, flag) in enumerate(om) if Bool(flag)
    ]
    isempty(dropped) && return nothing
    msg = "Omitted collinear regressor(s): $(join(dropped, ", "))."
    @warn msg
    return msg
end

function _rc_guarded_fit(
    fit_fn::Function,
    X::AbstractMatrix{<:Real},
    col_names::AbstractVector{<:AbstractString},
    collinearity::Symbol;
    op::String = "",
    max_cond::Float64 = 1e7,
)
    check_design_conditioning(X, col_names, collinearity; op = op, max_cond = max_cond)
    model = fit_fn()
    warn_omitted_collinear_terms!(model, col_names; op = op)
    return model
end
