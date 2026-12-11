# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _TableView = NamedTuple{(:name, :columns),Tuple{String,NamedTuple}}

function _to_scalar_cell(val)
    if val === nothing || val isa Missing
        return nothing
    elseif val isa Bool || val isa Integer || val isa AbstractFloat || val isa AbstractString
        return val
    elseif val isa Symbol
        return String(val)
    elseif val isa Dates.AbstractTime || val isa VersionNumber || val isa Enum
        return string(val)
    elseif val isa AbstractArray
        return string(nameof(typeof(val)), "{", eltype(val), "}(", join(size(val), "x"), ")")
    elseif val isa AbstractDict
        return string("Dict(", length(val), " entries)")
    elseif val isa Tuple
        return join([string(_to_scalar_cell(x)) for x in val], ", ")
    else
        s = string(val)
        return ncodeunits(s) > 160 ? (first(s, 157) * "...") : s
    end
end

function _sanitize_column_vec(vec::AbstractVector)
    T = Base.nonmissingtype(eltype(vec))
    if T <: Union{Bool,Integer,AbstractFloat,AbstractString,Dates.AbstractTime}
        return collect(vec)
    elseif T <: Symbol
        return Union{Missing,String}[(v === missing ? missing : String(v)) for v in vec]
    else
        return Any[_to_scalar_cell(v) for v in vec]
    end
end

function _sanitize_namedtuple_columns(nt::NamedTuple)::NamedTuple
    cnames = keys(nt)
    isempty(cnames) && return (;)
    vecs = Tuple(_sanitize_column_vec(getfield(nt, k)) for k in cnames)
    return NamedTuple{cnames}(vecs)
end

function _safe_getprop(obj, sym::Symbol, default = nothing)
    hasproperty(obj, sym) || return default
    return try
        getproperty(obj, sym)
    catch
        default
    end
end

function _matrix_to_long_table(
    M::AbstractMatrix,
    row_labels::Vector{String},
    col_labels::Vector{String};
    row_col::Symbol = :row,
    col_col::Symbol = :col,
    val_col::Symbol = :value,
)::NamedTuple
    nr, nc = size(M)
    r_out = Vector{String}(undef, nr * nc)
    c_out = Vector{String}(undef, nr * nc)
    v_out = Vector{Float64}(undef, nr * nc)
    idx = 0
    for j in 1:nc
        cl = j <= length(col_labels) ? col_labels[j] : "c$(j)"
        for i in 1:nr
            idx += 1
            r_out[idx] = i <= length(row_labels) ? row_labels[i] : "r$(i)"
            c_out[idx] = cl
            v_out[idx] = Float64(M[i, j])
        end
    end
    return NamedTuple{(row_col, col_col, val_col)}((r_out, c_out, v_out))
end

function _summary_kv_table(obj)::NamedTuple
    T = typeof(obj)
    fnames = fieldnames(T)
    f_col = String[]
    t_col = String[]
    v_col = Any[]
    for fn in fnames
        val = try
            getfield(obj, fn)
        catch
            nothing
        end
        push!(f_col, String(fn))
        push!(t_col, string(nameof(typeof(val))))
        push!(v_col, _to_scalar_cell(val))
    end
    return (field = f_col, type = t_col, value = v_col)
end

