/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#ifndef _WIN32_WINNT
#  define _WIN32_WINNT 0x0601
#endif
#ifndef PSAPI_VERSION
#  define PSAPI_VERSION 2
#endif
#ifndef WIN32_LEAN_AND_MEAN
#  define WIN32_LEAN_AND_MEAN
#endif

#include <ctype.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <windows.h>
#include <psapi.h>
#include <sddl.h>

#include "frdc_overwatch.h"

#ifndef PIPE_REJECT_REMOTE_CLIENTS
#  define PIPE_REJECT_REMOTE_CLIENTS 0x00000008U
#endif

#define FRDC_WIN_ACCEPTOR_COUNT 16

/* -------------------------------------------------------------------------
 * Small C99 & UTF-8 / UTF-16 helpers
 * ------------------------------------------------------------------------- */

static void win_set_err(char *err_buf, size_t err_cap, const char *msg, DWORD code) {
    if (!err_buf || err_cap == 0U) return;
    if (code != 0UL) {
        (void)snprintf(err_buf, err_cap, "%s (win32 error %lu)", msg, (unsigned long)code);
    } else {
        (void)snprintf(err_buf, err_cap, "%s", msg);
    }
}

static int win_utf8_to_wide(const char *s, wchar_t *out, int cap) {
    if (!s || !out || cap <= 0) return -1;
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, out, cap);
    return (n > 0) ? 0 : -1;
}

static int win_wstr_append(wchar_t *dst, size_t cap, size_t *pos, const wchar_t *src) {
    size_t slen = wcslen(src);
    if (*pos + slen + 1U > cap) return -1;
    memcpy(dst + *pos, src, slen * sizeof(wchar_t));
    *pos += slen;
    dst[*pos] = L'\0';
    return 0;
}

static int win_ends_with_cmd(const char *path) {
    if (!path) return 0;
    size_t n = strlen(path);
    if (n < 4U) return 0;
    const char *ext = path + (n - 4U);
    return (ext[0] == '.' &&
            ((tolower((unsigned char)ext[1]) == 'c' &&
              tolower((unsigned char)ext[2]) == 'm' &&
              tolower((unsigned char)ext[3]) == 'd') ||
             (tolower((unsigned char)ext[1]) == 'b' &&
              tolower((unsigned char)ext[2]) == 'a' &&
              tolower((unsigned char)ext[3]) == 't')));
}

static int win_popcount_mask(ULONG_PTR mask) {
    int c = 0;
    while (mask != 0) {
        mask &= (mask - 1);
        c++;
    }
    return c;
}

/* -------------------------------------------------------------------------
 * Hardware / Job Object detection, clock, RSS, and host memory pressure
 * ------------------------------------------------------------------------- */

void frdc_hw_detect(frdc_hw_info_t *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));

    DWORD_PTR proc_mask = 0;
    DWORD_PTR sys_mask = 0;
    int have_aff = GetProcessAffinityMask(GetCurrentProcess(), &proc_mask, &sys_mask) ? 1 : 0;

    int perf_cores = 0;
    int all_phys_cores = 0;
    DWORD len = 0;
    (void)GetLogicalProcessorInformationEx(RelationProcessorCore, NULL, &len);
    if (len > 0UL && GetLastError() == ERROR_INSUFFICIENT_BUFFER) {
        uint8_t *buf = (uint8_t *)malloc((size_t)len);
        if (buf) {
            if (GetLogicalProcessorInformationEx(
                    RelationProcessorCore,
                    (PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX)(void *)buf,
                    &len)) {
                BYTE max_eff = 0;
                DWORD off = 0;
                while (off + sizeof(DWORD) * 2U <= len) {
                    PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX rec =
                        (PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX)(void *)(buf + off);
                    if (rec->Size == 0UL || off + rec->Size > len) break;
                    if (rec->Relationship == RelationProcessorCore) {
                        int in_aff = 0;
                        for (WORD g = 0; g < rec->Processor.GroupCount; g++) {
                            KAFFINITY gm = rec->Processor.GroupMask[g].Mask;
                            if (have_aff && proc_mask != 0 && rec->Processor.GroupMask[g].Group == 0) {
                                if ((gm & (KAFFINITY)proc_mask) != 0) in_aff = 1;
                            } else if (gm != 0) {
                                in_aff = 1;
                            }
                        }
                        if (in_aff) {
                            all_phys_cores++;
                            if (rec->Processor.EfficiencyClass > max_eff) {
                                max_eff = rec->Processor.EfficiencyClass;
                            }
                        }
                    }
                    off += rec->Size;
                }

                off = 0;
                while (off + sizeof(DWORD) * 2U <= len) {
                    PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX rec =
                        (PSYSTEM_LOGICAL_PROCESSOR_INFORMATION_EX)(void *)(buf + off);
                    if (rec->Size == 0UL || off + rec->Size > len) break;
                    if (rec->Relationship == RelationProcessorCore) {
                        int in_aff = 0;
                        for (WORD g = 0; g < rec->Processor.GroupCount; g++) {
                            KAFFINITY gm = rec->Processor.GroupMask[g].Mask;
                            if (have_aff && proc_mask != 0 && rec->Processor.GroupMask[g].Group == 0) {
                                if ((gm & (KAFFINITY)proc_mask) != 0) in_aff = 1;
                            } else if (gm != 0) {
                                in_aff = 1;
                            }
                        }
                        if (in_aff && rec->Processor.EfficiencyClass == max_eff) {
                            perf_cores++;
                        }
                    }
                    off += rec->Size;
                }
            }
            free(buf);
        }
    }

    if (perf_cores <= 0) {
        perf_cores = all_phys_cores;
    }
    if (perf_cores <= 0) {
        if (have_aff && proc_mask != 0) {
            perf_cores = win_popcount_mask((ULONG_PTR)proc_mask);
        } else {
            SYSTEM_INFO si;
            memset(&si, 0, sizeof(si));
            GetSystemInfo(&si);
            perf_cores = (int)si.dwNumberOfProcessors;
        }
    }
    if (perf_cores < 1) perf_cores = 1;

    MEMORYSTATUSEX ms;
    memset(&ms, 0, sizeof(ms));
    ms.dwLength = sizeof(ms);
    uint64_t host_mb = 4096ULL;
    if (GlobalMemoryStatusEx(&ms) && ms.ullTotalPhys > 0ULL) {
        host_mb = (uint64_t)(ms.ullTotalPhys / (1024ULL * 1024ULL));
    }
    if (host_mb < 1024ULL) host_mb = 1024ULL;

    int quota_cores = perf_cores;
    uint64_t limit_mb = host_mb;
    int is_container = 0;

    JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli;
    memset(&jeli, 0, sizeof(jeli));
    DWORD jret = 0;
    if (QueryInformationJobObject(NULL, JobObjectExtendedLimitInformation,
                                  &jeli, (DWORD)sizeof(jeli), &jret)) {
        DWORD flags = jeli.BasicLimitInformation.LimitFlags;
        if ((flags & JOB_OBJECT_LIMIT_AFFINITY) && jeli.BasicLimitInformation.Affinity != 0) {
            int jc = win_popcount_mask(jeli.BasicLimitInformation.Affinity);
            if (jc >= 1 && jc < quota_cores) {
                quota_cores = jc;
                is_container = 1;
            }
        }
        if ((flags & JOB_OBJECT_LIMIT_JOB_MEMORY) && jeli.JobMemoryLimit > 0U) {
            uint64_t jmb = (uint64_t)jeli.JobMemoryLimit / (1024ULL * 1024ULL);
            if (jmb > 0ULL && jmb < limit_mb) {
                limit_mb = jmb;
                is_container = 1;
            }
        } else if ((flags & JOB_OBJECT_LIMIT_PROCESS_MEMORY) && jeli.ProcessMemoryLimit > 0U) {
            uint64_t pmb = (uint64_t)jeli.ProcessMemoryLimit / (1024ULL * 1024ULL);
            if (pmb > 0ULL && pmb < limit_mb) {
                limit_mb = pmb;
                is_container = 1;
            }
        }
    }

    ULONG highest_node = 0;
    int numa_nodes = 1;
    if (GetNumaHighestNodeNumber(&highest_node)) {
        numa_nodes = (int)highest_node + 1;
        if (numa_nodes < 1) numa_nodes = 1;
    }

    out->hw_perf_cores = perf_cores;
    out->quota_cores = quota_cores;
    out->c_cores = (perf_cores < quota_cores) ? perf_cores : quota_cores;
    if (out->c_cores < 1) out->c_cores = 1;
    out->numa_nodes = numa_nodes;
    out->host_ram_mb = host_mb;
    out->limit_ram_mb = limit_mb;
    out->eff_ram_mb = (host_mb < limit_mb) ? host_mb : limit_mb;
    if (out->eff_ram_mb < 1024ULL) out->eff_ram_mb = 1024ULL;
    out->is_container = is_container;
}

