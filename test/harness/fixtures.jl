# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
Worker-cached real-`MacroEconometricModels` micro-DGP fixtures (`Base.OncePerProcess{Any}`).

Every fixture uses explicit `Random.Xoshiro` streams and real `MacroEconometricModels`
estimators/containers with zero mocks. Returned values must be treated as read-only.
All `Base.OncePerProcess{Any}` containers are strictly lazy so `include("fixtures.jl")`
runs zero type inference or macro expansion during worker startup.
"""
module TestFixtures

using Random
using LinearAlgebra
using Tables
using MacroEconometricModels
using Friedman

export fixture_ts_data,
       fixture_var_fit,
       fixture_bvar_fit,
       fixture_panel_data,
       fixture_io_data,
       fixture_rbc_economy,
       fixture_c99_thin_wrapper,
       TestLockedStream

const _MEM = MacroEconometricModels
const _FIXTURES_REPO_ROOT = normpath(joinpath(@__DIR__, "..", ".."))

const _TS_DATA = Base.OncePerProcess{Any}() do
    rng = Random.Xoshiro(42)
    A = [0.5 0.1 0.0; 0.2 0.4 0.1; 0.0 0.1 0.3]
    B0 = [1.0 0.0 0.0; 0.4 1.0 0.0; 0.2 0.3 1.0]
    sim = _MEM.dgp_var(rng; A = A, B0 = B0, T = 80, burn = 40)
    return _MEM.TimeSeriesData(
        sim.Y;
        varnames = ["y1", "y2", "y3"],
        frequency = _MEM.Quarterly,
        desc = "Synthetic 3-variable micro-VAR(1) DGP",
    )
end

"""
    fixture_ts_data() -> TimeSeriesData{Float64}

Deterministic 3-variable, 80-observation quarterly `TimeSeriesData` simulated via
`MacroEconometricModels.dgp_var` with `Xoshiro(42)`.
"""
fixture_ts_data()::_MEM.TimeSeriesData{Float64} = _TS_DATA()

const _VAR_FIT = Base.OncePerProcess{Any}() do
    return _MEM.estimate_var(fixture_ts_data(), 2)
end

"""
    fixture_var_fit() -> VARModel{Float64}

Real `VARModel` estimated with `p = 2` on `fixture_ts_data()`.
"""
fixture_var_fit()::_MEM.VARModel{Float64} = _VAR_FIT()

const _BVAR_FIT = Base.OncePerProcess{Any}() do
    ts = fixture_ts_data()
    return _MEM.estimate_bvar(
        ts.data,
        2;
        n_draws = 40,
        burnin = 20,
        varnames = copy(ts.varnames),
        rng = Random.Xoshiro(43),
    )
end

"""
    fixture_bvar_fit() -> BVARPosterior{Float64}

Compact real `BVARPosterior` (40 posterior draws, 20 burn-in) on `fixture_ts_data()`
using explicit `Xoshiro(43)`.
"""
fixture_bvar_fit()::_MEM.BVARPosterior{Float64} = _BVAR_FIT()

const _PANEL_DATA = Base.OncePerProcess{Any}() do
    rng = Random.Xoshiro(44)
    N_units = 12
    T_per = 10
    sim = _MEM.dgp_panel(rng; N = N_units, T = T_per, beta = [1.0, 0.5])
    cols = Tables.columntable(sim.df)
    mat = hcat(Float64.(cols.y), Float64.(cols.x1), Float64.(cols.x2))
    gid = Int.(cols.id)
    tid = Int.(cols.time)
    gnames = String["unit_$(i)" for i in 1:N_units]
    return _MEM.PanelData{Float64}(
        mat,
        ["y", "x1", "x2"],
        _MEM.Yearly,
        [1, 1, 1],
        gid,
        tid,
        nothing,
        gnames,
        N_units,
        3,
        size(mat, 1),
        true,
        "Synthetic 12x10 micro-panel DGP",
        Dict{String,String}(),
        Symbol[],
        nothing,
    )
end

"""
    fixture_panel_data() -> PanelData{Float64}

