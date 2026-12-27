# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _JLD2_IO_LOCK = Base.Lockable(nothing, ReentrantLock())
const _STAT_INFO_CACHE_MAX = 4096
const _STAGE_SEQ = Threads.Atomic{UInt64}(0)

mutable struct _StatInfoCacheState
    entries::Dict{Tuple{String,String},Tuple{UInt64,Dict{String,Any}}}
    clock::UInt64
end

const _STAT_INFO_CACHE = Base.Lockable(
    _StatInfoCacheState(Dict{Tuple{String,String},Tuple{UInt64,Dict{String,Any}}}(), UInt64(0)),
    ReentrantLock(),
)

_with_jld2_io(f::Function) = lock(_ -> f(), _JLD2_IO_LOCK)

_jldopen_read(f::Function, path::String) =
    Sys.iswindows() ? JLD2.jldopen(f, path, "r"; iotype = IOStream) : JLD2.jldopen(f, path, "r")

_jldopen_write(f::Function, path::String; compress::Bool) =
    Sys.iswindows() ?
        JLD2.jldopen(f, path, "w"; compress = compress, iotype = IOStream) :
        JLD2.jldopen(f, path, "w"; compress = compress)

function _evict_oldest_half_stat_cache!(st::_StatInfoCacheState)::Nothing
    n = length(st.entries)
    target_drop = max(1, n ÷ 2)
    ranked = Vector{Tuple{UInt64,Tuple{String,String}}}(undef, n)
    idx = 1
    for (k, v) in st.entries
        ranked[idx] = (v[1], k)
        idx += 1
    end
    partialsort!(ranked, target_drop; by = first)
    for i in 1:target_drop
        delete!(st.entries, ranked[i][2])
    end
    return nothing
end

function _cached_model_info(dest::String, fp::String)::Dict{String,Any}
    ck = (dest, fp)
    cached = lock(_STAT_INFO_CACHE) do st
        entry = get(st.entries, ck, nothing)
        if entry !== nothing
            st.clock += UInt64(1)
            st.entries[ck] = (st.clock, entry[2])
            return entry[2]
        end
        return nothing
    end
    cached !== nothing && return cached
    info = try
        _with_jld2_io() do
            MEM.model_info(dest)
        end
    catch ex
        if ex isa MEM.SerializationError
            sp_info = _try_inspect_spill_jld2(dest)
            sp_info !== nothing ? sp_info : rethrow()
        else
            rethrow()
        end
    end
    info_dict = info isa Dict{String,Any} ? info : Dict{String,Any}(string(k) => v for (k, v) in info)
    lock(_STAT_INFO_CACHE) do st
        if length(st.entries) >= _STAT_INFO_CACHE_MAX && !haskey(st.entries, ck)
            _evict_oldest_half_stat_cache!(st)
        end
        st.clock += UInt64(1)
        st.entries[ck] = (st.clock, info_dict)
    end
    return info_dict
end

const _HDF5_MAGIC = UInt8[0x89, 0x48, 0x44, 0x46, 0x0d, 0x0a, 0x1a, 0x0a]
const _JLD2_PREFIX = UInt8[
    0x4a, 0x75, 0x6c, 0x69, 0x61, 0x20, 0x64, 0x61, 0x74, 0x61, 0x20, 0x66, 0x69, 0x6c, 0x65,
]

function _bundle_slot(k::AbstractString)::String
    s = String(k)
    s == "" && return "%00"
    s == "." && return "%2E"
    s == ".." && return "%2E%2E"
    return replace(s, "%" => "%25", "/" => "%2F")
end

function _stage_path(dest::AbstractString; ext::AbstractString = ".jld2")::String
    abs_dest = abspath(String(dest))
    seq = Threads.atomic_add!(_STAGE_SEQ, UInt64(1)) + UInt64(1)
    stem = splitext(basename(abs_dest))[1]
    return joinpath(dirname(abs_dest), ".$(stem).stage.$(getpid()).$(seq).$(time_ns())$(ext)")
