/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#ifndef _DARWIN_C_SOURCE
#  define _DARWIN_C_SOURCE
#endif

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <mach/mach.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "frdc_overwatch.h"

extern char **environ;

/* -------------------------------------------------------------------------
 * Small C99 helpers
 * ------------------------------------------------------------------------- */

static void mac_set_err(char *err_buf, size_t err_cap, const char *msg, int errnum) {
    if (!err_buf || err_cap == 0U) return;
    if (errnum != 0) {
        (void)snprintf(err_buf, err_cap, "%s: %s", msg, strerror(errnum));
    } else {
        (void)snprintf(err_buf, err_cap, "%s", msg);
    }
}

static char *mac_strdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = (char *)malloc(n + 1U);
    if (!p) return NULL;
    memcpy(p, s, n + 1U);
    return p;
}

static int mac_set_nonblock_cloexec(int fd) {
    int fd_flags = fcntl(fd, F_GETFD, 0);
    if (fd_flags >= 0) {
        (void)fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC);
    }
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl < 0) return -1;
    return fcntl(fd, F_SETFL, fl | O_NONBLOCK);
}

static void mac_set_nosigpipe(int fd) {
#ifdef SO_NOSIGPIPE
    int one = 1;
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, (socklen_t)sizeof(one));
#else
    (void)fd;
#endif
}

static int mac_mkdir_p(const char *dir) {
    if (!dir || dir[0] == '\0') return 0;
    char tmp[FRDC_PATH_MAX];
    size_t len = strlen(dir);
    if (len >= sizeof(tmp)) return -1;
    memcpy(tmp, dir, len + 1U);
    while (len > 1U && tmp[len - 1U] == '/') {
        tmp[--len] = '\0';
    }
    for (size_t i = 1U; i < len; i++) {
        if (tmp[i] == '/') {
            tmp[i] = '\0';
            if (mkdir(tmp, 0700) != 0 && errno != EEXIST) {
                return -1;
            }
            tmp[i] = '/';
        }
    }
    if (mkdir(tmp, 0700) != 0 && errno != EEXIST) {
        return -1;
    }
    return 0;
}

/* -------------------------------------------------------------------------
 * Hardware detection, monotonic clock, worker RSS, and VM memory pressure
 * ------------------------------------------------------------------------- */

void frdc_hw_detect(frdc_hw_info_t *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));

    int perf_cores = 0;
    size_t plen = sizeof(perf_cores);
    if (sysctlbyname("hw.perflevel0.physicalcpu", &perf_cores, &plen, NULL, 0) != 0 ||
        perf_cores <= 0) {
        plen = sizeof(perf_cores);
        if (sysctlbyname("hw.physicalcpu", &perf_cores, &plen, NULL, 0) != 0 ||
            perf_cores <= 0) {
            long onln = sysconf(_SC_NPROCESSORS_ONLN);
            perf_cores = (onln > 0L) ? (int)onln : 1;
        }
    }
    if (perf_cores < 1) perf_cores = 1;

    uint64_t memsize = 0ULL;
    size_t mlen = sizeof(memsize);
    uint64_t host_mb = 4096ULL;
    if (sysctlbyname("hw.memsize", &memsize, &mlen, NULL, 0) == 0 && memsize > 0ULL) {
        host_mb = memsize / (1024ULL * 1024ULL);
    }
    if (host_mb < 1024ULL) host_mb = 1024ULL;

    out->hw_perf_cores = perf_cores;
    out->quota_cores = perf_cores;
    out->c_cores = perf_cores;
    out->numa_nodes = 1;
    out->host_ram_mb = host_mb;
    out->limit_ram_mb = host_mb;
    out->eff_ram_mb = host_mb;
    out->is_container = 0;
}

uint64_t frdc_sys_now_ms(void) {
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0ULL;
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
}

uint64_t frdc_sys_worker_rss_mb(const frdc_sys_worker_t *w, int accurate) {
    (void)accurate;
    if (!w || w->pid == 0ULL) return 0ULL;

    struct rusage_info_v4 ri;
    memset(&ri, 0, sizeof(ri));
    if (proc_pid_rusage((int)w->pid, RUSAGE_INFO_V4, (rusage_info_t *)(void *)&ri) != 0) {
        return 0ULL;
    }
    uint64_t bytes = (ri.ri_phys_footprint > 0ULL) ? ri.ri_phys_footprint : ri.ri_resident_size;
    return bytes / (1024ULL * 1024ULL);
}