Deterministic balanced 12-unit × 10-period `PanelData` simulated via
`MacroEconometricModels.dgp_panel` with `Xoshiro(44)`.
"""
fixture_panel_data()::_MEM.PanelData{Float64} = _PANEL_DATA()

const _IO_DATA = Base.OncePerProcess{Any}() do
    Z = [20.0 10.0; 30.0 20.0]
    Y = reshape([70.0, 50.0], 2, 1)
    va = reshape([50.0, 70.0], 1, 2)
    return _MEM.IOData(
        Z,
        Y,
        va;
        sectors = ["agriculture", "manufacturing"],
        fd_cats = ["final_demand"],
        va_cats = ["value_added"],
        unit = "USD",
        year = 2025,
        source = "micro-dgp",
        check = true,
    )
end

"""
    fixture_io_data() -> IOData{Float64}

Balanced 2-sector `IOData` micro-economy (`A = [0.2 0.1; 0.3 0.2]`, gross output `[100, 100]`).
"""
fixture_io_data()::_MEM.IOData{Float64} = _IO_DATA()

const _RBC_DSL = """
@model FixtureRBC begin
    @parameters begin
        α = 0.36 ∈ (0, 1)
        β = 0.99 ∈ (0, 1)
        δ = 0.025
        ρ = 0.95
        σ_a = 0.01
        r_ss := 1 / β - 1 + δ
        ky_ss := α / r_ss
    end
    @variables begin
        @var Y > 0 scale=:log
        @var C > 0 scale=:log
        @var K > 0 scale=:log
        @var A > 0 scale=:log
    end
    @shocks ε_a ~ Normal(0, σ_a)
    @equations begin
        :prod  => Y[t] = A[t] * K[t - 1]^α
        :res   => C[t] + K[t] = Y[t] + (1 - δ) * K[t - 1]
        :euler => 1 / C[t] = β * 𝔼[(1 / C[t + 1]) * (α * A[t + 1] * K[t]^(α - 1) + 1 - δ)]
        :tfp   => log(A[t]) = ρ * log(A[t - 1]) + ε_a[t]
    end
    @steady_state begin
        A = 1.0
        K = ky_ss^(1 / (1 - α))
        Y = K^α
        C = Y - δ * K
    end
end
"""

const _RBC_ECONOMY = Base.OncePerProcess{Any}() do
    return Friedman.eval_dsl_string(_RBC_DSL; filename = "fixture_rbc.jl")
end

"""
    fixture_rbc_economy() -> Economy

