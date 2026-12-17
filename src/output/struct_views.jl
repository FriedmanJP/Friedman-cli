# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

_is_scalar_cell_elem(x)::Bool =
    x === nothing || x isa Missing ||
    x isa Union{Number,AbstractString,Symbol,Bool,VersionNumber,Dates.AbstractTime,Enum}

function _format_vector_cell(vec::AbstractVector)::String
    isempty(vec) && return ""
    n = length(vec)
    if all(_is_scalar_cell_elem, vec)
        if n <= 32
            return join(String[(x === nothing || x isa Missing) ? "" : string(_to_scalar_cell(x)) for x in vec], ", ")
        end
        head = join(String[(x === nothing || x isa Missing) ? "" : string(_to_scalar_cell(x)) for x in @view(vec[1:5])], ", ")
        return "$(head), ... ($(n) items)"
    elseif all(x -> x isa Tuple, vec)
        return n <= 16 ? join(String["(" * string(_to_scalar_cell(x)) * ")" for x in vec], "; ") : "$(n) tuples"
    elseif all(x -> x isa AbstractMatrix, vec)
        return "$(n) matrices ($(join(size(vec[1]), "x")))"
    elseif all(x -> x isa AbstractVector, vec)
        lens = join(Int[length(x) for x in @view(vec[1:min(4, n)])], ", ")
        return "$(n) vectors (lengths $(lens)$(n > 4 ? ", ..." : ""))"
    end
    return "$(n) items"
end

function _format_dict_cell(d::AbstractDict)::String
    isempty(d) && return ""
    ks = sort!(collect(keys(d)); by = string)
    if length(ks) <= 8 && all(k -> _is_scalar_cell_elem(d[k]), ks)
        return join(String["$(k)=$(_to_scalar_cell(d[k]))" for k in ks], ", ")
    end
    preview = join(String[string(k) for k in ks[1:min(6, length(ks))]], ", ")
    return "$(length(ks)) keys: $(preview)$(length(ks) > 6 ? ", ..." : "")"
end

function _format_fallback_cell(val)::String
    s = try
        sprint(show, val; context = :compact => true)
    catch
        string(nameof(typeof(val)))
    end
    if occursin('\n', s) || occursin("Array{", s) || occursin("Matrix{", s) ||
       occursin("Vector{", s) || occursin("Dict(", s)
        s = string(nameof(typeof(val)))
    end
    return ncodeunits(s) > 160 ? (first(s, 157) * "...") : s
end

function _compact_any_col(vals::Vector{Any})
    isempty(vals) && return vals
    if all(v -> v isa Bool, vals)
        return Bool[Bool(v) for v in vals]
    elseif all(v -> v isa Integer && !(v isa Bool), vals)
        return Int[Int(v) for v in vals]
    elseif all(v -> v isa Real && !(v isa Bool), vals)
        return Float64[Float64(v) for v in vals]
    elseif all(v -> v isa AbstractString, vals)
        return String[String(v) for v in vals]
    end
    return vals
end

function _dict_lookup_str(d::AbstractDict, sk::String)
    haskey(d, sk) && return d[sk]
    sym = Symbol(sk)
    haskey(d, sym) && return d[sym]
    for (k, v) in pairs(d)
        string(k) == sk && return v
    end
    return nothing
end

_is_nested_dict_entry(v)::Bool =
    (v isa AbstractDict && !isempty(v)) ||
    (v isa AbstractVector && !isempty(v) && all(el -> el isa AbstractDict, v))

function _push_unique_view!(views::Vector{_TableView}, seen::Set{String}, tv::_TableView)::Nothing
    nm = tv.name
    if nm in seen
        idx = 2
        while "$(nm)_$(idx)" in seen
            idx += 1
        end
        nm = "$(nm)_$(idx)"
    end
    push!(seen, nm)
    push!(views, (name = nm, columns = tv.columns))
    return nothing
end

