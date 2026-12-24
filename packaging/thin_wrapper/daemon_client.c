/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#if defined(__APPLE__)
#  ifndef _DARWIN_C_SOURCE
#    define _DARWIN_C_SOURCE
#  endif
#elif !defined(_WIN32)
#  ifndef _POSIX_C_SOURCE
#    define _POSIX_C_SOURCE 200809L
#  endif
#  ifndef _DEFAULT_SOURCE
#    define _DEFAULT_SOURCE
#  endif
#endif

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#  ifndef _WIN32_WINNT
#    define _WIN32_WINNT 0x0601
#  endif
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  include <windows.h>
#  include <sddl.h>
#  include <direct.h>
#else
#  include <fcntl.h>
#  include <signal.h>
#  include <sys/file.h>
#  include <sys/socket.h>
#  include <sys/stat.h>
#  include <sys/un.h>
#  include <sys/wait.h>
#  include <time.h>
#  include <unistd.h>
#endif

#include "frdc_thin.h"

static int g_overwatch_disabled = 0;

static int ipc_env_is_truthy(const char *val) {
    if (!val) return 0;
    while (*val == ' ' || *val == '\t' || *val == '\r' || *val == '\n') val++;
    if (*val == '\0') return 0;
    if (strcmp(val, "1") == 0) return 1;
    char low[16];
    size_t i = 0;
    while (val[i] != '\0' && i + 1 < sizeof(low)) {
        low[i] = (char)tolower((unsigned char)val[i]);
        i++;
    }
    low[i] = '\0';
    return (strcmp(low, "true") == 0 || strcmp(low, "yes") == 0 || strcmp(low, "on") == 0);
}

static int ipc_env_is_falsy(const char *val) {
    if (!val) return 0;
    while (*val == ' ' || *val == '\t' || *val == '\r' || *val == '\n') val++;
    if (*val == '\0') return 0;
    if (strcmp(val, "0") == 0) return 1;
    char low[16];
    size_t i = 0;
    while (val[i] != '\0' && i + 1 < sizeof(low)) {
        low[i] = (char)tolower((unsigned char)val[i]);
        i++;
    }
    low[i] = '\0';
    return (strcmp(low, "false") == 0 || strcmp(low, "off") == 0 || strcmp(low, "no") == 0);
}

void frdc_set_overwatch_disabled(int disabled) {
    g_overwatch_disabled = disabled ? 1 : 0;
}

int frdc_overwatch_enabled(void) {
    if (g_overwatch_disabled) return 0;
    const char *env = getenv("FRDC_OVERWATCH");
    if (!env || env[0] == '\0') return 1;
    return ipc_env_is_falsy(env) ? 0 : 1;
}

static int ipc_autostart_blocked_by_env(void) {
    return ipc_env_is_truthy(getenv("FRDC_NO_AUTOSTART"));
}

static unsigned int ipc_start_timeout_ms(void) {
    const char *raw = getenv("FRDC_DAEMON_START_TIMEOUT_MS");
    if (raw && raw[0] != '\0') {
        char *endp = NULL;
        unsigned long v = strtoul(raw, &endp, 10);
        if (endp && *endp == '\0' && v >= 100UL && v <= 120000UL) {
            return (unsigned int)v;
        }
    }
    return 15000U;
}

static void ipc_sanitized_user_tag(char *out, size_t cap) {
#ifdef _WIN32
    const char *raw = getenv("USERNAME");
#else
    const char *raw = getenv("USER");
#endif
    if (!raw || raw[0] == '\0') {
        snprintf(out, cap, "user");
        return;
    }
    size_t w = 0;
    for (size_t i = 0; raw[i] != '\0' && w < 16U && w + 1 < cap; i++) {
        unsigned char c = (unsigned char)raw[i];
        if (isalnum(c) || c == '_' || c == '-') {
            out[w++] = (char)c;
        } else {
            out[w++] = '_';
        }
    }
    if (w == 0) {
        snprintf(out, cap, "user");
    } else {
        out[w] = '\0';
    }
}

static void ipc_trim_copy(const char *src, char *dst, size_t cap) {
    if (!src || cap == 0) {
        if (cap > 0) dst[0] = '\0';
        return;
    }
    while (*src == ' ' || *src == '\t' || *src == '\r' || *src == '\n') src++;
    size_t len = strlen(src);
    while (len > 0 && (src[len - 1] == ' ' || src[len - 1] == '\t' ||
                       src[len - 1] == '\r' || src[len - 1] == '\n')) {
        len--;
    }
    if (len >= cap) len = cap - 1;
    memcpy(dst, src, len);
    dst[len] = '\0';
}

int frdc_resolve_socket_path(const char *override_sock, char *out, size_t cap) {
    if (!out || cap < 32U) return -1;
    out[0] = '\0';

    if (override_sock) {
        ipc_trim_copy(override_sock, out, cap);
        if (out[0] != '\0') return 0;
    }

    const char *env_sock = getenv("FRDC_SOCKET");
    if (env_sock) {
        ipc_trim_copy(env_sock, out, cap);
        if (out[0] != '\0') return 0;
    }

    char user[32];
    ipc_sanitized_user_tag(user, sizeof(user));

#ifdef _WIN32
    int n = snprintf(out, cap, "\\\\.\\pipe\\frdc-v2-%s", user);
    return (n > 0 && (size_t)n < cap) ? 0 : -1;
#else
    const char *tmp = getenv("TMPDIR");
    if (!tmp || tmp[0] == '\0') tmp = "/tmp";
    size_t tlen = strlen(tmp);
    while (tlen > 1 && tmp[tlen - 1] == '/') tlen--;

    char cand[256];
    int n = snprintf(cand, sizeof(cand), "%.*s/frdc-v2-%s.sock", (int)tlen, tmp, user);
    if (n > 0 && (size_t)n <= 100U && (size_t)n < cap) {
        memcpy(out, cand, (size_t)n + 1);
        return 0;
    }

    char short_user[16];
    snprintf(short_user, sizeof(short_user), "%.12s", user);
    n = snprintf(out, cap, "/tmp/frdc-v2-%s.sock", short_user);
    return (n > 0 && (size_t)n < cap) ? 0 : -1;
#endif
}

void frdc_ipc_frame_free(frdc_ipc_frame_t *frame) {
    if (!frame) return;
    free(frame->payload);
    frame->payload = NULL;
    frame->payload_len = 0;
}

void frdc_ipc_encode_header(
    uint8_t hdr[FRDIPC_HEADER_SIZE],
    uint8_t msg_type,
    uint16_t flags,
    uint32_t req_id,
    uint32_t payload_len)
{
    frdc_wr_u32_be(hdr + 0, FRDIPC_MAGIC);
    hdr[4] = (uint8_t)FRDIPC_VERSION;
    hdr[5] = msg_type;
    frdc_wr_u16_be(hdr + 6, flags);
    frdc_wr_u32_be(hdr + 8, req_id);
    frdc_wr_u32_be(hdr + 12, payload_len);
}

int frdc_ipc_decode_header(
    const uint8_t hdr[FRDIPC_HEADER_SIZE],
    frdc_ipc_frame_t *out,
    char *err_buf,
    size_t err_cap)
{
    uint32_t magic = frdc_rd_u32_be(hdr + 0);
    if (magic != FRDIPC_MAGIC) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Invalid FRDIPC magic 0x%08x", (unsigned int)magic);
        }
        return -1;
    }
    if (hdr[4] != (uint8_t)FRDIPC_VERSION) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unsupported FRDIPC version %u", (unsigned int)hdr[4]);
        }
        return -1;
    }
    uint32_t plen = frdc_rd_u32_be(hdr + 12);
    if (plen > FRDIPC_MAX_PAYLOAD) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "FRDIPC payload length %u exceeds limit", (unsigned int)plen);
        }
        return -1;
    }
    out->version = (uint8_t)FRDIPC_VERSION;
    out->msg_type = hdr[5];
    out->flags = frdc_rd_u16_be(hdr + 6);
    out->req_id = frdc_rd_u32_be(hdr + 8);
    out->stream_id = (uint64_t)out->req_id;
    out->deadline_ms = 0U;
    out->payload_len = plen;
    out->payload = NULL;
    return 0;
}

void frdc_ipc_encode_header_v3(
    uint8_t hdr[FRDIPC_HEADER_V3_SIZE],
    uint8_t msg_type,
    uint16_t flags,
    uint64_t stream_id,
    uint32_t deadline_ms,
    uint32_t payload_len)
{
    frdc_wr_u32_be(hdr + 0, FRDIPC_MAGIC);
    hdr[4] = (uint8_t)FRDIPC_VERSION_3;
    hdr[5] = msg_type;
    frdc_wr_u16_be(hdr + 6, flags);
    frdc_wr_u64_be(hdr + 8, stream_id);
    frdc_wr_u32_be(hdr + 16, deadline_ms);
    frdc_wr_u32_be(hdr + 20, payload_len);
}

