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
#  include <direct.h>
#else
#  include <fcntl.h>
#  include <poll.h>
#  include <signal.h>
#  include <sys/socket.h>
#  include <sys/stat.h>
#  include <sys/wait.h>
#  include <unistd.h>
#endif

#include "frdc_thin.h"
#include "search_sqlite.h"

#ifndef FRDC_CLI_VERSION
#  define FRDC_CLI_VERSION "2.1.1"
#endif
#ifndef FRDC_MEMS_VERSION
#  define FRDC_MEMS_VERSION "2.2.2"
#endif
#ifndef FRDC_JULIA_VERSION
#  define FRDC_JULIA_VERSION "1.13"
#endif

/* -------------------------------------------------------------------------
 * Multiplexed MCP reactor constants and core data structures
 * ------------------------------------------------------------------------- */

#define FRDC_MCP_MAX_INFLIGHT             128U
#define FRDC_MCP_DEFAULT_MAX_OUTPUT_BYTES 65536LL
#define FRDC_MCP_PROGRESS_MIN_INTERVAL_MS 250ULL
#define FRDC_MCP_CANCEL_FLUSH_TIMEOUT_MS  250.0
#define FRDC_MCP_MAX_RX_BYTES \
    ((size_t)FRDIPC_MAX_PAYLOAD + (size_t)FRDIPC_HEADER_SIZE + 4096U)
#define FRDC_MCP_MAX_TX_BYTES             (256U * 1024U * 1024U)
#define FRDC_MCP_WIN_IO_CHUNK             65536U

typedef struct {
    uint8_t *data;
    size_t   head;
    size_t   len;
    size_t   cap;
} mcp_buf_t;

typedef struct {
    bool     active;
    bool     detached;
    bool     has_id;
    bool     has_emitted_progress;
    uint32_t req_id;
    uint64_t stream_id;
    char    *jsonrpc_id;
    char    *progress_token;
    char    *progress_token_json;
    uint64_t last_progress_ms;
} mcp_slot_t;

typedef struct {
    int active;
#ifdef _WIN32
    HANDLE h_proc;
    HANDLE h_in_wr;
    HANDLE h_out_rd;
#else
    pid_t  pid;
    FILE  *to_child;
    FILE  *from_child;
#endif
} mcp_child_t;

typedef struct {
    const frdc_pack_t     *pack;
    const frdc_mcp_opts_t *opts;
    mcp_slot_t             slots[FRDC_MCP_MAX_INFLIGHT];
    size_t                 active_slots;
    uint32_t               next_req_id;
    uint64_t               next_stream_id;
    char                   client_agent_id[64];
    int64_t                max_output_bytes;
    int                    cancel_on_eof;
    char                   sock_path[FRDC_PATH_MAX];
    int                    has_sock_path;
    frdc_ipc_conn_t        ipc_conn;
    mcp_child_t            child;
    mcp_buf_t              ipc_tx;
    mcp_buf_t              ipc_rx;
    int                    stdin_eof;
    int                    stdout_broken;
    int                    cancelling_shutdown;
    double                 cancel_deadline_ms;
#ifdef _WIN32
    CRITICAL_SECTION       stdout_cs;
    int                    stdout_cs_init;
#else
    mcp_buf_t              stdin_rx;
    mcp_buf_t              stdout_tx;
    int                    stdin_discard_line;
#endif
} mcp_state_t;

/* -------------------------------------------------------------------------
 * Dynamic byte buffer helpers (compacting FIFO, zero-UB memcpy/memmove)
 * ------------------------------------------------------------------------- */

static void mcp_buf_init(mcp_buf_t *b) {
    memset(b, 0, sizeof(*b));
}

static void mcp_buf_free(mcp_buf_t *b) {
    if (!b) return;
    free(b->data);
    memset(b, 0, sizeof(*b));
}

static void mcp_buf_clear(mcp_buf_t *b) {
    if (!b) return;
    b->head = 0;
    b->len = 0;
}

static void mcp_buf_consume(mcp_buf_t *b, size_t n) {
    if (!b || n == 0) return;
    if (n >= b->len) {
        b->head = 0;
        b->len = 0;
        return;
    }
    b->head += n;
    b->len -= n;
    if (b->head >= 65536U && b->head >= b->cap / 2U) {
        if (b->len > 0) {
            memmove(b->data, b->data + b->head, b->len);
        }
        b->head = 0;
    }
}

static int mcp_buf_reserve(mcp_buf_t *b, size_t extra, size_t max_bytes) {
    if (!b) return -1;
    if (extra == 0) return 0;
    if (extra > max_bytes || b->len > max_bytes - extra) return -1;

    if (b->head + b->len + extra <= b->cap) {
        return 0;
    }
    if (b->head > 0) {
        if (b->len > 0) {
            memmove(b->data, b->data + b->head, b->len);
        }
        b->head = 0;
        if (b->len + extra <= b->cap) {
            return 0;
        }
    }

    size_t needed = b->len + extra;
    size_t ncap = (b->cap > 0) ? b->cap : 4096U;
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

static int mcp_buf_append(mcp_buf_t *b, const void *src, size_t n, size_t max_bytes) {
    if (!b) return -1;
    if (n == 0) return 0;
    if (!src) return -1;
    if (mcp_buf_reserve(b, n, max_bytes) != 0) return -1;
    memcpy(b->data + b->head + b->len, src, n);
    b->len += n;
    return 0;
}

/* -------------------------------------------------------------------------
 * Portable string, clock, and configuration helpers
 * ------------------------------------------------------------------------- */

static const char *mcp_mode_str(int mode) {
    if (mode == FRDC_MCP_MODE_MINIMAL) return "minimal";
    if (mode == FRDC_MCP_MODE_FLAT) return "flat";
    return "all";
}

static uint64_t mcp_now_ms_u64(void) {
    double ms = frdc_monotonic_ms();
    if (ms <= 0.0) return 0ULL;
    return (uint64_t)ms;
}

static char *mcp_memdup_str(const char *s, size_t n) {
    char *copy = (char *)malloc(n + 1U);
    if (!copy) return NULL;
    if (n > 0 && s) {
        memcpy(copy, s, n);
    }
    copy[n] = '\0';
    return copy;
}

static int mcp_env_is_truthy(const char *val) {
    if (!val) return 0;
    while (*val == ' ' || *val == '\t' || *val == '\r' || *val == '\n') val++;
    if (*val == '\0') return 0;
    if (strcmp(val, "1") == 0) return 1;
    char low[16];
    size_t i = 0;
    while (val[i] != '\0' && i + 1U < sizeof(low)) {
        low[i] = (char)tolower((unsigned char)val[i]);
        i++;
    }
    low[i] = '\0';
    return (strcmp(low, "true") == 0 || strcmp(low, "yes") == 0 || strcmp(low, "on") == 0);
}

static void mcp_trim_copy_n(const char *src, size_t src_len, char *dst, size_t cap) {
    if (!dst || cap == 0) return;
    dst[0] = '\0';
    if (!src || src_len == 0) return;

    size_t s = 0;
    while (s < src_len &&
           (src[s] == ' ' || src[s] == '\t' || src[s] == '\r' || src[s] == '\n')) {
        s++;
    }
    size_t e = src_len;
    while (e > s &&
           (src[e - 1] == ' ' || src[e - 1] == '\t' ||
            src[e - 1] == '\r' || src[e - 1] == '\n')) {
        e--;
    }
    size_t n = e - s;
    if (n >= cap) n = cap - 1U;
    if (n > 0) {
        memcpy(dst, src + s, n);
    }
    dst[n] = '\0';
}

static int64_t mcp_parse_max_output_bytes(void) {
    const char *raw = getenv("FRDC_MAX_OUTPUT_BYTES");
    if (!raw) return FRDC_MCP_DEFAULT_MAX_OUTPUT_BYTES;

    char trimmed[64];
    mcp_trim_copy_n(raw, strlen(raw), trimmed, sizeof(trimmed));
    if (trimmed[0] == '\0') return FRDC_MCP_DEFAULT_MAX_OUTPUT_BYTES;

    errno = 0;
    char *endp = NULL;
    long long v = strtoll(trimmed, &endp, 10);
    if (errno != 0 || !endp || endp == trimmed || *endp != '\0') {
        return FRDC_MCP_DEFAULT_MAX_OUTPUT_BYTES;
    }
    if (v == 0LL) return 0LL;
    if (v > 0LL) return (int64_t)v;
    return FRDC_MCP_DEFAULT_MAX_OUTPUT_BYTES;
}

static void mcp_effective_agent_id(const mcp_state_t *st, char *out, size_t cap) {
    if (!out || cap == 0) return;
    const char *env_id = getenv("FRDC_AGENT_ID");
    if (env_id) {
        mcp_trim_copy_n(env_id, strlen(env_id), out, cap);
        if (out[0] != '\0') return;
    }
    if (st && st->client_agent_id[0] != '\0') {
        snprintf(out, cap, "%s", st->client_agent_id);
        return;
    }
    snprintf(out, cap, "default");
}

/* -------------------------------------------------------------------------
 * In-flight slot table management (128 concurrent slots)
 * ------------------------------------------------------------------------- */

static void mcp_slot_release(mcp_state_t *st, mcp_slot_t *slot) {
    if (!st || !slot) return;
    if (slot->active && st->active_slots > 0) {
        st->active_slots--;
    }
    free(slot->jsonrpc_id);
    free(slot->progress_token);
    free(slot->progress_token_json);
    memset(slot, 0, sizeof(*slot));
}

static void mcp_slots_free_all(mcp_state_t *st) {
    if (!st) return;
    for (size_t i = 0; i < FRDC_MCP_MAX_INFLIGHT; i++) {
        mcp_slot_release(st, &st->slots[i]);
    }
    st->active_slots = 0;
}

static mcp_slot_t *mcp_slot_alloc(mcp_state_t *st) {
    if (!st || st->active_slots >= FRDC_MCP_MAX_INFLIGHT) return NULL;
    for (size_t i = 0; i < FRDC_MCP_MAX_INFLIGHT; i++) {
        if (!st->slots[i].active) {
            return &st->slots[i];
        }
    }
    return NULL;
}

static mcp_slot_t *mcp_slot_find_by_req_id(mcp_state_t *st, uint32_t req_id) {
    if (!st || req_id == 0U) return NULL;
    for (size_t i = 0; i < FRDC_MCP_MAX_INFLIGHT; i++) {
        if (st->slots[i].active && st->slots[i].req_id == req_id) {
            return &st->slots[i];
        }
    }
    return NULL;
}

static uint32_t mcp_next_req_id(mcp_state_t *st) {
    uint32_t rid = ++st->next_req_id;
    while (rid == 0U || mcp_slot_find_by_req_id(st, rid) != NULL) {
        rid = ++st->next_req_id;
    }
    return rid;
}

/* -------------------------------------------------------------------------
 * Unified outbound JSON-RPC line emitter (non-blocking POSIX / locked Win32)
 * ------------------------------------------------------------------------- */

static void mcp_emit_line(mcp_state_t *st, const char *json, size_t len) {
    if (!st || !json || len == 0 || st->stdout_broken) return;

#ifdef _WIN32
    if (st->stdout_cs_init) EnterCriticalSection(&st->stdout_cs);
    HANDLE h_out = GetStdHandle(STD_OUTPUT_HANDLE);
    if (h_out == NULL || h_out == INVALID_HANDLE_VALUE) {
        st->stdout_broken = 1;
        if (st->stdout_cs_init) LeaveCriticalSection(&st->stdout_cs);
        return;
    }
    size_t sent = 0;
    while (sent < len) {
        DWORD chunk = (len - sent > FRDC_MCP_WIN_IO_CHUNK)
            ? FRDC_MCP_WIN_IO_CHUNK
            : (DWORD)(len - sent);
        DWORD written = 0;
        if (!WriteFile(h_out, json + sent, chunk, &written, NULL) || written == 0) {
            st->stdout_broken = 1;
            if (st->stdout_cs_init) LeaveCriticalSection(&st->stdout_cs);
            return;
        }
        sent += (size_t)written;
    }
    if (json[len - 1] != '\n') {
        const char nl = '\n';
        DWORD written = 0;
        if (!WriteFile(h_out, &nl, 1, &written, NULL) || written != 1) {
            st->stdout_broken = 1;
        }
    }
    if (st->stdout_cs_init) LeaveCriticalSection(&st->stdout_cs);
#else
    int need_nl = (json[len - 1] != '\n');
    size_t total = len + (need_nl ? 1U : 0U);
    if (mcp_buf_reserve(&st->stdout_tx, total, FRDC_MCP_MAX_TX_BYTES) != 0) {
        return;
    }
    (void)mcp_buf_append(&st->stdout_tx, json, len, FRDC_MCP_MAX_TX_BYTES);
    if (need_nl) {
        const char nl = '\n';
        (void)mcp_buf_append(&st->stdout_tx, &nl, 1U, FRDC_MCP_MAX_TX_BYTES);
    }
#endif
}

static void mcp_emit_mut_doc(mcp_state_t *st, yyjson_mut_doc *doc) {
    if (!st || !doc) return;
    size_t out_len = 0;
    char *s = yyjson_mut_write(doc, 0, &out_len);
    if (s) {
        mcp_emit_line(st, s, out_len);
        free(s);
    }
}

static yyjson_mut_val *mcp_copy_id(yyjson_mut_doc *doc, yyjson_val *id_val) {
    if (!id_val) return yyjson_mut_null(doc);
    yyjson_mut_val *cp = yyjson_val_mut_copy(doc, id_val);
    return cp ? cp : yyjson_mut_null(doc);
}

static void mcp_emit_error(
    mcp_state_t *st,
    yyjson_val *id_val,
    int code,
    const char *message,
    const char *err_code,
    const char *fix_hint)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_str(doc, root, "jsonrpc", "2.0");
    yyjson_mut_obj_add_val(doc, root, "id", mcp_copy_id(doc, id_val));

    yyjson_mut_val *err = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_int(doc, err, "code", code);
    yyjson_mut_obj_add_str(doc, err, "message", message ? message : "Error");

    if (err_code && err_code[0] != '\0') {
        yyjson_mut_val *data = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, data, "code", err_code);
        yyjson_mut_obj_add_int(doc, data, "exit_code", 2);
        yyjson_mut_obj_add_bool(doc, data, "retryable", true);
        yyjson_mut_obj_add_str(doc, data, "message", message ? message : "Error");
        if (fix_hint && fix_hint[0] != '\0') {
            yyjson_mut_obj_add_str(doc, data, "fix_hint", fix_hint);
        }
        yyjson_mut_obj_add_val(doc, err, "data", data);
    }

    yyjson_mut_obj_add_val(doc, root, "error", err);
    mcp_emit_mut_doc(st, doc);
    yyjson_mut_doc_free(doc);
}

static void mcp_emit_overload_error(mcp_state_t *st, yyjson_val *id_val) {
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_str(doc, root, "jsonrpc", "2.0");
    yyjson_mut_obj_add_val(doc, root, "id", mcp_copy_id(doc, id_val));

    yyjson_mut_val *err = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_int(doc, err, "code", -32029);
    yyjson_mut_obj_add_str(
        doc, err, "message",
        "Too many concurrent in-flight MCP requests (max 128)");

    yyjson_mut_val *data = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_bool(doc, data, "retryable", true);
    yyjson_mut_obj_add_val(doc, err, "data", data);

    yyjson_mut_obj_add_val(doc, root, "error", err);
    mcp_emit_mut_doc(st, doc);
    yyjson_mut_doc_free(doc);
}

static void mcp_emit_slot_error(
    mcp_state_t *st,
    const mcp_slot_t *slot,
    int code,
    const char *message,
    const char *err_code,
    const char *fix_hint)
{
    if (!st || !slot || !slot->has_id) return;
    yyjson_doc *id_doc = NULL;
    yyjson_val *id_val = NULL;
    if (slot->jsonrpc_id && slot->jsonrpc_id[0] != '\0') {
        id_doc = yyjson_read(slot->jsonrpc_id, strlen(slot->jsonrpc_id), 0);
        if (id_doc) {
            id_val = yyjson_doc_get_root(id_doc);
        }
    }
    mcp_emit_error(st, id_val, code, message, err_code, fix_hint);
    if (id_doc) yyjson_doc_free(id_doc);
}

