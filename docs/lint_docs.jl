# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using JSON3

const _CHECK_BUILD_MODE = ("--check-build" in ARGS)
if !_CHECK_BUILD_MODE
    import Friedman
end

module _FrdcGenRefCheck
    const _GEN_PATH = joinpath(@__DIR__, "generate_reference.jl")
    if !("--check-build" in ARGS) && isfile(_GEN_PATH)
        include(_GEN_PATH)
    end
end

const ROOT = dirname(@__DIR__)
const DOCS_DIR = @__DIR__
const SRCDOCS = joinpath(DOCS_DIR, "src")
const BUILD_DIR = joinpath(DOCS_DIR, "build")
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

const TOKEN_CAPS_TOP = Dict{String,Int}(
    "README.md" => 2200,
    "AGENTS.md" => 1800,
    "skills/friedman-cli/SKILL.md" => 2500,
    "CHANGELOG.md" => 1600,
)
const SKILL_REF_CAP = 2500

const TOKEN_CAPS_SRC = Dict{String,Int}(
    "index.md" => 2000,
    "quickref.md" => 2500,
    "agent-contract.md" => 4500,
    "orchestration.md" => 4000,
    "structural-macro.md" => 5000,
    "recipes.md" => 4500,
    "footguns-and-recovery.md" => 3000,
    "reference/presets-and-datasets.md" => 3500,
    "reference/errors-and-env.md" => 3000,
    "reference/ops-index.md" => 13000,
    "internals/architecture.md" => 5500,
)

const CORE_SRC_PAGES = Set{String}([
    "index.md", "quickref.md", "agent-contract.md", "orchestration.md",
    "structural-macro.md", "recipes.md", "footguns-and-recovery.md",
    "reference/presets-and-datasets.md", "reference/errors-and-env.md",
])

const CORE_SUM_CAP = 32000
const TOTAL_SRC_SUM_CAP = 50500
const LLMS_TXT_CAP = 1200
const LLMS_FULL_CAP = 32500
const SEARCH_INDEX_MAX_BYTES = 524_288
const _LEAKED_DOC_MARKERS = (("(@id", "(@id"), ("(@ref", "(@ref"), ("```@", "```@"), ("<!-- frdc-meta:", "<!-- frdc-meta:"))

struct Violation
    file::String
    line::Int
    rule::String
    msg::String
end

include(joinpath(@__DIR__, "lint_checks.jl"))

function _check_readme_hygiene!(violations::Vector{Violation})::Nothing
    readme_path = joinpath(ROOT, "README.md")
    isfile(readme_path) || return nothing
    readme_raw = read(readme_path, String)
    occursin(REQUIRED_DOCS_BADGE, readme_raw) ||
        push!(violations, Violation("README.md", 0, "DOCS-BADGE", "README.md missing exact canonical docs badge: $(REQUIRED_DOCS_BADGE)"))
    occursin(REQUIRED_CODECOV_BADGE, readme_raw) ||
        push!(violations, Violation("README.md", 0, "CODECOV-BADGE", "README.md missing exact codecov badge: $(REQUIRED_CODECOV_BADGE)"))
    occursin(REQUIRED_LICENSE_BADGE, readme_raw) ||
        push!(violations, Violation("README.md", 0, "LICENSE-BADGE", "README.md missing exact GPLv3 license badge: $(REQUIRED_LICENSE_BADGE)"))
    occursin("Documentation.yml/badge.svg", readme_raw) &&
        push!(violations, Violation("README.md", 0, "WORKFLOW-DOCS-BADGE", "README.md must not use Documentation.yml workflow badge"))
    for (ln, line) in _strip_fences(readlines(readme_path))
        for (tag, rx) in (("<details", r"<details\b"i), ("<summary", r"<summary\b"i), ("<picture", r"<picture\b"i), ("<hr", r"<hr\b"i))
            occursin(rx, line) && push!(violations, Violation("README.md", ln, "README-HYGIENE", "forbidden HTML tag '$(tag)' in README.md"))
        end
        occursin(r"^\s*(?:-{3,}|\*{3,}|_{3,})\s*$", line) &&
            push!(violations, Violation("README.md", ln, "README-HYGIENE", "forbidden body horizontal rule in README.md"))
        (ln > 10 && occursin(r"<img\b"i, line)) &&
            push!(violations, Violation("README.md", ln, "README-HYGIENE", "forbidden body <img> outside top badge strip (lines 1-10) in README.md"))
    end
    return nothing
