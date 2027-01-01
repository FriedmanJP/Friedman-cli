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
#include <limits.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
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
#else
#  include <unistd.h>
#endif

#include "frdc_overwatch.h"
#include "overwatch_jobs.h"

/* -------------------------------------------------------------------------
 * Broker constants, bounds, and tag encoding
 * ------------------------------------------------------------------------- */

#define OW_MAX_CLIENTS               512
#define OW_MAX_AGENTS                64
#define OW_AFFINITY_CAP              512
#define OW_COMPLETED_RING_CAP        64
#define OW_OP_TABLE_CAP              1024U
#define OW_OP_TABLE_MASK             (OW_OP_TABLE_CAP - 1U)
#define OW_MAX_EVENTS                64

#define OW_MAX_RX_BYTES \
    ((size_t)FRDIPC_MAX_PAYLOAD + (size_t)FRDIPC_HEADER_V3_SIZE + 4096U)
#define OW_MAX_TX_BYTES              (128U * 1024U * 1024U)
#define OW_READ_CHUNK_BYTES          65536U
#define OW_READ_TICK_BUDGET          (256U * 1024U)

#define OW_QUEUE_CAP_L1              128
#define OW_QUEUE_CAP_L2              256
#define OW_QUEUE_CAP_L3              128
#define OW_QUEUE_CAP_TOTAL           512
#define OW_MAX_BUFFERED_BYTES        (64U * 1024U * 1024U)

#define OW_TICK_INTERVAL_MS          250ULL
#define OW_HB_INTERVAL_MS            2000ULL
#define OW_HB_RTT_BACKOFF_MS         25ULL
#define OW_ACCURATE_RSS_MS           2000ULL
#define OW_TIER_DWELL_MS             3000ULL
#define OW_TRIM_T1_COOLDOWN_MS       10000ULL
#define OW_TRIM_T2_COOLDOWN_MS       15000ULL
#define OW_AIMD_COOLDOWN_MS          10000ULL
#define OW_AIMD_RECOVERY_MS          5000ULL
#define OW_SCALEUP_WAIT_MS           20ULL
#define OW_SCALEDOWN_IDLE_MS         120000ULL
#define OW_DRAIN_GRACE_MS            30000ULL
#define OW_SHUTDOWN_GRACE_MS         2000ULL
#define OW_SHUTDOWN_FLUSH_MIN_MS     150ULL
#define OW_WORKER_BACKOFF_RESET_MS   10000ULL
#define OW_DEAD_REAP_GRACE_MS        1000ULL
#define OW_AGING_L2_MS               5000ULL
#define OW_AGING_L3_MS               15000ULL
#define OW_MAX_INFLIGHT_STREAMS      64U

/* Compact 32-bit-safe event tag layout:
 * bit 31:    1 = worker, 0 = client
 * bits 20-30: slot index (0..2047)
 * bits 0-19:  non-zero generation (1..0xFFFFF)
 */
#define OW_TAG_WORKER_BIT            ((uintptr_t)0x80000000U)
#define OW_TAG_IDX_SHIFT             20U
#define OW_TAG_IDX_MASK              ((uintptr_t)0x7FFU)
#define OW_TAG_GEN_MASK              ((uintptr_t)0xFFFFFU)

typedef enum {
    OW_LANE_L1 = 0,
    OW_LANE_L2 = 1,
    OW_LANE_L3 = 2
} ow_lane_t;

typedef enum {
    OW_WORKER_EMPTY    = 0,
    OW_WORKER_STARTING = 1,
    OW_WORKER_READY    = 2,
    OW_WORKER_DRAINING = 3,
    OW_WORKER_DEAD     = 4
} ow_worker_state_t;

typedef enum {
    OW_TIER_T0 = 0,
    OW_TIER_T1 = 1,
    OW_TIER_T2 = 2,
    OW_TIER_T3 = 3,
    OW_TIER_T4 = 4
} ow_mem_tier_t;

typedef enum {
    OW_JOB_QUEUED   = 0,
    OW_JOB_INFLIGHT = 1
} ow_job_state_t;

static const int OW_LANE_QUANTA[3] = { 4, 10, 30 };
static const int OW_LANE_CAPS[3]   = { OW_QUEUE_CAP_L1, OW_QUEUE_CAP_L2, OW_QUEUE_CAP_L3 };

/* -------------------------------------------------------------------------
 * Core data structures
 * ------------------------------------------------------------------------- */

typedef struct {
    uint8_t *data;
    size_t   head;
    size_t   len;
    size_t   cap;
} ow_buf_t;

typedef struct {
    const char *id;
    ow_lane_t   lane;
    uint32_t    base_mem_mb;
    uint8_t     pure_compute;
    int         used;
} ow_op_entry_t;

typedef struct ow_job {
    uint64_t       dispatch_id;
    uint64_t       client_stream_id;
    uint32_t       client_req_id;
    uint32_t       deadline_ms;
    uint16_t       flags;
    uint8_t        client_wire_version;
    uint8_t        req_msg_type;
    ow_lane_t      lane;
    ow_job_state_t state;
    int            client_idx;
    uint32_t       client_gen;
    int            agent_idx;
    int            worker_idx;
    int            drr_cost;
    int            requeue_count;
    int            cancelled;
    int            detached;
    int            has_affinity;
    uint64_t       affinity_hash;
    uint64_t       enqueued_ms;
    uint64_t       started_ms;
    char           op_id[96];
    char           async_job_id[OW_JOB_ID_MAX];
    char          *mcp_rpc_id_json;
    uint8_t       *payload;
    uint32_t       payload_len;
    struct ow_job *q_prev;
    struct ow_job *q_next;
    struct ow_job *all_prev;
    struct ow_job *all_next;
} ow_job_t;

typedef struct {
    int       used;
    char      id[64];
    ow_job_t *q_head[3];
    ow_job_t *q_tail[3];
    int       queued_by_lane[3];
    int       queued_total;
    int       active_count;
    int       deficit[3];
    uint64_t  cumulative_wall_ms;
} ow_agent_t;

typedef struct {
    ow_worker_state_t state;
    int               index;
    uint32_t          gen;
    uintptr_t         tag;
    frdc_sys_worker_t sys;
    int               sys_closed;
    int               ipc_connected;
    int               ipc_broken;
    int               want_write;
    ow_buf_t          rx;
    ow_buf_t          tx;
    uint64_t          spawn_ms;
    uint64_t          ready_ms;
    uint64_t          dead_since_ms;
    uint64_t          real_pid;
    int               default_threads;
    int               interactive_threads;
    int               blas_threads;
    int               active_count;
    int               active_by_lane[3];
    uint64_t          total_completed;
    uint64_t          rss_mb;
    uint64_t          last_accurate_rss_ms;
    uint64_t          last_hb_sent_ms;
    uint64_t          last_hb_recv_ms;
    uint64_t          last_hb_rtt_ms;
    int               hb_pending;
    uint64_t          hb_seq;
    uint64_t          last_trim_ms;
    uint64_t          drain_since_ms;
    uint64_t          t3_since_ms;
    uint64_t          idle_since_ms;
    uint64_t          respawn_at_ms;
    uint64_t          respawn_backoff_ms;
    int               respawn_pending;
    int               draining_for_scaledown;
} ow_worker_t;

typedef struct {
    int       active;
    int       closing;
    int       broken;
    int       has_submitted_work;
    uint32_t  gen;
    uintptr_t tag;
    intptr_t  handle;
    int       want_write;
    uint8_t   wire_version;
    ow_buf_t  rx;
    ow_buf_t  tx;
    uint64_t  connected_ms;
} ow_client_t;

typedef struct {
    uint64_t key_hash;
    int      worker_idx;
    uint64_t last_used_ms;
    int      valid;
} ow_affinity_entry_t;

typedef struct {
    uint64_t client_stream_id;
    uint32_t client_req_id;
    int      exit_code;
    int      ok;
    uint64_t finished_ms;
    char     op_id[96];
    char     err_code[64];
} ow_completed_rec_t;

typedef struct {
    const frdc_pack_t  *pack;
    char                engine_path[FRDC_PATH_MAX];
    char                sock_path[FRDC_PATH_MAX];
    frdc_pool_plan_t    plan;
    frdc_ow_loop_t     *loop;
    uint64_t            self_pid;
    uint64_t            started_ms;
    uint64_t            last_activity_ms;
    uint64_t            last_tick_ms;
    uint64_t            next_dispatch_id;
    uint64_t            total_requests;
    uint64_t            prng_state;
    uint32_t            next_gen;

    /* Adaptive concurrency limiter & memory watchdog */
    int                 s_aimd;
    int                 s_eff;
    double              phi_mem;
    uint64_t            last_backoff_ms;
    uint64_t            clean_window_start_ms;
    int                 window_had_high_rtt;
    ow_mem_tier_t       mem_tier;
    ow_mem_tier_t       tier_candidate;
    uint64_t            tier_candidate_since_ms;
    int                 shutting_down;
    uint64_t            shutdown_start_ms;

    /* Scheduler & queue counters */
    int                 total_active;
    int                 active_by_lane[3];
    int                 total_queued;
    int                 queued_by_lane[3];
    size_t              buffered_bytes;
    int                 drr_cursor[3];

    ow_job_t           *inflight_head;
    ow_job_t           *inflight_tail;

    int                 client_count;
    ow_client_t        *clients;
    ow_worker_t         workers[FRDC_OW_MAX_WORKERS];
    ow_agent_t          agents[OW_MAX_AGENTS];
    ow_affinity_entry_t affinity[OW_AFFINITY_CAP];
    ow_completed_rec_t  completed_ring[OW_COMPLETED_RING_CAP];
    size_t              completed_ring_pos;
    ow_op_entry_t       op_table[OW_OP_TABLE_CAP];
    ow_job_mgr_t        jobs;
} ow_broker_t;

/* -------------------------------------------------------------------------
 * Utility helpers: PID, tags, PRNG, hashing, string matching, byte buffers
 * ------------------------------------------------------------------------- */

static uint64_t ow_self_pid(void) {
#ifdef _WIN32
    return (uint64_t)GetCurrentProcessId();
#else
    return (uint64_t)getpid();
#endif
}

static uint32_t ow_next_gen(ow_broker_t *ow) {
    uint32_t g = (ow->next_gen + 1U) & (uint32_t)OW_TAG_GEN_MASK;
    if (g == 0U) g = 1U;
    ow->next_gen = g;
    return g;
}

static uintptr_t ow_make_client_tag(int idx, uint32_t gen) {
    return (((uintptr_t)((uint32_t)idx & (uint32_t)OW_TAG_IDX_MASK)) << OW_TAG_IDX_SHIFT) |
           ((uintptr_t)(gen & (uint32_t)OW_TAG_GEN_MASK));
}

static uintptr_t ow_make_worker_tag(int idx, uint32_t gen) {
    return OW_TAG_WORKER_BIT |
           (((uintptr_t)((uint32_t)idx & (uint32_t)OW_TAG_IDX_MASK)) << OW_TAG_IDX_SHIFT) |
           ((uintptr_t)(gen & (uint32_t)OW_TAG_GEN_MASK));
}

static int ow_tag_is_worker(uintptr_t tag) {
    return (tag & OW_TAG_WORKER_BIT) != 0U;
}

static int ow_tag_index(uintptr_t tag) {
    return (int)((tag >> OW_TAG_IDX_SHIFT) & OW_TAG_IDX_MASK);
}

static uint32_t ow_tag_gen(uintptr_t tag) {
    return (uint32_t)(tag & OW_TAG_GEN_MASK);
}

static uint64_t ow_xorshift64(uint64_t *state) {
    uint64_t x = *state;
    if (x == 0ULL) x = 0x9E3779B97F4A7C15ULL;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    *state = x;
    return x;
}

static uint64_t ow_fnv1a_64_n(const char *s, size_t len) {
    uint64_t h = 0xCBF29CE484222325ULL;
    if (!s) return h;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)(unsigned char)s[i];
        h *= 0x00000100000001B3ULL;
    }
    return h;
}

static uint64_t ow_fnv1a_64(const char *s) {
    return s ? ow_fnv1a_64_n(s, strlen(s)) : 0xCBF29CE484222325ULL;
}

static int ow_str_ieq(const char *a, const char *b) {
    if (!a || !b) return 0;
    while (*a && *b) {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b)) return 0;
        a++;
        b++;
    }
    return (*a == '\0' && *b == '\0');
}

static int ow_str_icontains(const char *haystack, const char *needle) {
    if (!haystack || !needle || needle[0] == '\0') return 0;
    size_t nlen = strlen(needle);
    for (const char *p = haystack; *p != '\0'; p++) {
        size_t i = 0;
        while (i < nlen && p[i] != '\0' &&
               tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == nlen) return 1;
    }
    return 0;
}

static void ow_trim_copy(const char *src, char *dst, size_t cap) {
    if (!dst || cap == 0U) return;
    dst[0] = '\0';
    if (!src) return;
    while (*src == ' ' || *src == '\t' || *src == '\r' || *src == '\n') src++;
    size_t len = strlen(src);
    while (len > 0U && (src[len - 1U] == ' ' || src[len - 1U] == '\t' ||
                        src[len - 1U] == '\r' || src[len - 1U] == '\n')) {
        len--;
    }
    if (len >= cap) len = cap - 1U;
    if (len > 0U) memcpy(dst, src, len);
    dst[len] = '\0';
}

static const char *ow_worker_state_name(ow_worker_state_t st) {
    switch (st) {
        case OW_WORKER_STARTING: return "starting";
        case OW_WORKER_READY:    return "ready";
        case OW_WORKER_DRAINING: return "draining";
        case OW_WORKER_DEAD:     return "dead";
        default:                 return "empty";
    }
}

static const char *ow_tier_name(ow_mem_tier_t tier) {
    switch (tier) {
        case OW_TIER_T0: return "T0";
        case OW_TIER_T1: return "T1";
        case OW_TIER_T2: return "T2";
        case OW_TIER_T3: return "T3";
        case OW_TIER_T4: return "T4";
        default:         return "T0";
    }
}

static void ow_buf_init(ow_buf_t *b) {
    memset(b, 0, sizeof(*b));
}

static void ow_buf_free(ow_buf_t *b) {
    if (!b) return;
    free(b->data);
    memset(b, 0, sizeof(*b));
}

static void ow_buf_consume(ow_buf_t *b, size_t n) {
    if (!b || n == 0U) return;
    if (n >= b->len) {
        b->head = 0U;
        b->len = 0U;
        return;
    }
    b->head += n;
    b->len -= n;
    if (b->head >= 65536U && b->head >= b->cap / 2U) {
        if (b->len > 0U) {
            memmove(b->data, b->data + b->head, b->len);
        }
        b->head = 0U;
    }
}

static int ow_buf_reserve(ow_buf_t *b, size_t extra, size_t max_bytes) {
    if (!b) return -1;
    if (extra == 0U) return 0;
    if (extra > max_bytes || b->len > max_bytes - extra) return -1;
    if (b->head + b->len + extra <= b->cap) return 0;

    if (b->head > 0U) {
        if (b->len > 0U) {
            memmove(b->data, b->data + b->head, b->len);
        }
        b->head = 0U;
        if (b->len + extra <= b->cap) return 0;
    }

    size_t needed = b->len + extra;
    size_t ncap = (b->cap > 0U) ? b->cap : 4096U;
    while (ncap < needed) {
        if (ncap >= max_bytes / 2U) {
            ncap = max_bytes;
            break;
        }
        ncap *= 2U;
    }
    if (ncap < needed) return -1;

    uint8_t *ndata = (uint8_t *)realloc(b->data, ncap);
    if (!ndata) return -1;
    b->data = ndata;
    b->cap = ncap;
    return 0;
}

static int ow_buf_append(ow_buf_t *b, const void *src, size_t n, size_t max_bytes) {
    if (!b) return -1;
    if (n == 0U) return 0;
    if (!src) return -1;
    if (ow_buf_reserve(b, n, max_bytes) != 0) return -1;
    memcpy(b->data + b->head + b->len, src, n);
    b->len += n;
    return 0;
}

/* -------------------------------------------------------------------------
 * Dual-version FRDIPC v2/v3 stream framing helpers
 * ------------------------------------------------------------------------- */

/* Returns 1 if a complete frame is available, 0 if more bytes needed, -1 on protocol error. */
static int ow_try_decode_frame(
    const ow_buf_t *rx,
    frdc_ipc_frame_t *hdr_out,
    const uint8_t **payload_ptr_out,
    size_t *frame_bytes_out)
{
    if (!rx || rx->len < FRDIPC_HEADER_SIZE) return 0;
    const uint8_t *raw = rx->data + rx->head;

    uint32_t magic = frdc_rd_u32_be(raw + 0);
    if (magic != FRDIPC_MAGIC) return -1;

    uint8_t ver = raw[4];
    size_t hdr_size = 0U;
    memset(hdr_out, 0, sizeof(*hdr_out));

    if (ver == (uint8_t)FRDIPC_VERSION) {
        hdr_size = FRDIPC_HEADER_SIZE;
        if (frdc_ipc_decode_header(raw, hdr_out, NULL, 0U) != 0) return -1;
    } else if (ver == (uint8_t)FRDIPC_VERSION_3) {
        if (rx->len < FRDIPC_HEADER_V3_SIZE) return 0;
        hdr_size = FRDIPC_HEADER_V3_SIZE;
        if (frdc_ipc_decode_header_v3(raw, hdr_out, NULL, 0U) != 0) return -1;
    } else {
        return -1;
    }

    size_t total = hdr_size + (size_t)hdr_out->payload_len;
    if (rx->len < total) return 0;

    *payload_ptr_out = (hdr_out->payload_len > 0U) ? (raw + hdr_size) : NULL;
    *frame_bytes_out = total;
    return 1;
}

static int ow_enqueue_frame(
    ow_buf_t *tx,
    uint8_t wire_version,
    uint8_t msg_type,
    uint16_t flags,
    uint64_t stream_id,
    uint32_t deadline_ms,
    const uint8_t *payload,
    uint32_t payload_len)
{
    if (!tx || payload_len > FRDIPC_MAX_PAYLOAD) return -1;
    if (payload_len > 0U && !payload) return -1;

    size_t hdr_len = (wire_version == (uint8_t)FRDIPC_VERSION_3)
        ? (size_t)FRDIPC_HEADER_V3_SIZE
        : (size_t)FRDIPC_HEADER_SIZE;
    if (ow_buf_reserve(tx, hdr_len + (size_t)payload_len, OW_MAX_TX_BYTES) != 0) {
        return -1;
    }

    uint8_t hdr[FRDIPC_HEADER_V3_SIZE];
    if (wire_version == (uint8_t)FRDIPC_VERSION_3) {
        frdc_ipc_encode_header_v3(hdr, msg_type, flags, stream_id, deadline_ms, payload_len);
    } else {
        uint32_t rid = (uint32_t)(stream_id & 0xFFFFFFFFULL);
        frdc_ipc_encode_header(hdr, msg_type, flags, rid, payload_len);
    }

    if (ow_buf_append(tx, hdr, hdr_len, OW_MAX_TX_BYTES) != 0) return -1;
    if (payload_len > 0U &&
        ow_buf_append(tx, payload, (size_t)payload_len, OW_MAX_TX_BYTES) != 0) {
        return -1;
    }
    return 0;
}

/* -------------------------------------------------------------------------
 * FRDCACHE v3 O(1) operation metadata hash table & 4-lane classifier
 * ------------------------------------------------------------------------- */

static void ow_op_table_build(ow_broker_t *ow) {
    memset(ow->op_table, 0, sizeof(ow->op_table));
    if (!ow->pack || !ow->pack->ops || !yyjson_is_arr(ow->pack->ops)) return;

    size_t idx = 0U, max = 0U;
    yyjson_val *op_obj = NULL;
    yyjson_arr_foreach(ow->pack->ops, idx, max, op_obj) {
        yyjson_val *v_id = yyjson_obj_get(op_obj, "id");
        if (!v_id || !yyjson_is_str(v_id)) continue;
        const char *id = yyjson_get_str(v_id);
        if (!id || id[0] == '\0') continue;

        ow_lane_t lane = OW_LANE_L2;
        yyjson_val *v_cost = yyjson_obj_get(op_obj, "cost_class");
        if (v_cost && yyjson_is_str(v_cost)) {
            const char *cs = yyjson_get_str(v_cost);
            if (strcmp(cs, "fast") == 0) lane = OW_LANE_L1;
            else if (strcmp(cs, "heavy") == 0) lane = OW_LANE_L3;
            else lane = OW_LANE_L2;
        } else {
            /* Fallback heuristic if pack predates cost_class emission */
            if (strncmp(id, "handle.", 7) == 0 || strncmp(id, "data.", 5) == 0 ||
                strncmp(id, "math.", 5) == 0 || strncmp(id, "test.", 5) == 0 ||
                strncmp(id, "filter.", 7) == 0 || strncmp(id, "spectral.", 9) == 0 ||
                strncmp(id, "select.", 7) == 0 || strncmp(id, "io.", 3) == 0 ||
                strcmp(id, "schema") == 0) {
                lane = OW_LANE_L1;
            } else if (strcmp(id, "structural.estimate") == 0 ||
                       strcmp(id, "estimate.multivariate.tvpvar") == 0 ||
                       strcmp(id, "estimate.multivariate.mfvar") == 0 ||
                       strcmp(id, "run") == 0) {
                lane = OW_LANE_L3;
            }
        }

        uint32_t base_mem = (lane == OW_LANE_L1) ? 16U : ((lane == OW_LANE_L3) ? 256U : 64U);
        yyjson_val *v_mem = yyjson_obj_get(op_obj, "base_mem_mb");
        if (v_mem && yyjson_is_int(v_mem)) {
            int64_t mv = yyjson_get_sint(v_mem);
            if (mv > 0 && mv < 1048576) base_mem = (uint32_t)mv;
        }

        uint8_t pure = 0U;
        yyjson_val *v_pure = yyjson_obj_get(op_obj, "pure_compute");
        if (v_pure && yyjson_is_bool(v_pure) && yyjson_get_bool(v_pure)) {
            pure = 1U;
        }

        uint64_t h = ow_fnv1a_64(id);
        for (size_t probe = 0U; probe < OW_OP_TABLE_CAP; probe++) {
            size_t slot = (size_t)((h + probe) & OW_OP_TABLE_MASK);
            if (!ow->op_table[slot].used) {
                ow->op_table[slot].used = 1;
                ow->op_table[slot].id = id;
                ow->op_table[slot].lane = lane;
                ow->op_table[slot].base_mem_mb = base_mem;
                ow->op_table[slot].pure_compute = pure;
                break;
            }
        }
    }
}

static const ow_op_entry_t *ow_op_table_lookup(const ow_broker_t *ow, const char *op_id) {
    if (!ow || !op_id || op_id[0] == '\0') return NULL;
    uint64_t h = ow_fnv1a_64(op_id);
    for (size_t probe = 0U; probe < OW_OP_TABLE_CAP; probe++) {
        size_t slot = (size_t)((h + probe) & OW_OP_TABLE_MASK);
        if (!ow->op_table[slot].used) return NULL;
        if (strcmp(ow->op_table[slot].id, op_id) == 0) {
            return &ow->op_table[slot];
        }
    }
    return NULL;
}

