# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Single-source FRDCACHE v3 binary metadata pack generator.
# Uses only Friedman and Julia's bundled Zlib_jll stdlib (zero extra dependencies).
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

const FRDCACHE_MAGIC = Vector{UInt8}(codeunits("FRDCACHE"))
const FRDCACHE_VERSION = UInt32(3)
const FRDCACHE_HEADER_SIZE = UInt32(48)
const FRDCACHE_FLAG_ZLIB = UInt32(1)
const _ZLIB_JLL_UUID = Base.UUID("83775a58-1f1d-513f-b197-d71354ab007a")
const _MCP_PROTOCOL_VERSION = "2024-11-05"
const _ENVELOPE_SCHEMA_VERSION = 2

const _PILLAR_SUMMARIES = Dict{Symbol,String}(
    :core => "Handle inspection, manifest verification, reproducibility, and script export.",
    :math => "Mathematical utilities, matrix transforms, spectral decompositions, and numerical routines.",
    :data => "Dataset loading, built-in example series, transformations, summaries, and simulation.",
    :timeseries => "Univariate ARIMA, filtering, spectral analysis, volatility, and nonlinear time series.",
    :multivariate => "VAR, BVAR, SVAR, LP, FAVAR, dynamic factor models, and post-estimation IRF/FEVD/HD.",
    :regression => "Cross-sectional, discrete choice, quantile, panel, IV, and GMM regression models.",
    :teststat => "Unit root, cointegration, structural break, panel, and residual diagnostic tests.",
    :structural => "DSGE, heterogeneous-agent economies, presets, steady states, perturbation, and policy analysis.",
    :io => "Input-output production networks, Leontief/Ghosh multipliers, and shock propagation.",
    :reporting => "Publication-ready text, LaTeX, and HTML tables and model summaries.",
    :plotting => "Headless SVG, PNG, PDF, and interactive HTML econometric visualizations.",
    :control => "Schema discovery, DAG pipeline execution, daemon lifecycle, and MCP server control.",
)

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

function _pack_json_safe(x)
    x isa Symbol && return string(x)
    if x isa AbstractVector
        return Any[_pack_json_safe(el) for el in x]
    elseif x isa Tuple
        return Any[_pack_json_safe(el) for el in x]
    elseif x isa AbstractDict
        return Dict{String,Any}(string(k) => _pack_json_safe(v) for (k, v) in pairs(x))
    end
    return x
end

function _pack_bound_val(p::Friedman.ParamSpec, b::Real)
    return (p.type == :int && isinteger(b)) ? Int(round(b)) : Float64(b)
end

function _pack_param_bounds!(target::Dict{String,Any}, p::Friedman.ParamSpec)::Nothing
    for (prop_sym, json_key) in (
        (:min_val, "minimum"),
        (:max_val, "maximum"),
        (:exclusive_min, "exclusiveMinimum"),
        (:exclusive_max, "exclusiveMaximum"),
    )
        if hasproperty(p, prop_sym)
            bv = getproperty(p, prop_sym)
            if bv isa Real && !(bv isa Bool) && isfinite(Float64(bv)) && !haskey(target, json_key)
                target[json_key] = _pack_bound_val(p, bv)
            end
        end
    end
    return nothing
end

function _pack_param_dict(p::Friedman.ParamSpec)::Dict{String,Any}
    d = Dict{String,Any}(
        "name" => string(p.name),
        "flag" => p.cli_flag,
        "type" => string(p.type),
        "required" => p.required,
        "default" => _pack_json_safe(p.default),
        "choices" => p.choices === nothing ? nothing : copy(p.choices),
        "description" => p.description,
    )
    _pack_param_bounds!(d, p)
    return d
end

function _pack_search_keywords(spec::Friedman.OpSpec)::String
    isdefined(Friedman, :op_search_keywords) || return ""
    fn = getfield(Friedman, :op_search_keywords)
    raw = fn(spec)
    raw isa AbstractString && return strip(String(raw))
    raw isa AbstractVector && return strip(join(String[string(x) for x in raw], " "))
    return ""
end

