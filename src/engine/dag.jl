# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _dag_materialize(x)
    if x isa AbstractDict
        d = Dict{String,Any}()
        for (k, v) in pairs(x)
            d[string(k)] = _dag_materialize(v)
        end
        return d
    elseif x isa AbstractVector
        return Any[_dag_materialize(el) for el in x]
    end
    return x
end

function _dag_usage_err(code::String, msg::String; field=nothing, expected=nothing, got=nothing, fix_hint=nothing)
    throw(FrdcError(code, msg; exit_code=2, retryable=true, field=field, expected=expected, got=got, fix_hint=fix_hint))
end

"""
    parse_dag_spec(raw) -> Dict{String,Any}

Parse and structurally normalize a DAG specification from a dictionary, inline JSON
string, or `@file.json` path. Throws `FrdcError("usage/invalid-dag", ...)` on syntax
or schema errors.
"""
function parse_dag_spec(raw)::Dict{String,Any}
    parsed = if raw isa AbstractDict
        _dag_materialize(raw)
    elseif raw isa AbstractString
        s = strip(String(raw))
        isempty(s) && _dag_usage_err(
            "usage/invalid-dag", "DAG specification cannot be empty.";
            field="spec", expected="JSON object with 'nodes' array", got="empty string",
            fix_hint="Pass a JSON DAG object inline, via @pipeline.json, or on stdin.",
        )
        json_text = if startswith(s, "@")
            fpath = resolve_confined_path(strip(s[2:end]), current_ctx())
            isfile(fpath) || throw(FrdcError(
                "data/io-error", "DAG specification file not found: '$(fpath)'.";
                exit_code=3, field="spec", got=fpath, fix_hint="Verify the file path exists and is readable.",
            ))
            read(fpath, String)
        else
            s
        end
        try
            _dag_materialize(JSON3.read(json_text))
        catch ex
            _dag_usage_err(
                "usage/invalid-dag", "Failed to parse DAG JSON: " * sprint(showerror, ex);
                field="spec", expected="valid RFC-8259 JSON object",
                fix_hint="Verify JSON syntax against schema/dag-v2.json.",
            )
        end
    else
        _dag_usage_err(
            "usage/invalid-dag", "Unsupported DAG specification type: $(human_json_type(raw)).";
            field="spec", expected="JSON object or JSON string", got=human_json_type(raw),
        )
    end

    parsed isa Dict{String,Any} || _dag_usage_err(
        "usage/invalid-dag", "DAG specification root must be a JSON object.";
        field="spec", expected="object", got=human_json_type(parsed),
    )

    for ver_key in ("schema_version", "dag_version")
        if haskey(parsed, ver_key) && parsed[ver_key] !== nothing
            v = parsed[ver_key]
            (v isa Integer && Int(v) == 2) || _dag_usage_err(
                "usage/invalid-dag", "Unsupported DAG $(ver_key) '$(v)'; expected 2.";
                field=ver_key, expected="2", got=string(v),
            )
        end
    end

    on_err = get(parsed, "on_error", "fail_fast")
    if !(on_err isa AbstractString) || !(String(on_err) in ("fail_fast", "continue_independent"))
        _dag_usage_err(
            "usage/invalid-dag", "Invalid DAG on_error policy '$(on_err)'.";
            field="on_error", expected="fail_fast, continue_independent", got=string(on_err),
            fix_hint="Set on_error to 'fail_fast' or 'continue_independent'.",
        )
    end
    parsed["on_error"] = String(on_err)

    if haskey(parsed, "seed") && parsed["seed"] !== nothing
        sv = parsed["seed"]
        if sv isa Bool || !(sv isa Integer)
            _dag_usage_err(
                "usage/invalid-dag", "Invalid DAG 'seed' value '$(sv)'; expected integer or null.";
                field = "seed", expected = "integer or null", got = string(sv),
                fix_hint = "Pass an integer seed (e.g. 42) or null.",
            )
        end
        parsed["seed"] = _normalize_seed(sv)
    end

    nodes_raw = get(parsed, "nodes", nothing)
    (nodes_raw isa AbstractVector && !isempty(nodes_raw)) || _dag_usage_err(
        "usage/invalid-dag", "DAG specification must include a non-empty 'nodes' array.";
        field="nodes", expected="non-empty array of node objects",
        got=nodes_raw === nothing ? "missing" : human_json_type(nodes_raw),
    )

    norm_nodes = Vector{Dict{String,Any}}(undef, length(nodes_raw))
    for (i, n) in enumerate(nodes_raw)
        n isa AbstractDict || _dag_usage_err(
            "usage/invalid-dag", "DAG node at index $(i) must be an object.";
            field="nodes[$(i)]", expected="object", got=human_json_type(n),
        )
        norm_nodes[i] = _dag_materialize(n)
    end
    parsed["nodes"] = norm_nodes
    return parsed
