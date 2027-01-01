# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const MCP_BOOTSTRAP_INSTRUCTIONS::String = """
Friedman-cli (frdc) over MacroEconometricModels.jl.
DISCOVERY: frdc_discover (frdc schema) -> search -> op schema; frdc://docs/{quickref,footguns,recipes,skill}, frdc://schema/{op_id}.
HANDLES: JLD2 v2: m.jld2 (no #key), ws.jld2#key (needs #key), \$step_id (DAG). Built-ins need ':' in --data/--handle (:denmark, :mpdta, :wiot); bare ONLY on data.example --dataset. Confine paths to FRDC_DATA_ROOT.
TOP FOOTGUNS:
1. Shadowing/IRF: colliding globals BEFORE <op> or --out-format/--slice-*/--caller-agent-id; VAR irf --horizons H is 0..H-1. Regs need --depvar; CIs: reg/VAR/LP 95%, did/rdd 90%, macro/MSModel 68%.
2. array_string rejects ints: ["1"], never [1].
3. Silent sweep exit 0: check tables[0].columns.status (0-based) & warnings[].
4. Bayesian: run --scout first (--economy prob.jld2); keep --parallel auto on <32 GiB.
5. MCP 64 KiB spill: narrow select/max_rows/slice_*, max_output_bytes=0, or handle.show spill .jld2.
6. Never --save CompiledEconomy/PlotOutput; pair --view+--select (presets: --view parameters).
SELF-HEAL: Non-finite floats = null+nonfinite. On fixable_by_args, apply /params/... RFC 6902 suggested_patch (move/add/replace/remove) or read frdc://schema/{op_id} (max 2x). retryable = transient env/* only."""

const DOC_RESOURCE_SPECS = (
    ("frdc://docs/quickref", "Agent Quick Reference", "CLI grammar, global flags, JLD2 handles, golden recipes, exit codes, and Top-16 footguns.", "docs/src/quickref.md"),
    ("frdc://docs/footguns", "Footguns and Error Recovery", "Top-16 LLM agent footguns and RFC 6902 self-heal recovery matrix.", "docs/src/footguns-and-recovery.md"),
    ("frdc://docs/recipes", "Canonical Agent Recipes", "Verified copy-paste CLI, DAG, sweep, async job, and MCP recipes across all 11 pillars.", "docs/src/recipes.md"),
    ("frdc://docs/skill", "Friedman-cli Agent Skill", "Portable agentskills.io SKILL.md operational playbook for driving frdc.", "skills/friedman-cli/SKILL.md"),
)

const SKILL_BUNDLE_FILES = (
    "SKILL.md", "references/recipes.md", "references/structural-dsl.md",
    "references/error-recovery.md", "references/overwatch-env.md",
)

const _SKILL_FILE_ALIASES = Dict{String,String}(
    "skill.md" => "SKILL.md", "skill" => "SKILL.md",
    "recipes" => "references/recipes.md", "recipes.md" => "references/recipes.md",
    "references/recipes.md" => "references/recipes.md",
    "structural-dsl" => "references/structural-dsl.md", "structural-dsl.md" => "references/structural-dsl.md",
    "references/structural-dsl.md" => "references/structural-dsl.md",
    "error-recovery" => "references/error-recovery.md", "error-recovery.md" => "references/error-recovery.md",
    "references/error-recovery.md" => "references/error-recovery.md",
    "overwatch-env" => "references/overwatch-env.md", "overwatch-env.md" => "references/overwatch-env.md",
    "references/overwatch-env.md" => "references/overwatch-env.md",
)

const _SKILL_FILE_CHOICES_STR = "SKILL.md, skill, recipes, structural-dsl, error-recovery, overwatch-env"
const _PACK_MAGIC_BYTES = UInt8[0x46, 0x52, 0x44, 0x43, 0x41, 0x43, 0x48, 0x45]
const _PACK_HEADER_BYTES = 48
const _PACK_VERSION_3 = UInt32(3)
const _PACK_FLAG_ZLIB = UInt32(1)
const _PACK_MAX_RAW_BYTES = 64 * 1024 * 1024
const _EMBED_ZLIB_UUID = Base.UUID("83775a58-1f1d-513f-b197-d71354ab007a")
const _EmbeddedPackData = NamedTuple{(:docs, :skills),Tuple{Dict{String,String},Dict{String,String}}}

@inline _rd_u32_le(b::Vector{UInt8}, o::Int)::UInt32 =
    @inbounds UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)

