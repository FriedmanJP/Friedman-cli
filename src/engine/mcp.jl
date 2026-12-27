# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _MCP_PROTOCOL_VERSION = "2024-11-05"
const _MCP_FLAT_CAP = 64
const _MCP_DEFAULT_MAX_OUTPUT_BYTES = 65536
const _MCP_FORMATS = ("json", "ndjson", "csv", "text", "latex", "html")
const _MCP_COLLISION_ALIASES = (
    "horizons" => "slice_horizons",
    "shocks" => "slice_shocks",
    "vars" => "slice_vars",
    "view" => "slice_view",
    "max_rows" => "slice_max_rows",
    "format" => "out_format",
    "agent_id" => "caller_agent_id",
)
const _MCP_ALIAS_KEYS = (
    "slice_horizons", "slice_shocks", "slice_vars", "slice_view",
    "slice_max_rows", "out_format", "caller_agent_id",
)
const _MCP_GLOBAL_KEYS = (
    "save", "save_plot", "format", "seed", "max_output_bytes", "unsafe_allow_heavy", "agent_id",
    "view", "select", "horizons", "shocks", "vars", "max_rows", "detail", "table_layout", "precision", "plot_theme",
)

function _mcp_display_props()::Dict{String,Any}
    return Dict{String,Any}(
        "view" => Dict{String,Any}("type" => "string", "description" => "Optional named table view to select."),
        "select" => Dict{String,Any}("type" => ["array", "string"], "items" => Dict{String,Any}("type" => "string"), "description" => "Column projection list."),
        "horizons" => Dict{String,Any}("type" => ["array", "string", "integer"], "items" => Dict{String,Any}("type" => "integer"), "description" => "Horizon filter (list, range '0:4:20', or integer)."),
        "shocks" => Dict{String,Any}("type" => ["array", "string"], "items" => Dict{String,Any}("type" => "string"), "description" => "Shock name filter."),
        "vars" => Dict{String,Any}("type" => ["array", "string"], "items" => Dict{String,Any}("type" => "string"), "description" => "Variable name filter."),
        "max_rows" => Dict{String,Any}("type" => "integer", "minimum" => 0, "description" => "Maximum rows to return per table."),
        "detail" => Dict{String,Any}("type" => "string", "enum" => ["full", "summary"], "description" => "Table detail level."),
        "table_layout" => Dict{String,Any}("type" => "string", "enum" => ["columnar", "rows"], "description" => "Table layout encoding."),
        "precision" => Dict{String,Any}("type" => ["integer", "string"], "description" => "Wire numeric precision ('exact' or integer 0..16)."),
        "plot_theme" => Dict{String,Any}("type" => "string", "enum" => ["default", "dark"], "description" => "Plot visual theme."),
    )
end

function _mcp_exec_global_props()::Dict{String,Any}
    props = Dict{String,Any}(
        "save" => Dict{String,Any}("type" => "string", "description" => "Optional .jld2 or workspace.jld2#key path to persist result."),
        "save_plot" => Dict{String,Any}("type" => "string", "description" => "Optional .svg/.png/.pdf/.html plot export path."),
        "format" => Dict{String,Any}("type" => "string", "enum" => collect(_MCP_FORMATS)),
        "seed" => Dict{String,Any}("type" => "integer", "description" => "Deterministic RNG seed."),
        "max_output_bytes" => Dict{String,Any}("type" => "integer", "minimum" => 0, "description" => "Output byte budget (0 disables auto-spill)."),
        "unsafe_allow_heavy" => Dict{String,Any}("type" => "boolean", "description" => "Bypass pre-flight memory guardrails."),
        "agent_id" => Dict{String,Any}("type" => "string", "description" => "Caller agent identifier for spill isolation."),
    )
    return merge!(props, _mcp_display_props())
end

function _mcp_flat_leaf_schema(spec::OpSpec)::Dict{String,Any}
    schema = op_json_schema(spec)
    props = schema["properties"]::Dict{String,Any}
    gprops = _mcp_exec_global_props()
    alias_map = Dict{String,String}(_MCP_COLLISION_ALIASES)
    for (gk, gdef) in gprops
        if !haskey(props, gk)
            props[gk] = copy(gdef)
        elseif haskey(alias_map, gk)
            ak = alias_map[gk]
            !haskey(props, ak) && (props[ak] = copy(gdef))
        end
    end
    return schema
end

function _mcp_tool_def(
    name::String,
    description::String,
    properties::Dict{String,Any};
    required::Vector{String} = String[],
)::Dict{String,Any}
    return Dict{String,Any}(
        "name" => name,
        "description" => description,
        "inputSchema" => Dict{String,Any}(
            "type" => "object", "properties" => properties,
            "required" => required, "additionalProperties" => false,
        ),
    )
end

function _mcp_discover_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_discover",
        "Progressive schema discovery across enabled econometric pillars, operations, and keyword search.",
        Dict{String,Any}(
            "pillar" => Dict{String,Any}("type" => "string", "description" => "Inspect operations in one pillar."),
            "op" => Dict{String,Any}("type" => "string", "description" => "Return full Draft 2020-12 JSON Schema for one operation ID."),
            "search" => Dict{String,Any}("type" => "string", "description" => "Keyword/tag search query."),
            "limit" => Dict{String,Any}("type" => "integer", "minimum" => 1, "description" => "Maximum number of search matches."),
        ),
    )