function _pack_op_dict(spec::Friedman.OpSpec)::Dict{String,Any}
    schema_dict = Friedman.op_json_schema(spec)
    props = get(schema_dict, "properties", nothing)
    if props isa AbstractDict
        for p in spec.params
            prop_obj = get(props, string(p.name), nothing)
            prop_obj isa Dict{String,Any} && _pack_param_bounds!(prop_obj, p)
        end
    end
    d = Dict{String,Any}(
        "id" => spec.id,
        "path" => copy(spec.path),
        "pillar" => string(spec.pillar),
        "bit" => Int(Friedman.PILLAR_BITS[spec.pillar]),
        "summary" => spec.summary,
        "tags" => copy(spec.tags),
        "accepts_handle" => spec.accepts_handle,
        "produces_handle" => spec.produces_handle,
        "supports_plot" => spec.supports_plot,
        "cost_class" => string(spec.cost_class),
        "base_mem_mb" => spec.base_mem_mb,
        "pure_compute" => spec.pure_compute,
        "upstream_fn" => spec.upstream_fn === nothing ? nothing : string(spec.upstream_fn),
        "params" => Dict{String,Any}[_pack_param_dict(p) for p in spec.params],
        "schema" => schema_dict,
    )
    kw = _pack_search_keywords(spec)
    !isempty(kw) && (d["search_keywords"] = kw)
    return d
end

function _build_catalog()::Dict{String,Any}
    ops = Friedman.list_ops(; pillar_mask = Friedman.PILLAR_ALL_MASK)
    counts = Dict{Symbol,Int}()
    for spec in ops
        counts[spec.pillar] = get(counts, spec.pillar, 0) + 1
    end

    all_pillars = Symbol[p for p in Friedman.PILLAR_ORDER]
    push!(all_pillars, :control)

    pillars_payload = Vector{Dict{String,Any}}(undef, length(all_pillars))
    for (i, p) in enumerate(all_pillars)
        pillars_payload[i] = Dict{String,Any}(
            "name" => string(p),
            "bit" => Int(Friedman.PILLAR_BITS[p]),
            "count" => get(counts, p, 0),
            "summary" => get(_PILLAR_SUMMARIES, p, "Econometric operations for $(p)."),
        )
    end

    ops_payload = Dict{String,Any}[_pack_op_dict(spec) for spec in ops]

    all_mcp_tools = Friedman.build_mcp_tools(;
        mode = :all,
        pillar_mask = Friedman.PILLAR_ALL_MASK,
    )
    expected_control = (
        "frdc_discover",
        "frdc_exec",
        "frdc_run_dag",
        "frdc_handle",
        "frdc_schema",
        "frdc_job",
        "frdc_sweep",
    )
    expected_pillars = Tuple("frdc_" * string(p) for p in Friedman.PILLAR_ORDER)

    control_set = Set{String}(expected_control)
    pillar_set = Set{String}(expected_pillars)
    mcp_control_tools = Dict{String,Any}[t for t in all_mcp_tools if String(t["name"]) in control_set]
    mcp_pillar_tools = Dict{String,Any}[t for t in all_mcp_tools if String(t["name"]) in pillar_set]

    length(mcp_control_tools) == length(expected_control) ||
        error("Expected $(length(expected_control)) MCP control tools, got $(length(mcp_control_tools))")
    length(mcp_pillar_tools) == length(expected_pillars) ||
        error("Expected $(length(expected_pillars)) MCP pillar tools, got $(length(mcp_pillar_tools))")

    mcp_resources = Dict{String,Any}[]
    for meta in Friedman.list_doc_resources()
        uri = String(meta["uri"])
        res = Friedman.read_doc_resource(uri)
        (res === nothing || isempty(res["contents"])) &&
            error("Missing embedded MCP doc resource '$(uri)' during FRDCACHE pack generation")
        txt = String(res["contents"][1]["text"])
        push!(mcp_resources, Dict{String,Any}(
            "uri" => uri,
            "name" => String(meta["name"]),
            "description" => String(meta["description"]),
            "mimeType" => String(meta["mimeType"]),
            "text" => txt,
        ))
    end
    skill_bundle = Friedman.skill_bundle_files()

    return Dict{String,Any}(
        "cli_version" => String(Friedman.FRDC_VERSION),
        "mems_version" => String(Friedman.MEMS_VERSION),
        "julia_version" => string(VERSION),
        "envelope_schema_version" => _ENVELOPE_SCHEMA_VERSION,
        "mcp_protocol_version" => _MCP_PROTOCOL_VERSION,
        "pillars" => pillars_payload,
        "ops" => ops_payload,
        "mcp_control_tools" => mcp_control_tools,
        "mcp_pillar_tools" => mcp_pillar_tools,
        "mcp_instructions" => Friedman.MCP_BOOTSTRAP_INSTRUCTIONS,
        "mcp_resources" => mcp_resources,
        "skill_bundle" => skill_bundle,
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
