# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
    TablePayload

Columnar table payload embedded inside an Envelope v2 response.
"""
struct TablePayload
    name::String
    schema::Vector{Dict{String,String}}
    nrows_total::Int
    nrows_returned::Int
    truncated::Bool
    columns::NamedTuple
    conf_level::Union{Nothing,Float64}
    band_type::Union{Nothing,String}
    crit_value::Union{Nothing,Float64}
end

function _opt_finite_float(x)::Union{Nothing,Float64}
    (x isa Real && !(x isa Bool)) || return nothing
    xf = Float64(x)
    return isfinite(xf) ? xf : nothing
end

function _opt_conf_level(x)::Union{Nothing,Float64}
    xf = _opt_finite_float(x)
    return (xf !== nothing && 0.0 < xf < 1.0) ? xf : nothing
end

function _opt_nonempty_str(x)::Union{Nothing,String}
    x === nothing && return nothing
    s = String(x isa Symbol ? String(x) : string(x))
    return isempty(s) ? nothing : s
end

function TablePayload(
    name::String,
    schema::Vector{Dict{String,String}},
    nrows_total::Int,
    nrows_returned::Int,
    truncated::Bool,
    columns::NamedTuple;
    conf_level = nothing,
    band_type = nothing,
    crit_value = nothing,
)
    return TablePayload(
        name,
        schema,
        nrows_total,
        nrows_returned,
        truncated,
        columns,
        _opt_conf_level(conf_level),
        _opt_nonempty_str(band_type),
        _opt_finite_float(crit_value),
    )
end

"""
    ArtifactPayload

Self-describing persisted file artifact (`.jld2`, `.svg`, `.png`, `.pdf`, `.html`, etc.)
recorded inside an Envelope v2 response.
"""
struct ArtifactPayload
    kind::String
    format::String
    path::String
    key::Union{Nothing,String}
    mime_type::String
    bytes::Int
    sha256::String
    meta::Dict{String,Any}
end

"""
    Envelope