int frdc_ipc_decode_header_v3(
    const uint8_t hdr[FRDIPC_HEADER_V3_SIZE],
    frdc_ipc_frame_t *out,
    char *err_buf,
    size_t err_cap)
{
    uint32_t magic = frdc_rd_u32_be(hdr + 0);
    if (magic != FRDIPC_MAGIC) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Invalid FRDIPC magic 0x%08x", (unsigned int)magic);
        }
        return -1;
    }
    if (hdr[4] != (uint8_t)FRDIPC_VERSION_3) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unsupported FRDIPC version %u", (unsigned int)hdr[4]);
        }
        return -1;
    }
    uint32_t plen = frdc_rd_u32_be(hdr + 20);
    if (plen > FRDIPC_MAX_PAYLOAD) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "FRDIPC payload length %u exceeds limit", (unsigned int)plen);
        }
        return -1;
    }
    uint64_t sid = frdc_rd_u64_be(hdr + 8);
    out->version = (uint8_t)FRDIPC_VERSION_3;
    out->msg_type = hdr[5];
    out->flags = frdc_rd_u16_be(hdr + 6);
    out->stream_id = sid;
    out->req_id = (uint32_t)(sid & 0xFFFFFFFFULL);
    out->deadline_ms = frdc_rd_u32_be(hdr + 16);
    out->payload_len = plen;
    out->payload = NULL;
    return 0;
}

#ifdef _WIN32

static int win_utf8_to_wide(const char *s, wchar_t *wout, int wcap) {
    if (!s || !wout || wcap <= 0) return -1;
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, wout, wcap);
    return (n > 0) ? 0 : -1;
}

static HANDLE win_pipe_open(const wchar_t *wpipe) {
    for (int attempt = 0; attempt < 4; attempt++) {
        HANDLE h = CreateFileW(
            wpipe,
            GENERIC_READ | GENERIC_WRITE,
            0,
            NULL,
            OPEN_EXISTING,
            FILE_FLAG_OVERLAPPED,
            NULL);
        if (h != INVALID_HANDLE_VALUE) {
            return h;
        }
        DWORD err = GetLastError();
        if (err == ERROR_PIPE_BUSY) {
            if (!WaitNamedPipeW(wpipe, 2000)) {
                return INVALID_HANDLE_VALUE;
            }
            continue;
        }
        return INVALID_HANDLE_VALUE;
    }
    return INVALID_HANDLE_VALUE;
}

static int win_pipe_write_all(HANDLE h, const uint8_t *buf, size_t len) {
    HANDLE ev = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!ev) return -1;

    size_t sent = 0;
    while (sent < len) {
        DWORD chunk = (len - sent > 65536U) ? 65536U : (DWORD)(len - sent);
        DWORD written = 0;
        OVERLAPPED ov;
        memset(&ov, 0, sizeof(ov));
        ov.hEvent = ev;
        ResetEvent(ev);

        BOOL ok = WriteFile(h, buf + sent, chunk, &written, &ov);
        if (!ok) {
            DWORD err = GetLastError();
            if (err != ERROR_IO_PENDING) {
                CloseHandle(ev);
                return -1;
            }
            if (!GetOverlappedResult(h, &ov, &written, TRUE)) {
                CloseHandle(ev);
                return -1;
            }
        }
        if (written == 0) {
            CloseHandle(ev);
            return -1;
        }
        sent += (size_t)written;
    }
    CloseHandle(ev);
    return 0;
}

static int win_pipe_read_exact(HANDLE h, uint8_t *buf, size_t len) {
    HANDLE ev = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!ev) return -1;

    size_t got = 0;
    while (got < len) {
        DWORD chunk = (len - got > 65536U) ? 65536U : (DWORD)(len - got);
        DWORD nread = 0;
        OVERLAPPED ov;
        memset(&ov, 0, sizeof(ov));
        ov.hEvent = ev;
        ResetEvent(ev);

        BOOL ok = ReadFile(h, buf + got, chunk, &nread, &ov);
        if (!ok) {
            DWORD err = GetLastError();
            if (err != ERROR_IO_PENDING) {
                CloseHandle(ev);
                return -1;
            }
            if (!GetOverlappedResult(h, &ov, &nread, TRUE)) {
                CloseHandle(ev);
                return -1;
            }
        }
        if (nread == 0) {
            CloseHandle(ev);
            return -1;
        }
        got += (size_t)nread;
    }
    CloseHandle(ev);
    return 0;
}

static uint64_t win_fnv1a_64(const char *s) {
    uint64_t h = 0xcbf29ce484222325ULL;
    if (!s) return h;
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        h ^= (uint64_t)(*p);
        h *= 0x00000100000001b3ULL;
    }
    return h;
}

static HANDLE win_create_owner_mutex(const char *sock_path) {
    char user[32];
    ipc_sanitized_user_tag(user, sizeof(user));
    uint64_t h = win_fnv1a_64(sock_path);
    char mname[96];
    snprintf(mname, sizeof(mname), "Local\\frdc-v2-autostart-%s-%016llx",
             user, (unsigned long long)h);
    wchar_t wmname[128];
    if (win_utf8_to_wide(mname, wmname, 128) != 0) return NULL;

    PSECURITY_DESCRIPTOR sd = NULL;
    SECURITY_ATTRIBUTES sa;
    SECURITY_ATTRIBUTES *psa = NULL;

    HANDLE hTok = NULL;
    if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &hTok)) {
        DWORD needed = 0;
        GetTokenInformation(hTok, TokenUser, NULL, 0, &needed);
        if (needed > 0) {
            TOKEN_USER *tu = (TOKEN_USER *)malloc(needed);
            if (tu) {
                if (GetTokenInformation(hTok, TokenUser, tu, needed, &needed)) {
                    LPWSTR sid_str = NULL;
                    if (ConvertSidToStringSidW(tu->User.Sid, &sid_str) && sid_str) {
                        wchar_t sddl[256];
                        int n = _snwprintf(sddl, 256, L"D:(A;;GA;;;%ls)", sid_str);
                        if (n > 0 && n < 256) {
                            if (ConvertStringSecurityDescriptorToSecurityDescriptorW(
                                    sddl, SDDL_REVISION_1, &sd, NULL)) {
                                memset(&sa, 0, sizeof(sa));
                                sa.nLength = sizeof(sa);
                                sa.lpSecurityDescriptor = sd;
                                sa.bInheritHandle = FALSE;
                                psa = &sa;
                            }
                        }
                        LocalFree(sid_str);
                    }
                }
                free(tu);
            }
        }
        CloseHandle(hTok);
    }

    HANDLE hMutex = CreateMutexW(psa, FALSE, wmname);
    if (sd) LocalFree(sd);
    return hMutex;
}

static int win_ends_with_cmd(const char *path) {
    size_t n = strlen(path);
    if (n < 4) return 0;
    const char *ext = path + (n - 4);
    return (tolower((unsigned char)ext[0]) == '.' &&
            ((tolower((unsigned char)ext[1]) == 'c' &&
              tolower((unsigned char)ext[2]) == 'm' &&
              tolower((unsigned char)ext[3]) == 'd') ||
             (tolower((unsigned char)ext[1]) == 'b' &&
              tolower((unsigned char)ext[2]) == 'a' &&
              tolower((unsigned char)ext[3]) == 't')));
}

static const wchar_t *win_resolve_stable_cwd(wchar_t *buf, DWORD cap) {
    if (!buf || cap < 4UL) return NULL;
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", buf, cap);
    if (n > 0UL && n < cap) {
        DWORD attr = GetFileAttributesW(buf);
        if (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) != 0UL) {
            return buf;
        }
    }
    UINT wn = GetWindowsDirectoryW(buf, (UINT)cap);
    if (wn > 0U && wn < (UINT)cap) {
        DWORD attr = GetFileAttributesW(buf);
        if (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY) != 0UL) {
            return buf;
        }
    }
    return NULL;
}

