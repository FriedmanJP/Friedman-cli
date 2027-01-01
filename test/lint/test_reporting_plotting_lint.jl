# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using MacroEconometricModels
using Friedman

const _RPL_MEM = MacroEconometricModels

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

function _strip_code(text::AbstractString)::String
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

function _lint_zero_dataframe_source(rel::String, raw::String)::Vector{String}
    hits = String[]
    code = _strip_code(raw)
    rules = (
        (r"\bDataFrame\b", "forbidden DataFrame reference"),
        (r"\bDataFrames\b", "forbidden DataFrames reference"),
        (r"\bPrettyTables\b", "forbidden PrettyTables reference"),
        (r"\bpretty_table\s*\(", "forbidden pretty_table(...) call"),
        (r"\bCSV\b", "forbidden CSV.jl reference"),
    )
    for (rx, desc) in rules
        if occursin(rx, code)
            push!(hits, "$(rel): $(desc)")
        end
    end
    return hits
end

function _lint_render_delegation(raw::String)::Vector{String}
    hits = String[]
    code = _strip_code(raw)
    occursin(r"\bwith_display_backend\b", code) ||
        push!(hits, "src/output/render.jl must delegate via with_display_backend")
    occursin(r"\breport\s*\(", code) ||
        push!(hits, "src/output/render.jl must delegate via MacroEconometricModels.report(...)")
    return hits
end

function _lint_plot_adapter(raw::String)::Vector{String}
    hits = String[]
    code = _strip_code(raw)
    occursin(r"\bdisplay_plot\b", code) &&
        push!(hits, "src/plotting/plot_adapter.jl must never call display_plot (headless only)")
    occursin(r"\bplot_result\b", code) ||
        push!(hits, "src/plotting/plot_adapter.jl must delegate via plot_result")
    occursin(r"\bsave_plot\b", code) ||
        push!(hits, "src/plotting/plot_adapter.jl must delegate via save_plot")
    return hits
end

function _extract_plot_method_types(m::Method)::Vector{Any}
    out = Any[]
    sig = Base.unwrap_unionall(m.sig)
    (sig isa DataType && length(sig.parameters) >= 2) || return out
    function _collect!(t)
        if t isa Union
            _collect!(t.a)
            _collect!(t.b)
        elseif t isa TypeVar
            return nothing
        elseif t isa UnionAll
            tu = Friedman._unwrap_ast_type(t)
            tu !== Any && push!(out, tu)
        elseif t isa DataType && t !== Any
            push!(out, t)
        end
        return nothing
    end
    _collect!(sig.parameters[2])
    return out
end

function _lint_plot_describe_coverage()
    plot_spec = Friedman.get_op("plot")
    valid_params = Set{String}(String[string(p.name) for p in plot_spec.params])
    kwarg_violations = String[]
    view_violations = String[]
    seen_types = Set{Any}()
    n_checked = 0
    n_with_view = 0

    for m in methods(_RPL_MEM.plot_result)
        kws = try Base.kwarg_decl(m) catch; Symbol[] end
        has_view = :view in kws
        for t in _extract_plot_method_types(m)
            t in seen_types && continue
            push!(seen_types, t)
            n_checked += 1
            desc = Friedman.describe_plot_target_for_type(t)
            skws = Set{String}(desc["supported_kwargs"])
            extra = setdiff(skws, valid_params)
            if !isempty(extra)
                push!(kwarg_violations, "$(desc["type"]): non-OpSpec kwargs $(sort!(collect(extra)))")
            end
            views = desc["views"]
            if has_view
                n_with_view += 1
                isempty(views) && push!(view_violations, "$(desc["type"]): accepts :view but views == []")
            else
                !isempty(views) && push!(view_violations, "$(desc["type"]): lacks :view but views == $(views)")
            end
        end
    end

    # Explicit checks for the 3 delegating types highlighted in #415
    for dt in (_RPL_MEM.BVARPosterior, _RPL_MEM.BayesianDSGE, _RPL_MEM.ConstrainedOPPResult)
        desc = Friedman.describe_plot_target_for_type(dt)
        isempty(desc["views"]) && push!(view_violations, "$(desc["type"]): delegating type missing views")
    end

    # Explicit checks for Nowcast wrapper view discovery (M222-04)
    for (nt, exp_views) in (
        (_RPL_MEM.NowcastDFM, Set(["contributions", "heatmap", "overview"])),
        (_RPL_MEM.NowcastBVAR, Set(["heatmap", "overview"])),
        (_RPL_MEM.NowcastBridge, Set(["heatmap", "overview"])),
    )
        desc = Friedman.describe_plot_target_for_type(nt)
        got = Set{String}(String.(desc["views"]))
        got != exp_views && push!(view_violations, "$(desc["type"]): expected views $(sort!(collect(exp_views))), got $(sort!(collect(got)))")
    end

    return (
        n_checked = n_checked,
        n_with_view = n_with_view,
        kwarg_violations = kwarg_violations,
        view_violations = view_violations,
    )