end

function _has_prefix(buf::Vector{UInt8}, pat::Vector{UInt8}, offset::Int = 1)::Bool
    last_idx = offset + length(pat) - 1
    length(buf) < last_idx && return false
    @inbounds for i in eachindex(pat)
        buf[offset + i - 1] == pat[i] || return false
    end
    return true
end

function _sniff_jld2(path::String)::Nothing
    if !isfile(path)
        throw(FrdcError(
            "data/not-found",
            "Handle file does not exist: '$(path)'.";
            exit_code = 3,
            field = "handle",
            got = path,
            fix_hint = "Verify the file path and ensure the handle has been saved.",
        ))
    end
    sz = filesize(path)
    if sz < 32
        throw(FrdcError(
            "data/corrupt-handle",
            "Handle file '$(path)' is empty or truncated ($(sz) bytes).";
            exit_code = 3,
            field = "handle",
            got = path,
            fix_hint = "Re-create the .jld2 handle from source data or estimation.",
        ))
    end
    nread = min(Int(sz), 528)
    hdr = open(path, "r") do io
        read(io, nread)
    end
    valid = _has_prefix(hdr, _HDF5_MAGIC, 1) ||
            _has_prefix(hdr, _JLD2_PREFIX, 1) ||
            _has_prefix(hdr, _HDF5_MAGIC, 513)
    if !valid
        throw(FrdcError(
            "data/corrupt-handle",
            "File '$(path)' does not have a valid JLD2/HDF5 header signature.";
            exit_code = 3,
            field = "handle",
            expected = "JLD2 v2 archive",
            got = path,
            fix_hint = "Ensure the file is a valid JLD2 v2 handle saved via 'frdc ... --save <path.jld2>'.",
        ))
    end
    return nothing
end

function _file_sha256(path::String)::String
    return open(path, "r") do io
        bytes2hex(SHA.sha256(io))
    end
end

function _serial_exclusion_hint(tname::String)::String
    if tname in ("CompiledEconomy", "TapeKernel", "PackedKernel", "TapeOp",
                 "StructuralSparsity", "ParameterPartition")
        return "Persist the parent Economy or EconomyIR instead; CompiledEconomy is rebuilt automatically on load. Omit --save or export tabular outputs via data.export."
    elseif tname in ("Matrix", "Array", "Vector", "Tuple", "NamedTuple")
        return "Raw matrices, tuples, and tabular views (e.g. from identify.cholesky or identify.long-run) cannot be saved directly as .jld2 handles. Use 'estimate.multivariate.svar --pattern recursive|blanchard_quah --save <path.jld2>', chain via '\$step' in a DAG, or export tables via data.export."
    elseif tname == "PlotOutput"
        return "Export PlotOutput using export_plot / save_plot (.svg, .png, .pdf, .html) rather than saving to .jld2."
    elseif tname == "PartitionedLikelihood"
        return "Persist the parent EstimationProblem instead; PartitionedLikelihood holds runtime closures. Omit --save or export tabular outputs via data.export."
    elseif tname in ("StickyInfo", "DispersedInfo", "HMC", "NUTS",
                     "InversionFilter", "QuadraticKalmanFilter",
                     "CubicKalmanFilter", "TemperedParticleFilter")
        return "Pass solver, estimator, and filter configurations declaratively as CLI/JSON options rather than saving as .jld2."
    elseif tname in ("TwoStateEmployment", "MarkovTransition", "ArellanoCost",
                     "QuadraticCost", "ProportionalCost", "CallableDefaultCost",
                     "RiskNeutralLender", "RiskAverseLender")
        return "Persist the parent Economy, EndogenousMarkovHAAgentBlock, or EndogenousPricingBlock handle instead. Omit --save or export tabular outputs via data.export."
    end
    return "Omit --save to consume inline Envelope v2 tables directly, or export tables from a serializable handle via data.export."
end