function _views_for_economy(obj)::Vector{_TableView}
    views = _TableView[]
    ir = _safe_getprop(obj, :ir, obj)
    blocks = _safe_getprop(obj, :blocks, ())
    ename = string(_safe_getprop(obj, :name, _safe_getprop(ir, :name, nameof(typeof(obj)))))
    compiled_flag = _safe_getprop(obj, :compiled, nothing) !== nothing || (obj isa MEM.CompiledEconomy)

    params_list = _safe_getprop(ir, :parameters, ())
    vars_list = _safe_getprop(ir, :variables, ())
    shocks_list = _safe_getprop(ir, :shocks, ())
    eqs_list = _safe_getprop(ir, :equations, ())

    push!(views, (
        name = "summary",
        columns = (
            field = ["name", "type", "compiled", "n_blocks", "n_parameters", "n_variables", "n_shocks", "n_equations"],
            value = Any[
                ename,
                string(nameof(typeof(obj))),
                compiled_flag,
                blocks isa Tuple || blocks isa AbstractVector ? length(blocks) : 0,
                params_list isa AbstractVector || params_list isa Tuple ? length(params_list) : 0,
                vars_list isa AbstractVector || vars_list isa Tuple ? length(vars_list) : 0,
                shocks_list isa AbstractVector || shocks_list isa Tuple ? length(shocks_list) : 0,
                eqs_list isa AbstractVector || eqs_list isa Tuple ? length(eqs_list) : 0,
            ],
        ),
    ))

    if (params_list isa AbstractVector || params_list isa Tuple) && !isempty(params_list)
        p_names = String[string(_safe_getprop(p, :name, p)) for p in params_list]
        p_vals = Any[_to_scalar_cell(_safe_getprop(p, :value, nothing)) for p in params_list]
        p_derived = Bool[_safe_getprop(p, :derived_expr, nothing) !== nothing for p in params_list]
        push!(views, (
            name = "parameters",
            columns = (name = p_names, value = p_vals, derived = p_derived),
        ))
    end

    if (vars_list isa AbstractVector || vars_list isa Tuple) && !isempty(vars_list)
        v_names = String[string(_safe_getprop(v, :name, v)) for v in vars_list]
        v_scale = String[string(_safe_getprop(v, :scale, :level)) for v in vars_list]
        push!(views, (
            name = "variables",
            columns = (name = v_names, scale = v_scale),
        ))
    end

    if (shocks_list isa AbstractVector || shocks_list isa Tuple) && !isempty(shocks_list)
        s_names = String[string(_safe_getprop(s, :name, s)) for s in shocks_list]
        push!(views, (
            name = "shocks",
            columns = (name = s_names,),
        ))
    end

    if (blocks isa Tuple || blocks isa AbstractVector) && !isempty(blocks)
        b_names = String[string(_safe_getprop(b, :name, _safe_getprop(_safe_getprop(b, :ir, nothing), :name, "block_$(i)"))) for (i, b) in enumerate(blocks)]
        b_types = String[string(nameof(typeof(b))) for b in blocks]
        push!(views, (
            name = "blocks",
            columns = (block = b_names, type = b_types),
        ))
    end

    return views
end

