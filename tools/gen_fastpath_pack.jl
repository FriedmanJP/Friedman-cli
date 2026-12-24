# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Single-source FRDCACHE v3 binary metadata pack generator.
# Consumes tools/catalog_harvest.jl so there is exactly one build-time reader
# of the Friedman registry. Uses only Friedman and Julia's bundled Zlib_jll.
#
# Usage:
#   julia --startup-file=no --project=. tools/gen_fastpath_pack.jl \
#       --output <path> [--source-stamp <uint64>] [--no-compress]
#
# Binary layout (little-endian, deterministic, 48-byte fixed header):
#   [0..7]   magic[8]     = "FRDCACHE" (exact ASCII, no NUL)
#   [8..11]  version      :: UInt32 = 3
#   [12..15] flags        :: UInt32 (bit 0 = 0x1 => RFC-1950 zlib payload; 0 => raw UTF-8 JSON)
#   [16..19] crc32        :: UInt32 (IEEE 802.3 poly 0xedb88320 over stored payload bytes)
#   [20..23] raw_len      :: UInt32 (uncompressed UTF-8 JSON byte length)
#   [24..27] comp_len     :: UInt32 (stored payload byte length; == raw_len if flags & 1 == 0)
#   [28..35] source_stamp :: UInt64 (0 for reproducible release packs; mtime for dev builds)
#   [36..39] op_count     :: UInt32 (number of operations in catalog)
#   [40..43] pillar_count :: UInt32 (number of pillars in catalog, including control)
#   [44..47] reserved     :: UInt32 = 0
#   [48 .. 48 + comp_len - 1] stored payload bytes

using Friedman

if !isdefined(@__MODULE__, :CatalogHarvest)
    include(joinpath(@__DIR__, "catalog_harvest.jl"))
end

const FRDCACHE_MAGIC = Vector{UInt8}(codeunits("FRDCACHE"))
const FRDCACHE_VERSION = UInt32(3)
const FRDCACHE_HEADER_SIZE = UInt32(48)
const FRDCACHE_FLAG_ZLIB = UInt32(1)
const _ZLIB_JLL_UUID = Base.UUID("83775a58-1f1d-513f-b197-d71354ab007a")
const _PILLAR_SUMMARIES = CatalogHarvest.PILLAR_SUMMARIES

const _CRC32_TABLE = let tbl = Vector{UInt32}(undef, 256)
    for i in 0:255
        c = UInt32(i)
        for _ in 1:8
            c = (c & UInt32(1)) != UInt32(0) ? (UInt32(0xedb88320) ⊻ (c >> 1)) : (c >> 1)
        end
        tbl[i + 1] = c
    end
    Tuple(tbl)
end

"""
    _crc32_ieee(data::AbstractVector{UInt8}) -> UInt32

Compute standard IEEE 802.3 CRC32 (reflected polynomial `0xedb88320`, init
`0xffffffff`, final XOR `0xffffffff`) over `data`.
"""
function _crc32_ieee(data::AbstractVector{UInt8})::UInt32
    c = UInt32(0xffffffff)
    @inbounds for b in data
        idx = Int((c ⊻ UInt32(b)) & UInt32(0xff)) + 1
        c = _CRC32_TABLE[idx] ⊻ (c >> 8)
    end
    return c ⊻ UInt32(0xffffffff)
end

function _resolve_libz_handle()::Tuple{Union{Nothing,Ptr{Cvoid}},Bool}
    try
        zmod = Base.require(Base.PkgId(_ZLIB_JLL_UUID, "Zlib_jll"))
        if isdefined(zmod, :libz_handle)
            h = getfield(zmod, :libz_handle)
            if h isa Ptr{Cvoid} && h != C_NULL
                return (h, false)
            end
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