frdc_mem_pressure_t frdc_sys_host_mem_pressure(uint64_t *used_mb, uint64_t *limit_mb) {
    uint64_t total_mb = 0ULL;
    uint64_t u_mb = 0ULL;

    uint64_t memsize = 0ULL;
    size_t mlen = sizeof(memsize);
    if (sysctlbyname("hw.memsize", &memsize, &mlen, NULL, 0) == 0 && memsize > 0ULL) {
        total_mb = memsize / (1024ULL * 1024ULL);
    }

    mach_port_t host = mach_host_self();
    vm_size_t page_sz = 4096U;
    (void)host_page_size(host, &page_sz);

    vm_statistics64_data_t vm_stat;
    memset(&vm_stat, 0, sizeof(vm_stat));
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)(void *)&vm_stat, &count) == KERN_SUCCESS) {
        uint64_t used_pages = (uint64_t)vm_stat.active_count +
                              (uint64_t)vm_stat.wire_count +
                              (uint64_t)vm_stat.compressor_page_count;
        u_mb = (used_pages * (uint64_t)page_sz) / (1024ULL * 1024ULL);
    }
    (void)mach_port_deallocate(mach_task_self(), host);

    if (used_mb) *used_mb = u_mb;
    if (limit_mb) *limit_mb = total_mb;

    int level = 1;
    size_t llen = sizeof(level);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &llen, NULL, 0) == 0) {
        if (level >= 4) return FRDC_MEM_PRESSURE_CRIT;
        if (level >= 2) return FRDC_MEM_PRESSURE_WARN;
        return FRDC_MEM_PRESSURE_NONE;
    }

    if (total_mb > 0ULL) {
        uint64_t pct = (u_mb * 100ULL) / total_mb;
        if (pct >= 92ULL) return FRDC_MEM_PRESSURE_CRIT;
        if (pct >= 85ULL) return FRDC_MEM_PRESSURE_WARN;
    }
    return FRDC_MEM_PRESSURE_NONE;
}

/* -------------------------------------------------------------------------
 * macOS kqueue event loop, EVFILT_SIGNAL, EVFILT_PROC, and posix_spawn
 * ------------------------------------------------------------------------- */

typedef enum {
    MAC_CTX_LISTEN_CLIENT = 1,
    MAC_CTX_LISTEN_WORKER = 2,
    MAC_CTX_CONN = 3,
    MAC_CTX_SIGNAL = 4,
    MAC_CTX_PROC = 5
} mac_ctx_kind_t;

typedef struct mac_ev_ctx {
    mac_ctx_kind_t     kind;
    int                fd;
    uintptr_t          tag;
    int                want_write;
    pid_t              worker_pid;
    char               pipe_path[256];
    struct mac_ev_ctx *next;
} mac_ev_ctx_t;

struct frdc_ow_loop {
    int               kq;
    int               listen_fd;
    int               has_listen_inode;
    dev_t             listen_dev;
    ino_t             listen_ino;
    char              listen_path[FRDC_PATH_MAX];
    uint64_t          worker_seq;
    mac_ev_ctx_t     *ctxs;
    frdc_ow_event_t  *pending;
    size_t            pending_head;
    size_t            pending_len;
    size_t            pending_cap;
    struct sigaction  old_int;
    struct sigaction  old_term;
    struct sigaction  old_pipe;
    int               sigs_installed;
};

