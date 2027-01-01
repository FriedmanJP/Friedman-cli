# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

module Friedman

using Dates
using JLD2
using JSON3
using LinearAlgebra
using Logging
import MacroEconometricModels
using Printf
using Random
using SHA
using Sockets
using Statistics
using Tables

const MEM = MacroEconometricModels
const FRDC_VERSION = let v = pkgversion(@__MODULE__)
    v === nothing ? "2.1.2" : string(v)
end
const MEMS_VERSION = let v = pkgversion(MacroEconometricModels)
    v === nothing ? "2.2.3" : string(v)
end

public FRDC_VERSION, MEMS_VERSION
public FrdcError, error_policy, exit_code_for, error_exit_class, map_exception, error_to_dict
public CancellationToken, cancel!, cancel_reason, is_cancelled, check_cancelled!
public ObjectArena, arena_put!, arena_get, arena_has, arena_refcount, arena_release!, arena_keys, arena_clear!
public ExecutionContext, child_context, ACTIVE_CTX, current_ctx, with_execution_context, elapsed_ms
public SchedulerState, GLOBAL_SCHEDULER, with_compute_slot, scheduler_stats
public CacheEntry, CacheState, ContentAddressableCache, GLOBAL_CACHE
public cache_get_or_load, cache_put!, cache_get, cache_stats, cache_clear!, cache_evict_to!
public worker_memory_budget_mb, max_op_memory_mb, estimate_op_memory_mb, check_preflight_guardrails!
public ComputeDedupCache, GLOBAL_COMPUTE_DEDUP, compute_dedup_key, with_compute_dedup, compute_dedup_stats, compute_dedup_clear!
public CompiledEconomyCache, GLOBAL_COMPILED_CACHE, compiled_cache_key, compiled_cache_get_or_compile, compiled_cache_stats, compiled_cache_clear!
public resolve_parallel_mode, check_distributed_budget, distributed_loaded, serve_dist_worker, with_distributed_burst
public parse_dag_spec, validate_dag, execute_dag
public FRDIPC_MAGIC, FRDIPC_VERSION, FRDIPC_HEADER_SIZE, FRDIPC_VERSION_3, FRDIPC_HEADER_V3_SIZE
public MSG_PING, MSG_PONG, MSG_EXEC_REQ, MSG_EXEC_DONE, MSG_CANCEL_REQ, MSG_MCP_CALL, MSG_MCP_RESULT, MSG_SHUTDOWN
public MSG_HELLO, MSG_HELLO_ACK, MSG_JOB_ACCEPTED, MSG_JOB_QUERY, MSG_JOB_STATE, MSG_PROGRESS, MSG_REJECTED
public MSG_WORKER_HELLO, MSG_WORKER_HEARTBEAT, MSG_WORKER_CONTROL
public FLAG_ASYNC_ALLOWED, FLAG_DETACHED, FLAG_STREAM_PROGRESS, FLAG_LANE_MASK, FLAG_PRIO_MASK
public FLAG_NO_COALESCE, FLAG_INTERNAL_WORKER, FLAG_SOLO_PARALLEL
public IPCFrame, write_frame, read_frame
public daemon_socket_path, serve_daemon, daemon_ping, daemon_request, daemon_stop
public serve_worker
public build_mcp_tools, serve_mcp
public MCP_BOOTSTRAP_INSTRUCTIONS, DOC_RESOURCE_SPECS, SKILL_BUNDLE_FILES
public list_doc_resources, list_doc_resource_templates, read_doc_resource
public skill_bundle_files, read_skill_file, install_skill_bundle
public PILLAR_ORDER, PILLAR_BITS, PILLAR_ALL_MASK, parse_pillar_mask, mask_to_pillars, pillar_enabled
public ParamSpec, OpSpec, op_json_schema, coerce_and_validate_params
public register_op!, get_op, get_op_by_path, list_ops, search_ops, clear_registry!
public HandleRef, parse_handle_ref, resolve_confined_path
public frdc_build_info, manifest_to_dict, diff_manifests, export_julia_script
public save_handle, load_handle, inspect_handle, list_handle_keys, save_bundle_batch!
public read_csv_columns, write_csv_columns
public load_timeseries_input, load_panel_input, load_crosssection_input, load_matrix_input, load_vector_input
public extract_tables, list_views
public TablePayload, ArtifactPayload, Envelope, slice_columns, ok_envelope, error_envelope, write_json_value
public render_report, render_output, apply_output_budget_spill
public export_plot, describe_plot_target
public GlobalOpts, ParsedCommand, parse_cli_args, build_schema_response
public HandlerResult, execute_op, dispatch
public main, julia_main

# 1. Core error taxonomy & concurrent engine foundations
include("output/error_policy.jl")
include("output/errors.jl")
include("engine/cancel.jl")
include("engine/arena.jl")
include("engine/context.jl")
include("engine/scheduler.jl")
include("engine/cache.jl")

# 2. Declarative operation registry & schema generation
include("registry/spec.jl")
include("registry/bounds.jl")
include("registry/registry.jl")
include("output/sentence_builders.jl")
include("engine/sqlite_bridge.jl")
include("registry/search.jl")

# 3. Pure-Base tabular I/O & native Tables.jl output rendering
include("io/csv_reader.jl")
include("structural/economy_ir_helpers.jl")
include("output/views.jl")
include("output/struct_views.jl")
include("output/confint_views.jl")
include("output/model_views.jl")
include("output/did_views.jl")
include("output/test_meta.jl")
include("output/envelope.jl")
include("output/report_normalize.jl")
include("output/render.jl")
include("output/spill.jl")

