# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const FRDIPC_MAGIC = UInt32(0x46524432)
const FRDIPC_VERSION = UInt8(2)
const FRDIPC_HEADER_SIZE = 16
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
const MSG_PROGRESS = UInt8(0x0E)

"""
    IPCFrame

Binary `FRDIPC v2` message frame with 16-byte big-endian network-byte-order header
and bounded payload (`<= 64 MiB`).
"""
struct IPCFrame
    msg_type::UInt8
    flags::UInt16
    req_id::UInt32
    payload::Vector{UInt8}
end

function IPCFrame(
    msg_type::UInt8,
    payload::AbstractVector{UInt8} = UInt8[];
    flags::UInt16 = UInt16(0),
    req_id::UInt32 = UInt32(0),
)
    return IPCFrame(msg_type, flags, req_id, Vector{UInt8}(payload))
end

function IPCFrame(
    msg_type::UInt8,
    payload::AbstractString;
    flags::UInt16 = UInt16(0),
    req_id::UInt32 = UInt32(0),
)
    return IPCFrame(msg_type, flags, req_id, Vector{UInt8}(codeunits(String(payload))))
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

function _decode_u16_be(buf::AbstractVector{UInt8}, offset::Int)::UInt16
    return (UInt16(buf[offset]) << 8) | UInt16(buf[offset + 1])
end

function _decode_u32_be(buf::AbstractVector{UInt8}, offset::Int)::UInt32
    return (UInt32(buf[offset]) << 24) |
           (UInt32(buf[offset + 1]) << 16) |
           (UInt32(buf[offset + 2]) << 8) |
           UInt32(buf[offset + 3])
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

Serialize `frame` with its 16-byte big-endian `FRDIPC v2` header to `io` and flush.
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
    hdr = Memory{UInt8}(undef, FRDIPC_HEADER_SIZE)
    _encode_u32_be!(hdr, 1, FRDIPC_MAGIC)
    hdr[5] = FRDIPC_VERSION
    hdr[6] = frame.msg_type
    _encode_u16_be!(hdr, 7, frame.flags)
    _encode_u32_be!(hdr, 9, frame.req_id)
    _encode_u32_be!(hdr, 13, UInt32(plen))
    write(io, hdr)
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

Read one big-endian `FRDIPC v2` frame from `io`. Returns `nothing` on clean EOF
before any header bytes are read; throws `FrdcError("env/ipc-*", ...)` on framing
corruption or oversized payloads.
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
    if version != FRDIPC_VERSION
        throw(FrdcError(
            "env/ipc-bad-version",
            "Unsupported FRDIPC protocol version $(Int(version)).";
            exit_code = 6,
            retryable = false,
            expected = string(Int(FRDIPC_VERSION)),
            got = string(Int(version)),
        ))
    end

    msg_type = hdr[6]
    flags = _decode_u16_be(hdr, 7)
    req_id = _decode_u32_be(hdr, 9)
    plen = Int(_decode_u32_be(hdr, 13))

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

    return IPCFrame(msg_type, flags, req_id, payload)
end
