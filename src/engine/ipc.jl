# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const FRDIPC_MAGIC = UInt32(0x46524432)
const FRDIPC_VERSION = UInt8(2)
const FRDIPC_HEADER_SIZE = 16
const FRDIPC_VERSION_3 = UInt8(3)
const FRDIPC_HEADER_V3_SIZE = 24
const FRDIPC_MAX_PAYLOAD = 64 * 1024 * 1024
const FRDIPC_CHUNKED_THRESHOLD = 1024 * 1024
const FRDIPC_READ_CHUNK_SIZE = 64 * 1024

const MSG_PING = UInt8(0x01)
const MSG_PONG = UInt8(0x02)
const MSG_EXEC_REQ = UInt8(0x03)
const MSG_EXEC_DONE = UInt8(0x04)
const MSG_CANCEL_REQ = UInt8(0x05)
const MSG_MCP_CALL = UInt8(0x06)
const MSG_MCP_RESULT = UInt8(0x07)
const MSG_SHUTDOWN = UInt8(0x08)
const MSG_HELLO = UInt8(0x09)
const MSG_HELLO_ACK = UInt8(0x0A)
const MSG_JOB_ACCEPTED = UInt8(0x0B)
const MSG_JOB_QUERY = UInt8(0x0C)
const MSG_JOB_STATE = UInt8(0x0D)
const MSG_PROGRESS = UInt8(0x0E)
const MSG_REJECTED = UInt8(0x0F)
const MSG_WORKER_HELLO = UInt8(0x10)
const MSG_WORKER_HEARTBEAT = UInt8(0x11)
const MSG_WORKER_CONTROL = UInt8(0x12)

const FLAG_ASYNC_ALLOWED = UInt16(0x0001)
const FLAG_DETACHED = UInt16(0x0002)
const FLAG_STREAM_PROGRESS = UInt16(0x0004)
const FLAG_LANE_MASK = UInt16(0x0030)
const FLAG_PRIO_MASK = UInt16(0x00C0)
const FLAG_NO_COALESCE = UInt16(0x0100)
const FLAG_INTERNAL_WORKER = UInt16(0x0200)
const FLAG_SOLO_PARALLEL = UInt16(0x0400)

"""
    IPCFrame

Binary `FRDIPC` message frame supporting both v2 (16-byte big-endian header) and
v3 (24-byte big-endian header with 64-bit `stream_id` and `deadline_ms`) with
bounded payload (`<= 64 MiB`).
"""
struct IPCFrame
    msg_type::UInt8
    flags::UInt16
    req_id::UInt32
    payload::Vector{UInt8}
    version::UInt8
    stream_id::UInt64
    deadline_ms::UInt32
end

function IPCFrame(
    msg_type::UInt8,
    flags::UInt16,
    req_id::UInt32,
    payload::Vector{UInt8},
)
    return IPCFrame(
        msg_type,
        flags,
        req_id,
        payload,
        FRDIPC_VERSION,
        UInt64(req_id),
        UInt32(0),
    )
end

function IPCFrame(
    msg_type::UInt8,
    payload::AbstractVector{UInt8} = UInt8[];
    flags::Integer = UInt16(0),
    req_id::Integer = UInt32(0),
    version::Integer = FRDIPC_VERSION,
    stream_id::Union{Nothing,Integer} = nothing,
    deadline_ms::Integer = UInt32(0),
)
    req_u32 = UInt32(req_id)
    sid_u64 = stream_id === nothing ? UInt64(req_u32) : UInt64(stream_id)
    eff_req = (req_u32 == UInt32(0) && stream_id !== nothing) ?
        UInt32(sid_u64 & UInt64(0xffffffff)) : req_u32
    return IPCFrame(
        msg_type,
        UInt16(flags),
        eff_req,
        Vector{UInt8}(payload),
        UInt8(version),
        sid_u64,
        UInt32(deadline_ms),
    )
end

function IPCFrame(
    msg_type::UInt8,
    payload::AbstractString;
    flags::Integer = UInt16(0),
    req_id::Integer = UInt32(0),
    version::Integer = FRDIPC_VERSION,
    stream_id::Union{Nothing,Integer} = nothing,
    deadline_ms::Integer = UInt32(0),
)
    return IPCFrame(
        msg_type,
        Vector{UInt8}(codeunits(String(payload)));
        flags = flags,
        req_id = req_id,
        version = version,
        stream_id = stream_id,
        deadline_ms = deadline_ms,
    )
end

function _encode_u16_be!(buf::AbstractVector{UInt8}, offset::Int, v::UInt16)::Nothing
    buf[offset] = UInt8((v >> 8) & 0xff)
    buf[offset + 1] = UInt8(v & 0xff)
    return nothing
