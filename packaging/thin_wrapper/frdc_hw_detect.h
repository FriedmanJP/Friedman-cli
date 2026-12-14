/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#ifndef FRDC_HW_DETECT_H
#define FRDC_HW_DETECT_H

#include <ctype.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    FRDC_PROFILE_TINY = 0,
    FRDC_PROFILE_SMALL = 1,
    FRDC_PROFILE_MEDIUM = 2,
    FRDC_PROFILE_LARGE = 3
} frdc_profile_t;

typedef struct {
    int      hw_perf_cores;
    int      quota_cores;
    int      c_cores;
    int      numa_nodes;
    uint64_t host_ram_mb;
    uint64_t limit_ram_mb;
    uint64_t eff_ram_mb;
    int      is_container;
} frdc_hw_info_t;

#define FRDC_OW_MAX_WORKERS 16

typedef struct {
    frdc_profile_t profile;
    int            w_min;
    int            w_max;
    int            s_max;
    uint64_t       pool_budget_mb;
    uint64_t       worker_budget_mb;
    uint64_t       heap_hint_mb;
    uint64_t       cache_max_mb;
    int            worker_t_def[FRDC_OW_MAX_WORKERS];
    int            worker_t_int[FRDC_OW_MAX_WORKERS];
    int            worker_gc_mark[FRDC_OW_MAX_WORKERS];
    int            worker_gc_sweep[FRDC_OW_MAX_WORKERS];
    int            blas_threads;
    int            numa_pin;
    int            idle_seconds;
    int            objcache_enabled;
    frdc_hw_info_t hw;
} frdc_pool_plan_t;

void frdc_hw_detect(frdc_hw_info_t *out);

static inline const char *frdc_profile_name(frdc_profile_t p) {
    switch (p) {
        case FRDC_PROFILE_TINY:   return "tiny";
        case FRDC_PROFILE_SMALL:  return "small";
        case FRDC_PROFILE_MEDIUM: return "medium";
        case FRDC_PROFILE_LARGE:  return "large";
        default:                  return "medium";
    }
}

static inline int frdc_hw_ascii_ieq(const char *a, const char *b) {
    if (!a || !b) return 0;
    while (*a && *b) {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b)) {
            return 0;
        }
        a++;
        b++;
    }
    return (*a == '\0' && *b == '\0');
}

static inline int frdc_hw_parse_profile_str(const char *raw, frdc_profile_t *out) {
    if (!raw || !out) return 0;
    while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
    size_t len = strlen(raw);
    while (len > 0 && (raw[len - 1] == ' ' || raw[len - 1] == '\t' ||
                       raw[len - 1] == '\r' || raw[len - 1] == '\n')) {
        len--;
    }
    if (len == 0 || len >= 16U) return 0;

    char buf[16];
    memcpy(buf, raw, len);
    buf[len] = '\0';

    if (frdc_hw_ascii_ieq(buf, "tiny")) {
        *out = FRDC_PROFILE_TINY;
        return 1;
    }
    if (frdc_hw_ascii_ieq(buf, "small")) {
        *out = FRDC_PROFILE_SMALL;
        return 1;
    }
    if (frdc_hw_ascii_ieq(buf, "medium")) {
        *out = FRDC_PROFILE_MEDIUM;
        return 1;
    }
    if (frdc_hw_ascii_ieq(buf, "large")) {
        *out = FRDC_PROFILE_LARGE;
        return 1;
    }
    return 0;
}

static inline int frdc_hw_parse_env_int(const char *name, int *out_val) {
    const char *raw = getenv(name);
    if (!raw) return 0;
    while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
    if (*raw == '\0') return 0;

    char *endp = NULL;
    long v = strtol(raw, &endp, 10);
    if (!endp || endp == raw) return 0;
    while (*endp == ' ' || *endp == '\t' || *endp == '\r' || *endp == '\n') endp++;
    if (*endp != '\0') return 0;
    if (v < -2147483647L || v > 2147483647L) return 0;
    *out_val = (int)v;
    return 1;
}

static inline int frdc_hw_parse_env_u64(const char *name, uint64_t *out_val) {
    const char *raw = getenv(name);
    if (!raw) return 0;
    while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
    if (*raw == '\0' || *raw == '-') return 0;

    char *endp = NULL;
    unsigned long long v = strtoull(raw, &endp, 10);
    if (!endp || endp == raw) return 0;
    while (*endp == ' ' || *endp == '\t' || *endp == '\r' || *endp == '\n') endp++;
    if (*endp != '\0') return 0;
    *out_val = (uint64_t)v;
    return 1;
}

