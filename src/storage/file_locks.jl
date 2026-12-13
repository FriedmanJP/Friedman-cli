# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _FILE_RW_STRIPE_COUNT = 256

mutable struct _StripeRWLock
    lock::ReentrantLock
    cond::Threads.Condition
    readers::Int
    writer::Bool
    writers_waiting::Int
end

function _StripeRWLock()
    lk = ReentrantLock()
    return _StripeRWLock(lk, Threads.Condition(lk), 0, false, 0)
end

const _FILE_RW_STRIPES = ntuple(_ -> _StripeRWLock(), _FILE_RW_STRIPE_COUNT)

_canonical_lock_key(path::AbstractString)::String = normpath(abspath(String(path)))

_rw_stripe_for(path::AbstractString)::_StripeRWLock =
    _FILE_RW_STRIPES[mod1(hash(_canonical_lock_key(path)), _FILE_RW_STRIPE_COUNT)]

function _rw_acquire_read!(rw::_StripeRWLock)::Nothing
    lock(rw.lock) do
        while rw.writer || rw.writers_waiting > 0
            wait(rw.cond)
        end
        rw.readers += 1
    end
    return nothing
end

function _rw_release_read!(rw::_StripeRWLock)::Nothing
    lock(rw.lock) do
        rw.readers -= 1
        rw.readers == 0 && notify(rw.cond; all = true)
    end
    return nothing
end

function _rw_acquire_write!(rw::_StripeRWLock)::Nothing
    lock(rw.lock) do
        rw.writers_waiting += 1
        try
            while rw.writer || rw.readers > 0
                wait(rw.cond)
            end
        catch
            rw.writers_waiting -= 1
            if rw.writers_waiting == 0 && !rw.writer
                notify(rw.cond; all = true)
            end
            rethrow()
        end
        rw.writers_waiting -= 1
        rw.writer = true
    end
    return nothing
end

function _rw_release_write!(rw::_StripeRWLock)::Nothing
    lock(rw.lock) do
        rw.writer = false
        notify(rw.cond; all = true)
    end
    return nothing
end

const _LOCK_SH = Cint(1)
const _LOCK_EX = Cint(2)
const _LOCK_NB = Cint(4)
const _LOCK_UN = Cint(8)

const _WIN_GENERIC_RW = UInt32(0x80000000) | UInt32(0x40000000)
const _WIN_FILE_SHARE_ALL = UInt32(0x00000007)
const _WIN_OPEN_ALWAYS = UInt32(4)
const _WIN_FILE_ATTRIBUTE_NORMAL = UInt32(0x00000080)
const _WIN_INVALID_HANDLE_VALUE = Ptr{Cvoid}(typemax(UInt))
const _WIN_LOCKFILE_FAIL_IMMEDIATELY = UInt32(0x00000001)
const _WIN_LOCKFILE_EXCLUSIVE_LOCK = UInt32(0x00000002)
const _WIN_MOVEFILE_REPLACE_FLAGS = UInt32(0x00000009)
const _WIN_ERROR_PATH_NOT_FOUND = UInt32(3)
const _WIN_ERROR_ACCESS_DENIED = UInt32(5)
const _WIN_ERROR_SHARING_VIOLATION = UInt32(32)
const _WIN_ERROR_LOCK_VIOLATION = UInt32(33)

struct _WinOverlapped
    internal::UInt
    internal_high::UInt
    offset::UInt32
    offset_high::UInt32
    h_event::Ptr{Cvoid}
end

_win_overlapped_ref() = Ref(_WinOverlapped(UInt(0), UInt(0), UInt32(0), UInt32(0), C_NULL))

function _lock_user_tag()::String
    @static if Sys.iswindows()
        raw = strip(get(ENV, "USERNAME", ""))
    else
        raw = strip(get(ENV, "USER", ""))
        if isempty(raw)
            raw = strip(get(ENV, "LOGNAME", ""))
            isempty(raw) && (raw = string(ccall(:getuid, Cuint, ())))
        end
    end
    cleaned = replace(raw, r"[^A-Za-z0-9_-]" => "_")
    return isempty(cleaned) ? "user" : first(cleaned, 24)
end

function _mkpath_private(dir::String)::Nothing
    if !isdir(dir)
        mkpath(dir; mode = 0o700)
        try chmod(dir, 0o700) catch; end
    end
    return nothing
