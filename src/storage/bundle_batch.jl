# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _BATCH_BUNDLE_KEY_RE = r"^[A-Za-z0-9_.\-/]+$"

function _invalid_bundle_spec(msg::AbstractString; field = nothing, expected = nothing, got = nothing, fix_hint = nothing)
    throw(FrdcError(
        "usage/invalid-bundle-spec", msg;
        exit_code = 2, retryable = true, field = field, expected = expected, got = got, fix_hint = fix_hint,
    ))
end

function _validate_batch_dest(dest::AbstractString)::String
    raw = strip(String(dest))
    (isempty(raw) || startswith(raw, "\$")) && _invalid_bundle_spec(
        "Invalid batch bundle destination '$(dest)'.";
        field = "dest", expected = "path/to/bundle.jld2", got = String(dest),
        fix_hint = "Provide a confined .jld2 destination path without a #key suffix.",
    )
    occursin('#', raw) && _invalid_bundle_spec(
        "Batch bundle destination '$(raw)' must not include a '#key' suffix.";
        field = "dest", expected = "path/to/bundle.jld2", got = raw,
        fix_hint = "Pass the bundle path without '#key'; entry keys are supplied in the batch pairs.",
    )
    ext = lowercase(splitext(raw)[2])
    ext != ".jld2" && _invalid_bundle_spec(
        "Batch bundle destination '$(raw)' must use the '.jld2' extension.";
        field = "dest", expected = ".jld2", got = isempty(ext) ? "(none)" : ext,
        fix_hint = "Use a .jld2 bundle file path.",
    )
    return raw
end

function _validate_batch_pairs(pairs::AbstractVector{<:Pair{<:AbstractString,<:Any}})::Vector{Pair{String,Any}}
    seen = Set{String}()
    out = Vector{Pair{String,Any}}(undef, length(pairs))
    for (idx, pr) in enumerate(pairs)
        k = String(first(pr))
        if isempty(k) || occursin('#', k) || occursin("..", k) || !occursin(_BATCH_BUNDLE_KEY_RE, k)
            _invalid_bundle_spec(
                "Invalid bundle key '$(k)' at batch index $(idx).";
                field = "keys", expected = "non-empty key matching ^[A-Za-z0-9_.-/]+\$ without '#' or '..'", got = k,
                fix_hint = "Use clean alphanumeric bundle keys (optional '/' hierarchy) without '#' or '..'.",
            )
        end
        k in seen && _invalid_bundle_spec(
            "Duplicate bundle key '$(k)' in batch commit.";
            field = "keys", got = k, fix_hint = "Ensure every key in a batch bundle commit is unique.",
        )
        push!(seen, k)
        obj = last(pr)
        _check_serializable(obj)
        out[idx] = k => obj
    end
    return out
end

function _encode_batch_entries(
    norm_pairs::Vector{Pair{String,Any}}, resolved::String, note::String, compress::Bool,
)::Vector{Tuple{String,String,Dict{String,Any},Any}}
    if isdefined(MEM, :_build_container) && isdefined(MEM, :_split_header_payload)
        encoded = Vector{Tuple{String,String,Dict{String,Any},Any}}(undef, length(norm_pairs))
        for (i, (k, obj)) in enumerate(norm_pairs)
            try
                eh, ep = MEM._split_header_payload(MEM._build_container(obj; note = note))
                encoded[i] = (k, _bundle_slot(k), _stamp_jld2_header!(eh), ep)
            catch ex
                _rethrow_jld2_error(ex, "$(resolved)#$(k)")
            end
        end
        return encoded
    end

    tmp_enc = _stage_path(resolved; ext = ".enc.jld2")
    raw_dict = Dict{String,Any}(k => obj for (k, obj) in norm_pairs)
    try
        return _with_jld2_io() do
            try
                MEM.save_model(raw_dict, tmp_enc; note = note, compress = compress)
                return _jldopen_read(tmp_enc) do sf
                    Tuple{String,String,Dict{String,Any},Any}[
                        (k, _bundle_slot(k), _stamp_jld2_header!(sf["entries/$(_bundle_slot(k))/header"]), sf["entries/$(_bundle_slot(k))/payload"])
                        for (k, _) in norm_pairs
                    ]
                end
            catch ex
                _rethrow_jld2_error(ex, resolved)
            end
        end
    finally
        isfile(tmp_enc) && try rm(tmp_enc; force = true) catch; end
    end
