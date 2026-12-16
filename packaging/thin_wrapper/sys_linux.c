/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#ifndef _GNU_SOURCE
#  define _GNU_SOURCE
#endif

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysinfo.h>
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

static void lin_set_err(char *err_buf, size_t err_cap, const char *msg, int errnum) {
    if (!err_buf || err_cap == 0) return;
    if (errnum != 0) {
        (void)snprintf(err_buf, err_cap, "%s: %s", msg, strerror(errnum));
    } else {
        (void)snprintf(err_buf, err_cap, "%s", msg);
    }
}

static char *lin_strdup(const char *s) {
    if (!s) return NULL;
    size_t n = strlen(s);
    char *p = (char *)malloc(n + 1U);
    if (!p) return NULL;
    memcpy(p, s, n + 1U);
    return p;
}

static ssize_t lin_read_file_text(const char *path, char *buf, size_t cap) {
    if (!path || !buf || cap < 2U) return -1;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;

    size_t total = 0;
    while (total + 1U < cap) {
        ssize_t n = read(fd, buf + total, cap - 1U - total);
        if (n < 0) {
            if (errno == EINTR) continue;
            close(fd);
            return -1;
        }
        if (n == 0) break;
        total += (size_t)n;
    }
    close(fd);
    buf[total] = '\0';
    return (ssize_t)total;
}

static int lin_set_nonblock_cloexec(int fd) {
    int fd_flags = fcntl(fd, F_GETFD, 0);
    if (fd_flags >= 0) {
        (void)fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC);
    }
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl < 0) return -1;
    return fcntl(fd, F_SETFL, fl | O_NONBLOCK);
}

