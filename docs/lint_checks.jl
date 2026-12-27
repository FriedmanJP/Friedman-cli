# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

function _materialize_json(x)
    if x isa AbstractDict
        return Dict{String,Any}(string(k) => _materialize_json(v) for (k, v) in pairs(x))
    elseif x isa AbstractVector
        return Any[_materialize_json(el) for el in x]
    end
    return x
end

@inline _approx_tokens(text::AbstractString)::Int = ceil(Int, ncodeunits(text) / 4)

function _strip_fences(lines::Vector{String})::Vector{Tuple{Int,String}}
    out = Tuple{Int,String}[]
    in_fence, fence_char, fence_len = false, '`', 0
    for (i, line) in enumerate(lines)
        s = lstrip(line)
        m = match(r"^(`{3,}|~{3,})", s)
        if m !== nothing
            tok = m.captures[1]
            ch, len = tok[1], length(tok)
            if !in_fence
                in_fence, fence_char, fence_len = true, ch, len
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

@inline _strip_inline_code(line::AbstractString)::String = replace(String(line), r"`[^`]*`" => "")

function _check_banned_strings!(violations::Vector{Violation}, rel::String, path::String)::Nothing
    for (ln, line) in enumerate(readlines(path))
        for (label, rx) in BANNED_LEGACY_RULES
            m = match(rx, line)
            m !== nothing && push!(violations, Violation(rel, ln, "BANNED-LEGACY", "forbidden legacy token ($(label)): $(repr(m.match))"))
        end
    end
    return nothing
end

function _check_relative_links!(
    violations::Vector{Violation}, rel::String, path::String;
    confine_to::Union{Nothing,String} = nothing,
)::Nothing
    base_dir = dirname(path)
    for (ln, raw_line) in _strip_fences(readlines(path))
        line = _strip_inline_code(raw_line)
        for m in eachmatch(r"(?<!!)\[[^\]]+\]\(([^)]+)\)", line)
            raw_target = strip(String(m.captures[1]))
            isempty(raw_target) && continue
            target = first(split(raw_target))
            (startswith(target, "http://") || startswith(target, "https://") ||
             startswith(target, "mailto:") || startswith(target, "#") || startswith(target, "@")) && continue
            clean = first(split(first(split(target, '#')), '?'))
            isempty(clean) && continue
            resolved = normpath(joinpath(base_dir, clean))
            if !ispath(resolved)
                push!(violations, Violation(rel, ln, "BROKEN-LINK", "broken relative markdown link '$(target)' -> $(resolved)"))
                continue
            end
            if confine_to !== nothing
                root_norm, res_norm = normpath(abspath(confine_to)), normpath(abspath(resolved))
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
    violations::Vector{Violation}, rel::String, path::String,
    all_ids::Dict{String,Vector{String}}, refs_used::Vector{Tuple{String,Int,String}},
)::Nothing
    seen_h1 = false
    for (ln, raw_line) in _strip_fences(readlines(path))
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
    lines = split(read(path, String), '\n')
    (!isempty(lines) && isempty(lines[end])) && pop!(lines)
    nlines = length(lines)
    nlines > MAX_DOCS_JL_LOC && push!(violations, Violation(rel, nlines, "LOC-CAP", "$(nlines) LOC exceeds $(MAX_DOCS_JL_LOC) LOC limit"))
    for (idx, expected) in enumerate(REQUIRED_HEADER_LINES)
        if idx > length(lines) || strip(lines[idx]) != expected
            push!(violations, Violation(rel, idx, "HEADER", "missing exact GPL-3.0-only header line $(idx): $(expected)"))
        end
    end
    return nothing
end

function _check_token_cap!(violations::Vector{Violation}, rel::String, path::String, cap::Int)::Tuple{Int,Int}
    raw = read(path, String)
    nb, toks = ncodeunits(raw), _approx_tokens(raw)
    toks > cap && push!(violations, Violation(rel, 0, "TOKEN-CAP", "$(toks) approx tokens ($(nb) B) exceeds ceiling $(cap) tok"))
    return (nb, toks)
end

