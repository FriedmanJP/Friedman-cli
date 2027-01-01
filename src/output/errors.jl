# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _OPTIONAL_WEAKDEPS = ("NonlinearSolve", "Ipopt", "PATHSolver", "XLSX", "ZipFile")
const _DEFAULT_QUICKREF_SCHEMA_REF = "frdc://docs/quickref"

"""
    FrdcError <: Exception

Structured, machine-actionable CLI and engine error carrying canonical error code,
deterministic exit code, self-healing hints, and optional RFC 6902 patch suggestions.
"""
struct FrdcError <: Exception
    code::String
    exit_code::Int
    message::String
    retryable::Bool
    fixable_by_args::Bool
    mems_exception::Union{Nothing,String}
    field::Union{Nothing,String}
    expected::Union{Nothing,String}
    got::Union{Nothing,String}
    fix_hint::Union{Nothing,String}
    suggested_patch::Union{Nothing,Vector{Dict{String,Any}}}
    schema_ref::Union{Nothing,String}
end

"""
    exit_code_for(code::AbstractString) -> Int

Map a namespaced error code (`usage/*`, `data/*`, `spec/*`, `model/*`, `env/*`) to
its deterministic CLI exit code via [`error_policy`](@ref).
"""
function exit_code_for(code::AbstractString)::Int
    return error_policy(code).exit_code
end

function _opt_str(x::Union{Nothing,AbstractString})::Union{Nothing,String}
    return x === nothing ? nothing : String(x)
end

function FrdcError(
    code::AbstractString,
    message::AbstractString;
    exit_code::Int = error_policy(code).exit_code,
    retryable::Bool = false,
    fixable_by_args::Bool = false,
    mems_exception::Union{Nothing,AbstractString} = nothing,
    field::Union{Nothing,AbstractString} = nothing,
    expected::Union{Nothing,AbstractString} = nothing,
    got::Union{Nothing,AbstractString} = nothing,
    fix_hint::Union{Nothing,AbstractString} = nothing,
    suggested_patch::Union{Nothing,Vector{Dict{String,Any}}} = nothing,
    schema_ref::Union{Nothing,AbstractString} = nothing,
)
    pol = error_policy(code)
    return FrdcError(
        String(code),
        pol.exit_code,
        String(message),
        pol.retryable,
        pol.fixable_by_args,
        _opt_str(mems_exception),
        _opt_str(field),
        _opt_str(expected),
        _opt_str(got),
        _opt_str(fix_hint),
        suggested_patch,
        _opt_str(schema_ref),
    )
end

function Base.showerror(io::IO, e::FrdcError)
    print(io, "FrdcError [", e.code, ", exit=", e.exit_code, "]: ", e.message)
    if e.fix_hint !== nothing && !isempty(e.fix_hint)
        print(io, " (hint: ", e.fix_hint, ")")
    end
    return nothing
end

function _extract_exc_message(ex)::String
    if hasproperty(ex, :msg)
        m = getproperty(ex, :msg)
        if m isa AbstractString && !isempty(m)
            return String(m)
        end
    end
    return sprint(showerror, ex)
end

function _schema_ref_for(op::Union{Nothing,AbstractString})::String
    if op !== nothing
        s = strip(String(op))
        if !isempty(s) && get_op(s) !== nothing
            return "frdc://schema/" * s
        end
    end
    return _DEFAULT_QUICKREF_SCHEMA_REF
end

function _strip_internal_exc_prefix(msg::AbstractString)::String
    return replace(String(msg), r"^_validate_data:\s*" => "")
end

function _spec_error_fix_hint(msg::AbstractString, fld::Union{Nothing,String})::String
    low_msg = lowercase(String(msg))
    low_fld = fld === nothing ? "" : lowercase(fld)
    if (occursin("@parameters", low_msg) || occursin("@parameters", low_fld) ||
        occursin("@observe", low_msg) || occursin("@observe", low_fld)) &&
       (occursin("comma", low_msg) || occursin("tuple assignment", low_msg))
        return "Comma-separated assignments in @parameters/@observe parse as Julia tuple assignment. Use space-separated '@parameters a = 1.0 b = 2.0' or a '@parameters begin ... end' block."
    elseif occursin("e_expect", low_msg) || occursin("e_expect", low_fld)
        return "Use Unicode '𝔼[...]' in Mode B .jl DSL files (for example '𝔼[y[t+1]]'), or use Mode A JSON (--spec) where 'E_expect(...)' is supported."
    end
    return "Review model specification, lag order, sample size, and parameter bounds."
