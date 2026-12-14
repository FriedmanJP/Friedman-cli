# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using JSON3
using Logging
using Friedman

@testset "Engine: ExecutionContext, CancellationToken, Cache, Arena, FRDIPC, DAG, and MCP" begin
    @testset "ExecutionContext ScopedValues isolation across concurrent tasks" begin
        n_tasks = 8
        tasks = map(1:n_tasks) do i
            Threads.@spawn begin
                ctx = Friedman.ExecutionContext(;
                    request_id = "iso-$(i)",
                    seed = UInt64(100 + i),
                    format = iseven(i) ? :json : :csv,
                    pillar_mask = Friedman.parse_pillar_mask(iseven(i) ? "core" : "reporting"),
                    log_level = Logging.Warn,
                )
                return Friedman.with_execution_context(ctx) do
                    sleep(0.01)
                    active = Friedman.current_ctx()
                    return (
                        req = active.request_id,
                        seed = active.seed,
                        fmt = active.format,
                        mask = active.pillar_mask,
                        elapsed = Friedman.elapsed_ms(active),
                    )
                end
            end
        end
        results = fetch.(tasks)
        for (i, r) in enumerate(results)
            @test r.req == "iso-$(i)"
            @test r.seed == UInt64(100 + i)
            @test r.fmt === (iseven(i) ? :json : :csv)
            @test r.mask == Friedman.parse_pillar_mask(iseven(i) ? "core" : "reporting")
            @test r.elapsed >= 0.0
        end

        # Outside with_execution_context, current_ctx() constructs a fresh default
        outer = Friedman.current_ctx()
        @test outer isa Friedman.ExecutionContext
        @test !startswith(outer.request_id, "iso-")
    end

    @testset "CancellationToken atomic cancel and deadline semantics" begin
        tok = Friedman.CancellationToken()
        @test !Friedman.is_cancelled(tok)
        @test Friedman.check_cancelled!(tok) === nothing

        Friedman.cancel!(tok, "client disconnect")
        @test Friedman.is_cancelled(tok)
        @test Friedman.cancel_reason(tok) == "client disconnect"

        # Subsequent cancel! preserves original reason
        Friedman.cancel!(tok, "later reason")
        @test Friedman.cancel_reason(tok) == "client disconnect"

        caught = try
            Friedman.check_cancelled!(tok)
            nothing
        catch e
            e
        end
        @test caught isa Friedman.FrdcError
        @test caught.code == "env/cancelled"
        @test caught.exit_code == 6
        @test occursin("client disconnect", caught.message)

        # Deadline auto-cancellation
        timed = Friedman.CancellationToken(; timeout_ms = 5)
        sleep(0.02)
        @test Friedman.is_cancelled(timed)
    end

    @testset "ContentAddressableCache singleflight coalescing and LRU eviction" begin
        cache = Friedman.ContentAddressableCache(; max_bytes = 256 * 1024)
        loader_calls = Threads.Atomic{Int}(0)
        barrier = Base.Event()

        tasks = map(1:8) do _
            Threads.@spawn begin
                wait(barrier)
                return Friedman.cache_get_or_load(cache, "sha256:singleflight") do
                    Threads.atomic_add!(loader_calls, 1)
                    sleep(0.04)
                    return collect(1:64)
                end
            end
        end
        notify(barrier)
        vals = fetch.(tasks)

        @test loader_calls[] == 1
        @test all(v -> v == collect(1:64), vals)
        st = Friedman.cache_stats(cache)
        @test st["entries"] == 1
        @test st["misses"] == 1
        @test st["coalesced"] >= 1

        # Loader error does not poison future loads
        @test_throws ErrorException Friedman.cache_get_or_load(cache, "sha256:err") do
            throw(ErrorException("transient load error"))
        end
        recovered = Friedman.cache_get_or_load(cache, "sha256:err", () -> "ok")
        @test recovered == "ok"

        # LRU eviction down to target bytes
        Friedman.cache_put!(cache, "k1", fill(1.0, 200); est_bytes = 2000)
        Friedman.cache_put!(cache, "k2", fill(2.0, 200); est_bytes = 2000)
        evicted = Friedman.cache_evict_to!(cache, 2000)
        @test evicted >= 1
        @test Friedman.cache_stats(cache)["total_bytes"] <= 2000

        Friedman.cache_clear!(cache)
        @test Friedman.cache_stats(cache)["entries"] == 0
    end

    @testset "ObjectArena reference counting and cleanup" begin
        arena = Friedman.ObjectArena()
        payload = (a = 1, b = [2.0, 3.0])
        Friedman.arena_put!(arena, "step_a", payload, 2)
        @test Friedman.arena_has(arena, "step_a")
        @test Friedman.arena_refcount(arena, "step_a") == 2
        @test Friedman.arena_get(arena, "step_a") === payload
        @test Friedman.arena_keys(arena) == ["step_a"]

        @test Friedman.arena_release!(arena, "step_a") === false
        @test Friedman.arena_refcount(arena, "step_a") == 1
        @test Friedman.arena_has(arena, "step_a")

        @test Friedman.arena_release!(arena, "step_a") === true
        @test !Friedman.arena_has(arena, "step_a")
        @test Friedman.arena_refcount(arena, "step_a") == 0

        missing_err = try
            Friedman.arena_get(arena, "step_a")
            nothing
        catch e
            e
        end
        @test missing_err isa Friedman.FrdcError
        @test missing_err.code == "usage/dag-ref"
        @test missing_err.exit_code == 2

        Friedman.arena_put!(arena, "temp", 99, 1)
        Friedman.arena_clear!(arena)
        @test isempty(Friedman.arena_keys(arena))
    end

    @testset "FRDIPC v2 binary frame round-trip and error guards" begin
        io = IOBuffer()
        f1 = Friedman.IPCFrame(Friedman.MSG_PING, UInt8[]; flags = UInt16(0x0001), req_id = UInt32(7))
        f2 = Friedman.IPCFrame(Friedman.MSG_EXEC_REQ, "{\"argv\":[\"schema\"]}"; flags = UInt16(0x0003), req_id = UInt32(42))
        Friedman.write_frame(io, f1)
        Friedman.write_frame(io, f2)

        raw_bytes = take!(copy(io))
        @test length(raw_bytes) == 16 + 16 + length(f2.payload)
        # Big-endian magic 0x46524432 ("FRD2") and version 2
        @test raw_bytes[1:4] == UInt8[0x46, 0x52, 0x44, 0x32]
        @test raw_bytes[5] == UInt8(2)

        seekstart(io)
        r1 = Friedman.read_frame(io)
        r2 = Friedman.read_frame(io)
        r3 = Friedman.read_frame(io)
        @test r1 !== nothing && r1.msg_type == Friedman.MSG_PING && r1.flags == UInt16(1) && r1.req_id == UInt32(7) && isempty(r1.payload)
        @test r2 !== nothing && r2.msg_type == Friedman.MSG_EXEC_REQ && r2.flags == UInt16(3) && r2.req_id == UInt32(42) && r2.payload == f2.payload
        @test r3 === nothing

        # Corrupt magic rejected
        bad_magic = copy(raw_bytes[1:16])
        bad_magic[1] = 0x00
        err_magic = try
            Friedman.read_frame(IOBuffer(bad_magic))
            nothing
        catch e
            e
        end
        @test err_magic isa Friedman.FrdcError
        @test err_magic.code == "env/ipc-bad-magic"
        @test err_magic.exit_code == 6

        # Bad version rejected
        bad_ver = copy(raw_bytes[1:16])
        bad_ver[5] = 0x99
        err_ver = try
            Friedman.read_frame(IOBuffer(bad_ver))
            nothing
        catch e
            e
        end
        @test err_ver isa Friedman.FrdcError
        @test err_ver.code == "env/ipc-bad-version"

        # Truncated header rejected
        err_trunc = try
            Friedman.read_frame(IOBuffer(raw_bytes[1:8]))
            nothing
        catch e
            e
        end
        @test err_trunc isa Friedman.FrdcError
        @test err_trunc.code == "env/ipc-truncated"
    end

    @testset "DAG topological wave ordering, cycle/ref rejection, and live execution" begin
        ctx = Friedman.ExecutionContext()

        diamond_spec = Dict{String,Any}(
            "schema_version" => 2,
            "seed" => 123,
            "nodes" => Any[
                Dict{String,Any}("id" => "n1", "op" => "cache.stats", "params" => Dict{String,Any}()),
                Dict{String,Any}("id" => "n2", "op" => "schema", "depends_on" => ["n1"], "params" => Dict{String,Any}("pillar" => "core")),
                Dict{String,Any}("id" => "n3", "op" => "schema", "depends_on" => ["n1"], "params" => Dict{String,Any}("pillar" => "reporting")),
                Dict{String,Any}("id" => "n4", "op" => "cache.stats", "depends_on" => ["n2", "n3"], "params" => Dict{String,Any}()),
            ],
        )
        waves = Friedman.validate_dag(diamond_spec, ctx)
        @test length(waves) == 3
        @test [n["id"] for n in waves[1]] == ["n1"]
        @test [n["id"] for n in waves[2]] == ["n2", "n3"]
        @test [n["id"] for n in waves[3]] == ["n4"]

        # Execute live diamond DAG
        env = Friedman.execute_dag(diamond_spec, ctx)
        @test env.mode == "dag"
        @test env.status == "ok"
        @test env.error === nothing
        @test env.nodes !== nothing
        @test Set(keys(env.nodes)) == Set(["n1", "n2", "n3", "n4"])
        for nid in ("n1", "n2", "n3", "n4")
            @test env.nodes[nid]["status"] == "ok"
        end

        # Cycle rejection
        cycle_spec = Dict{String,Any}(
            "schema_version" => 2,
            "nodes" => Any[
                Dict{String,Any}("id" => "a", "op" => "cache.stats", "depends_on" => ["b"]),
                Dict{String,Any}("id" => "b", "op" => "cache.stats", "depends_on" => ["a"]),
            ],
        )
        err_cyc = try
            Friedman.validate_dag(cycle_spec, ctx)
            nothing
        catch e
            e
        end
        @test err_cyc isa Friedman.FrdcError
        @test err_cyc.code == "usage/dag-cycle"
        @test err_cyc.exit_code == 2

        # Missing $ref rejection
        missing_ref_spec = Dict{String,Any}(
            "schema_version" => 2,
            "nodes" => Any[
                Dict{String,Any}("id" => "r1", "op" => "report", "params" => Dict{String,Any}("handle" => "\$missing_step")),
            ],
        )
        err_ref = try
            Friedman.validate_dag(missing_ref_spec, ctx)
            nothing
        catch e
            e
        end
        @test err_ref isa Friedman.FrdcError
        @test err_ref.code == "usage/dag-ref"
        @test err_ref.exit_code == 2

        # Pillar mask enforcement inside DAG validation
        core_only_ctx = Friedman.ExecutionContext(; pillar_mask = Friedman.parse_pillar_mask("core"))
        denied_spec = Dict{String,Any}(
            "schema_version" => 2,
            "nodes" => Any[
                Dict{String,Any}("id" => "p1", "op" => "plot", "params" => Dict{String,Any}("handle" => "x.jld2", "describe" => true)),
            ],
        )
        err_pil = try
            Friedman.validate_dag(denied_spec, core_only_ctx)
            nothing
        catch e
            e
        end
        @test err_pil isa Friedman.FrdcError
        @test err_pil.code == "usage/pillar-denied"
    end

    @testset "MCP build_mcp_tools topologies and flat <= 64 cap enforcement" begin
        all_tools = Friedman.build_mcp_tools(; mode = :all, pillar_mask = Friedman.PILLAR_ALL_MASK)
        @test length(all_tools) == 18
        all_names = Set(String[t["name"] for t in all_tools])
        for req in ("frdc_discover", "frdc_exec", "frdc_run_dag", "frdc_handle", "frdc_schema", "frdc_job", "frdc_sweep", "frdc_structural")
            @test req in all_names
        end

        struct_tools = Friedman.build_mcp_tools(;
            mode = :all,
            pillar_mask = Friedman.parse_pillar_mask("structural"),
        )
        @test length(struct_tools) == 6
        @test Set(String[t["name"] for t in struct_tools]) ==
              Set(["frdc_discover", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep", "frdc_structural"])

        min_tools = Friedman.build_mcp_tools(; mode = :minimal)
        @test length(min_tools) == 6
        @test Set(String[t["name"] for t in min_tools]) ==
              Set(["frdc_discover", "frdc_exec", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep"])

        # Flat mode succeeds at exact cap (5 control + 59 ops = 64) and rejects > 64
        noop(params::Dict{Symbol,Any}, ctx::Friedman.ExecutionContext) = nothing
        ops_59 = Friedman.OpSpec[
            Friedman.OpSpec("core.op$(i)", noop; pillar = :core, summary = "Synthetic op $(i).")
            for i in 1:59
        ]
        flat_ok = Friedman.build_mcp_tools(; mode = :flat, ops = ops_59)
        @test length(flat_ok) == 64

        ops_60 = Friedman.OpSpec[
            Friedman.OpSpec("core.op$(i)", noop; pillar = :core, summary = "Synthetic op $(i).")
            for i in 1:60
        ]
        err_cap = try
            Friedman.build_mcp_tools(; mode = :flat, ops = ops_60)
            nothing
        catch e
            e
        end
        @test err_cap isa Friedman.FrdcError
        @test err_cap.code == "usage/mcp-flat-cap"
        @test err_cap.exit_code == 2
    end
end