const _ENV_EXTRACT_PATTERNS = (
    r"getenv\s*\(\s*\"(FRDC_[A-Z0-9_]+)\"",
    r"GetEnvironmentVariable[AW]?\s*\(\s*L?\"(FRDC_[A-Z0-9_]+)\"",
    r"get\s*\(\s*[^,]*(?i:env)[^,]*,\s*\"(FRDC_[A-Z0-9_]+)\"",
    r"ENV\s*\[\s*\"(FRDC_[A-Z0-9_]+)\"",
    r"haskey\s*\(\s*ENV\s*,\s*\"(FRDC_[A-Z0-9_]+)\"",
    r"\"(FRDC_[A-Z0-9_]+)=",
    r"L?\"(FRDC_[A-Z0-9_]+)\"\s*,",
    r"\$env:(FRDC_[A-Z0-9_]+)",
    r"\$\{(FRDC_[A-Z0-9_]+)",
    r"\$(FRDC_[A-Z0-9_]+)",
    r"setenv\s*\(\s*\"(FRDC_[A-Z0-9_]+)\"",
    r"_putenv_s\s*\(\s*\"(FRDC_[A-Z0-9_]+)\"",
    r"drv_set_env\s*\(\s*\"(FRDC_[A-Z0-9_]+)\"",
    r"frdc_hw_parse_env_[a-z0-9_]+\s*\(\s*\"(FRDC_[A-Z0-9_]+)\"",
)

function _extract_env_vars_from_source()::Set{String}
    vendored = Set{String}(["yyjson.c", "yyjson.h", "miniz_tinfl.h", "sqlite3.c", "sqlite3.h"])
    found = Set{String}()
    files = String[]
    for t in (joinpath(ROOT, "src"), joinpath(ROOT, "packaging"), joinpath(ROOT, "bin", "frdc"),
              joinpath(ROOT, "build_release.jl"), joinpath(ROOT, "tools", "okf_ingest.jl"))
        if isdir(t)
            for (dir, _, fs) in walkdir(t), f in fs
                f in vendored && continue
                push!(files, joinpath(dir, f))
            end
        elseif isfile(t)
            push!(files, t)
        end
    end
    for f in files
        raw = try read(f, String) catch; continue end
        for pat in _ENV_EXTRACT_PATTERNS, m in eachmatch(pat, raw)
            m.captures[1] !== nothing && push!(found, String(m.captures[1]))
        end
    end
    return found
end

const _OP_PREFIXES = Set{String}([
    "estimate", "identify", "select", "test", "filter", "data", "math", "io",
    "structural", "handle", "daemon", "cache", "job", "forecast", "nowcast",
    "report", "spectral", "regression",
])

const _FILE_EXTS = Set{String}([
    "jl", "c", "h", "py", "sh", "ps1", "md", "txt", "json", "toml", "yaml", "yml",
    "csv", "tsv", "jld2", "svg", "png", "pdf", "html", "tex", "css", "js", "bin",
    "tar", "gz", "zip", "msix", "log", "wal", "lock", "so", "dylib", "dll", "exe",
    "inv", "out", "err", "bak", "tmp", "dat", "xml", "cmd", "bat", "sock",
])

const _NON_OP_DOT_FIELDS = Set{String}([
    "data.varnames", "data.values", "data.nrows", "data.ncols", "data.names",
    "data.rows", "data.columns", "data.data", "data.frame",
    "handle.path", "handle.key", "handle.meta", "handle.sha256",
    "job.id", "job.state", "job.error", "job.op",
    "report.backend", "report.text", "report.latex", "report.html",
    "filter.trend", "filter.cycle", "test.stat", "test.pvalue",
    "cache.entries", "cache.bytes", "io.out", "io.err",
])

const _NON_DATASET_COLON_SYMS = Set{String}([
    "example", "name", "dataset", "id", "foo", "bar", "key", "step", "node",
    "path", "file", "workspace", "handle", "model", "result",
    "core", "control", "math", "data", "timeseries", "multivariate", "regression",
    "teststat", "structural", "io", "reporting", "plotting",
    "default", "dark", "auto", "log", "level", "fast", "standard", "heavy",
    "interactive", "json", "csv", "text", "latex", "html", "ndjson",
    "columnar", "rows", "summary", "full", "firms", "ok", "error",
    "single", "dag", "none", "constant", "trend", "bartlett", "cholesky",
    "fe", "re", "twfe", "local", "broker", "threads", "distributed",
])

