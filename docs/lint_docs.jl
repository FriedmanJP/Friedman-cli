# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const ROOT = dirname(@__DIR__)
const DOCS_DIR = @__DIR__
const SRCDOCS = joinpath(DOCS_DIR, "src")
const MAX_DOCS_JL_LOC = 750

const CANONICAL_DOCS_URL = "https://api.friedman.jp/Friedman-cli/stable/"
const REQUIRED_DOCS_BADGE =
    "[![Documentation](https://img.shields.io/badge/docs-stable-blue.svg)](https://api.friedman.jp/Friedman-cli/stable/)"
const REQUIRED_CODECOV_BADGE =
    "[![codecov](https://codecov.io/gh/FriedmanJP/Friedman-cli/graph/badge.svg)](https://app.codecov.io/gh/FriedmanJP/Friedman-cli)"
const REQUIRED_LICENSE_BADGE =
    "[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)"

const REQUIRED_HEADER_LINES = (
    "# Friedman-cli",
    "# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>",
    "#",
    "# This file is part of Friedman-cli.",
    "# Licensed under GPL-3.0-only. See LICENSE for details.",
)

# Constructed via concatenation so docs/lint_docs.jl itself stays clean of banned literals.
const BANNED_LEGACY_RULES = (
    ("legacy-ext-1", Regex("\\." * "fmod\\b")),
    ("legacy-ext-2", Regex("\\." * "jls\\b")),
    ("legacy-envelope", Regex("\\b" * "Frdc" * "JlsEnvelope\\b")),
    ("legacy-repl-file", Regex("\\b" * "repl\\.jl\\b")),
    ("legacy-repl-cmd", Regex("\\bfrdc\\s+" * "repl\\b")),
    ("legacy-completions", Regex("\\b" * "completions/")),
    ("legacy-v0", Regex("\\b" * "v0\\.")),
    ("legacy-v1", Regex("\\b" * "v1\\.")),
    ("legacy-wave-id", Regex("\\bW(?:1[0-2]|[1-9])\\b")),
    ("legacy-card-id", Regex("\\bC0\\d{2}\\b")),
    ("legacy-milestone", Regex("\\bM" * "5\\b")),
    ("legacy-gh-pages", Regex("friedmanjp" * "\\.github\\.io", "i")),
    ("legacy-license", Regex("GPL-3\\.0-" * "or-later", "i")),
    ("legacy-mocks", Regex("\\b" * "mocks\\.jl\\b")),
    ("legacy-df", Regex("\\bData" * "Frames\\b")),
    ("legacy-pt", Regex("\\bPretty" * "Tables\\b")),
    ("legacy-csv", Regex("\\bCSV" * "\\.jl\\b")),
    ("legacy-macos-bin", Regex("macOS\\s+standalone\\s+binar", "i")),
)

struct Violation
    file::String
    line::Int
    rule::String
    msg::String
end

function _strip_fences(lines::Vector{String})::Vector{Tuple{Int,String}}
    out = Tuple{Int,String}[]
    in_fence = false
    fence_char = '`'
    fence_len = 0
    for (i, line) in enumerate(lines)
        s = lstrip(line)
        m = match(r"^(`{3,}|~{3,})", s)
        if m !== nothing
            tok = m.captures[1]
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
        in_fence || push!(out, (i, line))
    end
    return out
end

function _strip_inline_code(line::AbstractString)::String
    return replace(String(line), r"`[^`]*`" => "")
end

function _check_banned_strings!(violations::Vector{Violation}, rel::String, path::String)::Nothing
    for (ln, line) in enumerate(readlines(path))
        for (label, rx) in BANNED_LEGACY_RULES
            m = match(rx, line)
            if m !== nothing
                push!(violations, Violation(rel, ln, "BANNED-LEGACY", "forbidden legacy token ($(label)): $(repr(m.match))"))
            end
        end
    end
    return nothing
end