function _nested_dict_to_view(name::String, d::AbstractDict)::_TableView
    ks_orig = sort!(collect(keys(d)); by = string)
    ks_str = String[string(k) for k in ks_orig]
    if !isempty(ks_orig) && all(k -> d[k] isa AbstractDict, ks_orig)
        sub_set = Set{String}()
        for k in ks_orig
            for sk in keys(d[k])
                push!(sub_set, string(sk))
            end
        end
        sub_ks = sort!(collect(sub_set))
        if !isempty(sub_ks)
            key_sym = ("key" in sub_ks) ? :entry_key : :key
            syms = Symbol[key_sym]
            vecs = Any[ks_str]
            used = Set{Symbol}([key_sym])
            for sk in sub_ks
                cs = Symbol(sk)
                if cs in used
                    cs = Symbol("col_", sk)
                end
                push!(used, cs)
                push!(syms, cs)
                raw = Any[_to_scalar_cell(_dict_lookup_str(d[ko], sk)) for ko in ks_orig]
                push!(vecs, _compact_any_col(raw))
            end
            return (name = name, columns = NamedTuple{Tuple(syms)}(Tuple(vecs)))
        end
    end
    vals = _compact_any_col(Any[_to_scalar_cell(d[ko]) for ko in ks_orig])
    return (name = name, columns = (key = ks_str, value = vals))
end

function _vec_of_dicts_to_view(name::String, v::AbstractVector)::_TableView
    sub_set = Set{String}()
    for el in v
        for sk in keys(el)
            push!(sub_set, string(sk))
        end
    end
    sub_ks = sort!(collect(sub_set))
    isempty(sub_ks) && return (name = name, columns = (index = collect(1:length(v)),))
    syms = Symbol[]
    vecs = Any[]
    used = Set{Symbol}()
    for sk in sub_ks
        cs = Symbol(sk)
        if cs in used
            cs = Symbol("col_", sk)
        end
        push!(used, cs)
        push!(syms, cs)
        raw = Any[_to_scalar_cell(_dict_lookup_str(el, sk)) for el in v]
        push!(vecs, _compact_any_col(raw))
    end
    return (name = name, columns = NamedTuple{Tuple(syms)}(Tuple(vecs)))
end

function _matrix_to_typed_view(
    name::String,
    M::AbstractMatrix;
    row_labels = nothing,
    col_labels = nothing,
    row_col::Symbol = :row,
    col_col::Symbol = :col,
    val_col::Symbol = :value,
)::_TableView
    nr, nc = size(M)
    rl = (row_labels isa AbstractVector && length(row_labels) == nr) ?
        String[string(x) for x in row_labels] : String["r$(i)" for i in 1:nr]
    cl = (col_labels isa AbstractVector && length(col_labels) == nc) ?
        String[string(x) for x in col_labels] : String["c$(j)" for j in 1:nc]
    et = eltype(M)
    if et <: Bool
        r_out = Vector{String}(undef, nr * nc)
        c_out = Vector{String}(undef, nr * nc)
        v_out = Vector{Bool}(undef, nr * nc)
        idx = 0
        for j in 1:nc, i in 1:nr
            idx += 1
            r_out[idx] = rl[i]
            c_out[idx] = cl[j]
            v_out[idx] = Bool(M[i, j])
        end
        return (name = name, columns = NamedTuple{(row_col, col_col, val_col)}((r_out, c_out, v_out)))
    elseif et <: Integer
        r_out = Vector{String}(undef, nr * nc)
        c_out = Vector{String}(undef, nr * nc)
        v_out = Vector{Int}(undef, nr * nc)
        idx = 0
        for j in 1:nc, i in 1:nr
            idx += 1
            r_out[idx] = rl[i]
            c_out[idx] = cl[j]
            v_out[idx] = Int(M[i, j])
        end
        return (name = name, columns = NamedTuple{(row_col, col_col, val_col)}((r_out, c_out, v_out)))
    elseif et <: Real
        return (name = name, columns = _matrix_to_long_table(M, rl, cl; row_col = row_col, col_col = col_col, val_col = val_col))
    else
        r_out = Vector{String}(undef, nr * nc)
        c_out = Vector{String}(undef, nr * nc)
        v_out = Vector{Any}(undef, nr * nc)
        idx = 0
        for j in 1:nc, i in 1:nr
            idx += 1
            r_out[idx] = rl[i]
            c_out[idx] = cl[j]
            v_out[idx] = _to_scalar_cell(M[i, j])
        end
        return (name = name, columns = NamedTuple{(row_col, col_col, val_col)}((r_out, c_out, _compact_any_col(v_out))))
    end