static int ow_is_heavy_method_str(const char *s) {
    if (!s || s[0] == '\0') return 0;
    return ow_str_icontains(s, "smc2") ||
           ow_str_icontains(s, "smc") ||
           ow_str_icontains(s, "hmc") ||
           ow_str_icontains(s, "nuts") ||
           ow_str_icontains(s, "ssj") ||
           ow_str_icontains(s, "vfi");
}

static int ow_parse_i64_str(const char *s, int64_t *out) {
    if (!s || s[0] == '\0') return 0;
    char *endp = NULL;
    long long v = strtoll(s, &endp, 10);
    if (!endp || endp == s || *endp != '\0') return 0;
    *out = (int64_t)v;
    return 1;
}

static int ow_is_affinity_flag(const char *flag) {
    return (strcmp(flag, "--data") == 0 ||
            strcmp(flag, "--model") == 0 ||
            strcmp(flag, "--handle") == 0 ||
            strcmp(flag, "--input") == 0 ||
            strcmp(flag, "--file") == 0 ||
            strcmp(flag, "--path") == 0);
}

static void ow_inspect_params_obj(
    yyjson_val *obj,
    int *escalate_l3,
    int *has_affinity,
    uint64_t *affinity_hash)
{
    if (!obj || !yyjson_is_obj(obj)) return;

    size_t idx = 0U, max = 0U;
    yyjson_val *k = NULL, *v = NULL;
    yyjson_obj_foreach(obj, idx, max, k, v) {
        if (!k || !yyjson_is_str(k) || !v) continue;
        const char *ks = yyjson_get_str(k);

        if (strcmp(ks, "n_draws") == 0 || strcmp(ks, "draws") == 0 ||
            strcmp(ks, "ndraws") == 0 || strcmp(ks, "n-draws") == 0) {
            int64_t iv = 0;
            if (yyjson_is_int(v)) iv = yyjson_get_sint(v);
            else if (yyjson_is_str(v)) (void)ow_parse_i64_str(yyjson_get_str(v), &iv);
            if (iv > 15000) *escalate_l3 = 1;
        } else if (strcmp(ks, "n_boot") == 0 || strcmp(ks, "bootstrap") == 0 ||
                   strcmp(ks, "replications") == 0 || strcmp(ks, "n-boot") == 0 ||
                   strcmp(ks, "n_reps") == 0) {
            int64_t iv = 0;
            if (yyjson_is_int(v)) iv = yyjson_get_sint(v);
            else if (yyjson_is_str(v)) (void)ow_parse_i64_str(yyjson_get_str(v), &iv);
            if (iv >= 1000) *escalate_l3 = 1;
        } else if (strcmp(ks, "method") == 0 || strcmp(ks, "sampler") == 0 ||
                   strcmp(ks, "solver") == 0 || strcmp(ks, "algorithm") == 0) {
            if (yyjson_is_str(v) && ow_is_heavy_method_str(yyjson_get_str(v))) {
                *escalate_l3 = 1;
            }
        } else if (strcmp(ks, "nodes") == 0 && yyjson_is_arr(v)) {
            if (yyjson_arr_size(v) > 12U) *escalate_l3 = 1;
        } else if (strcmp(ks, "spec") == 0) {
            if (yyjson_is_obj(v)) {
                yyjson_val *vn = yyjson_obj_get(v, "nodes");
                if (vn && yyjson_is_arr(vn) && yyjson_arr_size(vn) > 12U) {
                    *escalate_l3 = 1;
                }
            } else if (yyjson_is_str(v)) {
                yyjson_doc *sdoc = yyjson_read(yyjson_get_str(v), yyjson_get_len(v), 0);
                if (sdoc) {
                    yyjson_val *sroot = yyjson_doc_get_root(sdoc);
                    yyjson_val *vn = sroot ? yyjson_obj_get(sroot, "nodes") : NULL;
                    if (vn && yyjson_is_arr(vn) && yyjson_arr_size(vn) > 12U) {
                        *escalate_l3 = 1;
                    }
                    yyjson_doc_free(sdoc);
                }
            }
        } else if (!(*has_affinity) &&
                   (strcmp(ks, "data") == 0 || strcmp(ks, "model") == 0 ||
                    strcmp(ks, "handle") == 0 || strcmp(ks, "input") == 0 ||
                    strcmp(ks, "file") == 0 || strcmp(ks, "path") == 0)) {
            if (yyjson_is_str(v) && yyjson_get_len(v) > 0U) {
                *affinity_hash = ow_fnv1a_64_n(yyjson_get_str(v), yyjson_get_len(v));
                *has_affinity = 1;
            }
        }
    }
}

typedef struct {
    ow_lane_t lane;
    int       drr_cost;
    int       has_affinity;
    uint64_t  affinity_hash;
    int       has_budget_wall_ms;
    uint64_t  budget_wall_ms;
    int       has_budget_ram_mb;
    uint64_t  budget_ram_mb;
    char      op_id[96];
    char      agent_id[64];
    char     *mcp_rpc_id_json;
} ow_class_info_t;

static void ow_classify_request(
    const ow_broker_t *ow,
    uint8_t msg_type,
    uint16_t flags,
    const uint8_t *payload,
    uint32_t payload_len,
    ow_class_info_t *out)
{
    memset(out, 0, sizeof(*out));
    out->lane = OW_LANE_L2;
    out->drr_cost = 4;
    snprintf(out->agent_id, sizeof(out->agent_id), "default");

    int escalate_l3 = 0;
    uint32_t base_mem_mb = 64U;
    int lane_from_pack = 0;

    if (payload && payload_len > 0U) {
        yyjson_doc *doc = yyjson_read((const char *)payload, (size_t)payload_len, 0);
        yyjson_val *root = doc ? yyjson_doc_get_root(doc) : NULL;
        if (root && yyjson_is_obj(root)) {
            yyjson_val *v_ag = yyjson_obj_get(root, "agent_id");
            if (v_ag && yyjson_is_str(v_ag) && yyjson_get_len(v_ag) > 0U) {
                ow_trim_copy(yyjson_get_str(v_ag), out->agent_id, sizeof(out->agent_id));
                if (out->agent_id[0] == '\0') snprintf(out->agent_id, sizeof(out->agent_id), "default");
            }
            yyjson_val *v_bw = yyjson_obj_get(root, "budget_wall_ms");
            if (v_bw && yyjson_is_int(v_bw)) {
                int64_t bv = yyjson_get_sint(v_bw);
                if (bv >= 0) {
                    out->has_budget_wall_ms = 1;
                    out->budget_wall_ms = (uint64_t)bv;
                }
            }
            yyjson_val *v_br = yyjson_obj_get(root, "budget_ram_mb");
            if (v_br && yyjson_is_int(v_br)) {
                int64_t bv = yyjson_get_sint(v_br);
                if (bv >= 0) {
                    out->has_budget_ram_mb = 1;
                    out->budget_ram_mb = (uint64_t)bv;
                }
            }

            if (msg_type == FRDIPC_MSG_EXEC_REQ) {
                yyjson_val *v_argv = yyjson_obj_get(root, "argv");
                if (v_argv && yyjson_is_arr(v_argv)) {
                    const char *cmd_toks[3];
                    int n_cmd = 0;
                    int expect_val = 0;
                    const char *prev_flag = NULL;

                    size_t idx = 0U, max = 0U;
                    yyjson_val *el = NULL;
                    yyjson_arr_foreach(v_argv, idx, max, el) {
                        if (!el || !yyjson_is_str(el)) continue;
                        const char *tok = yyjson_get_str(el);
                        if (!tok) continue;

                        if (expect_val && prev_flag) {
                            expect_val = 0;
                            if (strcmp(prev_flag, "--agent-id") == 0) {
                                ow_trim_copy(tok, out->agent_id, sizeof(out->agent_id));
                                if (out->agent_id[0] == '\0') {
                                    snprintf(out->agent_id, sizeof(out->agent_id), "default");
                                }
                            } else if (strcmp(prev_flag, "--budget-wall-ms") == 0) {
                                int64_t iv = 0;
                                if (ow_parse_i64_str(tok, &iv) && iv >= 0) {
                                    out->has_budget_wall_ms = 1;
                                    out->budget_wall_ms = (uint64_t)iv;
                                }
                            } else if (strcmp(prev_flag, "--budget-ram-mb") == 0) {
                                int64_t iv = 0;
                                if (ow_parse_i64_str(tok, &iv) && iv >= 0) {
                                    out->has_budget_ram_mb = 1;
                                    out->budget_ram_mb = (uint64_t)iv;
                                }
                            } else if (strcmp(prev_flag, "--n-draws") == 0 ||
                                       strcmp(prev_flag, "--draws") == 0) {
                                int64_t iv = 0;
                                if (ow_parse_i64_str(tok, &iv) && iv > 15000) escalate_l3 = 1;
                            } else if (strcmp(prev_flag, "--n-boot") == 0 ||
                                       strcmp(prev_flag, "--bootstrap") == 0 ||
                                       strcmp(prev_flag, "--replications") == 0) {
                                int64_t iv = 0;
                                if (ow_parse_i64_str(tok, &iv) && iv >= 1000) escalate_l3 = 1;
                            } else if (strcmp(prev_flag, "--method") == 0 ||
                                       strcmp(prev_flag, "--sampler") == 0 ||
                                       strcmp(prev_flag, "--solver") == 0) {
                                if (ow_is_heavy_method_str(tok)) escalate_l3 = 1;
                            } else if (strcmp(prev_flag, "--params") == 0 ||
                                       strcmp(prev_flag, "--spec") == 0) {
                                yyjson_doc *pdoc = yyjson_read(tok, strlen(tok), 0);
                                if (pdoc) {
                                    ow_inspect_params_obj(
                                        yyjson_doc_get_root(pdoc),
                                        &escalate_l3, &out->has_affinity, &out->affinity_hash);
                                    yyjson_doc_free(pdoc);
                                }
                            } else if (!out->has_affinity && ow_is_affinity_flag(prev_flag) && tok[0] != '\0') {
                                out->affinity_hash = ow_fnv1a_64(tok);
                                out->has_affinity = 1;
                            }
                            prev_flag = NULL;
                            continue;
                        }

                        if (strncmp(tok, "--", 2) == 0) {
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

                            if (val) {
                                if (strcmp(fbuf, "--agent-id") == 0) {
                                    ow_trim_copy(val, out->agent_id, sizeof(out->agent_id));
                                    if (out->agent_id[0] == '\0') {
                                        snprintf(out->agent_id, sizeof(out->agent_id), "default");
                                    }
                                } else if (strcmp(fbuf, "--budget-wall-ms") == 0) {
                                    int64_t iv = 0;
                                    if (ow_parse_i64_str(val, &iv) && iv >= 0) {
                                        out->has_budget_wall_ms = 1;
                                        out->budget_wall_ms = (uint64_t)iv;
                                    }
                                } else if (strcmp(fbuf, "--budget-ram-mb") == 0) {
                                    int64_t iv = 0;
                                    if (ow_parse_i64_str(val, &iv) && iv >= 0) {
                                        out->has_budget_ram_mb = 1;
                                        out->budget_ram_mb = (uint64_t)iv;
                                    }
                                } else if (strcmp(fbuf, "--n-draws") == 0 ||
                                           strcmp(fbuf, "--draws") == 0) {
                                    int64_t iv = 0;
                                    if (ow_parse_i64_str(val, &iv) && iv > 15000) escalate_l3 = 1;
                                } else if (strcmp(fbuf, "--n-boot") == 0 ||
                                           strcmp(fbuf, "--bootstrap") == 0 ||
                                           strcmp(fbuf, "--replications") == 0) {
                                    int64_t iv = 0;
                                    if (ow_parse_i64_str(val, &iv) && iv >= 1000) escalate_l3 = 1;
                                } else if (strcmp(fbuf, "--method") == 0 ||
                                           strcmp(fbuf, "--sampler") == 0 ||
                                           strcmp(fbuf, "--solver") == 0) {
                                    if (ow_is_heavy_method_str(val)) escalate_l3 = 1;
                                } else if (strcmp(fbuf, "--params") == 0 ||
                                           strcmp(fbuf, "--spec") == 0) {
                                    yyjson_doc *pdoc = yyjson_read(val, strlen(val), 0);
                                    if (pdoc) {
                                        ow_inspect_params_obj(
                                            yyjson_doc_get_root(pdoc),
                                            &escalate_l3, &out->has_affinity, &out->affinity_hash);
                                        yyjson_doc_free(pdoc);
                                    }
                                } else if (!out->has_affinity && ow_is_affinity_flag(fbuf) && val[0] != '\0') {
                                    out->affinity_hash = ow_fnv1a_64(val);
                                    out->has_affinity = 1;
                                }
                            } else if (strncmp(fbuf, "--no-", 5) != 0 &&
                                       strcmp(fbuf, "--help") != 0 &&
                                       strcmp(fbuf, "--version") != 0 &&
                                       strcmp(fbuf, "--async") != 0 &&
                                       strcmp(fbuf, "--async-fallback") != 0 &&
                                       strcmp(fbuf, "--unsafe-allow-heavy") != 0) {
                                expect_val = 1;
                                prev_flag = tok;
                            }
                        } else if (n_cmd < 3) {
                            cmd_toks[n_cmd++] = tok;
                        }
                    }

                    /* Match longest op ID against pack hash table */
                    for (int k = n_cmd; k >= 1; k--) {
                        char cand[96];
                        cand[0] = '\0';
                        for (int j = 0; j < k; j++) {
                            size_t cl = strlen(cand);
                            snprintf(cand + cl, sizeof(cand) - cl, "%s%s",
                                     (j > 0) ? "." : "", cmd_toks[j]);
                        }
                        const ow_op_entry_t *ent = ow_op_table_lookup(ow, cand);
                        if (ent) {
                            snprintf(out->op_id, sizeof(out->op_id), "%s", ent->id);
                            out->lane = ent->lane;
                            base_mem_mb = ent->base_mem_mb;
                            lane_from_pack = 1;
                            break;
                        }
                    }
                    if (!lane_from_pack && n_cmd > 0) {
                        snprintf(out->op_id, sizeof(out->op_id), "%s", cmd_toks[0]);
                    }
                }

                /* Inspect stdin DAG JSON if present */
                yyjson_val *v_stdin = yyjson_obj_get(root, "stdin");
                if (v_stdin && yyjson_is_str(v_stdin) && yyjson_get_len(v_stdin) > 0U) {
                    yyjson_doc *sdoc = yyjson_read(yyjson_get_str(v_stdin), yyjson_get_len(v_stdin), 0);
                    if (sdoc) {
                        ow_inspect_params_obj(
                            yyjson_doc_get_root(sdoc),
                            &escalate_l3, &out->has_affinity, &out->affinity_hash);
                        yyjson_doc_free(sdoc);
                    }
                }
            } else if (msg_type == FRDIPC_MSG_MCP_CALL) {
                yyjson_val *msg = yyjson_obj_get(root, "message");
                if (!msg || !yyjson_is_obj(msg)) msg = root;

                yyjson_val *v_id = yyjson_obj_get(msg, "id");
                if (v_id && !yyjson_is_null(v_id)) {
                    out->mcp_rpc_id_json = yyjson_val_write(v_id, 0, NULL);
                }

                yyjson_val *params = yyjson_obj_get(msg, "params");
                if (params && yyjson_is_obj(params)) {
                    yyjson_val *v_name = yyjson_obj_get(params, "name");
                    const char *tname = (v_name && yyjson_is_str(v_name)) ? yyjson_get_str(v_name) : NULL;
                    yyjson_val *args = yyjson_obj_get(params, "arguments");

                    if (args && yyjson_is_obj(args)) {
                        yyjson_val *v_op = yyjson_obj_get(args, "op");
                        if (v_op && yyjson_is_str(v_op)) {
                            snprintf(out->op_id, sizeof(out->op_id), "%s", yyjson_get_str(v_op));
                        }
                        yyjson_val *v_abw = yyjson_obj_get(args, "budget_wall_ms");
                        if (v_abw && yyjson_is_int(v_abw) && yyjson_get_sint(v_abw) >= 0) {
                            out->has_budget_wall_ms = 1;
                            out->budget_wall_ms = (uint64_t)yyjson_get_sint(v_abw);
                        }
                        yyjson_val *v_abr = yyjson_obj_get(args, "budget_ram_mb");
                        if (v_abr && yyjson_is_int(v_abr) && yyjson_get_sint(v_abr) >= 0) {
                            out->has_budget_ram_mb = 1;
                            out->budget_ram_mb = (uint64_t)yyjson_get_sint(v_abr);
                        }
                        ow_inspect_params_obj(args, &escalate_l3, &out->has_affinity, &out->affinity_hash);
                        yyjson_val *inner_p = yyjson_obj_get(args, "params");
                        if (inner_p && yyjson_is_obj(inner_p)) {
                            ow_inspect_params_obj(inner_p, &escalate_l3, &out->has_affinity, &out->affinity_hash);
                        }
                    }

                    if (out->op_id[0] == '\0' && tname) {
                        if (strcmp(tname, "frdc_run_dag") == 0) {
                            snprintf(out->op_id, sizeof(out->op_id), "run");
                        } else if (strcmp(tname, "frdc_handle") == 0) {
                            snprintf(out->op_id, sizeof(out->op_id), "handle.inspect");
                        } else if (strcmp(tname, "frdc_job") == 0) {
                            snprintf(out->op_id, sizeof(out->op_id), "job.status");
                            out->lane = OW_LANE_L1;
                        } else if (strcmp(tname, "frdc_sweep") == 0) {
                            snprintf(out->op_id, sizeof(out->op_id), "sweep");
                            out->lane = OW_LANE_L3;
                        } else if (strncmp(tname, "frdc_", 5) == 0) {
                            char cand[96];
                            size_t w = 0U;
                            for (size_t i = 5U; tname[i] != '\0' && w + 1U < sizeof(cand); i++) {
                                cand[w++] = (tname[i] == '_') ? '.' : tname[i];
                            }
                            cand[w] = '\0';
                            snprintf(out->op_id, sizeof(out->op_id), "%s", cand);
                        }
                    }

                    if (out->op_id[0] != '\0') {
                        const ow_op_entry_t *ent = ow_op_table_lookup(ow, out->op_id);
                        if (ent) {
                            out->lane = ent->lane;
                            base_mem_mb = ent->base_mem_mb;
                            lane_from_pack = 1;
                        }
                    }
                }
            }
        }
        if (doc) yyjson_doc_free(doc);
    }

    if (escalate_l3) {
        out->lane = OW_LANE_L3;
        if (base_mem_mb < 256U) base_mem_mb = 256U;
    }

    /* Wire-flag explicit lane override (bits 4..5: 1=L1, 2=L2, 3=L3) */
    uint16_t flag_lane = (uint16_t)((flags & FRDIPC_FLAG_LANE_MASK) >> 4);
    if (flag_lane == 1U) out->lane = OW_LANE_L1;
    else if (flag_lane == 2U) out->lane = OW_LANE_L2;
    else if (flag_lane == 3U) out->lane = OW_LANE_L3;

    int q = OW_LANE_QUANTA[(int)out->lane];
    int cost = (int)(base_mem_mb / 16U);
    if (cost < 1) cost = 1;
    if (cost > q) cost = q;
    out->drr_cost = cost;
}

/* -------------------------------------------------------------------------
 * Job allocation, agent DRR queues, and completed-job ring
 * ------------------------------------------------------------------------- */

static void ow_job_free(ow_job_t *job) {
    if (!job) return;
    free(job->payload);
    free(job->mcp_rpc_id_json);
    free(job);
}

static void ow_record_completed(
    ow_broker_t *ow,
    const ow_job_t *job,
    int ok,
    int exit_code,
    const char *err_code,
    uint64_t now)
{
    ow_completed_rec_t *r = &ow->completed_ring[ow->completed_ring_pos];
    ow->completed_ring_pos = (ow->completed_ring_pos + 1U) % OW_COMPLETED_RING_CAP;
    r->client_stream_id = job->client_stream_id;
    r->client_req_id = job->client_req_id;
    r->exit_code = exit_code;
    r->ok = ok;
    r->finished_ms = now;
    snprintf(r->op_id, sizeof(r->op_id), "%s", job->op_id);
    snprintf(r->err_code, sizeof(r->err_code), "%s", err_code ? err_code : "");
}

static int ow_agent_get_or_create(ow_broker_t *ow, const char *agent_id) {
    const char *id = (agent_id && agent_id[0] != '\0') ? agent_id : "default";
    int free_slot = -1;
    for (int i = 0; i < OW_MAX_AGENTS; i++) {
        if (ow->agents[i].used) {
            if (strcmp(ow->agents[i].id, id) == 0) return i;
        } else if (free_slot < 0) {
            free_slot = i;
        }
    }
    if (free_slot >= 0) {
        memset(&ow->agents[free_slot], 0, sizeof(ow->agents[free_slot]));
        ow->agents[free_slot].used = 1;
        snprintf(ow->agents[free_slot].id, sizeof(ow->agents[free_slot].id), "%s", id);
        return free_slot;
    }
    /* Reuse an idle agent slot if table is saturated, else fallback to slot 0 */
    for (int i = 1; i < OW_MAX_AGENTS; i++) {
        if (ow->agents[i].active_count == 0 && ow->agents[i].queued_total == 0) {
            memset(&ow->agents[i], 0, sizeof(ow->agents[i]));
            ow->agents[i].used = 1;
            snprintf(ow->agents[i].id, sizeof(ow->agents[i].id), "%s", id);
            return i;
        }
    }
    return 0;
}

static int ow_count_contending_agents(const ow_broker_t *ow) {
    int count = 0;
    for (int i = 0; i < OW_MAX_AGENTS; i++) {
        if (ow->agents[i].used &&
            (ow->agents[i].active_count > 0 || ow->agents[i].queued_total > 0)) {
            count++;
        }
    }
    return count;
}

static void ow_agent_enqueue_tail(ow_broker_t *ow, ow_job_t *job) {
    ow_agent_t *ag = &ow->agents[job->agent_idx];
    int l = (int)job->lane;
    job->state = OW_JOB_QUEUED;
    job->q_prev = ag->q_tail[l];
    job->q_next = NULL;
    if (ag->q_tail[l]) ag->q_tail[l]->q_next = job;
    else ag->q_head[l] = job;
    ag->q_tail[l] = job;

    ag->queued_by_lane[l]++;
    ag->queued_total++;
    ow->queued_by_lane[l]++;
    ow->total_queued++;
    ow->buffered_bytes += (size_t)job->payload_len;
}

