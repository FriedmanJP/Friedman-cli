# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _JSON_MATH_MAX_BYTES = 16_384
const _JSON_MATH_MAX_NODES = 4_096
const _JSON_MATH_MAX_DEPTH = 48

const _JSON_MATH_ALLOWED_HEADS = (:call, :ref, :block, :comparison, :tuple)

const _JSON_MATH_ALLOWED_CALLS = (
    Symbol("+"), Symbol("-"), Symbol("*"), Symbol("/"), Symbol("^"), Symbol("|"),
    Symbol("=="), Symbol("<="), Symbol(">="), Symbol("<"), Symbol(">"),
    :log, :exp, :sqrt, :abs, :sin, :cos, :tan, :tanh, :sinh, :cosh,
    :min, :max, :E_expect,
)

const _INFO_TYPES = ("full", "shannon", "sticky", "cognitive", "noisy")

const _SOLVER_CANONICAL_NAMES = (
    "perturbation", "egm", "two_asset_egm", "dcegm", "howard_vfi", "upwind_hjb",
    "lifecycle_egm", "ssj", "reiter", "krusell_smith", "projection", "pfi",
    "vfi", "rational_inattention",
)

const _ESTIMATOR_CANONICAL_NAMES = (
    "mle", "rwmh", "smc", "smc2", "dsge_var", "irf_matching", "smm", "analytical_gmm",
)

function _validate_json_math_ast(ex, field::AbstractString)::Nothing
    nodes = 0
    stack = Tuple{Any,Int}[(ex, 0)]
    while !isempty(stack)
        node, depth = pop!(stack)
        nodes += 1
        nodes > _JSON_MATH_MAX_NODES && throw(FrdcError("usage/dsl-sandbox-denied", "Math expression in '$(field)' exceeds AST node budget."; exit_code = 2, field = field))
        depth > _JSON_MATH_MAX_DEPTH && throw(FrdcError("usage/dsl-sandbox-denied", "Math expression in '$(field)' exceeds AST nesting depth."; exit_code = 2, field = field))
        if node isa Symbol
            node in _DSL_BANNED_SYMBOLS && throw(FrdcError("usage/dsl-sandbox-denied", "Forbidden symbol ':$(node)' in '$(field)'."; exit_code = 2, field = field, got = string(node)))
            continue
        elseif node isa GlobalRef
            throw(FrdcError("usage/dsl-sandbox-denied", "Forbidden global reference in '$(field)'."; exit_code = 2, field = field))
        elseif !(node isa Expr)
            continue
        end
        h = node.head
        (h === :error || h === :incomplete) && throw(FrdcError("usage/dsl-syntax-error", "Syntax error in '$(field)'."; exit_code = 2, field = field))
        h in _JSON_MATH_ALLOWED_HEADS || throw(FrdcError("usage/dsl-sandbox-denied", "Disallowed AST form ':$(h)' in '$(field)'."; exit_code = 2, field = field, got = string(h)))
        if h === :call
            isempty(node.args) && throw(FrdcError("usage/dsl-syntax-error", "Empty call in '$(field)'."; exit_code = 2, field = field))
            op = node.args[1]
            (op isa Symbol && op in _JSON_MATH_ALLOWED_CALLS) || throw(FrdcError("usage/dsl-sandbox-denied", "Disallowed call '$(op)' in '$(field)'."; exit_code = 2, field = field, got = string(op)))
        end
        for idx in length(node.args):-1:1
            push!(stack, (node.args[idx], depth + 1))
        end
    end
    return nothing
end

_vintage_arg_to_expr(arg) = arg isa Integer ? (arg == 0 ? :t : (arg < 0 ? Expr(:call, :-, :t, -Int(arg)) : Expr(:call, :+, :t, Int(arg)))) : arg

function _rewrite_e_expect(ex)
    ex isa Expr || return ex
    if ex.head === :call && !isempty(ex.args) && ex.args[1] === :E_expect
        raw_args = Any[_rewrite_e_expect(a) for a in ex.args[2:end]]
        isempty(raw_args) && throw(FrdcError("spec/invalid-expression", "E_expect(...) requires an inner expression."; exit_code = 4, field = "expr"))
        length(raw_args) == 1 && return Expr(:ref, :𝔼, raw_args[1])
        c1 = raw_args[2]
        bar_rhs = c1 isa AbstractString ? QuoteNode(Symbol(strip(c1))) : (c1 isa Integer ? _vintage_arg_to_expr(c1) : c1)
        ref_args = Any[:𝔼, Expr(:call, :|, raw_args[1], bar_rhs)]
        for extra in raw_args[3:end]
            push!(ref_args, extra isa AbstractString ? QuoteNode(Symbol(strip(extra))) : (extra isa Integer ? _vintage_arg_to_expr(extra) : extra))
        end
        return Expr(:ref, ref_args...)
    end
    return Expr(ex.head, Any[_rewrite_e_expect(a) for a in ex.args]...)
end

function _parse_json_symexpr(raw; field::AbstractString = "expr")::MEM.SymExpr
    raw isa MEM.SymExpr && return raw
    raw isa Real && !(raw isa Bool) && return MEM.sym_const(Float64(raw))
    raw isa Symbol && return MEM.sym_ident(raw)
    raw isa AbstractString || throw(FrdcError("usage/invalid-expression", "Field '$(field)' must be a math expression string or number."; exit_code = 2, field = field, got = string(typeof(raw))))
    s = strip(String(raw))
    isempty(s) && throw(FrdcError("usage/invalid-expression", "Expression in '$(field)' cannot be empty."; exit_code = 2, field = field))
    (isvalid(s) && ncodeunits(s) <= _JSON_MATH_MAX_BYTES) || throw(FrdcError("usage/dsl-sandbox-denied", "Expression in '$(field)' exceeds byte limit or is invalid UTF-8."; exit_code = 2, field = field))
    ex = try
        Meta.parse(s)
    catch ex_err
        throw(FrdcError("usage/dsl-syntax-error", "Failed to parse '$(field)': $(sprint(showerror, ex_err))"; exit_code = 2, field = field))
    end
    _validate_json_math_ast(ex, field)
    return try
        MEM.parse_symexpr(_rewrite_e_expect(ex))
    catch ex_err
        ex_err isa FrdcError && rethrow()
        throw(map_exception(ex_err; op = "structural.build"))
    end
end