Canonical 4-equation RBC `Economy` compiled lazily via `Friedman.eval_dsl_string`
(`MacroEconometricModels.@model`).
"""
fixture_rbc_economy()::_MEM.Economy = _RBC_ECONOMY()

function _find_c99_compiler()::Union{Nothing,String}
    if Sys.isapple() && isfile("/usr/bin/cc")
        return "/usr/bin/cc"
    end
    for cand in ("cc", "gcc", "clang")
        found = Sys.which(cand)
        found !== nothing && return found
    end
    return nothing
end

const _C99_FALLBACK_DIR = Base.OncePerProcess{Any}() do
    d = mktempdir(; prefix = "frdc_c99_proc_", cleanup = false)
    atexit() do
        try
            isdir(d) && rm(d; recursive = true, force = true)
        catch
        end
    end
    return d
end

function _build_or_reuse_c99_wrapper(sanitize::Bool)
    compiler = _find_c99_compiler()
    compiler === nothing && return nothing

    env_dir = strip(get(ENV, "FRDC_TEST_SHARED_C99_DIR", ""))
    cache_root = isempty(env_dir) ? String(_C99_FALLBACK_DIR()) : env_dir
    isdir(cache_root) || mkpath(cache_root)

    variant = sanitize ? "san" : "opt"
    stage_dir = joinpath(cache_root, variant)
    exe_ext = Sys.iswindows() ? ".exe" : ""
    exe_path = joinpath(stage_dir, "bin", "frdc" * exe_ext)
    engine_path = joinpath(stage_dir, "bin", Sys.iswindows() ? "frdc-engine.cmd" : "frdc-engine")
    pack_path = joinpath(stage_dir, "share", "frdc", "cli_cache.bin")
    ready_path = joinpath(stage_dir, ".frdc_c99_ready")

    _is_ready() = isfile(ready_path) && isfile(exe_path) && filesize(exe_path) > 0 &&
                  isfile(engine_path) && isfile(pack_path) && filesize(pack_path) >= 48

    if _is_ready()
        return (
            compiler = compiler,
            stage_dir = stage_dir,
            wrapper = exe_path,
            engine = engine_path,
            pack = pack_path,
            cached = true,
            exit_code = 0,
            termsignal = 0,
            stdout = "",
            stderr = "",
        )
    end

    lock_target = joinpath(cache_root, "c99_build_$(variant).lock")
    return Friedman._with_file_write_lock(lock_target) do
        if _is_ready()
            return (
                compiler = compiler,
                stage_dir = stage_dir,
                wrapper = exe_path,
                engine = engine_path,
                pack = pack_path,
                cached = true,
                exit_code = 0,
                termsignal = 0,
                stdout = "",
                stderr = "",
            )
        end

        script = joinpath(_FIXTURES_REPO_ROOT, "tools", "build_thin_wrapper.jl")
        jl_exe = Base.julia_cmd().exec[1]
        cmd_args = String[
            jl_exe,
            "--startup-file=no",
            "--project=$(_FIXTURES_REPO_ROOT)",
            script,
            "--output-dir",
            stage_dir,
            "--strict",
        ]
        sanitize && push!(cmd_args, "--sanitize")
        out_buf, err_buf = IOBuffer(), IOBuffer()
        proc = run(pipeline(ignorestatus(Cmd(cmd_args)); stdin = devnull, stdout = out_buf, stderr = err_buf))
        ec = Int(proc.exitcode)
        tsig = Int(proc.termsignal)
        out_str = String(take!(out_buf))
        err_str = String(take!(err_buf))

        if ec == 0 && tsig == 0 && isfile(exe_path) && filesize(exe_path) > 0 &&
           isfile(engine_path) && isfile(pack_path) && filesize(pack_path) >= 48
            tmp_ready = ready_path * ".tmp." * string(getpid()) * "." * string(time_ns())
            write(tmp_ready, "ok\n")
            Friedman._atomic_replace(tmp_ready, ready_path)
        end

        return (
            compiler = compiler,
            stage_dir = stage_dir,
            wrapper = exe_path,
            engine = engine_path,
            pack = pack_path,
            cached = false,
            exit_code = ec,
            termsignal = tsig,
            stdout = out_str,
            stderr = err_str,
        )
    end
end

const _C99_WRAPPER_OPT = Base.OncePerProcess{Any}() do
    return _build_or_reuse_c99_wrapper(false)
end

const _C99_WRAPPER_SAN = Base.OncePerProcess{Any}() do
    return _build_or_reuse_c99_wrapper(true)
end

"""
    fixture_c99_thin_wrapper(; sanitize=false)

Build (once per `runtests.jl` parent run under an OS file lock) and cache the native
C99 thin wrapper (`bin/frdc`), sibling `frdc-engine` shim, and `FRDCACHE v3` pack under
`ENV["FRDC_TEST_SHARED_C99_DIR"]`. Returns `nothing` when no C compiler is on `PATH`.
"""
fixture_c99_thin_wrapper(; sanitize::Bool = false) = sanitize ? _C99_WRAPPER_SAN() : _C99_WRAPPER_OPT()

"""
    TestLockedStream() <: IO