static void ow_agent_enqueue_head(ow_broker_t *ow, ow_job_t *job) {
    ow_agent_t *ag = &ow->agents[job->agent_idx];
    int l = (int)job->lane;
    job->state = OW_JOB_QUEUED;
    job->q_prev = NULL;
    job->q_next = ag->q_head[l];
    if (ag->q_head[l]) ag->q_head[l]->q_prev = job;
    else ag->q_tail[l] = job;
    ag->q_head[l] = job;

    ag->queued_by_lane[l]++;
    ag->queued_total++;
    ow->queued_by_lane[l]++;
    ow->total_queued++;
    ow->buffered_bytes += (size_t)job->payload_len;
}

static void ow_agent_unlink_queued(ow_broker_t *ow, ow_job_t *job) {
    ow_agent_t *ag = &ow->agents[job->agent_idx];
    int l = (int)job->lane;
    if (job->q_prev) job->q_prev->q_next = job->q_next;
    else ag->q_head[l] = job->q_next;
    if (job->q_next) job->q_next->q_prev = job->q_prev;
    else ag->q_tail[l] = job->q_prev;
    job->q_prev = NULL;
    job->q_next = NULL;

    if (ag->queued_by_lane[l] > 0) ag->queued_by_lane[l]--;
    if (ag->queued_total > 0) ag->queued_total--;
    if (ow->queued_by_lane[l] > 0) ow->queued_by_lane[l]--;
    if (ow->total_queued > 0) ow->total_queued--;
    if (ow->buffered_bytes >= (size_t)job->payload_len) {
        ow->buffered_bytes -= (size_t)job->payload_len;
    } else {
        ow->buffered_bytes = 0U;
    }
}

static void ow_inflight_link(ow_broker_t *ow, ow_job_t *job) {
    job->state = OW_JOB_INFLIGHT;
    job->all_prev = ow->inflight_tail;
    job->all_next = NULL;
    if (ow->inflight_tail) ow->inflight_tail->all_next = job;
    else ow->inflight_head = job;
    ow->inflight_tail = job;
}

static void ow_inflight_unlink(ow_broker_t *ow, ow_job_t *job) {
    if (job->all_prev) job->all_prev->all_next = job->all_next;
    else ow->inflight_head = job->all_next;
    if (job->all_next) job->all_next->all_prev = job->all_prev;
    else ow->inflight_tail = job->all_prev;
    job->all_prev = NULL;
    job->all_next = NULL;
}

static ow_job_t *ow_inflight_find_by_dispatch(ow_broker_t *ow, uint64_t dispatch_id) {
    for (ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
        if (j->dispatch_id == dispatch_id) return j;
    }
    return NULL;
}

/* -------------------------------------------------------------------------
 * Adaptive limiter (S_eff = max(1, floor(S_aimd * phi_mem))) & lane budget
 * ------------------------------------------------------------------------- */

static void ow_recompute_s_eff(ow_broker_t *ow) {
    int eff = (int)((double)ow->s_aimd * ow->phi_mem);
    if (eff < 1) eff = 1;
    if (eff > ow->plan.s_max) eff = ow->plan.s_max;
    ow->s_eff = eff;
}

static void ow_aimd_backoff(ow_broker_t *ow, uint64_t now, int force) {
    if (!force && ow->last_backoff_ms > 0ULL &&
        now >= ow->last_backoff_ms &&
        (now - ow->last_backoff_ms) < OW_AIMD_COOLDOWN_MS) {
        return;
    }
    int next = (int)((double)ow->s_aimd * 0.70);
    if (next < 1) next = 1;
    ow->s_aimd = next;
    ow->last_backoff_ms = now;
    ow->clean_window_start_ms = now;
    ow->window_had_high_rtt = 1;
    ow_recompute_s_eff(ow);
}

static int ow_count_ready_workers(const ow_broker_t *ow) {
    int n = 0;
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        if (ow->workers[i].state == OW_WORKER_READY) n++;
    }
    return n;
}

static void ow_compute_lane_reservations(
    int s_eff,
    int w_ready,
    int *r_l1_out,
    int *r_l2_out,
    int *c_l3_max_out)
{
    if (s_eff <= 1) {
        *r_l1_out = 0;
        *r_l2_out = 0;
        *c_l3_max_out = 1;
        return;
    }
    int q1 = (s_eff + 3) / 4;
    int wr = (w_ready > 0) ? w_ready : 1;
    int r_l1 = (wr < q1) ? wr : q1;
    if (r_l1 < 1) r_l1 = 1;

    int r_l2 = 0;
    if (s_eff >= 3) {
        int q2 = (s_eff - r_l1) / 4;
        r_l2 = (q2 > 1) ? q2 : 1;
    }

    int rem = s_eff - r_l1 - r_l2;
    int pct = (s_eff * 60) / 100;
    int c_l3 = (rem < pct) ? rem : pct;
    if (c_l3 < 1) c_l3 = 1;

    *r_l1_out = r_l1;
    *r_l2_out = r_l2;
    *c_l3_max_out = c_l3;
}

static int ow_lane_can_admit(const ow_broker_t *ow, ow_lane_t lane, int w_ready) {
    if (ow->total_active >= ow->s_eff) return 0;

    int r_l1 = 0, r_l2 = 0, c_l3_max = 1;
    ow_compute_lane_reservations(ow->s_eff, w_ready, &r_l1, &r_l2, &c_l3_max);

    int free_slots = ow->s_eff - ow->total_active;
    int need_l1 = (ow->active_by_lane[OW_LANE_L1] < r_l1)
        ? (r_l1 - ow->active_by_lane[OW_LANE_L1])
        : 0;
    int need_l2 = (ow->active_by_lane[OW_LANE_L2] < r_l2)
        ? (r_l2 - ow->active_by_lane[OW_LANE_L2])
        : 0;

    if (lane == OW_LANE_L1) {
        return 1;
    }
    if (lane == OW_LANE_L2) {
        return (free_slots > need_l1) ? 1 : 0;
    }
    return (ow->active_by_lane[OW_LANE_L3] < c_l3_max &&
            free_slots > (need_l1 + need_l2)) ? 1 : 0;
}

/* -------------------------------------------------------------------------
 * LRU Affinity Directory (512 entries) + Bounded-Load JumpHash + P2C router
 * ------------------------------------------------------------------------- */

static int ow_affinity_lookup(ow_broker_t *ow, uint64_t key_hash, uint64_t now) {
    for (int i = 0; i < OW_AFFINITY_CAP; i++) {
        if (ow->affinity[i].valid && ow->affinity[i].key_hash == key_hash) {
            ow->affinity[i].last_used_ms = now;
            return ow->affinity[i].worker_idx;
        }
    }
    return -1;
}

static void ow_affinity_put(ow_broker_t *ow, uint64_t key_hash, int worker_idx, uint64_t now) {
    int free_slot = -1;
    int lru_slot = 0;
    uint64_t oldest_ms = UINT64_MAX;

    for (int i = 0; i < OW_AFFINITY_CAP; i++) {
        if (ow->affinity[i].valid) {
            if (ow->affinity[i].key_hash == key_hash) {
                ow->affinity[i].worker_idx = worker_idx;
                ow->affinity[i].last_used_ms = now;
                return;
            }
            if (ow->affinity[i].last_used_ms < oldest_ms) {
                oldest_ms = ow->affinity[i].last_used_ms;
                lru_slot = i;
            }
        } else if (free_slot < 0) {
            free_slot = i;
        }
    }

    int dst = (free_slot >= 0) ? free_slot : lru_slot;
    ow->affinity[dst].key_hash = key_hash;
    ow->affinity[dst].worker_idx = worker_idx;
    ow->affinity[dst].last_used_ms = now;
    ow->affinity[dst].valid = 1;
}

static void ow_affinity_evict_worker(ow_broker_t *ow, int worker_idx) {
    for (int i = 0; i < OW_AFFINITY_CAP; i++) {
        if (ow->affinity[i].valid && ow->affinity[i].worker_idx == worker_idx) {
            ow->affinity[i].valid = 0;
        }
    }
}

static void ow_record_artifacts_array(
    ow_broker_t *ow,
    yyjson_val *arts,
    int worker_idx,
    uint64_t now)
{
    if (!arts || !yyjson_is_arr(arts)) return;
    size_t idx = 0U, max = 0U;
    yyjson_val *item = NULL;
    yyjson_arr_foreach(arts, idx, max, item) {
        if (yyjson_is_str(item) && yyjson_get_len(item) > 0U) {
            uint64_t h = ow_fnv1a_64_n(yyjson_get_str(item), yyjson_get_len(item));
            ow_affinity_put(ow, h, worker_idx, now);
        } else if (yyjson_is_obj(item)) {
            yyjson_val *vp = yyjson_obj_get(item, "path");
            if (vp && yyjson_is_str(vp) && yyjson_get_len(vp) > 0U) {
                uint64_t h = ow_fnv1a_64_n(yyjson_get_str(vp), yyjson_get_len(vp));
                ow_affinity_put(ow, h, worker_idx, now);
            }
        }
    }
}

static void ow_update_affinity_from_reply(
    ow_broker_t *ow,
    const ow_job_t *job,
    const uint8_t *payload,
    uint32_t payload_len,
    int worker_idx,
    uint64_t now)
{
    if (job->has_affinity) {
        ow_affinity_put(ow, job->affinity_hash, worker_idx, now);
    }
    if (!payload || payload_len == 0U || payload_len > (2U * 1024U * 1024U)) return;

    yyjson_doc *doc = yyjson_read((const char *)payload, (size_t)payload_len, 0);
    if (!doc) return;
    yyjson_val *root = yyjson_doc_get_root(doc);
    if (root && yyjson_is_obj(root)) {
        ow_record_artifacts_array(ow, yyjson_obj_get(root, "artifacts"), worker_idx, now);
        yyjson_val *v_out = yyjson_obj_get(root, "output");
        if (v_out && yyjson_is_str(v_out) && yyjson_get_len(v_out) > 2U &&
            yyjson_get_len(v_out) <= (1024U * 1024U)) {
            yyjson_doc *odoc = yyjson_read(yyjson_get_str(v_out), yyjson_get_len(v_out), 0);
            if (odoc) {
                yyjson_val *oroot = yyjson_doc_get_root(odoc);
                if (oroot && yyjson_is_obj(oroot)) {
                    ow_record_artifacts_array(ow, yyjson_obj_get(oroot, "artifacts"), worker_idx, now);
                }
                yyjson_doc_free(odoc);
            }
        }
    }
    yyjson_doc_free(doc);
}

static int ow_jump_hash(uint64_t key, int num_buckets) {
    if (num_buckets <= 1) return 0;
    int64_t b = -1;
    int64_t j = 0;
    while (j < (int64_t)num_buckets) {
        b = j;
        key = key * 2862933555777941757ULL + 1ULL;
        j = (int64_t)((double)(b + 1) * ((double)(1LL << 31) / (double)((key >> 33) + 1ULL)));
    }
    if (b < 0) b = 0;
    if (b >= (int64_t)num_buckets) b = (int64_t)(num_buckets - 1);
    return (int)b;
}

static double ow_worker_rss_ratio(const ow_broker_t *ow, const ow_worker_t *w) {
    uint64_t budget = (ow->plan.worker_budget_mb > 0ULL) ? ow->plan.worker_budget_mb : 1024ULL;
    return (double)w->rss_mb / (double)budget;
}

static double ow_worker_score(const ow_broker_t *ow, const ow_worker_t *w, ow_lane_t lane) {
    double score = (double)w->active_count * 10.0 + ow_worker_rss_ratio(ow, w) * 5.0;
    if (lane == OW_LANE_L1 && w->active_by_lane[OW_LANE_L3] > 0) {
        score += 50.0;
    }
    return score;
}

static int ow_pick_worker(ow_broker_t *ow, const ow_job_t *job, uint64_t now) {
    int ready[FRDC_OW_MAX_WORKERS];
    int n_ready = 0;
    int has_non_l3 = 0;

    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        if (ow->workers[i].state == OW_WORKER_READY && ow->workers[i].ipc_connected) {
            ready[n_ready++] = i;
            if (ow->workers[i].active_by_lane[OW_LANE_L3] == 0) has_non_l3 = 1;
        }
    }
    if (n_ready == 0) return -1;
    if (n_ready == 1) return ready[0];

    double avg_load = (double)(ow->total_active + 1) / (double)n_ready;
    int load_cap = (int)(avg_load * 1.25 + 0.999);
    if (load_cap < 1) load_cap = 1;

    /* 1. LRU Affinity Directory hit */
    if (job->has_affinity) {
        int wa = ow_affinity_lookup(ow, job->affinity_hash, now);
        if (wa >= 0 && wa < FRDC_OW_MAX_WORKERS &&
            ow->workers[wa].state == OW_WORKER_READY &&
            ow->workers[wa].ipc_connected) {
            const ow_worker_t *w = &ow->workers[wa];
            int l1_blocked = (job->lane == OW_LANE_L1 &&
                              w->active_by_lane[OW_LANE_L3] > 0 && has_non_l3);
            if (!l1_blocked && w->active_count < load_cap &&
                ow_worker_rss_ratio(ow, w) < 0.85) {
                return wa;
            }
        }

        /* 2. Bounded-load JumpHash with 1 secondary replica spillover */
        int b1 = ow_jump_hash(job->affinity_hash, n_ready);
        int w1 = ready[b1];
        const ow_worker_t *pw1 = &ow->workers[w1];
        int l1_b1 = (job->lane == OW_LANE_L1 &&
                     pw1->active_by_lane[OW_LANE_L3] > 0 && has_non_l3);
        if (!l1_b1 && pw1->active_count < load_cap && ow_worker_rss_ratio(ow, pw1) < 0.85) {
            return w1;
        }

        int b2 = ow_jump_hash(job->affinity_hash ^ 0x9E3779B97F4A7C15ULL, n_ready);
        if (b2 == b1) b2 = (b1 + 1) % n_ready;
        int w2 = ready[b2];
        const ow_worker_t *pw2 = &ow->workers[w2];
        int l1_b2 = (job->lane == OW_LANE_L1 &&
                     pw2->active_by_lane[OW_LANE_L3] > 0 && has_non_l3);
        if (!l1_b2 && pw2->active_count < load_cap && ow_worker_rss_ratio(ow, pw2) < 0.85) {
            return w2;
        }
    }

    /* 3. Power-of-Two-Choices (P2C) fallback */
    int c1 = 0;
    int c2 = 1;
    if (n_ready > 2) {
        c1 = (int)(ow_xorshift64(&ow->prng_state) % (uint64_t)n_ready);
        c2 = (int)(ow_xorshift64(&ow->prng_state) % (uint64_t)(n_ready - 1));
        if (c2 >= c1) c2++;
    }
    int idx1 = ready[c1];
    int idx2 = ready[c2];
    double s1 = ow_worker_score(ow, &ow->workers[idx1], job->lane);
    double s2 = ow_worker_score(ow, &ow->workers[idx2], job->lane);
    return (s1 <= s2) ? idx1 : idx2;
}

/* -------------------------------------------------------------------------
 * Client I/O flush & JSON response/error serializers
 * ------------------------------------------------------------------------- */

static void ow_client_flush_tx(ow_broker_t *ow, ow_client_t *c) {
    if (!c || !c->active || c->broken) return;
    while (c->tx.len > 0U) {
        size_t written = 0U;
        int rc = frdc_sys_conn_write(
            ow->loop, c->handle, c->tag,
            c->tx.data + c->tx.head, c->tx.len, &written);
        if (rc < 0) {
            c->broken = 1;
            return;
        }
        if (written > 0U) {
            ow_buf_consume(&c->tx, written);
        }
        if (written == 0U) break;
    }

    int need_w = (c->tx.len > 0U) ? 1 : 0;
    if (need_w != c->want_write) {
        (void)frdc_sys_loop_set_write(ow->loop, c->handle, need_w);
        c->want_write = need_w;
    }
}

static void ow_worker_flush_tx(ow_broker_t *ow, ow_worker_t *w) {
    if (!w || !w->ipc_connected || w->ipc_broken) return;
    while (w->tx.len > 0U) {
        size_t written = 0U;
        int rc = frdc_sys_conn_write(
            ow->loop, w->sys.ipc_handle, w->tag,
            w->tx.data + w->tx.head, w->tx.len, &written);
        if (rc < 0) {
            w->ipc_broken = 1;
            return;
        }
        if (written > 0U) {
            ow_buf_consume(&w->tx, written);
        }
        if (written == 0U) break;
    }

    int need_w = (w->tx.len > 0U) ? 1 : 0;
    if (need_w != w->want_write) {
        (void)frdc_sys_loop_set_write(ow->loop, w->sys.ipc_handle, need_w);
        w->want_write = need_w;
    }
}

static ow_client_t *ow_client_for_job(ow_broker_t *ow, const ow_job_t *job) {
    if (!job || job->client_idx < 0 || job->client_idx >= OW_MAX_CLIENTS) return NULL;
    ow_client_t *c = &ow->clients[job->client_idx];
    if (!c->active || c->broken || c->gen != job->client_gen) return NULL;
    return c;
}

static void ow_client_send_json(
    ow_broker_t *ow,
    ow_client_t *c,
    uint8_t wire_version,
    uint8_t msg_type,
    uint16_t flags,
    uint64_t stream_id,
    yyjson_mut_doc *doc)
{
    if (!c || !c->active || c->broken || !doc) return;
    size_t len = 0U;
    char *s = yyjson_mut_write(doc, 0, &len);
    if (!s) return;
    if (len <= (size_t)FRDIPC_MAX_PAYLOAD) {
        if (ow_enqueue_frame(&c->tx, wire_version, msg_type, flags,
                             stream_id, 0U, (const uint8_t *)s, (uint32_t)len) == 0) {
            ow_client_flush_tx(ow, c);
        }
    }
    free(s);
}

static void ow_send_rejected(
    ow_broker_t *ow,
    ow_client_t *c,
    uint8_t wire_version,
    uint64_t stream_id,
    const char *op_id,
    const char *code,
    const char *message,
    const char *fix_hint,
    int retry_after_ms,
    int retryable)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    (void)retryable;
    const char *eff_code = (code && code[0] != '\0') ? code : "env/queue-full";
    int eff_retryable = 0;
    int eff_fixable = 0;
    frdc_error_policy(eff_code, &eff_retryable, &eff_fixable);

    yyjson_mut_obj_add_str(doc, root, "code", eff_code);
    yyjson_mut_obj_add_int(doc, root, "exit_code", 6);
    yyjson_mut_obj_add_bool(doc, root, "retryable", eff_retryable != 0);
    yyjson_mut_obj_add_bool(doc, root, "fixable_by_args", eff_fixable != 0);
    yyjson_mut_obj_add_int(doc, root, "retry_after_ms", retry_after_ms);
    yyjson_mut_obj_add_str(doc, root, "message", message ? message : "Request rejected.");
    yyjson_mut_obj_add_str(doc, root, "op", op_id ? op_id : "");
    if (fix_hint && fix_hint[0] != '\0') {
        yyjson_mut_obj_add_str(doc, root, "fix_hint", fix_hint);
    }

    ow_client_send_json(ow, c, wire_version, FRDIPC_MSG_REJECTED, 0U, stream_id, doc);
    yyjson_mut_doc_free(doc);
}

static void ow_broker_job_send_cb(
    void *broker_ctx,
    int client_idx,
    uint32_t client_gen,
    uint8_t wire_version,
    uint8_t msg_type,
    uint64_t stream_id,
    yyjson_mut_doc *doc)
{
    ow_broker_t *ow = (ow_broker_t *)broker_ctx;
    if (!ow || client_idx < 0 || client_idx >= OW_MAX_CLIENTS) return;
    ow_client_t *c = &ow->clients[client_idx];
    if (!c->active || c->broken || c->gen != client_gen) return;
    ow_client_send_json(ow, c, wire_version, msg_type, 0U, stream_id, doc);
}

static int ow_check_agent_budget(
    const ow_broker_t *ow,
    int agent_idx,
    const ow_class_info_t *cls,
    uint64_t now,
    const char **msg_out)
{
    if (!ow || !cls) return 1;
    if (cls->has_budget_wall_ms) {
        uint64_t used_wall = ow->agents[agent_idx].cumulative_wall_ms;
        for (const ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
            if (j->agent_idx == agent_idx && j->started_ms > 0ULL && now >= j->started_ms) {
                used_wall += (now - j->started_ms);
            }
        }
        if (cls->budget_wall_ms == 0ULL || used_wall >= cls->budget_wall_ms) {
            if (msg_out) *msg_out = "Agent cumulative wall-time budget exceeded.";
            return 0;
        }
    }
    if (cls->has_budget_ram_mb) {
        uint64_t total_rss = 0ULL;
        for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
            const ow_worker_t *w = &ow->workers[i];
            if (w->state == OW_WORKER_STARTING || w->state == OW_WORKER_READY ||
                w->state == OW_WORKER_DRAINING) {
                total_rss += w->rss_mb;
            }
        }
        if (cls->budget_ram_mb == 0ULL || total_rss > cls->budget_ram_mb) {
            if (msg_out) *msg_out = "Agent memory budget exceeded.";
            return 0;
        }
    }
    return 1;
}

static void ow_complete_async_job_from_reply(
    ow_broker_t *ow,
    const ow_job_t *job,
    uint8_t reply_msg_type,
    const uint8_t *payload,
    uint32_t payload_len)
{
    if (!ow || !job || job->async_job_id[0] == '\0') return;

    int exit_code = 0;
    ow_ajob_state_t term_st = OW_AJOB_SUCCEEDED;
    char err_code[64];
    char err_msg[256];
    err_code[0] = '\0';
    err_msg[0] = '\0';

    const char *res_txt = (payload && payload_len > 0U) ? (const char *)payload : NULL;
    size_t res_len = (size_t)payload_len;
    yyjson_doc *pdoc = NULL;
    yyjson_doc *odoc = NULL;

    if (payload && payload_len > 0U) {
        pdoc = yyjson_read((const char *)payload, (size_t)payload_len, 0);
        yyjson_val *root = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
        if (root && yyjson_is_obj(root)) {
            if (reply_msg_type == FRDIPC_MSG_EXEC_DONE) {
                yyjson_val *vec = yyjson_obj_get(root, "exit_code");
                if (vec && yyjson_is_int(vec)) exit_code = yyjson_get_int(vec);
                yyjson_val *vout = yyjson_obj_get(root, "output");
                if (vout && yyjson_is_str(vout) && yyjson_get_len(vout) > 0U) {
                    res_txt = yyjson_get_str(vout);
                    res_len = yyjson_get_len(vout);
                }
                yyjson_val *verr = yyjson_obj_get(root, "stderr");
                if (verr && yyjson_is_str(verr) && yyjson_get_len(verr) > 0U) {
                    snprintf(err_msg, sizeof(err_msg), "%s", yyjson_get_str(verr));
                }
                if (exit_code != 0) {
                    term_st = OW_AJOB_FAILED;
                    if (res_txt && res_len > 2U) {
                        odoc = yyjson_read(res_txt, res_len, 0);
                        yyjson_val *oroot = odoc ? yyjson_doc_get_root(odoc) : NULL;
                        yyjson_val *eobj = (oroot && yyjson_is_obj(oroot))
                            ? yyjson_obj_get(oroot, "error") : NULL;
                        if (eobj && yyjson_is_obj(eobj)) {
                            yyjson_val *ec = yyjson_obj_get(eobj, "code");
                            yyjson_val *em = yyjson_obj_get(eobj, "message");
                            if (ec && yyjson_is_str(ec)) {
                                snprintf(err_code, sizeof(err_code), "%s", yyjson_get_str(ec));
                            }
                            if (em && yyjson_is_str(em)) {
                                snprintf(err_msg, sizeof(err_msg), "%s", yyjson_get_str(em));
                            }
                        }
                    }
                    if (err_code[0] == '\0') {
                        snprintf(err_code, sizeof(err_code), "env/job-failed");
                    }
                }
            } else if (reply_msg_type == FRDIPC_MSG_MCP_RESULT) {
                yyjson_val *eobj = yyjson_obj_get(root, "error");
                yyjson_val *robj = yyjson_obj_get(root, "result");
                yyjson_val *is_e = (robj && yyjson_is_obj(robj))
                    ? yyjson_obj_get(robj, "isError") : NULL;
                if ((eobj && yyjson_is_obj(eobj)) ||
                    (is_e && yyjson_is_bool(is_e) && yyjson_get_bool(is_e))) {
                    term_st = OW_AJOB_FAILED;
                    exit_code = 1;
                    snprintf(err_code, sizeof(err_code), "env/job-failed");
                }
            }
        }
    }

    ow_jobs_mark_terminal(
        &ow->jobs, job->async_job_id, term_st, exit_code,
        err_code, err_msg, res_txt, res_len);

    if (odoc) yyjson_doc_free(odoc);
    if (pdoc) yyjson_doc_free(pdoc);
}