static inline int frdc_hw_parse_env_bool(const char *name, int *out_val) {
    const char *raw = getenv(name);
    if (!raw) return 0;
    while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
    size_t len = strlen(raw);
    while (len > 0 && (raw[len - 1] == ' ' || raw[len - 1] == '\t' ||
                       raw[len - 1] == '\r' || raw[len - 1] == '\n')) {
        len--;
    }
    if (len == 0 || len >= 16U) return 0;

    char buf[16];
    memcpy(buf, raw, len);
    buf[len] = '\0';

    if (strcmp(buf, "1") == 0 || frdc_hw_ascii_ieq(buf, "true") ||
        frdc_hw_ascii_ieq(buf, "yes") || frdc_hw_ascii_ieq(buf, "on")) {
        *out_val = 1;
        return 1;
    }
    if (strcmp(buf, "0") == 0 || frdc_hw_ascii_ieq(buf, "false") ||
        frdc_hw_ascii_ieq(buf, "no") || frdc_hw_ascii_ieq(buf, "off")) {
        *out_val = 0;
        return 1;
    }
    return 0;
}

static inline int frdc_hw_parse_env_gc_threads(const char *name, int *mark_out, int *sweep_out) {
    const char *raw = getenv(name);
    if (!raw) return 0;
    while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
    if (*raw == '\0') return 0;

    char *endp = NULL;
    long m = strtol(raw, &endp, 10);
    if (!endp || endp == raw || m < 1L || m > 64L) return 0;
    long s = 0L;
    if (*endp == ',') {
        const char *sp = endp + 1;
        char *end2 = NULL;
        s = strtol(sp, &end2, 10);
        if (!end2 || end2 == sp || s < 0L || s > 64L) return 0;
        endp = end2;
    }
    while (*endp == ' ' || *endp == '\t' || *endp == '\r' || *endp == '\n') endp++;
    if (*endp != '\0') return 0;
    *mark_out = (int)m;
    *sweep_out = (int)s;
    return 1;
}