function _embed_resolve_libz()::Tuple{Union{Nothing,Ptr{Cvoid}},Bool}
    try
        zmod = Base.require(Base.PkgId(_EMBED_ZLIB_UUID, "Zlib_jll"))
        if isdefined(zmod, :libz_handle)
            h = getfield(zmod, :libz_handle)
            (h isa Ptr{Cvoid} && h != C_NULL) && return (h, false)
        end
        if isdefined(zmod, :libz)
            lib = String(getfield(zmod, :libz))
            if !isempty(lib)
                h = Base.Libc.Libdl.dlopen(lib; throw_error = false)
                h !== nothing && return (h, true)
            end
        end
    catch
    end
    for cand in ("@rpath/libz.1.dylib", "libz.so.1", "libz.dll", "libz", "libz.dylib", "zlib1")
        h = Base.Libc.Libdl.dlopen(cand; throw_error = false)
        h !== nothing && return (h, true)
    end
    return (nothing, false)
end

function _embed_zlib_uncompress(src::Vector{UInt8}, raw_len::Int)::Union{Nothing,Vector{UInt8}}
    raw_len >= 0 || return nothing
    raw_len == 0 && return UInt8[]
    h, should_close = _embed_resolve_libz()
    h === nothing && return nothing
    try
        fn = Base.Libc.Libdl.dlsym(h, :uncompress; throw_error = false)
        fn === nothing && return nothing
        dst, destlen = Vector{UInt8}(undef, raw_len), Ref{Culong}(Culong(raw_len))
        rc = ccall(fn, Cint, (Ptr{UInt8}, Ref{Culong}, Ptr{UInt8}, Culong), dst, destlen, src, Culong(length(src)))
        rc == Cint(0) || return nothing
        resize!(dst, Int(destlen[]))
        return dst
    finally
        should_close && Base.Libc.Libdl.dlclose(h)
    end
end

_json_field(obj::AbstractDict, sym::Symbol, str::String) =
    haskey(obj, sym) ? obj[sym] : (haskey(obj, str) ? obj[str] : nothing)

function _read_embedded_from_pack(pack_path::AbstractString)::Union{Nothing,_EmbeddedPackData}
    isfile(pack_path) || return nothing
    raw = try read(String(pack_path)) catch; return nothing end
    (length(raw) >= _PACK_HEADER_BYTES && raw[1:8] == _PACK_MAGIC_BYTES) || return nothing
    ver, flags = _rd_u32_le(raw, 9), _rd_u32_le(raw, 13)
    raw_len, comp_len = Int(_rd_u32_le(raw, 21)), Int(_rd_u32_le(raw, 25))
    (ver == _PACK_VERSION_3 && comp_len > 0 && 0 < raw_len <= _PACK_MAX_RAW_BYTES) || return nothing
    length(raw) >= _PACK_HEADER_BYTES + comp_len || return nothing

    payload = raw[(_PACK_HEADER_BYTES + 1):(_PACK_HEADER_BYTES + comp_len)]
    json_bytes = (flags & _PACK_FLAG_ZLIB) != UInt32(0) ? _embed_zlib_uncompress(payload, raw_len) : payload
    json_bytes === nothing && return nothing
    parsed = try JSON3.read(String(json_bytes)) catch; return nothing end
    parsed isa AbstractDict || return nothing

    docs, skills = Dict{String,String}(), Dict{String,String}()
    raw_res = _json_field(parsed, :mcp_resources, "mcp_resources")
    if raw_res isa AbstractVector
        for entry in raw_res
            entry isa AbstractDict || continue
            u, t = _json_field(entry, :uri, "uri"), _json_field(entry, :text, "text")
            (u isa AbstractString && t isa AbstractString) && (docs[String(u)] = String(t))
        end
    end
    raw_sb = _json_field(parsed, :skill_bundle, "skill_bundle")
    if raw_sb isa AbstractDict
        for (k, v) in pairs(raw_sb)
            v isa AbstractString && (skills[String(k)] = String(v))
        end
    end
    return (docs = docs, skills = skills)