end

function _mcp_exec_tool()::Dict{String,Any}
    props = merge!(
        Dict{String,Any}(
            "op" => Dict{String,Any}("type" => "string", "description" => "Canonical operation ID (e.g. 'handle.info', 'report')."),
            "params" => Dict{String,Any}("type" => "object", "description" => "Operation parameter dictionary."),
        ),
        _mcp_exec_global_props(),
    )
    return _mcp_tool_def(
        "frdc_exec",
        "Execute any enabled canonical econometric operation by dot-ID and JSON parameter object.",
        props; required = String["op"],
    )
end

function _mcp_run_dag_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_run_dag",
        "Execute a multi-step in-memory JSON econometric DAG with parallel topological waves and ref-counted ObjectArena.",
        Dict{String,Any}(
            "schema_version" => Dict{String,Any}("type" => "integer", "const" => 2),
            "dag_version" => Dict{String,Any}("type" => "integer", "const" => 2),
            "seed" => Dict{String,Any}("type" => ["integer", "null"]),
            "on_error" => Dict{String,Any}("type" => "string", "enum" => ["fail_fast", "continue_independent"]),
            "defaults" => Dict{String,Any}("type" => "object", "description" => "Default table_layout, detail, format, and wire_precision for DAG nodes."),
            "format" => Dict{String,Any}("type" => "string", "enum" => collect(_MCP_FORMATS)),
            "max_output_bytes" => Dict{String,Any}("type" => "integer", "minimum" => 0),
            "unsafe_allow_heavy" => Dict{String,Any}("type" => "boolean"),
            "agent_id" => Dict{String,Any}("type" => "string"),
            "nodes" => Dict{String,Any}(
                "type" => "array", "items" => Dict{String,Any}("type" => "object"),
                "description" => "Ordered list of DAG step objects ({id, op, params, depends_on, persist, report, plot, emit}).",
            ),
        );
        required = String["nodes"],
    )
end

function _mcp_handle_tool()::Dict{String,Any}
    props = merge!(
        Dict{String,Any}(
            "action" => Dict{String,Any}(
                "type" => "string",
                "enum" => ["info", "keys", "show", "manifest", "diff-manifests", "reproduce", "export-script", "compare"],
            ),
            "params" => Dict{String,Any}("type" => "object", "description" => "Action parameters (e.g. handle path)."),
            "format" => Dict{String,Any}("type" => "string", "enum" => collect(_MCP_FORMATS)),
            "seed" => Dict{String,Any}("type" => "integer"),
            "max_output_bytes" => Dict{String,Any}("type" => "integer", "minimum" => 0),
            "unsafe_allow_heavy" => Dict{String,Any}("type" => "boolean"),
            "agent_id" => Dict{String,Any}("type" => "string"),
        ),
        _mcp_display_props(),
    )
    return _mcp_tool_def(
        "frdc_handle",
        "Inspect, list keys, show, reproduce, compare manifests, or export Julia scripts for .jld2 handles.",
        props; required = String["action"],
    )
end

function _mcp_schema_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_schema",
        "Progressive operation schema discovery (pillars, search, or op Draft 2020-12 schema) with optional pillar mask filter.",
        Dict{String,Any}(
            "pillar" => Dict{String,Any}("type" => "string"),
            "op" => Dict{String,Any}("type" => "string"),
            "search" => Dict{String,Any}("type" => "string"),
            "pillars" => Dict{String,Any}("type" => "string"),
            "limit" => Dict{String,Any}("type" => "integer", "minimum" => 1),
        ),
    )
end

function _mcp_job_tool()::Dict{String,Any}
    return _mcp_tool_def(
        "frdc_job",
        "Submit, inspect, wait on, retrieve results from, cancel, or list detached Overwatch async jobs.",
        Dict{String,Any}(
            "action" => Dict{String,Any}(
                "type" => "string", "enum" => ["submit", "status", "wait", "result", "cancel", "list"],
                "description" => "Async job lifecycle action.",
            ),
            "job_id" => Dict{String,Any}("type" => "string", "description" => "Target job ID."),
            "job_ids" => Dict{String,Any}("type" => "array", "items" => Dict{String,Any}("type" => "string")),
            "op" => Dict{String,Any}("type" => "string", "description" => "Canonical operation ID for submit."),
            "params" => Dict{String,Any}("type" => "object", "description" => "Operation or action parameters."),
            "argv" => Dict{String,Any}("type" => "array", "items" => Dict{String,Any}("type" => "string")),
            "save" => Dict{String,Any}("type" => "string", "description" => "Optional .jld2 persistence target for submit --op."),
            "budget_wall_ms" => Dict{String,Any}("type" => "integer", "minimum" => 1),
            "budget_ram_mb" => Dict{String,Any}("type" => "integer", "minimum" => 1),
            "mode" => Dict{String,Any}("type" => "string", "enum" => ["all", "any"]),
            "all" => Dict{String,Any}("type" => "boolean"),
            "any" => Dict{String,Any}("type" => "boolean"),
            "timeout_ms" => Dict{String,Any}("type" => "integer", "minimum" => 0),
            "emit_result" => Dict{String,Any}("type" => "boolean"),
            "status" => Dict{String,Any}("type" => "string", "enum" => ["queued", "running", "succeeded", "failed", "cancelled"]),
            "agent_id" => Dict{String,Any}("type" => "string"),
            "limit" => Dict{String,Any}("type" => "integer", "minimum" => 1),
            "reason" => Dict{String,Any}("type" => "string"),
            "socket" => Dict{String,Any}("type" => "string"),
            "format" => Dict{String,Any}("type" => "string", "enum" => collect(_MCP_FORMATS)),
            "max_output_bytes" => Dict{String,Any}("type" => "integer", "minimum" => 0),
            "unsafe_allow_heavy" => Dict{String,Any}("type" => "boolean"),
        );
        required = String["action"],
    )