end

function _check_schemas!(violations::Vector{Violation})::Nothing
    banned_host = "friedmanjp" * ".github.io"
    expected_prefix = "https://api.friedman.jp/Friedman-cli/stable/schema/"
    for fname in ("envelope-v2.json", "dag-v2.json")
        rel, fpath = "schema/" * fname, joinpath(ROOT, "schema", fname)
        if !isfile(fpath)
            push!(violations, Violation(rel, 0, "SCHEMA-ID", "missing required schema file $(rel)"))
            continue
        end
        raw = read(fpath, String)
        occursin(Regex(replace(banned_host, "." => "\\."), "i"), raw) &&
            push!(violations, Violation(rel, 0, "SCHEMA-ID", "$(rel) contains legacy host $(banned_host)"))
        parsed = try _materialize_json(JSON3.read(raw)) catch ex
            push!(violations, Violation(rel, 0, "SCHEMA-ID", "$(rel) is not valid JSON: $(sprint(showerror, ex))"))
            continue
        end
        if !(parsed isa Dict{String,Any})
            push!(violations, Violation(rel, 0, "SCHEMA-ID", "$(rel) root must be a JSON object"))
            continue
        end
        sid = string(get(parsed, "\$id", ""))
        startswith(sid, expected_prefix) ||
            push!(violations, Violation(rel, 0, "SCHEMA-ID", "$(rel) \$id '$(sid)' must start with '$(expected_prefix)'"))
        if fname == "dag-v2.json"
            defs = get(parsed, "\$defs", Dict{String,Any}())
            ps = defs isa Dict ? get(defs, "PlotSpec", nothing) : nothing
            has_vl = ps isa Dict && any(b -> b isa Dict && get(b, "properties", nothing) isa Dict && haskey(b["properties"], "var_labels"), get(ps, "oneOf", Any[]))
            has_vl || push!(violations, Violation(rel, 0, "SCHEMA-ID", "schema/dag-v2.json PlotSpec must include 'var_labels' property"))
        end
    end
    return nothing
end

function _check_legal_version_parity!(violations::Vector{Violation})::Nothing
    proj_path = joinpath(ROOT, "Project.toml")
    isfile(proj_path) || return nothing
    m_ver = match(r"MacroEconometricModels\s*=\s*\"=?([0-9]+\.[0-9]+\.[0-9]+)\"", read(proj_path, String))
    m_ver === nothing && return nothing
    expected_mems = String(m_ver.captures[1])
    rx_mention = r"MacroEconometricModels(?:\.jl)?[^\n]{0,36}?=?v?([0-9]+\.[0-9]+\.[0-9]+)"
    for rel in ("DATA_LICENSES.md", "THIRD_PARTY_LICENSES.md", "SOURCE_OFFER.txt")
        fpath = joinpath(ROOT, rel)
        if !isfile(fpath)
            push!(violations, Violation(rel, 0, "DRIFT-CHECK", "required legal/license file '$(rel)' is missing"))
            continue
        end
        raw = read(fpath, String)
        occursin(expected_mems, raw) ||
            push!(violations, Violation(rel, 0, "DRIFT-CHECK", "$(rel) does not reference pinned MacroEconometricModels version $(expected_mems)"))
        for (ln, line) in enumerate(split(raw, '\n')), m in eachmatch(rx_mention, line)
            got = String(m.captures[1])
            got != expected_mems && push!(violations, Violation(rel, ln, "DRIFT-CHECK", "$(rel) references MacroEconometricModels $(got) != Project.toml pin $(expected_mems)"))
        end
    end
    return nothing
end