static inline int frdc_hw_clamp_int(int v, int lo, int hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static inline uint64_t frdc_hw_clamp_u64(uint64_t v, uint64_t lo, uint64_t hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static inline void frdc_compute_pool_plan(
    const frdc_hw_info_t *hw,
    const char *profile_override,
    int workers_override,
    int threads_override,
    uint64_t mem_limit_mb_override,
    int idle_override,
    frdc_pool_plan_t *plan)
{
    if (!plan) return;
    memset(plan, 0, sizeof(*plan));

    if (hw) {
        plan->hw = *hw;
    } else {
        plan->hw.hw_perf_cores = 2;
        plan->hw.quota_cores = 2;
        plan->hw.c_cores = 2;
        plan->hw.numa_nodes = 1;
        plan->hw.host_ram_mb = 4096ULL;
        plan->hw.limit_ram_mb = 4096ULL;
        plan->hw.eff_ram_mb = 4096ULL;
        plan->hw.is_container = 0;
    }

    if (plan->hw.hw_perf_cores < 1) plan->hw.hw_perf_cores = 1;
    if (plan->hw.quota_cores < 1) plan->hw.quota_cores = plan->hw.hw_perf_cores;
    plan->hw.c_cores = (plan->hw.hw_perf_cores < plan->hw.quota_cores)
                           ? plan->hw.hw_perf_cores
                           : plan->hw.quota_cores;
    if (plan->hw.c_cores < 1) plan->hw.c_cores = 1;
    if (plan->hw.numa_nodes < 1) plan->hw.numa_nodes = 1;

    if (plan->hw.host_ram_mb < 1024ULL) plan->hw.host_ram_mb = 1024ULL;
    if (plan->hw.limit_ram_mb == 0ULL || plan->hw.limit_ram_mb > plan->hw.host_ram_mb) {
        plan->hw.limit_ram_mb = plan->hw.host_ram_mb;
    }
    plan->hw.eff_ram_mb = (plan->hw.host_ram_mb < plan->hw.limit_ram_mb)
                              ? plan->hw.host_ram_mb
                              : plan->hw.limit_ram_mb;
    if (plan->hw.eff_ram_mb < 1024ULL) plan->hw.eff_ram_mb = 1024ULL;

    int c_cores = plan->hw.c_cores;
    uint64_t eff_ram_mb = plan->hw.eff_ram_mb;

    /* 1. Compute pool RAM budget (CLI > FRDC_MEMORY_LIMIT_MB > auto) */
    uint64_t pool_budget_mb;
    if (plan->hw.is_container) {
        uint64_t pct = (eff_ram_mb * 80ULL) / 100ULL;
        pool_budget_mb = (pct > 128ULL) ? (pct - 128ULL) : 1024ULL;
        if (pool_budget_mb < 1024ULL) pool_budget_mb = 1024ULL;
    } else if (eff_ram_mb <= 32768ULL) {
        uint64_t half = (eff_ram_mb * 50ULL) / 100ULL;
        uint64_t reserve = (eff_ram_mb > 2048ULL) ? (eff_ram_mb - 2048ULL) : 1024ULL;
        pool_budget_mb = (half < reserve) ? half : reserve;
        if (pool_budget_mb < 1024ULL) pool_budget_mb = 1024ULL;
    } else {
        pool_budget_mb = (eff_ram_mb * 70ULL) / 100ULL;
        if (pool_budget_mb < 1024ULL) pool_budget_mb = 1024ULL;
    }

    if (mem_limit_mb_override > 0ULL) {
        pool_budget_mb = (mem_limit_mb_override < 1024ULL) ? 1024ULL : mem_limit_mb_override;
    } else {
        uint64_t env_mem = 0ULL;
        if (frdc_hw_parse_env_u64("FRDC_MEMORY_LIMIT_MB", &env_mem) && env_mem > 0ULL) {
            pool_budget_mb = (env_mem < 1024ULL) ? 1024ULL : env_mem;
        }
    }

    /* 2. Profile classification (CLI > FRDC_PROFILE > auto) */
    frdc_profile_t profile;
    if (eff_ram_mb <= 4096ULL || c_cores <= 2) {
        profile = FRDC_PROFILE_TINY;
    } else if (eff_ram_mb <= 10240ULL) {
        profile = FRDC_PROFILE_SMALL;
    } else if (eff_ram_mb <= 49152ULL) {
        profile = FRDC_PROFILE_MEDIUM;
    } else {
        profile = FRDC_PROFILE_LARGE;
    }

    int profile_overridden = 0;
    if (frdc_hw_parse_profile_str(profile_override, &profile)) {
        profile_overridden = 1;
    } else if (frdc_hw_parse_profile_str(getenv("FRDC_PROFILE"), &profile)) {
        profile_overridden = 1;
    }
    plan->profile = profile;

    /* 3. Worker pool cardinality (CLI > FRDC_WORKERS > auto) */
    int req_workers = 0;
    if (workers_override > 0) {
        req_workers = workers_override;
    } else {
        int env_w = 0;
        if (frdc_hw_parse_env_int("FRDC_WORKERS", &env_w) && env_w > 0) {
            req_workers = env_w;
        }
    }

    uint64_t w_mem_u64 = (pool_budget_mb > 200ULL) ? ((pool_budget_mb - 200ULL) / 2400ULL) : 1ULL;
    if (w_mem_u64 < 1ULL) w_mem_u64 = 1ULL;
    if (w_mem_u64 > (uint64_t)FRDC_OW_MAX_WORKERS) w_mem_u64 = (uint64_t)FRDC_OW_MAX_WORKERS;
    int w_mem = (int)w_mem_u64;
    int w_cpu = frdc_hw_clamp_int((c_cores + 3) / 4, 1, FRDC_OW_MAX_WORKERS);

    int is_asym_medium = (req_workers <= 0 &&
                          profile == FRDC_PROFILE_MEDIUM &&
                          c_cores >= 4 && c_cores <= 7 &&
                          eff_ram_mb >= 11264ULL && eff_ram_mb <= 25600ULL &&
                          pool_budget_mb >= 6000ULL);

    int w_min = 1;
    int w_max = 1;
    if (req_workers > 0) {
        w_max = frdc_hw_clamp_int(req_workers, 1, FRDC_OW_MAX_WORKERS);
        w_min = w_max;
    } else if (is_asym_medium) {
        w_min = 1;
        w_max = 2;
    } else {
        w_max = (w_mem < w_cpu) ? w_mem : w_cpu;
        w_max = frdc_hw_clamp_int(w_max, 1, FRDC_OW_MAX_WORKERS);
        if (profile == FRDC_PROFILE_TINY) {
            w_max = 1;
            w_min = 1;
        } else if (profile == FRDC_PROFILE_SMALL) {
            if (profile_overridden && w_max > 2) w_max = 2;
            w_min = 1;
        } else {
            w_min = (w_max >= 2) ? 2 : 1;
        }
    }

    plan->w_min = w_min;
    plan->w_max = w_max;
    plan->s_max = (c_cores > 1) ? c_cores : 1;
    plan->pool_budget_mb = pool_budget_mb;

    /* 4. Per-worker thread & GC sizing (CLI > FRDC_THREADS / FRDC_GC_THREADS > auto) */
    int req_threads = 0;
    if (threads_override > 0) {
        req_threads = frdc_hw_clamp_int(threads_override, 1, 64);
    } else {
        int env_t = 0;
        if (frdc_hw_parse_env_int("FRDC_THREADS", &env_t) && env_t > 0) {
            req_threads = frdc_hw_clamp_int(env_t, 1, 64);
        }
    }

    int gc_overridden = 0;
    int gc_ovr_mark = 1;
    int gc_ovr_sweep = 0;
    if (frdc_hw_parse_env_gc_threads("FRDC_GC_THREADS", &gc_ovr_mark, &gc_ovr_sweep)) {
        gc_overridden = 1;
    }

    int max_auto_t = (profile == FRDC_PROFILE_LARGE && c_cores >= 64 && eff_ram_mb >= 196608ULL) ? 8 : 4;
    int default_t_def = (req_threads > 0) ? req_threads : frdc_hw_clamp_int(c_cores, 1, max_auto_t);
    int default_t_int = 1;

    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        int t_def = default_t_def;
        int t_int = default_t_int;
        int gc_m;
        int gc_s;

        if (is_asym_medium && req_threads <= 0) {
            if (i == 0) {
                t_def = 4;
                t_int = 1;
                gc_m = 2;
                gc_s = 1;
            } else {
                t_def = 2;
                t_int = 1;
                gc_m = 1;
                gc_s = 0;
            }
        } else {
            if (t_def >= 4) {
                gc_m = 2;
                gc_s = 1;
            } else if (t_def == 3) {
                gc_m = 2;
                gc_s = 0;
            } else {
                gc_m = 1;
                gc_s = 0;
            }
        }

        if (gc_overridden) {
            gc_m = gc_ovr_mark;
            gc_s = gc_ovr_sweep;
        }

        plan->worker_t_def[i] = t_def;
        plan->worker_t_int[i] = t_int;
        plan->worker_gc_mark[i] = gc_m;
        plan->worker_gc_sweep[i] = gc_s;
    }

    /* 5. Per-worker memory budgets, BLAS, NUMA, idle TTL, and objcache */
    uint64_t usable_pool = (pool_budget_mb > 128ULL) ? (pool_budget_mb - 128ULL) : 1024ULL;
    uint64_t per_worker = usable_pool / (uint64_t)(w_max > 0 ? w_max : 1);
    plan->worker_budget_mb = (per_worker < 1024ULL) ? 1024ULL : per_worker;

    uint64_t hint = (plan->worker_budget_mb * 72ULL) / 100ULL;
    plan->heap_hint_mb = (hint < 768ULL) ? 768ULL : hint;

    uint64_t cache_mb = frdc_hw_clamp_u64(plan->worker_budget_mb / 8ULL, 96ULL, 2048ULL);
    uint64_t env_cache = 0ULL;
    if (frdc_hw_parse_env_u64("FRDC_CACHE_MAX_MB", &env_cache)) {
        cache_mb = (env_cache > 65536ULL) ? 65536ULL : env_cache;
    }
    plan->cache_max_mb = cache_mb;

    int blas = 1;
    int env_blas = 0;
    if (frdc_hw_parse_env_int("FRDC_BLAS_THREADS", &env_blas) && env_blas > 0) {
        blas = frdc_hw_clamp_int(env_blas, 1, 64);
    }
    plan->blas_threads = blas;

    int numa_pin = (plan->hw.numa_nodes >= 2 && w_max >= 2) ? 1 : 0;
    int env_numa = 0;
    if (frdc_hw_parse_env_bool("FRDC_NUMA_PIN", &env_numa)) {
        numa_pin = env_numa;
    }
    plan->numa_pin = numa_pin;

    int idle_s = 1800;
    if (idle_override >= 0) {
        idle_s = idle_override;
    } else {
        int env_idle = 0;
        if (frdc_hw_parse_env_int("FRDC_IDLE_SECONDS", &env_idle) && env_idle >= 0) {
            idle_s = env_idle;
        }
    }
    plan->idle_seconds = idle_s;

    /* Always disabled on pooled workers to avoid shared-cache lock hazards on hard kill */
    plan->objcache_enabled = 0;
}

#ifdef __cplusplus
}
#endif

#endif /* FRDC_HW_DETECT_H */