end

function _mcp_sweep_tool()::Dict{String,Any}
    props = merge!(
        Dict{String,Any}(
            "preset" => Dict{String,Any}("type" => "string"),
            "dsl" => Dict{String,Any}("type" => "string"),
            "handle" => Dict{String,Any}("type" => "string"),
            "op" => Dict{String,Any}("type" => "string"),
            "base_params" => Dict{String,Any}("type" => "object"),
            "grid" => Dict{String,Any}("type" => "object", "description" => "Parameter grid values or {min,max,steps} specs."),
            "grid_mode" => Dict{String,Any}("type" => "string", "enum" => ["cartesian", "zip", "halton", "sobol"]),
            "metrics" => Dict{String,Any}("type" => "array", "items" => Dict{String,Any}("type" => "string")),
            "solve_order" => Dict{String,Any}("type" => "integer"),
            "homotopy" => Dict{String,Any}("type" => "boolean"),
            "save_bundle" => Dict{String,Any}("type" => "string"),
            "bundle_mode" => Dict{String,Any}("type" => "string", "enum" => ["merge", "replace"]),
            "shard" => Dict{String,Any}("type" => "string", "enum" => ["auto", "local", "broker"]),
            "max_points" => Dict{String,Any}("type" => "integer"),
        ),
        _mcp_exec_global_props(),
    )
    return _mcp_tool_def(
        "frdc_sweep",
        "Run a multi-point parameter sweep (Cartesian, zip, or shifted Halton; 'sobol' aliases shifted Halton) with homotopy warm-starting for structural models, compiled IR caching, and atomic bundle export.",
        props; required = String["grid"],
    )
end

function _mcp_pillar_router_tool(pillar::Symbol)::Dict{String,Any}
    pstr = string(pillar)
    props = merge!(
        Dict{String,Any}(
            "op" => Dict{String,Any}("type" => "string", "description" => "Canonical operation ID within pillar '$(pstr)'."),
            "params" => Dict{String,Any}("type" => "object", "description" => "Operation parameter dictionary."),
        ),
        _mcp_exec_global_props(),
    )
    return _mcp_tool_def(
        "frdc_" * pstr,
        "Route and execute operations belonging to the '$(pstr)' econometric pillar. Use frdc_discover(pillar='$(pstr)') to inspect operation schemas.",
        props; required = String["op"],
    )
end

function _mcp_flat_leaf_name(op_id::AbstractString)::String
    return "frdc_" * replace(String(op_id), "." => "_", "-" => "_")
end

function _matches_ops_filter(op_id::String, ops_filter)::Bool
    ops_filter === nothing && return true
    if ops_filter isa AbstractString
        f = strip(String(ops_filter))
        isempty(f) && return true
        for pat in split(f, ",")
            p = strip(String(pat))
            isempty(p) && continue
            if endswith(p, "*")
                startswith(op_id, p[1:prevind(p, lastindex(p))]) && return true
            elseif op_id == p || startswith(op_id, p * ".")
                return true
            end
        end
        return false
    elseif ops_filter isa AbstractVector
        isempty(ops_filter) && return true
        return any(p -> _matches_ops_filter(op_id, string(p)), ops_filter)
    elseif ops_filter isa Regex
        return occursin(ops_filter, op_id)
    end
    return true
end