Thread-safe in-memory FIFO byte stream backed by a `Threads.Condition`-guarded buffer.
Unlike `Base.BufferStream` (whose internal `IOBuffer` compaction is unsynchronized across
OS threads), every read, write, EOF check, and close acquires `cond` so concurrent
`Threads.@spawn` producers and consumers never shear lines or corrupt frames.
"""
mutable struct TestLockedStream <: IO
    buf::Vector{UInt8}
    pos::Int
    closed::Bool
    cond::Threads.Condition
end
TestLockedStream() = TestLockedStream(UInt8[], 1, false, Threads.Condition())

function _tls_compact!(s::TestLockedStream)::Nothing
    if s.pos > length(s.buf)
        empty!(s.buf)
        s.pos = 1
    elseif s.pos > 65536
        deleteat!(s.buf, 1:(s.pos - 1))
        s.pos = 1
    end
    return nothing
end

Base.isopen(s::TestLockedStream)::Bool = lock(() -> !s.closed, s.cond)
Base.flush(::TestLockedStream) = nothing
Base.bytesavailable(s::TestLockedStream)::Int = lock(() -> max(0, length(s.buf) - s.pos + 1), s.cond)

function Base.close(s::TestLockedStream)
    lock(s.cond) do
        s.closed = true
        notify(s.cond; all = true)
    end
    return nothing
end

function Base.write(s::TestLockedStream, b::UInt8)::Int
    return lock(s.cond) do
        s.closed && throw(ArgumentError("Cannot write to closed TestLockedStream"))
        push!(s.buf, b)
        notify(s.cond; all = true)
        return 1
    end
end

function Base.unsafe_write(s::TestLockedStream, p::Ptr{UInt8}, n::UInt)::UInt
    n == 0 && return UInt(0)
    return lock(s.cond) do
        s.closed && throw(ArgumentError("Cannot write to closed TestLockedStream"))
        buf = s.buf
        old_len = length(buf)
        resize!(buf, old_len + Int(n))
        GC.@preserve buf unsafe_copyto!(pointer(buf, old_len + 1), p, n)
        notify(s.cond; all = true)
        return n
    end
end

function Base.eof(s::TestLockedStream)::Bool
    return lock(s.cond) do
        while s.pos > length(s.buf) && !s.closed
            wait(s.cond)
        end
        return s.pos > length(s.buf) && s.closed
    end
end

function Base.read(s::TestLockedStream, ::Type{UInt8})::UInt8
    return lock(s.cond) do
        while s.pos > length(s.buf)
            s.closed && throw(EOFError())
            wait(s.cond)
        end
        b = s.buf[s.pos]
        s.pos += 1
        _tls_compact!(s)
        return b
    end
end

function Base.unsafe_read(s::TestLockedStream, p::Ptr{UInt8}, n::UInt)::Nothing
    rem = Int(n)
    dst = p
    lock(s.cond) do
        while rem > 0
            avail = length(s.buf) - s.pos + 1
            if avail <= 0
                s.closed && throw(EOFError())
                wait(s.cond)
                continue
            end
            take = min(avail, rem)
            buf = s.buf
            GC.@preserve buf unsafe_copyto!(dst, pointer(buf, s.pos), take)
            s.pos += take
            dst += take
            rem -= take
            _tls_compact!(s)
        end
    end
    return nothing
end

function Base.readbytes!(s::TestLockedStream, b::AbstractVector{UInt8}, nb = length(b))::Int
    want = Int(nb)
    want <= 0 && return 0
    length(b) < want && resize!(b, want)
    got = 0
    lock(s.cond) do
        while got < want
            avail = length(s.buf) - s.pos + 1
            if avail <= 0
                s.closed && break
                wait(s.cond)
                continue
            end
            take = min(avail, want - got)
            copyto!(b, got + 1, s.buf, s.pos, take)
            s.pos += take
            got += take
            _tls_compact!(s)
        end
    end
    return got
end

function Base.readavailable(s::TestLockedStream)::Vector{UInt8}
    return lock(s.cond) do
        while s.pos > length(s.buf)
            s.closed && return UInt8[]
            wait(s.cond)
        end
        out = s.buf[s.pos:end]
        empty!(s.buf)
        s.pos = 1
        return out
    end
end

end # module TestFixtures
