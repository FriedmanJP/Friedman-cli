# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SPILL_SEQ = Threads.Atomic{UInt64}(0)
const _SPILL_HEAD_STEPS = (100, 50, 20, 10, 5, 3)
const _DAG_SPILL_HEAD_STEPS = (100, 50, 20, 10, 5, 3, 1)

function _envelope_json_byte_len(env::Envelope, ctx::ExecutionContext)::Int
    buf = IOBuffer()
    write_envelope_json(buf, env; layout = ctx.table_layout, precision = ctx.wire_precision)
    return position(buf)
end

function _sanitize_spill_agent_id(raw::AbstractString)::String
    cleaned = replace(strip(String(raw)), r"[^A-Za-z0-9_-]" => "_")
    if isempty(cleaned) || all(==('_'), cleaned)
        return "default"
    end
    return length(cleaned) > 32 ? first(cleaned, 32) : cleaned
end

function _spill_target_path(ctx::ExecutionContext)::String
    raw_base = (ctx.data_root !== nothing && !isempty(strip(ctx.data_root))) ?
        strip(ctx.data_root) : ctx.cwd
    base_dir = isabspath(raw_base) ? normpath(raw_base) : normpath(abspath(joinpath(ctx.cwd, raw_base)))
    safe_agent = _sanitize_spill_agent_id(ctx.agent_id)
    seq = Threads.atomic_add!(_SPILL_SEQ, UInt64(1)) + UInt64(1)
    fname = "spill_$(getpid())_$(time_ns())_$(seq).jld2"
    spill_root = _canonicalize_path(joinpath(base_dir, ".frdc-spill"))
    candidate = joinpath(base_dir, ".frdc-spill", safe_agent, fname)
    resolved = resolve_confined_path(candidate, ctx)
    if !_path_within_root(_canonicalize_path(resolved), spill_root)
        throw(FrdcError(
            "usage/path-denied",
            "Resolved spill target '$(resolved)' escaped spill directory '$(spill_root)'.";
            exit_code = 2,
            field = "agent_id",
            got = ctx.agent_id,
            fix_hint = "Use an alphanumeric agent identifier without path separators.",
        ))
    end
    return resolved
end

function _is_mems_serializable(obj)::Bool
    obj === nothing && return false
    tname = string(nameof(typeof(obj)))
    if isdefined(MEM, :_SERIALIZATION_EXCLUDED) && haskey(getfield(MEM, :_SERIALIZATION_EXCLUDED), tname)
        return false
    end
    if isdefined(MEM, :_SERIALIZABLE_TYPES)
        return haskey(getfield(MEM, :_SERIALIZABLE_TYPES), tname)
    end
    return false
end

function _serialize_tables_for_spill(tables::Vector{TablePayload})::Tuple{Vector{String},Dict{String,Any}}
    names = String[]
    out = Dict{String,Any}()
    for (idx, tp) in enumerate(tables)
        key = haskey(out, tp.name) ? "$(tp.name)_$(idx)" : tp.name
        push!(names, key)
        cols_dict = Dict{String,Any}()
        for c in keys(tp.columns)
            cols_dict[String(c)] = getfield(tp.columns, c)
        end
        out[key] = Dict{String,Any}(
            "name" => tp.name,
            "schema" => tp.schema,
            "nrows_total" => tp.nrows_total,
            "nrows_returned" => tp.nrows_returned,
            "truncated" => tp.truncated,
            "columns" => cols_dict,
        )
    end
    return (names, out)
end

