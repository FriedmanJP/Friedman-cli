# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Documenter

const _DOCS_DIR = @__DIR__
const _REPO_ROOT = dirname(_DOCS_DIR)
const _SRC_DIR = joinpath(_DOCS_DIR, "src")
const _BUILD_DIR = joinpath(_DOCS_DIR, "build")
const _PAGE_META_PATH = joinpath(_DOCS_DIR, "page_meta.json")
const _CANONICAL_URL = "https://api.friedman.jp/Friedman-cli/stable/"
const _BASE_URL = get(ENV, "GITHUB_REF_NAME", "") == "dev" ?
    "https://api.friedman.jp/Friedman-cli/dev" :
    "https://api.friedman.jp/Friedman-cli/stable"

# Exact 11-page documentation manifest (single source of truth for makedocs, mirrors, and llms*.txt).
const _PAGE_CATALOG = (
    (rel = "index.md", title = "Overview", section = :core, desc = "LLM router landing page, 3-step progressive discovery, and 12-pillar operation map."),
    (rel = "quickref.md", title = "Agent Quick Reference", section = :core, desc = "Single-file quick reference: CLI grammar, global flags, handle URIs, 5 golden recipes, and top-16 footguns."),
    (rel = "agent-contract.md", title = "Agent Contract", section = :core, desc = "Normative CLI grammar, flag precedence, Envelope v2, slicing/spill protocol, exit codes 0-6/130, and RFC 6902 self-heal."),
    (rel = "orchestration.md", title = "Orchestration & MCP", section = :core, desc = "Decision tree and specs for single-shot DAG v2 (`frdc run`), async WAL jobs (`frdc job`), homotopy sweeps, and MCP server."),
    (rel = "structural-macro.md", title = "Structural Macro & DSL", section = :core, desc = "Mode A JSON builders and Mode B zero-eval AST DSL sandbox, solvers, Bayesian/moment estimators, checkpoints, and policy OPP."),
    (rel = "recipes.md", title = "Recipes", section = :core, desc = "13 empirically verified end-to-end recipes spanning all 11 econometric pillars, DAGs, sweeps, async jobs, and MCP."),
    (rel = "footguns-and-recovery.md", title = "Footguns & Recovery", section = :core, desc = "Top-16 LLM agent footguns (including silent sweep exit-0) and symptom-to-RFC-6902 automated recovery playbook."),
    (rel = "reference/presets-and-datasets.md", title = "Presets & Datasets", section = :reference, desc = "Auto-generated catalog of 33 structural presets, 15 blocks, 16 solvers, 10 estimators, 13 datasets, 36 DGPs, and 8 oracles."),
    (rel = "reference/errors-and-env.md", title = "Errors & Environment", section = :reference, desc = "Auto-generated index of all 164 canonical error codes across 6 namespaces and all 33 FRDC_* environment variables."),
    (rel = "reference/ops-index.md", title = "Operation Index", section = :optional, desc = "Complete 403-operation table grouped by pillar with cost class, capability flags, and 1-line summaries."),
    (rel = "internals/architecture.md", title = "Runtime Architecture", section = :optional, desc = "C99 FRDCACHE v3, Overwatch supervisor, FRDIPC v3/v2 framing, thread pools, caches, and standalone packaging."),
)

# -----------------------------------------------------------------------------
# Pure-Base minimal JSON parser for `docs/page_meta.json` metadata sidecar
# -----------------------------------------------------------------------------

mutable struct _JsonCursor
    s::String
    i::Int
    n::Int
end

function _j_skip_ws!(c::_JsonCursor)::Nothing
    while c.i <= c.n && c.s[c.i] in (' ', '\t', '\r', '\n')
        c.i = nextind(c.s, c.i)
    end
    return nothing
end