uint64_t frdc_sys_now_ms(void) {
    return (uint64_t)GetTickCount64();
}

uint64_t frdc_sys_worker_rss_mb(const frdc_sys_worker_t *w, int accurate) {
    (void)accurate;
    if (!w) return 0ULL;

    HANDLE h = NULL;
    int owned = 0;
    if (w->proc_handle != (intptr_t)-1 && w->proc_handle != 0) {
        h = (HANDLE)w->proc_handle;
    } else if (w->pid > 0ULL) {
        h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)w->pid);
        owned = (h != NULL);
    }
    if (!h) return 0ULL;

    PROCESS_MEMORY_COUNTERS_EX pmc;
    memset(&pmc, 0, sizeof(pmc));
    pmc.cb = (DWORD)sizeof(pmc);
    uint64_t mb = 0ULL;
    if (K32GetProcessMemoryInfo(h, (PROCESS_MEMORY_COUNTERS *)(void *)&pmc, (DWORD)sizeof(pmc))) {
        SIZE_T bytes = (pmc.PrivateUsage > 0U) ? pmc.PrivateUsage : pmc.WorkingSetSize;
        mb = (uint64_t)(bytes / (1024ULL * 1024ULL));
    }
    if (owned) CloseHandle(h);
    return mb;
}

frdc_mem_pressure_t frdc_sys_host_mem_pressure(uint64_t *used_mb, uint64_t *limit_mb) {
    uint64_t u_mb = 0ULL;
    uint64_t l_mb = 0ULL;
    frdc_mem_pressure_t level = FRDC_MEM_PRESSURE_NONE;

    MEMORYSTATUSEX ms;
    memset(&ms, 0, sizeof(ms));
    ms.dwLength = sizeof(ms);
    if (GlobalMemoryStatusEx(&ms)) {
        l_mb = (uint64_t)(ms.ullTotalPhys / (1024ULL * 1024ULL));
        uint64_t avail_mb = (uint64_t)(ms.ullAvailPhys / (1024ULL * 1024ULL));
        u_mb = (l_mb > avail_mb) ? (l_mb - avail_mb) : 0ULL;
        if (ms.dwMemoryLoad >= 92UL) {
            level = FRDC_MEM_PRESSURE_CRIT;
        } else if (ms.dwMemoryLoad >= 85UL) {
            level = FRDC_MEM_PRESSURE_WARN;
        }
    }

    HANDLE hNotif = CreateMemoryResourceNotification(LowMemoryResourceNotification);
    if (hNotif) {
        BOOL low_mem = FALSE;
        if (QueryMemoryResourceNotification(hNotif, &low_mem) && low_mem) {
            level = FRDC_MEM_PRESSURE_CRIT;
        }
        CloseHandle(hNotif);
    }

    if (used_mb) *used_mb = u_mb;
    if (limit_mb) *limit_mb = l_mb;
    return level;
}

/* -------------------------------------------------------------------------
 * Owner-SID Security Descriptor for Named Pipes
 * ------------------------------------------------------------------------- */

static PSECURITY_DESCRIPTOR win_create_owner_sd(void) {
    PSECURITY_DESCRIPTOR sd = NULL;
    HANDLE hTok = NULL;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &hTok)) {
        return NULL;
    }

    DWORD needed = 0;
    (void)GetTokenInformation(hTok, TokenUser, NULL, 0, &needed);
    if (needed > 0UL) {
        TOKEN_USER *tu = (TOKEN_USER *)malloc((size_t)needed);
        if (tu) {
            if (GetTokenInformation(hTok, TokenUser, tu, needed, &needed)) {
                LPWSTR sid_str = NULL;
                if (ConvertSidToStringSidW(tu->User.Sid, &sid_str) && sid_str) {
                    wchar_t sddl[256];
                    size_t pos = 0U;
                    sddl[0] = L'\0';
                    if (win_wstr_append(sddl, 256U, &pos, L"D:(A;;GA;;;") == 0 &&
                        win_wstr_append(sddl, 256U, &pos, sid_str) == 0 &&
                        win_wstr_append(sddl, 256U, &pos, L")") == 0) {
                        (void)ConvertStringSecurityDescriptorToSecurityDescriptorW(
                            sddl, SDDL_REVISION_1, &sd, NULL);
                    }
                    LocalFree(sid_str);
                }
            }
            free(tu);
        }
    }
    CloseHandle(hTok);
    return sd;
}

/* -------------------------------------------------------------------------
 * Windows IOCP Event Loop, 16-Acceptor Named Pipe Server, and Job Objects
 * ------------------------------------------------------------------------- */

typedef enum {
    WIN_OP_CLIENT_ACCEPT = 1,
    WIN_OP_WORKER_ACCEPT = 2,
    WIN_OP_READ = 3,
    WIN_OP_WRITE = 4,
    WIN_OP_WORKER_EXIT = 5,
    WIN_OP_SIGNAL = 6
} win_op_kind_t;

typedef struct win_io_op {
    OVERLAPPED    ov;
    win_op_kind_t kind;
    void         *owner;
} win_io_op_t;

typedef struct win_client_acc {
    win_io_op_t op;
    HANDLE      pipe;
    int         pending;
} win_client_acc_t;

typedef struct win_worker_acc {
    win_io_op_t            op;
    HANDLE                 pipe;
    uintptr_t              tag;
    int                    pending;
    int                    cancelled;
    struct win_worker_acc *next;
} win_worker_acc_t;

typedef struct win_conn {
    HANDLE           h;
    uintptr_t        tag;
    int              closed;
    int              close_emitted;
    int              want_write;
    int              read_pending;
    int              need_rearm_read;
    int              write_pending;
    win_io_op_t      read_op;
    uint8_t          read_buf[65536];
    struct win_conn *next;
} win_conn_t;

typedef struct win_write_op {
    win_io_op_t op;
    uint8_t     payload[1];
} win_write_op_t;

typedef struct win_worker_watch {
    win_io_op_t              op;
    HANDLE                   iocp;
    HANDLE                   proc_handle;
    HANDLE                   wait_handle;
    uint64_t                 spawn_pid;
    uintptr_t                tag;
    volatile LONG            dispatched;
    int                      consumed;
    int                      cancelled;
    struct win_worker_watch *next;
} win_worker_watch_t;

struct frdc_ow_loop {
    HANDLE               iocp;
    HANDLE               job_handle;
    PSECURITY_DESCRIPTOR sd;
    wchar_t              w_listen_path[FRDC_PATH_MAX];
    win_client_acc_t     acceptors[FRDC_WIN_ACCEPTOR_COUNT];
    win_worker_acc_t    *worker_accs;
    win_conn_t          *conns;
    win_worker_watch_t  *watches;
    frdc_ow_event_t     *pending;
    size_t               pending_head;
    size_t               pending_len;
    size_t               pending_cap;
    uint64_t             worker_seq;
    int                  destroying;
    int                  ctrl_installed;
};