end

function _extract_arena_refs!(refs::Set{String}, val)::Nothing
    if val isa AbstractString
        s = String(val)
        if startswith(s, "\$") && ncodeunits(s) >= 2
            body = s[2:end]
            dot_idx = findfirst('.', body)
            base_id = dot_idx === nothing ? body : body[1:prevind(body, dot_idx)]
            !isempty(base_id) && push!(refs, String(base_id))
        end
    elseif val isa AbstractDict
        for v in values(val)
            _extract_arena_refs!(refs, v)
        end
    elseif val isa AbstractVector
        for el in val
            _extract_arena_refs!(refs, el)
        end
    end
    return nothing
end

function _node_dependencies(node::Dict{String,Any})::Vector{String}
    refs = Set{String}()
    dep_list = get(node, "depends_on", nothing)
    if dep_list !== nothing
        dep_list isa AbstractVector || _dag_usage_err(
            "usage/invalid-dag", "Node '$(get(node, "id", ""))' field 'depends_on' must be an array.";
            field="depends_on", expected="array of strings", got=human_json_type(dep_list),
        )
        for d in dep_list
            (d isa AbstractString && !isempty(strip(String(d)))) || _dag_usage_err(
                "usage/invalid-dag", "Invalid dependency entry '$(d)' in 'depends_on'.";
                field="depends_on", got=string(d),
            )
            push!(refs, strip(String(d)))
        end
    end
    params = get(node, "params", nothing)
    params !== nothing && _extract_arena_refs!(refs, params)
    return sort!(collect(refs))
end