function _check_serializable(obj)::Nothing
    tname = string(nameof(typeof(obj)))
    hint = _serial_exclusion_hint(tname)
    if isdefined(MEM, :_SERIALIZATION_EXCLUDED)
        excl = getfield(MEM, :_SERIALIZATION_EXCLUDED)
        if haskey(excl, tname)
            reason = string(excl[tname])
            throw(FrdcError(
                "data/not-serializable",
                "Type '$(tname)' cannot be serialized to .jld2: $(reason).";
                exit_code = 3,
                field = "handle",
                got = tname,
                fix_hint = hint,
            ))
        end
    end
    if isdefined(MEM, :_SERIALIZABLE_TYPES)
        reg = getfield(MEM, :_SERIALIZABLE_TYPES)
        if !haskey(reg, tname)
            throw(FrdcError(
                "data/not-serializable",
                "Type '$(tname)' is not a registered serializable MacroEconometricModels handle type.";
                exit_code = 3,
                field = "handle",
                got = tname,
                fix_hint = hint,
            ))
        end
    end
    return nothing
end

function _handle_artifact_kind(obj, is_bundle::Bool)::String
    is_bundle && return "bundle"
    obj isa MEM.AbstractMacroData && return "data"
    return "model"
end

function _jld2_artifact_meta(info::AbstractDict; key::Union{Nothing,String} = nothing)::Dict{String,Any}
    meta = Dict{String,Any}(
        "format_version" => get(info, "format_version", 2),
        "bundle" => get(info, "bundle", false) === true,
    )
    bkind = String(get(info, "bundle_kind", "dict"))
    haskey(info, "bundle_kind") && (meta["bundle_kind"] = bkind)
    haskey(info, "bundle_length") && (meta["bundle_length"] = Int(info["bundle_length"]))
    if key !== nothing
        entries = get(info, "entries", Dict{String,Any}())
        entry = entries isa AbstractDict ? get(entries, key, Dict{String,Any}()) : Dict{String,Any}()
        if entry isa AbstractDict
            haskey(entry, "type") && (meta["julia_type"] = string(entry["type"]))
            haskey(entry, "payload_sha256") && (meta["payload_sha256"] = string(entry["payload_sha256"]))
        end
        if entries isa AbstractDict
            meta["bundle_keys"] = _sorted_entry_keys(entries; bundle_kind = bkind)
        end
    else
        haskey(info, "type") && (meta["julia_type"] = string(info["type"]))
        haskey(info, "payload_sha256") && (meta["payload_sha256"] = string(info["payload_sha256"]))
    end
    return meta
end

function _save_single_jld2(
    obj,
    dest::String;
    overwrite::Bool,
    note::AbstractString,
    compress::Bool,
)::ArtifactPayload
    if !overwrite && isfile(dest)
        throw(FrdcError(
            "data/file-exists",
            "Destination handle '$(dest)' already exists and overwrite=false.";
            exit_code = 3, field = "path", got = dest,
            fix_hint = "Pass overwrite=true or choose a new output file path.",
        ))
    end
    stage = _stage_path(dest)
    local info, fbytes, fsha
    try
        _with_jld2_io(() -> MEM.save_model(obj, stage; note = String(note), compress = compress))
        info = _with_jld2_io(() -> MEM.model_info(stage))
        fbytes = Int(filesize(stage))
        fsha = _file_sha256(stage)
        _atomic_replace(stage, dest)
    finally
        isfile(stage) && try rm(stage; force = true) catch; end
    end
    return ArtifactPayload(
        _handle_artifact_kind(obj, false), "jld2", dest, nothing,
        "application/x-jld2", fbytes, fsha, _jld2_artifact_meta(info),
    )
end