end

function _find_default_pack_path()::Union{Nothing,String}
    for rel in (joinpath("..", "share", "frdc", "cli_cache.bin"), joinpath("share", "frdc", "cli_cache.bin"))
        cand = normpath(joinpath(Sys.BINDIR, rel))
        isfile(cand) && return cand
    end
    return nothing
end

const _DEFAULT_EMBEDDED_PACK = Base.OncePerProcess{Union{Nothing,_EmbeddedPackData}}() do
    p = _find_default_pack_path()
    return p === nothing ? nothing : _read_embedded_from_pack(p)
end

function _load_embedded_pack(; env::Union{Nothing,AbstractDict} = nothing)::Union{Nothing,_EmbeddedPackData}
    eff_env = env !== nothing ? env : ((ctx = ACTIVE_CTX[]; ctx !== nothing ? ctx.env : ENV))
    env_pack = strip(String(get(eff_env, "FRDC_CACHE_PACK", "")))
    (!isempty(env_pack) && isfile(env_pack)) && return _read_embedded_from_pack(env_pack)
    return _DEFAULT_EMBEDDED_PACK()
end

function _repo_root_if_present()::Union{Nothing,String}
    pdir = try pkgdir(@__MODULE__) catch; nothing end
    return (pdir isa AbstractString && !isempty(pdir) && isdir(pdir)) ? String(pdir) : nothing
end

"""Strip Documenter-only syntax (`@raw html`/`@`-blocks, `@id`, `@ref`, generated/smoke comments)."""
function _lower_embedded_doc(raw::AbstractString)::String
    out = String[]
    in_fence, fence_char, fence_len, skip_doc = false, '`', 0, false
    for raw_line in split(replace(String(raw), "\r\n" => "\n"), '\n')
        line = String(raw_line)
        mf = match(r"^(`{3,}|~{3,})(.*)$", lstrip(line))
        if mf !== nothing
            tok, info = mf.captures[1], strip(String(mf.captures[2]))
            ch, len = tok[1], length(tok)
            if !in_fence
                in_fence, fence_char, fence_len, skip_doc = true, ch, len, startswith(info, "@")
                skip_doc || push!(out, line); continue
            elseif ch == fence_char && len >= fence_len && isempty(info)
                was_skip = skip_doc; in_fence = skip_doc = false
                was_skip || push!(out, line); continue
            end
        end
        if in_fence
            skip_doc || push!(out, line)
            continue
        end
        if occursin(r"^\s*<!--\s*(?:BEGIN|END)\s+GENERATED[^>]*-->\s*$", line) ||
           occursin(r"^\s*<!--\s*frdc-[a-z0-9-]+-smoke\s*-->\s*$", line) ||
           occursin(r"^\s*<!--\s*frdc-meta:\s*\{.*\}\s*-->\s*$", line)
            continue
        end
        low = replace(line, r"^(#{1,6})\s+\[([^\]]+)\]\(@id\s+[^)\s]+\)\s*$" => s"\1 \2")
        low = replace(low, r"\[([^\]]+)\]\(@ref(?:\s+[^)\s]+)?\)" => s"\1")
        low = replace(low, r"<!--\s*(?:BEGIN|END)\s+GENERATED[^>]*-->" => "")
        low = replace(low, r"<!--\s*frdc-[a-z0-9-]+-smoke\s*-->" => "")
        push!(out, low)
    end
    body = strip(join(out, "\n"))
    return isempty(body) ? "" : (replace(body, r"\n{3,}" => "\n\n") * "\n")