function _split_json_eq_string(raw::AbstractString, field::AbstractString)::Tuple{MEM.SymExpr,MEM.SymExpr}
    s = strip(String(raw))
    isempty(s) && throw(FrdcError("usage/invalid-expression", "Equation in '$(field)' cannot be empty."; exit_code = 2, field = field))
    (isvalid(s) && ncodeunits(s) <= _JSON_MATH_MAX_BYTES) || throw(FrdcError("usage/dsl-sandbox-denied", "Equation in '$(field)' exceeds byte limit."; exit_code = 2, field = field))
    ex = try
        Meta.parse(s)
    catch ex_err
        throw(FrdcError("usage/dsl-syntax-error", "Failed to parse equation '$(field)': $(sprint(showerror, ex_err))"; exit_code = 2, field = field))
    end
    lhs_ex, rhs_ex = if ex isa Expr && ex.head === :(=) && length(ex.args) == 2
        ex.args[1], ex.args[2]
    elseif ex isa Expr && ex.head === :call && length(ex.args) == 3 && ex.args[1] === :(==)
        ex.args[2], ex.args[3]
    else
        ex, 0.0
    end
    _validate_json_math_ast(lhs_ex, "$(field).lhs")
    _validate_json_math_ast(rhs_ex, "$(field).rhs")
    return try
        MEM.parse_symexpr(_rewrite_e_expect(lhs_ex)), MEM.parse_symexpr(_rewrite_e_expect(rhs_ex))
    catch ex_err
        ex_err isa FrdcError && rethrow()
        throw(map_exception(ex_err; op = "structural.build"))
    end
end

"""
    build_info_structure(spec) -> MEM.AbstractInformationStructure

Construct a concrete `MacroEconometricModels` information structure
(`FullInformation`, `Shannon`, `StickyInformation`, `CognitiveDiscounting`, or
`NoisyChannel`) from a JSON specification dictionary or canonical name string.
"""
function build_info_structure(spec)::MEM.AbstractInformationStructure
    spec isa MEM.AbstractInformationStructure && return spec
    if spec isa AbstractString
        s = strip(String(spec))
        startswith(s, "{") && return build_info_structure(JSON3.read(s))
        t = lowercase(replace(s, "-" => "_"))
        (t == "full" || t == "full_information" || t == "fire") && return MEM.FullInformation()
        return build_info_structure(Dict{String,Any}("type" => t))
    end
    spec isa AbstractDict || throw(FrdcError("usage/invalid-info", "Information spec must be an object or string."; exit_code = 2, field = "info", got = string(typeof(spec))))
    raw_type = _jget(spec, :type, _jget(spec, :kind, nothing))
    raw_type === nothing && throw(FrdcError("usage/invalid-info", "Information spec requires a 'type' field."; exit_code = 2, field = "info.type", expected = join(_INFO_TYPES, ", ")))
    t = lowercase(replace(strip(string(raw_type)), "-" => "_"))

    return try
        if t in ("full", "full_information", "fire")
            MEM.FullInformation()
        elseif t in ("shannon", "ri", "rational_inattention")
            cap = _jopt_float(_jget(spec, :capacity, nothing), "info.capacity")
            cost = _jopt_float(_jget(spec, :cost, nothing), "info.cost")
            (cap === nothing && cost === nothing) && throw(FrdcError("spec/invalid-info", "Shannon info requires either 'capacity' or 'cost'."; exit_code = 4, field = "info"))
            MEM.Shannon(;
                capacity = cap, cost = cost,
                units = Symbol(lowercase(strip(string(_jget(spec, :units, "bits"))))),
                noise = Symbol(lowercase(strip(string(_jget(spec, :noise, "common"))))),
                rho_news = _jfloat(_jget(spec, :rho_news, 0.8), "info.rho_news"),
            )
        elseif t in ("sticky", "sticky_information")
            MEM.StickyInformation(_jfloat(_jget(spec, :lambda, 0.25), "info.lambda"); noise = Symbol(lowercase(strip(string(_jget(spec, :noise, "idiosyncratic"))))))
        elseif t in ("cognitive", "cognitive_discounting", "behavioral")
            MEM.CognitiveDiscounting(_jfloat(_jget(spec, :m, 0.85), "info.m"); noise = Symbol(lowercase(strip(string(_jget(spec, :noise, "common"))))))
        elseif t in ("noisy", "noisy_channel")
            noise = Symbol(lowercase(strip(string(_jget(spec, :noise, "idiosyncratic")))))
            if _jhas(spec, :H) && _jhas(spec, :Sigma_v)
                MEM.NoisyChannel(_jmatrix_float(_jget(spec, :H), "info.H"), _jmatrix_float(_jget(spec, :Sigma_v), "info.Sigma_v"); noise = noise)
            else
                MEM.NoisyChannel(; precision = _jfloat(_jget(spec, :precision, 1.0), "info.precision"), noise = noise)
            end
        else
            best = _closest_candidate(t, _INFO_TYPES)
            patch = best === nothing ? nothing : [Dict{String,Any}("op" => "replace", "path" => "/info/type", "value" => best)]
            throw(FrdcError("usage/invalid-info-type", "Unknown information structure type '$(raw_type)'."; exit_code = 2, field = "info.type", expected = join(_INFO_TYPES, ", "), got = string(raw_type), suggested_patch = patch))
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.information"))
    end
end

function _parse_json_params(raw_params)::Vector{MEM.ParameterDecl}
    raw_params === nothing && return MEM.ParameterDecl[]
    out = MEM.ParameterDecl[]
    if raw_params isa AbstractDict
        for k in sort!(String[string(kk) for kk in keys(raw_params)])
            v = haskey(raw_params, k) ? raw_params[k] : raw_params[Symbol(k)]
            pname = Symbol(strip(k))
            if v isa AbstractDict
                if _jhas(v, :derived) || _jhas(v, :derived_expr)
                    push!(out, MEM.ParameterDecl(pname; derived_expr = _parse_json_symexpr(_jget(v, :derived, _jget(v, :derived_expr)); field = "parameters.$(k)"), role = :derived))
                else
                    push!(out, MEM.ParameterDecl(pname, _jfloat(_jget(v, :value, NaN), "parameters.$(k).value"); bounds = _jbounds(_jget(v, :bounds, nothing), -Inf, Inf, "parameters.$(k).bounds")))
                end
            else
                push!(out, MEM.ParameterDecl(pname, _jfloat(v, "parameters.$(k)")))
            end
        end
    elseif raw_params isa AbstractVector
        for (i, item) in enumerate(raw_params)
            item isa AbstractDict || throw(FrdcError("usage/invalid-parameter", "Parameter #$(i) must be an object."; exit_code = 2, field = "parameters[$(i)]"))
            pname = _jreq_sym(item, (:name,), "parameters[$(i)].name")
            desc = string(_jget(item, :description, ""))
            if _jhas(item, :derived) || _jhas(item, :derived_expr)
                push!(out, MEM.ParameterDecl(pname; derived_expr = _parse_json_symexpr(_jget(item, :derived, _jget(item, :derived_expr)); field = "parameters[$(i)].derived"), role = :derived, description = desc))
            else
                val = _jget(item, :value, nothing)
                push!(out, MEM.ParameterDecl(pname, val === nothing ? NaN : _jfloat(val, "parameters[$(i)].value"); bounds = _jbounds(_jget(item, :bounds, nothing), -Inf, Inf, "parameters[$(i)].bounds"), role = Symbol(lowercase(strip(string(_jget(item, :role, "free"))))), description = desc))
            end
        end
    else
        throw(FrdcError("usage/invalid-parameter", "'parameters' must be a JSON array or object."; exit_code = 2, field = "parameters"))
    end
    return out