function _save_bundle_entry_jld2(
    obj,
    dest::String,
    key::String;
    overwrite::Bool,
    note::AbstractString,
    compress::Bool,
)::ArtifactPayload
    slot = _bundle_slot(key)
    dest_exists = isfile(dest)
    dest_exists && _sniff_jld2(dest)
    tmp_single = _stage_path(dest; ext = ".entry.jld2")
    tmp_bundle = _stage_path(dest; ext = ".bundle.jld2")
    local info, fbytes, fsha
    try
        new_eh, new_ep = _with_jld2_io() do
            MEM.save_model(obj, tmp_single; note = String(note), compress = compress)
            return _jldopen_read(tmp_single) do sf
                (sf["header"], sf["payload"])
            end
        end

        _with_jld2_io() do
            if dest_exists
                try
                    _jldopen_read(dest) do src_f
                        haskey(src_f, "header") || throw(FrdcError(
                            "data/corrupt-handle", "Bundle file '$(dest)' is missing its header group.";
                            exit_code = 3,
                        ))
                        root_hdr = src_f["header"]
                        (root_hdr isa AbstractDict && get(root_hdr, "bundle", false) === true) || throw(FrdcError(
                            "data/not-a-bundle",
                            "Existing file '$(dest)' is a single-object handle, not a workspace bundle.";
                            exit_code = 3, field = "handle", got = "$(dest)#$(key)",
                            fix_hint = "Target a bundle archive or save without a #key selector.",
                        ))
                        ver = get(root_hdr, "format_version", nothing)
                        ver == 2 || throw(FrdcError(
                            "data/version-mismatch",
                            "Unsupported bundle format_version $(ver) in '$(dest)' (expected 2).";
                            exit_code = 3,
                        ))

                        src_entries = get(root_hdr, "entries", Dict{String,Any}())
                        src_slots = get(root_hdr, "entry_slots", Dict{String,String}())
                        old_entries = Dict{String,Any}(String(k) => v for (k, v) in src_entries)
                        old_slots = Dict{String,String}(String(k) => String(v) for (k, v) in src_slots)

                        if !overwrite && haskey(old_entries, key)
                            throw(FrdcError(
                                "data/key-exists",
                                "Bundle key '$(key)' already exists in '$(dest)' and overwrite=false.";
                                exit_code = 3, field = "key", got = key,
                                fix_hint = "Pass overwrite=true or choose another #key name.",
                            ))
                        end

                        _jldopen_write(tmp_bundle; compress = compress) do dst_f
                            for (sk, seh) in old_entries
                                sk == key && continue
                                sslot = get(old_slots, sk, _bundle_slot(sk))
                                eh_k = "entries/$(sslot)/header"
                                ep_k = "entries/$(sslot)/payload"
                                dst_f[eh_k] = haskey(src_f, eh_k) ? src_f[eh_k] : seh
                                haskey(src_f, ep_k) || throw(FrdcError(
                                    "data/corrupt-handle",
                                    "Bundle '$(dest)' is missing payload for sibling key '$(sk)'.";
                                    exit_code = 3,
                                ))
                                dst_f[ep_k] = src_f[ep_k]
                            end

                            dst_f["entries/$(slot)/header"] = new_eh
                            dst_f["entries/$(slot)/payload"] = new_ep
                            old_entries[key] = new_eh
                            old_slots[key] = slot

                            dst_f["header"] = Dict{String,Any}(
                                "format_version" => 2,
                                "bundle" => true,
                                "bundle_kind" => "dict",
                                "note" => isempty(note) ? String(get(root_hdr, "note", "")) : String(note),
                                "package_version" => get(new_eh, "package_version", get(root_hdr, "package_version", MEMS_VERSION)),
                                "julia_version" => string(VERSION),
                                "created" => get(root_hdr, "created", get(new_eh, "created", "")),
                                "entries" => old_entries,
                                "entry_slots" => old_slots,
                            )
                        end
                    end
                catch ex
                    _rethrow_jld2_error(ex, "$(dest)#$(key)")
                end
            else
                _jldopen_write(tmp_bundle; compress = compress) do dst_f
                    dst_f["entries/$(slot)/header"] = new_eh
                    dst_f["entries/$(slot)/payload"] = new_ep
                    dst_f["header"] = Dict{String,Any}(
                        "format_version" => 2,
                        "bundle" => true,
                        "bundle_kind" => "dict",
                        "note" => String(note),
                        "package_version" => get(new_eh, "package_version", MEMS_VERSION),
                        "julia_version" => string(VERSION),
                        "created" => get(new_eh, "created", ""),
                        "entries" => Dict{String,Any}(key => new_eh),
                        "entry_slots" => Dict{String,String}(key => slot),
                    )
                end
            end
        end

        info = _with_jld2_io(() -> MEM.model_info(tmp_bundle))
        fbytes = Int(filesize(tmp_bundle))
        fsha = _file_sha256(tmp_bundle)
        _atomic_replace(tmp_bundle, dest)
    finally
        isfile(tmp_single) && try rm(tmp_single; force = true) catch; end
        isfile(tmp_bundle) && try rm(tmp_bundle; force = true) catch; end
    end

    return ArtifactPayload(
        "bundle", "jld2", dest, key, "application/x-jld2",
        fbytes, fsha, _jld2_artifact_meta(info; key = key),
    )
