# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# ParallelTestRunner.jl test entry point for Friedman-cli v2.0.2.
#
# Usage:
#   julia --project=. -e 'using Pkg; Pkg.test(; test_args=["--lint"])'
#   julia --project=. -e 'using Pkg; Pkg.test(; test_args=["--unit", "--jobs=2"])'
#
# Tier flags (combinable; default with no tier flags runs lint + unit + contracts):
#   --lint | --unit | --contracts | --concurrency | --slow
#
# Standard runner flags:
#   --jobs=N|auto | --worker-threads=N | --list | --verbose | --quickfail | [!]FILTER...

using ParallelTestRunner
using Friedman

const TEST_ROOT = @__DIR__
const TIER_DIRS = ("lint", "unit", "contracts", "concurrency", "slow")
const DEFAULT_TIERS = Set(["lint", "unit", "contracts"])
const ISOLATED_TESTS = Set{String}(["contracts/test_jobs_sweep_distributed"])

# Static finite LPT duration priors (seconds) seeded for cold caches so no test
# defaults to `Inf` in ParallelTestRunner.TestHistory and preempts heavy suites.
const _DEFAULT_LPT_SECONDS = Dict{String,Float64}(
    # Contracts (17)
    "contracts/test_contracts_structural_v21" => 260.0,
    "contracts/test_contracts_multivariate_est_full" => 240.0,
    "contracts/test_contracts_structural_full" => 230.0,
    "contracts/test_contracts_regression_full" => 220.0,
    "contracts/test_contracts_timeseries_full" => 210.0,
    "contracts/test_golden_values" => 195.0,
    "contracts/test_contracts_multivariate_id_post_full" => 190.0,
    "contracts/test_contracts_teststat_full" => 175.0,
    "contracts/test_contracts_structural_deep" => 165.0,
    "contracts/test_contracts_data_math_io_full" => 150.0,
    "contracts/test_jobs_sweep_distributed" => 140.0,
    "contracts/test_contracts_structural_dag" => 130.0,
    "contracts/test_contracts_multivariate" => 90.0,
    "contracts/test_contracts_post_est_and_diag_edges" => 85.0,
    "contracts/test_contracts_regression_teststat" => 75.0,
    "contracts/test_contracts_timeseries" => 65.0,
    "contracts/test_contracts_data_math_io" => 55.0,
    # Concurrency (6)
    "concurrency/test_overwatch_pool" => 120.0,
    "concurrency/test_daemon_and_mcp_chaos" => 95.0,
    "concurrency/test_c99_thin_wrapper" => 70.0,
    "concurrency/test_engine_hardening" => 60.0,
    "concurrency/test_mcp_mux_v2" => 50.0,
    "concurrency/test_context_and_cache_stress" => 35.0,
    # Unit (14)
    "unit/test_output_and_plotting" => 55.0,
    "unit/test_structural_dsl_builders_presets_contracts" => 50.0,
    "unit/test_dsl_sandbox" => 40.0,
    "unit/test_storage_io_core_plot_report" => 35.0,
    "unit/test_engine_cli_storage_io_edge_contracts" => 32.0,
    "unit/test_jobs_compare_and_coverage" => 30.0,
    "unit/test_guardrails_and_dedup" => 28.0,
    "unit/test_cli_output_errors_contracts" => 26.0,
    "unit/test_parser_and_schema" => 24.0,
    "unit/test_storage_and_io" => 22.0,
    "unit/test_engine_protocol_edge_cases" => 20.0,
    "unit/test_embedded_docs_and_mcp_resources" => 18.0,
    "unit/test_engine_context_cache" => 15.0,
    "unit/test_aqua" => 12.0,
    # Lint (5)
    "lint/test_upstream_parity_lint" => 12.0,
    "lint/test_spec_signature_lint" => 10.0,
    "lint/test_concurrency_hygiene_lint" => 8.0,
    "lint/test_clean_history_license_lint" => 6.0,
    "lint/test_reporting_plotting_lint" => 5.0,
)

function discover_tests(root::AbstractString)::Dict{String,Expr}
    tests = Dict{String,Expr}()
    for tier in TIER_DIRS
        base = joinpath(root, tier)
        isdir(base) || continue
        for (dir, _, files) in walkdir(base)
            for f in files
                (startswith(f, "test_") && endswith(f, ".jl")) || continue
                full = joinpath(dir, f)
                rel = replace(relpath(full, root), '\\' => '/')
                name = rel[1:(end - 3)]
                tests[name] = :(include($full))
            end
        end
    end
    return tests
end

function _normalize_cli_arg(arg::AbstractString)::String
    s = String(arg)
    startswith(s, "--") && return s
    neg = startswith(s, "!")
    body = neg ? s[2:end] : s
    body = replace(body, '\\' => '/')
    startswith(body, "test/") && (body = body[6:end])
    endswith(body, ".jl") && (body = body[1:(end - 3)])
    return neg ? ("!" * body) : body
end

const _raw_args = String[_normalize_cli_arg(a) for a in ARGS if a != "--jobs=auto"]
const _args = parse_args(
    _raw_args;
    custom = ["lint", "unit", "contracts", "concurrency", "slow", "worker-threads"],
)

const _selected_tiers = Set{String}()
for tier in TIER_DIRS
    if _args.custom[tier] !== nothing
        push!(_selected_tiers, tier)
    end
end
const _active_tiers = isempty(_selected_tiers) ? DEFAULT_TIERS : _selected_tiers

const _worker_threads = let w = _args.custom["worker-threads"]
    w === nothing ? 2 : parse(Int, something(w))