static int lin_mkdir_p(const char *dir) {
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

static int lin_parse_u64_line(const char *s, uint64_t *out) {
    if (!s || !out) return 0;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    if (*s == '\0' || !isdigit((unsigned char)*s)) return 0;
    char *endp = NULL;
    unsigned long long v = strtoull(s, &endp, 10);
    if (!endp || endp == s) return 0;
    *out = (uint64_t)v;
    return 1;
}

static int lin_count_range_list(const char *s) {
    if (!s) return 0;
    int count = 0;
    const char *p = s;
    while (*p != '\0') {
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n' || *p == ',') p++;
        if (*p == '\0' || !isdigit((unsigned char)*p)) break;
        char *endp = NULL;
        long lo = strtol(p, &endp, 10);
        if (!endp || endp == p || lo < 0L) break;
        p = endp;
        if (*p == '-') {
            p++;
            long hi = strtol(p, &endp, 10);
            if (!endp || endp == p || hi < lo) break;
            count += (int)(hi - lo + 1L);
            p = endp;
        } else {
            count += 1;
        }
    }
    return count;
}

static int lin_parse_cpulist_to_set(const char *s, cpu_set_t *out) {
    CPU_ZERO(out);
    if (!s) return 0;
    int count = 0;
    const char *p = s;
    while (*p != '\0') {
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n' || *p == ',') p++;
        if (*p == '\0' || !isdigit((unsigned char)*p)) break;
        char *endp = NULL;
        long lo = strtol(p, &endp, 10);
        if (!endp || endp == p || lo < 0L) break;
        p = endp;
        long hi = lo;
        if (*p == '-') {
            p++;
            hi = strtol(p, &endp, 10);
            if (!endp || endp == p || hi < lo) break;
            p = endp;
        }
        for (long c = lo; c <= hi && c < (long)CPU_SETSIZE; c++) {
            CPU_SET((int)c, out);
            count++;
        }
    }
    return count;
}

/* -------------------------------------------------------------------------
 * Cgroup v2 / v1 inspection and hardware detection
 * ------------------------------------------------------------------------- */

static int lin_find_cgroup_v2_rel(char *out, size_t cap, int *container_hint) {
    if (!out || cap < 2U) return 0;
    out[0] = '\0';
    char buf[4096];
    if (lin_read_file_text("/proc/self/cgroup", buf, sizeof(buf)) <= 0) {
        return 0;
    }

    if (container_hint) {
        if (strstr(buf, "docker") || strstr(buf, "kubepods") ||
            strstr(buf, "containerd") || strstr(buf, "podman") ||
            strstr(buf, "lxc")) {
            *container_hint = 1;
        }
    }

    const char *p = buf;
    while (*p != '\0') {
        const char *eol = strchr(p, '\n');
        size_t llen = eol ? (size_t)(eol - p) : strlen(p);
        if (llen >= 3U && p[0] == '0' && p[1] == ':' && p[2] == ':') {
            const char *rel = p + 3U;
            size_t rlen = llen - 3U;
            while (rlen > 0U && (rel[rlen - 1U] == '\r' || rel[rlen - 1U] == ' ')) rlen--;
            if (rlen == 0U) {
                out[0] = '/';
                out[1] = '\0';
                return 1;
            }
            if (rlen < cap) {
                memcpy(out, rel, rlen);
                out[rlen] = '\0';
                return 1;
            }
        }
        if (!eol) break;
        p = eol + 1;
    }
    return 0;
}

static int lin_find_cgroup_v1_rel(const char *subsys, char *out, size_t cap) {
    if (!subsys || !out || cap < 2U) return 0;
    out[0] = '\0';
    char buf[4096];
    if (lin_read_file_text("/proc/self/cgroup", buf, sizeof(buf)) <= 0) {
        return 0;
    }

    size_t slen = strlen(subsys);
    const char *p = buf;
    while (*p != '\0') {
        const char *eol = strchr(p, '\n');
        size_t llen = eol ? (size_t)(eol - p) : strlen(p);
        const char *c1 = (const char *)memchr(p, ':', llen);
        if (c1) {
            size_t rem1 = llen - (size_t)(c1 - p) - 1U;
            const char *c2 = (const char *)memchr(c1 + 1, ':', rem1);
            if (c2) {
                const char *ctrls = c1 + 1;
                size_t clen = (size_t)(c2 - ctrls);
                int match = 0;
                const char *tok = ctrls;
                const char *end = ctrls + clen;
                while (tok < end) {
                    const char *comma = (const char *)memchr(tok, ',', (size_t)(end - tok));
                    size_t tlen = comma ? (size_t)(comma - tok) : (size_t)(end - tok);
                    if (tlen == slen && memcmp(tok, subsys, slen) == 0) {
                        match = 1;
                        break;
                    }
                    if (!comma) break;
                    tok = comma + 1;
                }
                if (match) {
                    const char *rel = c2 + 1;
                    size_t rlen = llen - (size_t)(rel - p);
                    while (rlen > 0U && (rel[rlen - 1U] == '\r' || rel[rlen - 1U] == ' ')) rlen--;
                    if (rlen < cap) {
                        if (rlen == 0U) {
                            out[0] = '/';
                            out[1] = '\0';
                        } else {
                            memcpy(out, rel, rlen);
                            out[rlen] = '\0';
                        }
                        return 1;
                    }
                }
            }
        }
        if (!eol) break;
        p = eol + 1;
    }
    return 0;
}

static int lin_count_physical_cores_in_mask(const cpu_set_t *mask) {
    typedef struct {
        int pkg;
        int core;
    } core_pair_t;

    core_pair_t seen[1024];
    int n_seen = 0;
    int any_read = 0;

    for (int cpu = 0; cpu < (int)CPU_SETSIZE && cpu < 1024; cpu++) {
        if (!CPU_ISSET(cpu, mask)) continue;

        char p_pkg[128];
        char p_core[128];
        char txt[64];
        (void)snprintf(p_pkg, sizeof(p_pkg),
                       "/sys/devices/system/cpu/cpu%d/topology/physical_package_id", cpu);
        (void)snprintf(p_core, sizeof(p_core),
                       "/sys/devices/system/cpu/cpu%d/topology/core_id", cpu);

        uint64_t pkg_u = 0;
        uint64_t core_u = 0;
        if (lin_read_file_text(p_core, txt, sizeof(txt)) <= 0 || !lin_parse_u64_line(txt, &core_u)) {
            continue;
        }
        if (lin_read_file_text(p_pkg, txt, sizeof(txt)) > 0) {
            (void)lin_parse_u64_line(txt, &pkg_u);
        }
        any_read = 1;

        int pkg = (int)pkg_u;
        int core = (int)core_u;
        int dup = 0;
        for (int i = 0; i < n_seen; i++) {
            if (seen[i].pkg == pkg && seen[i].core == core) {
                dup = 1;
                break;
            }
        }
        if (!dup && n_seen < 1024) {
            seen[n_seen].pkg = pkg;
            seen[n_seen].core = core;
            n_seen++;
        }
    }
    return any_read ? n_seen : 0;
}

static uint64_t lin_host_ram_mb(void) {
    struct sysinfo si;
    memset(&si, 0, sizeof(si));
    if (sysinfo(&si) == 0 && si.totalram > 0) {
        uint64_t unit = (si.mem_unit > 0U) ? (uint64_t)si.mem_unit : 1ULL;
        uint64_t mb = ((uint64_t)si.totalram * unit) / (1024ULL * 1024ULL);
        if (mb > 0ULL) return mb;
    }

    char buf[4096];
    if (lin_read_file_text("/proc/meminfo", buf, sizeof(buf)) > 0) {
        const char *p = strstr(buf, "MemTotal:");
        if (p) {
            uint64_t kb = 0ULL;
            if (lin_parse_u64_line(p + 9, &kb) && kb > 0ULL) {
                return kb / 1024ULL;
            }
        }
    }
    return 4096ULL;
}

static void lin_probe_cgroup_v2_limits(
    const char *rel,
    uint64_t host_ram_mb,
    int *quota_cores_out,
    uint64_t *limit_ram_mb_out,
    int *has_limit_out)
{
    char cur[512];
    size_t rlen = strlen(rel);
    if (rlen >= sizeof(cur)) rlen = sizeof(cur) - 1U;
    memcpy(cur, rel, rlen);
    cur[rlen] = '\0';

    for (int depth = 0; depth < 32; depth++) {
        char path[640];
        char txt[128];

        /* cpu.max: "<quota|max> <period>" */
        if (cur[0] == '/' && cur[1] == '\0') {
            (void)snprintf(path, sizeof(path), "/sys/fs/cgroup/cpu.max");
        } else {
            (void)snprintf(path, sizeof(path), "/sys/fs/cgroup%s/cpu.max", cur);
        }
        if (lin_read_file_text(path, txt, sizeof(txt)) > 0) {
            if (strncmp(txt, "max", 3) != 0) {
                unsigned long long q = 0ULL;
                unsigned long long per = 0ULL;
                if (sscanf(txt, "%llu %llu", &q, &per) == 2 && q > 0ULL && per > 0ULL) {
                    int qc = (int)(q / per);
                    if (qc < 1) qc = 1;
                    if (*quota_cores_out <= 0 || qc < *quota_cores_out) {
                        *quota_cores_out = qc;
                    }
                    *has_limit_out = 1;
                }
            }
        }

        /* memory.max & memory.high */
        const char *mfiles[2] = { "memory.max", "memory.high" };
        for (int mi = 0; mi < 2; mi++) {
            if (cur[0] == '/' && cur[1] == '\0') {
                (void)snprintf(path, sizeof(path), "/sys/fs/cgroup/%s", mfiles[mi]);
            } else {
                (void)snprintf(path, sizeof(path), "/sys/fs/cgroup%s/%s", cur, mfiles[mi]);
            }
            if (lin_read_file_text(path, txt, sizeof(txt)) > 0 && strncmp(txt, "max", 3) != 0) {
                uint64_t bytes = 0ULL;
                if (lin_parse_u64_line(txt, &bytes) && bytes > 0ULL) {
                    uint64_t mb = bytes / (1024ULL * 1024ULL);
                    if (mb > 0ULL && mb < host_ram_mb) {
                        if (*limit_ram_mb_out == 0ULL || mb < *limit_ram_mb_out) {
                            *limit_ram_mb_out = mb;
                        }
                        *has_limit_out = 1;
                    }
                }
            }
        }

        if (cur[0] == '\0' || (cur[0] == '/' && cur[1] == '\0')) break;
        char *slash = strrchr(cur, '/');
        if (!slash || slash == cur) {
            cur[0] = '/';
            cur[1] = '\0';
        } else {
            *slash = '\0';
        }
    }
}

static void lin_probe_cgroup_v1_limits(
    uint64_t host_ram_mb,
    int *quota_cores_out,
    uint64_t *limit_ram_mb_out,
    int *has_limit_out)
{
    char rel[512];
    char path_q[640];
    char path_p[640];
    char txt_q[128];
    char txt_p[128];

    if (*quota_cores_out <= 0) {
        const char *cpu_dirs[2] = { "/sys/fs/cgroup/cpu", "/sys/fs/cgroup/cpu,cpuacct" };
        int have_rel = lin_find_cgroup_v1_rel("cpu", rel, sizeof(rel));
        for (int i = 0; i < 2; i++) {
            if (have_rel && rel[0] == '/' && rel[1] != '\0') {
                (void)snprintf(path_q, sizeof(path_q), "%s%s/cpu.cfs_quota_us", cpu_dirs[i], rel);
                (void)snprintf(path_p, sizeof(path_p), "%s%s/cpu.cfs_period_us", cpu_dirs[i], rel);
                if (lin_read_file_text(path_q, txt_q, sizeof(txt_q)) > 0 &&
                    lin_read_file_text(path_p, txt_p, sizeof(txt_p)) > 0) {
                    long long q = strtoll(txt_q, NULL, 10);
                    long long per = strtoll(txt_p, NULL, 10);
                    if (q > 0LL && per > 0LL) {
                        int qc = (int)(q / per);
                        if (qc < 1) qc = 1;
                        *quota_cores_out = qc;
                        *has_limit_out = 1;
                        break;
                    }
                }
            }
            (void)snprintf(path_q, sizeof(path_q), "%s/cpu.cfs_quota_us", cpu_dirs[i]);
            (void)snprintf(path_p, sizeof(path_p), "%s/cpu.cfs_period_us", cpu_dirs[i]);
            if (lin_read_file_text(path_q, txt_q, sizeof(txt_q)) > 0 &&
                lin_read_file_text(path_p, txt_p, sizeof(txt_p)) > 0) {
                long long q = strtoll(txt_q, NULL, 10);
                long long per = strtoll(txt_p, NULL, 10);
                if (q > 0LL && per > 0LL) {
                    int qc = (int)(q / per);
                    if (qc < 1) qc = 1;
                    *quota_cores_out = qc;
                    *has_limit_out = 1;
                    break;
                }
            }
        }
    }

    if (*limit_ram_mb_out == 0ULL) {
        int have_mrel = lin_find_cgroup_v1_rel("memory", rel, sizeof(rel));
        char mpath[640];
        char mtxt[128];
        if (have_mrel && rel[0] == '/' && rel[1] != '\0') {
            (void)snprintf(mpath, sizeof(mpath),
                           "/sys/fs/cgroup/memory%s/memory.limit_in_bytes", rel);
            if (lin_read_file_text(mpath, mtxt, sizeof(mtxt)) > 0) {
                uint64_t bytes = 0ULL;
                if (lin_parse_u64_line(mtxt, &bytes) && bytes > 0ULL) {
                    uint64_t mb = bytes / (1024ULL * 1024ULL);
                    if (mb > 0ULL && mb < host_ram_mb) {
                        *limit_ram_mb_out = mb;
                        *has_limit_out = 1;
                        return;
                    }
                }
            }
        }
        if (lin_read_file_text("/sys/fs/cgroup/memory/memory.limit_in_bytes",
                               mtxt, sizeof(mtxt)) > 0) {
            uint64_t bytes = 0ULL;
            if (lin_parse_u64_line(mtxt, &bytes) && bytes > 0ULL) {
                uint64_t mb = bytes / (1024ULL * 1024ULL);
                if (mb > 0ULL && mb < host_ram_mb) {
                    *limit_ram_mb_out = mb;
                    *has_limit_out = 1;
                }
            }
        }
    }
}

void frdc_hw_detect(frdc_hw_info_t *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));

    cpu_set_t aff;
    CPU_ZERO(&aff);
    int aff_cores = 0;
    if (sched_getaffinity(0, sizeof(aff), &aff) == 0) {
        aff_cores = CPU_COUNT(&aff);
    }
    if (aff_cores <= 0) {
        long onln = sysconf(_SC_NPROCESSORS_ONLN);
        aff_cores = (onln > 0L) ? (int)onln : 1;
    }

    int phys_cores = (aff_cores > 0) ? lin_count_physical_cores_in_mask(&aff) : 0;
    out->hw_perf_cores = (phys_cores > 0) ? phys_cores : aff_cores;
    if (out->hw_perf_cores < 1) out->hw_perf_cores = 1;

    uint64_t host_mb = lin_host_ram_mb();
    if (host_mb < 1024ULL) host_mb = 1024ULL;
    out->host_ram_mb = host_mb;

    int is_container = 0;
    if (access("/.dockerenv", F_OK) == 0 || access("/run/.containerenv", F_OK) == 0 ||
        getenv("KUBERNETES_SERVICE_HOST") != NULL) {
        is_container = 1;
    }

    int quota_cores = 0;
    uint64_t limit_mb = 0ULL;
    int has_cg_limit = 0;

    char cg2_rel[512];
    if (lin_find_cgroup_v2_rel(cg2_rel, sizeof(cg2_rel), &is_container)) {
        lin_probe_cgroup_v2_limits(cg2_rel, host_mb, &quota_cores, &limit_mb, &has_cg_limit);
    }
    lin_probe_cgroup_v1_limits(host_mb, &quota_cores, &limit_mb, &has_cg_limit);

    if (has_cg_limit) is_container = 1;
    out->is_container = is_container;

    out->quota_cores = (quota_cores > 0) ? quota_cores : out->hw_perf_cores;
    out->c_cores = (out->hw_perf_cores < out->quota_cores) ? out->hw_perf_cores : out->quota_cores;
    if (out->c_cores < 1) out->c_cores = 1;

    out->limit_ram_mb = (limit_mb > 0ULL && limit_mb < host_mb) ? limit_mb : host_mb;
    out->eff_ram_mb = (out->host_ram_mb < out->limit_ram_mb) ? out->host_ram_mb : out->limit_ram_mb;
    if (out->eff_ram_mb < 1024ULL) out->eff_ram_mb = 1024ULL;

    char numa_txt[128];
    int numa = 1;
    if (lin_read_file_text("/sys/devices/system/node/online", numa_txt, sizeof(numa_txt)) > 0) {
        int n = lin_count_range_list(numa_txt);
        if (n >= 1) numa = n;
    }
    out->numa_nodes = numa;
}