static void mcp_emit_ok_result(
    mcp_state_t *st,
    yyjson_val *id_val,
    yyjson_mut_doc *doc,
    yyjson_mut_val *result)
{
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_str(doc, root, "jsonrpc", "2.0");
    yyjson_mut_obj_add_val(doc, root, "id", mcp_copy_id(doc, id_val));
    yyjson_mut_obj_add_val(doc, root, "result", result);
    mcp_emit_mut_doc(st, doc);
}

/* -------------------------------------------------------------------------
 * Tool catalog builders from FRDCACHE v3
 * ------------------------------------------------------------------------- */

static yyjson_val *mcp_find_tool_by_name(yyjson_val *arr, const char *name) {
    if (!arr || !yyjson_is_arr(arr) || !name) return NULL;
    size_t idx = 0;
    size_t max = 0;
    yyjson_val *item = NULL;
    yyjson_arr_foreach(arr, idx, max, item) {
        yyjson_val *vn = yyjson_obj_get(item, "name");
        if (vn && yyjson_is_str(vn) && strcmp(yyjson_get_str(vn), name) == 0) {
            return item;
        }
    }
    return NULL;
}

static void mcp_add_control_tool(
    yyjson_mut_doc *doc,
    yyjson_mut_val *tools_arr,
    const frdc_pack_t *pack,
    const char *name)
{
    yyjson_val *t = mcp_find_tool_by_name(pack->mcp_control, name);
    if (!t) return;
    yyjson_mut_val *cp = yyjson_val_mut_copy(doc, t);
    if (cp) {
        yyjson_mut_arr_append(tools_arr, cp);
    }
}

static void mcp_make_flat_leaf_name(const char *op_id, char *out, size_t cap) {
    size_t w = 0;
    const char *pfx = "frdc_";
    for (size_t i = 0; pfx[i] != '\0' && w + 1U < cap; i++) {
        out[w++] = pfx[i];
    }
    for (size_t i = 0; op_id[i] != '\0' && w + 1U < cap; i++) {
        char c = op_id[i];
        out[w++] = (c == '.' || c == '-') ? '_' : c;
    }
    out[w] = '\0';
}

static const char *mcp_collision_alias_for(const char *key) {
    if (!key) return NULL;
    if (strcmp(key, "horizons") == 0) return "slice_horizons";
    if (strcmp(key, "shocks") == 0) return "slice_shocks";
    if (strcmp(key, "vars") == 0) return "slice_vars";
    if (strcmp(key, "view") == 0) return "slice_view";
    if (strcmp(key, "max_rows") == 0) return "slice_max_rows";
    if (strcmp(key, "format") == 0) return "out_format";
    if (strcmp(key, "agent_id") == 0) return "caller_agent_id";
    return NULL;
}

static void mcp_merge_flat_global_props(
    yyjson_mut_doc *doc,
    yyjson_mut_val *schema_mut,
    const frdc_pack_t *pack)
{
    if (!doc || !schema_mut || !yyjson_mut_is_obj(schema_mut) || !pack) return;
    yyjson_val *exec_t = mcp_find_tool_by_name(pack->mcp_control, "frdc_exec");
    if (!exec_t || !yyjson_is_obj(exec_t)) return;
    yyjson_val *exec_is = yyjson_obj_get(exec_t, "inputSchema");
    yyjson_val *exec_props = (exec_is && yyjson_is_obj(exec_is))
        ? yyjson_obj_get(exec_is, "properties") : NULL;
    if (!exec_props || !yyjson_is_obj(exec_props)) return;

    yyjson_mut_val *leaf_props = yyjson_mut_obj_get(schema_mut, "properties");
    if (!leaf_props || !yyjson_mut_is_obj(leaf_props)) {
        leaf_props = yyjson_mut_obj(doc);
        if (!leaf_props) return;
        yyjson_mut_obj_add_val(doc, schema_mut, "properties", leaf_props);
    }

    size_t idx = 0U, max = 0U;
    yyjson_val *k = NULL, *v = NULL;
    yyjson_obj_foreach(exec_props, idx, max, k, v) {
        if (!k || !yyjson_is_str(k) || !v) continue;
        const char *kstr = yyjson_get_str(k);
        if (strcmp(kstr, "op") == 0 || strcmp(kstr, "params") == 0) continue;

        const char *target_k = NULL;
        if (yyjson_mut_obj_get(leaf_props, kstr) == NULL) {
            target_k = kstr;
        } else {
            const char *alias = mcp_collision_alias_for(kstr);
            if (alias && yyjson_mut_obj_get(leaf_props, alias) == NULL) {
                target_k = alias;
            }
        }
        if (target_k) {
            yyjson_mut_val *key_mut = yyjson_mut_strcpy(doc, target_k);
            yyjson_mut_val *val_mut = yyjson_val_mut_copy(doc, v);
            if (key_mut && val_mut) {
                (void)yyjson_mut_obj_add(leaf_props, key_mut, val_mut);
            }
        }
    }
}

static void mcp_handle_tools_list(mcp_state_t *st, yyjson_val *id_val) {
    const frdc_pack_t *pack = st->pack;
    const frdc_mcp_opts_t *opts = st->opts;

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
        return;
    }

    yyjson_mut_val *tools_arr = yyjson_mut_arr(doc);

    if (opts->mode == FRDC_MCP_MODE_MINIMAL) {
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_exec");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_job");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_sweep");
    } else if (opts->mode == FRDC_MCP_MODE_ALL) {
        int all_domain = ((opts->pillar_mask & FRDC_PILLAR_DOMAIN_MASK) == FRDC_PILLAR_DOMAIN_MASK);
        if (all_domain) {
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_exec");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_schema");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_job");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_sweep");
        } else {
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_job");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_sweep");
        }

        for (size_t i = 0; i < FRDC_DOMAIN_PILLAR_COUNT; i++) {
            uint16_t bit = (uint16_t)(1U << i);
            if ((opts->pillar_mask & bit) == 0U) continue;
            const char *pname = frdc_domain_pillar_name(i);
            if (!pname) continue;
            char tname[64];
            snprintf(tname, sizeof(tname), "frdc_%s", pname);
            yyjson_val *pt = mcp_find_tool_by_name(pack->mcp_pillars, tname);
            if (pt) {
                yyjson_mut_val *cp = yyjson_val_mut_copy(doc, pt);
                if (cp) yyjson_mut_arr_append(tools_arr, cp);
            }
        }
    } else {
        /* FRDC_MCP_MODE_FLAT: 5 control tools + filtered leaf ops, hard cap <= 64 */
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_job");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_sweep");

        char seen_names[FRDC_MCP_FLAT_CAP][128];
        size_t seen_count = 0;
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_discover");
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_run_dag");
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_handle");
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_job");
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_sweep");

        size_t idx = 0;
        size_t max = 0;
        yyjson_val *op_obj = NULL;
        yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
            yyjson_val *v_id = yyjson_obj_get(op_obj, "id");
            yyjson_val *v_bit = yyjson_obj_get(op_obj, "bit");
            if (!v_id || !yyjson_is_str(v_id) || !v_bit || !yyjson_is_int(v_bit)) continue;

            uint16_t bit = (uint16_t)yyjson_get_uint(v_bit);
            if (bit == FRDC_PILLAR_CONTROL) continue;
            yyjson_val *v_pil = yyjson_obj_get(op_obj, "pillar");
            if (v_pil && yyjson_is_str(v_pil) && strcmp(yyjson_get_str(v_pil), "control") == 0) {
                continue;
            }
            if ((bit & opts->pillar_mask) == 0U) continue;

            const char *op_id = yyjson_get_str(v_id);
            if (!frdc_ops_filter_matches(op_id, opts->ops_filter)) continue;

            char leaf_name[128];
            mcp_make_flat_leaf_name(op_id, leaf_name, sizeof(leaf_name));

            int dup = 0;
            for (size_t s = 0; s < seen_count; s++) {
                if (strcmp(seen_names[s], leaf_name) == 0) {
                    dup = 1;
                    break;
                }
            }
            if (dup) continue;

            if (seen_count >= FRDC_MCP_FLAT_CAP) {
                yyjson_mut_doc_free(doc);
                mcp_emit_error(
                    st,
                    id_val,
                    -32602,
                    "MCP flat mode exceeded the hard cap of 64 tools.",
                    "usage/mcp-flat-cap",
                    "Scope flat mode with --pillars <p1,p2> or --ops, or switch to --mode all or --mode minimal.");
                return;
            }
            snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "%s", leaf_name);

            yyjson_mut_val *t = yyjson_mut_obj(doc);
            yyjson_mut_obj_add_strcpy(doc, t, "name", leaf_name);

            yyjson_val *v_sum = yyjson_obj_get(op_obj, "summary");
            yyjson_mut_obj_add_str(
                doc, t, "description",
                (v_sum && yyjson_is_str(v_sum)) ? yyjson_get_str(v_sum) : "");

            yyjson_val *v_schema = yyjson_obj_get(op_obj, "schema");
            if (v_schema) {
                yyjson_mut_val *scp = yyjson_val_mut_copy(doc, v_schema);
                if (scp) {
                    mcp_merge_flat_global_props(doc, scp, pack);
                    yyjson_mut_obj_add_val(doc, t, "inputSchema", scp);
                }
            } else {
                yyjson_mut_val *empty_s = yyjson_mut_obj(doc);
                yyjson_mut_obj_add_str(doc, empty_s, "type", "object");
                mcp_merge_flat_global_props(doc, empty_s, pack);
                yyjson_mut_obj_add_val(doc, t, "inputSchema", empty_s);
            }
            yyjson_mut_arr_append(tools_arr, t);
        }
    }

    yyjson_mut_val *res = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_val(doc, res, "tools", tools_arr);
    mcp_emit_ok_result(st, id_val, doc, res);
    yyjson_mut_doc_free(doc);
}

/* -------------------------------------------------------------------------
 * Local pure-C99 execution for frdc_discover / frdc_schema
 * ------------------------------------------------------------------------- */

static void mcp_emit_tool_text(
    mcp_state_t *st,
    yyjson_val *id_val,
    const char *text,
    size_t text_len,
    bool is_error)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *content = yyjson_mut_arr(doc);
    yyjson_mut_val *block = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, block, "type", "text");
    yyjson_mut_obj_add_strncpy(doc, block, "text", text ? text : "", text_len);
    yyjson_mut_arr_append(content, block);

    yyjson_mut_val *res = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_val(doc, res, "content", content);
    yyjson_mut_obj_add_bool(doc, res, "isError", is_error);

    mcp_emit_ok_result(st, id_val, doc, res);
    yyjson_mut_doc_free(doc);
}

static void mcp_emit_tool_error_envelope_ex(
    mcp_state_t *st,
    yyjson_val *id_val,
    const char *op,
    const char *code,
    int exit_code,
    bool retryable,
    const char *message,
    const char *field,
    const char *expected,
    const char *got,
    const char *fix_hint,
    yyjson_val *suggested_patch_arr)
{
    yyjson_mut_doc *edoc = yyjson_mut_doc_new(NULL);
    if (!edoc) return;
    yyjson_mut_val *eroot = yyjson_mut_obj(edoc);
    yyjson_mut_doc_set_root(edoc, eroot);

    const frdc_pack_t *pack = st ? st->pack : NULL;
    const char *cli_v = (pack && pack->cli_version) ? pack->cli_version : FRDC_CLI_VERSION;
    const char *mems_v = (pack && pack->mems_version) ? pack->mems_version : FRDC_MEMS_VERSION;
    const char *jl_v = (pack && pack->julia_version) ? pack->julia_version : FRDC_JULIA_VERSION;

    yyjson_mut_obj_add_int(edoc, eroot, "schema_version", 2);
    yyjson_mut_obj_add_str(edoc, eroot, "mode", "single");
    yyjson_mut_obj_add_str(edoc, eroot, "status", "error");
    yyjson_mut_obj_add_str(edoc, eroot, "op", (op && op[0] != '\0') ? op : "frdc_discover");

    yyjson_mut_val *meta = yyjson_mut_obj(edoc);
    yyjson_mut_obj_add_str(edoc, meta, "cli_version", cli_v);
    yyjson_mut_obj_add_str(edoc, meta, "detail", "full");
    yyjson_mut_obj_add_real(edoc, meta, "elapsed_ms", 0.0);
    yyjson_mut_obj_add_str(edoc, meta, "julia_version", jl_v);
    yyjson_mut_obj_add_str(edoc, meta, "mems_version", mems_v);
    yyjson_mut_obj_add_str(edoc, meta, "request_id", "mcp-fastpath");
    yyjson_mut_obj_add_int(edoc, meta, "seed", 42);
    yyjson_mut_obj_add_str(edoc, meta, "table_layout", "columnar");
    yyjson_mut_obj_add_str(edoc, meta, "wire_precision", "exact");
    yyjson_mut_obj_add_val(edoc, eroot, "meta", meta);

    yyjson_mut_obj_add_val(edoc, eroot, "tables", yyjson_mut_arr(edoc));
    yyjson_mut_obj_add_val(edoc, eroot, "reports", yyjson_mut_obj(edoc));
    yyjson_mut_obj_add_val(edoc, eroot, "artifacts", yyjson_mut_arr(edoc));
    yyjson_mut_obj_add_null(edoc, eroot, "nodes");
    yyjson_mut_obj_add_val(edoc, eroot, "warnings", yyjson_mut_arr(edoc));

    yyjson_mut_val *eo = yyjson_mut_obj(edoc);
    yyjson_mut_obj_add_str(edoc, eo, "code", (code && code[0] != '\0') ? code : "usage/invalid-schema-query");
    yyjson_mut_obj_add_int(edoc, eo, "exit_code", exit_code);
    yyjson_mut_obj_add_bool(edoc, eo, "retryable", retryable);
    yyjson_mut_obj_add_str(edoc, eo, "message", (message && message[0] != '\0') ? message : "Schema query failed.");
    if (field && field[0] != '\0') yyjson_mut_obj_add_str(edoc, eo, "field", field);
    if (expected && expected[0] != '\0') yyjson_mut_obj_add_str(edoc, eo, "expected", expected);
    if (got && got[0] != '\0') yyjson_mut_obj_add_str(edoc, eo, "got", got);
    if (fix_hint && fix_hint[0] != '\0') yyjson_mut_obj_add_str(edoc, eo, "fix_hint", fix_hint);
    if (suggested_patch_arr && yyjson_is_arr(suggested_patch_arr) &&
        yyjson_arr_size(suggested_patch_arr) > 0U) {
        yyjson_mut_val *pcopy = yyjson_val_mut_copy(edoc, suggested_patch_arr);
        if (pcopy) yyjson_mut_obj_add_val(edoc, eo, "suggested_patch", pcopy);
    }
    yyjson_mut_obj_add_val(edoc, eroot, "error", eo);

    size_t elen = 0U;
    char *es = yyjson_mut_write(edoc, 0, &elen);
    yyjson_mut_doc_free(edoc);
    if (es) {
        mcp_emit_tool_text(st, id_val, es, elen, true);
        free(es);
    }
}

static void mcp_emit_tool_error_envelope(
    mcp_state_t *st,
    yyjson_val *id_val,
    const char *op,
    const char *code,
    int exit_code,
    bool retryable,
    const char *message,
    const char *field,
    const char *expected,
    const char *got,
    const char *fix_hint)
{
    mcp_emit_tool_error_envelope_ex(
        st, id_val, op, code, exit_code, retryable,
        message, field, expected, got, fix_hint, NULL);
}

static int mcp_file_exists(const char *path) {
    if (!path || path[0] == '\0') return 0;
#ifdef _WIN32
    wchar_t wpath[FRDC_PATH_MAX];
    if (MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, (int)FRDC_PATH_MAX) <= 0) return 0;
    DWORD attrs = GetFileAttributesW(wpath);
    return (attrs != INVALID_FILE_ATTRIBUTES && !(attrs & FILE_ATTRIBUTE_DIRECTORY));