const _GLOBAL_VAL_FLAGS_SET = Set{String}([
    "--format", "--table-layout", "--detail", "--select", "--horizons",
    "--shocks", "--vars", "--max-rows", "--precision", "--seed",
    "--save", "--save-plot", "--plot-theme", "--log-level", "--view",
    "--params", "--max-output-bytes", "--agent-id", "--wait-ms",
    "--budget-wall-ms", "--budget-ram-mb", "--socket", "--threads",
    "--workers", "--profile", "--memory-limit", "--pillars", "--mode",
])

const _NEG_CUE_RX = r"(\(not\b|\bnot\s+`|instead of|rather than|\bwrong\b|\bincorrect\b|\bguess|\bhallucinat|\breject|\bfails?\b|\binvalid\b|\bnonexistent\b|does not exist|no such|!=|≠|✗|❌|\bnever\b|\bdon't\b|\bdo not\b|\bphantom\b|\bmistake\b|unknown-op|unknown op|anti-pattern|\btrap\b|expect[- ]exit)"i
const _NEG_COL_HEADER_RX = r"(wrong|hallucinat|invalid|bad|anti-pattern|mistake|incorrect|never|don't|guess|pitfall|don’t|broken|trap|symptom|footgun)"i
const _OW_MACRO_TAG_RX = r"(#define|compile[- ]time|c99?\s+(?:macro|constant|compile)|not\s+an?\s+(?:runtime\s+)?env|macro\b|header\s+constant)"i
const _BARE_MEMS_404_RX = r"^https?://api\.friedman\.jp/MacroEconometricModels\.jl/(?:stable|dev)/(?:timeseries|multivariate|regression|teststat|structural|io|infrastructure)/?(?:#.*)?$"

@inline _is_neg_context(text::AbstractString)::Bool = occursin(_NEG_CUE_RX, text)

function _split_md_table_cells(line::AbstractString)::Vector{String}
    s = strip(String(line))
    occursin('|', s) || return String[]
    parts = split(s, '|')
    (startswith(s, '|') && !isempty(parts)) && (parts = parts[2:end])
    (endswith(s, '|') && !isempty(parts)) && (parts = parts[1:(end - 1)])
    return String[strip(String(p)) for p in parts]
end

function _is_table_delim_row(line::AbstractString)::Tuple{Bool,Vector{String}}
    cells = _split_md_table_cells(line)
    (!isempty(cells) && all(c -> occursin(r"^:?-{2,}:?$", c), cells)) ? (true, cells) : (false, String[])
end

function _extract_cli_op_from_cmd(cmd::AbstractString)::Union{Nothing,String}
    toks = split(strip(String(cmd)))
    length(toks) >= 2 || return nothing
    (toks[1] == "frdc" || toks[1] == "./bin/frdc" || endswith(toks[1], "/frdc")) || return nothing
    i = 2
    while i <= length(toks)
        t = String(toks[i])
        if startswith(t, "--")
            i += (!occursin('=', t) && (t in _GLOBAL_VAL_FLAGS_SET)) ? 2 : 1
        else
            return occursin(r"^[a-z][a-z0-9-]*(?:\.[a-z][a-z0-9-]*){1,2}$", t) ? t : nothing
        end
    end
    return nothing
end

function _validate_op_candidate!(
    violations::Vector{Violation}, rel::String, ln::Int, op::AbstractString,
    valid_ops::Set{String}, ctx_text::AbstractString, in_neg_col::Bool,
)::Nothing
    op_s = String(op)
    (op_s in valid_ops || !(first(split(op_s, '.')) in _OP_PREFIXES) || (last(split(op_s, '.')) in _FILE_EXTS) ||
     (op_s in _NON_OP_DOT_FIELDS) || any(v -> startswith(v, op_s * "."), valid_ops) ||
     in_neg_col || _is_neg_context(ctx_text)) && return nothing
    push!(violations, Violation(rel, ln, "STALE-IDENT", "unknown operation ID '$(op_s)' (not in live Friedman registry)"))
    return nothing