function _j_parse_string!(c::_JsonCursor)::String
    c.i <= c.n && c.s[c.i] == '"' || error("Expected '\"' in frdc-meta JSON at index $(c.i)")
    c.i = nextind(c.s, c.i)
    buf = IOBuffer()
    while c.i <= c.n
        ch = c.s[c.i]
        c.i = nextind(c.s, c.i)
        if ch == '"'
            return String(take!(buf))
        elseif ch == '\\'
            c.i <= c.n || error("Unterminated escape in frdc-meta JSON")
            esc = c.s[c.i]
            c.i = nextind(c.s, c.i)
            if esc == '"' || esc == '\\' || esc == '/'
                write(buf, esc)
            elseif esc == 'b'
                write(buf, '\b')
            elseif esc == 'f'
                write(buf, '\f')
            elseif esc == 'n'
                write(buf, '\n')
            elseif esc == 'r'
                write(buf, '\r')
            elseif esc == 't'
                write(buf, '\t')
            elseif esc == 'u'
                hex_chars = Char[]
                for _ in 1:4
                    c.i <= c.n || error("Truncated \\u escape in frdc-meta JSON")
                    push!(hex_chars, c.s[c.i])
                    c.i = nextind(c.s, c.i)
                end
                write(buf, Char(parse(UInt32, String(hex_chars); base = 16)))
            else
                write(buf, esc)
            end
        else
            write(buf, ch)
        end
    end
    error("Unterminated string in frdc-meta JSON")
end

function _j_parse_value!(c::_JsonCursor)
    _j_skip_ws!(c)
    c.i <= c.n || error("Unexpected end of frdc-meta JSON")
    ch = c.s[c.i]
    if ch == '"'
        return _j_parse_string!(c)
    elseif ch == '['
        c.i = nextind(c.s, c.i)
        arr = Any[]
        _j_skip_ws!(c)
        if c.i <= c.n && c.s[c.i] == ']'
            c.i = nextind(c.s, c.i)
            return arr
        end
        while true
            push!(arr, _j_parse_value!(c))
            _j_skip_ws!(c)
            c.i <= c.n || error("Unterminated array in frdc-meta JSON")
            if c.s[c.i] == ','
                c.i = nextind(c.s, c.i)
            elseif c.s[c.i] == ']'
                c.i = nextind(c.s, c.i)
                return arr
            else
                error("Expected ',' or ']' in frdc-meta JSON at index $(c.i)")
            end
        end
    elseif ch == '{'
        return _j_parse_object!(c)
    elseif startswith(SubString(c.s, c.i), "true")
        c.i = nextind(c.s, c.i, 4)
        return true
    elseif startswith(SubString(c.s, c.i), "false")
        c.i = nextind(c.s, c.i, 5)
        return false
    elseif startswith(SubString(c.s, c.i), "null")
        c.i = nextind(c.s, c.i, 4)
        return nothing
    else
        start_i = c.i
        while c.i <= c.n && (isdigit(c.s[c.i]) || c.s[c.i] in ('-', '+', '.', 'e', 'E'))
            c.i = nextind(c.s, c.i)
        end
        tok = SubString(c.s, start_i, prevind(c.s, c.i))
        isempty(tok) && error("Unexpected token in frdc-meta JSON at index $(start_i)")
        iv = tryparse(Int, tok)
        return iv !== nothing ? iv : parse(Float64, tok)
    end
end

function _j_parse_object!(c::_JsonCursor)::Vector{Pair{String,Any}}
    _j_skip_ws!(c)
    c.i <= c.n && c.s[c.i] == '{' || error("Expected '{' in frdc-meta JSON")
    c.i = nextind(c.s, c.i)
    pairs = Pair{String,Any}[]
    _j_skip_ws!(c)
    if c.i <= c.n && c.s[c.i] == '}'
        c.i = nextind(c.s, c.i)
        return pairs
    end
    while true
        _j_skip_ws!(c)
        k = _j_parse_string!(c)
        _j_skip_ws!(c)
        c.i <= c.n && c.s[c.i] == ':' || error("Expected ':' in frdc-meta JSON")
        c.i = nextind(c.s, c.i)
        v = _j_parse_value!(c)
        push!(pairs, k => v)
        _j_skip_ws!(c)
        c.i <= c.n || error("Unterminated object in frdc-meta JSON")
        if c.s[c.i] == ','
            c.i = nextind(c.s, c.i)
        elseif c.s[c.i] == '}'
            c.i = nextind(c.s, c.i)
            return pairs
        else
            error("Expected ',' or '}' in frdc-meta JSON at index $(c.i)")
        end
    end
