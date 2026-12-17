# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# ParallelTestRunner.jl test entry point for Friedman-cli v2.0.1.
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

init_worker_code = :(begin
    include($_fixtures_path)
    include($_contracts_path)
end)

init_code = quote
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

exeflags = ["--threads=$(_worker_threads)"]
worker_env = Pair{String,String}["OPENBLAS_NUM_THREADS" => "1"]

function test_worker(name::AbstractString, iwc)
    if startswith(name, "concurrency/")
        return ParallelTestRunner.addworker(;
            init_worker_code = iwc,
            exeflags = exeflags,
            env = worker_env,
        )
    end
    return nothing
end

tier_label = join(sort!(collect(_active_tiers)), "+")
println(
    "Friedman tests: tiers=",
    tier_label,
    ", ",
    length(testsuite),
    " file(s), ",
    _worker_threads,
    " threads/worker",
)

if _args.list === nothing && isempty(testsuite)
    println("No test files matched the selected tier(s)/filters; skipping worker launch.")
else
    runtests(
        Friedman,
        _args;
        testsuite = testsuite,
        init_code = init_code,
        init_worker_code = init_worker_code,
        test_worker = test_worker,
        exeflags = exeflags,
        env = worker_env,
    )
end