# 4. Pure JLD2 v2 storage, reproducibility & container loaders
include("storage/ref.jl")
include("build_info.jl")
include("storage/repro.jl")
include("storage/file_locks.jl")
include("storage/jld2_store.jl")
include("storage/bundle_batch.jl")
include("io/container_hints.jl")
include("io/containers.jl")

# 4b. Dynamic pre-flight guardrails, semantic compute singleflight & optional Distributed burst mode
include("engine/guardrails.jl")
include("engine/compute_dedup.jl")
include("engine/distributed_burst.jl")

# 5. Headless plotting adapter
include("plotting/plot_transforms.jl")
include("plotting/plot_adapter.jl")

# 6. CLI parser, schema discovery & dispatcher
include("cli/types.jl")
include("cli/parser.jl")
include("cli/schema.jl")
include("cli/dispatch.jl")

# 7. DAG executor, FRDIPC v2/v3 binary framing, resident daemon, pooled worker & concurrent MCP
include("engine/dag.jl")
include("engine/ipc.jl")
include("engine/daemon_socket.jl")
include("engine/daemon.jl")
include("engine/worker.jl")
include("engine/embedded_docs.jl")
include("engine/mcp.jl")

# 8. Structural Macro v2 zero-eval DSL sandbox, CompiledEconomy IR cache, Presets & declarative builders
include("structural/dsl_allowlist.jl")
include("structural/compiled_cache.jl")
include("structural/dsl_sandbox.jl")
include("structural/presets.jl")
include("structural/builders.jl")
include("structural/builders_solve_est.jl")

# 9. Econometric, structural, reporting & plotting pillars
include("pillars/core_handle.jl")
include("pillars/handle_compare.jl")
include("pillars/jobs.jl")
include("pillars/math.jl")
include("pillars/data.jl")
include("pillars/data_ergonomics.jl")
include("pillars/data_panel_ops.jl")
include("pillars/data_imputation.jl")
include("pillars/data_transform.jl")
include("pillars/data_frequency.jl")
include("pillars/data_simulate.jl")
include("pillars/timeseries_filter_spectral.jl")
include("pillars/timeseries_estimate.jl")
include("pillars/timeseries_vol_nonlinear.jl")
include("pillars/multivariate_estimate.jl")
include("pillars/multivariate_factor_select.jl")
include("pillars/multivariate_identify.jl")
include("pillars/post_estimation_helpers.jl")
include("pillars/post_estimation.jl")
include("pillars/regression_guards.jl")
include("pillars/regression_cross.jl")
include("pillars/regression_panel_gmm.jl")
include("pillars/teststat_unitroot_coint.jl")
include("pillars/teststat_panel_diag.jl")
include("pillars/v220_ts_teststat.jl")
include("pillars/structural_solve.jl")
include("pillars/structural_empirical.jl")
include("pillars/structural_policy.jl")
include("pillars/structural_policy_ext.jl")
include("pillars/structural_analysis.jl")
include("pillars/io.jl")
include("pillars/reporting.jl")
include("pillars/plotting.jl")
include("pillars/sweep.jl")

function _register_all_ops!()::Nothing
    register_core_ops!()
    register_handle_compare_ops!()
    register_job_ops!()
    register_math_ops!()
    register_data_ops!()
    register_data_ergonomics_ops!()
    register_data_panel_ops!()
    register_data_imputation_ops!()
    register_data_transform_ops!()
    register_data_frequency_ops!()
    register_data_simulate_ops!()
    register_timeseries_filter_spectral_ops!()
    register_timeseries_estimate_ops!()
    register_timeseries_vol_nonlinear_ops!()
    register_multivariate_estimate_ops!()
    register_multivariate_factor_select_ops!()
    register_multivariate_identify_ops!()
    register_post_estimation_ops!()
    register_regression_cross_ops!()
    register_regression_panel_gmm_ops!()
    register_teststat_unitroot_coint_ops!()
    register_teststat_panel_diag_ops!()
    register_v220_ts_teststat_ops!()
    register_structural_solve_ops!()
    register_structural_empirical_ops!()
    register_structural_policy_ops!()
    register_structural_policy_ext_ops!()
    register_structural_analysis_ops!()
    register_io_ops!()
    register_reporting_ops!()
    register_plotting_ops!()
    register_sweep_ops!()
    return nothing
end

_register_all_ops!()

include("precompile.jl")

function __init__()
    if isempty(list_ops())
        _register_all_ops!()
    end
    return nothing
end

function (@main)(args::Vector{String})::Cint
    if !isempty(args) && args[1] == "__worker"
        pipe_override = _parse_worker_pipe_arg(args)
        try
            return Cint(serve_worker(; pipe_path = pipe_override))
        catch ex
            err = map_exception(ex)
            try
                write(stderr, err.message, '\n')
                flush(stderr)
            catch
            end
            return Cint(err.exit_code)
        end
    elseif !isempty(args) && args[1] == "__dist-worker"
        try
            return Cint(serve_dist_worker())
        catch ex
            err = map_exception(ex)
            try
                write(stderr, err.message, '\n')
                flush(stderr)
            catch
            end
            return Cint(err.exit_code)
        end
    end
    code, out = dispatch(args; stdin_io = stdin)
    if !isempty(out)
        try
            write(stdout, out)
            if !endswith(out, '\n')
                write(stdout, '\n')
            end
            flush(stdout)
        catch ex
            ex isa Base.IOError || rethrow()
        end
    end
    return Cint(code)
end

Base.@ccallable function julia_main()::Cint
    return main(copy(ARGS))
end

end # module Friedman
