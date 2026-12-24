# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _EXAMPLE_CATALOG = (
    (name = "bea_io", kind = "io", description = "US BEA 15-sector IO accounts (default 2022; supports --year 2017 or 2022) with BLS employment & EPA CO2."),
    (name = "bea_io_2017", kind = "io", description = "US BEA 15-sector IO accounts for 2017 with BLS employment & EPA CO2 satellites."),
    (name = "bea_io_2022", kind = "io", description = "US BEA 15-sector IO accounts for 2022 with BLS employment & EPA CO2 satellites."),
    (name = "ddcg", kind = "panel", description = "Acemoglu et al. (2019) Democracy-GDP panel (184 countries x 51 years)."),
    (name = "denmark", kind = "timeseries", description = "Johansen & Juselius (1990) Danish money demand (55 obs x 5 vars)."),
    (name = "frb_daily", kind = "timeseries", description = "Federal Reserve Board H.10 FX & H.15 Treasury yields (1,743 daily obs, 2019-2025)."),
    (name = "fred_md", kind = "timeseries", description = "FRED-MD monthly macroeconomic database (114 vars x 804 months)."),
    (name = "fred_qd", kind = "timeseries", description = "FRED-QD quarterly macroeconomic database (226 vars x 268 quarters)."),
    (name = "gnp_hamilton", kind = "timeseries", description = "Hamilton (1989) US real GNP growth (135 quarterly obs)."),
    (name = "grunfeld", kind = "panel", description = "Grunfeld (1958) investment panel (10 firms x 20 years)."),
    (name = "head_start_rd", kind = "cross-section", description = "Ludwig & Miller (2007) Head Start RDD benchmark (639 counties x 10 vars)."),
    (name = "mp_shocks", kind = "timeseries", description = "McKay & Wolf (2023) US monetary panel with policy shocks (240 obs x 8 vars)."),
    (name = "mpdta", kind = "panel", description = "Callaway & Sant'Anna (2021) minimum-wage panel (500 counties x 5 years)."),
    (name = "mroz", kind = "cross-section", description = "Mroz (1987) female labor-supply cross-section (753 obs x 22 vars)."),
    (name = "nile", kind = "timeseries", description = "Annual flow of the river Nile at Aswan, 1871-1970 (100 obs)."),
    (name = "nls_wages", kind = "panel", description = "BLS NLS Young Women wage panel (320 women x 6 waves, 10 vars, 1980-1988)."),
    (name = "pwt", kind = "panel", description = "Penn World Table 10.01 OECD panel (38 countries x 74 years, 42 vars)."),
    (name = "stackloss", kind = "cross-section", description = "Brownlee (1965) stack-loss plant data (21 obs x 4 vars)."),
    (name = "us_counties", kind = "cross-section", description = "2022 US county CBP/BEA/BLS spatial cross-section (238 counties x 9 vars)."),
    (name = "us_nsa", kind = "timeseries", description = "US Census NSA monthly retail & housing (408 obs; supports --frequency quarterly)."),
    (name = "us_nsa_q", kind = "timeseries", description = "US BEA NIPA Table 8.1.6 NSA quarterly real GDP (96 obs, 2002Q1-2025Q4)."),
    (name = "wiod_mrio", kind = "io", description = "WIOD 2013 global 5-region x 6-sector MRIO (2009, CC-BY-4.0) with CO2 & employment."),
    (name = "wiot", kind = "io", description = "Miller & Blair (2009) two-sector IO table with employment & CO2 satellites."),
)

const _EXAMPLE_CHOICES = String[e.name for e in _EXAMPLE_CATALOG]

function _data_wrong_kind(op::String, expected::String, obj; field::String = "handle")
    got = string(nameof(typeof(obj)))
    throw(FrdcError(
        "data/wrong-kind",
        "$(op) requires $(expected), got $(got).";
        exit_code = 3,
        field = field,
        expected = expected,
        got = got,
    ))
end

function _data_parse_delimiter(raw::Union{Nothing,AbstractString}, default_delim::Char)::Char
    raw === nothing && return default_delim
    s = String(raw)
    (s == "\\t" || lowercase(strip(s)) == "tab") && return '\t'
    ncodeunits(s) == 1 && return first(s)
    throw(FrdcError(
        "usage/invalid-choice",
        "Delimiter must be a single character or '\\t'/'tab', got '$(s)'.";
        exit_code = 2,
        retryable = true,
        field = "delimiter",
        expected = "single ASCII character or 'tab'",
        got = s,
    ))