static void ow_promote_one_job(ow_broker_t *ow, ow_job_t *j, int is_running) {
    if (!ow || !j || j->detached || j->cancelled) return;
    ow_async_job_t *aj = ow_jobs_create(
        &ow->jobs,
        ow->agents[j->agent_idx].id,
        (int)j->lane + 1,
        j->op_id,
        ow->total_queued,
        is_running,
        j->dispatch_id);
    if (!aj) return;

    snprintf(j->async_job_id, sizeof(j->async_job_id), "%s", aj->job_id);
    j->detached = 1;
    ow_client_t *c = ow_client_for_job(ow, j);
    if (c) {
        yyjson_mut_doc *adoc = ow_jobs_build_accepted_doc(aj);
        if (adoc) {
            yyjson_mut_val *aroot = yyjson_mut_doc_get_root(adoc);
            if (aroot && yyjson_mut_is_obj(aroot)) {
                const char *cli_v = (ow->pack && ow->pack->cli_version) ? ow->pack->cli_version : FRDC_CLI_VERSION;
                const char *mems_v = (ow->pack && ow->pack->mems_version) ? ow->pack->mems_version : FRDC_MEMS_VERSION;
                const char *jl_v = (ow->pack && ow->pack->julia_version) ? ow->pack->julia_version : FRDC_JULIA_VERSION;
                yyjson_mut_obj_add_str(adoc, aroot, "cli_version", cli_v);
                yyjson_mut_obj_add_str(adoc, aroot, "mems_version", mems_v);
                yyjson_mut_obj_add_str(adoc, aroot, "julia_version", jl_v);
            }
            ow_client_send_json(ow, c, j->client_wire_version,
                                FRDIPC_MSG_JOB_ACCEPTED, 0U, j->client_stream_id, adoc);
            yyjson_mut_doc_free(adoc);
        }
    }
    j->client_idx = -1;
}

static void ow_promote_deadline_jobs(ow_broker_t *ow, uint64_t now) {
    if (!ow || ow->shutting_down) return;
    for (int a = 0; a < OW_MAX_AGENTS; a++) {
        if (!ow->agents[a].used) continue;
        for (int l = 0; l < 3; l++) {
            for (ow_job_t *j = ow->agents[a].q_head[l]; j != NULL; j = j->q_next) {
                if (!j->detached && !j->cancelled &&
                    (j->flags & FRDIPC_FLAG_ASYNC_ALLOWED) != 0U &&
                    j->deadline_ms > 0U &&
                    now >= j->enqueued_ms &&
                    (now - j->enqueued_ms) >= (uint64_t)j->deadline_ms) {
                    ow_promote_one_job(ow, j, 0);
                }
            }
        }
    }
    for (ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
        if (!j->detached && !j->cancelled &&
            (j->flags & FRDIPC_FLAG_ASYNC_ALLOWED) != 0U &&
            j->deadline_ms > 0U &&
            now >= j->enqueued_ms &&
            (now - j->enqueued_ms) >= (uint64_t)j->deadline_ms) {
            ow_promote_one_job(ow, j, 1);
        }
    }
}

static uint64_t ow_next_promotion_deadline_ms(const ow_broker_t *ow) {
    if (!ow) return 0ULL;
    uint64_t earliest = 0ULL;
    for (int a = 0; a < OW_MAX_AGENTS; a++) {
        if (!ow->agents[a].used) continue;
        for (int l = 0; l < 3; l++) {
            for (const ow_job_t *j = ow->agents[a].q_head[l]; j != NULL; j = j->q_next) {
                if (!j->detached && !j->cancelled &&
                    (j->flags & FRDIPC_FLAG_ASYNC_ALLOWED) != 0U && j->deadline_ms > 0U) {
                    uint64_t dl = j->enqueued_ms + (uint64_t)j->deadline_ms;
                    if (earliest == 0ULL || dl < earliest) earliest = dl;
                }
            }
        }
    }
    for (const ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
        if (!j->detached && !j->cancelled &&
            (j->flags & FRDIPC_FLAG_ASYNC_ALLOWED) != 0U && j->deadline_ms > 0U) {
            uint64_t dl = j->enqueued_ms + (uint64_t)j->deadline_ms;
            if (earliest == 0ULL || dl < earliest) earliest = dl;
        }
    }
    return earliest;
}

static char *ow_build_envelope_v2_error_str(
    const ow_broker_t *ow,
    const char *op_id,
    const char *code,
    int exit_code,
    int retryable,
    const char *message,
    const char *fix_hint,
    double elapsed_ms)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return NULL;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    const char *cli_v = (ow->pack && ow->pack->cli_version) ? ow->pack->cli_version : FRDC_CLI_VERSION;
    const char *mems_v = (ow->pack && ow->pack->mems_version) ? ow->pack->mems_version : FRDC_MEMS_VERSION;
    const char *jl_v = (ow->pack && ow->pack->julia_version) ? ow->pack->julia_version : FRDC_JULIA_VERSION;

    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "error");
    yyjson_mut_obj_add_str(doc, root, "op", op_id ? op_id : "");

    yyjson_mut_val *meta = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, meta, "cli_version", cli_v);
    yyjson_mut_obj_add_str(doc, meta, "detail", "full");
    yyjson_mut_obj_add_real(doc, meta, "elapsed_ms", elapsed_ms >= 0.0 ? elapsed_ms : 0.0);
    yyjson_mut_obj_add_str(doc, meta, "julia_version", jl_v);
    yyjson_mut_obj_add_str(doc, meta, "mems_version", mems_v);
    yyjson_mut_obj_add_str(doc, meta, "request_id", "overwatch");
    yyjson_mut_obj_add_int(doc, meta, "seed", 42);
    yyjson_mut_obj_add_str(doc, meta, "table_layout", "columnar");
    yyjson_mut_obj_add_str(doc, meta, "wire_precision", "exact");
    yyjson_mut_obj_add_val(doc, root, "meta", meta);

    yyjson_mut_obj_add_val(doc, root, "tables", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));

    (void)retryable;
    const char *eff_code = (code && code[0] != '\0') ? code : "env/worker-crashed";
    int eff_retryable = 0;
    int eff_fixable = 0;
    frdc_error_policy(eff_code, &eff_retryable, &eff_fixable);

    yyjson_mut_val *err = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, err, "code", eff_code);
    yyjson_mut_obj_add_int(doc, err, "exit_code", exit_code);
    yyjson_mut_obj_add_bool(doc, err, "retryable", eff_retryable != 0);
    yyjson_mut_obj_add_bool(doc, err, "fixable_by_args", eff_fixable != 0);
    yyjson_mut_obj_add_str(doc, err, "message", message ? message : "Worker terminated.");
    if (fix_hint && fix_hint[0] != '\0') {
        yyjson_mut_obj_add_str(doc, err, "fix_hint", fix_hint);
    }
    yyjson_mut_obj_add_val(doc, root, "error", err);

    char *out = yyjson_mut_write(doc, 0, NULL);
    yyjson_mut_doc_free(doc);
    return out;
}

static void ow_send_job_terminal_error(
    ow_broker_t *ow,
    const ow_job_t *job,
    const char *code,
    int exit_code,
    int retryable,
    const char *message,
    const char *fix_hint,
    uint64_t now)
{
    ow_client_t *c = ow_client_for_job(ow, job);
    if (!c || job->cancelled) return;

    double elapsed = (now >= job->enqueued_ms) ? (double)(now - job->enqueued_ms) : 0.0;

    if (job->req_msg_type == FRDIPC_MSG_MCP_CALL) {
        yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
        if (!doc) return;
        yyjson_mut_val *root = yyjson_mut_obj(doc);
        yyjson_mut_doc_set_root(doc, root);
        yyjson_mut_obj_add_str(doc, root, "jsonrpc", "2.0");

        yyjson_doc *id_doc = NULL;
        if (job->mcp_rpc_id_json && job->mcp_rpc_id_json[0] != '\0') {
            id_doc = yyjson_read(job->mcp_rpc_id_json, strlen(job->mcp_rpc_id_json), 0);
        }
        yyjson_val *id_val = id_doc ? yyjson_doc_get_root(id_doc) : NULL;
        if (id_val) {
            yyjson_mut_val *cp = yyjson_val_mut_copy(doc, id_val);
            yyjson_mut_obj_add_val(doc, root, "id", cp ? cp : yyjson_mut_null(doc));
        } else {
            yyjson_mut_obj_add_null(doc, root, "id");
        }

        yyjson_mut_val *err = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_int(doc, err, "code", -32000);
        yyjson_mut_obj_add_str(doc, err, "message", message ? message : "Worker terminated.");
        yyjson_mut_val *data = yyjson_mut_obj(doc);
        const char *eff_code = (code && code[0] != '\0') ? code : "env/worker-crashed";
        int eff_retryable = 0;
        int eff_fixable = 0;
        frdc_error_policy(eff_code, &eff_retryable, &eff_fixable);
        yyjson_mut_obj_add_str(doc, data, "code", eff_code);
        yyjson_mut_obj_add_int(doc, data, "exit_code", exit_code);
        yyjson_mut_obj_add_bool(doc, data, "retryable", eff_retryable != 0);
        yyjson_mut_obj_add_bool(doc, data, "fixable_by_args", eff_fixable != 0);
        yyjson_mut_obj_add_str(doc, data, "message", message ? message : "Worker terminated.");
        if (fix_hint && fix_hint[0] != '\0') {
            yyjson_mut_obj_add_str(doc, data, "fix_hint", fix_hint);
        }
        yyjson_mut_obj_add_val(doc, err, "data", data);
        yyjson_mut_obj_add_val(doc, root, "error", err);

        ow_client_send_json(ow, c, job->client_wire_version,
                            FRDIPC_MSG_MCP_RESULT, 0U, job->client_stream_id, doc);
        yyjson_mut_doc_free(doc);
        if (id_doc) yyjson_doc_free(id_doc);
        return;
    }

    char *env_json = ow_build_envelope_v2_error_str(
        ow, job->op_id, code, exit_code, retryable, message, fix_hint, elapsed);
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (doc) {
        yyjson_mut_val *root = yyjson_mut_obj(doc);
        yyjson_mut_doc_set_root(doc, root);
        yyjson_mut_obj_add_int(doc, root, "exit_code", exit_code);
        yyjson_mut_obj_add_str(doc, root, "output", env_json ? env_json : "");
        yyjson_mut_obj_add_str(doc, root, "stderr", message ? message : "");
        yyjson_mut_obj_add_real(doc, root, "elapsed_ms", elapsed);

        ow_client_send_json(ow, c, job->client_wire_version,
                            FRDIPC_MSG_EXEC_DONE, 0U, job->client_stream_id, doc);
        yyjson_mut_doc_free(doc);
    }
    free(env_json);
}

/* -------------------------------------------------------------------------
 * Worker pool lifecycle, control commands, and crash/OOM recovery
 * ------------------------------------------------------------------------- */

static void ow_dispatch_queues(ow_broker_t *ow, uint64_t now);
static void ow_begin_shutdown(ow_broker_t *ow, uint64_t now);

static int ow_spawn_worker_slot(ow_broker_t *ow, int slot, uint64_t now) {
    if (slot < 0 || slot >= FRDC_OW_MAX_WORKERS) return -1;
    ow_worker_t *w = &ow->workers[slot];

    if (!w->sys_closed && w->state != OW_WORKER_EMPTY) {
        if (w->ipc_connected) {
            frdc_sys_conn_close(ow->loop, w->sys.ipc_handle);
            w->ipc_connected = 0;
        }
        if (w->sys.alive) {
            frdc_sys_worker_kill(&w->sys, 1);
        }
        frdc_sys_worker_close(ow->loop, &w->sys);
        w->sys_closed = 1;
    }

    uint64_t prev_backoff = w->respawn_backoff_ms;
    ow_buf_free(&w->rx);
    ow_buf_free(&w->tx);
    memset(w, 0, sizeof(*w));
    ow_buf_init(&w->rx);
    ow_buf_init(&w->tx);

    w->index = slot;
    w->gen = ow_next_gen(ow);
    w->tag = ow_make_worker_tag(slot, w->gen);
    w->respawn_backoff_ms = prev_backoff;
    w->default_threads = ow->plan.worker_t_def[slot];
    w->interactive_threads = ow->plan.worker_t_int[slot];
    w->blas_threads = ow->plan.blas_threads;

    frdc_worker_spawn_spec_t spec;
    memset(&spec, 0, sizeof(spec));
    spec.engine_path = ow->engine_path;
    spec.worker_index = slot;
    spec.t_def = ow->plan.worker_t_def[slot];
    spec.t_int = ow->plan.worker_t_int[slot];
    spec.gc_mark = ow->plan.worker_gc_mark[slot];
    spec.gc_sweep = ow->plan.worker_gc_sweep[slot];
    spec.heap_hint_mb = ow->plan.heap_hint_mb;
    spec.worker_budget_mb = ow->plan.worker_budget_mb;
    spec.cache_max_mb = ow->plan.cache_max_mb;
    spec.blas_threads = ow->plan.blas_threads;
    spec.numa_node = (ow->plan.hw.numa_nodes > 0) ? (slot % ow->plan.hw.numa_nodes) : 0;
    spec.numa_pin = ow->plan.numa_pin;
    spec.objcache_enabled = ow->plan.objcache_enabled;

    char err_buf[256];
    err_buf[0] = '\0';
    if (frdc_sys_spawn_worker(ow->loop, &spec, w->tag, &w->sys, err_buf, sizeof(err_buf)) != 0) {
        w->state = OW_WORKER_DEAD;
        w->sys_closed = 1;
        w->dead_since_ms = now;
        w->respawn_backoff_ms = (w->respawn_backoff_ms == 0ULL)
            ? 200ULL
            : ((w->respawn_backoff_ms < 1000ULL) ? 1000ULL : 5000ULL);
        w->respawn_pending = 1;
        w->respawn_at_ms = now + w->respawn_backoff_ms;
        return -1;
    }

    w->state = OW_WORKER_STARTING;
    w->sys_closed = 0;
    w->spawn_ms = now;
    w->idle_since_ms = now;
    w->last_hb_sent_ms = now;
    w->last_hb_recv_ms = now;
    w->real_pid = w->sys.pid;
    return 0;
}

static void ow_worker_send_control(
    ow_broker_t *ow,
    ow_worker_t *w,
    const char *action,
    int target_mb,
    const char *gc_mode)
{
    if (!w || !w->ipc_connected || w->ipc_broken) return;
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_str(doc, root, "action", action);
    if (strcmp(action, "trim_cache") == 0) {
        yyjson_mut_obj_add_int(doc, root, "target_mb", target_mb);
        yyjson_mut_obj_add_str(doc, root, "gc", gc_mode ? gc_mode : "incremental");
    }

    size_t len = 0U;
    char *s = yyjson_mut_write(doc, 0, &len);
    yyjson_mut_doc_free(doc);
    if (!s) return;

    uint64_t sid = ++w->hb_seq;
    if (ow_enqueue_frame(&w->tx, FRDIPC_VERSION_3, FRDIPC_MSG_WORKER_CONTROL,
                         FRDIPC_FLAG_INTERNAL_WORKER, sid, 0U,
                         (const uint8_t *)s, (uint32_t)len) == 0) {
        ow_worker_flush_tx(ow, w);
    }
    free(s);
}

static void ow_worker_send_shutdown(ow_broker_t *ow, ow_worker_t *w) {
    if (!w || !w->ipc_connected || w->ipc_broken) return;
    static const uint8_t empty_obj[2] = { '{', '}' };
    uint64_t sid = ++w->hb_seq;
    if (ow_enqueue_frame(&w->tx, FRDIPC_VERSION_3, FRDIPC_MSG_SHUTDOWN,
                         FRDIPC_FLAG_INTERNAL_WORKER, sid, 0U,
                         empty_obj, 2U) == 0) {
        ow_worker_flush_tx(ow, w);
    }
}

static void ow_worker_send_heartbeat(ow_broker_t *ow, ow_worker_t *w, uint64_t now) {
    if (!w || !w->ipc_connected || w->ipc_broken) return;
    static const uint8_t empty_obj[2] = { '{', '}' };
    uint64_t sid = ++w->hb_seq;
    if (ow_enqueue_frame(&w->tx, FRDIPC_VERSION_3, FRDIPC_MSG_WORKER_HEARTBEAT,
                         FRDIPC_FLAG_INTERNAL_WORKER, sid, 0U,
                         empty_obj, 2U) == 0) {
        w->hb_pending = 1;
        w->last_hb_sent_ms = now;
        ow_worker_flush_tx(ow, w);
    }
}

static void ow_worker_send_cancel(ow_broker_t *ow, ow_worker_t *w, uint64_t dispatch_id, const char *reason) {
    if (!w || !w->ipc_connected || w->ipc_broken) return;
    const char *msg = (reason && reason[0] != '\0') ? reason : "cancelled";
    size_t len = strlen(msg);
    if (len > 256U) len = 256U;
    if (ow_enqueue_frame(&w->tx, FRDIPC_VERSION_3, FRDIPC_MSG_CANCEL_REQ,
                         0U, dispatch_id, 0U, (const uint8_t *)msg, (uint32_t)len) == 0) {
        ow_worker_flush_tx(ow, w);
    }
}

static void ow_fail_or_requeue_worker_jobs(
    ow_broker_t *ow,
    ow_worker_t *w,
    int is_oom_victim,
    uint64_t now)
{
    ow_job_t *j = ow->inflight_head;
    while (j != NULL) {
        ow_job_t *next = j->all_next;
        if (j->worker_idx == w->index) {
            ow_inflight_unlink(ow, j);

            if (ow->total_active > 0) ow->total_active--;
            if (ow->active_by_lane[(int)j->lane] > 0) ow->active_by_lane[(int)j->lane]--;
            if (ow->agents[j->agent_idx].active_count > 0) {
                ow->agents[j->agent_idx].active_count--;
            }

            int can_requeue = (!ow->shutting_down &&
                               !j->cancelled &&
                               j->lane != OW_LANE_L3 &&
                               j->requeue_count == 0 &&
                               j->payload != NULL);
            if (can_requeue) {
                j->requeue_count++;
                j->worker_idx = -1;
                j->dispatch_id = 0ULL;
                j->enqueued_ms = now;
                ow_agent_enqueue_head(ow, j);
            } else {
                const char *err_code = is_oom_victim ? "env/oom-killed" : "env/worker-crashed";
                int retryable = 0;
                frdc_error_policy(err_code, &retryable, NULL);
                const char *err_msg = is_oom_victim
                    ? "Worker process was terminated after exceeding memory limit."
                    : "Worker process exited unexpectedly while executing request.";
                const char *hint = is_oom_victim
                    ? "Reduce problem size, draw count, or increase --memory-limit-mb."
                    : "Retry the request; Overwatch automatically respawns healthy workers.";
                if (j->started_ms > 0ULL && now >= j->started_ms) {
                    ow->agents[j->agent_idx].cumulative_wall_ms += (now - j->started_ms);
                }
                if (j->async_job_id[0] != '\0') {
                    double elapsed = (now >= j->enqueued_ms) ? (double)(now - j->enqueued_ms) : 0.0;
                    char *env_json = ow_build_envelope_v2_error_str(
                        ow, j->op_id, err_code, 6, retryable, err_msg, hint, elapsed);
                    ow_jobs_mark_terminal(
                        &ow->jobs, j->async_job_id, OW_AJOB_FAILED, 6,
                        err_code, err_msg, env_json, env_json ? strlen(env_json) : 0U);
                    free(env_json);
                }
                ow_send_job_terminal_error(ow, j, err_code, 6, retryable, err_msg, hint, now);
                ow_record_completed(ow, j, 0, 6, err_code, now);
                ow_job_free(j);
            }
        }
        j = next;
    }

    w->active_count = 0;
    w->active_by_lane[0] = 0;
    w->active_by_lane[1] = 0;
    w->active_by_lane[2] = 0;
}

static void ow_schedule_worker_respawn(ow_broker_t *ow, ow_worker_t *w, uint64_t now) {
    if (ow->shutting_down) return;
    int alive_or_pending = 0;
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        if (i == w->index) continue;
        if (ow->workers[i].state == OW_WORKER_STARTING ||
            ow->workers[i].state == OW_WORKER_READY ||
            ow->workers[i].respawn_pending) {
            alive_or_pending++;
        }
    }
    if (w->draining_for_scaledown && alive_or_pending >= ow->plan.w_min && ow->total_queued == 0) {
        w->state = OW_WORKER_EMPTY;
        w->respawn_pending = 0;
        return;
    }
    if (alive_or_pending < ow->plan.w_min || ow->total_queued > 0) {
        w->respawn_backoff_ms = (w->respawn_backoff_ms == 0ULL)
            ? 200ULL
            : ((w->respawn_backoff_ms < 1000ULL) ? 1000ULL : 5000ULL);
        w->respawn_pending = 1;
        w->respawn_at_ms = now + w->respawn_backoff_ms;
    }
}