/* -------------------------------------------------------------------------
 * Clock, worker RSS, and host/cgroup memory pressure
 * ------------------------------------------------------------------------- */

uint64_t frdc_sys_now_ms(void) {
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0ULL;
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
}

uint64_t frdc_sys_worker_rss_mb(const frdc_sys_worker_t *w, int accurate) {
    if (!w || w->pid == 0ULL) return 0ULL;

    char path[128];
    char buf[4096];

    if (accurate) {
        (void)snprintf(path, sizeof(path), "/proc/%llu/smaps_rollup",
                       (unsigned long long)w->pid);
        if (lin_read_file_text(path, buf, sizeof(buf)) > 0) {
            uint64_t priv_dirty = 0ULL;
            uint64_t priv_clean = 0ULL;
            uint64_t swap_pss = 0ULL;
            int found = 0;

            const char *p = buf;
            while (*p != '\0') {
                const char *eol = strchr(p, '\n');
                if (strncmp(p, "Private_Dirty:", 14) == 0) {
                    if (lin_parse_u64_line(p + 14, &priv_dirty)) found = 1;
                } else if (strncmp(p, "Private_Clean:", 14) == 0) {
                    if (lin_parse_u64_line(p + 14, &priv_clean)) found = 1;
                } else if (strncmp(p, "SwapPss:", 8) == 0) {
                    (void)lin_parse_u64_line(p + 8, &swap_pss);
                }
                if (!eol) break;
                p = eol + 1;
            }
            if (found) {
                return (priv_dirty + priv_clean + swap_pss) / 1024ULL;
            }
        }
    }

    (void)snprintf(path, sizeof(path), "/proc/%llu/statm", (unsigned long long)w->pid);
    if (lin_read_file_text(path, buf, sizeof(buf)) > 0) {
        unsigned long long sz_pages = 0ULL;
        unsigned long long res_pages = 0ULL;
        if (sscanf(buf, "%llu %llu", &sz_pages, &res_pages) == 2) {
            long pg = sysconf(_SC_PAGESIZE);
            uint64_t pg_sz = (pg > 0L) ? (uint64_t)pg : 4096ULL;
            return ((uint64_t)res_pages * pg_sz) / (1024ULL * 1024ULL);
        }
    }
    return 0ULL;
}