end

@testset "Law C4: Zero-DataFrame Reporting & Headless Plotting Delegation Lint" begin
    root = _repo_root()
    src_files = _walk_jl_files(root, "src")

    @testset "5.1 Zero DataFrame, DataFrames, PrettyTables, or CSV references in src/" begin
        @test !isempty(src_files)
        hits = String[]
        for rel in src_files
            raw = read(joinpath(root, rel), String)
            append!(hits, _lint_zero_dataframe_source(rel, raw))
        end
        @test isempty(hits)
    end

    @testset "5.2 src/output/render.jl delegates directly to with_display_backend and report" begin
        render_path = joinpath(root, "src", "output", "render.jl")
        @test isfile(render_path)
        raw = read(render_path, String)
        @test isempty(_lint_render_delegation(raw))
    end

    @testset "5.3 src/plotting/plot_adapter.jl is strictly headless (zero display_plot)" begin
        plot_path = joinpath(root, "src", "plotting", "plot_adapter.jl")
        @test isfile(plot_path)
        raw = read(plot_path, String)
        @test isempty(_lint_plot_adapter(raw))
    end

    @testset "5.4 Negative-injection self-tests" begin
        for snippet in (
            "df = DataFrame(a = [1, 2])\n",
            "using DataFrames\n",
            "using PrettyTables\n",
            "pretty_table(io, mat)\n",
            "t = CSV.read(path)\n",
        )
            @test !isempty(_lint_zero_dataframe_source("src/fake.jl", snippet))
        end

        @test !isempty(_lint_render_delegation("function render_report(obj); return \"plain\"; end\n"))
        @test !isempty(_lint_plot_adapter("p = plot_result(obj); display_plot(p); save_plot(p, out)\n"))
    end

    @testset "5.5 348-type plot --describe kwarg subset & :view completeness gate (#415, M222-04)" begin
        res = _lint_plot_describe_coverage()
        @test res.n_checked >= 340
        @test res.n_with_view >= 90
        @test isempty(res.kwarg_violations)
        @test isempty(res.view_violations)
    end

    @testset "5.6 Law C4.2 RFC 8259 null + nonfinite side-channel default (#452)" begin
        @test sprint(io -> Friedman.write_json_value(io, NaN)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, Inf)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, -Inf)) == "null"
        @test sprint(io -> Friedman.write_json_value(io, NaN; nonfinite = :string)) == "\"NaN\""
        env_raw = read(joinpath(root, "src", "output", "envelope.jl"), String)
        ren_raw = read(joinpath(root, "src", "output", "render.jl"), String)
        @test occursin("nonfinite::Symbol = :null", env_raw)
        @test occursin("_collect_table_nonfinite", env_raw)
        @test occursin("\"_nonfinite\"", ren_raw)
    end
end