function _slice_bracket_block(raw::String, open_idx::Int)::String
    depth, in_str, in_cmt, esc, i, last_i = 0, false, false, false, open_idx, lastindex(raw)
    while i <= last_i
        c = raw[i]
        if in_cmt
            c == '\n' && (in_cmt = false)
        elseif in_str
            if esc; esc = false
            elseif c == '\\'; esc = true
            elseif c == '"'; in_str = false
            end
        else
            if c == '#'; in_cmt = true
            elseif c == '"'; in_str = true
            elseif c == '['; depth += 1
            elseif c == ']'; depth -= 1; depth == 0 && return raw[open_idx:i]
            end
        end
        i = nextind(raw, i)
    end
    return raw[open_idx:end]
end

function _extract_make_pages(make_raw::String)::Set{String}
    block = nothing
    m = match(r"\bpages\s*=\s*(\[|[A-Za-z_][A-Za-z0-9_]*)", make_raw)
    if m !== nothing
        tok = String(m.captures[1])
        if tok == "["
            p = findnext('[', make_raw, m.offset)
            p !== nothing && (block = _slice_bracket_block(make_raw, p))
        else
            md = match(Regex("(?:^|\\n)\\s*(?:const\\s+)?" * tok * "\\s*=\\s*\\["), make_raw)
            if md !== nothing
                p = findnext('[', make_raw, md.offset)
                p !== nothing && (block = _slice_bracket_block(make_raw, p))
            end
        end
    end
    return Set{String}(replace(String(pm.captures[1]), '\\' => '/') for pm in eachmatch(r"\"([^\"]+\.md)\"", block === nothing ? make_raw : block))
end

function _check_generated_reference_parity!(violations::Vector{Violation})::Nothing
    gen_path = joinpath(DOCS_DIR, "generate_reference.jl")
    if !isfile(gen_path)
        push!(violations, Violation("docs/generate_reference.jl", 0, "DRIFT-CHECK", "docs/generate_reference.jl is missing"))
        return nothing
    end
    try
        if isdefined(_FrdcGenRefCheck, :run_generate)
            ok = _FrdcGenRefCheck.run_generate(; check = true)
            ok === false && push!(violations, Violation("docs/generate_reference.jl", 0, "DRIFT-CHECK", "generated reference files or PILLAR_TABLE blocks are out of sync; run `julia --project=. docs/generate_reference.jl`"))
        else
            push!(violations, Violation("docs/generate_reference.jl", 0, "DRIFT-CHECK", "docs/generate_reference.jl must define run_generate(; check::Bool=false)"))
        end
    catch ex
        push!(violations, Violation("docs/generate_reference.jl", 0, "DRIFT-CHECK", "reference parity check failed: $(sprint(showerror, ex))"))
    end
    return nothing
end

function _collect_script_jl_files()::Vector{Tuple{String,String}}
    out = Tuple{String,String}[]
    for (dir_rel, dir_abs) in (("docs", DOCS_DIR), ("docs/eval", joinpath(DOCS_DIR, "eval")), ("tools", joinpath(ROOT, "tools")))
        isdir(dir_abs) || continue
        for f in sort!(readdir(dir_abs))
            endswith(f, ".jl") || continue
            fpath = joinpath(dir_abs, f)
            isfile(fpath) && push!(out, (dir_rel * "/" * f, fpath))
        end
    end
    return out
end

function _check_no_leaked_markers!(violations::Vector{Violation}, rel::String, raw::String)::Nothing
    for (label, needle) in _LEAKED_DOC_MARKERS
        occursin(needle, raw) && push!(violations, Violation(rel, 0, "LOWERED-LEAK", "leaked Documenter/meta syntax '$(label)' in lowered output $(rel)"))
    end
    return nothing
end