"""
    build_mcp_tools(; mode=:all, pillar_mask=PILLAR_ALL_MASK, ops_filter=nothing, ops=nothing) -> Vector{Dict{String,Any}}

Construct the MCP `tools/list` catalog according to composable `--mode` and
`--pillars` scoping:
- `:all` with all 11 pillars enabled: 18 tools (7 control + 11 pillar routers).
- `:all` with a scoped subset of pillars (e.g. `--pillars structural`): 5 core control tools
  (`frdc_discover`, `frdc_run_dag`, `frdc_handle`, `frdc_job`, `frdc_sweep`) + 1 router per
  enabled pillar (6 tools for a single pillar).
- `:minimal`: 6 tools (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`,
  `frdc_job`, `frdc_sweep`).
- `:flat`: 5 core control tools + direct leaf tools filtered by `pillar_mask` and `ops_filter`,
  enforcing a hard cap of `<= 64` tools (`FrdcError("usage/mcp-flat-cap", ...)` if exceeded).
"""
function build_mcp_tools(;
    mode::Symbol = :all,
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
    ops_filter = nothing,
    ops::Union{Nothing,AbstractVector{OpSpec}} = nothing,
)::Vector{Dict{String,Any}}
    mode in (:all, :minimal, :flat) || throw(FrdcError(
        "usage/invalid-mode", "Unknown MCP mode '$(mode)'.";
        exit_code = 2, retryable = true, field = "mode",
        expected = "all, minimal, flat", got = string(mode),
        fix_hint = "Use --mode all, --mode minimal, or --mode flat.",
    ))

    if mode == :minimal
        return Dict{String,Any}[
            _mcp_discover_tool(), _mcp_exec_tool(), _mcp_run_dag_tool(),
            _mcp_handle_tool(), _mcp_job_tool(), _mcp_sweep_tool(),
        ]
    elseif mode == :all
        enabled = mask_to_pillars(pillar_mask)
        tools = length(enabled) == length(PILLAR_ORDER) ?
            Dict{String,Any}[_mcp_discover_tool(), _mcp_exec_tool(), _mcp_run_dag_tool(), _mcp_handle_tool(), _mcp_schema_tool(), _mcp_job_tool(), _mcp_sweep_tool()] :
            Dict{String,Any}[_mcp_discover_tool(), _mcp_run_dag_tool(), _mcp_handle_tool(), _mcp_job_tool(), _mcp_sweep_tool()]
        for p in enabled; push!(tools, _mcp_pillar_router_tool(p)); end
        return tools
    else
        # :flat mode with hard 64-tool cap
        tools = Dict{String,Any}[_mcp_discover_tool(), _mcp_run_dag_tool(), _mcp_handle_tool(), _mcp_job_tool(), _mcp_sweep_tool()]
        seen = Set{String}(String[t["name"] for t in tools])
        cand_ops = ops === nothing ? list_ops(; pillar_mask = pillar_mask) : OpSpec[o for o in ops]
        for spec in cand_ops
            spec.pillar === :control && continue
            pillar_enabled(spec.pillar, pillar_mask) || continue
            _matches_ops_filter(spec.id, ops_filter) || continue
            tname = _mcp_flat_leaf_name(spec.id)
            tname in seen && continue
            length(tools) >= _MCP_FLAT_CAP && throw(FrdcError(
                "usage/mcp-flat-cap", "MCP flat mode exceeded the hard cap of $(_MCP_FLAT_CAP) tools.";
                exit_code = 2, retryable = true, field = "mode",
                expected = "<= $(_MCP_FLAT_CAP) tools", got = "> $(_MCP_FLAT_CAP) tools",
                fix_hint = "Scope flat mode with --pillars <p1,p2> or --ops, or switch to --mode all or --mode minimal.",
                schema_ref = "frdc://schema/serve",
            ))
            push!(seen, tname)
            push!(tools, Dict{String,Any}("name" => tname, "description" => spec.summary, "inputSchema" => _mcp_flat_leaf_schema(spec)))
        end
        return tools
    end
end

_mcp_jsonrpc_ok(id, result)::Dict{String,Any} = Dict{String,Any}("jsonrpc" => "2.0", "id" => id, "result" => result)

function _mcp_jsonrpc_err(id, code::Int, message::AbstractString; data = nothing)::Dict{String,Any}
    err = Dict{String,Any}("code" => code, "message" => String(message))
    data !== nothing && (err["data"] = data)
    return Dict{String,Any}("jsonrpc" => "2.0", "id" => id, "error" => err)
end

_mcp_tool_content(text::AbstractString; is_error::Bool = false)::Dict{String,Any} = Dict{String,Any}(
    "content" => Dict{String,Any}[Dict{String,Any}("type" => "text", "text" => String(text))],
    "isError" => is_error,
)

function _resolve_mcp_max_output_bytes(override::Union{Nothing,Int}, args::AbstractDict, env::AbstractDict)::Int
    arg_mob = get(args, "max_output_bytes", nothing)
    (arg_mob isa Integer && !(arg_mob isa Bool) && Int(arg_mob) >= 0) && return Int(arg_mob)
    override !== nothing && return max(0, override)
    env_raw = strip(get(env, "FRDC_MAX_OUTPUT_BYTES", ""))
    if !isempty(env_raw)
        parsed = tryparse(Int, env_raw)
        parsed !== nothing && parsed >= 0 && return parsed
    end
    return _MCP_DEFAULT_MAX_OUTPUT_BYTES
end

function _mcp_extract_progress_token(msg::AbstractDict)
    p = get(msg, "params", nothing)
    m = p isa AbstractDict ? get(p, "_meta", nothing) : nothing
    return m isa AbstractDict ? get(m, "progressToken", nothing) : nothing
end

function _mcp_pick_opt(args::Dict{String,Any}, spec_keys::Union{Nothing,Set{String}}, key::String, alias::Union{Nothing,String} = nothing)
    has_alias = alias !== nothing && haskey(args, alias) && args[alias] !== nothing
    if spec_keys !== nothing && (key in spec_keys)
        return has_alias ? args[alias] : nothing
    end
    has_key = haskey(args, key) && args[key] !== nothing
    if has_alias && has_key
        throw(FrdcError("usage/conflicting-options", "Cannot specify both '$(key)' and alias '$(alias)'."; exit_code = 2, retryable = true, field = key))
    end
    return has_alias ? args[alias] : (has_key ? args[key] : nothing)
end

function _mcp_parse_choice(field::String, val, allowed::Tuple{Vararg{String}}, def::Symbol)::Symbol
    val === nothing && return def
    val isa AbstractString || throw(FrdcError("usage/invalid-type", "Invalid '$(field)': expected string."; exit_code = 2, retryable = true, field = field, expected = join(allowed, ", "), got = string(val)))
    low = lowercase(strip(String(val)))
    low in allowed || throw(FrdcError("usage/invalid-choice", "Invalid $(field) '$(val)'."; exit_code = 2, retryable = true, field = field, expected = join(allowed, ", "), got = String(val)))
    return Symbol(low)