#else
    struct stat st;
    memset(&st, 0, sizeof(st));
    return (stat(path, &st) == 0 && S_ISREG(st.st_mode));
#endif
}

static int mcp_resolve_search_db_path(char *out, size_t cap) {
    if (!out || cap < 16U) return -1;
    out[0] = '\0';
    const char *env_db = getenv("FRDC_SEARCH_DB");
    if (env_db && env_db[0] != '\0') {
        if (!mcp_file_exists(env_db)) return -1;
        int n = snprintf(out, cap, "%s", env_db);
        return (n > 0 && (size_t)n < cap) ? 0 : -1;
    }
    char exe_dir[FRDC_PATH_MAX];
    exe_dir[0] = '\0';
    if (frdc_get_exe_dir(exe_dir, sizeof(exe_dir)) != 0) return -1;
#ifdef _WIN32
    int n = snprintf(out, cap, "%s\\..\\share\\frdc\\frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && mcp_file_exists(out)) return 0;
    n = snprintf(out, cap, "%s\\share\\frdc\\frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && mcp_file_exists(out)) return 0;
#else
    int n = snprintf(out, cap, "%s/../share/frdc/frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && mcp_file_exists(out)) return 0;
    n = snprintf(out, cap, "%s/share/frdc/frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && mcp_file_exists(out)) return 0;
#endif
    return -1;
}

static int mcp_parse_discover_limit(yyjson_val *vl, int *out_limit, char *got_buf, size_t got_cap) {
    if (got_buf && got_cap > 0U) got_buf[0] = '\0';
    if (!vl || yyjson_is_null(vl)) return 0;
    if (yyjson_is_sint(vl)) {
        int64_t lv = yyjson_get_sint(vl);
        if (lv >= 1LL && lv <= (int64_t)INT_MAX) {
            *out_limit = (int)lv;
            return 0;
        }
        if (got_buf && got_cap > 0U) snprintf(got_buf, got_cap, "%lld", (long long)lv);
        return -1;
    }
    if (yyjson_is_uint(vl)) {
        uint64_t uv = yyjson_get_uint(vl);
        if (uv >= 1ULL && uv <= (uint64_t)INT_MAX) {
            *out_limit = (int)uv;
            return 0;
        }
        if (got_buf && got_cap > 0U) snprintf(got_buf, got_cap, "%llu", (unsigned long long)uv);
        return -1;
    }
    if (yyjson_is_str(vl)) {
        char trimmed[64];
        mcp_trim_copy_n(yyjson_get_str(vl), yyjson_get_len(vl), trimmed, sizeof(trimmed));
        if (got_buf && got_cap > 0U) snprintf(got_buf, got_cap, "%s", trimmed);
        if (trimmed[0] == '\0') return -1;
        errno = 0;
        char *endp = NULL;
        long long lv = strtoll(trimmed, &endp, 10);
        if (errno != 0 || !endp || endp == trimmed || *endp != '\0' ||
            lv < 1LL || lv > (long long)INT_MAX) {
            return -1;
        }
        *out_limit = (int)lv;
        return 0;
    }
    if (got_buf && got_cap > 0U) {
        char *raw = yyjson_val_write(vl, 0, NULL);
        if (raw) {
            snprintf(got_buf, got_cap, "%s", raw);
            free(raw);
        }
    }
    return -1;
}

static void mcp_handle_local_discover(
    mcp_state_t *st,
    yyjson_val *id_val,
    const char *tool_name,
    yyjson_val *args_val)
{
    const frdc_pack_t *pack = st->pack;
    const frdc_mcp_opts_t *opts = st->opts;

    const char *pillar = NULL;
    const char *op = NULL;
    const char *search = NULL;
    const char *pillars_arg = NULL;
    int limit = 15;

    if (args_val && yyjson_is_obj(args_val)) {
        yyjson_val *vp = yyjson_obj_get(args_val, "pillar");
        if (vp && yyjson_is_str(vp)) pillar = yyjson_get_str(vp);

        yyjson_val *vo = yyjson_obj_get(args_val, "op");
        if (vo && yyjson_is_str(vo)) op = yyjson_get_str(vo);

        yyjson_val *vs = yyjson_obj_get(args_val, "search");
        if (vs && yyjson_is_str(vs)) {
            search = yyjson_get_str(vs);
        } else {
            yyjson_val *vq = yyjson_obj_get(args_val, "query");
            if (vq && yyjson_is_str(vq)) search = yyjson_get_str(vq);
        }

        yyjson_val *vps = yyjson_obj_get(args_val, "pillars");
        if (vps && yyjson_is_str(vps)) pillars_arg = yyjson_get_str(vps);

        yyjson_val *vl = yyjson_obj_get(args_val, "limit");
        if (vl && !yyjson_is_null(vl)) {
            char got_buf[64];
            if (mcp_parse_discover_limit(vl, &limit, got_buf, sizeof(got_buf)) != 0) {
                char msg[160];
                snprintf(msg, sizeof(msg),
                         "Invalid limit value '%.64s': expected integer >= 1.", got_buf);
                mcp_emit_tool_error_envelope(
                    st, id_val, tool_name, "usage/invalid-type", 2, true,
                    msg, "limit", "integer >= 1", got_buf,
                    "Pass a positive integer for 'limit'.");
                return;
            }
        }
    }

    uint16_t eff_mask = opts->pillar_mask;
    if (pillars_arg && pillars_arg[0] != '\0') {
        uint16_t arg_mask = 0;
        char perr[256];
        if (frdc_parse_pillar_mask(pillars_arg, &arg_mask, perr, sizeof(perr)) != 0) {
            mcp_emit_tool_error_envelope(
                st, id_val, tool_name, "usage/invalid-pillar", 2, true,
                perr, "pillars",
                "core, math, data, timeseries, multivariate, regression, teststat, structural, io, reporting, plotting, control",
                pillars_arg,
                "Pass 'all' or a comma-separated list of valid pillar names.");
            return;
        }
        eff_mask = (uint16_t)(eff_mask & arg_mask);
    }

    yyjson_mut_doc *sdoc = yyjson_mut_doc_new(NULL);
    if (!sdoc) {
        mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
        return;
    }

    char err_code[64];
    char err_msg[512];
    char err_hint[1024];
    err_code[0] = '\0';
    err_msg[0] = '\0';
    err_hint[0] = '\0';

    yyjson_mut_val *payload = frdc_build_schema_json(
        sdoc, pack, eff_mask, pillar, op, search, limit,
        err_code, sizeof(err_code),
        err_msg, sizeof(err_msg),
        err_hint, sizeof(err_hint));

    if (!payload) {
        yyjson_mut_doc_free(sdoc);
        if (strcmp(err_code, "usage/unknown-op") == 0 && op && op[0] != '\0') {
            char db_path[FRDC_PATH_MAX];
            if (mcp_resolve_search_db_path(db_path, sizeof(db_path)) == 0) {
                char *sug_json = NULL;
                size_t sug_len = 0U;
                int rc = frdc_search_suggest_op_json(
                    db_path, op, (uint32_t)eff_mask, &sug_json, &sug_len);
                if (rc == FRDC_SEARCH_OK && sug_json) {
                    yyjson_doc *parsed = yyjson_read(sug_json, sug_len, 0);
                    frdc_search_free(sug_json);
                    if (parsed) {
                        yyjson_val *root = yyjson_doc_get_root(parsed);
                        yyjson_val *vhint = root ? yyjson_obj_get(root, "fix_hint") : NULL;
                        yyjson_val *vpatch = root ? yyjson_obj_get(root, "suggested_patch") : NULL;
                        const char *hint = (vhint && yyjson_is_str(vhint) && yyjson_get_str(vhint)[0] != '\0')
                            ? yyjson_get_str(vhint)
                            : err_hint;
                        bool has_patch = (vpatch && yyjson_is_arr(vpatch) && yyjson_arr_size(vpatch) > 0U);
                        mcp_emit_tool_error_envelope_ex(
                            st, id_val, tool_name, "usage/unknown-op", 2, has_patch,
                            err_msg[0] ? err_msg : "Unknown operation.",
                            "op", NULL, op, hint, has_patch ? vpatch : NULL);
                        yyjson_doc_free(parsed);
                        return;
                    }
                } else {
                    frdc_search_free(sug_json);
                }
            }
        }
        bool is_env_err = (strncmp(err_code, "env/", 4) == 0);
        mcp_emit_tool_error_envelope(
            st, id_val, tool_name,
            err_code[0] ? err_code : "usage/invalid-schema-query",
            is_env_err ? 6 : 2,
            !is_env_err &&
                strcmp(err_code, "usage/pillar-denied") != 0 &&
                strcmp(err_code, "usage/unknown-op") != 0,
            err_msg[0] ? err_msg : "Schema query failed.",
            op ? "op" : (pillar ? "pillar" : NULL),
            NULL,
            op ? op : (pillar ? pillar : NULL),
            err_hint[0] ? err_hint : NULL);
        return;
    }

    yyjson_mut_doc_set_root(sdoc, payload);
    size_t slen = 0;
    char *ss = yyjson_mut_write(sdoc, 0, &slen);
    yyjson_mut_doc_free(sdoc);
    if (ss) {
        mcp_emit_tool_text(st, id_val, ss, slen, false);
        free(ss);
    } else {
        mcp_emit_error(st, id_val, -32603, "Failed to serialize schema payload", NULL, NULL);
    }
}

/* -------------------------------------------------------------------------
 * Local pure-C99 execution for MCP resources/list, templates/list & read
 * ------------------------------------------------------------------------- */

static void mcp_handle_resources_list(mcp_state_t *st, yyjson_val *id_val) {
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
        return;
    }

    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    yyjson_val *src = st->pack ? st->pack->mcp_resources : NULL;
    if (src && yyjson_is_arr(src)) {
        size_t idx = 0U;
        size_t max = 0U;
        yyjson_val *item = NULL;
        yyjson_arr_foreach(src, idx, max, item) {
            if (!item || !yyjson_is_obj(item)) continue;
            yyjson_val *v_uri = yyjson_obj_get(item, "uri");
            if (!v_uri || !yyjson_is_str(v_uri)) continue;

            yyjson_val *v_name = yyjson_obj_get(item, "name");
            yyjson_val *v_desc = yyjson_obj_get(item, "description");
            yyjson_val *v_mime = yyjson_obj_get(item, "mimeType");

            yyjson_mut_val *entry = yyjson_mut_obj(doc);
            yyjson_mut_obj_add_strn(
                doc, entry, "uri", yyjson_get_str(v_uri), yyjson_get_len(v_uri));
            yyjson_mut_obj_add_str(
                doc, entry, "name",
                (v_name && yyjson_is_str(v_name)) ? yyjson_get_str(v_name) : "");
            yyjson_mut_obj_add_str(
                doc, entry, "description",
                (v_desc && yyjson_is_str(v_desc)) ? yyjson_get_str(v_desc) : "");
            yyjson_mut_obj_add_str(
                doc, entry, "mimeType",
                (v_mime && yyjson_is_str(v_mime)) ? yyjson_get_str(v_mime) : "text/markdown");
            yyjson_mut_arr_append(arr, entry);
        }
    }

    yyjson_mut_val *res = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_val(doc, res, "resources", arr);
    mcp_emit_ok_result(st, id_val, doc, res);
    yyjson_mut_doc_free(doc);
}

static void mcp_handle_resource_templates_list(mcp_state_t *st, yyjson_val *id_val) {
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
        return;
    }

    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    yyjson_mut_val *tpl = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, tpl, "uriTemplate", "frdc://schema/{op_id}");
    yyjson_mut_obj_add_str(doc, tpl, "name", "Operation JSON Schema");
    yyjson_mut_obj_add_str(
        doc, tpl, "description",
        "Draft 2020-12 schema and CLI flags for any registered frdc operation.");
    yyjson_mut_obj_add_str(doc, tpl, "mimeType", "application/json");
    yyjson_mut_arr_append(arr, tpl);

    yyjson_mut_val *okf_tpl = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, okf_tpl, "uriTemplate", "frdc://okf/{concept_id}");
    yyjson_mut_obj_add_str(doc, okf_tpl, "name", "OKF Concept Guide");
    yyjson_mut_obj_add_str(
        doc, okf_tpl, "description",
        "Optional Open Knowledge Format v0.3 concept card (when frdc_search.sqlite includes okf_concepts).");
    yyjson_mut_obj_add_str(doc, okf_tpl, "mimeType", "text/markdown");
    yyjson_mut_arr_append(arr, okf_tpl);

    yyjson_mut_val *res = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_val(doc, res, "resourceTemplates", arr);
    mcp_emit_ok_result(st, id_val, doc, res);
    yyjson_mut_doc_free(doc);
}

