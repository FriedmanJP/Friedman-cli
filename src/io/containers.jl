# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _parse_frequency(freq)::MEM.Frequency
    freq isa MEM.Frequency && return freq
    s = lowercase(strip(string(freq)))
    if s == "daily" || s == "d"
        return MEM.Daily
    elseif s == "monthly" || s == "m"
        return MEM.Monthly
    elseif s == "quarterly" || s == "q"
        return MEM.Quarterly
    elseif s == "yearly" || s == "annual" || s == "y" || s == "a"
        return MEM.Yearly
    elseif s == "mixed"
        return MEM.Mixed
    elseif s == "other"
        return MEM.Other
    end
    throw(FrdcError(
        "usage/invalid-frequency",
        "Unknown data frequency '$(freq)'.";
        exit_code = 2,
        field = "frequency",
        expected = "daily, monthly, quarterly, yearly, mixed, other",
        got = string(freq),
    ))
end

function _normalize_col_list(cols)::Union{Nothing,Vector{String}}
    cols === nothing && return nothing
    if cols isa AbstractString
        parts = String[strip(p) for p in split(String(cols), ",") if !isempty(strip(p))]
        return isempty(parts) ? nothing : parts
    elseif cols isa Symbol
        return String[String(cols)]
    elseif cols isa AbstractVector || cols isa Tuple
        parts = String[string(c) for c in cols]
        return isempty(parts) ? nothing : parts
    end
    throw(FrdcError(
        "usage/invalid-param",
        "Invalid column selector type $(typeof(cols)).";
        exit_code = 2,
        field = "cols",
    ))
end

function _is_numeric_col(vec)::Bool
    T = Base.nonmissingtype(eltype(vec))
    return T <: Number && !(T <: Bool)
end

function _json_to_columns(raw)::NamedTuple
    if raw isa AbstractDict
        if haskey(raw, :tables) && raw[:tables] isa AbstractVector && !isempty(raw[:tables])
            tbl = raw[:tables][1]
            if tbl isa AbstractDict && haskey(tbl, :columns) && tbl[:columns] isa AbstractDict
                return _json_to_columns(tbl[:columns])
            end
        end
        syms = Symbol[]
        vecs = Any[]
        n_expected = -1
        for (k, v) in raw
            v isa AbstractVector || throw(FrdcError(
                "data/invalid-json-table",
                "JSON columnar table value for '$(k)' must be an array.";
                exit_code = 3,
            ))
            if n_expected == -1
                n_expected = length(v)
            elseif length(v) != n_expected
                throw(FrdcError(
                    "data/invalid-json-table",
                    "JSON column '$(k)' length ($(length(v))) does not match expected length ($(n_expected)).";
                    exit_code = 3,
                ))
            end
            push!(syms, Symbol(string(k)))
            push!(vecs, _json_vec_to_typed(v))
        end
        isempty(syms) && throw(FrdcError("data/empty-json", "JSON table has no columns."; exit_code = 3))
        return NamedTuple{Tuple(syms)}(Tuple(vecs))
    elseif raw isa AbstractVector
        isempty(raw) && throw(FrdcError("data/empty-json", "JSON row array is empty."; exit_code = 3))
        first_el = raw[1]
        if first_el isa AbstractDict
            col_names = String[string(k) for k in keys(first_el)]
            syms = Symbol[Symbol(n) for n in col_names]
            vecs = Any[]
            for n in col_names
                nk = Symbol(n)
                col_raw = Any[haskey(row, nk) ? row[nk] : get(row, n, nothing) for row in raw]
                push!(vecs, _json_vec_to_typed(col_raw))
            end
            return NamedTuple{Tuple(syms)}(Tuple(vecs))
        end
    end
    throw(FrdcError(
        "data/invalid-json-table",
        "JSON input must be a columnar object or array of row objects.";
        exit_code = 3,
    ))
end

