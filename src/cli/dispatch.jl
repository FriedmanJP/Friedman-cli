# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
    HandlerResult

Internal carrier allowing operation handlers to attach pre-rendered reports,
artifacts, warnings, or an explicit reproducibility manifest alongside the
primary result payload.
"""
struct HandlerResult
    value::Any
    reports::Dict{String,String}
    artifacts::Vector{ArtifactPayload}
    warnings::Vector{String}
    repro_manifest::Union{Nothing,Dict{String,Any}}
end

function HandlerResult(
    value;
    reports::Dict{String,String} = Dict{String,String}(),
    artifacts::Vector{ArtifactPayload} = ArtifactPayload[],
    warnings::Vector{String} = String[],
    repro_manifest::Union{Nothing,Dict{String,Any}} = nothing,
)
    return HandlerResult(value, reports, artifacts, warnings, repro_manifest)
end

function _build_effective_ctx(
    base_ctx::Union{Nothing,ExecutionContext},
    globals::GlobalOpts,
)::ExecutionContext
    if base_ctx === nothing
        return ExecutionContext(
            seed = globals.seed,
            format = globals.format,
            table_layout = globals.table_layout,
            detail = globals.detail,
            wire_precision = globals.precision,
            log_level = globals.log_level,
            agent_id = globals.agent_id === nothing ? _default_agent_id(ENV) : globals.agent_id,
            max_output_bytes = globals.max_output_bytes,
            unsafe_allow_heavy = globals.unsafe_allow_heavy,
        )
    end
    eff_format = (:format in globals.seen || globals.format != :json) ? globals.format : base_ctx.format
    eff_layout = (:table_layout in globals.seen || globals.table_layout != :columnar) ? globals.table_layout : base_ctx.table_layout
    eff_detail = (:detail in globals.seen || globals.detail != :full) ? globals.detail : base_ctx.detail
    eff_prec = (:precision in globals.seen || globals.precision !== nothing) ? globals.precision : base_ctx.wire_precision
    eff_seed = (:seed in globals.seen || globals.seed != UInt64(42)) ? globals.seed : base_ctx.seed
    eff_rng = (:seed in globals.seen || eff_seed != base_ctx.seed) ? Random.Xoshiro(eff_seed) : base_ctx.rng
    eff_log = (:log_level in globals.seen || globals.log_level != Logging.Warn) ? globals.log_level : base_ctx.log_level
    eff_agent = globals.agent_id !== nothing ? globals.agent_id : base_ctx.agent_id
    eff_mob = (:max_output_bytes in globals.seen || globals.max_output_bytes !== nothing) ? globals.max_output_bytes : base_ctx.max_output_bytes
    eff_unsafe = (:unsafe_allow_heavy in globals.seen) ? globals.unsafe_allow_heavy : (globals.unsafe_allow_heavy || base_ctx.unsafe_allow_heavy)
    return ExecutionContext(
        base_ctx.request_id,
        base_ctx.stdout_io,
        base_ctx.stderr_io,
        eff_rng,
        eff_seed,
        base_ctx.cwd,
        base_ctx.data_root,
        base_ctx.env,
        base_ctx.cancel,
        base_ctx.arena,
        eff_format,
        eff_layout,
        eff_detail,
        eff_prec,
        base_ctx.pillar_mask,
        eff_log,
        base_ctx.started_ns,
        eff_agent,
        eff_mob,
        eff_unsafe,
        base_ctx.progress_cb,
        base_ctx.warnings_acc,
    )
end

function _extract_repro_manifest(obj)::Union{Nothing,Dict{String,Any}}
    try
        if MEM.has_manifest(obj)
            return manifest_to_dict(MEM.manifest(obj))
        end
    catch
        return nothing
    end
    return nothing
end

function _envelope_exit_code(env::Envelope)::Int
    env.status == "ok" && return 0
    env.error !== nothing && return env.error.exit_code
    if env.status == "partial" && env.nodes !== nothing
        worst = 0
        for node_info in values(env.nodes)
            if node_info isa AbstractDict
                err_info = get(node_info, "error", nothing)
                if err_info isa AbstractDict
                    code = get(err_info, "exit_code", 5)
                    if code isa Integer && Int(code) > worst
                        worst = Int(code)
                    end
                end
            end
        end
        return worst > 0 ? worst : 5
    end
    return 1
end

const _NON_COMPUTE_SLOT_OPS = (
    "daemon.start",
    "daemon.restart",
    "daemon.status",
    "daemon.stop",
    "job.submit",
    "job.status",
    "job.wait",
    "job.result",
    "job.cancel",
    "job.list",
    "sweep",
    "run",
    "serve",
)

const _OK_ENV_ACCEPTS_CONF =
    :conf_level in Base.kwarg_decl(which(ok_envelope, Tuple{String,Any,ExecutionContext}))

"""
    execute_op(op_id::AbstractString, raw_params::AbstractDict, ctx::ExecutionContext; ...) -> Envelope