static int mac_push_pending(frdc_ow_loop_t *loop, const frdc_ow_event_t *ev) {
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

static void mac_emit_or_queue(
    frdc_ow_loop_t *loop,
    frdc_ow_event_t *events,
    int max_events,
    int *out_n,
    const frdc_ow_event_t *ev)
{
    if (*out_n < max_events) {
        events[*out_n] = *ev;
        (*out_n)++;
    } else {
        (void)mac_push_pending(loop, ev);
    }
}

static mac_ev_ctx_t *mac_ctx_find_fd(frdc_ow_loop_t *loop, int fd, mac_ctx_kind_t kind) {
    for (mac_ev_ctx_t *c = loop->ctxs; c != NULL; c = c->next) {
        if (c->kind == kind && c->fd == fd) return c;
    }
    return NULL;
}

static mac_ev_ctx_t *mac_ctx_find_proc(frdc_ow_loop_t *loop, pid_t pid) {
    for (mac_ev_ctx_t *c = loop->ctxs; c != NULL; c = c->next) {
        if (c->kind == MAC_CTX_PROC && c->worker_pid == pid) return c;
    }
    return NULL;
}

static void mac_ctx_unlink(frdc_ow_loop_t *loop, mac_ev_ctx_t *target) {
    mac_ev_ctx_t **pp = &loop->ctxs;
    while (*pp != NULL) {
        if (*pp == target) {
            *pp = target->next;
            target->next = NULL;
            return;
        }
        pp = &(*pp)->next;
    }
}

static int mac_bind_staged_uds(
    const char *listen_path,
    int *fd_out,
    dev_t *dev_out,
    ino_t *ino_out,
    int *has_inode_out,
    char *err_buf,
    size_t err_cap)
{
    struct sockaddr_un addr;
    size_t plen = strlen(listen_path);
    if (plen == 0U || plen >= sizeof(addr.sun_path)) {
        mac_set_err(err_buf, err_cap, "Unix socket path exceeds sun_path limit", 0);
        return -1;
    }

    char dir[FRDC_PATH_MAX];
    const char *slash = strrchr(listen_path, '/');
    if (slash) {
        size_t dlen = (size_t)(slash - listen_path);
        if (dlen == 0U) {
            dir[0] = '/';
            dir[1] = '\0';
        } else if (dlen < sizeof(dir)) {
            memcpy(dir, listen_path, dlen);
            dir[dlen] = '\0';
        } else {
            mac_set_err(err_buf, err_cap, "Unix socket directory path too long", 0);
            return -1;
        }
        if (mac_mkdir_p(dir) != 0) {
            mac_set_err(err_buf, err_cap, "Failed to create socket parent directory", errno);
            return -1;
        }
    } else {
        dir[0] = '.';
        dir[1] = '\0';
    }

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        mac_set_err(err_buf, err_cap, "socket(AF_UNIX) failed", errno);
        return -1;
    }
    (void)mac_set_nonblock_cloexec(fd);
    mac_set_nosigpipe(fd);

    static unsigned int bind_seq = 0U;
    bind_seq++;
    size_t dlen = strlen(dir);
    while (dlen > 1U && dir[dlen - 1U] == '/') dlen--;

    char staged[256];
    int use_staged = 0;
    if (dlen + 16U < sizeof(addr.sun_path)) {
        int sn = snprintf(staged, sizeof(staged), "%.*s/.s%04x%04x",
                          (int)dlen, dir,
                          (unsigned int)(getpid() & 0xFFFF),
                          (unsigned int)(bind_seq & 0xFFFFU));
        use_staged = (sn > 0 && (size_t)sn < sizeof(addr.sun_path));
    }
    const char *bind_target = use_staged ? staged : listen_path;

    (void)unlink(bind_target);

    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    size_t blen = strlen(bind_target);
    memcpy(addr.sun_path, bind_target, blen + 1U);

    if (bind(fd, (struct sockaddr *)&addr, (socklen_t)sizeof(addr)) != 0) {
        int e = errno;
        close(fd);
        mac_set_err(err_buf, err_cap, "bind(AF_UNIX) failed", e);
        return -1;
    }

    (void)chmod(bind_target, 0600);

    if (listen(fd, 128) != 0) {
        int e = errno;
        (void)unlink(bind_target);
        close(fd);
        mac_set_err(err_buf, err_cap, "listen(AF_UNIX) failed", e);
        return -1;
    }

    if (use_staged) {
        if (rename(staged, listen_path) != 0) {
            int e = errno;
            (void)unlink(staged);
            close(fd);
            mac_set_err(err_buf, err_cap, "rename() staged socket failed", e);
            return -1;
        }
    }

    struct stat st;
    if (lstat(listen_path, &st) == 0) {
        *dev_out = st.st_dev;
        *ino_out = st.st_ino;
        *has_inode_out = 1;
    } else {
        *has_inode_out = 0;
    }

    *fd_out = fd;
    return 0;
}

frdc_ow_loop_t *frdc_sys_loop_create(const char *listen_path, char *err_buf, size_t err_cap) {
    if (!listen_path || listen_path[0] == '\0') {
        mac_set_err(err_buf, err_cap, "Empty listen path", 0);
        return NULL;
    }

    frdc_ow_loop_t *loop = (frdc_ow_loop_t *)calloc(1U, sizeof(frdc_ow_loop_t));
    if (!loop) {
        mac_set_err(err_buf, err_cap, "Out of memory allocating loop", ENOMEM);
        return NULL;
    }
    loop->kq = -1;
    loop->listen_fd = -1;
    size_t lp_len = strlen(listen_path);
    if (lp_len >= sizeof(loop->listen_path)) {
        mac_set_err(err_buf, err_cap, "Listen path exceeds maximum length", 0);
        free(loop);
        return NULL;
    }
    memcpy(loop->listen_path, listen_path, lp_len + 1U);

    loop->kq = kqueue();
    if (loop->kq < 0) {
        mac_set_err(err_buf, err_cap, "kqueue() failed", errno);
        free(loop);
        return NULL;
    }
    (void)fcntl(loop->kq, F_SETFD, FD_CLOEXEC);

    /* Ignore SIGPIPE and delegate SIGINT/SIGTERM to kqueue EVFILT_SIGNAL */
    struct sigaction sa_ign;
    memset(&sa_ign, 0, sizeof(sa_ign));
    sa_ign.sa_handler = SIG_IGN;
    sigemptyset(&sa_ign.sa_mask);
    (void)sigaction(SIGPIPE, &sa_ign, &loop->old_pipe);
    (void)sigaction(SIGINT, &sa_ign, &loop->old_int);
    (void)sigaction(SIGTERM, &sa_ign, &loop->old_term);
    loop->sigs_installed = 1;

    mac_ev_ctx_t *sig_ctx = (mac_ev_ctx_t *)calloc(1U, sizeof(mac_ev_ctx_t));
    if (!sig_ctx) {
        mac_set_err(err_buf, err_cap, "Out of memory", ENOMEM);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }
    sig_ctx->kind = MAC_CTX_SIGNAL;
    sig_ctx->fd = -1;
    sig_ctx->next = loop->ctxs;
    loop->ctxs = sig_ctx;

    struct kevent sev[2];
    EV_SET(&sev[0], (uintptr_t)SIGINT, EVFILT_SIGNAL, EV_ADD | EV_ENABLE, 0U, 0, sig_ctx);
    EV_SET(&sev[1], (uintptr_t)SIGTERM, EVFILT_SIGNAL, EV_ADD | EV_ENABLE, 0U, 0, sig_ctx);
    if (kevent(loop->kq, sev, 2, NULL, 0, NULL) != 0) {
        mac_set_err(err_buf, err_cap, "kevent() adding EVFILT_SIGNAL failed", errno);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }

    if (mac_bind_staged_uds(listen_path, &loop->listen_fd, &loop->listen_dev,
                            &loop->listen_ino, &loop->has_listen_inode,
                            err_buf, err_cap) != 0) {
        frdc_sys_loop_destroy(loop);
        return NULL;
    }

    mac_ev_ctx_t *lctx = (mac_ev_ctx_t *)calloc(1U, sizeof(mac_ev_ctx_t));
    if (!lctx) {
        mac_set_err(err_buf, err_cap, "Out of memory", ENOMEM);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }
    lctx->kind = MAC_CTX_LISTEN_CLIENT;
    lctx->fd = loop->listen_fd;
    lctx->next = loop->ctxs;
    loop->ctxs = lctx;

    struct kevent lev;
    EV_SET(&lev, (uintptr_t)loop->listen_fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0U, 0, lctx);
    if (kevent(loop->kq, &lev, 1, NULL, 0, NULL) != 0) {
        mac_set_err(err_buf, err_cap, "kevent() adding listen socket failed", errno);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }

    return loop;
}