"""
    validate_dag(spec::AbstractDict, ctx::ExecutionContext=current_ctx()) -> Vector{Vector{Dict{String,Any}}}

Validate all DAG operations, pillar permissions, `\$step_id` references, persist paths,
and acyclicity via Kahn's topological sort. Returns ordered execution waves of
mutually independent nodes.
"""
function validate_dag(
    spec::AbstractDict,
    ctx::ExecutionContext = current_ctx(),
)::Vector{Vector{Dict{String,Any}}}
    norm = parse_dag_spec(spec)
    nodes = norm["nodes"]::Vector{Dict{String,Any}}
    if !ctx.unsafe_allow_heavy && length(nodes) > _HARD_CAP_DAG_NODES
        throw(FrdcError(
            "usage/resource-limit-exceeded",
            "DAG contains $(length(nodes)) nodes, exceeding hard cap of $(_HARD_CAP_DAG_NODES).";
            exit_code = 2,
            retryable = true,
            field = "nodes",
            expected = "<= $(_HARD_CAP_DAG_NODES) nodes",
            got = "$(length(nodes)) nodes",
            fix_hint = "Reduce DAG to <= $(_HARD_CAP_DAG_NODES) nodes or pass --unsafe-allow-heavy to bypass.",
            schema_ref = _schema_ref_for("run"),
        ))
    end
    node_by_id = Dict{String,Dict{String,Any}}()
    index_by_id = Dict{String,Int}()

    for (idx, node) in enumerate(nodes)
        nid_raw = get(node, "id", nothing)
        (nid_raw isa AbstractString && !isempty(strip(String(nid_raw)))) || _dag_usage_err(
            "usage/invalid-dag", "DAG node at index $(idx) requires a non-empty string 'id'.";
            field="nodes[$(idx)].id",
        )
        nid = String(strip(String(nid_raw)))
        contains(nid, '.') && _dag_usage_err(
            "usage/invalid-dag",
            "DAG node id '$(nid)' cannot contain '.'; use '_' or '-' so '\$step.field' references are unambiguous.";
            field = "nodes[$(idx)].id", got = nid,
            fix_hint = "Rename node '$(nid)' using '_' or '-' instead of '.'.",
        )
        node["id"] = nid
        haskey(node_by_id, nid) && _dag_usage_err(
            "usage/dag-duplicate-id", "Duplicate DAG node id '$(nid)'.";
            field="nodes[$(idx)].id", got=nid, fix_hint="Assign a unique 'id' to every node.",
        )

        op_raw = get(node, "op", nothing)
        (op_raw isa AbstractString && !isempty(strip(String(op_raw)))) || _dag_usage_err(
            "usage/invalid-dag", "DAG node '$(nid)' requires a non-empty string 'op'.";
            field="nodes.$(nid).op",
        )
        op_id = String(strip(String(op_raw)))
        node["op"] = op_id

        op_spec = get_op(op_id)
        op_spec === nothing && _dag_usage_err(
            "usage/unknown-op", "Unknown DAG operation '$(op_id)' in node '$(nid)'.";
            field="nodes.$(nid).op", got=op_id,
            fix_hint="Run 'frdc schema' to discover valid canonical operation IDs.",
        )
        if !pillar_enabled(op_spec.pillar, ctx.pillar_mask)
            throw(FrdcError(
                "usage/pillar-denied",
                "DAG node '$(nid)' operation '$(op_id)' belongs to disabled pillar '$(op_spec.pillar)'.";
                exit_code=2, retryable=false, field="nodes.$(nid).op", got=op_id,
                fix_hint="Enable pillar '$(op_spec.pillar)' when starting the session (e.g. 'frdc serve --pillars all' or include '$(op_spec.pillar)').",
            ))
        end

        params_raw = get(node, "params", Dict{String,Any}())
        params_raw isa AbstractDict || _dag_usage_err(
            "usage/invalid-dag", "DAG node '$(nid)' field 'params' must be an object.";
            field="nodes.$(nid).params", expected="object", got=human_json_type(params_raw),
        )
        node["params"] = _dag_materialize(params_raw)

        persist_raw = get(node, "persist", nothing)
        if persist_raw !== nothing
            (persist_raw isa AbstractString && !isempty(strip(String(persist_raw)))) || _dag_usage_err(
                "usage/invalid-dag", "DAG node '$(nid)' field 'persist' must be a handle path string.";
                field="nodes.$(nid).persist",
            )
            href = parse_handle_ref(String(persist_raw))
            href.is_arena && _dag_usage_err(
                "usage/invalid-dag", "DAG node '$(nid)' cannot persist to arena reference '$(persist_raw)'.";
                field="nodes.$(nid).persist", got=String(persist_raw),
                fix_hint="Use a .jld2 file path or workspace.jld2#key bundle path.",
            )
            resolve_confined_path(href.path, ctx)
        end

        node_by_id[nid] = node
        index_by_id[nid] = idx
    end

    in_degree = Dict{String,Int}(nid => 0 for nid in keys(node_by_id))
    dependents = Dict{String,Vector{String}}(nid => String[] for nid in keys(node_by_id))

    for node in nodes
        nid = node["id"]::String
        for dep in _node_dependencies(node)
            dep == nid && _dag_usage_err(
                "usage/dag-cycle", "DAG node '$(nid)' cannot depend on itself.";
                field="nodes.$(nid)", got=nid, fix_hint="Remove self-reference '\$$(nid)'.",
            )
            haskey(node_by_id, dep) || _dag_usage_err(
                "usage/dag-ref", "DAG node '$(nid)' references unknown step '\$$(dep)'.";
                field="nodes.$(nid)", got="\$" * dep,
                fix_hint="Declare node '$(dep)' before referencing it in '$(nid)'.",
            )
            in_degree[nid] += 1
            push!(dependents[dep], nid)
        end
    end

    waves = Vector{Vector{Dict{String,Any}}}()
    ready = sort!(String[nid for (nid, deg) in in_degree if deg == 0]; by = id -> index_by_id[id])
    processed = 0

    while !isempty(ready)
        push!(waves, Dict{String,Any}[node_by_id[nid] for nid in ready])
        processed += length(ready)
        next_ready = String[]
        for nid in ready, child in dependents[nid]
            in_degree[child] -= 1
            in_degree[child] == 0 && push!(next_ready, child)
        end
        sort!(next_ready; by = id -> index_by_id[id])
        ready = next_ready
    end

    if processed < length(nodes)
        cycle_ids = sort!(String[nid for (nid, deg) in in_degree if deg > 0]; by = id -> index_by_id[id])
        _dag_usage_err(
            "usage/dag-cycle", "Cycle detected in DAG involving nodes: " * join(cycle_ids, ", ") * ".";
            field="nodes", got=join(cycle_ids, ", "),
            fix_hint="Remove circular dependencies so the pipeline forms a directed acyclic graph.",
        )
    end
    return waves