function _views_for_steady_state(obj)::Vector{_TableView}
    views = _TableView[]
    agg = _safe_getprop(obj, :aggregates, nothing)
    if agg isa AbstractDict && !isempty(agg)
        ks = sort!(String[string(k) for k in keys(agg)])
        vs = Any[_to_scalar_cell(agg[k]) for k in ks]
        push!(views, (name = "aggregates", columns = (variable = ks, value = vs)))
    elseif agg isa NamedTuple && !isempty(agg)
        ks = String[String(k) for k in keys(agg)]
        vs = Any[_to_scalar_cell(getfield(agg, k)) for k in keys(agg)]
        push!(views, (name = "aggregates", columns = (variable = ks, value = vs)))
    end
    prices = _safe_getprop(obj, :prices, nothing)
    if prices isa AbstractDict && !isempty(prices)
        ks = sort!(String[string(k) for k in keys(prices)])
        vs = Any[_to_scalar_cell(prices[k]) for k in ks]
        push!(views, (name = "prices", columns = (price = ks, value = vs)))
    end
    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _views_for_svar_id(obj)::Vector{_TableView}
    views = _TableView[]
    vnames_raw = _safe_getprop(obj, :varnames, nothing)
    snames_raw = _safe_getprop(obj, :shock_names, nothing)
    B0 = _safe_getprop(obj, :B0, _safe_getprop(obj, :B, _safe_getprop(obj, :Q, nothing)))
    if B0 isa AbstractMatrix
        nr, nc = size(B0)
        rl = vnames_raw isa AbstractVector ? String[string(x) for x in vnames_raw] : String["v$(i)" for i in 1:nr]
        cl = snames_raw isa AbstractVector ? String[string(x) for x in snames_raw] : String["s$(j)" for j in 1:nc]
        push!(views, (
            name = "impact_matrix",
            columns = _matrix_to_long_table(B0, rl, cl; row_col = :variable, col_col = :shock, val_col = :value),
        ))
    end
    irf_arr = _safe_getprop(obj, :irf, nothing)
    if irf_arr isa AbstractArray && ndims(irf_arr) == 3
        nh, nv, ns = size(irf_arr)
        rl = vnames_raw isa AbstractVector ? String[string(x) for x in vnames_raw] : String["v$(i)" for i in 1:nv]
        cl = snames_raw isa AbstractVector ? String[string(x) for x in snames_raw] : String["s$(j)" for j in 1:ns]
        h_col = Int[]
        v_col = String[]
        s_col = String[]
        val_col = Float64[]
        for s in 1:ns, v in 1:nv, h in 1:nh
            push!(h_col, h - 1)
            push!(v_col, v <= length(rl) ? rl[v] : "v$(v)")
            push!(s_col, s <= length(cl) ? cl[s] : "s$(s)")
            push!(val_col, Float64(irf_arr[h, v, s]))
        end
        push!(views, (
            name = "irf",
            columns = (horizon = h_col, variable = v_col, shock = s_col, value = val_col),
        ))
    end
    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _views_for_io_result(obj)::Vector{_TableView}
    views = _TableView[]
    sectors_raw = _safe_getprop(obj, :sectors, nothing)
    sectors = sectors_raw isa AbstractVector ? String[string(s) for s in sectors_raw] : nothing

    if sectors !== nothing && !isempty(sectors)
        n = length(sectors)
        syms = Symbol[:sector]
        vecs = Any[sectors]
        for fn in fieldnames(typeof(obj))
            fn == :sectors && continue
            val = try getfield(obj, fn) catch; nothing end
            if val isa AbstractVector && length(val) == n
                push!(syms, fn)
                push!(vecs, _sanitize_column_vec(val))
            end
        end
        if length(syms) > 1
            push!(views, (name = "sectors", columns = NamedTuple{Tuple(syms)}(Tuple(vecs))))
        end
    end

    shocks_vec = _safe_getprop(obj, :shocks, nothing)
    exact_vec = _safe_getprop(obj, :exact, nothing)
    if shocks_vec isa AbstractVector && exact_vec isa AbstractVector && length(shocks_vec) == length(exact_vec)
        hulten = _safe_getprop(obj, :hulten, fill(NaN, length(shocks_vec)))
        sec_ord = _safe_getprop(obj, :second_order, fill(NaN, length(shocks_vec)))
        push!(views, (
            name = "shock_curve",
            columns = (
                shock = Float64[Float64(x) for x in shocks_vec],
                exact = Float64[Float64(x) for x in exact_vec],
                hulten = Float64[Float64(x) for x in hulten],
                second_order = Float64[Float64(x) for x in sec_ord],
            ),
        ))
    end

    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _views_for_counterfactual(obj)::Vector{_TableView}
    views = _TableView[]
    outcomes = _safe_getprop(obj, :outcomes, nothing)
    instruments = _safe_getprop(obj, :instruments, nothing)
    deltas = _safe_getprop(obj, :deltas, _safe_getprop(obj, :delta, nothing))
    if deltas isa AbstractVector
        push!(views, (
            name = "deltas",
            columns = (horizon = collect(0:(length(deltas) - 1)), delta = Float64[Float64(x) for x in deltas]),
        ))
    end
    if outcomes isa AbstractVector && !isempty(outcomes)
        out_names = String[string(x) for x in outcomes]
        inst_names = instruments isa AbstractVector ? String[string(x) for x in instruments] : String[]
        push!(views, (
            name = "targets",
            columns = (
                role = vcat(fill("outcome", length(out_names)), fill("instrument", length(inst_names))),
                name = vcat(out_names, inst_names),
            ),
        ))
    end
    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _views_for_generic_struct(obj)::Vector{_TableView}
    views = _TableView[]
    # 1-row hypothesis test table if statistic & pvalue are present
    if hasproperty(obj, :statistic) && hasproperty(obj, :pvalue)
        stat_v = _safe_getprop(obj, :statistic, nothing)
        pval_v = _safe_getprop(obj, :pvalue, nothing)
        if stat_v isa Real && pval_v isa Real
            syms = Symbol[:test, :statistic, :pvalue]
            vals = Any[[string(nameof(typeof(obj)))], [Float64(stat_v)], [Float64(pval_v)]]
            for fn in fieldnames(typeof(obj))
                (fn == :statistic || fn == :pvalue) && continue
                fv = try getfield(obj, fn) catch; nothing end
                if fv isa Union{Real,Bool,AbstractString,Symbol}
                    push!(syms, fn)
                    push!(vals, [_to_scalar_cell(fv)])
                end
            end
            push!(views, (name = "test", columns = NamedTuple{Tuple(syms)}(Tuple(vals))))
        end
    end

    # Collect matching-length 1D numeric vectors into a "series" view if at least 2 exist
    vec_fields = Tuple{Symbol,AbstractVector}[]
    for fn in fieldnames(typeof(obj))
        fv = try getfield(obj, fn) catch; nothing end
        if fv isa AbstractVector && !isempty(fv)
            et = Base.nonmissingtype(eltype(fv))
            if et <: Union{Real,AbstractString,Symbol,Dates.AbstractTime}
                push!(vec_fields, (fn, fv))
            end
        end
    end
    if !isempty(vec_fields)
        n0 = length(vec_fields[1][2])
        matching = filter(p -> length(p[2]) == n0, vec_fields)
        if length(matching) >= 2
            syms = Symbol[p[1] for p in matching]
            cols = Tuple(_sanitize_column_vec(p[2]) for p in matching)
            push!(views, (name = "series", columns = NamedTuple{Tuple(syms)}(cols)))
        end
    end

    push!(views, (name = "summary", columns = _summary_kv_table(obj)))
    return views