function _write_fallback_spill_tables_jld2(op::String, tables::Vector{TablePayload}, spill_path::String)
    mkpath(dirname(spill_path))
    table_names, table_map = _serialize_tables_for_spill(tables)
    return _with_file_write_lock(spill_path) do
        stage = _stage_path(spill_path; ext = ".spill.jld2")
        try
            _with_jld2_io() do
                _jldopen_write(stage; compress = false) do dst_f
                    dst_f["format_version"] = 2
                    dst_f["spill"] = true
                    dst_f["op"] = op
                    dst_f["table_names"] = table_names
                    dst_f["tables"] = table_map
                end
            end
            fbytes = Int(filesize(stage))
            fsha = _file_sha256(stage)
            _atomic_replace(stage, spill_path)
            return (
                path = spill_path,
                bytes = fbytes,
                sha256 = fsha,
                meta = Dict{String,Any}(
                    "format_version" => 2,
                    "source" => "tables",
                    "op" => op,
                    "n_tables" => length(tables),
                ),
            )
        finally
            isfile(stage) && try rm(stage; force = true) catch; end
        end
    end
end

_write_fallback_spill_jld2(env::Envelope, spill_path::String) =
    _write_fallback_spill_tables_jld2(env.op, env.tables, spill_path)

_is_spill_jld2_file(f)::Bool =
    haskey(f, "spill") && f["spill"] === true && haskey(f, "table_names") && haskey(f, "tables")

function _try_inspect_spill_jld2(dest::String)::Union{Nothing,Dict{String,Any}}
    return try
        _with_jld2_io() do
            _jldopen_read(dest) do f
                _is_spill_jld2_file(f) || return nothing
                ver = haskey(f, "format_version") ? Int(f["format_version"]) : 2
                op_s = haskey(f, "op") ? String(f["op"]) : ""
                tnames_raw = f["table_names"]
                tables_raw = f["tables"]
                tnames = String[string(tn) for tn in tnames_raw]
                if isempty(tnames) && tables_raw isa AbstractDict
                    tnames = sort!(String[string(k) for k in keys(tables_raw)])
                end
                tmeta = Dict{String,Any}()
                if tables_raw isa AbstractDict
                    for tn in tnames
                        haskey(tables_raw, tn) || continue
                        entry = tables_raw[tn]
                        entry isa AbstractDict || continue
                        cols_d = get(entry, "columns", nothing)
                        tmeta[tn] = Dict{String,Any}(
                            "name" => String(get(entry, "name", tn)),
                            "nrows_total" => Int(get(entry, "nrows_total", 0)),
                            "nrows_returned" => Int(get(entry, "nrows_returned", 0)),
                            "ncols" => cols_d isa AbstractDict ? length(cols_d) : 0,
                        )
                    end
                end
                return Dict{String,Any}(
                    "format_version" => ver,
                    "spill" => true,
                    "bundle" => false,
                    "op" => op_s,
                    "table_names" => tnames,
                    "tables_meta" => tmeta,
                )
            end
        end
    catch
        nothing
    end
end

function _format_spill_inspect_info(
    info::AbstractDict,
    dest::String,
    href,
    fbytes::Int,
    fsha::String,
)::Dict{String,Any}
    tnames = String[string(t) for t in get(info, "table_names", String[])]
    ver = get(info, "format_version", 2)
    op_s = String(get(info, "op", ""))
    if href.key !== nothing
        tmeta = get(info, "tables_meta", nothing)
        if !(tmeta isa AbstractDict) || !haskey(tmeta, href.key)
            throw(FrdcError(
                "data/key-not-found",
                "Spill archive '$(dest)' has no table '$(href.key)'.";
                exit_code = 3,
                field = "key",
                expected = isempty(tnames) ? nothing : join(tnames, ", "),
                got = href.key,
                fix_hint = isempty(tnames) ? "Run '$(cli_invocation_hint("handle.info"))'." :
                    ("Available tables: " * join(tnames, ", ")),
            ))
        end
        tm = tmeta[href.key]
        out = Dict{String,Any}(
            "path" => dest,
            "key" => href.key,
            "format_version" => ver,
            "spill" => true,
            "bundle" => false,
            "type" => "SpillTable",
            "op" => op_s,
            "file_bytes" => fbytes,
            "file_sha256" => fsha,
        )
        if tm isa AbstractDict
            for (k, v) in pairs(tm)
                out[string(k)] = v
            end
        end
        return out
    end
    return Dict{String,Any}(
        "path" => dest,
        "format_version" => ver,
        "spill" => true,
        "bundle" => false,
        "type" => "SpillArchive",
        "op" => op_s,
        "table_names" => tnames,
        "n_tables" => length(tnames),
        "file_bytes" => fbytes,
        "file_sha256" => fsha,
    )