end

function _matrix_vec_to_view(
    name::String,
    mats::AbstractVector;
    item_labels = nothing,
)::_TableView
    all_int = all(m -> eltype(m) <: Integer && !(eltype(m) <: Bool), mats)
    all_real = !all_int && all(m -> eltype(m) <: Real, mats)
    item_col = String[]
    r_col = Int[]
    c_col = Int[]
    v_int = Int[]
    v_flt = Float64[]
    v_any = Any[]
    for (k, M) in enumerate(mats)
        M isa AbstractMatrix || continue
        lbl = (item_labels isa AbstractVector && k <= length(item_labels)) ? string(item_labels[k]) : string(k)
        nr, nc = size(M)
        for j in 1:nc, i in 1:nr
            push!(item_col, lbl)
            push!(r_col, i)
            push!(c_col, j)
            if all_int
                push!(v_int, Int(M[i, j]))
            elseif all_real
                push!(v_flt, Float64(M[i, j]))
            else
                push!(v_any, _to_scalar_cell(M[i, j]))
            end
        end
    end
    vals = all_int ? v_int : (all_real ? v_flt : _compact_any_col(v_any))
    return (name = name, columns = (item = item_col, row = r_col, col = c_col, value = vals))
end

function _array3d_to_view(name::String, A::AbstractArray)::_TableView
    d1, d2, d3 = size(A)
    n = d1 * d2 * d3
    i1 = Vector{Int}(undef, n)
    i2 = Vector{Int}(undef, n)
    i3 = Vector{Int}(undef, n)
    is_int = eltype(A) <: Integer && !(eltype(A) <: Bool)
    v_int = is_int ? Vector{Int}(undef, n) : Int[]
    v_flt = is_int ? Float64[] : Vector{Float64}(undef, n)
    idx = 0
    for k in 1:d3, j in 1:d2, i in 1:d1
        idx += 1
        i1[idx] = i
        i2[idx] = j
        i3[idx] = k
        if is_int
            v_int[idx] = Int(A[i, j, k])
        else
            v_flt[idx] = Float64(A[i, j, k])
        end
    end
    return (name = name, columns = (dim1 = i1, dim2 = i2, dim3 = i3, value = is_int ? v_int : v_flt))
end

function _nested_vec_to_view(name::String, vv::AbstractVector; labels = nothing)::_TableView
    ax_col = String[]
    idx_col = Int[]
    val_col = Any[]
    for (k, v) in enumerate(vv)
        v isa AbstractVector || continue
        lbl = (labels isa AbstractVector && k <= length(labels)) ? string(labels[k]) : "axis_$(k)"
        for (i, x) in enumerate(v)
            push!(ax_col, lbl)
            push!(idx_col, i)
            push!(val_col, _to_scalar_cell(x))
        end
    end
    return (name = name, columns = (axis = ax_col, index = idx_col, value = _compact_any_col(val_col)))
end

function _tuple_vec_to_view(name::String, tv::AbstractVector)::_TableView
    n = length(tv)
    k0 = length(tv[1])
    if k0 >= 2 && all(t -> length(t) == k0, tv)
        syms = vcat([:index], Symbol[Symbol("item_$(j)") for j in 1:k0])
        vecs = Any[collect(1:n)]
        for j in 1:k0
            push!(vecs, _compact_any_col(Any[_to_scalar_cell(t[j]) for t in tv]))
        end
        return (name = name, columns = NamedTuple{Tuple(syms)}(Tuple(vecs)))
    end
    return (name = name, columns = (index = collect(1:n), value = String[string(_to_scalar_cell(t)) for t in tv]))
end