function _zlib_compress(src::Vector{UInt8}; level::Int = 6)::Union{Nothing,Vector{UInt8}}
    h, should_close = _resolve_libz_handle()
    h === nothing && return nothing
    try
        fn_bound = Base.Libc.Libdl.dlsym(h, :compressBound; throw_error = false)
        fn_comp2 = Base.Libc.Libdl.dlsym(h, :compress2; throw_error = false)
        (fn_bound === nothing || fn_comp2 === nothing) && return nothing
        srclen = Culong(length(src))
        bound = ccall(fn_bound, Culong, (Culong,), srclen)
        dst = Vector{UInt8}(undef, Int(bound))
        destlen = Ref{Culong}(bound)
        rc = ccall(
            fn_comp2,
            Cint,
            (Ptr{UInt8}, Ref{Culong}, Ptr{UInt8}, Culong, Cint),
            dst,
            destlen,
            src,
            srclen,
            Cint(level),
        )
        rc == 0 || error("zlib compress2 failed with status $(rc)")
        resize!(dst, Int(destlen[]))
        return dst
    finally
        should_close && Base.Libc.Libdl.dlclose(h)
    end
end

function _pack_op_dict(spec::Friedman.OpSpec, search_entry = nothing)::Dict{String,Any}
    d = CatalogHarvest._pack_op_dict(spec, search_entry)
    for (k, v) in (
        "cost_class" => string(spec.cost_class),
        "base_mem_mb" => spec.base_mem_mb,
        "pure_compute" => spec.pure_compute,
    )
        d[k] = v
    end
    return d
end

function _build_catalog()::Dict{String,Any}
    repo_root = normpath(joinpath(@__DIR__, ".."))
    harvest = CatalogHarvest.harvest_catalog(;
        repo_root = repo_root,
        include_mcp = true,
        require_search_toml = false,
    )
    search_ops = get(harvest.search_toml, "ops", Dict{String,Any}())
    ops_payload = Dict{String,Any}[
        _pack_op_dict(spec, get(search_ops, spec.id, nothing))
        for spec in harvest.ops_raw
    ]
    mcp = harvest.mcp
    return Dict{String,Any}(
        "cli_version" => harvest.cli_version,
        "mems_version" => harvest.mems_version,
        "julia_version" => harvest.julia_version,
        "envelope_schema_version" => harvest.envelope_schema_version,
        "mcp_protocol_version" => harvest.mcp_protocol_version,
        "top_commands" => harvest.top_commands,
        "pillars" => harvest.pillars,
        "ops" => ops_payload,
        "mcp_control_tools" => mcp.mcp_control_tools,
        "mcp_pillar_tools" => mcp.mcp_pillar_tools,
        "mcp_instructions" => mcp.mcp_instructions,
        "mcp_resources" => mcp.mcp_resources,
        "skill_bundle" => mcp.skill_bundle,
    )
end

function _canonical_json_bytes(catalog::Dict{String,Any})::Vector{UInt8}
    io = IOBuffer()
    Friedman.write_json_value(io, catalog)
    return take!(io)
end

