# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Test
using TOML

const _MAX_FILE_LOC = 800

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

function _is_literal_pair_dict_call(rhs::Expr)::Bool
    length(rhs.args) >= 2 || return false
    for arg in rhs.args[2:end]
        if !(arg isa Expr && arg.head === :call && length(arg.args) == 3 && arg.args[1] === :(=>))
            return false
        end
    end
    return true
end

function _is_symbol_mutated(sym::Symbol, all_code::String)::Bool
    sname = string(sym)
    rx_set = Regex("\\b" * sname * "\\s*\\[[^\\]]+\\]\\s*=")
    rx_fn = Regex("\\b(?:push!|pop!|delete!|empty!|merge!|setindex!|get!)\\s*\\(\\s*" * sname * "\\b")
    return occursin(rx_set, all_code) || occursin(rx_fn, all_code)
end

function _unwrap_single_block(ex)
    while ex isa Expr && ex.head === :block
        exprs = Any[a for a in ex.args if !(a isa LineNumberNode)]
        length(exprs) == 1 || break
        ex = exprs[1]
    end
    return ex
end

function _is_sys_iswindows(ex)::Bool
    e = _unwrap_single_block(ex)
    e isa Expr && e.head === :call && length(e.args) == 1 || return false
    c = e.args[1]
    return c isa Expr && c.head === :. && length(c.args) == 2 && c.args[1] === :Sys && c.args[2] == QuoteNode(:iswindows)
end

_cond_implies_windows(ex)::Bool = (e = _unwrap_single_block(ex); _is_sys_iswindows(e) || (e isa Expr && e.head === :&& && length(e.args) == 2 && (_cond_implies_windows(e.args[1]) || _cond_implies_windows(e.args[2]))))
_cond_implies_not_windows(ex)::Bool = (e = _unwrap_single_block(ex); e isa Expr && e.head === :call && length(e.args) == 2 && e.args[1] === :! && _is_sys_iswindows(e.args[2]))

function _lint_stdcall_guard!(hits::Vector{String}, rel::String, ast)::Nothing
    function _walk(ex, in_win::Bool, in_static::Bool)
        ex isa Expr || return
        if ex.head === :macrocall && !isempty(ex.args) && ex.args[1] === Symbol("@static")
            for a in ex.args[2:end]; a isa LineNumberNode || _walk(a, in_win, true); end
            return
        elseif in_static && ex.head in (:if, :elseif) && length(ex.args) >= 2
            cond, then_b = ex.args[1], ex.args[2]
            _walk(cond, in_win, false)
            is_win, is_not_win = _cond_implies_windows(cond), _cond_implies_not_windows(cond)
            _walk(then_b, is_win ? true : in_win, false)
            if length(ex.args) >= 3
                alt = ex.args[3]
                is_elif = alt isa Expr && alt.head === :elseif
                _walk(alt, (!is_elif && is_not_win) ? true : in_win, is_elif)
            end
            return
        elseif in_static && ex.head === :&& && length(ex.args) == 2 && _cond_implies_windows(ex.args[1])
            _walk(ex.args[1], in_win, false); _walk(ex.args[2], true, false); return
        elseif !in_win && ((ex.head === :call && !isempty(ex.args) && ex.args[1] === :ccall) || (ex.head === :macrocall && !isempty(ex.args) && ex.args[1] === Symbol("@ccall")))
            any(a -> a === :stdcall, ex.args[2:end]) && push!(hits, "$(rel) [CH-11]: unguarded stdcall ccall outside @static if Sys.iswindows()")
        end
        for a in ex.args; _walk(a, in_win, false); end
    end
    _walk(ast, false, false)
    return nothing
end

_lint_no_distributed_dep(proj::AbstractDict)::Vector{String} =
    (deps = get(proj, "deps", nothing); (deps isa AbstractDict && haskey(deps, "Distributed")) ? String["Project.toml [CH-12]: [deps] must not contain \"Distributed\""] : String[])