function _views_for_dict(obj::AbstractDict)::Vector{_TableView}
    isempty(obj) && return _TableView[]
    ks = sort!(String[string(k) for k in keys(obj)])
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

    scalar_ks = String[]
    nested_views = _TableView[]
    seen = Set{String}(["result"])
    for k in ks
        v = str_map[k]
        if _is_nested_dict_entry(v)
            tv = v isa AbstractDict ? _nested_dict_to_view(k, v) : _vec_of_dicts_to_view(k, v)
            _push_unique_view!(nested_views, seen, tv)
        elseif v isa AbstractMatrix && !isempty(v)
            _push_unique_view!(nested_views, seen, _matrix_to_typed_view(k, v))
        elseif v isa AbstractDict && isempty(v)
            continue
        else
            push!(scalar_ks, k)
        end
    end

    views = _TableView[]
    if !isempty(scalar_ks)
        vs = Any[_to_scalar_cell(str_map[k]) for k in scalar_ks]
        push!(views, (name = "result", columns = (key = scalar_ks, value = vs)))
    end
    append!(views, nested_views)
    if isempty(views)
        push!(views, (name = "result", columns = (key = ks, value = fill("", length(ks)))))
    end
    return views
end

function _views_for_mixed_namedtuple(obj::NamedTuple)::Vector{_TableView}
    scalar_ks = String[]
    scalar_vs = Any[]
    nested_views = _TableView[]
    seen = Set{String}(["result"])
    for k in keys(obj)
        ks = String(k)
        v = getfield(obj, k)
        if _is_nested_dict_entry(v)
            tv = v isa AbstractDict ? _nested_dict_to_view(ks, v) : _vec_of_dicts_to_view(ks, v)
            _push_unique_view!(nested_views, seen, tv)
        elseif v isa AbstractMatrix && !isempty(v)
            _push_unique_view!(nested_views, seen, _matrix_to_typed_view(ks, v))
        elseif v isa AbstractVector && !isempty(v) && all(el -> el isa AbstractMatrix, v)
            _push_unique_view!(nested_views, seen, _matrix_vec_to_view(ks, v))
        elseif v isa AbstractDict && isempty(v)
            continue
        else
            push!(scalar_ks, ks)
            push!(scalar_vs, _to_scalar_cell(v))
        end
    end
    views = _TableView[]
    if !isempty(scalar_ks)
        push!(views, (name = "result", columns = (field = scalar_ks, value = scalar_vs)))
    end
    append!(views, nested_views)
    if isempty(views)
        ks = String[String(k) for k in keys(obj)]
        push!(views, (name = "result", columns = (field = ks, value = fill("", length(ks)))))
    end
    return views
end

function _summary_kv_table_clean(obj; omit_fields::Set{Symbol} = Set{Symbol}())::NamedTuple
    T = typeof(obj)
    fnames = fieldnames(T)
    f_col = String[]
    t_col = String[]
    v_col = Any[]
    for fn in fnames
        fn in omit_fields && continue
        val = try
            getfield(obj, fn)
        catch
            nothing
        end
        push!(f_col, String(fn))
        push!(t_col, string(nameof(typeof(val))))
        push!(v_col, _to_scalar_cell(val))
    end
    if isempty(f_col)
        push!(f_col, "type")
        push!(t_col, "Symbol")
        push!(v_col, string(nameof(T)))
        for fn in fnames
            val = try getfield(obj, fn) catch; nothing end
            if val isa AbstractArray
                push!(f_col, "$(fn)_dims")
                push!(t_col, "String")
                push!(v_col, join(size(val), "x"))
            elseif val isa AbstractDict
                push!(f_col, "$(fn)_entries")
                push!(t_col, "Int")
                push!(v_col, length(val))
            end
        end
    end
    return (field = f_col, type = t_col, value = v_col)
end

function _infer_matrix_labels(obj, fn::Symbol, M::AbstractMatrix)
    nr, nc = size(M)
    vnames = _safe_getprop(obj, :varnames, nothing)
    snames = _safe_getprop(obj, :shock_names, nothing)
    pnames = _safe_getprop(obj, :param_names, nothing)
    stnames = _safe_getprop(obj, :stat_names, nothing)

    rl = if vnames isa AbstractVector && length(vnames) == nr
        vnames
    elseif pnames isa AbstractVector && length(pnames) == nr
        pnames
    elseif stnames isa AbstractVector && length(stnames) == nr
        stnames
    else
        nothing
    end

    cl = if snames isa AbstractVector && length(snames) == nc && fn != :shocks
        snames
    elseif stnames isa AbstractVector && length(stnames) == nc
        stnames
    elseif vnames isa AbstractVector && length(vnames) == nc
        vnames
    elseif snames isa AbstractVector && length(snames) == nc
        snames
    else
        nothing
    end
    return (rl, cl)