end

function _parse_json_block_ir(spec::AbstractDict, default_name::Symbol)::MEM.BlockIR
    bname = Symbol(strip(string(_jget(spec, :name, default_name))))
    inputs = Symbol[Symbol(strip(string(x))) for x in something(_jget(spec, :inputs, nothing), Any[])]
    outputs = Symbol[Symbol(strip(string(x))) for x in something(_jget(spec, :outputs, nothing), Any[])]
    params = _parse_json_params(_jget(spec, :parameters, _jget(spec, :params, nothing)))

    vars = MEM.VariableDecl[]
    for (i, v) in enumerate(something(_jget(spec, :variables, nothing), Any[]))
        if v isa AbstractString || v isa Symbol
            push!(vars, MEM.VariableDecl(Symbol(strip(string(v)))))
        elseif v isa AbstractDict
            nm = _jreq_sym(v, (:name,), "variables[$(i)].name")
            init_raw = _jget(v, :init, nothing)
            push!(vars, MEM.VariableDecl(nm; bounds = _jbounds(_jget(v, :bounds, nothing), -Inf, Inf, "variables[$(i)].bounds"), scale = Symbol(lowercase(strip(string(_jget(v, :scale, "level"))))), init = init_raw === nothing ? NaN : _jfloat(init_raw, "variables[$(i)].init"), description = string(_jget(v, :description, ""))))
        else
            throw(FrdcError("usage/invalid-variable", "Invalid variable entry #$(i)."; exit_code = 2, field = "variables[$(i)]"))
        end
    end

    shocks = MEM.ShockDecl[]
    for (i, s) in enumerate(something(_jget(spec, :shocks, nothing), Any[]))
        if s isa AbstractString || s isa Symbol
            push!(shocks, MEM.ShockDecl(Symbol(strip(string(s)))))
        elseif s isa AbstractDict
            nm = _jreq_sym(s, (:name,), "shocks[$(i)].name")
            sp_raw = _jget(s, :std_param, nothing)
            push!(shocks, MEM.ShockDecl(nm; std = _jfloat(_jget(s, :std, 1.0), "shocks[$(i)].std"), distribution = Symbol(strip(string(_jget(s, :distribution, "Normal")))), std_param = sp_raw === nothing ? nothing : Symbol(strip(string(sp_raw)))))
        else
            throw(FrdcError("usage/invalid-shock", "Invalid shock entry #$(i)."; exit_code = 2, field = "shocks[$(i)]"))
        end
    end

    eqs = MEM.EquationIR[]
    for (i, eq) in enumerate(something(_jget(spec, :equations, nothing), Any[]))
        lbl = Symbol("eq_", i)
        lhs, rhs = if eq isa AbstractString
            _split_json_eq_string(eq, "equations[$(i)]")
        elseif eq isa AbstractDict
            lbl = Symbol(strip(string(_jget(eq, :label, _jget(eq, :name, "eq_$(i)")))))
            if _jhas(eq, :lhs) && _jhas(eq, :rhs)
                _parse_json_symexpr(_jget(eq, :lhs); field = "equations[$(i)].lhs"), _parse_json_symexpr(_jget(eq, :rhs); field = "equations[$(i)].rhs")
            elseif _jhas(eq, :expr) || _jhas(eq, :equation)
                _split_json_eq_string(string(_jget(eq, :expr, _jget(eq, :equation))), "equations[$(i)].expr")
            else
                throw(FrdcError("spec/invalid-equation", "Equation #$(i) must specify ('lhs','rhs') or 'expr'."; exit_code = 4, field = "equations[$(i)]"))
            end
        else
            throw(FrdcError("usage/invalid-equation", "Invalid equation entry #$(i)."; exit_code = 2, field = "equations[$(i)]"))
        end
        def = (lhs.kind === :ref || lhs.kind === :var) && (lhs.val::Tuple{Symbol,Int})[2] == 0 ? (lhs.val::Tuple{Symbol,Int})[1] : nothing
        push!(eqs, MEM.EquationIR(lbl, lhs, rhs; defines = def))
    end

    cons = MEM.ConstraintIR[]
    for (i, c) in enumerate(something(_jget(spec, :constraints, nothing), Any[]))
        c isa AbstractDict || throw(FrdcError("usage/invalid-constraint", "Constraint #$(i) must be an object."; exit_code = 2, field = "constraints[$(i)]"))
        op_s = strip(string(_jget(c, :op, ">=")))
        op = op_s == "<=" ? :(<=) : (op_s == ">=" ? :(>=) : (op_s == "==" || op_s == "=" ? :(==) : Symbol(op_s)))
        tgt_raw = _jget(c, :target_eq, nothing)
        push!(cons, MEM.ConstraintIR(Symbol(strip(string(_jget(c, :label, "con_$(i)")))), Symbol(lowercase(strip(string(_jget(c, :kind, "inequality"))))), _parse_json_symexpr(_jget(c, :lhs); field = "constraints[$(i)].lhs"), op, _parse_json_symexpr(_jget(c, :rhs, 0.0); field = "constraints[$(i)].rhs"); target_eq = tgt_raw === nothing ? nothing : Symbol(strip(string(tgt_raw)))))
    end

    ss_exprs = Pair{Symbol,MEM.SymExpr}[]
    raw_ss = _jget(spec, :steady_state, _jget(spec, :steady_state_exprs, nothing))
    if raw_ss isa AbstractDict
        for (k, v) in raw_ss
            push!(ss_exprs, Symbol(strip(string(k))) => _parse_json_symexpr(v; field = "steady_state.$(k)"))
        end
    elseif raw_ss isa AbstractVector
        for (i, item) in enumerate(raw_ss)
            item isa AbstractDict || throw(FrdcError("usage/invalid-steady-state", "steady_state[$(i)] must be an object."; exit_code = 2, field = "steady_state[$(i)]"))
            push!(ss_exprs, _jreq_sym(item, (:var, :name), "steady_state[$(i)].var") => _parse_json_symexpr(_jget(item, :expr, _jget(item, :value)); field = "steady_state[$(i)]"))
        end
    end

    cals = MEM.CalibrationTargetIR[]
    for (i, cal) in enumerate(something(_jget(spec, :calibrations, _jget(spec, :calibrate, nothing)), Any[]))
        cal isa AbstractDict || throw(FrdcError("usage/invalid-calibration", "Calibration #$(i) must be an object."; exit_code = 2, field = "calibrations[$(i)]"))
        se = _jhas(cal, :lhs) && _jhas(cal, :rhs) ? MEM.sym_call(:-, _parse_json_symexpr(_jget(cal, :lhs); field = "calibrations[$(i)].lhs"), _parse_json_symexpr(_jget(cal, :rhs); field = "calibrations[$(i)].rhs")) : _parse_json_symexpr(_jget(cal, :expr); field = "calibrations[$(i)].expr")
        push!(cals, MEM.CalibrationTargetIR(se, _jreq_sym(cal, (:param,), "calibrations[$(i)].param")))
    end

    infos = MEM.InformationDecl[]
    raw_info = _jget(spec, :information, _jget(spec, :info, nothing))
    if raw_info isa AbstractVector
        for item in raw_info
            item isa AbstractDict && push!(infos, MEM.InformationDecl(Symbol(strip(string(_jget(item, :name, "default")))), build_info_structure(item)))
        end
    elseif raw_info isa AbstractDict && !isempty(raw_info)
        if _jhas(raw_info, :type) || _jhas(raw_info, :kind)
            push!(infos, MEM.InformationDecl(Symbol(strip(string(_jget(raw_info, :name, "default")))), build_info_structure(raw_info)))
        else
            for (k, v) in raw_info
                push!(infos, MEM.InformationDecl(Symbol(strip(string(k))), build_info_structure(v)))
            end
        end
    end

    return MEM.BlockIR(
        bname; inputs = inputs, outputs = outputs, parameters = params, variables = vars,
        shocks = shocks, information = infos, equations = eqs, constraints = cons,
        steady_state_exprs = ss_exprs, calibrations = cals,
    )