static void ow_handle_worker_ipc_close(
    ow_broker_t *ow,
    ow_worker_t *w,
    int is_oom_victim,
    uint64_t now)
{
    if (!w || w->state == OW_WORKER_EMPTY) return;

    if (w->ipc_connected) {
        frdc_sys_conn_close(ow->loop, w->sys.ipc_handle);
        w->ipc_connected = 0;
        w->want_write = 0;
    }
    w->ipc_broken = 0;
    ow_buf_free(&w->rx);
    ow_buf_free(&w->tx);
    ow_affinity_evict_worker(ow, w->index);

    int was_clean_drain = (w->state == OW_WORKER_DRAINING && w->active_count == 0);
    ow_fail_or_requeue_worker_jobs(ow, w, is_oom_victim, now);

    if (w->state != OW_WORKER_DEAD) {
        w->state = OW_WORKER_DEAD;
        w->dead_since_ms = now;
        if (was_clean_drain) {
            w->respawn_backoff_ms = 0ULL;
        }
        ow_schedule_worker_respawn(ow, w, now);
    }

    if (is_oom_victim) {
        ow_aimd_backoff(ow, now, 1);
    }
    if (!ow->shutting_down) {
        ow_dispatch_queues(ow, now);
    }
}

static void ow_handle_worker_exit(ow_broker_t *ow, ow_worker_t *w, uint64_t now) {
    if (!w || w->state == OW_WORKER_EMPTY) return;

    if (w->ipc_connected) {
        frdc_sys_conn_close(ow->loop, w->sys.ipc_handle);
        w->ipc_connected = 0;
        w->want_write = 0;
    }
    w->ipc_broken = 0;
    ow_buf_free(&w->rx);
    ow_buf_free(&w->tx);
    ow_affinity_evict_worker(ow, w->index);

    int was_clean_drain = (w->state == OW_WORKER_DRAINING && w->active_count == 0);
    ow_fail_or_requeue_worker_jobs(ow, w, 0, now);

    if (!w->sys_closed) {
        frdc_sys_worker_close(ow->loop, &w->sys);
        w->sys_closed = 1;
    }

    if (ow->shutting_down) {
        w->state = OW_WORKER_EMPTY;
        w->respawn_pending = 0;
        return;
    }

    if (w->state != OW_WORKER_DEAD) {
        w->state = OW_WORKER_DEAD;
        w->dead_since_ms = now;
        if (was_clean_drain) {
            w->respawn_backoff_ms = 0ULL;
        }
        ow_schedule_worker_respawn(ow, w, now);
    } else if (was_clean_drain && !w->respawn_pending) {
        w->state = OW_WORKER_EMPTY;
    }

    ow_dispatch_queues(ow, now);
}

static void ow_maybe_scale_up(ow_broker_t *ow, uint64_t now) {
    if (ow->shutting_down || ow->mem_tier >= OW_TIER_T2 || ow->total_queued == 0) return;

    int active_slots = 0;
    int any_l3_running = 0;
    int all_ready_busy = 1;
    int ready_count = 0;
    int empty_slot = -1;

    for (int i = 0; i < ow->plan.w_max && i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        if (w->state == OW_WORKER_STARTING || w->state == OW_WORKER_READY || w->respawn_pending) {
            active_slots++;
            if (w->state == OW_WORKER_READY) {
                ready_count++;
                if (w->active_by_lane[OW_LANE_L3] > 0) any_l3_running = 1;
                if (w->active_count == 0) all_ready_busy = 0;
            }
        } else if ((w->state == OW_WORKER_EMPTY || (w->state == OW_WORKER_DEAD && !w->respawn_pending)) &&
                   empty_slot < 0) {
            empty_slot = i;
        }
    }

    if (active_slots >= ow->plan.w_max || empty_slot < 0) return;

    int should_scale = 0;
    if (ow->queued_by_lane[OW_LANE_L1] > 0 && any_l3_running) {
        should_scale = 1;
    } else if (ready_count > 0 && all_ready_busy) {
        for (int a = 0; a < OW_MAX_AGENTS && !should_scale; a++) {
            if (!ow->agents[a].used) continue;
            for (int l = 0; l < 3; l++) {
                ow_job_t *h = ow->agents[a].q_head[l];
                if (h && now >= h->enqueued_ms && (now - h->enqueued_ms) > OW_SCALEUP_WAIT_MS) {
                    should_scale = 1;
                    break;
                }
            }
        }
    }

    if (should_scale) {
        (void)ow_spawn_worker_slot(ow, empty_slot, now);
    }
}

static void ow_maybe_scale_down(ow_broker_t *ow, uint64_t now) {
    if (ow->shutting_down || ow->total_queued > 0) return;

    int ready_count = ow_count_ready_workers(ow);
    if (ready_count <= ow->plan.w_min) return;

    /* Retire highest-index idle worker past 120 s idle window */
    for (int i = ow->plan.w_max - 1; i >= 0; i--) {
        ow_worker_t *w = &ow->workers[i];
        if (w->state == OW_WORKER_READY && w->active_count == 0 &&
            now >= w->idle_since_ms && (now - w->idle_since_ms) >= OW_SCALEDOWN_IDLE_MS) {
            w->state = OW_WORKER_DRAINING;
            w->drain_since_ms = now;
            w->draining_for_scaledown = 1;
            ow_affinity_evict_worker(ow, w->index);
            ow_worker_send_control(ow, w, "drain", 0, NULL);
            break;
        }
    }
}

/* -------------------------------------------------------------------------
 * Scheduler dispatch engine (Per-agent Fair DRR + Anti-HoL + Anti-Starvation)
 * ------------------------------------------------------------------------- */

static ow_job_t *ow_pick_next_job_for_lane(
    ow_broker_t *ow,
    ow_lane_t lane,
    int agent_cap,
    int enforce_agent_cap)
{
    int l = (int)lane;
    if (ow->queued_by_lane[l] <= 0) return NULL;

    int start = ow->drr_cursor[l] % OW_MAX_AGENTS;
    /* Up to 2 passes so deficits can replenish cleanly */
    for (int pass = 0; pass < 2; pass++) {
        for (int step = 0; step < OW_MAX_AGENTS; step++) {
            int idx = (start + step) % OW_MAX_AGENTS;
            ow_agent_t *ag = &ow->agents[idx];
            if (!ag->used || !ag->q_head[l]) continue;
            if (enforce_agent_cap && ag->active_count >= agent_cap) continue;

            if (pass == 0) {
                ag->deficit[l] += OW_LANE_QUANTA[l];
                if (ag->deficit[l] > OW_LANE_QUANTA[l] * 4) {
                    ag->deficit[l] = OW_LANE_QUANTA[l] * 4;
                }
            }
            ow_job_t *head = ag->q_head[l];
            if (ag->deficit[l] >= head->drr_cost) {
                ag->deficit[l] -= head->drr_cost;
                ow->drr_cursor[l] = (idx + 1) % OW_MAX_AGENTS;
                return head;
            }
        }
    }

    /* Guarantee forward progress if an eligible head still exists */
    for (int step = 0; step < OW_MAX_AGENTS; step++) {
        int idx = (start + step) % OW_MAX_AGENTS;
        ow_agent_t *ag = &ow->agents[idx];
        if (!ag->used || !ag->q_head[l]) continue;
        if (enforce_agent_cap && ag->active_count >= agent_cap) continue;
        ow->drr_cursor[l] = (idx + 1) % OW_MAX_AGENTS;
        return ag->q_head[l];
    }
    return NULL;
}

static int ow_has_aged_job(const ow_broker_t *ow, ow_lane_t lane, uint64_t threshold_ms, uint64_t now) {
    int l = (int)lane;
    if (ow->queued_by_lane[l] <= 0) return 0;
    for (int i = 0; i < OW_MAX_AGENTS; i++) {
        if (!ow->agents[i].used) continue;
        ow_job_t *h = ow->agents[i].q_head[l];
        if (h && now >= h->enqueued_ms && (now - h->enqueued_ms) >= threshold_ms) {
            return 1;
        }
    }
    return 0;
}

static int ow_dispatch_one(ow_broker_t *ow, uint64_t now) {
    if (ow->shutting_down || ow->total_queued == 0) return 0;

    int w_ready = ow_count_ready_workers(ow);
    if (w_ready == 0 || ow->total_active >= ow->s_eff) return 0;

    int contending = ow_count_contending_agents(ow);
    int agent_cap = (contending >= 2) ? ((ow->s_eff * 3 + 3) / 4) : ow->s_eff;
    if (agent_cap < 1) agent_cap = 1;

    /* Determine lane probe order (anti-starvation aging elevates aged L2/L3) */
    ow_lane_t order[3];
    if (ow_has_aged_job(ow, OW_LANE_L3, OW_AGING_L3_MS, now)) {
        order[0] = OW_LANE_L3;
        order[1] = OW_LANE_L1;
        order[2] = OW_LANE_L2;
    } else if (ow_has_aged_job(ow, OW_LANE_L2, OW_AGING_L2_MS, now)) {
        order[0] = OW_LANE_L2;
        order[1] = OW_LANE_L1;
        order[2] = OW_LANE_L3;
    } else {
        order[0] = OW_LANE_L1;
        order[1] = OW_LANE_L2;
        order[2] = OW_LANE_L3;
    }

    ow_job_t *chosen = NULL;
    /* Pass 0: enforce fair per-agent cap when >= 2 agents contend.
     * Pass 1: work-conserving fallback so ready capacity is never left idle. */
    int max_pass = (contending >= 2) ? 2 : 1;
    for (int pass = 0; pass < max_pass && !chosen; pass++) {
        int enforce = (contending >= 2 && pass == 0) ? 1 : 0;
        for (int k = 0; k < 3 && !chosen; k++) {
            ow_lane_t lane = order[k];
            if (ow->queued_by_lane[(int)lane] <= 0) continue;
            if (!ow_lane_can_admit(ow, lane, w_ready)) continue;
            chosen = ow_pick_next_job_for_lane(ow, lane, agent_cap, enforce);
        }
    }

    if (!chosen) return 0;

    int w_idx = ow_pick_worker(ow, chosen, now);
    if (w_idx < 0) return 0;

    ow_worker_t *w = &ow->workers[w_idx];
    uint64_t did = ++ow->next_dispatch_id;
    if (did == 0ULL) did = ++ow->next_dispatch_id;

    uint16_t wflags = (uint16_t)(chosen->flags & (uint16_t)(~FRDIPC_FLAG_SOLO_PARALLEL));
    if (ow->total_active == 0) {
        wflags |= (uint16_t)FRDIPC_FLAG_SOLO_PARALLEL;
    }

    uint32_t worker_deadline =
        (((chosen->flags & (FRDIPC_FLAG_ASYNC_ALLOWED | FRDIPC_FLAG_DETACHED)) != 0U) ||
         chosen->detached)
            ? 0U
            : chosen->deadline_ms;

    if (ow_enqueue_frame(&w->tx, FRDIPC_VERSION_3, chosen->req_msg_type,
                         wflags, did, worker_deadline,
                         chosen->payload, chosen->payload_len) != 0) {
        return 0;
    }

    ow_agent_unlink_queued(ow, chosen);
    chosen->dispatch_id = did;
    chosen->worker_idx = w_idx;
    chosen->started_ms = now;
    ow_inflight_link(ow, chosen);
    if (chosen->async_job_id[0] != '\0') {
        ow_jobs_mark_running(&ow->jobs, chosen->async_job_id, did);
    }

    /* Retain payload only for L1/L2 jobs eligible for one-shot crash/OOM requeue */
    if (chosen->lane == OW_LANE_L3 || chosen->requeue_count > 0) {
        free(chosen->payload);
        chosen->payload = NULL;
        chosen->payload_len = 0U;
    }

    ow->total_active++;
    ow->active_by_lane[(int)chosen->lane]++;
    ow->total_requests++;
    ow->last_activity_ms = now;

    w->active_count++;
    w->active_by_lane[(int)chosen->lane]++;
    ow->agents[chosen->agent_idx].active_count++;

    ow_worker_flush_tx(ow, w);
    if (w->ipc_broken) {
        ow_handle_worker_ipc_close(ow, w, 0, now);
    }
    return 1;
}

static void ow_dispatch_queues(ow_broker_t *ow, uint64_t now) {
    while (ow_dispatch_one(ow, now)) {
        /* keep filling available slots */
    }
    if (ow->total_queued > 0) {
        ow_maybe_scale_up(ow, now);
    }
}

/* -------------------------------------------------------------------------
 * Worker frame handler (HELLO, HEARTBEAT, CONTROL, PROGRESS, DONE, MCP_RESULT)
 * ------------------------------------------------------------------------- */

static void ow_handle_worker_frame(
    ow_broker_t *ow,
    ow_worker_t *w,
    const frdc_ipc_frame_t *hdr,
    const uint8_t *payload,
    uint64_t now)
{
    if (hdr->msg_type == FRDIPC_MSG_WORKER_HELLO) {
        if (payload && hdr->payload_len > 0U) {
            yyjson_doc *doc = yyjson_read((const char *)payload, (size_t)hdr->payload_len, 0);
            yyjson_val *root = doc ? yyjson_doc_get_root(doc) : NULL;
            if (root && yyjson_is_obj(root)) {
                yyjson_val *v_pid = yyjson_obj_get(root, "pid");
                if (v_pid && yyjson_is_int(v_pid)) {
                    int64_t p = yyjson_get_sint(v_pid);
                    if (p > 0) {
                        w->real_pid = (uint64_t)p;
                        frdc_sys_worker_update_pid(&w->sys, w->real_pid);
                    }
                }
                yyjson_val *v_td = yyjson_obj_get(root, "default_threads");
                if (v_td && yyjson_is_int(v_td)) w->default_threads = yyjson_get_int(v_td);
                yyjson_val *v_ti = yyjson_obj_get(root, "interactive_threads");
                if (v_ti && yyjson_is_int(v_ti)) w->interactive_threads = yyjson_get_int(v_ti);
                yyjson_val *v_tb = yyjson_obj_get(root, "blas_threads");
                if (v_tb && yyjson_is_int(v_tb)) w->blas_threads = yyjson_get_int(v_tb);
                yyjson_val *v_rss = yyjson_obj_get(root, "rss_mb");
                if (v_rss && yyjson_is_num(v_rss)) {
                    double rv = yyjson_get_num(v_rss);
                    if (rv > 0.0) w->rss_mb = (uint64_t)(rv + 0.5);
                }
            }
            if (doc) yyjson_doc_free(doc);
        }

        if (w->rss_mb == 0ULL) {
            uint64_t sys_rss = frdc_sys_worker_rss_mb(&w->sys, 0);
            if (sys_rss > 0ULL) w->rss_mb = sys_rss;
        }
        w->state = OW_WORKER_READY;
        w->ready_ms = now;
        w->idle_since_ms = now;
        w->last_hb_recv_ms = now;
        w->last_hb_sent_ms = now;
        if (ow->shutting_down) {
            ow_worker_send_shutdown(ow, w);
        } else {
            ow_dispatch_queues(ow, now);
        }
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_WORKER_HEARTBEAT) {
        w->hb_pending = 0;
        w->last_hb_recv_ms = now;
        uint64_t rtt = (now >= w->last_hb_sent_ms) ? (now - w->last_hb_sent_ms) : 0ULL;
        w->last_hb_rtt_ms = rtt;
        if (payload && hdr->payload_len > 0U) {
            yyjson_doc *doc = yyjson_read((const char *)payload, (size_t)hdr->payload_len, 0);
            yyjson_val *root = doc ? yyjson_doc_get_root(doc) : NULL;
            if (root && yyjson_is_obj(root)) {
                yyjson_val *v_rss = yyjson_obj_get(root, "rss_mb");
                if (v_rss && yyjson_is_num(v_rss)) {
                    double rv = yyjson_get_num(v_rss);
                    if (rv > 0.0) w->rss_mb = (uint64_t)(rv + 0.5);
                }
            }
            if (doc) yyjson_doc_free(doc);
        }
        if (rtt > OW_HB_RTT_BACKOFF_MS) {
            ow_aimd_backoff(ow, now, 0);
        }
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_WORKER_CONTROL) {
        if (payload && hdr->payload_len > 0U) {
            yyjson_doc *doc = yyjson_read((const char *)payload, (size_t)hdr->payload_len, 0);
            yyjson_val *root = doc ? yyjson_doc_get_root(doc) : NULL;
            if (root && yyjson_is_obj(root)) {
                yyjson_val *v_rss = yyjson_obj_get(root, "rss_mb");
                if (v_rss && yyjson_is_num(v_rss)) {
                    double rv = yyjson_get_num(v_rss);
                    if (rv > 0.0) w->rss_mb = (uint64_t)(rv + 0.5);
                }
            }
            if (doc) yyjson_doc_free(doc);
        }
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_PROGRESS) {
        ow_job_t *job = ow_inflight_find_by_dispatch(ow, hdr->stream_id);
        if (!job || job->cancelled) return;
        ow_client_t *c = ow_client_for_job(ow, job);
        if (c && ow_enqueue_frame(&c->tx, job->client_wire_version,
                                  FRDIPC_MSG_PROGRESS, 0U,
                                  job->client_stream_id, 0U,
                                  payload, hdr->payload_len) == 0) {
            ow_client_flush_tx(ow, c);
        }
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_REJECTED) {
        ow_job_t *job = ow_inflight_find_by_dispatch(ow, hdr->stream_id);
        if (!job) return;

        ow_inflight_unlink(ow, job);
        if (ow->total_active > 0) ow->total_active--;
        if (ow->active_by_lane[(int)job->lane] > 0) ow->active_by_lane[(int)job->lane]--;
        if (w->active_count > 0) w->active_count--;
        if (w->active_by_lane[(int)job->lane] > 0) w->active_by_lane[(int)job->lane]--;
        if (ow->agents[job->agent_idx].active_count > 0) {
            ow->agents[job->agent_idx].active_count--;
        }
        if (w->active_count == 0) w->idle_since_ms = now;

        if (!ow->shutting_down && !job->cancelled &&
            job->requeue_count == 0 && job->payload != NULL) {
            job->requeue_count++;
            job->worker_idx = -1;
            job->dispatch_id = 0ULL;
            job->enqueued_ms = now;
            ow_agent_enqueue_head(ow, job);
            ow_dispatch_queues(ow, now);
            return;
        }

        if (job->started_ms > 0ULL && now >= job->started_ms) {
            ow->agents[job->agent_idx].cumulative_wall_ms += (now - job->started_ms);
        }
        if (job->async_job_id[0] != '\0') {
            ow_jobs_mark_terminal(
                &ow->jobs, job->async_job_id, OW_AJOB_FAILED, 6,
                "env/worker-draining",
                "Worker rejected request while draining.",
                (const char *)payload, (size_t)hdr->payload_len);
        }

        ow_client_t *c = ow_client_for_job(ow, job);
        if (c && !job->cancelled) {
            if (ow_enqueue_frame(&c->tx, job->client_wire_version,
                                 FRDIPC_MSG_REJECTED, hdr->flags,
                                 job->client_stream_id, 0U,
                                 payload, hdr->payload_len) == 0) {
                ow_client_flush_tx(ow, c);
            }
        }
        ow_record_completed(ow, job, 0, 6, "env/worker-draining", now);
        ow_job_free(job);
        if (!ow->shutting_down) {
            ow_dispatch_queues(ow, now);
        }
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_EXEC_DONE || hdr->msg_type == FRDIPC_MSG_MCP_RESULT) {
        ow_job_t *job = ow_inflight_find_by_dispatch(ow, hdr->stream_id);
        if (!job) return;

        ow_inflight_unlink(ow, job);
        if (ow->total_active > 0) ow->total_active--;
        if (ow->active_by_lane[(int)job->lane] > 0) ow->active_by_lane[(int)job->lane]--;
        if (w->active_count > 0) w->active_count--;
        if (w->active_by_lane[(int)job->lane] > 0) w->active_by_lane[(int)job->lane]--;
        if (ow->agents[job->agent_idx].active_count > 0) {
            ow->agents[job->agent_idx].active_count--;
        }
        w->total_completed++;
        if (job->started_ms > 0ULL && now >= job->started_ms) {
            ow->agents[job->agent_idx].cumulative_wall_ms += (now - job->started_ms);
        }
        if (w->active_count == 0) w->idle_since_ms = now;
        ow->last_activity_ms = now;

        ow_update_affinity_from_reply(ow, job, payload, hdr->payload_len, w->index, now);
        if (job->async_job_id[0] != '\0' && !job->cancelled) {
            ow_complete_async_job_from_reply(ow, job, hdr->msg_type, payload, hdr->payload_len);
        }

        ow_client_t *c = ow_client_for_job(ow, job);
        if (c && !job->cancelled) {
            if (ow_enqueue_frame(&c->tx, job->client_wire_version,
                                 hdr->msg_type, hdr->flags,
                                 job->client_stream_id, 0U,
                                 payload, hdr->payload_len) == 0) {
                ow_client_flush_tx(ow, c);
            }
        }

        ow_record_completed(ow, job, 1, 0, "", now);
        ow_job_free(job);

        if (!ow->shutting_down) {
            ow_dispatch_queues(ow, now);
        }
        return;
    }
}

static void ow_worker_on_read(
    ow_broker_t *ow,
    ow_worker_t *w,
    const frdc_ow_event_t *ev,
    uint64_t now)
{
    if (!w || !w->ipc_connected || w->ipc_broken) return;

    if (ev->data && ev->len > 0U) {
        if (ow_buf_append(&w->rx, ev->data, ev->len, OW_MAX_RX_BYTES) != 0) {
            ow_handle_worker_ipc_close(ow, w, 0, now);
            return;
        }
    } else {
        uint8_t tmp[OW_READ_CHUNK_BYTES];
        size_t total_read = 0U;
        while (total_read < OW_READ_TICK_BUDGET) {
            int64_t nr = 0;
            int rc = frdc_sys_conn_read(w->sys.ipc_handle, tmp, sizeof(tmp), &nr);
            if (rc < 0) {
                w->ipc_broken = 1;
                break;
            }
            if (nr <= 0) break;
            if (ow_buf_append(&w->rx, tmp, (size_t)nr, OW_MAX_RX_BYTES) != 0) {
                w->ipc_broken = 1;
                break;
            }
            total_read += (size_t)nr;
            if ((size_t)nr < sizeof(tmp)) break;
        }
    }

    for (;;) {
        frdc_ipc_frame_t hdr;
        const uint8_t *payload = NULL;
        size_t consumed = 0U;
        int dr = ow_try_decode_frame(&w->rx, &hdr, &payload, &consumed);
        if (dr < 0) {
            w->ipc_broken = 1;
            break;
        }
        if (dr == 0) break;
        ow_handle_worker_frame(ow, w, &hdr, payload, now);
        if (!w->ipc_connected || w->ipc_broken) break;
        ow_buf_consume(&w->rx, consumed);
    }

    if (w->ipc_broken) {
        ow_handle_worker_ipc_close(ow, w, 0, now);
    }
}

/* -------------------------------------------------------------------------
 * L0 Fast-Path handlers (HELLO, PING, SHUTDOWN, CANCEL_REQ, JOB_QUERY)
 * ------------------------------------------------------------------------- */