static PVOID volatile g_win_sig_iocp = NULL;
static win_io_op_t g_win_sig_op;

static BOOL WINAPI win_ctrl_handler(DWORD ctrl_type) {
    if (ctrl_type == CTRL_C_EVENT || ctrl_type == CTRL_BREAK_EVENT ||
        ctrl_type == CTRL_CLOSE_EVENT || ctrl_type == CTRL_SHUTDOWN_EVENT) {
        HANDLE iocp = (HANDLE)InterlockedCompareExchangePointer(&g_win_sig_iocp, NULL, NULL);
        if (iocp != NULL) {
            (void)PostQueuedCompletionStatus(iocp, ctrl_type, 0, &g_win_sig_op.ov);
            return TRUE;
        }
    }
    return FALSE;
}

static int win_push_pending(frdc_ow_loop_t *loop, const frdc_ow_event_t *ev) {
    if (loop->pending_head > 0U && loop->pending_head == loop->pending_len) {
        loop->pending_head = 0U;
        loop->pending_len = 0U;
    }
    if (loop->pending_len == loop->pending_cap) {
        if (loop->pending_head > 0U) {
            size_t rem = loop->pending_len - loop->pending_head;
            if (rem > 0U) {
                memmove(loop->pending, loop->pending + loop->pending_head,
                        rem * sizeof(frdc_ow_event_t));
            }
            loop->pending_head = 0U;
            loop->pending_len = rem;
        }
        if (loop->pending_len == loop->pending_cap) {
            size_t ncap = (loop->pending_cap == 0U) ? 64U : (loop->pending_cap * 2U);
            frdc_ow_event_t *np = (frdc_ow_event_t *)realloc(
                loop->pending, ncap * sizeof(frdc_ow_event_t));
            if (!np) return -1;
            loop->pending = np;
            loop->pending_cap = ncap;
        }
    }
    loop->pending[loop->pending_len++] = *ev;
    return 0;
}

static win_conn_t *win_conn_find(frdc_ow_loop_t *loop, HANDLE h) {
    for (win_conn_t *c = loop->conns; c != NULL; c = c->next) {
        if (!c->closed && c->h == h) return c;
    }
    return NULL;
}

static void win_conn_unlink(frdc_ow_loop_t *loop, win_conn_t *target) {
    win_conn_t **pp = &loop->conns;
    while (*pp != NULL) {
        if (*pp == target) {
            *pp = target->next;
            target->next = NULL;
            return;
        }
        pp = &(*pp)->next;
    }
}

static void win_worker_acc_unlink(frdc_ow_loop_t *loop, win_worker_acc_t *target) {
    win_worker_acc_t **pp = &loop->worker_accs;
    while (*pp != NULL) {
        if (*pp == target) {
            *pp = target->next;
            target->next = NULL;
            return;
        }
        pp = &(*pp)->next;
    }
}

static void win_watch_unlink(frdc_ow_loop_t *loop, win_worker_watch_t *target) {
    win_worker_watch_t **pp = &loop->watches;
    while (*pp != NULL) {
        if (*pp == target) {
            *pp = target->next;
            target->next = NULL;
            return;
        }
        pp = &(*pp)->next;
    }
}

static int win_post_client_acceptor(frdc_ow_loop_t *loop, win_client_acc_t *slot) {
    SECURITY_ATTRIBUTES sa;
    SECURITY_ATTRIBUTES *psa = NULL;
    if (loop->sd) {
        memset(&sa, 0, sizeof(sa));
        sa.nLength = (DWORD)sizeof(sa);
        sa.lpSecurityDescriptor = loop->sd;
        sa.bInheritHandle = FALSE;
        psa = &sa;
    }

    HANDLE pipe = CreateNamedPipeW(
        loop->w_listen_path,
        PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        PIPE_UNLIMITED_INSTANCES,
        65536UL,
        65536UL,
        0UL,
        psa);
    if (pipe == INVALID_HANDLE_VALUE) {
        return -1;
    }

    if (CreateIoCompletionPort(pipe, loop->iocp, 0, 0) == NULL) {
        CloseHandle(pipe);
        return -1;
    }

    memset(&slot->op.ov, 0, sizeof(slot->op.ov));
    slot->op.kind = WIN_OP_CLIENT_ACCEPT;
    slot->op.owner = slot;
    slot->pipe = pipe;
    slot->pending = 1;

    BOOL ok = ConnectNamedPipe(pipe, &slot->op.ov);
    if (!ok) {
        DWORD err = GetLastError();
        if (err == ERROR_IO_PENDING) {
            return 0;
        }
        if (err == ERROR_PIPE_CONNECTED) {
            if (!PostQueuedCompletionStatus(loop->iocp, 0, 0, &slot->op.ov)) {
                slot->pending = 0;
                slot->pipe = INVALID_HANDLE_VALUE;
                CloseHandle(pipe);
                return -1;
            }
            return 0;
        }
        slot->pending = 0;
        slot->pipe = INVALID_HANDLE_VALUE;
        CloseHandle(pipe);
        return -1;
    }
    return 0;
}

static int win_post_conn_read(win_conn_t *conn, DWORD *err_out) {
    if (err_out) *err_out = 0UL;
    if (!conn || conn->closed || conn->h == INVALID_HANDLE_VALUE) return -1;
    if (conn->read_pending) return 0;

    memset(&conn->read_op.ov, 0, sizeof(conn->read_op.ov));
    conn->read_op.kind = WIN_OP_READ;
    conn->read_op.owner = conn;
    conn->read_pending = 1;
    conn->need_rearm_read = 0;

    BOOL ok = ReadFile(conn->h, conn->read_buf, (DWORD)sizeof(conn->read_buf),
                       NULL, &conn->read_op.ov);
    if (!ok) {
        DWORD err = GetLastError();
        if (err == ERROR_IO_PENDING) {
            return 0;
        }
        conn->read_pending = 0;
        if (err_out) *err_out = err;
        return -1;
    }
    return 0;
}

frdc_ow_loop_t *frdc_sys_loop_create(const char *listen_path, char *err_buf, size_t err_cap) {
    if (!listen_path || listen_path[0] == '\0') {
        win_set_err(err_buf, err_cap, "Empty listen pipe path", 0UL);
        return NULL;
    }

    frdc_ow_loop_t *loop = (frdc_ow_loop_t *)calloc(1U, sizeof(frdc_ow_loop_t));
    if (!loop) {
        win_set_err(err_buf, err_cap, "Out of memory allocating loop", ERROR_OUTOFMEMORY);
        return NULL;
    }
    for (int i = 0; i < FRDC_WIN_ACCEPTOR_COUNT; i++) {
        loop->acceptors[i].pipe = INVALID_HANDLE_VALUE;
    }

    if (win_utf8_to_wide(listen_path, loop->w_listen_path, (int)FRDC_PATH_MAX) != 0) {
        win_set_err(err_buf, err_cap, "Invalid UTF-8 listen pipe path", GetLastError());
        free(loop);
        return NULL;
    }

    loop->iocp = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, 1);
    if (!loop->iocp) {
        win_set_err(err_buf, err_cap, "CreateIoCompletionPort failed", GetLastError());
        free(loop);
        return NULL;
    }

    /* Fail-open Job Object for automatic child cleanup on Overwatch exit */
    HANDLE job = CreateJobObjectW(NULL, NULL);
    if (job) {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli;
        memset(&jeli, 0, sizeof(jeli));
        jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if (SetInformationJobObject(job, JobObjectExtendedLimitInformation,
                                    &jeli, (DWORD)sizeof(jeli))) {
            loop->job_handle = job;
        } else {
            CloseHandle(job);
        }
    }

    loop->sd = win_create_owner_sd();

    memset(&g_win_sig_op, 0, sizeof(g_win_sig_op));
    g_win_sig_op.kind = WIN_OP_SIGNAL;
    g_win_sig_op.owner = NULL;
    (void)InterlockedExchangePointer(&g_win_sig_iocp, (PVOID)loop->iocp);
    if (SetConsoleCtrlHandler(win_ctrl_handler, TRUE)) {
        loop->ctrl_installed = 1;
    }

    int posted = 0;
    for (int i = 0; i < FRDC_WIN_ACCEPTOR_COUNT; i++) {
        if (win_post_client_acceptor(loop, &loop->acceptors[i]) == 0) {
            posted++;
        }
    }
    if (posted == 0) {
        win_set_err(err_buf, err_cap, "Failed to create Named Pipe acceptor pool", GetLastError());
        frdc_sys_loop_destroy(loop);
        return NULL;
    }

    return loop;
}

