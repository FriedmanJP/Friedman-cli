# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SPILL_SEQ = Threads.Atomic{UInt64}(0)
const _SPILL_HEAD_STEPS = (100, 50, 20, 10, 5, 3)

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

function _serialize_tables_for_spill(tables::Vector{TablePayload})::Dict{String,Any}
    out = Dict{String,Any}()
    for (idx, tp) in enumerate(tables)
        key = haskey(out, tp.name) ? "$(tp.name)_$(idx)" : tp.name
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
    return out
end

function _write_fallback_spill_jld2(env::Envelope, spill_path::String)
    mkpath(dirname(spill_path))
    table_map = _serialize_tables_for_spill(env.tables)
    table_names = String[tp.name for tp in env.tables]
    return _with_file_write_lock(spill_path) do
        stage = _stage_path(spill_path; ext = ".spill.jld2")
        try
            _with_jld2_io() do
                _jldopen_write(stage; compress = false) do dst_f
                    dst_f["format_version"] = 2
                    dst_f["spill"] = true
                    dst_f["op"] = env.op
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
                    "op" => env.op,
                    "n_tables" => length(env.tables),
                ),
            )
        finally
            isfile(stage) && try rm(stage; force = true) catch; end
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
        return TablePayload(
            tp.name,
            tp.schema,
            tp.nrows_total,
            tp.nrows_returned,
            tp.truncated || (tp.nrows_returned < tp.nrows_total),
            tp.columns,
        )
    end
    vecs = Tuple(getfield(tp.columns, c)[1:n_keep] for c in cnames)
    new_cols = NamedTuple{cnames}(vecs)
    return TablePayload(
        tp.name,
        tp.schema,
        tp.nrows_total,
        n_keep,
        true,
        new_cols,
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
        env.nodes,
        warnings,
        env.error,
    )
end

"""
    apply_output_budget_spill(env::Envelope, ctx::ExecutionContext; obj=nothing) -> Envelope

Enforce `ctx.max_output_bytes` on successful tabular JSON envelopes. When the rendered
JSON payload fits within budget, `env` is returned untouched without creating any spill
directory. When oversized, the full payload is persisted atomically inside a confined
`.frdc-spill/<agent_id>/` JLD2 archive and replaced inline with a compact digest,
spill `ArtifactPayload`, and actionable narrowing warning guaranteed to fit within budget.
"""
function apply_output_budget_spill(
    env::Envelope,
    ctx::ExecutionContext;
    obj = nothing,
)::Envelope
    budget = ctx.max_output_bytes
    (budget === nothing || budget <= 0) && return env
    (env.status != "ok" || isempty(env.tables)) && return env
    any(a -> a.kind == "spill", env.artifacts) && return env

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