static void ow_handle_hello(
    ow_broker_t *ow,
    ow_client_t *c,
    const frdc_ipc_frame_t *hdr)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    uint32_t crc = ow->pack ? ow->pack->header.crc32 : 0U;
    const char *cli_v = (ow->pack && ow->pack->cli_version) ? ow->pack->cli_version : FRDC_CLI_VERSION;

    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_int(doc, root, "protocol_version", (int)FRDIPC_VERSION_3);
    yyjson_mut_obj_add_bool(doc, root, "overwatch", true);
    yyjson_mut_obj_add_uint(doc, root, "pack_crc32", (uint64_t)crc);
    yyjson_mut_obj_add_uint(doc, root, "max_inflight_streams", (uint64_t)OW_MAX_INFLIGHT_STREAMS);
    yyjson_mut_obj_add_str(doc, root, "profile", frdc_profile_name(ow->plan.profile));
    yyjson_mut_obj_add_str(doc, root, "cli_version", cli_v);

    ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_HELLO_ACK, 0U, hdr->stream_id, doc);
    yyjson_mut_doc_free(doc);
}

static void ow_handle_ping(
    ow_broker_t *ow,
    ow_client_t *c,
    const frdc_ipc_frame_t *hdr)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    uint64_t total_rss = 0ULL;
    int workers_alive = 0;
    int workers_ready = 0;

    yyjson_mut_val *w_arr = yyjson_mut_arr(doc);
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        if (w->state == OW_WORKER_EMPTY) continue;

        if (w->state == OW_WORKER_STARTING || w->state == OW_WORKER_READY ||
            w->state == OW_WORKER_DRAINING) {
            workers_alive++;
            if (w->state == OW_WORKER_READY) workers_ready++;
            if (w->rss_mb == 0ULL && w->sys.alive) {
                uint64_t r = frdc_sys_worker_rss_mb(&w->sys, 0);
                if (r > 0ULL) w->rss_mb = r;
            }
            total_rss += w->rss_mb;
        }

        uint64_t reported_pid = 0ULL;
        uint64_t reported_rss = 0ULL;
        if (w->state != OW_WORKER_DEAD) {
            reported_pid = w->real_pid ? w->real_pid : w->sys.pid;
            reported_rss = w->rss_mb;
        }

        yyjson_mut_val *wo = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_int(doc, wo, "index", w->index);
        yyjson_mut_obj_add_str(doc, wo, "state", ow_worker_state_name(w->state));
        yyjson_mut_obj_add_uint(doc, wo, "pid", reported_pid);
        yyjson_mut_obj_add_uint(doc, wo, "rss_mb", reported_rss);
        yyjson_mut_obj_add_int(doc, wo, "active", w->active_count);
        yyjson_mut_obj_add_int(doc, wo, "active_l3", w->active_by_lane[OW_LANE_L3]);
        yyjson_mut_obj_add_int(doc, wo, "default_threads", w->default_threads);
        yyjson_mut_obj_add_int(doc, wo, "interactive_threads", w->interactive_threads);
        yyjson_mut_obj_add_int(doc, wo, "blas_threads", w->blas_threads);
        yyjson_mut_obj_add_uint(doc, wo, "hb_rtt_ms", w->last_hb_rtt_ms);
        yyjson_mut_obj_add_uint(doc, wo, "completed", w->total_completed);
        yyjson_mut_arr_append(w_arr, wo);
    }

    const char *cli_v = (ow->pack && ow->pack->cli_version) ? ow->pack->cli_version : FRDC_CLI_VERSION;

    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_bool(doc, root, "overwatch", true);
    yyjson_mut_obj_add_uint(doc, root, "pid", ow->self_pid);
    yyjson_mut_obj_add_str(doc, root, "cli_version", cli_v);
    yyjson_mut_obj_add_str(doc, root, "profile", frdc_profile_name(ow->plan.profile));
    yyjson_mut_obj_add_int(doc, root, "tier", (int)ow->mem_tier);
    yyjson_mut_obj_add_str(doc, root, "tier_name", ow_tier_name(ow->mem_tier));
    yyjson_mut_obj_add_uint(doc, root, "rss_mb", total_rss);
    yyjson_mut_obj_add_uint(doc, root, "pool_budget_mb", ow->plan.pool_budget_mb);
    yyjson_mut_obj_add_int(doc, root, "workers_alive", workers_alive);
    yyjson_mut_obj_add_int(doc, root, "workers_ready", workers_ready);
    yyjson_mut_obj_add_int(doc, root, "workers_max", ow->plan.w_max);
    yyjson_mut_obj_add_val(doc, root, "workers", w_arr);

    yyjson_mut_val *qobj = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_int(doc, qobj, "l1", ow->queued_by_lane[OW_LANE_L1]);
    yyjson_mut_obj_add_int(doc, qobj, "l2", ow->queued_by_lane[OW_LANE_L2]);
    yyjson_mut_obj_add_int(doc, qobj, "l3", ow->queued_by_lane[OW_LANE_L3]);
    yyjson_mut_obj_add_int(doc, qobj, "total", ow->total_queued);
    yyjson_mut_obj_add_uint(doc, qobj, "buffered_bytes", (uint64_t)ow->buffered_bytes);
    yyjson_mut_obj_add_val(doc, root, "queues", qobj);

    yyjson_mut_val *sobj = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_int(doc, sobj, "default_threads", ow->plan.worker_t_def[0]);
    yyjson_mut_obj_add_int(doc, sobj, "interactive_threads", ow->plan.worker_t_int[0]);
    yyjson_mut_obj_add_int(doc, sobj, "blas_threads", ow->plan.blas_threads);
    yyjson_mut_obj_add_int(doc, sobj, "active_compute", ow->total_active);
    yyjson_mut_obj_add_int(doc, sobj, "max_concurrent", ow->s_eff);
    yyjson_mut_obj_add_int(doc, sobj, "s_max", ow->plan.s_max);
    yyjson_mut_obj_add_int(doc, sobj, "s_aimd", ow->s_aimd);
    yyjson_mut_obj_add_real(doc, sobj, "phi_mem", ow->phi_mem);
    yyjson_mut_obj_add_uint(doc, sobj, "total_requests", ow->total_requests);
    yyjson_mut_obj_add_int(doc, sobj, "workers_alive", workers_alive);
    yyjson_mut_obj_add_int(doc, sobj, "workers_max", ow->plan.w_max);
    yyjson_mut_obj_add_val(doc, root, "scheduler", sobj);

    ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_PONG, 0U, hdr->stream_id, doc);
    yyjson_mut_doc_free(doc);
}

static void ow_handle_cancel(
    ow_broker_t *ow,
    ow_client_t *c,
    int c_idx,
    const frdc_ipc_frame_t *hdr,
    const uint8_t *payload)
{
    int cancelled = 0;
    char reason[128];
    if (payload && hdr->payload_len > 0U) {
        size_t n = (hdr->payload_len < sizeof(reason) - 1U)
            ? (size_t)hdr->payload_len
            : (sizeof(reason) - 1U);
        memcpy(reason, payload, n);
        reason[n] = '\0';
    } else {
        snprintf(reason, sizeof(reason), "cancelled");
    }

    int allow_oob = !c->has_submitted_work;

    /* 1. Search queued jobs owned by this client */
    for (int a = 0; a < OW_MAX_AGENTS && !cancelled; a++) {
        if (!ow->agents[a].used) continue;
        for (int l = 0; l < 3 && !cancelled; l++) {
            for (ow_job_t *j = ow->agents[a].q_head[l]; j != NULL; j = j->q_next) {
                if (j->client_idx == c_idx && j->client_gen == c->gen &&
                    j->client_stream_id == hdr->stream_id) {
                    ow_agent_unlink_queued(ow, j);
                    ow_job_free(j);
                    cancelled = 1;
                    break;
                }
            }
        }
    }

    /* 2. Search in-flight jobs owned by this client */
    if (!cancelled) {
        for (ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
            if (j->client_idx == c_idx && j->client_gen == c->gen &&
                j->client_stream_id == hdr->stream_id) {
                j->cancelled = 1;
                if (j->worker_idx >= 0 && j->worker_idx < FRDC_OW_MAX_WORKERS) {
                    ow_worker_send_cancel(ow, &ow->workers[j->worker_idx], j->dispatch_id, reason);
                }
                cancelled = 1;
                break;
            }
        }
    }

    /* 3. Out-of-band cancel from dedicated control connection (matches unique req_id) */
    if (!cancelled && allow_oob) {
        ow_job_t *match_inf = NULL;
        int match_count = 0;
        for (ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
            if (j->client_req_id == hdr->req_id) {
                match_inf = j;
                match_count++;
            }
        }
        if (match_count == 1 && match_inf) {
            match_inf->cancelled = 1;
            if (match_inf->worker_idx >= 0 && match_inf->worker_idx < FRDC_OW_MAX_WORKERS) {
                ow_worker_send_cancel(ow, &ow->workers[match_inf->worker_idx],
                                      match_inf->dispatch_id, reason);
            }
            cancelled = 1;
        }
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_bool(doc, root, "cancelled", cancelled != 0);
    yyjson_mut_obj_add_uint(doc, root, "req_id", (uint64_t)hdr->req_id);
    ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_PONG, 0U, hdr->stream_id, doc);
    yyjson_mut_doc_free(doc);
}

static void ow_handle_compute_req(
    ow_broker_t *ow,
    ow_client_t *c,
    int c_idx,
    const frdc_ipc_frame_t *hdr,
    const uint8_t *payload,
    uint64_t now);

static void ow_send_job_query_error(
    ow_broker_t *ow,
    ow_client_t *c,
    const frdc_ipc_frame_t *hdr,
    const char *error_code,
    int exit_code,
    const char *message)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_bool(doc, root, "ok", false);
    const char *eff_code = (error_code && error_code[0] != '\0') ? error_code : "usage/invalid-query";
    int eff_retryable = 0;
    int eff_fixable = 0;
    frdc_error_policy(eff_code, &eff_retryable, &eff_fixable);
    yyjson_mut_obj_add_str(doc, root, "error_code", eff_code);
    yyjson_mut_obj_add_int(doc, root, "exit_code", exit_code);
    yyjson_mut_obj_add_bool(doc, root, "retryable", eff_retryable != 0);
    yyjson_mut_obj_add_bool(doc, root, "fixable_by_args", eff_fixable != 0);
    yyjson_mut_obj_add_str(doc, root, "message", message ? message : "Job query error.");
    ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_JOB_STATE, 0U, hdr->stream_id, doc);
    yyjson_mut_doc_free(doc);
}

static void ow_handle_job_query_submit(
    ow_broker_t *ow,
    ow_client_t *c,
    int c_idx,
    const frdc_ipc_frame_t *hdr,
    yyjson_val *qroot,
    uint64_t now)
{
    yyjson_mut_doc *sdoc = yyjson_mut_doc_new(NULL);
    if (!sdoc) return;
    yyjson_mut_val *sroot = yyjson_mut_obj(sdoc);
    yyjson_mut_doc_set_root(sdoc, sroot);

    yyjson_val *v_argv = yyjson_obj_get(qroot, "argv");
    yyjson_val *v_op = yyjson_obj_get(qroot, "op");
    if (v_argv && yyjson_is_arr(v_argv) && yyjson_arr_size(v_argv) > 0U) {
        yyjson_mut_val *cp = yyjson_val_mut_copy(sdoc, v_argv);
        if (cp) yyjson_mut_obj_add_val(sdoc, sroot, "argv", cp);
    } else if (v_op && yyjson_is_str(v_op) && yyjson_get_len(v_op) > 0U) {
        yyjson_mut_val *arr = yyjson_mut_arr(sdoc);
        yyjson_mut_arr_add_strncpy(sdoc, arr, yyjson_get_str(v_op), yyjson_get_len(v_op));
        yyjson_val *v_params = yyjson_obj_get(qroot, "params");
        if (v_params && yyjson_is_obj(v_params) && yyjson_obj_size(v_params) > 0U) {
            size_t plen = 0U;
            char *pstr = yyjson_val_write(v_params, 0, &plen);
            if (pstr) {
                yyjson_mut_arr_add_str(sdoc, arr, "--params");
                yyjson_mut_arr_add_strncpy(sdoc, arr, pstr, plen);
                free(pstr);
            }
        } else if (v_params && yyjson_is_str(v_params) && yyjson_get_len(v_params) > 0U) {
            yyjson_mut_arr_add_str(sdoc, arr, "--params");
            yyjson_mut_arr_add_strncpy(sdoc, arr, yyjson_get_str(v_params), yyjson_get_len(v_params));
        }
        yyjson_val *v_save = yyjson_obj_get(qroot, "save");
        if (v_save && yyjson_is_str(v_save) && yyjson_get_len(v_save) > 0U) {
            yyjson_mut_arr_add_str(sdoc, arr, "--save");
            yyjson_mut_arr_add_strncpy(sdoc, arr, yyjson_get_str(v_save), yyjson_get_len(v_save));
        }
        yyjson_mut_obj_add_val(sdoc, sroot, "argv", arr);
    } else {
        yyjson_mut_doc_free(sdoc);
        ow_send_job_query_error(
            ow, c, hdr, "usage/missing-required", 2,
            "Job submit requires 'argv' array or 'op' operation ID.");
        return;
    }

    static const char *const fwd_keys[] = {
        "cwd", "data_root", "stdin", "env", "seed", "pillars",
        "agent_id", "max_output_bytes", "unsafe_allow_heavy",
        "budget_wall_ms", "budget_ram_mb"
    };
    for (size_t i = 0U; i < sizeof(fwd_keys) / sizeof(fwd_keys[0]); i++) {
        yyjson_val *fv = yyjson_obj_get(qroot, fwd_keys[i]);
        if (fv && !yyjson_is_null(fv)) {
            yyjson_mut_val *cp = yyjson_val_mut_copy(sdoc, fv);
            if (cp) yyjson_mut_obj_add_val(sdoc, sroot, fwd_keys[i], cp);
        }
    }

    size_t slen = 0U;
    char *sjson = yyjson_mut_write(sdoc, 0, &slen);
    yyjson_mut_doc_free(sdoc);
    if (!sjson || slen > (size_t)FRDIPC_MAX_PAYLOAD) {
        free(sjson);
        ow_send_job_query_error(ow, c, hdr, "env/ipc-payload-too-large", 6,
                                "Failed to serialize async job submission.");
        return;
    }

    frdc_ipc_frame_t sub_hdr = *hdr;
    sub_hdr.msg_type = FRDIPC_MSG_EXEC_REQ;
    sub_hdr.flags = (uint16_t)(hdr->flags | FRDIPC_FLAG_DETACHED);
    sub_hdr.deadline_ms = 0U;
    sub_hdr.payload_len = (uint32_t)slen;
    ow_handle_compute_req(ow, c, c_idx, &sub_hdr, (const uint8_t *)sjson, now);
    free(sjson);
}

static void ow_handle_job_query_cancel(
    ow_broker_t *ow,
    ow_client_t *c,
    const frdc_ipc_frame_t *hdr,
    const char *job_id,
    const char *reason)
{
    ow_async_job_t *aj = ow_jobs_find(&ow->jobs, job_id);
    if (!aj) {
        ow_send_job_query_error(ow, c, hdr, "usage/job-not-found", 2,
                                "Async job not found.");
        return;
    }

    int cancelled = 0;
    const char *eff_reason = (reason && reason[0] != '\0') ? reason : "cancelled";
    if (!ow_ajob_is_terminal(aj->state)) {
        /* 1. Remove from queued DRR lanes if still queued */
        for (int a = 0; a < OW_MAX_AGENTS && !cancelled; a++) {
            if (!ow->agents[a].used) continue;
            for (int l = 0; l < 3 && !cancelled; l++) {
                for (ow_job_t *j = ow->agents[a].q_head[l]; j != NULL; j = j->q_next) {
                    if (j->async_job_id[0] != '\0' && strcmp(j->async_job_id, job_id) == 0) {
                        ow_agent_unlink_queued(ow, j);
                        ow_job_free(j);
                        cancelled = 1;
                        break;
                    }
                }
            }
        }
        /* 2. Forward MSG_CANCEL_REQ to worker if running */
        if (!cancelled) {
            for (ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
                if (j->async_job_id[0] != '\0' && strcmp(j->async_job_id, job_id) == 0) {
                    j->cancelled = 1;
                    if (j->worker_idx >= 0 && j->worker_idx < FRDC_OW_MAX_WORKERS) {
                        ow_worker_send_cancel(ow, &ow->workers[j->worker_idx],
                                              j->dispatch_id, eff_reason);
                    }
                    cancelled = 1;
                    break;
                }
            }
        }
        ow_jobs_mark_terminal(
            &ow->jobs, job_id, OW_AJOB_CANCELLED, 130,
            "env/cancelled", eff_reason, NULL, 0U);
        cancelled = 1;
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_strcpy(doc, root, "job_id", aj->job_id);
    yyjson_mut_obj_add_str(doc, root, "state", ow_ajob_state_name(aj->state));
    yyjson_mut_obj_add_bool(doc, root, "cancelled", cancelled != 0);
    yyjson_mut_obj_add_strcpy(doc, root, "op", aj->op);
    yyjson_mut_obj_add_int(doc, root, "exit_code", aj->exit_code);
    yyjson_mut_obj_add_strcpy(doc, root, "error_code", aj->error_code);
    ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_JOB_STATE, 0U, hdr->stream_id, doc);
    yyjson_mut_doc_free(doc);
}

static void ow_handle_job_query(
    ow_broker_t *ow,
    ow_client_t *c,
    int c_idx,
    const frdc_ipc_frame_t *hdr,
    const uint8_t *payload,
    uint64_t now)
{
    yyjson_doc *qdoc = (payload && hdr->payload_len > 0U)
        ? yyjson_read((const char *)payload, (size_t)hdr->payload_len, 0)
        : NULL;
    yyjson_val *qroot = qdoc ? yyjson_doc_get_root(qdoc) : NULL;

    yyjson_val *v_act = (qroot && yyjson_is_obj(qroot)) ? yyjson_obj_get(qroot, "action") : NULL;
    if (v_act && yyjson_is_str(v_act)) {
        const char *action = yyjson_get_str(v_act);
        if (strcmp(action, "submit") == 0) {
            ow_handle_job_query_submit(ow, c, c_idx, hdr, qroot, now);
        } else if (strcmp(action, "status") == 0) {
            yyjson_val *vid = yyjson_obj_get(qroot, "job_id");
            if (!vid || !yyjson_is_str(vid)) vid = yyjson_obj_get(qroot, "id");
            const char *jid = (vid && yyjson_is_str(vid)) ? yyjson_get_str(vid) : "";
            yyjson_mut_doc *doc = ow_jobs_build_status_doc(&ow->jobs, jid);
            if (doc) {
                ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_JOB_STATE, 0U, hdr->stream_id, doc);
                yyjson_mut_doc_free(doc);
            }
        } else if (strcmp(action, "result") == 0) {
            yyjson_val *vid = yyjson_obj_get(qroot, "job_id");
            if (!vid || !yyjson_is_str(vid)) vid = yyjson_obj_get(qroot, "id");
            const char *jid = (vid && yyjson_is_str(vid)) ? yyjson_get_str(vid) : "";
            yyjson_mut_doc *doc = ow_jobs_build_result_doc(&ow->jobs, jid);
            if (doc) {
                ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_JOB_STATE, 0U, hdr->stream_id, doc);
                yyjson_mut_doc_free(doc);
            }
        } else if (strcmp(action, "cancel") == 0) {
            yyjson_val *vid = yyjson_obj_get(qroot, "job_id");
            if (!vid || !yyjson_is_str(vid)) vid = yyjson_obj_get(qroot, "id");
            const char *jid = (vid && yyjson_is_str(vid)) ? yyjson_get_str(vid) : "";
            yyjson_val *vr = yyjson_obj_get(qroot, "reason");
            const char *reason = (vr && yyjson_is_str(vr)) ? yyjson_get_str(vr) : "cancelled";
            ow_handle_job_query_cancel(ow, c, hdr, jid, reason);
        } else if (strcmp(action, "list") == 0) {
            yyjson_val *vs = yyjson_obj_get(qroot, "status");
            if (!vs || !yyjson_is_str(vs)) vs = yyjson_obj_get(qroot, "state");
            const char *st_f = (vs && yyjson_is_str(vs)) ? yyjson_get_str(vs) : NULL;
            yyjson_val *va = yyjson_obj_get(qroot, "agent_id");
            const char *ag_f = (va && yyjson_is_str(va)) ? yyjson_get_str(va) : NULL;
            yyjson_val *vl = yyjson_obj_get(qroot, "limit");
            int lim = (vl && yyjson_is_int(vl)) ? yyjson_get_int(vl) : 100;
            yyjson_mut_doc *doc = ow_jobs_build_list_doc(&ow->jobs, st_f, ag_f, lim);
            if (doc) {
                ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_JOB_STATE, 0U, hdr->stream_id, doc);
                yyjson_mut_doc_free(doc);
            }
        } else if (strcmp(action, "wait") == 0) {
            const char *ids[OW_JOB_MAX_WAIT_IDS];
            size_t n_ids = 0U;
            yyjson_val *vids = yyjson_obj_get(qroot, "job_ids");
            if (vids && yyjson_is_arr(vids)) {
                size_t idx = 0U, max = 0U;
                yyjson_val *el = NULL;
                yyjson_arr_foreach(vids, idx, max, el) {
                    if (n_ids >= (size_t)OW_JOB_MAX_WAIT_IDS) break;
                    if (el && yyjson_is_str(el) && yyjson_get_len(el) > 0U) {
                        ids[n_ids++] = yyjson_get_str(el);
                    }
                }
            }
            if (n_ids == 0U) {
                yyjson_val *vid = yyjson_obj_get(qroot, "job_id");
                if (!vid || !yyjson_is_str(vid)) vid = yyjson_obj_get(qroot, "id");
                if (vid && yyjson_is_str(vid) && yyjson_get_len(vid) > 0U) {
                    ids[n_ids++] = yyjson_get_str(vid);
                }
            }
            if (n_ids == 0U) {
                ow_send_job_query_error(
                    ow, c, hdr, "usage/missing-required", 2,
                    "Job wait requires at least one job ID in 'job_ids' or 'job_id'.");
                if (qdoc) yyjson_doc_free(qdoc);
                return;
            }
            int mode_any = 0;
            yyjson_val *vm = yyjson_obj_get(qroot, "mode");
            if (vm && yyjson_is_str(vm) && ow_str_ieq(yyjson_get_str(vm), "any")) {
                mode_any = 1;
            }
            uint64_t timeout_ms = 30000ULL;
            yyjson_val *vt = yyjson_obj_get(qroot, "timeout_ms");
            if (vt && yyjson_is_int(vt)) {
                int64_t tv = yyjson_get_sint(vt);
                if (tv < 0) tv = 0;
                if (tv > 3600000LL) tv = 3600000LL;
                timeout_ms = (uint64_t)tv;
            }
            int emit_res = 0;
            yyjson_val *ve = yyjson_obj_get(qroot, "emit_result");
            if (ve && yyjson_is_bool(ve) && yyjson_get_bool(ve)) emit_res = 1;

            if (ow_jobs_register_waiter(
                    &ow->jobs, c_idx, c->gen, hdr->version, hdr->stream_id,
                    ids, n_ids, mode_any, emit_res, timeout_ms, now) != 0) {
                ow_send_rejected(
                    ow, c, hdr->version, hdr->stream_id, "job.wait",
                    "env/queue-full",
                    "Too many concurrent job waiters parked on Overwatch.",
                    "Retry after backoff.", 250, 1);
            }
        } else {
            ow_send_job_query_error(ow, c, hdr, "usage/invalid-choice", 2,
                                    "Unknown job query action.");
        }
        if (qdoc) yyjson_doc_free(qdoc);
        return;
    }

    uint64_t target_sid = hdr->stream_id;
    if (qroot && yyjson_is_obj(qroot)) {
        yyjson_val *vs = yyjson_obj_get(qroot, "stream_id");
        if (vs && yyjson_is_uint(vs)) target_sid = yyjson_get_uint(vs);
    }
    if (qdoc) yyjson_doc_free(qdoc);

    const char *state_str = "not_found";
    const char *op_str = "";
    int exit_code = 0;

    for (ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
        if (j->client_stream_id == target_sid || j->dispatch_id == target_sid) {
            state_str = "running";
            op_str = j->op_id;
            break;
        }
    }
    if (strcmp(state_str, "not_found") == 0) {
        for (int a = 0; a < OW_MAX_AGENTS && strcmp(state_str, "not_found") == 0; a++) {
            if (!ow->agents[a].used) continue;
            for (int l = 0; l < 3; l++) {
                for (ow_job_t *j = ow->agents[a].q_head[l]; j != NULL; j = j->q_next) {
                    if (j->client_stream_id == target_sid) {
                        state_str = "queued";
                        op_str = j->op_id;
                        break;
                    }
                }
            }
        }
    }
    if (strcmp(state_str, "not_found") == 0) {
        for (size_t i = 0U; i < OW_COMPLETED_RING_CAP; i++) {
            const ow_completed_rec_t *r = &ow->completed_ring[i];
            if (r->finished_ms > 0ULL && r->client_stream_id == target_sid) {
                state_str = r->ok ? "done" : "failed";
                op_str = r->op_id;
                exit_code = r->exit_code;
                break;
            }
        }
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_uint(doc, root, "stream_id", target_sid);
    yyjson_mut_obj_add_str(doc, root, "state", state_str);
    yyjson_mut_obj_add_str(doc, root, "op", op_str);
    yyjson_mut_obj_add_int(doc, root, "exit_code", exit_code);
    ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_JOB_STATE, 0U, hdr->stream_id, doc);
    yyjson_mut_doc_free(doc);
}