void frdc_sys_loop_destroy(frdc_ow_loop_t *loop) {
    if (!loop) return;

    if (loop->sigs_installed) {
        (void)sigaction(SIGINT, &loop->old_int, NULL);
        (void)sigaction(SIGTERM, &loop->old_term, NULL);
        (void)sigaction(SIGPIPE, &loop->old_pipe, NULL);
        loop->sigs_installed = 0;
    }

    while (loop->ctxs) {
        mac_ev_ctx_t *c = loop->ctxs;
        loop->ctxs = c->next;
        if (c->kind == MAC_CTX_LISTEN_WORKER) {
            if (c->pipe_path[0] != '\0') (void)unlink(c->pipe_path);
            if (c->fd >= 0) close(c->fd);
        }
        free(c);
    }

    if (loop->listen_fd >= 0) {
        close(loop->listen_fd);
        loop->listen_fd = -1;
    }

    if (loop->has_listen_inode && loop->listen_path[0] != '\0') {
        struct stat st;
        if (lstat(loop->listen_path, &st) == 0 &&
            st.st_dev == loop->listen_dev &&
            st.st_ino == loop->listen_ino) {
            (void)unlink(loop->listen_path);
            frdc_unlink_autostart_lock(loop->listen_path);
        }
    }

    if (loop->kq >= 0) close(loop->kq);
    free(loop->pending);
    free(loop);
}

int frdc_sys_loop_add_conn(frdc_ow_loop_t *loop, intptr_t handle, uintptr_t tag) {
    if (!loop) return -1;
    int fd = (int)handle;
    if (fd < 0) return -1;

    (void)mac_set_nonblock_cloexec(fd);
    mac_set_nosigpipe(fd);

    mac_ev_ctx_t *existing = mac_ctx_find_fd(loop, fd, MAC_CTX_CONN);
    if (existing) {
        existing->tag = tag;
        return 0;
    }

    mac_ev_ctx_t *ctx = (mac_ev_ctx_t *)calloc(1U, sizeof(mac_ev_ctx_t));
    if (!ctx) return -1;
    ctx->kind = MAC_CTX_CONN;
    ctx->fd = fd;
    ctx->tag = tag;
    ctx->want_write = 0;

    struct kevent ev;
    EV_SET(&ev, (uintptr_t)fd, EVFILT_READ, EV_ADD | EV_ENABLE, 0U, 0, ctx);
    if (kevent(loop->kq, &ev, 1, NULL, 0, NULL) != 0) {
        free(ctx);
        return -1;
    }

    ctx->next = loop->ctxs;
    loop->ctxs = ctx;
    return 0;
}