void frdc_sys_loop_destroy(frdc_ow_loop_t *loop) {
    if (!loop) return;
    loop->destroying = 1;

    if (loop->ctrl_installed) {
        (void)SetConsoleCtrlHandler(win_ctrl_handler, FALSE);
        loop->ctrl_installed = 0;
    }
    (void)InterlockedExchangePointer(&g_win_sig_iocp, NULL);

    for (win_worker_watch_t *w = loop->watches; w != NULL; w = w->next) {
        if (w->wait_handle) {
            (void)UnregisterWaitEx(w->wait_handle, INVALID_HANDLE_VALUE);
            w->wait_handle = NULL;
        }
        if (w->proc_handle) {
            CloseHandle(w->proc_handle);
            w->proc_handle = NULL;
        }
    }

    for (int i = 0; i < FRDC_WIN_ACCEPTOR_COUNT; i++) {
        if (loop->acceptors[i].pipe != INVALID_HANDLE_VALUE) {
            (void)CancelIoEx(loop->acceptors[i].pipe, NULL);
            CloseHandle(loop->acceptors[i].pipe);
            loop->acceptors[i].pipe = INVALID_HANDLE_VALUE;
        }
    }

    for (win_worker_acc_t *wa = loop->worker_accs; wa != NULL; wa = wa->next) {
        if (wa->pipe != INVALID_HANDLE_VALUE) {
            (void)CancelIoEx(wa->pipe, NULL);
            CloseHandle(wa->pipe);
            wa->pipe = INVALID_HANDLE_VALUE;
        }
    }

    for (win_conn_t *c = loop->conns; c != NULL; c = c->next) {
        c->closed = 1;
        if (c->h != INVALID_HANDLE_VALUE) {
            (void)CancelIoEx(c->h, NULL);
            CloseHandle(c->h);
            c->h = INVALID_HANDLE_VALUE;
        }
    }

    /* Drain any aborted overlapped write packets before closing IOCP */
    if (loop->iocp) {
        for (;;) {
            DWORD bytes = 0;
            ULONG_PTR key = 0;
            LPOVERLAPPED ov = NULL;
            BOOL ok = GetQueuedCompletionStatus(loop->iocp, &bytes, &key, &ov, 0);
            (void)ok;
            if (!ov) break;
            win_io_op_t *op = (win_io_op_t *)(void *)ov;
            if (op->kind == WIN_OP_WRITE) {
                free(op);
            }
        }
        CloseHandle(loop->iocp);
        loop->iocp = NULL;
    }

    while (loop->watches) {
        win_worker_watch_t *w = loop->watches;
        loop->watches = w->next;
        free(w);
    }
    while (loop->worker_accs) {
        win_worker_acc_t *wa = loop->worker_accs;
        loop->worker_accs = wa->next;
        free(wa);
    }
    while (loop->conns) {
        win_conn_t *c = loop->conns;
        loop->conns = c->next;
        free(c);
    }

    if (loop->job_handle) {
        CloseHandle(loop->job_handle);
        loop->job_handle = NULL;
    }
    if (loop->sd) {
        LocalFree(loop->sd);
        loop->sd = NULL;
    }

    free(loop->pending);
    free(loop);
}

int frdc_sys_loop_add_conn(frdc_ow_loop_t *loop, intptr_t handle, uintptr_t tag) {
    if (!loop) return -1;
    HANDLE h = (HANDLE)handle;
    if (h == INVALID_HANDLE_VALUE || h == NULL) return -1;

    win_conn_t *existing = win_conn_find(loop, h);
    if (existing) {
        existing->tag = tag;
        return 0;
    }

    win_conn_t *conn = (win_conn_t *)calloc(1U, sizeof(win_conn_t));
    if (!conn) return -1;
    conn->h = h;
    conn->tag = tag;
    conn->next = loop->conns;
    loop->conns = conn;

    DWORD err = 0;
    if (win_post_conn_read(conn, &err) != 0) {
        conn->close_emitted = 1;
        frdc_ow_event_t oe;
        memset(&oe, 0, sizeof(oe));
        oe.kind = FRDC_EV_CLOSE;
        oe.tag = tag;
        oe.handle = handle;
        oe.status = (int)err;
        (void)win_push_pending(loop, &oe);
    }
    return 0;
}

int frdc_sys_loop_del_conn(frdc_ow_loop_t *loop, intptr_t handle) {
    if (!loop) return -1;
    HANDLE h = (HANDLE)handle;
    if (h == INVALID_HANDLE_VALUE || h == NULL) return -1;

    win_conn_t *conn = win_conn_find(loop, h);
    if (!conn) return 0;

    conn->closed = 1;
    conn->need_rearm_read = 0;
    (void)CancelIoEx(conn->h, NULL);
    if (conn->read_pending == 0 && conn->write_pending == 0) {
        win_conn_unlink(loop, conn);
        free(conn);
    }
    return 0;
}

int frdc_sys_loop_set_write(frdc_ow_loop_t *loop, intptr_t handle, int want_write) {
    if (!loop) return -1;
    HANDLE h = (HANDLE)handle;
    if (h == INVALID_HANDLE_VALUE || h == NULL) return -1;

    win_conn_t *conn = win_conn_find(loop, h);
    if (!conn) return -1;
    conn->want_write = want_write ? 1 : 0;
    return 0;
}

int frdc_sys_conn_read(intptr_t handle, uint8_t *buf, size_t cap, int64_t *nread) {
    (void)handle;
    (void)buf;
    (void)cap;
    if (nread) *nread = 0;
    return 0;
}

int frdc_sys_conn_write(
    frdc_ow_loop_t *loop,
    intptr_t handle,
    uintptr_t tag,
    const uint8_t *buf,
    size_t len,
    size_t *written)
{
    (void)tag;
    if (written) *written = 0U;
    if (!loop) return -1;
    HANDLE h = (HANDLE)handle;
    if (h == INVALID_HANDLE_VALUE || h == NULL) return -1;
    if (len == 0U) return 0;
    if (!buf) return -1;

    win_conn_t *conn = win_conn_find(loop, h);
    if (!conn || conn->closed) return -1;

    size_t chunk = (len > 0x40000000U) ? 0x40000000U : len;
    win_write_op_t *wop = (win_write_op_t *)malloc(offsetof(win_write_op_t, payload) + chunk);
    if (!wop) return -1;

    memset(&wop->op.ov, 0, sizeof(wop->op.ov));
    wop->op.kind = WIN_OP_WRITE;
    wop->op.owner = conn;
    memcpy(wop->payload, buf, chunk);

    conn->write_pending++;
    BOOL ok = WriteFile(conn->h, wop->payload, (DWORD)chunk, NULL, &wop->op.ov);
    if (!ok) {
        DWORD err = GetLastError();
        if (err != ERROR_IO_PENDING) {
            conn->write_pending--;
            free(wop);
            return -1;
        }
    }

    if (written) *written = chunk;
    return 0;
}

