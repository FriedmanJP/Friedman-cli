/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#if !defined(_WIN32)
#  ifndef _POSIX_C_SOURCE
#    define _POSIX_C_SOURCE 200809L
#  endif
#  include <pthread.h>
#  include <sys/stat.h>
#else
#  include <sys/stat.h>
#  ifndef _WIN32_WINNT
#    define _WIN32_WINNT 0x0601
#  endif
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  include <windows.h>
#endif

#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "search_sqlite.h"
#include "sqlite3.h"
#include "yyjson.h"

#define FRDC_MAX_QUERY_BYTES    1024U
#define FRDC_MAX_TOKENS           32U
#define FRDC_MIN_PREFIX_CHARS      4U
#define FRDC_MAX_LIMIT           200
#define FRDC_SUGGEST_LIMIT         5
#define FRDC_MAX_RELATED           8
#define FRDC_LEV_MAX_LEN         256U

/* -------------------------------------------------------------------------
 * Small C99 helpers (dynamic string buffer, safe copy, rounding)
 * ------------------------------------------------------------------------- */

typedef struct {
    char  *data;
    size_t len;
    size_t cap;
} sbuf_t;

static void sbuf_free(sbuf_t *b) {
    if (!b) return;
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static int sbuf_reserve(sbuf_t *b, size_t extra) {
    if (extra > (size_t)-1 - b->len - 1U) return -1;
    size_t need = b->len + extra + 1U;
    if (need <= b->cap) return 0;
    size_t ncap = (b->cap == 0) ? 128U : b->cap;
    while (ncap < need) {
        if (ncap > ((size_t)-1) / 2U) {
            ncap = need;
            break;
        }
        ncap *= 2U;
    }
    char *nd = (char *)realloc(b->data, ncap);
    if (!nd) return -1;
    b->data = nd;
    b->cap = ncap;
    return 0;
}

static int sbuf_append_n(sbuf_t *b, const char *s, size_t n) {
    if (sbuf_reserve(b, n) != 0) return -1;
    if (n > 0) memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
    return 0;
}

static int sbuf_append_c(sbuf_t *b, char c) {
    return sbuf_append_n(b, &c, 1U);
}

static int sbuf_append_s(sbuf_t *b, const char *s) {
    return s ? sbuf_append_n(b, s, strlen(s)) : 0;
}

static char *c99_strndup(const char *s, size_t n) {
    if (!s) return NULL;
    char *cp = (char *)malloc(n + 1U);
    if (!cp) return NULL;
    if (n > 0) memcpy(cp, s, n);
    cp[n] = '\0';
    return cp;
}

static char *c99_strdup(const char *s) {
    return s ? c99_strndup(s, strlen(s)) : NULL;
}

static const char *col_text_safe(sqlite3_stmt *stmt, int col) {
    const unsigned char *p = sqlite3_column_text(stmt, col);
    return p ? (const char *)p : "";
}

static double round4(double x) {
    if (!isfinite(x)) return 0.0;
    double r = floor(x * 10000.0 + 0.5) / 10000.0;
    return (r == 0.0) ? 0.0 : r;
}

static int ascii_lower_byte(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (int)(c - 'A' + 'a') : (int)c;
}

static int is_token_byte(unsigned char c) {
    if (c >= 0x80U) return 1;
    return (c >= 'a' && c <= 'z') ||
           (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9');
}

static size_t utf8_codepoint_len(const char *s, size_t nbytes) {
    size_t count = 0;
    for (size_t i = 0; i < nbytes; i++) {
        unsigned char c = (unsigned char)s[i];
        if ((c & 0xC0U) != 0x80U) count++;
    }
    return count;
}

static int is_all_ascii_digits(const char *s, size_t nbytes) {
    if (nbytes == 0) return 0;
    for (size_t i = 0; i < nbytes; i++) {
        if (s[i] < '0' || s[i] > '9') return 0;
    }
    return 1;
}

/* -------------------------------------------------------------------------
 * Read-only SQLite URI builder (handles POSIX, Win32 drive letters, UNC)
 * ------------------------------------------------------------------------- */

static int is_uri_unreserved(unsigned char c) {
    return (c >= 'a' && c <= 'z') ||
           (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') ||
           c == '-' || c == '.' || c == '_' || c == '~';
}

static int append_uri_encoded_char(sbuf_t *b, unsigned char c) {
    static const char hex[] = "0123456789ABCDEF";
    if (is_uri_unreserved(c) || c == '/') {
        return sbuf_append_c(b, (char)c);
    }
    char esc[3];
    esc[0] = '%';
    esc[1] = hex[(c >> 4) & 0x0FU];
    esc[2] = hex[c & 0x0FU];
    return sbuf_append_n(b, esc, 3U);
}

static int build_readonly_uri(const char *path_utf8, sbuf_t *out) {
    if (!path_utf8 || path_utf8[0] == '\0') return -1;

    if (strncmp(path_utf8, "file:", 5) == 0) {
        if (sbuf_append_s(out, path_utf8) != 0) return -1;
        if (strstr(path_utf8, "immutable=") == NULL) {
            const char *sep = (strchr(path_utf8, '?') != NULL) ? "&" : "?";
            if (sbuf_append_s(out, sep) != 0) return -1;
            if (sbuf_append_s(out, "immutable=1") != 0) return -1;
        }
        return 0;
    }

    size_t plen = strlen(path_utf8);
    size_t i = 0;

    if (plen >= 2U &&
        ((path_utf8[0] == '\\' && path_utf8[1] == '\\') ||
         (path_utf8[0] == '/' && path_utf8[1] == '/'))) {
        /* UNC path: \\server\share\db.sqlite -> file://server/share/db.sqlite */
        if (sbuf_append_s(out, "file://") != 0) return -1;
        i = 2U;
    } else if (plen >= 3U &&
               isalpha((unsigned char)path_utf8[0]) &&
               path_utf8[1] == ':' &&
               (path_utf8[2] == '\\' || path_utf8[2] == '/')) {
        /* Win32 drive letter: C:\foo\db.sqlite -> file:///C:/foo/db.sqlite */
        if (sbuf_append_s(out, "file:///") != 0) return -1;
        if (sbuf_append_c(out, path_utf8[0]) != 0) return -1;
        if (sbuf_append_c(out, ':') != 0) return -1;
        i = 2U;
    } else if (path_utf8[0] == '/') {
        if (sbuf_append_s(out, "file:///") != 0) return -1;
        i = 1U;
    } else {
        if (sbuf_append_s(out, "file:") != 0) return -1;
        i = 0U;
    }

    for (; i < plen; i++) {
        unsigned char c = (unsigned char)path_utf8[i];
        if (c == '\\') c = '/';
        if (append_uri_encoded_char(out, c) != 0) return -1;
    }
    return sbuf_append_s(out, "?immutable=1");
}

typedef struct {
    char   *concept_id;
    char  **padded_phrases;
    size_t *padded_lens;
    size_t  n_phrases;
} frdc_concept_cache_t;

typedef struct {
    sqlite3              *db;
    char                 *path;
    int64_t               file_size;
    int64_t               file_mtime;
    uint64_t              file_ino;
    int                   has_concepts;
    int                   has_concept_ops;
    int                   has_edges;
    int                   has_okf_fts;
    int                   has_okf_concepts;
    int                   has_okf_extended;
    int                   has_op_flags;
    int                   has_op_bool_flags;
    frdc_concept_cache_t *concepts;
    size_t                n_concepts;
} frdc_db_cache_t;

static frdc_db_cache_t g_db_cache = {NULL, NULL, -1, -1, 0U, 0, 0, 0, 0, 0, 0, 0, 0, NULL, 0U};

static int build_padded_tokens(const char *raw, sbuf_t *out);

#ifdef _WIN32
static INIT_ONCE g_db_once = INIT_ONCE_STATIC_INIT;
static CRITICAL_SECTION g_db_cs;

static BOOL CALLBACK init_db_cs_cb(PINIT_ONCE once, PVOID param, PVOID *ctx) {
    (void)once;
    (void)param;
    (void)ctx;
    InitializeCriticalSection(&g_db_cs);
    return TRUE;
}

static void db_cache_lock(void) {
    (void)InitOnceExecuteOnce(&g_db_once, init_db_cs_cb, NULL, NULL);
    EnterCriticalSection(&g_db_cs);
}

static void db_cache_unlock(void) {
    LeaveCriticalSection(&g_db_cs);
}
#else
static pthread_mutex_t g_db_mu = PTHREAD_MUTEX_INITIALIZER;

static void db_cache_lock(void) {
    (void)pthread_mutex_lock(&g_db_mu);
}

static void db_cache_unlock(void) {
    (void)pthread_mutex_unlock(&g_db_mu);
}
#endif

static int stat_db_file(
    const char *path_utf8,
    int64_t *out_size,
    int64_t *out_mtime,
    uint64_t *out_ino)
{
    if (!path_utf8 || strncmp(path_utf8, "file:", 5) == 0) return -1;
#ifdef _WIN32
    struct _stat64 st;
    if (_stat64(path_utf8, &st) != 0) return -1;
    *out_size = (int64_t)st.st_size;
    *out_mtime = (int64_t)st.st_mtime;
    *out_ino = 0U;
    return 0;
#else
    struct stat st;
    if (stat(path_utf8, &st) != 0) return -1;
    *out_size = (int64_t)st.st_size;
    *out_mtime = (int64_t)st.st_mtime;
    *out_ino = (uint64_t)st.st_ino;
    return 0;
#endif
}

static void free_cached_concepts(frdc_db_cache_t *c) {
    if (!c->concepts) {
        c->n_concepts = 0U;
        return;
    }
    for (size_t i = 0U; i < c->n_concepts; i++) {
        free(c->concepts[i].concept_id);
        for (size_t j = 0U; j < c->concepts[i].n_phrases; j++) {
            free(c->concepts[i].padded_phrases[j]);
        }
        free(c->concepts[i].padded_phrases);
        free(c->concepts[i].padded_lens);
    }
    free(c->concepts);
    c->concepts = NULL;
    c->n_concepts = 0U;
}

static void db_cache_reset_locked(void) {
    free_cached_concepts(&g_db_cache);
    if (g_db_cache.db) {
        sqlite3_close_v2(g_db_cache.db);
        g_db_cache.db = NULL;
    }
    free(g_db_cache.path);
    g_db_cache.path = NULL;
    g_db_cache.file_size = -1;
    g_db_cache.file_mtime = -1;
    g_db_cache.file_ino = 0U;
    g_db_cache.has_concepts = 0;
    g_db_cache.has_concept_ops = 0;
    g_db_cache.has_edges = 0;
    g_db_cache.has_okf_fts = 0;
    g_db_cache.has_okf_concepts = 0;
    g_db_cache.has_okf_extended = 0;
    g_db_cache.has_op_flags = 0;
    g_db_cache.has_op_bool_flags = 0;
}

static void load_cached_concepts(frdc_db_cache_t *c) {
    if (!c->has_concepts || !c->has_concept_ops) return;
    static const char *sql =
        "SELECT concept_id, phrases_json FROM concepts ORDER BY concept_id ASC";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(c->db, sql, -1, &stmt, NULL) != SQLITE_OK) return;

    size_t cap = 0U;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const char *cid = col_text_safe(stmt, 0);
        const char *phrases_json = col_text_safe(stmt, 1);
        if (cid[0] == '\0' || phrases_json[0] == '\0') continue;

        yyjson_doc *pdoc = yyjson_read(phrases_json, strlen(phrases_json), 0);
        if (!pdoc) continue;
        yyjson_val *root = yyjson_doc_get_root(pdoc);
        if (!root || !yyjson_is_arr(root)) {
            yyjson_doc_free(pdoc);
            continue;
        }

        size_t n_raw = yyjson_arr_size(root);
        char **pp = n_raw > 0U ? (char **)calloc(n_raw, sizeof(char *)) : NULL;
        size_t *pl = n_raw > 0U ? (size_t *)calloc(n_raw, sizeof(size_t)) : NULL;
        size_t np = 0U;
        if (n_raw > 0U && (!pp || !pl)) {
            free(pp);
            free(pl);
            yyjson_doc_free(pdoc);
            break;
        }

        size_t idx = 0U, max = 0U;
        yyjson_val *pval = NULL;
        yyjson_arr_foreach(root, idx, max, pval) {
            if (!yyjson_is_str(pval)) continue;
            sbuf_t ppad = {NULL, 0, 0};
            if (build_padded_tokens(yyjson_get_str(pval), &ppad) == 0 && ppad.len > 2U) {
                pp[np] = ppad.data;
                pl[np] = ppad.len;
                np++;
            } else {
                sbuf_free(&ppad);
            }
        }
        yyjson_doc_free(pdoc);

        if (np == 0U) {
            free(pp);
            free(pl);
            continue;
        }

        if (c->n_concepts >= cap) {
            size_t ncap = (cap == 0U) ? 64U : (cap * 2U);
            frdc_concept_cache_t *nc = (frdc_concept_cache_t *)realloc(
                c->concepts, ncap * sizeof(frdc_concept_cache_t));
            if (!nc) {
                for (size_t j = 0U; j < np; j++) free(pp[j]);
                free(pp);
                free(pl);
                break;
            }
            c->concepts = nc;
            cap = ncap;
        }

        char *cid_cp = c99_strdup(cid);
        if (!cid_cp) {
            for (size_t j = 0U; j < np; j++) free(pp[j]);
            free(pp);
            free(pl);
            break;
        }
        c->concepts[c->n_concepts].concept_id = cid_cp;
        c->concepts[c->n_concepts].padded_phrases = pp;
        c->concepts[c->n_concepts].padded_lens = pl;
        c->concepts[c->n_concepts].n_phrases = np;
        c->n_concepts++;
    }
    sqlite3_finalize(stmt);
}

static void load_db_table_flags(frdc_db_cache_t *c) {
    static const char *sql = "SELECT name FROM sqlite_master WHERE type='table'";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(c->db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const char *name = col_text_safe(stmt, 0);
        if (strcmp(name, "concepts") == 0) c->has_concepts = 1;
        else if (strcmp(name, "concept_ops") == 0) c->has_concept_ops = 1;
        else if (strcmp(name, "workflow_edges") == 0) c->has_edges = 1;
        else if (strcmp(name, "okf_fts") == 0) c->has_okf_fts = 1;
        else if (strcmp(name, "okf_concepts") == 0) c->has_okf_concepts = 1;
    }
    sqlite3_finalize(stmt);
    if (c->has_okf_concepts) {
        static const char *sql_info = "PRAGMA table_info(okf_concepts)";
        sqlite3_stmt *istmt = NULL;
        int col_mask = 0;
        if (sqlite3_prepare_v2(c->db, sql_info, -1, &istmt, NULL) == SQLITE_OK) {
            while (sqlite3_step(istmt) == SQLITE_ROW) {
                const char *cname = col_text_safe(istmt, 1);
                if (strcmp(cname, "domain") == 0) col_mask |= 1;
                else if (strcmp(cname, "primary_ops_json") == 0) col_mask |= 2;
                else if (strcmp(cname, "body_md") == 0) col_mask |= 4;
                else if (strcmp(cname, "source_url") == 0) col_mask |= 8;
            }
            sqlite3_finalize(istmt);
        }
        c->has_okf_extended = (col_mask == 15) ? 1 : 0;
    }
    {
        static const char *sql_ops_info = "PRAGMA table_info(ops)";
        sqlite3_stmt *ostmt = NULL;
        if (sqlite3_prepare_v2(c->db, sql_ops_info, -1, &ostmt, NULL) == SQLITE_OK) {
            while (sqlite3_step(ostmt) == SQLITE_ROW) {
                const char *cname = col_text_safe(ostmt, 1);
                if (strcmp(cname, "flags_json") == 0) c->has_op_flags = 1;
                else if (strcmp(cname, "bool_flags_json") == 0) c->has_op_bool_flags = 1;
            }
            sqlite3_finalize(ostmt);
        }
    }
    load_cached_concepts(c);
}

static int open_readonly_db(const char *db_path, sqlite3 **out_db) {
    *out_db = NULL;
    if (!db_path || db_path[0] == '\0') return FRDC_SEARCH_ERR_ARGS;

    sbuf_t uri = {NULL, 0, 0};
    if (build_readonly_uri(db_path, &uri) != 0) {
        sbuf_free(&uri);
        return FRDC_SEARCH_ERR_NOMEM;
    }

    int flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX;
    int rc = sqlite3_open_v2(uri.data, out_db, flags, NULL);
    sbuf_free(&uri);
    if (rc != SQLITE_OK) {
        if (*out_db) {
            sqlite3_close_v2(*out_db);
            *out_db = NULL;
        }
        return FRDC_SEARCH_ERR_OPEN;
    }
    return FRDC_SEARCH_OK;
}

static int acquire_cached_db(const char *db_path, const frdc_db_cache_t **out_cache) {
    *out_cache = NULL;
    if (!db_path || db_path[0] == '\0') return FRDC_SEARCH_ERR_ARGS;

    int64_t fsize = -1, fmtime = -1;
    uint64_t fino = 0U;
    int have_stat = (stat_db_file(db_path, &fsize, &fmtime, &fino) == 0);

    db_cache_lock();
    if (have_stat &&
        g_db_cache.db != NULL &&
        g_db_cache.path != NULL &&
        strcmp(g_db_cache.path, db_path) == 0 &&
        g_db_cache.file_size == fsize &&
        g_db_cache.file_mtime == fmtime &&
        g_db_cache.file_ino == fino) {
        *out_cache = &g_db_cache;
        return FRDC_SEARCH_OK;
    }

    db_cache_reset_locked();
    sqlite3 *new_db = NULL;
    int rc = open_readonly_db(db_path, &new_db);
    if (rc != FRDC_SEARCH_OK) {
        db_cache_unlock();
        return rc;
    }
    g_db_cache.db = new_db;
    g_db_cache.path = have_stat ? c99_strdup(db_path) : NULL;
    g_db_cache.file_size = have_stat ? fsize : -1;
    g_db_cache.file_mtime = have_stat ? fmtime : -1;
    g_db_cache.file_ino = have_stat ? fino : 0U;
    load_db_table_flags(&g_db_cache);
    *out_cache = &g_db_cache;
    return FRDC_SEARCH_OK;
}

static void release_cached_db(void) {
    db_cache_unlock();
}

/* -------------------------------------------------------------------------
 * Query normalization, tokenization & safe FTS5 query construction
 * ------------------------------------------------------------------------- */

typedef struct {
    char **items;
    size_t count;
    size_t cap;
} tok_vec_t;

static void tok_vec_free(tok_vec_t *v) {
    if (!v) return;
    for (size_t i = 0; i < v->count; i++) free(v->items[i]);
    free(v->items);
    v->items = NULL;
    v->count = 0;
    v->cap = 0;
}

static int tok_vec_contains(const tok_vec_t *v, const char *s) {
    for (size_t i = 0; i < v->count; i++) {
        if (strcmp(v->items[i], s) == 0) return 1;
    }
    return 0;
}

static int tok_vec_push(tok_vec_t *v, const char *s, size_t n) {
    if (v->count >= FRDC_MAX_TOKENS) return 0;
    if (v->count >= v->cap) {
        size_t ncap = (v->cap == 0) ? 16U : (v->cap * 2U);
        char **ni = (char **)realloc(v->items, ncap * sizeof(char *));
        if (!ni) return -1;
        v->items = ni;
        v->cap = ncap;
    }
    char *cp = c99_strndup(s, n);
    if (!cp) return -1;
    v->items[v->count++] = cp;
    return 0;
}

static int is_blank_utf8(const char *s) {
    if (!s) return 1;
    for (size_t i = 0; s[i] != '\0'; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c > ' ') return 0;
    }
    return 1;
}