function _check_relative_links!(
    violations::Vector{Violation},
    rel::String,
    path::String;
    confine_to::Union{Nothing,String} = nothing,
)::Nothing
    base_dir = dirname(path)
    lines = readlines(path)
    for (ln, raw_line) in _strip_fences(lines)
        line = _strip_inline_code(raw_line)
        for m in eachmatch(r"(?<!!)\[[^\]]+\]\(([^)]+)\)", line)
            raw_target = strip(String(m.captures[1]))
            isempty(raw_target) && continue
            # Strip optional markdown title `"..."`
            target = first(split(raw_target))
            (startswith(target, "http://") || startswith(target, "https://") ||
             startswith(target, "mailto:") || startswith(target, "#") ||
             startswith(target, "@")) && continue

            clean = first(split(first(split(target, '#')), '?'))
            isempty(clean) && continue

            resolved = normpath(joinpath(base_dir, clean))
            if !ispath(resolved)
                push!(violations, Violation(rel, ln, "BROKEN-LINK", "broken relative markdown link '$(target)' -> $(resolved)"))
                continue
            end
            if confine_to !== nothing
                root_norm = normpath(abspath(confine_to))
                res_norm = normpath(abspath(resolved))
                sep = Base.Filesystem.path_separator
                prefix = endswith(root_norm, sep) ? root_norm : (root_norm * sep)
                if res_norm != root_norm && !startswith(res_norm, prefix)
                    push!(violations, Violation(rel, ln, "ESCAPING-LINK", "docs/src link '$(target)' escapes docs/src/ (breaks Documenter HTML build)"))
                end
            end
        end
    end
    return nothing
end

function _collect_documenter_anchors!(
    violations::Vector{Violation},
    rel::String,
    path::String,
    all_ids::Dict{String,Vector{String}},
    refs_used::Vector{Tuple{String,Int,String}},
)::Nothing
    lines = readlines(path)
    seen_h1 = false
    for (ln, raw_line) in _strip_fences(lines)
        line = _strip_inline_code(raw_line)
        if startswith(raw_line, "# ")
            seen_h1 && push!(violations, Violation(rel, ln, "H1", "multiple H1 headings on page"))
            seen_h1 = true
        end
        m_id = match(r"^#{1,4}\s+\[.+?\]\(@id\s+([^)\s]+)\)\s*$", raw_line)
        if m_id !== nothing
            push!(get!(all_ids, String(m_id.captures[1]), String[]), "$(rel):$(ln)")
        elseif occursin("(@id", line)
            push!(violations, Violation(rel, ln, "BAD-ID", "Documenter @id must wrap the heading as `# [Title](@id slug)`"))
        end
        for m in eachmatch(r"\]\(@ref\s+([^)\s]+)\)", line)
            push!(refs_used, (rel, ln, String(m.captures[1])))
        end
    end
    seen_h1 || push!(violations, Violation(rel, 1, "H1", "page has no `# ` H1 title"))
    return nothing
end

function _check_docs_jl_file!(violations::Vector{Violation}, rel::String, path::String)::Nothing
    raw = read(path, String)
    lines = split(raw, '\n')
    if !isempty(lines) && isempty(lines[end])
        pop!(lines)
    end
    nlines = length(lines)
    if nlines > MAX_DOCS_JL_LOC
        push!(violations, Violation(rel, nlines, "LOC-CAP", "$(nlines) LOC exceeds $(MAX_DOCS_JL_LOC) LOC limit"))
    end
    for (idx, expected) in enumerate(REQUIRED_HEADER_LINES)
        if idx > length(lines) || strip(lines[idx]) != expected
            push!(violations, Violation(rel, idx, "HEADER", "missing exact GPL-3.0-only header line $(idx): $(expected)"))
        end
    end
    return nothing
end