/* -------------------------------------------------------------------------
 * Client connection table & incoming request admission
 * ------------------------------------------------------------------------- */

static void ow_client_close(ow_broker_t *ow, int c_idx) {
    if (c_idx < 0 || c_idx >= OW_MAX_CLIENTS) return;
    ow_client_t *c = &ow->clients[c_idx];
    if (!c->active) return;

    uint32_t old_gen = c->gen;
    ow_jobs_cancel_client_waiters(&ow->jobs, c_idx, old_gen);
    frdc_sys_conn_close(ow->loop, c->handle);
    ow_buf_free(&c->rx);
    ow_buf_free(&c->tx);
    memset(c, 0, sizeof(*c));
    if (ow->client_count > 0) ow->client_count--;

    /* Immediately cancel non-detached queued & in-flight requests owned by this client */
    for (int a = 0; a < OW_MAX_AGENTS; a++) {
        if (!ow->agents[a].used) continue;
        for (int l = 0; l < 3; l++) {
            ow_job_t *j = ow->agents[a].q_head[l];
            while (j != NULL) {
                ow_job_t *next = j->q_next;
                if (j->client_idx == c_idx && j->client_gen == old_gen) {
                    if (j->detached) {
                        j->client_idx = -1;
                    } else {
                        ow_agent_unlink_queued(ow, j);
                        ow_job_free(j);
                    }
                }
                j = next;
            }
        }
    }

    for (ow_job_t *j = ow->inflight_head; j != NULL; j = j->all_next) {
        if (j->client_idx == c_idx && j->client_gen == old_gen) {
            j->client_idx = -1;
            if (!j->detached) {
                j->cancelled = 1;
                if (j->worker_idx >= 0 && j->worker_idx < FRDC_OW_MAX_WORKERS) {
                    ow_worker_send_cancel(ow, &ow->workers[j->worker_idx],
                                          j->dispatch_id, "client_disconnected");
                }
            }
        }
    }
}

static void ow_client_accept(ow_broker_t *ow, intptr_t handle, uint64_t now) {
    if (ow->shutting_down) {
        frdc_sys_conn_close(ow->loop, handle);
        return;
    }
    int slot = -1;
    for (int i = 0; i < OW_MAX_CLIENTS; i++) {
        if (!ow->clients[i].active) {
            slot = i;
            break;
        }
    }
    if (slot < 0) {
        frdc_sys_conn_close(ow->loop, handle);
        return;
    }

    ow_client_t *c = &ow->clients[slot];
    memset(c, 0, sizeof(*c));
    ow_buf_init(&c->rx);
    ow_buf_init(&c->tx);
    c->active = 1;
    c->gen = ow_next_gen(ow);
    c->tag = ow_make_client_tag(slot, c->gen);
    c->handle = handle;
    c->wire_version = (uint8_t)FRDIPC_VERSION;
    c->connected_ms = now;

    if (frdc_sys_loop_add_conn(ow->loop, handle, c->tag) != 0) {
        frdc_sys_conn_close(ow->loop, handle);
        memset(c, 0, sizeof(*c));
        return;
    }
    ow->client_count++;
}

static void ow_handle_compute_req(
    ow_broker_t *ow,
    ow_client_t *c,
    int c_idx,
    const frdc_ipc_frame_t *hdr,
    const uint8_t *payload,
    uint64_t now)
{
    ow_class_info_t cls;
    ow_classify_request(ow, hdr->msg_type, hdr->flags, payload, hdr->payload_len, &cls);

    if (ow->shutting_down) {
        free(cls.mcp_rpc_id_json);
        ow_send_rejected(
            ow, c, hdr->version, hdr->stream_id, cls.op_id,
            "env/daemon-stopping",
            "Overwatch broker is shutting down.",
            "Retry once Overwatch restarts.", 250, 1);
        return;
    }

    /* T2+ memory pressure shedding: reject new L2/L3 while keeping L0/L1 open */
    if (ow->mem_tier >= OW_TIER_T2 && cls.lane != OW_LANE_L1) {
        free(cls.mcp_rpc_id_json);
        ow_send_rejected(
            ow, c, hdr->version, hdr->stream_id, cls.op_id,
            "env/memory-pressure",
            "Overwatch is under memory pressure; heavy and standard lanes are temporarily shedding load.",
            "Retry after backoff or reduce concurrent workload.", 500, 1);
        return;
    }

    int l = (int)cls.lane;
    if (ow->total_queued >= OW_QUEUE_CAP_TOTAL ||
        ow->queued_by_lane[l] >= OW_LANE_CAPS[l] ||
        (size_t)hdr->payload_len > OW_MAX_BUFFERED_BYTES ||
        ow->buffered_bytes > OW_MAX_BUFFERED_BYTES - (size_t)hdr->payload_len) {
        free(cls.mcp_rpc_id_json);
        ow_send_rejected(
            ow, c, hdr->version, hdr->stream_id, cls.op_id,
            "env/queue-full",
            "Overwatch request queue is full.",
            "Retry after backoff or reduce concurrent requests.", 250, 1);
        return;
    }

    int agent_idx = ow_agent_get_or_create(ow, cls.agent_id);
    const char *budget_msg = NULL;
    if (!ow_check_agent_budget(ow, agent_idx, &cls, now, &budget_msg)) {
        free(cls.mcp_rpc_id_json);
        ow_send_rejected(
            ow, c, hdr->version, hdr->stream_id, cls.op_id,
            "env/budget-exceeded",
            budget_msg ? budget_msg : "Agent resource budget exceeded.",
            "Increase --budget-wall-ms / --budget-ram-mb or use a fresh agent session.", 0, 0);
        return;
    }

    int contending = ow_count_contending_agents(ow);
    if (ow->agents[agent_idx].active_count == 0 && ow->agents[agent_idx].queued_total == 0) {
        contending++;
    }
    if (contending >= 2) {
        int lane_share = (OW_LANE_CAPS[l] * 40) / 100;
        int total_share = (OW_QUEUE_CAP_TOTAL * 40) / 100;
        if (lane_share < 1) lane_share = 1;
        if (total_share < 1) total_share = 1;
        if (ow->agents[agent_idx].queued_by_lane[l] >= lane_share ||
            ow->agents[agent_idx].queued_total >= total_share) {
            free(cls.mcp_rpc_id_json);
            ow_send_rejected(
                ow, c, hdr->version, hdr->stream_id, cls.op_id,
                "env/agent-quota-exceeded",
                "Agent queue quota (40% shared pool limit) exceeded.",
                "Wait for in-flight requests from this agent to finish before retrying.", 200, 1);
            return;
        }
    }

    ow_job_t *job = (ow_job_t *)calloc(1U, sizeof(ow_job_t));
    if (!job) {
        free(cls.mcp_rpc_id_json);
        ow_send_rejected(
            ow, c, hdr->version, hdr->stream_id, cls.op_id,
            "env/memory-pressure",
            "Overwatch could not allocate request queue entry.",
            "Retry after backoff.", 500, 1);
        return;
    }

    if (hdr->payload_len > 0U) {
        job->payload = (uint8_t *)malloc((size_t)hdr->payload_len);
        if (!job->payload) {
            free(cls.mcp_rpc_id_json);
            free(job);
            ow_send_rejected(
                ow, c, hdr->version, hdr->stream_id, cls.op_id,
                "env/memory-pressure",
                "Overwatch could not buffer request payload.",
                "Retry after backoff.", 500, 1);
            return;
        }
        memcpy(job->payload, payload, (size_t)hdr->payload_len);
        job->payload_len = hdr->payload_len;
    }

    int is_detached = ((hdr->flags & FRDIPC_FLAG_DETACHED) != 0U) ? 1 : 0;

    job->client_stream_id = hdr->stream_id;
    job->client_req_id = hdr->req_id;
    job->deadline_ms = is_detached ? 0U : hdr->deadline_ms;
    job->flags = hdr->flags;
    job->client_wire_version = hdr->version;
    job->req_msg_type = hdr->msg_type;
    job->lane = cls.lane;
    job->client_idx = is_detached ? -1 : c_idx;
    job->client_gen = c->gen;
    job->agent_idx = agent_idx;
    job->worker_idx = -1;
    job->drr_cost = cls.drr_cost;
    job->detached = is_detached;
    job->has_affinity = cls.has_affinity;
    job->affinity_hash = cls.affinity_hash;
    job->enqueued_ms = now;
    snprintf(job->op_id, sizeof(job->op_id), "%s", cls.op_id);
    job->mcp_rpc_id_json = cls.mcp_rpc_id_json;

    if (is_detached) {
        ow_async_job_t *aj = ow_jobs_create(
            &ow->jobs, cls.agent_id, (int)cls.lane + 1, cls.op_id,
            ow->total_queued + 1, 0, 0ULL);
        if (!aj) {
            ow_job_free(job);
            ow_send_rejected(
                ow, c, hdr->version, hdr->stream_id, cls.op_id,
                "env/queue-full",
                "Overwatch async job table is full (max 1024 active jobs).",
                "Wait for active jobs to complete or cancel stale jobs.", 250, 1);
            return;
        }
        snprintf(job->async_job_id, sizeof(job->async_job_id), "%s", aj->job_id);
        ow_agent_enqueue_tail(ow, job);
        yyjson_mut_doc *adoc = ow_jobs_build_accepted_doc(aj);
        if (adoc) {
            yyjson_mut_val *aroot = yyjson_mut_doc_get_root(adoc);
            if (aroot && yyjson_mut_is_obj(aroot)) {
                const char *cli_v = (ow->pack && ow->pack->cli_version) ? ow->pack->cli_version : FRDC_CLI_VERSION;
                const char *mems_v = (ow->pack && ow->pack->mems_version) ? ow->pack->mems_version : FRDC_MEMS_VERSION;
                const char *jl_v = (ow->pack && ow->pack->julia_version) ? ow->pack->julia_version : FRDC_JULIA_VERSION;
                yyjson_mut_obj_add_str(adoc, aroot, "cli_version", cli_v);
                yyjson_mut_obj_add_str(adoc, aroot, "mems_version", mems_v);
                yyjson_mut_obj_add_str(adoc, aroot, "julia_version", jl_v);
            }
            ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_JOB_ACCEPTED,
                                0U, hdr->stream_id, adoc);
            yyjson_mut_doc_free(adoc);
        }
        ow_dispatch_queues(ow, now);
        return;
    }

    c->has_submitted_work = 1;
    ow_agent_enqueue_tail(ow, job);
    ow_dispatch_queues(ow, now);
}

static void ow_handle_client_frame(
    ow_broker_t *ow,
    ow_client_t *c,
    int c_idx,
    const frdc_ipc_frame_t *hdr,
    const uint8_t *payload,
    uint64_t now)
{
    c->wire_version = hdr->version;
    ow->last_activity_ms = now;

    switch (hdr->msg_type) {
        case FRDIPC_MSG_HELLO:
            ow_handle_hello(ow, c, hdr);
            break;
        case FRDIPC_MSG_PING:
            ow_handle_ping(ow, c, hdr);
            break;
        case FRDIPC_MSG_SHUTDOWN: {
            yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
            if (doc) {
                yyjson_mut_val *root = yyjson_mut_obj(doc);
                yyjson_mut_doc_set_root(doc, root);
                yyjson_mut_obj_add_bool(doc, root, "ok", true);
                yyjson_mut_obj_add_bool(doc, root, "stopping", true);
                yyjson_mut_obj_add_uint(doc, root, "pid", ow->self_pid);
                ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_PONG, 0U, hdr->stream_id, doc);
                yyjson_mut_doc_free(doc);
            }
            c->closing = 1;
            ow_begin_shutdown(ow, now);
            break;
        }
        case FRDIPC_MSG_CANCEL_REQ:
            ow_handle_cancel(ow, c, c_idx, hdr, payload);
            break;
        case FRDIPC_MSG_JOB_QUERY:
            ow_handle_job_query(ow, c, c_idx, hdr, payload, now);
            break;
        case FRDIPC_MSG_EXEC_REQ:
        case FRDIPC_MSG_MCP_CALL:
            ow_handle_compute_req(ow, c, c_idx, hdr, payload, now);
            break;
        default: {
            yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
            if (doc) {
                yyjson_mut_val *root = yyjson_mut_obj(doc);
                yyjson_mut_doc_set_root(doc, root);
                char msg[96];
                snprintf(msg, sizeof(msg), "Unsupported FRDIPC message type 0x%02x",
                         (unsigned int)hdr->msg_type);
                yyjson_mut_obj_add_bool(doc, root, "ok", false);
                yyjson_mut_obj_add_str(doc, root, "error", msg);
                ow_client_send_json(ow, c, hdr->version, FRDIPC_MSG_PONG, 0U, hdr->stream_id, doc);
                yyjson_mut_doc_free(doc);
            }
            break;
        }
    }
}

static void ow_client_on_read(
    ow_broker_t *ow,
    int c_idx,
    const frdc_ow_event_t *ev,
    uint64_t now)
{
    ow_client_t *c = &ow->clients[c_idx];
    if (!c->active || c->broken) return;

    if (ev->data && ev->len > 0U) {
        if (ow_buf_append(&c->rx, ev->data, ev->len, OW_MAX_RX_BYTES) != 0) {
            ow_client_close(ow, c_idx);
            return;
        }
    } else {
        uint8_t tmp[OW_READ_CHUNK_BYTES];
        size_t total_read = 0U;
        while (total_read < OW_READ_TICK_BUDGET) {
            int64_t nr = 0;
            int rc = frdc_sys_conn_read(c->handle, tmp, sizeof(tmp), &nr);
            if (rc < 0) {
                c->broken = 1;
                break;
            }
            if (nr <= 0) break;
            if (ow_buf_append(&c->rx, tmp, (size_t)nr, OW_MAX_RX_BYTES) != 0) {
                c->broken = 1;
                break;
            }
            total_read += (size_t)nr;
            if ((size_t)nr < sizeof(tmp)) break;
        }
    }

    for (;;) {
        frdc_ipc_frame_t hdr;
        const uint8_t *payload = NULL;
        size_t consumed = 0U;
        int dr = ow_try_decode_frame(&c->rx, &hdr, &payload, &consumed);
        if (dr < 0) {
            c->broken = 1;
            break;
        }
        if (dr == 0) break;
        ow_handle_client_frame(ow, c, c_idx, &hdr, payload, now);
        if (!c->active || c->broken) break;
        ow_buf_consume(&c->rx, consumed);
        if (c->closing) break;
    }

    if (c->broken) {
        ow_client_close(ow, c_idx);
    }
}

/* -------------------------------------------------------------------------
 * 250 ms Supervision Tick & 5-Tier Hysteretic RAM State Machine (T0..T4)
 * ------------------------------------------------------------------------- */

static void ow_begin_shutdown(ow_broker_t *ow, uint64_t now) {
    if (ow->shutting_down) return;
    ow->shutting_down = 1;
    ow->shutdown_start_ms = now;

    /* Drop all queued jobs cleanly */
    for (int a = 0; a < OW_MAX_AGENTS; a++) {
        if (!ow->agents[a].used) continue;
        for (int l = 0; l < 3; l++) {
            ow_job_t *j = ow->agents[a].q_head[l];
            while (j != NULL) {
                ow_job_t *next = j->q_next;
                ow_agent_unlink_queued(ow, j);
                ow_job_free(j);
                j = next;
            }
        }
    }

    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        w->respawn_pending = 0;
        if (w->state == OW_WORKER_READY || w->state == OW_WORKER_STARTING ||
            w->state == OW_WORKER_DRAINING) {
            if (w->ipc_connected) {
                ow_worker_send_shutdown(ow, w);
            } else if (w->sys.alive) {
                frdc_sys_worker_kill(&w->sys, 0);
            }
        }
    }
}

static int ow_pick_oom_victim(const ow_broker_t *ow) {
    int best = -1;
    int best_has_l3 = -1;
    uint64_t best_rss = 0ULL;

    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        const ow_worker_t *w = &ow->workers[i];
        if (w->state != OW_WORKER_READY && w->state != OW_WORKER_DRAINING &&
            w->state != OW_WORKER_STARTING) {
            continue;
        }
        int has_l3 = (w->active_by_lane[OW_LANE_L3] > 0) ? 1 : 0;
        if (best < 0 ||
            has_l3 > best_has_l3 ||
            (has_l3 == best_has_l3 && w->rss_mb > best_rss)) {
            best = i;
            best_has_l3 = has_l3;
            best_rss = w->rss_mb;
        }
    }
    return best;
}