end

function _try_list_spill_keys(dest::String)::Union{Nothing,Vector{String}}
    return try
        _with_jld2_io() do
            _jldopen_read(dest) do f
                _is_spill_jld2_file(f) || return nothing
                tnames = String[string(tn) for tn in f["table_names"]]
                if isempty(tnames) && f["tables"] isa AbstractDict
                    return sort!(String[string(k) for k in keys(f["tables"])])
                end
                return tnames
            end
        end
    catch
        nothing
    end
end

function _spill_entry_to_table_view(entry::AbstractDict, fallback_name::String)::_TableView
    tname = String(get(entry, "name", fallback_name))
    cols_raw = get(entry, "columns", nothing)
    if !(cols_raw isa AbstractDict) || isempty(cols_raw)
        return (name = tname, columns = (;))
    end
    ordered = String[]
    schema_raw = get(entry, "schema", nothing)
    if schema_raw isa AbstractVector
        for s in schema_raw
            if s isa AbstractDict && haskey(s, "name")
                cn = String(s["name"])
                if haskey(cols_raw, cn) && !(cn in ordered)
                    push!(ordered, cn)
                end
            end
        end
    end
    for k in sort!(String[string(k) for k in keys(cols_raw)])
        !(k in ordered) && push!(ordered, k)
    end
    syms = Tuple(Symbol(k) for k in ordered)
    vecs = Tuple(
        _sanitize_column_vec(cols_raw[k] isa AbstractVector ? cols_raw[k] : Any[cols_raw[k]])
        for k in ordered
    )
    return (name = tname, columns = NamedTuple{syms}(vecs))
end

function _load_spill_jld2_views(dest::String, href)::Vector{_TableView}
    return _with_jld2_io() do
        _jldopen_read(dest) do f
            _is_spill_jld2_file(f) || throw(FrdcError(
                "data/corrupt-handle",
                "File '$(dest)' is not a valid table spill archive.";
                exit_code = 3,
                field = "handle",
                got = href.raw,
            ))
            tnames_raw = f["table_names"]
            tables_raw = f["tables"]
            tnames = String[string(tn) for tn in tnames_raw]
            if isempty(tnames) && tables_raw isa AbstractDict
                tnames = sort!(String[string(k) for k in keys(tables_raw)])
            end
            if !(tables_raw isa AbstractDict)
                throw(FrdcError(
                    "data/corrupt-handle",
                    "Spill archive '$(dest)' has invalid 'tables' payload.";
                    exit_code = 3,
                    field = "handle",
                    got = href.raw,
                ))
            end

            if href.key !== nothing
                if haskey(tables_raw, href.key) && tables_raw[href.key] isa AbstractDict
                    return _TableView[_spill_entry_to_table_view(tables_raw[href.key], href.key)]
                end
                for tn in tnames
                    haskey(tables_raw, tn) || continue
                    ent = tables_raw[tn]
                    if ent isa AbstractDict && String(get(ent, "name", tn)) == href.key
                        return _TableView[_spill_entry_to_table_view(ent, tn)]
                    end
                end
                throw(FrdcError(
                    "data/key-not-found",
                    "Spill archive '$(dest)' does not contain table '$(href.key)'.";
                    exit_code = 3,
                    field = "key",
                    expected = isempty(tnames) ? nothing : join(tnames, ", "),
                    got = href.key,
                    fix_hint = isempty(tnames) ? "Run '$(cli_invocation_hint("handle.info"))'." :
                        ("Available tables: " * join(tnames, ", ")),
                ))
            end

            views = _TableView[]
            for tn in tnames
                haskey(tables_raw, tn) || continue
                ent = tables_raw[tn]
                ent isa AbstractDict || continue
                push!(views, _spill_entry_to_table_view(ent, tn))
            end
            return views
        end
    end