static int normalize_alias_forms(
    const char *raw,
    sbuf_t *space_norm,
    sbuf_t *sep_norm,
    sbuf_t *dot_norm)
{
    if (!raw) return 0;
    size_t len = strlen(raw);
    if (len > FRDC_MAX_QUERY_BYTES) len = FRDC_MAX_QUERY_BYTES;

    int in_ws = 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)raw[i];
        if (c <= ' ') {
            if (space_norm->len > 0) in_ws = 1;
            continue;
        }
        if (in_ws) {
            if (sbuf_append_c(space_norm, ' ') != 0) return -1;
            if (sbuf_append_c(dot_norm, '.') != 0) return -1;
            in_ws = 0;
        }
        char lc = (char)ascii_lower_byte(c);
        if (sbuf_append_c(space_norm, lc) != 0) return -1;
        if (sbuf_append_c(dot_norm, lc) != 0) return -1;
    }

    int sep_ws = 0;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)raw[i];
        if (c <= ' ' || c == '-' || c == '_') {
            if (sep_norm->len > 0) sep_ws = 1;
            continue;
        }
        if (sep_ws) {
            if (sbuf_append_c(sep_norm, ' ') != 0) return -1;
            sep_ws = 0;
        }
        if (sbuf_append_c(sep_norm, (char)ascii_lower_byte(c)) != 0) return -1;
    }
    return 0;
}

static int tokenize_query(const char *raw, tok_vec_t *out, int unique_only) {
    if (!raw) return 0;
    size_t len = strlen(raw);
    if (len > FRDC_MAX_QUERY_BYTES) len = FRDC_MAX_QUERY_BYTES;

    sbuf_t cur = {NULL, 0, 0};
    for (size_t i = 0; i <= len; i++) {
        unsigned char c = (i < len) ? (unsigned char)raw[i] : 0U;
        if (i < len && is_token_byte(c)) {
            if (sbuf_append_c(&cur, (char)ascii_lower_byte(c)) != 0) {
                sbuf_free(&cur);
                return -1;
            }
        } else if (cur.len > 0) {
            if (!unique_only || !tok_vec_contains(out, cur.data)) {
                if (tok_vec_push(out, cur.data, cur.len) != 0) {
                    sbuf_free(&cur);
                    return -1;
                }
            }
            cur.len = 0;
            if (cur.data) cur.data[0] = '\0';
        }
    }
    sbuf_free(&cur);
    return 0;
}

static int append_fts_quoted_token(sbuf_t *out, const char *tok, int allow_prefix) {
    if (!tok || tok[0] == '\0') return 0;
    size_t tlen = strlen(tok);
    if (sbuf_append_c(out, '"') != 0) return -1;
    for (size_t i = 0; i < tlen; i++) {
        unsigned char c = (unsigned char)tok[i];
        if (c < 0x20U || c == 0x7FU) continue;
        if (c == '"') {
            if (sbuf_append_n(out, "\"\"", 2U) != 0) return -1;
        } else {
            if (sbuf_append_c(out, (char)c) != 0) return -1;
        }
    }
    if (sbuf_append_c(out, '"') != 0) return -1;
    /* Short-token prefix guard: never expand tokens shorter than 4 chars. */
    if (allow_prefix &&
        utf8_codepoint_len(tok, tlen) >= FRDC_MIN_PREFIX_CHARS &&
        !is_all_ascii_digits(tok, tlen)) {
        if (sbuf_append_c(out, '*') != 0) return -1;
    }
    return 0;
}

static int build_fts_query(
    const tok_vec_t *tokens,
    const char *join_op,
    int allow_prefix,
    int *out_used_prefix,
    sbuf_t *out)
{
    if (out_used_prefix) *out_used_prefix = 0;
    for (size_t i = 0; i < tokens->count; i++) {
        const char *tok = tokens->items[i];
        size_t tlen = strlen(tok);
        int do_prefix = allow_prefix &&
                        utf8_codepoint_len(tok, tlen) >= FRDC_MIN_PREFIX_CHARS &&
                        !is_all_ascii_digits(tok, tlen);
        if (do_prefix && out_used_prefix) *out_used_prefix = 1;
        if (i > 0) {
            if (sbuf_append_c(out, ' ') != 0 ||
                sbuf_append_s(out, join_op) != 0 ||
                sbuf_append_c(out, ' ') != 0) {
                return -1;
            }
        }
        if (append_fts_quoted_token(out, tok, do_prefix) != 0) return -1;
    }
    return 0;
}

static int build_padded_tokens(const char *raw, sbuf_t *out) {
    tok_vec_t toks = {NULL, 0, 0};
    if (tokenize_query(raw, &toks, 0) != 0) {
        tok_vec_free(&toks);
        return -1;
    }
    if (sbuf_append_c(out, ' ') != 0) {
        tok_vec_free(&toks);
        return -1;
    }
    for (size_t i = 0; i < toks.count; i++) {
        if (sbuf_append_s(out, toks.items[i]) != 0 ||
            sbuf_append_c(out, ' ') != 0) {
            tok_vec_free(&toks);
            return -1;
        }
    }
    tok_vec_free(&toks);
    return 0;
}

/* -------------------------------------------------------------------------
 * Candidate accumulator (no fixed op-count ceiling)
 * ------------------------------------------------------------------------- */

enum {
    TIER_NONE = 0,
    TIER_FTS = 1,
    TIER_CONCEPT = 2,
    TIER_EXACT_OP = 3,
    TIER_STRICT_ALIAS = 4,
    TIER_BROWSE = 5
};

static const char *tier_name(int tier) {
    switch (tier) {
    case TIER_STRICT_ALIAS: return "strict_alias";
    case TIER_EXACT_OP:     return "exact_op";
    case TIER_CONCEPT:      return "concept";
    case TIER_FTS:          return "fts";
    case TIER_BROWSE:       return "browse";
    default:                return "none";
    }
}