static void ow_supervision_tick(ow_broker_t *ow, uint64_t now) {
    ow->last_tick_ms = now;
    if (ow->shutting_down) return;

    /* 1. Reap dead workers missing exit events & process scheduled respawns */
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        if (w->state == OW_WORKER_DEAD && !w->sys_closed &&
            now >= w->dead_since_ms && (now - w->dead_since_ms) >= OW_DEAD_REAP_GRACE_MS) {
            if (w->sys.alive) frdc_sys_worker_kill(&w->sys, 1);
            frdc_sys_worker_close(ow->loop, &w->sys);
            w->sys_closed = 1;
        }
        if (w->respawn_pending && now >= w->respawn_at_ms) {
            w->respawn_pending = 0;
            (void)ow_spawn_worker_slot(ow, i, now);
        }
        if (w->state == OW_WORKER_READY && w->respawn_backoff_ms > 0ULL &&
            now >= w->ready_ms && (now - w->ready_ms) >= OW_WORKER_BACKOFF_RESET_MS) {
            w->respawn_backoff_ms = 0ULL;
        }
    }

    /* 2. Poll worker RSS (accurate every 2 s or >= 70% budget) & host memory pressure */
    uint64_t host_used_mb = 0ULL;
    uint64_t host_limit_mb = 0ULL;
    frdc_mem_pressure_t host_pressure = frdc_sys_host_mem_pressure(&host_used_mb, &host_limit_mb);

    uint64_t total_rss_mb = 0ULL;
    double max_worker_ratio = 0.0;
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        if (w->state != OW_WORKER_STARTING && w->state != OW_WORKER_READY &&
            w->state != OW_WORKER_DRAINING) {
            continue;
        }
        double prev_wr = ow_worker_rss_ratio(ow, w);
        int want_accurate = (prev_wr >= 0.70 ||
                             now < w->last_accurate_rss_ms ||
                             (now - w->last_accurate_rss_ms) >= OW_ACCURATE_RSS_MS) ? 1 : 0;
        uint64_t rss = frdc_sys_worker_rss_mb(&w->sys, want_accurate);
        if (rss > 0ULL) w->rss_mb = rss;
        if (want_accurate) w->last_accurate_rss_ms = now;

        total_rss_mb += w->rss_mb;
        double wr = ow_worker_rss_ratio(ow, w);
        if (wr > max_worker_ratio) max_worker_ratio = wr;
    }

    double pool_ratio = (ow->plan.pool_budget_mb > 0ULL)
        ? ((double)total_rss_mb / (double)ow->plan.pool_budget_mb)
        : 0.0;
    double eff_ratio = (pool_ratio > max_worker_ratio) ? pool_ratio : max_worker_ratio;

    /* 3. Compute raw target tier with downward hysteresis band */
    double down_margin = 0.05;
    ow_mem_tier_t raw_tier = OW_TIER_T0;
    if (eff_ratio >= 0.95 || (host_pressure == FRDC_MEM_PRESSURE_CRIT && eff_ratio >= 0.85)) {
        raw_tier = OW_TIER_T4;
    } else if (eff_ratio >= 0.88 || host_pressure == FRDC_MEM_PRESSURE_CRIT) {
        raw_tier = OW_TIER_T3;
    } else if (eff_ratio >= 0.80 || (host_pressure == FRDC_MEM_PRESSURE_WARN && eff_ratio >= 0.72)) {
        raw_tier = OW_TIER_T2;
    } else if (eff_ratio >= 0.70 || host_pressure == FRDC_MEM_PRESSURE_WARN) {
        raw_tier = OW_TIER_T1;
    } else {
        raw_tier = OW_TIER_T0;
    }

    /* Hold current tier if only marginally below threshold (anti-flapping band) */
    if (raw_tier < ow->mem_tier) {
        if (ow->mem_tier == OW_TIER_T1 && eff_ratio >= (0.70 - down_margin)) raw_tier = OW_TIER_T1;
        else if (ow->mem_tier == OW_TIER_T2 && eff_ratio >= (0.80 - down_margin)) raw_tier = OW_TIER_T2;
        else if (ow->mem_tier == OW_TIER_T3 && eff_ratio >= (0.88 - down_margin)) raw_tier = OW_TIER_T3;
    }

    /* 3 s dwell hysteresis (immediate T4 override if >= 100% hard limit) */
    if (raw_tier == ow->mem_tier) {
        ow->tier_candidate = raw_tier;
        ow->tier_candidate_since_ms = now;
    } else if (raw_tier == OW_TIER_T4 && eff_ratio >= 1.0) {
        ow->mem_tier = OW_TIER_T4;
        ow->tier_candidate = OW_TIER_T4;
        ow->tier_candidate_since_ms = now;
    } else {
        if (raw_tier != ow->tier_candidate) {
            ow->tier_candidate = raw_tier;
            ow->tier_candidate_since_ms = now;
        } else if (now >= ow->tier_candidate_since_ms &&
                   (now - ow->tier_candidate_since_ms) >= OW_TIER_DWELL_MS) {
            ow->mem_tier = raw_tier;
            ow->tier_candidate_since_ms = now;
        }
    }

    /* 4. Apply tier actions */
    if (ow->mem_tier == OW_TIER_T0) {
        ow->phi_mem = 1.0;
    } else if (ow->mem_tier == OW_TIER_T1) {
        ow->phi_mem = 0.75;
        for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
            ow_worker_t *w = &ow->workers[i];
            if (w->state == OW_WORKER_READY && w->ipc_connected &&
                (w->last_trim_ms == 0ULL || (now >= w->last_trim_ms &&
                 (now - w->last_trim_ms) >= OW_TRIM_T1_COOLDOWN_MS))) {
                w->last_trim_ms = now;
                ow_worker_send_control(ow, w, "trim_cache", 64, "incremental");
            }
        }
    } else if (ow->mem_tier == OW_TIER_T2) {
        ow->phi_mem = 0.50;
        for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
            ow_worker_t *w = &ow->workers[i];
            if (w->state == OW_WORKER_READY && w->ipc_connected &&
                (w->last_trim_ms == 0ULL || (now >= w->last_trim_ms &&
                 (now - w->last_trim_ms) >= OW_TRIM_T2_COOLDOWN_MS))) {
                w->last_trim_ms = now;
                ow_worker_send_control(ow, w, "trim_cache", 0, "full");
            }
        }
    } else if (ow->mem_tier == OW_TIER_T3) {
        ow->phi_mem = 0.50;
        int any_t3_draining = 0;
        int top_idx = -1;
        uint64_t top_rss = 0ULL;
        for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
            ow_worker_t *w = &ow->workers[i];
            if (w->state == OW_WORKER_DRAINING && !w->draining_for_scaledown) {
                any_t3_draining = 1;
            } else if (w->state == OW_WORKER_READY && w->rss_mb >= top_rss) {
                top_rss = w->rss_mb;
                top_idx = i;
            }
        }
        if (!any_t3_draining && top_idx >= 0) {
            ow_worker_t *w = &ow->workers[top_idx];
            w->state = OW_WORKER_DRAINING;
            w->drain_since_ms = now;
            w->t3_since_ms = now;
            w->draining_for_scaledown = 0;
            ow_affinity_evict_worker(ow, w->index);
            ow_worker_send_control(ow, w, "drain", 0, NULL);

            /* Pre-spawn replacement if multi-worker pool has a free slot */
            if (ow->plan.w_max >= 2) {
                for (int k = 0; k < ow->plan.w_max && k < FRDC_OW_MAX_WORKERS; k++) {
                    if (ow->workers[k].state == OW_WORKER_EMPTY ||
                        (ow->workers[k].state == OW_WORKER_DEAD && !ow->workers[k].respawn_pending)) {
                        (void)ow_spawn_worker_slot(ow, k, now);
                        break;
                    }
                }
            }
        }
    } else {
        /* OW_TIER_T4: emergency OOM victim kill + innocent L1/L2 requeue */
        ow->phi_mem = 0.50;
        int victim = ow_pick_oom_victim(ow);
        if (victim >= 0) {
            ow_worker_t *w = &ow->workers[victim];
            if (w->sys.alive) {
                frdc_sys_worker_kill(&w->sys, 1);
            }
            ow_handle_worker_ipc_close(ow, w, 1, now);
            ow->mem_tier = OW_TIER_T2;
            ow->tier_candidate = OW_TIER_T2;
            ow->tier_candidate_since_ms = now;
        }
    }

    /* Enforce <= 30 s grace period on draining workers */
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        if (w->state == OW_WORKER_DRAINING &&
            now >= w->drain_since_ms && (now - w->drain_since_ms) >= OW_DRAIN_GRACE_MS) {
            if (w->sys.alive) frdc_sys_worker_kill(&w->sys, 1);
            ow_handle_worker_ipc_close(ow, w, 0, now);
        }
    }

    /* 5. Periodic worker heartbeats (every 2 s) */
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        if ((w->state == OW_WORKER_READY || w->state == OW_WORKER_DRAINING) &&
            w->ipc_connected && !w->hb_pending &&
            now >= w->last_hb_sent_ms && (now - w->last_hb_sent_ms) >= OW_HB_INTERVAL_MS) {
            ow_worker_send_heartbeat(ow, w, now);
        }
    }

    /* 6. AIMD +1 clean-window recovery (5 s clean window at T0) */
    if (ow->mem_tier == OW_TIER_T0) {
        if (ow->window_had_high_rtt) {
            ow->window_had_high_rtt = 0;
            ow->clean_window_start_ms = now;
        } else if (ow->s_aimd < ow->plan.s_max &&
                   now >= ow->clean_window_start_ms &&
                   (now - ow->clean_window_start_ms) >= OW_AIMD_RECOVERY_MS) {
            ow->s_aimd++;
            ow->clean_window_start_ms = now;
        }
    } else {
        ow->clean_window_start_ms = now;
    }

    ow_recompute_s_eff(ow);

    /* 7. Elastic scale-up / scale-down & queue dispatch */
    if (ow->total_queued > 0) {
        ow_maybe_scale_up(ow, now);
        ow_dispatch_queues(ow, now);
    } else {
        ow_maybe_scale_down(ow, now);
    }

    /* 7b. Sync-to-async promotion & job waiter timeouts / WAL pruning */
    ow_promote_deadline_jobs(ow, now);
    ow_jobs_tick(&ow->jobs, now);

    /* 8. Idle TTL shutdown */
    if (ow->plan.idle_seconds > 0 &&
        ow->total_active == 0 &&
        ow->total_queued == 0 &&
        now >= ow->last_activity_ms &&
        (now - ow->last_activity_ms) >= ((uint64_t)ow->plan.idle_seconds * 1000ULL)) {
        ow_begin_shutdown(ow, now);
    }
}

/* -------------------------------------------------------------------------
 * CLI parsing & frdc_overwatch_main entry point
 * ------------------------------------------------------------------------- */

typedef struct {
    const char *socket_override;
    const char *engine_override;
    const char *profile_override;
    int         workers_override;
    int         threads_override;
    uint64_t    mem_limit_mb_override;
    int         idle_override;
} ow_cli_opts_t;

static const char *ow_split_opt(const char *tok, char *flag_buf, size_t cap) {
    const char *eq = strchr(tok, '=');
    if (!eq) {
        snprintf(flag_buf, cap, "%s", tok);
        return NULL;
    }
    size_t n = (size_t)(eq - tok);
    if (n >= cap) n = cap - 1U;
    memcpy(flag_buf, tok, n);
    flag_buf[n] = '\0';
    return eq + 1;
}

static void ow_parse_cli_args(int argc, char **argv, ow_cli_opts_t *opts) {
    memset(opts, 0, sizeof(*opts));
    opts->idle_override = -1;

    for (int i = 2; i < argc; i++) {
        const char *tok = argv[i];
        if (!tok || strncmp(tok, "--", 2) != 0) continue;

        char flag[64];
        const char *val = ow_split_opt(tok, flag, sizeof(flag));
        if (!val && i + 1 < argc && argv[i + 1] && strncmp(argv[i + 1], "--", 2) != 0) {
            val = argv[++i];
        }
        if (!val) continue;

        if (strcmp(flag, "--socket") == 0) {
            opts->socket_override = val;
        } else if (strcmp(flag, "--engine") == 0) {
            opts->engine_override = val;
        } else if (strcmp(flag, "--profile") == 0) {
            opts->profile_override = ow_str_ieq(val, "auto") ? NULL : val;
        } else if (strcmp(flag, "--workers") == 0) {
            int64_t iv = 0;
            if (ow_parse_i64_str(val, &iv) && iv > 0 && iv <= FRDC_OW_MAX_WORKERS) {
                opts->workers_override = (int)iv;
            }
        } else if (strcmp(flag, "--threads") == 0) {
            int64_t iv = 0;
            if (ow_parse_i64_str(val, &iv) && iv > 0 && iv <= 64) {
                opts->threads_override = (int)iv;
            }
        } else if (strcmp(flag, "--memory-limit-mb") == 0) {
            int64_t iv = 0;
            if (ow_parse_i64_str(val, &iv) && iv > 0) {
                opts->mem_limit_mb_override = (uint64_t)iv;
            }
        } else if (strcmp(flag, "--idle-seconds") == 0) {
            int64_t iv = 0;
            if (ow_parse_i64_str(val, &iv) && iv >= 0 && iv <= 86400000) {
                opts->idle_override = (int)iv;
            }
        }
    }
}

static int ow_shutdown_complete(const ow_broker_t *ow, uint64_t now) {
    if (!ow->shutting_down) return 0;
    if (now >= ow->shutdown_start_ms &&
        (now - ow->shutdown_start_ms) >= OW_SHUTDOWN_GRACE_MS) {
        return 1;
    }

    int any_worker_alive = 0;
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        const ow_worker_t *w = &ow->workers[i];
        if (w->state == OW_WORKER_STARTING || w->state == OW_WORKER_READY ||
            w->state == OW_WORKER_DRAINING || (!w->sys_closed && w->state == OW_WORKER_DEAD)) {
            any_worker_alive = 1;
            break;
        }
    }
    if (any_worker_alive) return 0;

    int any_client_tx = 0;
    for (int i = 0; i < OW_MAX_CLIENTS; i++) {
        if (ow->clients[i].active && ow->clients[i].tx.len > 0U) {
            any_client_tx = 1;
            break;
        }
    }
    if (any_client_tx) return 0;

    if (ow->client_count == 0) return 1;
    return (now >= ow->shutdown_start_ms &&
            (now - ow->shutdown_start_ms) >= OW_SHUTDOWN_FLUSH_MIN_MS) ? 1 : 0;
}

#ifdef _WIN32
static const wchar_t *ow_win_resolve_stable_cwd(wchar_t *buf, DWORD cap) {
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
#endif

int frdc_overwatch_main(
    const frdc_pack_t *pack,
    const char *engine_path,
    int argc,
    char **argv)
{
    ow_cli_opts_t opts;
    ow_parse_cli_args(argc, argv, &opts);

    ow_broker_t *ow = (ow_broker_t *)calloc(1U, sizeof(ow_broker_t));
    if (!ow) return 6;

    ow->clients = (ow_client_t *)calloc((size_t)OW_MAX_CLIENTS, sizeof(ow_client_t));
    if (!ow->clients) {
        free(ow);
        return 6;
    }

    ow->pack = pack;
    ow->self_pid = ow_self_pid();
    ow->started_ms = frdc_sys_now_ms();
    ow->last_activity_ms = ow->started_ms;
    ow->last_tick_ms = ow->started_ms;
    ow->clean_window_start_ms = ow->started_ms;
    ow->tier_candidate_since_ms = ow->started_ms;
    ow->prng_state = ow->started_ms ^ (ow->self_pid << 16) ^ 0xA5A5A5A55A5A5A5AULL;
    ow->next_gen = 1U;

    const char *eff_engine = (opts.engine_override && opts.engine_override[0] != '\0')
        ? opts.engine_override
        : engine_path;
    if (!eff_engine || eff_engine[0] == '\0') {
        fprintf(stderr, "Overwatch error: engine executable path could not be resolved.\n");
        free(ow->clients);
        free(ow);
        return 6;
    }
    snprintf(ow->engine_path, sizeof(ow->engine_path), "%s", eff_engine);

    if (frdc_resolve_socket_path(opts.socket_override, ow->sock_path, sizeof(ow->sock_path)) != 0) {
        fprintf(stderr, "Overwatch error: failed to resolve IPC socket path.\n");
        free(ow->clients);
        free(ow);
        return 6;
    }

    frdc_hw_info_t hw;
    memset(&hw, 0, sizeof(hw));
    frdc_hw_detect(&hw);
    frdc_compute_pool_plan(
        &hw,
        opts.profile_override,
        opts.workers_override,
        opts.threads_override,
        opts.mem_limit_mb_override,
        opts.idle_override,
        &ow->plan);

    ow->s_aimd = (ow->plan.s_max > 0) ? ow->plan.s_max : 1;
    ow->phi_mem = 1.0;
    ow_recompute_s_eff(ow);

    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow->workers[i].index = i;
        ow->workers[i].sys_closed = 1;
    }

    ow_op_table_build(ow);
    if (ow_jobs_init(&ow->jobs, ow_broker_job_send_cb, ow) != 0) {
        fprintf(stderr, "Overwatch error: failed to initialize async job manager.\n");
        free(ow->clients);
        free(ow);
        return 6;
    }

    char err_buf[256];
    err_buf[0] = '\0';
    ow->loop = frdc_sys_loop_create(ow->sock_path, err_buf, sizeof(err_buf));
    if (!ow->loop) {
        fprintf(stderr, "Overwatch error: failed to bind '%s': %s\n",
                ow->sock_path, err_buf[0] ? err_buf : "unknown error");
        ow_jobs_destroy(&ow->jobs);
        free(ow->clients);
        free(ow);
        return 6;
    }

    /* Detach Overwatch and all spawned workers from any transient caller CWD */
#ifdef _WIN32
    {
        wchar_t stable_cwd[FRDC_PATH_MAX];
        const wchar_t *cwd_target = ow_win_resolve_stable_cwd(stable_cwd, (DWORD)FRDC_PATH_MAX);
        if (cwd_target != NULL) {
            (void)SetCurrentDirectoryW(cwd_target);
        }
    }
#else
    if (chdir("/") != 0) {}
#endif

    /* Spawn initial w_min workers immediately */
    int init_workers = ow->plan.w_min;
    if (init_workers < 1) init_workers = 1;
    if (init_workers > FRDC_OW_MAX_WORKERS) init_workers = FRDC_OW_MAX_WORKERS;
    for (int i = 0; i < init_workers; i++) {
        (void)ow_spawn_worker_slot(ow, i, ow->started_ms);
    }

    frdc_ow_event_t events[OW_MAX_EVENTS];

    for (;;) {
        uint64_t now = frdc_sys_now_ms();
        if (ow_shutdown_complete(ow, now)) break;

        int wait_ms = ow->shutting_down ? 25 : (int)OW_TICK_INTERVAL_MS;
        if (!ow->shutting_down && now >= ow->last_tick_ms) {
            uint64_t elapsed = now - ow->last_tick_ms;
            if (elapsed >= OW_TICK_INTERVAL_MS) {
                wait_ms = 1;
            } else {
                wait_ms = (int)(OW_TICK_INTERVAL_MS - elapsed);
                if (wait_ms < 1) wait_ms = 1;
            }
            uint64_t next_dl = ow_next_promotion_deadline_ms(ow);
            uint64_t next_wd = ow_jobs_next_waiter_deadline_ms(&ow->jobs);
            if (next_wd > 0ULL && (next_dl == 0ULL || next_wd < next_dl)) {
                next_dl = next_wd;
            }
            if (next_dl > 0ULL) {
                if (next_dl <= now) {
                    wait_ms = 1;
                } else {
                    uint64_t rem = next_dl - now;
                    if (rem < (uint64_t)wait_ms) {
                        wait_ms = (rem < 1ULL) ? 1 : (int)rem;
                    }
                }
            }
        }

        int n_ev = frdc_sys_loop_wait(ow->loop, events, OW_MAX_EVENTS, wait_ms);
        now = frdc_sys_now_ms();

        for (int i = 0; i < n_ev; i++) {
            const frdc_ow_event_t *ev = &events[i];
            switch (ev->kind) {
                case FRDC_EV_SIGNAL:
                    ow_begin_shutdown(ow, now);
                    break;

                case FRDC_EV_CLIENT_ACCEPT:
                    ow_client_accept(ow, ev->handle, now);
                    break;

                case FRDC_EV_WORKER_ACCEPT:
                    if (ow_tag_is_worker(ev->tag)) {
                        int wi = ow_tag_index(ev->tag);
                        uint32_t wg = ow_tag_gen(ev->tag);
                        if (wi >= 0 && wi < FRDC_OW_MAX_WORKERS &&
                            ow->workers[wi].gen == wg &&
                            ow->workers[wi].state != OW_WORKER_EMPTY &&
                            ow->workers[wi].state != OW_WORKER_DEAD) {
                            ow_worker_t *w = &ow->workers[wi];
                            w->sys.listen_handle = (intptr_t)-1;
                            w->sys.ipc_handle = ev->handle;
                            w->ipc_connected = 1;
                            w->ipc_broken = 0;
                            if (frdc_sys_loop_add_conn(ow->loop, ev->handle, w->tag) != 0) {
                                ow_handle_worker_ipc_close(ow, w, 0, now);
                            }
                        } else {
                            frdc_sys_conn_close(ow->loop, ev->handle);
                        }
                    } else {
                        frdc_sys_conn_close(ow->loop, ev->handle);
                    }
                    break;

                case FRDC_EV_READ:
                    if (ow_tag_is_worker(ev->tag)) {
                        int wi = ow_tag_index(ev->tag);
                        uint32_t wg = ow_tag_gen(ev->tag);
                        if (wi >= 0 && wi < FRDC_OW_MAX_WORKERS && ow->workers[wi].gen == wg) {
                            ow_worker_on_read(ow, &ow->workers[wi], ev, now);
                        }
                    } else {
                        int ci = ow_tag_index(ev->tag);
                        uint32_t cg = ow_tag_gen(ev->tag);
                        if (ci >= 0 && ci < OW_MAX_CLIENTS &&
                            ow->clients[ci].active && ow->clients[ci].gen == cg) {
                            ow_client_on_read(ow, ci, ev, now);
                        }
                    }
                    break;

                case FRDC_EV_WRITE:
                    if (ow_tag_is_worker(ev->tag)) {
                        int wi = ow_tag_index(ev->tag);
                        uint32_t wg = ow_tag_gen(ev->tag);
                        if (wi >= 0 && wi < FRDC_OW_MAX_WORKERS && ow->workers[wi].gen == wg) {
                            ow_worker_flush_tx(ow, &ow->workers[wi]);
                            if (ow->workers[wi].ipc_broken) {
                                ow_handle_worker_ipc_close(ow, &ow->workers[wi], 0, now);
                            }
                        }
                    } else {
                        int ci = ow_tag_index(ev->tag);
                        uint32_t cg = ow_tag_gen(ev->tag);
                        if (ci >= 0 && ci < OW_MAX_CLIENTS &&
                            ow->clients[ci].active && ow->clients[ci].gen == cg) {
                            ow_client_flush_tx(ow, &ow->clients[ci]);
                            if (ow->clients[ci].broken) {
                                ow_client_close(ow, ci);
                            }
                        }
                    }
                    break;

                case FRDC_EV_CLOSE:
                    if (ow_tag_is_worker(ev->tag)) {
                        int wi = ow_tag_index(ev->tag);
                        uint32_t wg = ow_tag_gen(ev->tag);
                        if (wi >= 0 && wi < FRDC_OW_MAX_WORKERS && ow->workers[wi].gen == wg) {
                            ow_handle_worker_ipc_close(ow, &ow->workers[wi], 0, now);
                        }
                    } else {
                        int ci = ow_tag_index(ev->tag);
                        uint32_t cg = ow_tag_gen(ev->tag);
                        if (ci >= 0 && ci < OW_MAX_CLIENTS &&
                            ow->clients[ci].active && ow->clients[ci].gen == cg) {
                            ow_client_close(ow, ci);
                        }
                    }
                    break;

                case FRDC_EV_WORKER_EXIT:
                    if (ow_tag_is_worker(ev->tag)) {
                        int wi = ow_tag_index(ev->tag);
                        uint32_t wg = ow_tag_gen(ev->tag);
                        if (wi >= 0 && wi < FRDC_OW_MAX_WORKERS && ow->workers[wi].gen == wg) {
                            ow_handle_worker_exit(ow, &ow->workers[wi], now);
                        }
                    }
                    break;

                case FRDC_EV_NONE:
                default:
                    break;
            }
        }

        if (!ow->shutting_down) {
            ow_promote_deadline_jobs(ow, now);
            ow_jobs_tick(&ow->jobs, now);
        }

        if (now >= ow->last_tick_ms && (now - ow->last_tick_ms) >= OW_TICK_INTERVAL_MS) {
            ow_supervision_tick(ow, now);
        }
    }

    /* Final teardown: kill straggler workers, free all jobs, clients, and loop */
    for (int i = 0; i < FRDC_OW_MAX_WORKERS; i++) {
        ow_worker_t *w = &ow->workers[i];
        if (w->ipc_connected) {
            frdc_sys_conn_close(ow->loop, w->sys.ipc_handle);
            w->ipc_connected = 0;
        }
        if (!w->sys_closed) {
            if (w->sys.alive) {
                frdc_sys_worker_kill(&w->sys, 1);
            }
            frdc_sys_worker_close(ow->loop, &w->sys);
            w->sys_closed = 1;
        }
        ow_buf_free(&w->rx);
        ow_buf_free(&w->tx);
    }

    for (int i = 0; i < OW_MAX_CLIENTS; i++) {
        if (ow->clients[i].active) {
            ow_client_close(ow, i);
        }
    }

    for (int a = 0; a < OW_MAX_AGENTS; a++) {
        if (!ow->agents[a].used) continue;
        for (int l = 0; l < 3; l++) {
            ow_job_t *j = ow->agents[a].q_head[l];
            while (j != NULL) {
                ow_job_t *next = j->q_next;
                ow_agent_unlink_queued(ow, j);
                ow_job_free(j);
                j = next;
            }
        }
    }

    while (ow->inflight_head != NULL) {
        ow_job_t *j = ow->inflight_head;
        ow_inflight_unlink(ow, j);
        ow_job_free(j);
    }

    ow_jobs_destroy(&ow->jobs);
    frdc_sys_loop_destroy(ow->loop);
    free(ow->clients);
    free(ow);
    return 0;
}