static frdc_mem_pressure_t lin_probe_psi_memory(void) {
    char buf[1024];
    if (lin_read_file_text("/proc/pressure/memory", buf, sizeof(buf)) <= 0) {
        return FRDC_MEM_PRESSURE_NONE;
    }

    double some_avg10 = 0.0;
    double full_avg10 = 0.0;
    const char *p = buf;
    while (*p != '\0') {
        const char *eol = strchr(p, '\n');
        const char *avg = strstr(p, "avg10=");
        if (avg && (!eol || avg < eol)) {
            double v = strtod(avg + 6, NULL);
            if (strncmp(p, "full", 4) == 0) {
                full_avg10 = v;
            } else if (strncmp(p, "some", 4) == 0) {
                some_avg10 = v;
            }
        }
        if (!eol) break;
        p = eol + 1;
    }

    if (full_avg10 >= 10.0 || some_avg10 >= 40.0) {
        return FRDC_MEM_PRESSURE_CRIT;
    }
    if (full_avg10 >= 2.0 || some_avg10 >= 15.0) {
        return FRDC_MEM_PRESSURE_WARN;
    }
    return FRDC_MEM_PRESSURE_NONE;
}

frdc_mem_pressure_t frdc_sys_host_mem_pressure(uint64_t *used_mb, uint64_t *limit_mb) {
    uint64_t u_mb = 0ULL;
    uint64_t l_mb = 0ULL;
    int got_cg = 0;

    char cg2_rel[512];
    if (lin_find_cgroup_v2_rel(cg2_rel, sizeof(cg2_rel), NULL)) {
        char cur[512];
        size_t rlen = strlen(cg2_rel);
        if (rlen >= sizeof(cur)) rlen = sizeof(cur) - 1U;
        memcpy(cur, cg2_rel, rlen);
        cur[rlen] = '\0';

        uint64_t best_max = 0ULL;
        char best_dir[512];
        best_dir[0] = '\0';
        uint64_t host_bytes = lin_host_ram_mb() * 1024ULL * 1024ULL;

        for (int depth = 0; depth < 32; depth++) {
            char path[640];
            char txt[128];
            if (cur[0] == '/' && cur[1] == '\0') {
                (void)snprintf(path, sizeof(path), "/sys/fs/cgroup/memory.max");
            } else {
                (void)snprintf(path, sizeof(path), "/sys/fs/cgroup%s/memory.max", cur);
            }
            if (lin_read_file_text(path, txt, sizeof(txt)) > 0 && strncmp(txt, "max", 3) != 0) {
                uint64_t bytes = 0ULL;
                if (lin_parse_u64_line(txt, &bytes) && bytes > 0ULL && bytes < host_bytes) {
                    if (best_max == 0ULL || bytes < best_max) {
                        best_max = bytes;
                        memcpy(best_dir, cur, sizeof(best_dir));
                    }
                }
            }
            if (cur[0] == '\0' || (cur[0] == '/' && cur[1] == '\0')) break;
            char *slash = strrchr(cur, '/');
            if (!slash || slash == cur) {
                cur[0] = '/';
                cur[1] = '\0';
            } else {
                *slash = '\0';
            }
        }

        if (best_max > 0ULL && best_dir[0] != '\0') {
            char p_cur[640];
            char p_stat[640];
            char txt_cur[128];
            char txt_stat[4096];
            if (best_dir[0] == '/' && best_dir[1] == '\0') {
                (void)snprintf(p_cur, sizeof(p_cur), "/sys/fs/cgroup/memory.current");
                (void)snprintf(p_stat, sizeof(p_stat), "/sys/fs/cgroup/memory.stat");
            } else {
                (void)snprintf(p_cur, sizeof(p_cur), "/sys/fs/cgroup%s/memory.current", best_dir);
                (void)snprintf(p_stat, sizeof(p_stat), "/sys/fs/cgroup%s/memory.stat", best_dir);
            }
            uint64_t cur_bytes = 0ULL;
            if (lin_read_file_text(p_cur, txt_cur, sizeof(txt_cur)) > 0 &&
                lin_parse_u64_line(txt_cur, &cur_bytes)) {
                uint64_t inactive_file = 0ULL;
                if (lin_read_file_text(p_stat, txt_stat, sizeof(txt_stat)) > 0) {
                    const char *sp = txt_stat;
                    while (*sp != '\0') {
                        const char *eol = strchr(sp, '\n');
                        if (strncmp(sp, "inactive_file ", 14) == 0) {
                            (void)lin_parse_u64_line(sp + 14, &inactive_file);
                            break;
                        }
                        if (!eol) break;
                        sp = eol + 1;
                    }
                }
                uint64_t working = (cur_bytes > inactive_file) ? (cur_bytes - inactive_file) : cur_bytes;
                u_mb = working / (1024ULL * 1024ULL);
                l_mb = best_max / (1024ULL * 1024ULL);
                got_cg = 1;
            }
        }
    }

    if (!got_cg) {
        char buf[4096];
        if (lin_read_file_text("/proc/meminfo", buf, sizeof(buf)) > 0) {
            uint64_t total_kb = 0ULL;
            uint64_t avail_kb = 0ULL;
            int has_avail = 0;
            const char *p = buf;
            while (*p != '\0') {
                const char *eol = strchr(p, '\n');
                if (strncmp(p, "MemTotal:", 9) == 0) {
                    (void)lin_parse_u64_line(p + 9, &total_kb);
                } else if (strncmp(p, "MemAvailable:", 13) == 0) {
                    if (lin_parse_u64_line(p + 13, &avail_kb)) has_avail = 1;
                }
                if (!eol) break;
                p = eol + 1;
            }
            if (total_kb > 0ULL) {
                uint64_t used_kb = (has_avail && total_kb > avail_kb) ? (total_kb - avail_kb) : 0ULL;
                u_mb = used_kb / 1024ULL;
                l_mb = total_kb / 1024ULL;
            }
        }
    }

    if (used_mb) *used_mb = u_mb;
    if (limit_mb) *limit_mb = l_mb;

    frdc_mem_pressure_t level = FRDC_MEM_PRESSURE_NONE;
    if (l_mb > 0ULL) {
        uint64_t pct = (u_mb * 100ULL) / l_mb;
        if (pct >= 92ULL) {
            level = FRDC_MEM_PRESSURE_CRIT;
        } else if (pct >= 85ULL) {
            level = FRDC_MEM_PRESSURE_WARN;
        }
    }

    frdc_mem_pressure_t psi = lin_probe_psi_memory();
    if (psi > level) level = psi;
    return level;
}

/* -------------------------------------------------------------------------
 * Linux epoll event loop, signal self-pipe, UDS, and worker management
 * ------------------------------------------------------------------------- */

