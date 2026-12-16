# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test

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
end
