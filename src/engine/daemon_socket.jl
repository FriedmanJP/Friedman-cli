# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Active socket probe helpers for standalone daemon startup (extracted from daemon.jl).

function _daemon_socket_active(sock_path::AbstractString)::Bool
    s = String(sock_path)
    if !Sys.iswindows() && !ispath(s)
        return false
    end
    local conn
    try
        conn = Sockets.connect(s)
        try
            close(conn)
        catch
        end
        return true
    catch
        return false
    end
end

function _guard_daemon_socket_available(sock_path::AbstractString)::Nothing
    if _daemon_socket_active(sock_path)
        throw(FrdcError(
            "env/daemon-already-running",
            "Another daemon or Overwatch broker is already listening on '$(sock_path)'.";
            exit_code = 6,
            retryable = false,
            field = "socket",
            got = String(sock_path),
            fix_hint = "Use 'frdc daemon status' to inspect it, 'frdc daemon restart' to replace it, or pass a distinct --socket path.",
            schema_ref = "frdc://schema/daemon.start",
        ))
    end
    return nothing
end