end

"""
    save_handle(obj, ref::Union{AbstractString,HandleRef}; ctx=current_ctx(), overwrite=true, note="", compress=false) -> ArtifactPayload

Persist a serializable `MacroEconometricModels` object to a pure JLD2 v2 single-object
handle (`file.jld2`) or zero-deserialization workspace bundle entry (`workspace.jld2#key`).
"""
function save_handle(
    obj,
    ref::Union{AbstractString,HandleRef};
    ctx::ExecutionContext = current_ctx(),
    overwrite::Bool = true,
    note::AbstractString = "",
    compress::Bool = false,
)::ArtifactPayload
    href = ref isa HandleRef ? ref : parse_handle_ref(ref)
    if href.is_arena
        throw(FrdcError(
            "usage/invalid-handle",
            "Cannot persist directly to in-memory arena reference '$(href.raw)'.";
            exit_code = 2,
            field = "save",
            expected = "file.jld2 or workspace.jld2#key",
            got = href.raw,
        ))
    end
    _check_serializable(obj)
    dest = resolve_confined_path(href.path, ctx)
    mkpath(dirname(dest))
    return _with_file_write_lock(dest) do
        if href.key === nothing
            return _save_single_jld2(obj, dest; overwrite = overwrite, note = note, compress = compress)
        else
            return _save_bundle_entry_jld2(obj, dest, href.key; overwrite = overwrite, note = note, compress = compress)
        end
    end
end

function _map_serial_error(ex, ref_raw::String)::FrdcError
    msg = hasproperty(ex, :msg) ? string(getproperty(ex, :msg)) : sprint(showerror, ex)
    low = lowercase(msg)
    if occursin("sha-256", low) || occursin("integrity", low) || occursin("tamper", low)
        return FrdcError(
            "data/integrity-failed",
            msg;
            exit_code = 3,
            mems_exception = "SerializationError",
            field = "handle",
            got = ref_raw,
            fix_hint = "Handle payload failed SHA-256 verification; re-generate the handle or inspect corruption.",
        )
    elseif occursin("format_version", low)
        return FrdcError(
            "data/version-mismatch",
            msg;
            exit_code = 3,
            mems_exception = "SerializationError",
            field = "handle",
            got = ref_raw,
            fix_hint = "Re-create the handle using 'frdc ... --save <path.jld2>' (JLD2 v2 format) and inspect with 'frdc handle info --handle <path.jld2>'.",
        )
    end
    return FrdcError(
        "data/serialization",
        msg;
        exit_code = 3,
        mems_exception = "SerializationError",
        field = "handle",
        got = ref_raw,
    )
end

function _is_corrupt_jld2_exception(ex)::Bool
    ex isa EOFError && return true
    parentmodule(typeof(ex)) === JLD2 && return true
    if ex isa ErrorException
        low = lowercase(ex.msg)
        return occursin("hdf5", low) || occursin("jld2", low) ||
               occursin("object header", low) || occursin("superblock", low) ||
               occursin("corrupt", low) || occursin("truncated", low) ||
               occursin("zlib", low) || occursin("inflate", low) ||
               occursin("checksum", low)
    end
    return false