Validate parameters, enforce pillar scoping, execute a registered operation
inside `with_execution_context` (and `with_compute_slot` for compute operations),
handle optional `--save` handle persistence, `--save-plot` rendering, automatic
tri-backend report generation, and wrap results or errors in an Envelope v2.
"""
function _preprocess_plot_var_labels(raw_params::AbstractDict)::AbstractDict
    keys_hit = [k for k in ("var_labels", "var-labels", :var_labels) if haskey(raw_params, k) && raw_params[k] isa AbstractString]
    isempty(keys_hit) && return raw_params
    cp = nothing
    for k in keys_hit
        s = strip(String(raw_params[k]))
        if isempty(s)
            cp === nothing && (cp = Dict{Any,Any}(k0 => val for (k0, val) in pairs(raw_params)))
            cp[k] = String[]
        elseif !(startswith(s, "{") || startswith(s, "[") || startswith(s, "\"") ||
                 s in ("true", "false", "null") || tryparse(Float64, s) !== nothing)
            cp === nothing && (cp = Dict{Any,Any}(k0 => val for (k0, val) in pairs(raw_params)))
            cp[k] = String[strip(String(part)) for part in split(s, ",") if !isempty(strip(part))]
        end
    end
    return cp === nothing ? raw_params : cp
end

function execute_op(
    op_id::AbstractString,
    raw_params::AbstractDict,
    ctx::ExecutionContext;
    save = nothing,
    save_plot = nothing,
    plot_theme::Symbol = :default,
    view = nothing,
    select = nothing,
    horizons = nothing,
    shocks = nothing,
    vars = nothing,
    max_rows = nothing,
)::Envelope
    op_str = String(op_id)
    try
        spec = get_op(op_str)
        if spec === nothing
            sug = suggest_unknown_op_error(op_str; pillar_mask = ctx.pillar_mask, op_context = "dispatch")
            throw(FrdcError(
                "usage/unknown-op",
                "Unknown operation '$(op_str)'.";
                exit_code = 2,
                retryable = sug.retryable,
                field = "op",
                got = op_str,
                fix_hint = sug.fix_hint,
                suggested_patch = sug.suggested_patch,
            ))
        end
        if !pillar_enabled(spec.pillar, ctx.pillar_mask)
            throw(FrdcError(
                "usage/pillar-denied",
                "Operation '$(op_str)' belongs to disabled pillar '$(spec.pillar)'.";
                exit_code = 2,
                retryable = false,
                field = "op",
                got = op_str,
                fix_hint = "Enable pillar '$(spec.pillar)' when starting the session (e.g. 'frdc serve --pillars all' or include '$(spec.pillar)').",
            ))
        end

        check_cancelled!(ctx.cancel)
        eff_raw_params = op_str == "plot" ? _preprocess_plot_var_labels(raw_params) : raw_params
        params = coerce_and_validate_params(spec, eff_raw_params)
        check_preflight_guardrails!(spec, params, ctx)

        raw_result = if op_str in _NON_COMPUTE_SLOT_OPS
            with_execution_context(ctx) do
                check_cancelled!(ctx.cancel)
                return spec.handler(params, ctx)
            end
        else
            with_execution_context(ctx) do
                with_compute_slot() do
                    with_compute_dedup(spec, params, ctx) do run_ctx
                        check_cancelled!(run_ctx.cancel)
                        return spec.handler(params, run_ctx)
                    end
                end
            end
        end

        if raw_result isa Envelope
            _append_unique_warnings!(raw_result.warnings, take_warnings!(ctx))
            return apply_output_budget_spill(raw_result, ctx)
        end

        obj = raw_result
        reports = Dict{String,String}()
        artifacts = ArtifactPayload[]
        warnings = String[]
        repro_manifest = nothing

        if raw_result isa HandlerResult
            obj = raw_result.value
            reports = copy(raw_result.reports)
            artifacts = copy(raw_result.artifacts)
            _append_unique_warnings!(warnings, raw_result.warnings)
            repro_manifest = raw_result.repro_manifest
        end
        _append_unique_warnings!(warnings, take_warnings!(ctx))

        if repro_manifest === nothing
            repro_manifest = _extract_repro_manifest(obj)
        end

        if save !== nothing
            art = save_handle(obj, String(save); ctx = ctx)
            push!(artifacts, art)
        end

        if save_plot !== nothing
            part = export_plot(
                obj,
                String(save_plot);
                ctx = ctx,
                theme = plot_theme,
                view = view,
                vars = vars,
            )
            push!(artifacts, part)
        end

        req_conf = get(params, :conf_level, nothing)
        req_conf_f = (req_conf isa Real && !(req_conf isa Bool)) ? Float64(req_conf) : nothing

        if ctx.format in (:text, :latex, :html)
            fmt_key = string(ctx.format)
            if !haskey(reports, fmt_key) &&
               (_is_columnar_namedtuple(obj) || obj isa NamedTuple || _is_columnar_dict(obj) ||
                hasmethod(MEM.report, Tuple{IO,typeof(obj)}))
                rep_text, rep_warns = render_report(
                    obj;
                    backend = ctx.format,
                    conf_level = req_conf_f,
                    max_rows = max_rows,
                )
                reports[fmt_key] = rep_text
                _append_unique_warnings!(warnings, rep_warns)
            end
        end
        _append_unique_warnings!(warnings, take_warnings!(ctx))

        env = if _OK_ENV_ACCEPTS_CONF
            ok_envelope(
                op_str,
                obj,
                ctx;
                reports = reports,
                artifacts = artifacts,
                warnings = warnings,
                view = view,
                select = select,
                horizons = horizons,
                shocks = shocks,
                vars = vars,
                max_rows = max_rows,
                repro_manifest = repro_manifest,
                conf_level = req_conf_f,
            )
        else
            ok_envelope(
                op_str,
                obj,
                ctx;
                reports = reports,
                artifacts = artifacts,
                warnings = warnings,
                view = view,
                select = select,
                horizons = horizons,
                shocks = shocks,
                vars = vars,
                max_rows = max_rows,
                repro_manifest = repro_manifest,
            )
        end
        return apply_output_budget_spill(env, ctx; obj = obj)
    catch ex
        err = map_exception(ex; op = op_str)
        return error_envelope(op_str, err, ctx; warnings = take_warnings!(ctx))
    end
end

function _render_schema_json(schema_dict::Dict{String,Any})::String
    return sprint() do io
        write_json_value(io, schema_dict)
    end
end

const _HELP_PILLAR_SUMMARIES = Dict{Symbol,String}(
    :core => "Handle inspection, manifest verification, reproducibility, and script export.",
    :math => "HAC/Conley/wild-cluster covariance, MIDAS weights, news impact, and matrix conditioning.",
    :data => "Dataset loading, built-in example series, transformations, imputation, and simulation.",
    :timeseries => "Univariate ARIMA/ARDL/NARDL/MIDAS/state-space, filtering, spectral, volatility, and nonlinear models.",
    :multivariate => "VAR, BVAR, SVAR, LP, FAVAR, dynamic factor models, and post-estimation IRF/FEVD/HD.",
    :regression => "Cross-sectional, discrete choice, quantile, panel, IV, DiD, RDD, and GMM regression models.",
    :teststat => "Unit root, cointegration, structural break, panel, missingness, and residual diagnostic tests.",
    :structural => "DSGE, heterogeneous-agent economies, presets, steady states, perturbation, and policy analysis.",
    :io => "Input-output production networks, Leontief/Ghosh multipliers, and shock propagation.",
    :reporting => "Publication-ready text, LaTeX, and HTML tables, citations, and model summaries.",
    :plotting => "Headless SVG, PNG, PDF, and interactive HTML econometric visualizations.",
    :control => "Schema discovery, DAG execution, sweeps, async jobs, cache, skills, daemon, and MCP control.",
)

function _build_top_help_dict(ctx::ExecutionContext)::Dict{String,Any}
    mask = ctx.pillar_mask
    visible = list_ops(; pillar_mask = mask)
    counts = Dict{Symbol,Int}()
    roots = Set{String}()
    for s in visible
        counts[s.pillar] = get(counts, s.pillar, 0) + 1
        push!(roots, isempty(s.path) ? first(split(s.id, ".")) : s.path[1])
    end
    pillar_rows = Dict{String,Any}[]
    for p in mask_to_pillars(mask)
        push!(pillar_rows, Dict{String,Any}(
            "pillar" => string(p),
            "name" => string(p),
            "bit" => Int(PILLAR_BITS[p]),
            "count" => get(counts, p, 0),
            "summary" => get(_HELP_PILLAR_SUMMARIES, p, "Econometric operations for $(p)."),
        ))
    end
    if pillar_enabled(:control, mask) && get(counts, :control, 0) > 0
        push!(pillar_rows, Dict{String,Any}(
            "pillar" => "control",
            "name" => "control",
            "bit" => Int(PILLAR_BITS[:control]),
            "count" => counts[:control],
            "summary" => _HELP_PILLAR_SUMMARIES[:control],
        ))
    end
    gflags = sort!(String[
        collect(_GLOBAL_VALUE_FLAGS)...,
        collect(_GLOBAL_ALIAS_FLAGS)...,
        collect(_GLOBAL_BOOL_FLAGS)...,
    ])
    return Dict{String,Any}(
        "depth" => 0,
        "cli_version" => FRDC_VERSION,
        "mems_version" => MEMS_VERSION,
        "julia_version" => string(VERSION),
        "usage" => "frdc <command> [--<kebab-flag> <value> | --params '{...}']",
        "total_ops" => length(visible),
        "commands" => sort!(collect(roots)),
        "pillars" => pillar_rows,
        "global_flags" => gflags,
        "next_hints" => Dict{String,Any}(
            "inspect_pillar" => "frdc schema --pillar <pillar>",
            "inspect_op" => "frdc schema --op <op_id>",
            "search" => "frdc schema --search <query>",
        ),
    )
end

function _build_prefix_help_dict(prefix::String, ctx::ExecutionContext)::Dict{String,Any}
    pfx = prefix * "."
    visible = OpSpec[s for s in list_ops(; pillar_mask = ctx.pillar_mask) if startswith(s.id, pfx)]
    if isempty(visible)
        all_match = OpSpec[s for s in list_ops() if startswith(s.id, pfx)]
        if !isempty(all_match)
            psym = all_match[1].pillar
            throw(FrdcError(
                "usage/pillar-denied",
                "Operations under '$(replace(prefix, "." => " "))' belong to disabled pillar '$(psym)'.";
                exit_code = 2,
                retryable = false,
                field = "command",
                got = replace(prefix, "." => " "),
                fix_hint = "Enable pillar '$(psym)' when starting the session (e.g. 'frdc serve --pillars all' or include '$(psym)').",
            ))
        end
    end
    entries = Dict{String,Any}[
        Dict{String,Any}(
            "op" => s.id,
            "command" => "frdc " * join(s.path, " "),
            "pillar" => string(s.pillar),
            "summary" => s.summary,
        )
        for s in visible
    ]
    return Dict{String,Any}(
        "depth" => 1,
        "prefix" => prefix,
        "count" => length(entries),
        "operations" => entries,
        "next_hints" => Dict{String,Any}(
            "inspect_op" => "frdc schema --op <op_id>",
            "op_help" => "frdc <command> --help",
        ),
    )
end

function _dispatch_meta_action(
    action::Symbol,
    op::Union{Nothing,OpSpec},
    ctx::ExecutionContext;
    raw_params::Dict{String,Any} = Dict{String,Any}(),
)::Tuple{Int,String}
    if action == :version
        payload = Dict{String,Any}(
            "cli_version" => FRDC_VERSION,
            "mems_version" => MEMS_VERSION,
            "julia_version" => string(VERSION),
        )
        if ctx.format == :text
            txt = "frdc $(payload["cli_version"]) (MacroEconometricModels $(payload["mems_version"]), Julia $(payload["julia_version"]))\n"
            return (0, txt)
        end
        env = ok_envelope("version", payload, ctx)
        return (0, render_output(env, ctx))
    elseif action == :warranty
        txt = sprint(MEM.warranty)
        if ctx.format == :text
            return (0, txt)
        end
        env = ok_envelope("warranty", Dict{String,Any}("text" => txt), ctx; reports = Dict("text" => txt))
        return (0, render_output(env, ctx))
    elseif action == :conditions
        txt = sprint(MEM.conditions)
        if ctx.format == :text
            return (0, txt)
        end
        env = ok_envelope("conditions", Dict{String,Any}("text" => txt), ctx; reports = Dict("text" => txt))
        return (0, render_output(env, ctx))
    else
        help_dict = if op !== nothing
            build_schema_response(Dict{Symbol,Any}(:op => op.id), ctx)
        elseif haskey(raw_params, "_help_prefix")
            _build_prefix_help_dict(String(raw_params["_help_prefix"]), ctx)
        else
            _build_top_help_dict(ctx)
        end
        if ctx.format == :json
            return (0, _render_schema_json(help_dict))
        elseif ctx.format == :text
            return (0, _render_help_text(help_dict))
        end
        env = ok_envelope("schema", help_dict, ctx; reports = Dict("text" => _render_help_text(help_dict)))
        return (0, render_output(env, ctx))
    end
end

function _check_agent_budgets!(globals::GlobalOpts, ctx::ExecutionContext)::Nothing
    bw = globals.budget_wall_ms
    if bw !== nothing
        el = elapsed_ms(ctx)
        if bw <= 0 || el > Float64(bw)
            throw(FrdcError(
                "env/budget-exceeded",
                "Wall-clock budget exceeded ($(round(el; digits = 1)) ms > $(bw) ms).";
                exit_code = 6, retryable = false, field = "budget_wall_ms",
                expected = "<= $(bw) ms", got = "$(round(el; digits = 1)) ms",
                fix_hint = "Increase --budget-wall-ms or submit as an asynchronous job via 'frdc job submit'.",
            ))
        end
    end
    br = globals.budget_ram_mb
    if br !== nothing
        rss = _current_rss_mb()
        if br <= 0 || rss > Float64(br)
            throw(FrdcError(
                "env/budget-exceeded",
                "Memory budget exceeded ($(round(rss; digits = 1)) MiB > $(br) MiB).";
                exit_code = 6, retryable = false, field = "budget_ram_mb",
                expected = "<= $(br) MiB", got = "$(round(rss; digits = 1)) MiB",
                fix_hint = "Increase --budget-ram-mb or reduce problem dimensions.",
            ))
        end
    end
    return nothing
end

function _dispatch_exec_with_budget(
    op_id::String,
    raw_params::Dict{String,Any},
    eff_ctx::ExecutionContext,
    globals::GlobalOpts,
)::Envelope
    try
        _check_agent_budgets!(globals, eff_ctx)
    catch ex
        return error_envelope(op_id, map_exception(ex; op = op_id), eff_ctx)
    end
    bw = globals.budget_wall_ms
    timer = (bw !== nothing && bw > 0) ?
        Timer(_ -> cancel!(eff_ctx.cancel, "budget_wall_ms exceeded"), Float64(bw) / 1000.0) : nothing
    env = try
        execute_op(
            op_id, raw_params, eff_ctx;
            save = globals.save, save_plot = globals.save_plot, plot_theme = globals.plot_theme,
            view = globals.view, select = globals.select, horizons = globals.horizons,
            shocks = globals.shocks, vars = globals.vars, max_rows = globals.max_rows,
        )
    finally
        timer !== nothing && close(timer)
    end
    try
        _check_agent_budgets!(globals, eff_ctx)
    catch ex
        return error_envelope(op_id, map_exception(ex; op = op_id), eff_ctx)
    end
    return env
end

"""
    dispatch(args::Vector{String}; ctx::Union{Nothing,ExecutionContext}=nothing, stdin_io::Union{Nothing,IO}=nothing) -> Tuple{Int,String}