end

function _extract_vector_groups!(
    views::Vector{_TableView},
    seen::Set{String},
    extracted::Set{Symbol},
    vec_fields::Vector{Tuple{Symbol,AbstractVector}},
)::Nothing
    isempty(vec_fields) && return nothing
    lengths = unique(Int[length(p[2]) for p in vec_fields])
    used_series = false
    for L in lengths
        grp = filter(p -> length(p[2]) == L, vec_fields)
        if length(grp) == 1
            fn, fv = grp[1]
            idx_sym = fn === :index ? :row_index : :index
            tv = (name = string(fn), columns = NamedTuple{(idx_sym, fn)}((collect(1:L), _sanitize_column_vec(fv))))
            _push_unique_view!(views, seen, tv)
            length(fv) > 16 && push!(extracted, fn)
        else
            vname = used_series ? string(grp[1][1]) : "series"
            used_series = true
            syms = Symbol[p[1] for p in grp]
            cols = Tuple(_sanitize_column_vec(p[2]) for p in grp)
            _push_unique_view!(views, seen, (name = vname, columns = NamedTuple{Tuple(syms)}(cols)))
            for (fn, fv) in grp
                length(fv) > 16 && push!(extracted, fn)
            end
        end
    end
    return nothing
end

function _extract_struct_compound_fields!(
    views::Vector{_TableView},
    seen::Set{String},
    extracted::Set{Symbol},
    obj;
    skip_fields::Set{Symbol} = Set{Symbol}(),
    skip_vec_names::Set{Symbol} = Set{Symbol}(),
)::Nothing
    vec_fields = Tuple{Symbol,AbstractVector}[]
    outcomes = _safe_getprop(obj, :outcomes, nothing)
    instruments = _safe_getprop(obj, :instruments, nothing)
    params_lbl = _safe_getprop(obj, :params, nothing)

    for fn in fieldnames(typeof(obj))
        fn in skip_fields && continue
        fv = try getfield(obj, fn) catch; nothing end
        fv === nothing && continue

        if fv isa AbstractVector && !isempty(fv)
            et = Base.nonmissingtype(eltype(fv))
            if et <: Union{Real,Bool,AbstractString,Symbol,Dates.AbstractTime} || all(_is_scalar_cell_elem, fv)
                if !(fn in skip_vec_names)
                    push!(vec_fields, (fn, fv))
                end
            elseif all(el -> el isa AbstractMatrix, fv)
                lbls = if fn in (:A_x, :W_x) && outcomes isa AbstractVector
                    outcomes
                elseif fn in (:A_z, :W_z) && instruments isa AbstractVector
                    instruments
                else
                    nothing
                end
                _push_unique_view!(views, seen, _matrix_vec_to_view(string(fn), fv; item_labels = lbls))
                push!(extracted, fn)
            elseif all(el -> el isa AbstractVector, fv)
                lbls = (fn == :axes && params_lbl isa AbstractVector) ? params_lbl : nothing
                _push_unique_view!(views, seen, _nested_vec_to_view(string(fn), fv; labels = lbls))
                push!(extracted, fn)
            elseif all(el -> el isa AbstractDict, fv)
                _push_unique_view!(views, seen, _vec_of_dicts_to_view(string(fn), fv))
                push!(extracted, fn)
            elseif all(el -> el isa Tuple, fv)
                _push_unique_view!(views, seen, _tuple_vec_to_view(string(fn), fv))
                push!(extracted, fn)
            end
        elseif fv isa AbstractMatrix
            if !isempty(fv)
                rl, cl = _infer_matrix_labels(obj, fn, fv)
                _push_unique_view!(views, seen, _matrix_to_typed_view(string(fn), fv; row_labels = rl, col_labels = cl))
            end
            push!(extracted, fn)
        elseif fv isa AbstractArray && ndims(fv) == 3
            if !isempty(fv) && eltype(fv) <: Real
                _push_unique_view!(views, seen, _array3d_to_view(string(fn), fv))
            end
            push!(extracted, fn)
        elseif fv isa AbstractDict
            if !isempty(fv)
                _push_unique_view!(views, seen, _nested_dict_to_view(string(fn), fv))
            end
            push!(extracted, fn)
        end
    end

    _extract_vector_groups!(views, seen, extracted, vec_fields)
    return nothing
