# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _de_load_macro(ref::String, ctx::ExecutionContext, kind::String)
    return _data_load_macro(ref, ctx; kind = kind)
end

function _de_parse_var_list(raw::Union{Nothing,Vector{String}}, d = nothing)
    raw === nothing && return nothing
    isempty(raw) && return nothing
    parsed = Any[_data_parse_var_selector(v) for v in raw]
    if all(x -> x isa Int, parsed)
        return Int[x::Int for x in parsed]
    elseif all(x -> x isa String, parsed)
        return String[x::String for x in parsed]
    elseif d !== nothing
        nvars = length(d.varnames)
        return String[
            if x isa Int
                (1 <= x <= nvars) || throw(FrdcError(
                    "usage/out-of-range",
                    "Column index $(x) out of bounds for $(nvars) variables.";
                    exit_code = 2,
                    retryable = true,
                    field = "vars",
                    expected = "1..$(nvars)",
                    got = string(x),
                ))
                d.varnames[x]
            else
                x::String
            end for x in parsed
        ]
    end
    return String[string(x) for x in parsed]
end

function _de_parse_date_endpoint(raw::AbstractString)
    s = String(strip(String(raw)))
    iv = tryparse(Int, s)
    return iv === nothing ? s : iv
end

function _de_parse_interactions(raw)::Vector{Tuple}
    specs = Tuple[]
    items = if raw isa AbstractString
        Any[raw]
    elseif raw isa AbstractVector
        raw
    else
        throw(FrdcError(
            "usage/invalid-type",
            "Parameter '--pairs' must be a JSON array of pairs (e.g. [[\"x1\",\"x2\"]] or [\"x1:x2\"]).";
            exit_code = 2,
            retryable = true,
            field = "pairs",
            schema_ref = "frdc://schema/data.add-interactions",
        ))
    end
    isempty(items) && throw(FrdcError(
        "usage/invalid-choice",
        "Parameter '--pairs' cannot be empty.";
        exit_code = 2,
        retryable = true,
        field = "pairs",
        schema_ref = "frdc://schema/data.add-interactions",
    ))
    for el in items
        parts = if el isa AbstractString
            s = strip(String(el))
            sep = occursin(':', s) ? ':' : (occursin('*', s) ? '*' : nothing)
            sep === nothing && throw(FrdcError(
                "usage/invalid-choice",
                "Interaction string '$(s)' must contain ':' or '*' separating at least two variables.";
                exit_code = 2,
                retryable = true,
                field = "pairs",
                got = s,
                schema_ref = "frdc://schema/data.add-interactions",
            ))
            Any[_data_parse_var_selector(String(tok)) for tok in split(s, sep) if !isempty(strip(tok))]
        elseif el isa AbstractVector
            Any[v isa Integer && !(v isa Bool) ? Int(v) : _data_parse_var_selector(string(v)) for v in el]
        else
            throw(FrdcError(
                "usage/invalid-type",
                "Each interaction entry must be a string 'x1:x2' or array ['x1','x2'].";
                exit_code = 2,
                retryable = true,
                field = "pairs",
                schema_ref = "frdc://schema/data.add-interactions",
            ))
        end
        length(parts) >= 2 || throw(FrdcError(
            "usage/invalid-choice",
            "Each interaction requires at least 2 variables.";
            exit_code = 2,
            retryable = true,
            field = "pairs",
            schema_ref = "frdc://schema/data.add-interactions",
        ))
        push!(specs, Tuple(parts))
    end
    return specs
end

function _de_nobs(d)::Int
    if d isa MEM.TimeSeriesData || d isa MEM.PanelData
        return d.T_obs
    elseif d isa MEM.CrossSectionData
        return d.N_obs
    end
    _data_wrong_kind("data", "TimeSeriesData, PanelData, or CrossSectionData", d)
end

function _de_filter_panel_entities(pd::MEM.PanelData, entities::Vector{String})
    keep_g = Int[]
    for raw_e in entities
        es = strip(raw_e)
        idx = findfirst(==(es), pd.group_names)
        if idx !== nothing
            push!(keep_g, idx)
        else
            gi = tryparse(Int, es)
            if gi !== nothing && 1 <= gi <= pd.n_groups
                push!(keep_g, gi)
            else
                throw(FrdcError(
                    "usage/invalid-choice",
                    "Entity '$(es)' not found in PanelData group_names.";
                    exit_code = 2,
                    retryable = true,
                    field = "entities",
                    expected = join(pd.group_names[1:min(end, 10)], ", "),
                    got = es,
                    schema_ref = "frdc://schema/data.subset",
                ))
            end
        end
    end
    gset = Set(keep_g)
    rows = Int[i for i in 1:pd.T_obs if pd.group_id[i] in gset]
    isempty(rows) && throw(FrdcError(
        "data/empty-subset",
        "No panel observations matched the requested entities.";
        exit_code = 3,
        field = "entities",
    ))
    return rows