static void mcp_handle_resources_read(
    mcp_state_t *st,
    yyjson_val *id_val,
    yyjson_val *params_val)
{
    if (!params_val || !yyjson_is_obj(params_val)) {
        mcp_emit_error(st, id_val, -32602, "Invalid params: expected object", NULL, NULL);
        return;
    }
    yyjson_val *uri_val = yyjson_obj_get(params_val, "uri");
    if (!uri_val || !yyjson_is_str(uri_val)) {
        mcp_emit_error(st, id_val, -32602, "Invalid params: missing or invalid 'uri'", NULL, NULL);
        return;
    }

    const char *uri_raw = yyjson_get_str(uri_val);
    size_t uri_raw_len = yyjson_get_len(uri_val);
    size_t s = 0U;
    while (s < uri_raw_len &&
           (uri_raw[s] == ' ' || uri_raw[s] == '\t' || uri_raw[s] == '\r' || uri_raw[s] == '\n')) {
        s++;
    }
    if (s >= uri_raw_len) {
        mcp_emit_error(st, id_val, -32602, "Invalid params: empty 'uri'", NULL, NULL);
        return;
    }
    if (uri_raw_len >= 512U) {
        char msg[600];
        snprintf(msg, sizeof(msg), "Resource not found: %.512s", uri_raw);
        mcp_emit_error(st, id_val, -32002, msg, NULL, NULL);
        return;
    }

    char uri[512];
    mcp_trim_copy_n(uri_raw, uri_raw_len, uri, sizeof(uri));

    yyjson_val *src = st->pack ? st->pack->mcp_resources : NULL;
    if (src && yyjson_is_arr(src)) {
        size_t idx = 0U;
        size_t max = 0U;
        yyjson_val *item = NULL;
        yyjson_arr_foreach(src, idx, max, item) {
            if (!item || !yyjson_is_obj(item)) continue;
            yyjson_val *v_uri = yyjson_obj_get(item, "uri");
            if (!v_uri || !yyjson_is_str(v_uri)) continue;
            if (strcmp(yyjson_get_str(v_uri), uri) != 0) continue;

            yyjson_val *v_mime = yyjson_obj_get(item, "mimeType");
            yyjson_val *v_text = yyjson_obj_get(item, "text");
            const char *mime = (v_mime && yyjson_is_str(v_mime))
                ? yyjson_get_str(v_mime) : "text/markdown";
            const char *text = (v_text && yyjson_is_str(v_text))
                ? yyjson_get_str(v_text) : "";
            size_t text_len = (v_text && yyjson_is_str(v_text))
                ? yyjson_get_len(v_text) : 0U;

            yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
            if (!doc) {
                mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
                return;
            }
            yyjson_mut_val *contents = yyjson_mut_arr(doc);
            yyjson_mut_val *entry = yyjson_mut_obj(doc);
            yyjson_mut_obj_add_strcpy(doc, entry, "uri", uri);
            yyjson_mut_obj_add_str(doc, entry, "mimeType", mime);
            yyjson_mut_obj_add_strn(doc, entry, "text", text, text_len);
            yyjson_mut_arr_append(contents, entry);

            yyjson_mut_val *res = yyjson_mut_obj(doc);
            yyjson_mut_obj_add_val(doc, res, "contents", contents);
            mcp_emit_ok_result(st, id_val, doc, res);
            yyjson_mut_doc_free(doc);
            return;
        }
    }

    if (strncmp(uri, "frdc://schema/", 14U) == 0) {
        const char *op_id = uri + 14;
        if (op_id[0] != '\0' && strlen(op_id) < 256U && st->pack != NULL) {
            yyjson_mut_doc *sdoc = yyjson_mut_doc_new(NULL);
            if (!sdoc) {
                mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
                return;
            }
            char err_code[64];
            char err_msg[512];
            char err_hint[1024];
            err_code[0] = '\0';
            err_msg[0] = '\0';
            err_hint[0] = '\0';

            uint16_t eff_mask = st->opts ? st->opts->pillar_mask : FRDC_PILLAR_ALL_MASK;
            yyjson_mut_val *payload = frdc_build_schema_json(
                sdoc, st->pack, eff_mask, NULL, op_id, NULL, 15,
                err_code, sizeof(err_code),
                err_msg, sizeof(err_msg),
                err_hint, sizeof(err_hint));
            if (payload) {
                yyjson_mut_doc_set_root(sdoc, payload);
                size_t slen = 0U;
                char *sjson = yyjson_mut_write(sdoc, 0, &slen);
                yyjson_mut_doc_free(sdoc);
                if (!sjson) {
                    mcp_emit_error(
                        st, id_val, -32603, "Failed to serialize operation schema", NULL, NULL);
                    return;
                }

                yyjson_mut_doc *rdoc = yyjson_mut_doc_new(NULL);
                if (!rdoc) {
                    free(sjson);
                    mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
                    return;
                }
                yyjson_mut_val *contents = yyjson_mut_arr(rdoc);
                yyjson_mut_val *entry = yyjson_mut_obj(rdoc);
                yyjson_mut_obj_add_strcpy(rdoc, entry, "uri", uri);
                yyjson_mut_obj_add_str(rdoc, entry, "mimeType", "application/json");
                yyjson_mut_obj_add_strncpy(rdoc, entry, "text", sjson, slen);
                yyjson_mut_arr_append(contents, entry);
                free(sjson);

                yyjson_mut_val *res = yyjson_mut_obj(rdoc);
                yyjson_mut_obj_add_val(rdoc, res, "contents", contents);
                mcp_emit_ok_result(st, id_val, rdoc, res);
                yyjson_mut_doc_free(rdoc);
                return;
            }
            yyjson_mut_doc_free(sdoc);
            if (strcmp(err_code, "usage/pillar-denied") == 0) {
                mcp_emit_error(
                    st, id_val, -32602,
                    err_msg[0] ? err_msg : "Operation belongs to a disabled pillar.",
                    "usage/pillar-denied",
                    err_hint[0] ? err_hint : NULL);
                return;
            }
        }
    }

    if (strncmp(uri, "frdc://okf/", 11U) == 0) {
        const char *okf_id = uri + 11;
        if (okf_id[0] != '\0' && strlen(okf_id) < 256U) {
            char db_path[FRDC_PATH_MAX];
            db_path[0] = '\0';
            int have_db = 0;
            const char *env_db = getenv("FRDC_SEARCH_DB");
            if (env_db && env_db[0] != '\0') {
                FILE *tf = fopen(env_db, "rb");
                if (tf) {
                    fclose(tf);
                    snprintf(db_path, sizeof(db_path), "%s", env_db);
                    have_db = 1;
                }
            }
            if (!have_db) {
                char exe_dir[FRDC_PATH_MAX];
                if (frdc_get_exe_dir(exe_dir, sizeof(exe_dir)) == 0) {
                    static const char *const rels[2] = {
                        "/../share/frdc/frdc_search.sqlite",
                        "/share/frdc/frdc_search.sqlite"
                    };
                    for (size_t ri = 0U; ri < 2U; ri++) {
                        snprintf(db_path, sizeof(db_path), "%s%s", exe_dir, rels[ri]);
                        FILE *tf = fopen(db_path, "rb");
                        if (tf) {
                            fclose(tf);
                            have_db = 1;
                            break;
                        }
                    }
                }
            }
            if (have_db) {
                char *ojson = NULL;
                size_t olen = 0U;
                int orc = frdc_search_read_okf_json(db_path, okf_id, &ojson, &olen);
                if (orc == FRDC_SEARCH_OK && ojson) {
                    yyjson_doc *odoc = yyjson_read(ojson, olen, 0);
                    frdc_search_free(ojson);
                    yyjson_val *oroot = odoc ? yyjson_doc_get_root(odoc) : NULL;
                    yyjson_val *vfound = oroot ? yyjson_obj_get(oroot, "found") : NULL;
                    if (vfound && yyjson_is_bool(vfound) && yyjson_get_bool(vfound)) {
                        yyjson_val *vbody = yyjson_obj_get(oroot, "body_md");
                        const char *body = (vbody && yyjson_is_str(vbody)) ? yyjson_get_str(vbody) : "";
                        size_t blen = (vbody && yyjson_is_str(vbody)) ? yyjson_get_len(vbody) : 0U;
                        yyjson_mut_doc *rdoc = yyjson_mut_doc_new(NULL);
                        if (!rdoc) {
                            yyjson_doc_free(odoc);
                            mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
                            return;
                        }
                        yyjson_mut_val *contents = yyjson_mut_arr(rdoc);
                        yyjson_mut_val *entry = yyjson_mut_obj(rdoc);
                        yyjson_mut_obj_add_strcpy(rdoc, entry, "uri", uri);
                        yyjson_mut_obj_add_str(rdoc, entry, "mimeType", "text/markdown");
                        yyjson_mut_obj_add_strn(rdoc, entry, "text", body, blen);
                        yyjson_mut_arr_append(contents, entry);
                        yyjson_mut_val *res = yyjson_mut_obj(rdoc);
                        yyjson_mut_obj_add_val(rdoc, res, "contents", contents);
                        mcp_emit_ok_result(st, id_val, rdoc, res);
                        yyjson_mut_doc_free(rdoc);
                        yyjson_doc_free(odoc);
                        return;
                    }
                    if (odoc) yyjson_doc_free(odoc);
                } else {
                    frdc_search_free(ojson);
                }
            }
        }
    }

    char msg[600];
    snprintf(msg, sizeof(msg), "Resource not found: %.512s", uri);
    mcp_emit_error(st, id_val, -32002, msg, NULL, NULL);
}

/* -------------------------------------------------------------------------
 * Subprocess fallback for compute tools when daemon is disabled/unavailable
 * ------------------------------------------------------------------------- */

#ifndef _WIN32
static int mcp_read_fp_line(FILE *fp, char **buf_ptr, size_t *cap_ptr, size_t *len_out) {
    if (*buf_ptr == NULL || *cap_ptr == 0) {
        *cap_ptr = 4096U;
        *buf_ptr = (char *)malloc(*cap_ptr);
        if (!*buf_ptr) return -1;
    }

    size_t len = 0;
    for (;;) {
        int ch = fgetc(fp);
        if (ch == EOF) {
            if (len == 0) return 0;
            break;
        }
        if (len + 2U > *cap_ptr) {
            if (*cap_ptr >= (size_t)FRDIPC_MAX_PAYLOAD) {
                return -1;
            }
            size_t ncap = (*cap_ptr) * 2U;
            if (ncap > (size_t)FRDIPC_MAX_PAYLOAD) ncap = (size_t)FRDIPC_MAX_PAYLOAD;
            char *nbuf = (char *)realloc(*buf_ptr, ncap);
            if (!nbuf) return -1;
            *buf_ptr = nbuf;
            *cap_ptr = ncap;
        }
        if (ch == '\n') break;
        (*buf_ptr)[len++] = (char)ch;
    }

    while (len > 0 && (*buf_ptr)[len - 1] == '\r') {
        len--;
    }
    (*buf_ptr)[len] = '\0';
    *len_out = len;
    return 1;
}
#endif

static void mcp_child_close(mcp_child_t *ch) {
    if (!ch || !ch->active) return;
#ifdef _WIN32
    if (ch->h_in_wr) CloseHandle(ch->h_in_wr);
    if (ch->h_out_rd) CloseHandle(ch->h_out_rd);
    if (ch->h_proc) {
        WaitForSingleObject(ch->h_proc, 3000);
        CloseHandle(ch->h_proc);
    }
    ch->h_in_wr = NULL;
    ch->h_out_rd = NULL;
    ch->h_proc = NULL;
#else
    if (ch->to_child) fclose(ch->to_child);
    if (ch->from_child) fclose(ch->from_child);
    if (ch->pid > 0) {
        int status = 0;
        (void)waitpid(ch->pid, &status, 0);
    }
    ch->to_child = NULL;
    ch->from_child = NULL;
    ch->pid = -1;
#endif
    ch->active = 0;
}

static int mcp_child_ensure(mcp_child_t *ch, const frdc_mcp_opts_t *opts) {
    if (ch->active) return 0;
    if (!opts->engine_path || opts->engine_path[0] == '\0') return -1;

    const char *mode_s = mcp_mode_str(opts->mode);
    const char *pil_s = (opts->pillars_raw && opts->pillars_raw[0]) ? opts->pillars_raw : "all";

#ifdef _WIN32
    SECURITY_ATTRIBUTES sa;
    memset(&sa, 0, sizeof(sa));
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;

    HANDLE h_in_rd = NULL, h_in_wr = NULL;
    HANDLE h_out_rd = NULL, h_out_wr = NULL;
    if (!CreatePipe(&h_in_rd, &h_in_wr, &sa, 0) ||
        !CreatePipe(&h_out_rd, &h_out_wr, &sa, 0)) {
        if (h_in_rd) CloseHandle(h_in_rd);
        if (h_in_wr) CloseHandle(h_in_wr);
        if (h_out_rd) CloseHandle(h_out_rd);
        if (h_out_wr) CloseHandle(h_out_wr);
        return -1;
    }
    SetHandleInformation(h_in_wr, HANDLE_FLAG_INHERIT, 0);
    SetHandleInformation(h_out_rd, HANDLE_FLAG_INHERIT, 0);

    char cmd[FRDC_PATH_MAX * 2];
    size_t ep_len = strlen(opts->engine_path);
    int is_cmd = (ep_len >= 4U &&
                  (tolower((unsigned char)opts->engine_path[ep_len - 4U]) == '.') &&
                  (tolower((unsigned char)opts->engine_path[ep_len - 3U]) == 'c'));
    int n;
    if (opts->ops_filter && opts->ops_filter[0]) {
        if (is_cmd) {
            n = snprintf(cmd, sizeof(cmd),
                         "cmd.exe /c \"\"%s\" serve --mcp --mode %s --pillars %s --ops %s\"",
                         opts->engine_path, mode_s, pil_s, opts->ops_filter);
        } else {
            n = snprintf(cmd, sizeof(cmd),
                         "\"%s\" serve --mcp --mode %s --pillars %s --ops %s",
                         opts->engine_path, mode_s, pil_s, opts->ops_filter);
        }
    } else {
        if (is_cmd) {
            n = snprintf(cmd, sizeof(cmd),
                         "cmd.exe /c \"\"%s\" serve --mcp --mode %s --pillars %s\"",
                         opts->engine_path, mode_s, pil_s);
        } else {
            n = snprintf(cmd, sizeof(cmd),
                         "\"%s\" serve --mcp --mode %s --pillars %s",
                         opts->engine_path, mode_s, pil_s);
        }
    }
    if (n <= 0 || (size_t)n >= sizeof(cmd)) {
        CloseHandle(h_in_rd); CloseHandle(h_in_wr);
        CloseHandle(h_out_rd); CloseHandle(h_out_wr);
        return -1;
    }

    wchar_t wcmd[FRDC_PATH_MAX * 2];
    if (MultiByteToWideChar(CP_UTF8, 0, cmd, -1, wcmd, (int)(FRDC_PATH_MAX * 2)) <= 0) {
        CloseHandle(h_in_rd); CloseHandle(h_in_wr);
        CloseHandle(h_out_rd); CloseHandle(h_out_wr);
        return -1;
    }

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES;
    si.hStdInput = h_in_rd;
    si.hStdOutput = h_out_wr;
    si.hStdError = GetStdHandle(STD_ERROR_HANDLE);

    BOOL ok = CreateProcessW(
        NULL, wcmd, NULL, NULL, TRUE, CREATE_NO_WINDOW,
        NULL, NULL, &si, &pi);
    CloseHandle(h_in_rd);
    CloseHandle(h_out_wr);
    if (!ok) {
        CloseHandle(h_in_wr);
        CloseHandle(h_out_rd);
        return -1;
    }
    CloseHandle(pi.hThread);
    ch->h_proc = pi.hProcess;
    ch->h_in_wr = h_in_wr;
    ch->h_out_rd = h_out_rd;
    ch->active = 1;
    return 0;
#else
    if (access(opts->engine_path, X_OK) != 0) return -1;

    int p_in[2];
    int p_out[2];
    if (pipe(p_in) != 0) return -1;
    if (pipe(p_out) != 0) {
        close(p_in[0]);
        close(p_in[1]);
        return -1;
    }

    pid_t pid = fork();
    if (pid < 0) {
        close(p_in[0]); close(p_in[1]);
        close(p_out[0]); close(p_out[1]);
        return -1;
    }

    if (pid == 0) {
        (void)dup2(p_in[0], STDIN_FILENO);
        (void)dup2(p_out[1], STDOUT_FILENO);
        close(p_in[0]); close(p_in[1]);
        close(p_out[0]); close(p_out[1]);

        if (opts->ops_filter && opts->ops_filter[0]) {
            execl(opts->engine_path, opts->engine_path,
                  "serve", "--mcp",
                  "--mode", mode_s,
                  "--pillars", pil_s,
                  "--ops", opts->ops_filter,
                  (char *)NULL);
        } else {
            execl(opts->engine_path, opts->engine_path,
                  "serve", "--mcp",
                  "--mode", mode_s,
                  "--pillars", pil_s,
                  (char *)NULL);
        }
        _exit(127);
    }

    close(p_in[0]);
    close(p_out[1]);
    ch->to_child = fdopen(p_in[1], "wb");
    ch->from_child = fdopen(p_out[0], "rb");
    if (!ch->to_child || !ch->from_child) {
        if (ch->to_child) fclose(ch->to_child); else close(p_in[1]);
        if (ch->from_child) fclose(ch->from_child); else close(p_out[0]);
        int status = 0;
        (void)waitpid(pid, &status, 0);
        return -1;
    }
    ch->pid = pid;
    ch->active = 1;
    return 0;
#endif
}

static int mcp_child_exchange(
    mcp_state_t *st,
    const char *req_line,
    size_t req_len)
{
    mcp_child_t *ch = &st->child;
    if (mcp_child_ensure(ch, st->opts) != 0) return -1;

#ifdef _WIN32
    size_t sent = 0;
    while (sent < req_len) {
        DWORD chunk = (req_len - sent > FRDC_MCP_WIN_IO_CHUNK)
            ? FRDC_MCP_WIN_IO_CHUNK
            : (DWORD)(req_len - sent);
        DWORD written = 0;
        if (!WriteFile(ch->h_in_wr, req_line + sent, chunk, &written, NULL) || written == 0) {
            mcp_child_close(ch);
            return -1;
        }
        sent += (size_t)written;
    }
    const char nl = '\n';
    DWORD nl_written = 0;
    if (!WriteFile(ch->h_in_wr, &nl, 1, &nl_written, NULL) || nl_written != 1) {
        mcp_child_close(ch);
        return -1;
    }

    size_t cap = 4096U;
    size_t len = 0;
    char *rbuf = (char *)malloc(cap);
    if (!rbuf) return -1;

    for (;;) {
        char c = 0;
        DWORD nread = 0;
        if (!ReadFile(ch->h_out_rd, &c, 1, &nread, NULL) || nread == 0) {
            free(rbuf);
            mcp_child_close(ch);
            return -1;
        }
        if (c == '\n') break;
        if (len + 2U > cap) {
            if (cap >= (size_t)FRDIPC_MAX_PAYLOAD) {
                free(rbuf);
                mcp_child_close(ch);
                return -1;
            }
            size_t ncap = cap * 2U;
            if (ncap > (size_t)FRDIPC_MAX_PAYLOAD) ncap = (size_t)FRDIPC_MAX_PAYLOAD;
            char *nbuf = (char *)realloc(rbuf, ncap);
            if (!nbuf) {
                free(rbuf);
                mcp_child_close(ch);
                return -1;
            }
            rbuf = nbuf;
            cap = ncap;
        }
        rbuf[len++] = c;
    }
    while (len > 0 && rbuf[len - 1] == '\r') len--;
    rbuf[len] = '\0';
    mcp_emit_line(st, rbuf, len);
    free(rbuf);
    return 0;
#else
    if (fwrite(req_line, 1, req_len, ch->to_child) != req_len ||
        fputc('\n', ch->to_child) == EOF ||
        fflush(ch->to_child) != 0) {
        mcp_child_close(ch);
        return -1;
    }

    char *rbuf = NULL;
    size_t rcap = 0;
    size_t rlen = 0;
    int rr = mcp_read_fp_line(ch->from_child, &rbuf, &rcap, &rlen);
    if (rr <= 0) {
        free(rbuf);
        mcp_child_close(ch);
        return -1;
    }
    mcp_emit_line(st, rbuf, rlen);
    free(rbuf);
    return 0;
#endif
}