typedef struct {
    int64_t op_row;
    char   *op_id;
    char   *path_json;
    char   *pillar;
    char   *summary;
    char   *tags_json;
    char   *primary_concept_id;
    double  authority;
    double  score;
    int     tier;
    int     authority_applied;
    int     alias_priority;
    char   *concept_id;
    char   *alias_kind;
    char   *implied_params_json;
    char   *required_flags_hint;
    char   *alias_note;
} match_item_t;

typedef struct {
    match_item_t *items;
    size_t        count;
    size_t        cap;
} match_vec_t;

static void match_item_free(match_item_t *m) {
    if (!m) return;
    free(m->op_id);
    free(m->path_json);
    free(m->pillar);
    free(m->summary);
    free(m->tags_json);
    free(m->primary_concept_id);
    free(m->concept_id);
    free(m->alias_kind);
    free(m->implied_params_json);
    free(m->required_flags_hint);
    free(m->alias_note);
    memset(m, 0, sizeof(*m));
}

static void match_vec_free(match_vec_t *v) {
    if (!v) return;
    for (size_t i = 0; i < v->count; i++) match_item_free(&v->items[i]);
    free(v->items);
    v->items = NULL;
    v->count = 0;
    v->cap = 0;
}

static match_item_t *match_vec_find(match_vec_t *v, int64_t op_row) {
    for (size_t i = 0; i < v->count; i++) {
        if (v->items[i].op_row == op_row) return &v->items[i];
    }
    return NULL;
}

static int populate_op_meta_from_row(match_item_t *m, sqlite3_stmt *stmt, int base_col) {
    /* Columns from base_col: op_row, op_id, path_json, pillar, authority,
     * summary, tags_json, primary_concept_id */
    m->op_row = sqlite3_column_int64(stmt, base_col + 0);
    m->op_id = c99_strdup(col_text_safe(stmt, base_col + 1));
    m->path_json = c99_strdup(col_text_safe(stmt, base_col + 2));
    m->pillar = c99_strdup(col_text_safe(stmt, base_col + 3));
    m->authority = sqlite3_column_double(stmt, base_col + 4);
    m->summary = c99_strdup(col_text_safe(stmt, base_col + 5));
    m->tags_json = c99_strdup(col_text_safe(stmt, base_col + 6));
    m->primary_concept_id = c99_strdup(col_text_safe(stmt, base_col + 7));
    if (!m->op_id || !m->path_json || !m->pillar ||
        !m->summary || !m->tags_json || !m->primary_concept_id) {
        return -1;
    }
    return 0;
}

static match_item_t *match_vec_get_or_add(match_vec_t *v, sqlite3_stmt *stmt, int base_col) {
    int64_t op_row = sqlite3_column_int64(stmt, base_col + 0);
    match_item_t *existing = match_vec_find(v, op_row);
    if (existing) return existing;

    if (v->count >= v->cap) {
        size_t ncap = (v->cap == 0) ? 32U : (v->cap * 2U);
        match_item_t *ni = (match_item_t *)realloc(v->items, ncap * sizeof(match_item_t));
        if (!ni) return NULL;
        v->items = ni;
        v->cap = ncap;
    }
    match_item_t *m = &v->items[v->count];
    memset(m, 0, sizeof(*m));
    if (populate_op_meta_from_row(m, stmt, base_col) != 0) {
        match_item_free(m);
        return NULL;
    }
    v->count++;
    return m;
}

static void match_set_tier(match_item_t *m, int tier) {
    if (tier > m->tier) m->tier = tier;
}

static int replace_str(char **dst, const char *val) {
    if (!val || val[0] == '\0') return 0;
    char *cp = c99_strdup(val);
    if (!cp) return -1;
    free(*dst);
    *dst = cp;
    return 0;
}

static int cmp_match_item(const void *a, const void *b) {
    const match_item_t *ma = (const match_item_t *)a;
    const match_item_t *mb = (const match_item_t *)b;
    if (ma->score > mb->score) return -1;
    if (ma->score < mb->score) return 1;
    if (ma->authority > mb->authority) return -1;
    if (ma->authority < mb->authority) return 1;
    return strcmp(ma->op_id ? ma->op_id : "", mb->op_id ? mb->op_id : "");
}

/* -------------------------------------------------------------------------
 * JSON serialization helpers (yyjson)
 * ------------------------------------------------------------------------- */

static void json_add_parsed_or_null(
    yyjson_mut_doc *doc,
    yyjson_mut_val *obj,
    const char *key,
    const char *raw_json,
    int expect_obj_only)
{
    if (!raw_json || raw_json[0] == '\0') {
        yyjson_mut_obj_add_null(doc, obj, key);
        return;
    }
    yyjson_doc *parsed = yyjson_read(raw_json, strlen(raw_json), 0);
    if (parsed) {
        yyjson_val *root = yyjson_doc_get_root(parsed);
        if (root && (!expect_obj_only || yyjson_is_obj(root))) {
            yyjson_mut_val *copy = yyjson_val_mut_copy(doc, root);
            yyjson_doc_free(parsed);
            if (copy) {
                yyjson_mut_obj_add_val(doc, obj, key, copy);
                return;
            }
        } else {
            yyjson_doc_free(parsed);
        }
    }
    yyjson_mut_obj_add_null(doc, obj, key);
}

static void json_add_parsed_arr_or_empty(
    yyjson_mut_doc *doc,
    yyjson_mut_val *obj,
    const char *key,
    const char *raw_json)
{
    if (raw_json && raw_json[0] != '\0') {
        yyjson_doc *parsed = yyjson_read(raw_json, strlen(raw_json), 0);
        if (parsed) {
            yyjson_val *root = yyjson_doc_get_root(parsed);
            if (root && yyjson_is_arr(root)) {
                yyjson_mut_val *copy = yyjson_val_mut_copy(doc, root);
                yyjson_doc_free(parsed);
                if (copy) {
                    yyjson_mut_obj_add_val(doc, obj, key, copy);
                    return;
                }
            } else {
                yyjson_doc_free(parsed);
            }
        }
    }
    yyjson_mut_obj_add_val(doc, obj, key, yyjson_mut_arr(doc));
}

static void json_add_flags_hint(
    yyjson_mut_doc *doc,
    yyjson_mut_val *obj,
    const char *key,
    const char *raw_hint)
{
    if (!raw_hint || raw_hint[0] == '\0') {
        yyjson_mut_obj_add_null(doc, obj, key);
        return;
    }
    if (raw_hint[0] == '[') {
        yyjson_doc *parsed = yyjson_read(raw_hint, strlen(raw_hint), 0);
        if (parsed) {
            yyjson_val *root = yyjson_doc_get_root(parsed);
            if (root && yyjson_is_arr(root)) {
                yyjson_mut_val *copy = yyjson_val_mut_copy(doc, root);
                yyjson_doc_free(parsed);
                if (copy) {
                    yyjson_mut_obj_add_val(doc, obj, key, copy);
                    return;
                }
            } else {
                yyjson_doc_free(parsed);
            }
        }
    }
    yyjson_mut_obj_add_strcpy(doc, obj, key, raw_hint);
}

static int json_finalize_doc(yyjson_mut_doc *doc, char **out_json, size_t *out_len) {
    size_t len = 0;
    char *buf = yyjson_mut_write(doc, 0, &len);
    if (!buf) return FRDC_SEARCH_ERR_NOMEM;
    char *copy = c99_strndup(buf, len);
    free(buf);
    if (!copy) return FRDC_SEARCH_ERR_NOMEM;
    *out_json = copy;
    if (out_len) *out_len = len;
    return FRDC_SEARCH_OK;
}

static void attach_related_ops(
    sqlite3 *db,
    int has_edges,
    uint32_t pillar_mask,
    const char *from_op_id,
    yyjson_mut_doc *doc,
    yyjson_mut_val *target_obj)
{
    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    if (has_edges && from_op_id && from_op_id[0] != '\0') {
        static const char *sql =
            "SELECT w.to_op_id, w.relation, w.weight "
            "FROM workflow_edges w "
            "JOIN ops o ON o.op_id = w.to_op_id "
            "WHERE w.from_op_id = ?1 AND (o.pillar_bit & ?2) != 0 "
            "ORDER BY w.weight DESC, w.to_op_id ASC LIMIT ?3";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, from_op_id, -1, SQLITE_STATIC);
            sqlite3_bind_int64(stmt, 2, (sqlite3_int64)pillar_mask);
            sqlite3_bind_int64(stmt, 3, (sqlite3_int64)FRDC_MAX_RELATED);
            while (sqlite3_step(stmt) == SQLITE_ROW) {
                yyjson_mut_val *e = yyjson_mut_obj(doc);
                yyjson_mut_obj_add_strcpy(doc, e, "op", col_text_safe(stmt, 0));
                yyjson_mut_obj_add_strcpy(doc, e, "relation", col_text_safe(stmt, 1));
                yyjson_mut_obj_add_real(doc, e, "weight", round4(sqlite3_column_double(stmt, 2)));
                yyjson_mut_arr_append(arr, e);
            }
            sqlite3_finalize(stmt);
        }
    }
    yyjson_mut_obj_add_val(doc, target_obj, "related_ops", arr);
}

static int json_append_rfc6902_path(sbuf_t *out, const char *prefix, const char *key) {
    if (sbuf_append_s(out, prefix) != 0) return -1;
    for (size_t i = 0; key[i] != '\0'; i++) {
        if (key[i] == '~') {
            if (sbuf_append_n(out, "~0", 2U) != 0) return -1;
        } else if (key[i] == '/') {
            if (sbuf_append_n(out, "~1", 2U) != 0) return -1;
        } else {
            if (sbuf_append_c(out, key[i]) != 0) return -1;
        }
    }
    return 0;
}

/* -------------------------------------------------------------------------
 * Core query runner (shared by frdc_search_query_json & suggest)
 * ------------------------------------------------------------------------- */

static int run_browse_ops(
    sqlite3 *db,
    uint32_t pillar_mask,
    int limit,
    match_vec_t *out)
{
    static const char *sql =
        "SELECT op_row, op_id, path_json, pillar, authority, "
        "       summary, tags_json, primary_concept_id "
        "FROM ops "
        "WHERE (pillar_bit & ?1) != 0 "
        "ORDER BY authority DESC, op_id ASC LIMIT ?2";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return FRDC_SEARCH_ERR_SQL;
    }
    sqlite3_bind_int64(stmt, 1, (sqlite3_int64)pillar_mask);
    sqlite3_bind_int64(stmt, 2, (sqlite3_int64)limit);
    int rc = FRDC_SEARCH_OK;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        match_item_t *m = match_vec_get_or_add(out, stmt, 0);
        if (!m) {
            rc = FRDC_SEARCH_ERR_NOMEM;
            break;
        }
        m->score = 1.0;
        m->tier = TIER_BROWSE;
        m->authority_applied = 1;
    }
    sqlite3_finalize(stmt);
    return rc;
}

static int run_strict_alias_tier(
    sqlite3 *db,
    const char *space_norm,
    const char *sep_norm,
    const char *dot_norm,
    uint32_t pillar_mask,
    match_vec_t *out)
{
    static const char *sql =
        "SELECT o.op_row, o.op_id, o.path_json, o.pillar, o.authority, "
        "       o.summary, o.tags_json, o.primary_concept_id, "
        "       sa.priority, sa.match_kind, sa.implied_params_json, "
        "       sa.required_flags_hint, sa.note "
        "FROM strict_aliases sa "
        "JOIN ops o ON o.op_id = sa.op_id "
        "WHERE sa.alias_norm IN (?1, ?2, ?3) AND (o.pillar_bit & ?4) != 0 "
        "ORDER BY sa.priority DESC, o.authority DESC, o.op_id ASC";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return FRDC_SEARCH_ERR_SQL;
    }
    sqlite3_bind_text(stmt, 1, space_norm, -1, SQLITE_STATIC);
    sqlite3_bind_text(stmt, 2, sep_norm, -1, SQLITE_STATIC);
    sqlite3_bind_text(stmt, 3, dot_norm, -1, SQLITE_STATIC);
    sqlite3_bind_int64(stmt, 4, (sqlite3_int64)pillar_mask);

    int rc = FRDC_SEARCH_OK;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        match_item_t *m = match_vec_get_or_add(out, stmt, 0);
        if (!m) {
            rc = FRDC_SEARCH_ERR_NOMEM;
            break;
        }
        int prio = (int)sqlite3_column_int64(stmt, 8);
        if (m->tier < TIER_STRICT_ALIAS || prio > m->alias_priority) {
            m->alias_priority = prio;
            if (replace_str(&m->alias_kind, col_text_safe(stmt, 9)) != 0 ||
                replace_str(&m->implied_params_json, col_text_safe(stmt, 10)) != 0 ||
                replace_str(&m->required_flags_hint, col_text_safe(stmt, 11)) != 0 ||
                replace_str(&m->alias_note, col_text_safe(stmt, 12)) != 0) {
                rc = FRDC_SEARCH_ERR_NOMEM;
                break;
            }
        }
        match_set_tier(m, TIER_STRICT_ALIAS);
        double bonus = 80.0 + (double)prio * 0.1;
        if (bonus > m->score) m->score = bonus;
    }
    sqlite3_finalize(stmt);
    return rc;
}

