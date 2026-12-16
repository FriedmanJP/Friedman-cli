# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _DEFAULT_MISSING_STRINGS = ("", "NA", "NaN", "null", "NULL")

function _strip_utf8_bom(s::String)::String
    if ncodeunits(s) >= 3 &&
       codeunit(s, 1) == 0xef && codeunit(s, 2) == 0xbb && codeunit(s, 3) == 0xbf
        return String(s[nextind(s, 1):end])
    end
    return s
end

function _parse_rfc4180_rows(text::String, delimiter::Char)::Vector{Vector{String}}
    rows = Vector{Vector{String}}()
    isempty(text) && return rows

    row = String[]
    field = IOBuffer()
    in_quotes = false
    at_field_start = true
    row_has_data = false

    i = firstindex(text)
    last_i = lastindex(text)

    while i <= last_i
        c = text[i]
        next_i = nextind(text, i)
        if in_quotes
            if c == '"'
                if next_i <= last_i && text[next_i] == '"'
                    write(field, '"')
                    i = nextind(text, next_i)
                    continue
                else
                    in_quotes = false
                    i = next_i
                    continue
                end
            else
                write(field, c)
                i = next_i
                continue
            end
        else
            if at_field_start && c == '"'
                in_quotes = true
                at_field_start = false
                row_has_data = true
                i = next_i
                continue
            elseif c == delimiter
                push!(row, String(take!(field)))
                at_field_start = true
                row_has_data = true
                i = next_i
                continue
            elseif c == '\r' || c == '\n'
                if c == '\r' && next_i <= last_i && text[next_i] == '\n'
                    i = nextind(text, next_i)
                else
                    i = next_i
                end
                if row_has_data || !isempty(row) || position(field) > 0
                    push!(row, String(take!(field)))
                    push!(rows, row)
                    row = String[]
                end
                at_field_start = true
                row_has_data = false
                continue
            else
                write(field, c)
                at_field_start = false
                row_has_data = true
                i = next_i
                continue
            end
        end
    end

    if in_quotes
        throw(FrdcError(
            "data/malformed-csv",
            "Unterminated quoted field in delimited input.";
            exit_code = 3,
            fix_hint = "Ensure every opening double quote has a matching closing quote.",
        ))
    end

    if row_has_data || !isempty(row) || position(field) > 0
        push!(row, String(take!(field)))
        push!(rows, row)
    end

    return rows
end

function _unique_col_symbols(raw_names::Vector{String})::Vector{Symbol}
    seen = Dict{String,Int}()
    out = Vector{Symbol}(undef, length(raw_names))
    for (j, raw) in enumerate(raw_names)
        base = strip(raw)
        isempty(base) && (base = "col_$(j)")
        cnt = get(seen, base, 0) + 1
        seen[base] = cnt
        name = cnt == 1 ? base : "$(base)_$(cnt)"
        while cnt > 1 && haskey(seen, name)
            cnt += 1
            seen[base] = cnt
            name = "$(base)_$(cnt)"
        end
        out[j] = Symbol(name)
    end
    return out
end

function _tryparse_float64(s::AbstractString)::Union{Nothing,Float64}
    st = strip(s)
    isempty(st) && return nothing
    if st == "NaN" || st == "nan" || st == "+NaN" || st == "-NaN"
        return NaN
    elseif st == "Inf" || st == "+Inf" || st == "inf" || st == "+inf"
        return Inf
    elseif st == "-Inf" || st == "-inf"
        return -Inf
    end
    return tryparse(Float64, st)
end

function _infer_column_vector(
    rows::Vector{Vector{String}},
    col_idx::Int,
    start_row::Int,
    missing_set::Set{String},
)
    nrows = length(rows) - start_row + 1
    nrows <= 0 && return Float64[]

    has_missing = false
    all_missing = true
    all_int = true
    all_float = true

    for r in start_row:length(rows)
        cell = rows[r][col_idx]
        if cell in missing_set
            has_missing = true
            continue
        end
        all_missing = false
        st = strip(cell)
        if all_int && tryparse(Int64, st) === nothing
            all_int = false
        end
        if all_float && _tryparse_float64(st) === nothing
            all_float = false
        end
    end

    if all_missing
        return Vector{Missing}(fill(missing, nrows))
    elseif all_int
        if has_missing
            v = Vector{Union{Missing,Int64}}(undef, nrows)
            for (k, r) in enumerate(start_row:length(rows))
                cell = rows[r][col_idx]
                v[k] = (cell in missing_set) ? missing : parse(Int64, strip(cell))
            end
            return v
        else
            v = Vector{Int64}(undef, nrows)
            for (k, r) in enumerate(start_row:length(rows))
                v[k] = parse(Int64, strip(rows[r][col_idx]))
            end
            return v
        end
    elseif all_float
        if has_missing
            v = Vector{Union{Missing,Float64}}(undef, nrows)
            for (k, r) in enumerate(start_row:length(rows))
                cell = rows[r][col_idx]
                v[k] = (cell in missing_set) ? missing : something(_tryparse_float64(cell))
            end
            return v
        else
            v = Vector{Float64}(undef, nrows)
            for (k, r) in enumerate(start_row:length(rows))
                v[k] = something(_tryparse_float64(rows[r][col_idx]))
            end
            return v
        end
    else
        if has_missing
            v = Vector{Union{Missing,String}}(undef, nrows)
            for (k, r) in enumerate(start_row:length(rows))
                cell = rows[r][col_idx]
                v[k] = (cell in missing_set) ? missing : cell
            end
            return v
        else
            v = Vector{String}(undef, nrows)
            for (k, r) in enumerate(start_row:length(rows))
                v[k] = rows[r][col_idx]
            end
            return v
        end
    end