/* -------------------------------------------------------------------------
 * Persistent FRDIPC framing, progress rate-limiting, cancel, & disconnect
 * ------------------------------------------------------------------------- */

static int mcp_ipc_ensure_open(mcp_state_t *st) {
    if (!st || !st->opts->use_daemon) return -1;
    if (st->ipc_conn.open) return 0;

    if (!st->has_sock_path) {
        if (frdc_resolve_socket_path(NULL, st->sock_path, sizeof(st->sock_path)) != 0) {
            return -1;
        }
        st->has_sock_path = 1;
    }

    char err_buf[256];
    if (frdc_ipc_open_persistent(
            st->sock_path,
            st->opts->engine_path,
            1,
            &st->ipc_conn,
            err_buf,
            sizeof(err_buf)) != 0) {
        return -1;
    }

#ifndef _WIN32
    {
        int fl = fcntl(st->ipc_conn.fd, F_GETFL, 0);
        if (fl < 0 || fcntl(st->ipc_conn.fd, F_SETFL, fl | O_NONBLOCK) != 0) {
            frdc_ipc_close_persistent(&st->ipc_conn);
            return -1;
        }
    }
#endif

    mcp_buf_clear(&st->ipc_tx);
    mcp_buf_clear(&st->ipc_rx);
    return 0;
}

static int mcp_enqueue_ipc_frame(
    mcp_state_t *st,
    uint8_t msg_type,
    uint16_t flags,
    uint32_t req_id,
    const uint8_t *payload,
    uint32_t payload_len)
{
    if (!st || !st->ipc_conn.open || payload_len > FRDIPC_MAX_PAYLOAD) return -1;
    if (payload_len > 0 && !payload) return -1;

    size_t total = (size_t)FRDIPC_HEADER_SIZE + (size_t)payload_len;
    if (mcp_buf_reserve(&st->ipc_tx, total, FRDC_MCP_MAX_TX_BYTES) != 0) {
        return -1;
    }

    uint8_t hdr[FRDIPC_HEADER_SIZE];
    frdc_ipc_encode_header(hdr, msg_type, flags, req_id, payload_len);
    if (mcp_buf_append(&st->ipc_tx, hdr, FRDIPC_HEADER_SIZE, FRDC_MCP_MAX_TX_BYTES) != 0) {
        return -1;
    }
    if (payload_len > 0 &&
        mcp_buf_append(&st->ipc_tx, payload, (size_t)payload_len, FRDC_MCP_MAX_TX_BYTES) != 0) {
        return -1;
    }
    return 0;
}

static void mcp_enqueue_cancel_req(mcp_state_t *st, uint32_t req_id, const char *reason) {
    if (!st || !st->ipc_conn.open || req_id == 0U) return;
    const char *msg = (reason && reason[0] != '\0') ? reason : "mcp_cancelled";
    size_t len = strlen(msg);
    if (len > 256U) len = 256U;
    (void)mcp_enqueue_ipc_frame(
        st, FRDIPC_MSG_CANCEL_REQ, 0U, req_id, (const uint8_t *)msg, (uint32_t)len);
}

static void mcp_begin_cancel_shutdown(mcp_state_t *st, const char *reason) {
    if (!st || st->cancelling_shutdown) return;
    st->cancelling_shutdown = 1;
    st->cancel_deadline_ms = frdc_monotonic_ms() + FRDC_MCP_CANCEL_FLUSH_TIMEOUT_MS;
    if (st->ipc_conn.open) {
        for (size_t i = 0; i < FRDC_MCP_MAX_INFLIGHT; i++) {
            if (st->slots[i].active && !st->slots[i].detached) {
                mcp_enqueue_cancel_req(st, st->slots[i].req_id, reason);
            }
        }
    }
}

static void mcp_handle_ipc_disconnect(mcp_state_t *st) {
    if (!st) return;
    frdc_ipc_close_persistent(&st->ipc_conn);
    mcp_buf_clear(&st->ipc_tx);
    mcp_buf_clear(&st->ipc_rx);

    for (size_t i = 0; i < FRDC_MCP_MAX_INFLIGHT; i++) {
        if (!st->slots[i].active) continue;
        if (!st->stdout_broken && !st->cancelling_shutdown && st->slots[i].has_id) {
            mcp_emit_slot_error(
                st,
                &st->slots[i],
                -32000,
                "Daemon IPC connection dropped while request was in flight.",
                "env/daemon-disconnected",
                "Retry the request; the proxy will lazily reconnect to the daemon.");
        }
        mcp_slot_release(st, &st->slots[i]);
    }
}

static void mcp_handle_progress_frame(
    mcp_state_t *st,
    uint32_t req_id,
    const uint8_t *payload,
    uint32_t payload_len)
{
    if (!st || st->stdout_broken || st->cancelling_shutdown) return;
    mcp_slot_t *slot = mcp_slot_find_by_req_id(st, req_id);
    if (!slot || !slot->progress_token || !slot->progress_token_json) return;
    if (!payload || payload_len == 0) return;

    yyjson_doc *pdoc = yyjson_read((const char *)payload, (size_t)payload_len, 0);
    if (!pdoc) return;
    yyjson_val *proot = yyjson_doc_get_root(pdoc);
    if (!proot || !yyjson_is_obj(proot)) {
        yyjson_doc_free(pdoc);
        return;
    }

    yyjson_val *v_prog = yyjson_obj_get(proot, "progress");
    yyjson_val *v_total = yyjson_obj_get(proot, "total");
    yyjson_val *v_msg = yyjson_obj_get(proot, "message");

    bool has_prog = (v_prog != NULL && yyjson_is_num(v_prog));
    bool has_total = (v_total != NULL && yyjson_is_num(v_total));
    bool is_final = (has_prog && has_total &&
                     yyjson_get_num(v_total) > 0.0 &&
                     yyjson_get_num(v_prog) >= yyjson_get_num(v_total));

    uint64_t now_ms = mcp_now_ms_u64();
    if (!is_final && slot->has_emitted_progress &&
        now_ms >= slot->last_progress_ms &&
        (now_ms - slot->last_progress_ms) < FRDC_MCP_PROGRESS_MIN_INTERVAL_MS) {
        yyjson_doc_free(pdoc);
        return;
    }

    yyjson_doc *pt_doc = yyjson_read(
        slot->progress_token_json, strlen(slot->progress_token_json), 0);
    yyjson_val *pt_root = pt_doc ? yyjson_doc_get_root(pt_doc) : NULL;
    if (!pt_root) {
        if (pt_doc) yyjson_doc_free(pt_doc);
        yyjson_doc_free(pdoc);
        return;
    }

    yyjson_mut_doc *ndoc = yyjson_mut_doc_new(NULL);
    if (ndoc) {
        yyjson_mut_val *nroot = yyjson_mut_obj(ndoc);
        yyjson_mut_doc_set_root(ndoc, nroot);
        yyjson_mut_obj_add_str(ndoc, nroot, "jsonrpc", "2.0");
        yyjson_mut_obj_add_str(ndoc, nroot, "method", "notifications/progress");

        yyjson_mut_val *params = yyjson_mut_obj(ndoc);
        yyjson_mut_val *pt_cp = yyjson_val_mut_copy(ndoc, pt_root);
        if (pt_cp) {
            yyjson_mut_obj_add_val(ndoc, params, "progressToken", pt_cp);
        } else {
            yyjson_mut_obj_add_str(ndoc, params, "progressToken", slot->progress_token);
        }

        if (has_prog) {
            yyjson_mut_val *pcp = yyjson_val_mut_copy(ndoc, v_prog);
            if (pcp) {
                yyjson_mut_obj_add_val(ndoc, params, "progress", pcp);
            } else {
                yyjson_mut_obj_add_int(ndoc, params, "progress", 0);
            }
        } else {
            yyjson_mut_obj_add_int(ndoc, params, "progress", 0);
        }

        if (has_total) {
            yyjson_mut_val *tcp = yyjson_val_mut_copy(ndoc, v_total);
            if (tcp) {
                yyjson_mut_obj_add_val(ndoc, params, "total", tcp);
            }
        }
        if (v_msg && yyjson_is_str(v_msg)) {
            yyjson_mut_obj_add_strn(
                ndoc, params, "message", yyjson_get_str(v_msg), yyjson_get_len(v_msg));
        }

        yyjson_mut_obj_add_val(ndoc, nroot, "params", params);

        slot->last_progress_ms = now_ms;
        slot->has_emitted_progress = true;
        mcp_emit_mut_doc(st, ndoc);
        yyjson_mut_doc_free(ndoc);
    }

    yyjson_doc_free(pt_doc);
    yyjson_doc_free(pdoc);
}

static void mcp_dispatch_ipc_frame(
    mcp_state_t *st,
    const frdc_ipc_frame_t *hdr,
    const uint8_t *payload)
{
    if (!st || !hdr) return;

    if (hdr->msg_type == FRDIPC_MSG_PROGRESS) {
        mcp_handle_progress_frame(st, hdr->req_id, payload, hdr->payload_len);
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_MCP_RESULT) {
        mcp_slot_t *slot = mcp_slot_find_by_req_id(st, hdr->req_id);
        if (!slot) return;
        bool should_emit = slot->has_id && !st->stdout_broken && !st->cancelling_shutdown;
        if (should_emit && payload && hdr->payload_len > 0) {
            mcp_slot_release(st, slot);
            mcp_emit_line(st, (const char *)payload, (size_t)hdr->payload_len);
        } else if (should_emit) {
            mcp_emit_slot_error(
                st,
                slot,
                -32000,
                "Daemon returned an empty MCP response payload.",
                "env/daemon-empty-response",
                "Retry the request or inspect daemon status via 'frdc daemon status'.");
            mcp_slot_release(st, slot);
        } else {
            mcp_slot_release(st, slot);
        }
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_REJECTED) {
        mcp_slot_t *slot = mcp_slot_find_by_req_id(st, hdr->req_id);
        if (!slot) return;
        bool should_emit = slot->has_id && !st->stdout_broken && !st->cancelling_shutdown;
        if (should_emit) {
            const char *code_s = "env/queue-full";
            const char *msg_s = "Request rejected by Overwatch broker.";
            const char *hint_s = "Retry after backoff or adjust resource budgets.";
            yyjson_doc *rdoc = (payload && hdr->payload_len > 0U)
                ? yyjson_read((const char *)payload, (size_t)hdr->payload_len, 0) : NULL;
            yyjson_val *rroot = rdoc ? yyjson_doc_get_root(rdoc) : NULL;
            if (rroot && yyjson_is_obj(rroot)) {
                yyjson_val *vc = yyjson_obj_get(rroot, "code");
                yyjson_val *vm = yyjson_obj_get(rroot, "message");
                yyjson_val *vh = yyjson_obj_get(rroot, "fix_hint");
                if (vc && yyjson_is_str(vc)) code_s = yyjson_get_str(vc);
                if (vm && yyjson_is_str(vm)) msg_s = yyjson_get_str(vm);
                if (vh && yyjson_is_str(vh)) hint_s = yyjson_get_str(vh);
            }
            mcp_emit_slot_error(st, slot, -32000, msg_s, code_s, hint_s);
            if (rdoc) yyjson_doc_free(rdoc);
        }
        mcp_slot_release(st, slot);
        return;
    }

    if (hdr->msg_type == FRDIPC_MSG_JOB_ACCEPTED) {
        mcp_slot_t *slot = mcp_slot_find_by_req_id(st, hdr->req_id);
        if (!slot) return;
        bool should_emit = slot->has_id && !st->stdout_broken && !st->cancelling_shutdown;
        if (should_emit && payload && hdr->payload_len > 0U) {
            yyjson_doc *id_doc = (slot->jsonrpc_id && slot->jsonrpc_id[0] != '\0')
                ? yyjson_read(slot->jsonrpc_id, strlen(slot->jsonrpc_id), 0) : NULL;
            yyjson_val *id_val = id_doc ? yyjson_doc_get_root(id_doc) : NULL;
            mcp_emit_tool_text(st, id_val, (const char *)payload, (size_t)hdr->payload_len, false);
            if (id_doc) yyjson_doc_free(id_doc);
        }
        mcp_slot_release(st, slot);
        return;
    }

    /* FRDIPC_MSG_PONG (e.g. CANCEL_REQ acknowledgement) and other frames are ignored */
}

static int mcp_process_ipc_rx(mcp_state_t *st) {
    while (st->ipc_rx.len >= FRDIPC_HEADER_SIZE) {
        const uint8_t *raw_hdr = st->ipc_rx.data + st->ipc_rx.head;
        frdc_ipc_frame_t hdr;
        memset(&hdr, 0, sizeof(hdr));
        char err_buf[128];
        size_t hdr_size = (size_t)FRDIPC_HEADER_SIZE;
        if (raw_hdr[4] == (uint8_t)FRDIPC_VERSION_3) {
            if (st->ipc_rx.len < FRDIPC_HEADER_V3_SIZE) {
                break;
            }
            hdr_size = (size_t)FRDIPC_HEADER_V3_SIZE;
            if (frdc_ipc_decode_header_v3(raw_hdr, &hdr, err_buf, sizeof(err_buf)) != 0) {
                return -1;
            }
        } else if (frdc_ipc_decode_header(raw_hdr, &hdr, err_buf, sizeof(err_buf)) != 0) {
            return -1;
        }
        size_t total = hdr_size + (size_t)hdr.payload_len;
        if (st->ipc_rx.len < total) {
            break;
        }
        const uint8_t *payload = (hdr.payload_len > 0)
            ? (raw_hdr + hdr_size)
            : NULL;
        mcp_dispatch_ipc_frame(st, &hdr, payload);
        mcp_buf_consume(&st->ipc_rx, total);
    }
    return 0;
}

/* -------------------------------------------------------------------------
 * Forward compute tools/call asynchronously over persistent FRDIPC v2 link
 * ------------------------------------------------------------------------- */