end

function _mcp_parse_int_opt(field::String, val; min_val::Int = 0, max_val::Union{Nothing,Int} = nothing)::Int
    iv = if val isa Bool
        nothing
    elseif val isa Integer
        Int(val)
    elseif val isa AbstractFloat && isfinite(val) && isinteger(val)
        Int(val)
    elseif val isa AbstractString
        tryparse(Int, strip(String(val)))
    else
        nothing
    end
    if iv === nothing || iv < min_val || (max_val !== nothing && iv > max_val)
        exp = max_val === nothing ? "integer >= $(min_val)" : "integer $(min_val)..$(max_val)"
        throw(FrdcError("usage/invalid-type", "Invalid $(field) value '$(val)': expected $(exp)."; exit_code = 2, retryable = true, field = field, expected = exp, got = string(val)))
    end
    return iv
end

function _mcp_parse_precision(val)::Union{Nothing,Int}
    val === nothing && return nothing
    if val isa AbstractString && lowercase(strip(String(val))) == "exact"
        return nothing
    end
    return _mcp_parse_int_opt("precision", val; min_val = 0, max_val = 16)
end

function _mcp_find_flat_spec(tool_name::String, pillar_mask::UInt16, ops_filter)::Union{Nothing,OpSpec}
    for spec in list_ops(; pillar_mask = pillar_mask)
        spec.pillar === :control && continue
        (_mcp_flat_leaf_name(spec.id) == tool_name && _matches_ops_filter(spec.id, ops_filter)) && return spec
    end
    return nothing
end