end

function _data_json_matrix_2d(raw, field_name::String)::Matrix{Float64}
    (raw isa AbstractVector && !isempty(raw)) || throw(FrdcError(
        "data/invalid-matrix",
        "Field '$(field_name)' must be a non-empty 2D JSON array.";
        exit_code = 3,
        field = field_name,
    ))
    if !(raw[1] isa AbstractVector)
        v = Float64[_coerce_json_float(x) for x in raw]
        return reshape(v, length(v), 1)
    end
    nr, nc = length(raw), length(raw[1])
    mat = Matrix{Float64}(undef, nr, nc)
    for i in 1:nr
        length(raw[i]) == nc || throw(FrdcError(
            "data/invalid-matrix",
            "Ragged matrix in '$(field_name)' at row $(i).";
            exit_code = 3,
            field = field_name,
        ))
        for j in 1:nc
            mat[i, j] = _coerce_json_float(raw[i][j])
        end
    end
    return mat
end

function _data_load_io_json(fpath::String)
    parsed = try
        _materialize_json(JSON3.read(read(fpath, String)))
    catch ex
        throw(FrdcError("data/invalid-json-table", "Failed to parse IOData JSON '$(fpath)': $(sprint(showerror, ex))"; exit_code = 3, field = "path"))
    end
    parsed isa AbstractDict || throw(FrdcError("data/invalid-json-table", "IOData JSON file must be an object with Z, Y (or f), and va or x."; exit_code = 3, field = "path"))
    z_raw = get(parsed, "Z", get(parsed, "z", nothing))
    y_raw = get(parsed, "Y", get(parsed, "f", get(parsed, "final_demand", nothing)))
    (z_raw === nothing || y_raw === nothing) && throw(FrdcError("data/invalid-json-table", "IOData JSON requires 'Z' and 'Y' (or 'f')."; exit_code = 3, field = "path"))

    Z = _data_json_matrix_2d(z_raw, "Z")
    Y = _data_json_matrix_2d(y_raw, "Y")
    n = size(Z, 1)
    sectors = haskey(parsed, "sectors") ? String[string(s) for s in parsed["sectors"]] : String[]
    regions = haskey(parsed, "regions") ? String[string(r) for r in parsed["regions"]] : String["total"]
    fd_cats = haskey(parsed, "fd_cats") ? String[string(s) for s in parsed["fd_cats"]] : String[]
    va_cats = haskey(parsed, "va_cats") ? String[string(s) for s in parsed["va_cats"]] : String[]
    unit = string(get(parsed, "unit", ""))
    yr = get(parsed, "year", nothing) === nothing ? nothing : Int(parsed["year"])
    src = string(get(parsed, "source", ""))
    chk = Bool(get(parsed, "check", true))
    va_raw = get(parsed, "va", get(parsed, "value_added", nothing))
    x_raw = get(parsed, "x", get(parsed, "gross_output", nothing))
    va_m = if va_raw === nothing
        nothing
    elseif va_raw isa AbstractVector && !isempty(va_raw) && !(va_raw[1] isa AbstractVector)
        reshape(Float64[_coerce_json_float(v) for v in va_raw], 1, n)
    else
        _data_json_matrix_2d(va_raw, "va")
    end

    if x_raw !== nothing
        xv = Float64[_coerce_json_float(v) for v in x_raw]
        return MEM.IOData(Z, Y, xv; va = va_m, sectors = sectors, regions = regions, fd_cats = fd_cats, va_cats = va_cats, unit = unit, year = yr, source = src, check = chk)
    elseif va_m !== nothing
        return MEM.IOData(Z, Y, va_m; sectors = sectors, regions = regions, fd_cats = fd_cats, va_cats = va_cats, unit = unit, year = yr, source = src, check = chk)
    end
    xv = vec(sum(Z, dims = 2)) .+ vec(sum(Y, dims = 2))
    return MEM.IOData(Z, Y, xv; sectors = sectors, regions = regions, fd_cats = fd_cats, va_cats = va_cats, unit = unit, year = yr, source = src, check = chk)
end

