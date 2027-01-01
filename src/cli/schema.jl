# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _effective_schema_mask(params::Dict{Symbol,Any}, ctx::ExecutionContext)::UInt16
    mask = ctx.pillar_mask
    raw_pillars = get(params, :pillars, nothing)
    if raw_pillars !== nothing && !isempty(strip(String(raw_pillars)))
        mask &= parse_pillar_mask(String(raw_pillars); pointer_path = "/params/pillars")
    end
    return mask
end

function _op_cli_flags_metadata(spec::OpSpec)::Vector{Dict{String,Any}}
    flags = Vector{Dict{String,Any}}(undef, length(spec.params))
    for (i, p) in enumerate(spec.params)
        flags[i] = Dict{String,Any}(
            "name" => string(p.name),
            "flag" => p.cli_flag,
            "type" => string(p.type),
            "required" => p.required,
            "default" => _json_safe_value(p.default),
            "choices" => p.choices,
            "description" => p.description,
        )
    end
    return flags
end

function _format_schema_text(resp::AbstractDict)::String
    depth = get(resp, "depth", nothing)
    if depth == "search"
        return sprint() do io
            q = string(get(resp, "query", ""))
            ms = get(resp, "matches", Any[])
            println(io, "Search results for '", q, "' (", length(ms), " match", length(ms) == 1 ? "" : "es", "):")
            for m in ms
                m isa AbstractDict || continue
                op_id = string(get(m, "op", ""))
                pil = string(get(m, "pillar", ""))
                sc = get(m, "score", 0.0)
                summ = string(get(m, "summary", ""))
                println(io, "  ", rpad(op_id, 34), " [", pil, "] (", sc, ")  ", summ)
            end
            okfs = get(resp, "okf_matches", Any[])
            if okfs isa AbstractVector && !isempty(okfs)
                println(io, "\nOKF concept guides:")
                for om in okfs
                    om isa AbstractDict || continue
                    oid = string(get(om, "id", ""))
                    otitle = string(get(om, "title", ""))
                    osumm = string(get(om, "summary", ""))
                    println(io, "  ", rpad("frdc://okf/" * oid, 40), " ", isempty(otitle) ? osumm : otitle)
                    !isempty(osumm) && !isempty(otitle) && println(io, "      ", osumm)
                end
            end
        end
    elseif depth == "concept"
        return sprint() do io
            cid = string(get(resp, "concept_id", ""))
            title = string(get(resp, "title", cid))
            src = string(get(resp, "source", "catalog"))
            println(io, title, "  [concept: ", cid, ", source: ", src, "]")
            summ = string(get(resp, "summary", ""))
            !isempty(summ) && println(io, summ)
            uri = string(get(resp, "uri", ""))
            !isempty(uri) && println(io, "URI: ", uri)
            ops = get(resp, "ops", Any[])
            if ops isa AbstractVector && !isempty(ops)
                println(io, "\nOperations:")
                for o in ops
                    o isa AbstractDict || continue
                    println(io, "  ", rpad(string(get(o, "op", "")), 34), " [", string(get(o, "role", "")), "]  ", string(get(o, "summary", "")))
                end
            end
            okf = get(resp, "okf", nothing)
            body = okf isa AbstractDict ? string(get(okf, "body_md", "")) : string(get(resp, "body_md", ""))
            if !isempty(strip(body))
                println(io, "\n", strip(body))
            end
        end
    elseif depth == 1 && haskey(resp, "pillar")
        return sprint() do io
            println(io, "Pillar: ", string(get(resp, "pillar", "")), " (", get(resp, "count", 0), " operations):")
            ops = get(resp, "operations", Any[])
            if ops isa AbstractVector
                for entry in ops
                    entry isa AbstractDict || continue
                    println(io, "  ", rpad(string(get(entry, "op", "")), 34), " ", string(get(entry, "summary", "")))
                end
            end
            println(io, "\nRun 'frdc schema --op <op_id>' for flags and JSON Schema.")
        end
    elseif depth == 0 && haskey(resp, "pillars")
        return sprint() do io
            println(io, "frdc ", string(get(resp, "cli_version", "")), " — ", get(resp, "total_ops", 0), " operations")
            println(io, "\nPillars:")
            for p in get(resp, "pillars", Any[])
                p isa AbstractDict || continue
                println(io, "  ", rpad(string(get(p, "pillar", "")), 14), lpad(string(get(p, "count", 0)), 4))
            end
            println(io, "\nDiscovery:")
            println(io, "  frdc schema --pillar <pillar> | frdc schema --op <op_id> | frdc schema --search <query> [--okf] | frdc schema --concept <id>")
        end
    end
    return _render_help_text(resp)