end

function _resolve_arena_value(val, arena::ObjectArena)
    if val isa AbstractString
        s = String(val)
        if startswith(s, "\$") && ncodeunits(s) >= 2
            body = s[2:end]
            dot_idx = findfirst('.', body)
            dot_idx === nothing && return arena_get(arena, body)
            base_id = body[1:prevind(body, dot_idx)]
            cur = arena_get(arena, base_id)
            for seg in split(body[nextind(body, dot_idx):end], ".")
                if cur isa AbstractDict
                    if haskey(cur, seg)
                        cur = cur[seg]
                    elseif haskey(cur, Symbol(seg))
                        cur = cur[Symbol(seg)]
                    else
                        _dag_usage_err("usage/dag-ref", "Field '$(seg)' not found on '\$$(base_id)'."; field=s, got=seg)
                    end
                else
                    sym = Symbol(seg)
                    hasproperty(cur, sym) || _dag_usage_err(
                        "usage/dag-ref", "Property '$(seg)' not found on '\$$(base_id)'."; field=s, got=seg,
                    )
                    cur = getproperty(cur, sym)
                end
            end
            return cur
        end
        return s
    elseif val isa AbstractDict
        return Dict{String,Any}(string(k) => _resolve_arena_value(v, arena) for (k, v) in pairs(val))
    elseif val isa AbstractVector
        return Any[_resolve_arena_value(el, arena) for el in val]
    end
    return val
end

_is_bare_arena_ref(v)::Bool =
    v isa AbstractString && startswith(v, "\$") && ncodeunits(v) >= 2 && !contains(v[2:end], ".")

_is_dotted_arena_ref(v)::Bool =
    v isa AbstractString && startswith(v, "\$") && ncodeunits(v) >= 2 && contains(v[2:end], ".")

function _stash_arena_field!(
    arena::ObjectArena,
    node_id::String,
    key::String,
    val,
    temp_keys::Union{Nothing,Vector{String}},
)::String
    slot = "__dag_field_$(node_id)_$(key)"
    if temp_keys !== nothing
        n_dup = count(==(slot), temp_keys)
        n_dup > 0 && (slot *= "_" * string(n_dup + 1))
        push!(temp_keys, slot)
    end
    arena_put!(arena, slot, val, 1)
    return "\$" * slot
end

function _resolve_node_params(
    spec::OpSpec,
    raw_params::Dict{String,Any},
    arena::ObjectArena;
    node_id::String = "node",
    temp_keys::Union{Nothing,Vector{String}} = nothing,
)::Dict{String,Any}
    ptype_by_key = Dict{String,Symbol}()
    for p in spec.params
        sname = string(p.name)
        ptype_by_key[sname] = p.type
        ptype_by_key[replace(sname, "_" => "-")] = p.type
        ptype_by_key[lstrip(p.cli_flag, '-')] = p.type
    end
    resolved = Dict{String,Any}()
    for (k, v) in pairs(raw_params)
        ks = String(k)
        pt = get(ptype_by_key, ks, :any)
        if pt in (:handle, :path, :handle_or_json) && _is_bare_arena_ref(v)
            ref_id = String(v)[2:end]
            av = arena_get(arena, ref_id)
            if pt === :path
                resolved[ks] = av isa AbstractString ? String(av) : String(v)
            elseif av isa MEM.TimeSeriesData && arena_refcount(arena, ref_id) > 1
                # Copy-on-write guard for mutable TimeSeriesData shared across >=2 DAG consumers (MEM220-06).
                resolved[ks] = _stash_arena_field!(arena, node_id, ks, deepcopy(av), temp_keys)
            else
                resolved[ks] = String(v)
            end
        elseif pt in (:handle, :path, :handle_or_json) && _is_dotted_arena_ref(v)
            val = _resolve_arena_value(v, arena)
            if val isa AbstractString || (pt === :handle_or_json && val isa AbstractDict)
                resolved[ks] = val
            else
                resolved[ks] = _stash_arena_field!(arena, node_id, ks, val, temp_keys)
            end
        elseif pt == :array_string && v isa AbstractVector
            arr = Any[]
            for (j, el) in enumerate(v)
                if _is_bare_arena_ref(el)
                    av = arena_get(arena, String(el)[2:end])
                    push!(arr, av isa AbstractString ? String(av) : String(el))
                elseif _is_dotted_arena_ref(el)
                    val = _resolve_arena_value(el, arena)
                    push!(arr, val isa AbstractString ? String(val) : _stash_arena_field!(arena, node_id, "$(ks)_$(j)", val, temp_keys))
                else
                    push!(arr, _resolve_arena_value(el, arena))
                end
            end
            resolved[ks] = arr
        else
            resolved[ks] = _resolve_arena_value(v, arena)
        end
    end
    return resolved