end

function _views_for_svar_id_full(obj)::Vector{_TableView}
    views = _TableView[]
    seen = Set{String}()
    extracted = Set{Symbol}()
    skip = Set{Symbol}()

    vnames_raw = _safe_getprop(obj, :varnames, nothing)
    snames_raw = _safe_getprop(obj, :shock_names, nothing)

    impact_field = nothing
    B0 = nothing
    for cand in (:B0, :B, :Q)
        v = _safe_getprop(obj, cand, nothing)
        if v isa AbstractMatrix
            impact_field = cand
            B0 = v
            break
        end
    end
    if B0 isa AbstractMatrix && !isempty(B0)
        nr, nc = size(B0)
        rl = vnames_raw isa AbstractVector && length(vnames_raw) == nr ? String[string(x) for x in vnames_raw] : String["v$(i)" for i in 1:nr]
        cl = snames_raw isa AbstractVector && length(snames_raw) == nc ? String[string(x) for x in snames_raw] : String["s$(j)" for j in 1:nc]
        _push_unique_view!(views, seen, (
            name = "impact_matrix",
            columns = _matrix_to_long_table(B0, rl, cl; row_col = :variable, col_col = :shock, val_col = :value),
        ))
        impact_field !== nothing && (push!(extracted, impact_field); push!(skip, impact_field))
    end

    irf_arr = _safe_getprop(obj, :irf, nothing)
    if irf_arr isa AbstractArray && ndims(irf_arr) == 3 && !isempty(irf_arr)
        nh, nv, ns = size(irf_arr)
        rl = vnames_raw isa AbstractVector && length(vnames_raw) == nv ? String[string(x) for x in vnames_raw] : String["v$(i)" for i in 1:nv]
        cl = snames_raw isa AbstractVector && length(snames_raw) == ns ? String[string(x) for x in snames_raw] : String["s$(j)" for j in 1:ns]
        h_col = Int[]
        v_col = String[]
        s_col = String[]
        val_col = Float64[]
        for s in 1:ns, v in 1:nv, h in 1:nh
            push!(h_col, h - 1)
            push!(v_col, rl[v])
            push!(s_col, cl[s])
            push!(val_col, Float64(irf_arr[h, v, s]))
        end
        _push_unique_view!(views, seen, (
            name = "irf",
            columns = (horizon = h_col, variable = v_col, shock = s_col, value = val_col),
        ))
        push!(extracted, :irf)
        push!(skip, :irf)
    end

    _extract_struct_compound_fields!(
        views, seen, extracted, obj;
        skip_fields = skip,
        skip_vec_names = Set{Symbol}([:varnames, :shock_names]),
    )
    _push_unique_view!(views, seen, (name = "summary", columns = _summary_kv_table_clean(obj; omit_fields = extracted)))
    return views
end

function _views_for_generic_struct_full(obj)::Vector{_TableView}
    views = _TableView[]
    seen = Set{String}()
    extracted = Set{Symbol}()

    if hasproperty(obj, :statistic) && hasproperty(obj, :pvalue)
        stat_v = _safe_getprop(obj, :statistic, nothing)
        pval_v = _safe_getprop(obj, :pvalue, nothing)
        if stat_v isa Real && pval_v isa Real
            syms = Symbol[:test, :statistic, :pvalue]
            vals = Any[[string(nameof(typeof(obj)))], [Float64(stat_v)], [Float64(pval_v)]]
            for fn in fieldnames(typeof(obj))
                (fn in (:test, :statistic, :pvalue)) && continue
                fv = try getfield(obj, fn) catch; nothing end
                if fv isa Union{Real,Bool,AbstractString,Symbol}
                    push!(syms, fn)
                    push!(vals, [_to_scalar_cell(fv)])
                end
            end
            _push_unique_view!(views, seen, (name = "test", columns = NamedTuple{Tuple(syms)}(Tuple(vals))))
        end
    end

    _extract_struct_compound_fields!(views, seen, extracted, obj)
    _push_unique_view!(views, seen, (name = "summary", columns = _summary_kv_table_clean(obj; omit_fields = extracted)))
    return views
end