end

@static if !Sys.iswindows()
    _posix_dir_writable(dir::String)::Bool =
        isdir(dir) && ccall(:access, Cint, (Cstring, Cint), dir, Cint(3)) == 0
end

function _ensure_lock_dir()::String
    @static if Sys.iswindows()
        local_app = strip(get(ENV, "LOCALAPPDATA", ""))
        if !isempty(local_app)
            cand = joinpath(local_app, "frdc", "locks")
            try
                isdir(cand) || mkpath(cand)
                isdir(cand) && return cand
            catch; end
        end
        fallback = joinpath(tempdir(), "frdc", "locks")
        isdir(fallback) || mkpath(fallback)
        return fallback
    else
        xdg = strip(get(ENV, "XDG_RUNTIME_DIR", ""))
        if !isempty(xdg)
            cand = joinpath(xdg, "frdc-locks")
            try
                _mkpath_private(cand)
                _posix_dir_writable(cand) && return cand
            catch; end
        end
        fallback = joinpath(tempdir(), "frdc-locks-" * _lock_user_tag())
        _mkpath_private(fallback)
        return fallback
    end
end

function _sidecar_lock_path(path::AbstractString)::String
    digest = bytes2hex(SHA.sha256(Vector{UInt8}(codeunits(_canonical_lock_key(path)))))
    return joinpath(_ensure_lock_dir(), first(digest, 24) * ".lock")
end

@static if Sys.iswindows()
    function _create_win32_sidecar_handle(sidecar::String)::Ptr{Cvoid}
        return ccall(
            (:CreateFileW, "kernel32"), stdcall, Ptr{Cvoid},
            (Cwstring, UInt32, UInt32, Ptr{Cvoid}, UInt32, UInt32, Ptr{Cvoid}),
            sidecar, _WIN_GENERIC_RW, _WIN_FILE_SHARE_ALL,
            C_NULL, _WIN_OPEN_ALWAYS, _WIN_FILE_ATTRIBUTE_NORMAL, C_NULL,
        )
    end

    function _open_sidecar_win32(sidecar::String)::Ptr{Cvoid}
        handle = _create_win32_sidecar_handle(sidecar)
        if handle == _WIN_INVALID_HANDLE_VALUE
            err = Libc.GetLastError()
            if err == _WIN_ERROR_PATH_NOT_FOUND
                mkpath(dirname(sidecar))
                handle = _create_win32_sidecar_handle(sidecar)
                handle == _WIN_INVALID_HANDLE_VALUE && Base.windowserror("CreateFileW", Libc.GetLastError())
                return handle
            end
            Base.windowserror("CreateFileW", err)
        end
        return handle
    end

    function _win32_lockfile_acquire!(handle::Ptr{Cvoid}, flags::UInt32)::Nothing
        delay = 0.0005
        while true
            ok = ccall(
                (:LockFileEx, "kernel32"), stdcall, Cint,
                (Ptr{Cvoid}, UInt32, UInt32, UInt32, UInt32, Ref{_WinOverlapped}),
                handle, flags | _WIN_LOCKFILE_FAIL_IMMEDIATELY, UInt32(0), UInt32(1), UInt32(0), _win_overlapped_ref(),
            )
            ok != 0 && return nothing
            err = Libc.GetLastError()
            if err == _WIN_ERROR_LOCK_VIOLATION
                sleep(delay)
                delay = min(delay * 2.0, 0.01)
                continue
            end
            Base.windowserror("LockFileEx", err)
        end
    end

    function _with_win32_sidecar_lock(f::Function, sidecar::String, exclusive::Bool)
        handle = _open_sidecar_win32(sidecar)
        flags = exclusive ? _WIN_LOCKFILE_EXCLUSIVE_LOCK : UInt32(0)
        locked = false
        try
            _win32_lockfile_acquire!(handle, flags)
            locked = true
            return f()
        finally
            if locked
                ccall(
                    (:UnlockFileEx, "kernel32"), stdcall, Cint,
                    (Ptr{Cvoid}, UInt32, UInt32, UInt32, Ref{_WinOverlapped}),
                    handle, UInt32(0), UInt32(1), UInt32(0), _win_overlapped_ref(),
                )
            end
            ccall((:CloseHandle, "kernel32"), stdcall, Cint, (Ptr{Cvoid},), handle)
        end
    end

    _with_sidecar_lock(f::Function, path::AbstractString, exclusive::Bool) =
        _with_win32_sidecar_lock(f, _sidecar_lock_path(path), exclusive)