function _json_vec_to_typed(v::AbstractVector)
    has_null = false
    all_num = true
    all_int = true
    for el in v
        if el === nothing || el isa Missing
            has_null = true
        elseif el isa Integer && !(el isa Bool)
            continue
        elseif el isa AbstractFloat
            all_int = false
        elseif el isa AbstractString && (el == "NaN" || el == "Inf" || el == "-Inf")
            all_int = false
        else
            all_int = false
            all_num = false
        end
    end
    n = length(v)
    if all_int && !has_null
        return Int64[Int64(el) for el in v]
    elseif all_int && has_null
        return Union{Missing,Int64}[(el === nothing || el isa Missing) ? missing : Int64(el) for el in v]
    elseif all_num && !has_null
        return Float64[_coerce_json_float(el) for el in v]
    elseif all_num && has_null
        return Union{Missing,Float64}[(el === nothing || el isa Missing) ? missing : _coerce_json_float(el) for el in v]
    elseif has_null
        return Union{Missing,String}[(el === nothing || el isa Missing) ? missing : string(el) for el in v]
    else
        return String[string(el) for el in v]
    end
end

function _coerce_json_float(el)::Float64
    el isa AbstractFloat && return Float64(el)
    el isa Integer && return Float64(el)
    if el isa AbstractString
        el == "NaN" && return NaN
        el == "Inf" && return Inf
        el == "-Inf" && return -Inf
    end
    return NaN
end

function _load_source_object(
    path::AbstractString,
    ctx::ExecutionContext;
    delimiter::Char = ',',
)
    raw = strip(String(path))
    if startswith(raw, ":")
        sym = Symbol(raw[nextind(raw, 1):end])
        return MEM.load_example(sym)
    elseif startswith(raw, "\$")
        return load_handle(raw; ctx = ctx)
    end

    hash_idx = findfirst('#', raw)
    base_path = hash_idx === nothing ? raw : raw[1:prevind(raw, hash_idx)]
    ext = lowercase(splitext(base_path)[2])

    if ext == ".jld2"
        return load_handle(raw; ctx = ctx)
    end

    resolved = resolve_confined_path(base_path, ctx)
    isfile(resolved) || throw(FrdcError(
        "data/not-found",
        "Input data file not found: '$(resolved)'.";
        exit_code = 3,
        field = "path",
        got = raw,
    ))

    if ext == ".tsv"
        eff_delim = delimiter == ',' ? '\t' : delimiter
        return read_csv_columns(resolved; delimiter = eff_delim)
    elseif ext == ".csv" || ext == ".txt"
        return read_csv_columns(resolved; delimiter = delimiter)
    elseif ext == ".json"
        parsed = JSON3.read(read(resolved, String))
        return _json_to_columns(parsed)
    end

    throw(FrdcError(
        "data/unsupported-format",
        "Unsupported data input extension '$(ext)' for '$(raw)'.";
        exit_code = 3,
        field = "path",
        expected = ".jld2, .csv, .tsv, .json, or :example",
        got = ext,
    ))
end

function _select_numeric_matrix(
    nt::NamedTuple,
    cols::Union{Nothing,Vector{String}},
    exclude::Set{String} = Set{String}(),
)::Tuple{Matrix{Float64},Vector{String}}
    avail_syms = collect(keys(nt))
    avail_names = String[String(s) for s in avail_syms]
    selected_syms = Symbol[]
    selected_names = String[]

    if cols !== nothing
        for cname in cols
            idx = findfirst(==(cname), avail_names)
            if idx === nothing
                throw(FrdcError(
                    "data/missing-column",
                    "Requested column '$(cname)' not found in input data.";
                    exit_code = 3,
                    field = "cols",
                    expected = join(avail_names, ", "),
                    got = cname,
                ))
            end
            sym = avail_syms[idx]
            vec = getfield(nt, sym)
            if !_is_numeric_col(vec)
                throw(FrdcError(
                    "data/non-numeric-column",
                    "Column '$(cname)' is not numeric (eltype $(eltype(vec))).";
                    exit_code = 3,
                    field = "cols",
                    got = cname,
                ))
            end
            push!(selected_syms, sym)
            push!(selected_names, cname)
        end
    else
        for (sym, cname) in zip(avail_syms, avail_names)
            cname in exclude && continue
            vec = getfield(nt, sym)
            if _is_numeric_col(vec)
                push!(selected_syms, sym)
                push!(selected_names, cname)
            end
        end
    end

    if isempty(selected_syms)
        throw(FrdcError(
            "data/no-numeric-columns",
            "No numeric variable columns found in input data.";
            exit_code = 3,
        ))
    end

    nrows = length(getfield(nt, selected_syms[1]))
    mat = Matrix{Float64}(undef, nrows, length(selected_syms))
    for (j, sym) in enumerate(selected_syms)
        vec = getfield(nt, sym)
        for i in 1:nrows
            v = vec[i]
            mat[i, j] = (v === missing || v === nothing) ? NaN : Float64(v)
        end
    end
    return (mat, selected_names)