static HANDLE win_connect_or_start_impl(
    const char *sock_path,
    const char *engine_path,
    int allow_autostart,
    int bypass_no_autostart,
    int idle_seconds,
    int soft_rss_mb,
    int hard_rss_mb)
{
    wchar_t wpipe[FRDC_PATH_MAX];
    if (win_utf8_to_wide(sock_path, wpipe, (int)FRDC_PATH_MAX) != 0) {
        return INVALID_HANDLE_VALUE;
    }

    HANDLE h = win_pipe_open(wpipe);
    if (h != INVALID_HANDLE_VALUE) return h;

    if (!allow_autostart || (!bypass_no_autostart && ipc_autostart_blocked_by_env()) ||
        !engine_path || engine_path[0] == '\0') {
        return INVALID_HANDLE_VALUE;
    }

    HANDLE hMutex = win_create_owner_mutex(sock_path);
    if (hMutex) {
        DWORD wr = WaitForSingleObject(hMutex, ipc_start_timeout_ms());
        if (wr != WAIT_OBJECT_0 && wr != WAIT_ABANDONED) {
            CloseHandle(hMutex);
            return INVALID_HANDLE_VALUE;
        }
    }

    h = win_pipe_open(wpipe);
    if (h != INVALID_HANDLE_VALUE) {
        if (hMutex) {
            ReleaseMutex(hMutex);
            CloseHandle(hMutex);
        }
        return h;
    }

    char extra_flags[192];
    extra_flags[0] = '\0';
    size_t eoff = 0U;
    int use_overwatch = 0;
    char self_exe[FRDC_PATH_MAX];
    self_exe[0] = '\0';
    if (frdc_overwatch_enabled() &&
        frdc_get_self_exe_path(self_exe, sizeof(self_exe)) == 0 &&
        self_exe[0] != '\0') {
        use_overwatch = 1;
    }

    if (idle_seconds >= 0 && eoff < sizeof(extra_flags)) {
        int n = snprintf(extra_flags + eoff, sizeof(extra_flags) - eoff,
                         " --idle-seconds %d", idle_seconds);
        if (n > 0 && (size_t)n < sizeof(extra_flags) - eoff) eoff += (size_t)n;
    }
    if (use_overwatch) {
        if (hard_rss_mb > 0 && eoff < sizeof(extra_flags)) {
            int n = snprintf(extra_flags + eoff, sizeof(extra_flags) - eoff,
                             " --memory-limit-mb %d", hard_rss_mb);
            if (n > 0 && (size_t)n < sizeof(extra_flags) - eoff) eoff += (size_t)n;
        }
    } else {
        if (soft_rss_mb >= 0 && eoff < sizeof(extra_flags)) {
            int n = snprintf(extra_flags + eoff, sizeof(extra_flags) - eoff,
                             " --soft-rss-mb %d", soft_rss_mb);
            if (n > 0 && (size_t)n < sizeof(extra_flags) - eoff) eoff += (size_t)n;
        }
        if (hard_rss_mb >= 0 && eoff < sizeof(extra_flags)) {
            int n = snprintf(extra_flags + eoff, sizeof(extra_flags) - eoff,
                             " --hard-rss-mb %d", hard_rss_mb);
            if (n > 0 && (size_t)n < sizeof(extra_flags) - eoff) eoff += (size_t)n;
        }
    }

    char cmd_utf8[FRDC_PATH_MAX * 3];
    int cn = -1;
    if (use_overwatch) {
        cn = snprintf(cmd_utf8, sizeof(cmd_utf8),
                      "\"%s\" __overwatch --socket \"%s\" --engine \"%s\"%s",
                      self_exe, sock_path, engine_path, extra_flags);
    } else if (win_ends_with_cmd(engine_path)) {
        cn = snprintf(cmd_utf8, sizeof(cmd_utf8),
                      "cmd.exe /c \"\"%s\" daemon start --socket \"%s\"%s\"",
                      engine_path, sock_path, extra_flags);
    } else {
        cn = snprintf(cmd_utf8, sizeof(cmd_utf8),
                      "\"%s\" daemon start --socket \"%s\"%s",
                      engine_path, sock_path, extra_flags);
    }

    HANDLE child_proc = NULL;
    if (cn > 0 && (size_t)cn < sizeof(cmd_utf8)) {
        wchar_t *wcmd = (wchar_t *)malloc((size_t)(FRDC_PATH_MAX * 3) * sizeof(wchar_t));
        if (wcmd && win_utf8_to_wide(cmd_utf8, wcmd, (int)(FRDC_PATH_MAX * 3)) == 0) {
            STARTUPINFOW si;
            PROCESS_INFORMATION pi;
            wchar_t stable_cwd[FRDC_PATH_MAX];
            const wchar_t *child_cwd = win_resolve_stable_cwd(stable_cwd, (DWORD)FRDC_PATH_MAX);
            memset(&si, 0, sizeof(si));
            memset(&pi, 0, sizeof(pi));
            si.cb = sizeof(si);
            if (CreateProcessW(
                    NULL, wcmd, NULL, NULL, FALSE,
                    DETACHED_PROCESS | CREATE_NO_WINDOW,
                    NULL, child_cwd, &si, &pi)) {
                CloseHandle(pi.hThread);
                child_proc = pi.hProcess;
            }
        }
        free(wcmd);
    }

    if (child_proc) {
        double deadline = frdc_monotonic_ms() + (double)ipc_start_timeout_ms();
        while (frdc_monotonic_ms() < deadline) {
            if (WaitNamedPipeW(wpipe, 200)) {
                h = win_pipe_open(wpipe);
                if (h != INVALID_HANDLE_VALUE) break;
            }
            if (WaitForSingleObject(child_proc, 50) == WAIT_OBJECT_0) {
                h = win_pipe_open(wpipe);
                break;
            }
        }
        CloseHandle(child_proc);
    }

    if (hMutex) {
        ReleaseMutex(hMutex);
        CloseHandle(hMutex);
    }
    return h;
}

static HANDLE win_connect_or_autostart(
    const char *sock_path,
    const char *engine_path,
    int allow_autostart)
{
    return win_connect_or_start_impl(sock_path, engine_path, allow_autostart, 0, -1, -1, -1);
}

void frdc_unlink_autostart_lock(const char *sock_path) {
    (void)sock_path;
}

int frdc_daemon_wait_stopped(
    const char *sock_path,
    uint64_t old_pid,
    uint32_t timeout_ms)
{
    if (!sock_path || sock_path[0] == '\0') return -1;
    wchar_t wpipe[FRDC_PATH_MAX];
    if (win_utf8_to_wide(sock_path, wpipe, (int)FRDC_PATH_MAX) != 0) {
        return -1;
    }
    double deadline = frdc_monotonic_ms() + (double)(timeout_ms > 0U ? timeout_ms : 15000U);
    while (frdc_monotonic_ms() < deadline) {
        HANDLE h = win_pipe_open(wpipe);
        if (h != INVALID_HANDLE_VALUE) {
            CloseHandle(h);
        } else {
            int pid_gone = 1;
            if (old_pid > 0ULL && old_pid <= 0xFFFFFFFFULL) {
                HANDLE hp = OpenProcess(SYNCHRONIZE, FALSE, (DWORD)old_pid);
                if (hp != NULL) {
                    DWORD wrc = WaitForSingleObject(hp, 0);
                    CloseHandle(hp);
                    pid_gone = (wrc == WAIT_OBJECT_0) ? 1 : 0;
                }
            }
            if (pid_gone) return 0;
        }
        Sleep(25);
    }
    return -1;
}

int frdc_daemon_force_start(
    const char *sock_path,
    const char *engine_path,
    int idle_seconds,
    int soft_rss_mb,
    int hard_rss_mb,
    char *err_buf,
    size_t err_cap)
{
    if (err_buf && err_cap > 0U) err_buf[0] = '\0';
    if (!sock_path || sock_path[0] == '\0' || !engine_path || engine_path[0] == '\0') {
        if (err_buf && err_cap > 0U) {
            snprintf(err_buf, err_cap, "Unable to resolve daemon pipe or engine path.");
        }
        return -1;
    }
    HANDLE h = win_connect_or_start_impl(
        sock_path, engine_path, 1, 1, idle_seconds, soft_rss_mb, hard_rss_mb);
    if (h == INVALID_HANDLE_VALUE) {
        if (err_buf && err_cap > 0U) {
            snprintf(err_buf, err_cap, "Failed to start resident daemon at '%.180s'.", sock_path);
        }
        return -1;
    }
    CloseHandle(h);
    return 0;
}

#else /* POSIX */

static volatile sig_atomic_t g_cancel_sig = 0;

static void posix_cancel_handler(int sig) {
    g_cancel_sig = (sig_atomic_t)sig;
}

static int posix_connect_unix(const char *sock_path) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    size_t slen = strlen(sock_path);
    if (slen == 0 || slen >= sizeof(addr.sun_path)) {
        return -1;
    }

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    {
        int fd_flags = fcntl(fd, F_GETFD, 0);
        if (fd_flags >= 0) {
            (void)fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC);
        }
    }

#ifdef SO_NOSIGPIPE
    {
        int one = 1;
        (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    }
#endif

    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, sock_path, slen + 1);

    for (;;) {
        if (connect(fd, (struct sockaddr *)&addr, (socklen_t)sizeof(addr)) == 0) {
            return fd;
        }
        if (errno == EINTR) {
            if (g_cancel_sig != 0) {
                close(fd);
                return -1;
            }
            continue;
        }
        close(fd);
        return -1;
    }
}

static int posix_write_all(int fd, const uint8_t *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n;
#ifdef MSG_NOSIGNAL
        n = send(fd, buf + sent, len - sent, MSG_NOSIGNAL);
#else
        n = write(fd, buf + sent, len - sent);
#endif
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        sent += (size_t)n;
    }
    return 0;
}

static void posix_send_cancel_frame_v3(int fd, uint64_t stream_id, int sig) {
    const char *reason = (sig == SIGTERM) ? "sigterm" : "sigint";
    uint32_t rlen = (uint32_t)strlen(reason);
    uint8_t chdr[FRDIPC_HEADER_V3_SIZE];
    frdc_ipc_encode_header_v3(chdr, FRDIPC_MSG_CANCEL_REQ, 0U, stream_id, 0U, rlen);
    if (posix_write_all(fd, chdr, FRDIPC_HEADER_V3_SIZE) == 0 && rlen > 0U) {
        (void)posix_write_all(fd, (const uint8_t *)reason, rlen);
    }
}

static void posix_send_cancel_frame(int fd, uint32_t req_id, int sig) {
    const char *reason = (sig == SIGTERM) ? "sigterm" : "sigint";
    uint32_t rlen = (uint32_t)strlen(reason);
    uint8_t chdr[FRDIPC_HEADER_SIZE];
    frdc_ipc_encode_header(chdr, FRDIPC_MSG_CANCEL_REQ, 0U, req_id, rlen);
    if (posix_write_all(fd, chdr, FRDIPC_HEADER_SIZE) == 0 && rlen > 0U) {
        (void)posix_write_all(fd, (const uint8_t *)reason, rlen);
    }
}

/* Returns 0 on success, -1 on I/O error/EOF, -2 if interrupted by cancel signal */
static int posix_read_exact(int fd, uint8_t *buf, size_t len) {
    size_t got = 0;
    while (got < len) {
        if (g_cancel_sig != 0) return -2;
        ssize_t n = read(fd, buf + got, len - got);
        if (n < 0) {
            if (errno == EINTR) {
                if (g_cancel_sig != 0) return -2;
                continue;
            }
            return -1;
        }
        if (n == 0) return -1;
        got += (size_t)n;
    }
    return 0;
}