end

function _handle_data_set_labels(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, "cross-section")
    d isa MEM.CrossSectionData || _data_wrong_kind("data.set-labels", "CrossSectionData", d)
    return MEM.with_obs_labels(d, params[:labels])
end

function _handle_data_set_weights(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, "cross-section")
    d isa MEM.CrossSectionData || _data_wrong_kind("data.set-weights", "CrossSectionData", d)
    wts = params[:clear] ? nothing : params[:weights]
    if !params[:clear] && wts === nothing
        throw(FrdcError(
            "usage/missing-required",
            "Specify --weights <float[]> or pass --clear to remove weights.";
            exit_code = 2,
            retryable = true,
            field = "weights",
            schema_ref = "frdc://schema/data.set-weights",
        ))
    end
    return MEM.with_weights(d, wts)
end

function _handle_data_drop_missing(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.drop-missing", "TimeSeriesData, PanelData, or CrossSectionData", d)
    vars_sel = _de_parse_var_list(params[:vars], d)
    return MEM.drop_missing(d; vars = vars_sel)
end

function _handle_data_subset(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.subset", "TimeSeriesData, PanelData, or CrossSectionData", d)

    rows = params[:rows]
    rr = params[:row_range]
    sd = params[:start_date]
    ed = params[:end_date]
    ents = params[:entities]
    vars_sel = _de_parse_var_list(params[:vars], d)

    has_rows = rows !== nothing && !isempty(rows)
    has_rr = rr !== nothing && !isempty(rr)
    has_date = sd !== nothing || ed !== nothing
    has_ents = ents !== nothing && !isempty(ents)

    if !has_rows && !has_rr && !has_date && !has_ents && vars_sel === nothing
        throw(FrdcError(
            "usage/missing-required",
            "Specify at least one selector (--rows, --row-range, --start-date/--end-date, --entities, or --vars).";
            exit_code = 2,
            retryable = true,
            field = "rows",
            fix_hint = "Example: frdc data subset --handle m.jld2 --row-range 1,20 --vars gdp,cpi",
            schema_ref = "frdc://schema/data.subset",
        ))
    end

    if has_rows && has_rr
        throw(FrdcError(
            "usage/conflicting-options",
            "Specify either --rows or --row-range, not both.";
            exit_code = 2,
            retryable = true,
            field = "row_range",
            schema_ref = "frdc://schema/data.subset",
        ))
    end

    cur = d
    if has_date
        (cur isa MEM.TimeSeriesData || cur isa MEM.PanelData) ||
            _data_wrong_kind("data.subset (--start-date/--end-date)", "TimeSeriesData or PanelData", cur)
        (sd === nothing || ed === nothing) && throw(FrdcError(
            "usage/missing-required",
            "Both --start-date and --end-date are required for date/period window slicing.";
            exit_code = 2,
            retryable = true,
            field = sd === nothing ? "start_date" : "end_date",
            schema_ref = "frdc://schema/data.subset",
        ))
        win = _de_parse_date_endpoint(sd) => _de_parse_date_endpoint(ed)
        cur = MEM.subset_data(cur, win)
    end

    if has_ents
        cur isa MEM.PanelData ||
            _data_wrong_kind("data.subset (--entities)", "PanelData", cur)
        ent_rows = _de_filter_panel_entities(cur, ents)
        cur = MEM.subset_data(cur, ent_rows)
    end

    n_cur = _de_nobs(cur)
    final_rows = if has_rows
        rows
    elseif has_rr
        length(rr) == 2 || throw(FrdcError(
            "usage/invalid-choice",
            "Parameter '--row-range' must have exactly 2 integers [start, end].";
            exit_code = 2,
            retryable = true,
            field = "row_range",
            schema_ref = "frdc://schema/data.subset",
        ))
        lo, hi = rr[1], rr[2]
        (1 <= lo <= hi <= n_cur) || throw(FrdcError(
            "usage/out-of-range",
            "Row range $(lo):$(hi) out of bounds for $(n_cur) rows.";
            exit_code = 2,
            retryable = true,
            field = "row_range",
            expected = "1 <= start <= end <= $(n_cur)",
            got = "$(lo):$(hi)",
            schema_ref = "frdc://schema/data.subset",
        ))
        collect(lo:hi)
    else
        collect(1:n_cur)
    end

    return MEM.subset_data(cur, final_rows; vars = vars_sel)
end

function _handle_data_keep_vars(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.keep-vars", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.keep_vars(d, _de_parse_var_list(params[:vars], d))
end

function _handle_data_drop_vars(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.drop-vars", "TimeSeriesData, PanelData, or CrossSectionData", d)
    return MEM.drop_vars(d, _de_parse_var_list(params[:vars], d))
end

function _handle_data_rename_vars(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.TimeSeriesData || d isa MEM.PanelData || d isa MEM.CrossSectionData) ||
        _data_wrong_kind("data.rename-vars", "TimeSeriesData, PanelData, or CrossSectionData", d)
    names_v = params[:names]
    mapping = params[:mapping]
    has_n = names_v !== nothing && !isempty(names_v)
    has_m = mapping !== nothing
    if has_n && has_m
        throw(FrdcError(
            "usage/conflicting-options",
            "Specify either --names or --mapping, not both.";
            exit_code = 2,
            retryable = true,
            field = "mapping",
            schema_ref = "frdc://schema/data.rename-vars",
        ))
    elseif has_n
        return MEM.rename_vars(d, names_v)
    elseif has_m
        mapping isa AbstractDict || throw(FrdcError(
            "usage/invalid-type",
            "Parameter '--mapping' must be a JSON object mapping old variable names to new names.";
            exit_code = 2,
            retryable = true,
            field = "mapping",
            schema_ref = "frdc://schema/data.rename-vars",
        ))
        ren = Dict{String,String}(string(k) => string(v) for (k, v) in pairs(mapping))
        isempty(ren) && throw(FrdcError(
            "usage/invalid-choice",
            "Parameter '--mapping' cannot be empty.";
            exit_code = 2,
            retryable = true,
            field = "mapping",
            schema_ref = "frdc://schema/data.rename-vars",
        ))
        return MEM.rename_vars(d, ren)
    end
    throw(FrdcError(
        "usage/missing-required",
        "Specify either --names <str[]> or --mapping '{\"old\":\"new\"}'.";
        exit_code = 2,
        retryable = true,
        field = "names",
        schema_ref = "frdc://schema/data.rename-vars",
    ))
end

function _de_parse_ref(raw::Union{Nothing,AbstractString})
    raw === nothing && return nothing
    s = strip(String(raw))
    isempty(s) && return nothing
    if startswith(s, "{")
        parsed = try
            _materialize_json(JSON3.read(s))
        catch
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid JSON ref mapping '$(s)'.";
                exit_code = 2,
                retryable = true,
                field = "ref",
                schema_ref = "frdc://schema/data.encode-dummies",
            ))
        end
        parsed isa AbstractDict || throw(FrdcError(
            "usage/invalid-type",
            "JSON '--ref' must be an object mapping column names to reference levels.";
            exit_code = 2,
            retryable = true,
            field = "ref",
            schema_ref = "frdc://schema/data.encode-dummies",
        ))
        return Dict{String,Any}(string(k) => v for (k, v) in pairs(parsed))
    end
    iv = tryparse(Int, s)
    iv !== nothing && return iv
    fv = tryparse(Float64, s)
    return (fv !== nothing && isfinite(fv)) ? fv : s
end

function _handle_data_encode_dummies(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.CrossSectionData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.encode-dummies", "CrossSectionData or PanelData", d)
    cols_sel = _de_parse_var_list(params[:cols], d)
    return MEM.encode_dummies(
        d, cols_sel;
        drop_first = params[:drop_first],
        ref = _de_parse_ref(params[:ref]),
        prefix = params[:prefix],
        keep_original = params[:keep_original],
    )
end

function _handle_data_add_interactions(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.CrossSectionData || d isa MEM.PanelData || d isa MEM.TimeSeriesData) ||
        _data_wrong_kind("data.add-interactions", "CrossSectionData, PanelData, or TimeSeriesData", d)
    specs = _de_parse_interactions(params[:pairs])
    return MEM.add_interactions(d, specs; center = params[:center], weighted = params[:weighted])
end

function _handle_data_add_polynomials(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.CrossSectionData || d isa MEM.PanelData || d isa MEM.TimeSeriesData) ||
        _data_wrong_kind("data.add-polynomials", "CrossSectionData, PanelData, or TimeSeriesData", d)
    vars_sel = _de_parse_var_list(params[:vars], d)
    return MEM.add_polynomials(d, vars_sel; degree = params[:degree], orthogonal = params[:orthogonal])
end

function _handle_data_bin_quantiles(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    d = _de_load_macro(params[:handle], ctx, params[:kind])
    (d isa MEM.CrossSectionData || d isa MEM.PanelData) ||
        _data_wrong_kind("data.bin-quantiles", "CrossSectionData or PanelData", d)
    return MEM.bin_quantiles(
        d, _data_parse_var_selector(params[:var]), params[:n_bins];
        by = params[:by],
        weights = params[:weights],
        labels = params[:labels],
        name = params[:name],
    )
end

"""
    register_data_ergonomics_ops!()

Register the 11 MacroEconometricModels v2.2.0 data ergonomics and
cross-section feature-engineering operations under pillar `:data`.
"""
function register_data_ergonomics_ops!()::Nothing
    kind_3 = ["timeseries", "panel", "cross-section"]
    kind_cs_panel = ["cross-section", "panel"]

    register_op!(OpSpec(
        "data.set-labels",
        _handle_data_set_labels;
        pillar = :data,
        summary = "Attach or clear observation labels on a CrossSectionData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "CrossSectionData handle or tabular file path."),
            ParamSpec(:labels; type = :array_string, required = true, description = "Observation labels matching N_obs (empty array clears labels)."),
        ],
        upstream_fn = :with_obs_labels,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "labels", "metadata", "cross-section"],
    ))

    register_op!(OpSpec(
        "data.set-weights",
        _handle_data_set_weights;
        pillar = :data,
        summary = "Attach or clear sampling weights on a CrossSectionData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "CrossSectionData handle or tabular file path."),
            ParamSpec(:weights; type = :array_float, default = nothing, description = "Non-negative finite weights of length N_obs."),
            ParamSpec(:clear; type = :bool, default = false, description = "Remove existing observation weights."),
        ],
        upstream_fn = :with_weights,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "weights", "survey", "cross-section"],
    ))

    register_op!(OpSpec(
        "data.drop-missing",
        _handle_data_drop_missing;
        pillar = :data,
        summary = "Drop rows containing NaN or Inf values across all or selected variables (immutable copy).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional subset of variables to check for non-finite values.", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :drop_missing,
        upstream_kwargs = [:vars],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "missing", "drop", "clean"],
    ))

    register_op!(OpSpec(
        "data.subset",
        _handle_data_subset;
        pillar = :data,
        summary = "Declaratively subset rows, date/period windows, panel entities, and/or variables without dynamic eval.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:rows; type = :array_int, default = nothing, description = "Explicit 1-based row indices or range syntax (e.g. '1:25')."),
            ParamSpec(:row_range; type = :array_int, default = nothing, description = "Inclusive [start, end] 1-based row slice."),
            ParamSpec(:start_date; type = :string, default = nothing, description = "Inclusive window start date label or integer period."),
            ParamSpec(:end_date; type = :string, default = nothing, description = "Inclusive window end date label or integer period."),
            ParamSpec(:entities; type = :array_string, default = nothing, description = "Panel entity names or 1-based group indices to keep."),
            ParamSpec(:vars; type = :array_string, default = nothing, description = "Optional variable names or 1-based column indices to keep.", upstream_kwarg = :vars),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :subset_data,
        upstream_kwargs = [:vars],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "subset", "filter", "window", "slice"],
    ))

    register_op!(OpSpec(
        "data.keep-vars",
        _handle_data_keep_vars;
        pillar = :data,
        summary = "Return a copy retaining only the specified variable columns.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:vars; type = :array_string, required = true, description = "Variable names or 1-based column indices to retain."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :keep_vars,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "columns", "keep", "select"],
    ))

    register_op!(OpSpec(
        "data.drop-vars",
        _handle_data_drop_vars;
        pillar = :data,
        summary = "Return a copy removing the specified variable columns.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:vars; type = :array_string, required = true, description = "Variable names or 1-based column indices to remove."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :drop_vars,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "columns", "drop", "remove"],
    ))

    register_op!(OpSpec(
        "data.rename-vars",
        _handle_data_rename_vars;
        pillar = :data,
        summary = "Rename variables using a full replacement vector (--names) or old-to-new map (--mapping).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "Data handle or tabular file path."),
            ParamSpec(:names; type = :array_string, default = nothing, description = "Full replacement vector of variable names matching n_vars."),
            ParamSpec(:mapping; type = :json, default = nothing, description = "JSON object mapping old variable names to new names."),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :rename_vars,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "columns", "rename"],
    ))

    register_op!(OpSpec(
        "data.encode-dummies",
        _handle_data_encode_dummies;
        pillar = :data,
        summary = "One-hot encode categorical/discrete columns in a CrossSectionData or PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "CrossSectionData or PanelData handle."),
            ParamSpec(:cols; type = :array_string, required = true, description = "Columns to encode into indicator dummies."),
            ParamSpec(:drop_first; type = :bool, default = true, description = "Omit the first/reference category to avoid collinearity.", upstream_kwarg = :drop_first),
            ParamSpec(:ref; type = :string, default = nothing, description = "Explicit numeric/string reference level (or JSON object mapping column to level) to drop.", upstream_kwarg = :ref),
            ParamSpec(:prefix; type = :bool, default = true, description = "Prefix dummy names with the source column name.", upstream_kwarg = :prefix),
            ParamSpec(:keep_original; type = :bool, default = false, description = "Retain the original encoded numeric column(s).", upstream_kwarg = :keep_original),
            ParamSpec(:kind; type = :string, default = "cross-section", choices = kind_cs_panel, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :encode_dummies,
        upstream_kwargs = [:drop_first, :ref, :prefix, :keep_original],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "dummies", "encoding", "features"],
    ))

    register_op!(OpSpec(
        "data.add-interactions",
        _handle_data_add_interactions;
        pillar = :data,
        summary = "Append interaction product columns specified as JSON pairs (e.g. [[\"x1\",\"x2\"]] or [\"x1:x2\"]).",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "CrossSectionData, PanelData, or TimeSeriesData handle."),
            ParamSpec(:pairs; type = :json, required = true, description = "JSON array of variable pairs/tuples (e.g. [[\"x1\",\"x2\"]] or [\"x1:x2\"])."),
            ParamSpec(:center; type = :bool, default = false, description = "Demean component variables before multiplying.", upstream_kwarg = :center),
            ParamSpec(:weighted; type = :bool, default = true, description = "Use CrossSectionData weights when centering.", upstream_kwarg = :weighted),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :add_interactions,
        upstream_kwargs = [:center, :weighted],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "interactions", "features"],
    ))

    register_op!(OpSpec(
        "data.add-polynomials",
        _handle_data_add_polynomials;
        pillar = :data,
        summary = "Append raw or orthogonal polynomial expansion columns (degrees 2..degree) for selected variables.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "CrossSectionData, PanelData, or TimeSeriesData handle."),
            ParamSpec(:vars; type = :array_string, required = true, description = "Variable names or 1-based column indices to expand."),
            ParamSpec(:degree; type = :int, default = 2, min_val = 2.0, description = "Maximum polynomial degree (>= 2).", upstream_kwarg = :degree),
            ParamSpec(:orthogonal; type = :bool, default = false, description = "Use orthogonal polynomial basis columns.", upstream_kwarg = :orthogonal),
            ParamSpec(:kind; type = :string, default = "timeseries", choices = kind_3, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :add_polynomials,
        upstream_kwargs = [:degree, :orthogonal],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "polynomials", "features"],
    ))

    register_op!(OpSpec(
        "data.bin-quantiles",
        _handle_data_bin_quantiles;
        pillar = :data,
        summary = "Append quantile bin index or weighted midpoint column to a CrossSectionData or PanelData container.",
        params = [
            ParamSpec(:handle; type = :handle, required = true, description = "CrossSectionData or PanelData handle."),
            ParamSpec(:var; type = :string, required = true, description = "Variable name or 1-based column index to bin."),
            ParamSpec(:n_bins; type = :int, default = 5, min_val = 2.0, description = "Number of quantile bins (>= 2)."),
            ParamSpec(:by; type = :symbol, default = nothing, choices = ["time", "group"], description = "Optional PanelData grouping axis.", upstream_kwarg = :by),
            ParamSpec(:weights; type = :array_float, default = nothing, description = "Optional non-negative observation weights.", upstream_kwarg = :weights),
            ParamSpec(:labels; type = :symbol, default = :index, choices = ["index", "midpoint"], description = "Write bin index 1..n_bins or weighted bin midpoint.", upstream_kwarg = :labels),
            ParamSpec(:name; type = :string, default = nothing, description = "Custom output column name.", upstream_kwarg = :name),
            ParamSpec(:kind; type = :string, default = "cross-section", choices = kind_cs_panel, description = "Container kind when loading a raw tabular file."),
        ],
        upstream_fn = :bin_quantiles,
        upstream_kwargs = [:by, :weights, :labels, :name],
        accepts_handle = true,
        produces_handle = true,
        supports_plot = true,
        tags = ["data", "quantiles", "bins", "features"],
    ))

    return nothing
end