end

function _artifact_payload_to_dict(a::ArtifactPayload)::Dict{String,Any}
    return Dict{String,Any}(
        "kind" => a.kind, "format" => a.format, "path" => a.path, "key" => a.key,
        "mime_type" => a.mime_type, "bytes" => a.bytes, "sha256" => a.sha256, "meta" => a.meta,
    )
end

function _table_payload_to_dict(tp::TablePayload, layout::Symbol)::Dict{String,Any}
    d = Dict{String,Any}(
        "name" => tp.name, "layout" => string(layout), "schema" => tp.schema,
        "nrows_total" => tp.nrows_total, "nrows_returned" => tp.nrows_returned, "truncated" => tp.truncated,
    )
    (tp.conf_level !== nothing && isfinite(tp.conf_level) && 0.0 < tp.conf_level < 1.0) && (d["conf_level"] = tp.conf_level)
    (tp.band_type !== nothing && !isempty(tp.band_type)) && (d["band_type"] = tp.band_type)
    (tp.crit_value !== nothing && isfinite(tp.crit_value)) && (d["crit_value"] = tp.crit_value)
    nf = _collect_table_nonfinite(tp.columns, tp.nrows_returned)
    !isempty(nf) && (d["nonfinite"] = nf)
    if layout == :rows
        cnames = keys(tp.columns)
        d["rows"] = Vector{Any}[Any[getfield(tp.columns, c)[r] for c in cnames] for r in 1:tp.nrows_returned]
    else
        d["columns"] = Dict{String,Any}(string(k) => collect(v) for (k, v) in pairs(tp.columns))
    end
    return d
end