end

function _load_doc_text(uri::String, relpath::String)::Union{Nothing,String}
    root = _repo_root_if_present()
    if root !== nothing
        fpath = joinpath(root, split(relpath, "/")...)
        isfile(fpath) && return _lower_embedded_doc(read(fpath, String))
    end
    pack = _load_embedded_pack()
    return pack === nothing ? nothing : get(pack.docs, uri, nothing)
end

function _load_skill_text(rel::String; env::Union{Nothing,AbstractDict} = nothing)::Union{Nothing,String}
    root = _repo_root_if_present()
    if root !== nothing
        fpath = joinpath(root, "skills", "friedman-cli", split(rel, "/")...)
        isfile(fpath) && return read(fpath, String)
    end
    pack = _load_embedded_pack(; env = env)
    return pack === nothing ? nothing : get(pack.skills, rel, nothing)
end

"""Return MCP `resources/list` metadata for the 4 canonical `frdc://docs/*` resources."""
list_doc_resources()::Vector{Dict{String,Any}} = Dict{String,Any}[
    Dict{String,Any}("uri" => u, "name" => n, "description" => d, "mimeType" => "text/markdown")
    for (u, n, d, _) in DOC_RESOURCE_SPECS
]

"""Return MCP `resources/templates/list` entries for live `frdc://schema/{op_id}` and `frdc://okf/{concept_id}` lookup."""
list_doc_resource_templates()::Vector{Dict{String,Any}} = Dict{String,Any}[
    Dict{String,Any}(
        "uriTemplate" => "frdc://schema/{op_id}",
        "name" => "Operation JSON Schema",
        "description" => "Draft 2020-12 schema and CLI flags for any registered frdc operation.",
        "mimeType" => "application/json",
    ),
    Dict{String,Any}(
        "uriTemplate" => "frdc://okf/{concept_id}",
        "name" => "OKF Concept Guide",
        "description" => "Optional Open Knowledge Format v0.3 concept card (when frdc_search.sqlite includes okf_concepts).",
        "mimeType" => "text/markdown",
    ),
]

"""Resolve an MCP `resources/read` URI (`frdc://docs/*`, `frdc://schema/<op_id>`, or `frdc://okf/<concept_id>`)."""
function read_doc_resource(
    uri::AbstractString;
    pillar_mask::UInt16 = PILLAR_ALL_MASK,
)::Union{Nothing,Dict{String,Any}}
    u = String(uri)
    for (spec_uri, _, _, relpath) in DOC_RESOURCE_SPECS
        if u == spec_uri
            txt = _load_doc_text(u, relpath)
            txt === nothing && return nothing
            return Dict{String,Any}("contents" => Dict{String,Any}[Dict{String,Any}("uri" => u, "mimeType" => "text/markdown", "text" => txt)])
        end
    end
    if startswith(u, "frdc://schema/")
        op_id = String(u[15:end])
        spec = isempty(op_id) ? nothing : get_op(op_id)
        spec === nothing && return nothing
        if !pillar_enabled(spec.pillar, pillar_mask)
            throw(FrdcError(
                "usage/pillar-denied",
                "Operation '$(spec.id)' belongs to disabled pillar '$(spec.pillar)'.";
                exit_code = 2,
                retryable = false,
                fixable_by_args = true,
                field = "uri",
                got = u,
                fix_hint = "Enable pillar '$(spec.pillar)' when starting the MCP session (e.g. 'frdc serve --pillars all' or include '$(spec.pillar)').",
            ))
        end
        schema_dict = try
            build_schema_response(Dict{Symbol,Any}(:op => op_id), ExecutionContext(; pillar_mask = pillar_mask))
        catch
            return nothing
        end
        return Dict{String,Any}("contents" => Dict{String,Any}[Dict{String,Any}("uri" => u, "mimeType" => "application/json", "text" => JSON3.write(schema_dict))])
    end
    if startswith(u, "frdc://okf/")
        okf_id = strip(String(u[12:end]))
        isempty(okf_id) && return nothing
        rec = try
            sqlite_read_okf(okf_id)
        catch
            nothing
        end
        if rec !== nothing && get(rec, "found", false) === true
            body = String(get(rec, "body_md", ""))
            return Dict{String,Any}("contents" => Dict{String,Any}[Dict{String,Any}("uri" => u, "mimeType" => "text/markdown", "text" => body)])
        end
        body_fs = _read_okf_from_dir(okf_id)
        body_fs === nothing && return nothing
        return Dict{String,Any}("contents" => Dict{String,Any}[Dict{String,Any}("uri" => u, "mimeType" => "text/markdown", "text" => body_fs)])
    end
    return nothing