static void posix_sleep_ms(unsigned int ms) {
    struct timespec ts;
    ts.tv_sec = (time_t)(ms / 1000U);
    ts.tv_nsec = (long)((ms % 1000U) * 1000000UL);
    (void)nanosleep(&ts, NULL);
}

void frdc_unlink_autostart_lock(const char *sock_path) {
    if (!sock_path || sock_path[0] == '\0') return;
    char lock_path[FRDC_PATH_MAX];
    int ln = snprintf(lock_path, sizeof(lock_path), "%s.lock", sock_path);
    if (ln <= 0 || (size_t)ln >= sizeof(lock_path)) return;

    int lfd = open(lock_path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (lfd < 0) return;

    if (flock(lfd, LOCK_EX | LOCK_NB) == 0) {
        struct stat st_fd;
        struct stat st_path;
        if (fstat(lfd, &st_fd) == 0 && lstat(lock_path, &st_path) == 0 &&
            st_fd.st_dev == st_path.st_dev && st_fd.st_ino == st_path.st_ino) {
            (void)unlink(lock_path);
        }
        (void)flock(lfd, LOCK_UN);
    }
    close(lfd);
}

int frdc_daemon_wait_stopped(
    const char *sock_path,
    uint64_t old_pid,
    uint32_t timeout_ms)
{
    if (!sock_path || sock_path[0] == '\0') return -1;
    double deadline = frdc_monotonic_ms() + (double)(timeout_ms > 0U ? timeout_ms : 15000U);
    while (frdc_monotonic_ms() < deadline && g_cancel_sig == 0) {
        int fd = posix_connect_unix(sock_path);
        if (fd >= 0) {
            close(fd);
        } else {
            int sock_gone = (access(sock_path, F_OK) != 0) ? 1 : 0;
            int pid_gone = 1;
            if (old_pid > 0ULL && old_pid <= (uint64_t)INT_MAX) {
                pid_gone = (kill((pid_t)old_pid, 0) != 0 && errno == ESRCH) ? 1 : 0;
            }
            if (sock_gone || pid_gone) {
                if (!sock_gone && pid_gone) {
                    (void)unlink(sock_path);
                }
                frdc_unlink_autostart_lock(sock_path);
                return 0;
            }
        }
        posix_sleep_ms(25U);
    }
    if (access(sock_path, F_OK) != 0) {
        frdc_unlink_autostart_lock(sock_path);
    }
    return -1;
}

static int posix_connect_or_start_impl(
    const char *sock_path,
    const char *engine_path,
    int allow_autostart,
    int bypass_no_autostart,
    int idle_seconds,
    int soft_rss_mb,
    int hard_rss_mb)
{
    int fd = posix_connect_unix(sock_path);
    if (fd >= 0) return fd;

    if (g_cancel_sig != 0 || !allow_autostart ||
        (!bypass_no_autostart && ipc_autostart_blocked_by_env()) ||
        !engine_path || engine_path[0] == '\0') {
        return -1;
    }
    if (access(engine_path, X_OK) != 0) {
        return -1;
    }

    char lock_path[FRDC_PATH_MAX];
    int ln = snprintf(lock_path, sizeof(lock_path), "%s.lock", sock_path);
    if (ln <= 0 || (size_t)ln >= sizeof(lock_path)) {
        char user[32];
        ipc_sanitized_user_tag(user, sizeof(user));
        snprintf(lock_path, sizeof(lock_path), "/tmp/frdc-v2-%s.lock", user);
    }

    /* Race-free POSIX flock acquisition (resilient against concurrent lockfile unlink) */
    int lock_fd = -1;
    for (int attempt = 0; attempt < 8 && g_cancel_sig == 0; attempt++) {
        int lfd = open(lock_path, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
        if (lfd < 0) break;
        int flock_ok = 0;
        while (flock(lfd, LOCK_EX) != 0) {
            if (errno != EINTR || g_cancel_sig != 0) break;
        }
        if (g_cancel_sig != 0) {
            (void)flock(lfd, LOCK_UN);
            close(lfd);
            return -1;
        }
        struct stat st_fd;
        struct stat st_path;
        if (fstat(lfd, &st_fd) == 0 && stat(lock_path, &st_path) == 0 &&
            st_fd.st_dev == st_path.st_dev && st_fd.st_ino == st_path.st_ino) {
            flock_ok = 1;
        }
        if (flock_ok) {
            lock_fd = lfd;
            break;
        }
        (void)flock(lfd, LOCK_UN);
        close(lfd);
    }

    fd = posix_connect_unix(sock_path);
    if (fd >= 0) {
        if (lock_fd >= 0) {
            (void)flock(lock_fd, LOCK_UN);
            close(lock_fd);
        }
        return fd;
    }

    char self_exe[FRDC_PATH_MAX];
    int use_overwatch = 0;
    self_exe[0] = '\0';
    if (frdc_overwatch_enabled() &&
        frdc_get_self_exe_path(self_exe, sizeof(self_exe)) == 0 &&
        self_exe[0] != '\0' &&
        access(self_exe, X_OK) == 0) {
        use_overwatch = 1;
    }

    char idle_buf[32];
    char soft_buf[32];
    char hard_buf[32];
    idle_buf[0] = '\0';
    soft_buf[0] = '\0';
    hard_buf[0] = '\0';
    if (idle_seconds >= 0) snprintf(idle_buf, sizeof(idle_buf), "%d", idle_seconds);
    if (soft_rss_mb >= 0) snprintf(soft_buf, sizeof(soft_buf), "%d", soft_rss_mb);
    if (hard_rss_mb >= 0) snprintf(hard_buf, sizeof(hard_buf), "%d", hard_rss_mb);

    /* Classic double-fork so long-lived parents (e.g. mcp_proxy) never reap zombies */
    pid_t mid = fork();
    if (mid == 0) {
        (void)setsid();
        if (chdir("/") != 0) {}
        if (lock_fd >= 0) close(lock_fd);
        pid_t grand = fork();
        if (grand < 0) {
            _exit(127);
        }
        if (grand > 0) {
            _exit(0);
        }
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            (void)dup2(devnull, STDIN_FILENO);
            (void)dup2(devnull, STDOUT_FILENO);
            (void)dup2(devnull, STDERR_FILENO);
            if (devnull > STDERR_FILENO) close(devnull);
        }
        char *child_argv[16];
        int ci = 0;
        if (use_overwatch) {
            child_argv[ci++] = self_exe;
            child_argv[ci++] = (char *)"__overwatch";
            child_argv[ci++] = (char *)"--socket";
            child_argv[ci++] = (char *)sock_path;
            child_argv[ci++] = (char *)"--engine";
            child_argv[ci++] = (char *)engine_path;
            if (idle_buf[0] != '\0') {
                child_argv[ci++] = (char *)"--idle-seconds";
                child_argv[ci++] = idle_buf;
            }
            if (hard_rss_mb > 0 && hard_buf[0] != '\0') {
                child_argv[ci++] = (char *)"--memory-limit-mb";
                child_argv[ci++] = hard_buf;
            }
            child_argv[ci] = NULL;
            execv(self_exe, child_argv);
        } else {
            child_argv[ci++] = (char *)engine_path;
            child_argv[ci++] = (char *)"daemon";
            child_argv[ci++] = (char *)"start";
            child_argv[ci++] = (char *)"--socket";
            child_argv[ci++] = (char *)sock_path;
            if (idle_buf[0] != '\0') {
                child_argv[ci++] = (char *)"--idle-seconds";
                child_argv[ci++] = idle_buf;
            }
            if (soft_buf[0] != '\0') {
                child_argv[ci++] = (char *)"--soft-rss-mb";
                child_argv[ci++] = soft_buf;
            }
            if (hard_buf[0] != '\0') {
                child_argv[ci++] = (char *)"--hard-rss-mb";
                child_argv[ci++] = hard_buf;
            }
            child_argv[ci] = NULL;
            execv(engine_path, child_argv);
        }
        _exit(127);
    }

    if (mid > 0) {
        int mid_ok = 1;
        int mid_status = 0;
        pid_t wr;
        do {
            wr = waitpid(mid, &mid_status, 0);
        } while (wr < 0 && errno == EINTR);
        if (wr == mid && (!WIFEXITED(mid_status) || WEXITSTATUS(mid_status) != 0)) {
            mid_ok = 0;
        }
        if (mid_ok) {
            double deadline = frdc_monotonic_ms() + (double)ipc_start_timeout_ms();
            while (frdc_monotonic_ms() < deadline && g_cancel_sig == 0) {
                fd = posix_connect_unix(sock_path);
                if (fd >= 0) break;
                posix_sleep_ms(50U);
            }
        }
    }

    if (lock_fd >= 0) {
        (void)flock(lock_fd, LOCK_UN);
        close(lock_fd);
    }
    return fd;
}

static int posix_connect_or_autostart(
    const char *sock_path,
    const char *engine_path,
    int allow_autostart)
{
    return posix_connect_or_start_impl(sock_path, engine_path, allow_autostart, 0, -1, -1, -1);
}

int frdc_daemon_force_start(
    const char *sock_path,
    const char *engine_path,
    int idle_seconds,
    int soft_rss_mb,
    int hard_rss_mb,
    char *err_buf,
    size_t err_cap)
{
    if (err_buf && err_cap > 0U) err_buf[0] = '\0';
    if (!sock_path || sock_path[0] == '\0' || !engine_path || engine_path[0] == '\0') {
        if (err_buf && err_cap > 0U) {
            snprintf(err_buf, err_cap, "Unable to resolve daemon socket or engine path.");
        }
        return -1;
    }
    int fd = posix_connect_or_start_impl(
        sock_path, engine_path, 1, 1, idle_seconds, soft_rss_mb, hard_rss_mb);
    if (fd < 0) {
        if (err_buf && err_cap > 0U) {
            snprintf(err_buf, err_cap, "Failed to start resident daemon at '%.180s'.", sock_path);
        }
        return -1;
    }
    close(fd);
    return 0;
}

#endif /* _WIN32 */

void frdc_ipc_conn_init(frdc_ipc_conn_t *conn) {
    if (!conn) return;
    conn->open = 0;
#ifdef _WIN32
    conn->handle = NULL;
#else
    conn->fd = -1;
#endif
}

void frdc_ipc_close_persistent(frdc_ipc_conn_t *conn) {
    if (!conn) return;
    if (conn->open) {
#ifdef _WIN32
        if (conn->handle && (HANDLE)conn->handle != INVALID_HANDLE_VALUE) {
            CloseHandle((HANDLE)conn->handle);
        }
        conn->handle = NULL;
#else
        if (conn->fd >= 0) {
            close(conn->fd);
        }
        conn->fd = -1;
#endif
        conn->open = 0;
    }
}

int frdc_ipc_open_persistent(
    const char *sock_path,
    const char *engine_path,
    int allow_autostart,
    frdc_ipc_conn_t *out,
    char *err_buf,
    size_t err_cap)
{
    if (!sock_path || !out) return -1;
    frdc_ipc_conn_init(out);
    if (err_buf && err_cap > 0) err_buf[0] = '\0';

#ifdef _WIN32
    HANDLE h = win_connect_or_autostart(sock_path, engine_path, allow_autostart);
    if (h == INVALID_HANDLE_VALUE) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unable to connect to daemon pipe '%.180s'", sock_path);
        }
        return -1;
    }
    out->handle = (void *)h;
    out->open = 1;
    return 0;
