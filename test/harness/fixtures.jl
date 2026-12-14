# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
Worker-cached real-`MacroEconometricModels` micro-DGP fixtures (`Base.OncePerProcess`).

Every fixture uses explicit `Random.Xoshiro` streams and real `MacroEconometricModels`
estimators/containers with zero mocks. Returned values must be treated as read-only.
"""
module TestFixtures

using Random
using LinearAlgebra
using Tables
using MacroEconometricModels

export fixture_ts_data,
       fixture_var_fit,
       fixture_bvar_fit,
       fixture_panel_data,
       fixture_io_data,
       fixture_rbc_economy,
       TestLockedStream

const _MEM = MacroEconometricModels

const _TS_DATA = Base.OncePerProcess() do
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
fixture_ts_data() = _TS_DATA()

const _VAR_FIT = Base.OncePerProcess() do
    return _MEM.estimate_var(fixture_ts_data(), 2)
end

"""
    fixture_var_fit() -> VARModel{Float64}

Real `VARModel` estimated with `p = 2` on `fixture_ts_data()`.
"""
fixture_var_fit() = _VAR_FIT()

const _BVAR_FIT = Base.OncePerProcess() do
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
fixture_bvar_fit() = _BVAR_FIT()

const _PANEL_DATA = Base.OncePerProcess() do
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
fixture_panel_data() = _PANEL_DATA()

const _IO_DATA = Base.OncePerProcess() do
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
fixture_io_data() = _IO_DATA()

const _RBC_ECONOMY = Base.OncePerProcess() do
    return _MEM.@model FixtureRBC begin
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
end

"""
    fixture_rbc_economy() -> Economy

Canonical 4-equation RBC `Economy` compiled with `MacroEconometricModels.@model`.
"""
fixture_rbc_economy() = _RBC_ECONOMY()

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