end

function _parse_frdc_meta_json(raw_json::AbstractString)::Vector{Pair{String,Any}}
    s = String(strip(raw_json))
    cur = _JsonCursor(s, firstindex(s), lastindex(s))
    return _j_parse_object!(cur)
end

function _yaml_scalar(v)::String
    v === nothing && return "null"
    v isa Bool && return v ? "true" : "false"
    v isa Number && return string(v)
    s = String(v)
    if occursin(r"^[A-Za-z0-9_.-]+$", s)
        return s
    end
    esc = replace(replace(s, "\\" => "\\\\"), "\"" => "\\\"")
    return "\"" * esc * "\""
end

function _load_page_meta(path::String)::Dict{String,Vector{Pair{String,Any}}}
    isfile(path) || error("Missing page metadata file: $(path)")
    top = _parse_frdc_meta_json(read(path, String))
    out = Dict{String,Vector{Pair{String,Any}}}()
    for (k, v) in top
        v isa Vector{Pair{String,Any}} || error("docs/page_meta.json entry '$(k)' must be a JSON object")
        out[k] = v
    end
    return out
end

function _render_yaml_frontmatter(meta_pairs::Vector{Pair{String,Any}}, rel::String)::String
    io = IOBuffer()
    println(io, "---")
    has_src = false
    for (k, v) in meta_pairs
        k == "source_url" && (has_src = true)
        if v isa AbstractVector{Pair{String,Any}}
            println(io, "$(k):")
            for (sk, sv) in v
                println(io, "  $(sk): $(_yaml_scalar(sv))")
            end
        elseif v isa AbstractVector
            items = String[_yaml_scalar(el) for el in v]
            println(io, "$(k): [" * join(items, ", ") * "]")
        else
            println(io, "$(k): $(_yaml_scalar(v))")
        end
    end
    has_src || println(io, "source_url: $(_yaml_scalar(_BASE_URL * "/" * rel))")
    println(io, "---")
    return String(take!(io))
end

# -----------------------------------------------------------------------------
# Markdown lowering: `@id`, `@ref`, Documenter `@`-blocks, smoke/gen comments
# -----------------------------------------------------------------------------

function _collect_anchor_maps(src_dir::String, rels::Vector{String})::Tuple{Dict{String,String},Dict{String,String}}
    id_map = Dict{String,String}()
    title_map = Dict{String,String}()
    for rel in rels
        lines = readlines(joinpath(src_dir, rel))
        in_fence = false
        fence_char = '`'
        fence_len = 0
        for line in lines
            s = lstrip(line)
            mf = match(r"^(`{3,}|~{3,})", s)
            if mf !== nothing
                tok = mf.captures[1]
                ch = tok[1]
                len = length(tok)
                if !in_fence
                    in_fence = true
                    fence_char = ch
                    fence_len = len
                    continue
                elseif ch == fence_char && len >= fence_len && isempty(strip(s[(len + 1):end]))
                    in_fence = false
                    continue
                end
            end
            in_fence && continue
            mid = match(r"^#{1,6}\s+\[([^\]]+)\]\(@id\s+([^)\s]+)\)\s*$", line)
            if mid !== nothing
                title = lowercase(strip(String(mid.captures[1])))
                slug = String(mid.captures[2])
                id_map[slug] = rel
                haskey(title_map, title) || (title_map[title] = rel)
                continue
            end
            mh = match(r"^#{1,6}\s+(.+?)\s*$", line)
            if mh !== nothing
                title = lowercase(strip(String(mh.captures[1])))
                haskey(title_map, title) || (title_map[title] = rel)
            end
        end
    end
    return (id_map, title_map)
end

function _inline_code_spans(line::String)::Vector{UnitRange{Int}}
    spans = UnitRange{Int}[]
    i = firstindex(line)
    n = lastindex(line)
    while i <= n
        bt = findnext('`', line, i)
        bt === nothing && break
        k = bt
        while k <= n && line[k] == '`'
            k = nextind(line, k)
        end
        run_str = String(SubString(line, bt, prevind(line, k)))
        close_rng = k <= n ? findnext(run_str, line, k) : nothing
        if close_rng === nothing
            i = k
            continue
        end
        push!(spans, bt:last(close_rng))
        i = nextind(line, last(close_rng))
    end
    return spans