end

function _encode_u32_be!(buf::AbstractVector{UInt8}, offset::Int, v::UInt32)::Nothing
    buf[offset] = UInt8((v >> 24) & 0xff)
    buf[offset + 1] = UInt8((v >> 16) & 0xff)
    buf[offset + 2] = UInt8((v >> 8) & 0xff)
    buf[offset + 3] = UInt8(v & 0xff)
    return nothing
end

function _encode_u64_be!(buf::AbstractVector{UInt8}, offset::Int, v::UInt64)::Nothing
    buf[offset] = UInt8((v >> 56) & 0xff)
    buf[offset + 1] = UInt8((v >> 48) & 0xff)
    buf[offset + 2] = UInt8((v >> 40) & 0xff)
    buf[offset + 3] = UInt8((v >> 32) & 0xff)
    buf[offset + 4] = UInt8((v >> 24) & 0xff)
    buf[offset + 5] = UInt8((v >> 16) & 0xff)
    buf[offset + 6] = UInt8((v >> 8) & 0xff)
    buf[offset + 7] = UInt8(v & 0xff)
    return nothing
end

function _decode_u16_be(buf::AbstractVector{UInt8}, offset::Int)::UInt16
    return (UInt16(buf[offset]) << 8) | UInt16(buf[offset + 1])
end

function _decode_u32_be(buf::AbstractVector{UInt8}, offset::Int)::UInt32
    return (UInt32(buf[offset]) << 24) |
           (UInt32(buf[offset + 1]) << 16) |
           (UInt32(buf[offset + 2]) << 8) |
           UInt32(buf[offset + 3])
end

function _decode_u64_be(buf::AbstractVector{UInt8}, offset::Int)::UInt64
    return (UInt64(buf[offset]) << 56) |
           (UInt64(buf[offset + 1]) << 48) |
           (UInt64(buf[offset + 2]) << 40) |
           (UInt64(buf[offset + 3]) << 32) |
           (UInt64(buf[offset + 4]) << 24) |
           (UInt64(buf[offset + 5]) << 16) |
           (UInt64(buf[offset + 6]) << 8) |
           UInt64(buf[offset + 7])
end

function _read_exact!(io::IO, buf::AbstractVector{UInt8})::Int
    total = length(buf)
    got = 0
    while got < total
        eof(io) && break
        n = readbytes!(io, view(buf, (got + 1):total), total - got)
        n == 0 && break
        got += n
    end
    return got
end

"""
    write_frame(io::IO, frame::IPCFrame) -> Nothing

Serialize `frame` with its big-endian `FRDIPC` header (24-byte v3 when
`frame.version == FRDIPC_VERSION_3`, otherwise 16-byte v2) to `io` and flush.
"""
function write_frame(io::IO, frame::IPCFrame)::Nothing
    plen = length(frame.payload)
    if plen > FRDIPC_MAX_PAYLOAD
        throw(FrdcError(
            "env/ipc-payload-too-large",
            "FRDIPC payload size $(plen) bytes exceeds maximum $(FRDIPC_MAX_PAYLOAD) bytes.";
            exit_code = 6,
            retryable = false,
            expected = "<= $(FRDIPC_MAX_PAYLOAD)",
            got = string(plen),
        ))
    end
    if frame.version == FRDIPC_VERSION_3
        hdr = Memory{UInt8}(undef, FRDIPC_HEADER_V3_SIZE)
        _encode_u32_be!(hdr, 1, FRDIPC_MAGIC)
        hdr[5] = FRDIPC_VERSION_3
        hdr[6] = frame.msg_type
        _encode_u16_be!(hdr, 7, frame.flags)
        _encode_u64_be!(hdr, 9, frame.stream_id)
        _encode_u32_be!(hdr, 17, frame.deadline_ms)
        _encode_u32_be!(hdr, 21, UInt32(plen))
        write(io, hdr)
    else
        hdr = Memory{UInt8}(undef, FRDIPC_HEADER_SIZE)
        _encode_u32_be!(hdr, 1, FRDIPC_MAGIC)
        hdr[5] = FRDIPC_VERSION
        hdr[6] = frame.msg_type
        _encode_u16_be!(hdr, 7, frame.flags)
        _encode_u32_be!(hdr, 9, frame.req_id)
        _encode_u32_be!(hdr, 13, UInt32(plen))
        write(io, hdr)
    end
    if plen > 0
        write(io, frame.payload)
    end
    flush(io)
    return nothing
end