end

"""
    build_economy_from_json(spec::AbstractDict) -> MEM.Economy

Build a `MacroEconometricModels.Economy` declaratively from pure JSON (either a
`"kind": "preset"` specification or a zero-`eval` declarative `"economy"` IR
supporting Unicode `𝔼[...]` and ASCII `E_expect(...)` expectations).
"""
function build_economy_from_json(spec::AbstractDict)
    if lowercase(strip(string(_jget(spec, :kind, "economy")))) == "preset"
        return build_preset(
            string(_jget(spec, :preset, _jget(spec, :name, "")));
            overrides = _jget(spec, :overrides, _jget(spec, :kwargs, Dict{String,Any}())),
            info = _jget(spec, :information, _jget(spec, :info, nothing)),
        )
    end
    ename = Symbol(strip(string(_jget(spec, :name, "economy"))))
    meta = Pair{Symbol,Any}[]
    _jbool(_jget(spec, :linear, false), "linear") && push!(meta, :linear => true)

    corrs = Tuple{Symbol,Symbol,Any}[]
    for (i, c) in enumerate(something(_jget(spec, :shock_correlations, nothing), Any[]))
        if c isa AbstractVector && length(c) == 3
            push!(corrs, (Symbol(strip(string(c[1]))), Symbol(strip(string(c[2]))), c[3] isa Real ? Float64(c[3]) : _parse_json_symexpr(c[3]; field = "shock_correlations[$(i)]")))
        elseif c isa AbstractDict
            raw_v = _jget(c, :value, _jget(c, :corr))
            push!(corrs, (_jreq_sym(c, (:shock1, :s1), "shock_correlations[$(i)].shock1"), _jreq_sym(c, (:shock2, :s2), "shock_correlations[$(i)].shock2"), raw_v isa Real ? Float64(raw_v) : _parse_json_symexpr(raw_v; field = "shock_correlations[$(i)].value")))
        end
    end

    return try
        if _jhas(spec, :blocks)
            raw_blks = _jget(spec, :blocks)
            raw_blks isa AbstractVector || throw(FrdcError("usage/invalid-blocks", "'blocks' must be a JSON array."; exit_code = 2, field = "blocks"))
            blks = MEM.AbstractBlock[]
            for (i, b) in enumerate(raw_blks)
                b isa AbstractDict || throw(FrdcError("usage/invalid-blocks", "blocks[$(i)] must be an object."; exit_code = 2, field = "blocks[$(i)]"))
                if _jhas(b, :preset_block)
                    pb = build_preset(string(_jget(b, :preset_block)); overrides = _jget(b, :overrides, _jget(b, :kwargs, Dict{String,Any}())))
                    pb isa MEM.AbstractBlock || throw(FrdcError("spec/invalid-block", "Preset '$(_jget(b, :preset_block))' did not return an AbstractBlock."; exit_code = 4, field = "blocks[$(i)]"))
                    push!(blks, pb)
                else
                    push!(blks, MEM.EquationBlock(_parse_json_block_ir(b, Symbol("block_", i))))
                end
            end
            MEM.Economy(blks...; name = ename, shock_correlations = corrs, metadata = meta, compile_now = _jbool(_jget(spec, :compile_now, false), "compile_now"))
        else
            MEM.Economy(MEM.EquationBlock(_parse_json_block_ir(spec, ename)); name = ename, shock_correlations = corrs, metadata = meta, compile_now = _jbool(_jget(spec, :compile_now, true), "compile_now"))
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.build"))
    end
end

function _parse_obs_eq_string(raw::AbstractString, field::AbstractString)::MEM.ObsEquationIR
    ex = try
        Meta.parse(strip(String(raw)))
    catch ex_err
        throw(FrdcError("usage/dsl-syntax-error", "Failed to parse observation equation '$(field)': $(sprint(showerror, ex_err))"; exit_code = 2, field = field))
    end
    lhs_ex, rhs_ex = if ex isa Expr && ex.head === :call && length(ex.args) == 3 && ex.args[1] === :~
        ex.args[2], ex.args[3]
    elseif ex isa Expr && ex.head === :(=) && length(ex.args) == 2
        ex.args[1], ex.args[2]
    else
        throw(FrdcError("spec/invalid-observation", "Observation equation '$(field)' must use '~' or '='."; exit_code = 4, field = field))
    end
    nm = lhs_ex isa Symbol ? lhs_ex :
        (lhs_ex isa Expr && lhs_ex.head === :ref && length(lhs_ex.args) == 2 && lhs_ex.args[1] isa Symbol ? lhs_ex.args[1] :
         throw(FrdcError("spec/invalid-observation", "Observation LHS in '$(field)' must be 'obs[t]' or 'obs'."; exit_code = 4, field = field)))
    _validate_json_math_ast(rhs_ex, "$(field).rhs")
    return MEM.ObsEquationIR(nm, MEM.parse_symexpr(_rewrite_e_expect(rhs_ex)), nothing)
end