end

function _replace_outside_inline_code(line::String, rx::Regex, repl_fn::Function)::String
    spans = _inline_code_spans(line)
    matches = RegexMatch[]
    for m in eachmatch(rx, line)
        any(r -> m.offset in r, spans) && continue
        push!(matches, m)
    end
    isempty(matches) && return line
    buf = IOBuffer()
    pos = firstindex(line)
    n = lastindex(line)
    for m in matches
        if m.offset > pos
            write(buf, SubString(line, pos, prevind(line, m.offset)))
        end
        write(buf, repl_fn(m))
        end_byte = m.offset + ncodeunits(m.match)
        pos = end_byte <= ncodeunits(line) ? end_byte : (n + 1)
    end
    if pos <= n
        write(buf, SubString(line, pos, n))
    end
    return String(take!(buf))
end

function _lower_markdown_line(
    line::String,
    rel::String,
    known_rels::Set{String},
    id_map::Dict{String,String},
    title_map::Dict{String,String},
)::String
    # 1. Lower headings with `@id`: `# [Title](@id slug)` -> `# Title`
    s = replace(line, r"^(#{1,6})\s+\[([^\]]+)\]\(@id\s+[^)\s]+\)\s*$" => s"\1 \2")

    # 2. Strip inline smoke/generated HTML comments outside inline code
    s = _replace_outside_inline_code(s, r"<!--\s*frdc-[a-z0-9-]+-smoke\s*-->", _ -> "")
    s = _replace_outside_inline_code(s, r"<!--\s*(?:BEGIN|END)\s+GENERATED:[^>]*-->", _ -> "")

    # 3. Lower `[Label](@ref slug)` -> `[Label](<base_url>/<target_rel>)`
    s = _replace_outside_inline_code(s, r"\[([^\]]+)\]\(@ref\s+([^)\s]+)\)", m -> begin
        lbl = String(m.captures[1])
        slug = String(m.captures[2])
        target = get(id_map, slug, _PAGE_CATALOG[1].rel)
        return "[$(lbl)]($(_BASE_URL)/$(target))"
    end)

    # 4. Lower bare `[Label](@ref)` -> `[Label](<base_url>/<target_rel>)`
    s = _replace_outside_inline_code(s, r"\[([^\]]+)\]\(@ref\)", m -> begin
        lbl = String(m.captures[1])
        target = get(title_map, lowercase(strip(lbl)), nothing)
        return target === nothing ? lbl : "[$(lbl)]($(_BASE_URL)/$(target))"
    end)

    # 5. Rewrite relative links targeting sibling docs/src files into canonical mirror URLs
    rel_dir = dirname(rel)
    s = _replace_outside_inline_code(s, r"(?<!!)\[([^\]]+)\]\(([^)]+)\)", m -> begin
        lbl = String(m.captures[1])
        raw_t = strip(String(m.captures[2]))
        if startswith(raw_t, "http://") || startswith(raw_t, "https://") ||
           startswith(raw_t, "mailto:") || startswith(raw_t, "#") || startswith(raw_t, "@")
            return String(m.match)
        end
        clean = String(first(split(first(split(raw_t, '#')), '?')))
        isempty(clean) && return String(m.match)
        resolved = replace(normpath(joinpath(rel_dir, clean)), '\\' => '/')
        startswith(resolved, "./") && (resolved = resolved[3:end])
        if resolved in known_rels
            return "[$(lbl)]($(_BASE_URL)/$(resolved))"
        end
        return String(m.match)
    end)
    return s
end