function _run_dag_node(
    node::Dict{String,Any},
    dag_seed::UInt64,
    ctx::ExecutionContext,
    dag_cancel::CancellationToken,
    on_error::String,
    consumer_refs::Int,
)
    nid = node["id"]::String
    op_id = node["op"]::String
    node_ctx = child_context(
        ctx;
        request_id = ctx.request_id * ":" * nid,
        seed = hash(dag_seed, hash(nid)),
        cancel = dag_cancel,
        arena = ctx.arena,
    )

    temp_keys = String[]
    try
        check_cancelled!(ctx.cancel)
        check_cancelled!(dag_cancel)

        spec = get_op(op_id)
        resolved = _resolve_node_params(spec, node["params"]::Dict{String,Any}, node_ctx.arena; node_id = nid, temp_keys = temp_keys)
        params = coerce_and_validate_params(spec, resolved)
        check_preflight_guardrails!(spec, params, node_ctx)

        raw_result = with_execution_context(node_ctx) do
            with_compute_slot() do
                check_cancelled!(ctx.cancel)
                check_cancelled!(dag_cancel)
                return spec.handler(params, node_ctx)
            end
        end

        obj = raw_result
        node_reports = Dict{String,String}()
        node_artifacts = ArtifactPayload[]
        node_warnings = String[]
        repro_manifest = nothing
        req_conf = get(params, :conf_level, nothing)
        req_conf_f = (req_conf isa Real && !(req_conf isa Bool)) ? Float64(req_conf) : nothing

        if raw_result isa HandlerResult
            obj = raw_result.value
            node_reports = copy(raw_result.reports)
            node_artifacts = copy(raw_result.artifacts)
            node_warnings = copy(raw_result.warnings)
            repro_manifest = raw_result.repro_manifest
        end

        consumer_refs > 0 && arena_put!(ctx.arena, nid, obj, consumer_refs)

        persist_raw = get(node, "persist", nothing)
        if persist_raw !== nothing
            push!(node_artifacts, save_handle(obj, String(persist_raw); ctx = node_ctx))
        end

        report_raw = get(node, "report", nothing)
        if report_raw !== nothing && report_raw !== false
            is_rd = report_raw isa AbstractDict
            backend = is_rd ? Symbol(lowercase(String(get(report_raw, "backend", "text")))) :
                (report_raw isa AbstractString ? Symbol(lowercase(String(report_raw))) : :text)
            rep_text, rep_warns = with_execution_context(node_ctx) do
                is_rd ? render_report(obj; backend = backend, conf_level = haskey(report_raw, "conf_level") ? report_raw["conf_level"] : req_conf_f,
                    repro = get(report_raw, "repro", nothing), max_rows = get(report_raw, "max_rows", nothing)) :
                    render_report(obj; backend = backend, conf_level = req_conf_f)
            end
            node_reports[string(backend)] = rep_text
            _append_unique_warnings!(node_warnings, rep_warns)
        end

        plot_raw = get(node, "plot", nothing)
        if plot_raw !== nothing && plot_raw !== false
            if plot_raw isa AbstractString
                push!(node_artifacts, export_plot(obj, String(plot_raw); ctx = node_ctx))
            elseif plot_raw isa AbstractDict
                out_p = String(get(plot_raw, "out", get(plot_raw, "path", "")))
                theme = Symbol(lowercase(String(get(plot_raw, "theme", "default"))))
                push!(node_artifacts, export_plot(
                    obj, out_p;
                    ctx = node_ctx, theme = theme,
                    var = get(plot_raw, "var", nothing), shock = get(plot_raw, "shock", nothing),
                    vars = get(plot_raw, "vars", nothing), var_labels = get(plot_raw, "var_labels", nothing),
                    view = get(plot_raw, "view", nothing),
                    width = get(plot_raw, "width", nothing), height = get(plot_raw, "height", nothing),
                    dpi = get(plot_raw, "dpi", nothing), title = get(plot_raw, "title", nothing),
                ))
            end
        end

        emit_raw = get(node, "emit", true)
        do_emit = emit_raw !== false
        rec = Dict{String,Any}(
            "op" => op_id,
            "status" => "ok",
            "elapsed_ms" => elapsed_ms(node_ctx),
            "emitted" => do_emit,
        )

        emit_stderr = ""
        if do_emit
            is_d = emit_raw isa AbstractDict
            emit_detail = is_d && haskey(emit_raw, "detail") ?
                Symbol(lowercase(String(emit_raw["detail"]))) : node_ctx.detail
            emit_layout = is_d && haskey(emit_raw, "table_layout") ?
                Symbol(lowercase(String(emit_raw["table_layout"]))) : node_ctx.table_layout
            emit_ctx = (emit_detail == node_ctx.detail && emit_layout == node_ctx.table_layout) ?
                node_ctx : child_context(node_ctx; detail = emit_detail, table_layout = emit_layout)
            node_env = with_execution_context(emit_ctx) do
                ok_envelope(
                    op_id, obj, emit_ctx;
                    reports = node_reports, artifacts = node_artifacts, warnings = node_warnings,
                    view = is_d ? get(emit_raw, "view", nothing) : nothing,
                    select = is_d ? get(emit_raw, "select", nothing) : nothing,
                    horizons = is_d ? get(emit_raw, "horizons", nothing) : nothing,
                    shocks = is_d ? get(emit_raw, "shocks", nothing) : nothing,
                    vars = is_d ? get(emit_raw, "vars", nothing) : nothing,
                    max_rows = is_d ? get(emit_raw, "max_rows", nothing) : nothing,
                    repro_manifest = repro_manifest,
                    conf_level = (is_d && haskey(emit_raw, "conf_level")) ? emit_raw["conf_level"] : req_conf_f,
                )
            end
            if emit_ctx !== node_ctx
                _append_unique_warnings!(node_warnings, take_warnings!(emit_ctx))
                emit_stderr = take_stderr_string!(emit_ctx)
            end
            rec["tables"] = Dict{String,Any}[_table_payload_to_dict(tp, emit_layout) for tp in node_env.tables]
        end

        _append_unique_warnings!(node_warnings, take_warnings!(node_ctx))
        !isempty(node_reports) && (rec["reports"] = node_reports)
        !isempty(node_warnings) && (rec["warnings"] = node_warnings)
        !isempty(node_artifacts) && (rec["artifacts"] = Dict{String,Any}[_artifact_payload_to_dict(a) for a in node_artifacts])
        node_stderr = take_stderr_string!(node_ctx)
        !isempty(emit_stderr) && (node_stderr *= emit_stderr)
        return (id = nid, ok = true, record = rec, artifacts = node_artifacts,
                reports = node_reports, warnings = node_warnings, stderr_text = node_stderr, err = nothing)
    catch ex
        err = map_exception(ex; op = op_id)
        on_error == "fail_fast" && cancel!(dag_cancel, "DAG fail_fast triggered by node '$(nid)'")
        err_warns = try take_warnings!(node_ctx) catch; String[] end
        rec = Dict{String,Any}(
            "op" => op_id,
            "status" => "error",
            "elapsed_ms" => elapsed_ms(node_ctx),
            "emitted" => false,
            "error" => error_to_dict(err),
        )
        !isempty(err_warns) && (rec["warnings"] = err_warns)
        node_stderr = try take_stderr_string!(node_ctx) catch; "" end
        return (id = nid, ok = false, record = rec, artifacts = ArtifactPayload[],
                reports = Dict{String,String}(), warnings = err_warns, stderr_text = node_stderr, err = err)
    finally
        for tk in temp_keys
            arena_release!(node_ctx.arena, tk)
        end
    end