function _run_post_build_checks!(violations::Vector{Violation})::Vector{String}
    report_lines = String[]
    if !isdir(BUILD_DIR)
        push!(violations, Violation("docs/build", 0, "MISSING-BUILD", "docs/build/ directory does not exist (run docs/make.jl first)"))
        return report_lines
    end
    # 1. docs/build/llms.txt
    llms_path = joinpath(BUILD_DIR, "llms.txt")
    if !isfile(llms_path)
        push!(violations, Violation("docs/build/llms.txt", 0, "LLMS-TXT", "missing docs/build/llms.txt"))
    else
        raw = read(llms_path, String)
        nb, toks = ncodeunits(raw), _approx_tokens(raw)
        push!(report_lines, "  docs/build/llms.txt: $(nb) B (~$(toks) tok / cap $(LLMS_TXT_CAP))")
        toks > LLMS_TXT_CAP && push!(violations, Violation("docs/build/llms.txt", 0, "TOKEN-CAP", "llms.txt $(toks) tok > $(LLMS_TXT_CAP) tok"))
        llines = split(raw, '\n')
        first_ne = findfirst(l -> !isempty(strip(l)), llines)
        (first_ne === nothing || !startswith(llines[first_ne], "# ")) &&
            push!(violations, Violation("docs/build/llms.txt", 1, "LLMS-TXT", "llms.txt must start with an `# ` H1 title"))
        first_h2 = findfirst(l -> startswith(l, "## "), llines)
        any(i -> startswith(llines[i], "> "), 1:(first_h2 === nothing ? length(llines) : first_h2)) ||
            push!(violations, Violation("docs/build/llms.txt", 0, "LLMS-TXT", "llms.txt must include a `> ` summary blockquote before `## ` sections"))
        first_h2 === nothing && push!(violations, Violation("docs/build/llms.txt", 0, "LLMS-TXT", "llms.txt must include `## ` sections"))
        occursin(r"^##\s+Optional\s*$"m, raw) ||
            push!(violations, Violation("docs/build/llms.txt", 0, "LLMS-TXT", "llms.txt must include a `## Optional` section"))
        mapped_links = 0
        for (ln, line) in enumerate(llines), m in eachmatch(r"https://api\.friedman\.jp/Friedman-cli/(?:stable|dev)/([^\s\)\]#?]*)", line)
            mapped_links += 1
            rel_t = String(m.captures[1])
            target = (isempty(rel_t) || endswith(rel_t, "/")) ? joinpath(BUILD_DIR, rel_t, "index.html") : joinpath(BUILD_DIR, rel_t)
            isfile(target) || push!(violations, Violation("docs/build/llms.txt", ln, "LLMS-TXT", "llms.txt link target '$(rel_t)' missing in docs/build/"))
        end
        mapped_links == 0 && push!(violations, Violation("docs/build/llms.txt", 0, "LLMS-TXT", "llms.txt contains no https://api.friedman.jp/Friedman-cli/(stable|dev)/ links"))
    end
    # 2. docs/build/llms-full.txt
    full_path = joinpath(BUILD_DIR, "llms-full.txt")
    if !isfile(full_path)
        push!(violations, Violation("docs/build/llms-full.txt", 0, "LLMS-FULL", "missing docs/build/llms-full.txt"))
    else
        raw = read(full_path, String)
        nb, toks = ncodeunits(raw), _approx_tokens(raw)
        push!(report_lines, "  docs/build/llms-full.txt: $(nb) B (~$(toks) tok / cap $(LLMS_FULL_CAP))")
        nb == 0 && push!(violations, Violation("docs/build/llms-full.txt", 0, "LLMS-FULL", "llms-full.txt is empty"))
        toks > LLMS_FULL_CAP && push!(violations, Violation("docs/build/llms-full.txt", 0, "TOKEN-CAP", "llms-full.txt $(toks) tok > $(LLMS_FULL_CAP) tok"))
        _check_no_leaked_markers!(violations, "docs/build/llms-full.txt", raw)
    end
    # 3. Lowered raw markdown mirrors for every docs/src/**/*.md
    mirror_count = 0
    if isdir(SRCDOCS)
        src_mds = String[replace(relpath(joinpath(d, f), SRCDOCS), '\\' => '/') for (d, _, fs) in walkdir(SRCDOCS) for f in fs if endswith(f, ".md")]
        for rel in sort!(src_mds)
            mp, mrel = joinpath(BUILD_DIR, rel), "docs/build/" * rel
            if !isfile(mp)
                push!(violations, Violation(mrel, 0, "MD-MIRROR", "missing lowered markdown mirror for docs/src/$(rel)"))
                continue
            end
            mirror_count += 1
            mraw = read(mp, String)
            ok_fm, fm, _ = _parse_yaml_frontmatter(String[String(x) for x in split(mraw, '\n')])
            (!ok_fm || isempty(fm)) && push!(violations, Violation(mrel, 1, "MD-MIRROR", "lowered mirror missing valid YAML frontmatter (--- ... ---)"))
            _check_no_leaked_markers!(violations, mrel, mraw)
        end
    end
    # 4. ASSET-BUDGET: search_index.js, zero catppuccin-*.css, schema parity
    sidx = joinpath(BUILD_DIR, "search_index.js")
    if !isfile(sidx)
        push!(violations, Violation("docs/build/search_index.js", 0, "ASSET-BUDGET", "missing docs/build/search_index.js"))
    else
        sz = filesize(sidx)
        push!(report_lines, "  docs/build/search_index.js: $(sz) B (cap $(SEARCH_INDEX_MAX_BYTES) B)")
        sz > SEARCH_INDEX_MAX_BYTES && push!(violations, Violation("docs/build/search_index.js", 0, "ASSET-BUDGET", "search_index.js $(sz) B exceeds $(SEARCH_INDEX_MAX_BYTES) B (512 KiB)"))
    end
    themes_dir, cat_count = joinpath(BUILD_DIR, "assets", "themes"), 0
    if isdir(themes_dir)
        for f in sort!(readdir(themes_dir))
            if startswith(f, "catppuccin-") && endswith(f, ".css")
                cat_count += 1
                push!(violations, Violation("docs/build/assets/themes/" * f, 0, "ASSET-BUDGET", "unused theme $(f) must be stripped from docs/build/assets/themes/"))
            end
        end
    end
    for fname in ("envelope-v2.json", "dag-v2.json")
        src_s, bld_s = joinpath(ROOT, "schema", fname), joinpath(BUILD_DIR, "schema", fname)
        if !isfile(bld_s)
            push!(violations, Violation("docs/build/schema/" * fname, 0, "ASSET-BUDGET", "missing docs/build/schema/$(fname)"))
        elseif isfile(src_s) && read(bld_s) != read(src_s)
            push!(violations, Violation("docs/build/schema/" * fname, 0, "ASSET-BUDGET", "docs/build/schema/$(fname) differs from schema/$(fname)"))
        end
    end
    # 5. HTML-NO-LEAK: scan every built docs/build/**/*.html for leaked comments/markers and catppuccin links
    html_count = 0
    for (d, _, fs) in walkdir(BUILD_DIR), f in sort!(fs)
        endswith(f, ".html") || continue
        html_count += 1
        hp = joinpath(d, f)
        hrel = "docs/build/" * replace(relpath(hp, BUILD_DIR), '\\' => '/')
        hraw = read(hp, String)
        occursin("&lt;!\u2013", hraw) && push!(violations, Violation(hrel, 0, "HTML-NO-LEAK", "leaked escaped HTML comment '&lt;!–' in $(hrel)"))
        occursin("&lt;!--", hraw) && push!(violations, Violation(hrel, 0, "HTML-NO-LEAK", "leaked escaped HTML comment '&lt;!--' in $(hrel)"))
        occursin("frdc-meta", hraw) && push!(violations, Violation(hrel, 0, "HTML-NO-LEAK", "leaked 'frdc-meta' marker in $(hrel)"))
        hraw_nocode = replace(hraw, r"<code\b[^>]*>.*?</code>"is => "")
        occursin(r"<(?:p|td)\b[^>]*>(?:(?!</(?:p|td)>).)*(?:BEGIN|END)\s+GENERATED"is, hraw_nocode) &&
            push!(violations, Violation(hrel, 0, "HTML-NO-LEAK", "leaked BEGIN/END GENERATED marker inside <p>/<td> in $(hrel)"))
        occursin(r"<p\b[^>]*>(?:(?!</p>).)*(?:frdc-dag-smoke|frdc-dsl-smoke)"is, hraw_nocode) &&
            push!(violations, Violation(hrel, 0, "HTML-NO-LEAK", "leaked frdc-dag-smoke/frdc-dsl-smoke marker inside <p> in $(hrel)"))
        occursin(r"<link\b[^>]*catppuccin-"i, hraw) &&
            push!(violations, Violation(hrel, 0, "HTML-NO-LEAK", "dangling <link ... catppuccin-*> stylesheet tag in $(hrel)"))
    end
    total_build_bytes = sum(filesize(joinpath(d, f)) for (d, _, fs) in walkdir(BUILD_DIR) for f in fs; init = 0)
    push!(report_lines, "  docs/build/ total: $(total_build_bytes) B ($(html_count) .html, $(mirror_count) .md mirrors, $(cat_count) catppuccin themes)")
    return report_lines