end

function _rethrow_jld2_error(ex, ref_raw::String)
    ex isa FrdcError && rethrow()
    ex isa MEM.SerializationError && throw(_map_serial_error(ex, ref_raw))
    if _is_corrupt_jld2_exception(ex)
        throw(FrdcError(
            "data/corrupt-handle",
            "Corrupt or unreadable JLD2 archive '$(ref_raw)': $(sprint(showerror, ex))";
            exit_code = 3,
            field = "handle",
            expected = "valid JLD2 v2 archive",
            got = ref_raw,
            fix_hint = "Re-create the .jld2 handle from source data or estimation.",
        ))
    end
    rethrow()
end

function _stat_fingerprint(path::String)::String
    st = stat(path)
    return string(
        st.device, ":", st.inode, ":", st.size, ":",
        reinterpret(UInt64, Float64(st.mtime)), ":", reinterpret(UInt64, Float64(st.ctime)),
    )
end

struct _HandleDigestChanged <: Exception end
struct _LoadPlan
    fp::String
    digest::String
end

function _sorted_entry_keys(entries; bundle_kind::AbstractString = "dict")::Vector{String}
    entries isa AbstractDict || return String[]
    ks = String[string(k) for k in keys(entries)]
    if bundle_kind == "vector"
        return sort!(ks; by = k -> something(tryparse(Int, k), typemax(Int)))
    end
    return sort!(ks)
end

function _read_model_info_safe(dest::String, fp::String, ref_raw::String)::Dict{String,Any}
    try
        return _cached_model_info(dest, fp)
    catch ex
        _rethrow_jld2_error(ex, ref_raw)
    end
end

function _extract_entry_digest(info::AbstractDict, key::Union{Nothing,String})::String
    key === nothing && return string(get(info, "payload_sha256", ""))
    entries = get(info, "entries", nothing)
    if entries isa AbstractDict && haskey(entries, key)
        eh = entries[key]
        return eh isa AbstractDict ? string(get(eh, "payload_sha256", "")) : ""
    end
    return ""
end

function _validate_load_header(info::AbstractDict, dest::String, href::HandleRef)::String
    ver = get(info, "format_version", nothing)
    ver == 2 || throw(FrdcError(
        "data/version-mismatch",
        "Unsupported handle format_version $(ver) in '$(dest)' (expected 2).";
        exit_code = 3, field = "handle", expected = "format_version 2", got = string(ver),
    ))

    is_bundle = get(info, "bundle", false) === true
    bkind = String(get(info, "bundle_kind", "dict"))
    if href.key === nothing
        if is_bundle
            avail = _sorted_entry_keys(get(info, "entries", nothing); bundle_kind = bkind)
            throw(FrdcError(
                "data/bundle-key-required",
                "Handle '$(dest)' is a multi-object bundle; specify a #key selector.";
                exit_code = 3, field = "handle", expected = "file.jld2#<key>", got = href.raw,
                fix_hint = isempty(avail) ? "Provide a #key selector." : ("Available keys: " * join(avail, ", ")),
            ))
        end
        return _extract_entry_digest(info, nothing)
    end

    is_bundle || throw(FrdcError(
        "data/not-a-bundle",
        "Handle '$(dest)' is a single-object archive, not a bundle; omit '#$(href.key)'.";
        exit_code = 3, field = "handle", got = href.raw,
        fix_hint = "Reference '$(href.path)' without a #key suffix.",
    ))
    entries = get(info, "entries", nothing)
    if !(entries isa AbstractDict) || !haskey(entries, href.key)
        avail = _sorted_entry_keys(entries; bundle_kind = bkind)
        throw(FrdcError(
            "data/key-not-found",
            "Bundle '$(dest)' does not contain key '$(href.key)'.";
            exit_code = 3, field = "key",
            expected = isempty(avail) ? nothing : join(avail, ", "), got = href.key,
            fix_hint = isempty(avail) ? "Run '$(cli_invocation_hint("handle.keys"))'." :
                ("Available keys: " * join(avail, ", ")),
        ))
    end
    return _extract_entry_digest(info, href.key)