static int run_exact_op_tier(
    sqlite3 *db,
    const char *space_norm,
    const char *dot_norm,
    uint32_t pillar_mask,
    match_vec_t *out)
{
    static const char *sql =
        "SELECT op_row, op_id, path_json, pillar, authority, "
        "       summary, tags_json, primary_concept_id "
        "FROM ops "
        "WHERE op_id IN (?1, ?2) AND (pillar_bit & ?3) != 0";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return FRDC_SEARCH_ERR_SQL;
    }
    sqlite3_bind_text(stmt, 1, space_norm, -1, SQLITE_STATIC);
    sqlite3_bind_text(stmt, 2, dot_norm, -1, SQLITE_STATIC);
    sqlite3_bind_int64(stmt, 3, (sqlite3_int64)pillar_mask);

    int rc = FRDC_SEARCH_OK;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        match_item_t *m = match_vec_get_or_add(out, stmt, 0);
        if (!m) {
            rc = FRDC_SEARCH_ERR_NOMEM;
            break;
        }
        match_set_tier(m, TIER_EXACT_OP);
        m->score += 100.0;
    }
    sqlite3_finalize(stmt);
    return rc;
}

static int run_concept_phrase_tier(
    const frdc_db_cache_t *dbc,
    const char *padded_query,
    uint32_t pillar_mask,
    match_vec_t *out)
{
    if (!dbc->has_concepts || !dbc->has_concept_ops || dbc->n_concepts == 0U) {
        return FRDC_SEARCH_OK;
    }
    static const char *sql_ops =
        "SELECT o.op_row, o.op_id, o.path_json, o.pillar, o.authority, "
        "       o.summary, o.tags_json, o.primary_concept_id, co.rank "
        "FROM concept_ops co "
        "JOIN ops o ON o.op_id = co.op_id "
        "WHERE co.concept_id = ?1 AND (o.pillar_bit & ?2) != 0 "
        "ORDER BY co.rank ASC, o.op_id ASC";

    sqlite3_stmt *stmt = NULL;
    int rc = FRDC_SEARCH_OK;
    size_t pq_len = strlen(padded_query);

    for (size_t i = 0U; i < dbc->n_concepts; i++) {
        const frdc_concept_cache_t *cc = &dbc->concepts[i];
        double best_boost = 0.0;
        for (size_t j = 0U; j < cc->n_phrases; j++) {
            size_t plen = cc->padded_lens[j];
            const char *pp = cc->padded_phrases[j];
            if (plen == pq_len && strcmp(pp, padded_query) == 0) {
                best_boost = 40.0;
                break;
            }
            if (plen < pq_len && strstr(padded_query, pp) != NULL) {
                if (24.0 > best_boost) best_boost = 24.0;
            }
        }
        if (best_boost <= 0.0) continue;

        if (!stmt) {
            if (sqlite3_prepare_v2(dbc->db, sql_ops, -1, &stmt, NULL) != SQLITE_OK) {
                return FRDC_SEARCH_OK; /* Optional enrichment table schema drift */
            }
        } else {
            sqlite3_reset(stmt);
            sqlite3_clear_bindings(stmt);
        }
        sqlite3_bind_text(stmt, 1, cc->concept_id, -1, SQLITE_STATIC);
        sqlite3_bind_int64(stmt, 2, (sqlite3_int64)pillar_mask);

        while (sqlite3_step(stmt) == SQLITE_ROW) {
            match_item_t *m = match_vec_get_or_add(out, stmt, 0);
            if (!m) {
                rc = FRDC_SEARCH_ERR_NOMEM;
                break;
            }
            int64_t rank = sqlite3_column_int64(stmt, 8);
            double denom = (rank > 1) ? sqrt((double)rank) : 1.0;
            m->score += best_boost / denom;
            match_set_tier(m, TIER_CONCEPT);
            if (!m->concept_id || m->concept_id[0] == '\0') {
                if (replace_str(&m->concept_id, cc->concept_id) != 0) {
                    rc = FRDC_SEARCH_ERR_NOMEM;
                    break;
                }
            }
        }
        if (rc != FRDC_SEARCH_OK) break;
    }
    if (stmt) sqlite3_finalize(stmt);
    return rc;
}

static int run_fts_query_accum(
    sqlite3 *db,
    const char *sql,
    const char *fts_query,
    uint32_t pillar_mask,
    double weight,
    double flat_bonus,
    match_vec_t *out)
{
    if (!fts_query || fts_query[0] == '\0') return FRDC_SEARCH_OK;
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return FRDC_SEARCH_ERR_SQL;
    }
    sqlite3_bind_text(stmt, 1, fts_query, -1, SQLITE_STATIC);
    sqlite3_bind_int64(stmt, 2, (sqlite3_int64)pillar_mask);

    int rc = FRDC_SEARCH_OK;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        match_item_t *m = match_vec_get_or_add(out, stmt, 0);
        if (!m) {
            rc = FRDC_SEARCH_ERR_NOMEM;
            break;
        }
        double rel = sqlite3_column_double(stmt, 8);
        if (!isfinite(rel) || rel < 0.0) rel = 0.0;
        m->score += rel * weight + flat_bonus;
        match_set_tier(m, TIER_FTS);
    }
    sqlite3_finalize(stmt);
    return rc;
}

static int is_fts_stopword(const char *tok) {
    static const char *const stops[] = {
        "a", "about", "an", "and", "appropriate", "are", "as", "at",
        "be", "been", "being", "between", "by", "calculate", "check",
        "compute", "find", "for", "from", "get", "how", "in", "inside",
        "into", "is", "it", "number", "of", "on", "onto", "or",
        "perform", "run", "show", "that", "the", "these", "this",
        "those", "to", "using", "value", "values", "via", "was",
        "were", "what", "when", "where", "whether", "which", "who", "with"
    };
    size_t n = sizeof(stops) / sizeof(stops[0]);
    for (size_t i = 0; i < n; i++) {
        if (strcmp(tok, stops[i]) == 0) return 1;
    }
    return 0;
}

static int run_fts_tier(
    sqlite3 *db,
    const tok_vec_t *tokens,
    uint32_t pillar_mask,
    match_vec_t *out)
{
    if (tokens->count == 0) return FRDC_SEARCH_OK;

    tok_vec_t filtered = {NULL, 0, 0};
    for (size_t i = 0; i < tokens->count; i++) {
        if (!is_fts_stopword(tokens->items[i])) {
            if (tok_vec_push(&filtered, tokens->items[i], strlen(tokens->items[i])) != 0) {
                tok_vec_free(&filtered);
                return FRDC_SEARCH_ERR_NOMEM;
            }
        }
    }
    const tok_vec_t *eff_tokens = (filtered.count > 0U) ? &filtered : tokens;

    static const char *sql_exact =
        "SELECT o.op_row, o.op_id, o.path_json, o.pillar, o.authority, "
        "       o.summary, o.tags_json, o.primary_concept_id, "
        "       -bm25(ops_exact_fts, 10.0, 6.0, 5.0, 3.0, 4.0) AS rel "
        "FROM ops_exact_fts "
        "JOIN ops o ON o.op_row = ops_exact_fts.rowid "
        "WHERE ops_exact_fts MATCH ?1 AND (o.pillar_bit & ?2) != 0";

    static const char *sql_prose =
        "SELECT o.op_row, o.op_id, o.path_json, o.pillar, o.authority, "
        "       o.summary, o.tags_json, o.primary_concept_id, "
        "       -bm25(ops_prose_fts, 2.5, 1.2, 2.0) AS rel "
        "FROM ops_prose_fts "
        "JOIN ops o ON o.op_row = ops_prose_fts.rowid "
        "WHERE ops_prose_fts MATCH ?1 AND (o.pillar_bit & ?2) != 0";

    sbuf_t q_exact_or = {NULL, 0, 0};
    sbuf_t q_exact_and = {NULL, 0, 0};
    sbuf_t q_prefix_or = {NULL, 0, 0};
    int used_prefix = 0;
    int rc = FRDC_SEARCH_OK;

    if (build_fts_query(eff_tokens, "OR", 0, NULL, &q_exact_or) != 0 ||
        build_fts_query(eff_tokens, "OR", 1, &used_prefix, &q_prefix_or) != 0) {
        rc = FRDC_SEARCH_ERR_NOMEM;
        goto cleanup;
    }

    rc = run_fts_query_accum(db, sql_exact, q_exact_or.data, pillar_mask, 4.5, 0.0, out);
    if (rc != FRDC_SEARCH_OK) goto cleanup;

    if (used_prefix) {
        /* Prefix expansion ran ONLY for tokens with >= 4 codepoints. */
        rc = run_fts_query_accum(db, sql_exact, q_prefix_or.data, pillar_mask, 1.5, 0.0, out);
        if (rc != FRDC_SEARCH_OK) goto cleanup;
    }

    if (eff_tokens->count >= 2U) {
        if (build_fts_query(eff_tokens, "AND", 0, NULL, &q_exact_and) != 0) {
            rc = FRDC_SEARCH_ERR_NOMEM;
            goto cleanup;
        }
        rc = run_fts_query_accum(db, sql_exact, q_exact_and.data, pillar_mask, 1.0, 12.0, out);
        if (rc != FRDC_SEARCH_OK) goto cleanup;
    }

    rc = run_fts_query_accum(db, sql_prose, q_exact_or.data, pillar_mask, 1.8, 0.0, out);

cleanup:
    sbuf_free(&q_exact_or);
    sbuf_free(&q_exact_and);
    sbuf_free(&q_prefix_or);
    tok_vec_free(&filtered);
    return rc;
}

static int is_flag_boost_stopword(const char *s) {
    if (!s || strlen(s) < 2U) return 1;
    static const char *const short_stops[] = {
        "an", "as", "at", "by", "in", "is", "no", "of", "on", "or", "to"
    };
    for (size_t i = 0U; i < sizeof(short_stops) / sizeof(short_stops[0]); i++) {
        if (strcmp(s, short_stops[i]) == 0) return 1;
    }
    return 0;
}

static int json_string_array_contains(const char *arr_json, const char *needle) {
    if (!arr_json || !needle || needle[0] == '\0') return 0;
    if (strpbrk(needle, "\"\\") != NULL) return 0;
    size_t nlen = strlen(needle);
    if (nlen > 120U) return 0;
    char qbuf[128];
    qbuf[0] = '"';
    memcpy(qbuf + 1U, needle, nlen);
    qbuf[nlen + 1U] = '"';
    qbuf[nlen + 2U] = '\0';
    return strstr(arr_json, qbuf) != NULL;
}

static int append_sql_like_escaped(sbuf_t *out, const char *s) {
    for (size_t i = 0U; s[i] != '\0'; i++) {
        char c = s[i];
        if (c == '%' || c == '_' || c == '\\') {
            if (sbuf_append_c(out, '\\') != 0) return -1;
        }
        if (sbuf_append_c(out, c) != 0) return -1;
    }
    return 0;
}

static int build_bool_flag_implied_json(const char *flag, sbuf_t *out) {
    if (sbuf_append_s(out, "{\"") != 0) return -1;
    for (size_t i = 0U; flag[i] != '\0'; i++) {
        char c = (flag[i] == '-') ? '_' : flag[i];
        if (c == '"' || c == '\\') return -1;
        if (sbuf_append_c(out, c) != 0) return -1;
    }
    return sbuf_append_s(out, "\":true}");
}