typedef enum {
    LIN_CTX_LISTEN_CLIENT = 1,
    LIN_CTX_LISTEN_WORKER = 2,
    LIN_CTX_CONN = 3,
    LIN_CTX_SIGPIPE = 4,
    LIN_CTX_PIDFD = 5
} lin_ctx_kind_t;

typedef struct lin_fd_ctx {
    lin_ctx_kind_t     kind;
    int                fd;
    uintptr_t          tag;
    int                want_write;
    pid_t              worker_pid;
    char               pipe_path[256];
    struct lin_fd_ctx *next;
} lin_fd_ctx_t;

typedef struct lin_child_watch {
    pid_t                   pid;
    uintptr_t               tag;
    struct lin_child_watch *next;
} lin_child_watch_t;

struct frdc_ow_loop {
    int                epfd;
    int                listen_fd;
    int                sig_rfd;
    int                sig_wfd;
    int                has_listen_inode;
    dev_t              listen_dev;
    ino_t              listen_ino;
    char               listen_path[FRDC_PATH_MAX];
    uint64_t           worker_seq;
    lin_fd_ctx_t      *fds;
    lin_child_watch_t *children;
    frdc_ow_event_t   *pending;
    size_t             pending_head;
    size_t             pending_len;
    size_t             pending_cap;
    struct sigaction   old_int;
    struct sigaction   old_term;
    struct sigaction   old_chld;
    struct sigaction   old_pipe;
    int                sigs_installed;
};

static volatile sig_atomic_t g_lin_sig_wfd = -1;

static void lin_sig_handler(int sig) {
    int saved = errno;
    int wfd = (int)g_lin_sig_wfd;
    if (wfd >= 0) {
        uint8_t b = (uint8_t)(sig & 0xFF);
        ssize_t r = write(wfd, &b, 1);
        (void)r;
    }
    errno = saved;
}

static int lin_push_pending(frdc_ow_loop_t *loop, const frdc_ow_event_t *ev) {
    if (loop->pending_head > 0 && loop->pending_head == loop->pending_len) {
        loop->pending_head = 0;
        loop->pending_len = 0;
    }
    if (loop->pending_len == loop->pending_cap) {
        if (loop->pending_head > 0) {
            size_t rem = loop->pending_len - loop->pending_head;
            if (rem > 0) {
                memmove(loop->pending, loop->pending + loop->pending_head,
                        rem * sizeof(frdc_ow_event_t));
            }
            loop->pending_head = 0;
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

static void lin_emit_or_queue(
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
        (void)lin_push_pending(loop, ev);
    }
}

static lin_fd_ctx_t *lin_ctx_find(frdc_ow_loop_t *loop, int fd) {
    for (lin_fd_ctx_t *c = loop->fds; c != NULL; c = c->next) {
        if (c->fd == fd) return c;
    }
    return NULL;
}

static void lin_ctx_unlink(frdc_ow_loop_t *loop, lin_fd_ctx_t *target) {
    lin_fd_ctx_t **pp = &loop->fds;
    while (*pp != NULL) {
        if (*pp == target) {
            *pp = target->next;
            target->next = NULL;
            return;
        }
        pp = &(*pp)->next;
    }
}

static int lin_bind_staged_uds(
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
        lin_set_err(err_buf, err_cap, "Unix socket path exceeds sun_path limit", 0);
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
            lin_set_err(err_buf, err_cap, "Unix socket directory path too long", 0);
            return -1;
        }
        if (lin_mkdir_p(dir) != 0) {
            lin_set_err(err_buf, err_cap, "Failed to create socket parent directory", errno);
            return -1;
        }
    } else {
        dir[0] = '.';
        dir[1] = '\0';
    }

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        lin_set_err(err_buf, err_cap, "socket(AF_UNIX) failed", errno);
        return -1;
    }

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
        lin_set_err(err_buf, err_cap, "bind(AF_UNIX) failed", e);
        return -1;
    }

    (void)chmod(bind_target, 0600);

    if (listen(fd, 128) != 0) {
        int e = errno;
        (void)unlink(bind_target);
        close(fd);
        lin_set_err(err_buf, err_cap, "listen(AF_UNIX) failed", e);
        return -1;
    }

    if (use_staged) {
        if (rename(staged, listen_path) != 0) {
            int e = errno;
            (void)unlink(staged);
            close(fd);
            lin_set_err(err_buf, err_cap, "rename() staged socket failed", e);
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
        lin_set_err(err_buf, err_cap, "Empty listen path", 0);
        return NULL;
    }

    frdc_ow_loop_t *loop = (frdc_ow_loop_t *)calloc(1U, sizeof(frdc_ow_loop_t));
    if (!loop) {
        lin_set_err(err_buf, err_cap, "Out of memory allocating loop", ENOMEM);
        return NULL;
    }
    loop->epfd = -1;
    loop->listen_fd = -1;
    loop->sig_rfd = -1;
    loop->sig_wfd = -1;
    size_t lp_len = strlen(listen_path);
    if (lp_len >= sizeof(loop->listen_path)) {
        lin_set_err(err_buf, err_cap, "Listen path exceeds maximum length", 0);
        free(loop);
        return NULL;
    }
    memcpy(loop->listen_path, listen_path, lp_len + 1U);

    loop->epfd = epoll_create1(EPOLL_CLOEXEC);
    if (loop->epfd < 0) {
        lin_set_err(err_buf, err_cap, "epoll_create1 failed", errno);
        free(loop);
        return NULL;
    }

    int sp[2] = { -1, -1 };
    if (pipe2(sp, O_NONBLOCK | O_CLOEXEC) != 0) {
        lin_set_err(err_buf, err_cap, "pipe2 for signals failed", errno);
        close(loop->epfd);
        free(loop);
        return NULL;
    }
    loop->sig_rfd = sp[0];
    loop->sig_wfd = sp[1];
    g_lin_sig_wfd = (sig_atomic_t)loop->sig_wfd;

    struct sigaction sa_ign;
    memset(&sa_ign, 0, sizeof(sa_ign));
    sa_ign.sa_handler = SIG_IGN;
    sigemptyset(&sa_ign.sa_mask);
    (void)sigaction(SIGPIPE, &sa_ign, &loop->old_pipe);

    struct sigaction sa_sig;
    memset(&sa_sig, 0, sizeof(sa_sig));
    sa_sig.sa_handler = lin_sig_handler;
    sigemptyset(&sa_sig.sa_mask);
    sa_sig.sa_flags = SA_RESTART;
    (void)sigaction(SIGINT, &sa_sig, &loop->old_int);
    (void)sigaction(SIGTERM, &sa_sig, &loop->old_term);
    sa_sig.sa_flags = SA_RESTART | SA_NOCLDSTOP;
    (void)sigaction(SIGCHLD, &sa_sig, &loop->old_chld);
    loop->sigs_installed = 1;

    lin_fd_ctx_t *sig_ctx = (lin_fd_ctx_t *)calloc(1U, sizeof(lin_fd_ctx_t));
    if (!sig_ctx) {
        lin_set_err(err_buf, err_cap, "Out of memory", ENOMEM);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }
    sig_ctx->kind = LIN_CTX_SIGPIPE;
    sig_ctx->fd = loop->sig_rfd;
    sig_ctx->next = loop->fds;
    loop->fds = sig_ctx;

    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.ptr = sig_ctx;
    if (epoll_ctl(loop->epfd, EPOLL_CTL_ADD, loop->sig_rfd, &ev) != 0) {
        lin_set_err(err_buf, err_cap, "epoll_ctl ADD sigpipe failed", errno);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }

    if (lin_bind_staged_uds(listen_path, &loop->listen_fd, &loop->listen_dev,
                            &loop->listen_ino, &loop->has_listen_inode,
                            err_buf, err_cap) != 0) {
        frdc_sys_loop_destroy(loop);
        return NULL;
    }

    lin_fd_ctx_t *lctx = (lin_fd_ctx_t *)calloc(1U, sizeof(lin_fd_ctx_t));
    if (!lctx) {
        lin_set_err(err_buf, err_cap, "Out of memory", ENOMEM);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }
    lctx->kind = LIN_CTX_LISTEN_CLIENT;
    lctx->fd = loop->listen_fd;
    lctx->next = loop->fds;
    loop->fds = lctx;

    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.ptr = lctx;
    if (epoll_ctl(loop->epfd, EPOLL_CTL_ADD, loop->listen_fd, &ev) != 0) {
        lin_set_err(err_buf, err_cap, "epoll_ctl ADD listen socket failed", errno);
        frdc_sys_loop_destroy(loop);
        return NULL;
    }

    return loop;
}