"""
    generate_fastpath_pack(output_path::AbstractString; source_stamp::UInt64=UInt64(0), compress::Bool=true)

Build and atomically write a deterministic `FRDCACHE v3` binary catalog pack
from the live `Friedman` operation registry and MCP tool definitions.
"""
function generate_fastpath_pack(
    output_path::AbstractString;
    source_stamp::UInt64 = UInt64(0),
    compress::Bool = true,
)
    catalog = _build_catalog()
    raw_bytes = _canonical_json_bytes(catalog)
    raw_len = length(raw_bytes)
    raw_len <= Int(typemax(UInt32)) || error("Catalog payload exceeds UInt32 size limit: $(raw_len)")

    flags = UInt32(0)
    stored_bytes = raw_bytes
    if compress
        compressed = _zlib_compress(raw_bytes; level = 6)
        if compressed !== nothing
            stored_bytes = compressed
            flags = FRDCACHE_FLAG_ZLIB
        end
    end

    comp_len = length(stored_bytes)
    comp_len <= Int(typemax(UInt32)) || error("Stored payload exceeds UInt32 size limit: $(comp_len)")

    payload_crc = _crc32_ieee(stored_bytes)
    op_count = length(catalog["ops"])
    pillar_count = length(catalog["pillars"])

    hdr_io = IOBuffer()
    write(hdr_io, FRDCACHE_MAGIC)
    write(hdr_io, htol(FRDCACHE_VERSION))
    write(hdr_io, htol(flags))
    write(hdr_io, htol(payload_crc))
    write(hdr_io, htol(UInt32(raw_len)))
    write(hdr_io, htol(UInt32(comp_len)))
    write(hdr_io, htol(source_stamp))
    write(hdr_io, htol(UInt32(op_count)))
    write(hdr_io, htol(UInt32(pillar_count)))
    write(hdr_io, htol(UInt32(0)))
    hdr_bytes = take!(hdr_io)
    length(hdr_bytes) == Int(FRDCACHE_HEADER_SIZE) ||
        error("Internal FRDCACHE header size mismatch: $(length(hdr_bytes)) != $(FRDCACHE_HEADER_SIZE)")

    abs_out = abspath(String(output_path))
    out_dir = dirname(abs_out)
    isdir(out_dir) || mkpath(out_dir)
    tmp_path = abs_out * ".tmp." * string(getpid()) * "." * string(time_ns())
    try
        open(tmp_path, "w") do io
            write(io, hdr_bytes)
            write(io, stored_bytes)
        end
        mv(tmp_path, abs_out; force = true)
    catch
        isfile(tmp_path) && rm(tmp_path; force = true)
        rethrow()
    end

    return (
        path = abs_out,
        total_bytes = filesize(abs_out),
        raw_bytes = raw_len,
        comp_bytes = comp_len,
        flags = flags,
        crc32 = payload_crc,
        source_stamp = source_stamp,
        op_count = op_count,
        pillar_count = pillar_count,
        mcp_control_count = length(catalog["mcp_control_tools"]),
        mcp_pillar_count = length(catalog["mcp_pillar_tools"]),
        mcp_resource_count = length(catalog["mcp_resources"]),
        skill_file_count = length(catalog["skill_bundle"]),
    )
end

function _parse_cli_args(args::Vector{String})
    out = ""
    stamp = UInt64(0)
    compress = true
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "--output"
            i + 1 <= length(args) || error("--output requires a file path")
            out = args[i + 1]
            i += 2
        elseif startswith(a, "--output=")
            out = a[10:end]
            i += 1
        elseif a == "--source-stamp"
            i + 1 <= length(args) || error("--source-stamp requires an unsigned integer")
            stamp = parse(UInt64, args[i + 1])
            i += 2
        elseif startswith(a, "--source-stamp=")
            stamp = parse(UInt64, a[16:end])
            i += 1
        elseif a == "--no-compress"
            compress = false
            i += 1
        else
            error("Unknown argument: $(a)")
        end
    end
    isempty(out) && error(
        "Usage: julia --startup-file=no --project=. tools/gen_fastpath_pack.jl " *
        "--output <path> [--source-stamp <uint64>] [--no-compress]",
    )
    return (output = out, source_stamp = stamp, compress = compress)
end

if abspath(PROGRAM_FILE) == @__FILE__
    opts = _parse_cli_args(ARGS)
    stats = generate_fastpath_pack(
        opts.output;
        source_stamp = opts.source_stamp,
        compress = opts.compress,
    )
    ratio = stats.comp_bytes > 0 ? round(stats.raw_bytes / stats.comp_bytes; digits = 2) : 1.0
    mode_lbl = (stats.flags & FRDCACHE_FLAG_ZLIB) != UInt32(0) ? "zlib" : "raw"
    println(
        "Generated FRDCACHE v3: $(stats.path) " *
        "($(round(stats.total_bytes / 1024; digits = 1)) KiB $(mode_lbl), " *
        "raw=$(round(stats.raw_bytes / 1024; digits = 1)) KiB, ratio=$(ratio)x, " *
        "ops=$(stats.op_count), pillars=$(stats.pillar_count), " *
        "mcp=$(stats.mcp_control_count)+$(stats.mcp_pillar_count), " *
        "resources=$(stats.mcp_resource_count), skill_files=$(stats.skill_file_count), " *
        "crc32=0x$(string(stats.crc32; base = 16, pad = 8)))",
    )
end