static void mcp_forward_compute_call(
    mcp_state_t *st,
    yyjson_val *msg_root,
    yyjson_val *params_val,
    yyjson_val *id_val,
    const char *raw_line,
    size_t raw_len)
{
    mcp_slot_t *slot = mcp_slot_alloc(st);
    if (!slot) {
        mcp_emit_overload_error(st, id_val);
        return;
    }

    if (st->opts->use_daemon && mcp_ipc_ensure_open(st) == 0) {
        char cwd_buf[FRDC_PATH_MAX];
        cwd_buf[0] = '\0';
#ifdef _WIN32
        if (!_getcwd(cwd_buf, (int)sizeof(cwd_buf))) cwd_buf[0] = '\0';
#else
        if (!getcwd(cwd_buf, sizeof(cwd_buf))) cwd_buf[0] = '\0';
#endif

        yyjson_val *pt_val = NULL;
        bool is_detached = false;
        if (params_val && yyjson_is_obj(params_val)) {
            yyjson_val *meta = yyjson_obj_get(params_val, "_meta");
            if (meta && yyjson_is_obj(meta)) {
                yyjson_val *cand = yyjson_obj_get(meta, "progressToken");
                if (cand && (yyjson_is_str(cand) || yyjson_is_int(cand) || yyjson_is_uint(cand))) {
                    pt_val = cand;
                }
                yyjson_val *det = yyjson_obj_get(meta, "detached");
                if (det && yyjson_is_bool(det) && yyjson_get_bool(det)) {
                    is_detached = true;
                }
            }
        }

        yyjson_mut_doc *wdoc = yyjson_mut_doc_new(NULL);
        if (!wdoc) {
            mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
            return;
        }

        yyjson_mut_val *wroot = yyjson_mut_obj(wdoc);
        yyjson_mut_doc_set_root(wdoc, wroot);
        yyjson_mut_obj_add_str(wdoc, wroot, "mode", mcp_mode_str(st->opts->mode));
        yyjson_mut_obj_add_str(
            wdoc, wroot, "pillars",
            (st->opts->pillars_raw && st->opts->pillars_raw[0]) ? st->opts->pillars_raw : "all");
        if (st->opts->ops_filter && st->opts->ops_filter[0]) {
            yyjson_mut_obj_add_str(wdoc, wroot, "ops_filter", st->opts->ops_filter);
        } else {
            yyjson_mut_obj_add_null(wdoc, wroot, "ops_filter");
        }
        if (cwd_buf[0] != '\0') {
            yyjson_mut_obj_add_str(wdoc, wroot, "cwd", cwd_buf);
        }
        const char *data_root = getenv("FRDC_DATA_ROOT");
        if (data_root && data_root[0] != '\0') {
            yyjson_mut_obj_add_str(wdoc, wroot, "data_root", data_root);
        }
        yyjson_mut_val *env_obj = yyjson_mut_obj(wdoc);
        if (st->has_sock_path && st->sock_path[0] != '\0') {
            yyjson_mut_obj_add_str(wdoc, env_obj, "FRDC_SOCKET", st->sock_path);
        }
        if (data_root && data_root[0] != '\0') {
            yyjson_mut_obj_add_str(wdoc, env_obj, "FRDC_DATA_ROOT", data_root);
        }
        static const char *const mcp_fwd_env_keys[] = {
            "HOME",
            "USERPROFILE",
            "FRDC_WORKER_MEM_BUDGET_MB",
            "FRDC_MAX_OUTPUT_BYTES",
            "FRDC_CACHE_PACK",
            "FRDC_AGENT_ID",
        };
        for (size_t ei = 0U; ei < sizeof(mcp_fwd_env_keys) / sizeof(mcp_fwd_env_keys[0]); ei++) {
            const char *ek = mcp_fwd_env_keys[ei];
            const char *ev = getenv(ek);
            if (ev && ev[0] != '\0') {
                yyjson_mut_obj_add_str(wdoc, env_obj, ek, ev);
            }
        }
        yyjson_mut_obj_add_val(wdoc, wroot, "env", env_obj);

        char agent_buf[64];
        mcp_effective_agent_id(st, agent_buf, sizeof(agent_buf));
        yyjson_mut_obj_add_str(wdoc, wroot, "agent_id", agent_buf);
        yyjson_mut_obj_add_sint(wdoc, wroot, "max_output_bytes", st->max_output_bytes);

        if (pt_val) {
            yyjson_mut_val *pt_cp = yyjson_val_mut_copy(wdoc, pt_val);
            if (pt_cp) {
                yyjson_mut_obj_add_val(wdoc, wroot, "progress_token", pt_cp);
            }
        }

        yyjson_mut_val *msg_cp = yyjson_val_mut_copy(wdoc, msg_root);
        if (msg_cp) {
            yyjson_mut_obj_add_val(wdoc, wroot, "message", msg_cp);
        }

        size_t plen = 0;
        char *pjson = yyjson_mut_write(wdoc, 0, &plen);
        yyjson_mut_doc_free(wdoc);

        if (!pjson || plen > (size_t)FRDIPC_MAX_PAYLOAD) {
            free(pjson);
            mcp_emit_error(
                st, id_val, -32603,
                "Failed to serialize MCP call payload or payload exceeds maximum frame size.",
                NULL, NULL);
            return;
        }

        char *id_json = NULL;
        if (id_val) {
            id_json = yyjson_val_write(id_val, 0, NULL);
            if (!id_json) {
                free(pjson);
                mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
                return;
            }
        }

        char *pt_json = NULL;
        char *pt_str = NULL;
        if (pt_val) {
            pt_json = yyjson_val_write(pt_val, 0, NULL);
            if (pt_json) {
                if (yyjson_is_str(pt_val)) {
                    pt_str = mcp_memdup_str(yyjson_get_str(pt_val), yyjson_get_len(pt_val));
                } else {
                    pt_str = mcp_memdup_str(pt_json, strlen(pt_json));
                }
            }
            if (!pt_json || !pt_str) {
                free(pt_json);
                free(pt_str);
                free(id_json);
                free(pjson);
                mcp_emit_error(st, id_val, -32603, "Internal error: out of memory", NULL, NULL);
                return;
            }
        }

        uint32_t rid = mcp_next_req_id(st);
        if (mcp_enqueue_ipc_frame(
                st,
                FRDIPC_MSG_MCP_CALL,
                0U,
                rid,
                (const uint8_t *)pjson,
                (uint32_t)plen) != 0) {
            free(pt_json);
            free(pt_str);
            free(id_json);
            free(pjson);
            mcp_emit_error(
                st, id_val, -32603,
                "Internal error: IPC transmit buffer full.",
                NULL, NULL);
            return;
        }
        free(pjson);

        memset(slot, 0, sizeof(*slot));
        slot->active = true;
        slot->detached = is_detached;
        slot->has_id = (id_val != NULL);
        slot->has_emitted_progress = false;
        slot->req_id = rid;
        slot->stream_id = ++st->next_stream_id;
        slot->jsonrpc_id = id_json;
        slot->progress_token = pt_str;
        slot->progress_token_json = pt_json;
        slot->last_progress_ms = 0ULL;
        st->active_slots++;
        return;
    }

    if (mcp_child_exchange(st, raw_line, raw_len) == 0) {
        return;
    }

    mcp_emit_error(
        st,
        id_val,
        -32000,
        "Engine unavailable for MCP compute tool call.",
        "env/daemon-unavailable",
        "Start the daemon via 'frdc daemon start' or ensure sibling frdc-engine is installed.");
}

/* -------------------------------------------------------------------------
 * JSON-RPC 2.0 request / notification router (shared across POSIX & Win32)
 * ------------------------------------------------------------------------- */

static void mcp_handle_notification_cancelled(mcp_state_t *st, yyjson_val *root) {
    yyjson_val *params = yyjson_obj_get(root, "params");
    if (!params || !yyjson_is_obj(params)) return;

    yyjson_val *rid_val = yyjson_obj_get(params, "requestId");
    if (!rid_val || yyjson_is_null(rid_val)) return;
    if (!yyjson_is_str(rid_val) && !yyjson_is_int(rid_val) && !yyjson_is_uint(rid_val)) {
        return;
    }

    const char *reason = "mcp_cancelled";
    yyjson_val *reason_val = yyjson_obj_get(params, "reason");
    if (reason_val && yyjson_is_str(reason_val) && yyjson_get_len(reason_val) > 0) {
        reason = yyjson_get_str(reason_val);
    }

    char *cid_json = yyjson_val_write(rid_val, 0, NULL);
    if (!cid_json) return;

    for (size_t i = 0; i < FRDC_MCP_MAX_INFLIGHT; i++) {
        mcp_slot_t *slot = &st->slots[i];
        if (!slot->active || !slot->jsonrpc_id) continue;
        if (strcmp(slot->jsonrpc_id, cid_json) == 0) {
            if (st->ipc_conn.open) {
                mcp_enqueue_cancel_req(st, slot->req_id, reason);
            }
        }
    }

    free(cid_json);
}

static void mcp_dispatch_json_line(mcp_state_t *st, const char *line, size_t line_len) {
    if (!st || !line) return;

    const char *p = line;
    const char *end = line + line_len;
    while (p < end && (*p == ' ' || *p == '\t' || *p == '\r')) p++;
    while (end > p && (end[-1] == ' ' || end[-1] == '\t' || end[-1] == '\r')) end--;
    if (p == end) return;

    size_t trimmed_len = (size_t)(end - p);
    yyjson_doc *doc = yyjson_read(p, trimmed_len, 0);
    if (!doc) {
        mcp_emit_error(st, NULL, -32700, "Parse error: invalid JSON", NULL, NULL);
        return;
    }

    yyjson_val *root = yyjson_doc_get_root(doc);
    if (!root || !yyjson_is_obj(root)) {
        yyjson_doc_free(doc);
        mcp_emit_error(st, NULL, -32600, "Invalid Request", NULL, NULL);
        return;
    }

    yyjson_val *id_val = yyjson_obj_get(root, "id");
    int has_id = (id_val != NULL);
    yyjson_val *method_val = yyjson_obj_get(root, "method");

    if (!method_val || !yyjson_is_str(method_val)) {
        if (has_id) {
            mcp_emit_error(st, id_val, -32600, "Invalid Request: missing method", NULL, NULL);
        }
        yyjson_doc_free(doc);
        return;
    }

    const char *method = yyjson_get_str(method_val);

    if (strcmp(method, "initialize") == 0) {
        yyjson_val *params_val = yyjson_obj_get(root, "params");
        if (params_val && yyjson_is_obj(params_val)) {
            yyjson_val *ci = yyjson_obj_get(params_val, "clientInfo");
            if (ci && yyjson_is_obj(ci)) {
                yyjson_val *cname = yyjson_obj_get(ci, "name");
                if (cname && yyjson_is_str(cname)) {
                    mcp_trim_copy_n(
                        yyjson_get_str(cname),
                        yyjson_get_len(cname),
                        st->client_agent_id,
                        sizeof(st->client_agent_id));
                }
            }
        }

        yyjson_mut_doc *rdoc = yyjson_mut_doc_new(NULL);
        if (rdoc) {
            yyjson_mut_val *res = yyjson_mut_obj(rdoc);
            yyjson_mut_obj_add_str(
                rdoc, res, "protocolVersion",
                st->pack->mcp_protocol_version ? st->pack->mcp_protocol_version : "2024-11-05");

            yyjson_mut_val *caps = yyjson_mut_obj(rdoc);
            yyjson_mut_val *tools_cap = yyjson_mut_obj(rdoc);
            yyjson_mut_obj_add_bool(rdoc, tools_cap, "listChanged", false);
            yyjson_mut_obj_add_val(rdoc, caps, "tools", tools_cap);

            yyjson_mut_val *res_cap = yyjson_mut_obj(rdoc);
            yyjson_mut_obj_add_bool(rdoc, res_cap, "subscribe", false);
            yyjson_mut_obj_add_bool(rdoc, res_cap, "listChanged", false);
            yyjson_mut_obj_add_val(rdoc, caps, "resources", res_cap);

            yyjson_mut_obj_add_val(rdoc, res, "capabilities", caps);

            yyjson_mut_val *info = yyjson_mut_obj(rdoc);
            yyjson_mut_obj_add_str(rdoc, info, "name", "friedman-cli");
            yyjson_mut_obj_add_str(
                rdoc, info, "version",
                st->pack->cli_version ? st->pack->cli_version : FRDC_CLI_VERSION);
            yyjson_mut_obj_add_val(rdoc, res, "serverInfo", info);

            if (st->pack->mcp_instructions && st->pack->mcp_instructions[0] != '\0') {
                yyjson_mut_obj_add_str(rdoc, res, "instructions", st->pack->mcp_instructions);
            }

            mcp_emit_ok_result(st, id_val, rdoc, res);
            yyjson_mut_doc_free(rdoc);
        }
    } else if (strcmp(method, "notifications/initialized") == 0) {
        /* Notification produces no JSON-RPC response */
    } else if (strcmp(method, "notifications/cancelled") == 0) {
        mcp_handle_notification_cancelled(st, root);
    } else if (strcmp(method, "ping") == 0) {
        yyjson_mut_doc *rdoc = yyjson_mut_doc_new(NULL);
        if (rdoc) {
            yyjson_mut_val *res = yyjson_mut_obj(rdoc);
            mcp_emit_ok_result(st, id_val, rdoc, res);
            yyjson_mut_doc_free(rdoc);
        }
    } else if (strcmp(method, "tools/list") == 0) {
        mcp_handle_tools_list(st, id_val);
    } else if (strcmp(method, "resources/list") == 0) {
        mcp_handle_resources_list(st, id_val);
    } else if (strcmp(method, "resources/templates/list") == 0) {
        mcp_handle_resource_templates_list(st, id_val);
    } else if (strcmp(method, "resources/read") == 0) {
        yyjson_val *params_val = yyjson_obj_get(root, "params");
        mcp_handle_resources_read(st, id_val, params_val);
    } else if (strcmp(method, "tools/call") == 0) {
        yyjson_val *params_val = yyjson_obj_get(root, "params");
        if (!params_val || !yyjson_is_obj(params_val)) {
            mcp_emit_error(st, id_val, -32602, "Invalid params: expected object", NULL, NULL);
        } else {
            yyjson_val *name_val = yyjson_obj_get(params_val, "name");
            if (!name_val || !yyjson_is_str(name_val) || yyjson_get_len(name_val) == 0) {
                mcp_emit_error(st, id_val, -32602, "Invalid params: missing tool name", NULL, NULL);
            } else {
                const char *tname = yyjson_get_str(name_val);
                if (strcmp(tname, "frdc_discover") == 0 ||
                    strcmp(tname, "frdc_schema") == 0) {
                    yyjson_val *args_val = yyjson_obj_get(params_val, "arguments");
                    mcp_handle_local_discover(st, id_val, tname, args_val);
                } else {
                    mcp_forward_compute_call(st, root, params_val, id_val, p, trimmed_len);
                }
            }
        }
    } else if (has_id) {
        char msg[192];
        snprintf(msg, sizeof(msg), "Method not found: %.160s", method);
        mcp_emit_error(st, id_val, -32601, msg, NULL, NULL);
    }

    yyjson_doc_free(doc);
}

/* -------------------------------------------------------------------------
 * Platform Event Loops:
 *   - Windows: 2-thread architecture (stdin reader thread + overlapped pipe)
 *   - POSIX:   single-threaded poll(2) reactor over {STDIN, STDOUT, ipc_fd}
 * ------------------------------------------------------------------------- */

#ifdef _WIN32

typedef struct mcp_win_line_node {
    struct mcp_win_line_node *next;
    char                     *line;
    size_t                    len;
    int                       too_large;
} mcp_win_line_node_t;

typedef struct {
    CRITICAL_SECTION     cs;
    HANDLE               ev_notify;
    mcp_win_line_node_t *head;
    mcp_win_line_node_t *tail;
    int                  eof;
} mcp_win_queue_t;

typedef struct {
    OVERLAPPED ov_rd;
    OVERLAPPED ov_wr;
    HANDLE     ev_rd;
    HANDLE     ev_wr;
    int        rd_pending;
    int        wr_pending;
    uint8_t    rd_chunk[16384];
    uint8_t    wr_chunk[FRDC_MCP_WIN_IO_CHUNK];
} mcp_win_pipe_io_t;

static volatile LONG g_mcp_win_stop = 0;

static BOOL WINAPI mcp_win_ctrl_handler(DWORD ctrl_type) {
    if (ctrl_type == CTRL_C_EVENT ||
        ctrl_type == CTRL_BREAK_EVENT ||
        ctrl_type == CTRL_CLOSE_EVENT ||
        ctrl_type == CTRL_SHUTDOWN_EVENT) {
        InterlockedExchange(&g_mcp_win_stop, 1);
        return TRUE;
    }
    return FALSE;
}

static void mcp_win_queue_push(mcp_win_queue_t *q, char *line, size_t len, int too_large) {
    mcp_win_line_node_t *node = (mcp_win_line_node_t *)malloc(sizeof(*node));
    if (!node) {
        free(line);
        return;
    }
    node->next = NULL;
    node->line = line;
    node->len = len;
    node->too_large = too_large;

    EnterCriticalSection(&q->cs);
    if (q->tail) {
        q->tail->next = node;
    } else {
        q->head = node;
    }
    q->tail = node;
    SetEvent(q->ev_notify);
    LeaveCriticalSection(&q->cs);
}