function _execute_mcp_tool_call(
    tool_name::String, args::Dict{String,Any}, pillar_mask::UInt16, ops_filter, cancel_tok::CancellationToken;
    cwd::Union{Nothing,AbstractString} = nothing, data_root::Union{Nothing,AbstractString} = nothing,
    env::Union{Nothing,AbstractDict{<:AbstractString,<:AbstractString}} = nothing,
    agent_id::Union{Nothing,AbstractString} = nothing, max_output_bytes::Union{Nothing,Int} = nothing,
    unsafe_allow_heavy::Bool = false, progress_cb::Union{Nothing,Function} = nothing,
)::Dict{String,Any}
    is_known_router = tool_name in ("frdc_discover", "frdc_schema", "frdc_run_dag", "frdc_exec", "frdc_handle", "frdc_job", "frdc_sweep") ||
        any(p -> tool_name == "frdc_" * string(p), PILLAR_ORDER)
    flat_spec = is_known_router ? nothing : _mcp_find_flat_spec(tool_name, pillar_mask, ops_filter)
    spec_keys = flat_spec === nothing ? nothing : Set{String}(String(p.name) for p in flat_spec.params)

    fmt = _mcp_parse_choice("format", _mcp_pick_opt(args, spec_keys, "format", "out_format"), _MCP_FORMATS, :json)
    layout = _mcp_parse_choice("table_layout", _mcp_pick_opt(args, spec_keys, "table_layout"), ("columnar", "rows"), :columnar)
    detail = _mcp_parse_choice("detail", _mcp_pick_opt(args, spec_keys, "detail"), ("full", "summary"), :full)
    prec = _mcp_parse_precision(_mcp_pick_opt(args, spec_keys, "precision"))
    ptheme = _mcp_parse_choice("plot_theme", _mcp_pick_opt(args, spec_keys, "plot_theme"), ("default", "dark"), :default)
    raw_mr = _mcp_pick_opt(args, spec_keys, "max_rows", "slice_max_rows")
    opt_max_rows = raw_mr === nothing ? nothing : _mcp_parse_int_opt("max_rows", raw_mr; min_val = 0)
    opt_view = _mcp_pick_opt(args, spec_keys, "view", "slice_view")
    opt_select = _mcp_pick_opt(args, spec_keys, "select")
    opt_horizons = _mcp_pick_opt(args, spec_keys, "horizons", "slice_horizons")
    opt_shocks = _mcp_pick_opt(args, spec_keys, "shocks", "slice_shocks")
    opt_vars = _mcp_pick_opt(args, spec_keys, "vars", "slice_vars")
    opt_save = _mcp_pick_opt(args, spec_keys, "save")
    opt_save_plot = _mcp_pick_opt(args, spec_keys, "save_plot")

    seed_raw = _mcp_pick_opt(args, spec_keys, "seed")
    eff_seed = if seed_raw === nothing || tool_name == "frdc_run_dag"
        (seed_raw isa Integer && !(seed_raw isa Bool)) ? seed_raw : 42
    elseif seed_raw isa Integer && !(seed_raw isa Bool)
        seed_raw
    else
        throw(FrdcError("usage/invalid-type", "Invalid seed value '$(seed_raw)': expected integer."; exit_code = 2, retryable = true, field = "seed", expected = "integer", got = string(seed_raw)))
    end
    eff_env = env === nothing ? ENV : env
    eff_cwd = (cwd === nothing || isempty(strip(String(cwd)))) ? _safe_pwd() : String(cwd)
    eff_root = (data_root !== nothing && !isempty(strip(String(data_root)))) ?
        String(data_root) : get(eff_env, "FRDC_DATA_ROOT", nothing)
    arg_agent = _mcp_pick_opt(args, spec_keys, "agent_id", "caller_agent_id")
    eff_agent = if arg_agent isa AbstractString && !isempty(strip(String(arg_agent)))
        String(arg_agent)
    elseif agent_id !== nothing && !isempty(strip(String(agent_id)))
        String(agent_id)
    else
        _default_agent_id(eff_env)
    end
    ctx = ExecutionContext(
        seed = eff_seed, cwd = eff_cwd, data_root = eff_root, env = eff_env, cancel = cancel_tok,
        format = fmt, table_layout = layout, detail = detail, wire_precision = prec,
        pillar_mask = pillar_mask, agent_id = eff_agent,
        max_output_bytes = _resolve_mcp_max_output_bytes(max_output_bytes, args, eff_env),
        unsafe_allow_heavy = unsafe_allow_heavy || (_mcp_pick_opt(args, spec_keys, "unsafe_allow_heavy") === true),
        progress_cb = progress_cb,
    )
    exec_kw = (
        save = opt_save, save_plot = opt_save_plot, plot_theme = ptheme,
        view = opt_view, select = opt_select, horizons = opt_horizons,
        shocks = opt_shocks, vars = opt_vars, max_rows = opt_max_rows,
    )

    if tool_name == "frdc_discover" || tool_name == "frdc_schema"
        sym_params = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(args))
        if haskey(sym_params, :limit) && sym_params[:limit] !== nothing
            sym_params[:limit] = _mcp_parse_int_opt("limit", sym_params[:limit]; min_val = 1)
        end
        resp = build_schema_response(sym_params, ctx)
        return _mcp_tool_content(JSON3.write(resp); is_error = false)
    elseif tool_name == "frdc_run_dag"
        envelope = with_execution_context(ctx) do
            execute_dag(args, ctx)
        end
        envelope = apply_output_budget_spill(envelope, ctx)
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status in ("error", "partial")))
    elseif tool_name == "frdc_exec"
        op_id = String(get(args, "op", ""))
        raw_p = get(args, "params", Dict{String,Any}())
        envelope = execute_op(op_id, raw_p isa AbstractDict ? raw_p : Dict{String,Any}(), ctx; exec_kw...)
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    elseif tool_name == "frdc_handle"
        act = String(get(args, "action", ""))
        op_id = startswith(act, "handle.") ? act : ("handle." * act)
        raw_p = get(args, "params", Dict{String,Any}())
        envelope = execute_op(
            op_id, raw_p isa AbstractDict ? raw_p : Dict{String,Any}(), ctx;
            plot_theme = ptheme, view = opt_view, select = opt_select,
            horizons = opt_horizons, shocks = opt_shocks, vars = opt_vars, max_rows = opt_max_rows,
        )
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    elseif tool_name == "frdc_job"
        act = lowercase(strip(String(get(args, "action", ""))))
        op_id = startswith(act, "job.") ? act : ("job." * act)
        job_p = Dict{String,Any}()
        if act != "submit" && get(args, "params", nothing) isa AbstractDict
            for (k, v) in pairs(args["params"]); job_p[string(k)] = v; end
        end
        for (k, v) in pairs(args)
            ks = string(k)
            (ks == "action" || ks in _MCP_ALIAS_KEYS) && continue
            (ks in ("format", "seed", "max_output_bytes", "unsafe_allow_heavy")) && continue
            (ks == "agent_id" && !(act in ("submit", "list"))) && continue
            (ks == "save" && act != "submit") && continue
            (act != "submit" && ks == "params") && continue
            job_p[ks] = v
        end
        envelope = execute_op(op_id, job_p, ctx)
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    elseif tool_name == "frdc_sweep"
        sweep_p = Dict{String,Any}()
        for (k, v) in pairs(args)
            ks = string(k)
            (ks in _MCP_GLOBAL_KEYS || ks in _MCP_ALIAS_KEYS) && continue
            sweep_p[ks] = v
        end
        envelope = execute_op("sweep", sweep_p, ctx; exec_kw...)
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    end

    # Pillar router tools (`frdc_<pillar>`)
    for p in PILLAR_ORDER
        if tool_name == "frdc_" * string(p)
            pillar_enabled(p, pillar_mask) || throw(FrdcError(
                "usage/pillar-denied", "Pillar '$(p)' is disabled in this MCP session."; exit_code = 2,
            ))
            op_id = String(get(args, "op", ""))
            spec = get_op(op_id)
            (spec !== nothing && spec.pillar != p) && throw(FrdcError(
                "usage/pillar-denied", "Operation '$(op_id)' belongs to pillar '$(spec.pillar)', not '$(p)'."; exit_code = 2,
            ))
            raw_p = get(args, "params", Dict{String,Any}())
            envelope = execute_op(op_id, raw_p isa AbstractDict ? raw_p : Dict{String,Any}(), ctx; exec_kw...)
            return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
        end
    end

    # Flat leaf tool execution
    if flat_spec !== nothing
        leaf_args = Dict{String,Any}()
        for (k, v) in pairs(args)
            ks = string(k)
            (ks in _MCP_ALIAS_KEYS) && continue
            (ks in _MCP_GLOBAL_KEYS && !(ks in spec_keys)) && continue
            leaf_args[ks] = v
        end
        envelope = execute_op(flat_spec.id, leaf_args, ctx; exec_kw...)
        return _mcp_tool_content(render_output(envelope, ctx); is_error = (envelope.status == "error"))
    end

    throw(FrdcError(
        "usage/unknown-tool", "Unknown MCP tool '$(tool_name)'.";
        exit_code = 2, field = "name", got = tool_name,
        fix_hint = "Call tools/list to inspect enabled MCP tools.",
    ))