function _data_load_macro(ref::String, ctx::ExecutionContext; kind::String = "timeseries")
    raw = String(strip(ref))
    if startswith(raw, ":") || startswith(raw, "\$")
        src = _load_source_object(raw, ctx)
        src isa MEM.AbstractMacroData && return src
        _data_wrong_kind("data", "AbstractMacroData", src)
    end
    hash_idx = findfirst('#', raw)
    base_path = hash_idx === nothing ? raw : raw[1:prevind(raw, hash_idx)]
    if lowercase(splitext(base_path)[2]) == ".jld2"
        src = load_handle(raw; ctx = ctx)
        src isa MEM.AbstractMacroData && return src
        _data_wrong_kind("data", "AbstractMacroData", src)
    end
    kind == "panel" && return load_panel_input(raw; ctx = ctx)
    kind == "cross-section" && return load_crosssection_input(raw; ctx = ctx)
    return load_timeseries_input(raw; ctx = ctx)
end

function _data_load_panel_handle(ref::String, ctx::ExecutionContext)
    d = _data_load_macro(ref, ctx; kind = "panel")
    d isa MEM.PanelData || _data_wrong_kind("data.panel", "PanelData", d)
    return d
end

function _data_parse_var_selector(raw::String)
    s = String(strip(raw))
    idx = tryparse(Int, s)
    return idx === nothing ? s : idx
end

function _data_coerce_xprev_matrix(raw, n_vars::Int)::Matrix{Float64}
    (raw isa AbstractVector && !isempty(raw)) || throw(FrdcError(
        "usage/invalid-type",
        "Parameter '--x-prev' for TimeSeriesData must be a non-empty 1D or 2D JSON array.";
        exit_code = 2,
        retryable = true,
        field = "x_prev",
    ))
    if !(raw[1] isa AbstractVector)
        v = Float64[_coerce_json_float(x) for x in raw]
        return n_vars == 1 ? reshape(v, length(v), 1) : reshape(v, 1, length(v))
    end
    return _data_json_matrix_2d(raw, "x_prev")
end