void frdc_sys_conn_close(frdc_ow_loop_t *loop, intptr_t handle) {
    HANDLE h = (HANDLE)handle;
    if (h == INVALID_HANDLE_VALUE || h == NULL) return;

    if (loop) {
        for (win_conn_t *conn = loop->conns; conn != NULL; conn = conn->next) {
            if (conn->h == h) {
                conn->closed = 1;
                conn->need_rearm_read = 0;
                (void)CancelIoEx(conn->h, NULL);
                CloseHandle(conn->h);
                conn->h = INVALID_HANDLE_VALUE;
                if (conn->read_pending == 0 && conn->write_pending == 0) {
                    win_conn_unlink(loop, conn);
                    free(conn);
                }
                return;
            }
        }
    }
    CloseHandle(h);
}

/* -------------------------------------------------------------------------
 * Worker UTF-16 environment block, .cmd shim unwrap, and CreateProcessW
 * ------------------------------------------------------------------------- */

static int win_wkey_ieq(const wchar_t *entry, size_t klen, const wchar_t *target) {
    size_t tlen = wcslen(target);
    if (klen != tlen) return 0;
    for (size_t i = 0U; i < klen; i++) {
        wchar_t a = entry[i];
        wchar_t b = target[i];
        if (a >= L'A' && a <= L'Z') a = (wchar_t)(a + (L'a' - L'A'));
        if (b >= L'A' && b <= L'Z') b = (wchar_t)(b + (L'a' - L'A'));
        if (a != b) return 0;
    }
    return 1;
}

static int win_wentry_is_override(const wchar_t *entry, const wchar_t *const *keys, size_t n_keys) {
    const wchar_t *eq = wcschr(entry, L'=');
    if (!eq || eq == entry) return 0;
    size_t klen = (size_t)(eq - entry);
    for (size_t i = 0U; i < n_keys; i++) {
        if (win_wkey_ieq(entry, klen, keys[i])) return 1;
    }
    return 0;
}

static wchar_t *win_build_worker_env(const frdc_worker_spawn_spec_t *spec, const char *pipe_path) {
    static const wchar_t *const override_keys[9] = {
        L"FRDC_OVERWATCH_MANAGED",
        L"FRDC_WORKER_PIPE",
        L"JULIA_NUM_THREADS",
        L"JULIA_NUM_GC_THREADS",
        L"JULIA_HEAP_SIZE_HINT",
        L"OPENBLAS_NUM_THREADS",
        L"JULIA_OBJCACHE",
        L"FRDC_WORKER_MEM_BUDGET_MB",
        L"FRDC_CACHE_MAX_MB"
    };

    char kv[9][320];
    int t_def = (spec->t_def > 0) ? spec->t_def : 1;
    int t_int = (spec->t_int > 0) ? spec->t_int : 0;
    int gc_m = (spec->gc_mark > 0) ? spec->gc_mark : 1;
    int gc_s = (spec->gc_sweep > 0) ? spec->gc_sweep : 0;
    int blas = (spec->blas_threads > 0) ? spec->blas_threads : 1;

    (void)snprintf(kv[0], sizeof(kv[0]), "FRDC_OVERWATCH_MANAGED=1");
    (void)snprintf(kv[1], sizeof(kv[1]), "FRDC_WORKER_PIPE=%.255s", pipe_path);
    if (t_int > 0) {
        (void)snprintf(kv[2], sizeof(kv[2]), "JULIA_NUM_THREADS=%d,%d", t_def, t_int);
    } else {
        (void)snprintf(kv[2], sizeof(kv[2]), "JULIA_NUM_THREADS=%d", t_def);
    }
    if (gc_s > 0) {
        (void)snprintf(kv[3], sizeof(kv[3]), "JULIA_NUM_GC_THREADS=%d,%d", gc_m, gc_s);
    } else {
        (void)snprintf(kv[3], sizeof(kv[3]), "JULIA_NUM_GC_THREADS=%d", gc_m);
    }
    (void)snprintf(kv[4], sizeof(kv[4]), "JULIA_HEAP_SIZE_HINT=%lluM",
                   (unsigned long long)(spec->heap_hint_mb > 0ULL ? spec->heap_hint_mb : 768ULL));
    (void)snprintf(kv[5], sizeof(kv[5]), "OPENBLAS_NUM_THREADS=%d", blas);
    (void)snprintf(kv[6], sizeof(kv[6]), "JULIA_OBJCACHE=%d", spec->objcache_enabled ? 1 : 0);
    (void)snprintf(kv[7], sizeof(kv[7]), "FRDC_WORKER_MEM_BUDGET_MB=%llu",
                   (unsigned long long)spec->worker_budget_mb);
    (void)snprintf(kv[8], sizeof(kv[8]), "FRDC_CACHE_MAX_MB=%llu",
                   (unsigned long long)spec->cache_max_mb);

    wchar_t wkv[9][384];
    size_t extra_wchars = 1U;
    for (int i = 0; i < 9; i++) {
        if (win_utf8_to_wide(kv[i], wkv[i], 384) != 0) return NULL;
        extra_wchars += wcslen(wkv[i]) + 1U;
    }

    LPWCH parent_env = GetEnvironmentStringsW();
    size_t parent_wchars = 0U;
    if (parent_env) {
        const wchar_t *p = parent_env;
        while (*p != L'\0') {
            size_t elen = wcslen(p);
            if (!win_wentry_is_override(p, override_keys, 9U)) {
                parent_wchars += elen + 1U;
            }
            p += elen + 1U;
        }
    }

    wchar_t *block = (wchar_t *)malloc((parent_wchars + extra_wchars + 2U) * sizeof(wchar_t));
    if (!block) {
        if (parent_env) FreeEnvironmentStringsW(parent_env);
        return NULL;
    }

    size_t pos = 0U;
    if (parent_env) {
        const wchar_t *p = parent_env;
        while (*p != L'\0') {
            size_t elen = wcslen(p);
            if (!win_wentry_is_override(p, override_keys, 9U)) {
                memcpy(block + pos, p, (elen + 1U) * sizeof(wchar_t));
                pos += elen + 1U;
            }
            p += elen + 1U;
        }
        FreeEnvironmentStringsW(parent_env);
    }

    for (int i = 0; i < 9; i++) {
        size_t elen = wcslen(wkv[i]);
        memcpy(block + pos, wkv[i], (elen + 1U) * sizeof(wchar_t));
        pos += elen + 1U;
    }
    block[pos] = L'\0';
    return block;
}