end

function _dispatch_mcp_message(
    msg::AbstractDict, tools::Vector{Dict{String,Any}}, mode::Symbol, pillar_mask::UInt16, ops_filter, cancel_tok::CancellationToken;
    cwd::Union{Nothing,AbstractString} = nothing, data_root::Union{Nothing,AbstractString} = nothing,
    env::Union{Nothing,AbstractDict{<:AbstractString,<:AbstractString}} = nothing, agent_id::Union{Nothing,AbstractString} = nothing,
    max_output_bytes::Union{Nothing,Int} = nothing, unsafe_allow_heavy::Bool = false, progress_cb::Union{Nothing,Function} = nothing,
)::Union{Nothing,Dict{String,Any}}
    has_id = haskey(msg, "id")
    req_id = has_id ? msg["id"] : nothing
    method = get(msg, "method", nothing)
    method isa AbstractString || return (has_id ? _mcp_jsonrpc_err(req_id, -32600, "Invalid Request: missing method") : nothing)
    m = String(method)
    if m == "initialize"
        return _mcp_jsonrpc_ok(req_id, Dict{String,Any}(
            "protocolVersion" => _MCP_PROTOCOL_VERSION,
            "capabilities" => Dict{String,Any}(
                "tools" => Dict{String,Any}("listChanged" => false),
                "resources" => Dict{String,Any}("subscribe" => false, "listChanged" => false),
            ),
            "serverInfo" => Dict{String,Any}("name" => "friedman-cli", "version" => FRDC_VERSION),
            "instructions" => MCP_BOOTSTRAP_INSTRUCTIONS,
        ))
    elseif m == "notifications/initialized" || m == "notifications/cancelled"
        return nothing
    elseif m == "ping"
        return _mcp_jsonrpc_ok(req_id, Dict{String,Any}())
    elseif m == "tools/list"
        return _mcp_jsonrpc_ok(req_id, Dict{String,Any}("tools" => tools))
    elseif m == "resources/list"
        return _mcp_jsonrpc_ok(req_id, Dict{String,Any}("resources" => list_doc_resources()))
    elseif m == "resources/templates/list"
        return _mcp_jsonrpc_ok(req_id, Dict{String,Any}("resourceTemplates" => list_doc_resource_templates()))
    elseif m == "resources/read"
        params_raw = get(msg, "params", nothing)
        params_raw isa AbstractDict || return _mcp_jsonrpc_err(req_id, -32602, "Invalid params: expected object with 'uri'")
        uri_raw = get(params_raw, "uri", nothing)
        (uri_raw isa AbstractString && !isempty(strip(String(uri_raw)))) ||
            return _mcp_jsonrpc_err(req_id, -32602, "Invalid params: missing or empty 'uri'")
        uri = String(uri_raw)
        res = try
            read_doc_resource(uri; pillar_mask = pillar_mask)
        catch ex
            ex isa FrdcError && return _mcp_jsonrpc_err(req_id, -32602, ex.message; data = error_to_dict(ex))
            rethrow()
        end
        return res === nothing ? _mcp_jsonrpc_err(req_id, -32002, "Resource not found: $(uri)") : _mcp_jsonrpc_ok(req_id, res)
    elseif m == "tools/call"
        params_raw = get(msg, "params", Dict{String,Any}())
        params_raw isa AbstractDict || return _mcp_jsonrpc_err(req_id, -32602, "Invalid params: expected object")
        tname = get(params_raw, "name", nothing)
        (tname isa AbstractString && !isempty(strip(String(tname)))) ||
            return _mcp_jsonrpc_err(req_id, -32602, "Invalid params: missing tool name")
        targs_raw = get(params_raw, "arguments", Dict{String,Any}())
        targs = targs_raw isa AbstractDict ? _dag_materialize(targs_raw) : Dict{String,Any}()
        try
            res = _execute_mcp_tool_call(
                String(tname), targs, pillar_mask, ops_filter, cancel_tok;
                cwd = cwd, data_root = data_root, env = env, agent_id = agent_id,
                max_output_bytes = max_output_bytes, unsafe_allow_heavy = unsafe_allow_heavy, progress_cb = progress_cb,
            )
            return _mcp_jsonrpc_ok(req_id, res)
        catch ex
            err = map_exception(ex)
            err_env = env === nothing ? ENV : env
            err_cwd = (cwd === nothing || isempty(strip(String(cwd)))) ? _safe_pwd() : String(cwd)
            err_ctx = ExecutionContext(; cwd = err_cwd, data_root = data_root, env = err_env, format = :json)
            err_json = render_output(error_envelope(String(tname), err, err_ctx), err_ctx)
            return _mcp_jsonrpc_ok(req_id, _mcp_tool_content(err_json; is_error = true))
        end
    else
        return has_id ? _mcp_jsonrpc_err(req_id, -32601, "Method not found: $(m)") : nothing
    end
end

function _write_mcp_line(locked_out::Base.Lockable{T,ReentrantLock}, obj)::Nothing where {T<:IO}
    line = JSON3.write(obj)
    lock(locked_out) do io; write(io, line, '\n'); flush(io); end
    return nothing