static DWORD WINAPI mcp_win_stdin_thread(LPVOID arg) {
    mcp_win_queue_t *q = (mcp_win_queue_t *)arg;
    HANDLE h_in = GetStdHandle(STD_INPUT_HANDLE);
    mcp_buf_t rx;
    mcp_buf_init(&rx);
    int discarding = 0;
    uint8_t chunk[8192];

    if (h_in != NULL && h_in != INVALID_HANDLE_VALUE) {
        for (;;) {
            DWORD nread = 0;
            BOOL ok = ReadFile(h_in, chunk, (DWORD)sizeof(chunk), &nread, NULL);
            if (!ok || nread == 0) {
                break;
            }

            size_t off = 0;
            size_t avail = (size_t)nread;
            while (off < avail) {
                if (discarding) {
                    const uint8_t *nl = (const uint8_t *)memchr(
                        chunk + off, '\n', avail - off);
                    if (!nl) {
                        off = avail;
                    } else {
                        off = (size_t)(nl - chunk) + 1U;
                        discarding = 0;
                    }
                    continue;
                }

                size_t seg_len = avail - off;
                const uint8_t *nl = (const uint8_t *)memchr(chunk + off, '\n', seg_len);
                if (nl) {
                    size_t take = (size_t)(nl - (chunk + off));
                    if (rx.len + take > FRDC_MCP_MAX_RX_BYTES) {
                        mcp_buf_clear(&rx);
                        mcp_win_queue_push(q, NULL, 0, 1);
                    } else {
                        if (take > 0 &&
                            mcp_buf_append(&rx, chunk + off, take, FRDC_MCP_MAX_RX_BYTES) != 0) {
                            mcp_buf_clear(&rx);
                            mcp_win_queue_push(q, NULL, 0, 1);
                        } else {
                            size_t llen = rx.len;
                            const char *base = (llen > 0)
                                ? (const char *)(rx.data + rx.head)
                                : "";
                            while (llen > 0 && base[llen - 1] == '\r') llen--;
                            char *copy = mcp_memdup_str(base, llen);
                            mcp_buf_clear(&rx);
                            if (copy) {
                                mcp_win_queue_push(q, copy, llen, 0);
                            }
                        }
                    }
                    off += take + 1U;
                } else {
                    if (rx.len + seg_len > FRDC_MCP_MAX_RX_BYTES) {
                        mcp_buf_clear(&rx);
                        mcp_win_queue_push(q, NULL, 0, 1);
                        discarding = 1;
                    } else if (mcp_buf_append(
                                   &rx, chunk + off, seg_len, FRDC_MCP_MAX_RX_BYTES) != 0) {
                        mcp_buf_clear(&rx);
                        mcp_win_queue_push(q, NULL, 0, 1);
                        discarding = 1;
                    }
                    off = avail;
                }
            }
        }
    }

    if (!discarding && rx.len > 0) {
        size_t llen = rx.len;
        const char *base = (const char *)(rx.data + rx.head);
        while (llen > 0 && base[llen - 1] == '\r') llen--;
        char *copy = mcp_memdup_str(base, llen);
        if (copy) {
            mcp_win_queue_push(q, copy, llen, 0);
        }
    }

    mcp_buf_free(&rx);

    EnterCriticalSection(&q->cs);
    q->eof = 1;
    SetEvent(q->ev_notify);
    LeaveCriticalSection(&q->cs);
    return 0;
}

static void mcp_win_cancel_pending_pipe_io(mcp_state_t *st, mcp_win_pipe_io_t *pio) {
    if (!st || !pio) return;
    if (st->ipc_conn.open && st->ipc_conn.handle &&
        (HANDLE)st->ipc_conn.handle != INVALID_HANDLE_VALUE &&
        (pio->rd_pending || pio->wr_pending)) {
        HANDLE h_pipe = (HANDLE)st->ipc_conn.handle;
        (void)CancelIoEx(h_pipe, NULL);
        DWORD dummy = 0;
        if (pio->rd_pending) {
            (void)GetOverlappedResult(h_pipe, &pio->ov_rd, &dummy, TRUE);
            pio->rd_pending = 0;
        }
        if (pio->wr_pending) {
            (void)GetOverlappedResult(h_pipe, &pio->ov_wr, &dummy, TRUE);
            pio->wr_pending = 0;
        }
    } else {
        pio->rd_pending = 0;
        pio->wr_pending = 0;
    }
}

static void mcp_win_pipe_disconnect(mcp_state_t *st, mcp_win_pipe_io_t *pio) {
    mcp_win_cancel_pending_pipe_io(st, pio);
    mcp_handle_ipc_disconnect(st);
}

static void mcp_win_start_pipe_io(mcp_state_t *st, mcp_win_pipe_io_t *pio) {
    if (!st->ipc_conn.open) return;
    HANDLE h_pipe = (HANDLE)st->ipc_conn.handle;

    /* Start overlapped writes until pending or ipc_tx drained */
    int wr_budget = 16;
    while (st->ipc_conn.open && !pio->wr_pending && st->ipc_tx.len > 0 && wr_budget-- > 0) {
        size_t chunk = (st->ipc_tx.len > FRDC_MCP_WIN_IO_CHUNK)
            ? FRDC_MCP_WIN_IO_CHUNK
            : st->ipc_tx.len;
        memcpy(pio->wr_chunk, st->ipc_tx.data + st->ipc_tx.head, chunk);
        mcp_buf_consume(&st->ipc_tx, chunk);

        memset(&pio->ov_wr, 0, sizeof(pio->ov_wr));
        pio->ov_wr.hEvent = pio->ev_wr;
        ResetEvent(pio->ev_wr);

        DWORD written = 0;
        BOOL ok = WriteFile(h_pipe, pio->wr_chunk, (DWORD)chunk, &written, &pio->ov_wr);
        if (ok) {
            if (written != (DWORD)chunk) {
                mcp_win_pipe_disconnect(st, pio);
                return;
            }
        } else {
            DWORD err = GetLastError();
            if (err == ERROR_IO_PENDING) {
                pio->wr_pending = 1;
            } else {
                mcp_win_pipe_disconnect(st, pio);
                return;
            }
        }
    }

    /* Start overlapped reads when not shutting down */
    int rd_budget = 16;
    while (st->ipc_conn.open && !pio->rd_pending && !st->cancelling_shutdown && rd_budget-- > 0) {
        memset(&pio->ov_rd, 0, sizeof(pio->ov_rd));
        pio->ov_rd.hEvent = pio->ev_rd;
        ResetEvent(pio->ev_rd);

        DWORD nread = 0;
        BOOL ok = ReadFile(
            h_pipe, pio->rd_chunk, (DWORD)sizeof(pio->rd_chunk), &nread, &pio->ov_rd);
        if (ok) {
            if (nread == 0) {
                mcp_win_pipe_disconnect(st, pio);
                return;
            }
            if (mcp_buf_append(
                    &st->ipc_rx, pio->rd_chunk, (size_t)nread, FRDC_MCP_MAX_RX_BYTES) != 0 ||
                mcp_process_ipc_rx(st) != 0) {
                mcp_win_pipe_disconnect(st, pio);
                return;
            }
        } else {
            DWORD err = GetLastError();
            if (err == ERROR_IO_PENDING) {
                pio->rd_pending = 1;
            } else {
                mcp_win_pipe_disconnect(st, pio);
                return;
            }
        }
    }
}

static void mcp_win_drain_queue(mcp_state_t *st, mcp_win_queue_t *q) {
    mcp_win_line_node_t *batch = NULL;
    int hit_eof = 0;

    EnterCriticalSection(&q->cs);
    batch = q->head;
    q->head = NULL;
    q->tail = NULL;
    hit_eof = q->eof;
    if (!hit_eof) {
        ResetEvent(q->ev_notify);
    }
    LeaveCriticalSection(&q->cs);

    while (batch) {
        mcp_win_line_node_t *next = batch->next;
        if (!st->cancelling_shutdown && !st->stdout_broken) {
            if (batch->too_large) {
                mcp_emit_error(st, NULL, -32700, "Parse error: line too large", NULL, NULL);
            } else if (batch->line) {
                mcp_dispatch_json_line(st, batch->line, batch->len);
            }
        }
        free(batch->line);
        free(batch);
        batch = next;
    }

    if (hit_eof) {
        st->stdin_eof = 1;
    }
}

static int mcp_run_windows(mcp_state_t *st) {
    InitializeCriticalSection(&st->stdout_cs);
    st->stdout_cs_init = 1;

    mcp_win_queue_t *q = (mcp_win_queue_t *)calloc(1, sizeof(*q));
    if (!q) {
        DeleteCriticalSection(&st->stdout_cs);
        st->stdout_cs_init = 0;
        return 1;
    }
    InitializeCriticalSection(&q->cs);
    q->ev_notify = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!q->ev_notify) {
        DeleteCriticalSection(&q->cs);
        free(q);
        DeleteCriticalSection(&st->stdout_cs);
        st->stdout_cs_init = 0;
        return 1;
    }

    mcp_win_pipe_io_t pio;
    memset(&pio, 0, sizeof(pio));
    pio.ev_rd = CreateEventW(NULL, TRUE, FALSE, NULL);
    pio.ev_wr = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!pio.ev_rd || !pio.ev_wr) {
        if (pio.ev_rd) CloseHandle(pio.ev_rd);
        if (pio.ev_wr) CloseHandle(pio.ev_wr);
        CloseHandle(q->ev_notify);
        DeleteCriticalSection(&q->cs);
        free(q);
        DeleteCriticalSection(&st->stdout_cs);
        st->stdout_cs_init = 0;
        return 1;
    }

    InterlockedExchange(&g_mcp_win_stop, 0);
    BOOL ctrl_installed = SetConsoleCtrlHandler(mcp_win_ctrl_handler, TRUE);

    HANDLE h_stdin_thread = CreateThread(NULL, 0, mcp_win_stdin_thread, q, 0, NULL);
    if (!h_stdin_thread) {
        if (ctrl_installed) SetConsoleCtrlHandler(mcp_win_ctrl_handler, FALSE);
        CloseHandle(pio.ev_rd);
        CloseHandle(pio.ev_wr);
        CloseHandle(q->ev_notify);
        DeleteCriticalSection(&q->cs);
        free(q);
        DeleteCriticalSection(&st->stdout_cs);
        st->stdout_cs_init = 0;
        return 1;
    }

    for (;;) {
        if (InterlockedCompareExchange(&g_mcp_win_stop, 0, 0) != 0 ||
            st->stdout_broken ||
            (st->stdin_eof && st->cancel_on_eof)) {
            if (!st->cancelling_shutdown) {
                const char *reason = (InterlockedCompareExchange(&g_mcp_win_stop, 0, 0) != 0)
                    ? "sigint"
                    : (st->stdout_broken ? "client_disconnected" : "stdin_eof");
                mcp_begin_cancel_shutdown(st, reason);
            }
        }

        if (!st->cancelling_shutdown && st->stdin_eof && st->active_slots == 0 &&
            (!st->ipc_conn.open || (st->ipc_tx.len == 0 && !pio.wr_pending))) {
            break;
        }

        mcp_win_start_pipe_io(st, &pio);

        if (st->cancelling_shutdown) {
            if (!st->ipc_conn.open ||
                (st->ipc_tx.len == 0 && !pio.wr_pending) ||
                frdc_monotonic_ms() >= st->cancel_deadline_ms) {
                break;
            }
        } else if (st->stdin_eof && st->active_slots == 0 &&
                   (!st->ipc_conn.open || (st->ipc_tx.len == 0 && !pio.wr_pending))) {
            break;
        }

        HANDLE waits[3];
        DWORD nwaits = 0;

        if (!st->stdin_eof && !st->cancelling_shutdown) {
            waits[nwaits++] = q->ev_notify;
        }
        if (st->ipc_conn.open && pio.rd_pending) {
            waits[nwaits++] = pio.ev_rd;
        }
        if (st->ipc_conn.open && pio.wr_pending) {
            waits[nwaits++] = pio.ev_wr;
        }

        if (nwaits == 0) {
            break;
        }

        DWORD timeout_ms = 200U;
        if (st->cancelling_shutdown) {
            double rem = st->cancel_deadline_ms - frdc_monotonic_ms();
            if (rem <= 0.0) break;
            timeout_ms = (rem > 250.0) ? 250U : (DWORD)(rem + 1.0);
        }

        DWORD wr = WaitForMultipleObjects(nwaits, waits, FALSE, timeout_ms);
        if (wr == WAIT_TIMEOUT) {
            continue;
        }
        if (wr == WAIT_FAILED) {
            break;
        }

        /* Service all signaled handles fairly to prevent stdin/pipe starvation */
        if (st->ipc_conn.open && pio.wr_pending &&
            WaitForSingleObject(pio.ev_wr, 0) == WAIT_OBJECT_0) {
            DWORD written = 0;
            HANDLE h_pipe = (HANDLE)st->ipc_conn.handle;
            BOOL ok = GetOverlappedResult(h_pipe, &pio.ov_wr, &written, FALSE);
            pio.wr_pending = 0;
            if (!ok || written == 0) {
                mcp_win_pipe_disconnect(st, &pio);
            }
        }
        if (st->ipc_conn.open && pio.rd_pending &&
            WaitForSingleObject(pio.ev_rd, 0) == WAIT_OBJECT_0) {
            DWORD nread = 0;
            HANDLE h_pipe = (HANDLE)st->ipc_conn.handle;
            BOOL ok = GetOverlappedResult(h_pipe, &pio.ov_rd, &nread, FALSE);
            pio.rd_pending = 0;
            if (!ok || nread == 0) {
                mcp_win_pipe_disconnect(st, &pio);
            } else if (mcp_buf_append(
                           &st->ipc_rx, pio.rd_chunk, (size_t)nread,
                           FRDC_MCP_MAX_RX_BYTES) != 0 ||
                       mcp_process_ipc_rx(st) != 0) {
                mcp_win_pipe_disconnect(st, &pio);
            }
        }
        if (!st->stdin_eof && !st->cancelling_shutdown &&
            WaitForSingleObject(q->ev_notify, 0) == WAIT_OBJECT_0) {
            mcp_win_drain_queue(st, q);
        }
    }

    mcp_win_cancel_pending_pipe_io(st, &pio);
    frdc_ipc_close_persistent(&st->ipc_conn);
    CloseHandle(pio.ev_rd);
    CloseHandle(pio.ev_wr);

    if (ctrl_installed) {
        SetConsoleCtrlHandler(mcp_win_ctrl_handler, FALSE);
    }

    if (!st->stdin_eof) {
        (void)CancelSynchronousIo(h_stdin_thread);
    }
    DWORD join_rc = WaitForSingleObject(h_stdin_thread, 250U);
    CloseHandle(h_stdin_thread);
    if (join_rc == WAIT_OBJECT_0) {
        mcp_win_line_node_t *cur = q->head;
        while (cur) {
            mcp_win_line_node_t *nxt = cur->next;
            free(cur->line);
            free(cur);
            cur = nxt;
        }
        CloseHandle(q->ev_notify);
        DeleteCriticalSection(&q->cs);
        free(q);
    }

    DeleteCriticalSection(&st->stdout_cs);
    st->stdout_cs_init = 0;
    return 0;
}

#else /* POSIX */

static volatile sig_atomic_t g_mcp_stop_sig = 0;

static void mcp_posix_stop_handler(int sig) {
    g_mcp_stop_sig = (sig_atomic_t)sig;
}

static int mcp_posix_set_nonblock_if_stream(int fd, int *saved_flags_out) {
    *saved_flags_out = -1;
    struct stat st;
    if (fstat(fd, &st) != 0) return 0;
    if (!S_ISFIFO(st.st_mode) && !S_ISSOCK(st.st_mode)) return 0;
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl < 0) return 0;
    if ((fl & O_NONBLOCK) != 0) return 1;
    if (fcntl(fd, F_SETFL, fl | O_NONBLOCK) == 0) {
        *saved_flags_out = fl;
        return 1;
    }
    return 0;
}

