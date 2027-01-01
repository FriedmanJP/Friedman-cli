# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test, Random, Logging, Sockets, JSON3, MacroEconometricModels, Friedman

struct _EhInnerPayload; data::Matrix{Float64}; label::String; end
struct _EhOuterWrapper; inner::_EhInnerPayload; meta::Dict{String,Vector{Float64}}; end

_eh_json_bytes(obj)::Vector{UInt8} = Vector{UInt8}(codeunits(JSON3.write(obj)))
_eh_send!(io::IO, mtype::UInt8, payload; req_id::UInt32 = UInt32(1)) =
    Friedman.write_frame(io, Friedman.IPCFrame(mtype, payload; req_id = req_id))

function _eh_short_socket(dir::AbstractString, tag::AbstractString)::Tuple{String,Union{Nothing,String}}
    Sys.iswindows() && return ("\\\\.\\pipe\\frdc-hardening-$(getpid())-$(tag)-$(time_ns())", nothing)
    cand = joinpath(String(dir), "$(tag).sock")
    ncodeunits(cand) <= 90 && return (cand, nothing)
    sd = mktempdir("/tmp")
    return (joinpath(sd, "$(tag).sock"), sd)
end

function _eh_wait_until(pred::Function; timeout_s::Float64 = 10.0, step_s::Float64 = 0.002)::Bool
    deadline = time() + timeout_s
    while time() < deadline
        pred() && return true
        yield(); sleep(step_s)
    end
    return pred()
end

function _eh_wait_daemon_ready(sock_path::AbstractString; timeout_s::Float64 = 10.0)::Dict{String,Any}
    deadline, last_err = time() + timeout_s, nothing
    while time() < deadline
        try return Friedman.daemon_ping(sock_path) catch ex; last_err = ex; sleep(0.015) end
    end
    throw(ErrorException("Daemon at '$(sock_path)' not ready within $(timeout_s)s: $(last_err)"))
end

function _eh_wait_active(sock_path::AbstractString, pred::Function; timeout_s::Float64 = 5.0)::Int
    deadline, last_val = time() + timeout_s, -1
    while time() < deadline
        last_val = Int(Friedman.daemon_ping(sock_path)["scheduler"]["active_compute"])
        pred(last_val) && return last_val
        sleep(0.005)
    end
    return last_val
end

function _eh_chain_dag(
    data_file::String;
    steps::Int = 40,
    n_draws::Int = 1500,
    burnin::Int = 200,
    final_persist::Union{Nothing,String} = nothing,
)::Dict{String,Any}
    nodes = Any[]
    for k in 1:steps
        node = Dict{String,Any}(
            "id" => "step_$(k)", "op" => "estimate.multivariate.bvar",
            "params" => Dict{String,Any}(
                "data" => data_file,
                "lags" => 3,
                "sampler" => "gibbs",
                "n_draws" => n_draws + k,
                "burnin" => burnin,
            ),
        )
        k > 1 && (node["depends_on"] = String["step_$(k - 1)"])
        k == steps && final_persist !== nothing && (node["persist"] = final_persist)
        push!(nodes, node)
    end
    return Dict{String,Any}("schema_version" => 2, "seed" => 7331, "on_error" => "fail_fast", "nodes" => nodes)
end

function _eh_mcp_handle_info(sock_path::String, id::Int, handle::String, cwd::String, data_root::String)
    req = Dict{String,Any}(
        "mode" => "all", "pillars" => "all", "cwd" => cwd, "data_root" => data_root,
        "message" => Dict{String,Any}(
            "jsonrpc" => "2.0", "id" => id, "method" => "tools/call",
            "params" => Dict{String,Any}("name" => "frdc_handle", "arguments" => Dict{String,Any}("action" => "info", "params" => Dict{String,Any}("handle" => handle))),
        ),
    )
    frame = Friedman.daemon_request(sock_path, Friedman.MSG_MCP_CALL, _eh_json_bytes(req); req_id = UInt32(id))
    rpc = JSON3.read(String(frame.payload))
    return (frame = frame, rpc = rpc, env = assert_envelope_v2(String(rpc["result"]["content"][1]["text"])))