function _handle_data_example(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    if params[:list]
        return (
            dataset = String[e.name for e in _EXAMPLE_CATALOG],
            kind = String[e.kind for e in _EXAMPLE_CATALOG],
            description = String[e.description for e in _EXAMPLE_CATALOG],
        )
    end
    ds = params[:dataset]
    (ds === nothing || isempty(strip(ds))) && throw(FrdcError(
        "usage/missing-required",
        "Specify --dataset <name> or pass --list to enumerate available example datasets.";
        exit_code = 2,
        retryable = true,
        field = "dataset",
        expected = join(_EXAMPLE_CHOICES, ", "),
        got = "missing",
        fix_hint = "Example: frdc data example --dataset fred_md (or pass --list).",
        schema_ref = "frdc://schema/data.example",
    ))
    return MEM.load_example(Symbol(strip(ds)); year = params[:year], frequency = params[:frequency])
end

function _handle_data_load(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    path_str = params[:path]
    kind = params[:kind]
    delim = _data_parse_delimiter(params[:delimiter], ',')
    if kind == "timeseries"
        return load_timeseries_input(path_str; ctx = ctx, cols = params[:cols], frequency = params[:frequency], date_col = params[:date_col], delimiter = delim)
    elseif kind == "panel"
        return load_panel_input(path_str; ctx = ctx, id_col = params[:id_col], time_col = params[:time_col], cols = params[:cols], delimiter = delim, frequency = params[:frequency], cohort_col = params[:cohort_col])
    elseif kind == "cross-section"
        return load_crosssection_input(path_str; ctx = ctx, cols = params[:cols], delimiter = delim)
    end
    trimmed = String(strip(path_str))
    low = lowercase(trimmed)
    if startswith(trimmed, ":") || startswith(trimmed, "\$") || endswith(low, ".jld2") || occursin(".jld2#", low)
        src = _load_source_object(trimmed, ctx)
        src isa MEM.IOData || _data_wrong_kind("data.load", "IOData", src; field = "path")
        return src
    end
    resolved = resolve_confined_path(trimmed, ctx)
    isfile(resolved) || throw(FrdcError("data/not-found", "Input IOData file not found: '$(resolved)'."; exit_code = 3, field = "path", got = trimmed))
    return _data_load_io_json(resolved)
end

function _handle_data_describe(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _data_load_macro(params[:handle], ctx; kind = params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) || _data_wrong_kind("data.describe", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.describe_data(d)
end

function _handle_data_transform(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _data_load_macro(params[:handle], ctx; kind = params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData) || _data_wrong_kind("data.transform", "TimeSeriesData or PanelData", d)
    tc = params[:tcode]
    if params[:inverse]
        tc_vec = (tc === nothing || isempty(tc)) ? copy(d.tcode) : (length(tc) == 1 ? fill(tc[1], d.n_vars) : tc)
        xp_raw = params[:x_prev]
        if d isa MEM.TimeSeriesData
            xp = xp_raw === nothing ? nothing : _data_coerce_xprev_matrix(xp_raw, d.n_vars)
            return MEM.inverse_tcode(d, tc_vec; x_prev = xp)
        end
        xp_dict = if xp_raw === nothing
            nothing
        elseif xp_raw isa AbstractDict
            out_d = Dict{Any,Matrix{Float64}}()
            for (k, v) in pairs(xp_raw)
                ks = string(k)
                m = _data_coerce_xprev_matrix(v, d.n_vars)
                ki = tryparse(Int, ks)
                out_d[(ks in d.group_names || ki === nothing) ? ks : ki] = m
            end
            out_d
        else
            throw(FrdcError("usage/invalid-type", "Parameter '--x-prev' for PanelData must be a JSON object mapping group to initial rows."; exit_code = 2, retryable = true, field = "x_prev"))
        end
        return MEM.inverse_tcode(d, tc_vec; x_prev = xp_dict)
    end
    (tc === nothing || isempty(tc)) && return MEM.apply_tcode(d; strict = params[:strict])
    length(tc) == 1 && return MEM.apply_tcode(d, tc[1]; strict = params[:strict])
    return MEM.apply_tcode(d, tc; strict = params[:strict])
end

function _handle_data_diagnose(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.diagnose(_data_load_macro(params[:handle], ctx; kind = params[:kind]))
end

function _handle_data_fix(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _data_load_macro(params[:handle], ctx; kind = params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) || _data_wrong_kind("data.fix", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.fix(d; method = params[:method], drop_constant = params[:drop_constant], preserve_binary = params[:preserve_binary])
end

function _handle_data_dropna(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _data_load_macro(params[:handle], ctx; kind = params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) || _data_wrong_kind("data.dropna", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.dropna(d; vars = params[:vars])
end

function _data_parse_balance_window(raw)
    raw === nothing && return nothing
    raw isa Bool && throw(FrdcError("usage/invalid-type", "Parameter '--window' cannot be Bool.";
        exit_code = 2, retryable = true, field = "window",
        expected = "int, int array, 'start:end', or {start,end} object", got = string(raw)))
    if raw isa Integer
        return Int[Int(raw)]
    elseif raw isa AbstractVector
        isempty(raw) && return nothing
        if all(x -> x isa Integer && !(x isa Bool), raw)
            return Int[Int(x) for x in raw]
        elseif length(raw) == 2 && all(x -> x isa AbstractString, raw)
            return String(raw[1]) => String(raw[2])
        end
    elseif raw isa AbstractDict
        lo, hi = get(raw, "start", nothing), get(raw, "end", nothing)
        if lo isa Integer && !(lo isa Bool) && hi isa Integer && !(hi isa Bool)
            return Int(lo) => Int(hi)
        elseif lo isa AbstractString && hi isa AbstractString
            return String(lo) => String(hi)
        end
    elseif raw isa AbstractString
        parts = split(strip(String(raw)), ':'; limit = 2)
        if length(parts) == 2
            a, b = strip(parts[1]), strip(parts[2])
            ai, bi = tryparse(Int, a), tryparse(Int, b)
            return (ai !== nothing && bi !== nothing) ? (ai => bi) : (String(a) => String(b))
        end
    end
    throw(FrdcError("usage/invalid-type", "Invalid '--window' specification $(repr(raw)).";
        exit_code = 2, retryable = true, field = "window",
        expected = "int, int array, 'start:end', or {start,end} object", got = string(raw)))
end

function _handle_data_balance(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _data_load_macro(params[:handle], ctx; kind = params[:kind])
    if d isa MEM.PanelData
        return MEM.balance_panel(
            d; method = params[:method], scope = params[:scope],
            window = _data_parse_balance_window(params[:window]),
            min_periods = params[:min_periods], r = params[:factors], p = params[:lags],
            preserve_binary = params[:preserve_binary], tol = params[:tol], max_iter = params[:max_iter],
        )
    elseif d isa MEM.TimeSeriesData
        params[:method] === :dfm || throw(FrdcError(
            "usage/invalid-choice",
            "TimeSeriesData balancing supports only method='dfm', got '$(params[:method])'.";
            exit_code = 2, retryable = true, field = "method",
            expected = "dfm", got = string(params[:method]),
        ))
        return MEM.balance_series(d; method = params[:method], r = params[:factors], p = params[:lags], preserve_binary = params[:preserve_binary])
    end
    _data_wrong_kind("data.balance", "PanelData or TimeSeriesData", d)
end

function _handle_data_keeprows(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _data_load_macro(params[:handle], ctx; kind = params[:kind])
    n_total = if d isa MEM.TimeSeriesData || d isa MEM.PanelData
        d.T_obs
    elseif d isa MEM.CrossSectionData
        d.N_obs
    else
        _data_wrong_kind("data.keeprows", "TimeSeriesData, PanelData, or CrossSectionData", d)
    end
    rows, sr, er = params[:rows], params[:start_row], params[:end_row]
    idx = if rows !== nothing && !isempty(rows)
        rows
    elseif sr !== nothing || er !== nothing
        lo = sr === nothing ? 1 : sr
        hi = er === nothing ? n_total : er
        (1 <= lo <= hi <= n_total) || throw(FrdcError("usage/invalid-choice", "Row range $(lo):$(hi) out of bounds for $(n_total) rows."; exit_code = 2, retryable = true, field = "start_row"))
        collect(lo:hi)
    else
        throw(FrdcError("usage/missing-required", "Specify --rows or --start-row/--end-row for data.keeprows."; exit_code = 2, retryable = true, field = "rows", schema_ref = "frdc://schema/data.keeprows"))
    end
    return MEM.keeprows(d, idx)
end

function _handle_data_panel_summary(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.panel_summary(_data_load_panel_handle(params[:handle], ctx))
end

function _handle_data_panel_lag(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.add_panel_lag(_data_load_panel_handle(params[:handle], ctx), _data_parse_var_selector(params[:var]), params[:order]; step = params[:step])
end

function _handle_data_panel_lead(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.add_panel_lead(_data_load_panel_handle(params[:handle], ctx), _data_parse_var_selector(params[:var]), params[:order]; step = params[:step])
end

function _handle_data_panel_diff(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return MEM.add_panel_diff(_data_load_panel_handle(params[:handle], ctx), _data_parse_var_selector(params[:var]), params[:order]; step = params[:step])
end

function _handle_data_export(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = _load_source_object(params[:handle], ctx)
    views = extract_tables(obj; view = params[:view])
    isempty(views) && throw(FrdcError("data/empty-table", "Handle '$(params[:handle])' produced no tabular views to export."; exit_code = 3, field = "handle"))
    cols = views[1].columns
    dest = resolve_confined_path(params[:out], ctx)
    ext = lowercase(splitext(dest)[2])
    fmt = params[:export_format] !== nothing ? params[:export_format] : (ext == ".json" ? :json : (ext == ".tsv" ? :tsv : :csv))

    parent = dirname(dest)
    isdir(parent) || mkpath(parent)
    stage = joinpath(parent, ".frdc_export_$(getpid())_$(time_ns()).tmp")
    try
        open(stage, "w") do io
            if fmt === :json
                write_json_value(io, cols)
                write(io, '\n')
            else
                delim = _data_parse_delimiter(params[:delimiter], fmt === :tsv ? '\t' : ',')
                write_csv_columns(io, cols; delimiter = delim)
            end
        end
        _atomic_mv_retry(stage, dest)
    catch
        isfile(stage) && rm(stage; force = true)
        rethrow()
    end

    nbytes = Int(filesize(dest))
    sha_hex = _file_sha256(dest)
    art_fmt = fmt === :json ? "json" : (fmt === :tsv ? "txt" : "csv")
    mime = fmt === :json ? "application/json" : (fmt === :tsv ? "text/tab-separated-values" : "text/csv")
    nrows = isempty(cols) ? 0 : length(first(values(cols)))
    ncols = length(keys(cols))
    art = ArtifactPayload(
        "export",
        art_fmt,
        dest,
        nothing,
        mime,
        nbytes,
        sha_hex,
        Dict{String,Any}("handle" => params[:handle], "view" => views[1].name, "export_format" => string(fmt), "nrows" => nrows, "ncols" => ncols),
    )
    summary = Dict{String,Any}(
        "handle" => params[:handle],
        "path" => dest,
        "format" => string(fmt),
        "view" => views[1].name,
        "nrows" => nrows,
        "ncols" => ncols,
        "bytes" => nbytes,
        "sha256" => sha_hex,
    )
    return HandlerResult(summary; artifacts = ArtifactPayload[art])
end

"""
    register_data_ops!()

Register all `:data` loading, example datasets, diagnostics, cleaning,
transformations, panel utilities, and pure-Base export operations.
"""
function register_data_ops!()::Nothing
    kind_3 = ["timeseries", "panel", "cross-section"]

    register_op!(OpSpec(
        "data.example",
        _handle_data_example;
        pillar = :data,
        summary = "Load one of the 23 bundled MacroEconometricModels example datasets (20 files) or list all available datasets.",
        params = [
            ParamSpec(:dataset; type = :string, default = nothing, choices = _EXAMPLE_CHOICES, description = "Bundled dataset identifier (required unless --list is set)."),
            ParamSpec(:list; type = :bool, default = false, description = "List all 23 bundled example datasets with container kind and description."),
            ParamSpec(:year; type = :int, default = nothing, upstream_kwarg = :year, description = "Reference year for multi-year IO datasets (e.g. 2017 or 2022 for bea_io)."),
            ParamSpec(:frequency; type = :string, default = nothing, choices = ["daily", "monthly", "quarterly", "yearly"], upstream_kwarg = :frequency, description = "Sampling frequency for multi-frequency datasets (e.g. monthly or quarterly for us_nsa)."),
        ],
        upstream_fn = :load_example,
        upstream_kwargs = [:year, :frequency],
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "example", "dataset", "fred", "pwt", "wiot", "bea", "wiod"],
    ))

    register_op!(OpSpec(
        "data.load",
        _handle_data_load;
        pillar = :data,
        summary = "Load delimited, JSON, or JLD2 data into a typed TimeSeriesData, PanelData, CrossSectionData, or IOData handle.",
        params = [
            ParamSpec(:path; type = :path, required = true, description = "Source path (.csv, .tsv, .json, .jld2), :example, or \$node."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = ["timeseries", "panel", "cross-section", "io"], description = "Target MacroEconometricModels data container kind."),
            ParamSpec(:cols; type = :array_string, default = nothing, description = "Optional subset of numeric variable columns."),
            ParamSpec(:frequency; type = :symbol, default = :quarterly, choices = ["daily", "weekly", "monthly", "quarterly", "semiannual", "yearly", "mixed", "other"], description = "Observation frequency for time-series or panel data."),
            ParamSpec(:date_col; type = :string, default = nothing, description = "Optional date column name for time-series files."),
            ParamSpec(:id_col; type = :string, default = nothing, description = "Entity/group identifier column name for panel files."),
            ParamSpec(:time_col; type = :string, default = nothing, description = "Time identifier column name for panel files."),
            ParamSpec(:cohort_col; type = :string, default = nothing, description = "Optional treatment cohort column name for panel files."),
            ParamSpec(:delimiter; type = :string, default = ",", description = "Field delimiter character for delimited text files (use 'tab' for TSV)."),
        ],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "load", "import", "timeseries", "panel", "cross-section", "io"],
    ))

    register_op!(OpSpec(
        "data.describe",
        _handle_data_describe;
        pillar = :data,
        summary = "Compute per-variable descriptive summary statistics (N, mean, std, quantiles, skewness, kurtosis).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle (.jld2, \$node, :example) or tabular file path."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :describe_data,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        tags = ["data", "describe", "summary", "statistics"],
    ))

    register_op!(OpSpec(
        "data.transform",
        _handle_data_transform;
        pillar = :data,
        summary = "Apply or invert FRED transformation codes (1..7) on a TimeSeriesData or PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "TimeSeriesData or PanelData handle (or tabular path)."),
            ParamSpec(:tcode; type = :array_int, default = nothing, description = "Single FRED code (1..7) or per-variable code list; omit to use stored tcodes."),
            ParamSpec(:inverse; type = :bool, default = false, description = "Invert FRED transformation codes via inverse_tcode."),
            ParamSpec(:x_prev; type = :json, default = nothing, description = "Initial level rows for inverse difference codes (2D array for TS, group map for panel)."),
            ParamSpec(:strict; type = :bool, default = false, upstream_kwarg = :strict, description = "Throw DataValidationError on domain violations instead of falling back to tcode 2."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = ["timeseries", "panel"], description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :apply_tcode,
        upstream_kwargs = [:strict],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "transform", "tcode", "fred", "difference"],
    ))

    register_op!(OpSpec(
        "data.diagnose",
        _handle_data_diagnose;
        pillar = :data,
        summary = "Scan a data container for NaN, Inf, constant columns, and short-series issues.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :diagnose,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        tags = ["data", "diagnose", "validation", "missing", "quality"],
    ))

    register_op!(OpSpec(
        "data.fix",
        _handle_data_fix;
        pillar = :data,
        summary = "Clean missing/Inf observations via listwise deletion, linear interpolation, or mean imputation and drop constant columns.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:method; type = :symbol, default = :listwise, choices = ["listwise", "interpolate", "mean"], description = "Missing-value remediation strategy.", upstream_kwarg = :method),
            ParamSpec(:drop_constant; type = :bool, default = true, upstream_kwarg = :drop_constant, description = "Drop constant columns after remediation."),
            ParamSpec(:preserve_binary; type = :bool, default = true, upstream_kwarg = :preserve_binary, description = "Preserve binary {0, 1} column values during imputation."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :fix,
        upstream_kwargs = [:method, :drop_constant, :preserve_binary],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "fix", "clean", "impute", "interpolate"],
    ))

    register_op!(OpSpec(
        "data.dropna",
        _handle_data_dropna;
        pillar = :data,
        summary = "Drop rows containing NaN or Inf values across all or selected variables.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to inspect for non-finite values.", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :dropna,
        upstream_kwargs = [:vars],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "dropna", "clean", "missing"],
    ))

    register_op!(OpSpec(
        "data.balance",
        _handle_data_balance;
        pillar = :data,
        summary = "Balance a PanelData or TimeSeriesData container via DFM Kalman smoothing or panel alignment methods.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData or TimeSeriesData handle."),
            ParamSpec(:method; type = :symbol, default = :dfm, choices = ["dfm", "intersect", "inner", "complete_groups", "pad_nan"], description = "Balancing strategy (TimeSeriesData supports 'dfm' only).", upstream_kwarg = :method),
            ParamSpec(:scope; type = :symbol, default = :global, choices = ["global", "within_entity"], description = "DFM imputation scope for PanelData.", upstream_kwarg = :scope),
            ParamSpec(:window; type = :json, default = nothing, description = "Optional PanelData period window (int vector, 'start:end', or {start,end} pair).", upstream_kwarg = :window),
            ParamSpec(:min_periods; type = :int, default = 1, min_val = 1.0, description = "Minimum overlapping periods per entity for PanelData.", upstream_kwarg = :min_periods),
            ParamSpec(:factors; type = :int, default = 3, description = "Number of latent dynamic factors r.", upstream_kwarg = :r),
            ParamSpec(:lags; type = :int, default = 2, description = "VAR lag order p for factor dynamics.", upstream_kwarg = :p),
            ParamSpec(:preserve_binary; type = :bool, default = true, description = "Keep imputed binary {0, 1} cells strictly in {0, 1}.", upstream_kwarg = :preserve_binary),
            ParamSpec(:tol; type = :float, default = 1e-12, description = "Convergence tolerance for global PanelData DFM EM balancing.", upstream_kwarg = :tol),
            ParamSpec(:max_iter; type = :int, default = 500, description = "Maximum EM iterations for global PanelData DFM balancing.", upstream_kwarg = :max_iter),
            ParamSpec(:kind; type = :string, default = "panel", choices = ["panel", "timeseries"], description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :balance_panel,
        upstream_kwargs = [:method, :scope, :window, :min_periods, :r, :p, :preserve_binary, :tol, :max_iter],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "balance", "dfm", "impute", "panel"],
    ))

    register_op!(OpSpec(
        "data.keeprows",
        _handle_data_keeprows;
        pillar = :data,
        summary = "Subset a data container to specified 1-based row indices or an inclusive start/end row slice.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:rows; type = :array_int, default = nothing, description = "Explicit 1-based row indices or range syntax (e.g. '1:50')."),
            ParamSpec(:start_row; type = :int, default = nothing, description = "Inclusive 1-based start row."),
            ParamSpec(:end_row; type = :int, default = nothing, description = "Inclusive 1-based end row."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :keeprows,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "keeprows", "subset", "slice"],
    ))

    register_op!(OpSpec(
        "data.panel.summary",
        _handle_data_panel_summary;
        pillar = :data,
        summary = "Report entity count, balance status, period bounds, and cohort structure of a PanelData container.",
        params = [ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path.")],
        upstream_fn = :panel_summary,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        tags = ["data", "panel", "summary", "structure"],
    ))

    register_op!(OpSpec(
        "data.panel.lag",
        _handle_data_panel_lag;
        pillar = :data,
        summary = "Append a within-entity k-period lagged variable column to a PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:var; type = :string, required = true, description = "Variable name or 1-based column index to lag."),
            ParamSpec(:order; type = :int, default = 1, description = "Non-negative lag order k."),
            ParamSpec(:step; type = :symbol, default = :unit, choices = ["unit", "auto"], upstream_kwarg = :step, description = "Cadence mode ('unit' matches exact time_id - k; 'auto' is cadence- and gap-aware)."),
        ],
        upstream_fn = :add_panel_lag,
        upstream_kwargs = [:step],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "lag"],
    ))

    register_op!(OpSpec(
        "data.panel.lead",
        _handle_data_panel_lead;
        pillar = :data,
        summary = "Append a within-entity k-period lead variable column to a PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:var; type = :string, required = true, description = "Variable name or 1-based column index to lead."),
            ParamSpec(:order; type = :int, default = 1, description = "Non-negative lead order k."),
            ParamSpec(:step; type = :symbol, default = :unit, choices = ["unit", "auto"], upstream_kwarg = :step, description = "Cadence mode ('unit' matches exact time_id + k; 'auto' is cadence- and gap-aware)."),
        ],
        upstream_fn = :add_panel_lead,
        upstream_kwargs = [:step],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "lead"],
    ))

    register_op!(OpSpec(
        "data.panel.diff",
        _handle_data_panel_diff;
        pillar = :data,
        summary = "Append a within-entity k-period differenced variable column to a PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "PanelData handle or panel file path."),
            ParamSpec(:var; type = :string, required = true, description = "Variable name or 1-based column index to difference."),
            ParamSpec(:order; type = :int, default = 1, min_val = 1.0, description = "Positive lag span k for differencing."),
            ParamSpec(:step; type = :symbol, default = :unit, choices = ["unit", "auto"], upstream_kwarg = :step, description = "Cadence mode ('unit' matches exact time_id - k; 'auto' is cadence- and gap-aware)."),
        ],
        upstream_fn = :add_panel_diff,
        upstream_kwargs = [:step],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "panel", "diff", "first-difference"],
    ))

    register_op!(OpSpec(
        "data.export",
        _handle_data_export;
        pillar = :data,
        summary = "Export any handle's primary or selected table view to pure-Base RFC-4180 CSV, TSV, or JSON.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Handle reference (.jld2, workspace.jld2#key, :example, or \$node)."),
            ParamSpec(:out; type = :path, required = true, description = "Destination file path (.csv, .tsv, or .json)."),
            ParamSpec(:export_format; type = :symbol, default = nothing, choices = ["csv", "tsv", "json"], description = "Explicit export format (inferred from --out extension if omitted)."),
            ParamSpec(:view; type = :string, default = nothing, description = "Optional named table view to export."),
            ParamSpec(:delimiter; type = :string, default = nothing, description = "Optional delimiter override for CSV/TSV export."),
        ],
        accepts_handle = true,
        tags = ["data", "export", "csv", "tsv", "json"],
    ))

    return nothing
end