end

function _persist_spill_payload(env::Envelope, spill_path::String, ctx::ExecutionContext, obj)
    if _is_mems_serializable(obj)
        try
            art = save_handle(obj, spill_path; ctx = ctx, overwrite = true, note = "output-budget-spill")
            meta = copy(art.meta)
            meta["source"] = "handle"
            meta["op"] = env.op
            meta["n_tables"] = length(env.tables)
            return (path = art.path, bytes = art.bytes, sha256 = art.sha256, meta = meta)
        catch ex
            if ex isa FrdcError && ex.code == "usage/path-denied"
                rethrow()
            end
        end
    end
    return _write_fallback_spill_jld2(env, spill_path)
end

function _truncate_table_head(tp::TablePayload, max_head::Int)::TablePayload
    cnames = keys(tp.columns)
    n_keep = min(tp.nrows_returned, max(0, max_head))
    if n_keep == tp.nrows_returned
        return tp
    end
    vecs = Tuple(getfield(tp.columns, c)[1:n_keep] for c in cnames)
    new_cols = NamedTuple{cnames}(vecs)
    return TablePayload(
        tp.name,
        tp.schema,
        tp.nrows_total,
        n_keep,
        true,
        new_cols;
        conf_level = tp.conf_level,
        band_type = tp.band_type,
        crit_value = tp.crit_value,
    )
end

function _format_summary_columns_list(cols::NamedTuple)::String
    joined = join(String[String(c) for c in keys(cols)], ",")
    return ncodeunits(joined) > 120 ? (first(joined, 117) * "...") : joined
end

function _build_spill_summary_table(
    tables::Vector{TablePayload},
    spilled_path::String;
    max_entries::Int = length(tables),
)::TablePayload
    n_tot = length(tables)
    n_keep = min(n_tot, max(0, max_entries))
    sub = tables[1:n_keep]
    cols = (
        table = String[tp.name for tp in sub],
        nrows_total = Int[tp.nrows_total for tp in sub],
        ncols = Int[length(keys(tp.columns)) for tp in sub],
        columns = String[_format_summary_columns_list(tp.columns) for tp in sub],
        spilled_path = fill(spilled_path, n_keep),
    )
    return TablePayload(
        "spill_summary",
        _infer_table_schema(cols),
        n_tot,
        n_keep,
        true,
        cols,
    )
end

function _clone_envelope(
    env::Envelope,
    tables::Vector{TablePayload},
    artifacts::Vector{ArtifactPayload},
    warnings::Vector{String};
    reports::Dict{String,String} = env.reports,
    nodes::Union{Nothing,Dict{String,Any}} = env.nodes,
)::Envelope
    return Envelope(
        env.schema_version,
        env.mode,
        env.status,
        env.op,
        env.meta,
        tables,
        reports,
        artifacts,
        nodes,
        warnings,
        env.error,
    )
end