Normative Envelope v2 output carrier for both single-operation (`mode="single"`)
and DAG (`mode="dag"`) invocations.
"""
struct Envelope
    schema_version::Int
    mode::String
    status::String
    op::String
    meta::Dict{String,Any}
    tables::Vector{TablePayload}
    reports::Dict{String,String}
    artifacts::Vector{ArtifactPayload}
    nodes::Union{Nothing,Dict{String,Any}}
    warnings::Vector{String}
    error::Union{Nothing,FrdcError}
end

function _schema_type_name(vec::AbstractVector)::String
    T = Base.nonmissingtype(eltype(vec))
    T <: Bool && return "bool"
    T <: Integer && return "int64"
    T <: AbstractFloat && return "float64"
    T <: AbstractString && return "string"
    T <: Dates.AbstractTime && return "date"
    return "any"
end

function _infer_table_schema(cols::NamedTuple)::Vector{Dict{String,String}}
    out = Vector{Dict{String,String}}()
    for (k, v) in pairs(cols)
        push!(out, Dict{String,String}(
            "name" => String(k),
            "type" => _schema_type_name(v),
        ))
    end
    return out
end

function _throw_invalid_horizon_filter(tok)
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid horizon filter '$(tok)': expected integer or lo:hi range.";
        exit_code = 2,
        retryable = true,
        field = "horizons",
        expected = "integer or lo:hi[:step] range",
        got = string(tok),
    ))
end

function _parse_horizon_token!(out::Set{Int}, raw_part::AbstractString)::Nothing
    tok = strip(String(raw_part))
    isempty(tok) && return nothing
    if occursin(":", tok)
        segs = split(tok, ":")
        if length(segs) == 2
            a = tryparse(Int, strip(segs[1]))
            b = tryparse(Int, strip(segs[2]))
            (a === nothing || b === nothing) && _throw_invalid_horizon_filter(raw_part)
            for h in a:b
                push!(out, h)
            end
        elseif length(segs) == 3
            a = tryparse(Int, strip(segs[1]))
            step = tryparse(Int, strip(segs[2]))
            b = tryparse(Int, strip(segs[3]))
            (a === nothing || step === nothing || step == 0 || b === nothing) &&
                _throw_invalid_horizon_filter(raw_part)
            for h in a:step:b
                push!(out, h)
            end
        else
            _throw_invalid_horizon_filter(raw_part)
        end
    else
        p = tryparse(Int, tok)
        p === nothing && _throw_invalid_horizon_filter(raw_part)
        push!(out, p)
    end
    return nothing
end

function _parse_horizon_filter(horizons)::Union{Nothing,Set{Int}}
    horizons === nothing && return nothing
    horizons isa Bool && _throw_invalid_horizon_filter(horizons)
    out = Set{Int}()
    if horizons isa Integer
        push!(out, Int(horizons))
        return out
    elseif horizons isa AbstractRange || horizons isa AbstractVector || horizons isa Tuple
        for h in horizons
            if h isa Bool
                _throw_invalid_horizon_filter(h)
            elseif h isa Integer
                push!(out, Int(h))
            elseif h isa AbstractString
                for part in split(String(h), ",")
                    _parse_horizon_token!(out, part)
                end
            else
                _throw_invalid_horizon_filter(h)
            end
        end
        return out
    elseif horizons isa AbstractString
        isempty(strip(String(horizons))) && return nothing
        for part in split(String(horizons), ",")
            _parse_horizon_token!(out, part)
        end
        return out
    end
    _throw_invalid_horizon_filter(horizons)
end

function _parse_string_filter(raw)::Union{Nothing,Set{String}}
    raw === nothing && return nothing
    if raw isa AbstractString
        parts = String[strip(p) for p in split(String(raw), ",") if !isempty(strip(p))]
        return isempty(parts) ? nothing : Set{String}(parts)
    elseif raw isa Symbol
        return Set{String}([String(raw)])
    elseif raw isa AbstractVector || raw isa Tuple
        parts = String[strip(string(x)) for x in raw if !isempty(strip(string(x)))]
        return isempty(parts) ? nothing : Set{String}(parts)
    end
    return nothing
end

function _parse_select_list(select)::Union{Nothing,Vector{String}}
    select === nothing && return nothing
    if select isa AbstractString
        parts = String[strip(p) for p in split(String(select), ",") if !isempty(strip(p))]
        return isempty(parts) ? nothing : parts
    elseif select isa Symbol
        return String[String(select)]
    elseif select isa AbstractVector || select isa Tuple
        parts = String[strip(string(x)) for x in select if !isempty(strip(string(x)))]
        return isempty(parts) ? nothing : parts
    end
    return nothing
end

"""
    slice_columns(cols::NamedTuple; select=nothing, horizons=nothing, shocks=nothing, vars=nothing, max_rows=nothing, detail=:full) -> Tuple{NamedTuple, Int, Bool}