else
    function _open_sidecar_posix(sidecar::String)::IOStream
        try
            return open(sidecar, "a+")
        catch ex
            if ex isa SystemError
                _mkpath_private(dirname(sidecar))
                return open(sidecar, "a+")
            end
            rethrow()
        end
    end

    function _posix_flock_acquire!(rawfd, op::Cint)::Nothing
        delay = 0.0005
        while true
            rc = ccall(:flock, Cint, (Cint, Cint), rawfd, op | _LOCK_NB)
            rc == 0 && return nothing
            err = Libc.errno()
            if err == Libc.EINTR
                continue
            elseif err == Libc.EAGAIN
                sleep(delay)
                delay = min(delay * 2.0, 0.01)
                continue
            end
            throw(SystemError("flock", err))
        end
    end

    function _with_posix_sidecar_lock(f::Function, sidecar::String, exclusive::Bool)
        existed = isfile(sidecar)
        io = _open_sidecar_posix(sidecar)
        !existed && try chmod(sidecar, 0o600) catch; end
        rawfd = Base.fd(io)
        op = exclusive ? _LOCK_EX : _LOCK_SH
        locked = false
        try
            _posix_flock_acquire!(rawfd, op)
            locked = true
            return f()
        finally
            if locked
                while true
                    rc = ccall(:flock, Cint, (Cint, Cint), rawfd, _LOCK_UN)
                    (rc == 0 || Libc.errno() != Libc.EINTR) && break
                end
            end
            close(io)
        end
    end

    _with_sidecar_lock(f::Function, path::AbstractString, exclusive::Bool) =
        _with_posix_sidecar_lock(f, _sidecar_lock_path(path), exclusive)
end

"""
    _with_file_read_lock(f, path)

Execute `f()` under a shared in-process striped RWLock and cross-process OS sidecar lock.
"""
function _with_file_read_lock(f::Function, path::AbstractString)
    stripe = _rw_stripe_for(path)
    _rw_acquire_read!(stripe)
    try
        return _with_sidecar_lock(f, path, false)
    finally
        _rw_release_read!(stripe)
    end
end

"""
    _with_file_write_lock(f, path)

Execute `f()` under an exclusive in-process striped RWLock and cross-process OS sidecar lock.
"""
function _with_file_write_lock(f::Function, path::AbstractString)
    stripe = _rw_stripe_for(path)
    _rw_acquire_write!(stripe)
    try
        return _with_sidecar_lock(f, path, true)
    finally
        _rw_release_write!(stripe)
    end
end

"""
    _atomic_replace(src::AbstractString, dst::AbstractString; max_tries::Int=8) -> String

Atomically replace `dst` with `src` via POSIX `rename(2)` or Win32 `MoveFileExW`.
"""
function _atomic_replace(src::AbstractString, dst::AbstractString; max_tries::Int = 8)::String
    s, d = String(src), String(dst)
    @static if Sys.iswindows()
        tries = max(1, max_tries)
        for attempt in 1:tries
            ok = ccall(
                (:MoveFileExW, "kernel32"), stdcall, Cint,
                (Cwstring, Cwstring, UInt32), s, d, _WIN_MOVEFILE_REPLACE_FLAGS,
            )
            ok != 0 && return d
            err = Libc.GetLastError()
            if (err == _WIN_ERROR_SHARING_VIOLATION || err == _WIN_ERROR_ACCESS_DENIED) && attempt < tries
                sleep(0.01 * Float64(1 << min(attempt - 1, 5)))
                continue
            end
            Base.windowserror("MoveFileExW", err)
        end
        return d
    else
        rc = ccall(:rename, Cint, (Cstring, Cstring), s, d)
        rc == 0 || throw(SystemError("rename", Libc.errno()))
        return d
    end
end

_with_path_lock(f::Function, path::AbstractString) = _with_file_write_lock(f, path)
_atomic_mv_retry(src::AbstractString, dst::AbstractString; max_tries::Int = 8)::String =
    _atomic_replace(src, dst; max_tries = max_tries)