function _dag_table_dict_to_payload(full_name::String, tp_d::AbstractDict)::Union{Nothing,TablePayload}
    schema_raw = get(tp_d, "schema", Any[])
    schema_vec = Dict{String,String}[]
    if schema_raw isa AbstractVector
        for s in schema_raw
            if s isa AbstractDict && haskey(s, "name")
                push!(schema_vec, Dict{String,String}(
                    "name" => String(s["name"]),
                    "type" => String(get(s, "type", "any")),
                ))
            end
        end
    end

    cols_nt = (;)
    if haskey(tp_d, "columns") && tp_d["columns"] isa AbstractDict
        cols_d = tp_d["columns"]
        ordered = String[]
        for s in schema_vec
            cn = s["name"]
            haskey(cols_d, cn) && !(cn in ordered) && push!(ordered, cn)
        end
        for k in sort!(String[string(k) for k in keys(cols_d)])
            !(k in ordered) && push!(ordered, k)
        end
        if !isempty(ordered)
            syms = Tuple(Symbol(k) for k in ordered)
            vecs = Tuple(_sanitize_column_vec(cols_d[k] isa AbstractVector ? cols_d[k] : Any[cols_d[k]]) for k in ordered)
            cols_nt = NamedTuple{syms}(vecs)
        end
    elseif haskey(tp_d, "rows") && tp_d["rows"] isa AbstractVector
        rows = tp_d["rows"]
        cnames = String[s["name"] for s in schema_vec]
        if isempty(cnames) && !isempty(rows) && rows[1] isa AbstractVector
            cnames = String["col_$(j)" for j in 1:length(rows[1])]
        end
        if !isempty(cnames)
            nc = length(cnames)
            nr = length(rows)
            vecs = Vector{Any}(undef, nc)
            for j in 1:nc
                col = Vector{Any}(undef, nr)
                for r in 1:nr
                    row = rows[r]
                    col[r] = (row isa AbstractVector && j <= length(row)) ? row[j] : nothing
                end
                vecs[j] = _sanitize_column_vec(col)
            end
            cols_nt = NamedTuple{Tuple(Symbol(k) for k in cnames)}(Tuple(vecs))
        end
    end

    n_ret = isempty(cols_nt) ? Int(get(tp_d, "nrows_returned", 0)) : length(first(values(cols_nt)))
    n_tot = Int(get(tp_d, "nrows_total", n_ret))
    trunc = Bool(get(tp_d, "truncated", false))
    eff_schema = isempty(schema_vec) ? _infer_table_schema(cols_nt) : schema_vec
    return TablePayload(full_name, eff_schema, n_tot, n_ret, trunc, cols_nt)
end

function _collect_dag_spill_tables(nodes::AbstractDict)::Vector{TablePayload}
    out = TablePayload[]
    sorted_pairs = sort!(collect(pairs(nodes)); by = p -> string(p.first))
    for (k, rec) in sorted_pairs
        nid = string(k)
        rec isa AbstractDict || continue
        tbls = get(rec, "tables", nothing)
        tbls isa AbstractVector || continue
        for (ti, tp_d) in enumerate(tbls)
            tp_d isa AbstractDict || continue
            raw_name = String(get(tp_d, "name", "table_$(ti)"))
            tp = _dag_table_dict_to_payload("$(nid).$(raw_name)", tp_d)
            tp !== nothing && push!(out, tp)
        end
    end
    return out
end

function _truncate_dag_table_dict(tp_d::AbstractDict, max_head::Int)::Dict{String,Any}
    out = Dict{String,Any}(string(k) => v for (k, v) in pairs(tp_d))
    n_ret = Int(get(out, "nrows_returned", 0))
    n_keep = min(n_ret, max(0, max_head))
    if n_keep < n_ret
        out["nrows_returned"] = n_keep
        out["truncated"] = true
        if haskey(out, "columns") && out["columns"] isa AbstractDict
            new_cols = Dict{String,Any}()
            for (ck, cv) in pairs(out["columns"])
                if cv isa AbstractVector
                    new_cols[string(ck)] = cv[1:min(length(cv), n_keep)]
                else
                    new_cols[string(ck)] = cv
                end
            end
            out["columns"] = new_cols
        elseif haskey(out, "rows") && out["rows"] isa AbstractVector
            rows = out["rows"]
            out["rows"] = rows[1:min(length(rows), n_keep)]
        end
        if haskey(out, "nonfinite")
            nf_raw = out["nonfinite"]
            if n_keep == 0 || !(nf_raw isa AbstractDict)
                delete!(out, "nonfinite")
            else
                new_nf = Dict{String,Any}()
                for (ck, cmap) in pairs(nf_raw)
                    cmap isa AbstractDict || continue
                    kept = Dict{String,String}()
                    for (rk, rv) in pairs(cmap)
                        ridx = tryparse(Int, string(rk))
                        if ridx !== nothing && 0 <= ridx < n_keep
                            kept[string(rk)] = string(rv)
                        end
                    end
                    !isempty(kept) && (new_nf[string(ck)] = kept)
                end
                isempty(new_nf) ? delete!(out, "nonfinite") : (out["nonfinite"] = new_nf)
            end
        end
    elseif n_keep == 0 && haskey(out, "nonfinite")
        delete!(out, "nonfinite")
    end
    return out