end

function _load_jld2_locked(dest::String, href::HandleRef, verify_integrity::Bool)
    try
        return _with_jld2_io() do
            href.key === nothing ?
                MEM.load_model(dest; verify_integrity = verify_integrity) :
                MEM.load_model(dest, href.key; verify_integrity = verify_integrity)
        end
    catch ex
        _rethrow_jld2_error(ex, href.raw)
    end
end

"""
    load_handle(ref::Union{AbstractString,HandleRef}; ctx=current_ctx(), verify_integrity=true, cache=GLOBAL_CACHE)

Load a handle from the in-memory `ObjectArena` (`\$node_id`), a single `.jld2` file,
or a named workspace bundle entry (`workspace.jld2#key`), using O(1) header SHA-256
cache lookup and singleflight coalescing.
"""
function load_handle(
    ref::Union{AbstractString,HandleRef};
    ctx::ExecutionContext = current_ctx(),
    verify_integrity::Bool = true,
    cache = GLOBAL_CACHE,
)
    href = ref isa HandleRef ? ref : parse_handle_ref(ref)
    href.is_arena && return arena_get(ctx.arena, href.path)

    dest = resolve_confined_path(href.path, ctx)
    for attempt in 1:4
        step1 = _with_file_read_lock(dest) do
            _sniff_jld2(dest)
            fp = _stat_fingerprint(dest)
            info = _read_model_info_safe(dest, fp, href.raw)
            get(info, "spill", false) === true && return _load_spill_jld2_views(dest, href)
            digest = _validate_load_header(info, dest, href)
            if cache !== nothing && verify_integrity && !isempty(digest)
                return _LoadPlan(fp, digest)
            end
            return _load_jld2_locked(dest, href, verify_integrity)
        end
        step1 isa _LoadPlan || return step1

        plan = step1::_LoadPlan
        cache_key = "jld2:" * plan.digest
        loader = () -> _with_file_read_lock(dest) do
            try
                fp_now = _stat_fingerprint(dest)
                if fp_now != plan.fp
                    _sniff_jld2(dest)
                    info_now = _read_model_info_safe(dest, fp_now, href.raw)
                    cur_digest = _validate_load_header(info_now, dest, href)
                    cur_digest == plan.digest || throw(_HandleDigestChanged())
                end
                return _load_jld2_locked(dest, href, verify_integrity)
            catch ex
                ex isa _HandleDigestChanged && rethrow()
                _rethrow_jld2_error(ex, href.raw)
            end
        end

        try
            return cache_get_or_load(cache, cache_key, loader)
        catch ex
            if ex isa _HandleDigestChanged && attempt < 4
                continue
            end
            ex isa _HandleDigestChanged || rethrow()
        end
    end

    return _with_file_read_lock(dest) do
        _sniff_jld2(dest)
        info = _read_model_info_safe(dest, _stat_fingerprint(dest), href.raw)
        get(info, "spill", false) === true && return _load_spill_jld2_views(dest, href)
        _validate_load_header(info, dest, href)
        return _load_jld2_locked(dest, href, verify_integrity)
    end
end