end

function _subset_ts_cols(ts::MEM.TimeSeriesData, cols::Union{Nothing,Vector{String}})
    cols === nothing && return ts
    idxs = Int[]
    for cname in cols
        idx = findfirst(==(cname), ts.varnames)
        if idx === nothing
            throw(FrdcError(
                "data/missing-column",
                "Variable '$(cname)' not found in TimeSeriesData.";
                exit_code = 3,
                expected = join(ts.varnames, ", "),
                got = cname,
            ))
        end
        push!(idxs, idx)
    end
    dt = isempty(ts.dates) ? nothing : ts.dates
    return MEM.TimeSeriesData(
        ts.data[:, idxs];
        varnames = ts.varnames[idxs],
        frequency = ts.frequency,
        tcode = ts.tcode[idxs],
        time_index = ts.time_index,
        desc = ts.desc,
        source_refs = ts.source_refs,
        dates = dt,
    )
end

"""
    load_timeseries_input(path; ctx=current_ctx(), cols=nothing, frequency=:quarterly, date_col=nothing, delimiter=',') -> TimeSeriesData

Load a `MacroEconometricModels.TimeSeriesData` container from `.jld2`, `:example`,
`\$arena_id`, `.csv`, `.tsv`, or `.json` directly into columnar arrays.
"""
function load_timeseries_input(
    path;
    ctx::ExecutionContext = current_ctx(),
    cols = nothing,
    frequency = :quarterly,
    date_col = nothing,
    delimiter::Char = ',',
)
    col_list = _normalize_col_list(cols)
    if path isa MEM.TimeSeriesData
        return _subset_ts_cols(path, col_list)
    end

    src = _load_source_object(String(path), ctx; delimiter = delimiter)
    if src isa MEM.TimeSeriesData
        return _subset_ts_cols(src, col_list)
    elseif !(src isa NamedTuple)
        throw(FrdcError(
            "data/wrong-kind",
            "Expected TimeSeriesData or tabular input, got $(nameof(typeof(src))).";
            exit_code = 3,
            expected = "TimeSeriesData",
            got = string(nameof(typeof(src))),
        ))
    end

    avail = String[String(k) for k in keys(src)]
    exclude = Set{String}()
    dates_vec = nothing

    if date_col !== nothing
        dname = String(date_col)
        idx = findfirst(==(dname), avail)
        idx === nothing && throw(FrdcError(
            "data/missing-column",
            "Specified date column '$(dname)' not found.";
            exit_code = 3,
            field = "date_col",
            expected = join(avail, ", "),
            got = dname,
        ))
        raw_d = getfield(src, Symbol(dname))
        dates_vec = String[(v === missing || v === nothing) ? "" : string(v) for v in raw_d]
        push!(exclude, dname)
    else
        for cand in ("date", "dates", "Date", "DATE")
            idx = findfirst(==(cand), avail)
            if idx !== nothing
                raw_d = getfield(src, Symbol(cand))
                if !_is_numeric_col(raw_d)
                    dates_vec = String[(v === missing || v === nothing) ? "" : string(v) for v in raw_d]
                    push!(exclude, cand)
                    break
                end
            end
        end
    end

    mat, vnames = _select_numeric_matrix(src, col_list, exclude)
    return MEM.TimeSeriesData(
        mat;
        varnames = vnames,
        frequency = _parse_frequency(frequency),
        dates = dates_vec,
    )
end