end

function _run_pre_build()::Nothing
    violations = Violation[]
    all_ids, refs_used = Dict{String,Vector{String}}(), Tuple{String,Int,String}[]
    metrics = Tuple{String,Int,Int}[]
    valid_ops = Set{String}(s.id for s in Friedman.list_ops(; pillar_mask = Friedman.PILLAR_ALL_MASK))
    valid_examples = Set{String}(e.name for e in Friedman._EXAMPLE_CATALOG)
    valid_env_vars = _extract_env_vars_from_source()

    proj_path = joinpath(DOCS_DIR, "Project.toml")
    if !isfile(proj_path)
        push!(violations, Violation("docs/Project.toml", 0, "MISSING", "docs/Project.toml is missing"))
    else
        proj_raw = read(proj_path, String)
        occursin(r"^\s*\[sources\]"m, proj_raw) && push!(violations, Violation("docs/Project.toml", 0, "NO-SOURCES", "docs/Project.toml must not contain a [sources] block"))
        occursin(r"Documenter\s*=\s*\"1\"", proj_raw) || push!(violations, Violation("docs/Project.toml", 0, "COMPAT", "docs/Project.toml must specify Documenter = \"1\" under [compat]"))
    end

    for (rel, fpath) in _collect_script_jl_files()
        _check_docs_jl_file!(violations, rel, fpath)
    end
    make_path = joinpath(DOCS_DIR, "make.jl")
    make_pages = Set{String}()
    if !isfile(make_path)
        push!(violations, Violation("docs/make.jl", 0, "MISSING", "required file missing"))
    else
        make_raw = read(make_path, String)
        occursin(CANONICAL_DOCS_URL, make_raw) || push!(violations, Violation("docs/make.jl", 0, "CANONICAL-URL", "docs/make.jl must set canonical = \"$(CANONICAL_DOCS_URL)\""))
        occursin(r"warnonly\s*=\s*false", make_raw) || push!(violations, Violation("docs/make.jl", 0, "STRICT-BUILD", "docs/make.jl must set warnonly = false"))
        make_pages = _extract_make_pages(make_raw)
    end

    actual_src_mds = isdir(SRCDOCS) ?
        Set{String}(replace(relpath(joinpath(d, f), SRCDOCS), '\\' => '/') for (d, _, fs) in walkdir(SRCDOCS) for f in fs if endswith(f, ".md")) :
        (push!(violations, Violation("docs/src", 0, "MISSING", "docs/src/ directory is missing")); Set{String}())

    core_tok_sum, total_src_tok_sum = 0, 0
    for rel in sort!(collect(actual_src_mds))
        srel, full = "docs/src/" * rel, joinpath(SRCDOCS, rel)
        (rel in make_pages) || push!(violations, Violation(srel, 0, "UNREFERENCED", "$(srel) is not referenced in docs/make.jl pages"))
        _check_banned_strings!(violations, srel, full)
        _check_relative_links!(violations, srel, full; confine_to = SRCDOCS)
        _collect_documenter_anchors!(violations, srel, full, all_ids, refs_used)
        _check_mems_links!(violations, srel, full)
        _check_table_align_and_raw_html!(violations, srel, full)
        _check_stale_idents!(violations, srel, full, valid_ops, valid_examples, valid_env_vars)
        nb, toks = _check_token_cap!(violations, srel, full, get(TOKEN_CAPS_SRC, rel, 5500))
        push!(metrics, (srel, nb, toks))
        total_src_tok_sum += toks
        (rel in CORE_SRC_PAGES) && (core_tok_sum += toks)
    end
    core_tok_sum > CORE_SUM_CAP && push!(violations, Violation("docs/src", 0, "TOKEN-CAP", "Core 9 docs/src pages sum $(core_tok_sum) tok exceeds $(CORE_SUM_CAP) tok"))
    total_src_tok_sum > TOTAL_SRC_SUM_CAP && push!(violations, Violation("docs/src", 0, "TOKEN-CAP", "Total docs/src pages sum $(total_src_tok_sum) tok exceeds $(TOTAL_SRC_SUM_CAP) tok"))
    for pg in sort!(collect(make_pages))
        (pg in actual_src_mds) || push!(violations, Violation("docs/make.jl", 0, "MISSING-PAGE", "docs/make.jl references missing page docs/src/$(pg)"))
    end
    for (id, locs) in sort!(collect(pairs(all_ids)); by = first)
        length(locs) == 1 || push!(violations, Violation(first(locs), 0, "DUP-ID", "duplicate @id '$(id)' also at: " * join(locs[2:end], ", ")))
    end
    for (rel, ln, target) in refs_used
        haskey(all_ids, target) || push!(violations, Violation(rel, ln, "BROKEN-REF", "unresolved `@ref $(target)`"))
    end
    for top_rel in ("README.md", "AGENTS.md", "CHANGELOG.md", "docs/clirule.md")
        full = joinpath(ROOT, top_rel)
        if !isfile(full)
            push!(violations, Violation(top_rel, 0, "MISSING", "$(top_rel) is missing"))
            continue
        end
        _check_banned_strings!(violations, top_rel, full)
        _check_mems_links!(violations, top_rel, full)
        top_rel != "CHANGELOG.md" && _check_relative_links!(violations, top_rel, full)
        top_rel in ("README.md", "AGENTS.md") && _check_stale_idents!(violations, top_rel, full, valid_ops, valid_examples, valid_env_vars)
        if haskey(TOKEN_CAPS_TOP, top_rel)
            nb, toks = _check_token_cap!(violations, top_rel, full, TOKEN_CAPS_TOP[top_rel])
            push!(metrics, (top_rel, nb, toks))
        end
    end
    _check_page_meta!(violations, actual_src_mds)
    _check_readme_hygiene!(violations)
    _check_skill_spec!(violations, valid_ops, valid_examples, valid_env_vars, metrics)
    _check_schemas!(violations)
    _check_legal_version_parity!(violations)
    _check_generated_reference_parity!(violations)

    if !isempty(violations)
        println(stderr, "lint_docs: $(length(violations)) violation(s):")
        for v in violations
            println(stderr, "  $(v.file):$(v.line) [$(v.rule)] $(v.msg)")
        end
        exit(1)
    end
    println("lint_docs: OK ($(length(actual_src_mds)) docs/src pages, core=$(core_tok_sum)/$(CORE_SUM_CAP) tok, total=$(total_src_tok_sum)/$(TOTAL_SRC_SUM_CAP) tok, $(length(all_ids)) @id, $(length(refs_used)) @ref, $(length(valid_ops)) live ops, $(length(valid_env_vars)) FRDC_* env vars)")
    for (f, nb, tok) in metrics
        println("  $(f): $(nb) B (~$(tok) tok)")
    end
    return nothing
end

function main()
    for a in ARGS
        if a != "--check-build"
            println(stderr, "lint_docs: unknown argument '$(a)'. Usage: julia --project=. docs/lint_docs.jl [--check-build]")
            exit(2)
        end
    end
    if _CHECK_BUILD_MODE
        violations = Violation[]
        report_lines = _run_post_build_checks!(violations)
        if !isempty(violations)
            println(stderr, "lint_docs --check-build: $(length(violations)) violation(s):")
            for v in violations; println(stderr, "  $(v.file):$(v.line) [$(v.rule)] $(v.msg)"); end
            exit(1)
        end
        println("lint_docs --check-build: OK")
        for line in report_lines; println(line); end
    else
        _run_pre_build()
    end
    return nothing
end

if abspath(PROGRAM_FILE) == @__FILE__
    main()
end