static void mcp_posix_flush_stdout(mcp_state_t *st) {
    while (!st->stdout_broken && st->stdout_tx.len > 0) {
        ssize_t n = write(
            STDOUT_FILENO,
            st->stdout_tx.data + st->stdout_tx.head,
            st->stdout_tx.len);
        if (n > 0) {
            mcp_buf_consume(&st->stdout_tx, (size_t)n);
            continue;
        }
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
        }
        st->stdout_broken = 1;
        mcp_buf_clear(&st->stdout_tx);
        break;
    }
}

static void mcp_posix_flush_ipc_tx(mcp_state_t *st) {
    while (st->ipc_conn.open && st->ipc_tx.len > 0) {
        ssize_t n;
#ifdef MSG_NOSIGNAL
        n = send(
            st->ipc_conn.fd,
            st->ipc_tx.data + st->ipc_tx.head,
            st->ipc_tx.len,
            MSG_NOSIGNAL);
#else
        n = write(
            st->ipc_conn.fd,
            st->ipc_tx.data + st->ipc_tx.head,
            st->ipc_tx.len);
#endif
        if (n > 0) {
            mcp_buf_consume(&st->ipc_tx, (size_t)n);
            continue;
        }
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
        }
        mcp_handle_ipc_disconnect(st);
        break;
    }
}

static void mcp_posix_read_ipc(mcp_state_t *st) {
    uint8_t chunk[16384];
    size_t budget = 256U * 1024U;
    int disconnected = 0;

    while (st->ipc_conn.open && budget > 0) {
        ssize_t n = read(st->ipc_conn.fd, chunk, sizeof(chunk));
        if (n > 0) {
            size_t got = (size_t)n;
            if (mcp_buf_append(&st->ipc_rx, chunk, got, FRDC_MCP_MAX_RX_BYTES) != 0) {
                disconnected = 1;
                break;
            }
            if (mcp_process_ipc_rx(st) != 0) {
                disconnected = 1;
                break;
            }
            budget = (got >= budget) ? 0U : (budget - got);
            continue;
        }
        if (n == 0) {
            disconnected = 1;
            break;
        }
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) break;
        disconnected = 1;
        break;
    }

    if (st->ipc_conn.open && st->ipc_rx.len >= FRDIPC_HEADER_SIZE) {
        if (mcp_process_ipc_rx(st) != 0) {
            disconnected = 1;
        }
    }
    if (disconnected && st->ipc_conn.open) {
        mcp_handle_ipc_disconnect(st);
    }
}

static void mcp_posix_drain_stdin_lines(mcp_state_t *st, int flush_partial_eof) {
    while (!st->cancelling_shutdown && !st->stdout_broken && st->stdin_rx.len > 0) {
        const uint8_t *base = st->stdin_rx.data + st->stdin_rx.head;
        const uint8_t *nl = (const uint8_t *)memchr(base, '\n', st->stdin_rx.len);
        if (!nl) {
            if (flush_partial_eof) {
                size_t llen = st->stdin_rx.len;
                mcp_dispatch_json_line(st, (const char *)base, llen);
                mcp_buf_consume(&st->stdin_rx, llen);
            }
            break;
        }
        size_t llen = (size_t)(nl - base);
        mcp_dispatch_json_line(st, (const char *)base, llen);
        mcp_buf_consume(&st->stdin_rx, llen + 1U);
    }
}

static void mcp_posix_read_stdin(mcp_state_t *st, int stdin_nonblock) {
    uint8_t chunk[16384];
    size_t budget = 64U * 1024U;

    for (;;) {
        ssize_t n = read(STDIN_FILENO, chunk, sizeof(chunk));
        if (n > 0) {
            size_t avail = (size_t)n;
            size_t off = 0;
            while (off < avail) {
                if (st->stdin_discard_line) {
                    const uint8_t *nl = (const uint8_t *)memchr(
                        chunk + off, '\n', avail - off);
                    if (!nl) {
                        off = avail;
                    } else {
                        off = (size_t)(nl - chunk) + 1U;
                        st->stdin_discard_line = 0;
                    }
                    continue;
                }
                size_t rem = avail - off;
                const uint8_t *nl = (const uint8_t *)memchr(chunk + off, '\n', rem);
                size_t take = nl ? ((size_t)(nl - (chunk + off)) + 1U) : rem;
                if (st->stdin_rx.len + take > FRDC_MCP_MAX_RX_BYTES) {
                    mcp_buf_clear(&st->stdin_rx);
                    mcp_emit_error(st, NULL, -32700, "Parse error: line too large", NULL, NULL);
                    if (!nl) {
                        st->stdin_discard_line = 1;
                    }
                    off += take;
                    continue;
                }
                if (mcp_buf_append(&st->stdin_rx, chunk + off, take, FRDC_MCP_MAX_RX_BYTES) != 0) {
                    mcp_buf_clear(&st->stdin_rx);
                    mcp_emit_error(st, NULL, -32700, "Parse error: out of memory", NULL, NULL);
                    if (!nl) {
                        st->stdin_discard_line = 1;
                    }
                    off += take;
                    continue;
                }
                off += take;
                if (nl) {
                    mcp_posix_drain_stdin_lines(st, 0);
                    if (st->cancelling_shutdown || st->stdout_broken) {
                        return;
                    }
                }
            }
            if (!stdin_nonblock) break;
            if (avail >= budget) break;
            budget -= avail;
            continue;
        }
        if (n == 0) {
            st->stdin_eof = 1;
            if (!st->stdin_discard_line) {
                mcp_posix_drain_stdin_lines(st, 1);
            }
            break;
        }
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) break;
        st->stdin_eof = 1;
        break;
    }
}

static int mcp_run_posix(mcp_state_t *st) {
    (void)fflush(stdout);

    int saved_in_fl = -1;
    int saved_out_fl = -1;
    int stdin_nonblock = mcp_posix_set_nonblock_if_stream(STDIN_FILENO, &saved_in_fl);
    (void)mcp_posix_set_nonblock_if_stream(STDOUT_FILENO, &saved_out_fl);

    struct sigaction sa_ign;
    struct sigaction old_pipe;
    struct sigaction sa_stop;
    struct sigaction old_int;
    struct sigaction old_term;
    memset(&sa_ign, 0, sizeof(sa_ign));
    memset(&old_pipe, 0, sizeof(old_pipe));
    memset(&sa_stop, 0, sizeof(sa_stop));
    memset(&old_int, 0, sizeof(old_int));
    memset(&old_term, 0, sizeof(old_term));

    sa_ign.sa_handler = SIG_IGN;
    sigemptyset(&sa_ign.sa_mask);
    int pipe_installed = (sigaction(SIGPIPE, &sa_ign, &old_pipe) == 0);

    sa_stop.sa_handler = mcp_posix_stop_handler;
    sigemptyset(&sa_stop.sa_mask);
    sa_stop.sa_flags = 0; /* Omit SA_RESTART so poll(2) wakes immediately on EINTR */
    g_mcp_stop_sig = 0;
    int int_installed = (sigaction(SIGINT, &sa_stop, &old_int) == 0);
    int term_installed = (sigaction(SIGTERM, &sa_stop, &old_term) == 0);

    for (;;) {
        if (g_mcp_stop_sig != 0 || st->stdout_broken || (st->stdin_eof && st->cancel_on_eof)) {
            if (!st->cancelling_shutdown) {
                const char *reason = "stdin_eof";
                if (g_mcp_stop_sig == SIGTERM) {
                    reason = "sigterm";
                } else if (g_mcp_stop_sig != 0) {
                    reason = "sigint";
                } else if (st->stdout_broken) {
                    reason = "client_disconnected";
                }
                mcp_begin_cancel_shutdown(st, reason);
            }
        }

        /* Opportunistic non-blocking flush minimizes fast-path syscall latency */
        if (st->ipc_conn.open && st->ipc_tx.len > 0) {
            mcp_posix_flush_ipc_tx(st);
        }
        if (!st->stdout_broken && st->stdout_tx.len > 0) {
            mcp_posix_flush_stdout(st);
        }

        if (st->cancelling_shutdown) {
            int ipc_done = (!st->ipc_conn.open || st->ipc_tx.len == 0);
            int out_done = (st->stdout_broken || st->stdout_tx.len == 0);
            if ((ipc_done && out_done) || frdc_monotonic_ms() >= st->cancel_deadline_ms) {
                break;
            }
        } else {
            if (st->stdin_eof && st->active_slots == 0 &&
                (st->stdout_broken || st->stdout_tx.len == 0) &&
                (!st->ipc_conn.open || st->ipc_tx.len == 0)) {
                break;
            }
        }

        struct pollfd pfds[3];
        int pfd_tags[3];
        nfds_t nfds = 0;

        if (!st->stdin_eof && !st->cancelling_shutdown) {
            pfds[nfds].fd = STDIN_FILENO;
            pfds[nfds].events = POLLIN;
            pfds[nfds].revents = 0;
            pfd_tags[nfds] = 1;
            nfds++;
        }
        if (!st->stdout_broken) {
            pfds[nfds].fd = STDOUT_FILENO;
            pfds[nfds].events = (st->stdout_tx.len > 0) ? POLLOUT : 0;
            pfds[nfds].revents = 0;
            pfd_tags[nfds] = 2;
            nfds++;
        }
        if (st->ipc_conn.open) {
            short ev = 0;
            if (!st->cancelling_shutdown) ev = (short)(ev | POLLIN);
            if (st->ipc_tx.len > 0) ev = (short)(ev | POLLOUT);
            if (ev != 0) {
                pfds[nfds].fd = st->ipc_conn.fd;
                pfds[nfds].events = ev;
                pfds[nfds].revents = 0;
                pfd_tags[nfds] = 3;
                nfds++;
            }
        }

        if (nfds == 0) break;

        int timeout_ms = 200;
        if (st->cancelling_shutdown) {
            double rem = st->cancel_deadline_ms - frdc_monotonic_ms();
            if (rem <= 0.0) break;
            timeout_ms = (rem > 250.0) ? 250 : (int)(rem + 1.0);
            if (timeout_ms < 1) timeout_ms = 1;
        }

        int nready = poll(pfds, nfds, timeout_ms);
        if (nready < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (nready == 0) continue;

        for (nfds_t i = 0; i < nfds; i++) {
            short re = pfds[i].revents;
            if (re == 0) continue;

            if (pfd_tags[i] == 2) {
                if ((re & (POLLERR | POLLHUP | POLLNVAL)) != 0) {
                    st->stdout_broken = 1;
                    mcp_buf_clear(&st->stdout_tx);
                } else if ((re & POLLOUT) != 0 && st->stdout_tx.len > 0) {
                    mcp_posix_flush_stdout(st);
                }
            } else if (pfd_tags[i] == 3) {
                if (st->ipc_conn.open && (re & POLLOUT) != 0 && st->ipc_tx.len > 0) {
                    mcp_posix_flush_ipc_tx(st);
                }
                if (st->ipc_conn.open && (re & (POLLIN | POLLHUP | POLLERR)) != 0) {
                    mcp_posix_read_ipc(st);
                } else if (st->ipc_conn.open && (re & POLLNVAL) != 0) {
                    mcp_handle_ipc_disconnect(st);
                }
            } else if (pfd_tags[i] == 1) {
                if (!st->stdin_eof && !st->cancelling_shutdown &&
                    (re & (POLLIN | POLLHUP | POLLERR)) != 0) {
                    mcp_posix_read_stdin(st, stdin_nonblock);
                } else if ((re & POLLNVAL) != 0) {
                    st->stdin_eof = 1;
                }
            }
        }
    }

    if (saved_in_fl >= 0) {
        (void)fcntl(STDIN_FILENO, F_SETFL, saved_in_fl);
    }
    if (saved_out_fl >= 0) {
        (void)fcntl(STDOUT_FILENO, F_SETFL, saved_out_fl);
    }
    if (pipe_installed) (void)sigaction(SIGPIPE, &old_pipe, NULL);
    if (int_installed) (void)sigaction(SIGINT, &old_int, NULL);
    if (term_installed) (void)sigaction(SIGTERM, &old_term, NULL);
    g_mcp_stop_sig = 0;

    return 0;
}

#endif /* _WIN32 */

/* -------------------------------------------------------------------------
 * Public MCP proxy entrypoint
 * ------------------------------------------------------------------------- */

static int mcp_validate_flat_cap(const frdc_pack_t *pack, const frdc_mcp_opts_t *opts) {
    if (!pack || !opts || opts->mode != FRDC_MCP_MODE_FLAT) return 0;

    char seen_names[FRDC_MCP_FLAT_CAP][128];
    size_t seen_count = 0U;
    snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_discover");
    snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_run_dag");
    snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_handle");
    snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_job");
    snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_sweep");

    if (pack->ops && yyjson_is_arr(pack->ops)) {
        size_t idx = 0U, max = 0U;
        yyjson_val *op_obj = NULL;
        yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
            yyjson_val *v_id = yyjson_obj_get(op_obj, "id");
            yyjson_val *v_bit = yyjson_obj_get(op_obj, "bit");
            if (!v_id || !yyjson_is_str(v_id) || !v_bit || !yyjson_is_int(v_bit)) continue;

            uint16_t bit = (uint16_t)yyjson_get_uint(v_bit);
            if (bit == FRDC_PILLAR_CONTROL) continue;
            yyjson_val *v_pil = yyjson_obj_get(op_obj, "pillar");
            if (v_pil && yyjson_is_str(v_pil) && strcmp(yyjson_get_str(v_pil), "control") == 0) {
                continue;
            }
            if ((bit & opts->pillar_mask) == 0U) continue;

            const char *op_id = yyjson_get_str(v_id);
            if (!frdc_ops_filter_matches(op_id, opts->ops_filter)) continue;

            char leaf_name[128];
            mcp_make_flat_leaf_name(op_id, leaf_name, sizeof(leaf_name));
            int dup = 0;
            for (size_t s = 0U; s < seen_count; s++) {
                if (strcmp(seen_names[s], leaf_name) == 0) {
                    dup = 1;
                    break;
                }
            }
            if (dup) continue;
            if (seen_count >= FRDC_MCP_FLAT_CAP) {
                return -1;
            }
            snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "%s", leaf_name);
        }
    }
    return 0;
}

int frdc_mcp_serve(const frdc_pack_t *pack, const frdc_mcp_opts_t *opts) {
    if (!pack || !opts) return 1;

    if (mcp_validate_flat_cap(pack, opts) != 0) {
        frdc_emit_error_envelope(
            pack, "serve", "usage/mcp-flat-cap", 2, 1,
            "MCP flat mode exceeded the hard cap of 64 tools.",
            "mode", "<= 64 tools", "> 64 tools",
            "Scope flat mode with --pillars <p1,p2> or --ops, or switch to --mode all or --mode minimal.",
            0.0);
        return 2;
    }

    mcp_state_t st;
    memset(&st, 0, sizeof(st));
    st.pack = pack;
    st.opts = opts;
    st.max_output_bytes = mcp_parse_max_output_bytes();
    st.cancel_on_eof = mcp_env_is_truthy(getenv("FRDC_MCP_CANCEL_ON_EOF"));
    frdc_ipc_conn_init(&st.ipc_conn);
    mcp_buf_init(&st.ipc_tx);
    mcp_buf_init(&st.ipc_rx);
#ifndef _WIN32
    mcp_buf_init(&st.stdin_rx);
    mcp_buf_init(&st.stdout_tx);
#endif

#ifdef _WIN32
    int rc = mcp_run_windows(&st);
#else
    int rc = mcp_run_posix(&st);
#endif

    frdc_ipc_close_persistent(&st.ipc_conn);
    mcp_child_close(&st.child);
    mcp_slots_free_all(&st);
    mcp_buf_free(&st.ipc_tx);
    mcp_buf_free(&st.ipc_rx);
#ifndef _WIN32
    mcp_buf_free(&st.stdin_rx);
    mcp_buf_free(&st.stdout_tx);
#endif

    return rc;
}