#else
    int fd = posix_connect_or_autostart(sock_path, engine_path, allow_autostart);
    if (fd < 0) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unable to connect to daemon socket '%.180s'", sock_path);
        }
        return -1;
    }
    out->fd = fd;
    out->open = 1;
    return 0;
#endif
}

#ifdef _WIN32
static int win_read_ipc_frame(
    HANDLE h,
    frdc_ipc_frame_t *out,
    char *err_buf,
    size_t err_cap)
{
    memset(out, 0, sizeof(*out));
    uint8_t hdr[FRDIPC_HEADER_V3_SIZE];
    if (win_pipe_read_exact(h, hdr, FRDIPC_HEADER_SIZE) != 0) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Failed to read FRDIPC response header");
        }
        return -1;
    }

    uint32_t magic = frdc_rd_u32_be(hdr + 0);
    if (magic != FRDIPC_MAGIC) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Invalid FRDIPC magic 0x%08x", (unsigned int)magic);
        }
        return -1;
    }

    if (hdr[4] == (uint8_t)FRDIPC_VERSION) {
        if (frdc_ipc_decode_header(hdr, out, err_buf, err_cap) != 0) {
            return -1;
        }
    } else if (hdr[4] == (uint8_t)FRDIPC_VERSION_3) {
        if (win_pipe_read_exact(h, hdr + FRDIPC_HEADER_SIZE,
                                FRDIPC_HEADER_V3_SIZE - FRDIPC_HEADER_SIZE) != 0) {
            if (err_buf && err_cap > 0) {
                snprintf(err_buf, err_cap, "Truncated FRDIPC v3 response header");
            }
            return -1;
        }
        if (frdc_ipc_decode_header_v3(hdr, out, err_buf, err_cap) != 0) {
            return -1;
        }
    } else {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unsupported FRDIPC version %u", (unsigned int)hdr[4]);
        }
        return -1;
    }

    if (out->payload_len > 0U) {
        out->payload = (uint8_t *)malloc((size_t)out->payload_len + 1U);
        if (!out->payload) {
            return -1;
        }
        if (win_pipe_read_exact(h, out->payload, out->payload_len) != 0) {
            frdc_ipc_frame_free(out);
            if (err_buf && err_cap > 0) {
                snprintf(err_buf, err_cap, "Truncated FRDIPC response payload");
            }
            return -1;
        }
        out->payload[out->payload_len] = '\0';
    }
    return 0;
}
#else
static int posix_read_ipc_frame(
    int fd,
    frdc_ipc_frame_t *out,
    char *err_buf,
    size_t err_cap)
{
    memset(out, 0, sizeof(*out));
    uint8_t hdr[FRDIPC_HEADER_V3_SIZE];
    int hr = posix_read_exact(fd, hdr, FRDIPC_HEADER_SIZE);
    if (hr == -2) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "FRDIPC request cancelled by signal");
        }
        return -2;
    }
    if (hr != 0) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Failed to read FRDIPC response header");
        }
        return -1;
    }

    uint32_t magic = frdc_rd_u32_be(hdr + 0);
    if (magic != FRDIPC_MAGIC) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Invalid FRDIPC magic 0x%08x", (unsigned int)magic);
        }
        return -1;
    }

    if (hdr[4] == (uint8_t)FRDIPC_VERSION) {
        if (frdc_ipc_decode_header(hdr, out, err_buf, err_cap) != 0) {
            return -1;
        }
    } else if (hdr[4] == (uint8_t)FRDIPC_VERSION_3) {
        int tr = posix_read_exact(fd, hdr + FRDIPC_HEADER_SIZE,
                                  FRDIPC_HEADER_V3_SIZE - FRDIPC_HEADER_SIZE);
        if (tr == -2) {
            if (err_buf && err_cap > 0) {
                snprintf(err_buf, err_cap, "FRDIPC request cancelled by signal");
            }
            return -2;
        }
        if (tr != 0) {
            if (err_buf && err_cap > 0) {
                snprintf(err_buf, err_cap, "Truncated FRDIPC v3 response header");
            }
            return -1;
        }
        if (frdc_ipc_decode_header_v3(hdr, out, err_buf, err_cap) != 0) {
            return -1;
        }
    } else {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unsupported FRDIPC version %u", (unsigned int)hdr[4]);
        }
        return -1;
    }

    if (out->payload_len > 0U) {
        out->payload = (uint8_t *)malloc((size_t)out->payload_len + 1U);
        if (!out->payload) {
            return -1;
        }
        int pr = posix_read_exact(fd, out->payload, out->payload_len);
        if (pr == -2) {
            frdc_ipc_frame_free(out);
            if (err_buf && err_cap > 0) {
                snprintf(err_buf, err_cap, "FRDIPC request cancelled by signal");
            }
            return -2;
        }
        if (pr != 0) {
            frdc_ipc_frame_free(out);
            if (err_buf && err_cap > 0) {
                snprintf(err_buf, err_cap, "Truncated FRDIPC response payload");
            }
            return -1;
        }
        out->payload[out->payload_len] = '\0';
    }
    return 0;
}
#endif

int frdc_ipc_read_frame(
    const frdc_ipc_conn_t *conn,
    frdc_ipc_frame_t *out,
    char *err_buf,
    size_t err_cap)
{
    if (!conn || !conn->open || !out) return -1;
    if (err_buf && err_cap > 0) err_buf[0] = '\0';
#ifdef _WIN32
    if (!conn->handle || (HANDLE)conn->handle == INVALID_HANDLE_VALUE) return -1;
    return win_read_ipc_frame((HANDLE)conn->handle, out, err_buf, err_cap);
#else
    if (conn->fd < 0) return -1;
    return posix_read_ipc_frame(conn->fd, out, err_buf, err_cap);
#endif
}

int frdc_ipc_exchange(
    const char *sock_path,
    const char *engine_path,
    int allow_autostart,
    uint8_t msg_type,
    uint16_t flags,
    uint32_t req_id,
    const uint8_t *payload,
    uint32_t payload_len,
    frdc_ipc_frame_t *reply_out,
    char *err_buf,
    size_t err_cap)
{
    if (!sock_path || !reply_out) return -1;
    memset(reply_out, 0, sizeof(*reply_out));
    if (err_buf && err_cap > 0) err_buf[0] = '\0';

    if (payload_len > FRDIPC_MAX_PAYLOAD) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "FRDIPC payload exceeds maximum size");
        }
        return -1;
    }

    uint8_t req_hdr[FRDIPC_HEADER_SIZE];
    frdc_ipc_encode_header(req_hdr, msg_type, flags, req_id, payload_len);

    int skip_progress = (msg_type == FRDIPC_MSG_EXEC_REQ || msg_type == FRDIPC_MSG_MCP_CALL);

#ifdef _WIN32
    HANDLE h = win_connect_or_autostart(sock_path, engine_path, allow_autostart);
    if (h == INVALID_HANDLE_VALUE) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unable to connect to daemon pipe '%.180s'", sock_path);
        }
        return -1;
    }

    if (win_pipe_write_all(h, req_hdr, FRDIPC_HEADER_SIZE) != 0 ||
        (payload_len > 0 && win_pipe_write_all(h, payload, payload_len) != 0)) {
        CloseHandle(h);
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Failed to write FRDIPC request frame");
        }
        return -1;
    }

    for (;;) {
        int rr = win_read_ipc_frame(h, reply_out, err_buf, err_cap);
        if (rr != 0) {
            CloseHandle(h);
            return rr;
        }
        if (skip_progress && reply_out->msg_type == FRDIPC_MSG_PROGRESS) {
            frdc_ipc_frame_free(reply_out);
            continue;
        }
        break;
    }

    CloseHandle(h);
    return 0;