Apply dimension filters (`horizons`, `shocks`, `vars`), detail compaction (`:summary`),
row caps (`max_rows`), and column projections (`select`) directly on a columnar
`NamedTuple`. Returns `(sliced_cols, nrows_total, truncated)`.
"""
function slice_columns(
    cols::NamedTuple;
    select = nothing,
    horizons = nothing,
    shocks = nothing,
    vars = nothing,
    max_rows = nothing,
    detail::Symbol = :full,
)::Tuple{NamedTuple,Int,Bool}
    cnames = collect(keys(cols))
    isempty(cnames) && return ((;), 0, false)

    nrows_total = length(getfield(cols, cnames[1]))
    idxs = collect(1:nrows_total)

    h_set = _parse_horizon_filter(horizons)
    if h_set !== nothing && (:horizon in cnames)
        hcol = cols.horizon
        idxs = Int[i for i in idxs if (hcol[i] isa Integer && Int(hcol[i]) in h_set)]
    end

    s_set = _parse_string_filter(shocks)
    if s_set !== nothing
        scol_sym = (:shock in cnames) ? :shock : ((:shock_name in cnames) ? :shock_name : nothing)
        if scol_sym !== nothing
            scol = getfield(cols, scol_sym)
            idxs = Int[i for i in idxs if string(scol[i]) in s_set]
        end
    end

    v_set = _parse_string_filter(vars)
    if v_set !== nothing
        vcol_sym = (:variable in cnames) ? :variable :
                   ((:var in cnames) ? :var :
                   ((:response in cnames) ? :response : nothing))
        if vcol_sym !== nothing
            vcol = getfield(cols, vcol_sym)
            idxs = Int[i for i in idxs if string(vcol[i]) in v_set]
        end
    end

    truncated = false
    if detail == :summary && max_rows === nothing && length(idxs) > 10
        head_idx = idxs[1:5]
        tail_idx = idxs[(end - 4):end]
        idxs = vcat(head_idx, tail_idx)
        truncated = true
    end

    if max_rows !== nothing
        cap = Int(max_rows)
        if cap >= 0 && length(idxs) > cap
            idxs = idxs[1:cap]
            truncated = true
        end
    end

    sel_list = _parse_select_list(select)
    chosen_syms = if sel_list !== nothing
        avail_strs = String[String(s) for s in cnames]
        matched = Symbol[]
        for req in sel_list
            pos = findfirst(==(req), avail_strs)
            if pos === nothing
                throw(FrdcError(
                    "usage/unknown-column",
                    "Requested column '$(req)' not found in table.";
                    exit_code = 2,
                    retryable = true,
                    field = "select",
                    expected = join(avail_strs, ", "),
                    got = req,
                ))
            end
            push!(matched, cnames[pos])
        end
        matched
    else
        cnames
    end

    sliced_vecs = Tuple(getfield(cols, s)[idxs] for s in chosen_syms)
    return (NamedTuple{Tuple(chosen_syms)}(sliced_vecs), nrows_total, truncated)
end

function _build_envelope_meta(
    ctx::ExecutionContext;
    repro_manifest::Union{Nothing,Dict{String,Any}} = nothing,
)::Dict{String,Any}
    seed_val = ctx.seed <= UInt64(typemax(Int64)) ? Int64(ctx.seed) : ctx.seed
    meta = Dict{String,Any}(
        "cli_version" => FRDC_VERSION,
        "mems_version" => MEMS_VERSION,
        "julia_version" => string(VERSION),
        "request_id" => ctx.request_id,
        "elapsed_ms" => elapsed_ms(ctx),
        "seed" => seed_val,
        "table_layout" => string(ctx.table_layout),
        "detail" => string(ctx.detail),
        "wire_precision" => ctx.wire_precision === nothing ? "exact" : ctx.wire_precision,
    )
    if repro_manifest !== nothing && !isempty(repro_manifest)
        meta["repro_manifest"] = repro_manifest
    end
    return meta
end

"""
    ok_envelope(op::String, obj, ctx::ExecutionContext; ...) -> Envelope