end

function _check_stale_idents!(
    violations::Vector{Violation}, rel::String, path::String,
    valid_ops::Set{String}, valid_examples::Set{String}, valid_env_vars::Set{String},
)::Nothing
    in_fence, fence_char, fence_len, fence_lang = false, '`', 0, ""
    prev_header_cells, neg_cols, in_table = String[], Set{Int}(), false
    for (ln, line) in enumerate(readlines(path))
        s = lstrip(line)
        m_f = match(r"^(`{3,}|~{3,})(.*)$", s)
        if m_f !== nothing
            tok, rest = m_f.captures[1], strip(String(m_f.captures[2]))
            ch, len = tok[1], length(tok)
            if !in_fence
                in_fence, fence_char, fence_len = true, ch, len
                fence_lang = lowercase(isempty(rest) ? "" : first(split(rest)))
                in_table = false
                empty!(neg_cols)
                continue
            elseif ch == fence_char && len >= fence_len && isempty(rest)
                in_fence, fence_lang = false, ""
                continue
            end
        end
        line_cells = String[]
        if !in_fence
            is_delim, _ = _is_table_delim_row(line)
            if is_delim
                in_table = true
                empty!(neg_cols)
                for (ci, hc) in enumerate(prev_header_cells)
                    occursin(_NEG_COL_HEADER_RX, hc) && push!(neg_cols, ci)
                end
                continue
            elseif occursin('|', line)
                line_cells = _split_md_table_cells(line)
                in_table || (prev_header_cells = line_cells)
            else
                in_table = false
                empty!(neg_cols)
                empty!(prev_header_cells)
            end
        end
        if !in_fence
            segments = (in_table && !isempty(line_cells)) ?
                Tuple{Int,String}[(ci, c) for (ci, c) in enumerate(line_cells)] :
                Tuple{Int,String}[(0, line)]
            for (ci, seg) in segments
                in_neg = ci in neg_cols
                for mb in eachmatch(r"`([^`]+)`", seg)
                    span = String(strip(String(mb.captures[1])))
                    isempty(span) && continue
                    if occursin(r"^[a-z][a-z0-9-]*(?:\.[a-z][a-z0-9-]*){1,2}$", span)
                        _validate_op_candidate!(violations, rel, ln, span, valid_ops, seg, in_neg)
                    else
                        cli_op = _extract_cli_op_from_cmd(span)
                        cli_op !== nothing && _validate_op_candidate!(violations, rel, ln, cli_op, valid_ops, seg, in_neg)
                    end
                end
            end
        elseif fence_lang in ("bash", "sh", "zsh", "shell", "console", "")
            cli_op = _extract_cli_op_from_cmd(line)
            cli_op !== nothing && _validate_op_candidate!(violations, rel, ln, cli_op, valid_ops, line, false)
        end
        if !_is_neg_context(line)
            for md in eachmatch(r"(?:--(?:data|handle|dataset|source|actual|forecasts|instruments|realized|forecast)(?:\s+|=)|\"(?:data|handle|dataset)\"\s*:\s*)['\"]?:([a-z][a-z0-9_-]+)\b", line)
                ex_name = String(md.captures[1])
                (ex_name in _NON_DATASET_COLON_SYMS || ex_name in valid_examples) && continue
                push!(violations, Violation(rel, ln, "STALE-IDENT", "unknown :example dataset ':$(ex_name)' (not in Friedman._EXAMPLE_CATALOG)"))
            end
            if !in_fence && occursin(r"\b(example|dataset|bundled|load_example|data\.example)\b"i, line)
                for mb in eachmatch(r"`:([a-z][a-z0-9_-]+)`", line)
                    ex_name = String(mb.captures[1])
                    (ex_name in _NON_DATASET_COLON_SYMS || ex_name in valid_examples) && continue
                    push!(violations, Violation(rel, ln, "STALE-IDENT", "unknown :example dataset ':$(ex_name)' (not in Friedman._EXAMPLE_CATALOG)"))
                end
            end
        end
        for me in eachmatch(r"\b(FRDC_[A-Z0-9_]+)\b", line)
            ev = String(me.captures[1])
            ev in valid_env_vars && continue
            if ev == "FRDC_OW_MAX_WORKERS"
                if !occursin(_OW_MACRO_TAG_RX, line) && !_is_neg_context(line)
                    push!(violations, Violation(rel, ln, "STALE-IDENT", "FRDC_OW_MAX_WORKERS is a C #define compile-time macro (16), not a runtime env var (use FRDC_WORKERS or tag explicitly)"))
                end
            elseif !_is_neg_context(line)
                push!(violations, Violation(rel, ln, "STALE-IDENT", "unknown FRDC_* identifier '$(ev)' (not a real env var in src/packaging/installers)"))
            end
        end
    end
    return nothing