void frdc_sys_loop_destroy(frdc_ow_loop_t *loop) {
    if (!loop) return;

    if (loop->sigs_installed) {
        g_lin_sig_wfd = -1;
        (void)sigaction(SIGINT, &loop->old_int, NULL);
        (void)sigaction(SIGTERM, &loop->old_term, NULL);
        (void)sigaction(SIGCHLD, &loop->old_chld, NULL);
        (void)sigaction(SIGPIPE, &loop->old_pipe, NULL);
        loop->sigs_installed = 0;
    }

    while (loop->fds) {
        lin_fd_ctx_t *c = loop->fds;
        loop->fds = c->next;
        if (c->kind == LIN_CTX_LISTEN_WORKER) {
            if (c->pipe_path[0] != '\0') (void)unlink(c->pipe_path);
            if (c->fd >= 0) close(c->fd);
        } else if (c->kind == LIN_CTX_PIDFD) {
            if (c->fd >= 0) close(c->fd);
        }
        free(c);
    }

    while (loop->children) {
        lin_child_watch_t *cw = loop->children;
        loop->children = cw->next;
        free(cw);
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

    if (loop->sig_rfd >= 0) close(loop->sig_rfd);
    if (loop->sig_wfd >= 0) close(loop->sig_wfd);
    if (loop->epfd >= 0) close(loop->epfd);
    free(loop->pending);
    free(loop);
}

int frdc_sys_loop_add_conn(frdc_ow_loop_t *loop, intptr_t handle, uintptr_t tag) {
    if (!loop) return -1;
    int fd = (int)handle;
    if (fd < 0) return -1;

    (void)lin_set_nonblock_cloexec(fd);

    lin_fd_ctx_t *existing = lin_ctx_find(loop, fd);
    if (existing) {
        existing->tag = tag;
        return 0;
    }

    lin_fd_ctx_t *ctx = (lin_fd_ctx_t *)calloc(1U, sizeof(lin_fd_ctx_t));
    if (!ctx) return -1;
    ctx->kind = LIN_CTX_CONN;
    ctx->fd = fd;
    ctx->tag = tag;
    ctx->want_write = 0;

    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN | EPOLLRDHUP;
    ev.data.ptr = ctx;
    if (epoll_ctl(loop->epfd, EPOLL_CTL_ADD, fd, &ev) != 0) {
        free(ctx);
        return -1;
    }

    ctx->next = loop->fds;
    loop->fds = ctx;
    return 0;
}

int frdc_sys_loop_del_conn(frdc_ow_loop_t *loop, intptr_t handle) {
    if (!loop) return -1;
    int fd = (int)handle;
    if (fd < 0) return -1;

    lin_fd_ctx_t *ctx = lin_ctx_find(loop, fd);
    if (!ctx || ctx->kind != LIN_CTX_CONN) return 0;

    (void)epoll_ctl(loop->epfd, EPOLL_CTL_DEL, fd, NULL);
    lin_ctx_unlink(loop, ctx);
    free(ctx);
    return 0;
}

int frdc_sys_loop_set_write(frdc_ow_loop_t *loop, intptr_t handle, int want_write) {
    if (!loop) return -1;
    int fd = (int)handle;
    if (fd < 0) return -1;

    lin_fd_ctx_t *ctx = lin_ctx_find(loop, fd);
    if (!ctx || ctx->kind != LIN_CTX_CONN) return -1;

    int nw = want_write ? 1 : 0;
    if (ctx->want_write == nw) return 0;

    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = (uint32_t)(EPOLLIN | EPOLLRDHUP | (nw ? EPOLLOUT : 0));
    ev.data.ptr = ctx;
    if (epoll_ctl(loop->epfd, EPOLL_CTL_MOD, fd, &ev) != 0) {
        return -1;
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
        ssize_t n = send(fd, buf, len, MSG_NOSIGNAL);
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
 * Worker environment construction & spawning
 * ------------------------------------------------------------------------- */

static int lin_env_key_is_override(const char *entry, const char *const *keys, size_t n_keys) {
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

static void lin_free_env(char **envp) {
    if (!envp) return;
    for (size_t i = 0; envp[i] != NULL; i++) {
        free(envp[i]);
    }
    free(envp);
}

static char **lin_build_worker_env(const frdc_worker_spawn_spec_t *spec, const char *pipe_path) {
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
        if (lin_env_key_is_override(environ[i], override_keys, 9U)) continue;
        char *dup = lin_strdup(environ[i]);
        if (!dup) {
            lin_free_env(envp);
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
        char *dup = lin_strdup(kv[i]);
        if (!dup) {
            lin_free_env(envp);
            return NULL;
        }
        envp[out++] = dup;
    }
    envp[out] = NULL;
    return envp;
}

static int lin_prepare_numa_mask(int numa_node, cpu_set_t *out_set) {
    if (numa_node < 0) return 0;
    char path[128];
    char txt[256];
    (void)snprintf(path, sizeof(path), "/sys/devices/system/node/node%d/cpulist", numa_node);
    if (lin_read_file_text(path, txt, sizeof(txt)) <= 0) return 0;

    cpu_set_t node_set;
    if (lin_parse_cpulist_to_set(txt, &node_set) <= 0) return 0;

    cpu_set_t cur_set;
    CPU_ZERO(&cur_set);
    if (sched_getaffinity(0, sizeof(cur_set), &cur_set) == 0) {
        CPU_AND(out_set, &node_set, &cur_set);
        return (CPU_COUNT(out_set) > 0) ? 1 : 0;
    }
    *out_set = node_set;
    return 1;
}

static int lin_create_worker_listener(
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
            lin_set_err(err_buf, err_cap, "Worker socket path exceeds sun_path limit", 0);
            return -1;
        }
    }

    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        lin_set_err(err_buf, err_cap, "socket(AF_UNIX) for worker failed", errno);
        return -1;
    }

    (void)unlink(cand);
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path, cand, (size_t)n + 1U);

    if (bind(fd, (struct sockaddr *)&addr, (socklen_t)sizeof(addr)) != 0) {
        int e = errno;
        close(fd);
        lin_set_err(err_buf, err_cap, "bind() for worker socket failed", e);
        return -1;
    }
    (void)chmod(cand, 0600);
    if (listen(fd, 4) != 0) {
        int e = errno;
        (void)unlink(cand);
        close(fd);
        lin_set_err(err_buf, err_cap, "listen() for worker socket failed", e);
        return -1;
    }

    memcpy(pipe_path_out, cand, (size_t)n + 1U);
    return fd;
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
        lin_set_err(err_buf, err_cap, "Invalid worker spawn arguments", EINVAL);
        return -1;
    }

    memset(out, 0, sizeof(*out));
    out->proc_handle = (intptr_t)-1;
    out->listen_handle = (intptr_t)-1;
    out->ipc_handle = (intptr_t)-1;
    out->numa_node = spec->numa_node;

    if (access(spec->engine_path, X_OK) != 0) {
        lin_set_err(err_buf, err_cap, "Worker engine executable is not executable", errno);
        return -1;
    }

    int lfd = lin_create_worker_listener(loop, spec->worker_index,
                                         out->pipe_path, sizeof(out->pipe_path),
                                         err_buf, err_cap);
    if (lfd < 0) return -1;

    lin_fd_ctx_t *lctx = (lin_fd_ctx_t *)calloc(1U, sizeof(lin_fd_ctx_t));
    if (!lctx) {
        (void)unlink(out->pipe_path);
        close(lfd);
        lin_set_err(err_buf, err_cap, "Out of memory", ENOMEM);
        return -1;
    }
    lctx->kind = LIN_CTX_LISTEN_WORKER;
    lctx->fd = lfd;
    lctx->tag = worker_tag;
    memcpy(lctx->pipe_path, out->pipe_path, sizeof(lctx->pipe_path));

    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLIN;
    ev.data.ptr = lctx;
    if (epoll_ctl(loop->epfd, EPOLL_CTL_ADD, lfd, &ev) != 0) {
        int e = errno;
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        lin_set_err(err_buf, err_cap, "epoll_ctl ADD worker listener failed", e);
        return -1;
    }
    lctx->next = loop->fds;
    loop->fds = lctx;

    char **envp = lin_build_worker_env(spec, out->pipe_path);
    if (!envp) {
        (void)epoll_ctl(loop->epfd, EPOLL_CTL_DEL, lfd, NULL);
        lin_ctx_unlink(loop, lctx);
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        lin_set_err(err_buf, err_cap, "Out of memory building worker environment", ENOMEM);
        return -1;
    }

    cpu_set_t numa_set;
    int apply_numa = 0;
    if (spec->numa_pin && spec->numa_node >= 0) {
        apply_numa = lin_prepare_numa_mask(spec->numa_node, &numa_set);
    }

    int keep_stderr = (getenv("FRDC_OVERWATCH_DEBUG") != NULL &&
                       getenv("FRDC_OVERWATCH_DEBUG")[0] != '\0');
    pid_t parent_pid = getpid();
    char *child_argv[3];
    child_argv[0] = (char *)spec->engine_path;
    child_argv[1] = (char *)"__worker";
    child_argv[2] = NULL;

    pid_t pid = fork();
    if (pid < 0) {
        int e = errno;
        lin_free_env(envp);
        (void)epoll_ctl(loop->epfd, EPOLL_CTL_DEL, lfd, NULL);
        lin_ctx_unlink(loop, lctx);
        free(lctx);
        (void)unlink(out->pipe_path);
        close(lfd);
        lin_set_err(err_buf, err_cap, "fork() failed spawning worker", e);
        return -1;
    }

    if (pid == 0) {
        (void)prctl(PR_SET_PDEATHSIG, SIGTERM);
        if (getppid() != parent_pid) {
            _exit(1);
        }
        (void)setpgid(0, 0);

        struct sigaction dfl;
        memset(&dfl, 0, sizeof(dfl));
        dfl.sa_handler = SIG_DFL;
        sigemptyset(&dfl.sa_mask);
        (void)sigaction(SIGINT, &dfl, NULL);
        (void)sigaction(SIGTERM, &dfl, NULL);
        (void)sigaction(SIGCHLD, &dfl, NULL);
        (void)sigaction(SIGPIPE, &dfl, NULL);

        sigset_t empty;
        sigemptyset(&empty);
        (void)sigprocmask(SIG_SETMASK, &empty, NULL);

        if (apply_numa) {
            (void)sched_setaffinity(0, sizeof(numa_set), &numa_set);
        }

        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            (void)dup2(devnull, STDIN_FILENO);
            (void)dup2(devnull, STDOUT_FILENO);
            if (!keep_stderr) {
                (void)dup2(devnull, STDERR_FILENO);
            }
            if (devnull > STDERR_FILENO) close(devnull);
        }

        execve(spec->engine_path, child_argv, envp);
        _exit(127);
    }

    lin_free_env(envp);
    (void)setpgid(pid, pid);

    out->pid = (uint64_t)pid;
    out->pgid = (uint64_t)pid;
    out->listen_handle = (intptr_t)lfd;
    out->ipc_handle = (intptr_t)-1;
    out->alive = 1;

    int pidfd = -1;