#else
    int fd = posix_connect_or_autostart(sock_path, engine_path, allow_autostart);
    if (fd < 0) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unable to connect to daemon socket '%.180s'", sock_path);
        }
        return -1;
    }

    if (posix_write_all(fd, req_hdr, FRDIPC_HEADER_SIZE) != 0 ||
        (payload_len > 0 && posix_write_all(fd, payload, payload_len) != 0)) {
        close(fd);
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Failed to write FRDIPC request frame");
        }
        return -1;
    }

    for (;;) {
        int rr = posix_read_ipc_frame(fd, reply_out, err_buf, err_cap);
        if (rr == -2) {
            posix_send_cancel_frame(fd, req_id, (int)g_cancel_sig);
            close(fd);
            return -2;
        }
        if (rr != 0) {
            close(fd);
            return rr;
        }
        if (skip_progress && reply_out->msg_type == FRDIPC_MSG_PROGRESS) {
            frdc_ipc_frame_free(reply_out);
            continue;
        }
        break;
    }

    close(fd);
    return 0;
#endif
}

static int ipc_exchange_v3(
    const char *sock_path,
    const char *engine_path,
    int allow_autostart,
    uint8_t msg_type,
    uint16_t flags,
    uint64_t stream_id,
    uint32_t deadline_ms,
    const uint8_t *payload,
    uint32_t payload_len,
    frdc_ipc_frame_t *reply_out,
    char *err_buf,
    size_t err_cap)
{
    if (!sock_path || !reply_out) return -1;
    memset(reply_out, 0, sizeof(*reply_out));
    if (err_buf && err_cap > 0) err_buf[0] = '\0';

    if (payload_len > FRDIPC_MAX_PAYLOAD) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "FRDIPC payload exceeds maximum size");
        }
        return -1;
    }

    uint8_t req_hdr[FRDIPC_HEADER_V3_SIZE];
    frdc_ipc_encode_header_v3(req_hdr, msg_type, flags, stream_id, deadline_ms, payload_len);

    int skip_progress = (msg_type == FRDIPC_MSG_EXEC_REQ || msg_type == FRDIPC_MSG_MCP_CALL);

#ifdef _WIN32
    HANDLE h = win_connect_or_autostart(sock_path, engine_path, allow_autostart);
    if (h == INVALID_HANDLE_VALUE) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unable to connect to daemon pipe '%.180s'", sock_path);
        }
        return -1;
    }

    if (win_pipe_write_all(h, req_hdr, FRDIPC_HEADER_V3_SIZE) != 0 ||
        (payload_len > 0 && win_pipe_write_all(h, payload, payload_len) != 0)) {
        CloseHandle(h);
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Failed to write FRDIPC v3 request frame");
        }
        return -1;
    }

    for (;;) {
        int rr = win_read_ipc_frame(h, reply_out, err_buf, err_cap);
        if (rr != 0) {
            CloseHandle(h);
            return rr;
        }
        if (skip_progress && reply_out->msg_type == FRDIPC_MSG_PROGRESS) {
            frdc_ipc_frame_free(reply_out);
            continue;
        }
        break;
    }

    CloseHandle(h);
    return 0;
#else
    int fd = posix_connect_or_autostart(sock_path, engine_path, allow_autostart);
    if (fd < 0) {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Unable to connect to daemon socket '%.180s'", sock_path);
        }
        return -1;
    }

    if (posix_write_all(fd, req_hdr, FRDIPC_HEADER_V3_SIZE) != 0 ||
        (payload_len > 0 && posix_write_all(fd, payload, payload_len) != 0)) {
        close(fd);
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Failed to write FRDIPC v3 request frame");
        }
        return -1;
    }

    for (;;) {
        int rr = posix_read_ipc_frame(fd, reply_out, err_buf, err_cap);
        if (rr == -2) {
            posix_send_cancel_frame_v3(fd, stream_id, (int)g_cancel_sig);
            close(fd);
            return -2;
        }
        if (rr != 0) {
            close(fd);
            return rr;
        }
        if (skip_progress && reply_out->msg_type == FRDIPC_MSG_PROGRESS) {
            frdc_ipc_frame_free(reply_out);
            continue;
        }
        break;
    }

    close(fd);
    return 0;
#endif
}

static int ipc_parse_nonneg_i64(const char *s, int64_t *out) {
    if (!s || !out || s[0] == '\0') return 0;
    char *endp = NULL;
    errno = 0;
    long long v = strtoll(s, &endp, 10);
    if (errno != 0 || !endp || endp == s || *endp != '\0' || v < 0LL) return 0;
    *out = (int64_t)v;
    return 1;
}

static void ipc_emit_job_accepted_envelope(const frdc_ipc_frame_t *reply) {
    const char *job_id = "";
    const char *state = "queued";
    const char *op_s = "job.submit";
    const char *next_action = "";
    const char *cli_v = "2.1.0";
    const char *mems_v = "2.2.0";
    const char *jl_v = "1.13";
    int64_t lane = 2;
    int64_t queue_pos = 0;

    yyjson_doc *jdoc = (reply->payload && reply->payload_len > 0U)
        ? yyjson_read((const char *)reply->payload, (size_t)reply->payload_len, 0)
        : NULL;
    yyjson_val *jroot = jdoc ? yyjson_doc_get_root(jdoc) : NULL;
    if (jroot && yyjson_is_obj(jroot)) {
        yyjson_val *v = yyjson_obj_get(jroot, "job_id");
        if (v && yyjson_is_str(v)) job_id = yyjson_get_str(v);
        v = yyjson_obj_get(jroot, "state");
        if (v && yyjson_is_str(v)) state = yyjson_get_str(v);
        v = yyjson_obj_get(jroot, "op");
        if (v && yyjson_is_str(v) && yyjson_get_len(v) > 0U) op_s = yyjson_get_str(v);
        v = yyjson_obj_get(jroot, "next_action");
        if (v && yyjson_is_str(v)) next_action = yyjson_get_str(v);
        v = yyjson_obj_get(jroot, "cli_version");
        if (v && yyjson_is_str(v) && yyjson_get_len(v) > 0U) cli_v = yyjson_get_str(v);
        v = yyjson_obj_get(jroot, "mems_version");
        if (v && yyjson_is_str(v) && yyjson_get_len(v) > 0U) mems_v = yyjson_get_str(v);
        v = yyjson_obj_get(jroot, "julia_version");
        if (v && yyjson_is_str(v) && yyjson_get_len(v) > 0U) jl_v = yyjson_get_str(v);
        v = yyjson_obj_get(jroot, "lane");
        if (v && yyjson_is_int(v)) lane = yyjson_get_sint(v);
        v = yyjson_obj_get(jroot, "queue_position");
        if (v && yyjson_is_int(v)) queue_pos = yyjson_get_sint(v);
    }

    char next_buf[96];
    if (next_action[0] == '\0' && job_id[0] != '\0') {
        snprintf(next_buf, sizeof(next_buf), "frdc job wait %.47s", job_id);
        next_action = next_buf;
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (doc) {
        yyjson_mut_val *root = yyjson_mut_obj(doc);
        yyjson_mut_doc_set_root(doc, root);

        yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
        yyjson_mut_obj_add_str(doc, root, "mode", "single");
        yyjson_mut_obj_add_str(doc, root, "status", "ok");
        yyjson_mut_obj_add_strcpy(doc, root, "op", op_s);

        yyjson_mut_val *meta = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_strcpy(doc, meta, "cli_version", cli_v);
        yyjson_mut_obj_add_str(doc, meta, "detail", "full");
        yyjson_mut_obj_add_real(doc, meta, "elapsed_ms", 0.0);
        yyjson_mut_obj_add_strcpy(doc, meta, "julia_version", jl_v);
        yyjson_mut_obj_add_strcpy(doc, meta, "mems_version", mems_v);
        yyjson_mut_obj_add_str(doc, meta, "request_id", "overwatch");
        yyjson_mut_obj_add_int(doc, meta, "seed", 42);
        yyjson_mut_obj_add_str(doc, meta, "table_layout", "columnar");
        yyjson_mut_obj_add_str(doc, meta, "wire_precision", "exact");
        yyjson_mut_obj_add_strcpy(doc, meta, "job_id", job_id);
        yyjson_mut_obj_add_bool(doc, meta, "async", true);
        yyjson_mut_obj_add_val(doc, root, "meta", meta);

        yyjson_mut_val *tables = yyjson_mut_arr(doc);
        yyjson_mut_val *tbl = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, tbl, "name", "result");
        yyjson_mut_obj_add_str(doc, tbl, "layout", "columnar");

        yyjson_mut_val *schema = yyjson_mut_arr(doc);
        yyjson_mut_val *c1 = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, c1, "name", "key");
        yyjson_mut_obj_add_str(doc, c1, "type", "string");
        yyjson_mut_arr_append(schema, c1);
        yyjson_mut_val *c2 = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, c2, "name", "value");
        yyjson_mut_obj_add_str(doc, c2, "type", "any");
        yyjson_mut_arr_append(schema, c2);
        yyjson_mut_obj_add_val(doc, tbl, "schema", schema);

        yyjson_mut_obj_add_int(doc, tbl, "nrows_total", 6);
        yyjson_mut_obj_add_int(doc, tbl, "nrows_returned", 6);
        yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

        yyjson_mut_val *cols = yyjson_mut_obj(doc);
        yyjson_mut_val *kcol = yyjson_mut_arr(doc);
        yyjson_mut_val *vcol = yyjson_mut_arr(doc);

        yyjson_mut_arr_add_str(doc, kcol, "job_id");
        yyjson_mut_arr_add_strcpy(doc, vcol, job_id);
        yyjson_mut_arr_add_str(doc, kcol, "lane");
        yyjson_mut_arr_add_sint(doc, vcol, lane);
        yyjson_mut_arr_add_str(doc, kcol, "next_action");
        yyjson_mut_arr_add_strcpy(doc, vcol, next_action);
        yyjson_mut_arr_add_str(doc, kcol, "ok");
        yyjson_mut_arr_add_bool(doc, vcol, true);
        yyjson_mut_arr_add_str(doc, kcol, "queue_position");
        yyjson_mut_arr_add_sint(doc, vcol, queue_pos);
        yyjson_mut_arr_add_str(doc, kcol, "state");
        yyjson_mut_arr_add_strcpy(doc, vcol, state);

        yyjson_mut_obj_add_val(doc, cols, "key", kcol);
        yyjson_mut_obj_add_val(doc, cols, "value", vcol);
        yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
        yyjson_mut_arr_append(tables, tbl);

        yyjson_mut_obj_add_val(doc, root, "tables", tables);
        yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
        yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
        yyjson_mut_obj_add_null(doc, root, "nodes");
        yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));
        yyjson_mut_obj_add_null(doc, root, "error");

        size_t out_len = 0U;
        char *out_s = yyjson_mut_write(doc, 0, &out_len);
        if (out_s) {
            (void)fwrite(out_s, 1U, out_len, stdout);
            (void)fputc('\n', stdout);
            (void)fflush(stdout);
            free(out_s);
        }
        yyjson_mut_doc_free(doc);
    }

    if (jdoc) yyjson_doc_free(jdoc);
}