end

function _parse_yaml_frontmatter(lines::Vector{String})::Tuple{Bool,Dict{String,String},Int}
    (length(lines) >= 3 && strip(lines[1]) == "---") || return (false, Dict{String,String}(), 0)
    end_idx = something(findfirst(i -> strip(lines[i]) == "---", 2:min(length(lines), 80)), 0)
    end_idx == 0 && return (false, Dict{String,String}(), 0)
    end_idx += 1
    kv, cur_key, buf = Dict{String,String}(), "", String[]
    for i in 2:(end_idx - 1)
        raw = lines[i]
        m = match(r"^([A-Za-z0-9_-]+)\s*:\s*(.*)$", raw)
        if m !== nothing && !startswith(raw, ' ') && !startswith(raw, '\t')
            if !isempty(cur_key) && !isempty(buf)
                kv[cur_key] = strip(join(buf, " "))
                empty!(buf)
            end
            k, v = String(m.captures[1]), strip(String(m.captures[2]))
            if v in (">", "|", ">-", "|-")
                cur_key = k
            else
                if length(v) >= 2 && ((v[1] == '"' && v[end] == '"') || (v[1] == '\'' && v[end] == '\''))
                    v = v[2:(end - 1)]
                end
                kv[k], cur_key = v, k
            end
        elseif !isempty(cur_key) && (startswith(raw, ' ') || startswith(raw, '\t'))
            (haskey(kv, cur_key) && !isempty(kv[cur_key]) && isempty(buf)) && push!(buf, kv[cur_key])
            push!(buf, strip(raw))
        end
    end
    (!isempty(cur_key) && !isempty(buf)) && (kv[cur_key] = strip(join(buf, " ")))
    return (true, kv, end_idx)
end

function _check_mems_links!(violations::Vector{Violation}, rel::String, path::String)::Nothing
    for (ln, line) in enumerate(readlines(path))
        for m in eachmatch(r"https?://api\.friedman\.jp/MacroEconometricModels\.jl/[^\s\)\]\">'`]+", line)
            url = rstrip(String(m.match), ['.', ',', ';', ':'])
            occursin(_BARE_MEMS_404_RX, url) &&
                push!(violations, Violation(rel, ln, "MEMS-LINK", "bare category 404 MacroEconometricModels URL '$(url)' (use /api/<pillar>/ or leaf slug)"))
        end
    end
    return nothing
end

function _normalize_page_meta_map(raw_parsed)::Union{Nothing,Dict{String,Dict{String,Any}}}
    raw_parsed isa Dict{String,Any} || return nothing
    src = (haskey(raw_parsed, "pages") && (raw_parsed["pages"] isa Dict || raw_parsed["pages"] isa AbstractVector)) ?
        raw_parsed["pages"] : raw_parsed
    out = Dict{String,Dict{String,Any}}()
    if src isa Dict
        for (k, v) in pairs(src)
            endswith(String(k), ".md") || continue
            v isa Dict || return nothing
            out[replace(String(k), '\\' => '/')] = Dict{String,Any}(string(ik) => iv for (ik, iv) in pairs(v))
        end
    elseif src isa AbstractVector
        for item in src
            item isa Dict || return nothing
            rel = get(item, "rel", get(item, "path", get(item, "file", nothing)))
            rel isa AbstractString || return nothing
            out[replace(String(rel), '\\' => '/')] = Dict{String,Any}(string(ik) => iv for (ik, iv) in pairs(item))
        end
    else
        return nothing
    end
    return out