end

"""
    build_schema_response(params::Dict{Symbol,Any}, ctx::ExecutionContext) -> Dict{String,Any}

Progressive 3-depth schema discovery respecting `ctx.pillar_mask` and optional
`--pillars` filter:
- `search`: ranked keyword/tag search via `sqlite_search_query` (plus optional Tier-3 `--okf` guides)
- `concept`: built-in concept graph or optional Tier-3 OKF concept card lookup
- Depth 2 (`op`): full Draft 2020-12 JSON Schema, CLI flags, and tags
- Depth 1 (`pillar`): operations within a single pillar with one-line summaries
- Depth 0 (default): enabled pillars and operation counts
"""
function build_schema_response(
    params::Dict{Symbol,Any},
    ctx::ExecutionContext,
)::Dict{String,Any}
    mask = _effective_schema_mask(params, ctx)

    concept_q = get(params, :concept, nothing)
    if concept_q !== nothing && !isempty(strip(String(concept_q)))
        cid = strip(String(concept_q))
        rec = sqlite_read_concept(cid; pillar_mask = UInt32(mask))
        if get(rec, "found", false) !== true
            throw(FrdcError(
                "data/not-found",
                "Unknown concept '$(cid)'.";
                exit_code = 3,
                retryable = false,
                field = "concept",
                got = cid,
                fix_hint = "Run 'frdc schema --search <query> --okf' to discover valid concept IDs.",
                schema_ref = "frdc://schema/schema",
            ))
        end
        out = copy(rec)
        out["depth"] = "concept"
        return out
    end

    search_q = get(params, :search, nothing)
    if search_q !== nothing && !isempty(strip(String(search_q)))
        lim_raw = get(params, :limit, nothing)
        lim = lim_raw === nothing ? 15 : Int(lim_raw)
        inc_okf = get(params, :okf, false) === true
        if lim <= 0 || ccall(:jl_generating_output, Cint, ()) == Cint(1)
            return Dict{String,Any}(
                "depth" => "search",
                "query" => String(search_q),
                "count" => 0,
                "matches" => Dict{String,Any}[],
            )
        end
        resp = sqlite_search_query(String(search_q); pillar_mask = UInt32(mask), limit = lim, include_okf = inc_okf)
        raw_matches = get(resp, "matches", Any[])
        matches = raw_matches isa AbstractVector ?
            Dict{String,Any}[m isa Dict{String,Any} ? m : Dict{String,Any}(string(k) => v for (k, v) in pairs(m)) for m in raw_matches if m isa AbstractDict] :
            Dict{String,Any}[]
        out = Dict{String,Any}(
            "depth" => "search",
            "query" => String(search_q),
            "count" => length(matches),
            "matches" => matches,
        )
        if haskey(resp, "okf_matches")
            out["okf_matches"] = resp["okf_matches"]
        end
        return out
    end

    op_q = get(params, :op, nothing)
    if op_q !== nothing && !isempty(strip(String(op_q)))
        norm_id = join(split(strip(String(op_q))), ".")
        spec = get_op(norm_id)
        if spec === nothing
            sug = suggest_unknown_op_error(norm_id; pillar_mask = mask, op_context = "schema")
            throw(FrdcError(
                "usage/unknown-op",
                "Unknown operation '$(op_q)'.";
                exit_code = 2,
                retryable = sug.retryable,
                fixable_by_args = sug.fixable_by_args,
                field = "op",
                got = String(op_q),
                fix_hint = sug.fix_hint,
                suggested_patch = sug.suggested_patch,
                schema_ref = "frdc://schema/schema",
            ))
        end
        if !pillar_enabled(spec.pillar, mask)
            throw(FrdcError(
                "usage/pillar-denied",
                "Operation '$(spec.id)' belongs to disabled pillar '$(spec.pillar)'.";
                exit_code = 2,
                retryable = false,
                field = "op",
                got = spec.id,
                fix_hint = "Enable pillar '$(spec.pillar)' when starting the session (e.g. 'frdc serve --pillars all' or include '$(spec.pillar)').",
            ))
        end
        return Dict{String,Any}(
            "depth" => 2,
            "op" => spec.id,
            "path" => spec.path,
            "pillar" => string(spec.pillar),
            "summary" => spec.summary,
            "tags" => spec.tags,
            "accepts_handle" => spec.accepts_handle,
            "produces_handle" => spec.produces_handle,
            "supports_plot" => spec.supports_plot,
            "upstream_fn" => spec.upstream_fn === nothing ? nothing : string(spec.upstream_fn),
            "cli_flags" => _op_cli_flags_metadata(spec),
            "json_schema" => op_json_schema(spec),
        )
    end

    pillar_q = get(params, :pillar, nothing)
    if pillar_q !== nothing && !isempty(strip(String(pillar_q)))
        psym = Symbol(lowercase(strip(String(pillar_q))))
        if !haskey(PILLAR_BITS, psym)
            valid = join(string.(PILLAR_ORDER), ", ") * ", control"
            all_pillars = vcat(String[string(p) for p in PILLAR_ORDER], String["control"])
            nearest = _nearest_candidate(string(psym), all_pillars)
            patch = nearest === nothing ? nothing : Dict{String,Any}[
                Dict{String,Any}("op" => "replace", "path" => "/params/pillar", "value" => nearest),
            ]
            throw(FrdcError(
                "usage/invalid-pillar",
                "Unknown pillar '$(pillar_q)'.";
                exit_code = 2,
                retryable = true,
                field = "pillar",
                expected = valid,
                got = String(pillar_q),
                fix_hint = nearest === nothing ?
                    "Valid pillars: $(valid)." :
                    "Did you mean '$(nearest)'? Valid pillars: $(valid).",
                suggested_patch = patch,
                schema_ref = "frdc://schema/schema",
            ))
        end
        if !pillar_enabled(psym, mask)
            throw(FrdcError(
                "usage/pillar-denied",
                "Pillar '$(psym)' is disabled in the active pillar mask.";
                exit_code = 2,
                retryable = false,
                field = "pillar",
                got = string(psym),
                fix_hint = "Pillar '$(psym)' is excluded by the active session pillar mask; restart with 'frdc serve --pillars all' (or include '$(psym)'). 'frdc schema --pillars' only narrows the active mask.",
            ))
        end
        ops = list_ops(; pillar_mask = mask, pillar = psym)
        entries = Vector{Dict{String,Any}}(undef, length(ops))
        for (i, s) in enumerate(ops)
            entries[i] = Dict{String,Any}(
                "op" => s.id,
                "path" => s.path,
                "summary" => s.summary,
                "tags" => s.tags,
                "accepts_handle" => s.accepts_handle,
                "produces_handle" => s.produces_handle,
                "supports_plot" => s.supports_plot,
            )
        end
        return Dict{String,Any}(
            "depth" => 1,
            "pillar" => string(psym),
            "count" => length(entries),
            "operations" => entries,
        )
    end

    # Depth 0: enabled pillars + counts
    all_visible = list_ops(; pillar_mask = mask)
    counts = Dict{Symbol,Int}()
    for s in all_visible
        counts[s.pillar] = get(counts, s.pillar, 0) + 1
    end

    pillar_rows = Dict{String,Any}[]
    for p in mask_to_pillars(mask)
        push!(pillar_rows, Dict{String,Any}(
            "pillar" => string(p),
            "count" => get(counts, p, 0),
        ))
    end
    if pillar_enabled(:control, mask) && get(counts, :control, 0) > 0
        push!(pillar_rows, Dict{String,Any}(
            "pillar" => "control",
            "count" => counts[:control],
        ))
    end

    return Dict{String,Any}(
        "depth" => 0,
        "cli_version" => FRDC_VERSION,
        "total_ops" => length(all_visible),
        "pillars" => pillar_rows,
        "next_hints" => Dict{String,Any}(
            "inspect_pillar" => "frdc schema --pillar <pillar>",
            "inspect_op" => "frdc schema --op <op_id>",
            "search" => "frdc schema --search <query>",
        ),
    )
end