end

function _make_mcp_progress_cb(locked_out::Base.Lockable, ptok)::Function
    return (prog, total, msg) -> begin
        try
            _write_mcp_line(locked_out, Dict{String,Any}(
                "jsonrpc" => "2.0", "method" => "notifications/progress",
                "params" => Dict{String,Any}("progressToken" => ptok, "progress" => prog, "total" => total, "message" => msg === nothing ? "" : string(msg)),
            ))
        catch
        end
        return nothing
    end
end

"""
    serve_mcp(in_io::IO, out_io::IO; mode=:all, pillar_mask=PILLAR_ALL_MASK, ops_filter=nothing)

Run the pure-Julia concurrent MCP JSON-RPC 2.0 server over `in_io`/`out_io`.
Synchronizes outbound writes via `Base.Lockable`, dispatches `tools/call` requests
concurrently with out-of-order responses, and supports cooperative cancellation via
`notifications/cancelled`.
"""
function serve_mcp(
    in_io::IO, out_io::IO;
    mode::Symbol = :all, pillar_mask::UInt16 = PILLAR_ALL_MASK, ops_filter = nothing,
    max_output_bytes::Union{Nothing,Int} = nothing, agent_id::Union{Nothing,AbstractString} = nothing,
    unsafe_allow_heavy::Bool = false,
)::Nothing
    tools = build_mcp_tools(; mode = mode, pillar_mask = pillar_mask, ops_filter = ops_filter)
    locked_out = Base.Lockable(out_io, ReentrantLock())
    inflight = Base.Lockable(Dict{Any,CancellationToken}(), ReentrantLock())
    spawned = Task[]
    active = ACTIVE_CTX[]
    sess_cwd = active === nothing ? nothing : active.cwd
    sess_root = active === nothing ? nothing : active.data_root
    sess_env = active === nothing ? nothing : active.env
    sess_mob = max_output_bytes !== nothing ? max_output_bytes : (active === nothing ? nothing : active.max_output_bytes)
    sess_unsafe = unsafe_allow_heavy || (active !== nothing && active.unsafe_allow_heavy)
    sess_pcb = active === nothing ? nothing : active.progress_cb
    sess_agent = agent_id !== nothing ? String(agent_id) : (active === nothing ? nothing : active.agent_id)

    for raw_line in eachline(in_io)
        line = strip(raw_line)
        isempty(line) && continue
        local msg
        try
            msg = _dag_materialize(JSON3.read(line))
        catch ex
            _write_mcp_line(locked_out, _mcp_jsonrpc_err(nothing, -32700, "Parse error: " * sprint(showerror, ex)))
            continue
        end
        if !(msg isa AbstractDict)
            _write_mcp_line(locked_out, _mcp_jsonrpc_err(nothing, -32600, "Invalid Request"))
            continue
        end
        method = get(msg, "method", nothing)
        if method == "initialize" && (sess_agent === nothing || sess_agent == "default")
            ip = get(msg, "params", nothing)
            ci = ip isa AbstractDict ? get(ip, "clientInfo", nothing) : nothing
            cn = ci isa AbstractDict ? get(ci, "name", nothing) : nothing
            (cn isa AbstractString && !isempty(strip(String(cn)))) && (sess_agent = String(cn))
        end

        if method == "notifications/cancelled"
            params_raw = get(msg, "params", Dict{String,Any}())
            if params_raw isa AbstractDict && haskey(params_raw, "requestId")
                cid, reason = params_raw["requestId"], string(get(params_raw, "reason", "mcp_cancelled"))
                lock(inflight) do d; tok = get(d, cid, nothing); tok !== nothing && cancel!(tok, reason); end
            end
            continue
        elseif method == "tools/call"
            req_id, tok = get(msg, "id", nothing), CancellationToken()
            req_id !== nothing && lock(d -> (d[req_id] = tok), inflight)
            filter!(!istaskdone, spawned)
            call_agent, ptok = sess_agent, _mcp_extract_progress_token(msg)
            call_pcb = sess_pcb !== nothing ? sess_pcb : (ptok !== nothing ? _make_mcp_progress_cb(locked_out, ptok) : nothing)
            t = Threads.@spawn begin
                try
                    resp = _dispatch_mcp_message(
                        msg, tools, mode, pillar_mask, ops_filter, tok;
                        cwd = sess_cwd, data_root = sess_root, env = sess_env,
                        agent_id = call_agent, max_output_bytes = sess_mob,
                        unsafe_allow_heavy = sess_unsafe, progress_cb = call_pcb,
                    )
                    resp !== nothing && _write_mcp_line(locked_out, resp)
                finally
                    req_id !== nothing && lock(d -> delete!(d, req_id), inflight)
                end
            end
            push!(spawned, t)
        else
            resp = _dispatch_mcp_message(
                msg, tools, mode, pillar_mask, ops_filter, CancellationToken();
                cwd = sess_cwd, data_root = sess_root, env = sess_env,
                agent_id = sess_agent, max_output_bytes = sess_mob,
                unsafe_allow_heavy = sess_unsafe, progress_cb = sess_pcb,
            )
            resp !== nothing && _write_mcp_line(locked_out, resp)
        end
    end

    for t in spawned; try wait(t) catch; end; end
    return nothing
end