static int run_flag_token_boost_tier(
    const frdc_db_cache_t *dbc,
    const tok_vec_t *tokens,
    uint32_t pillar_mask,
    match_vec_t *out)
{
    if (!dbc->has_op_flags || tokens->count < 2U) return FRDC_SEARCH_OK;

    const char *sql = dbc->has_op_bool_flags
        ? "SELECT op_row, op_id, path_json, pillar, authority, "
          "       summary, tags_json, primary_concept_id, "
          "       flags_json, bool_flags_json "
          "FROM ops "
          "WHERE (op_id = ?1 OR op_id LIKE ?2 ESCAPE '\\') AND (pillar_bit & ?3) != 0 "
          "ORDER BY authority DESC, op_id ASC"
        : "SELECT op_row, op_id, path_json, pillar, authority, "
          "       summary, tags_json, primary_concept_id, "
          "       flags_json "
          "FROM ops "
          "WHERE (op_id = ?1 OR op_id LIKE ?2 ESCAPE '\\') AND (pillar_bit & ?3) != 0 "
          "ORDER BY authority DESC, op_id ASC";

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(dbc->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return FRDC_SEARCH_OK; /* Graceful fallback on unexpected schema drift */
    }

    sbuf_t prefix = {NULL, 0, 0};
    sbuf_t like_pat = {NULL, 0, 0};
    sbuf_t flag = {NULL, 0, 0};
    sbuf_t hint = {NULL, 0, 0};
    sbuf_t implied = {NULL, 0, 0};
    int rc = FRDC_SEARCH_OK;

    for (size_t split = tokens->count - 1U; split >= 1U; split--) {
        prefix.len = 0U;
        like_pat.len = 0U;
        flag.len = 0U;

        for (size_t i = 0U; i < split; i++) {
            if (i > 0U && sbuf_append_c(&prefix, '.') != 0) {
                rc = FRDC_SEARCH_ERR_NOMEM;
                goto cleanup;
            }
            if (sbuf_append_s(&prefix, tokens->items[i]) != 0) {
                rc = FRDC_SEARCH_ERR_NOMEM;
                goto cleanup;
            }
        }
        for (size_t i = split; i < tokens->count; i++) {
            if (i > split && sbuf_append_c(&flag, '-') != 0) {
                rc = FRDC_SEARCH_ERR_NOMEM;
                goto cleanup;
            }
            if (sbuf_append_s(&flag, tokens->items[i]) != 0) {
                rc = FRDC_SEARCH_ERR_NOMEM;
                goto cleanup;
            }
        }

        if (!flag.data || is_flag_boost_stopword(flag.data)) continue;
        if (append_sql_like_escaped(&like_pat, prefix.data) != 0 ||
            sbuf_append_s(&like_pat, ".%") != 0) {
            rc = FRDC_SEARCH_ERR_NOMEM;
            goto cleanup;
        }

        sqlite3_reset(stmt);
        sqlite3_clear_bindings(stmt);
        sqlite3_bind_text(stmt, 1, prefix.data, -1, SQLITE_STATIC);
        sqlite3_bind_text(stmt, 2, like_pat.data, -1, SQLITE_STATIC);
        sqlite3_bind_int64(stmt, 3, (sqlite3_int64)pillar_mask);

        int matched_any = 0;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const char *flags_json = col_text_safe(stmt, 8);
            if (!json_string_array_contains(flags_json, flag.data)) continue;
            matched_any = 1;

            match_item_t *m = match_vec_get_or_add(out, stmt, 0);
            if (!m) {
                rc = FRDC_SEARCH_ERR_NOMEM;
                goto cleanup;
            }
            /* Strong boost for <prefix> <flag> queries; authority breaks ties. */
            m->score += 45.0 + m->authority * 20.0;
            match_set_tier(m, TIER_FTS);

            if (!m->required_flags_hint || m->required_flags_hint[0] == '\0') {
                hint.len = 0U;
                if (sbuf_append_s(&hint, "--") != 0 ||
                    sbuf_append_s(&hint, flag.data) != 0 ||
                    replace_str(&m->required_flags_hint, hint.data) != 0) {
                    rc = FRDC_SEARCH_ERR_NOMEM;
                    goto cleanup;
                }
            }
            if (dbc->has_op_bool_flags &&
                (!m->implied_params_json || m->implied_params_json[0] == '\0')) {
                const char *bool_flags_json = col_text_safe(stmt, 9);
                if (json_string_array_contains(bool_flags_json, flag.data)) {
                    implied.len = 0U;
                    if (build_bool_flag_implied_json(flag.data, &implied) != 0 ||
                        replace_str(&m->implied_params_json, implied.data) != 0) {
                        rc = FRDC_SEARCH_ERR_NOMEM;
                        goto cleanup;
                    }
                }
            }
        }
        if (matched_any) break;
    }

cleanup:
    sqlite3_finalize(stmt);
    sbuf_free(&prefix);
    sbuf_free(&like_pat);
    sbuf_free(&flag);
    sbuf_free(&hint);
    sbuf_free(&implied);
    return rc;
}

static int run_search_core(
    const frdc_db_cache_t *dbc,
    const char *query_utf8,
    uint32_t pillar_mask,
    int limit,
    match_vec_t *out)
{
    sqlite3 *db = dbc->db;
    if (limit <= 0) return FRDC_SEARCH_OK;
    if (limit > FRDC_MAX_LIMIT) limit = FRDC_MAX_LIMIT;

    if (is_blank_utf8(query_utf8)) {
        return run_browse_ops(db, pillar_mask, limit, out);
    }

    sbuf_t space_norm = {NULL, 0, 0};
    sbuf_t sep_norm = {NULL, 0, 0};
    sbuf_t dot_norm = {NULL, 0, 0};
    sbuf_t padded_q = {NULL, 0, 0};
    tok_vec_t tokens = {NULL, 0, 0};
    int rc = FRDC_SEARCH_OK;

    if (normalize_alias_forms(query_utf8, &space_norm, &sep_norm, &dot_norm) != 0 ||
        tokenize_query(query_utf8, &tokens, 1) != 0 ||
        build_padded_tokens(query_utf8, &padded_q) != 0) {
        rc = FRDC_SEARCH_ERR_NOMEM;
        goto cleanup;
    }

    /* Punctuation-only query (e.g. "!!!" or "***") returns zero matches. */
    if (tokens.count == 0) {
        rc = FRDC_SEARCH_OK;
        goto cleanup;
    }

    rc = run_strict_alias_tier(
        db,
        space_norm.data ? space_norm.data : "",
        sep_norm.data ? sep_norm.data : "",
        dot_norm.data ? dot_norm.data : "",
        pillar_mask,
        out);
    if (rc != FRDC_SEARCH_OK) goto cleanup;

    rc = run_exact_op_tier(
        db,
        space_norm.data ? space_norm.data : "",
        dot_norm.data ? dot_norm.data : "",
        pillar_mask,
        out);
    if (rc != FRDC_SEARCH_OK) goto cleanup;

    rc = run_concept_phrase_tier(dbc, padded_q.data ? padded_q.data : " ", pillar_mask, out);
    if (rc != FRDC_SEARCH_OK) goto cleanup;

    rc = run_fts_tier(db, &tokens, pillar_mask, out);
    if (rc != FRDC_SEARCH_OK) goto cleanup;

    rc = run_flag_token_boost_tier(dbc, &tokens, pillar_mask, out);
    if (rc != FRDC_SEARCH_OK) goto cleanup;

    /* Apply reviewed authority prior strictly to matched candidates. */
    for (size_t i = 0; i < out->count; i++) {
        match_item_t *m = &out->items[i];
        if (!m->authority_applied && m->tier != TIER_NONE) {
            m->score += m->authority * 10.0;
            m->authority_applied = 1;
        }
    }

    if (out->count > 1U) {
        qsort(out->items, out->count, sizeof(match_item_t), cmp_match_item);
    }

cleanup:
    sbuf_free(&space_norm);
    sbuf_free(&sep_norm);
    sbuf_free(&dot_norm);
    sbuf_free(&padded_q);
    tok_vec_free(&tokens);
    return rc;
}

static void attach_okf_matches(
    const frdc_db_cache_t *dbc,
    const char *query_utf8,
    int limit,
    yyjson_mut_doc *doc,
    yyjson_mut_val *root_obj)
{
    if (!dbc->has_okf_fts) return;
    sqlite3 *db = dbc->db;
    tok_vec_t tokens = {NULL, 0, 0};
    sbuf_t qbuf = {NULL, 0, 0};
    if (tokenize_query(query_utf8, &tokens, 1) != 0 || tokens.count == 0) {
        tok_vec_free(&tokens);
        return;
    }
    if (build_fts_query(&tokens, "OR", 0, NULL, &qbuf) != 0 || !qbuf.data) {
        sbuf_free(&qbuf);
        tok_vec_free(&tokens);
        return;
    }

    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    int has_meta = dbc->has_okf_concepts;
    int has_ext = has_meta && dbc->has_okf_extended;
    const char *sql = has_ext
        ? "SELECT c.okf_id, c.title, c.summary, c.domain, c.primary_ops_json, "
          "       c.source_url, -bm25(okf_fts) AS rel "
          "FROM okf_fts JOIN okf_concepts c ON c.okf_row = okf_fts.rowid "
          "WHERE okf_fts MATCH ?1 ORDER BY bm25(okf_fts) ASC LIMIT ?2"
        : (has_meta
            ? "SELECT c.okf_id, c.title, c.summary, -bm25(okf_fts) AS rel "
              "FROM okf_fts JOIN okf_concepts c ON c.okf_row = okf_fts.rowid "
              "WHERE okf_fts MATCH ?1 ORDER BY bm25(okf_fts) ASC LIMIT ?2"
            : "SELECT rowid, '', '', -bm25(okf_fts) AS rel "
              "FROM okf_fts WHERE okf_fts MATCH ?1 ORDER BY bm25(okf_fts) ASC LIMIT ?2");

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_text(stmt, 1, qbuf.data, -1, SQLITE_STATIC);
        sqlite3_bind_int64(stmt, 2, (sqlite3_int64)(limit > 0 ? limit : 5));
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            const char *oid = col_text_safe(stmt, 0);
            yyjson_mut_val *e = yyjson_mut_obj(doc);
            yyjson_mut_obj_add_strcpy(doc, e, "id", oid);
            yyjson_mut_obj_add_strcpy(doc, e, "okf_id", oid);
            yyjson_mut_obj_add_strcpy(doc, e, "title", col_text_safe(stmt, 1));
            yyjson_mut_obj_add_strcpy(doc, e, "summary", col_text_safe(stmt, 2));
            if (has_ext) {
                char uri_buf[320];
                snprintf(uri_buf, sizeof(uri_buf), "frdc://okf/%s", oid);
                yyjson_mut_obj_add_strcpy(doc, e, "uri", uri_buf);
                yyjson_mut_obj_add_strcpy(doc, e, "domain", col_text_safe(stmt, 3));
                json_add_parsed_arr_or_empty(doc, e, "primary_ops", col_text_safe(stmt, 4));
                yyjson_mut_obj_add_strcpy(doc, e, "source_url", col_text_safe(stmt, 5));
                yyjson_mut_obj_add_real(doc, e, "score", round4(sqlite3_column_double(stmt, 6)));
            } else {
                yyjson_mut_obj_add_real(doc, e, "score", round4(sqlite3_column_double(stmt, 3)));
            }
            yyjson_mut_arr_append(arr, e);
        }
        sqlite3_finalize(stmt);
    }
    yyjson_mut_obj_add_val(doc, root_obj, "okf_matches", arr);
    sbuf_free(&qbuf);
    tok_vec_free(&tokens);
}

/* -------------------------------------------------------------------------
 * Levenshtein distance (bounded dynamic rows, zero VLAs)
 * ------------------------------------------------------------------------- */

static size_t levenshtein_ascii(const char *a, const char *b) {
    size_t la = strlen(a);
    size_t lb = strlen(b);
    if (la > FRDC_LEV_MAX_LEN || lb > FRDC_LEV_MAX_LEN) return (size_t)-1;
    if (la == 0) return lb;
    if (lb == 0) return la;

    size_t *prev = (size_t *)malloc((lb + 1U) * sizeof(size_t));
    size_t *curr = (size_t *)malloc((lb + 1U) * sizeof(size_t));
    if (!prev || !curr) {
        free(prev);
        free(curr);
        return (size_t)-1;
    }

    for (size_t j = 0; j <= lb; j++) prev[j] = j;
    for (size_t i = 1; i <= la; i++) {
        curr[0] = i;
        unsigned char ca = (unsigned char)ascii_lower_byte((unsigned char)a[i - 1U]);
        for (size_t j = 1; j <= lb; j++) {
            unsigned char cb = (unsigned char)ascii_lower_byte((unsigned char)b[j - 1U]);
            size_t cost = (ca == cb) ? 0U : 1U;
            size_t d_del = prev[j] + 1U;
            size_t d_ins = curr[j - 1U] + 1U;
            size_t d_sub = prev[j - 1U] + cost;
            size_t best = (d_del < d_ins) ? d_del : d_ins;
            if (d_sub < best) best = d_sub;
            curr[j] = best;
        }
        size_t *tmp = prev;
        prev = curr;
        curr = tmp;
    }
    size_t dist = prev[lb];
    free(prev);
    free(curr);
    return dist;
}

static int find_nearest_op_by_edit_distance(
    sqlite3 *db,
    const char *dot_norm,
    uint32_t pillar_mask,
    char **out_op,
    size_t *out_dist,
    int *out_tie)
{
    *out_op = NULL;
    *out_dist = (size_t)-1;
    *out_tie = 0;
    if (!dot_norm || dot_norm[0] == '\0') return FRDC_SEARCH_OK;

    static const char *sql =
        "SELECT op_id FROM ops WHERE (pillar_bit & ?1) != 0 ORDER BY op_id ASC";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return FRDC_SEARCH_ERR_SQL;
    }
    sqlite3_bind_int64(stmt, 1, (sqlite3_int64)pillar_mask);

    size_t best_d = (size_t)-1;
    int tie = 0;
    char *best_id = NULL;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const char *cand = col_text_safe(stmt, 0);
        size_t d = levenshtein_ascii(dot_norm, cand);
        if (d < best_d) {
            char *cp = c99_strdup(cand);
            if (!cp) {
                free(best_id);
                sqlite3_finalize(stmt);
                return FRDC_SEARCH_ERR_NOMEM;
            }
            free(best_id);
            best_id = cp;
            best_d = d;
            tie = 0;
        } else if (d == best_d && best_d != (size_t)-1) {
            tie = 1;
        }
    }
    sqlite3_finalize(stmt);
    *out_op = best_id;
    *out_dist = best_d;
    *out_tie = tie;
    return FRDC_SEARCH_OK;
}