"""
    build_observation_from_json(spec::AbstractDict) -> MEM.ObservationModel{Float64}

Construct a `MacroEconometricModels.ObservationModel{Float64}` from a pure JSON
specification (either direct-selection `observables` or declarative `equations`).
"""
function build_observation_from_json(spec::AbstractDict)::MEM.ObservationModel{Float64}
    oname = Symbol(strip(string(_jget(spec, :name, "obs"))))
    prefilter = Symbol(lowercase(strip(string(_jget(spec, :prefilter, "none")))))
    hp_lambda = _jfloat(_jget(spec, :hp_lambda, 1600.0), "hp_lambda")
    params = _parse_json_params(_jget(spec, :parameters, _jget(spec, :params, nothing)))

    return try
        if _jhas(spec, :observables) && !_jhas(spec, :equations)
            raw_obs = _jget(spec, :observables)
            raw_obs isa AbstractVector || throw(FrdcError("usage/invalid-observables", "'observables' must be an array."; exit_code = 2, field = "observables"))
            me_raw = _jget(spec, :measurement_error, nothing)
            me = me_raw === nothing ? nothing :
                (me_raw isa AbstractString && lowercase(strip(me_raw)) == "auto" ? :auto :
                 (me_raw isa AbstractVector && !isempty(me_raw) && me_raw[1] isa AbstractVector ? _jmatrix_float(me_raw, "measurement_error") :
                  (me_raw isa AbstractVector ? Any[(x isa AbstractString ? Symbol(strip(x)) : _jfloat(x, "measurement_error")) for x in me_raw] : me_raw)))
            MEM.ObservationModel(Symbol[Symbol(strip(string(x))) for x in raw_obs]; measurement_error = me, prefilter = prefilter, hp_lambda = hp_lambda, params = params, name = oname)
        else
            raw_eqs = _jget(spec, :equations, nothing)
            (raw_eqs isa AbstractVector && !isempty(raw_eqs)) ||
                throw(FrdcError("spec/invalid-observation", "Observation spec requires non-empty 'equations' or 'observables'."; exit_code = 4, field = "equations"))
            eqs = MEM.ObsEquationIR[]
            for (i, eq) in enumerate(raw_eqs)
                if eq isa AbstractString
                    push!(eqs, _parse_obs_eq_string(eq, "equations[$(i)]"))
                elseif eq isa AbstractDict
                    nm = _jreq_sym(eq, (:obs, :name), "equations[$(i)].obs")
                    sd_raw = _jget(eq, :noise_sd, _jget(eq, :std, nothing))
                    push!(eqs, MEM.ObsEquationIR(nm, _parse_json_symexpr(_jget(eq, :expr, _jget(eq, :rhs)); field = "equations[$(i)].expr"), sd_raw === nothing ? nothing : _parse_json_symexpr(sd_raw; field = "equations[$(i)].noise_sd")))
                else
                    throw(FrdcError("usage/invalid-observation", "Observation equation #$(i) must be an object or string."; exit_code = 2, field = "equations[$(i)]"))
                end
            end
            cov_raw = _jget(spec, :covariance, _jget(spec, :cov_mode, nothing))
            cov_is_chol = _jbool(_jget(spec, :cov_is_cholesky, _jget(spec, :cholesky, false)), "cov_is_cholesky")
            cov_exprs = Matrix{MEM.SymExpr}(undef, 0, 0)
            cov_mode = if cov_raw === nothing
                any(e -> e.noise_sd !== nothing, eqs) ? :diagonal : :zero
            elseif cov_raw isa AbstractVector
                n = length(cov_raw)
                cov_exprs = Matrix{MEM.SymExpr}(undef, n, n)
                for i in 1:n, j in 1:n
                    cov_exprs[i, j] = _parse_json_symexpr(cov_raw[i][j]; field = "covariance[$(i),$(j)]")
                end
                :matrix
            else
                Symbol(lowercase(strip(string(cov_raw))))
            end
            if cov_mode === :matrix && isempty(cov_exprs)
                mat_raw = _jget(spec, :cov_exprs, _jget(spec, :cov_matrix, nothing))
                mat_raw isa AbstractVector || throw(FrdcError("spec/invalid-observation", "Matrix covariance requires 'cov_exprs' or 'cov_matrix'."; exit_code = 4, field = "cov_exprs"))
                n = length(mat_raw)
                cov_exprs = Matrix{MEM.SymExpr}(undef, n, n)
                for i in 1:n, j in 1:n
                    cov_exprs[i, j] = _parse_json_symexpr(mat_raw[i][j]; field = "cov_exprs[$(i),$(j)]")
                end
            end
            MEM.ObservationModel{Float64}(oname, eqs, params, cov_mode, cov_exprs, cov_is_chol, prefilter, hp_lambda)
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.observe"))
    end
end

function _jprior_num(item::AbstractDict, ks::Tuple, pvec, idx::Int, field::AbstractString)::Float64
    for k in ks
        v = _jget(item, k, nothing)
        v !== nothing && return _jfloat(v, field)
    end
    pvec isa AbstractVector && length(pvec) >= idx && return _jfloat(pvec[idx], field)
    throw(FrdcError("usage/invalid-prior", "Missing required parameter '$(field)'."; exit_code = 2, field = field))
end