Build a normative Envelope v2 (`status="ok"`, `mode="single"`) from a result object,
applying tabular extraction, slicing, and reproducibility manifest attachment.
"""
function ok_envelope(
    op::String,
    obj,
    ctx::ExecutionContext;
    reports::AbstractDict{<:AbstractString,<:AbstractString} = Dict{String,String}(),
    artifacts::AbstractVector{ArtifactPayload} = ArtifactPayload[],
    warnings::AbstractVector{<:AbstractString} = String[],
    view = nothing,
    select = nothing,
    horizons = nothing,
    shocks = nothing,
    vars = nothing,
    max_rows = nothing,
    repro_manifest = nothing,
    conf_level::Union{Nothing,Real} = nothing,
)::Envelope
    views = extract_tables(obj; view = view, conf_level = conf_level)
    tables = TablePayload[]
    for v in views
        sliced, n_tot, trunc = slice_columns(
            v.columns;
            select = select,
            horizons = horizons,
            shocks = shocks,
            vars = vars,
            max_rows = max_rows,
            detail = ctx.detail,
        )
        n_ret = isempty(sliced) ? 0 : length(first(values(sliced)))
        push!(tables, TablePayload(
            v.name,
            _infer_table_schema(sliced),
            n_tot,
            n_ret,
            trunc,
            sliced;
            conf_level = get(v, :conf_level, nothing),
            band_type = get(v, :band_type, nothing),
            crit_value = get(v, :crit_value, nothing),
        ))
    end

    eff_manifest = if repro_manifest isa AbstractDict
        Dict{String,Any}(string(k) => v for (k, v) in repro_manifest)
    elseif repro_manifest !== nothing
        manifest_to_dict(repro_manifest)
    elseif obj !== nothing && hasmethod(MEM.has_manifest, Tuple{typeof(obj)})
        try
            MEM.has_manifest(obj) ? manifest_to_dict(MEM.manifest(obj)) : nothing
        catch
            nothing
        end
    else
        nothing
    end

    meta = _build_envelope_meta(ctx; repro_manifest = eff_manifest)
    test_md = extract_test_metadata(obj)
    if test_md !== nothing
        meta["test_metadata"] = test_md
    end
    rep_dict = Dict{String,String}(String(k) => String(v) for (k, v) in reports)
    art_vec = ArtifactPayload[a for a in artifacts]
    warn_vec = String[String(w) for w in warnings]

    return Envelope(
        2,
        "single",
        "ok",
        op,
        meta,
        tables,
        rep_dict,
        art_vec,
        nothing,
        warn_vec,
        nothing,
    )
end

"""
    error_envelope(op::String, err::FrdcError, ctx::ExecutionContext; mode="single", warnings=String[]) -> Envelope

Build a normative Envelope v2 (`status="error"`) carrying structured self-healing error metadata.
"""
function error_envelope(
    op::String,
    err::FrdcError,
    ctx::ExecutionContext;
    mode::String = "single",
    warnings::AbstractVector{<:AbstractString} = String[],
)::Envelope
    meta = _build_envelope_meta(ctx)
    nodes_val = mode == "dag" ? Dict{String,Any}() : nothing
    return Envelope(
        2,
        mode,
        "error",
        op,
        meta,
        TablePayload[],
        Dict{String,String}(),
        ArtifactPayload[],
        nodes_val,
        String[String(w) for w in warnings],
        err,
    )
end

function _write_json_string(io::IO, s::AbstractString)::Nothing
    write(io, '"')
    for c in String(s)
        if c == '"'
            write(io, "\\\"")
        elseif c == '\\'
            write(io, "\\\\")
        elseif c == '\b'
            write(io, "\\b")
        elseif c == '\f'
            write(io, "\\f")
        elseif c == '\n'
            write(io, "\\n")
        elseif c == '\r'
            write(io, "\\r")
        elseif c == '\t'
            write(io, "\\t")
        elseif UInt32(c) < 0x20
            Printf.@printf(io, "\\u%04x", UInt32(c))
        else
            write(io, c)
        end
    end
    write(io, '"')
    return nothing
end

function _format_rounded_json_float(xf::Float64, precision::Int)::String
    s = Printf.format(Printf.Format("%.$(precision)f"), xf)
    if precision > 0 && occursin('.', s)
        s = rstrip(s, '0')
        if endswith(s, '.')
            s = s[1:prevind(s, lastindex(s))]
        end
    end
    if s == "-0"
        return "0"
    end
    return s
end

function _nonfinite_label(x)::Union{Nothing,String}
    x isa AbstractFloat || return nothing
    isnan(x) && return "NaN"
    isinf(x) && return x > 0 ? "Inf" : "-Inf"
    return nothing
end

function _collect_table_nonfinite(cols::NamedTuple, nrows::Int)::Dict{String,Dict{String,String}}
    out = Dict{String,Dict{String,String}}()
    nrows <= 0 && return out
    for c in keys(cols)
        col = getfield(cols, c)
        col_map = Dict{String,String}()
        for r in 1:nrows
            lbl = _nonfinite_label(col[r])
            if lbl !== nothing
                col_map[string(r - 1)] = lbl
            end
        end
        if !isempty(col_map)
            out[String(c)] = col_map
        end
    end
    return out
end

"""
    write_json_value(io::IO, val; precision::Union{Nothing,Int}=nothing, nonfinite::Symbol=:null) -> Nothing