end

"""
    execute_dag(spec::AbstractDict, ctx::ExecutionContext=current_ctx()) -> Envelope

Validate and execute a multi-step DAG specification in topological waves. Independent
nodes within a wave execute concurrently with deterministic per-node `Xoshiro` seeds,
zero-copy `ObjectArena` reference passing, explicit checkpoint persistence, and
configurable `fail_fast` or `continue_independent` error handling.
"""
function execute_dag(
    spec::AbstractDict,
    ctx::ExecutionContext = current_ctx(),
)::Envelope
    norm = parse_dag_spec(spec)
    run_spec = get_op("run")
    run_spec !== nothing && check_preflight_guardrails!(run_spec, Dict{Symbol,Any}(:spec => norm), ctx)
    waves = validate_dag(norm, ctx)
    nodes = norm["nodes"]::Vector{Dict{String,Any}}
    on_error = norm["on_error"]::String

    seed_raw = get(norm, "seed", nothing)
    dag_seed = seed_raw === nothing ? ctx.seed : (seed_raw isa UInt64 ? seed_raw : _normalize_seed(seed_raw))

    defaults_raw = get(norm, "defaults", nothing)
    eff_ctx = if defaults_raw isa AbstractDict
        d_layout = haskey(defaults_raw, "table_layout") ?
            Symbol(lowercase(String(defaults_raw["table_layout"]))) : ctx.table_layout
        d_detail = haskey(defaults_raw, "detail") ?
            Symbol(lowercase(String(defaults_raw["detail"]))) : ctx.detail
        d_format = haskey(defaults_raw, "format") ?
            Symbol(lowercase(String(defaults_raw["format"]))) : ctx.format
        d_prec = if haskey(defaults_raw, "wire_precision")
            wp = defaults_raw["wire_precision"]
            wp isa Integer ? Int(wp) : nothing
        else
            ctx.wire_precision
        end
        child_context(
            ctx; seed = dag_seed, table_layout = d_layout, detail = d_detail,
            format = d_format, wire_precision = d_prec,
        )
    else
        ctx
    end

    deps_of = Dict{String,Vector{String}}()
    consumer_count = Dict{String,Int}(n["id"]::String => 0 for n in nodes)
    for n in nodes
        nid = n["id"]::String
        deps = _node_dependencies(n)
        deps_of[nid] = deps
        for d in deps
            consumer_count[d] += 1
        end
    end

    dag_cancel = CancellationToken()
    failed_ids = Set{String}()
    node_records = Dict{String,Any}()
    all_artifacts = ArtifactPayload[]
    all_reports = Dict{String,String}()
    all_warnings = String[]
    first_err::Union{Nothing,FrdcError} = nothing
    succeeded_count = 0
    failed_count = 0

    for wave in waves
        runnable = Dict{String,Any}[]
        for n in wave
            nid = n["id"]::String
            deps = deps_of[nid]
            upstream_failed = any(d -> d in failed_ids, deps)
            halted = (on_error == "fail_fast" && first_err !== nothing) ||
                is_cancelled(ctx.cancel) || is_cancelled(dag_cancel)
            if upstream_failed || halted
                push!(failed_ids, nid)
                node_records[nid] = Dict{String,Any}(
                    "op" => n["op"]::String, "status" => "skipped",
                    "elapsed_ms" => 0.0, "emitted" => false,
                )
                for d in deps
                    arena_release!(ctx.arena, d)
                end
            else
                push!(runnable, n)
            end
        end

        isempty(runnable) && continue

        outcomes = if length(runnable) == 1
            n = runnable[1]
            [_run_dag_node(n, dag_seed, eff_ctx, dag_cancel, on_error, consumer_count[n["id"]::String])]
        else
            wave_cap = min(max(1, Threads.nthreads(:default)), length(runnable))
            wave_sem = Base.Semaphore(wave_cap)
            tasks = Vector{Task}(undef, length(runnable))
            n_spawned = 0
            try
                for (i, n) in enumerate(runnable)
                    Base.acquire(wave_sem)
                    crefs = consumer_count[n["id"]::String]
                    try
                        tasks[i] = Threads.@spawn begin
                            try
                                _run_dag_node(n, dag_seed, eff_ctx, dag_cancel, on_error, crefs)
                            finally
                                Base.release(wave_sem)
                            end
                        end
                    catch
                        Base.release(wave_sem)
                        rethrow()
                    end
                    n_spawned = i
                end
            finally
                if n_spawned < length(runnable)
                    for j in 1:n_spawned
                        try
                            wait(tasks[j])
                        catch
                        end
                    end
                end
            end
            [fetch(t) for t in tasks]
        end

        for n in runnable, d in deps_of[n["id"]::String]
            arena_release!(ctx.arena, d)
        end

        for out in outcomes
            if !isempty(out.stderr_text)
                lock(_stderr_lock_for(ctx.stderr_io)) do
                    write(ctx.stderr_io, out.stderr_text)
                end
            end
            node_records[out.id] = out.record
            append!(all_artifacts, out.artifacts)
            for (rk, rv) in pairs(out.reports)
                all_reports[out.id * ":" * rk] = rv
            end
            _append_unique_warnings!(all_warnings, out.warnings)
            if out.ok
                succeeded_count += 1
            else
                failed_count += 1
                push!(failed_ids, out.id)
                first_err === nothing && (first_err = out.err)
            end
        end
    end

    overall_status = failed_count == 0 ? "ok" : (succeeded_count > 0 ? "partial" : "error")
    seed_meta = dag_seed <= UInt64(typemax(Int64)) ? Int64(dag_seed) : dag_seed
    meta = Dict{String,Any}(
        "cli_version" => FRDC_VERSION,
        "mems_version" => MEMS_VERSION,
        "julia_version" => string(VERSION),
        "request_id" => ctx.request_id,
        "elapsed_ms" => elapsed_ms(ctx),
        "seed" => seed_meta,
        "table_layout" => string(eff_ctx.table_layout),
        "detail" => string(eff_ctx.detail),
        "wire_precision" => eff_ctx.wire_precision === nothing ? "exact" : eff_ctx.wire_precision,
        "waves" => length(waves),
        "nodes_total" => length(nodes),
        "nodes_succeeded" => succeeded_count,
        "nodes_failed" => failed_count,
    )

    _append_unique_warnings!(all_warnings, take_warnings!(ctx))
    return Envelope(
        2, "dag", overall_status, "run", meta, TablePayload[],
        all_reports, all_artifacts, node_records, all_warnings, first_err,
    )
end