static void append_patch_for_op(
    yyjson_mut_doc *doc,
    yyjson_mut_val *patch_arr,
    const char *top_op,
    const char *implied_params_json)
{
    yyjson_mut_val *rep = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, rep, "op", "replace");
    yyjson_mut_obj_add_str(doc, rep, "path", "/op");
    yyjson_mut_obj_add_strcpy(doc, rep, "value", top_op);
    yyjson_mut_arr_append(patch_arr, rep);

    if (!implied_params_json || implied_params_json[0] == '\0') return;
    yyjson_doc *pdoc = yyjson_read(implied_params_json, strlen(implied_params_json), 0);
    if (!pdoc) return;
    yyjson_val *root = yyjson_doc_get_root(pdoc);
    if (root && yyjson_is_obj(root)) {
        size_t idx = 0, max = 0;
        yyjson_val *k = NULL, *v = NULL;
        yyjson_obj_foreach(root, idx, max, k, v) {
            const char *ks = yyjson_get_str(k);
            if (!ks || ks[0] == '\0') continue;
            sbuf_t path = {NULL, 0, 0};
            if (json_append_rfc6902_path(&path, "/params/", ks) == 0 && path.data) {
                yyjson_mut_val *add = yyjson_mut_obj(doc);
                yyjson_mut_obj_add_str(doc, add, "op", "add");
                yyjson_mut_obj_add_strcpy(doc, add, "path", path.data);
                yyjson_mut_obj_add_val(doc, add, "value", yyjson_val_mut_copy(doc, v));
                yyjson_mut_arr_append(patch_arr, add);
            }
            sbuf_free(&path);
        }
    }
    yyjson_doc_free(pdoc);
}

static void build_implied_hint_suffix(const char *implied_params_json, sbuf_t *out) {
    if (!implied_params_json || implied_params_json[0] == '\0') return;
    yyjson_doc *pdoc = yyjson_read(implied_params_json, strlen(implied_params_json), 0);
    if (!pdoc) return;
    yyjson_val *root = yyjson_doc_get_root(pdoc);
    if (root && yyjson_is_obj(root) && yyjson_obj_size(root) > 0) {
        int first = 1;
        size_t idx = 0, max = 0;
        yyjson_val *k = NULL, *v = NULL;
        (void)sbuf_append_s(out, " (sets ");
        yyjson_obj_foreach(root, idx, max, k, v) {
            const char *ks = yyjson_get_str(k);
            if (!ks) continue;
            if (!first) (void)sbuf_append_s(out, ", ");
            first = 0;
            (void)sbuf_append_s(out, "--");
            for (size_t i = 0; ks[i] != '\0'; i++) {
                (void)sbuf_append_c(out, ks[i] == '_' ? '-' : ks[i]);
            }
            (void)sbuf_append_c(out, ' ');
            if (yyjson_is_str(v)) {
                (void)sbuf_append_s(out, yyjson_get_str(v));
            } else {
                size_t vlen = 0;
                char *vs = yyjson_val_write(v, 0, &vlen);
                if (vs) {
                    (void)sbuf_append_n(out, vs, vlen);
                    free(vs);
                }
            }
        }
        (void)sbuf_append_c(out, ')');
    }
    yyjson_doc_free(pdoc);
}

/* -------------------------------------------------------------------------
 * Opt-in local-only FRDC_SEARCH_LOG NDJSON capture (off by default)
 * ------------------------------------------------------------------------- */

static void maybe_log_search_event(
    const char *event,
    const char *query,
    uint64_t count,
    const char *top_op)
{
    const char *log_path = getenv("FRDC_SEARCH_LOG");
    if (!log_path || log_path[0] == '\0') return;

    yyjson_mut_doc *ldoc = yyjson_mut_doc_new(NULL);
    if (!ldoc) return;

    yyjson_mut_val *root = yyjson_mut_obj(ldoc);
    yyjson_mut_doc_set_root(ldoc, root);
    yyjson_mut_obj_add_strcpy(ldoc, root, "event", event ? event : "search");
    yyjson_mut_obj_add_strcpy(ldoc, root, "query", query ? query : "");
    yyjson_mut_obj_add_uint(ldoc, root, "count", count);
    if (top_op && top_op[0] != '\0') {
        yyjson_mut_obj_add_strcpy(ldoc, root, "top_op", top_op);
    } else {
        yyjson_mut_obj_add_null(ldoc, root, "top_op");
    }

    size_t llen = 0U;
    char *lbuf = yyjson_mut_write(ldoc, 0, &llen);
    yyjson_mut_doc_free(ldoc);
    if (!lbuf) return;

    FILE *fp = fopen(log_path, "ab");
    if (fp) {
        if (fwrite(lbuf, 1U, llen, fp) == llen) {
            (void)fputc('\n', fp);
        }
        (void)fclose(fp);
    }
    free(lbuf);
}

/* -------------------------------------------------------------------------
 * Public runtime C ABI
 * ------------------------------------------------------------------------- */

FRDC_SQLITE_API int frdc_search_query_json(
    const char *db_path,
    const char *query_utf8,
    uint32_t pillar_mask,
    int limit,
    int include_okf,
    char **out_json,
    size_t *out_len)
{
    if (out_json) *out_json = NULL;
    if (out_len) *out_len = 0;
    if (!db_path || db_path[0] == '\0' || !out_json) return FRDC_SEARCH_ERR_ARGS;

    const frdc_db_cache_t *dbc = NULL;
    int rc = acquire_cached_db(db_path, &dbc);
    if (rc != FRDC_SEARCH_OK) return rc;
    sqlite3 *db = dbc->db;

    match_vec_t matches = {NULL, 0, 0};
    int eff_limit = (limit < 0) ? 0 : (limit > FRDC_MAX_LIMIT ? FRDC_MAX_LIMIT : limit);
    rc = run_search_core(dbc, query_utf8 ? query_utf8 : "", pillar_mask, eff_limit, &matches);
    if (rc != FRDC_SEARCH_OK) {
        match_vec_free(&matches);
        release_cached_db();
        return rc;
    }

    int has_edges = dbc->has_edges;
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        match_vec_free(&matches);
        release_cached_db();
        return FRDC_SEARCH_ERR_NOMEM;
    }

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_str(doc, root, "depth", "search");
    yyjson_mut_obj_add_strcpy(doc, root, "query", query_utf8 ? query_utf8 : "");

    size_t top_k = ((size_t)eff_limit < matches.count) ? (size_t)eff_limit : matches.count;
    yyjson_mut_obj_add_uint(doc, root, "count", (uint64_t)top_k);

    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    for (size_t i = 0; i < top_k; i++) {
        match_item_t *m = &matches.items[i];
        yyjson_mut_val *obj = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_strcpy(doc, obj, "op", m->op_id ? m->op_id : "");
        json_add_parsed_arr_or_empty(doc, obj, "path", m->path_json);
        yyjson_mut_obj_add_strcpy(doc, obj, "pillar", m->pillar ? m->pillar : "");
        yyjson_mut_obj_add_strcpy(doc, obj, "summary", m->summary ? m->summary : "");
        json_add_parsed_arr_or_empty(doc, obj, "tags", m->tags_json);
        yyjson_mut_obj_add_real(doc, obj, "score", round4(m->score));
        yyjson_mut_obj_add_real(doc, obj, "authority", round4(m->authority));
        yyjson_mut_obj_add_str(doc, obj, "match_tier", tier_name(m->tier));
        if (m->alias_kind && m->alias_kind[0] != '\0') {
            yyjson_mut_obj_add_strcpy(doc, obj, "alias_kind", m->alias_kind);
        } else {
            yyjson_mut_obj_add_null(doc, obj, "alias_kind");
        }
        const char *cid = (m->concept_id && m->concept_id[0] != '\0')
            ? m->concept_id
            : (m->primary_concept_id ? m->primary_concept_id : "");
        yyjson_mut_obj_add_strcpy(doc, obj, "concept", cid);
        json_add_parsed_or_null(doc, obj, "implied_params", m->implied_params_json, 1);
        json_add_flags_hint(doc, obj, "required_flags_hint", m->required_flags_hint);
        if (m->alias_note && m->alias_note[0] != '\0') {
            yyjson_mut_obj_add_strcpy(doc, obj, "alias_note", m->alias_note);
        } else {
            yyjson_mut_obj_add_null(doc, obj, "alias_note");
        }
        attach_related_ops(db, has_edges, pillar_mask, m->op_id, doc, obj);
        yyjson_mut_arr_append(arr, obj);
    }
    yyjson_mut_obj_add_val(doc, root, "matches", arr);

    int weak_or_empty = (top_k == 0U || matches.items[0].score < 30.0);
    if (dbc->has_okf_fts && !is_blank_utf8(query_utf8) && (include_okf || weak_or_empty)) {
        attach_okf_matches(dbc, query_utf8, eff_limit, doc, root);
    }

    rc = json_finalize_doc(doc, out_json, out_len);
    release_cached_db();
    if (rc == FRDC_SEARCH_OK) {
        const char *top_op = (top_k > 0U && matches.items[0].op_id)
            ? matches.items[0].op_id
            : NULL;
        maybe_log_search_event("search", query_utf8 ? query_utf8 : "", (uint64_t)top_k, top_op);
    }
    yyjson_mut_doc_free(doc);
    match_vec_free(&matches);
    return rc;
}

