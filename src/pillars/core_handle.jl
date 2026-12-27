# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _handle_info(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    info = inspect_handle(params[:handle]; ctx = ctx)
    t_str = string(get(info, "type", ""))
    if (!get(info, "bundle", false) || haskey(info, "key")) && occursin("CrossSectionData", t_str)
        obj = try load_handle(params[:handle]; ctx = ctx) catch; nothing end
        if obj isa MEM.CrossSectionData
            info["has_obs_labels"] = !isempty(obj.obs_labels)
            info["obs_labels_count"] = length(obj.obs_labels)
            info["has_weights"] = obj.weights !== nothing
            info["weights_count"] = obj.weights === nothing ? 0 : length(obj.weights)
        end
    end
    return info
end

function _handle_keys(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    keys_vec = list_handle_keys(params[:handle]; ctx = ctx)
    return (key = keys_vec,)
end

function _handle_show(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(
        params[:handle];
        ctx = ctx,
        verify_integrity = params[:verify_integrity],
    )
    view_name = params[:view]
    if view_name !== nothing && !isempty(strip(view_name))
        return extract_tables(obj; view = view_name)
    end
    return obj
end

function _handle_manifest(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    obj = load_handle(params[:handle]; ctx = ctx)
    if MEM.has_manifest(obj)
        m = manifest_to_dict(MEM.manifest(obj))
        return HandlerResult(m; repro_manifest = m)
    end
    return Dict{String,Any}(
        "handle" => params[:handle],
        "has_manifest" => false,
        "type" => _is_extracted_table_vector(obj) ? "SpillArchive" : string(nameof(typeof(obj))),
        "message" => "Object does not carry an embedded ReproManifest.",
    )
end

function _extract_manifest_or_meta(ref::String, ctx::ExecutionContext)::Dict{String,Any}
    obj = load_handle(ref; ctx = ctx)
    if MEM.has_manifest(obj)
        return manifest_to_dict(MEM.manifest(obj))
    end
    return inspect_handle(ref; ctx = ctx)
end

function _handle_diff_manifests(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    m1 = _extract_manifest_or_meta(params[:left], ctx)
    m2 = _extract_manifest_or_meta(params[:right], ctx)
    return diff_manifests(m1, m2; include_timestamp = params[:include_timestamp])
end

function _handle_reproduce(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ref_str = params[:handle]
    info = inspect_handle(ref_str; ctx = ctx)
    obj = load_handle(
        ref_str;
        ctx = ctx,
        verify_integrity = true,
        cache = nothing,
    )
    digest = string(get(info, "payload_sha256", get(info, "file_sha256", "")))
    return Dict{String,Any}(
        "verified" => true,
        "handle" => ref_str,
        "type" => _is_extracted_table_vector(obj) ? "SpillArchive" : string(nameof(typeof(obj))),
        "sha256" => digest,
        "format_version" => get(info, "format_version", 2),
    )
end

function _handle_export_script(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    ref_str = params[:handle]
    info = copy(inspect_handle(ref_str; ctx = ctx))
    info["handle"] = ref_str
    obj = load_handle(ref_str; ctx = ctx)
    if MEM.has_manifest(obj)
        info["manifest"] = manifest_to_dict(MEM.manifest(obj))
    end
    script = export_julia_script(info)
    reports = Dict{String,String}("text" => script)
    out_path = params[:out]
    if out_path !== nothing && !isempty(strip(out_path))
        dest = resolve_confined_path(out_path, ctx)
        parent = dirname(dest)
        isdir(parent) || mkpath(parent)
        stage = joinpath(parent, ".frdc_script_$(getpid())_$(time_ns()).tmp")
        try
            write(stage, script)
            _atomic_mv_retry(stage, dest)
        catch
            isfile(stage) && rm(stage; force = true)
            rethrow()
        end
        sha_hex = bytes2hex(SHA.sha256(Vector{UInt8}(codeunits(script))))
        art = ArtifactPayload(
            "export",
            "txt",
            dest,
            nothing,
            "text/plain",
            ncodeunits(script),
            sha_hex,
            Dict{String,Any}("handle" => ref_str),
        )
        return HandlerResult(
            Dict{String,Any}(
                "handle" => ref_str,
                "path" => dest,
                "bytes" => ncodeunits(script),
                "sha256" => sha_hex,
            );
            reports = reports,
            artifacts = ArtifactPayload[art],
        )
    end
    return HandlerResult(
        Dict{String,Any}(
            "handle" => ref_str,
            "bytes" => ncodeunits(script),
            "script" => script,
        );
        reports = reports,
    )
end

function _load_dag_spec_input(raw_spec::String, ctx::ExecutionContext)::String
    s = strip(raw_spec)
    if s == "-"
        return read(Base.stdin, String)
    elseif startswith(s, "@")
        fpath = resolve_confined_path(s[2:end], ctx)
        if !isfile(fpath)
            throw(FrdcError(
                "data/io-error",
                "DAG specification file not found: '$(fpath)'.";
                exit_code = 3,
                retryable = true,
                field = "spec",
                got = raw_spec,
                fix_hint = "Pass an existing JSON DAG file path via --spec @pipeline.json.",
            ))
        end
        return read(fpath, String)
    end
    return raw_spec
end

function _handle_run(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    raw_text = _load_dag_spec_input(params[:spec], ctx)
    dag_dict = parse_dag_spec(raw_text)
    run_spec = get_op("run")
    run_spec !== nothing && check_preflight_guardrails!(run_spec, Dict{Symbol,Any}(:spec => dag_dict), ctx)
    if params[:on_error] !== nothing
        dag_dict["on_error"] = params[:on_error]
    end
    return execute_dag(dag_dict, ctx)
end

function _handle_schema(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    resp = build_schema_response(params, ctx)
    return ctx.format == :text ?
        HandlerResult(resp; reports = Dict{String,String}("text" => _format_schema_text(resp))) :
        resp
end

function _handle_serve(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    eff_mask = ctx.pillar_mask & parse_pillar_mask(String(params[:pillars]))
    tools = build_mcp_tools(;
        mode = params[:mode],
        pillar_mask = eff_mask,
        ops_filter = params[:ops],
    )
    return Dict{String,Any}(
        "mcp" => params[:mcp],
        "mode" => string(params[:mode]),
        "pillars" => String[string(p) for p in mask_to_pillars(eff_mask)],
        "tool_count" => length(tools),
    )
end

function _handle_daemon_start(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    serve_daemon(;
        socket = params[:socket],
        idle_seconds = params[:idle_seconds],
        soft_rss_mb = params[:soft_rss_mb],
        hard_rss_mb = params[:hard_rss_mb],
    )
    return Dict{String,Any}(
        "status" => "stopped",
        "socket" => daemon_socket_path(; socket = params[:socket]),
    )
end

_daemon_int_cell(d::AbstractDict, k::String, def::Int = 0)::Int =
    (v = get(d, k, def); (v isa Real && !(v isa Bool) && isfinite(Float64(v))) ? round(Int, v) : def)

function _daemon_kv_view(name::String, d::AbstractDict)::_TableView
    ks = sort!(String[string(k) for k in keys(d)])
    m = Dict{String,Any}(string(k) => v for (k, v) in pairs(d))
    raw = Any[m[k] for k in ks]
    vals = if !isempty(raw) && all(v -> v isa Integer && !(v isa Bool), raw)
        Int[Int(v) for v in raw]
    elseif !isempty(raw) && all(v -> v isa AbstractFloat, raw)
        Float64[Float64(v) for v in raw]
    else
        Any[_to_scalar_cell(v) for v in raw]
    end
    return (name = name, columns = (metric = ks, value = vals))
end

function _daemon_workers_view(ws::AbstractVector)::_TableView
    rows = AbstractDict[w for w in ws if w isa AbstractDict]
    any_f = any(w -> get(w, "rss_mb", 0) isa AbstractFloat, rows)
    rss_col = any_f ? Float64[(v = get(w, "rss_mb", 0.0); (v isa Real && !(v isa Bool)) ? Float64(v) : 0.0) for w in rows] :
                      Int[_daemon_int_cell(w, "rss_mb") for w in rows]
    return (name = "workers", columns = (
        index = Int[_daemon_int_cell(w, "index", i - 1) for (i, w) in enumerate(rows)],
        state = String[string(something(get(w, "state", ""), "")) for w in rows],
        pid = Int[_daemon_int_cell(w, "pid") for w in rows],
        rss_mb = rss_col,
        active = Int[_daemon_int_cell(w, "active") for w in rows],
        active_l3 = Int[_daemon_int_cell(w, "active_l3") for w in rows],
        default_threads = Int[_daemon_int_cell(w, "default_threads") for w in rows],
        interactive_threads = Int[_daemon_int_cell(w, "interactive_threads") for w in rows],
        blas_threads = Int[_daemon_int_cell(w, "blas_threads") for w in rows],
        hb_rtt_ms = Int[_daemon_int_cell(w, "hb_rtt_ms") for w in rows],
        completed = Int[_daemon_int_cell(w, "completed") for w in rows],
    ))
end

function _handle_daemon_status(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    sock = daemon_socket_path(; socket = params[:socket])
    info = try daemon_ping(sock) catch; nothing end
    info === nothing && return _TableView[(name = "summary", columns = (key = String["running", "socket"], value = Any[false, sock]))]
    smap, nested = Dict{String,Any}("running" => true, "socket" => sock), Dict{String,Any}()
    for (k, v) in pairs(info)
        ks = string(k)
        (v isa AbstractDict || v isa AbstractVector) ? (nested[ks] = v) : (smap[ks] = v)
    end
    ws = get(nested, "workers", nothing)
    (ws isa AbstractVector && !haskey(smap, "workers_count")) && (smap["workers_count"] = length(ws))
    sks = sort!(collect(keys(smap)))
    views = _TableView[(name = "summary", columns = (key = sks, value = Any[_to_scalar_cell(smap[k]) for k in sks]))]
    ws isa AbstractVector && push!(views, _daemon_workers_view(ws))
    for nk in ("queues", "scheduler", "cache", "compute_dedup")
        nv = get(nested, nk, nothing)
        nv isa AbstractDict && push!(views, _daemon_kv_view(nk, nv))
    end
    for nk in sort!(collect(keys(nested)))
        (nk in ("workers", "queues", "scheduler", "cache", "compute_dedup")) && continue
        nested[nk] isa AbstractDict && push!(views, _daemon_kv_view(nk, nested[nk]))
    end
    return views
end

function _handle_daemon_stop(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    sock = daemon_socket_path(; socket = params[:socket])
    return daemon_stop(sock)
end

function _daemon_socket_connectable(sock::String)::Bool
    if !Sys.iswindows() && !ispath(sock)
        return false
    end
    try
        conn = Sockets.connect(sock)
        try
            close(conn)
        catch
        end
        return true
    catch
        return false
    end
end

function _posix_pid_alive(pid::Int)::Bool
    @static if Sys.iswindows()
        return false
    else
        pid <= 0 && return false
        rc = ccall(:kill, Cint, (Cint, Cint), Cint(pid), Cint(0))
        return rc == Cint(0) || Libc.errno() == Libc.EPERM
    end
end

function _wait_for_daemon_exit(
    sock::String,
    old_pid::Union{Nothing,Int};
    timeout_s::Float64 = 3.0,
    poll_s::Float64 = 0.025,
)::Nothing
    budget_ns = UInt64(round(timeout_s * 1.0e9))
    start_ns = time_ns()
    while true
        if !_daemon_socket_connectable(sock)
            if Sys.iswindows()
                return nothing
            end
            sock_gone = !ispath(sock)
            pid_gone = old_pid !== nothing && !_posix_pid_alive(old_pid)
            if sock_gone || pid_gone
                return nothing
            end
        end
        (time_ns() - start_ns) >= budget_ns && return nothing
        sleep(poll_s)
    end
end

function _handle_daemon_restart(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    sock = daemon_socket_path(; socket = params[:socket])
    stop_resp = nothing
    stop_sent = false
    try
        stop_resp = daemon_stop(sock)
        stop_sent = true
    catch ex
        if ex isa FrdcError && ex.code == "env/daemon-eof"
            stop_sent = true
        end
        # Daemon may not currently be running.
    end
    if stop_sent
        raw_pid = stop_resp isa AbstractDict ? get(stop_resp, "pid", nothing) : nothing
        old_pid = raw_pid isa Integer ? Int(raw_pid) : nothing
        _wait_for_daemon_exit(sock, old_pid)
    end
    serve_daemon(;
        socket = params[:socket],
        idle_seconds = params[:idle_seconds],
        soft_rss_mb = params[:soft_rss_mb],
        hard_rss_mb = params[:hard_rss_mb],
    )
    return Dict{String,Any}("restarted" => true, "socket" => sock)
end

function _handle_cache_stats(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    return cache_stats(GLOBAL_CACHE)
end

function _handle_cache_clear(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    before = cache_stats(GLOBAL_CACHE)
    cache_clear!(GLOBAL_CACHE)
    return Dict{String,Any}(
        "cleared" => true,
        "previous_entries" => get(before, "entries", 0),
        "previous_bytes" => get(before, "total_bytes", 0),
    )
end

function _handle_skill_print(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    rel, txt = read_skill_file(String(params[:file]); env = ctx.env)
    return HandlerResult(
        (file = String[rel], bytes = Int[ncodeunits(txt)], content = String[txt]);
        reports = Dict{String,String}("text" => txt),
    )
end

function _handle_skill_install(params::Dict{Symbol,Any}, ctx::ExecutionContext)
    res = install_skill_bundle(ctx; target = params[:target], agent = params[:agent], force = params[:force])
    return (
        dest = String[String(res["dest"])],
        agent = String[String(res["agent"])],
        files_written = Int[length(res["files"])],
        total_bytes = Int[Int(res["total_bytes"])],
    )
end

"""
    register_core_ops!()

Register all `:core` handle operations and `:control` runtime orchestration
operations (`run`, `schema`, `serve`, `daemon.*`, `cache.*`).
"""
function register_core_ops!()::Nothing
    register_op!(OpSpec(
        "handle.info",
        _handle_info;
        pillar = :core,
        summary = "Inspect JLD2 handle metadata and SHA-256 digest in O(1) without deserializing payload.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = true,
                description = "Path to .jld2 handle or workspace.jld2#key bundle entry.",
            ),
        ],
        upstream_fn = :model_info,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["handle", "metadata", "jld2", "inspect", "core"],
    ))

    register_op!(OpSpec(
        "handle.keys",
        _handle_keys;
        pillar = :core,
        summary = "List entry keys stored in a JLD2 handle or multi-object workspace bundle.",
        params = [
            ParamSpec(
                :handle;
                type = :path,
                required = true,
                description = "Path to .jld2 bundle file.",
            ),
        ],
        upstream_fn = :list_bundle_keys,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["handle", "bundle", "keys", "jld2", "core"],
    ))

    register_op!(OpSpec(
        "handle.show",
        _handle_show;
        pillar = :core,
        summary = "Load a handle and return its structured tabular summary or selected view.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = true,
                description = "Handle reference (.jld2, workspace.jld2#key, or \$node).",
            ),
            ParamSpec(
                :view;
                type = :string,
                required = false,
                default = nothing,
                description = "Optional named view to extract.",
            ),
            ParamSpec(
                :verify_integrity;
                type = :bool,
                required = false,
                default = true,
                description = "Verify SHA-256 integrity digest before deserialization.",
            ),
        ],
        accepts_handle = true,
        supports_plot = true,
        tags = ["handle", "show", "load", "inspect", "core"],
    ))

    register_op!(OpSpec(
        "handle.manifest",
        _handle_manifest;
        pillar = :core,
        summary = "Extract the embedded ReproManifest provenance metadata from a handle.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = true,
                description = "Handle reference (.jld2, workspace.jld2#key, or \$node).",
            ),
        ],
        upstream_fn = :manifest,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["handle", "manifest", "provenance", "reproducibility", "core"],
    ))

    register_op!(OpSpec(
        "handle.diff-manifests",
        _handle_diff_manifests;
        pillar = :core,
        summary = "Compare provenance manifests between two handles and list differences.",
        params = [
            ParamSpec(
                :left;
                type = :handle,
                required = true,
                description = "First handle reference.",
            ),
            ParamSpec(
                :right;
                type = :handle,
                required = true,
                description = "Second handle reference.",
            ),
            ParamSpec(
                :include_timestamp;
                type = :bool,
                required = false,
                default = false,
                description = "Include execution timestamp differences in output.",
                upstream_kwarg = :include_timestamp,
            ),
        ],
        upstream_fn = :diff_manifests,
        upstream_kwargs = [:include_timestamp],
        accepts_handle = true,
        tags = ["handle", "manifest", "diff", "provenance", "core"],
    ))

    register_op!(OpSpec(
        "handle.reproduce",
        _handle_reproduce;
        pillar = :core,
        summary = "Re-verify handle SHA-256 payload integrity and format validity from disk.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = true,
                description = "Handle reference to verify.",
            ),
        ],
        upstream_fn = :load_model,
        upstream_kwargs = [:verify_integrity],
        accepts_handle = true,
        tags = ["handle", "reproduce", "verify", "integrity", "sha256", "core"],
    ))

    register_op!(OpSpec(
        "handle.export-script",
        _handle_export_script;
        pillar = :core,
        summary = "Generate a standalone Julia reproduction script from handle metadata.",
        params = [
            ParamSpec(
                :handle;
                type = :handle,
                required = true,
                description = "Handle reference to generate a script for.",
            ),
            ParamSpec(
                :out;
                type = :path,
                required = false,
                default = nothing,
                description = "Optional output .jl file path.",
            ),
        ],
        upstream_fn = :repro_script,
        upstream_kwargs = Symbol[],
        accepts_handle = true,
        tags = ["handle", "script", "reproducibility", "export", "core"],
    ))

    register_op!(OpSpec(
        "run",
        _handle_run;
        pillar = :control,
        summary = "Execute a declarative multi-step JSON DAG pipeline with zero-copy arena sharing.",
        params = [
            ParamSpec(
                :spec;
                type = :string,
                required = true,
                description = "Inline JSON DAG string, @file.json path, or '-' for stdin.",
            ),
            ParamSpec(
                :on_error;
                type = :string,
                required = false,
                default = nothing,
                choices = ["fail_fast", "continue_independent"],
                description = "Override DAG error handling policy.",
            ),
        ],
        tags = ["dag", "pipeline", "batch", "run", "orchestration", "control"],
    ))

    register_op!(OpSpec(
        "schema",
        _handle_schema;
        pillar = :control,
        summary = "Progressive 3-depth Draft 2020-12 JSON Schema discovery and operation search.",
        params = [
            ParamSpec(
                :pillar;
                type = :string,
                required = false,
                default = nothing,
                description = "Pillar name to inspect operations at Depth 1.",
            ),
            ParamSpec(
                :op;
                type = :string,
                required = false,
                default = nothing,
                description = "Canonical dot-ID operation to inspect full JSON Schema at Depth 2.",
            ),
            ParamSpec(
                :search;
                type = :string,
                required = false,
                default = nothing,
                description = "Keyword query across operation IDs, tags, and summaries.",
            ),
            ParamSpec(
                :pillars;
                type = :string,
                required = false,
                default = nothing,
                description = "Comma-separated pillar filter mask or 'all'.",
            ),
            ParamSpec(
                :limit;
                type = :int,
                required = false,
                default = 15,
                description = "Maximum number of search matches to return.",
            ),
            ParamSpec(
                :okf;
                type = :bool,
                required = false,
                default = false,
                description = "Include optional Tier-3 OKF concept matches in --search results.",
            ),
            ParamSpec(
                :concept;
                type = :string,
                required = false,
                default = nothing,
                description = "Inspect a built-in concept ID or OKF card (e.g. 'timeseries/arima').",
            ),
        ],
        tags = ["schema", "discover", "search", "introspection", "control"],
    ))

    register_op!(OpSpec(
        "serve",
        _handle_serve;
        pillar = :control,
        summary = "Start the concurrent multiplexed JSON-RPC 2.0 MCP server.",
        params = [
            ParamSpec(
                :mcp;
                type = :bool,
                required = false,
                default = true,
                description = "Enable MCP JSON-RPC 2.0 stdio server (pass --no-mcp for dry-run tool-count inspection without starting server).",
            ),
            ParamSpec(
                :mode;
                type = :symbol,
                required = false,
                default = :all,
                choices = ["all", "minimal", "flat"],
                description = "MCP tool surface topology mode.",
            ),
            ParamSpec(
                :pillars;
                type = :string,
                required = false,
                default = "all",
                description = "Comma-separated pillar mask or 'all'.",
            ),
            ParamSpec(
                :ops;
                type = :array_string,
                required = false,
                default = nothing,
                description = "Explicit operation IDs to expose under flat mode.",
            ),
        ],
        tags = ["serve", "mcp", "rpc", "server", "control"],
    ))

    register_op!(OpSpec(
        "daemon.start", _handle_daemon_start;
        pillar = :control,
        summary = "Start the concurrent resident engine daemon listening on the IPC socket.",
        params = [
            ParamSpec(:socket; type = :string, required = false, default = nothing, description = "Override Unix socket or Windows Named Pipe path."),
            ParamSpec(:idle_seconds; type = :int, required = false, default = 1800, description = "Idle auto-shutdown timeout in seconds."),
            ParamSpec(:soft_rss_mb; type = :int, required = false, default = 1536, description = "Soft RSS threshold in MiB triggering cache eviction."),
            ParamSpec(:hard_rss_mb; type = :int, required = false, default = 2048, description = "Hard RSS threshold in MiB triggering graceful recycle."),
            ParamSpec(:foreground; type = :bool, required = false, default = false, description = "Run the single-process Julia daemon in the foreground instead of detaching Overwatch."),
        ],
        tags = ["daemon", "start", "ipc", "server", "control"],
    ))

    register_op!(OpSpec(
        "daemon.status", _handle_daemon_status;
        pillar = :control,
        summary = "Ping the resident engine daemon and report liveness and pool stats.",
        params = [ParamSpec(:socket; type = :string, required = false, default = nothing, description = "Override Unix socket or Windows Named Pipe path.")],
        tags = ["daemon", "status", "health", "ipc", "control"],
    ))

    register_op!(OpSpec(
        "daemon.stop", _handle_daemon_stop;
        pillar = :control,
        summary = "Request graceful shutdown of the resident engine daemon.",
        params = [ParamSpec(:socket; type = :string, required = false, default = nothing, description = "Override Unix socket or Windows Named Pipe path.")],
        tags = ["daemon", "stop", "shutdown", "ipc", "control"],
    ))

    register_op!(OpSpec(
        "daemon.restart", _handle_daemon_restart;
        pillar = :control,
        summary = "Stop any running daemon instance and start a fresh resident engine.",
        params = [
            ParamSpec(:socket; type = :string, required = false, default = nothing, description = "Override Unix socket or Windows Named Pipe path."),
            ParamSpec(:idle_seconds; type = :int, required = false, default = 1800, description = "Idle auto-shutdown timeout in seconds."),
            ParamSpec(:soft_rss_mb; type = :int, required = false, default = 1536, description = "Soft RSS threshold in MiB."),
            ParamSpec(:hard_rss_mb; type = :int, required = false, default = 2048, description = "Hard RSS threshold in MiB."),
        ],
        tags = ["daemon", "restart", "recycle", "ipc", "control"],
    ))

    register_op!(OpSpec(
        "cache.stats",
        _handle_cache_stats;
        pillar = :control,
        summary = "Report content-addressed handle cache utilization, hits, misses, and evictions.",
        params = ParamSpec[],
        tags = ["cache", "stats", "memory", "lru", "control"],
    ))

    register_op!(OpSpec(
        "cache.clear",
        _handle_cache_clear;
        pillar = :control,
        summary = "Evict all entries from the content-addressed handle cache.",
        params = ParamSpec[],
        tags = ["cache", "clear", "memory", "lru", "control"],
    ))

    register_op!(OpSpec(
        "skill.print",
        _handle_skill_print;
        path = ["skill", "print"],
        pillar = :control,
        cost_class = :fast,
        pure_compute = true,
        summary = "Print an embedded Friedman-cli Agent Skill Markdown file offline.",
        params = [
            ParamSpec(
                :file; type = :string, required = false, default = "SKILL.md",
                description = "Skill file or alias (SKILL.md, skill, recipes, structural-dsl, error-recovery, overwatch-env).",
            ),
        ],
        tags = ["skill", "docs", "print", "agent", "control"],
    ))

    register_op!(OpSpec(
        "skill.install",
        _handle_skill_install;
        path = ["skill", "install"],
        pillar = :control,
        cost_class = :fast,
        pure_compute = false,
        summary = "Install the offline 5-file Friedman-cli Agent Skill bundle to a target or agent directory.",
        params = [
            ParamSpec(:target; type = :path, required = false, default = nothing, description = "Optional destination directory (confined to FRDC_DATA_ROOT when set)."),
            ParamSpec(:agent; type = :symbol, required = false, default = :generic, choices = ["generic", "claude", "codex", "antigravity", "cursor"], description = "Target agent skill directory preset when --target is omitted."),
            ParamSpec(:force; type = :bool, required = false, default = false, description = "Overwrite an existing skill installation."),
        ],
        tags = ["skill", "docs", "install", "agent", "control"],
    ))

    return nothing
end