end

testsuite = discover_tests(TEST_ROOT)
if filter_tests!(testsuite, _args)
    for name in collect(keys(testsuite))
        tier = String(first(split(name, '/')))
        (tier in _active_tiers) || delete!(testsuite, name)
    end
end

const _fixtures_path = joinpath(TEST_ROOT, "harness", "fixtures.jl")
const _contracts_path = joinpath(TEST_ROOT, "harness", "contracts.jl")

const _lint_only = (_active_tiers == Set(["lint"]) && isempty(_args.positionals)) ||
                   (!isempty(testsuite) && all(k -> startswith(k, "lint/"), keys(testsuite)))

init_worker_code = _lint_only ? :(begin
    include($_fixtures_path)
end) : :(begin
    include($_fixtures_path)
    include($_contracts_path)
end)

init_code = _lint_only ? quote
    using Test
    using Random
    using LinearAlgebra
    using Statistics
    using Dates
    using SHA
    using Tables
    using JSON3
    using JLD2
    using MacroEconometricModels
    using Friedman
    using Main.TestFixtures
    const TEST_ROOT = $TEST_ROOT
end : quote
    using Test
    using Random
    using LinearAlgebra
    using Statistics
    using Dates
    using SHA
    using Tables
    using JSON3
    using JLD2
    using MacroEconometricModels
    using Friedman
    using Main.TestFixtures
    using Main.TestContracts
    const TEST_ROOT = $TEST_ROOT
end

function _effective_jobs(args, ntests::Int)::Int
    n = max(1, ntests)
    if args.jobs !== nothing
        return clamp(something(args.jobs), 1, n)
    end
    env_jobs = tryparse(Int, strip(get(ENV, "PTR_NUM_JOBS", "")))
    if env_jobs !== nothing
        return clamp(env_jobs, 1, n)
    end
    return clamp(ParallelTestRunner.default_njobs(), 1, n)
end

function _compute_max_worker_rss(eff_jobs::Int)::Int64
    raw_env = strip(get(ENV, "JULIA_TEST_MAXRSS_MB", ""))
    if !isempty(raw_env)
        return parse(Int64, raw_env) * Int64(2)^20
    end
    total_mem = Int64(Sys.total_memory())
    if total_mem >= Int64(14) * Int64(2)^30
        return (eff_jobs <= 2 ? Int64(6144) : Int64(4500)) * Int64(2)^20
    end
    return Int64(4800) * Int64(2)^20
end

const _eff_jobs = _effective_jobs(_args, length(testsuite))
const _max_worker_rss = _compute_max_worker_rss(_eff_jobs)

const _shared_c99_dir, _owns_shared_c99_dir = let existing = strip(get(ENV, "FRDC_TEST_SHARED_C99_DIR", ""))
    if !isempty(existing)
        (existing, false)
    elseif _args.list === nothing && !isempty(testsuite)
        (mktempdir(; prefix = "frdc_c99_shared_", cleanup = false), true)
    else
        ("", false)
    end
end
if _owns_shared_c99_dir && !isempty(_shared_c99_dir)
    atexit() do
        try
            isdir(_shared_c99_dir) && rm(_shared_c99_dir; recursive = true, force = true)
        catch
        end
    end
end

exeflags = ["--threads=$(_worker_threads)"]
worker_env = Pair{String,String}["OPENBLAS_NUM_THREADS" => "1"]
!isempty(_shared_c99_dir) && push!(worker_env, "FRDC_TEST_SHARED_C99_DIR" => _shared_c99_dir)

function test_worker(name::AbstractString, iwc = :())
    if String(name) in ISOLATED_TESTS
        return ParallelTestRunner.addworker(;
            init_worker_code = iwc,
            exeflags = exeflags,
            env = worker_env,
        )
    end
    return nothing
end

tier_label = join(sort!(collect(_active_tiers)), "+")
_hist_tier = isempty(testsuite) ? tier_label :
    join(sort!(unique!(String[String(first(split(k, '/'))) for k in keys(testsuite)])), "+")
_history_key = replace("$(_hist_tier)-cov$(Base.JLOptions().code_coverage)", r"[^\w.-]" => "_")

println(
    "Friedman tests: tiers=",
    tier_label,
    ", ",
    length(testsuite),
    " file(s), ",
    _worker_threads,
    " threads/worker, max_rss=",
    div(_max_worker_rss, Int64(2)^20),
    " MiB, history=",
    _history_key,
)

if _args.list === nothing && isempty(testsuite)
    println("No test files matched the selected tier(s)/filters; skipping worker launch.")
else
    if _args.list === nothing && !isempty(testsuite)
        stored_durs, _ = ParallelTestRunner.TestHistory.load_test_history(Friedman, _history_key)
        seed_durs = Dict{String,Float64}(
            k => get(_DEFAULT_LPT_SECONDS, k, 10.0) for k in keys(testsuite) if !haskey(stored_durs, k) || !isfinite(stored_durs[k])
        )
        if !isempty(seed_durs)
            ParallelTestRunner.TestHistory.update_test_history!(
                Friedman, seed_durs, Set{String}(), Set{String}(); history_key = _history_key,
            )
        end
    end
    runtests(
        Friedman,
        _args;
        testsuite = testsuite,
        init_code = init_code,
        init_worker_code = init_worker_code,
        test_worker = test_worker,
        exeflags = exeflags,
        env = worker_env,
        max_worker_rss = _max_worker_rss,
        history_key = _history_key,
    )
end