end

function _check_page_meta!(violations::Vector{Violation}, actual_src_mds::Set{String})::Nothing
    meta_path = joinpath(DOCS_DIR, "page_meta.json")
    if !isfile(meta_path)
        push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "missing required docs/page_meta.json"))
        return nothing
    end
    raw_parsed = try _materialize_json(JSON3.read(read(meta_path, String))) catch ex
        push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "invalid JSON: $(sprint(showerror, ex))"))
        return nothing
    end
    pmap = _normalize_page_meta_map(raw_parsed)
    if pmap === nothing
        push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "expected JSON object mapping docs/src .md paths to metadata objects"))
        return nothing
    end
    for rel in sort!(collect(actual_src_mds))
        haskey(pmap, rel) || push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "missing metadata entry for docs/src/$(rel)"))
    end
    seen_ids = Dict{String,String}()
    for rel in sort!(collect(keys(pmap)))
        (rel in actual_src_mds) || push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "orphan metadata entry '$(rel)' has no docs/src/$(rel)"))
        meta = pmap[rel]
        pid = get(meta, "page_id", nothing)
        if !(pid isa AbstractString) || isempty(strip(String(pid)))
            push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "$(rel): missing non-empty string 'page_id'"))
        elseif haskey(seen_ids, String(pid))
            push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "$(rel): duplicate page_id '$(pid)' (also in $(seen_ids[String(pid)]))"))
        else
            seen_ids[String(pid)] = rel
        end
        tier = get(meta, "tier", nothing)
        (tier isa AbstractString && String(tier) in ("core", "optional")) ||
            push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "$(rel): 'tier' must be 'core' or 'optional' (got $(repr(tier)))"))
        pillars = get(meta, "pillars", nothing)
        (pillars isa AbstractVector && !isempty(pillars) && all(x -> x isa AbstractString, pillars)) ||
            push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "$(rel): 'pillars' must be a non-empty array of strings"))
        live_cmd = get(meta, "live_cmd", nothing)
        (live_cmd isa AbstractString && !isempty(strip(String(live_cmd)))) ||
            push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "$(rel): missing non-empty string 'live_cmd'"))
        mems_ref = get(meta, "mems_ref", nothing)
        if !(mems_ref isa AbstractString) || !startswith(String(mems_ref), "https://api.friedman.jp/MacroEconometricModels.jl/")
            push!(violations, Violation("docs/page_meta.json", 0, "PAGE-META", "$(rel): 'mems_ref' must be a MacroEconometricModels.jl docs URL"))
        elseif occursin(_BARE_MEMS_404_RX, String(mems_ref))
            push!(violations, Violation("docs/page_meta.json", 0, "MEMS-LINK", "$(rel): bare category 404 mems_ref '$(mems_ref)'"))
        end
    end
    return nothing
end

function _check_table_align_and_raw_html!(violations::Vector{Violation}, rel::String, path::String)::Nothing
    lines = readlines(path)
    in_fence, fence_char, fence_len, in_raw_html = false, '`', 0, false
    for (ln, line) in enumerate(lines)
        s = lstrip(line)
        m_f = match(r"^(`{3,}|~{3,})(.*)$", s)
        if m_f !== nothing
            tok, rest = m_f.captures[1], strip(String(m_f.captures[2]))
            ch, len = tok[1], length(tok)
            if !in_fence
                in_fence, fence_char, fence_len = true, ch, len
                in_raw_html = (lowercase(rest) == "@raw html")
                continue
            elseif ch == fence_char && len >= fence_len && isempty(rest)
                in_fence, in_raw_html = false, false
                continue
            end
        end
        if !in_fence
            occursin("<!--", line) &&
                push!(violations, Violation(rel, ln, "NO-RAW-HTML-COMMENT", "raw HTML comment '<!--' renders literally in Documenter.jl; wrap in ```@raw html ... ``` or move metadata to docs/page_meta.json"))
            is_delim, cells = _is_table_delim_row(line)
            if is_delim
                for cell in cells
                    if !startswith(cell, ':') || endswith(cell, ':')
                        push!(violations, Violation(rel, ln, "TABLE-ALIGN", "markdown table delimiter '$(cell)' must use left-aligned ':---'"))
                        break
                    end
                end
            end
        elseif !in_raw_html && occursin("<!-- frdc-meta:", line)
            push!(violations, Violation(rel, ln, "NO-RAW-HTML-COMMENT", "frdc-meta comment must live in docs/page_meta.json, not inside $(rel)"))
        end
    end
    return nothing