static int ipc_argv_needs_stdin(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
        if (!a) continue;
        if (strcmp(a, "-") == 0 ||
            (strncmp(a, "--spec=-", 8) == 0 && a[8] == '\0') ||
            (strncmp(a, "--params=-", 10) == 0 && a[10] == '\0') ||
            (strncmp(a, "--file=-", 8) == 0 && a[8] == '\0')) {
            return 1;
        }
    }
    return 0;
}

static char *ipc_read_all_stdin(size_t *out_len) {
    size_t cap = 4096U;
    size_t len = 0;
    char *buf = (char *)malloc(cap);
    if (!buf) return NULL;

    for (;;) {
        if (len + 4096U + 1U > cap) {
            if (cap >= (size_t)(FRDIPC_MAX_PAYLOAD / 2U)) {
                free(buf);
                return NULL;
            }
            size_t ncap = cap * 2U;
            char *nbuf = (char *)realloc(buf, ncap);
            if (!nbuf) {
                free(buf);
                return NULL;
            }
            buf = nbuf;
            cap = ncap;
        }
        size_t n = fread(buf + len, 1, 4096U, stdin);
        len += n;
        if (n < 4096U) break;
    }
    buf[len] = '\0';
    *out_len = len;
    return buf;
}

int frdc_daemon_exec(
    const char *engine_path,
    int argc,
    char **argv,
    int *exit_code_out)
{
    char sock_path[FRDC_PATH_MAX];
    if (frdc_resolve_socket_path(NULL, sock_path, sizeof(sock_path)) != 0) {
        return -1;
    }

    char cwd_buf[FRDC_PATH_MAX];
    cwd_buf[0] = '\0';
#ifdef _WIN32
    (void)_getcwd(cwd_buf, (int)sizeof(cwd_buf));
#else
    if (!getcwd(cwd_buf, sizeof(cwd_buf))) cwd_buf[0] = '\0';
#endif

    char *stdin_buf = NULL;
    size_t stdin_len = 0;
    if (ipc_argv_needs_stdin(argc, argv)) {
        stdin_buf = ipc_read_all_stdin(&stdin_len);
    }

    int async_mode = 0;
    int async_fallback = 0;
    int has_wait_ms = 0;
    int64_t wait_ms_val = 0;
    int has_budget_wall = 0;
    int64_t budget_wall_val = 0;
    int has_budget_ram = 0;
    int64_t budget_ram_val = 0;
    const char *agent_id_arg = NULL;

    for (int i = 1; i < argc; i++) {
        const char *tok = argv[i];
        if (!tok || strncmp(tok, "--", 2) != 0) continue;
        const char *eq = strchr(tok, '=');
        char fbuf[64];
        const char *val = NULL;
        if (eq) {
            size_t fl = (size_t)(eq - tok);
            if (fl >= sizeof(fbuf)) fl = sizeof(fbuf) - 1U;
            memcpy(fbuf, tok, fl);
            fbuf[fl] = '\0';
            val = eq + 1;
        } else {
            snprintf(fbuf, sizeof(fbuf), "%s", tok);
        }

        if (strcmp(fbuf, "--async") == 0) {
            async_mode = val ? (ipc_env_is_falsy(val) ? 0 : 1) : 1;
        } else if (strcmp(fbuf, "--async-fallback") == 0) {
            async_fallback = val ? (ipc_env_is_falsy(val) ? 0 : 1) : 1;
        } else if (strcmp(fbuf, "--wait-ms") == 0) {
            const char *v = val ? val : ((i + 1 < argc) ? argv[++i] : NULL);
            if (v && ipc_parse_nonneg_i64(v, &wait_ms_val)) has_wait_ms = 1;
        } else if (strcmp(fbuf, "--budget-wall-ms") == 0) {
            const char *v = val ? val : ((i + 1 < argc) ? argv[++i] : NULL);
            if (v && ipc_parse_nonneg_i64(v, &budget_wall_val)) has_budget_wall = 1;
        } else if (strcmp(fbuf, "--budget-ram-mb") == 0) {
            const char *v = val ? val : ((i + 1 < argc) ? argv[++i] : NULL);
            if (v && ipc_parse_nonneg_i64(v, &budget_ram_val)) has_budget_ram = 1;
        } else if (strcmp(fbuf, "--agent-id") == 0 || strcmp(fbuf, "--caller-agent-id") == 0) {
            const char *v = val ? val : ((i + 1 < argc) ? argv[++i] : NULL);
            if (v && v[0] != '\0') agent_id_arg = v;
        }
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        free(stdin_buf);
        return -1;
    }

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    for (int i = 1; i < argc; i++) {
        yyjson_mut_arr_add_str(doc, arr, argv[i] ? argv[i] : "");
    }
    yyjson_mut_obj_add_val(doc, root, "argv", arr);

    if (cwd_buf[0] != '\0') {
        yyjson_mut_obj_add_str(doc, root, "cwd", cwd_buf);
    }

    const char *data_root = getenv("FRDC_DATA_ROOT");
    if (data_root && data_root[0] != '\0') {
        yyjson_mut_obj_add_str(doc, root, "data_root", data_root);
    }

    yyjson_mut_val *env_obj = yyjson_mut_obj(doc);
    if (sock_path[0] != '\0') {
        yyjson_mut_obj_add_str(doc, env_obj, "FRDC_SOCKET", sock_path);
    }
    if (data_root && data_root[0] != '\0') {
        yyjson_mut_obj_add_str(doc, env_obj, "FRDC_DATA_ROOT", data_root);
    }
    static const char *const fwd_env_keys[] = {
        "HOME",
        "USERPROFILE",
        "FRDC_WORKER_MEM_BUDGET_MB",
        "FRDC_MAX_OUTPUT_BYTES",
        "FRDC_CACHE_PACK",
        "FRDC_AGENT_ID",
    };
    for (size_t ei = 0U; ei < sizeof(fwd_env_keys) / sizeof(fwd_env_keys[0]); ei++) {
        const char *ek = fwd_env_keys[ei];
        const char *ev = getenv(ek);
        if (ev && ev[0] != '\0') {
            yyjson_mut_obj_add_str(doc, env_obj, ek, ev);
        }
    }
    yyjson_mut_obj_add_val(doc, root, "env", env_obj);

    const char *eff_agent = agent_id_arg ? agent_id_arg : getenv("FRDC_AGENT_ID");
    if (eff_agent && eff_agent[0] != '\0') {
        yyjson_mut_obj_add_str(doc, root, "agent_id", eff_agent);
    }
    if (has_budget_wall) {
        yyjson_mut_obj_add_sint(doc, root, "budget_wall_ms", budget_wall_val);
    }
    if (has_budget_ram) {
        yyjson_mut_obj_add_sint(doc, root, "budget_ram_mb", budget_ram_val);
    }

    if (stdin_buf) {
        yyjson_mut_obj_add_strn(doc, root, "stdin", stdin_buf, stdin_len);
    }

    size_t req_len = 0;
    char *req_json = yyjson_mut_write(doc, 0, &req_len);
    yyjson_mut_doc_free(doc);
    free(stdin_buf);

    if (!req_json || req_len > FRDIPC_MAX_PAYLOAD) {
        free(req_json);
        return -1;
    }

#ifdef _WIN32
    uint32_t req_id = (uint32_t)GetCurrentProcessId();
#else
    uint32_t req_id = (uint32_t)getpid();
#endif
    if (req_id == 0U) req_id = 1U;

    uint16_t req_flags = 0U;
    uint32_t req_deadline_ms = 0U;
    if (async_mode) {
        req_flags |= (uint16_t)FRDIPC_FLAG_DETACHED;
    } else if (async_fallback) {
        if (has_wait_ms && wait_ms_val == 0) {
            req_flags |= (uint16_t)FRDIPC_FLAG_DETACHED;
        } else {
            req_flags |= (uint16_t)FRDIPC_FLAG_ASYNC_ALLOWED;
            int64_t dl = has_wait_ms ? wait_ms_val : 5000LL;
            if (dl > 3600000LL) dl = 3600000LL;
            req_deadline_ms = (uint32_t)dl;
        }
    } else if (has_wait_ms && wait_ms_val > 0) {
        int64_t dl = (wait_ms_val > 3600000LL) ? 3600000LL : wait_ms_val;
        req_deadline_ms = (uint32_t)dl;
    }

    frdc_ipc_frame_t reply;
    memset(&reply, 0, sizeof(reply));
    char err_buf[256];

#ifndef _WIN32
    struct sigaction sa;
    struct sigaction old_int;
    struct sigaction old_term;
    memset(&sa, 0, sizeof(sa));
    memset(&old_int, 0, sizeof(old_int));
    memset(&old_term, 0, sizeof(old_term));
    sa.sa_handler = posix_cancel_handler;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = 0; /* Explicitly omit SA_RESTART so read() returns EINTR */
    g_cancel_sig = 0;
    int int_installed = (sigaction(SIGINT, &sa, &old_int) == 0);
    int term_installed = (sigaction(SIGTERM, &sa, &old_term) == 0);
#endif

    int rc;
    if (req_flags != 0U || req_deadline_ms > 0U) {
        rc = ipc_exchange_v3(
            sock_path,
            engine_path,
            1,
            FRDIPC_MSG_EXEC_REQ,
            req_flags,
            (uint64_t)req_id,
            req_deadline_ms,
            (const uint8_t *)req_json,
            (uint32_t)req_len,
            &reply,
            err_buf,
            sizeof(err_buf));
    } else {
        rc = frdc_ipc_exchange(
            sock_path,
            engine_path,
            1,
            FRDIPC_MSG_EXEC_REQ,
            0U,
            req_id,
            (const uint8_t *)req_json,
            (uint32_t)req_len,
            &reply,
            err_buf,
            sizeof(err_buf));
    }
    free(req_json);

#ifndef _WIN32
    sig_atomic_t caught_sig = g_cancel_sig;
    g_cancel_sig = 0;
    if (int_installed) (void)sigaction(SIGINT, &old_int, NULL);
    if (term_installed) (void)sigaction(SIGTERM, &old_term, NULL);
    if (rc == -2 || caught_sig != 0) {
        frdc_ipc_frame_free(&reply);
        if (exit_code_out) *exit_code_out = 130;
        return 0;
    }
#endif

    if (rc != 0) {
        return -1;
    }

    if (reply.msg_type == FRDIPC_MSG_JOB_ACCEPTED) {
        ipc_emit_job_accepted_envelope(&reply);
        frdc_ipc_frame_free(&reply);
        if (exit_code_out) *exit_code_out = 0;
        return 0;
    }

    /* Backpressure / admission rejection: emit structured error envelope and
     * return 0 (handled) so callers NEVER fall back to cold engine launch. */
    if (reply.msg_type == FRDIPC_MSG_REJECTED) {
        int rej_exit = 6;
        int emitted = 0;
        if (reply.payload && reply.payload_len > 0U) {
            yyjson_doc *jdoc = yyjson_read((const char *)reply.payload, (size_t)reply.payload_len, 0);
            yyjson_val *jroot = jdoc ? yyjson_doc_get_root(jdoc) : NULL;
            if (jroot && yyjson_is_obj(jroot)) {
                yyjson_val *v_ec = yyjson_obj_get(jroot, "exit_code");
                yyjson_val *v_err_obj = yyjson_obj_get(jroot, "error");
                if (v_ec && yyjson_is_int(v_ec)) {
                    rej_exit = yyjson_get_int(v_ec);
                } else if (v_err_obj && yyjson_is_obj(v_err_obj)) {
                    yyjson_val *v_eec = yyjson_obj_get(v_err_obj, "exit_code");
                    if (v_eec && yyjson_is_int(v_eec)) {
                        rej_exit = yyjson_get_int(v_eec);
                    }
                }
                if (rej_exit <= 0) rej_exit = 6;

                yyjson_val *v_sv = yyjson_obj_get(jroot, "schema_version");
                yyjson_val *v_st = yyjson_obj_get(jroot, "status");
                yyjson_val *v_out_str = yyjson_obj_get(jroot, "output");
                if (v_sv && v_st) {
                    (void)fwrite(reply.payload, 1, (size_t)reply.payload_len, stdout);
                    if (reply.payload[reply.payload_len - 1U] != '\n') (void)fputc('\n', stdout);
                    (void)fflush(stdout);
                    emitted = 1;
                } else if (v_out_str && yyjson_is_str(v_out_str) && yyjson_get_len(v_out_str) > 0U) {
                    const char *os = yyjson_get_str(v_out_str);
                    size_t olen = yyjson_get_len(v_out_str);
                    (void)fwrite(os, 1, olen, stdout);
                    if (os[olen - 1U] != '\n') (void)fputc('\n', stdout);
                    (void)fflush(stdout);
                    emitted = 1;
                } else {
                    yyjson_val *src = (v_err_obj && yyjson_is_obj(v_err_obj)) ? v_err_obj : jroot;
                    yyjson_val *v_code = yyjson_obj_get(src, "code");
                    yyjson_val *v_msg = yyjson_obj_get(src, "message");
                    yyjson_val *v_op = yyjson_obj_get(jroot, "op");
                    yyjson_val *v_ret = yyjson_obj_get(src, "retryable");
                    yyjson_val *v_hint = yyjson_obj_get(src, "fix_hint");
                    yyjson_val *v_retry_ms = yyjson_obj_get(src, "retry_after_ms");

                    const char *code_s = (v_code && yyjson_is_str(v_code))
                        ? yyjson_get_str(v_code)
                        : "env/queue-full";
                    const char *msg_s = (v_msg && yyjson_is_str(v_msg))
                        ? yyjson_get_str(v_msg)
                        : "Request rejected by Overwatch broker under load or memory pressure.";
                    const char *op_s = (v_op && yyjson_is_str(v_op))
                        ? yyjson_get_str(v_op)
                        : "";
                    int retryable = (v_ret && yyjson_is_bool(v_ret))
                        ? (yyjson_get_bool(v_ret) ? 1 : 0)
                        : 1;
                    char hint_buf[256];
                    const char *hint_s = NULL;
                    if (v_hint && yyjson_is_str(v_hint)) {
                        hint_s = yyjson_get_str(v_hint);
                    } else if (v_retry_ms && yyjson_is_int(v_retry_ms)) {
                        snprintf(hint_buf, sizeof(hint_buf),
                                 "Retry after %llu ms or reduce concurrent requests.",
                                 (unsigned long long)yyjson_get_uint(v_retry_ms));
                        hint_s = hint_buf;
                    } else {
                        hint_s = "Retry after backoff or inspect pool status via 'frdc daemon status'.";
                    }
                    frdc_emit_error_envelope(
                        NULL, op_s, code_s, rej_exit, retryable,
                        msg_s, NULL, NULL, NULL, hint_s, 0.0);
                    emitted = 1;
                }
            }
            if (jdoc) yyjson_doc_free(jdoc);
        }
        if (!emitted) {
            frdc_emit_error_envelope(
                NULL, "", "env/queue-full", rej_exit, 1,
                "Request rejected by Overwatch broker.",
                NULL, NULL, NULL,
                "Retry after backoff or inspect pool status via 'frdc daemon status'.",
                0.0);
        }
        frdc_ipc_frame_free(&reply);
        if (exit_code_out) *exit_code_out = rej_exit;
        return 0;
    }

    if (reply.msg_type != FRDIPC_MSG_EXEC_DONE || !reply.payload) {
        frdc_ipc_frame_free(&reply);
        return -1;
    }

    yyjson_doc *rdoc = yyjson_read((const char *)reply.payload, (size_t)reply.payload_len, 0);
    if (!rdoc) {
        frdc_ipc_frame_free(&reply);
        return -1;
    }

    yyjson_val *rroot = yyjson_doc_get_root(rdoc);
    yyjson_val *v_code = yyjson_obj_get(rroot, "exit_code");
    yyjson_val *v_out = yyjson_obj_get(rroot, "output");
    yyjson_val *v_err = yyjson_obj_get(rroot, "stderr");

    int exit_code = (v_code && yyjson_is_int(v_code)) ? yyjson_get_int(v_code) : 1;

    if (v_err && yyjson_is_str(v_err)) {
        const char *es = yyjson_get_str(v_err);
        size_t elen = yyjson_get_len(v_err);
        if (elen > 0) {
            (void)fwrite(es, 1, elen, stderr);
            if (es[elen - 1] != '\n') (void)fputc('\n', stderr);
            (void)fflush(stderr);
        }
    }

    if (v_out && yyjson_is_str(v_out)) {
        const char *os = yyjson_get_str(v_out);
        size_t olen = yyjson_get_len(v_out);
        if (olen > 0) {
            (void)fwrite(os, 1, olen, stdout);
            if (os[olen - 1] != '\n') (void)fputc('\n', stdout);
            (void)fflush(stdout);
        }
    }

    yyjson_doc_free(rdoc);
    frdc_ipc_frame_free(&reply);

    if (exit_code_out) *exit_code_out = exit_code;
    return 0;
}
