# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Container input coercion, 2D JSON matrix parsing, calendar panel spacing, and self-healing hints.

function _parse_json_2d_matrix(
    parsed;
    field::AbstractString = "data",
    error_code::AbstractString = "data/invalid-matrix",
    exit_code::Int = 3,
)::Matrix{Float64}
    if !(parsed isa AbstractVector) || isempty(parsed) || !(parsed[1] isa AbstractVector)
        throw(FrdcError(
            error_code,
            "Expected a non-empty rectangular 2D numeric JSON array for '$(field)'.";
            exit_code = exit_code,
            retryable = exit_code == 2,
            field = String(field),
            expected = "2D array of numbers",
        ))
    end
    nrows = length(parsed)
    ncols = length(parsed[1])
    ncols >= 1 || throw(FrdcError(
        error_code,
        "Matrix row 1 cannot be empty for '$(field)'.";
        exit_code = exit_code,
        retryable = exit_code == 2,
        field = String(field),
        expected = "non-empty rows",
    ))
    mat = Matrix{Float64}(undef, nrows, ncols)
    for i in 1:nrows
        row = parsed[i]
        if !(row isa AbstractVector) || length(row) != ncols
            throw(FrdcError(
                error_code,
                "Ragged 2D JSON matrix at row $(i) for '$(field)'.";
                exit_code = exit_code,
                retryable = exit_code == 2,
                field = String(field),
                expected = "$(ncols) columns",
            ))
        end
        for j in 1:ncols
            mat[i, j] = _coerce_json_float(row[j])
        end
    end
    return mat
end

function _json_2d_matrix_to_columns(raw::AbstractVector)::NamedTuple
    mat = _parse_json_2d_matrix(raw; field = "data", error_code = "data/invalid-matrix", exit_code = 3)
    ncols = size(mat, 2)
    syms = Symbol[Symbol("x$(j)") for j in 1:ncols]
    vecs = Any[Float64[mat[i, j] for i in 1:size(mat, 1)] for j in 1:ncols]
    return NamedTuple{Tuple(syms)}(Tuple(vecs))
end

function _example_dataset_names()::Vector{String}
    if isdefined(MEM, :_EXAMPLE_DATASETS)
        return sort!(String[string(k) for k in keys(MEM._EXAMPLE_DATASETS)])
    elseif isdefined(@__MODULE__, :_EXAMPLE_CHOICES)
        return sort!(String[string(k) for k in _EXAMPLE_CHOICES])
    end
    return String[]
end

function _match_example_dataset(raw::AbstractString)::Union{Nothing,String}
    s = strip(String(raw))
    isempty(s) && return nothing
    any(c -> c in ('/', '\\', '.', ':'), s) && return nothing
    low = lowercase(s)
    for name in _example_dataset_names()
        lowercase(name) == low && return name
    end
    return nothing
end

function _throw_input_not_found(
    raw::AbstractString,
    resolved::AbstractString;
    param_field::AbstractString = "data",
)
    matched = _match_example_dataset(raw)
    if matched !== nothing
        throw(FrdcError(
            "data/not-found",
            "Input data file not found: '$(resolved)'. Did you mean bundled dataset ':$(matched)'?";
            exit_code = 3,
            retryable = true,
            field = String(param_field),
            expected = ":$(matched) or existing file path",
            got = String(raw),
            fix_hint = "Prefix bundled dataset names with ':' (e.g. ':$(matched)').",
            suggested_patch = Dict{String,Any}[
                Dict{String,Any}("op" => "replace", "path" => "/params/$(param_field)", "value" => ":$(matched)"),
            ],
        ))
    end
    throw(FrdcError(
        "data/not-found",
        "Input data file not found: '$(resolved)'.";
        exit_code = 3,
        field = String(param_field),
        got = String(raw),
    ))
end

function _model_handle_matrix_hint(src, raw::AbstractString)::Union{Nothing,String}
    (src isa NamedTuple || src isa AbstractArray) && return nothing
    hasmethod(MEM.residuals, Tuple{typeof(src)}) || return nothing
    tname = nameof(typeof(src))
    ref = strip(String(raw))
    return "Handle '$(ref)' contains a fitted $(tname) rather than raw numeric data; extract residuals via: frdc residuals --handle $(ref) --save resid.jld2"
end