end

function _check_skill_spec!(
    violations::Vector{Violation}, valid_ops::Set{String}, valid_examples::Set{String},
    valid_env_vars::Set{String}, metrics::Vector{Tuple{String,Int,Int}},
)::Nothing
    gi_path = joinpath(ROOT, ".gitignore")
    if isfile(gi_path)
        for (ln, line) in enumerate(readlines(gi_path))
            pat = strip(line)
            (isempty(pat) || startswith(pat, '#') || startswith(pat, '!')) && continue
            if pat in ("skills", "skills/", "/skills", "/skills/", "skills/*", "/skills/*", "skills/**", "/skills/**", "**/skills", "**/skills/")
                push!(violations, Violation(".gitignore", ln, "SKILL-SPEC", ".gitignore must not ignore tracked 'skills/' directory (matched '$(pat)')"))
            end
        end
    end
    skill_path = joinpath(ROOT, "skills", "friedman-cli", "SKILL.md")
    if !isfile(skill_path)
        push!(violations, Violation("skills/friedman-cli/SKILL.md", 0, "SKILL-SPEC", "missing required Agent Skill file skills/friedman-cli/SKILL.md"))
        return nothing
    end
    ok_fm, fm, _ = _parse_yaml_frontmatter(readlines(skill_path))
    if !ok_fm
        push!(violations, Violation("skills/friedman-cli/SKILL.md", 1, "SKILL-SPEC", "missing valid YAML frontmatter delimited by ---"))
    else
        get(fm, "name", "") == "friedman-cli" ||
            push!(violations, Violation("skills/friedman-cli/SKILL.md", 1, "SKILL-SPEC", "YAML frontmatter 'name' must be 'friedman-cli'"))
        desc = strip(get(fm, "description", ""))
        (isempty(desc) || length(desc) > 1024) &&
            push!(violations, Violation("skills/friedman-cli/SKILL.md", 1, "SKILL-SPEC", "YAML frontmatter 'description' must be non-empty and <= 1024 chars (got $(length(desc)))"))
        get(fm, "license", "") == "GPL-3.0-only" ||
            push!(violations, Violation("skills/friedman-cli/SKILL.md", 1, "SKILL-SPEC", "YAML frontmatter 'license' must be 'GPL-3.0-only'"))
    end
    nb, tok = _check_token_cap!(violations, "skills/friedman-cli/SKILL.md", skill_path, TOKEN_CAPS_TOP["skills/friedman-cli/SKILL.md"])
    push!(metrics, ("skills/friedman-cli/SKILL.md", nb, tok))
    _check_banned_strings!(violations, "skills/friedman-cli/SKILL.md", skill_path)
    _check_relative_links!(violations, "skills/friedman-cli/SKILL.md", skill_path)
    _check_mems_links!(violations, "skills/friedman-cli/SKILL.md", skill_path)
    _check_stale_idents!(violations, "skills/friedman-cli/SKILL.md", skill_path, valid_ops, valid_examples, valid_env_vars)
    refs_dir = joinpath(ROOT, "skills", "friedman-cli", "references")
    if isdir(refs_dir)
        for f in sort!(readdir(refs_dir))
            endswith(f, ".md") || continue
            rel, fpath = "skills/friedman-cli/references/" * f, joinpath(refs_dir, f)
            rnb, rtok = _check_token_cap!(violations, rel, fpath, SKILL_REF_CAP)
            push!(metrics, (rel, rnb, rtok))
            _check_banned_strings!(violations, rel, fpath)
            _check_relative_links!(violations, rel, fpath)
            _check_mems_links!(violations, rel, fpath)
            _check_stale_idents!(violations, rel, fpath, valid_ops, valid_examples, valid_env_vars)
        end
    end
    return nothing
end