/* Unwrap Windows dev shim (.cmd/.bat) to launch julia.exe directly without cmd.exe */
static int win_try_unwrap_cmd_shim(
    const wchar_t *w_engine_path,
    wchar_t *wcmd_out,
    size_t wcmd_cap)
{
    HANDLE hFile = CreateFileW(
        w_engine_path,
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        NULL);
    if (hFile == INVALID_HANDLE_VALUE) return 0;

    char buf[8192];
    DWORD nread = 0;
    BOOL rok = ReadFile(hFile, buf, (DWORD)(sizeof(buf) - 1U), &nread, NULL);
    CloseHandle(hFile);
    if (!rok || nread == 0UL) return 0;
    buf[nread] = '\0';

    const char *proj = strstr(buf, "--project=");
    if (!proj) return 0;
    const char *p = proj + 10;
    char proj_utf8[FRDC_PATH_MAX];
    size_t plen = 0U;
    if (*p == '"') {
        p++;
        while (*p != '\0' && *p != '"' && *p != '\r' && *p != '\n' &&
               plen + 1U < sizeof(proj_utf8)) {
            proj_utf8[plen++] = *p++;
        }
    } else {
        while (*p != '\0' && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n' &&
               plen + 1U < sizeof(proj_utf8)) {
            proj_utf8[plen++] = *p++;
        }
    }
    proj_utf8[plen] = '\0';
    if (plen == 0U) return 0;

    wchar_t w_proj[FRDC_PATH_MAX];
    if (win_utf8_to_wide(proj_utf8, w_proj, (int)FRDC_PATH_MAX) != 0) return 0;
    size_t wp_len = wcslen(w_proj);
    while (wp_len > 3U && (w_proj[wp_len - 1U] == L'\\' || w_proj[wp_len - 1U] == L'/')) {
        w_proj[--wp_len] = L'\0';
    }

    wchar_t w_julia[FRDC_PATH_MAX];
    w_julia[0] = L'\0';
    DWORD ev_len = GetEnvironmentVariableW(L"FRDC_JULIA", w_julia, (DWORD)FRDC_PATH_MAX);
    if (ev_len > 0UL && ev_len < (DWORD)FRDC_PATH_MAX) {
        /* Strip surrounding double quotes if present */
        size_t jlen = wcslen(w_julia);
        if (jlen >= 2U && w_julia[0] == L'"' && w_julia[jlen - 1U] == L'"') {
            memmove(w_julia, w_julia + 1, (jlen - 2U) * sizeof(wchar_t));
            w_julia[jlen - 2U] = L'\0';
        }
    } else {
        DWORD sp = SearchPathW(NULL, L"julia.exe", NULL, (DWORD)FRDC_PATH_MAX, w_julia, NULL);
        if (sp == 0UL || sp >= (DWORD)FRDC_PATH_MAX) {
            size_t jp = 0U;
            w_julia[0] = L'\0';
            (void)win_wstr_append(w_julia, FRDC_PATH_MAX, &jp, L"julia.exe");
        }
    }

    size_t pos = 0U;
    wcmd_out[0] = L'\0';
    if (win_wstr_append(wcmd_out, wcmd_cap, &pos, L"\"") != 0 ||
        win_wstr_append(wcmd_out, wcmd_cap, &pos, w_julia) != 0 ||
        win_wstr_append(wcmd_out, wcmd_cap, &pos, L"\" --startup-file=no --project=\"") != 0 ||
        win_wstr_append(wcmd_out, wcmd_cap, &pos, w_proj) != 0 ||
        win_wstr_append(wcmd_out, wcmd_cap, &pos, L"\" -m Friedman __worker") != 0) {
        return 0;
    }
    return 1;
}

static VOID CALLBACK win_worker_exit_cb(PVOID lpParameter, BOOLEAN TimerOrWaitFired) {
    (void)TimerOrWaitFired;
    win_worker_watch_t *w = (win_worker_watch_t *)lpParameter;
    if (!w) return;
    if (InterlockedCompareExchange(&w->dispatched, 1L, 0L) == 0L) {
        DWORD code = 0;
        if (!GetExitCodeProcess(w->proc_handle, &code)) {
            code = 1UL;
        }
        (void)PostQueuedCompletionStatus(w->iocp, code, 0, &w->op.ov);
    }
}