function main()
    violations = Violation[]
    all_ids = Dict{String,Vector{String}}()
    refs_used = Tuple{String,Int,String}[]

    # 1. Verify docs/Project.toml has no [sources] block and compat Documenter = "1"
    proj_path = joinpath(DOCS_DIR, "Project.toml")
    if !isfile(proj_path)
        push!(violations, Violation("docs/Project.toml", 0, "MISSING", "docs/Project.toml is missing"))
    else
        proj_raw = read(proj_path, String)
        if occursin(r"^\s*\[sources\]"m, proj_raw)
            push!(violations, Violation("docs/Project.toml", 0, "NO-SOURCES", "docs/Project.toml must not contain a [sources] block"))
        end
        if !occursin(r"Documenter\s*=\s*\"1\"", proj_raw)
            push!(violations, Violation("docs/Project.toml", 0, "COMPAT", "docs/Project.toml must specify Documenter = \"1\" under [compat]"))
        end
    end

    # 2. Verify docs/make.jl & docs/lint_docs.jl headers, LOC caps, and canonical URL
    make_path = joinpath(DOCS_DIR, "make.jl")
    for fname in ("make.jl", "lint_docs.jl")
        fpath = joinpath(DOCS_DIR, fname)
        if isfile(fpath)
            _check_docs_jl_file!(violations, "docs/" * fname, fpath)
        else
            push!(violations, Violation("docs/" * fname, 0, "MISSING", "required file missing"))
        end
    end

    make_pages = Set{String}()
    if isfile(make_path)
        make_raw = read(make_path, String)
        if !occursin(CANONICAL_DOCS_URL, make_raw)
            push!(violations, Violation("docs/make.jl", 0, "CANONICAL-URL", "docs/make.jl must set canonical = \"$(CANONICAL_DOCS_URL)\""))
        end
        if !occursin(r"warnonly\s*=\s*false", make_raw)
            push!(violations, Violation("docs/make.jl", 0, "STRICT-BUILD", "docs/make.jl must set warnonly = false"))
        end
        for m in eachmatch(r"\"([^\"]+\.md)\"", make_raw)
            push!(make_pages, replace(String(m.captures[1]), '\\' => '/'))
        end
    end

    # 3. Walk docs/src/**/*.md and check bidirectional parity with docs/make.jl
    actual_src_mds = Set{String}()
    if isdir(SRCDOCS)
        for (dir, _, files) in walkdir(SRCDOCS)
            for f in files
                endswith(f, ".md") || continue
                rel = replace(relpath(joinpath(dir, f), SRCDOCS), '\\' => '/')
                push!(actual_src_mds, rel)
            end
        end
    else
        push!(violations, Violation("docs/src", 0, "MISSING", "docs/src/ directory is missing"))
    end

    for rel in sort!(collect(actual_src_mds))
        if !(rel in make_pages)
            push!(violations, Violation("docs/src/" * rel, 0, "UNREFERENCED", "docs/src/$(rel) is not referenced in docs/make.jl pages"))
        end
        full = joinpath(SRCDOCS, rel)
        _check_banned_strings!(violations, "docs/src/" * rel, full)
        _check_relative_links!(violations, "docs/src/" * rel, full; confine_to = SRCDOCS)
        _collect_documenter_anchors!(violations, "docs/src/" * rel, full, all_ids, refs_used)
    end

    for pg in sort!(collect(make_pages))
        if !(pg in actual_src_mds)
            push!(violations, Violation("docs/make.jl", 0, "MISSING-PAGE", "docs/make.jl references missing page docs/src/$(pg)"))
        end
    end

    # 4. Cross-file @id uniqueness and @ref resolution across docs/src/
    for (id, locs) in sort!(collect(pairs(all_ids)); by = first)
        length(locs) == 1 || push!(violations, Violation(first(locs), 0, "DUP-ID", "duplicate @id '$(id)' also at: " * join(locs[2:end], ", ")))
    end
    for (rel, ln, target) in refs_used
        haskey(all_ids, target) || push!(violations, Violation(rel, ln, "BROKEN-REF", "unresolved `@ref $(target)`"))
    end

    # 5. Check README.md, CHANGELOG.md, and docs/clirule.md
    for top_rel in ("README.md", "CHANGELOG.md", "docs/clirule.md")
        full = joinpath(ROOT, top_rel)
        if !isfile(full)
            push!(violations, Violation(top_rel, 0, "MISSING", "$(top_rel) is missing"))
            continue
        end
        _check_banned_strings!(violations, top_rel, full)
        if top_rel != "CHANGELOG.md"
            _check_relative_links!(violations, top_rel, full)
        end
    end

    # 6. Verify README.md canonical badges and absence of workflow docs badge
    readme_path = joinpath(ROOT, "README.md")
    if isfile(readme_path)
        readme_raw = read(readme_path, String)
        occursin(REQUIRED_DOCS_BADGE, readme_raw) ||
            push!(violations, Violation("README.md", 0, "DOCS-BADGE", "README.md missing exact canonical docs badge: $(REQUIRED_DOCS_BADGE)"))
        occursin(REQUIRED_CODECOV_BADGE, readme_raw) ||
            push!(violations, Violation("README.md", 0, "CODECOV-BADGE", "README.md missing exact codecov badge: $(REQUIRED_CODECOV_BADGE)"))
        occursin(REQUIRED_LICENSE_BADGE, readme_raw) ||
            push!(violations, Violation("README.md", 0, "LICENSE-BADGE", "README.md missing exact GPLv3 license badge: $(REQUIRED_LICENSE_BADGE)"))
        if occursin("Documentation.yml/badge.svg", readme_raw)
            push!(violations, Violation("README.md", 0, "WORKFLOW-DOCS-BADGE", "README.md must not use Documentation.yml workflow badge"))
        end
    end

    if !isempty(violations)
        println(stderr, "lint_docs: $(length(violations)) violation(s):")
        for v in violations
            println(stderr, "  $(v.file):$(v.line) [$(v.rule)] $(v.msg)")
        end
        exit(1)
    end

    println(
        "lint_docs: OK ($(length(actual_src_mds)) docs/src pages + README.md + CHANGELOG.md + docs/clirule.md, " *
        "$(length(all_ids)) @id anchors, $(length(refs_used)) @ref links)",
    )
    return nothing
end

main()