function _detect_column_name(avail::Vector{String}, explicit, candidates::Tuple, role::String)::String
    if explicit !== nothing
        name = String(explicit)
        name in avail || throw(FrdcError(
            "data/missing-column",
            "Specified $(role) column '$(name)' not found.";
            exit_code = 3,
            field = role,
            expected = join(avail, ", "),
            got = name,
        ))
        return name
    end
    low_map = Dict{String,String}(lowercase(a) => a for a in avail)
    for c in candidates
        haskey(low_map, c) && return low_map[c]
    end
    throw(FrdcError(
        "data/missing-column",
        "Could not infer $(role) column from $(join(avail, ", ")); pass $(role) explicitly.";
        exit_code = 3,
        field = role,
        expected = join(collect(candidates), ", "),
    ))
end

"""
    load_panel_input(path; ctx=current_ctx(), id_col=nothing, time_col=nothing, cols=nothing, delimiter=',', frequency=:other, cohort_col=nothing) -> PanelData

Load a `MacroEconometricModels.PanelData` container from `.jld2`, `:example`,
`\$arena_id`, `.csv`, `.tsv`, or `.json` directly into `PanelData{Float64}`.
"""
function load_panel_input(
    path;
    ctx::ExecutionContext = current_ctx(),
    id_col = nothing,
    time_col = nothing,
    cols = nothing,
    delimiter::Char = ',',
    frequency = :other,
    cohort_col = nothing,
)
    col_list = _normalize_col_list(cols)
    if path isa MEM.PanelData
        return path
    end

    src = _load_source_object(String(path), ctx; delimiter = delimiter)
    if src isa MEM.PanelData
        return src
    elseif !(src isa NamedTuple)
        throw(FrdcError(
            "data/wrong-kind",
            "Expected PanelData or tabular input, got $(nameof(typeof(src))).";
            exit_code = 3,
            expected = "PanelData",
            got = string(nameof(typeof(src))),
        ))
    end

    avail = String[String(k) for k in keys(src)]
    gname = _detect_column_name(avail, id_col, ("id", "group", "group_id", "entity", "unit", "firm", "country", "state"), "id_col")
    tname = _detect_column_name(avail, time_col, ("time", "time_id", "t", "year", "period", "date"), "time_col")

    raw_g = getfield(src, Symbol(gname))
    raw_t = getfield(src, Symbol(tname))
    any(v -> v === missing || v === nothing, raw_g) && throw(FrdcError(
        "data/validation",
        "Panel group identifier column '$(gname)' contains missing values.";
        exit_code = 3,
        field = gname,
    ))
    any(v -> v === missing || v === nothing, raw_t) && throw(FrdcError(
        "data/validation",
        "Panel time identifier column '$(tname)' contains missing values.";
        exit_code = 3,
        field = tname,
    ))

    exclude = Set{String}([gname, tname])
    cname = nothing
    if cohort_col !== nothing
        cname = _detect_column_name(avail, cohort_col, ("cohort", "cohort_id"), "cohort_col")
        push!(exclude, cname)
    end

    mat_unsorted, vnames = _select_numeric_matrix(src, col_list, exclude)
    nrows = size(mat_unsorted, 1)
    nvars = size(mat_unsorted, 2)

    perm = sortperm(1:nrows; by = i -> (string(raw_g[i]), raw_t[i] isa Integer ? Int(raw_t[i]) : string(raw_t[i])))
    mat = mat_unsorted[perm, :]
    sg = raw_g[perm]
    st = raw_t[perm]

    uniq_g = unique(sg)
    g_map = Dict(g => idx for (idx, g) in enumerate(uniq_g))
    group_id = Int[g_map[g] for g in sg]
    group_names = String[string(g) for g in uniq_g]
    n_groups = length(uniq_g)

    times_are_int = all(x -> x isa Integer && !(x isa Bool), st)
    local time_id::Vector{Int}
    local time_labels::Union{Nothing,Vector{String}}
    if times_are_int
        time_id = Int[Int(x) for x in st]
        time_labels = nothing
    else
        uniq_t = sort!(unique(String[string(x) for x in st]))
        t_map = Dict(tv => idx for (idx, tv) in enumerate(uniq_t))
        time_labels = String[string(x) for x in st]
        time_id = Int[t_map[lbl] for lbl in time_labels]
    end

    seen_pairs = Set{Tuple{Int,Int}}()
    for i in 1:nrows
        pr = (group_id[i], time_id[i])
        if pr in seen_pairs
            throw(FrdcError(
                "data/duplicate-panel-key",
                "Duplicate (group, time) pair: ($(group_names[group_id[i]]), $(time_id[i])).";
                exit_code = 3,
            ))
        end
        push!(seen_pairs, pr)
    end

    obs_per_g = Int[count(==(g), group_id) for g in 1:n_groups]
    balanced = isempty(obs_per_g) ? true : all(==(obs_per_g[1]), obs_per_g)

    cohort_id = if cname !== nothing
        raw_c = getfield(src, Symbol(cname))[perm]
        Int[(v === missing || v === nothing) ? 0 : Int(v) for v in raw_c]
    else
        nothing
    end

    return MEM.PanelData{Float64}(
        mat,
        vnames,
        _parse_frequency(frequency),
        ones(Int, nvars),
        group_id,
        time_id,
        cohort_id,
        group_names,
        n_groups,
        nvars,
        nrows,
        balanced,
        "",
        Dict{String,String}(),
        Symbol[],
        time_labels,
    )