FRDC_SQLITE_API int frdc_search_suggest_op_json(
    const char *db_path,
    const char *attempted_utf8,
    uint32_t pillar_mask,
    char **out_json,
    size_t *out_len)
{
    if (out_json) *out_json = NULL;
    if (out_len) *out_len = 0;
    if (!db_path || db_path[0] == '\0' || !out_json) return FRDC_SEARCH_ERR_ARGS;

    const char *attempted = attempted_utf8 ? attempted_utf8 : "";
    const frdc_db_cache_t *dbc = NULL;
    int rc = acquire_cached_db(db_path, &dbc);
    if (rc != FRDC_SEARCH_OK) return rc;
    sqlite3 *db = dbc->db;

    sbuf_t space_norm = {NULL, 0, 0};
    sbuf_t sep_norm = {NULL, 0, 0};
    sbuf_t dot_norm = {NULL, 0, 0};
    match_vec_t search_matches = {NULL, 0, 0};
    char *lev_op = NULL;
    size_t lev_dist = (size_t)-1;
    int lev_tie = 0;

    char *top_op = NULL;
    char *top_tier = NULL;
    char *top_alias_kind = NULL;
    char *top_implied = NULL;
    char *top_flags = NULL;
    char *top_note = NULL;
    size_t out_dist = 0;
    uint64_t sugg_count = 0U;
    int has_alias_hit = 0;

    if (normalize_alias_forms(attempted, &space_norm, &sep_norm, &dot_norm) != 0) {
        rc = FRDC_SEARCH_ERR_NOMEM;
        goto cleanup;
    }

    /* 1. Exact strict_aliases resolution (preferring virtual_op). */
    {
        static const char *sql_alias =
            "SELECT sa.op_id, sa.match_kind, sa.implied_params_json, "
            "       sa.required_flags_hint, sa.note "
            "FROM strict_aliases sa "
            "JOIN ops o ON o.op_id = sa.op_id "
            "WHERE sa.alias_norm IN (?1, ?2, ?3) AND (o.pillar_bit & ?4) != 0 "
            "ORDER BY CASE WHEN sa.match_kind = 'virtual_op' THEN 0 ELSE 1 END ASC, "
            "         sa.priority DESC, o.authority DESC, sa.op_id ASC "
            "LIMIT 1";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql_alias, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, dot_norm.data ? dot_norm.data : "", -1, SQLITE_STATIC);
            sqlite3_bind_text(stmt, 2, space_norm.data ? space_norm.data : "", -1, SQLITE_STATIC);
            sqlite3_bind_text(stmt, 3, sep_norm.data ? sep_norm.data : "", -1, SQLITE_STATIC);
            sqlite3_bind_int64(stmt, 4, (sqlite3_int64)pillar_mask);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                has_alias_hit = 1;
                top_op = c99_strdup(col_text_safe(stmt, 0));
                top_tier = c99_strdup("strict_alias");
                top_alias_kind = c99_strdup(col_text_safe(stmt, 1));
                top_implied = c99_strdup(col_text_safe(stmt, 2));
                top_flags = c99_strdup(col_text_safe(stmt, 3));
                top_note = c99_strdup(col_text_safe(stmt, 4));
            }
            sqlite3_finalize(stmt);
        } else {
            rc = FRDC_SEARCH_ERR_SQL;
            goto cleanup;
        }
    }

    /* 2. Exact op_id match (e.g. spaced form "estimate regression reg"). */
    if (!has_alias_hit && dot_norm.data && dot_norm.data[0] != '\0') {
        static const char *sql_op =
            "SELECT op_id FROM ops "
            "WHERE op_id = ?1 AND (pillar_bit & ?2) != 0 LIMIT 1";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql_op, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, dot_norm.data, -1, SQLITE_STATIC);
            sqlite3_bind_int64(stmt, 2, (sqlite3_int64)pillar_mask);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                top_op = c99_strdup(col_text_safe(stmt, 0));
                top_tier = c99_strdup("exact_op");
            }
            sqlite3_finalize(stmt);
        }
    }

    /* 3. Ranked search candidates + Levenshtein fallback. */
    if (!is_blank_utf8(attempted)) {
        rc = run_search_core(dbc, attempted, pillar_mask, FRDC_SUGGEST_LIMIT, &search_matches);
        if (rc != FRDC_SEARCH_OK) goto cleanup;
    }

    if (!top_op) {
        rc = find_nearest_op_by_edit_distance(
            db, dot_norm.data ? dot_norm.data : "", pillar_mask,
            &lev_op, &lev_dist, &lev_tie);
        if (rc != FRDC_SEARCH_OK) goto cleanup;

        size_t max_d = (dot_norm.len >= 12U) ? 3U : 2U;
        if (lev_op && !lev_tie && lev_dist <= max_d) {
            top_op = c99_strdup(lev_op);
            top_tier = c99_strdup("edit_distance");
            out_dist = lev_dist;
        } else if (search_matches.count > 0) {
            double s1 = search_matches.items[0].score;
            double s2 = (search_matches.count > 1U) ? search_matches.items[1].score : 0.0;
            if (s1 >= 5.0 && s1 > s2 + 1.0) {
                top_op = c99_strdup(search_matches.items[0].op_id);
                top_tier = c99_strdup(tier_name(search_matches.items[0].tier));
                if (search_matches.items[0].alias_kind) {
                    top_alias_kind = c99_strdup(search_matches.items[0].alias_kind);
                }
                if (search_matches.items[0].implied_params_json) {
                    top_implied = c99_strdup(search_matches.items[0].implied_params_json);
                }
                if (search_matches.items[0].required_flags_hint) {
                    top_flags = c99_strdup(search_matches.items[0].required_flags_hint);
                }
                if (search_matches.items[0].alias_note) {
                    top_note = c99_strdup(search_matches.items[0].alias_note);
                }
            }
        }
    }

    /* Deduplicated suggestion list (up to FRDC_SUGGEST_LIMIT). */
    tok_vec_t suggs = {NULL, 0, 0};
    if (top_op && top_op[0] != '\0') {
        (void)tok_vec_push(&suggs, top_op, strlen(top_op));
    }
    for (size_t i = 0; i < search_matches.count && suggs.count < FRDC_SUGGEST_LIMIT; i++) {
        const char *cid = search_matches.items[i].op_id;
        if (cid && !tok_vec_contains(&suggs, cid)) {
            (void)tok_vec_push(&suggs, cid, strlen(cid));
        }
    }

    /* Build actionable fix_hint. */
    sbuf_t hint = {NULL, 0, 0};
    if (has_alias_hit && top_op) {
        (void)sbuf_append_s(&hint, "Operation '");
        (void)sbuf_append_s(&hint, attempted);
        (void)sbuf_append_s(&hint, "' maps to '");
        (void)sbuf_append_s(&hint, top_op);
        (void)sbuf_append_c(&hint, '\'');
        if (top_note && top_note[0] != '\0') {
            (void)sbuf_append_s(&hint, " (");
            (void)sbuf_append_s(&hint, top_note);
            (void)sbuf_append_c(&hint, ')');
        } else {
            build_implied_hint_suffix(top_implied, &hint);
        }
        if (top_flags && top_flags[0] != '\0') {
            (void)sbuf_append_s(&hint, "; consider ");
            (void)sbuf_append_s(&hint, top_flags);
        }
        (void)sbuf_append_c(&hint, '.');
    } else if (suggs.count > 0) {
        (void)sbuf_append_s(&hint, "Did you mean: ");
        for (size_t i = 0; i < suggs.count; i++) {
            if (i > 0) (void)sbuf_append_s(&hint, ", ");
            (void)sbuf_append_s(&hint, suggs.items[i]);
            if (i == 0 && top_op && strcmp(suggs.items[0], top_op) == 0) {
                build_implied_hint_suffix(top_implied, &hint);
            }
        }
        if (top_flags && top_flags[0] != '\0') {
            (void)sbuf_append_s(&hint, "; consider ");
            (void)sbuf_append_s(&hint, top_flags);
        }
        (void)sbuf_append_c(&hint, '?');
    } else {
        (void)sbuf_append_s(&hint, "Run 'frdc schema' to inspect enabled pillars and operations.");
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        sbuf_free(&hint);
        tok_vec_free(&suggs);
        rc = FRDC_SEARCH_ERR_NOMEM;
        goto cleanup;
    }

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_strcpy(doc, root, "attempted", attempted);
    if (top_op && top_op[0] != '\0') {
        yyjson_mut_obj_add_strcpy(doc, root, "top_op", top_op);
        yyjson_mut_obj_add_strcpy(doc, root, "match_tier", top_tier ? top_tier : "fts");
    } else {
        yyjson_mut_obj_add_null(doc, root, "top_op");
        yyjson_mut_obj_add_null(doc, root, "match_tier");
    }
    if (top_alias_kind && top_alias_kind[0] != '\0') {
        yyjson_mut_obj_add_strcpy(doc, root, "alias_kind", top_alias_kind);
    } else {
        yyjson_mut_obj_add_null(doc, root, "alias_kind");
    }
    yyjson_mut_obj_add_uint(doc, root, "distance", (uint64_t)out_dist);
    json_add_parsed_or_null(doc, root, "implied_params", top_implied, 1);
    json_add_flags_hint(doc, root, "required_flags_hint", top_flags);
    yyjson_mut_obj_add_strcpy(doc, root, "fix_hint", hint.data ? hint.data : "");

    if (top_op && top_op[0] != '\0') {
        yyjson_mut_val *patch_arr = yyjson_mut_arr(doc);
        append_patch_for_op(doc, patch_arr, top_op, top_implied);
        yyjson_mut_obj_add_val(doc, root, "suggested_patch", patch_arr);
    } else {
        yyjson_mut_obj_add_null(doc, root, "suggested_patch");
    }

    yyjson_mut_val *sarr = yyjson_mut_arr(doc);
    for (size_t i = 0; i < suggs.count; i++) {
        yyjson_mut_arr_add_strcpy(doc, sarr, suggs.items[i]);
    }
    yyjson_mut_obj_add_val(doc, root, "suggestions", sarr);

    rc = json_finalize_doc(doc, out_json, out_len);
    sugg_count = (uint64_t)suggs.count;
    yyjson_mut_doc_free(doc);
    sbuf_free(&hint);
    tok_vec_free(&suggs);

cleanup:
    release_cached_db();
    if (rc == FRDC_SEARCH_OK) {
        maybe_log_search_event("suggest", attempted, sugg_count, top_op);
    }
    free(top_op);
    free(top_tier);
    free(top_alias_kind);
    free(top_implied);
    free(top_flags);
    free(top_note);
    free(lev_op);
    sbuf_free(&space_norm);
    sbuf_free(&sep_norm);
    sbuf_free(&dot_norm);
    match_vec_free(&search_matches);
    return rc;
}

