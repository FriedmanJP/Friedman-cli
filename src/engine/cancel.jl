# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
    CancellationToken

Lock-free checked, race-free cooperative cancellation token with an atomic flag,
synchronized reason string (`Base.Lockable{String,ReentrantLock}`), and optional
monotonic deadline in nanoseconds.
"""
mutable struct CancellationToken
    @atomic cancelled::Bool
    reason::Base.Lockable{String,ReentrantLock}
    deadline_ns::UInt64
end

function CancellationToken(; timeout_ms::Int = 0)
    dl = timeout_ms > 0 ? (time_ns() + UInt64(timeout_ms) * UInt64(1_000_000)) : UInt64(0)
    return CancellationToken(false, Base.Lockable("", ReentrantLock()), dl)
end

"""
    cancel!(tok::CancellationToken, reason::AbstractString="cancelled") -> Nothing

Mark `tok` cancelled and record the first cancellation reason atomically.
"""
function cancel!(tok::CancellationToken, reason::AbstractString = "cancelled")::Nothing
    lock(tok.reason) do _
        if !(@atomic :acquire tok.cancelled)
            tok.reason = Base.Lockable(String(reason), tok.reason.lock)
            @atomic :release tok.cancelled = true
        end
    end
    return nothing
end

"""
    cancel_reason(tok::CancellationToken) -> String

Return the synchronized cancellation reason string (empty string if not cancelled).
"""
function cancel_reason(tok::CancellationToken)::String
    return lock(tok.reason) do _
        return tok.reason[]
    end
end

"""
    is_cancelled(tok::CancellationToken) -> Bool

Check whether `tok` has been cancelled or its optional deadline has elapsed.
"""
function is_cancelled(tok::CancellationToken)::Bool
    (@atomic :acquire tok.cancelled) && return true
    if tok.deadline_ns != UInt64(0) && time_ns() >= tok.deadline_ns
        cancel!(tok, "request deadline exceeded")
        return true
    end
    return false
end

"""
    check_cancelled!(tok::CancellationToken) -> Nothing

Throw `FrdcError("env/cancelled", ...; exit_code=6)` if `tok` is cancelled.
"""
function check_cancelled!(tok::CancellationToken)::Nothing
    is_cancelled(tok) || return nothing
    msg = cancel_reason(tok)
    isempty(msg) && (msg = "request cancelled")
    throw(FrdcError(
        "env/cancelled",
        msg;
        exit_code = 6,
        retryable = true,
        fix_hint = "Retry the request or increase the cancellation timeout.",
    ))
end
