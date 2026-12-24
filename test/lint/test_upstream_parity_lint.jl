# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using MacroEconometricModels
using Friedman

const _MEM = MacroEconometricModels

function _repo_root()::String
    return normpath(joinpath(@__DIR__, "..", ".."))
end

function _walk_jl_files(root::AbstractString, subdir::AbstractString)::Vector{String}
    base = joinpath(root, subdir)
    isdir(base) || return String[]
    out = String[]
    for (dir, _, files) in walkdir(base)
        for f in files
            endswith(f, ".jl") || continue
            rel = replace(relpath(joinpath(dir, f), root), '\\' => '/')
            push!(out, rel)
        end
    end
    return sort!(out)
end

function _strip_comments_and_strings(text::AbstractString)::String
    out = IOBuffer()
    cs = collect(String(text))
    n = length(cs)
    i = 1
    in_str = false
    in_triple = false
    in_block = 0
    while i <= n
        c = cs[i]
        nxt = i < n ? cs[i + 1] : '\0'
        if in_block > 0
            if c == '=' && nxt == '#'
                in_block -= 1
                i += 2
            elseif c == '#' && nxt == '='
                in_block += 1
                i += 2
            else
                c == '\n' && write(out, '\n')
                i += 1
            end
        elseif in_triple
            if c == '"' && nxt == '"' && i + 2 <= n && cs[i + 2] == '"'
                in_triple = false
                i += 3
            else
                c == '\n' && write(out, '\n')
                i += 1
            end
        elseif in_str
            if c == '\\'
                i += 2
            elseif c == '"'
                in_str = false
                i += 1
            else
                c == '\n' && write(out, '\n')
                i += 1
            end
        elseif c == '#' && nxt == '='
            in_block += 1
            i += 2
        elseif c == '#'
            while i <= n && cs[i] != '\n'
                i += 1
            end
        elseif c == '"' && nxt == '"' && i + 2 <= n && cs[i + 2] == '"'
            in_triple = true
            i += 3
        elseif c == '"'
            if i > 1 && cs[i - 1] == '\'' && nxt == '\''
                write(out, c)
                i += 1
            else
                in_str = true
                i += 1
            end
        else
            write(out, c)
            i += 1
        end
    end
    return String(take!(out))
end

function _discover_subtypes(T::Type)::Vector{Type}
    out = Type[]
    seen = Set{Module}()
    target = Base.unwrap_unionall(T)
    function _walk(m::Module)
        m in seen && return
        push!(seen, m)
        for nm in names(m; all = true, imported = false)
            isdefined(m, nm) || continue
            v = getfield(m, nm)
            if v isa Module && parentmodule(v) === m && v !== m
                _walk(v)
            elseif v isa Type && v !== T && v !== Union{}
                dt = Base.unwrap_unionall(v)
                dt isa DataType || continue
                if Base.unwrap_unionall(supertype(dt)) === target
                    push!(out, v)
                end
            end
        end
    end
    _walk(_MEM)
    return sort!(unique!(out); by = t -> string(nameof(t)))
end

function _resolve_mems_symbol(sym::Symbol)
    if Base.ispublic(_MEM, sym) || sym in names(_MEM; all = false)
        return isdefined(_MEM, sym) ? getfield(_MEM, sym) : nothing
    elseif isdefined(_MEM, :Presets) && sym in names(_MEM.Presets; all = false)
        return getfield(_MEM.Presets, sym)
    elseif isdefined(_MEM, :X13) && isdefined(_MEM.X13, sym) && sym in names(_MEM.X13; all = false)
        return getfield(_MEM.X13, sym)
    end
    return nothing
end

function _explicit_method_kwargs(fn)::Set{Symbol}
    kws = Set{Symbol}()
    for m in methods(fn)
        for k in Base.kwarg_decl(m)
            ks = string(k)
            endswith(ks, "...") && continue
            push!(kws, Symbol(ks))
        end
    end
    return kws
end

# Retired upstream keywords (valid SMC/SMC2 `:n_smc` is explicitly permitted).
const _RETIRED_UPSTREAM_KWARGS = Set{Symbol}([
    :maxiter, :ci_type, :quantile_levels, :vcov_type, :n_samples, :nreps, :reps,
    :thresh, :quiet, :n_burn, :T_burn, :ci_level, :se, :nperiods, :adflag, :sig_p,
    :m_freq, :shock_idx, :shock_index, :magnitude, :dampen, :relax, :T_periods,
    :T_path, :mc_reps,
])

const _RETIRED_UPSTREAM_FUNCS = Set{Symbol}([
    :lp_irf, :lp_iv_irf, :smooth_lp_irf, :state_irf, :propensity_irf,
    :pvar_oirf, :pvar_girf, :pvar_irf, :pvar_bootstrap_irf, :qirf,
    :favar_panel_irf, :sdfm_panel_irf, :qfavar_panel_irf, :lp_fevd, :pvar_fevd,
    :pvar_fevd_result, :spectral_fevd, :favar_panel_forecast, :qfavar_panel_forecast,
    :nowcast_gdfm, :print_table, :save_result, :load_result,
    :long_run_variance, :long_run_covariance,
])