int frdc_sys_loop_del_conn(frdc_ow_loop_t *loop, intptr_t handle) {
    if (!loop) return -1;
    int fd = (int)handle;
    if (fd < 0) return -1;

    mac_ev_ctx_t *ctx = mac_ctx_find_fd(loop, fd, MAC_CTX_CONN);
    if (!ctx) return 0;

    struct kevent evs[2];
    int n = 0;
    EV_SET(&evs[n++], (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0U, 0, NULL);
    if (ctx->want_write) {
        EV_SET(&evs[n++], (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0U, 0, NULL);
    }
    (void)kevent(loop->kq, evs, n, NULL, 0, NULL);

    mac_ctx_unlink(loop, ctx);
    free(ctx);
    return 0;
}

int frdc_sys_loop_set_write(frdc_ow_loop_t *loop, intptr_t handle, int want_write) {
    if (!loop) return -1;
    int fd = (int)handle;
    if (fd < 0) return -1;

    mac_ev_ctx_t *ctx = mac_ctx_find_fd(loop, fd, MAC_CTX_CONN);
    if (!ctx) return -1;

    int nw = want_write ? 1 : 0;
    if (ctx->want_write == nw) return 0;

    struct kevent ev;
    if (nw) {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_WRITE, EV_ADD | EV_ENABLE, 0U, 0, ctx);
        if (kevent(loop->kq, &ev, 1, NULL, 0, NULL) != 0) {
            return -1;
        }
    } else {
        EV_SET(&ev, (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0U, 0, NULL);
        if (kevent(loop->kq, &ev, 1, NULL, 0, NULL) != 0 && errno != ENOENT) {
            return -1;
        }
    }
    ctx->want_write = nw;
    return 0;
}

int frdc_sys_conn_read(intptr_t handle, uint8_t *buf, size_t cap, int64_t *nread) {
    int fd = (int)handle;
    if (nread) *nread = 0;
    if (fd < 0 || !buf || cap == 0U) return -1;

    for (;;) {
        ssize_t n = read(fd, buf, cap);
        if (n > 0) {
            if (nread) *nread = (int64_t)n;
            return 0;
        }
        if (n == 0) {
            if (nread) *nread = 0;
            return -1;
        }
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            if (nread) *nread = 0;
            return 0;
        }
        if (nread) *nread = 0;
        return -1;
    }
}

int frdc_sys_conn_write(
    frdc_ow_loop_t *loop,
    intptr_t handle,
    uintptr_t tag,
    const uint8_t *buf,
    size_t len,
    size_t *written)
{
    (void)loop;
    (void)tag;
    if (written) *written = 0U;
    int fd = (int)handle;
    if (fd < 0) return -1;
    if (len == 0U) return 0;
    if (!buf) return -1;

    for (;;) {
        ssize_t n = write(fd, buf, len);
        if (n > 0) {
            if (written) *written = (size_t)n;
            return 0;
        }
        if (n == 0) return -1;
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            if (written) *written = 0U;
            return 0;
        }
        return -1;
    }
}

void frdc_sys_conn_close(frdc_ow_loop_t *loop, intptr_t handle) {
    int fd = (int)handle;
    if (fd < 0) return;
    if (loop) {
        (void)frdc_sys_loop_del_conn(loop, handle);
    }
    close(fd);
}

/* -------------------------------------------------------------------------
 * Worker environment construction & posix_spawn (zero fork() calls)
 * ------------------------------------------------------------------------- */

static int mac_env_key_is_override(const char *entry, const char *const *keys, size_t n_keys) {
    const char *eq = strchr(entry, '=');
    if (!eq) return 0;
    size_t klen = (size_t)(eq - entry);
    for (size_t i = 0; i < n_keys; i++) {
        if (strlen(keys[i]) == klen && memcmp(entry, keys[i], klen) == 0) {
            return 1;
        }
    }
    return 0;
}

static void mac_free_env(char **envp) {
    if (!envp) return;
    for (size_t i = 0U; envp[i] != NULL; i++) {
        free(envp[i]);
    }
    free(envp);
}

static char **mac_build_worker_env(const frdc_worker_spawn_spec_t *spec, const char *pipe_path) {
    static const char *const override_keys[9] = {
        "FRDC_OVERWATCH_MANAGED",
        "FRDC_WORKER_PIPE",
        "JULIA_NUM_THREADS",
        "JULIA_NUM_GC_THREADS",
        "JULIA_HEAP_SIZE_HINT",
        "OPENBLAS_NUM_THREADS",
        "JULIA_OBJCACHE",
        "FRDC_WORKER_MEM_BUDGET_MB",
        "FRDC_CACHE_MAX_MB"
    };

    size_t orig_count = 0U;
    if (environ) {
        while (environ[orig_count] != NULL) orig_count++;
    }

    char **envp = (char **)calloc(orig_count + 10U, sizeof(char *));
    if (!envp) return NULL;

    size_t out = 0U;
    for (size_t i = 0U; i < orig_count; i++) {
        if (mac_env_key_is_override(environ[i], override_keys, 9U)) continue;
        char *dup = mac_strdup(environ[i]);
        if (!dup) {
            mac_free_env(envp);
            return NULL;
        }
        envp[out++] = dup;
    }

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

    for (int i = 0; i < 9; i++) {
        char *dup = mac_strdup(kv[i]);
        if (!dup) {
            mac_free_env(envp);
            return NULL;
        }
        envp[out++] = dup;
    }
    envp[out] = NULL;
    return envp;
}