end

function _strip_okf_frontmatter(raw::AbstractString)::String
    text = replace(String(raw), "\r\n" => "\n")
    startswith(text, "---\n") || return text
    rest = text[5:end]
    m = match(r"(?m)^---\s*$", rest)
    m === nothing && return text
    body_start = nextind(rest, m.offset + ncodeunits(m.match) - 1)
    return body_start <= ncodeunits(rest) ? String(lstrip(rest[body_start:end])) : ""
end

function _read_okf_from_dir(okf_id::AbstractString)::Union{Nothing,String}
    norm_id = replace(strip(String(okf_id)), '\\' => '/')
    (isempty(norm_id) || startswith(norm_id, "/") || occursin(':', norm_id) || occursin('\0', norm_id)) && return nothing
    parts = split(norm_id, '/')
    any(p -> isempty(p) || p == "." || p == "..", parts) && return nothing
    eff_env = (ctx = ACTIVE_CTX[]; ctx !== nothing ? ctx.env : ENV)
    okf_dir = strip(String(get(eff_env, "FRDC_OKF_DIR", "")))
    (isempty(okf_dir) || !isdir(okf_dir)) && return nothing
    base = try realpath(abspath(okf_dir)) catch; return nothing end
    rel_file = endswith(lowercase(norm_id), ".md") ? parts : vcat(parts[1:(end - 1)], [parts[end] * ".md"])
    cand = normpath(joinpath(base, rel_file...))
    isfile(cand) || return nothing
    real_cand = try realpath(cand) catch; return nothing end
    sep = Sys.iswindows() ? "\\" : "/"
    prefix = endswith(base, sep) ? base : (base * sep)
    startswith(real_cand, prefix) || return nothing
    return try _strip_okf_frontmatter(read(real_cand, String)) catch; nothing end
end

function _missing_skill_err(rel::String)::FrdcError
    return FrdcError(
        "data/not-found", "Embedded skill file '$(rel)' not found in repository or FRDCACHE pack.";
        exit_code = 3, field = "file", got = rel,
        fix_hint = "Run from a Friedman-cli checkout or set FRDC_CACHE_PACK to cli_cache.bin.",
    )
end

"""Load all 5 files of the Friedman-cli Agent Skill bundle from repo or FRDCACHE v3."""
function skill_bundle_files(; env::Union{Nothing,AbstractDict} = nothing)::Dict{String,String}
    out = Dict{String,String}()
    for rel in SKILL_BUNDLE_FILES
        txt = _load_skill_text(rel; env = env)
        txt === nothing && throw(_missing_skill_err(rel))
        out[rel] = txt
    end
    return out
end