end

function _eh_with_daemon(f::Function, dir::AbstractString, tag::AbstractString; idle_seconds::Int = 1800)
    sock_path, extra_dir = _eh_short_socket(dir, tag)
    d_task = Threads.@spawn Friedman.serve_daemon(; socket = sock_path, idle_seconds = idle_seconds, soft_rss_mb = 32768, hard_rss_mb = 65536)
    stopped = Ref(false)
    try
        return f(sock_path, d_task, stopped, _eh_wait_daemon_ready(sock_path))
    finally
        if !stopped[]
            try Friedman.daemon_stop(sock_path) catch; end
            try wait(d_task) catch; end
            stopped[] = true
        end
        extra_dir !== nothing && isdir(extra_dir) && rm(extra_dir; recursive = true, force = true)
    end
end

function _eh_record_io_err!(corrupt::Threads.Atomic{Int}, errs::Base.Lockable, ex)::Nothing
    (ex isa EOFError || (ex isa Friedman.FrdcError && ex.code == "data/corrupt-handle")) && Threads.atomic_add!(corrupt, 1)
    lock(v -> push!(v, ex), errs)
    return nothing
end

@testset "Concurrency Hardening: Scheduler, Thread Safety, Atomic Storage, Daemon & Errors" begin
    @testset "1. Scheduler & Slot Accounting" begin
        st0 = Friedman.scheduler_stats()
        @test st0["max_concurrent"] == max(1, Threads.nthreads(:default))
        @test st0["active_compute"] == 0

        # Nested with_compute_slot reentrancy guard: no deadlock, counts strictly once
        before_nested, inner_active, inner_total = st0["total_requests"], 0, 0
        nested_res = Friedman.with_compute_slot() do
            Friedman.with_compute_slot() do
                s = Friedman.scheduler_stats()
                inner_active, inner_total = s["active_compute"], s["total_requests"]
                :reentrant_ok
            end
        end
        after_nested = Friedman.scheduler_stats()
        @test nested_res === :reentrant_ok && inner_active == 1 && inner_total == before_nested + 1
        @test after_nested["total_requests"] == before_nested + 1
        @test after_nested["active_compute"] == 0 && after_nested["blas_threads"] == 1

        # Dynamic _IN_PARALLEL_REGION coordination: false when solo, true when overlapping
        @test Friedman._has_scoped_parallel_region()
        @test Friedman.with_compute_slot(() -> MacroEconometricModels._IN_PARALLEL_REGION[]) === false

        if Threads.nthreads(:default) >= 2
            t1_entered, release_t1 = Base.Event(), Base.Event()
            t1 = Threads.@spawn Friedman.with_compute_slot() do
                f1 = MacroEconometricModels._IN_PARALLEL_REGION[]
                notify(t1_entered)
                wait(release_t1)
                f1
            end
            wait(t1_entered)
            t2_flag = try Friedman.with_compute_slot(() -> MacroEconometricModels._IN_PARALLEL_REGION[]) finally notify(release_t1) end
            @test fetch(t1) === false && t2_flag === true && Friedman.scheduler_stats()["active_compute"] == 0
        end

        # Control dispatch and DAG runner do not double-count total_requests
        mktempdir() do dir
            unused_sock, extra_dir = _eh_short_socket(dir, "unused")
            try
                before_ds = Friedman.scheduler_stats()["total_requests"]
                ds_code, ds_out = Friedman.dispatch(String["daemon", "status", "--socket", unused_sock])
                after_ds = Friedman.scheduler_stats()
                ds_env = assert_envelope_v2(ds_out)
                @test ds_code == 0 && ds_env["status"] == "ok" && ds_env["op"] == "daemon.status"
                @test after_ds["total_requests"] == before_ds && after_ds["active_compute"] == 0

                dag_spec = Dict{String,Any}(
                    "schema_version" => 2, "seed" => 42,
                    "nodes" => Any[
                        Dict{String,Any}("id" => "n1", "op" => "data.example", "params" => Dict{String,Any}("list" => true)),
                        Dict{String,Any}("id" => "n2", "op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark")),
                    ],
                )
                run_ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(42))
                before_run = Friedman.scheduler_stats()["total_requests"]
                run_env = Friedman.execute_op("run", Dict{String,Any}("spec" => JSON3.write(dag_spec)), run_ctx)
                after_run = Friedman.scheduler_stats()
                @test run_env.status == "ok"
                @test after_run["total_requests"] == before_run + 2 && after_run["active_compute"] == 0
            finally
                extra_dir !== nothing && isdir(extra_dir) && rm(extra_dir; recursive = true, force = true)
            end
        end
    end

    @testset "2. Thread-Safe Cancellation, Stderr Logging, Cache & Chunked IPC" begin
        @testset "2a. Concurrent cancel!/cancel_reason hammer across 4 threads" begin
            n_tokens = 128
            tokens = [Friedman.CancellationToken() for _ in 1:n_tokens]
            barrier, ready = Base.Event(), Threads.Atomic{Int}(0)

            workers = map(1:4) do tid
                Threads.@spawn begin
                    Threads.atomic_add!(ready, 1)
                    wait(barrier)
                    bad, observed = 0, Dict{Int,String}()
                    if tid <= 2
                        for i in 1:n_tokens
                            Friedman.cancel!(tokens[i], "cancel-t$(tid)-$(i)")
                            r = Friedman.cancel_reason(tokens[i])
                            (!Friedman.is_cancelled(tokens[i]) || !startswith(r, "cancel-t")) && (bad += 1)
                            observed[i] = r
                        end
                    else
                        for i in 1:n_tokens, _ in 1:20
                            c, r = Friedman.is_cancelled(tokens[i]), Friedman.cancel_reason(tokens[i])
                            ((c || !isempty(r)) && !startswith(r, "cancel-t")) && (bad += 1)
                            if !isempty(r)
                                prev = get(observed, i, "")
                                (!isempty(prev) && prev != r) && (bad += 1)
                                observed[i] = r
                            end
                        end
                    end
                    (bad = bad, observed = observed)
                end
            end
            @test _eh_wait_until(() -> ready[] >= 4)
            notify(barrier)
            results = fetch.(workers)

            @test all(r -> r.bad == 0, results)
            for i in 1:n_tokens
                final_r = Friedman.cancel_reason(tokens[i])
                @test Friedman.is_cancelled(tokens[i]) && startswith(final_r, "cancel-t")
                for res in results
                    haskey(res.observed, i) && @test res.observed[i] == final_r
                end
            end
        end

        @testset "2b. Concurrent _ContextLogger @warn hammer + take_stderr_string!" begin
            ctx = Friedman.ExecutionContext(; request_id = "warn-hammer", log_level = Logging.Warn)
            n_writers, msgs_each = 4, 40
            barrier, ready, writers_done = Base.Event(), Threads.Atomic{Int}(0), Threads.Atomic{Bool}(false)

            writer_tasks = map(1:n_writers) do tid
                Threads.@spawn begin
                    Threads.atomic_add!(ready, 1)
                    wait(barrier)
                    Logging.with_logger(Friedman._ContextLogger(ctx)) do
                        for m in 1:msgs_each
                            @warn "hammer-t$(tid)-m$(m)"
                        end
                    end
                    true
                end
            end
            drainer = Threads.@spawn begin
                chunks = String[]
                wait(barrier)
                while !writers_done[]
                    s = Friedman.take_stderr_string!(ctx)
                    !isempty(s) && push!(chunks, s)
                    sleep(0.0005)
                end
                s = Friedman.take_stderr_string!(ctx)
                !isempty(s) && push!(chunks, s)
                chunks
            end

            @test _eh_wait_until(() -> ready[] >= n_writers)
            notify(barrier)
            @test all(fetch.(writer_tasks))
            writers_done[] = true
            chunks = fetch(drainer)
            tail = Friedman.take_stderr_string!(ctx)
            !isempty(tail) && push!(chunks, tail)

            lines = split(join(chunks), '\n'; keepempty = false)
            expected = Set("Warning: hammer-t$(t)-m$(m)" for t in 1:n_writers, m in 1:msgs_each)
            @test length(lines) == n_writers * msgs_each && Set(lines) == expected
            @test isempty(Friedman.take_stderr_string!(ctx))
        end

        @testset "2c. Recursive _estimate_bytes & cache_clear! generation isolation" begin
            mat = zeros(Float64, 64, 64)
            outer = _EhOuterWrapper(
                _EhInnerPayload(mat, "nested-struct"),
                Dict{String,Vector{Float64}}("a" => zeros(Float64, 1024), "b" => zeros(Float64, 1024)),
            )
            est_outer = Friedman._estimate_bytes(outer)
            @test est_outer > 128 + 32 * fieldcount(_EhOuterWrapper)
            @test est_outer >= sizeof(mat) + 2 * 1024 * sizeof(Float64)
            var_fit = fixture_var_fit()
            @test Friedman._estimate_bytes(var_fit) > 128 + 32 * fieldcount(typeof(var_fit))

            cache = Friedman.ContentAddressableCache(; max_bytes = 8 * 1024 * 1024)
            Friedman.cache_put!(cache, "k-pre", collect(1:32))
            loader_entered, allow_finish = Base.Event(), Base.Event()
            owner_task = Threads.@spawn Friedman.cache_get_or_load(cache, "k-gen") do
                notify(loader_entered)
                wait(allow_finish)
                "stale-gen0"
            end
            wait(loader_entered)

            waiter_task = Threads.@spawn Friedman.cache_get_or_load(cache, "k-gen", () -> "should-not-run")
            @test _eh_wait_until(() -> Friedman.cache_stats(cache)["coalesced"] >= 1; timeout_s = 2.0)

            try
                Friedman.cache_clear!(cache)
                @test Friedman.cache_stats(cache)["entries"] == 0 && Friedman.cache_stats(cache)["inflight"] == 1
            finally
                notify(allow_finish)
            end

            @test fetch(owner_task) == "stale-gen0" && fetch(waiter_task) == "stale-gen0"
            @test Friedman.cache_get(cache, "k-pre") === nothing && Friedman.cache_get(cache, "k-gen") === nothing
            @test Friedman.cache_stats(cache)["entries"] == 0 && Friedman.cache_stats(cache)["inflight"] == 0
            @test Friedman.cache_get_or_load(cache, "k-gen", () -> "fresh-gen1") == "fresh-gen1"
            @test Friedman.cache_get(cache, "k-gen") == "fresh-gen1"
        end

        @testset "2d. Chunked write_frame/read_frame round-trip on > 1.2 MiB payload" begin
            payload = rand(Random.Xoshiro(2026), UInt8, 1_280_137)
            @test length(payload) > Friedman.FRDIPC_CHUNKED_THRESHOLD
            tx = Friedman.IPCFrame(Friedman.MSG_EXEC_DONE, payload; flags = UInt16(0x0005), req_id = UInt32(4242))

            pipe = TestLockedStream()
            writer = Threads.@spawn try Friedman.write_frame(pipe, tx) finally close(pipe) end
            rx = Friedman.read_frame(pipe)
            wait(writer)
            @test rx !== nothing && rx.msg_type == Friedman.MSG_EXEC_DONE
            @test rx.flags == UInt16(0x0005) && rx.req_id == UInt32(4242) && rx.payload == payload

            full_buf = IOBuffer()
            Friedman.write_frame(full_buf, tx)
            trunc_len = Friedman.FRDIPC_HEADER_SIZE + Friedman.FRDIPC_READ_CHUNK_SIZE + 512
            trunc_err = try Friedman.read_frame(IOBuffer(take!(full_buf)[1:trunc_len])); nothing catch ex; ex end
            @test trunc_err isa Friedman.FrdcError && trunc_err.code == "env/ipc-truncated" && trunc_err.exit_code == 6
        end
    end

    @testset "3. Zero-Race Atomic JLD2 Storage & Sidecar RWLock" begin
        mktempdir() do dir
            setup_ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir, seed = UInt64(3100))
            seed_ts = MacroEconometricModels.TimeSeriesData(reshape(Float64.(1:24), 12, 2); varnames = ["a", "b"], frequency = MacroEconometricModels.Quarterly)
            Friedman.save_handle(seed_ts, "hot.jld2"; ctx = setup_ctx)

            # 3a. 6 writers x 8 writes + 4 readers x 12 reads on the exact same hot.jld2
            n_writers, writes_each, n_readers, reads_each = 6, 8, 4, 12
            barrier, ready = Base.Event(), Threads.Atomic{Int}(0)
            corrupt_or_eof, unexpected_errs = Threads.Atomic{Int}(0), Base.Lockable(Any[], ReentrantLock())
            read_cache = Friedman.ContentAddressableCache(; max_bytes = 32 * 1024 * 1024)

            writer_tasks = map(1:n_writers) do w
                Threads.@spawn begin
                    wctx = Friedman.ExecutionContext(; request_id = "hot-w-$(w)", cwd = dir, data_root = dir, seed = UInt64(3200 + w))
                    Threads.atomic_add!(ready, 1)
                    wait(barrier)
                    ok = 0
                    for iter in 1:writes_each
                        try
                            mat = reshape(Float64.(1:24) .+ Float64(w * 100 + iter), 12, 2)
                            ts = MacroEconometricModels.TimeSeriesData(mat; varnames = ["a", "b"], frequency = MacroEconometricModels.Quarterly)
                            Friedman.save_handle(ts, "hot.jld2"; ctx = wctx, overwrite = true, note = "w$(w)-i$(iter)").bytes > 0 && (ok += 1)
                        catch ex
                            _eh_record_io_err!(corrupt_or_eof, unexpected_errs, ex)
                        end
                    end
                    ok
                end
            end

            reader_tasks = map(1:n_readers) do r
                Threads.@spawn begin
                    rctx = Friedman.ExecutionContext(; request_id = "hot-r-$(r)", cwd = dir, data_root = dir, seed = UInt64(3300 + r))
                    Threads.atomic_add!(ready, 1)
                    wait(barrier)
                    ok = 0
                    for iter in 1:reads_each
                        try
                            obj = Friedman.load_handle("hot.jld2"; ctx = rctx, verify_integrity = true, cache = isodd(iter) ? read_cache : nothing)
                            (obj isa MacroEconometricModels.TimeSeriesData && size(obj.data) == (12, 2)) && (ok += 1)
                        catch ex
                            _eh_record_io_err!(corrupt_or_eof, unexpected_errs, ex)
                        end
                    end
                    ok
                end
            end

            @test _eh_wait_until(() -> ready[] >= n_writers + n_readers)
            notify(barrier)
            @test sum(fetch.(writer_tasks)) == n_writers * writes_each && sum(fetch.(reader_tasks)) == n_readers * reads_each
            @test corrupt_or_eof[] == 0 && lock(isempty, unexpected_errs)
            @test isempty(filter(f -> occursin(".stage.", f), readdir(dir)))

            # 3b. Bundle sibling cache key decoupling
            bundle_cache = Friedman.ContentAddressableCache(; max_bytes = 64 * 1024 * 1024)
            Friedman.save_handle(fixture_var_fit(), "b.jld2#k1"; ctx = setup_ctx)
            r1 = Friedman.load_handle("b.jld2#k1"; ctx = setup_ctx, verify_integrity = true, cache = bundle_cache)
            st_before = Friedman.cache_stats(bundle_cache)
            @test st_before["misses"] == 1

            Friedman.save_handle(fixture_io_data(), "b.jld2#k2"; ctx = setup_ctx)
            r2 = Friedman.load_handle("b.jld2#k1"; ctx = setup_ctx, verify_integrity = true, cache = bundle_cache)
            st_after = Friedman.cache_stats(bundle_cache)
            @test st_after["misses"] - st_before["misses"] == 0 && st_after["hits"] - st_before["hits"] >= 1 && r2 === r1
            @test Friedman.load_handle("b.jld2#k2"; ctx = setup_ctx, cache = bundle_cache) isa MacroEconometricModels.IOData

            # 3c. Sidecar lock directory lives in runtime/temp dir, never inside workspace dir
            sidecar = Friedman._sidecar_lock_path(joinpath(dir, "hot.jld2"))
            lock_dir, sep = dirname(sidecar), Base.Filesystem.path_separator
            ws_real, ld_real = rstrip(realpath(dir), ['/', '\\']), rstrip(realpath(lock_dir), ['/', '\\'])
            @test isdir(lock_dir) && endswith(sidecar, ".lock") && !ispath(joinpath(dir, ".frdc-locks"))
            @test !any(f -> occursin("frdc-locks", f) || endswith(f, ".lock"), readdir(dir))
            @test ld_real != ws_real && !startswith(ld_real, ws_real * sep)

            runtime_bases = String[rstrip(realpath(tempdir()), ['/', '\\'])]
            for env_k in ("XDG_RUNTIME_DIR", "LOCALAPPDATA")
                v = strip(get(ENV, env_k, ""))
                !isempty(v) && isdir(v) && push!(runtime_bases, rstrip(realpath(v), ['/', '\\']))
            end
            @test any(b -> ld_real == b || startswith(ld_real, b * sep), runtime_bases)
        end
    end

    @testset "4. Daemon Hardening: RSS, Fast Shutdown, Inode Guard, Per-Conn Inflight, EOF Cancel & MCP" begin
        # 4a. Real RSS probe returns finite positive MiB
        rss_mb = Friedman._current_rss_mb()
        @test isfinite(rss_mb) && rss_mb > 10.0

        # 4b. Interruptible watchdog shutdown (< 1.0 s even with idle_seconds=1800)
        mktempdir() do dir
            _eh_with_daemon(dir, "faststop"; idle_seconds = 1800) do sock_path, d_task, stopped, ping
                @test ping["ok"] === true && Int(ping["scheduler"]["active_compute"]) == 0
                @test isfinite(Float64(ping["rss_mb"])) && Float64(ping["rss_mb"]) > 10.0

                t0 = time_ns()
                stop_resp = Friedman.daemon_stop(sock_path)
                wait(d_task)
                stop_s = (time_ns() - t0) / 1.0e9
                stopped[] = true
                @test stop_resp["ok"] === true && stop_resp["stopping"] === true && stop_s < 1.0
                !Sys.iswindows() && @test !ispath(sock_path)
            end
        end

        # 4c. Inode-guarded socket unlink preserves replacement file created before cleanup
        if !Sys.iswindows()
            mktempdir() do dir
                _eh_with_daemon(dir, "inode"; idle_seconds = 1800) do sock_path, d_task, stopped, _ping0
                    repl_path, ctrl = sock_path * ".repl", Sockets.connect(sock_path)
                    try
                        _eh_send!(ctrl, Friedman.MSG_PING, _eh_json_bytes(Dict{String,Any}()); req_id = UInt32(1))
                        pong = Friedman.read_frame(ctrl)
                        @test pong !== nothing && pong.msg_type == Friedman.MSG_PONG
                        orig_inode = UInt64(stat(sock_path).inode)
                        write(repl_path, "replacement-socket-sentinel")
                        repl_inode = UInt64(stat(repl_path).inode)
                        @test repl_inode != orig_inode
                        Friedman._atomic_replace(repl_path, sock_path)
                        @test UInt64(stat(sock_path).inode) == repl_inode
                        _eh_send!(ctrl, Friedman.MSG_SHUTDOWN, _eh_json_bytes(Dict{String,Any}()); req_id = UInt32(2))
                        stop_frame = Friedman.read_frame(ctrl)
                        close(ctrl); wait(d_task); stopped[] = true
                        @test stop_frame !== nothing && stop_frame.msg_type == Friedman.MSG_PONG
                        @test isfile(sock_path) && UInt64(stat(sock_path).inode) == repl_inode
                        @test read(sock_path, String) == "replacement-socket-sentinel"
                    finally
                        !stopped[] && isopen(ctrl) && try _eh_send!(ctrl, Friedman.MSG_SHUTDOWN, _eh_json_bytes(Dict{String,Any}()); req_id = UInt32(99)) catch; end
                        isopen(ctrl) && close(ctrl)
                        isfile(repl_path) && rm(repl_path; force = true)
                        ispath(sock_path) && rm(sock_path; force = true)
                    end
                end
            end
        end

        # 4d & 4e. Per-connection inflight isolation, abrupt client EOF cancel, & MSG_MCP_CALL cwd/data_root
        mktempdir() do dir
            Friedman.save_handle(fixture_ts_data(), "daemon_ts.jld2"; ctx = Friedman.ExecutionContext(; cwd = dir, data_root = dir))
            sub_ws = joinpath(dir, "sub_workspace")
            mkpath(sub_ws)
            Friedman.save_handle(fixture_ts_data(), "rel_ts.jld2"; ctx = Friedman.ExecutionContext(; cwd = sub_ws, data_root = sub_ws))

            _eh_with_daemon(dir, "inflight"; idle_seconds = 1800) do sock_path, _d_task, _stopped, _ping0
                c1, c2 = Sockets.connect(sock_path), Sockets.connect(sock_path)
                try
                    dag1 = JSON3.write(_eh_chain_dag("daemon_ts.jld2"; final_persist = "c1_unreached.jld2"))
                    req1 = Dict{String,Any}("argv" => String["run", "--spec", dag1], "cwd" => dir, "data_root" => dir, "seed" => 7401)
                    req2 = Dict{String,Any}(
                        "argv" => String["estimate", "multivariate", "bvar", "--data", "daemon_ts.jld2", "--lags", "2", "--n-draws", "120", "--burnin", "40", "--prior", "diffuse"],
                        "cwd" => dir, "data_root" => dir, "seed" => 7402,
                    )
                    _eh_send!(c1, Friedman.MSG_EXEC_REQ, _eh_json_bytes(req1); req_id = UInt32(1))
                    @test _eh_wait_active(sock_path, v -> v >= 1) >= 1

                    _eh_send!(c2, Friedman.MSG_EXEC_REQ, _eh_json_bytes(req2); req_id = UInt32(1))
                    t_c2 = Threads.@spawn Friedman.read_frame(c2)
                    Threads.nthreads(:default) >= 2 && _eh_wait_active(sock_path, v -> v >= 2 || istaskdone(t_c2); timeout_s = 0.5)

                    _eh_send!(c1, Friedman.MSG_CANCEL_REQ, Vector{UInt8}(codeunits("iso-cancel")); req_id = UInt32(1))
                    f1, f2 = Friedman.read_frame(c1), Friedman.read_frame(c1)
                    f_c2 = fetch(t_c2)

                    @test f1 !== nothing && f2 !== nothing && Set([f1.msg_type, f2.msg_type]) == Set([Friedman.MSG_PONG, Friedman.MSG_EXEC_DONE])
                    pong_f, done_f = f1.msg_type == Friedman.MSG_PONG ? (f1, f2) : (f2, f1)
                    pong_body = JSON3.read(String(pong_f.payload))
                    @test pong_f.req_id == UInt32(1) && pong_body["ok"] === true && pong_body["cancelled"] === true
                    @test done_f.req_id == UInt32(1)
                    c1_env = assert_envelope_v2(String(JSON3.read(String(done_f.payload))["output"]))
                    c1_cancelled = (c1_env["status"] == "error" && c1_env["error"] !== nothing && String(c1_env["error"]["code"]) == "env/cancelled") ||
                                   (c1_env["nodes"] isa AbstractDict && any(v -> String(v["status"]) == "skipped", values(c1_env["nodes"])))
                    @test c1_cancelled && !isfile(joinpath(dir, "c1_unreached.jld2"))

                    @test f_c2 !== nothing && f_c2.msg_type == Friedman.MSG_EXEC_DONE && f_c2.req_id == UInt32(1)
                    c2_body = JSON3.read(String(f_c2.payload))
                    c2_env = assert_envelope_v2(String(c2_body["output"]))
                    @test Int(c2_body["exit_code"]) == 0 && c2_env["status"] == "ok" && c2_env["op"] == "estimate.multivariate.bvar"
                finally
                    isopen(c1) && close(c1)
                    isopen(c2) && close(c2)
                end
                @test _eh_wait_active(sock_path, v -> v == 0) == 0

                # Abrupt client socket close cancels an in-flight multi-step DAG
                eof_conn = Sockets.connect(sock_path)
                try
                    eof_dag = JSON3.write(_eh_chain_dag("daemon_ts.jld2"; final_persist = "eof_unreached.jld2"))
                    eof_req = Dict{String,Any}("argv" => String["run", "--spec", eof_dag], "cwd" => dir, "data_root" => dir, "seed" => 7403)
                    _eh_send!(eof_conn, Friedman.MSG_EXEC_REQ, _eh_json_bytes(eof_req); req_id = UInt32(77))
                    @test _eh_wait_active(sock_path, v -> v >= 1) >= 1
                finally
                    isopen(eof_conn) && close(eof_conn)
                end
                @test _eh_wait_active(sock_path, v -> v == 0) == 0 && !isfile(joinpath(dir, "eof_unreached.jld2"))

                # MSG_MCP_CALL forwards cwd & data_root (relative sub-workspace resolves; parent escape denied)
                res_ok = _eh_mcp_handle_info(sock_path, 101, "rel_ts.jld2", sub_ws, sub_ws)
                @test res_ok.frame.msg_type == Friedman.MSG_MCP_RESULT && res_ok.rpc["id"] == 101
                @test res_ok.rpc["result"]["isError"] === false && res_ok.env["status"] == "ok" && res_ok.env["op"] == "handle.info"

                res_deny = _eh_mcp_handle_info(sock_path, 102, "../daemon_ts.jld2", sub_ws, sub_ws)
                @test res_deny.frame.msg_type == Friedman.MSG_MCP_RESULT && res_deny.rpc["id"] == 102
                @test res_deny.rpc["result"]["isError"] === true && res_deny.env["status"] == "error"
                @test String(res_deny.env["error"]["code"]) == "usage/path-denied" && Int(res_deny.env["error"]["exit_code"]) == 2
            end
        end

        # Flat MCP tool catalog for structural pillar: exact 43 tools (5 control + 38 structural) and zero :control ops
        flat_tools = Friedman.build_mcp_tools(; mode = :flat, pillar_mask = Friedman.parse_pillar_mask("structural"))
        flat_names = Set(String[String(t["name"]) for t in flat_tools])
        builtin_flat_controls = Set(String["frdc_discover", "frdc_run_dag", "frdc_handle", "frdc_job", "frdc_sweep"])
        control_leaf_names = setdiff(Set(Friedman._mcp_flat_leaf_name(spec.id) for spec in Friedman.list_ops() if spec.pillar === :control), builtin_flat_controls)
        @test length(flat_tools) == 43 && length(flat_names) == 43 && isempty(intersect(flat_names, control_leaf_names))
        @test "frdc_discover" in flat_names && "frdc_run_dag" in flat_names && "frdc_handle" in flat_names
        @test "frdc_job" in flat_names && "frdc_sweep" in flat_names
        @test "frdc_structural_solve" in flat_names
    end

    @testset "5. Domain ArgumentError Mapping" begin
        err = Friedman.map_exception(ArgumentError("invalid lags"))
        @test err isa Friedman.FrdcError && err.exit_code == 4 && err.code == "spec/invalid"
        @test err.retryable === false && err.fixable_by_args === true && err.message == "invalid lags"
        assert_error_self_healing(err; expected_exit = 4)

        op_err = Friedman.map_exception(ArgumentError("invalid lags"); op = "estimate.multivariate.var")
        @test op_err.exit_code == 4 && op_err.code == "spec/invalid" && op_err.schema_ref == "frdc://schema/estimate.multivariate.var"

        dep_err = Friedman.map_exception(ArgumentError("Ipopt extension is required for this solver"))
        @test dep_err.exit_code == 6 && dep_err.code == "env/missing-optional-dep" && dep_err.got == "Ipopt"
        assert_error_self_healing(dep_err; expected_exit = 6)
    end
end