static int mac_create_worker_listener(
    frdc_ow_loop_t *loop,
    int worker_index,
    char *pipe_path_out,
    size_t pipe_cap,
    char *err_buf,
    size_t err_cap)
{
    struct sockaddr_un addr;
    loop->worker_seq++;
    unsigned long pid_u = (unsigned long)getpid();
    unsigned long long seq_u = (unsigned long long)loop->worker_seq;

    const char *tmp = getenv("TMPDIR");
    if (!tmp || tmp[0] == '\0') tmp = "/tmp";
    size_t tlen = strlen(tmp);
    while (tlen > 1U && tmp[tlen - 1U] == '/') tlen--;

    char cand[256];
    int n = -1;
    if (tlen < 128U) {
        n = snprintf(cand, sizeof(cand), "%.*s/frdc-w-%lu-%d-%llu.sock",
                     (int)tlen, tmp, pid_u, worker_index, seq_u);
    }
    if (n <= 0 || (size_t)n >= sizeof(addr.sun_path) || (size_t)n >= pipe_cap) {
        n = snprintf(cand, sizeof(cand), "/tmp/frdc-w-%lu-%d-%llu.sock",
                     pid_u, worker_index, seq_u);
        if (n <= 0 || (size_t)n >= sizeof(addr.sun_path) || (size_t)n >= pipe_cap) {
            mac_set_err(err_buf, err_cap, "Worker socket path exceeds sun_path limit", 0);
            return -1;
        }
    }

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        mac_set_err(err_buf, err_cap, "socket(AF_UNIX) for worker failed", errno);
        return -1;
    }
    (void)mac_set_nonblock_cloexec(fd);
    mac_set_nosigpipe(fd);

    (void)unlink(cand);
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, cand, (size_t)n + 1U);

    if (bind(fd, (struct sockaddr *)&addr, (socklen_t)sizeof(addr)) != 0) {
        int e = errno;
        close(fd);
        mac_set_err(err_buf, err_cap, "bind() for worker socket failed", e);
        return -1;
    }
    (void)chmod(cand, 0600);
    if (listen(fd, 4) != 0) {
        int e = errno;
        (void)unlink(cand);
        close(fd);
        mac_set_err(err_buf, err_cap, "listen() for worker socket failed", e);
        return -1;
    }

    memcpy(pipe_path_out, cand, (size_t)n + 1U);
    return fd;
}

static int mac_wait_status_to_code(int st) {
    if (WIFEXITED(st)) return WEXITSTATUS(st);
    if (WIFSIGNALED(st)) return 128 + WTERMSIG(st);
    return 1;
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
        mac_set_err(err_buf, err_cap, "Invalid worker spawn arguments", EINVAL);
        return -1;
    }

    memset(out, 0, sizeof(*out));
    out->proc_handle = (intptr_t)-1;
    out->listen_handle = (intptr_t)-1;
    out->ipc_handle = (intptr_t)-1;
    out->numa_node = spec->numa_node;

    if (access(spec->engine_path, X_OK) != 0) {
        mac_set_err(err_buf, err_cap, "Worker engine executable is not executable", errno);
        return -1;
    }

    int lfd = mac_create_worker_listener(loop, spec->worker_index,
                                         out->pipe_path, sizeof(out->pipe_path),
                                         err_buf, err_cap);
    if (lfd < 0) return -1;

    mac_ev_ctx_t *lctx = (mac_ev_ctx_t *)calloc(1U, sizeof(mac_ev_ctx_t));
    if (!lctx) {
        (void)unlink(out->pipe_path);
        close(lfd);
        mac_set_err(err_buf, err_cap, "Out of memory", ENOMEM);
        return -1;
    }
    lctx->kind = MAC_CTX_LISTEN_WORKER;
    lctx->fd = lfd;
    lctx->tag = worker_tag;
    memcpy(lctx->pipe_path, out->pipe_path, sizeof(lctx->pipe_path));

    struct kevent lev;
    EV_SET(&lev, (uintptr_t)lfd, EVFILT_READ, EV_ADD | EV_ENABLE, 0U, 0, lctx);
    if (kevent(loop->kq, &lev, 1, NULL, 0, NULL) != 0) {
        int e = errno;
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        mac_set_err(err_buf, err_cap, "kevent() adding worker listener failed", e);
        return -1;
    }
    lctx->next = loop->ctxs;
    loop->ctxs = lctx;

    char **envp = mac_build_worker_env(spec, out->pipe_path);
    if (!envp) {
        struct kevent del;
        EV_SET(&del, (uintptr_t)lfd, EVFILT_READ, EV_DELETE, 0U, 0, NULL);
        (void)kevent(loop->kq, &del, 1, NULL, 0, NULL);
        mac_ctx_unlink(loop, lctx);
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        mac_set_err(err_buf, err_cap, "Out of memory building worker environment", ENOMEM);
        return -1;
    }

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    if (posix_spawn_file_actions_init(&actions) != 0) {
        mac_free_env(envp);
        struct kevent del;
        EV_SET(&del, (uintptr_t)lfd, EVFILT_READ, EV_DELETE, 0U, 0, NULL);
        (void)kevent(loop->kq, &del, 1, NULL, 0, NULL);
        mac_ctx_unlink(loop, lctx);
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        mac_set_err(err_buf, err_cap, "posix_spawn_file_actions_init failed", ENOMEM);
        return -1;
    }
    if (posix_spawnattr_init(&attr) != 0) {
        (void)posix_spawn_file_actions_destroy(&actions);
        mac_free_env(envp);
        struct kevent del;
        EV_SET(&del, (uintptr_t)lfd, EVFILT_READ, EV_DELETE, 0U, 0, NULL);
        (void)kevent(loop->kq, &del, 1, NULL, 0, NULL);
        mac_ctx_unlink(loop, lctx);
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        mac_set_err(err_buf, err_cap, "posix_spawnattr_init failed", ENOMEM);
        return -1;
    }

    int keep_stderr = (getenv("FRDC_OVERWATCH_DEBUG") != NULL &&
                       getenv("FRDC_OVERWATCH_DEBUG")[0] != '\0');
    (void)posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    (void)posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    if (!keep_stderr) {
        (void)posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    }

    sigset_t defset;
    sigset_t emptyset;
    sigemptyset(&defset);
    sigaddset(&defset, SIGINT);
    sigaddset(&defset, SIGTERM);
    sigaddset(&defset, SIGPIPE);
    sigemptyset(&emptyset);

    (void)posix_spawnattr_setpgroup(&attr, 0);
    (void)posix_spawnattr_setsigdefault(&attr, &defset);
    (void)posix_spawnattr_setsigmask(&attr, &emptyset);
    (void)posix_spawnattr_setflags(
        &attr,
        (short)(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK));

    char *child_argv[3];
    child_argv[0] = (char *)spec->engine_path;
    child_argv[1] = (char *)"__worker";
    child_argv[2] = NULL;

    pid_t pid = -1;
    int sp_rc = posix_spawn(&pid, spec->engine_path, &actions, &attr, child_argv, envp);

    (void)posix_spawn_file_actions_destroy(&actions);
    (void)posix_spawnattr_destroy(&attr);
    mac_free_env(envp);

    if (sp_rc != 0 || pid <= 0) {
        struct kevent del;
        EV_SET(&del, (uintptr_t)lfd, EVFILT_READ, EV_DELETE, 0U, 0, NULL);
        (void)kevent(loop->kq, &del, 1, NULL, 0, NULL);
        mac_ctx_unlink(loop, lctx);
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        mac_set_err(err_buf, err_cap, "posix_spawn() failed", sp_rc);
        return -1;
    }

    out->pid = (uint64_t)pid;
    out->pgid = (uint64_t)pid;
    out->proc_handle = (intptr_t)pid;
    out->listen_handle = (intptr_t)lfd;
    out->ipc_handle = (intptr_t)-1;
    out->alive = 1;

    mac_ev_ctx_t *pctx = (mac_ev_ctx_t *)calloc(1U, sizeof(mac_ev_ctx_t));
    if (pctx) {
        pctx->kind = MAC_CTX_PROC;
        pctx->fd = -1;
        pctx->tag = worker_tag;
        pctx->worker_pid = pid;

        struct kevent pev;
        EV_SET(&pev, (uintptr_t)pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, pctx);
        if (kevent(loop->kq, &pev, 1, NULL, 0, NULL) == 0) {
            pctx->next = loop->ctxs;
            loop->ctxs = pctx;
        } else {
            int e = errno;
            free(pctx);
            if (e == ESRCH) {
                int st = 0;
                pid_t wr = waitpid(pid, &st, WNOHANG);
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_WORKER_EXIT;
                oe.tag = worker_tag;
                oe.handle = (intptr_t)pid;
                oe.status = (wr == pid) ? mac_wait_status_to_code(st) : 1;
                (void)mac_push_pending(loop, &oe);
            }
        }
    }

    return 0;
}