end

"""
    load_crosssection_input(path; ctx=current_ctx(), cols=nothing, delimiter=',') -> CrossSectionData

Load a `MacroEconometricModels.CrossSectionData` container from `.jld2`, `:example`,
`\$arena_id`, `.csv`, `.tsv`, or `.json`.
"""
function load_crosssection_input(
    path;
    ctx::ExecutionContext = current_ctx(),
    cols = nothing,
    delimiter::Char = ',',
)
    col_list = _normalize_col_list(cols)
    if path isa MEM.CrossSectionData
        return path
    end

    src = _load_source_object(String(path), ctx; delimiter = delimiter)
    if src isa MEM.CrossSectionData
        if col_list === nothing
            return src
        end
        idxs = Int[]
        for cname in col_list
            idx = findfirst(==(cname), src.varnames)
            idx === nothing && throw(FrdcError(
                "data/missing-column",
                "Variable '$(cname)' not found in CrossSectionData.";
                exit_code = 3,
                expected = join(src.varnames, ", "),
                got = cname,
            ))
            push!(idxs, idx)
        end
        return MEM.CrossSectionData(src.data[:, idxs]; varnames = src.varnames[idxs], obs_id = src.obs_id, desc = src.desc)
    elseif !(src isa NamedTuple)
        throw(FrdcError(
            "data/wrong-kind",
            "Expected CrossSectionData or tabular input, got $(nameof(typeof(src))).";
            exit_code = 3,
        ))
    end

    mat, vnames = _select_numeric_matrix(src, col_list)
    return MEM.CrossSectionData(mat; varnames = vnames)
end