end

function _update_stat_cache!(dest::String, info_dict::Dict{String,Any})::Nothing
    try
        ck = (dest, _stat_fingerprint(dest))
        lock(_STAT_INFO_CACHE) do st
            if length(st.entries) >= _STAT_INFO_CACHE_MAX && !haskey(st.entries, ck)
                _evict_oldest_half_stat_cache!(st)
            end
            st.clock += UInt64(1)
            st.entries[ck] = (st.clock, info_dict)
        end
    catch
    end
    return nothing
end

function _write_batch_entries_and_header!(
    dst_f, encoded::Vector{Tuple{String,String,Dict{String,Any},Any}},
    out_entries::Dict{String,Any}, out_slots::Dict{String,String}, note::String, pkg_ver, created,
)::Nothing
    for (k, slot, eh, ep) in encoded
        dst_f["entries/$(slot)/header"] = eh
        dst_f["entries/$(slot)/payload"] = ep
        out_entries[k] = eh
        out_slots[k] = slot
    end
    dst_f["header"] = _stamp_jld2_header!(Dict{String,Any}(
        "format_version" => 2, "bundle" => true, "bundle_kind" => "dict", "note" => note,
        "package_version" => _normalize_repro_pkg_version(pkg_ver), "julia_version" => string(VERSION),
        "created" => created, "entries" => out_entries, "entry_slots" => out_slots,
    ))
    return nothing
end

function _write_staged_batch_bundle!(
    stage::String, resolved::String, encoded::Vector{Tuple{String,String,Dict{String,Any},Any}},
    new_keys::Set{String}, do_merge::Bool, note::String, compress::Bool,
)::Nothing
    first_eh = encoded[1][3]
    _with_jld2_io() do
        try
            if do_merge
                _jldopen_read(resolved) do src_f
                    haskey(src_f, "header") || throw(FrdcError("data/corrupt-handle", "Bundle file '$(resolved)' is missing its header group."; exit_code = 3))
                    root_hdr = src_f["header"]
                    (root_hdr isa AbstractDict && get(root_hdr, "bundle", false) === true) || throw(FrdcError(
                        "data/not-a-bundle", "Existing file '$(resolved)' is a single-object handle, not a workspace bundle.";
                        exit_code = 3, field = "dest", got = resolved, fix_hint = "Use mode=:replace or target a workspace bundle archive.",
                    ))
                    ver = get(root_hdr, "format_version", nothing)
                    ver == 2 || throw(FrdcError("data/version-mismatch", "Unsupported bundle format_version $(ver) in '$(resolved)' (expected 2)."; exit_code = 3))

                    src_entries = get(root_hdr, "entries", Dict{String,Any}())
                    src_slots = get(root_hdr, "entry_slots", Dict{String,String}())
                    out_entries, out_slots = Dict{String,Any}(), Dict{String,String}()

                    _jldopen_write(stage; compress = compress) do dst_f
                        for (raw_sk, seh) in src_entries
                            sk = String(raw_sk)
                            sk in new_keys && continue
                            sslot = String(get(src_slots, sk, _bundle_slot(sk)))
                            eh_k, ep_k = "entries/$(sslot)/header", "entries/$(sslot)/payload"
                            haskey(src_f, ep_k) || throw(FrdcError("data/corrupt-handle", "Bundle '$(resolved)' is missing payload for sibling key '$(sk)'."; exit_code = 3))
                            dst_f[eh_k] = haskey(src_f, eh_k) ? src_f[eh_k] : seh
                            dst_f[ep_k] = src_f[ep_k]
                            out_entries[sk] = seh
                            out_slots[sk] = sslot
                        end
                        eff_note = isempty(note) ? String(get(root_hdr, "note", "")) : note
                        pkg_ver = _normalize_repro_pkg_version(get(first_eh, "package_version", get(root_hdr, "package_version", MEMS_VERSION)))
                        created = get(root_hdr, "created", get(first_eh, "created", ""))
                        _write_batch_entries_and_header!(dst_f, encoded, out_entries, out_slots, eff_note, pkg_ver, created)
                    end
                end
            else
                _jldopen_write(stage; compress = compress) do dst_f
                    _write_batch_entries_and_header!(
                        dst_f, encoded, Dict{String,Any}(), Dict{String,String}(),
                        note, _normalize_repro_pkg_version(get(first_eh, "package_version", MEMS_VERSION)), get(first_eh, "created", ""),
                    )
                end
            end
        catch ex
            _rethrow_jld2_error(ex, resolved)
        end
    end
    return nothing