int frdc_sys_spawn_worker(
    frdc_ow_loop_t *loop,
    const frdc_worker_spawn_spec_t *spec,
    uintptr_t worker_tag,
    frdc_sys_worker_t *out,
    char *err_buf,
    size_t err_cap)
{
    if (!loop || !spec || !out || !spec->engine_path || spec->engine_path[0] == '\0') {
        win_set_err(err_buf, err_cap, "Invalid worker spawn arguments", ERROR_INVALID_PARAMETER);
        return -1;
    }

    memset(out, 0, sizeof(*out));
    out->proc_handle = (intptr_t)-1;
    out->listen_handle = (intptr_t)-1;
    out->ipc_handle = (intptr_t)-1;
    out->numa_node = spec->numa_node;

    loop->worker_seq++;
    DWORD self_pid = GetCurrentProcessId();
    int pn = snprintf(out->pipe_path, sizeof(out->pipe_path),
                      "\\\\.\\pipe\\frdc-w-%lu-%d-%llu",
                      (unsigned long)self_pid,
                      spec->worker_index,
                      (unsigned long long)loop->worker_seq);
    if (pn <= 0 || (size_t)pn >= sizeof(out->pipe_path)) {
        win_set_err(err_buf, err_cap, "Worker pipe path overflow", 0UL);
        return -1;
    }

    wchar_t w_wpipe[256];
    if (win_utf8_to_wide(out->pipe_path, w_wpipe, 256) != 0) {
        win_set_err(err_buf, err_cap, "Invalid worker pipe UTF-8", GetLastError());
        return -1;
    }

    SECURITY_ATTRIBUTES sa;
    SECURITY_ATTRIBUTES *psa = NULL;
    if (loop->sd) {
        memset(&sa, 0, sizeof(sa));
        sa.nLength = (DWORD)sizeof(sa);
        sa.lpSecurityDescriptor = loop->sd;
        sa.bInheritHandle = FALSE;
        psa = &sa;
    }

    HANDLE hPipe = CreateNamedPipeW(
        w_wpipe,
        PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        1UL,
        65536UL,
        65536UL,
        0UL,
        psa);
    if (hPipe == INVALID_HANDLE_VALUE) {
        win_set_err(err_buf, err_cap, "CreateNamedPipeW for worker failed", GetLastError());
        return -1;
    }

    if (CreateIoCompletionPort(hPipe, loop->iocp, 0, 0) == NULL) {
        DWORD e = GetLastError();
        CloseHandle(hPipe);
        win_set_err(err_buf, err_cap, "Attach worker pipe to IOCP failed", e);
        return -1;
    }

    win_worker_acc_t *wacc = (win_worker_acc_t *)calloc(1U, sizeof(win_worker_acc_t));
    if (!wacc) {
        CloseHandle(hPipe);
        win_set_err(err_buf, err_cap, "Out of memory", ERROR_OUTOFMEMORY);
        return -1;
    }
    wacc->op.kind = WIN_OP_WORKER_ACCEPT;
    wacc->op.owner = wacc;
    wacc->pipe = hPipe;
    wacc->tag = worker_tag;
    wacc->pending = 1;

    BOOL cok = ConnectNamedPipe(hPipe, &wacc->op.ov);
    if (!cok) {
        DWORD err = GetLastError();
        if (err == ERROR_PIPE_CONNECTED) {
            (void)PostQueuedCompletionStatus(loop->iocp, 0, 0, &wacc->op.ov);
        } else if (err != ERROR_IO_PENDING) {
            free(wacc);
            CloseHandle(hPipe);
            win_set_err(err_buf, err_cap, "ConnectNamedPipe for worker failed", err);
            return -1;
        }
    }
    wacc->next = loop->worker_accs;
    loop->worker_accs = wacc;

    wchar_t w_engine[FRDC_PATH_MAX];
    if (win_utf8_to_wide(spec->engine_path, w_engine, (int)FRDC_PATH_MAX) != 0) {
        wacc->cancelled = 1;
        (void)CancelIoEx(hPipe, &wacc->op.ov);
        CloseHandle(hPipe);
        wacc->pipe = INVALID_HANDLE_VALUE;
        win_set_err(err_buf, err_cap, "Invalid engine path UTF-8", GetLastError());
        return -1;
    }

    size_t wcmd_cap = (size_t)FRDC_PATH_MAX * 2U + 256U;
    wchar_t *wcmd = (wchar_t *)malloc(wcmd_cap * sizeof(wchar_t));
    if (!wcmd) {
        wacc->cancelled = 1;
        (void)CancelIoEx(hPipe, &wacc->op.ov);
        CloseHandle(hPipe);
        wacc->pipe = INVALID_HANDLE_VALUE;
        win_set_err(err_buf, err_cap, "Out of memory", ERROR_OUTOFMEMORY);
        return -1;
    }

    int unwrapped = 0;
    if (win_ends_with_cmd(spec->engine_path)) {
        unwrapped = win_try_unwrap_cmd_shim(w_engine, wcmd, wcmd_cap);
    }
    if (!unwrapped) {
        size_t pos = 0U;
        wcmd[0] = L'\0';
        int fmt_ok;
        if (win_ends_with_cmd(spec->engine_path)) {
            fmt_ok = (win_wstr_append(wcmd, wcmd_cap, &pos, L"cmd.exe /c \"\"") == 0 &&
                      win_wstr_append(wcmd, wcmd_cap, &pos, w_engine) == 0 &&
                      win_wstr_append(wcmd, wcmd_cap, &pos, L"\" __worker\"") == 0);
        } else {
            fmt_ok = (win_wstr_append(wcmd, wcmd_cap, &pos, L"\"") == 0 &&
                      win_wstr_append(wcmd, wcmd_cap, &pos, w_engine) == 0 &&
                      win_wstr_append(wcmd, wcmd_cap, &pos, L"\" __worker") == 0);
        }
        if (!fmt_ok) {
            free(wcmd);
            wacc->cancelled = 1;
            (void)CancelIoEx(hPipe, &wacc->op.ov);
            CloseHandle(hPipe);
            wacc->pipe = INVALID_HANDLE_VALUE;
            win_set_err(err_buf, err_cap, "Worker command line too long", 0UL);
            return -1;
        }
    }

    wchar_t *env_block = win_build_worker_env(spec, out->pipe_path);
    if (!env_block) {
        free(wcmd);
        wacc->cancelled = 1;
        (void)CancelIoEx(hPipe, &wacc->op.ov);
        CloseHandle(hPipe);
        wacc->pipe = INVALID_HANDLE_VALUE;
        win_set_err(err_buf, err_cap, "Out of memory building worker environment", ERROR_OUTOFMEMORY);
        return -1;
    }

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = (DWORD)sizeof(si);

    SECURITY_ATTRIBUTES nul_sa;
    memset(&nul_sa, 0, sizeof(nul_sa));
    nul_sa.nLength = (DWORD)sizeof(nul_sa);
    nul_sa.bInheritHandle = TRUE;

    HANDLE hNul = CreateFileW(
        L"NUL",
        GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        &nul_sa,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        NULL);
    BOOL inherit_handles = FALSE;
    if (hNul != INVALID_HANDLE_VALUE) {
        wchar_t dbg_buf[16];
        DWORD dbg_len = GetEnvironmentVariableW(L"FRDC_OVERWATCH_DEBUG", dbg_buf, 16);
        HANDLE hErr = hNul;
        if (dbg_len > 0UL) {
            HANDLE cur_err = GetStdHandle(STD_ERROR_HANDLE);
            if (cur_err != NULL && cur_err != INVALID_HANDLE_VALUE) {
                hErr = cur_err;
            }
        }
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdInput = hNul;
        si.hStdOutput = hNul;
        si.hStdError = hErr;
        inherit_handles = TRUE;
    }

    BOOL created = CreateProcessW(
        NULL,
        wcmd,
        NULL,
        NULL,
        inherit_handles,
        CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW,
        env_block,
        NULL,
        &si,
        &pi);
    DWORD create_err = created ? 0UL : GetLastError();

    if (hNul != INVALID_HANDLE_VALUE) CloseHandle(hNul);
    free(env_block);
    free(wcmd);

    if (!created) {
        wacc->cancelled = 1;
        (void)CancelIoEx(hPipe, &wacc->op.ov);
        CloseHandle(hPipe);
        wacc->pipe = INVALID_HANDLE_VALUE;
        win_set_err(err_buf, err_cap, "CreateProcessW failed spawning worker", create_err);
        return -1;
    }

    CloseHandle(pi.hThread);

    /* Fail-open Job Object assignment (ignores ERROR_ACCESS_DENIED on MSIX / nested jobs) */
    if (loop->job_handle) {
        (void)AssignProcessToJobObject(loop->job_handle, pi.hProcess);
    }

    HANDLE dup_proc = NULL;
    if (!DuplicateHandle(
            GetCurrentProcess(),
            pi.hProcess,
            GetCurrentProcess(),
            &dup_proc,
            PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE | SYNCHRONIZE,
            FALSE,
            0)) {
        dup_proc = NULL;
    }

    out->pid = (uint64_t)pi.dwProcessId;
    out->pgid = (uint64_t)pi.dwProcessId;
    out->proc_handle = dup_proc ? (intptr_t)dup_proc : (intptr_t)-1;
    out->listen_handle = (intptr_t)hPipe;
    out->ipc_handle = (intptr_t)-1;
    out->alive = 1;

    win_worker_watch_t *watch = (win_worker_watch_t *)calloc(1U, sizeof(win_worker_watch_t));
    if (watch) {
        watch->op.kind = WIN_OP_WORKER_EXIT;
        watch->op.owner = watch;
        watch->iocp = loop->iocp;
        watch->proc_handle = pi.hProcess;
        watch->spawn_pid = (uint64_t)pi.dwProcessId;
        watch->tag = worker_tag;
        if (RegisterWaitForSingleObject(
                &watch->wait_handle,
                pi.hProcess,
                win_worker_exit_cb,
                watch,
                INFINITE,
                WT_EXECUTEONLYONCE)) {
            watch->next = loop->watches;
            loop->watches = watch;
        } else {
            CloseHandle(pi.hProcess);
            free(watch);
        }
    } else {
        CloseHandle(pi.hProcess);
    }

    return 0;
}

void frdc_sys_worker_update_pid(frdc_sys_worker_t *w, uint64_t real_pid) {
    if (!w || real_pid == 0ULL || w->pid == real_pid) return;
    HANDLE hNew = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE | SYNCHRONIZE,
        FALSE,
        (DWORD)real_pid);
    if (hNew) {
        if (w->proc_handle != (intptr_t)-1 && w->proc_handle != 0) {
            CloseHandle((HANDLE)w->proc_handle);
        }
        w->proc_handle = (intptr_t)hNew;
        w->pid = real_pid;
    }
}

void frdc_sys_worker_kill(frdc_sys_worker_t *w, int hard) {
    if (!w) return;
    UINT code = hard ? 137U : 15U;
    if (w->proc_handle != (intptr_t)-1 && w->proc_handle != 0) {
        (void)TerminateProcess((HANDLE)w->proc_handle, code);
        return;
    }
    if (w->pid > 0ULL) {
        HANDLE h = OpenProcess(PROCESS_TERMINATE, FALSE, (DWORD)w->pid);
        if (h) {
            (void)TerminateProcess(h, code);
            CloseHandle(h);
        }
    }
}

void frdc_sys_worker_close(frdc_ow_loop_t *loop, frdc_sys_worker_t *w) {
    if (!w) return;
    if (loop) {
        /* Cancel unaccepted private worker pipe if worker died before connecting */
        if (w->listen_handle != (intptr_t)-1 && w->listen_handle != 0) {
            HANDLE lpipe = (HANDLE)w->listen_handle;
            for (win_worker_acc_t *wa = loop->worker_accs; wa != NULL; wa = wa->next) {
                if (wa->pipe == lpipe) {
                    wa->cancelled = 1;
                    (void)CancelIoEx(wa->pipe, &wa->op.ov);
                    CloseHandle(wa->pipe);
                    wa->pipe = INVALID_HANDLE_VALUE;
                    if (!wa->pending) {
                        win_worker_acc_unlink(loop, wa);
                        free(wa);
                    }
                    break;
                }
            }
        }

        /* Unregister process exit wait synchronously */
        if (w->pgid > 0ULL) {
            for (win_worker_watch_t *ww = loop->watches; ww != NULL; ww = ww->next) {
                if (ww->spawn_pid == w->pgid) {
                    if (ww->wait_handle) {
                        (void)UnregisterWaitEx(ww->wait_handle, INVALID_HANDLE_VALUE);
                        ww->wait_handle = NULL;
                    }
                    if (ww->proc_handle) {
                        CloseHandle(ww->proc_handle);
                        ww->proc_handle = NULL;
                    }
                    if (ww->dispatched == 0L || ww->consumed != 0) {
                        win_watch_unlink(loop, ww);
                        free(ww);
                    } else {
                        ww->cancelled = 1;
                    }
                    break;
                }
            }
        }
    }

    if (w->proc_handle != (intptr_t)-1 && w->proc_handle != 0) {
        CloseHandle((HANDLE)w->proc_handle);
    }
    w->proc_handle = (intptr_t)-1;
    w->listen_handle = (intptr_t)-1;
    w->ipc_handle = (intptr_t)-1;
    w->alive = 0;
}