void frdc_sys_worker_update_pid(frdc_sys_worker_t *w, uint64_t real_pid) {
    if (!w || real_pid == 0ULL) return;
    w->pid = real_pid;
}

void frdc_sys_worker_kill(frdc_sys_worker_t *w, int hard) {
    if (!w) return;
    int sig = hard ? SIGKILL : SIGTERM;
    if (w->pgid > 0ULL) {
        (void)kill(-(pid_t)w->pgid, sig);
    }
    if (w->pid > 0ULL && w->pid != w->pgid) {
        (void)kill((pid_t)w->pid, sig);
    }
}

void frdc_sys_worker_close(frdc_ow_loop_t *loop, frdc_sys_worker_t *w) {
    if (!w) return;
    if (loop) {
        if (w->listen_handle >= 0) {
            mac_ev_ctx_t *lctx = mac_ctx_find_fd(loop, (int)w->listen_handle, MAC_CTX_LISTEN_WORKER);
            if (lctx) {
                struct kevent del;
                EV_SET(&del, (uintptr_t)lctx->fd, EVFILT_READ, EV_DELETE, 0U, 0, NULL);
                (void)kevent(loop->kq, &del, 1, NULL, 0, NULL);
                if (lctx->pipe_path[0] != '\0') (void)unlink(lctx->pipe_path);
                close(lctx->fd);
                mac_ctx_unlink(loop, lctx);
                free(lctx);
            }
        }
        if (w->proc_handle > 0) {
            mac_ev_ctx_t *pctx = mac_ctx_find_proc(loop, (pid_t)w->proc_handle);
            if (pctx) {
                struct kevent del;
                EV_SET(&del, (uintptr_t)pctx->worker_pid, EVFILT_PROC, EV_DELETE, 0U, 0, NULL);
                (void)kevent(loop->kq, &del, 1, NULL, 0, NULL);
                mac_ctx_unlink(loop, pctx);
                free(pctx);
            }
        }
    }
    if (w->proc_handle > 0) {
        int st = 0;
        (void)waitpid((pid_t)w->proc_handle, &st, WNOHANG);
    } else if (w->pid > 0ULL) {
        int st = 0;
        (void)waitpid((pid_t)w->pid, &st, WNOHANG);
    }
    w->listen_handle = (intptr_t)-1;
    w->proc_handle = (intptr_t)-1;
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

    struct timespec ts;
    struct timespec *pts = NULL;
    if (timeout_ms >= 0) {
        ts.tv_sec = (time_t)(timeout_ms / 1000);
        ts.tv_nsec = (long)((timeout_ms % 1000) * 1000000L);
        pts = &ts;
    }

    struct kevent kevs[64];
    int n = kevent(loop->kq, NULL, 0, kevs, 64, pts);
    if (n < 0) {
        if (errno == EINTR) return 0;
        return -1;
    }

    for (int i = 0; i < n; i++) {
        mac_ev_ctx_t *ctx = (mac_ev_ctx_t *)kevs[i].udata;
        if (!ctx) continue;

        if (ctx->kind == MAC_CTX_SIGNAL && kevs[i].filter == EVFILT_SIGNAL) {
            frdc_ow_event_t oe;
            memset(&oe, 0, sizeof(oe));
            oe.kind = FRDC_EV_SIGNAL;
            oe.handle = (intptr_t)-1;
            oe.status = (int)kevs[i].ident;
            mac_emit_or_queue(loop, events, max_events, &out_n, &oe);
        } else if (ctx->kind == MAC_CTX_LISTEN_CLIENT && kevs[i].filter == EVFILT_READ) {
            for (;;) {
                int cfd = accept(ctx->fd, NULL, NULL);
                if (cfd < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                (void)mac_set_nonblock_cloexec(cfd);
                mac_set_nosigpipe(cfd);
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_CLIENT_ACCEPT;
                oe.handle = (intptr_t)cfd;
                mac_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
        } else if (ctx->kind == MAC_CTX_LISTEN_WORKER && kevs[i].filter == EVFILT_READ) {
            int wfd;
            do {
                wfd = accept(ctx->fd, NULL, NULL);
            } while (wfd < 0 && errno == EINTR);
            if (wfd >= 0) {
                (void)mac_set_nonblock_cloexec(wfd);
                mac_set_nosigpipe(wfd);
                uintptr_t wtag = ctx->tag;

                struct kevent del;
                EV_SET(&del, (uintptr_t)ctx->fd, EVFILT_READ, EV_DELETE, 0U, 0, NULL);
                (void)kevent(loop->kq, &del, 1, NULL, 0, NULL);
                if (ctx->pipe_path[0] != '\0') (void)unlink(ctx->pipe_path);
                close(ctx->fd);
                mac_ctx_unlink(loop, ctx);
                free(ctx);

                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_WORKER_ACCEPT;
                oe.tag = wtag;
                oe.handle = (intptr_t)wfd;
                mac_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
        } else if (ctx->kind == MAC_CTX_PROC && kevs[i].filter == EVFILT_PROC) {
            int st = 0;
            pid_t wpid = ctx->worker_pid;
            uintptr_t wtag = ctx->tag;
            pid_t wr = waitpid(wpid, &st, WNOHANG);
            int code = (wr == wpid)
                           ? mac_wait_status_to_code(st)
                           : mac_wait_status_to_code((int)kevs[i].data);

            mac_ctx_unlink(loop, ctx);
            free(ctx);

            frdc_ow_event_t oe;
            memset(&oe, 0, sizeof(oe));
            oe.kind = FRDC_EV_WORKER_EXIT;
            oe.tag = wtag;
            oe.handle = (intptr_t)wpid;
            oe.status = code;
            mac_emit_or_queue(loop, events, max_events, &out_n, &oe);
        } else if (ctx->kind == MAC_CTX_CONN) {
            if (kevs[i].filter == EVFILT_READ) {
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.tag = ctx->tag;
                oe.handle = (intptr_t)ctx->fd;
                if (kevs[i].flags & EV_ERROR) {
                    oe.kind = FRDC_EV_CLOSE;
                    oe.status = (int)kevs[i].data;
                } else if (kevs[i].data > 0) {
                    oe.kind = FRDC_EV_READ;
                } else if (kevs[i].flags & EV_EOF) {
                    oe.kind = FRDC_EV_CLOSE;
                    oe.status = (int)kevs[i].fflags;
                } else {
                    oe.kind = FRDC_EV_READ;
                }
                mac_emit_or_queue(loop, events, max_events, &out_n, &oe);
            } else if (kevs[i].filter == EVFILT_WRITE) {
                if (!(kevs[i].flags & EV_ERROR) && ctx->want_write) {
                    frdc_ow_event_t oe;
                    memset(&oe, 0, sizeof(oe));
                    oe.kind = FRDC_EV_WRITE;
                    oe.tag = ctx->tag;
                    oe.handle = (intptr_t)ctx->fd;
                    mac_emit_or_queue(loop, events, max_events, &out_n, &oe);
                }
            }
        }
    }

    return out_n;
}
