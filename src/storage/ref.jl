# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
    HandleRef

Parsed reference to either an in-memory DAG arena slot (`\$node_id`), a single
`.jld2` archive (`path.jld2`), or a keyed workspace bundle entry (`path.jld2#slot`).
"""
struct HandleRef
    raw::String
    path::String
    key::Union{Nothing,String}
    is_arena::Bool
end

const _ARENA_ID_RE = r"^[A-Za-z0-9_.\-]+$"
const _BUNDLE_KEY_RE = r"^[A-Za-z0-9_.\-/]+$"

"""
    parse_handle_ref(s::AbstractString) -> HandleRef

Parse a handle reference string into a validated `HandleRef`.

Supported forms:
- `\$node_id`: in-memory `ObjectArena` reference.
- `path/to/file.jld2#slot`: named entry inside a JLD2 bundle (`slot` must match `^[A-Za-z0-9_.\\-/]+\$`).
- `path/to/file.jld2`: single-object JLD2 handle.

Rejects non-`.jld2` file extensions with `FrdcError("data/unsupported-format", ...; exit_code=3)`.
"""
function parse_handle_ref(s::AbstractString)::HandleRef
    raw = String(s)
    trimmed = strip(raw)
    if isempty(trimmed)
        throw(FrdcError(
            "usage/invalid-handle",
            "Handle reference cannot be empty.";
            exit_code = 2,
            field = "handle",
            expected = "file.jld2, file.jld2#key, or \$node_id",
            got = raw,
            fix_hint = "Provide a .jld2 path, bundle.jld2#key, or \$node_id arena reference.",
        ))
    end

    if startswith(trimmed, "\$")
        arena_id = String(trimmed[nextind(trimmed, 1):end])
        if isempty(arena_id) || !occursin(_ARENA_ID_RE, arena_id)
            throw(FrdcError(
                "usage/invalid-handle",
                "Invalid in-memory arena reference '$(trimmed)'.";
                exit_code = 2,
                field = "handle",
                expected = "\$<node_id> matching ^[A-Za-z0-9_.-]+\$",
                got = trimmed,
                fix_hint = "Reference an upstream DAG step id such as \$var_fit.",
            ))
        end
        return HandleRef(raw, arena_id, nothing, true)
    end

    hash_idx = findfirst('#', trimmed)
    path_part = ""
    key_part = nothing
    if hash_idx === nothing
        path_part = String(trimmed)
    else
        path_part = String(trimmed[1:prevind(trimmed, hash_idx)])
        raw_key = String(trimmed[nextind(trimmed, hash_idx):end])
        if isempty(raw_key) || !occursin(_BUNDLE_KEY_RE, raw_key) || occursin("..", raw_key)
            throw(FrdcError(
                "usage/invalid-handle-key",
                "Invalid bundle key '$(raw_key)' in handle reference '$(trimmed)'.";
                exit_code = 2,
                field = "handle",
                expected = "key matching ^[A-Za-z0-9_.-/]+\$ without '..'",
                got = raw_key,
                fix_hint = "Use an alphanumeric bundle slot key such as workspace.jld2#var_fit.",
            ))
        end
        key_part = raw_key
    end

    if isempty(path_part)
        throw(FrdcError(
            "usage/invalid-handle",
            "Missing file path before '#' in handle reference '$(trimmed)'.";
            exit_code = 2,
            field = "handle",
            expected = "file.jld2#key",
            got = trimmed,
        ))
    end

    ext = lowercase(splitext(path_part)[2])
    if ext != ".jld2"
        got_ext = isempty(ext) ? "(none)" : ext
        throw(FrdcError(
            "data/unsupported-format",
            "Unsupported handle format '$(got_ext)' for '$(path_part)': only .jld2 handles are supported.";
            exit_code = 3,
            field = "handle",
            expected = ".jld2",
            got = got_ext,
            fix_hint = "Use a .jld2 file path or bundle.jld2#key reference.",
        ))
    end

    return HandleRef(raw, path_part, key_part, false)
end

function _canonicalize_path(path::AbstractString)::String
    cur = normpath(abspath(String(path)))
    tail = String[]
    while !ispath(cur)
        parent = dirname(cur)
        parent == cur && break
        pushfirst!(tail, basename(cur))
        cur = parent
    end
    base = ispath(cur) ? realpath(cur) : cur
    return isempty(tail) ? normpath(base) : normpath(joinpath(base, tail...))
end

function _path_within_root(target::String, root::String)::Bool
    t = Sys.iswindows() ? lowercase(target) : target
    r = Sys.iswindows() ? lowercase(root) : root
    t == r && return true
    sep = Base.Filesystem.path_separator
    prefix = endswith(r, sep) ? r : (r * sep)
    return startswith(t, prefix)
end

"""
    resolve_confined_path(path::AbstractString, ctx::ExecutionContext) -> String

Resolve `path` relative to `ctx.cwd` and enforce `ctx.data_root` containment using
`realpath` on the deepest existing ancestor to prevent `..` and symlink escapes.
Throws `FrdcError("usage/path-denied", ...; exit_code=2)` if containment is violated.
"""
function resolve_confined_path(path::AbstractString, ctx::ExecutionContext)::String
    raw = strip(String(path))
    if isempty(raw)
        throw(FrdcError(
            "usage/invalid-path",
            "File path cannot be empty.";
            exit_code = 2,
            field = "path",
            expected = "non-empty file path",
            got = raw,
        ))
    end
    joined = isabspath(raw) ? raw : joinpath(ctx.cwd, raw)
    normalized = normpath(abspath(joined))

    if ctx.data_root !== nothing && !isempty(strip(ctx.data_root))
        root_joined = isabspath(ctx.data_root) ? ctx.data_root : joinpath(ctx.cwd, ctx.data_root)
        root_real = _canonicalize_path(root_joined)
        target_real = _canonicalize_path(normalized)
        if !_path_within_root(target_real, root_real)
            throw(FrdcError(
                "usage/path-denied",
                "Path '$(raw)' resolves outside configured data root '$(ctx.data_root)'.";
                exit_code = 2,
                field = "path",
                expected = "path inside $(ctx.data_root)",
                got = raw,
                fix_hint = "Specify a path inside FRDC_DATA_ROOT or unset FRDC_DATA_ROOT.",
            ))
        end
        return target_real
    end

    return normalized
end