function _read_payload(io::IO, plen::Int)::Vector{UInt8}
    plen == 0 && return UInt8[]
    if plen <= FRDIPC_CHUNKED_THRESHOLD
        payload = Vector{UInt8}(undef, plen)
        got = _read_exact!(io, payload)
        if got < plen
            throw(FrdcError(
                "env/ipc-truncated",
                "Truncated FRDIPC payload ($(got)/$(plen) bytes).";
                exit_code = 6,
                retryable = true,
            ))
        end
        return payload
    end

    buf = IOBuffer()
    chunk = Vector{UInt8}(undef, FRDIPC_READ_CHUNK_SIZE)
    got = 0
    while got < plen
        want = min(FRDIPC_READ_CHUNK_SIZE, plen - got)
        n = _read_exact!(io, view(chunk, 1:want))
        if n > 0
            write(buf, view(chunk, 1:n))
            got += n
        end
        if n < want
            throw(FrdcError(
                "env/ipc-truncated",
                "Truncated FRDIPC payload ($(got)/$(plen) bytes).";
                exit_code = 6,
                retryable = true,
            ))
        end
    end
    return take!(buf)
end

"""
    read_frame(io::IO) -> Union{Nothing,IPCFrame}

Read one big-endian `FRDIPC` v2 (16-byte header) or v3 (24-byte header) frame
from `io`. Returns `nothing` on clean EOF before any header bytes are read;
throws `FrdcError("env/ipc-*", ...)` on framing corruption or oversized payloads.
"""
function read_frame(io::IO)::Union{Nothing,IPCFrame}
    hdr = Memory{UInt8}(undef, FRDIPC_HEADER_SIZE)
    nread = _read_exact!(io, hdr)
    nread == 0 && return nothing
    if nread < FRDIPC_HEADER_SIZE
        throw(FrdcError(
            "env/ipc-truncated",
            "Truncated FRDIPC header ($(nread)/$(FRDIPC_HEADER_SIZE) bytes).";
            exit_code = 6,
            retryable = true,
        ))
    end

    magic = _decode_u32_be(hdr, 1)
    if magic != FRDIPC_MAGIC
        throw(FrdcError(
            "env/ipc-bad-magic",
            "Invalid FRDIPC magic 0x$(string(magic; base=16, pad=8)).";
            exit_code = 6,
            retryable = false,
            expected = "0x$(string(FRDIPC_MAGIC; base=16, pad=8))",
            got = "0x$(string(magic; base=16, pad=8))",
        ))
    end

    version = hdr[5]
    msg_type = hdr[6]
    flags = _decode_u16_be(hdr, 7)

    local req_id::UInt32
    local stream_id::UInt64
    local deadline_ms::UInt32
    local plen::Int

    if version == FRDIPC_VERSION
        req_id = _decode_u32_be(hdr, 9)
        stream_id = UInt64(req_id)
        deadline_ms = UInt32(0)
        plen = Int(_decode_u32_be(hdr, 13))
    elseif version == FRDIPC_VERSION_3
        tail_len = FRDIPC_HEADER_V3_SIZE - FRDIPC_HEADER_SIZE
        hdr_tail = Memory{UInt8}(undef, tail_len)
        ntail = _read_exact!(io, hdr_tail)
        if ntail < tail_len
            throw(FrdcError(
                "env/ipc-truncated",
                "Truncated FRDIPC v3 header ($(FRDIPC_HEADER_SIZE + ntail)/$(FRDIPC_HEADER_V3_SIZE) bytes).";
                exit_code = 6,
                retryable = true,
            ))
        end
        stream_id = _decode_u64_be(hdr, 9)
        deadline_ms = _decode_u32_be(hdr_tail, 1)
        plen = Int(_decode_u32_be(hdr_tail, 5))
        req_id = UInt32(stream_id & UInt64(0xffffffff))
    else
        throw(FrdcError(
            "env/ipc-bad-version",
            "Unsupported FRDIPC protocol version $(Int(version)).";
            exit_code = 6,
            retryable = false,
            expected = "2 or 3",
            got = string(Int(version)),
        ))
    end

    if plen > FRDIPC_MAX_PAYLOAD
        throw(FrdcError(
            "env/ipc-payload-too-large",
            "FRDIPC payload length $(plen) exceeds maximum $(FRDIPC_MAX_PAYLOAD) bytes.";
            exit_code = 6,
            retryable = false,
            expected = "<= $(FRDIPC_MAX_PAYLOAD)",
            got = string(plen),
        ))
    end

    payload = _read_payload(io, plen)

    return IPCFrame(msg_type, flags, req_id, payload, version, stream_id, deadline_ms)
end