end

function _is_extracted_table_vector(obj)::Bool
    obj isa AbstractVector || return false
    isempty(obj) && return false
    for el in obj
        el isa NamedTuple || return false
        ks = keys(el)
        length(ks) == 2 && :name in ks && :columns in ks || return false
        el.name isa AbstractString && el.columns isa NamedTuple || return false
    end
    return true
end

function _all_tables_for(obj)::Vector{_TableView}
    obj === nothing && return _TableView[]

    if _is_extracted_table_vector(obj)
        return _TableView[
            (name = String(el.name), columns = _sanitize_namedtuple_columns(el.columns))
            for el in obj
        ]
    end

    if obj isa NamedTuple
        isempty(obj) && return _TableView[]
        vals = values(obj)
        if all(v -> v isa AbstractVector, vals)
            n0 = length(first(vals))
            if all(v -> length(v) == n0, vals)
                return _TableView[(name = "result", columns = _sanitize_namedtuple_columns(obj))]
            end
        end
        if all(v -> v === nothing || v isa Missing || v isa Union{Number,Bool,AbstractString,Symbol,Dates.AbstractTime}, vals)
            cnames = keys(obj)
            cols = NamedTuple{cnames}(Tuple([_to_scalar_cell(getfield(obj, k))] for k in cnames))
            return _TableView[(name = "result", columns = cols)]
        end
        ks = String[String(k) for k in keys(obj)]
        vs = Any[_to_scalar_cell(getfield(obj, k)) for k in keys(obj)]
        return _TableView[(name = "result", columns = (field = ks, value = vs))]
    end

    if obj isa AbstractVector{<:NamedTuple}
        isempty(obj) && return _TableView[]
        ct = Tables.columntable(obj)
        return _TableView[(name = "result", columns = _sanitize_namedtuple_columns(ct))]
    end

    if obj isa AbstractDict
        isempty(obj) && return _TableView[]
        ks = sort!(String[string(k) for k in keys(obj)])
        # Build lookup by stringified key for deterministic ordering
        str_map = Dict{String,Any}(string(k) => v for (k, v) in pairs(obj))
        if all(k -> str_map[k] isa AbstractVector, ks)
            n0 = length(str_map[ks[1]])
            if all(k -> length(str_map[k]) == n0, ks) &&
               all(k -> all(el -> el === nothing || el isa Missing || el isa Union{Number,Bool,AbstractString,Symbol}, str_map[k]), ks)
                syms = Symbol[Symbol(k) for k in ks]
                vecs = Tuple(_sanitize_column_vec(str_map[k]) for k in ks)
                return _TableView[(name = "result", columns = NamedTuple{Tuple(syms)}(vecs))]
            end
        end
        vs = Any[_to_scalar_cell(str_map[k]) for k in ks]
        return _TableView[(name = "result", columns = (key = ks, value = vs))]
    end

    if obj isa AbstractMatrix
        nr, nc = size(obj)
        syms = vcat([:row], Symbol[Symbol("col_$(j)") for j in 1:nc])
        vecs = Any[collect(1:nr)]
        for j in 1:nc
            push!(vecs, _sanitize_column_vec(vec(obj[:, j])))
        end
        return _TableView[(name = "result", columns = NamedTuple{Tuple(syms)}(Tuple(vecs)))]
    end

    if obj isa AbstractVector
        return _TableView[(
            name = "result",
            columns = (index = collect(1:length(obj)), value = _sanitize_column_vec(obj)),
        )]
    end

    if obj isa Union{Number,AbstractString,Bool,Symbol,Dates.AbstractTime}
        return _TableView[(name = "result", columns = (value = [_to_scalar_cell(obj)],))]
    end

    if Tables.istable(obj)
        ct = Tables.columntable(obj)
        return _TableView[(name = "result", columns = _sanitize_namedtuple_columns(ct))]
    end

    if obj isa MEM.Economy || obj isa MEM.CompiledEconomy || obj isa MEM.EconomyIR ||
       obj isa MEM.BlockIR || obj isa MEM.AgentBlockIR
        return _views_for_economy(obj)
    elseif obj isa MEM.AbstractSteadyState
        return _views_for_steady_state(obj)
    elseif obj isa MEM.AbstractNonGaussianSVAR ||
           obj isa MEM.AriasSVARResult ||
           obj isa MEM.UhligSVARResult ||
           obj isa MEM.BayesianSetIdentifiedSVAR ||
           obj isa MEM.SignIdentifiedSet ||
           obj isa MEM.RobustBayesResult ||
           obj isa MEM.MaxShareResult ||
           obj isa MEM.SVECResult
        return _views_for_svar_id(obj)
    elseif obj isa MEM.AbstractIOResult || obj isa MEM.ProductionNetwork
        return _views_for_io_result(obj)
    elseif obj isa MEM.AbstractCounterfactual
        return _views_for_counterfactual(obj)
    end

    return _views_for_generic_struct(obj)