end

"""
    read_csv_columns(path_or_io; delimiter=',', header=true, missing_strings=("", "NA", "NaN", "null", "NULL")) -> NamedTuple

Pure-Base RFC-4180 delimited (comma/tab) reader returning a columnar `NamedTuple` of typed vectors
(`Int64` -> `Float64` -> `String`, promoted to `Union{Missing,T}` when missing tokens
occur). Handles UTF-8 BOM, CRLF/LF newlines, quoted fields, embedded newlines, and
doubled quote escapes without external tabular dependencies.
"""
function read_csv_columns(
    path_or_io;
    delimiter::Char = ',',
    header::Bool = true,
    missing_strings = _DEFAULT_MISSING_STRINGS,
)::NamedTuple
    raw_text = if path_or_io isa IO
        read(path_or_io, String)
    elseif path_or_io isa AbstractString
        path = String(path_or_io)
        isfile(path) || throw(FrdcError(
            "data/not-found",
            "Delimited data file not found: '$(path)'.";
            exit_code = 3,
            field = "path",
            got = path,
        ))
        read(path, String)
    else
        throw(FrdcError(
            "usage/invalid-input",
            "read_csv_columns expects a file path or IO stream (got $(typeof(path_or_io))).";
            exit_code = 2,
        ))
    end

    text = _strip_utf8_bom(raw_text)
    rows = _parse_rfc4180_rows(text, delimiter)
    if isempty(rows)
        throw(FrdcError(
            "data/empty-csv",
            "Delimited data input is empty.";
            exit_code = 3,
        ))
    end

    ncols = length(rows[1])
    for (r_idx, r) in enumerate(rows)
        if length(r) != ncols
            throw(FrdcError(
                "data/malformed-csv",
                "Inconsistent column count on row $(r_idx): expected $(ncols), got $(length(r)).";
                exit_code = 3,
                expected = string(ncols),
                got = string(length(r)),
            ))
        end
    end

    col_syms = if header
        _unique_col_symbols(rows[1])
    else
        Symbol[Symbol("col_$(j)") for j in 1:ncols]
    end
    start_row = header ? 2 : 1
    missing_set = Set{String}(String[String(s) for s in missing_strings])

    vecs = Vector{Any}(undef, ncols)
    for j in 1:ncols
        vecs[j] = _infer_column_vector(rows, j, start_row, missing_set)
    end
    return NamedTuple{Tuple(col_syms)}(Tuple(vecs))
end

function _write_csv_field(io::IO, val, delimiter::Char)::Nothing
    if val === nothing || val isa Missing
        return nothing
    elseif val isa AbstractFloat
        if isnan(val)
            write(io, "NaN")
        elseif isinf(val)
            write(io, val > 0 ? "Inf" : "-Inf")
        else
            xf = Float64(val)
            xf == 0.0 && (xf = 0.0)
            print(io, xf)
        end
        return nothing
    elseif val isa Bool || val isa Integer
        print(io, val)
        return nothing
    end

    s = val isa Symbol ? String(val) : string(val)
    needs_quote = occursin(delimiter, s) || occursin('"', s) ||
                  occursin('\n', s) || occursin('\r', s)
    if needs_quote
        write(io, '"')
        for c in s
            if c == '"'
                write(io, "\"\"")
            else
                write(io, c)
            end
        end
        write(io, '"')
    else
        write(io, s)
    end
    return nothing
end

"""
    write_csv_columns(io::IO, cols::NamedTuple; delimiter=',') -> Nothing

Stream a columnar `NamedTuple` to `io` in RFC-4180 format with lossless IEEE-754
float formatting (`"NaN"`, `"Inf"`, `"-Inf"` for non-finite values, empty cells
for `missing`/`nothing`).
"""
function write_csv_columns(io::IO, cols::NamedTuple; delimiter::Char = ',')::Nothing
    cnames = keys(cols)
    isempty(cnames) && return nothing

    for (j, nm) in enumerate(cnames)
        j > 1 && write(io, delimiter)
        _write_csv_field(io, String(nm), delimiter)
    end
    write(io, '\n')

    col_vecs = values(cols)
    nrows = length(first(col_vecs))
    for i in 1:nrows
        for j in eachindex(col_vecs)
            j > 1 && write(io, delimiter)
            _write_csv_field(io, col_vecs[j][i], delimiter)
        end
        write(io, '\n')
    end
    return nothing
end

function write_csv_columns(
    path::AbstractString,
    cols::NamedTuple;
    delimiter::Char = ',',
)::Nothing
    open(String(path), "w") do io
        write_csv_columns(io, cols; delimiter = delimiter)
    end
    return nothing
end