function _lint_src_concurrency_hygiene(rel::String, raw::String; all_src_code::String = _strip_code(raw))::Vector{String}
    hits = String[]
    code = _strip_code(raw)

    token_rules = (
        ("CH-01", r"\bredirect_(stdout|stderr|stdio)\s*\(", "forbidden stdio redirection"),
        ("CH-02", r"\bRandom\.seed!\s*\(", "forbidden global Random.seed!"),
        ("CH-03", r"\bENV\s*\[[^\]]*\]\s*=", "forbidden ENV mutation"),
        ("CH-03", r"\bdelete!\s*\(\s*ENV\b", "forbidden delete!(ENV, ...)"),
        ("CH-03", r"\bwithenv\s*\(", "forbidden withenv(...) in src/"),
        ("CH-06", r"\bThreads\.threadid\s*\(", "forbidden Threads.threadid()"),
        ("CH-07", r"\bMain\.", "forbidden Main. coupling"),
        ("CH-07", r"\bisdefined\s*\(\s*Main\b", "forbidden Main lookup"),
        ("CH-08", r"@eval\b", "forbidden @eval"),
        ("CH-08", r"\b(?:Core|Base)\.eval\b", "forbidden dynamic eval"),
        ("CH-09", r"(?<![\w.])error\s*\(", "forbidden bare error(...) — throw FrdcError"),
        ("CH-09", r"@assert\b", "forbidden @assert in src/ — throw FrdcError"),
    )

    for (rule_id, rx, desc) in token_rules
        occursin(rx, code) && push!(hits, "$(rel) [$(rule_id)]: $(desc)")
    end
    if rel != "src/engine/distributed_burst.jl"
        occursin(r"\bBase\.invokelatest\b", code) && push!(hits, "$(rel) [CH-08]: forbidden Base.invokelatest (permitted only in src/engine/distributed_burst.jl)")
    end
    if rel != "src/engine/scheduler.jl"
        occursin(r"\bBLAS\.set_num_threads\b", code) && push!(hits, "$(rel) [CH-05]: BLAS.set_num_threads permitted only in src/engine/scheduler.jl")
        occursin(r"\bFFTW\.set_num_threads\b", code) && push!(hits, "$(rel) [CH-05]: FFTW.set_num_threads forbidden outside scheduler")
    end

    # AST check for unlocked module-level Ref/Dict/Set/Channel globals
    ast = Meta.parseall(raw; filename = rel)
    always_banned_ctors = Set{Symbol}([:Ref, :IdDict, :Set, :Channel, :ReentrantLock])

    function _walk_top(ex)
        ex isa Expr || return
        if ex.head in (:function, :->, :macro, :struct)
            return
        elseif ex.head === :global
            push!(hits, "$(rel) [CH-04]: global declaration/mutation forbidden")
            return
        elseif ex.head === :const && length(ex.args) == 1
            assign = ex.args[1]
            if assign isa Expr && assign.head === :(=) && length(assign.args) == 2
                lhs = assign.args[1]
                rhs = assign.args[2]
                if rhs isa Expr && rhs.head === :call && !isempty(rhs.args)
                    callee = rhs.args[1]
                    cname = callee isa Symbol ? callee :
                            (callee isa Expr && callee.head === :curly ? callee.args[1] : nothing)
                    if cname in always_banned_ctors
                        push!(hits, "$(rel) [CH-04]: unlocked module global `const $(lhs) = $(cname)(...)`")
                    elseif cname === :Dict
                        if !(_is_literal_pair_dict_call(rhs) && lhs isa Symbol && !_is_symbol_mutated(lhs, all_src_code))
                            push!(hits, "$(rel) [CH-04]: unlocked mutable module Dict `const $(lhs) = Dict(...)` — wrap in Base.Lockable or Base.OncePerProcess")
                        end
                    end
                end
            end
            return
        end
        for a in ex.args
            _walk_top(a)
        end
    end
    _walk_top(ast)
    _lint_stdcall_guard!(hits, rel, ast)

    return hits
end

function _lint_test_hygiene(rel::String, raw::String)::Vector{String}
    hits = String[]
    code = _strip_code(raw)
    if occursin(r"\bFAST\s*&&\s*return\b", code)
        push!(hits, "$(rel) [CH-09]: forbidden FAST && return inside test file")
    end
    ast = Meta.parseall(raw; filename = rel)
    function _walk_ts(ex, in_ts::Bool)
        ex isa Expr || return
        if ex.head === :macrocall && !isempty(ex.args) && ex.args[1] === Symbol("@testset")
            for a in ex.args[2:end]
                _walk_ts(a, true)
            end
            return
        elseif ex.head in (:function, :->, :do)
            return
        elseif in_ts && ex.head === :return
            push!(hits, "$(rel) [CH-09]: `return` inside @testset silently skips sibling testsets")
        end
        for a in ex.args
            _walk_ts(a, in_ts)
        end
    end
    _walk_ts(ast, false)
    return hits
end

function _check_loc_cap(rel::String, raw::String; limit::Int = _MAX_FILE_LOC)::Vector{String}
    nlines = isempty(raw) ? 0 : count(==('\n'), raw) + (endswith(raw, '\n') ? 0 : 1)
    if nlines > limit
        return String["$(rel) [CH-10]: $(nlines) LOC exceeds hard limit of $(limit) LOC"]
    end
    return String[]
end