int frdc_sys_loop_wait(
    frdc_ow_loop_t *loop,
    frdc_ow_event_t *events,
    int max_events,
    int timeout_ms)
{
    if (!loop || !events || max_events <= 0) return -1;

    int out_n = 0;
    while (loop->pending_head < loop->pending_len && out_n < max_events) {
        events[out_n++] = loop->pending[loop->pending_head++];
    }
    if (loop->pending_head == loop->pending_len) {
        loop->pending_head = 0U;
        loop->pending_len = 0U;
    }
    if (out_n > 0) return out_n;

    /* Re-arm reads that were delivered in the previous frdc_sys_loop_wait batch */
    for (win_conn_t *c = loop->conns; c != NULL; c = c->next) {
        if (!c->closed && c->need_rearm_read) {
            DWORD rerr = 0;
            if (win_post_conn_read(c, &rerr) != 0 && !c->close_emitted) {
                c->close_emitted = 1;
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_CLOSE;
                oe.tag = c->tag;
                oe.handle = (intptr_t)c->h;
                oe.status = (int)rerr;
                if (out_n < max_events) {
                    events[out_n++] = oe;
                } else {
                    (void)win_push_pending(loop, &oe);
                }
            }
        }
    }

    while (out_n < max_events) {
        DWORD wait_ms = (out_n > 0)
                            ? 0UL
                            : ((timeout_ms < 0) ? INFINITE : (DWORD)timeout_ms);
        DWORD bytes = 0;
        ULONG_PTR key = 0;
        LPOVERLAPPED ov = NULL;

        BOOL ok = GetQueuedCompletionStatus(loop->iocp, &bytes, &key, &ov, wait_ms);
        DWORD err = ok ? 0UL : GetLastError();
        if (!ov) {
            if (err == WAIT_TIMEOUT) break;
            return (out_n > 0) ? out_n : -1;
        }

        win_io_op_t *op = (win_io_op_t *)(void *)ov;
        switch (op->kind) {
            case WIN_OP_SIGNAL: {
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_SIGNAL;
                oe.handle = (intptr_t)-1;
                oe.status = (int)bytes;
                events[out_n++] = oe;
                break;
            }
            case WIN_OP_CLIENT_ACCEPT: {
                win_client_acc_t *slot = (win_client_acc_t *)op->owner;
                HANDLE accepted = slot->pipe;
                slot->pipe = INVALID_HANDLE_VALUE;
                slot->pending = 0;
                if (!loop->destroying) {
                    (void)win_post_client_acceptor(loop, slot);
                    if ((ok || err == ERROR_PIPE_CONNECTED) && accepted != INVALID_HANDLE_VALUE) {
                        frdc_ow_event_t oe;
                        memset(&oe, 0, sizeof(oe));
                        oe.kind = FRDC_EV_CLIENT_ACCEPT;
                        oe.handle = (intptr_t)accepted;
                        events[out_n++] = oe;
                    } else if (accepted != INVALID_HANDLE_VALUE) {
                        CloseHandle(accepted);
                    }
                } else if (accepted != INVALID_HANDLE_VALUE) {
                    CloseHandle(accepted);
                }
                break;
            }
            case WIN_OP_WORKER_ACCEPT: {
                win_worker_acc_t *wacc = (win_worker_acc_t *)op->owner;
                HANDLE hPipe = wacc->pipe;
                uintptr_t wtag = wacc->tag;
                int cancelled = wacc->cancelled;
                wacc->pipe = INVALID_HANDLE_VALUE;
                wacc->pending = 0;
                win_worker_acc_unlink(loop, wacc);
                free(wacc);

                if (!cancelled && !loop->destroying &&
                    (ok || err == ERROR_PIPE_CONNECTED) && hPipe != INVALID_HANDLE_VALUE) {
                    frdc_ow_event_t oe;
                    memset(&oe, 0, sizeof(oe));
                    oe.kind = FRDC_EV_WORKER_ACCEPT;
                    oe.tag = wtag;
                    oe.handle = (intptr_t)hPipe;
                    events[out_n++] = oe;
                } else if (hPipe != INVALID_HANDLE_VALUE) {
                    CloseHandle(hPipe);
                }
                break;
            }
            case WIN_OP_READ: {
                win_conn_t *conn = (win_conn_t *)op->owner;
                conn->read_pending = 0;
                if (conn->closed) {
                    if (conn->write_pending == 0) {
                        win_conn_unlink(loop, conn);
                        free(conn);
                    }
                } else if (!ok || bytes == 0UL) {
                    if (!conn->close_emitted) {
                        conn->close_emitted = 1;
                        frdc_ow_event_t oe;
                        memset(&oe, 0, sizeof(oe));
                        oe.kind = FRDC_EV_CLOSE;
                        oe.tag = conn->tag;
                        oe.handle = (intptr_t)conn->h;
                        oe.status = (int)err;
                        events[out_n++] = oe;
                    }
                } else {
                    conn->need_rearm_read = 1;
                    frdc_ow_event_t oe;
                    memset(&oe, 0, sizeof(oe));
                    oe.kind = FRDC_EV_READ;
                    oe.tag = conn->tag;
                    oe.handle = (intptr_t)conn->h;
                    oe.data = conn->read_buf;
                    oe.len = (size_t)bytes;
                    events[out_n++] = oe;
                }
                break;
            }
            case WIN_OP_WRITE: {
                win_conn_t *conn = (win_conn_t *)op->owner;
                free(op);
                conn->write_pending--;
                if (conn->closed) {
                    if (conn->read_pending == 0 && conn->write_pending == 0) {
                        win_conn_unlink(loop, conn);
                        free(conn);
                    }
                } else if (!ok) {
                    if (!conn->close_emitted) {
                        conn->close_emitted = 1;
                        frdc_ow_event_t oe;
                        memset(&oe, 0, sizeof(oe));
                        oe.kind = FRDC_EV_CLOSE;
                        oe.tag = conn->tag;
                        oe.handle = (intptr_t)conn->h;
                        oe.status = (int)err;
                        events[out_n++] = oe;
                    }
                } else if (conn->want_write && conn->write_pending == 0) {
                    frdc_ow_event_t oe;
                    memset(&oe, 0, sizeof(oe));
                    oe.kind = FRDC_EV_WRITE;
                    oe.tag = conn->tag;
                    oe.handle = (intptr_t)conn->h;
                    events[out_n++] = oe;
                }
                break;
            }
            case WIN_OP_WORKER_EXIT: {
                win_worker_watch_t *ww = (win_worker_watch_t *)op->owner;
                ww->consumed = 1;
                if (ww->cancelled || loop->destroying) {
                    win_watch_unlink(loop, ww);
                    if (ww->proc_handle) {
                        CloseHandle(ww->proc_handle);
                        ww->proc_handle = NULL;
                    }
                    free(ww);
                } else {
                    frdc_ow_event_t oe;
                    memset(&oe, 0, sizeof(oe));
                    oe.kind = FRDC_EV_WORKER_EXIT;
                    oe.tag = ww->tag;
                    oe.handle = (intptr_t)ww->spawn_pid;
                    oe.status = (int)bytes;
                    events[out_n++] = oe;
                }
                break;
            }
            default:
                break;
        }
    }

    return out_n;
}