end

"""
    save_bundle_batch!(pairs, dest; ctx=current_ctx(), mode=:merge, note="", compress=false) -> Vector{ArtifactPayload}

Atomically commit multiple `key => obj` entries into a JLD2 v2 workspace bundle under
one exclusive file lock, one sibling staging file, and one atomic rename.
"""
function save_bundle_batch!(
    pairs::AbstractVector{<:Pair{<:AbstractString,<:Any}}, dest::AbstractString;
    ctx::ExecutionContext = current_ctx(), mode::Symbol = :merge, note::AbstractString = "", compress::Bool = false,
)::Vector{ArtifactPayload}
    mode in (:merge, :replace) || _invalid_bundle_spec(
        "Unsupported bundle batch mode ':$(mode)'.";
        field = "mode", expected = "merge or replace", got = string(mode),
        fix_hint = "Pass mode=:merge to preserve existing keys or mode=:replace to overwrite.",
    )
    resolved = resolve_confined_path(_validate_batch_dest(dest), ctx)
    isempty(pairs) && return ArtifactPayload[]

    norm_pairs = _validate_batch_pairs(pairs)
    new_keys = Set{String}(first(p) for p in norm_pairs)
    note_str = String(note)
    encoded = _encode_batch_entries(norm_pairs, resolved, note_str, compress)

    mkpath(dirname(resolved))
    info_dict, fbytes, fsha = _with_file_write_lock(resolved) do
        do_merge = (mode == :merge) && isfile(resolved)
        do_merge && _sniff_jld2(resolved)
        stage = _stage_path(resolved; ext = ".bundle.jld2")
        try
            _write_staged_batch_bundle!(stage, resolved, encoded, new_keys, do_merge, note_str, compress)
            raw_info = _with_jld2_io(() -> MEM.model_info(stage))
            inf = raw_info isa Dict{String,Any} ? raw_info : Dict{String,Any}(string(k) => v for (k, v) in raw_info)
            bytes = Int(filesize(stage))
            sha = _file_sha256(stage)
            _atomic_replace(stage, resolved)
            _update_stat_cache!(resolved, inf)
            return (inf, bytes, sha)
        finally
            isfile(stage) && try rm(stage; force = true) catch; end
        end
    end

    return ArtifactPayload[
        ArtifactPayload("bundle", "jld2", resolved, k, "application/x-jld2", fbytes, fsha, _jld2_artifact_meta(info_dict; key = k))
        for (k, _) in norm_pairs
    ]
end

function save_bundle_batch!(
    entries::AbstractDict{<:AbstractString,<:Any}, dest::AbstractString;
    ctx::ExecutionContext = current_ctx(), mode::Symbol = :merge, note::AbstractString = "", compress::Bool = false,
)::Vector{ArtifactPayload}
    raw_keys = sort!(collect(keys(entries)); by = String)
    pairs = Pair{String,Any}[String(k) => entries[k] for k in raw_keys]
    return save_bundle_batch!(pairs, dest; ctx = ctx, mode = mode, note = note, compress = compress)
end