"""
    inspect_handle(ref::Union{AbstractString,HandleRef}; ctx=current_ctx()) -> Dict{String,Any}

Inspect handle metadata in O(1) time using `MacroEconometricModels.model_info` without
deserializing payload arrays or structs.
"""
function inspect_handle(
    ref::Union{AbstractString,HandleRef};
    ctx::ExecutionContext = current_ctx(),
)::Dict{String,Any}
    href = ref isa HandleRef ? ref : parse_handle_ref(ref)
    if href.is_arena
        obj = arena_get(ctx.arena, href.path)
        return Dict{String,Any}(
            "arena" => true, "id" => href.path,
            "type" => string(nameof(typeof(obj))), "manifest" => manifest_to_dict(obj),
        )
    end

    dest = resolve_confined_path(href.path, ctx)
    info, fbytes, fsha = _with_file_read_lock(dest) do
        _sniff_jld2(dest)
        inf = _read_model_info_safe(dest, _stat_fingerprint(dest), href.raw)
        return (inf, Int(filesize(dest)), _file_sha256(dest))
    end
    get(info, "spill", false) === true && return _format_spill_inspect_info(info, dest, href, fbytes, fsha)

    is_bundle = get(info, "bundle", false) === true
    bkind = String(get(info, "bundle_kind", "dict"))
    if href.key !== nothing
        is_bundle || throw(FrdcError(
            "data/not-a-bundle", "Handle '$(dest)' is a single-object file, not a bundle.";
            exit_code = 3, field = "handle", got = href.raw,
        ))
        entries = get(info, "entries", nothing)
        if !(entries isa AbstractDict) || !haskey(entries, href.key)
            avail = _sorted_entry_keys(entries; bundle_kind = bkind)
            throw(FrdcError(
                "data/key-not-found", "Bundle '$(dest)' has no key '$(href.key)'.";
                exit_code = 3, field = "key",
                expected = isempty(avail) ? nothing : join(avail, ", "), got = href.key,
            ))
        end
        eh = entries[href.key]
        out = Dict{String,Any}(
            "path" => dest, "key" => href.key, "bundle" => true,
            "file_bytes" => fbytes, "file_sha256" => fsha,
            "format_version" => get(info, "format_version", 2),
        )
        if eh isa AbstractDict
            for (k, v) in eh
                out[string(k)] = (string(k) == "manifest") ? manifest_to_dict(v) : _repro_sanitize(v)
            end
        end
        return out
    end

    out = Dict{String,Any}(
        "path" => dest, "bundle" => is_bundle, "file_bytes" => fbytes, "file_sha256" => fsha,
    )
    for (k, v) in info
        ks = string(k)
        if ks == "manifest"
            out[ks] = manifest_to_dict(v)
        elseif ks == "entries" && v isa AbstractDict
            emap = Dict{String,Any}()
            for (ek, ev) in v
                emap[string(ek)] = ev isa AbstractDict ? _repro_sanitize(ev) : ev
            end
            out["entries"] = emap
            out["keys"] = _sorted_entry_keys(v; bundle_kind = bkind)
        else
            out[ks] = _repro_sanitize(v)
        end
    end
    return out
end

"""
    list_handle_keys(path::Union{AbstractString,HandleRef}; ctx=current_ctx()) -> Vector{String}

Return the sorted entry keys stored inside a JLD2 v2 workspace bundle in O(1) time.
"""
function list_handle_keys(
    path::Union{AbstractString,HandleRef};
    ctx::ExecutionContext = current_ctx(),
)::Vector{String}
    href = path isa HandleRef ? path : parse_handle_ref(path)
    if href.is_arena
        throw(FrdcError(
            "usage/invalid-handle",
            "Cannot list bundle keys on in-memory arena reference '$(href.raw)'.";
            exit_code = 2,
        ))
    end
    dest = resolve_confined_path(href.path, ctx)
    return _with_file_read_lock(dest) do
        _sniff_jld2(dest)
        try
            return _with_jld2_io(() -> MEM.list_bundle_keys(dest))
        catch ex
            if ex isa MEM.SerializationError
                sp_keys = _try_list_spill_keys(dest)
                sp_keys !== nothing && return sp_keys
                msg = hasproperty(ex, :msg) ? string(getproperty(ex, :msg)) : sprint(showerror, ex)
                if occursin("not a bundle", lowercase(msg))
                    throw(FrdcError(
                        "data/not-a-bundle", "Handle '$(dest)' is a single-object file, not a bundle.";
                        exit_code = 3, field = "handle", got = href.raw,
                    ))
                end
                throw(_map_serial_error(ex, href.raw))
            end
            _rethrow_jld2_error(ex, href.raw)
        end
    end
end