end

function _truncate_dag_nodes(
    nodes::AbstractDict,
    max_head::Int;
    drop_tables::Bool = false,
    drop_reports::Bool = false,
)::Dict{String,Any}
    out = Dict{String,Any}()
    for (nid, rec) in pairs(nodes)
        if !(rec isa AbstractDict)
            out[string(nid)] = rec
            continue
        end
        cloned = Dict{String,Any}(string(k) => v for (k, v) in pairs(rec))
        drop_reports && delete!(cloned, "reports")
        if haskey(cloned, "tables") && cloned["tables"] isa AbstractVector
            if drop_tables
                cloned["tables"] = Dict{String,Any}[]
            else
                cloned["tables"] = Dict{String,Any}[
                    (tp_d isa AbstractDict ? _truncate_dag_table_dict(tp_d, max_head) : Dict{String,Any}())
                    for tp_d in cloned["tables"]
                ]
            end
        end
        out[string(nid)] = cloned
    end
    return out
end

function _apply_dag_output_budget_spill(env::Envelope, ctx::ExecutionContext, budget::Int)::Envelope
    (env.status == "error" || env.nodes === nothing) && return env
    orig_bytes = _envelope_json_byte_len(env, ctx)
    orig_bytes <= budget && return env

    dag_tables = _collect_dag_spill_tables(env.nodes)
    isempty(dag_tables) && return env

    spill_path = _spill_target_path(ctx)
    spilled = _write_fallback_spill_tables_jld2(env.op, dag_tables, spill_path)
    spill_art = ArtifactPayload(
        "spill",
        "jld2",
        spilled.path,
        nothing,
        "application/x-jld2",
        spilled.bytes,
        spilled.sha256,
        spilled.meta,
    )
    new_artifacts = vcat(env.artifacts, ArtifactPayload[spill_art])
    warn_msg = "DAG output exceeded max_output_bytes ($(budget) B; original $(orig_bytes) B); " *
               "full node tables spilled to '$(spilled.path)'. Narrow inline output with node emit max_rows/select or inspect the spill archive via handle.show."
    new_warnings = vcat(env.warnings, String[warn_msg])
    compact_reports = isempty(env.reports) ? env.reports : Dict{String,String}()

    for head_cap in _DAG_SPILL_HEAD_STEPS
        cand_nodes = _truncate_dag_nodes(env.nodes, head_cap)
        cand = _clone_envelope(env, env.tables, new_artifacts, new_warnings; reports = compact_reports, nodes = cand_nodes)
        if _envelope_json_byte_len(cand, ctx) <= budget
            return cand
        end
    end

    cand_nodes_nr = _truncate_dag_nodes(env.nodes, 3; drop_reports = true)
    cand_nr = _clone_envelope(env, env.tables, new_artifacts, new_warnings; reports = compact_reports, nodes = cand_nodes_nr)
    if _envelope_json_byte_len(cand_nr, ctx) <= budget
        return cand_nr
    end

    cand_nodes0 = _truncate_dag_nodes(env.nodes, 0; drop_reports = true)
    cand0 = _clone_envelope(env, env.tables, new_artifacts, new_warnings; reports = compact_reports, nodes = cand_nodes0)
    if _envelope_json_byte_len(cand0, ctx) <= budget
        return cand0
    end

    dropped_nodes = _truncate_dag_nodes(env.nodes, 0; drop_tables = true, drop_reports = true)
    summary_tbl = _build_spill_summary_table(dag_tables, spilled.path)
    cand_sum = _clone_envelope(env, TablePayload[summary_tbl], new_artifacts, new_warnings; reports = compact_reports, nodes = dropped_nodes)
    if _envelope_json_byte_len(cand_sum, ctx) <= budget
        return cand_sum
    end

    cand_min = _clone_envelope(env, TablePayload[], new_artifacts, new_warnings; reports = compact_reports, nodes = dropped_nodes)
    if _envelope_json_byte_len(cand_min, ctx) <= budget
        return cand_min
    end

    short_warn = vcat(env.warnings, String["DAG spilled to '$(spilled.path)'. Inspect tables via handle.show."])
    return _clone_envelope(env, TablePayload[], new_artifacts, short_warn; reports = compact_reports, nodes = dropped_nodes)