function _build_univariate_prior(item::AbstractDict, field::AbstractString)
    dist_raw = _jget(item, :dist, _jget(item, :distribution, nothing))
    dist_raw === nothing && throw(FrdcError("usage/invalid-prior", "Prior '$(field)' requires a 'dist' field."; exit_code = 2, field = field))
    dkey = lowercase(replace(strip(string(dist_raw)), "-" => "_"))
    pvec = _jget(item, :params, nothing)
    lo_raw, hi_raw = _jget(item, :lower, nothing), _jget(item, :upper, nothing)
    if _jhas(item, :bounds)
        lo_b, hi_b = _jbounds(_jget(item, :bounds), -Inf, Inf, "$(field).bounds")
        lo_raw === nothing && (lo_raw = lo_b)
        hi_raw === nothing && (hi_raw = hi_b)
    end

    if dkey in ("normalms", "normal_ms")
        m, s = _jprior_num(item, (:mean, :mu), pvec, 1, "$(field).mean"), _jprior_num(item, (:std, :sigma), pvec, 2, "$(field).std")
        return MEM.NormalMS(m, s; lower = lo_raw === nothing ? -Inf : _jfloat(lo_raw, "$(field).lower"), upper = hi_raw === nothing ? Inf : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey in ("betams", "beta_ms")
        m, s = _jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std")
        lo_v = lo_raw === nothing ? 0.0 : _jfloat(lo_raw, "$(field).lower")
        hi_v = hi_raw === nothing ? 1.0 : _jfloat(hi_raw, "$(field).upper")
        return (isfinite(lo_v) && isfinite(hi_v) && lo_v < m < hi_v) ? MEM.BetaMS(m, s; lower = lo_v, upper = hi_v) : MEM.BetaMS(m, s)
    elseif dkey in ("gammams", "gamma_ms")
        m, s = _jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std")
        lo_v = (lo_raw === nothing || !isfinite(_jfloat(lo_raw, "$(field).lower"))) ? 0.0 : _jfloat(lo_raw, "$(field).lower")
        return MEM.GammaMS(m, s; lower = lo_v, upper = hi_raw === nothing ? Inf : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey in ("invgamma1ms", "inv_gamma1_ms", "inverse_gamma1_ms")
        return MEM.InvGamma1MS(_jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std"))
    elseif dkey in ("invgamma2ms", "inv_gamma2_ms", "inverse_gamma2_ms")
        return MEM.InvGamma2MS(_jprior_num(item, (:mean,), pvec, 1, "$(field).mean"), _jprior_num(item, (:std,), pvec, 2, "$(field).std"))
    elseif dkey in ("uniformms", "uniform_ms")
        _jhas(item, :mean) && _jhas(item, :std) && return MEM.UniformMS(; mean = _jfloat(_jget(item, :mean), "$(field).mean"), std = _jfloat(_jget(item, :std), "$(field).std"))
        return MEM.UniformMS(lo_raw === nothing ? _jprior_num(item, (:a,), pvec, 1, "$(field).lower") : _jfloat(lo_raw, "$(field).lower"), hi_raw === nothing ? _jprior_num(item, (:b,), pvec, 2, "$(field).upper") : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey == "normal"
        return _DIST_MOD.Normal(_jprior_num(item, (:mean, :mu), pvec, 1, "$(field).mean"), _jprior_num(item, (:std, :sigma), pvec, 2, "$(field).std"))
    elseif dkey == "beta"
        return _DIST_MOD.Beta(_jprior_num(item, (:alpha, :a), pvec, 1, "$(field).alpha"), _jprior_num(item, (:beta, :b), pvec, 2, "$(field).beta"))
    elseif dkey == "gamma"
        return _DIST_MOD.Gamma(_jprior_num(item, (:shape, :alpha, :k), pvec, 1, "$(field).shape"), _jprior_num(item, (:scale, :theta), pvec, 2, "$(field).scale"))
    elseif dkey in ("inversegamma", "inverse_gamma", "inv_gamma")
        return _DIST_MOD.InverseGamma(_jprior_num(item, (:shape, :alpha), pvec, 1, "$(field).shape"), _jprior_num(item, (:scale, :beta), pvec, 2, "$(field).scale"))
    elseif dkey in ("inversegamma1", "inverse_gamma1", "inv_gamma1")
        return MEM.InverseGamma1(_jprior_num(item, (:s, :scale), pvec, 1, "$(field).s"), _jprior_num(item, (:nu, :df), pvec, 2, "$(field).nu"))
    elseif dkey == "uniform"
        return _DIST_MOD.Uniform(lo_raw === nothing ? _jprior_num(item, (:a,), pvec, 1, "$(field).lower") : _jfloat(lo_raw, "$(field).lower"), hi_raw === nothing ? _jprior_num(item, (:b,), pvec, 2, "$(field).upper") : _jfloat(hi_raw, "$(field).upper"))
    elseif dkey in ("lognormal", "log_normal")
        return _DIST_MOD.LogNormal(_jprior_num(item, (:mu, :mean), pvec, 1, "$(field).mu"), _jprior_num(item, (:sigma, :std), pvec, 2, "$(field).sigma"))
    elseif dkey == "exponential"
        return _DIST_MOD.Exponential(_jprior_num(item, (:theta, :scale), pvec, 1, "$(field).theta"))
    elseif dkey in ("tdist", "t_dist", "t")
        return _DIST_MOD.TDist(_jprior_num(item, (:df, :nu), pvec, 1, "$(field).df"))
    end
    throw(FrdcError("usage/invalid-prior-dist", "Unsupported prior distribution '$(dist_raw)'."; exit_code = 2, field = "$(field).dist", got = string(dist_raw)))
end

function _build_joint_prior_item(item::AbstractDict, field::AbstractString)::MEM.JointPrior{Float64}
    raw_ps = _jget(item, :params, _jget(item, :param_names, nothing))
    (raw_ps isa AbstractVector && !isempty(raw_ps)) || throw(FrdcError("usage/invalid-prior", "Joint prior '$(field)' requires non-empty 'params'."; exit_code = 2, field = "$(field).params"))
    pnames = Symbol[Symbol(strip(string(x))) for x in raw_ps]
    dkey = lowercase(replace(strip(string(_jget(item, :dist, _jget(item, :distribution, "MvNormal")))), "-" => "_"))
    dkey in ("mvnormal", "mv_normal") || throw(FrdcError("usage/invalid-prior-dist", "Unsupported multivariate prior '$(dkey)'."; exit_code = 2, field = "$(field).dist", expected = "MvNormal", got = dkey))
    mu_raw = _jget(item, :mean, _jget(item, :mu, nothing))
    mu_raw isa AbstractVector || throw(FrdcError("usage/invalid-prior", "MvNormal prior '$(field)' requires 'mean' vector."; exit_code = 2, field = "$(field).mean"))
    mu = Float64[_jfloat(x, "$(field).mean") for x in mu_raw]
    cov_m = _jmatrix_float(_jget(item, :cov, _jget(item, :Sigma, nothing)), "$(field).cov")
    lo_raw, hi_raw = _jget(item, :lower, nothing), _jget(item, :upper, nothing)
    lo = lo_raw === nothing ? nothing : (lo_raw isa Real ? fill(Float64(lo_raw), length(pnames)) : Float64[_jfloat(x, "$(field).lower") for x in lo_raw])
    hi = hi_raw === nothing ? nothing : (hi_raw isa Real ? fill(Float64(hi_raw), length(pnames)) : Float64[_jfloat(x, "$(field).upper") for x in hi_raw])
    return MEM.JointPrior(pnames, _DIST_MOD.MvNormal(mu, cov_m); lower = lo, upper = hi)
end

function _record_prior_bounds!(lowers::Dict{Symbol,Float64}, uppers::Dict{Symbol,Float64}, pnm::Symbol, item::AbstractDict, field::AbstractString)::Nothing
    if _jhas(item, :bounds)
        lo, hi = _jbounds(_jget(item, :bounds), -Inf, Inf, "$(field).bounds")
        isfinite(lo) && (lowers[pnm] = lo)
        isfinite(hi) && (uppers[pnm] = hi)
    end
    _jhas(item, :lower) && _jget(item, :lower) !== nothing && (lowers[pnm] = _jfloat(_jget(item, :lower), "$(field).lower"))
    _jhas(item, :upper) && _jget(item, :upper) !== nothing && (uppers[pnm] = _jfloat(_jget(item, :upper), "$(field).upper"))
    return nothing
end

"""
    build_priors_from_json(spec::AbstractDict) -> MEM.PriorSpec{Float64} (or MEM.JointPrior{Float64})

Construct a `MacroEconometricModels.PriorSpec{Float64}` combining univariate
marginals (with exact truncation bounds) and optional multivariate `JointPrior`
blocks from pure JSON. Returns `MEM.JointPrior{Float64}` when `"kind": "joint"`.
"""
function build_priors_from_json(spec::AbstractDict)
    return try
        lowercase(strip(string(_jget(spec, :kind, "")))) == "joint" && return _build_joint_prior_item(spec, "priors")
        entries = Pair{Symbol,_DIST_MOD.UnivariateDistribution}[]
        lowers, uppers = Dict{Symbol,Float64}(), Dict{Symbol,Float64}()
        joints = MEM.JointPrior{Float64}[]
        if _jhas(spec, :marginals) || _jhas(spec, :priors) || _jhas(spec, :joints)
            raw_m = _jget(spec, :marginals, _jget(spec, :priors, Any[]))
            raw_m isa AbstractVector || throw(FrdcError("usage/invalid-prior", "'marginals'/'priors' must be a JSON array."; exit_code = 2, field = "marginals"))
            for (i, item) in enumerate(raw_m)
                item isa AbstractDict || throw(FrdcError("usage/invalid-prior", "Marginal prior #$(i) must be an object."; exit_code = 2, field = "marginals[$(i)]"))
                pnm = _jreq_sym(item, (:param, :name), "marginals[$(i)].param")
                push!(entries, pnm => _build_univariate_prior(item, "marginals[$(i)]"))
                _record_prior_bounds!(lowers, uppers, pnm, item, "marginals[$(i)]")
            end
            for (i, jitem) in enumerate(something(_jget(spec, :joints, nothing), Any[]))
                jitem isa AbstractDict || throw(FrdcError("usage/invalid-prior", "Joint prior #$(i) must be an object."; exit_code = 2, field = "joints[$(i)]"))
                push!(joints, _build_joint_prior_item(jitem, "joints[$(i)]"))
            end
        else
            for k in sort!(String[string(kk) for kk in keys(spec)])
                item = haskey(spec, k) ? spec[k] : spec[Symbol(k)]
                item isa AbstractDict || throw(FrdcError("usage/invalid-prior", "Prior for '$(k)' must be an object."; exit_code = 2, field = "priors.$(k)"))
                pnm = Symbol(strip(k))
                push!(entries, pnm => _build_univariate_prior(item, "priors.$(k)"))
                _record_prior_bounds!(lowers, uppers, pnm, item, "priors.$(k)")
            end
        end
        MEM.PriorSpec(entries; lower = lowers, upper = uppers, joints = joints)
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.priors"))
    end
end

function _validate_and_coerce_opts(
    opts::AbstractDict, valid_kws::Tuple, prefix::AbstractString,
    sym_keys::Tuple, int_keys::Tuple, bool_keys::Tuple,
    symvec_keys::Tuple = (), custom_hints::Dict{Symbol,Tuple{String,String}} = Dict{Symbol,Tuple{String,String}}(),
)::Vector{Pair{Symbol,Any}}
    out = Pair{Symbol,Any}[]
    for (raw_k, raw_v) in opts
        ksym = Symbol(strip(string(raw_k)))
        if !(ksym in valid_kws)
            if haskey(custom_hints, ksym)
                target_kw, hint_msg = custom_hints[ksym]
                throw(FrdcError("usage/invalid-$(prefix)-option", hint_msg; exit_code = 2, field = "$(prefix)_opts.$(ksym)", expected = target_kw, got = string(ksym), fix_hint = hint_msg, suggested_patch = [Dict{String,Any}("op" => "replace", "path" => "/$(prefix)_opts/$(target_kw)", "value" => raw_v)]))
            end
            best = _closest_candidate(string(ksym), valid_kws)
            patch = best === nothing ? nothing : [Dict{String,Any}("op" => "replace", "path" => "/$(prefix)_opts/$(ksym)", "value" => best)]
            throw(FrdcError("usage/invalid-$(prefix)-option", "Unsupported $(prefix) option ':$(ksym)'."; exit_code = 2, field = "$(prefix)_opts.$(ksym)", expected = join(string.(valid_kws), ", "), got = string(ksym), fix_hint = "Valid options: $(join(string.(valid_kws), ", ")).", suggested_patch = patch))
        end
        val = if raw_v === nothing
            nothing
        elseif ksym in sym_keys
            Symbol(lowercase(replace(strip(string(raw_v)), "-" => "_")))
        elseif ksym in int_keys
            _jint(raw_v, "$(prefix)_opts.$(ksym)")
        elseif ksym in bool_keys
            _jbool(raw_v, "$(prefix)_opts.$(ksym)")
        elseif ksym in symvec_keys
            raw_v isa AbstractVector || throw(FrdcError("usage/invalid-$(prefix)-option", "Option ':$(ksym)' must be an array of strings."; exit_code = 2, field = "$(prefix)_opts.$(ksym)"))
            Symbol[Symbol(strip(string(x))) for x in raw_v]
        elseif ksym === :lambda && raw_v isa AbstractString
            lowercase(strip(String(raw_v))) == "auto" ? :auto : _jfloat(raw_v, "$(prefix)_opts.lambda")
        else
            _jfloat(raw_v, "$(prefix)_opts.$(ksym)")
        end
        push!(out, ksym => val)
    end
    return out
end

"""
    build_solver(name::AbstractString, opts::AbstractDict=Dict{String,Any}()) -> MEM.AbstractSolver

Construct one of the 14 exported `MacroEconometricModels` v2.0.1 structural
solvers with strict option validation.
"""
function build_solver(name::AbstractString, opts::AbstractDict = Dict{String,Any}())::MEM.AbstractSolver
    key = lowercase(replace(strip(String(name)), "-" => "_"))
    return try
        if key in ("perturbation", "gensys", "klein", "blanchard_kahn", "bk", "sparse_klein")
            kws = _validate_and_coerce_opts(opts, (:order, :method), "solver", (:method,), (:order,), ())
            key != "perturbation" && !any(p -> p.first === :method, kws) && push!(kws, :method => (key == "bk" ? :blanchard_kahn : Symbol(key)))
            MEM.Perturbation(; kws...)
        elseif key == "egm"
            MEM.EGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol), "solver", (), (:max_iter,), ())...)
        elseif key == "two_asset_egm"
            MEM.TwoAssetEGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :howard_steps), "solver", (), (:max_iter, :howard_steps), ())...)
        elseif key == "dcegm"
            MEM.DCEGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol), "solver", (), (:max_iter,), ())...)
        elseif key == "howard_vfi"
            MEM.HowardVFI(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :howard_steps), "solver", (), (:max_iter, :howard_steps), ())...)
        elseif key in ("upwind_hjb", "hjb")
            MEM.UpwindHJB(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :dt), "solver", (), (:max_iter,), ())...)
        elseif key == "lifecycle_egm"
            MEM.LifeCycleEGM(; _validate_and_coerce_opts(opts, (:max_iter, :tol), "solver", (), (:max_iter,), ())...)
        elseif key == "ssj"
            MEM.SSJ(; _validate_and_coerce_opts(opts, (:T_horizon, :n_reduced, :unknowns, :targets, :shocks, :eps), "solver", (), (:T_horizon, :n_reduced), (), (:unknowns, :targets, :shocks))...)
        elseif key in ("reiter", "winberry")
            kws = _validate_and_coerce_opts(opts, (:n_reduced, :hh_solver, :distribution, :n_moments, :n_quad), "solver", (:hh_solver, :distribution), (:n_reduced, :n_moments, :n_quad), ())
            key == "winberry" && !any(p -> p.first === :distribution, kws) && push!(kws, :distribution => :winberry)
            MEM.Reiter(; kws...)
        elseif key in ("krusell_smith", "ks")
            tb_sym = Symbol("T_" * "burn")
            norm_opts = Dict{Symbol,Any}()
            for (k, v) in opts
                ks = Symbol(strip(string(k)))
                norm_opts[(ks === :burnin || ks === :burn) ? tb_sym : ks] = v
            end
            MEM.KrusellSmith(; _validate_and_coerce_opts(norm_opts, (:T_sim, tb_sym, :max_outer, :seed), "solver", (), (:T_sim, tb_sym, :max_outer, :seed), ())...)
        elseif key in ("projection", "chebyshev")
            MEM.Projection(; _validate_and_coerce_opts(opts, (:degree, :max_iter, :tol), "solver", (), (:degree, :max_iter), ())...)
        elseif key in ("pfi", "time_iteration")
            MEM.PFI(; _validate_and_coerce_opts(opts, (:degree, :damping, :max_iter, :tol), "solver", (), (:degree, :max_iter), ())...)
        elseif key == "vfi"
            MEM.VFI(; _validate_and_coerce_opts(opts, (:max_iter, :tol, :howard_steps), "solver", (), (:max_iter, :howard_steps), ())...)
        elseif key in ("rational_inattention", "ri")
            MEM.RationalInattention(; _validate_and_coerce_opts(opts, (:strategic_complementarity, :horizon), "solver", (), (:horizon,), ())...)
        else
            best = _closest_candidate(key, _SOLVER_CANONICAL_NAMES)
            patch = best === nothing ? nothing : [Dict{String,Any}("op" => "replace", "path" => "/solver", "value" => best)]
            throw(FrdcError("usage/unknown-solver", "Unknown structural solver '$(name)'."; exit_code = 2, field = "solver", expected = join(_SOLVER_CANONICAL_NAMES, ", "), got = String(name), fix_hint = best === nothing ? "Specify a valid structural solver." : "Did you mean '$(best)'?", suggested_patch = patch))
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.solve"))
    end