"""Resolve a skill file name or alias (`SKILL.md`, `recipes`, etc.) and return `(relpath, text)`."""
function read_skill_file(file_arg::AbstractString; env::Union{Nothing,AbstractDict} = nothing)::Tuple{String,String}
    rel = get(_SKILL_FILE_ALIASES, lowercase(strip(replace(String(file_arg), '\\' => '/'))), nothing)
    rel === nothing && throw(FrdcError(
        "usage/invalid-choice", "Unknown skill file '$(file_arg)'.";
        exit_code = 2, retryable = false, fixable_by_args = true, field = "file", expected = _SKILL_FILE_CHOICES_STR,
        got = String(file_arg), fix_hint = "Choose one of: $(_SKILL_FILE_CHOICES_STR) (or references/<name>.md).",
        suggested_patch = Dict{String,Any}[Dict{String,Any}("op" => "replace", "path" => "/params/file", "value" => "SKILL.md")],
        schema_ref = "frdc://schema/skill.print",
    ))
    txt = _load_skill_text(rel; env = env)
    txt === nothing && throw(_missing_skill_err(rel))
    return (rel, txt)
end

function _strip_trailing_path_sep(p::String)::String
    s = p
    while ncodeunits(s) > 1 && (endswith(s, '/') || endswith(s, '\\'))
        (ncodeunits(s) == 3 && s[2] == ':') && break
        s = String(s[1:prevind(s, lastindex(s))])
    end
    return s
end

"""Write all 5 Agent Skill files to `--target` (confined) or the agent's home skills directory."""
function install_skill_bundle(
    ctx::ExecutionContext;
    target::Union{Nothing,AbstractString} = nothing,
    agent::Symbol = :generic,
    force::Bool = false,
)::Dict{String,Any}
    agent in (:generic, :claude, :codex, :antigravity, :cursor) || throw(FrdcError(
        "usage/invalid-choice", "Unknown target agent ':$(agent)'.";
        exit_code = 2, retryable = false, fixable_by_args = true, field = "agent",
        expected = "generic, claude, codex, antigravity, cursor", got = string(agent),
        fix_hint = "Choose one of: generic, claude, codex, antigravity, cursor.",
        schema_ref = "frdc://schema/skill.install",
    ))
    dest = if target !== nothing && !isempty(strip(String(target)))
        resolved = _strip_trailing_path_sep(resolve_confined_path(strip(String(target)), ctx))
        cand = basename(resolved) == "friedman-cli" ? resolved : joinpath(resolved, "friedman-cli")
        _strip_trailing_path_sep(resolve_confined_path(cand, ctx))
    else
        h = strip(String(get(ctx.env, Sys.iswindows() ? "USERPROFILE" : "HOME", "")))
        home = isempty(h) ? homedir() : h
        sub = agent === :claude ? ".claude" : (agent === :cursor ? ".cursor" : ".agents")
        normpath(joinpath(home, sub, "skills", "friedman-cli"))
    end
    if isfile(joinpath(dest, "SKILL.md")) && !force
        throw(FrdcError(
            "data/already-exists", "Skill bundle already installed at '$(dest)'.";
            exit_code = 3, retryable = false, fixable_by_args = true, field = "force", expected = "true", got = "false",
            fix_hint = "Pass --force to overwrite the existing skill installation.",
            suggested_patch = Dict{String,Any}[Dict{String,Any}("op" => "add", "path" => "/params/force", "value" => true)],
            schema_ref = "frdc://schema/skill.install",
        ))
    end
    bundle = skill_bundle_files(; env = ctx.env)
    mkpath(dest); mkpath(joinpath(dest, "references"))
    total_bytes = 0
    for rel in SKILL_BUNDLE_FILES
        txt = bundle[rel]
        out_path = joinpath(dest, split(rel, "/")...)
        parent = dirname(out_path)
        isdir(parent) || mkpath(parent)
        stage = joinpath(parent, ".frdc_skill_$(getpid())_$(time_ns()).tmp")
        try
            write(stage, txt)
            _atomic_mv_retry(stage, out_path)
        catch
            isfile(stage) && rm(stage; force = true)
            rethrow()
        end
        total_bytes += ncodeunits(txt)
    end
    return Dict{String,Any}(
        "installed" => true, "dest" => dest, "agent" => string(agent),
        "files" => collect(String, SKILL_BUNDLE_FILES), "total_bytes" => total_bytes,
    )
end