function _lower_doc_page(
    src_path::String,
    rel::String,
    meta_pairs::Vector{Pair{String,Any}},
    known_rels::Set{String},
    id_map::Dict{String,String},
    title_map::Dict{String,String},
)::Tuple{String,String}
    raw_lines = readlines(src_path)
    start_idx = 1
    if !isempty(raw_lines) && occursin(r"^\s*<!--\s*frdc-meta:\s*\{.*\}\s*-->\s*$", raw_lines[1])
        start_idx = 2
    end

    out_lines = String[]
    in_fence = false
    fence_char = '`'
    fence_len = 0
    skip_doc_block = false

    for idx in start_idx:length(raw_lines)
        line = raw_lines[idx]
        s = lstrip(line)
        mf = match(r"^(`{3,}|~{3,})(.*)$", s)
        if mf !== nothing
            tok = mf.captures[1]
            info = strip(String(mf.captures[2]))
            ch = tok[1]
            len = length(tok)
            if !in_fence
                in_fence = true
                fence_char = ch
                fence_len = len
                skip_doc_block = startswith(info, "@")
                skip_doc_block || push!(out_lines, line)
                continue
            elseif ch == fence_char && len >= fence_len && isempty(info)
                was_skip = skip_doc_block
                in_fence = false
                skip_doc_block = false
                was_skip || push!(out_lines, line)
                continue
            end
        end

        if in_fence
            skip_doc_block || push!(out_lines, line)
            continue
        end

        if occursin(r"^\s*<!--\s*frdc-[a-z0-9-]+-smoke\s*-->\s*$", line) ||
           occursin(r"^\s*<!--\s*(?:BEGIN|END)\s+GENERATED:[^>]*-->\s*$", line)
            continue
        end

        lowered = _lower_markdown_line(line, rel, known_rels, id_map, title_map)
        push!(out_lines, lowered)
    end

    body = strip(join(out_lines, "\n"))
    body = replace(body, r"\n{3,}" => "\n\n") * "\n"
    frontmatter = _render_yaml_frontmatter(meta_pairs, rel)
    return (frontmatter, body)
end

# -----------------------------------------------------------------------------
# Post-build asset diet: strip catppuccin themes & compact search_index.js
# -----------------------------------------------------------------------------

function _strip_unused_themes!(build_dir::String)::Int
    themes_dir = joinpath(build_dir, "assets", "themes")
    removed = 0
    if isdir(themes_dir)
        for f in readdir(themes_dir)
            if startswith(f, "catppuccin-") && endswith(f, ".css")
                rm(joinpath(themes_dir, f); force = true)
                removed += 1
            end
        end
    end
    link_rx = r"<link\b[^>]*catppuccin-[^>]*?/?>"
    opt_rx = r"<option\b[^>]*catppuccin-[^>]*>[^<]*</option>"
    for (dir, _, files) in walkdir(build_dir)
        for f in files
            endswith(f, ".html") || continue
            fpath = joinpath(dir, f)
            raw = read(fpath, String)
            occursin("catppuccin-", raw) || continue
            cleaned = replace(replace(raw, link_rx => ""), opt_rx => "")
            cleaned == raw || write(fpath, cleaned)
        end
    end
    return removed
end

function _compact_json_text_literal(inner::String)::String
    # Replace JSON \n / \r / \t escapes with spaces and collapse repeated spaces safely.
    buf = IOBuffer()
    i = firstindex(inner)
    n = lastindex(inner)
    prev_sp = true
    while i <= n
        ch = inner[i]
        if ch == '\\' && i < n
            ni = nextind(inner, i)
            esc = inner[ni]
            if esc in ('n', 'r', 't')
                if !prev_sp
                    write(buf, ' ')
                    prev_sp = true
                end
                i = nextind(inner, ni)
                continue
            else
                write(buf, ch)
                write(buf, esc)
                prev_sp = false
                i = nextind(inner, ni)
                continue
            end
        elseif ch == ' ' || ch == '\t'
            if !prev_sp
                write(buf, ' ')
                prev_sp = true
            end
        else
            write(buf, ch)
            prev_sp = false
        end
        i = nextind(inner, i)
    end
    return rstrip(String(take!(buf)), ' ')
end