FRDC_SQLITE_API int frdc_search_read_concept_json(
    const char *db_path,
    const char *concept_id_utf8,
    uint32_t pillar_mask,
    char **out_json,
    size_t *out_len)
{
    if (out_json) *out_json = NULL;
    if (out_len) *out_len = 0;
    if (!db_path || db_path[0] == '\0' || !concept_id_utf8 || !out_json) {
        return FRDC_SEARCH_ERR_ARGS;
    }

    const frdc_db_cache_t *dbc = NULL;
    int rc = acquire_cached_db(db_path, &dbc);
    if (rc != FRDC_SEARCH_OK) return rc;
    sqlite3 *db = dbc->db;

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        release_cached_db();
        return FRDC_SEARCH_ERR_NOMEM;
    }
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    int found = 0;
    if (dbc->has_concepts) {
        static const char *sql_c =
            "SELECT concept_id, title, phrases_json, summary "
            "FROM concepts WHERE concept_id = ?1 LIMIT 1";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql_c, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, concept_id_utf8, -1, SQLITE_STATIC);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                found = 1;
                yyjson_mut_obj_add_bool(doc, root, "found", true);
                yyjson_mut_obj_add_str(doc, root, "source", "catalog");
                yyjson_mut_obj_add_strcpy(doc, root, "concept_id", col_text_safe(stmt, 0));
                yyjson_mut_obj_add_strcpy(doc, root, "title", col_text_safe(stmt, 1));
                json_add_parsed_arr_or_empty(doc, root, "phrases", col_text_safe(stmt, 2));
                yyjson_mut_obj_add_strcpy(doc, root, "summary", col_text_safe(stmt, 3));
            }
            sqlite3_finalize(stmt);
        }
    }

    yyjson_mut_val *ops_arr = yyjson_mut_arr(doc);
    if (!found && dbc->has_okf_concepts && dbc->has_okf_extended) {
        static const char *sql_okf =
            "SELECT okf_id, title, summary, domain, primary_ops_json, body_md, source_url "
            "FROM okf_concepts WHERE okf_id = ?1 LIMIT 1";
        sqlite3_stmt *ostmt = NULL;
        if (sqlite3_prepare_v2(db, sql_okf, -1, &ostmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(ostmt, 1, concept_id_utf8, -1, SQLITE_STATIC);
            if (sqlite3_step(ostmt) == SQLITE_ROW) {
                const char *oid = col_text_safe(ostmt, 0);
                const char *pops_raw = col_text_safe(ostmt, 4);
                char uri_buf[320];
                snprintf(uri_buf, sizeof(uri_buf), "frdc://okf/%s", oid);
                found = 2;
                yyjson_mut_obj_add_bool(doc, root, "found", true);
                yyjson_mut_obj_add_str(doc, root, "source", "okf");
                yyjson_mut_obj_add_strcpy(doc, root, "concept_id", oid);
                yyjson_mut_obj_add_strcpy(doc, root, "title", col_text_safe(ostmt, 1));
                yyjson_mut_obj_add_strcpy(doc, root, "summary", col_text_safe(ostmt, 2));
                yyjson_mut_obj_add_strcpy(doc, root, "domain", col_text_safe(ostmt, 3));
                json_add_parsed_arr_or_empty(doc, root, "primary_ops", pops_raw);
                yyjson_mut_obj_add_strcpy(doc, root, "body_md", col_text_safe(ostmt, 5));
                yyjson_mut_obj_add_strcpy(doc, root, "source_url", col_text_safe(ostmt, 6));
                yyjson_mut_obj_add_strcpy(doc, root, "uri", uri_buf);

                yyjson_doc *pdoc = yyjson_read(pops_raw, strlen(pops_raw), 0);
                yyjson_val *proot = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
                if (proot && yyjson_is_arr(proot)) {
                    static const char *sql_op_lookup =
                        "SELECT op_id, pillar, summary, authority "
                        "FROM ops WHERE op_id = ?1 AND (pillar_bit & ?2) != 0 LIMIT 1";
                    sqlite3_stmt *op_st = NULL;
                    if (sqlite3_prepare_v2(db, sql_op_lookup, -1, &op_st, NULL) == SQLITE_OK) {
                        int has_edges = dbc->has_edges;
                        size_t idx = 0U, max = 0U;
                        yyjson_val *ov = NULL;
                        int rank = 1;
                        yyjson_arr_foreach(proot, idx, max, ov) {
                            if (!ov || !yyjson_is_str(ov)) continue;
                            const char *op_s = yyjson_get_str(ov);
                            sqlite3_reset(op_st);
                            sqlite3_clear_bindings(op_st);
                            sqlite3_bind_text(op_st, 1, op_s, -1, SQLITE_STATIC);
                            sqlite3_bind_int64(op_st, 2, (sqlite3_int64)pillar_mask);
                            if (sqlite3_step(op_st) == SQLITE_ROW) {
                                const char *op_id = col_text_safe(op_st, 0);
                                yyjson_mut_val *e = yyjson_mut_obj(doc);
                                yyjson_mut_obj_add_strcpy(doc, e, "op", op_id);
                                yyjson_mut_obj_add_int(doc, e, "rank", rank);
                                yyjson_mut_obj_add_str(doc, e, "role", rank == 1 ? "primary" : "core");
                                yyjson_mut_obj_add_strcpy(doc, e, "pillar", col_text_safe(op_st, 1));
                                yyjson_mut_obj_add_strcpy(doc, e, "summary", col_text_safe(op_st, 2));
                                yyjson_mut_obj_add_real(doc, e, "authority", round4(sqlite3_column_double(op_st, 3)));
                                attach_related_ops(db, has_edges, pillar_mask, op_id, doc, e);
                                yyjson_mut_arr_append(ops_arr, e);
                                rank++;
                            }
                        }
                        sqlite3_finalize(op_st);
                    }
                }
                if (pdoc) yyjson_doc_free(pdoc);
            }
            sqlite3_finalize(ostmt);
        }
        if (found == 2) {
            yyjson_mut_obj_add_val(doc, root, "ops", ops_arr);
        }
    }

    if (!found) {
        yyjson_mut_obj_add_bool(doc, root, "found", false);
        yyjson_mut_obj_add_strcpy(doc, root, "concept_id", concept_id_utf8);
        yyjson_mut_obj_add_val(doc, root, "ops", ops_arr);
    } else if (found == 1) {
        int has_edges = dbc->has_edges;
        if (dbc->has_concept_ops) {
            static const char *sql_ops =
                "SELECT o.op_id, co.rank, co.role, o.pillar, o.summary, o.authority "
                "FROM concept_ops co "
                "JOIN ops o ON o.op_id = co.op_id "
                "WHERE co.concept_id = ?1 AND (o.pillar_bit & ?2) != 0 "
                "ORDER BY co.rank ASC, o.authority DESC, o.op_id ASC";
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(db, sql_ops, -1, &stmt, NULL) == SQLITE_OK) {
                sqlite3_bind_text(stmt, 1, concept_id_utf8, -1, SQLITE_STATIC);
                sqlite3_bind_int64(stmt, 2, (sqlite3_int64)pillar_mask);
                while (sqlite3_step(stmt) == SQLITE_ROW) {
                    const char *op_id = col_text_safe(stmt, 0);
                    yyjson_mut_val *e = yyjson_mut_obj(doc);
                    yyjson_mut_obj_add_strcpy(doc, e, "op", op_id);
                    yyjson_mut_obj_add_int(doc, e, "rank", sqlite3_column_int64(stmt, 1));
                    yyjson_mut_obj_add_strcpy(doc, e, "role", col_text_safe(stmt, 2));
                    yyjson_mut_obj_add_strcpy(doc, e, "pillar", col_text_safe(stmt, 3));
                    yyjson_mut_obj_add_strcpy(doc, e, "summary", col_text_safe(stmt, 4));
                    yyjson_mut_obj_add_real(doc, e, "authority", round4(sqlite3_column_double(stmt, 5)));
                    attach_related_ops(db, has_edges, pillar_mask, op_id, doc, e);
                    yyjson_mut_arr_append(ops_arr, e);
                }
                sqlite3_finalize(stmt);
            }
        }
        yyjson_mut_obj_add_val(doc, root, "ops", ops_arr);
        if (dbc->has_okf_concepts && dbc->has_okf_extended) {
            static const char *sql_enrich =
                "SELECT okf_id, title, summary, domain, primary_ops_json, body_md, source_url "
                "FROM okf_concepts WHERE okf_id = ?1 LIMIT 1";
            sqlite3_stmt *estmt = NULL;
            if (sqlite3_prepare_v2(db, sql_enrich, -1, &estmt, NULL) == SQLITE_OK) {
                sqlite3_bind_text(estmt, 1, concept_id_utf8, -1, SQLITE_STATIC);
                if (sqlite3_step(estmt) == SQLITE_ROW) {
                    const char *oid = col_text_safe(estmt, 0);
                    char uri_buf[320];
                    snprintf(uri_buf, sizeof(uri_buf), "frdc://okf/%s", oid);
                    yyjson_mut_val *okf_obj = yyjson_mut_obj(doc);
                    yyjson_mut_obj_add_strcpy(doc, okf_obj, "okf_id", oid);
                    yyjson_mut_obj_add_strcpy(doc, okf_obj, "uri", uri_buf);
                    yyjson_mut_obj_add_strcpy(doc, okf_obj, "title", col_text_safe(estmt, 1));
                    yyjson_mut_obj_add_strcpy(doc, okf_obj, "summary", col_text_safe(estmt, 2));
                    yyjson_mut_obj_add_strcpy(doc, okf_obj, "domain", col_text_safe(estmt, 3));
                    json_add_parsed_arr_or_empty(doc, okf_obj, "primary_ops", col_text_safe(estmt, 4));
                    yyjson_mut_obj_add_strcpy(doc, okf_obj, "body_md", col_text_safe(estmt, 5));
                    yyjson_mut_obj_add_strcpy(doc, okf_obj, "source_url", col_text_safe(estmt, 6));
                    yyjson_mut_obj_add_val(doc, root, "okf", okf_obj);
                }
                sqlite3_finalize(estmt);
            }
        }
    }

    rc = json_finalize_doc(doc, out_json, out_len);
    yyjson_mut_doc_free(doc);
    release_cached_db();
    return rc;
}

FRDC_SQLITE_API int frdc_search_read_okf_json(
    const char *db_path,
    const char *okf_id_utf8,
    char **out_json,
    size_t *out_len)
{
    if (out_json) *out_json = NULL;
    if (out_len) *out_len = 0;
    if (!db_path || db_path[0] == '\0' || !okf_id_utf8 || !out_json) {
        return FRDC_SEARCH_ERR_ARGS;
    }

    const frdc_db_cache_t *dbc = NULL;
    int rc = acquire_cached_db(db_path, &dbc);
    if (rc != FRDC_SEARCH_OK) return rc;
    sqlite3 *db = dbc->db;

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        release_cached_db();
        return FRDC_SEARCH_ERR_NOMEM;
    }
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    int found = 0;
    if (dbc->has_okf_concepts && dbc->has_okf_extended && okf_id_utf8[0] != '\0') {
        static const char *sql_okf =
            "SELECT okf_id, title, summary, domain, primary_ops_json, body_md, source_url "
            "FROM okf_concepts WHERE okf_id = ?1 LIMIT 1";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(db, sql_okf, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, okf_id_utf8, -1, SQLITE_STATIC);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                const char *oid = col_text_safe(stmt, 0);
                char uri_buf[320];
                snprintf(uri_buf, sizeof(uri_buf), "frdc://okf/%s", oid);
                found = 1;
                yyjson_mut_obj_add_bool(doc, root, "found", true);
                yyjson_mut_obj_add_strcpy(doc, root, "okf_id", oid);
                yyjson_mut_obj_add_strcpy(doc, root, "uri", uri_buf);
                yyjson_mut_obj_add_strcpy(doc, root, "title", col_text_safe(stmt, 1));
                yyjson_mut_obj_add_strcpy(doc, root, "summary", col_text_safe(stmt, 2));
                yyjson_mut_obj_add_strcpy(doc, root, "domain", col_text_safe(stmt, 3));
                json_add_parsed_arr_or_empty(doc, root, "primary_ops", col_text_safe(stmt, 4));
                yyjson_mut_obj_add_strcpy(doc, root, "body_md", col_text_safe(stmt, 5));
                yyjson_mut_obj_add_strcpy(doc, root, "source_url", col_text_safe(stmt, 6));
            }
            sqlite3_finalize(stmt);
        }
    }
    if (!found) {
        yyjson_mut_obj_add_bool(doc, root, "found", false);
        yyjson_mut_obj_add_strcpy(doc, root, "okf_id", okf_id_utf8);
    }

    rc = json_finalize_doc(doc, out_json, out_len);
    yyjson_mut_doc_free(doc);
    release_cached_db();
    return rc;
}

FRDC_SQLITE_API void frdc_search_free(char *ptr) {
    free(ptr);
}

FRDC_SQLITE_API void frdc_search_reset_cache(void);
FRDC_SQLITE_API void frdc_search_reset_cache(void) {
    db_cache_lock();
    db_cache_reset_locked();
    db_cache_unlock();
}

/* -------------------------------------------------------------------------
 * Minimal build-time writer C ABI wrappers
 * ------------------------------------------------------------------------- */

FRDC_SQLITE_API int frdc_sqlite_open_rw(const char *path_utf8, frdc_sqlite_db **out_db) {
    if (!path_utf8 || path_utf8[0] == '\0' || !out_db) return SQLITE_MISUSE;
    *out_db = NULL;
    return sqlite3_open_v2(
        path_utf8,
        out_db,
        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX,
        NULL);
}

FRDC_SQLITE_API int frdc_sqlite_close(frdc_sqlite_db *db) {
    if (!db) return SQLITE_OK;
    return sqlite3_close_v2(db);
}

FRDC_SQLITE_API int frdc_sqlite_exec(frdc_sqlite_db *db, const char *sql_utf8) {
    if (!db || !sql_utf8) return SQLITE_MISUSE;
    return sqlite3_exec(db, sql_utf8, NULL, NULL, NULL);
}

FRDC_SQLITE_API int frdc_sqlite_prepare(
    frdc_sqlite_db *db,
    const char *sql_utf8,
    frdc_sqlite_stmt **out_stmt)
{
    if (!db || !sql_utf8 || !out_stmt) return SQLITE_MISUSE;
    *out_stmt = NULL;
    return sqlite3_prepare_v2(db, sql_utf8, -1, out_stmt, NULL);
}

FRDC_SQLITE_API int frdc_sqlite_bind_text(
    frdc_sqlite_stmt *stmt,
    int idx,
    const char *text_utf8,
    int n_bytes)
{
    if (!stmt) return SQLITE_MISUSE;
    if (!text_utf8) return sqlite3_bind_null(stmt, idx);
    return sqlite3_bind_text(stmt, idx, text_utf8, n_bytes, SQLITE_TRANSIENT);
}

FRDC_SQLITE_API int frdc_sqlite_bind_int64(frdc_sqlite_stmt *stmt, int idx, int64_t val) {
    if (!stmt) return SQLITE_MISUSE;
    return sqlite3_bind_int64(stmt, idx, (sqlite3_int64)val);
}

FRDC_SQLITE_API int frdc_sqlite_bind_double(frdc_sqlite_stmt *stmt, int idx, double val) {
    if (!stmt) return SQLITE_MISUSE;
    return sqlite3_bind_double(stmt, idx, val);
}

FRDC_SQLITE_API int frdc_sqlite_bind_null(frdc_sqlite_stmt *stmt, int idx) {
    if (!stmt) return SQLITE_MISUSE;
    return sqlite3_bind_null(stmt, idx);
}

FRDC_SQLITE_API int frdc_sqlite_step(frdc_sqlite_stmt *stmt) {
    if (!stmt) return SQLITE_MISUSE;
    return sqlite3_step(stmt);
}

FRDC_SQLITE_API int frdc_sqlite_reset(frdc_sqlite_stmt *stmt) {
    if (!stmt) return SQLITE_MISUSE;
    return sqlite3_reset(stmt);
}

FRDC_SQLITE_API int frdc_sqlite_clear_bindings(frdc_sqlite_stmt *stmt) {
    if (!stmt) return SQLITE_MISUSE;
    return sqlite3_clear_bindings(stmt);
}

FRDC_SQLITE_API int frdc_sqlite_finalize(frdc_sqlite_stmt *stmt) {
    if (!stmt) return SQLITE_OK;
    return sqlite3_finalize(stmt);
}

FRDC_SQLITE_API const char *frdc_sqlite_errmsg(frdc_sqlite_db *db) {
    if (!db) return "null sqlite handle";
    const char *msg = sqlite3_errmsg(db);
    return msg ? msg : "unknown sqlite error";
}

FRDC_SQLITE_API int frdc_sqlite_column_count(frdc_sqlite_stmt *stmt) {
    if (!stmt) return 0;
    return sqlite3_column_count(stmt);
}

FRDC_SQLITE_API int frdc_sqlite_column_type(frdc_sqlite_stmt *stmt, int col) {
    if (!stmt) return SQLITE_NULL;
    return sqlite3_column_type(stmt, col);
}

FRDC_SQLITE_API const char *frdc_sqlite_column_text(frdc_sqlite_stmt *stmt, int col) {
    if (!stmt) return "";
    const unsigned char *p = sqlite3_column_text(stmt, col);
    return p ? (const char *)p : "";
}

FRDC_SQLITE_API int64_t frdc_sqlite_column_int64(frdc_sqlite_stmt *stmt, int col) {
    if (!stmt) return 0;
    return (int64_t)sqlite3_column_int64(stmt, col);
}

FRDC_SQLITE_API double frdc_sqlite_column_double(frdc_sqlite_stmt *stmt, int col) {
    if (!stmt) return 0.0;
    return sqlite3_column_double(stmt, col);
}