end

"""
    extract_tables(obj; view::Union{Nothing,String}=nothing) -> Vector{NamedTuple{(:name,:columns),Tuple{String,NamedTuple}}}

Extract one or more named columnar `NamedTuple` tables from any `MacroEconometricModels`
object, `Tables.jl` table, dictionary, matrix, vector, or scalar directly into columnar vectors. When `view` is specified, returns only the matching view or throws
`FrdcError("usage/unknown-view", ...; exit_code=2)`.
"""
function extract_tables(
    obj;
    view::Union{Nothing,AbstractString} = nothing,
)::Vector{_TableView}
    all_views = _all_tables_for(obj)
    view === nothing && return all_views
    v_str = strip(String(view))
    isempty(v_str) && return all_views

    matched = _TableView[v for v in all_views if v.name == v_str]
    if isempty(matched)
        avail = String[v.name for v in all_views]
        throw(FrdcError(
            "usage/unknown-view",
            "Unknown view '$(v_str)' for $(nameof(typeof(obj))).";
            exit_code = 2,
            retryable = true,
            field = "view",
            expected = isempty(avail) ? "none" : join(avail, ", "),
            got = v_str,
            fix_hint = isempty(avail) ? "This object exposes no named views." :
                ("Available views: " * join(avail, ", ")),
        ))
    end
    return matched
end

"""
    list_views(obj) -> Vector{String}

Return the ordered list of tabular view names available for `obj`.
"""
function list_views(obj)::Vector{String}
    return String[v.name for v in _all_tables_for(obj)]
end