function _strict_binary_treatment(vals::AbstractVector, field::AbstractString)::Vector{Bool}
    out = Vector{Bool}(undef, length(vals))
    for (i, x) in enumerate(vals)
        if x isa Bool
            out[i] = x
        elseif x isa Real && isfinite(x) && (x == 0 || x == 1)
            out[i] = (x == 1)
        else
            throw(FrdcError(
                "data/validation",
                "Treatment vector '$(field)' must contain only finite binary values {0, 1}; got $(repr(x)) at index $(i).";
                exit_code = 3,
                retryable = false,
                field = String(field),
                expected = "finite binary values (0 or 1)",
                got = string(x),
                fix_hint = "Recode treatment observations to 0/1 and drop missing or non-finite rows before estimation.",
            ))
        end
    end
    return out
end

function _panel_weekday_ordinal(dt::Dates.Date)::Int
    z = Dates.value(dt) - 1
    return 5 * div(z, 7) + rem(z, 7)
end

function _panel_date_to_coord(dt::Dates.Date, freq::MEM.Frequency, business_daily::Bool)::Int
    if freq == MEM.Yearly
        return Dates.year(dt)
    elseif freq == MEM.Quarterly
        return Dates.year(dt) * 4 + div(Dates.month(dt) - 1, 3)
    elseif freq == MEM.SemiAnnual
        return Dates.year(dt) * 2 + div(Dates.month(dt) - 1, 6)
    elseif freq == MEM.Monthly
        return Dates.year(dt) * 12 + Dates.month(dt) - 1
    elseif freq == MEM.Weekly
        monday = dt - Dates.Day(Dates.dayofweek(dt) - 1)
        return div(Dates.value(monday) - 1, 7)
    elseif freq == MEM.Daily
        return business_daily ? _panel_weekday_ordinal(dt) : Dates.value(dt)
    end
    return Dates.value(dt)
end

function _panel_consistent_month_day(ud::Vector{Dates.Date})::Bool
    max_d = maximum(Dates.day(d) for d in ud)
    return all(d -> Dates.day(d) == max_d || (max_d >= 29 && d == Dates.lastdayofmonth(d)), ud)
end

function _panel_infer_date_freq(ud::Vector{Dates.Date})::MEM.Frequency
    length(ud) <= 1 && return MEM.Daily
    m0 = Dates.month(ud[1])
    if _panel_consistent_month_day(ud)
        all(d -> Dates.month(d) == m0, ud) && return MEM.Yearly
        all(d -> mod(Dates.month(d) - m0, 6) == 0, ud) && return MEM.SemiAnnual
        all(d -> mod(Dates.month(d) - m0, 3) == 0, ud) && return MEM.Quarterly
        return MEM.Monthly
    end
    d0 = Dates.value(ud[1])
    all(d -> (Dates.value(d) - d0) % 7 == 0, ud) && return MEM.Weekly
    return MEM.Daily
end

function _panel_parse_cal_string(s::AbstractString)::Union{Nothing,Tuple{Symbol,Int}}
    st = strip(String(s))
    isempty(st) && return nothing
    mq = match(r"^(\d{4})-?[Qq]([1-4])$", st)
    mq !== nothing && return (:quarterly, parse(Int, mq.captures[1]) * 4 + parse(Int, mq.captures[2]) - 1)
    mh = match(r"^(\d{4})-?[Hh]([1-2])$", st)
    mh !== nothing && return (:semiannual, parse(Int, mh.captures[1]) * 2 + parse(Int, mh.captures[2]) - 1)
    mm = match(r"^(\d{4})(?:-|[Mm])(0?[1-9]|1[0-2])$", st)
    mm !== nothing && return (:monthly, parse(Int, mm.captures[1]) * 12 + parse(Int, mm.captures[2]) - 1)
    occursin(r"^\d{4}$", st) && return (:yearly, parse(Int, st))
    dt = tryparse(Dates.Date, st)
    dt !== nothing && return (:iso_date, Dates.value(dt))
    return nothing
end

function _panel_dates_to_coords(dvals::Vector{Dates.Date}, freq::MEM.Frequency)::Vector{Int}
    ud = sort!(unique(dvals))
    explicit_cal = freq in (MEM.Yearly, MEM.Quarterly, MEM.SemiAnnual, MEM.Monthly, MEM.Weekly, MEM.Daily)
    eff_freq = explicit_cal ? freq : _panel_infer_date_freq(ud)
    bd = eff_freq == MEM.Daily && all(d -> Dates.dayofweek(d) <= 5, ud)
    return Int[_panel_date_to_coord(d, eff_freq, bd) for d in dvals]
end