"""
    load_matrix_input(path_or_spec; ctx=current_ctx(), cols=nothing, delimiter=',') -> Tuple{Matrix{Float64}, Vector{String}}

Load a numeric `Matrix{Float64}` and its column names from an in-memory array/container,
inline JSON 2D array string, `.jld2` handle, `:example`, `\$arena_id`, or `.csv`/`.tsv`/`.json` file.
"""
function load_matrix_input(
    path_or_spec;
    ctx::ExecutionContext = current_ctx(),
    cols = nothing,
    delimiter::Char = ',',
)::Tuple{Matrix{Float64},Vector{String}}
    col_list = _normalize_col_list(cols)

    if path_or_spec isa AbstractMatrix
        mat = Matrix{Float64}(path_or_spec)
        names = String["x$(j)" for j in 1:size(mat, 2)]
        return (mat, names)
    elseif path_or_spec isa MEM.TimeSeriesData || path_or_spec isa MEM.PanelData || path_or_spec isa MEM.CrossSectionData
        return _extract_container_matrix(path_or_spec, col_list)
    elseif path_or_spec isa AbstractString
        trimmed = strip(String(path_or_spec))
        if startswith(trimmed, "[")
            parsed = JSON3.read(trimmed)
            if parsed isa AbstractVector && !isempty(parsed) && parsed[1] isa AbstractVector
                nrows = length(parsed)
                ncols = length(parsed[1])
                mat = Matrix{Float64}(undef, nrows, ncols)
                for i in 1:nrows
                    length(parsed[i]) == ncols || throw(FrdcError(
                        "data/invalid-matrix",
                        "Ragged inline JSON matrix at row $(i).";
                        exit_code = 3,
                    ))
                    for j in 1:ncols
                        mat[i, j] = _coerce_json_float(parsed[i][j])
                    end
                end
                return (mat, String["x$(j)" for j in 1:ncols])
            end
        end
        src = _load_source_object(trimmed, ctx; delimiter = delimiter)
        if src isa MEM.TimeSeriesData || src isa MEM.PanelData || src isa MEM.CrossSectionData
            return _extract_container_matrix(src, col_list)
        elseif src isa NamedTuple
            return _select_numeric_matrix(src, col_list)
        end
        throw(FrdcError(
            "data/wrong-kind",
            "Cannot extract numeric matrix from $(nameof(typeof(src))).";
            exit_code = 3,
        ))
    end

    throw(FrdcError(
        "usage/invalid-input",
        "Unsupported matrix input type $(typeof(path_or_spec)).";
        exit_code = 2,
    ))
end

function _extract_container_matrix(d, col_list::Union{Nothing,Vector{String}})::Tuple{Matrix{Float64},Vector{String}}
    if col_list === nothing
        return (Matrix{Float64}(d.data), String[String(v) for v in d.varnames])
    end
    idxs = Int[]
    for cname in col_list
        idx = findfirst(==(cname), d.varnames)
        idx === nothing && throw(FrdcError(
            "data/missing-column",
            "Variable '$(cname)' not found in container.";
            exit_code = 3,
            expected = join(d.varnames, ", "),
            got = cname,
        ))
        push!(idxs, idx)
    end
    return (Matrix{Float64}(d.data[:, idxs]), String[d.varnames[i] for i in idxs])
end

"""
    load_vector_input(path_or_spec; ctx=current_ctx(), col=nothing, delimiter=',') -> Tuple{Vector{Float64}, String}

Load a numeric `Vector{Float64}` and its variable name from an in-memory vector/container,
inline JSON array string, `.jld2` handle, `:example`, `\$arena_id`, or `.csv`/`.tsv`/`.json` file.
"""
function load_vector_input(
    path_or_spec;
    ctx::ExecutionContext = current_ctx(),
    col = nothing,
    delimiter::Char = ',',
)::Tuple{Vector{Float64},String}
    if path_or_spec isa AbstractVector && !(path_or_spec isa AbstractString)
        return (Float64[Float64(x) for x in path_or_spec], col === nothing ? "x1" : string(col))
    elseif path_or_spec isa AbstractString
        trimmed = strip(String(path_or_spec))
        if startswith(trimmed, "[")
            parsed = JSON3.read(trimmed)
            if parsed isa AbstractVector && (isempty(parsed) || !(parsed[1] isa AbstractVector))
                return (Float64[_coerce_json_float(x) for x in parsed], col === nothing ? "x1" : string(col))
            end
        end
    end

    if col isa Integer
        mat, names = load_matrix_input(path_or_spec; ctx = ctx, delimiter = delimiter)
        cidx = Int(col)
        (1 <= cidx <= size(mat, 2)) || throw(FrdcError(
            "data/missing-column",
            "Column index $(cidx) out of bounds for $(size(mat, 2)) columns.";
            exit_code = 3,
        ))
        return (vec(mat[:, cidx]), names[cidx])
    elseif col !== nothing
        cname = string(col)
        mat, names = load_matrix_input(path_or_spec; ctx = ctx, cols = [cname], delimiter = delimiter)
        return (vec(mat[:, 1]), names[1])
    else
        mat, names = load_matrix_input(path_or_spec; ctx = ctx, delimiter = delimiter)
        return (vec(mat[:, 1]), names[1])
    end
end