RFC-8259 compliant streaming JSON writer emitting `null` for non-finite `AbstractFloat`
values by default (`nonfinite = :null`; pass `nonfinite = :string` to opt into legacy
`"NaN"`/`"Inf"`/`"-Inf"` tokens), `null` for `missing`/`nothing`, and optional decimal
precision formatting when `precision` is specified.
"""
function write_json_value(
    io::IO,
    val;
    precision::Union{Nothing,Int} = nothing,
    nonfinite::Symbol = :null,
)::Nothing
    if val === nothing || val isa Missing
        write(io, "null")
    elseif val isa Bool
        write(io, val ? "true" : "false")
    elseif val isa Integer
        print(io, val)
    elseif val isa AbstractFloat
        if !isfinite(val)
            if nonfinite === :string
                write(io, isnan(val) ? "\"NaN\"" : (val > 0 ? "\"Inf\"" : "\"-Inf\""))
            else
                write(io, "null")
            end
        else
            xf = Float64(val)
            xf == 0.0 && (xf = 0.0)
            if precision !== nothing && 0 <= precision <= 16 && abs(xf) < 1.0e15
                write(io, _format_rounded_json_float(xf, precision))
            else
                print(io, xf)
            end
        end
    elseif val isa AbstractString
        _write_json_string(io, val)
    elseif val isa Symbol
        _write_json_string(io, String(val))
    elseif val isa Dates.AbstractTime || val isa VersionNumber
        _write_json_string(io, string(val))
    elseif val isa FrdcError
        write_json_value(io, error_to_dict(val); precision = precision, nonfinite = nonfinite)
    elseif val isa ArtifactPayload
        write(io, "{\"kind\":")
        _write_json_string(io, val.kind)
        write(io, ",\"format\":")
        _write_json_string(io, val.format)
        write(io, ",\"path\":")
        _write_json_string(io, val.path)
        write(io, ",\"key\":")
        write_json_value(io, val.key; precision = precision, nonfinite = nonfinite)
        write(io, ",\"mime_type\":")
        _write_json_string(io, val.mime_type)
        write(io, ",\"bytes\":")
        print(io, val.bytes)
        write(io, ",\"sha256\":")
        _write_json_string(io, val.sha256)
        write(io, ",\"meta\":")
        write_json_value(io, val.meta; precision = precision, nonfinite = nonfinite)
        write(io, '}')
    elseif val isa TablePayload
        write_table_json(io, val; layout = :columnar, precision = precision, nonfinite = nonfinite)
    elseif val isa Envelope
        write_envelope_json(io, val; layout = :columnar, precision = precision, nonfinite = nonfinite)
    elseif val isa AbstractVector || val isa Tuple
        write(io, '[')
        first_el = true
        for el in val
            first_el || write(io, ',')
            first_el = false
            write_json_value(io, el; precision = precision, nonfinite = nonfinite)
        end
        write(io, ']')
    elseif val isa AbstractDict
        write(io, '{')
        ks = sort!(collect(keys(val)); by = string)
        for (i, k) in enumerate(ks)
            i > 1 && write(io, ',')
            _write_json_string(io, string(k))
            write(io, ':')
            write_json_value(io, val[k]; precision = precision, nonfinite = nonfinite)
        end
        write(io, '}')
    elseif val isa NamedTuple
        write(io, '{')
        for (i, k) in enumerate(keys(val))
            i > 1 && write(io, ',')
            _write_json_string(io, String(k))
            write(io, ':')
            write_json_value(io, getfield(val, k); precision = precision, nonfinite = nonfinite)
        end
        write(io, '}')
    else
        _write_json_string(io, string(val))
    end
    return nothing
end

function write_table_json(
    io::IO,
    tp::TablePayload;
    layout::Symbol = :columnar,
    precision::Union{Nothing,Int} = nothing,
    nonfinite::Symbol = :null,
)::Nothing
    eff_layout = layout == :rows ? :rows : :columnar
    write(io, "{\"name\":")
    _write_json_string(io, tp.name)
    write(io, ",\"layout\":")
    _write_json_string(io, String(eff_layout))
    write(io, ",\"schema\":")
    write_json_value(io, tp.schema; precision = precision, nonfinite = nonfinite)
    write(io, ",\"nrows_total\":")
    print(io, tp.nrows_total)
    write(io, ",\"nrows_returned\":")
    print(io, tp.nrows_returned)
    write(io, ",\"truncated\":")
    write(io, tp.truncated ? "true" : "false")
    if tp.conf_level !== nothing && isfinite(tp.conf_level) && 0.0 < tp.conf_level < 1.0
        write(io, ",\"conf_level\":")
        write_json_value(io, tp.conf_level; precision = nothing, nonfinite = nonfinite)
    end
    if tp.band_type !== nothing
        write(io, ",\"band_type\":")
        _write_json_string(io, tp.band_type)
    end
    if tp.crit_value !== nothing && isfinite(tp.crit_value)
        write(io, ",\"crit_value\":")
        write_json_value(io, tp.crit_value; precision = nothing, nonfinite = nonfinite)
    end
    if eff_layout == :rows
        write(io, ",\"rows\":[")
        cnames = keys(tp.columns)
        for r in 1:tp.nrows_returned
            r > 1 && write(io, ',')
            write(io, '[')
            for (j, c) in enumerate(cnames)
                j > 1 && write(io, ',')
                write_json_value(io, getfield(tp.columns, c)[r]; precision = precision, nonfinite = nonfinite)
            end
            write(io, ']')
        end
        write(io, ']')
    else
        write(io, ",\"columns\":")
        write_json_value(io, tp.columns; precision = precision, nonfinite = nonfinite)
    end
    if nonfinite === :null
        nf = _collect_table_nonfinite(tp.columns, tp.nrows_returned)
        if !isempty(nf)
            write(io, ",\"nonfinite\":")
            write_json_value(io, nf; precision = precision, nonfinite = nonfinite)
        end
    end
    write(io, '}')
    return nothing
end

function write_envelope_json(
    io::IO,
    env::Envelope;
    layout::Symbol = :columnar,
    precision::Union{Nothing,Int} = nothing,
    nonfinite::Symbol = :null,
)::Nothing
    write(io, "{\"schema_version\":")
    print(io, env.schema_version)
    write(io, ",\"mode\":")
    _write_json_string(io, env.mode)
    write(io, ",\"status\":")
    _write_json_string(io, env.status)
    write(io, ",\"op\":")
    _write_json_string(io, env.op)
    write(io, ",\"meta\":")
    write_json_value(io, env.meta; precision = precision, nonfinite = nonfinite)
    write(io, ",\"tables\":[")
    for (i, tp) in enumerate(env.tables)
        i > 1 && write(io, ',')
        write_table_json(io, tp; layout = layout, precision = precision, nonfinite = nonfinite)
    end
    write(io, "],\"reports\":")
    write_json_value(io, env.reports; precision = precision, nonfinite = nonfinite)
    write(io, ",\"artifacts\":")
    write_json_value(io, env.artifacts; precision = precision, nonfinite = nonfinite)
    write(io, ",\"nodes\":")
    write_json_value(io, env.nodes; precision = precision, nonfinite = nonfinite)
    write(io, ",\"warnings\":")
    write_json_value(io, env.warnings; precision = precision, nonfinite = nonfinite)
    write(io, ",\"error\":")
    write_json_value(io, env.error; precision = precision, nonfinite = nonfinite)
    write(io, '}')
    return nothing
end