function _panel_str_cal_coords(strs::AbstractVector{<:AbstractString}, freq::MEM.Frequency)::Union{Nothing,Vector{Int}}
    n = length(strs)
    n == 0 && return nothing
    p0 = _panel_parse_cal_string(strs[1])
    p0 === nothing && return nothing
    kind0 = p0[1]
    if kind0 === :iso_date
        dvals = Vector{Dates.Date}(undef, n)
        for i in 1:n
            dt = tryparse(Dates.Date, strip(strs[i]))
            dt === nothing && return nothing
            dvals[i] = dt
        end
        return _panel_dates_to_coords(dvals, freq)
    end
    coords = Vector{Int}(undef, n)
    coords[1] = p0[2]
    for i in 2:n
        pi = _panel_parse_cal_string(strs[i])
        (pi === nothing || pi[1] !== kind0) && return nothing
        coords[i] = pi[2]
    end
    return coords
end

function _panel_sort_perm(raw_g::AbstractVector, raw_t::AbstractVector, freq::MEM.Frequency)::Vector{Int}
    nrows = length(raw_g)
    if all(x -> x isa Real && !(x isa Bool), raw_t)
        return sortperm(1:nrows; by = i -> (string(raw_g[i]), Float64(raw_t[i])))
    elseif all(x -> x isa AbstractString, raw_t)
        coords = _panel_str_cal_coords(String[String(x) for x in raw_t], freq)
        coords !== nothing && return sortperm(1:nrows; by = i -> (string(raw_g[i]), coords[i]))
    end
    return sortperm(1:nrows; by = i -> (string(raw_g[i]), string(raw_t[i])))
end

function _panel_map_coords(uniq_vals::Vector{T}, coords::Vector{Int})::Union{Nothing,Dict{T,Int}} where {T}
    allunique(coords) || return nothing
    c0 = minimum(coords)
    return Dict{T,Int}(uniq_vals[i] => 1 + (coords[i] - c0) for i in eachindex(uniq_vals))
end

function _panel_build_time_ids(st::AbstractVector, freq::MEM.Frequency)
    if all(x -> x isa Integer && !(x isa Bool), st)
        return (Int[Int(x) for x in st], nothing)
    elseif all(x -> x isa Dates.Date, st)
        d_vals = Dates.Date[x for x in st]
        uniq_d = sort!(unique(d_vals))
        t_map = _panel_map_coords(uniq_d, _panel_dates_to_coords(uniq_d, freq))
        t_map === nothing && (t_map = Dict{Dates.Date,Int}(dv => i for (i, dv) in enumerate(uniq_d)))
        return (Int[t_map[v] for v in d_vals], d_vals)
    elseif all(x -> x isa Dates.DateTime, st)
        dt_vals = Dates.DateTime[x for x in st]
        uniq_dt = sort!(unique(dt_vals))
        explicit_cal = freq in (MEM.Yearly, MEM.Quarterly, MEM.SemiAnnual, MEM.Monthly, MEM.Weekly, MEM.Daily)
        dvals_u = Dates.Date[Dates.Date(x) for x in uniq_dt]
        t_map = (explicit_cal || allunique(dvals_u)) ? _panel_map_coords(uniq_dt, _panel_dates_to_coords(dvals_u, freq)) : nothing
        t_map === nothing && (t_map = Dict{Dates.DateTime,Int}(dv => i for (i, dv) in enumerate(uniq_dt)))
        return (Int[t_map[v] for v in dt_vals], dt_vals)
    elseif all(x -> x isa Real && !(x isa Bool), st)
        t_vals = Float64[Float64(x) for x in st]
        uniq_num = sort!(unique(t_vals))
        t_map = Dict{Float64,Int}(tv => i for (i, tv) in enumerate(uniq_num))
        return (Int[t_map[v] for v in t_vals], String[string(x) for x in st])
    end
    labels = String[string(x) for x in st]
    uniq_t = unique(labels)
    coords = _panel_str_cal_coords(uniq_t, freq)
    if coords !== nothing && allunique(coords)
        c0 = minimum(coords)
        t_map = Dict{String,Int}(uniq_t[i] => 1 + (coords[i] - c0) for i in eachindex(uniq_t))
        return (Int[t_map[lbl] for lbl in labels], labels)
    end
    sort!(uniq_t)
    t_map = Dict{String,Int}(tv => i for (i, tv) in enumerate(uniq_t))
    return (Int[t_map[lbl] for lbl in labels], labels)
end