end

"""
    apply_output_budget_spill(env::Envelope, ctx::ExecutionContext; obj=nothing) -> Envelope

Enforce `ctx.max_output_bytes` on successful tabular JSON envelopes (both single-op and
DAG modes). Skips JSON table-budget spill when `ctx.format` is `:text`, `:latex`, or `:html`
so formatted reports are preserved intact. When the rendered JSON payload fits within
budget, `env` is returned untouched without creating any spill directory. When oversized,
the full payload is persisted atomically inside a confined `.frdc-spill/<agent_id>/` JLD2
archive and replaced inline with a compact preview/digest, spill `ArtifactPayload`, and
actionable narrowing warning guaranteed to fit within budget.
"""
function apply_output_budget_spill(
    env::Envelope,
    ctx::ExecutionContext;
    obj = nothing,
)::Envelope
    ctx.format in (:text, :latex, :html) && return env
    budget = ctx.max_output_bytes
    (budget === nothing || budget <= 0) && return env
    any(a -> a.kind == "spill", env.artifacts) && return env

    if env.mode == "dag" && env.nodes !== nothing
        return _apply_dag_output_budget_spill(env, ctx, budget)
    end

    (env.status != "ok" || isempty(env.tables)) && return env

    orig_bytes = _envelope_json_byte_len(env, ctx)
    orig_bytes <= budget && return env

    spill_path = _spill_target_path(ctx)
    spilled = _persist_spill_payload(env, spill_path, ctx, obj)

    spill_art = ArtifactPayload(
        "spill",
        "jld2",
        spilled.path,
        nothing,
        "application/x-jld2",
        spilled.bytes,
        spilled.sha256,
        spilled.meta,
    )
    new_artifacts = vcat(env.artifacts, ArtifactPayload[spill_art])
    warn_msg = "Output exceeded max_output_bytes ($(budget) B; original $(orig_bytes) B); " *
               "full payload spilled to '$(spilled.path)'. Narrow inline output with --select, --max-rows, or --horizons."
    new_warnings = vcat(env.warnings, String[warn_msg])
    compact_reports = isempty(env.reports) ? env.reports : Dict{String,String}()

    for head_cap in _SPILL_HEAD_STEPS
        cand_tables = TablePayload[_truncate_table_head(tp, head_cap) for tp in env.tables]
        cand = _clone_envelope(env, cand_tables, new_artifacts, new_warnings; reports = compact_reports)
        if _envelope_json_byte_len(cand, ctx) <= budget
            return cand
        end
    end

    summary_tbl = _build_spill_summary_table(env.tables, spilled.path)
    summary_env = _clone_envelope(env, TablePayload[summary_tbl], new_artifacts, new_warnings; reports = compact_reports)
    if _envelope_json_byte_len(summary_env, ctx) <= budget
        return summary_env
    end

    if length(env.tables) > 1
        one_tbl = _build_spill_summary_table(env.tables, spilled.path; max_entries = 1)
        one_env = _clone_envelope(env, TablePayload[one_tbl], new_artifacts, new_warnings; reports = compact_reports)
        if _envelope_json_byte_len(one_env, ctx) <= budget
            return one_env
        end
    end

    minimal_env = _clone_envelope(env, TablePayload[], new_artifacts, new_warnings; reports = compact_reports)
    if _envelope_json_byte_len(minimal_env, ctx) <= budget
        return minimal_env
    end

    short_warn = vcat(env.warnings, String["Spilled to '$(spilled.path)'. Use --select, --max-rows, or --horizons."])
    return _clone_envelope(env, TablePayload[], new_artifacts, short_warn; reports = compact_reports)
end