function _compact_search_index!(build_dir::String)::Nothing
    idx_path = joinpath(build_dir, "search_index.js")
    isfile(idx_path) || return nothing
    raw = read(idx_path, String)
    out = IOBuffer()
    i = firstindex(raw)
    n = lastindex(raw)
    expect_text_val = false

    while i <= n
        ch = raw[i]
        if ch == '"'
            # Scan complete JSON string literal respecting backslash escapes
            j = nextind(raw, i)
            while j <= n
                cj = raw[j]
                if cj == '\\' && j < n
                    j = nextind(raw, nextind(raw, j))
                elseif cj == '"'
                    break
                else
                    j = nextind(raw, j)
                end
            end
            j <= n || (write(out, SubString(raw, i, n)); break)
            inner = j > nextind(raw, i) ? String(SubString(raw, nextind(raw, i), prevind(raw, j))) : ""
            if expect_text_val
                write(out, '"')
                write(out, _compact_json_text_literal(inner))
                write(out, '"')
                expect_text_val = false
            else
                write(out, '"')
                write(out, inner)
                write(out, '"')
                if inner == "text"
                    k = nextind(raw, j)
                    while k <= n && raw[k] in (' ', '\t', '\r', '\n')
                        k = nextind(raw, k)
                    end
                    if k <= n && raw[k] == ':'
                        expect_text_val = true
                    end
                end
            end
            i = nextind(raw, j)
        else
            write(out, ch)
            if expect_text_val && !(ch in (':', ' ', '\t', '\r', '\n'))
                expect_text_val = false
            end
            i = nextind(raw, i)
        end
    end
    write(idx_path, String(take!(out)))
    return nothing
end

# -----------------------------------------------------------------------------
# Emit schemas, lowered .md mirrors, llms.txt, and llms-full.txt
# -----------------------------------------------------------------------------

function _copy_schemas!(repo_root::String, build_dir::String)::Nothing
    dst_dir = joinpath(build_dir, "schema")
    mkpath(dst_dir)
    for fname in ("envelope-v2.json", "dag-v2.json")
        src = joinpath(repo_root, "schema", fname)
        isfile(src) || error("Missing schema file: $(src)")
        cp(src, joinpath(dst_dir, fname); force = true)
    end
    return nothing
end

function _emit_llms_txt(build_dir::String)::Nothing
    io = IOBuffer()
    println(io, "# Friedman-cli (frdc)")
    println(io)
    println(
        io,
        "> Agent-native econometric and structural macroeconomics CLI/MCP runtime (v2.0.2) over MacroEconometricModels.jl (v2.1.4): " *
        "403 operations across 11 pillars + control, pure JLD2 v2 handles, zero-eval structural DSL, single-shot parallel DAGs, " *
        "homotopy parameter sweeps, durable async jobs, and C99 Overwatch/MCP proxy.",
    )
    println(io)
    println(
        io,
        "Prefer live 3-depth discovery (`frdc schema`, `frdc schema --search <kw>`, `frdc schema --op <id>`) for leaf parameter schemas rather than guessing flags.",
    )
    println(io)

    println(io, "## Core Guides")
    println(io)
    for p in _PAGE_CATALOG
        p.section === :core || continue
        println(io, "- [$(p.title)]($(_BASE_URL)/$(p.rel)): $(p.desc)")
    end
    println(io)

    println(io, "## Reference")
    println(io)
    for p in _PAGE_CATALOG
        p.section === :reference || continue
        println(io, "- [$(p.title)]($(_BASE_URL)/$(p.rel)): $(p.desc)")
    end
    println(io, "- [Complete Core Docs (Single File)]($(_BASE_URL)/llms-full.txt): Concatenated markdown of all 9 core pages for single-shot LLM context ingestion.")
    println(io)

    println(io, "## Schemas")
    println(io)
    println(io, "- [Envelope v2 JSON Schema]($(_BASE_URL)/schema/envelope-v2.json): Normative Draft 2020-12 contract for stdout result and error envelopes.")
    println(io, "- [DAG v2 JSON Schema]($(_BASE_URL)/schema/dag-v2.json): Normative Draft 2020-12 contract for `frdc run` and MCP `frdc_run_dag` pipelines.")
    println(io)

    println(io, "## Optional")
    println(io)
    for p in _PAGE_CATALOG
        p.section === :optional || continue
        println(io, "- [$(p.title)]($(_BASE_URL)/$(p.rel)): $(p.desc)")
    end

    write(joinpath(build_dir, "llms.txt"), String(take!(io)))
    return nothing
end

function _meta_tier(meta_pairs::Vector{Pair{String,Any}})::String
    for (k, v) in meta_pairs
        k == "tier" && return string(v)
    end
    return "core"