function _check_op_upstream_parity(spec::Friedman.OpSpec)::Vector{String}
    errs = String[]
    spec.upstream_fn === nothing && return errs
    fn = _resolve_mems_symbol(spec.upstream_fn)
    if fn === nothing
        push!(errs, "$(spec.id): upstream_fn :$(spec.upstream_fn) not exported/public in MacroEconometricModels")
        return errs
    end
    if fn isa Function || fn isa Type
        explicit_kws = _explicit_method_kwargs(fn)
        all_declared = copy(spec.upstream_kwargs)
        for p in spec.params
            if p.upstream_kwarg !== nothing && !(p.upstream_kwarg in all_declared)
                push!(all_declared, p.upstream_kwarg)
            end
        end
        for kw in all_declared
            if kw in _RETIRED_UPSTREAM_KWARGS
                push!(errs, "$(spec.id): retired upstream kwarg :$(kw)")
            elseif !(kw in explicit_kws)
                push!(errs, "$(spec.id): upstream_fn :$(spec.upstream_fn) has no method accepting kwarg :$(kw)")
            end
        end
    end
    return errs
end

function _lint_src_for_retired_upstream(rel::String, raw::String)::Vector{String}
    hits = String[]
    code = _strip_comments_and_strings(raw)
    rx_fn = Regex("\\b(" * join(string.(_RETIRED_UPSTREAM_FUNCS), "|") * ")\\s*\\(")
    for m in eachmatch(rx_fn, code)
        push!(hits, "$(rel): retired upstream function call $(m.captures[1])(")
    end
    rx_kw = Regex("(?:;|,)\\s*(" * join(string.(_RETIRED_UPSTREAM_KWARGS), "|") * ")\\s*=")
    for m in eachmatch(rx_kw, code)
        push!(hits, "$(rel): retired upstream kwarg $(m.captures[1])=")
    end
    return hits
end

@testset "Law C1: Upstream MacroEconometricModels v2.2.0 Parity Lint" begin
    @testset "1.1 MacroEconometricModels pinned version == 2.2.0" begin
        @test pkgversion(_MEM) == v"2.2.0"
    end

    @testset "1.2 All 8 MacroModelError subtypes explicitly mapped in Friedman.map_exception" begin
        subts = _discover_subtypes(_MEM.MacroModelError)
        @test length(subts) == 8
        for T in subts
            ex = T("synthetic lint test error")
            mapped = Friedman.map_exception(ex; op = "lint.check")
            @test mapped isa Friedman.FrdcError
            @test mapped.mems_exception == string(nameof(T))
            @test mapped.code != "model/macro-error"
            @test mapped.code != "internal/unexpected"
            @test mapped.exit_code == Friedman.error_exit_class(T)
            @test mapped.exit_code in (3, 4, 5)
            @test mapped.fix_hint !== nothing
            @test !isempty(mapped.fix_hint)
        end
    end

    @testset "1.3 Every registered OpSpec upstream_fn & upstream_kwargs matches live MEMs methods" begin
        ops = Friedman.list_ops()
        @test !isempty(ops)
        violations = String[]
        for spec in ops
            append!(violations, _check_op_upstream_parity(spec))
        end
        @test isempty(violations)
    end

    @testset "1.4 Zero retired upstream functions or retired kwargs in src/" begin
        root = _repo_root()
        hits = String[]
        for rel in _walk_jl_files(root, "src")
            raw = read(joinpath(root, rel), String)
            append!(hits, _lint_src_for_retired_upstream(rel, raw))
        end
        @test isempty(hits)
    end

    @testset "1.5 Negative-injection self-tests" begin
        noop(params::Dict{Symbol,Any}, ctx::Friedman.ExecutionContext) = nothing

        bad_kw_spec = Friedman.OpSpec(
            "lint.bad-kw",
            noop;
            pillar = :core,
            summary = "Synthetic spec with invalid upstream kwarg.",
            upstream_fn = :estimate_var,
            upstream_kwargs = [:nonexistent_kwarg_xyz],
        )
        kw_errs = _check_op_upstream_parity(bad_kw_spec)
        @test !isempty(kw_errs)
        @test any(e -> occursin("nonexistent_kwarg_xyz", e), kw_errs)

        bad_fn_spec = Friedman.OpSpec(
            "lint.bad-fn",
            noop;
            pillar = :core,
            summary = "Synthetic spec with nonexistent upstream function.",
            upstream_fn = :not_a_real_mems_function,
        )
        fn_errs = _check_op_upstream_parity(bad_fn_spec)
        @test !isempty(fn_errs)

        retired_fn_hits = _lint_src_for_retired_upstream("src/fake.jl", "x = lp_irf(m, 12)\n")
        @test !isempty(retired_fn_hits)

        retired_kw_hits = _lint_src_for_retired_upstream("src/fake.jl", "f(m; maxiter = 100)\n")
        @test !isempty(retired_kw_hits)

        # Confirm valid SMC/SMC2 `:n_smc` is NOT flagged
        smc_hits = _lint_src_for_retired_upstream("src/fake.jl", "SMC(; n_smc = 500)\n")
        @test isempty(smc_hits)
    end
end