@testset "Laws C3 & C6: Concurrency Purity, Test Hygiene, and <= 800 LOC Lint" begin
    root = _repo_root()
    src_files = _walk_jl_files(root, "src")
    test_files = _walk_jl_files(root, "test")

    @testset "3.1 Zero forbidden concurrency/state/eval/error patterns in src/" begin
        @test !isempty(src_files)
        raw_by_file = Dict{String,String}(
            rel => read(joinpath(root, rel), String) for rel in src_files
        )
        all_src_code = join((_strip_code(raw_by_file[rel]) for rel in src_files), "\n")
        hits = String[]
        for rel in src_files
            append!(hits, _lint_src_concurrency_hygiene(rel, raw_by_file[rel]; all_src_code = all_src_code))
        end
        @test isempty(hits)
    end

    @testset "3.2 Zero FAST && return or @testset return traps in test/" begin
        @test !isempty(test_files)
        hits = String[]
        for rel in test_files
            raw = read(joinpath(root, rel), String)
            append!(hits, _lint_test_hygiene(rel, raw))
        end
        @test isempty(hits)
    end

    @testset "3.3 Every .jl file in src/ and test/ is <= 800 LOC" begin
        oversize = String[]
        for rel in vcat(src_files, test_files)
            raw = read(joinpath(root, rel), String)
            append!(oversize, _check_loc_cap(rel, raw))
        end
        @test isempty(oversize)
    end

    @testset "3.4 Project.toml [deps] must not contain Distributed" begin
        proj = TOML.parsefile(joinpath(root, "Project.toml"))
        @test isempty(_lint_no_distributed_dep(proj))
    end

    @testset "3.5 Negative-injection self-tests" begin
        bad_snippets = (
            ("src/fake.jl", "redirect_stdout(devnull) do; end\n"),
            ("src/fake.jl", "redirect_stderr(devnull) do; end\n"),
            ("src/fake.jl", "Random.seed!(42)\n"),
            ("src/fake.jl", "ENV[\"FOO\"] = \"bar\"\n"),
            ("src/fake.jl", "idx = Threads.threadid()\n"),
            ("src/fake.jl", "x = Main.something\n"),
            ("src/fake.jl", "@eval f() = 1\n"),
            ("src/fake.jl", "Base.invokelatest(foo)\n"),
            ("src/fake.jl", "error(\"boom\")\n"),
            ("src/fake.jl", "@assert 1 == 1\n"),
            ("src/fake.jl", "BLAS.set_num_threads(1)\n"),
            ("src/fake.jl", "const BAD_REF = Ref(0)\n"),
            ("src/fake.jl", "const BAD_DICT = Dict{String,Any}()\n"),
            ("src/fake.jl", "ccall((:Foo, \"kernel32\"), stdcall, Cint, ())\n"),
            ("src/fake.jl", "if Sys.iswindows()\n    ccall((:Foo, \"kernel32\"), stdcall, Cint, ())\nend\n"),
            ("src/fake.jl", "@static if Sys.iswindows()\n    nothing\nelse\n    ccall((:Foo, \"kernel32\"), stdcall, Cint, ())\nend\n"),
        )
        for (rel, snippet) in bad_snippets
            @test !isempty(_lint_src_concurrency_hygiene(rel, snippet))
        end

        ok_win_stdcall = "@static if Sys.islinux()\n    nothing\nelseif Sys.iswindows()\n    ccall((:Foo, \"kernel32\"), stdcall, Cint, ())\nend\n"
        @test isempty(_lint_src_concurrency_hygiene("src/fake.jl", ok_win_stdcall))
        @test !isempty(_lint_no_distributed_dep(Dict{String,Any}("deps" => Dict{String,Any}("Distributed" => "8ba89e20-285c-5b6f-9357-94700520ee1b"))))

        # Verify immutable literal const Dict is permitted when unmutated, but rejected if mutated
        lit_dict = "const _OK_MAP = Dict{Symbol,Int}(:a => 1, :b => 2)\n"
        @test isempty(_lint_src_concurrency_hygiene("src/fake.jl", lit_dict))
        mut_dict = "const _MUT_MAP = Dict{Symbol,Int}(:a => 1)\n_MUT_MAP[:b] = 2\n"
        @test !isempty(_lint_src_concurrency_hygiene("src/fake.jl", mut_dict))

        # Verify test FAST && return and 801-LOC catches
        bad_test = "@testset \"x\" begin\n    FAST && return\n    @test true\nend\n"
        @test !isempty(_lint_test_hygiene("test/fake.jl", bad_test))

        big_file = repeat("# line\n", _MAX_FILE_LOC + 1)
        @test !isempty(_check_loc_cap("src/big.jl", big_file))
    end
end