end

function _emit_mirrors_and_llms!(src_dir::String, build_dir::String, meta_path::String)::Nothing
    page_meta = _load_page_meta(meta_path)
    all_rels = String[]
    for (dir, _, files) in walkdir(src_dir)
        for f in files
            endswith(f, ".md") || continue
            push!(all_rels, replace(relpath(joinpath(dir, f), src_dir), '\\' => '/'))
        end
    end
    sort!(all_rels)
    known_rels = Set{String}(all_rels)
    id_map, title_map = _collect_anchor_maps(src_dir, all_rels)

    bodies = Dict{String,String}()
    for rel in all_rels
        mp = get(page_meta, rel, nothing)
        mp === nothing && error("docs/page_meta.json is missing metadata entry for '$(rel)'")
        fm, body = _lower_doc_page(joinpath(src_dir, rel), rel, mp, known_rels, id_map, title_map)
        out_path = joinpath(build_dir, rel)
        mkpath(dirname(out_path))
        write(out_path, fm * "\n" * body)
        bodies[rel] = body
    end

    _emit_llms_txt(build_dir)

    # Concatenate ONLY the 9 Core pages (tier == "core" in docs/page_meta.json; exclude optional)
    full_io = IOBuffer()
    println(full_io, "# Friedman-cli (frdc) — Complete Core Documentation")
    println(full_io)
    println(full_io, "> Concatenated core documentation (9 core pages; excludes optional operation index and runtime architecture internals).")
    println(full_io, "> Index: $(_BASE_URL)/llms.txt")
    for p in _PAGE_CATALOG
        mp = get(page_meta, p.rel, nothing)
        mp === nothing && error("docs/page_meta.json is missing metadata entry for '$(p.rel)'")
        _meta_tier(mp) == "optional" && continue
        body = get(bodies, p.rel, nothing)
        body === nothing && error("Missing lowered body for core page: $(p.rel)")
        println(full_io)
        println(full_io, "<!-- page: $(p.rel) -->")
        println(full_io, "Source: $(_BASE_URL)/$(p.rel)")
        println(full_io)
        write(full_io, body)
    end
    write(joinpath(build_dir, "llms-full.txt"), String(take!(full_io)))
    return nothing
end

# -----------------------------------------------------------------------------
# Build HTML site, run post-build hooks, and optionally deploy
# -----------------------------------------------------------------------------

makedocs(;
    sitename = "Friedman-cli",
    repo = Remotes.GitHub("FriedmanJP", "Friedman-cli"),
    checkdocs = :none,
    warnonly = false,
    pages = [
        "Overview" => "index.md",
        "Agent Quick Reference" => "quickref.md",
        "Agent Contract" => "agent-contract.md",
        "Orchestration & MCP" => "orchestration.md",
        "Structural Macro & DSL" => "structural-macro.md",
        "Recipes" => "recipes.md",
        "Footguns & Recovery" => "footguns-and-recovery.md",
        "Reference" => [
            "Presets & Datasets" => "reference/presets-and-datasets.md",
            "Errors & Environment" => "reference/errors-and-env.md",
            "Operation Index" => "reference/ops-index.md",
        ],
        "Internals" => [
            "Runtime Architecture" => "internals/architecture.md",
        ],
    ],
    format = Documenter.HTML(;
        prettyurls = true,
        canonical = _CANONICAL_URL,
        edit_link = "master",
        assets = ["assets/custom.css", "assets/theme-toggle.js"],
        size_threshold = 750 * 2^10,
        size_threshold_warn = 500 * 2^10,
    ),
)

_strip_unused_themes!(_BUILD_DIR)
_compact_search_index!(_BUILD_DIR)
_copy_schemas!(_REPO_ROOT, _BUILD_DIR)
_emit_mirrors_and_llms!(_SRC_DIR, _BUILD_DIR, _PAGE_META_PATH)

if get(ENV, "FRDC_DOCS_NO_DEPLOY", "0") != "1"
    deploydocs(;
        repo = "github.com/FriedmanJP/Friedman-cli.git",
        devbranch = "master",
        push_preview = true,
    )
end