end

"""
    build_estimator(name::AbstractString, opts::AbstractDict=Dict{String,Any}()) -> MEM.AbstractEstimator

Construct one of the 8 exported `MacroEconometricModels` v2.0.1 structural
estimators, honoring `SMC` (`n_smc`), `SMC2` (`n_smc`, `n_particles`), and
`DSGEVAR` (`n_particles`).
"""
function build_estimator(name::AbstractString, opts::AbstractDict = Dict{String,Any}())::MEM.AbstractEstimator
    key = lowercase(replace(strip(String(name)), "-" => "_"))
    return try
        if key == "mle"
            MEM.MLE(; _validate_and_coerce_opts(opts, (:optimizer, :transform, :f_reltol, :max_iter), "estimator", (:optimizer,), (:max_iter,), (:transform,))...)
        elseif key in ("rwmh", "mh")
            MEM.RWMH(; _validate_and_coerce_opts(opts, (:n_draws, :burnin, :n_chains, :keep_burnin, :proposal, :proposal_scale, :adapt_interval, :transform), "estimator", (:proposal,), (:n_draws, :burnin, :n_chains, :adapt_interval), (:keep_burnin, :transform))...)
        elseif key == "smc"
            hints = Dict{Symbol,Tuple{String,String}}(:n_particles => ("n_smc", "SMC uses 'n_smc' (not 'n_particles'); use 'smc2' for nested particle filtering."))
            MEM.SMC(; _validate_and_coerce_opts(opts, (:n_smc, :n_mh_steps, :ess_target, :n_blocks, :max_stages, :min_dphi), "estimator", (), (:n_smc, :n_mh_steps, :n_blocks, :max_stages), (), (), hints)...)
        elseif key == "smc2"
            MEM.SMC2(; _validate_and_coerce_opts(opts, (:n_smc, :n_particles, :n_mh_steps, :ess_target, :n_blocks, :delayed_acceptance, :n_screen, :max_stages, :min_dphi), "estimator", (), (:n_smc, :n_particles, :n_mh_steps, :n_blocks, :n_screen, :max_stages), (:delayed_acceptance,))...)
        elseif key in ("dsge_var", "dsgevar")
            hints = Dict{Symbol,Tuple{String,String}}(:n_smc => ("n_particles", "DSGEVAR uses 'n_particles' (not 'n_smc') when method=:smc."))
            MEM.DSGEVAR(; _validate_and_coerce_opts(opts, (:p, :lambda, :method, :include_intercept, :measurement_jitter, :n_draws, :burnin, :n_particles, :step_scale), "estimator", (:method,), (:p, :n_draws, :burnin, :n_particles), (:include_intercept,), (), hints)...)
        elseif key in ("irf_matching", "irfmatching")
            MEM.IRFMatching(; _validate_and_coerce_opts(opts, (:horizon, :weighting, :optimizer, :max_iter), "estimator", (:weighting, :optimizer), (:horizon, :max_iter), ())...)
        elseif key == "smm"
            MEM.SMM(; _validate_and_coerce_opts(opts, (:n_sim, :T_sim, :n_lags, :weighting, :optimizer, :max_iter), "estimator", (:weighting, :optimizer), (:n_sim, :T_sim, :n_lags, :max_iter), ())...)
        elseif key in ("analytical_gmm", "analyticalgmm", "gmm")
            MEM.AnalyticalGMM(; _validate_and_coerce_opts(opts, (:n_lags, :weighting, :optimizer, :max_iter), "estimator", (:weighting, :optimizer), (:n_lags, :max_iter), ())...)
        else
            best = _closest_candidate(key, _ESTIMATOR_CANONICAL_NAMES)
            patch = best === nothing ? nothing : [Dict{String,Any}("op" => "replace", "path" => "/estimator", "value" => best)]
            throw(FrdcError("usage/unknown-estimator", "Unknown structural estimator '$(name)'."; exit_code = 2, field = "estimator", expected = join(_ESTIMATOR_CANONICAL_NAMES, ", "), got = String(name), fix_hint = best === nothing ? "Specify a valid structural estimator." : "Did you mean '$(best)'?", suggested_patch = patch))
        end
    catch ex
        ex isa FrdcError && rethrow()
        throw(map_exception(ex; op = "structural.estimate"))
    end
end
