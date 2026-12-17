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

"""
    build_schema_response(params::Dict{Symbol,Any}, ctx::ExecutionContext) -> Dict{String,Any}

Progressive 3-depth schema discovery respecting `ctx.pillar_mask` and optional
`--pillars` filter:
- `search`: ranked keyword/tag search via `search_ops`
- Depth 2 (`op`): full Draft 2020-12 JSON Schema, CLI flags, and tags
- Depth 1 (`pillar`): operations within a single pillar with one-line summaries
- Depth 0 (default): enabled pillars and operation counts
"""
function build_schema_response(
    params::Dict{Symbol,Any},
    ctx::ExecutionContext,
)::Dict{String,Any}
    mask = _effective_schema_mask(params, ctx)

    search_q = get(params, :search, nothing)
    if search_q !== nothing && !isempty(strip(String(search_q)))
        lim_raw = get(params, :limit, nothing)
        lim = lim_raw === nothing ? 15 : Int(lim_raw)
        matches = search_ops(String(search_q); pillar_mask = mask, limit = lim)
        return Dict{String,Any}(
            "depth" => "search",
            "query" => String(search_q),
            "count" => length(matches),
            "matches" => matches,
        )
    end

    op_q = get(params, :op, nothing)
    if op_q !== nothing && !isempty(strip(String(op_q)))
        norm_id = join(split(strip(String(op_q))), ".")
        spec = get_op(norm_id)
        if spec === nothing
            toks = String[String(t) for t in split(norm_id, ".") if !isempty(t)]
            top_op, suggs = _suggest_unknown_op(norm_id, toks; pillar_mask = mask)
            hint = isempty(suggs) ?
                "Run 'frdc schema' to inspect enabled pillars and operations." :
                "Did you mean: " * join(suggs, ", ") * "?"
            patch = top_op === nothing ? nothing : Dict{String,Any}[
                Dict{String,Any}("op" => "replace", "path" => "/params/op", "value" => top_op),
            ]
            throw(FrdcError(
                "usage/unknown-op",
                "Unknown operation '$(op_q)'.";
                exit_code = 2,
                retryable = true,
                field = "op",
                got = String(op_q),
                fix_hint = hint,
                suggested_patch = patch,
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
                fix_hint = "Enable pillar '$(spec.pillar)' via --pillars.",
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
                fix_hint = "Include '$(psym)' in --pillars.",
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