#ifdef SYS_pidfd_open
    pidfd = (int)syscall(SYS_pidfd_open, pid, 0U);
#endif
    if (pidfd >= 0) {
        (void)lin_set_nonblock_cloexec(pidfd);
        lin_fd_ctx_t *pctx = (lin_fd_ctx_t *)calloc(1U, sizeof(lin_fd_ctx_t));
        if (pctx) {
            pctx->kind = LIN_CTX_PIDFD;
            pctx->fd = pidfd;
            pctx->tag = worker_tag;
            pctx->worker_pid = pid;
            memset(&ev, 0, sizeof(ev));
            ev.events = EPOLLIN;
            ev.data.ptr = pctx;
            if (epoll_ctl(loop->epfd, EPOLL_CTL_ADD, pidfd, &ev) == 0) {
                pctx->next = loop->fds;
                loop->fds = pctx;
                out->proc_handle = (intptr_t)pidfd;
                return 0;
            }
            free(pctx);
        }
        close(pidfd);
    }

    /* SIGCHLD waitpid fallback when pidfd_open is unavailable */
    lin_child_watch_t *cw = (lin_child_watch_t *)calloc(1U, sizeof(lin_child_watch_t));
    if (cw) {
        cw->pid = pid;
        cw->tag = worker_tag;
        cw->next = loop->children;
        loop->children = cw;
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
            lin_fd_ctx_t *lctx = lin_ctx_find(loop, (int)w->listen_handle);
            if (lctx && lctx->kind == LIN_CTX_LISTEN_WORKER) {
                (void)epoll_ctl(loop->epfd, EPOLL_CTL_DEL, lctx->fd, NULL);
                if (lctx->pipe_path[0] != '\0') (void)unlink(lctx->pipe_path);
                close(lctx->fd);
                lin_ctx_unlink(loop, lctx);
                free(lctx);
            }
        }
        if (w->proc_handle >= 0) {
            lin_fd_ctx_t *pctx = lin_ctx_find(loop, (int)w->proc_handle);
            if (pctx && pctx->kind == LIN_CTX_PIDFD) {
                (void)epoll_ctl(loop->epfd, EPOLL_CTL_DEL, pctx->fd, NULL);
                close(pctx->fd);
                lin_ctx_unlink(loop, pctx);
                free(pctx);
            }
        }
        if (w->pid > 0ULL) {
            lin_child_watch_t **pp = &loop->children;
            while (*pp != NULL) {
                if ((*pp)->pid == (pid_t)w->pid) {
                    lin_child_watch_t *rm = *pp;
                    *pp = rm->next;
                    free(rm);
                    break;
                }
                pp = &(*pp)->next;
            }
        }
    }
    if (w->pid > 0ULL) {
        int st = 0;
        (void)waitpid((pid_t)w->pid, &st, WNOHANG);
    }
    w->listen_handle = (intptr_t)-1;
    w->proc_handle = (intptr_t)-1;
    w->ipc_handle = (intptr_t)-1;
    w->alive = 0;
}