Pure, side-effect-free top-level CLI dispatcher. Parses `args`, constructs an
isolated `ExecutionContext`, executes meta actions, MCP/daemon control commands,
DAG pipelines, or standard operations, and returns `(exit_code, rendered_output)`.
"""
function dispatch(
    args::Vector{String};
    ctx::Union{Nothing,ExecutionContext} = nothing,
    stdin_io::Union{Nothing,IO} = nothing,
)::Tuple{Int,String}
    eff_ctx = nothing
    op_id = ""
    try
        parsed = parse_cli_args(args; stdin_io = stdin_io, ctx = ctx, defer_params = true)
        eff_ctx = _build_effective_ctx(ctx, parsed.globals)
        op_id = parsed.op_id

        if parsed.meta_action !== nothing
            return _dispatch_meta_action(parsed.meta_action, parsed.op, eff_ctx; raw_params = parsed.raw_params)
        end

        raw_params = if parsed.globals.params_raw !== nothing
            _merge_json_params(parsed.raw_params, parsed.globals.params_raw, eff_ctx; stdin_io = stdin_io)
        else
            parsed.raw_params
        end

        if parsed.op_id == "serve"
            spec = parsed.op
            params = coerce_and_validate_params(spec, raw_params)
            if params[:mcp] !== false
                eff_mask = eff_ctx.pillar_mask & parse_pillar_mask(String(params[:pillars]); pointer_path = "/params/pillars")
                in_stream = stdin_io !== nothing ? stdin_io : (ctx === nothing ? Base.stdin : IOBuffer())
                out_stream = (ctx === nothing && (stdin_io === nothing || stdin_io === Base.stdin)) ? Base.stdout : eff_ctx.stdout_io
                with_execution_context(eff_ctx) do
                    serve_mcp(
                        in_stream,
                        out_stream;
                        mode = params[:mode],
                        pillar_mask = eff_mask,
                        ops_filter = params[:ops],
                    )
                end
                rendered = out_stream isa IOBuffer ? String(take!(out_stream)) : ""
                return (0, rendered)
            end
        end

        if parsed.op_id == "schema" &&
           eff_ctx.format == :json &&
           parsed.globals.save === nothing &&
           parsed.globals.save_plot === nothing
            try
                _check_agent_budgets!(parsed.globals, eff_ctx)
                check_cancelled!(eff_ctx.cancel)
                params = coerce_and_validate_params(parsed.op, raw_params)
                schema_dict = build_schema_response(params, eff_ctx)
                _check_agent_budgets!(parsed.globals, eff_ctx)
                return (0, _render_schema_json(schema_dict))
            catch ex
                err = map_exception(ex; op = "schema")
                env = error_envelope("schema", err, eff_ctx)
                return (_envelope_exit_code(env), render_output(env, eff_ctx))
            end
        end

        eff_params = if parsed.op_id == "run" && get(raw_params, "spec", nothing) == "-" && stdin_io !== nothing
            raw_copy = copy(raw_params)
            raw_copy["spec"] = read(stdin_io, String)
            raw_copy
        else
            raw_params
        end

        env = _dispatch_exec_with_budget(parsed.op_id, eff_params, eff_ctx, parsed.globals)
        return (_envelope_exit_code(env), render_output(env, eff_ctx))
    catch ex
        err = map_exception(ex; op = isempty(op_id) ? nothing : op_id)
        fallback_ctx = eff_ctx !== nothing ? eff_ctx : (ctx === nothing ? ExecutionContext() : ctx)
        env = error_envelope(op_id, err, fallback_ctx)
        return (err.exit_code, render_output(env, fallback_ctx))
    end
end
