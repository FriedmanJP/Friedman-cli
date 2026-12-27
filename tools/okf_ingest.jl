# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Optional Tier-3 OKF v0.3 concept card harvester consumed by tools/gen_search_db.jl.
# Ingests `type: Feature` markdown cards while skipping repo/bundle scaffolding
# (`index.md`, `log.md`, `README.md`, `scripts/`, `site/`).

module OKFIngest

const _SKIP_FILES = Set{String}(["index.md", "log.md", "readme.md"])
const _SKIP_DIRS = Set{String}(["scripts", "site", ".git", ".github"])

function _unquote_yaml_scalar(raw::AbstractString)::String
    s = strip(String(raw))
    if length(s) >= 2 && ((startswith(s, '"') && endswith(s, '"')) || (startswith(s, '\'') && endswith(s, '\'')))
        inner = s[2:prevind(s, lastindex(s))]
        if startswith(s, '"')
            inner = replace(inner, "\\\"" => "\"", "\\\\" => "\\")
        else
            inner = replace(inner, "''" => "'")
        end
        return inner
    end
    return s
end

function _parse_inline_yaml_list(raw::AbstractString)::Vector{String}
    s = strip(String(raw))
    if startswith(s, "[") && endswith(s, "]")
        inner = strip(s[2:prevind(s, lastindex(s))])
        isempty(inner) && return String[]
        return String[_unquote_yaml_scalar(p) for p in split(inner, ",") if !isempty(strip(p))]
    end
    isempty(s) && return String[]
    return String[_unquote_yaml_scalar(s)]
end

function _parse_frontmatter(raw::AbstractString)
    text = replace(String(raw), "\r\n" => "\n")
    if !startswith(text, "---\n")
        return (Dict{String,Any}(), text)
    end
    rest = text[5:end]
    close_m = match(r"(?m)^---\s*$", rest)
    close_m === nothing && return (Dict{String,Any}(), text)
    fm_text = rest[1:prevind(rest, close_m.offset)]
    body_start = close_m.offset + ncodeunits(close_m.match)
    body = body_start <= ncodeunits(rest) ? lstrip(rest[nextind(rest, close_m.offset + ncodeunits(close_m.match) - 1):end]) : ""

    meta = Dict{String,Any}()
    current_list_key = nothing
    for raw_line in split(fm_text, '\n')
        line = String(raw_line)
        stripped = strip(line)
        (isempty(stripped) || startswith(stripped, '#')) && continue
        if current_list_key !== nothing && startswith(stripped, "- ")
            val = _unquote_yaml_scalar(stripped[3:end])
            push!(meta[current_list_key]::Vector{String}, val)
            continue
        end
        current_list_key = nothing
        kv = match(r"^([A-Za-z0-9_-]+):\s*(.*)$", line)
        kv === nothing && continue
        key = String(kv.captures[1])
        val_raw = strip(String(kv.captures[2]))
        if key == "tags"
            if isempty(val_raw)
                meta[key] = String[]
                current_list_key = key
            else
                meta[key] = _parse_inline_yaml_list(val_raw)
            end
        elseif key in ("type", "title", "description", "resource", "status")
            meta[key] = _unquote_yaml_scalar(val_raw)
        end
    end
    return (meta, String(body))
end

function _extract_primary_ops(body::AbstractString, valid_ops::Set{String})::Vector{String}
    seen = Set{String}()
    ops = String[]
    add_op!(cand) = begin
        c = strip(String(cand))
        if (c in valid_ops) && !(c in seen)
            push!(seen, c)
            push!(ops, c)
        end
    end

    # Prefer linked op IDs from `# Operations and options` table rows first.
    for m in eachmatch(r"(?m)^\|\s*\[([a-z][a-z0-9._-]+)\]\(", body)
        add_op!(m.captures[1])
    end
    # Fall back to backticked canonical op IDs anywhere in the card body.
    if isempty(ops)
        for m in eachmatch(r"`([a-z][a-z0-9-]*\.[a-z0-9._-]+)`", body)
            add_op!(m.captures[1])
        end
    end
    return ops
end

"""
    resolve_okf_dir(; cli_dir=nothing, env=ENV) -> Union{Nothing,String}

Resolve an optional OKF v0.3 bundle directory from `--okf-dir` or `FRDC_OKF_DIR`.
Returns `nothing` when unset or when the directory does not exist.
"""
function resolve_okf_dir(;
    cli_dir::Union{Nothing,AbstractString} = nothing,
    env::AbstractDict = ENV,
)::Union{Nothing,String}
    raw = if cli_dir !== nothing && !isempty(strip(String(cli_dir)))
        strip(String(cli_dir))
    else
        strip(String(get(env, "FRDC_OKF_DIR", "")))
    end
    isempty(raw) && return nothing
    abs = abspath(raw)
    return isdir(abs) ? abs : nothing
end

"""
    ingest_okf_bundle(okf_dir::AbstractString, valid_ops::Set{String}) -> Vector{NamedTuple}

Walk an OKF v0.3 bundle directory and return sorted `type: Feature` concept records
with fields `(okf_id, title, summary, domain, tags, primary_ops, body_md, source_url)`.
Skips `index.md`, `log.md`, `README.md`, `scripts/`, `site/`, and hidden directories.
"""
function ingest_okf_bundle(
    okf_dir::AbstractString,
    valid_ops::Set{String},
)
    root = abspath(String(okf_dir))
    isdir(root) || return NamedTuple[]

    records = NamedTuple{
        (:okf_id, :title, :summary, :domain, :tags, :primary_ops, :body_md, :source_url),
        Tuple{String,String,String,String,String,Vector{String},String,String},
    }[]

    for (dir, subdirs, files) in walkdir(root)
        filter!(d -> !(lowercase(d) in _SKIP_DIRS) && !startswith(d, "."), subdirs)
        sort!(subdirs)
        sort!(files)
        for fname in files
            low_f = lowercase(fname)
            endswith(low_f, ".md") || continue
            low_f in _SKIP_FILES && continue
            fpath = joinpath(dir, fname)
            rel = replace(relpath(fpath, root), '\\' => '/')
            raw = read(fpath, String)
            meta, body = _parse_frontmatter(raw)
            get(meta, "type", "") == "Feature" || continue
            get(meta, "status", "stable") == "deprecated" && continue

            okf_id = rel[1:(end - 3)]
            domain = occursin('/', okf_id) ? String(first(split(okf_id, '/'))) : "root"
            title = String(get(meta, "title", okf_id))
            summary = String(get(meta, "description", ""))
            source_url = String(get(meta, "resource", ""))
            tags_vec = get(meta, "tags", String[])
            tags_str = tags_vec isa AbstractVector ? join(String[string(t) for t in tags_vec], " ") : ""
            primary_ops = _extract_primary_ops(body, valid_ops)
            push!(records, (
                okf_id = okf_id,
                title = title,
                summary = summary,
                domain = domain,
                tags = tags_str,
                primary_ops = primary_ops,
                body_md = String(strip(body)),
                source_url = source_url,
            ))
        end
    end

    sort!(records; by = r -> r.okf_id)
    return records
end

end