static int lin_wait_status_to_code(int st) {
    if (WIFEXITED(st)) return WEXITSTATUS(st);
    if (WIFSIGNALED(st)) return 128 + WTERMSIG(st);
    return 1;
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
        loop->pending_head = 0;
        loop->pending_len = 0;
    }
    if (out_n > 0) return out_n;

    struct epoll_event evs[64];
    int nfds = epoll_wait(loop->epfd, evs, 64, timeout_ms);
    if (nfds < 0) {
        if (errno == EINTR) return 0;
        return -1;
    }

    for (int i = 0; i < nfds; i++) {
        lin_fd_ctx_t *ctx = (lin_fd_ctx_t *)evs[i].data.ptr;
        if (!ctx) continue;
        uint32_t mask = evs[i].events;

        if (ctx->kind == LIN_CTX_SIGPIPE) {
            uint8_t sbuf[64];
            int saw_term = 0;
            int term_sig = 0;
            int saw_chld = 0;
            for (;;) {
                ssize_t nr = read(ctx->fd, sbuf, sizeof(sbuf));
                if (nr <= 0) break;
                for (ssize_t k = 0; k < nr; k++) {
                    if (sbuf[k] == (uint8_t)SIGCHLD) {
                        saw_chld = 1;
                    } else if (sbuf[k] == (uint8_t)SIGINT || sbuf[k] == (uint8_t)SIGTERM) {
                        saw_term = 1;
                        term_sig = (int)sbuf[k];
                    }
                }
            }
            if (saw_term) {
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_SIGNAL;
                oe.handle = (intptr_t)-1;
                oe.status = term_sig;
                lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
            if (saw_chld) {
                lin_child_watch_t **pp = &loop->children;
                while (*pp != NULL) {
                    lin_child_watch_t *cw = *pp;
                    int st = 0;
                    pid_t wr = waitpid(cw->pid, &st, WNOHANG);
                    if (wr == cw->pid || (wr < 0 && errno == ECHILD)) {
                        frdc_ow_event_t oe;
                        memset(&oe, 0, sizeof(oe));
                        oe.kind = FRDC_EV_WORKER_EXIT;
                        oe.tag = cw->tag;
                        oe.handle = (intptr_t)cw->pid;
                        oe.status = (wr == cw->pid) ? lin_wait_status_to_code(st) : 1;
                        lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
                        *pp = cw->next;
                        free(cw);
                        continue;
                    }
                    pp = &cw->next;
                }
            }
        } else if (ctx->kind == LIN_CTX_LISTEN_CLIENT) {
            for (;;) {
                int cfd = accept4(ctx->fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
                if (cfd < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_CLIENT_ACCEPT;
                oe.handle = (intptr_t)cfd;
                lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
        } else if (ctx->kind == LIN_CTX_LISTEN_WORKER) {
            int wfd;
            do {
                wfd = accept4(ctx->fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
            } while (wfd < 0 && errno == EINTR);
            if (wfd >= 0) {
                uintptr_t wtag = ctx->tag;
                (void)epoll_ctl(loop->epfd, EPOLL_CTL_DEL, ctx->fd, NULL);
                if (ctx->pipe_path[0] != '\0') (void)unlink(ctx->pipe_path);
                close(ctx->fd);
                lin_ctx_unlink(loop, ctx);
                free(ctx);

                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_WORKER_ACCEPT;
                oe.tag = wtag;
                oe.handle = (intptr_t)wfd;
                lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
        } else if (ctx->kind == LIN_CTX_PIDFD) {
            int st = 0;
            pid_t wr = waitpid(ctx->worker_pid, &st, WNOHANG);
            int code = (wr == ctx->worker_pid) ? lin_wait_status_to_code(st) : 0;
            uintptr_t wtag = ctx->tag;
            pid_t wpid = ctx->worker_pid;

            (void)epoll_ctl(loop->epfd, EPOLL_CTL_DEL, ctx->fd, NULL);
            close(ctx->fd);
            lin_ctx_unlink(loop, ctx);
            free(ctx);

            frdc_ow_event_t oe;
            memset(&oe, 0, sizeof(oe));
            oe.kind = FRDC_EV_WORKER_EXIT;
            oe.tag = wtag;
            oe.handle = (intptr_t)wpid;
            oe.status = code;
            lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
        } else if (ctx->kind == LIN_CTX_CONN) {
            if (mask & EPOLLIN) {
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_READ;
                oe.tag = ctx->tag;
                oe.handle = (intptr_t)ctx->fd;
                lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
            if ((mask & EPOLLOUT) && ctx->want_write) {
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_WRITE;
                oe.tag = ctx->tag;
                oe.handle = (intptr_t)ctx->fd;
                lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
            if (!(mask & EPOLLIN) && (mask & (EPOLLERR | EPOLLHUP | EPOLLRDHUP))) {
                frdc_ow_event_t oe;
                memset(&oe, 0, sizeof(oe));
                oe.kind = FRDC_EV_CLOSE;
                oe.tag = ctx->tag;
                oe.handle = (intptr_t)ctx->fd;
                lin_emit_or_queue(loop, events, max_events, &out_n, &oe);
            }
        }
    }

    return out_n;
}