end

function _match_optional_weakdep(msg::AbstractString)::Union{Nothing,String}
    low = lowercase(String(msg))
    for dep in _OPTIONAL_WEAKDEPS
        if occursin(lowercase(dep), low)
            return dep
        end
    end
    return nothing
end

"""
    error_exit_class(::Type{<:MEM.MacroModelError}) -> Int

Return the deterministic exit code class for a `MacroEconometricModels.MacroModelError` subtype.
"""
function error_exit_class(::Type{T})::Int where {T<:MEM.MacroModelError}
    T <: MEM.DataValidationError && return 3
    T <: MEM.SerializationError && return 3
    T <: MEM.SpecificationError && return 4
    T <: MEM.ConvergenceError && return 5
    T <: MEM.IdentificationError && return 5
    T <: MEM.SingularSystemError && return 5
    T <: MEM.DSGESolveError && return 5
    T <: MEM.StochasticSingularityError && return 5
    return 5
end

"""
    map_exception(ex; op=nothing) -> FrdcError

Convert any Julia or `MacroEconometricModels.MacroModelError` exception into a typed
`FrdcError` with deterministic exit code, retryability flag, and self-healing hints.
"""
function map_exception(ex; op::Union{Nothing,AbstractString} = nothing)::FrdcError
    ex isa FrdcError && return ex
    sref = _schema_ref_for(op)

    if ex isa MEM.DataValidationError
        cols = hasproperty(ex, :columns) ? getproperty(ex, :columns) : nothing
        fld = (cols !== nothing && !isempty(cols)) ? join(string.(cols), ",") : nothing
        nmiss = hasproperty(ex, :n_missing) ? getproperty(ex, :n_missing) : nothing
        got_s = nmiss !== nothing ? "n_missing=$(nmiss)" : nothing
        return FrdcError(
            "data/validation",
            _strip_internal_exc_prefix(_extract_exc_message(ex));
            exit_code = 3,
            retryable = false,
            mems_exception = "DataValidationError",
            field = fld,
            expected = "complete finite observations",
            got = got_s,
            fix_hint = "Clean missing or non-finite values before estimation (for example via data.dropna or data.fix).",
            schema_ref = sref,
        )
    elseif ex isa MEM.SerializationError
        return FrdcError(
            "data/serialization",
            _extract_exc_message(ex);
            exit_code = 3,
            retryable = false,
            mems_exception = "SerializationError",
            fix_hint = "Verify the .jld2 handle file integrity and format version 2, or re-save the handle.",
            schema_ref = sref,
        )
    elseif ex isa MEM.SpecificationError
        ctx_val = hasproperty(ex, :context) ? getproperty(ex, :context) : nothing
        fld = (ctx_val !== nothing && !isempty(string(ctx_val))) ? string(ctx_val) : nothing
        msg = _extract_exc_message(ex)
        return FrdcError(
            "spec/invalid",
            msg;
            exit_code = 4,
            retryable = true,
            mems_exception = "SpecificationError",
            field = fld,
            fix_hint = _spec_error_fix_hint(msg, fld),
            schema_ref = sref,
        )
    elseif ex isa MEM.ConvergenceError
        max_it = hasproperty(ex, :max_iter) ? getproperty(ex, :max_iter) : nothing
        iters = hasproperty(ex, :iters) ? getproperty(ex, :iters) : nothing
        resid = hasproperty(ex, :residual) ? getproperty(ex, :residual) : nothing
        tol = hasproperty(ex, :tol) ? getproperty(ex, :tol) : nothing
        next_iter = (max_it isa Integer && max_it > 1000) ? Int(max_it) * 2 : 2000
        op_str = op === nothing ? "" : strip(String(op))
        patch = if op_str in ("structural.solve",)
            Dict{String,Any}[Dict{String,Any}("op" => "add", "path" => "/params/solver_opts/max_iter", "value" => next_iter)]
        elseif !isempty(op_str)
            spec = get_op(op_str)
            if spec !== nothing && any(p -> p.name == :max_iter, spec.params)
                Dict{String,Any}[Dict{String,Any}("op" => "add", "path" => "/params/max_iter", "value" => next_iter)]
            else
                nothing
            end
        else
            nothing
        end
        hint = if op_str in ("structural.solve",)
            "Increase solver_opts.max_iter, relax tolerance, or adjust starting values."
        elseif patch !== nothing
            "Increase --max-iter, relax tolerance, or adjust starting values."
        else
            "Adjust model specification, lag order, sample size, or estimation options to achieve convergence."
        end
        exp_s = tol !== nothing ? "residual <= $(tol)" : nothing
        got_s = (resid !== nothing && iters !== nothing) ? "residual=$(resid) at iter=$(iters)" : nothing
        return FrdcError(
            "model/convergence",
            _extract_exc_message(ex);
            exit_code = 5,
            retryable = true,
            mems_exception = "ConvergenceError",
            expected = exp_s,
            got = got_s,
            fix_hint = hint,
            suggested_patch = patch,
            schema_ref = sref,
        )
    elseif ex isa MEM.IdentificationError
        rk = hasproperty(ex, :rank) ? getproperty(ex, :rank) : nothing
        req_rk = hasproperty(ex, :required_rank) ? getproperty(ex, :required_rank) : nothing
        return FrdcError(
            "model/identification",
            _extract_exc_message(ex);
            exit_code = 5,
            retryable = true,
            mems_exception = "IdentificationError",
            expected = req_rk !== nothing ? "rank >= $(req_rk)" : nothing,
            got = rk !== nothing ? "rank = $(rk)" : nothing,
            fix_hint = "Verify structural identification restrictions, instruments, or parameter rank conditions.",
            schema_ref = sref,
        )
    elseif ex isa MEM.SingularSystemError
        cvars = hasproperty(ex, :collinear_vars) ? getproperty(ex, :collinear_vars) : nothing
        fld = (cvars !== nothing && !isempty(cvars)) ? join(string.(cvars), ",") : nothing
        cnd = hasproperty(ex, :cond) ? getproperty(ex, :cond) : nothing
        return FrdcError(
            "model/singular",
            _extract_exc_message(ex);
            exit_code = 5,
            retryable = true,
            mems_exception = "SingularSystemError",
            field = fld,
            got = cnd !== nothing ? "cond=$(cnd)" : nothing,
            fix_hint = "Remove collinear variables, reduce lag order, or apply regularization.",
            schema_ref = sref,
        )
    elseif ex isa MEM.DSGESolveError
        msg = _extract_exc_message(ex)
        low_msg = lowercase(msg)
        hint = if occursin("allow_indeterminate", low_msg) || occursin("non-determinate", low_msg) || occursin("indeterminate", low_msg)
            "Equilibrium is non-determinate under Blanchard-Kahn conditions. Recalibrate policy parameters (e.g., Taylor principle) to restore determinacy, or pass --allow-indeterminate (or solver_opts.allow_indeterminate=true for 1st-order solves) to evaluate the particular QZ solution."
        else
            "Check steady-state calibration, Blanchard-Kahn determinacy conditions, or solver settings."
        end
        return FrdcError(
            "model/dsge-solve",
            msg;
            exit_code = 5,
            retryable = true,
            mems_exception = "DSGESolveError",
            fix_hint = hint,
            schema_ref = sref,
        )
    elseif ex isa MEM.StochasticSingularityError
        return FrdcError(
            "model/stochastic-singularity",
            _extract_exc_message(ex);
            exit_code = 5,
            retryable = false,
            mems_exception = "StochasticSingularityError",
            fix_hint = "Add measurement errors or ensure the number of observables does not exceed structural shocks.",
            schema_ref = sref,
        )
    elseif ex isa MEM.MacroModelError
        return FrdcError(
            "model/macro-error",
            _extract_exc_message(ex);
            exit_code = 5,
            retryable = false,
            mems_exception = string(nameof(typeof(ex))),
            fix_hint = "Inspect the model diagnostics and input specification.",
            schema_ref = sref,
        )
    elseif ex isa ArgumentError
        msg = _strip_internal_exc_prefix(_extract_exc_message(ex))
        dep = _match_optional_weakdep(msg)
        if dep !== nothing
            return FrdcError(
                "env/missing-optional-dep",
                msg;
                exit_code = 6,
                retryable = false,
                got = dep,
                fix_hint = "Optional solver/format backend '$(dep)' is not bundled in this frdc build; select a built-in core solver or supported file format (CSV, JLD2).",
                schema_ref = sref,
            )
        end
        return FrdcError(
            "spec/invalid",
            msg;
            exit_code = 4,
            retryable = true,
            fix_hint = "Review model specification, lag order, sample size, and input parameter values.",
            schema_ref = sref,
        )
    elseif ex isa LinearAlgebra.SingularException ||
           ex isa LinearAlgebra.PosDefException ||
           ex isa LinearAlgebra.LAPACKException ||
           ex isa LinearAlgebra.ZeroPivotException
        return FrdcError(
            "model/singular",
            _extract_exc_message(ex);
            exit_code = 5,
            retryable = false,
            fix_hint = "Matrix is singular, non-positive-definite, or ill-conditioned; remove collinear variables, reduce lag order, or regularize.",
            schema_ref = sref,
        )
    elseif ex isa DomainError
        return FrdcError(
            "model/domain",
            _extract_exc_message(ex);
            exit_code = 5,
            retryable = true,
            fix_hint = "Verify parameter bounds, positive-definiteness, and valid numeric domains for the requested operation.",
            schema_ref = sref,
        )
    elseif ex isa MethodError && ex.f === MEM.solve
        sig_s = try join(string.(nameof.(typeof.(ex.args))), ", ") catch; "" end
        sig_note = isempty(sig_s) ? "" : " ($(sig_s))"
        return FrdcError(
            "spec/invalid",
            _extract_exc_message(ex);
            exit_code = 4,
            retryable = true,
            field = "solver",
            fix_hint = "Selected solver is not compatible with this model type$(sig_note). Inspect valid solvers via 'frdc schema --op structural.solve' or use --solver auto.",
            schema_ref = sref,
        )
    elseif ex isa DimensionMismatch
        return FrdcError(
            "spec/dimension-mismatch",
            _extract_exc_message(ex);
            exit_code = 4,
            retryable = true,
            fix_hint = "Verify input matrix/vector dimensions and selected variable counts.",
            schema_ref = sref,
        )
    elseif ex isa SystemError || ex isa Base.IOError
        return FrdcError(
            "data/io-error",
            _extract_exc_message(ex);
            exit_code = 3,
            retryable = false,
            fix_hint = "Verify that the file path exists, is accessible, and has valid permissions.",
            schema_ref = sref,
        )
    else
        return FrdcError(
            "internal/unexpected",
            sprint(showerror, ex);
            exit_code = 1,
            retryable = false,
            fix_hint = "Inspect the unexpected internal error details and report if reproducible.",
            schema_ref = sref,
        )
    end
end

"""
    error_to_dict(e::FrdcError) -> Dict{String,Any}

Convert `FrdcError` into a dictionary matching `schema/envelope-v2.json` ErrorPayload.
"""
function error_to_dict(e::FrdcError)::Dict{String,Any}
    d = Dict{String,Any}(
        "code" => e.code,
        "exit_code" => e.exit_code,
        "retryable" => e.retryable,
        "fixable_by_args" => e.fixable_by_args,
        "message" => e.message,
    )
    e.mems_exception !== nothing && (d["mems_exception"] = e.mems_exception)
    e.field !== nothing && (d["field"] = e.field)
    e.expected !== nothing && (d["expected"] = e.expected)
    e.got !== nothing && (d["got"] = e.got)
    e.fix_hint !== nothing && (d["fix_hint"] = e.fix_hint)
    e.suggested_patch !== nothing && (d["suggested_patch"] = e.suggested_patch)
    d["schema_ref"] = (e.schema_ref === nothing || isempty(e.schema_ref)) ? _DEFAULT_QUICKREF_SCHEMA_REF : e.schema_ref
    return d
end
