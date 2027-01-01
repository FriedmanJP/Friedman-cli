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
#  include <sys/stat.h>
#  include <time.h>
#  include <unistd.h>
#  ifdef __APPLE__
#    include <mach-o/dyld.h>
#  endif
#endif

#include "frdc_thin.h"
#include "frdc_overwatch.h"
#include "search_sqlite.h"

#ifndef FRDC_CLI_VERSION
#  define FRDC_CLI_VERSION "2.1.2"
#endif
#ifndef FRDC_MEMS_VERSION
#  define FRDC_MEMS_VERSION "2.2.3"
#endif
#ifndef FRDC_JULIA_VERSION
#  define FRDC_JULIA_VERSION "1.13"
#endif

#if defined(__clang__)
#  pragma clang diagnostic push
#  pragma clang diagnostic ignored "-Wunused-function"
#  pragma clang diagnostic ignored "-Wsign-compare"
#  pragma clang diagnostic ignored "-Wimplicit-fallthrough"
#elif defined(__GNUC__)
#  pragma GCC diagnostic push
#  pragma GCC diagnostic ignored "-Wunused-function"
#  pragma GCC diagnostic ignored "-Wsign-compare"
#  if __GNUC__ >= 7
#    pragma GCC diagnostic ignored "-Wimplicit-fallthrough"
#  endif
#endif
#define MINIZ_TINFL_IMPLEMENTATION
#include "miniz_tinfl.h"
#if defined(__clang__)
#  pragma clang diagnostic pop
#elif defined(__GNUC__)
#  pragma GCC diagnostic pop
#endif

/* -------------------------------------------------------------------------
 * Canonical domain pillar order (matches src/registry/spec.jl)
 * ------------------------------------------------------------------------- */

static const char *const FRDC_DOMAIN_PILLARS[FRDC_DOMAIN_PILLAR_COUNT] = {
    "core",
    "math",
    "data",
    "timeseries",
    "multivariate",
    "regression",
    "teststat",
    "structural",
    "io",
    "reporting",
    "plotting",
};

/* -------------------------------------------------------------------------
 * Byte-order, IEEE 802.3 CRC-32, pure-C99 ln(), and monotonic clock
 * ------------------------------------------------------------------------- */

uint32_t frdc_crc32(const uint8_t *data, size_t len) {
    uint32_t crc = 0xFFFFFFFFU;
    for (size_t i = 0; i < len; i++) {
        crc ^= (uint32_t)data[i];
        for (int b = 0; b < 8; b++) {
            uint32_t mask = (uint32_t)(-(int32_t)(crc & 1U));
            crc = (crc >> 1) ^ (0xEDB88320U & mask);
        }
    }
    return ~crc;
}

uint16_t frdc_rd_u16_be(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

uint32_t frdc_rd_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) |
           ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) |
           ((uint32_t)p[3]);
}

uint64_t frdc_rd_u64_be(const uint8_t *p) {
    return (((uint64_t)frdc_rd_u32_be(p)) << 32) |
           ((uint64_t)frdc_rd_u32_be(p + 4));
}

void frdc_wr_u16_be(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)((v >> 8) & 0xFFU);
    p[1] = (uint8_t)(v & 0xFFU);
}

void frdc_wr_u32_be(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xFFU);
    p[1] = (uint8_t)((v >> 16) & 0xFFU);
    p[2] = (uint8_t)((v >> 8) & 0xFFU);
    p[3] = (uint8_t)(v & 0xFFU);
}

void frdc_wr_u64_be(uint8_t *p, uint64_t v) {
    frdc_wr_u32_be(p, (uint32_t)((v >> 32) & 0xFFFFFFFFULL));
    frdc_wr_u32_be(p + 4, (uint32_t)(v & 0xFFFFFFFFULL));
}

uint32_t frdc_rd_u32_le(const uint8_t *p) {
    return ((uint32_t)p[0]) |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

uint64_t frdc_rd_u64_le(const uint8_t *p) {
    return ((uint64_t)frdc_rd_u32_le(p)) |
           (((uint64_t)frdc_rd_u32_le(p + 4)) << 32);
}

static double frdc_round4(double x) {
    if (x < 0.0) return 0.0;
    double scaled = x * 10000.0 + 0.5;
    if (scaled > 9.0e15) return x;
    return (double)((long long)scaled) / 10000.0;
}

double frdc_monotonic_ms(void) {
#ifdef _WIN32
    static LARGE_INTEGER freq;
    if (freq.QuadPart == 0) {
        QueryPerformanceFrequency(&freq);
    }
    LARGE_INTEGER now;
    QueryPerformanceCounter(&now);
    if (freq.QuadPart == 0) return 0.0;
    return ((double)now.QuadPart * 1000.0) / (double)freq.QuadPart;
#else
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0.0;
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1.0e6;
#endif
}

/* -------------------------------------------------------------------------
 * FRDCACHE v3 loader
 * ------------------------------------------------------------------------- */

void frdc_pack_free(frdc_pack_t *pack) {
    if (!pack) return;
    if (pack->doc) {
        yyjson_doc_free(pack->doc);
        pack->doc = NULL;
    }
    free(pack->json_buf);
    memset(pack, 0, sizeof(*pack));
}

int frdc_pack_load(const char *path, frdc_pack_t *out) {
    if (!path || !out) return -1;
    memset(out, 0, sizeof(*out));

    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;

    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return -1;
    }
    long fsize_long = ftell(fp);
    if (fsize_long < (long)FRDC_PACK_HEADER_SIZE ||
        (unsigned long)fsize_long > (unsigned long)(FRDC_PACK_HEADER_SIZE + FRDC_PACK_MAX_BYTES)) {
        fclose(fp);
        return -1;
    }
    size_t fsize = (size_t)fsize_long;
    if (fseek(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return -1;
    }

    uint8_t raw_hdr[FRDC_PACK_HEADER_SIZE];
    if (fread(raw_hdr, 1, FRDC_PACK_HEADER_SIZE, fp) != FRDC_PACK_HEADER_SIZE) {
        fclose(fp);
        return -1;
    }

    if (memcmp(raw_hdr, FRDC_PACK_MAGIC, FRDC_PACK_MAGIC_LEN) != 0) {
        fclose(fp);
        return -1;
    }

    frdc_pack_header_t hdr;
    memcpy(hdr.magic, raw_hdr, FRDC_PACK_MAGIC_LEN);
    hdr.version      = frdc_rd_u32_le(raw_hdr + 8);
    hdr.flags        = frdc_rd_u32_le(raw_hdr + 12);
    hdr.crc32        = frdc_rd_u32_le(raw_hdr + 16);
    hdr.raw_len      = frdc_rd_u32_le(raw_hdr + 20);
    hdr.comp_len     = frdc_rd_u32_le(raw_hdr + 24);
    hdr.source_stamp = frdc_rd_u64_le(raw_hdr + 28);
    hdr.op_count     = frdc_rd_u32_le(raw_hdr + 36);
    hdr.pillar_count = frdc_rd_u32_le(raw_hdr + 40);
    hdr.reserved     = frdc_rd_u32_le(raw_hdr + 44);

    if (hdr.version != FRDC_PACK_VERSION ||
        hdr.reserved != 0U ||
        hdr.comp_len == 0U || hdr.comp_len > FRDC_PACK_MAX_BYTES ||
        hdr.raw_len == 0U || hdr.raw_len > FRDC_PACK_MAX_BYTES ||
        fsize != (size_t)FRDC_PACK_HEADER_SIZE + (size_t)hdr.comp_len) {
        fclose(fp);
        return -1;
    }

    uint8_t *payload = (uint8_t *)malloc((size_t)hdr.comp_len + 1U);
    if (!payload) {
        fclose(fp);
        return -1;
    }
    if (fread(payload, 1, (size_t)hdr.comp_len, fp) != (size_t)hdr.comp_len) {
        free(payload);
        fclose(fp);
        return -1;
    }
    fclose(fp);

    if (frdc_crc32(payload, (size_t)hdr.comp_len) != hdr.crc32) {
        free(payload);
        return -1;
    }

    char *json_buf = NULL;
    size_t json_len = 0;
    if ((hdr.flags & FRDC_PACK_FLAG_ZLIB) != 0U) {
        size_t dec_len = 0;
        void *dec = tinfl_decompress_mem_to_heap(
            payload, (size_t)hdr.comp_len, &dec_len, TINFL_FLAG_PARSE_ZLIB_HEADER);
        free(payload);
        if (!dec || dec_len != (size_t)hdr.raw_len) {
            free(dec);
            return -1;
        }
        json_buf = (char *)malloc(dec_len + 1U);
        if (!json_buf) {
            free(dec);
            return -1;
        }
        memcpy(json_buf, dec, dec_len);
        json_buf[dec_len] = '\0';
        free(dec);
        json_len = dec_len;
    } else {
        if (hdr.comp_len != hdr.raw_len) {
            free(payload);
            return -1;
        }
        payload[hdr.comp_len] = '\0';
        json_buf = (char *)payload;
        json_len = (size_t)hdr.raw_len;
    }

    yyjson_doc *doc = yyjson_read(json_buf, json_len, 0);
    if (!doc) {
        free(json_buf);
        return -1;
    }

    yyjson_val *root = yyjson_doc_get_root(doc);
    yyjson_val *pillars = root ? yyjson_obj_get(root, "pillars") : NULL;
    yyjson_val *ops = root ? yyjson_obj_get(root, "ops") : NULL;
    yyjson_val *mcp_ctrl = root ? yyjson_obj_get(root, "mcp_control_tools") : NULL;
    yyjson_val *mcp_pil = root ? yyjson_obj_get(root, "mcp_pillar_tools") : NULL;

    if (!root || !yyjson_is_obj(root) ||
        !pillars || !yyjson_is_arr(pillars) ||
        !ops || !yyjson_is_arr(ops) ||
        !mcp_ctrl || !yyjson_is_arr(mcp_ctrl) ||
        !mcp_pil || !yyjson_is_arr(mcp_pil)) {
        yyjson_doc_free(doc);
        free(json_buf);
        return -1;
    }

    out->header = hdr;
    out->json_buf = json_buf;
    out->json_len = json_len;
    out->doc = doc;
    out->root = root;
    out->pillars = pillars;
    out->ops = ops;
    out->mcp_control = mcp_ctrl;
    out->mcp_pillars = mcp_pil;

    yyjson_val *v_cli = yyjson_obj_get(root, "cli_version");
    yyjson_val *v_mems = yyjson_obj_get(root, "mems_version");
    yyjson_val *v_jl = yyjson_obj_get(root, "julia_version");
    yyjson_val *v_mcp = yyjson_obj_get(root, "mcp_protocol_version");
    yyjson_val *v_res = yyjson_obj_get(root, "mcp_resources");
    yyjson_val *v_skill = yyjson_obj_get(root, "skill_bundle");
    yyjson_val *v_inst = yyjson_obj_get(root, "mcp_instructions");

    out->cli_version = (v_cli && yyjson_is_str(v_cli)) ? yyjson_get_str(v_cli) : FRDC_CLI_VERSION;
    out->mems_version = (v_mems && yyjson_is_str(v_mems)) ? yyjson_get_str(v_mems) : FRDC_MEMS_VERSION;
    out->julia_version = (v_jl && yyjson_is_str(v_jl)) ? yyjson_get_str(v_jl) : FRDC_JULIA_VERSION;
    out->mcp_protocol_version =
        (v_mcp && yyjson_is_str(v_mcp)) ? yyjson_get_str(v_mcp) : "2024-11-05";
    out->mcp_resources = (v_res && yyjson_is_arr(v_res)) ? v_res : NULL;
    out->skill_bundle = (v_skill && yyjson_is_obj(v_skill)) ? v_skill : NULL;
    out->mcp_instructions = (v_inst && yyjson_is_str(v_inst)) ? yyjson_get_str(v_inst) : NULL;

    return 0;
}

/* -------------------------------------------------------------------------
 * Pillar masks, ops filters, and flag classifiers
 * ------------------------------------------------------------------------- */

const char *frdc_domain_pillar_name(size_t idx) {
    if (idx >= FRDC_DOMAIN_PILLAR_COUNT) return NULL;
    return FRDC_DOMAIN_PILLARS[idx];
}

uint16_t frdc_pillar_bit(const char *name) {
    if (!name) return 0U;
    for (size_t i = 0; i < FRDC_DOMAIN_PILLAR_COUNT; i++) {
        if (strcmp(name, FRDC_DOMAIN_PILLARS[i]) == 0) {
            return (uint16_t)(1U << i);
        }
    }
    if (strcmp(name, "control") == 0) {
        return FRDC_PILLAR_CONTROL;
    }
    return 0U;
}

static void str_trim_lower(const char *src, char *dst, size_t cap) {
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
    for (size_t i = 0; i < len; i++) {
        dst[i] = (char)tolower((unsigned char)src[i]);
    }
    dst[len] = '\0';
}

int frdc_parse_pillar_mask(
    const char *raw,
    uint16_t *mask_out,
    char *err_buf,
    size_t err_cap)
{
    if (!mask_out) return -1;
    if (err_buf && err_cap > 0) err_buf[0] = '\0';

    char trimmed[512];
    str_trim_lower(raw ? raw : "", trimmed, sizeof(trimmed));
    if (trimmed[0] == '\0') {
        if (err_buf && err_cap > 0) {
            snprintf(err_buf, err_cap, "Pillar selector cannot be empty.");
        }
        return -1;
    }
    if (strcmp(trimmed, "all") == 0) {
        *mask_out = FRDC_PILLAR_ALL_MASK;
        return 0;
    }

    uint16_t mask = FRDC_PILLAR_CONTROL;
    const char *cur = trimmed;
    for (;;) {
        const char *comma = strchr(cur, ',');
        size_t part_len = comma ? (size_t)(comma - cur) : strlen(cur);

        char part_raw[64];
        if (part_len >= sizeof(part_raw)) part_len = sizeof(part_raw) - 1;
        memcpy(part_raw, cur, part_len);
        part_raw[part_len] = '\0';

        char tok[64];
        str_trim_lower(part_raw, tok, sizeof(tok));
        if (tok[0] == '\0') {
            if (err_buf && err_cap > 0) {
                snprintf(err_buf, err_cap, "Empty pillar token in '%s'.", raw ? raw : "");
            }
            return -1;
        }
        if (strcmp(tok, "all") == 0) {
            mask |= FRDC_PILLAR_ALL_MASK;
        } else {
            uint16_t bit = frdc_pillar_bit(tok);
            if (bit == 0U) {
                if (err_buf && err_cap > 0) {
                    snprintf(err_buf, err_cap, "Unknown pillar '%s'.", tok);
                }
                return -1;
            }
            mask |= bit;
        }

        if (!comma) break;
        cur = comma + 1;
    }

    *mask_out = mask;
    return 0;
}

int frdc_ops_filter_matches(const char *op_id, const char *ops_filter) {
    if (!ops_filter || ops_filter[0] == '\0') return 1;
    if (!op_id) return 0;

    int has_any_pattern = 0;
    const char *cur = ops_filter;
    for (;;) {
        const char *comma = strchr(cur, ',');
        size_t plen = comma ? (size_t)(comma - cur) : strlen(cur);

        while (plen > 0 && (*cur == ' ' || *cur == '\t')) {
            cur++;
            plen--;
        }
        while (plen > 0 && (cur[plen - 1] == ' ' || cur[plen - 1] == '\t')) {
            plen--;
        }

        if (plen > 0) {
            has_any_pattern = 1;
            if (cur[plen - 1] == '*') {
                size_t pfx_len = plen - 1;
                if (strncmp(op_id, cur, pfx_len) == 0) return 1;
            } else {
                size_t oid_len = strlen(op_id);
                if (oid_len == plen && memcmp(op_id, cur, plen) == 0) return 1;
                if (oid_len > plen && memcmp(op_id, cur, plen) == 0 && op_id[plen] == '.') {
                    return 1;
                }
            }
        }

        if (!comma) break;
        cur = comma + 1;
    }

    return has_any_pattern ? 0 : 1;
}

int frdc_is_negative_number(const char *tok) {
    if (!tok || tok[0] != '-' || tok[1] == '\0') return 0;
    unsigned char c2 = (unsigned char)tok[1];
    if (!(isdigit(c2) || (c2 == '.' && tok[2] != '\0' && isdigit((unsigned char)tok[2])))) {
        return 0;
    }
    char *endp = NULL;
    errno = 0;
    (void)strtod(tok, &endp);
    return (endp != NULL && *endp == '\0');
}

int frdc_is_short_flag(const char *tok) {
    if (!tok) return 0;
    if (tok[0] != '-' || tok[1] == '\0' || tok[1] == '-') return 0;
    return !frdc_is_negative_number(tok);
}

/* -------------------------------------------------------------------------
 * Progressive 3-depth schema & unified SQLite+FTS5 C ABI search (#421)
 * ------------------------------------------------------------------------- */

static int file_exists(const char *path);

static int resolve_search_db_path(char *out, size_t cap) {
    if (!out || cap < 16U) return -1;
    out[0] = '\0';

    const char *env_db = getenv("FRDC_SEARCH_DB");
    if (env_db && env_db[0] != '\0') {
        if (!file_exists(env_db)) return -1;
        int n = snprintf(out, cap, "%s", env_db);
        return (n > 0 && (size_t)n < cap) ? 0 : -1;
    }

    char exe_dir[FRDC_PATH_MAX];
    exe_dir[0] = '\0';
    if (frdc_get_exe_dir(exe_dir, sizeof(exe_dir)) != 0) return -1;

#ifdef _WIN32
    int n = snprintf(out, cap, "%s\\..\\share\\frdc\\frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
    n = snprintf(out, cap, "%s\\share\\frdc\\frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
#else
    int n = snprintf(out, cap, "%s/../share/frdc/frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
    n = snprintf(out, cap, "%s/share/frdc/frdc_search.sqlite", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
#endif
    return -1;
}

static yyjson_val *op_get_params_arr(yyjson_val *op_obj) {
    yyjson_val *p = yyjson_obj_get(op_obj, "params");
    if (p && yyjson_is_arr(p)) return p;
    p = yyjson_obj_get(op_obj, "cli_flags");
    if (p && yyjson_is_arr(p)) return p;
    return NULL;
}

static yyjson_mut_val *schema_search_ops_sqlite(
    yyjson_mut_doc *doc,
    uint16_t mask,
    const char *query,
    int limit,
    int include_okf,
    char *err_code,
    size_t err_code_cap,
    char *err_msg,
    size_t err_msg_cap,
    char *err_hint,
    size_t err_hint_cap)
{
    char db_path[FRDC_PATH_MAX];
    if (resolve_search_db_path(db_path, sizeof(db_path)) != 0) {
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "env/search-db-missing");
        if (err_msg && err_msg_cap) {
            snprintf(err_msg, err_msg_cap,
                     "Could not locate SQLite search catalog 'frdc_search.sqlite'.");
        }
        if (err_hint && err_hint_cap) {
            snprintf(err_hint, err_hint_cap,
                     "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB to a valid catalog path.");
        }
        return NULL;
    }

    char *out_json = NULL;
    size_t out_len = 0U;
    int rc = frdc_search_query_json(
        db_path, query ? query : "", (uint32_t)mask, limit, include_okf ? 1 : 0, &out_json, &out_len);
    if (rc != FRDC_SEARCH_OK || !out_json) {
        frdc_search_free(out_json);
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "env/search-engine-error");
        if (err_msg && err_msg_cap) {
            snprintf(err_msg, err_msg_cap,
                     "frdc_search_query_json failed with C ABI status %d.", rc);
        }
        if (err_hint && err_hint_cap) {
            snprintf(err_hint, err_hint_cap,
                     "Verify frdc_search.sqlite exists and matches the current schema version.");
        }
        return NULL;
    }

    yyjson_doc *parsed = yyjson_read(out_json, out_len, 0);
    frdc_search_free(out_json);
    if (!parsed) {
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "env/search-engine-error");
        if (err_msg && err_msg_cap) {
            snprintf(err_msg, err_msg_cap, "Failed to parse JSON returned by search engine.");
        }
        return NULL;
    }
    yyjson_val *root = yyjson_doc_get_root(parsed);
    yyjson_mut_val *copy = root ? yyjson_val_mut_copy(doc, root) : NULL;
    yyjson_doc_free(parsed);
    if (!copy) {
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "internal/unexpected");
        if (err_msg && err_msg_cap) snprintf(err_msg, err_msg_cap, "Out of memory copying search JSON.");
        return NULL;
    }
    return copy;
}

static yyjson_mut_val *schema_read_concept_sqlite(
    yyjson_mut_doc *doc,
    uint16_t mask,
    const char *concept_id,
    char *err_code,
    size_t err_code_cap,
    char *err_msg,
    size_t err_msg_cap,
    char *err_hint,
    size_t err_hint_cap)
{
    char db_path[FRDC_PATH_MAX];
    if (resolve_search_db_path(db_path, sizeof(db_path)) != 0) {
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "env/search-db-missing");
        if (err_msg && err_msg_cap) {
            snprintf(err_msg, err_msg_cap,
                     "Could not locate SQLite search catalog 'frdc_search.sqlite'.");
        }
        if (err_hint && err_hint_cap) {
            snprintf(err_hint, err_hint_cap,
                     "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB to a valid catalog path.");
        }
        return NULL;
    }

    char *out_json = NULL;
    size_t out_len = 0U;
    int rc = frdc_search_read_concept_json(
        db_path, concept_id ? concept_id : "", (uint32_t)mask, &out_json, &out_len);
    if (rc != FRDC_SEARCH_OK || !out_json) {
        frdc_search_free(out_json);
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "env/search-engine-error");
        if (err_msg && err_msg_cap) {
            snprintf(err_msg, err_msg_cap,
                     "frdc_search_read_concept_json failed with C ABI status %d.", rc);
        }
        return NULL;
    }

    yyjson_doc *parsed = yyjson_read(out_json, out_len, 0);
    frdc_search_free(out_json);
    if (!parsed) {
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "env/search-engine-error");
        if (err_msg && err_msg_cap) {
            snprintf(err_msg, err_msg_cap, "Failed to parse JSON returned by concept lookup.");
        }
        return NULL;
    }
    yyjson_val *root = yyjson_doc_get_root(parsed);
    yyjson_val *vfound = root ? yyjson_obj_get(root, "found") : NULL;
    if (!vfound || !yyjson_is_bool(vfound) || !yyjson_get_bool(vfound)) {
        yyjson_doc_free(parsed);
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "data/not-found");
        if (err_msg && err_msg_cap) {
            snprintf(err_msg, err_msg_cap, "Unknown concept '%s'.", concept_id ? concept_id : "");
        }
        if (err_hint && err_hint_cap) {
            snprintf(err_hint, err_hint_cap,
                     "Run 'frdc schema --search <query> --okf' to discover valid concept IDs.");
        }
        return NULL;
    }
    yyjson_mut_val *copy = yyjson_val_mut_copy(doc, root);
    yyjson_doc_free(parsed);
    if (!copy) {
        if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "internal/unexpected");
        if (err_msg && err_msg_cap) snprintf(err_msg, err_msg_cap, "Out of memory copying concept JSON.");
        return NULL;
    }
    yyjson_mut_obj_add_str(doc, copy, "depth", "concept");
    return copy;
}

static yyjson_val *pack_find_op(const frdc_pack_t *pack, const char *op_id) {
    if (!pack || !pack->ops || !op_id) return NULL;
    size_t idx = 0, max = 0;
    yyjson_val *op_obj = NULL;
    yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
        yyjson_val *v_id = yyjson_obj_get(op_obj, "id");
        if (v_id && yyjson_is_str(v_id) && strcmp(yyjson_get_str(v_id), op_id) == 0) {
            return op_obj;
        }
    }
    return NULL;
}

static void normalize_op_query(const char *raw, char *out, size_t cap) {
    if (!raw || cap == 0) {
        if (cap > 0) out[0] = '\0';
        return;
    }
    while (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') raw++;
    size_t w = 0;
    int in_ws = 0;
    while (*raw != '\0' && w + 1 < cap) {
        if (*raw == ' ' || *raw == '\t' || *raw == '\r' || *raw == '\n') {
            in_ws = 1;
        } else {
            if (in_ws && w > 0 && w + 1 < cap) {
                out[w++] = '.';
            }
            in_ws = 0;
            if (w + 1 < cap) out[w++] = *raw;
        }
        raw++;
    }
    out[w] = '\0';
}

static int has_nonempty_trimmed(const char *s) {
    if (!s) return 0;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    return s[0] != '\0';
}

static yyjson_mut_val *build_schema_json_ex(
    yyjson_mut_doc *doc,
    const frdc_pack_t *pack,
    uint16_t mask,
    const char *pillar,
    const char *op,
    const char *search,
    int limit,
    int include_okf,
    const char *concept,
    char *err_code,
    size_t err_code_cap,
    char *err_msg,
    size_t err_msg_cap,
    char *err_hint,
    size_t err_hint_cap)
{
    if (!doc) return NULL;

    /* 0. Concept lookup mode (built-in catalog concepts or optional Tier-3 OKF card) */
    if (concept) {
        const char *cs = concept;
        while (*cs == ' ' || *cs == '\t' || *cs == '\r' || *cs == '\n') cs++;
        if (cs[0] != '\0') {
            return schema_read_concept_sqlite(
                doc, mask, cs,
                err_code, err_code_cap,
                err_msg, err_msg_cap,
                err_hint, err_hint_cap);
        }
    }

    /* 1. Search mode (unified SQLite+FTS5 C ABI) */
    if (search) {
        char stmp[512];
        str_trim_lower(search, stmp, sizeof(stmp));
        if (stmp[0] != '\0') {
            return schema_search_ops_sqlite(
                doc, mask, search, limit, include_okf,
                err_code, err_code_cap,
                err_msg, err_msg_cap,
                err_hint, err_hint_cap);
        }
    }

    if (!pack) return NULL;

    /* 2. Depth 2: single operation Draft 2020-12 JSON Schema */
    if (op) {
        char norm_id[256];
        normalize_op_query(op, norm_id, sizeof(norm_id));
        if (norm_id[0] != '\0') {
            yyjson_val *spec = pack_find_op(pack, norm_id);
            if (!spec) {
                if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "usage/unknown-op");
                if (err_msg && err_msg_cap) snprintf(err_msg, err_msg_cap, "Unknown operation '%s'.", op);
                if (err_hint && err_hint_cap) {
                    snprintf(err_hint, err_hint_cap,
                             "Run 'frdc schema' to inspect enabled pillars and operations.");
                }
                return NULL;
            }
            yyjson_val *v_bit = yyjson_obj_get(spec, "bit");
            uint16_t bit = (v_bit && yyjson_is_int(v_bit)) ? (uint16_t)yyjson_get_uint(v_bit) : 0U;
            yyjson_val *v_pil = yyjson_obj_get(spec, "pillar");
            const char *pstr = (v_pil && yyjson_is_str(v_pil)) ? yyjson_get_str(v_pil) : "";
            if ((bit & mask) == 0U) {
                if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "usage/pillar-denied");
                if (err_msg && err_msg_cap) {
                    snprintf(err_msg, err_msg_cap,
                             "Operation '%s' belongs to disabled pillar '%s'.", norm_id, pstr);
                }
                if (err_hint && err_hint_cap) {
                    snprintf(err_hint, err_hint_cap,
                             "Enable pillar '%s' when starting the session (e.g. 'frdc serve --pillars all' or include '%s').",
                             pstr, pstr);
                }
                return NULL;
            }

            yyjson_mut_val *res = yyjson_mut_obj(doc);
            yyjson_mut_obj_add_int(doc, res, "depth", 2);
            yyjson_mut_obj_add_str(doc, res, "op", yyjson_get_str(yyjson_obj_get(spec, "id")));
            yyjson_val *v_path = yyjson_obj_get(spec, "path");
            if (v_path) yyjson_mut_obj_add_val(doc, res, "path", yyjson_val_mut_copy(doc, v_path));
            yyjson_mut_obj_add_str(doc, res, "pillar", pstr);
            yyjson_val *v_sum = yyjson_obj_get(spec, "summary");
            yyjson_mut_obj_add_str(doc, res, "summary", v_sum ? yyjson_get_str(v_sum) : "");
            yyjson_val *v_tags = yyjson_obj_get(spec, "tags");
            if (v_tags) yyjson_mut_obj_add_val(doc, res, "tags", yyjson_val_mut_copy(doc, v_tags));

            yyjson_val *v_ah = yyjson_obj_get(spec, "accepts_handle");
            yyjson_val *v_ph = yyjson_obj_get(spec, "produces_handle");
            yyjson_val *v_sp = yyjson_obj_get(spec, "supports_plot");
            yyjson_val *v_uf = yyjson_obj_get(spec, "upstream_fn");

            yyjson_mut_obj_add_bool(doc, res, "accepts_handle", v_ah && yyjson_get_bool(v_ah));
            yyjson_mut_obj_add_bool(doc, res, "produces_handle", v_ph && yyjson_get_bool(v_ph));
            yyjson_mut_obj_add_bool(doc, res, "supports_plot", v_sp && yyjson_get_bool(v_sp));
            if (v_uf && yyjson_is_str(v_uf)) {
                yyjson_mut_obj_add_str(doc, res, "upstream_fn", yyjson_get_str(v_uf));
            } else {
                yyjson_mut_obj_add_null(doc, res, "upstream_fn");
            }

            yyjson_val *v_params = op_get_params_arr(spec);
            if (v_params) {
                yyjson_mut_obj_add_val(doc, res, "cli_flags", yyjson_val_mut_copy(doc, v_params));
            } else {
                yyjson_mut_obj_add_val(doc, res, "cli_flags", yyjson_mut_arr(doc));
            }

            yyjson_val *v_schema = yyjson_obj_get(spec, "schema");
            if (v_schema) {
                yyjson_mut_obj_add_val(doc, res, "json_schema", yyjson_val_mut_copy(doc, v_schema));
            } else {
                yyjson_mut_obj_add_val(doc, res, "json_schema", yyjson_mut_obj(doc));
            }
            return res;
        }
    }

    /* 3. Depth 1: operations within one pillar */
    if (pillar) {
        char p_low[64];
        str_trim_lower(pillar, p_low, sizeof(p_low));
        if (p_low[0] != '\0') {
            uint16_t pbit = frdc_pillar_bit(p_low);
            if (pbit == 0U) {
                if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "usage/invalid-pillar");
                if (err_msg && err_msg_cap) snprintf(err_msg, err_msg_cap, "Unknown pillar '%s'.", pillar);
                if (err_hint && err_hint_cap) {
                    snprintf(err_hint, err_hint_cap,
                             "Valid pillars: core, math, data, timeseries, multivariate, regression, "
                             "teststat, structural, io, reporting, plotting, control.");
                }
                return NULL;
            }
            if ((pbit & mask) == 0U) {
                if (err_code && err_code_cap) snprintf(err_code, err_code_cap, "usage/pillar-denied");
                if (err_msg && err_msg_cap) {
                    snprintf(err_msg, err_msg_cap,
                             "Pillar '%s' is disabled in the active pillar mask.", p_low);
                }
                if (err_hint && err_hint_cap) {
                    snprintf(err_hint, err_hint_cap,
                             "Pillar '%s' is excluded by the active session pillar mask; restart with 'frdc serve --pillars all' (or include '%s'). 'frdc schema --pillars' only narrows the active mask.",
                             p_low, p_low);
                }
                return NULL;
            }

            yyjson_mut_val *ops_arr = yyjson_mut_arr(doc);
            size_t count = 0;
            size_t idx = 0, max = 0;
            yyjson_val *s = NULL;
            yyjson_arr_foreach(pack->ops, idx, max, s) {
                yyjson_val *v_bit = yyjson_obj_get(s, "bit");
                if (!v_bit || !yyjson_is_int(v_bit)) continue;
                if ((uint16_t)yyjson_get_uint(v_bit) != pbit) continue;

                yyjson_mut_val *entry = yyjson_mut_obj(doc);
                yyjson_val *v_id = yyjson_obj_get(s, "id");
                yyjson_val *v_path = yyjson_obj_get(s, "path");
                yyjson_val *v_sum = yyjson_obj_get(s, "summary");
                yyjson_val *v_tags = yyjson_obj_get(s, "tags");
                yyjson_val *v_ah = yyjson_obj_get(s, "accepts_handle");
                yyjson_val *v_ph = yyjson_obj_get(s, "produces_handle");
                yyjson_val *v_sp = yyjson_obj_get(s, "supports_plot");

                yyjson_mut_obj_add_str(doc, entry, "op", v_id ? yyjson_get_str(v_id) : "");
                if (v_path) yyjson_mut_obj_add_val(doc, entry, "path", yyjson_val_mut_copy(doc, v_path));
                yyjson_mut_obj_add_str(doc, entry, "summary", v_sum ? yyjson_get_str(v_sum) : "");
                if (v_tags) yyjson_mut_obj_add_val(doc, entry, "tags", yyjson_val_mut_copy(doc, v_tags));
                yyjson_mut_obj_add_bool(doc, entry, "accepts_handle", v_ah && yyjson_get_bool(v_ah));
                yyjson_mut_obj_add_bool(doc, entry, "produces_handle", v_ph && yyjson_get_bool(v_ph));
                yyjson_mut_obj_add_bool(doc, entry, "supports_plot", v_sp && yyjson_get_bool(v_sp));
                yyjson_mut_arr_append(ops_arr, entry);
                count++;
            }

            yyjson_mut_val *res = yyjson_mut_obj(doc);
            yyjson_mut_obj_add_int(doc, res, "depth", 1);
            yyjson_mut_obj_add_strcpy(doc, res, "pillar", p_low);
            yyjson_mut_obj_add_uint(doc, res, "count", (uint64_t)count);
            yyjson_mut_obj_add_val(doc, res, "operations", ops_arr);
            return res;
        }
    }

    /* 4. Depth 0: enabled pillars and operation counts */
    uint32_t counts[12];
    memset(counts, 0, sizeof(counts));
    uint32_t total_visible = 0;

    size_t idx = 0, max = 0;
    yyjson_val *s = NULL;
    yyjson_arr_foreach(pack->ops, idx, max, s) {
        yyjson_val *v_bit = yyjson_obj_get(s, "bit");
        if (!v_bit || !yyjson_is_int(v_bit)) continue;
        uint16_t bit = (uint16_t)yyjson_get_uint(v_bit);
        if ((bit & mask) == 0U) continue;
        total_visible++;
        for (size_t b = 0; b < 12U; b++) {
            if (bit == (uint16_t)(1U << b)) {
                counts[b]++;
                break;
            }
        }
    }

    yyjson_mut_val *p_rows = yyjson_mut_arr(doc);
    for (size_t i = 0; i < FRDC_DOMAIN_PILLAR_COUNT; i++) {
        uint16_t bit = (uint16_t)(1U << i);
        if ((mask & bit) == 0U) continue;
        yyjson_mut_val *row = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, row, "pillar", FRDC_DOMAIN_PILLARS[i]);
        yyjson_mut_obj_add_uint(doc, row, "count", counts[i]);
        yyjson_mut_arr_append(p_rows, row);
    }
    if ((mask & FRDC_PILLAR_CONTROL) != 0U && counts[11] > 0U) {
        yyjson_mut_val *row = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, row, "pillar", "control");
        yyjson_mut_obj_add_uint(doc, row, "count", counts[11]);
        yyjson_mut_arr_append(p_rows, row);
    }

    yyjson_mut_val *hints = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, hints, "inspect_pillar", "frdc schema --pillar <pillar>");
    yyjson_mut_obj_add_str(doc, hints, "inspect_op", "frdc schema --op <op_id>");
    yyjson_mut_obj_add_str(doc, hints, "search", "frdc schema --search <query>");

    yyjson_mut_val *res = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_int(doc, res, "depth", 0);
    yyjson_mut_obj_add_str(doc, res, "cli_version", pack->cli_version);
    yyjson_mut_obj_add_uint(doc, res, "total_ops", total_visible);
    yyjson_mut_obj_add_val(doc, res, "pillars", p_rows);
    yyjson_mut_obj_add_val(doc, res, "next_hints", hints);
    return res;
}

yyjson_mut_val *frdc_build_schema_json(
    yyjson_mut_doc *doc,
    const frdc_pack_t *pack,
    uint16_t mask,
    const char *pillar,
    const char *op,
    const char *search,
    int limit,
    char *err_code,
    size_t err_code_cap,
    char *err_msg,
    size_t err_msg_cap,
    char *err_hint,
    size_t err_hint_cap)
{
    return build_schema_json_ex(
        doc, pack, mask, pillar, op, search, limit, 0, NULL,
        err_code, err_code_cap, err_msg, err_msg_cap, err_hint, err_hint_cap);
}

/* -------------------------------------------------------------------------
 * Envelope v2 builders for --version, --help, and errors
 * ------------------------------------------------------------------------- */

static yyjson_mut_val *build_envelope_meta(
    yyjson_mut_doc *doc,
    const frdc_pack_t *pack,
    double elapsed_ms)
{
    const char *cli_v = (pack && pack->cli_version) ? pack->cli_version : FRDC_CLI_VERSION;
    const char *mems_v = (pack && pack->mems_version) ? pack->mems_version : FRDC_MEMS_VERSION;
    const char *jl_v = (pack && pack->julia_version) ? pack->julia_version : FRDC_JULIA_VERSION;
    if (elapsed_ms < 0.0) elapsed_ms = 0.0;

    yyjson_mut_val *meta = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, meta, "cli_version", cli_v);
    yyjson_mut_obj_add_str(doc, meta, "detail", "full");
    yyjson_mut_obj_add_real(doc, meta, "elapsed_ms", frdc_round4(elapsed_ms));
    yyjson_mut_obj_add_str(doc, meta, "julia_version", jl_v);
    yyjson_mut_obj_add_str(doc, meta, "mems_version", mems_v);
    yyjson_mut_obj_add_str(doc, meta, "request_id", "fastpath");
    yyjson_mut_obj_add_int(doc, meta, "seed", 42);
    yyjson_mut_obj_add_str(doc, meta, "table_layout", "columnar");
    yyjson_mut_obj_add_str(doc, meta, "wire_precision", "exact");
    return meta;
}

static void write_mut_doc_stdout(yyjson_mut_doc *doc) {
    size_t out_len = 0;
    char *s = yyjson_mut_write(doc, 0, &out_len);
    if (s) {
        (void)fwrite(s, 1, out_len, stdout);
        (void)fputc('\n', stdout);
        (void)fflush(stdout);
        free(s);
    }
}

static const char *resolve_default_schema_ref(
    const char *explicit_ref,
    const char *op,
    yyjson_val *suggested_patch_arr,
    char *buf,
    size_t cap)
{
    if (explicit_ref && explicit_ref[0] != '\0') return explicit_ref;
    if (op && op[0] != '\0') {
        snprintf(buf, cap, "frdc://schema/%s", op);
        return buf;
    }
    if (suggested_patch_arr && yyjson_is_arr(suggested_patch_arr)) {
        size_t idx = 0U, max = 0U;
        yyjson_val *item = NULL;
        yyjson_arr_foreach(suggested_patch_arr, idx, max, item) {
            if (!item || !yyjson_is_obj(item)) continue;
            yyjson_val *vop = yyjson_obj_get(item, "op");
            yyjson_val *vpath = yyjson_obj_get(item, "path");
            yyjson_val *vval = yyjson_obj_get(item, "value");
            if (vop && yyjson_is_str(vop) && strcmp(yyjson_get_str(vop), "replace") == 0 &&
                vpath && yyjson_is_str(vpath) && strcmp(yyjson_get_str(vpath), "/op") == 0 &&
                vval && yyjson_is_str(vval) && yyjson_get_str(vval)[0] != '\0') {
                snprintf(buf, cap, "frdc://schema/%s", yyjson_get_str(vval));
                return buf;
            }
        }
    }
    return "frdc://docs/quickref";
}

void frdc_error_policy(
    const char *code,
    int *out_retryable,
    int *out_fixable_by_args)
{
    const char *c = (code && code[0] != '\0') ? code : "internal/unexpected";
    int retryable = 0;
    int fixable = 0;

    if (strncmp(c, "env/", 4U) == 0 &&
        strcmp(c, "env/unsupported-platform") != 0 &&
        strcmp(c, "env/missing-binary") != 0 &&
        strcmp(c, "env/permission-denied") != 0) {
        retryable = 1;
    }

    if (strncmp(c, "usage/", 6U) == 0 ||
        strncmp(c, "spec/", 5U) == 0 ||
        strncmp(c, "model/", 6U) == 0 ||
        (strncmp(c, "data/", 5U) == 0 &&
         strcmp(c, "data/corrupt-handle") != 0 &&
         strcmp(c, "data/integrity-failed") != 0 &&
         strcmp(c, "data/io-error") != 0) ||
        strcmp(c, "env/budget-exceeded") == 0 ||
        strcmp(c, "env/timeout") == 0) {
        fixable = 1;
    }

    if (out_retryable) *out_retryable = retryable;
    if (out_fixable_by_args) *out_fixable_by_args = fixable;
}

static void emit_error_envelope_with_patch(
    const frdc_pack_t *pack,
    const char *op,
    const char *code,
    int exit_code,
    int retryable,
    const char *message,
    const char *field,
    const char *expected,
    const char *got,
    const char *fix_hint,
    const char *schema_ref,
    yyjson_val *suggested_patch_arr,
    double elapsed_ms)
{
    (void)retryable;
    const char *eff_code = (code && code[0] != '\0') ? code : "internal/unexpected";
    int eff_retryable = 0;
    int eff_fixable = 0;
    frdc_error_policy(eff_code, &eff_retryable, &eff_fixable);

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "error");
    yyjson_mut_obj_add_str(doc, root, "op", op ? op : "");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));
    yyjson_mut_obj_add_val(doc, root, "tables", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));

    yyjson_mut_val *err = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, err, "code", eff_code);
    yyjson_mut_obj_add_int(doc, err, "exit_code", exit_code);
    yyjson_mut_obj_add_bool(doc, err, "retryable", eff_retryable != 0);
    yyjson_mut_obj_add_bool(doc, err, "fixable_by_args", eff_fixable != 0);
    yyjson_mut_obj_add_str(doc, err, "message", message ? message : "Error");
    if (field && field[0] != '\0') yyjson_mut_obj_add_str(doc, err, "field", field);
    if (expected && expected[0] != '\0') yyjson_mut_obj_add_str(doc, err, "expected", expected);
    if (got && got[0] != '\0') yyjson_mut_obj_add_str(doc, err, "got", got);
    if (fix_hint && fix_hint[0] != '\0') yyjson_mut_obj_add_str(doc, err, "fix_hint", fix_hint);
    if (suggested_patch_arr && yyjson_is_arr(suggested_patch_arr) &&
        yyjson_arr_size(suggested_patch_arr) > 0U) {
        yyjson_mut_val *pcopy = yyjson_val_mut_copy(doc, suggested_patch_arr);
        if (pcopy) yyjson_mut_obj_add_val(doc, err, "suggested_patch", pcopy);
    }
    char sref_buf[320];
    const char *eff_sref = resolve_default_schema_ref(
        schema_ref, op, suggested_patch_arr, sref_buf, sizeof(sref_buf));
    yyjson_mut_obj_add_strcpy(doc, err, "schema_ref", eff_sref);

    yyjson_mut_obj_add_val(doc, root, "error", err);
    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

static int emit_suggested_op_error(
    const frdc_pack_t *pack,
    const char *env_op,
    const char *err_code,
    const char *field,
    const char *attempted,
    uint16_t mask,
    const char *schema_ref,
    double t0)
{
    char db_path[FRDC_PATH_MAX];
    if (resolve_search_db_path(db_path, sizeof(db_path)) != 0) return 0;

    char *sjson = NULL;
    size_t slen = 0U;
    int rc = frdc_search_suggest_op_json(
        db_path, attempted ? attempted : "", (uint32_t)mask, &sjson, &slen);
    if (rc != FRDC_SEARCH_OK || !sjson) {
        frdc_search_free(sjson);
        return 0;
    }

    yyjson_doc *parsed = yyjson_read(sjson, slen, 0);
    frdc_search_free(sjson);
    if (!parsed) return 0;

    yyjson_val *root = yyjson_doc_get_root(parsed);
    yyjson_val *vhint = root ? yyjson_obj_get(root, "fix_hint") : NULL;
    yyjson_val *vpatch = root ? yyjson_obj_get(root, "suggested_patch") : NULL;
    const char *hint = (vhint && yyjson_is_str(vhint) && yyjson_get_str(vhint)[0] != '\0')
        ? yyjson_get_str(vhint)
        : "Run 'frdc schema' to inspect enabled pillars and operations.";
    int has_patch = (vpatch && yyjson_is_arr(vpatch) && yyjson_arr_size(vpatch) > 0U) ? 1 : 0;

    char msg[512];
    if (strcmp(err_code, "usage/unknown-command") == 0) {
        snprintf(msg, sizeof(msg), "Unknown command '%s'.", attempted ? attempted : "");
    } else {
        snprintf(msg, sizeof(msg), "Unknown operation '%s'.", attempted ? attempted : "");
    }

    emit_error_envelope_with_patch(
        pack, env_op, err_code, 2, 0, msg,
        field, NULL, attempted, hint, schema_ref,
        has_patch ? vpatch : NULL, frdc_monotonic_ms() - t0);
    yyjson_doc_free(parsed);
    return 1;
}

static void emit_error_envelope_ex(
    const frdc_pack_t *pack,
    const char *op,
    const char *code,
    int exit_code,
    int retryable,
    const char *message,
    const char *field,
    const char *expected,
    const char *got,
    const char *fix_hint,
    const char *schema_ref,
    const char *patch_op,
    const char *patch_path,
    int patch_has_bool_val,
    int patch_bool_val,
    double elapsed_ms)
{
    (void)retryable;
    const char *eff_code = (code && code[0] != '\0') ? code : "internal/unexpected";
    int eff_retryable = 0;
    int eff_fixable = 0;
    frdc_error_policy(eff_code, &eff_retryable, &eff_fixable);

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "error");
    yyjson_mut_obj_add_str(doc, root, "op", op ? op : "");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));
    yyjson_mut_obj_add_val(doc, root, "tables", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));

    yyjson_mut_val *err = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, err, "code", eff_code);
    yyjson_mut_obj_add_int(doc, err, "exit_code", exit_code);
    yyjson_mut_obj_add_bool(doc, err, "retryable", eff_retryable != 0);
    yyjson_mut_obj_add_bool(doc, err, "fixable_by_args", eff_fixable != 0);
    yyjson_mut_obj_add_str(doc, err, "message", message ? message : "Error");
    if (field && field[0] != '\0') yyjson_mut_obj_add_str(doc, err, "field", field);
    if (expected && expected[0] != '\0') yyjson_mut_obj_add_str(doc, err, "expected", expected);
    if (got && got[0] != '\0') yyjson_mut_obj_add_str(doc, err, "got", got);
    if (fix_hint && fix_hint[0] != '\0') yyjson_mut_obj_add_str(doc, err, "fix_hint", fix_hint);
    if (patch_op && patch_op[0] != '\0' && patch_path && patch_path[0] != '\0') {
        yyjson_mut_val *patches = yyjson_mut_arr(doc);
        yyjson_mut_val *po = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, po, "op", patch_op);
        yyjson_mut_obj_add_str(doc, po, "path", patch_path);
        if (patch_has_bool_val) {
            yyjson_mut_obj_add_bool(doc, po, "value", patch_bool_val != 0);
        }
        yyjson_mut_arr_append(patches, po);
        yyjson_mut_obj_add_val(doc, err, "suggested_patch", patches);
    }
    char sref_buf[320];
    const char *eff_sref = resolve_default_schema_ref(
        schema_ref, op, NULL, sref_buf, sizeof(sref_buf));
    yyjson_mut_obj_add_strcpy(doc, err, "schema_ref", eff_sref);

    yyjson_mut_obj_add_val(doc, root, "error", err);
    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

void frdc_emit_error_envelope(
    const frdc_pack_t *pack,
    const char *op,
    const char *code,
    int exit_code,
    int retryable,
    const char *message,
    const char *field,
    const char *expected,
    const char *got,
    const char *fix_hint,
    double elapsed_ms)
{
    emit_error_envelope_ex(
        pack, op, code, exit_code, retryable,
        message, field, expected, got, fix_hint,
        NULL, NULL, NULL, 0, 0, elapsed_ms);
}

static void emit_version_envelope(const frdc_pack_t *pack, int text_mode, double elapsed_ms) {
    const char *cli_v = (pack && pack->cli_version) ? pack->cli_version : FRDC_CLI_VERSION;
    const char *mems_v = (pack && pack->mems_version) ? pack->mems_version : FRDC_MEMS_VERSION;
    const char *jl_v = (pack && pack->julia_version) ? pack->julia_version : FRDC_JULIA_VERSION;

    if (text_mode) {
        printf("frdc %s (MacroEconometricModels %s, Julia %s)\n",
               cli_v, mems_v, jl_v);
        (void)fflush(stdout);
        return;
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "ok");
    yyjson_mut_obj_add_str(doc, root, "op", "version");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));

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
    yyjson_mut_obj_add_str(doc, c2, "type", "string");
    yyjson_mut_arr_append(schema, c2);
    yyjson_mut_obj_add_val(doc, tbl, "schema", schema);

    yyjson_mut_obj_add_int(doc, tbl, "nrows_total", 3);
    yyjson_mut_obj_add_int(doc, tbl, "nrows_returned", 3);
    yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

    yyjson_mut_val *cols = yyjson_mut_obj(doc);
    yyjson_mut_val *kcol = yyjson_mut_arr(doc);
    yyjson_mut_arr_add_str(doc, kcol, "cli_version");
    yyjson_mut_arr_add_str(doc, kcol, "julia_version");
    yyjson_mut_arr_add_str(doc, kcol, "mems_version");
    yyjson_mut_obj_add_val(doc, cols, "key", kcol);

    yyjson_mut_val *vcol = yyjson_mut_arr(doc);
    yyjson_mut_arr_add_str(doc, vcol, cli_v);
    yyjson_mut_arr_add_str(doc, vcol, jl_v);
    yyjson_mut_arr_add_str(doc, vcol, mems_v);
    yyjson_mut_obj_add_val(doc, cols, "value", vcol);

    yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
    yyjson_mut_arr_append(tables, tbl);

    yyjson_mut_obj_add_val(doc, root, "tables", tables);
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "error");

    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

static const char *const FRDC_CANONICAL_GLOBAL_FLAGS[] = {
    "--agent-id", "--async", "--async-fallback", "--budget-ram-mb",
    "--budget-wall-ms", "--caller-agent-id", "--detail", "--format",
    "--horizons", "--log-level", "--max-output-bytes", "--max-rows",
    "--no-daemon", "--out-format", "--params", "--plot-theme",
    "--precision", "--save", "--save-plot", "--seed",
    "--select", "--shocks", "--slice-horizons", "--slice-max-rows",
    "--slice-shocks", "--slice-vars", "--slice-view", "--table-layout",
    "--unsafe-allow-heavy", "--vars", "--view", "--wait-ms",
};

static int cmp_cstr_ptr(const void *a, const void *b) {
    const char *sa = *(const char *const *)a;
    const char *sb = *(const char *const *)b;
    return strcmp(sa ? sa : "", sb ? sb : "");
}

static size_t collect_top_command_roots(const frdc_pack_t *pack, const char ***out_arr) {
    *out_arr = NULL;
    if (!pack || !pack->ops) return 0U;
    size_t cap = 32U;
    size_t n = 0U;
    const char **roots = (const char **)malloc(cap * sizeof(const char *));
    if (!roots) return 0U;

    size_t idx = 0U, max = 0U;
    yyjson_val *op_obj = NULL;
    yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
        const char *root_tok = NULL;
        yyjson_val *vpath = yyjson_obj_get(op_obj, "path");
        if (vpath && yyjson_is_arr(vpath) && yyjson_arr_size(vpath) > 0U) {
            yyjson_val *p0 = yyjson_arr_get_first(vpath);
            if (p0 && yyjson_is_str(p0)) root_tok = yyjson_get_str(p0);
        }
        if (!root_tok || root_tok[0] == '\0') {
            yyjson_val *vid = yyjson_obj_get(op_obj, "id");
            if (!vid || !yyjson_is_str(vid)) continue;
            root_tok = yyjson_get_str(vid);
        }
        int seen = 0;
        for (size_t i = 0U; i < n; i++) {
            if (strcmp(roots[i], root_tok) == 0) {
                seen = 1;
                break;
            }
        }
        if (seen) continue;
        if (n >= cap) {
            size_t ncap = cap * 2U;
            const char **nr = (const char **)realloc(roots, ncap * sizeof(const char *));
            if (!nr) break;
            roots = nr;
            cap = ncap;
        }
        roots[n++] = root_tok;
    }
    if (n > 1U) qsort(roots, n, sizeof(const char *), cmp_cstr_ptr);
    *out_arr = roots;
    return n;
}

static int pack_has_prefix_ops(const frdc_pack_t *pack, const char *dot_prefix) {
    if (!pack || !pack->ops || !dot_prefix || dot_prefix[0] == '\0') return 0;
    size_t plen = strlen(dot_prefix);
    size_t idx = 0U, max = 0U;
    yyjson_val *op_obj = NULL;
    yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
        yyjson_val *vid = yyjson_obj_get(op_obj, "id");
        if (!vid || !yyjson_is_str(vid)) continue;
        const char *id = yyjson_get_str(vid);
        if (strncmp(id, dot_prefix, plen) == 0 && id[plen] == '.') return 1;
    }
    return 0;
}

static void emit_help_json(const frdc_pack_t *pack) {
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_int(doc, root, "depth", 0);
    yyjson_mut_obj_add_str(doc, root, "cli_version", pack->cli_version);
    yyjson_mut_obj_add_str(doc, root, "mems_version", pack->mems_version);
    yyjson_mut_obj_add_str(doc, root, "julia_version", pack->julia_version);
    yyjson_mut_obj_add_str(doc, root, "usage",
                           "frdc <command> [--<kebab-flag> <value> | --params '{...}']");
    yyjson_mut_obj_add_uint(doc, root, "total_ops", (uint64_t)yyjson_arr_size(pack->ops));

    yyjson_mut_val *cmds = yyjson_mut_arr(doc);
    const char **roots = NULL;
    size_t n_roots = collect_top_command_roots(pack, &roots);
    for (size_t i = 0U; i < n_roots; i++) {
        yyjson_mut_arr_add_str(doc, cmds, roots[i]);
    }
    free(roots);
    yyjson_mut_obj_add_val(doc, root, "commands", cmds);

    yyjson_mut_val *pils = yyjson_mut_arr(doc);
    size_t idx = 0U, max = 0U;
    yyjson_val *p = NULL;
    yyjson_arr_foreach(pack->pillars, idx, max, p) {
        yyjson_val *vn = yyjson_obj_get(p, "name");
        yyjson_val *vb = yyjson_obj_get(p, "bit");
        yyjson_val *vc = yyjson_obj_get(p, "count");
        yyjson_val *vs = yyjson_obj_get(p, "summary");
        if (!vn || !yyjson_is_str(vn)) continue;

        yyjson_mut_val *row = yyjson_mut_obj(doc);
        const char *name = yyjson_get_str(vn);
        uint16_t bit = (vb && yyjson_is_int(vb)) ? (uint16_t)yyjson_get_uint(vb) : frdc_pillar_bit(name);
        yyjson_mut_obj_add_str(doc, row, "pillar", name);
        yyjson_mut_obj_add_str(doc, row, "name", name);
        yyjson_mut_obj_add_uint(doc, row, "bit", (uint64_t)bit);
        yyjson_mut_obj_add_uint(doc, row, "count", (vc && yyjson_is_int(vc)) ? yyjson_get_uint(vc) : 0U);
        yyjson_mut_obj_add_str(doc, row, "summary", (vs && yyjson_is_str(vs)) ? yyjson_get_str(vs) : "");
        yyjson_mut_arr_append(pils, row);
    }
    yyjson_mut_obj_add_val(doc, root, "pillars", pils);

    yyjson_mut_val *gfs = yyjson_mut_arr(doc);
    for (size_t i = 0U; i < sizeof(FRDC_CANONICAL_GLOBAL_FLAGS) / sizeof(FRDC_CANONICAL_GLOBAL_FLAGS[0]); i++) {
        yyjson_mut_arr_add_str(doc, gfs, FRDC_CANONICAL_GLOBAL_FLAGS[i]);
    }
    yyjson_mut_obj_add_val(doc, root, "global_flags", gfs);

    yyjson_mut_val *hints = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, hints, "inspect_pillar", "frdc schema --pillar <pillar>");
    yyjson_mut_obj_add_str(doc, hints, "inspect_op", "frdc schema --op <op_id>");
    yyjson_mut_obj_add_str(doc, hints, "search", "frdc schema --search <query>");
    yyjson_mut_obj_add_val(doc, root, "next_hints", hints);

    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

static void emit_top_help_text(const frdc_pack_t *pack) {
    printf("frdc %s (MacroEconometricModels %s, Julia %s) — %zu operations\n",
           pack->cli_version, pack->mems_version, pack->julia_version,
           yyjson_arr_size(pack->ops));
    puts("Usage: frdc <command> [--<kebab-flag> <value> | --params '{...}']");

    const char **roots = NULL;
    size_t n_roots = collect_top_command_roots(pack, &roots);
    if (n_roots > 0U) {
        puts("\nCommands:");
        fputs("  ", stdout);
        for (size_t i = 0U; i < n_roots; i++) {
            printf("%s%s", i > 0U ? ", " : "", roots[i]);
        }
        putchar('\n');
    }
    free(roots);

    puts("\nPillars:");
    size_t idx = 0U, max = 0U;
    yyjson_val *p = NULL;
    yyjson_arr_foreach(pack->pillars, idx, max, p) {
        yyjson_val *vn = yyjson_obj_get(p, "name");
        yyjson_val *vc = yyjson_obj_get(p, "count");
        yyjson_val *vs = yyjson_obj_get(p, "summary");
        if (!vn || !yyjson_is_str(vn)) continue;
        printf("  %-14s %3llu  %s\n",
               yyjson_get_str(vn),
               (unsigned long long)((vc && yyjson_is_int(vc)) ? yyjson_get_uint(vc) : 0U),
               (vs && yyjson_is_str(vs)) ? yyjson_get_str(vs) : "");
    }

    puts("\nGlobal flags:");
    puts("  --out-format {json|ndjson|csv|text|latex|html} --detail {full|summary} --table-layout {columnar|rows}");
    puts("  --precision {exact|0..16} --plot-theme {default|dark}");
    fputs("  ", stdout);
    for (size_t i = 0U; i < sizeof(FRDC_CANONICAL_GLOBAL_FLAGS) / sizeof(FRDC_CANONICAL_GLOBAL_FLAGS[0]); i++) {
        printf("%s%s", i > 0U ? " " : "", FRDC_CANONICAL_GLOBAL_FLAGS[i]);
    }
    puts("\n\nDiscovery:\n  frdc schema --search <query> [--okf] | frdc schema --concept <id> | frdc schema --pillar <pillar> | frdc schema --op <op_id>");
    (void)fflush(stdout);
}

static void format_op_command(yyjson_val *op_obj, char *out, size_t cap) {
    out[0] = '\0';
    size_t w = (size_t)snprintf(out, cap, "frdc");
    yyjson_val *vpath = yyjson_obj_get(op_obj, "path");
    if (vpath && yyjson_is_arr(vpath) && yyjson_arr_size(vpath) > 0U) {
        size_t pi = 0U, pm = 0U;
        yyjson_val *tok = NULL;
        yyjson_arr_foreach(vpath, pi, pm, tok) {
            if (yyjson_is_str(tok) && w + 1U < cap) {
                w += (size_t)snprintf(out + w, cap - w, " %s", yyjson_get_str(tok));
            }
        }
        return;
    }
    yyjson_val *vid = yyjson_obj_get(op_obj, "id");
    if (vid && yyjson_is_str(vid) && w + 2U < cap) {
        out[w++] = ' ';
        const char *s = yyjson_get_str(vid);
        for (size_t i = 0U; s[i] != '\0' && w + 1U < cap; i++) {
            out[w++] = (s[i] == '.') ? ' ' : s[i];
        }
        out[w] = '\0';
    }
}

static void emit_prefix_help_json(const frdc_pack_t *pack, const char *dot_prefix) {
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    size_t plen = strlen(dot_prefix);
    yyjson_mut_val *ops_arr = yyjson_mut_arr(doc);
    uint64_t count = 0U;
    size_t idx = 0U, max = 0U;
    yyjson_val *op_obj = NULL;
    yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
        yyjson_val *vid = yyjson_obj_get(op_obj, "id");
        if (!vid || !yyjson_is_str(vid)) continue;
        const char *id = yyjson_get_str(vid);
        if (strncmp(id, dot_prefix, plen) != 0 || id[plen] != '.') continue;

        char cmd[320];
        format_op_command(op_obj, cmd, sizeof(cmd));
        yyjson_val *vpil = yyjson_obj_get(op_obj, "pillar");
        yyjson_val *vsum = yyjson_obj_get(op_obj, "summary");

        yyjson_mut_val *entry = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, entry, "op", id);
        yyjson_mut_obj_add_strcpy(doc, entry, "command", cmd);
        yyjson_mut_obj_add_str(doc, entry, "pillar", (vpil && yyjson_is_str(vpil)) ? yyjson_get_str(vpil) : "");
        yyjson_mut_obj_add_str(doc, entry, "summary", (vsum && yyjson_is_str(vsum)) ? yyjson_get_str(vsum) : "");
        yyjson_mut_arr_append(ops_arr, entry);
        count++;
    }

    yyjson_mut_obj_add_int(doc, root, "depth", 1);
    yyjson_mut_obj_add_strcpy(doc, root, "prefix", dot_prefix);
    yyjson_mut_obj_add_uint(doc, root, "count", count);
    yyjson_mut_obj_add_val(doc, root, "operations", ops_arr);

    yyjson_mut_val *hints = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, hints, "inspect_op", "frdc schema --op <op_id>");
    yyjson_mut_obj_add_str(doc, hints, "op_help", "frdc <command> --help");
    yyjson_mut_obj_add_val(doc, root, "next_hints", hints);

    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

static void emit_prefix_help_text(const frdc_pack_t *pack, const char *dot_prefix) {
    size_t plen = strlen(dot_prefix);
    uint64_t count = 0U;
    size_t idx = 0U, max = 0U;
    yyjson_val *op_obj = NULL;
    yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
        yyjson_val *vid = yyjson_obj_get(op_obj, "id");
        if (!vid || !yyjson_is_str(vid)) continue;
        const char *id = yyjson_get_str(vid);
        if (strncmp(id, dot_prefix, plen) == 0 && id[plen] == '.') count++;
    }

    char label[256];
    size_t w = 0U;
    for (size_t i = 0U; dot_prefix[i] != '\0' && w + 1U < sizeof(label); i++) {
        label[w++] = (dot_prefix[i] == '.') ? ' ' : dot_prefix[i];
    }
    label[w] = '\0';
    printf("%s (%llu operations):\n", label, (unsigned long long)count);

    yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
        yyjson_val *vid = yyjson_obj_get(op_obj, "id");
        if (!vid || !yyjson_is_str(vid)) continue;
        const char *id = yyjson_get_str(vid);
        if (strncmp(id, dot_prefix, plen) != 0 || id[plen] != '.') continue;
        char cmd[320];
        format_op_command(op_obj, cmd, sizeof(cmd));
        yyjson_val *vsum = yyjson_obj_get(op_obj, "summary");
        printf("  %-34s %s\n", cmd, (vsum && yyjson_is_str(vsum)) ? yyjson_get_str(vsum) : "");
    }
    puts("\nRun 'frdc <command> --help' or 'frdc schema --op <op_id>' for flags and JSON Schema.");
    (void)fflush(stdout);
}

static void emit_op_help_text(yyjson_val *spec) {
    yyjson_val *vid = yyjson_obj_get(spec, "id");
    yyjson_val *vpil = yyjson_obj_get(spec, "pillar");
    yyjson_val *vsum = yyjson_obj_get(spec, "summary");
    char cmd[320];
    format_op_command(spec, cmd, sizeof(cmd));
    printf("%s  [pillar: %s]\n",
           (vid && yyjson_is_str(vid)) ? yyjson_get_str(vid) : "",
           (vpil && yyjson_is_str(vpil)) ? yyjson_get_str(vpil) : "");
    if (vsum && yyjson_is_str(vsum)) puts(yyjson_get_str(vsum));
    printf("Usage: %s [--<flag> <value> | --params '{...}']\n", cmd);

    yyjson_val *params = op_get_params_arr(spec);
    if (params && yyjson_is_arr(params) && yyjson_arr_size(params) > 0U) {
        puts("\nFlags:");
        size_t pi = 0U, pm = 0U;
        yyjson_val *pr = NULL;
        yyjson_arr_foreach(params, pi, pm, pr) {
            yyjson_val *vf = yyjson_obj_get(pr, "flag");
            yyjson_val *vt = yyjson_obj_get(pr, "type");
            yyjson_val *vr = yyjson_obj_get(pr, "required");
            yyjson_val *vd = yyjson_obj_get(pr, "default");
            yyjson_val *vc = yyjson_obj_get(pr, "choices");
            yyjson_val *vdesc = yyjson_obj_get(pr, "description");
            printf("  %-24s%s%s",
                   (vf && yyjson_is_str(vf)) ? yyjson_get_str(vf) : "",
                   (vt && yyjson_is_str(vt)) ? yyjson_get_str(vt) : "string",
                   (vr && yyjson_get_bool(vr)) ? " [required]" : "");
            if (vc && yyjson_is_arr(vc) && yyjson_arr_size(vc) > 0U) {
                fputs(" {", stdout);
                size_t ci = 0U, cm = 0U;
                yyjson_val *cv = NULL;
                yyjson_arr_foreach(vc, ci, cm, cv) {
                    if (ci > 0U) putchar('|');
                    if (yyjson_is_str(cv)) fputs(yyjson_get_str(cv), stdout);
                }
                putchar('}');
            }
            if (vd && !yyjson_is_null(vd)) {
                char *ds = yyjson_val_write(vd, 0, NULL);
                if (ds) {
                    printf(" (default: %s)", ds);
                    free(ds);
                }
            }
            putchar('\n');
            if (vdesc && yyjson_is_str(vdesc) && yyjson_get_str(vdesc)[0] != '\0') {
                printf("      %s\n", yyjson_get_str(vdesc));
            }
        }
    }
    (void)fflush(stdout);
}

static void emit_schema_text_from_json(yyjson_val *res) {
    if (!res || !yyjson_is_obj(res)) return;
    yyjson_val *vd = yyjson_obj_get(res, "depth");
    if (vd && yyjson_is_str(vd)) {
        const char *ds = yyjson_get_str(vd);
        if (strcmp(ds, "search") == 0) {
            yyjson_val *vq = yyjson_obj_get(res, "query");
            yyjson_val *vms = yyjson_obj_get(res, "matches");
            size_t n = (vms && yyjson_is_arr(vms)) ? yyjson_arr_size(vms) : 0U;
            printf("Search results for '%s' (%zu match%s):\n",
                   (vq && yyjson_is_str(vq)) ? yyjson_get_str(vq) : "",
                   n, n == 1U ? "" : "es");
            if (vms && yyjson_is_arr(vms)) {
                size_t idx = 0U, max = 0U;
                yyjson_val *m = NULL;
                yyjson_arr_foreach(vms, idx, max, m) {
                    if (!m || !yyjson_is_obj(m)) continue;
                    yyjson_val *vop = yyjson_obj_get(m, "op");
                    yyjson_val *vpil = yyjson_obj_get(m, "pillar");
                    yyjson_val *vsc = yyjson_obj_get(m, "score");
                    yyjson_val *vsum = yyjson_obj_get(m, "summary");
                    double sc = (vsc && yyjson_is_num(vsc)) ? yyjson_get_num(vsc) : 0.0;
                    printf("  %-34s [%s] (%.2f)  %s\n",
                           (vop && yyjson_is_str(vop)) ? yyjson_get_str(vop) : "",
                           (vpil && yyjson_is_str(vpil)) ? yyjson_get_str(vpil) : "",
                           sc,
                           (vsum && yyjson_is_str(vsum)) ? yyjson_get_str(vsum) : "");
                }
            }
            yyjson_val *vokf = yyjson_obj_get(res, "okf_matches");
            if (vokf && yyjson_is_arr(vokf) && yyjson_arr_size(vokf) > 0U) {
                puts("\nOKF concept guides:");
                size_t idx = 0U, max = 0U;
                yyjson_val *om = NULL;
                yyjson_arr_foreach(vokf, idx, max, om) {
                    if (!om || !yyjson_is_obj(om)) continue;
                    yyjson_val *vid = yyjson_obj_get(om, "id");
                    yyjson_val *vt = yyjson_obj_get(om, "title");
                    yyjson_val *vs = yyjson_obj_get(om, "summary");
                    const char *id = (vid && yyjson_is_str(vid)) ? yyjson_get_str(vid) : "";
                    const char *title = (vt && yyjson_is_str(vt)) ? yyjson_get_str(vt) : "";
                    const char *summ = (vs && yyjson_is_str(vs)) ? yyjson_get_str(vs) : "";
                    char uri_buf[320];
                    snprintf(uri_buf, sizeof(uri_buf), "frdc://okf/%s", id);
                    printf("  %-40s %s\n", uri_buf, title[0] ? title : summ);
                    if (title[0] && summ[0]) printf("      %s\n", summ);
                }
            }
            (void)fflush(stdout);
            return;
        }
        if (strcmp(ds, "concept") == 0) {
            yyjson_val *vcid = yyjson_obj_get(res, "concept_id");
            yyjson_val *vt = yyjson_obj_get(res, "title");
            yyjson_val *vsrc = yyjson_obj_get(res, "source");
            yyjson_val *vs = yyjson_obj_get(res, "summary");
            yyjson_val *vu = yyjson_obj_get(res, "uri");
            const char *cid = (vcid && yyjson_is_str(vcid)) ? yyjson_get_str(vcid) : "";
            const char *title = (vt && yyjson_is_str(vt) && yyjson_get_str(vt)[0]) ? yyjson_get_str(vt) : cid;
            printf("%s  [concept: %s, source: %s]\n",
                   title, cid, (vsrc && yyjson_is_str(vsrc)) ? yyjson_get_str(vsrc) : "catalog");
            if (vs && yyjson_is_str(vs) && yyjson_get_str(vs)[0]) puts(yyjson_get_str(vs));
            if (vu && yyjson_is_str(vu) && yyjson_get_str(vu)[0]) printf("URI: %s\n", yyjson_get_str(vu));
            yyjson_val *vops = yyjson_obj_get(res, "ops");
            if (vops && yyjson_is_arr(vops) && yyjson_arr_size(vops) > 0U) {
                puts("\nOperations:");
                size_t idx = 0U, max = 0U;
                yyjson_val *o = NULL;
                yyjson_arr_foreach(vops, idx, max, o) {
                    if (!o || !yyjson_is_obj(o)) continue;
                    yyjson_val *vop = yyjson_obj_get(o, "op");
                    yyjson_val *vr = yyjson_obj_get(o, "role");
                    yyjson_val *vsum = yyjson_obj_get(o, "summary");
                    printf("  %-34s [%s]  %s\n",
                           (vop && yyjson_is_str(vop)) ? yyjson_get_str(vop) : "",
                           (vr && yyjson_is_str(vr)) ? yyjson_get_str(vr) : "",
                           (vsum && yyjson_is_str(vsum)) ? yyjson_get_str(vsum) : "");
                }
            }
            yyjson_val *vbody = yyjson_obj_get(res, "body_md");
            if (!vbody) {
                yyjson_val *vokf = yyjson_obj_get(res, "okf");
                if (vokf && yyjson_is_obj(vokf)) vbody = yyjson_obj_get(vokf, "body_md");
            }
            if (vbody && yyjson_is_str(vbody) && yyjson_get_str(vbody)[0]) {
                printf("\n%s\n", yyjson_get_str(vbody));
            }
            (void)fflush(stdout);
            return;
        }
    }
    if (vd && yyjson_is_int(vd)) {
        uint64_t depth = yyjson_get_uint(vd);
        if (depth == 2U) {
            yyjson_val *vop = yyjson_obj_get(res, "op");
            yyjson_val *vpil = yyjson_obj_get(res, "pillar");
            yyjson_val *vsum = yyjson_obj_get(res, "summary");
            char cmd[320];
            format_op_command(res, cmd, sizeof(cmd));
            printf("%s  [pillar: %s]\n",
                   (vop && yyjson_is_str(vop)) ? yyjson_get_str(vop) : "",
                   (vpil && yyjson_is_str(vpil)) ? yyjson_get_str(vpil) : "");
            if (vsum && yyjson_is_str(vsum)) puts(yyjson_get_str(vsum));
            printf("Usage: %s [--<flag> <value> | --params '{...}']\n", cmd);
            yyjson_val *params = yyjson_obj_get(res, "cli_flags");
            if (params && yyjson_is_arr(params) && yyjson_arr_size(params) > 0U) {
                puts("\nFlags:");
                size_t pi = 0U, pm = 0U;
                yyjson_val *pr = NULL;
                yyjson_arr_foreach(params, pi, pm, pr) {
                    yyjson_val *vf = yyjson_obj_get(pr, "flag");
                    yyjson_val *vt = yyjson_obj_get(pr, "type");
                    yyjson_val *vr = yyjson_obj_get(pr, "required");
                    yyjson_val *vdef = yyjson_obj_get(pr, "default");
                    yyjson_val *vc = yyjson_obj_get(pr, "choices");
                    yyjson_val *vdesc = yyjson_obj_get(pr, "description");
                    printf("  %-24s%s%s",
                           (vf && yyjson_is_str(vf)) ? yyjson_get_str(vf) : "",
                           (vt && yyjson_is_str(vt)) ? yyjson_get_str(vt) : "string",
                           (vr && yyjson_get_bool(vr)) ? " [required]" : "");
                    if (vc && yyjson_is_arr(vc) && yyjson_arr_size(vc) > 0U) {
                        fputs(" {", stdout);
                        size_t ci = 0U, cm = 0U;
                        yyjson_val *cv = NULL;
                        yyjson_arr_foreach(vc, ci, cm, cv) {
                            if (ci > 0U) putchar('|');
                            if (yyjson_is_str(cv)) fputs(yyjson_get_str(cv), stdout);
                        }
                        putchar('}');
                    }
                    if (vdef && !yyjson_is_null(vdef)) {
                        char *ds = yyjson_val_write(vdef, 0, NULL);
                        if (ds) { printf(" (default: %s)", ds); free(ds); }
                    }
                    putchar('\n');
                    if (vdesc && yyjson_is_str(vdesc) && yyjson_get_str(vdesc)[0]) {
                        printf("      %s\n", yyjson_get_str(vdesc));
                    }
                }
            }
            (void)fflush(stdout);
            return;
        }
        if (depth == 1U) {
            yyjson_val *vpil = yyjson_obj_get(res, "pillar");
            yyjson_val *vc = yyjson_obj_get(res, "count");
            printf("Pillar: %s (%llu operations):\n",
                   (vpil && yyjson_is_str(vpil)) ? yyjson_get_str(vpil) : "",
                   (unsigned long long)((vc && yyjson_is_int(vc)) ? yyjson_get_uint(vc) : 0U));
            yyjson_val *vops = yyjson_obj_get(res, "operations");
            if (vops && yyjson_is_arr(vops)) {
                size_t idx = 0U, max = 0U;
                yyjson_val *e = NULL;
                yyjson_arr_foreach(vops, idx, max, e) {
                    if (!e || !yyjson_is_obj(e)) continue;
                    yyjson_val *vop = yyjson_obj_get(e, "op");
                    yyjson_val *vsum = yyjson_obj_get(e, "summary");
                    printf("  %-34s %s\n",
                           (vop && yyjson_is_str(vop)) ? yyjson_get_str(vop) : "",
                           (vsum && yyjson_is_str(vsum)) ? yyjson_get_str(vsum) : "");
                }
            }
            puts("\nRun 'frdc schema --op <op_id>' for flags and JSON Schema.");
            (void)fflush(stdout);
            return;
        }
        if (depth == 0U) {
            yyjson_val *vcli = yyjson_obj_get(res, "cli_version");
            yyjson_val *vtot = yyjson_obj_get(res, "total_ops");
            printf("frdc %s — %llu operations\n\nPillars:\n",
                   (vcli && yyjson_is_str(vcli)) ? yyjson_get_str(vcli) : FRDC_CLI_VERSION,
                   (unsigned long long)((vtot && yyjson_is_int(vtot)) ? yyjson_get_uint(vtot) : 0U));
            yyjson_val *vpils = yyjson_obj_get(res, "pillars");
            if (vpils && yyjson_is_arr(vpils)) {
                size_t idx = 0U, max = 0U;
                yyjson_val *p = NULL;
                yyjson_arr_foreach(vpils, idx, max, p) {
                    if (!p || !yyjson_is_obj(p)) continue;
                    yyjson_val *vn = yyjson_obj_get(p, "pillar");
                    yyjson_val *vc = yyjson_obj_get(p, "count");
                    printf("  %-14s %4llu\n",
                           (vn && yyjson_is_str(vn)) ? yyjson_get_str(vn) : "",
                           (unsigned long long)((vc && yyjson_is_int(vc)) ? yyjson_get_uint(vc) : 0U));
                }
            }
            puts("\nDiscovery:\n  frdc schema --pillar <pillar> | frdc schema --op <op_id> | frdc schema --search <query> [--okf] | frdc schema --concept <id>");
            (void)fflush(stdout);
            return;
        }
    }
    char *s = yyjson_val_write(res, 0, NULL);
    if (s) {
        puts(s);
        free(s);
    }
    (void)fflush(stdout);
}

static void emit_incomplete_prefix_error(
    const frdc_pack_t *pack,
    const char *dot_prefix,
    const char *space_prefix,
    double t0)
{
    size_t plen = strlen(dot_prefix);
    size_t count = 0U;
    const char *only_op = NULL;
    char *hint = (char *)malloc(4096U);
    if (!hint) return;
    size_t w = (size_t)snprintf(hint, 4096U, "Available subcommands under '%s': ", space_prefix);
    size_t shown = 0U;
    size_t idx = 0U, max = 0U;
    yyjson_val *op_obj = NULL;
    yyjson_arr_foreach(pack->ops, idx, max, op_obj) {
        yyjson_val *vid = yyjson_obj_get(op_obj, "id");
        if (!vid || !yyjson_is_str(vid)) continue;
        const char *id = yyjson_get_str(vid);
        if (strncmp(id, dot_prefix, plen) != 0 || id[plen] != '.') continue;
        count++;
        if (count == 1U) only_op = id;
        if (shown < 20U && w + strlen(id) + 12U < 3950U) {
            w += (size_t)snprintf(hint + w, 4096U - w, "%s%s", shown > 0U ? ", " : "", id);
            shown++;
        }
    }
    if (count > shown) {
        w += (size_t)snprintf(hint + w, 4096U - w, " (+%zu more)", count - shown);
    }
    if (w + 96U < 4096U) {
        (void)snprintf(hint + w, 4096U - w,
                       ". Run 'frdc %s --help --out-format text' to list all.", space_prefix);
    }

    char msg[320];
    snprintf(msg, sizeof(msg), "Unknown command '%s'.", space_prefix);
    if (count == 1U && only_op) {
        yyjson_mut_doc *pdoc = yyjson_mut_doc_new(NULL);
        if (pdoc) {
            yyjson_mut_val *parr = yyjson_mut_arr(pdoc);
            yyjson_mut_val *po = yyjson_mut_obj(pdoc);
            yyjson_mut_obj_add_str(pdoc, po, "op", "replace");
            yyjson_mut_obj_add_str(pdoc, po, "path", "/op");
            yyjson_mut_obj_add_strcpy(pdoc, po, "value", only_op);
            yyjson_mut_arr_append(parr, po);
            yyjson_mut_doc_set_root(pdoc, parr);
            size_t plen_j = 0U;
            char *pjson = yyjson_mut_write(pdoc, 0, &plen_j);
            yyjson_mut_doc_free(pdoc);
            yyjson_doc *rdoc = pjson ? yyjson_read(pjson, plen_j, 0) : NULL;
            free(pjson);
            char sref[320];
            snprintf(sref, sizeof(sref), "frdc://schema/%s", only_op);
            emit_error_envelope_with_patch(
                pack, "", "usage/unknown-command", 2, 0, msg,
                "command", NULL, space_prefix, hint, sref,
                rdoc ? yyjson_doc_get_root(rdoc) : NULL,
                frdc_monotonic_ms() - t0);
            if (rdoc) yyjson_doc_free(rdoc);
            free(hint);
            return;
        }
    }
    emit_error_envelope_with_patch(
        pack, "", "usage/unknown-command", 2, 0, msg,
        "command", NULL, space_prefix, hint, "frdc://docs/quickref",
        NULL, frdc_monotonic_ms() - t0);
    free(hint);
}

/* -------------------------------------------------------------------------
 * Platform executable path, sibling engine resolution, and direct exec
 * ------------------------------------------------------------------------- */

int frdc_get_self_exe_path(char *out, size_t cap) {
    if (!out || cap < 16U) return -1;
    out[0] = '\0';

#ifdef _WIN32
    wchar_t wbuf[FRDC_PATH_MAX];
    DWORD wlen = GetModuleFileNameW(NULL, wbuf, (DWORD)FRDC_PATH_MAX);
    if (wlen == 0 || wlen >= (DWORD)FRDC_PATH_MAX) return -1;
    int n = WideCharToMultiByte(CP_UTF8, 0, wbuf, -1, out, (int)cap, NULL, NULL);
    if (n <= 0) return -1;
    return 0;
#elif defined(__APPLE__)
    char raw[FRDC_PATH_MAX];
    uint32_t sz = (uint32_t)sizeof(raw);
    if (_NSGetExecutablePath(raw, &sz) != 0) return -1;
    char resolved[FRDC_PATH_MAX];
    const char *src = realpath(raw, resolved) ? resolved : raw;
    size_t len = strlen(src);
    if (len >= cap) return -1;
    memcpy(out, src, len + 1U);
    return 0;
#else
    char raw[FRDC_PATH_MAX];
    ssize_t len = readlink("/proc/self/exe", raw, sizeof(raw) - 1U);
    if (len <= 0 || (size_t)len >= sizeof(raw)) return -1;
    raw[len] = '\0';
    if ((size_t)len >= cap) return -1;
    memcpy(out, raw, (size_t)len + 1U);
    return 0;
#endif
}

int frdc_get_exe_dir(char *out, size_t cap) {
    if (frdc_get_self_exe_path(out, cap) != 0) return -1;
#ifdef _WIN32
    char *sep = strrchr(out, '\\');
    char *sep2 = strrchr(out, '/');
    if (sep2 && (!sep || sep2 > sep)) sep = sep2;
    if (!sep) return -1;
    *sep = '\0';
    return 0;
#else
    char *sep = strrchr(out, '/');
    if (!sep) return -1;
    if (sep == out) {
        out[1] = '\0';
    } else {
        *sep = '\0';
    }
    return 0;
#endif
}

static int file_exists(const char *path) {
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

int frdc_resolve_engine_path(const char *exe_dir, char *out, size_t cap) {
    if (!exe_dir || !out || cap < 16U) return -1;
    out[0] = '\0';

    const char *env_eng = getenv("FRDC_ENGINE");
    if (env_eng && env_eng[0] != '\0' && file_exists(env_eng)) {
        int n = snprintf(out, cap, "%s", env_eng);
        return (n > 0 && (size_t)n < cap) ? 0 : -1;
    }

#ifdef _WIN32
    int n = snprintf(out, cap, "%s\\frdc-engine.exe", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
    n = snprintf(out, cap, "%s\\frdc-engine.cmd", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
    n = snprintf(out, cap, "%s\\frdc-engine.exe", exe_dir);
    return (n > 0 && (size_t)n < cap) ? 0 : -1;
#else
    int n = snprintf(out, cap, "%s/frdc-engine", exe_dir);
    return (n > 0 && (size_t)n < cap) ? 0 : -1;
#endif
}

static int resolve_pack_path(const char *exe_dir, char *out, size_t cap) {
    const char *env_pack = getenv("FRDC_CACHE_PACK");
    if (env_pack && env_pack[0] != '\0' && file_exists(env_pack)) {
        int n = snprintf(out, cap, "%s", env_pack);
        return (n > 0 && (size_t)n < cap) ? 0 : -1;
    }

#ifdef _WIN32
    int n = snprintf(out, cap, "%s\\..\\share\\frdc\\cli_cache.bin", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
    n = snprintf(out, cap, "%s\\share\\frdc\\cli_cache.bin", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
#else
    int n = snprintf(out, cap, "%s/../share/frdc/cli_cache.bin", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
    n = snprintf(out, cap, "%s/share/frdc/cli_cache.bin", exe_dir);
    if (n > 0 && (size_t)n < cap && file_exists(out)) return 0;
#endif
    return -1;
}

int frdc_daemon_enabled(int no_daemon_flag) {
    if (no_daemon_flag) return 0;
    const char *env = getenv("FRDC_DAEMON");
    if (!env || env[0] == '\0') return 1; /* Default ON */
    char low[16];
    str_trim_lower(env, low, sizeof(low));
    if (strcmp(low, "0") == 0 || strcmp(low, "false") == 0 ||
        strcmp(low, "off") == 0 || strcmp(low, "no") == 0) {
        return 0;
    }
    return 1;
}

#ifdef _WIN32
static void win_append_quoted_arg(char *buf, size_t cap, size_t *pos, const char *arg) {
    if (*pos + 4U >= cap) return;
    if (*pos > 0) buf[(*pos)++] = ' ';
    buf[(*pos)++] = '"';
    for (size_t i = 0; arg[i] != '\0' && *pos + 4U < cap; i++) {
        if (arg[i] == '"') {
            buf[(*pos)++] = '\\';
        }
        buf[(*pos)++] = arg[i];
    }
    if (*pos + 2U < cap) buf[(*pos)++] = '"';
    buf[*pos] = '\0';
}
#endif

int frdc_exec_engine_direct(const char *engine_path, int argc, char **argv) {
    if (!engine_path || engine_path[0] == '\0') {
        frdc_emit_error_envelope(
            NULL, "", "env/engine-unavailable", 6, 0,
            "Sibling frdc-engine executable could not be located.",
            NULL, NULL, NULL,
            "Ensure frdc-engine is installed alongside frdc.", 0.0);
        return 6;
    }

#ifdef _WIN32
    size_t elen = strlen(engine_path);
    int is_cmd = (elen >= 4 &&
                  engine_path[elen - 4] == '.' &&
                  tolower((unsigned char)engine_path[elen - 3]) == 'c' &&
                  tolower((unsigned char)engine_path[elen - 2]) == 'm' &&
                  tolower((unsigned char)engine_path[elen - 1]) == 'd');

    size_t cap = 32768U;
    char *cmd = (char *)malloc(cap);
    if (!cmd) return 6;
    cmd[0] = '\0';
    size_t pos = 0;

    if (is_cmd) {
        int n = snprintf(cmd, cap, "cmd.exe /c \"\"%s\"", engine_path);
        if (n <= 0 || (size_t)n >= cap) {
            free(cmd);
            return 6;
        }
        pos = (size_t)n;
        for (int i = 1; i < argc; i++) {
            win_append_quoted_arg(cmd, cap, &pos, argv[i] ? argv[i] : "");
        }
        if (pos + 2U < cap) {
            cmd[pos++] = '"';
            cmd[pos] = '\0';
        }
    } else {
        win_append_quoted_arg(cmd, cap, &pos, engine_path);
        for (int i = 1; i < argc; i++) {
            win_append_quoted_arg(cmd, cap, &pos, argv[i] ? argv[i] : "");
        }
    }

    int wlen = MultiByteToWideChar(CP_UTF8, 0, cmd, -1, NULL, 0);
    wchar_t *wcmd = (wlen > 0) ? (wchar_t *)malloc((size_t)wlen * sizeof(wchar_t)) : NULL;
    if (!wcmd || MultiByteToWideChar(CP_UTF8, 0, cmd, -1, wcmd, wlen) <= 0) {
        free(wcmd);
        free(cmd);
        return 6;
    }
    free(cmd);

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);

    BOOL ok = CreateProcessW(
        NULL, wcmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi);
    free(wcmd);
    if (!ok) {
        frdc_emit_error_envelope(
            NULL, "", "env/engine-unavailable", 6, 0,
            "Failed to launch sibling frdc-engine process.",
            NULL, NULL, engine_path,
            "Verify frdc-engine installation and permissions.", 0.0);
        return 6;
    }

    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD code = 1;
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    return (int)code;
#else
    char **child_argv = (char **)malloc(((size_t)argc + 1U) * sizeof(char *));
    if (!child_argv) return 6;
    child_argv[0] = (char *)engine_path;
    for (int i = 1; i < argc; i++) {
        child_argv[i] = argv[i];
    }
    child_argv[argc] = NULL;
    execv(engine_path, child_argv);
    free(child_argv);

    char msg[512];
    snprintf(msg, sizeof(msg), "Failed to execute '%s': %s", engine_path, strerror(errno));
    frdc_emit_error_envelope(
        NULL, "", "env/engine-unavailable", 6, 0,
        msg, NULL, NULL, engine_path,
        "Ensure sibling frdc-engine is installed and executable.", 0.0);
    return 6;
#endif
}

/* -------------------------------------------------------------------------
 * CLI flag utilities and fast-path handlers
 * ------------------------------------------------------------------------- */

static int is_format_flag(const char *flag) {
    return flag && (strcmp(flag, "--format") == 0 || strcmp(flag, "--out-format") == 0);
}

static int is_agent_id_flag(const char *flag) {
    return flag && (strcmp(flag, "--agent-id") == 0 || strcmp(flag, "--caller-agent-id") == 0);
}

static int is_known_global_value_flag(const char *flag) {
    if (!flag) return 0;
    static const char *const gvals[] = {
        "--format", "--out-format", "--table-layout", "--detail", "--select",
        "--horizons", "--slice-horizons", "--shocks", "--slice-shocks",
        "--vars", "--slice-vars", "--max-rows", "--slice-max-rows",
        "--precision", "--seed", "--save", "--save-plot", "--plot-theme",
        "--log-level", "--view", "--slice-view", "--params",
        "--max-output-bytes", "--agent-id", "--caller-agent-id",
        "--wait-ms", "--budget-wall-ms", "--budget-ram-mb",
    };
    for (size_t i = 0U; i < sizeof(gvals) / sizeof(gvals[0]); i++) {
        if (strcmp(flag, gvals[i]) == 0) return 1;
    }
    return 0;
}

static int is_known_bool_flag(const char *flag) {
    if (!flag) return 0;
    if (strncmp(flag, "--no-", 5) == 0) return 1;
    static const char *const bflags[] = {
        "--", "--async", "--async-fallback", "--unsafe-allow-heavy",
        "--all", "--any", "--emit-result", "--help", "--version",
        "--warranty", "--conditions", "--force", "--mcp",
        "--describe", "--list", "--scout", "--cumulative", "--orth",
        "--homotopy", "--repro", "--fitted", "--all-lags",
        "--check-stability", "--intercept", "--demean", "--prewhiten",
        "--overwrite", "--verify-integrity", "--include-timestamp",
        "--standardize", "--normalize", "--stationary", "--seasonal",
        "--compact", "--bootstrap", "--robust", "--constant", "--trend",
        "--drift", "--quiet", "--verbose", "--exact", "--weighted",
        "--balanced", "--dropna", "--symmetric", "--positive",
        "--check", "--dry-run", "--strict", "--parallel",
        "--show-ci", "--legend", "--grid",
    };
    for (size_t i = 0U; i < sizeof(bflags) / sizeof(bflags[0]); i++) {
        if (strcmp(flag, bflags[i]) == 0) return 1;
    }
    return 0;
}

static int pack_op_has_bool_flag(
    const frdc_pack_t *pack,
    int argc,
    char **argv,
    int first_cmd_idx,
    const char *flag)
{
    if (!pack || !pack->ops || !flag || first_cmd_idx < 1 || first_cmd_idx >= argc) return 0;
    const char *ctoks[3];
    int ntoks = 0;
    for (int i = first_cmd_idx; i < argc && ntoks < 3; i++) {
        if (!argv[i] || strncmp(argv[i], "--", 2) == 0) break;
        ctoks[ntoks++] = argv[i];
    }
    for (int k = ntoks; k >= 1; k--) {
        char cand[256];
        cand[0] = '\0';
        for (int j = 0; j < k; j++) {
            size_t cl = strlen(cand);
            snprintf(cand + cl, sizeof(cand) - cl, "%s%s", (j > 0) ? "." : "", ctoks[j]);
        }
        yyjson_val *op_obj = pack_find_op(pack, cand);
        if (!op_obj) continue;
        yyjson_val *params = op_get_params_arr(op_obj);
        if (!params || !yyjson_is_arr(params)) return 0;
        size_t pi = 0U, pm = 0U;
        yyjson_val *pr = NULL;
        yyjson_arr_foreach(params, pi, pm, pr) {
            yyjson_val *vf = yyjson_obj_get(pr, "flag");
            yyjson_val *vt = yyjson_obj_get(pr, "type");
            if (vf && yyjson_is_str(vf) && vt && yyjson_is_str(vt) &&
                strcmp(yyjson_get_str(vf), flag) == 0 &&
                strcmp(yyjson_get_str(vt), "bool") == 0) {
                return 1;
            }
        }
        return 0;
    }
    return 0;
}

static int parse_bool_str_local(const char *raw, int *out) {
    char low[16];
    str_trim_lower(raw ? raw : "", low, sizeof(low));
    if (strcmp(low, "true") == 0 || strcmp(low, "1") == 0 || strcmp(low, "yes") == 0) {
        *out = 1;
        return 0;
    }
    if (strcmp(low, "false") == 0 || strcmp(low, "0") == 0 || strcmp(low, "no") == 0) {
        *out = 0;
        return 0;
    }
    return -1;
}

static const char *split_flag_val(const char *tok, char *flag_buf, size_t flag_cap) {
    const char *eq = strchr(tok, '=');
    if (!eq) {
        snprintf(flag_buf, flag_cap, "%s", tok);
        return NULL;
    }
    size_t flen = (size_t)(eq - tok);
    if (flen >= flag_cap) flen = flag_cap - 1;
    memcpy(flag_buf, tok, flen);
    flag_buf[flen] = '\0';
    return eq + 1;
}

/* Validate leading flags before `cmd_idx` for C99 fast-paths (`schema`, `serve`).
 * Returns: 0 = safe for fast-path, -1 = fall through to Julia/daemon, 2 = error already emitted. */
static int check_leading_flags_fastpath(
    const frdc_pack_t *pack,
    const char *op_name,
    int argc,
    char **argv,
    int cmd_idx,
    int allow_format_json_text,
    int *saw_format_io,
    int *format_text_io,
    double t0)
{
    for (int i = 1; i < cmd_idx && i < argc; i++) {
        const char *tok = argv[i];
        if (!tok) continue;
        if (strncmp(tok, "--", 2) != 0) return -1;
        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));
        if (strcmp(flag, "--no-daemon") == 0) {
            if (inline_val) {
                int bv = 0;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
            }
            continue;
        }
        if (allow_format_json_text && is_format_flag(flag)) {
            if (saw_format_io && *saw_format_io) {
                char msg[160];
                snprintf(msg, sizeof(msg), "Global option '%s' was specified multiple times.", flag);
                frdc_emit_error_envelope(
                    pack, op_name, "usage/conflicting-options", 2, 1,
                    msg, flag, NULL, NULL, "Specify output format only once.",
                    frdc_monotonic_ms() - t0);
                return 2;
            }
            if (saw_format_io) *saw_format_io = 1;
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= cmd_idx || !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[160], hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    frdc_emit_error_envelope(
                        pack, op_name, "usage/missing-value", 2, 1,
                        msg, flag, NULL, NULL, hint, frdc_monotonic_ms() - t0);
                    return 2;
                }
                val = argv[++i];
            }
            char fl[32];
            str_trim_lower(val, fl, sizeof(fl));
            if (strcmp(fl, "text") == 0) {
                if (format_text_io) *format_text_io = 1;
                continue;
            }
            if (strcmp(fl, "json") == 0) {
                if (format_text_io) *format_text_io = 0;
                continue;
            }
            return -1;
        }
        /* --params, --budget-wall-ms, --budget-ram-mb, slicing, or unknown leading flag: delegate */
        return -1;
    }
    return 0;
}

static int ensure_pack_loaded(
    const char *exe_dir,
    frdc_pack_t *pack,
    int *pack_attempted,
    int *pack_ok);

/* Fast-path `schema` subcommand handler.
 * Returns >= 0 (process exit code) if handled locally, or -1 to fall back to engine. */
static int handle_schema_cli(
    const char *exe_dir,
    frdc_pack_t *pack,
    int *pack_attempted,
    int *pack_ok,
    int argc,
    char **argv,
    int cmd_idx,
    int env_format_text,
    double t0)
{
    int saw_format = 0;
    int format_text = env_format_text;
    int lead_rc = check_leading_flags_fastpath(
        (*pack_ok) ? pack : NULL, "schema", argc, argv, cmd_idx, 1, &saw_format, &format_text, t0);
    if (lead_rc != 0) return lead_rc;

    const char *pillar = NULL;
    const char *op = NULL;
    const char *search = NULL;
    const char *concept = NULL;
    const char *pillars_raw = NULL;
    int include_okf = 0;
    int saw_pillar = 0;
    int saw_op = 0;
    int saw_search = 0;
    int saw_concept = 0;
    int saw_okf = 0;
    int saw_pillars = 0;
    int saw_limit = 0;
    int limit = 15;
    char pos_buf[256];
    pos_buf[0] = '\0';
    int pos_count = 0;

    for (int i = cmd_idx + 1; i < argc; i++) {
        const char *tok = argv[i];
        if (!tok) continue;

        if (strncmp(tok, "--", 2) != 0) {
            if (pos_count >= 3) return -1;
            if (pos_count > 0) {
                size_t cur_len = strlen(pos_buf);
                snprintf(pos_buf + cur_len, sizeof(pos_buf) - cur_len, ".%s", tok);
            } else {
                snprintf(pos_buf, sizeof(pos_buf), "%s", tok);
            }
            pos_count++;
            continue;
        }

        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));

        if (strcmp(flag, "--help") == 0) {
            op = "schema";
            continue;
        }
        if (strcmp(flag, "--no-daemon") == 0) {
            continue;
        }
        if (strcmp(flag, "--okf") == 0 || strcmp(flag, "--no-okf") == 0) {
            if (saw_okf) {
                frdc_emit_error_envelope(
                    (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                    "Option '--okf' was specified multiple times.", "okf", NULL, flag,
                    "Specify --okf or --no-okf only once.", frdc_monotonic_ms() - t0);
                return 2;
            }
            saw_okf = 1;
            int bv = (strcmp(flag, "--okf") == 0) ? 1 : 0;
            if (inline_val) {
                int parsed_b = 0;
                if (parse_bool_str_local(inline_val, &parsed_b) != 0) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/invalid-type", 2, 1,
                        "Invalid boolean value for '--okf'.", "okf", "true or false", inline_val,
                        "Pass true or false for --okf.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                bv = (strcmp(flag, "--okf") == 0) ? parsed_b : !parsed_b;
            }
            include_okf = bv;
            continue;
        }
        if (is_format_flag(flag)) {
            if (saw_format) {
                char msg[160];
                snprintf(msg, sizeof(msg), "Global option '%s' was specified multiple times.", flag);
                frdc_emit_error_envelope(
                    (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                    msg, flag, NULL, NULL, "Specify output format only once.",
                    frdc_monotonic_ms() - t0);
                return 2;
            }
            saw_format = 1;
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[160], hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/missing-value", 2, 1,
                        msg, flag, NULL, NULL, hint, frdc_monotonic_ms() - t0);
                    return 2;
                }
                val = argv[++i];
            }
            char fl[32];
            str_trim_lower(val, fl, sizeof(fl));
            if (strcmp(fl, "text") == 0) {
                format_text = 1;
                continue;
            }
            if (strcmp(fl, "json") == 0) {
                format_text = 0;
                continue;
            }
            return -1; /* Let Julia render other formats */
        }
        if (strcmp(flag, "--params") == 0) {
            return -1; /* Delegate --params JSON merging to engine */
        }

        if (strcmp(flag, "--pillar") == 0 ||
            strcmp(flag, "--op") == 0 ||
            strcmp(flag, "--search") == 0 ||
            strcmp(flag, "--concept") == 0 ||
            strcmp(flag, "--pillars") == 0 ||
            strcmp(flag, "--limit") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[160];
                    char hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/missing-value", 2, 1,
                        msg, flag, NULL, NULL, hint, frdc_monotonic_ms() - t0);
                    return 2;
                }
                val = argv[++i];
            }

            if (strcmp(flag, "--pillar") == 0) {
                if (saw_pillar) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--pillar' was specified multiple times.", "pillar", NULL, val,
                        "Specify --pillar only once.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                saw_pillar = 1;
                pillar = val;
            } else if (strcmp(flag, "--op") == 0) {
                if (saw_op) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--op' was specified multiple times.", "op", NULL, val,
                        "Specify --op only once.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                saw_op = 1;
                op = val;
            } else if (strcmp(flag, "--search") == 0) {
                if (saw_search) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--search' was specified multiple times.", "search", NULL, val,
                        "Specify --search only once.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                saw_search = 1;
                search = val;
            } else if (strcmp(flag, "--concept") == 0) {
                if (saw_concept) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--concept' was specified multiple times.", "concept", NULL, val,
                        "Specify --concept only once.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                saw_concept = 1;
                concept = val;
            } else if (strcmp(flag, "--pillars") == 0) {
                if (saw_pillars) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--pillars' was specified multiple times.", "pillars", NULL, val,
                        "Specify --pillars only once.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                saw_pillars = 1;
                pillars_raw = val;
            } else if (strcmp(flag, "--limit") == 0) {
                if (saw_limit) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--limit' was specified multiple times.", "limit", NULL, val,
                        "Specify --limit only once.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                saw_limit = 1;
                char *endp = NULL;
                long lv = strtol(val, &endp, 10);
                if (!endp || endp == val || *endp != '\0') {
                    char msg[160];
                    snprintf(msg, sizeof(msg), "Invalid integer value '%s' for '--limit'.", val);
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/invalid-type", 2, 1,
                        msg, "limit", "int", val, "Pass an integer for --limit.",
                        frdc_monotonic_ms() - t0);
                    return 2;
                }
                if (lv < 1L) {
                    char msg[160];
                    snprintf(msg, sizeof(msg), "Parameter 'limit' (--limit) value %ld is out of range: expected >= 1.", lv);
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/out-of-range", 2, 1,
                        msg, "limit", ">= 1", val, "Pass an integer >= 1 for --limit.",
                        frdc_monotonic_ms() - t0);
                    return 2;
                }
                limit = (int)lv;
            }
            continue;
        }

        /* Unknown or global slicing flag: let Julia engine handle */
        return -1;
    }

    if (pos_count > 0) {
        if (!ensure_pack_loaded(exe_dir, pack, pack_attempted, pack_ok)) return -1;
        if (pos_count == 1) {
            char low[64];
            str_trim_lower(pos_buf, low, sizeof(low));
            if (frdc_pillar_bit(low) != 0U && pack_find_op(pack, low) == NULL) {
                if (saw_pillar) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--pillar' conflicts with positional pillar argument.", "pillar", NULL, pos_buf,
                        "Specify the pillar either positionally or via --pillar, not both.",
                        frdc_monotonic_ms() - t0);
                    return 2;
                }
                if (!op && !search && !concept) pillar = pos_buf;
            } else {
                if (saw_op) {
                    frdc_emit_error_envelope(
                        (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                        "Option '--op' conflicts with positional operation argument.", "op", NULL, pos_buf,
                        "Specify the operation either positionally or via --op, not both.",
                        frdc_monotonic_ms() - t0);
                    return 2;
                }
                if (!pillar && !search && !concept) op = pos_buf;
            }
        } else {
            if (saw_op) {
                frdc_emit_error_envelope(
                    (*pack_ok) ? pack : NULL, "schema", "usage/conflicting-options", 2, 1,
                    "Option '--op' conflicts with positional operation argument.", "op", NULL, pos_buf,
                    "Specify the operation either positionally or via --op, not both.",
                    frdc_monotonic_ms() - t0);
                return 2;
            }
            if (!pillar && !search && !concept) op = pos_buf;
        }
    }

    uint16_t mask = FRDC_PILLAR_ALL_MASK;
    if (pillars_raw && pillars_raw[0] != '\0') {
        char perr[256];
        if (frdc_parse_pillar_mask(pillars_raw, &mask, perr, sizeof(perr)) != 0) {
            frdc_emit_error_envelope(
                (*pack_ok) ? pack : NULL, "schema", "usage/invalid-pillar", 2, 1,
                perr, "pillars",
                "core, math, data, timeseries, multivariate, regression, teststat, structural, io, reporting, plotting, control",
                pillars_raw,
                "Pass --pillars all or a comma-separated list of valid pillar names.",
                frdc_monotonic_ms() - t0);
            return 2;
        }
    }

    int has_nonempty_concept = has_nonempty_trimmed(concept);
    int has_nonempty_search = has_nonempty_trimmed(search);

    /* Fast zero-pack direct JSON search path: stream frdc_search_query_json straight
     * to stdout without loading cli_cache.bin or re-parsing/re-serializing via yyjson. */
    if (!has_nonempty_concept && has_nonempty_search && !format_text) {
        char db_path[FRDC_PATH_MAX];
        if (resolve_search_db_path(db_path, sizeof(db_path)) != 0) {
            frdc_emit_error_envelope(
                (*pack_ok) ? pack : NULL, "schema", "env/search-db-missing", 6, 0,
                "Could not locate SQLite search catalog 'frdc_search.sqlite'.",
                NULL, NULL, NULL,
                "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB to a valid catalog path.",
                frdc_monotonic_ms() - t0);
            return 6;
        }
        char *out_json = NULL;
        size_t out_len = 0U;
        int rc = frdc_search_query_json(
            db_path, search, (uint32_t)mask, limit, include_okf ? 1 : 0, &out_json, &out_len);
        if (rc != FRDC_SEARCH_OK || !out_json) {
            frdc_search_free(out_json);
            char err_msg[256];
            snprintf(err_msg, sizeof(err_msg),
                     "frdc_search_query_json failed with C ABI status %d.", rc);
            frdc_emit_error_envelope(
                (*pack_ok) ? pack : NULL, "schema", "env/search-engine-error", 6, 0,
                err_msg, NULL, NULL, NULL,
                "Verify frdc_search.sqlite exists and matches the current schema version.",
                frdc_monotonic_ms() - t0);
            return 6;
        }
        if (out_len > 0U) {
            (void)fwrite(out_json, 1U, out_len, stdout);
        }
        if (out_len == 0U || out_json[out_len - 1U] != '\n') {
            (void)fputc('\n', stdout);
        }
        (void)fflush(stdout);
        frdc_search_free(out_json);
        return 0;
    }

    if (!has_nonempty_concept && !has_nonempty_search) {
        if (!ensure_pack_loaded(exe_dir, pack, pack_attempted, pack_ok)) return -1;
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return 1;

    char err_code[64], err_msg[512], err_hint[1024];
    err_code[0] = '\0';
    err_msg[0] = '\0';
    err_hint[0] = '\0';

    yyjson_mut_val *res = build_schema_json_ex(
        doc, (*pack_ok) ? pack : NULL, mask, pillar, op, search, limit, include_okf, concept,
        err_code, sizeof(err_code),
        err_msg, sizeof(err_msg),
        err_hint, sizeof(err_hint));

    if (!res) {
        yyjson_mut_doc_free(doc);
        if (strcmp(err_code, "usage/unknown-op") == 0 && op &&
            emit_suggested_op_error(
                (*pack_ok) ? pack : NULL, "schema", "usage/unknown-op", "op", op, mask, "frdc://schema/schema", t0)) {
            return 2;
        }
        int is_env_err = (strncmp(err_code, "env/", 4) == 0);
        int is_data_err = (strncmp(err_code, "data/", 5) == 0);
        int exit_c = is_env_err ? 6 : (is_data_err ? 3 : 2);
        int retry = (!is_env_err && !is_data_err &&
                     strcmp(err_code, "usage/pillar-denied") != 0 &&
                     strcmp(err_code, "usage/unknown-op") != 0);
        frdc_emit_error_envelope(
            (*pack_ok) ? pack : NULL, "schema",
            err_code[0] ? err_code : "usage/invalid-schema",
            exit_c,
            retry,
            err_msg[0] ? err_msg : "Schema discovery failed.",
            concept ? "concept" : (op ? "op" : (pillar ? "pillar" : NULL)),
            NULL,
            concept ? concept : (op ? op : (pillar ? pillar : NULL)),
            err_hint[0] ? err_hint : NULL,
            frdc_monotonic_ms() - t0);
        return exit_c;
    }

    yyjson_mut_doc_set_root(doc, res);
    if (format_text) {
        size_t jlen = 0U;
        char *jbuf = yyjson_mut_write(doc, 0, &jlen);
        if (jbuf) {
            yyjson_doc *r = yyjson_read(jbuf, jlen, 0);
            free(jbuf);
            if (r) {
                emit_schema_text_from_json(yyjson_doc_get_root(r));
                yyjson_doc_free(r);
            }
        }
    } else {
        write_mut_doc_stdout(doc);
    }
    yyjson_mut_doc_free(doc);
    return 0;
}

/* Fast-path `serve --mcp` subcommand handler. */
static int handle_serve_cli(
    const frdc_pack_t *pack,
    const char *engine_path,
    int argc,
    char **argv,
    int cmd_idx,
    int leading_no_daemon,
    double t0)
{
    int lead_rc = check_leading_flags_fastpath(pack, "serve", argc, argv, cmd_idx, 0, NULL, NULL, t0);
    if (lead_rc != 0) return lead_rc;

    int mcp_enabled = 1;
    int mode = FRDC_MCP_MODE_ALL;
    const char *pillars_raw = "all";
    int no_daemon = leading_no_daemon;

    char ops_buf[4096];
    ops_buf[0] = '\0';

    for (int i = cmd_idx + 1; i < argc; i++) {
        const char *tok = argv[i];
        if (!tok) continue;
        if (strncmp(tok, "--", 2) != 0) {
            return -1;
        }

        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));

        if (strcmp(flag, "--help") == 0) {
            yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
            if (!doc) return 1;
            char ec[64], em[256], eh[256];
            yyjson_mut_val *res = frdc_build_schema_json(
                doc, pack, FRDC_PILLAR_ALL_MASK, NULL, "serve", NULL, 15,
                ec, sizeof(ec), em, sizeof(em), eh, sizeof(eh));
            if (res) {
                yyjson_mut_doc_set_root(doc, res);
                write_mut_doc_stdout(doc);
            }
            yyjson_mut_doc_free(doc);
            return 0;
        } else if (strcmp(flag, "--mcp") == 0) {
            if (inline_val) {
                if (parse_bool_str_local(inline_val, &mcp_enabled) != 0) return -1;
            } else if (i + 1 < argc) {
                int bv = 1;
                if (parse_bool_str_local(argv[i + 1], &bv) == 0) {
                    mcp_enabled = bv;
                    i++;
                } else {
                    mcp_enabled = 1;
                }
            } else {
                mcp_enabled = 1;
            }
        } else if (strcmp(flag, "--no-mcp") == 0) {
            mcp_enabled = 0;
        } else if (strcmp(flag, "--no-daemon") == 0) {
            if (inline_val) {
                if (parse_bool_str_local(inline_val, &no_daemon) != 0) return -1;
            } else {
                no_daemon = 1;
            }
        } else if (strcmp(flag, "--mode") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || strncmp(argv[i + 1], "--", 2) == 0) {
                    frdc_emit_error_envelope(
                        pack, "serve", "usage/missing-value", 2, 1,
                        "Flag '--mode' requires a value.", "--mode", "all, minimal, flat", NULL,
                        "Use --mode all, --mode minimal, or --mode flat.", frdc_monotonic_ms() - t0);
                    return 2;
                }
                val = argv[++i];
            }
            char mlow[32];
            str_trim_lower(val, mlow, sizeof(mlow));
            if (strcmp(mlow, "all") == 0) {
                mode = FRDC_MCP_MODE_ALL;
            } else if (strcmp(mlow, "minimal") == 0) {
                mode = FRDC_MCP_MODE_MINIMAL;
            } else if (strcmp(mlow, "flat") == 0) {
                mode = FRDC_MCP_MODE_FLAT;
            } else {
                char msg[160];
                snprintf(msg, sizeof(msg), "Unknown MCP mode '%s'.", val);
                frdc_emit_error_envelope(
                    pack, "serve", "usage/invalid-mode", 2, 1,
                    msg, "mode", "all, minimal, flat", val,
                    "Use --mode all, --mode minimal, or --mode flat.", frdc_monotonic_ms() - t0);
                return 2;
            }
        } else if (strcmp(flag, "--pillars") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || strncmp(argv[i + 1], "--", 2) == 0) {
                    frdc_emit_error_envelope(
                        pack, "serve", "usage/missing-value", 2, 1,
                        "Flag '--pillars' requires a value.", "--pillars", NULL, NULL,
                        "Pass --pillars all or comma-separated pillar names.",
                        frdc_monotonic_ms() - t0);
                    return 2;
                }
                val = argv[++i];
            }
            pillars_raw = val;
        } else if (strcmp(flag, "--ops") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || strncmp(argv[i + 1], "--", 2) == 0) {
                    frdc_emit_error_envelope(
                        pack, "serve", "usage/missing-value", 2, 1,
                        "Flag '--ops' requires a value.", "--ops", NULL, NULL,
                        "Pass comma-separated operation IDs after --ops.",
                        frdc_monotonic_ms() - t0);
                    return 2;
                }
                val = argv[++i];
            }
            size_t cur = strlen(ops_buf);
            if (cur > 0 && cur + 1 < sizeof(ops_buf)) {
                ops_buf[cur++] = ',';
                ops_buf[cur] = '\0';
            }
            snprintf(ops_buf + cur, sizeof(ops_buf) - cur, "%s", val);
        } else {
            return -1;
        }
    }

    if (!mcp_enabled) {
        return -1;
    }

    uint16_t pmask = FRDC_PILLAR_ALL_MASK;
    char perr[256];
    if (frdc_parse_pillar_mask(pillars_raw, &pmask, perr, sizeof(perr)) != 0) {
        frdc_emit_error_envelope(
            pack, "serve", "usage/invalid-pillar", 2, 1,
            perr, "pillars",
            "core, math, data, timeseries, multivariate, regression, teststat, structural, io, reporting, plotting",
            pillars_raw,
            "Pass --pillars all or a comma-separated list of valid pillar names.",
            frdc_monotonic_ms() - t0);
        return 2;
    }

    frdc_mcp_opts_t mopts;
    memset(&mopts, 0, sizeof(mopts));
    mopts.mode = mode;
    mopts.pillar_mask = pmask;
    mopts.pillars_raw = pillars_raw;
    mopts.ops_filter = (ops_buf[0] != '\0') ? ops_buf : NULL;
    mopts.use_daemon = frdc_daemon_enabled(no_daemon);
    mopts.engine_path = engine_path;

    return frdc_mcp_serve(pack, &mopts);
}

typedef struct {
    const char *key;
    yyjson_val *val;
    int         synth_kind; /* 0 = val, 1 = bool true, 2 = bool false, 3 = string sock_path, 4 = uint64 */
    uint64_t    synth_u64;
} daemon_kv_t;

static int cmp_daemon_kv(const void *a, const void *b) {
    const daemon_kv_t *ka = (const daemon_kv_t *)a;
    const daemon_kv_t *kb = (const daemon_kv_t *)b;
    return strcmp(ka->key, kb->key);
}

static void add_schema_col(yyjson_mut_doc *doc, yyjson_mut_val *schema, const char *name, const char *type);

static void print_json_scalar_text(yyjson_val *v) {
    if (!v || yyjson_is_null(v)) {
        return;
    } else if (yyjson_is_bool(v)) {
        fputs(yyjson_get_bool(v) ? "true" : "false", stdout);
    } else if (yyjson_is_sint(v)) {
        printf("%lld", (long long)yyjson_get_sint(v));
    } else if (yyjson_is_uint(v)) {
        printf("%llu", (unsigned long long)yyjson_get_uint(v));
    } else if (yyjson_is_real(v)) {
        printf("%g", yyjson_get_real(v));
    } else if (yyjson_is_str(v)) {
        fwrite(yyjson_get_str(v), 1U, yyjson_get_len(v), stdout);
    }
}

static void write_tables_text(yyjson_mut_doc *doc) {
    size_t jlen = 0U;
    char *jbuf = yyjson_mut_write(doc, 0, &jlen);
    if (!jbuf) return;
    yyjson_doc *parsed = yyjson_read(jbuf, jlen, 0);
    free(jbuf);
    if (!parsed) return;
    yyjson_val *root = yyjson_doc_get_root(parsed);
    yyjson_val *tables = root ? yyjson_obj_get(root, "tables") : NULL;
    if (!tables || !yyjson_is_arr(tables) || yyjson_arr_size(tables) == 0U) {
        yyjson_val *vop = root ? yyjson_obj_get(root, "op") : NULL;
        printf("status: ok\nop: %s\n", (vop && yyjson_is_str(vop)) ? yyjson_get_str(vop) : "");
        yyjson_doc_free(parsed);
        (void)fflush(stdout);
        return;
    }
    size_t nt = yyjson_arr_size(tables);
    size_t ti = 0U, tm = 0U;
    yyjson_val *tbl = NULL;
    yyjson_arr_foreach(tables, ti, tm, tbl) {
        if (!tbl || !yyjson_is_obj(tbl)) continue;
        if (ti > 0U) putchar('\n');
        yyjson_val *vname = yyjson_obj_get(tbl, "name");
        if (nt > 1U && vname && yyjson_is_str(vname)) {
            printf("# %s\n", yyjson_get_str(vname));
        }
        yyjson_val *schema = yyjson_obj_get(tbl, "schema");
        yyjson_val *cols = yyjson_obj_get(tbl, "columns");
        yyjson_val *vnr = yyjson_obj_get(tbl, "nrows_returned");
        size_t nrows = (vnr && yyjson_is_int(vnr)) ? (size_t)yyjson_get_uint(vnr) : 0U;
        if (!schema || !yyjson_is_arr(schema) || !cols || !yyjson_is_obj(cols)) continue;
        size_t ncols = yyjson_arr_size(schema);
        if (ncols == 0U) continue;
        const char **cnames = (const char **)calloc(ncols, sizeof(const char *));
        yyjson_val **carrs = (yyjson_val **)calloc(ncols, sizeof(yyjson_val *));
        if (!cnames || !carrs) {
            free(cnames);
            free(carrs);
            continue;
        }
        size_t ci = 0U, cm = 0U;
        yyjson_val *col_def = NULL;
        yyjson_arr_foreach(schema, ci, cm, col_def) {
            yyjson_val *cn = col_def ? yyjson_obj_get(col_def, "name") : NULL;
            cnames[ci] = (cn && yyjson_is_str(cn)) ? yyjson_get_str(cn) : "";
            carrs[ci] = yyjson_obj_get(cols, cnames[ci]);
            printf("%s%s", ci > 0U ? "\t" : "", cnames[ci]);
        }
        putchar('\n');
        for (size_t r = 0U; r < nrows; r++) {
            for (size_t c = 0U; c < ncols; c++) {
                if (c > 0U) putchar('\t');
                if (carrs[c] && yyjson_is_arr(carrs[c])) {
                    print_json_scalar_text(yyjson_arr_get(carrs[c], r));
                }
            }
            putchar('\n');
        }
        free(cnames);
        free(carrs);
    }
    yyjson_doc_free(parsed);
    (void)fflush(stdout);
}

static void emit_kv_table_envelope(
    const frdc_pack_t *pack,
    const char *op,
    daemon_kv_t *entries,
    size_t n_entries,
    const char *sock_path,
    int text_mode,
    double elapsed_ms)
{
    if (n_entries > 1U) {
        qsort(entries, n_entries, sizeof(daemon_kv_t), cmp_daemon_kv);
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "ok");
    yyjson_mut_obj_add_str(doc, root, "op", op ? op : "");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));

    yyjson_mut_val *tables = yyjson_mut_arr(doc);
    if (n_entries > 0U) {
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

        yyjson_mut_obj_add_uint(doc, tbl, "nrows_total", (uint64_t)n_entries);
        yyjson_mut_obj_add_uint(doc, tbl, "nrows_returned", (uint64_t)n_entries);
        yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

        yyjson_mut_val *cols = yyjson_mut_obj(doc);
        yyjson_mut_val *kcol = yyjson_mut_arr(doc);
        yyjson_mut_val *vcol = yyjson_mut_arr(doc);

        for (size_t i = 0; i < n_entries; i++) {
            yyjson_mut_arr_add_strcpy(doc, kcol, entries[i].key);
            if (entries[i].synth_kind == 1) {
                yyjson_mut_arr_add_bool(doc, vcol, true);
            } else if (entries[i].synth_kind == 2) {
                yyjson_mut_arr_add_bool(doc, vcol, false);
            } else if (entries[i].synth_kind == 3) {
                yyjson_mut_arr_add_strcpy(doc, vcol, sock_path ? sock_path : "");
            } else if (entries[i].synth_kind == 4) {
                yyjson_mut_arr_add_uint(doc, vcol, entries[i].synth_u64);
            } else {
                yyjson_val *v = entries[i].val;
                if (!v || yyjson_is_null(v)) {
                    yyjson_mut_arr_add_null(doc, vcol);
                } else if (yyjson_is_bool(v)) {
                    yyjson_mut_arr_add_bool(doc, vcol, yyjson_get_bool(v));
                } else if (yyjson_is_sint(v)) {
                    yyjson_mut_arr_add_sint(doc, vcol, yyjson_get_sint(v));
                } else if (yyjson_is_uint(v)) {
                    yyjson_mut_arr_add_uint(doc, vcol, yyjson_get_uint(v));
                } else if (yyjson_is_real(v)) {
                    yyjson_mut_arr_add_real(doc, vcol, yyjson_get_real(v));
                } else if (yyjson_is_str(v)) {
                    yyjson_mut_arr_add_strncpy(doc, vcol, yyjson_get_str(v), yyjson_get_len(v));
                } else if (yyjson_is_obj(v)) {
                    char sbuf[64];
                    snprintf(sbuf, sizeof(sbuf), "Dict(%lu entries)",
                             (unsigned long)yyjson_obj_size(v));
                    yyjson_mut_arr_add_strcpy(doc, vcol, sbuf);
                } else if (yyjson_is_arr(v)) {
                    char sbuf[64];
                    snprintf(sbuf, sizeof(sbuf), "Vector{Any}(%lu)",
                             (unsigned long)yyjson_arr_size(v));
                    yyjson_mut_arr_add_strcpy(doc, vcol, sbuf);
                } else {
                    yyjson_mut_arr_add_null(doc, vcol);
                }
            }
        }

        yyjson_mut_obj_add_val(doc, cols, "key", kcol);
        yyjson_mut_obj_add_val(doc, cols, "value", vcol);
        yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
        yyjson_mut_arr_append(tables, tbl);
    }

    yyjson_mut_obj_add_val(doc, root, "tables", tables);
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "error");

    if (text_mode) {
        write_tables_text(doc);
    } else {
        write_mut_doc_stdout(doc);
    }
    yyjson_mut_doc_free(doc);
}

static void append_json_scalar_cell(yyjson_mut_doc *doc, yyjson_mut_val *arr, yyjson_val *v) {
    if (!v || yyjson_is_null(v)) {
        yyjson_mut_arr_add_null(doc, arr);
    } else if (yyjson_is_bool(v)) {
        yyjson_mut_arr_add_bool(doc, arr, yyjson_get_bool(v));
    } else if (yyjson_is_sint(v)) {
        yyjson_mut_arr_add_sint(doc, arr, yyjson_get_sint(v));
    } else if (yyjson_is_uint(v)) {
        yyjson_mut_arr_add_uint(doc, arr, yyjson_get_uint(v));
    } else if (yyjson_is_real(v)) {
        yyjson_mut_arr_add_real(doc, arr, yyjson_get_real(v));
    } else if (yyjson_is_str(v)) {
        yyjson_mut_arr_add_strncpy(doc, arr, yyjson_get_str(v), yyjson_get_len(v));
    } else {
        size_t slen = 0U;
        char *s = yyjson_val_write(v, 0, &slen);
        if (s) {
            yyjson_mut_arr_add_strncpy(doc, arr, s, slen);
            free(s);
        } else {
            yyjson_mut_arr_add_null(doc, arr);
        }
    }
}

static void append_json_int_field(
    yyjson_mut_doc *doc,
    yyjson_mut_val *arr,
    yyjson_val *obj,
    const char *key,
    int64_t def_val)
{
    yyjson_val *v = obj ? yyjson_obj_get(obj, key) : NULL;
    if (v && yyjson_is_sint(v)) {
        yyjson_mut_arr_add_sint(doc, arr, yyjson_get_sint(v));
    } else if (v && yyjson_is_uint(v)) {
        yyjson_mut_arr_add_uint(doc, arr, yyjson_get_uint(v));
    } else if (v && yyjson_is_real(v)) {
        double d = yyjson_get_real(v);
        yyjson_mut_arr_add_sint(doc, arr, (int64_t)(d >= 0.0 ? (d + 0.5) : (d - 0.5)));
    } else {
        yyjson_mut_arr_add_sint(doc, arr, def_val);
    }
}

static void append_daemon_workers_table(
    yyjson_mut_doc *doc,
    yyjson_mut_val *tables,
    yyjson_val *w_arr)
{
    size_t n_rows = 0U;
    int rss_is_real = 0;
    size_t idx = 0U, max = 0U;
    yyjson_val *item = NULL;
    yyjson_arr_foreach(w_arr, idx, max, item) {
        if (!item || !yyjson_is_obj(item)) continue;
        n_rows++;
        yyjson_val *rv = yyjson_obj_get(item, "rss_mb");
        if (rv && yyjson_is_real(rv)) rss_is_real = 1;
    }

    yyjson_mut_val *tbl = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, tbl, "name", "workers");
    yyjson_mut_obj_add_str(doc, tbl, "layout", "columnar");

    yyjson_mut_val *schema = yyjson_mut_arr(doc);
    add_schema_col(doc, schema, "index", "int64");
    add_schema_col(doc, schema, "state", "string");
    add_schema_col(doc, schema, "pid", "int64");
    add_schema_col(doc, schema, "rss_mb", rss_is_real ? "float64" : "int64");
    add_schema_col(doc, schema, "active", "int64");
    add_schema_col(doc, schema, "active_l3", "int64");
    add_schema_col(doc, schema, "default_threads", "int64");
    add_schema_col(doc, schema, "interactive_threads", "int64");
    add_schema_col(doc, schema, "blas_threads", "int64");
    add_schema_col(doc, schema, "hb_rtt_ms", "int64");
    add_schema_col(doc, schema, "completed", "int64");
    yyjson_mut_obj_add_val(doc, tbl, "schema", schema);

    yyjson_mut_obj_add_uint(doc, tbl, "nrows_total", (uint64_t)n_rows);
    yyjson_mut_obj_add_uint(doc, tbl, "nrows_returned", (uint64_t)n_rows);
    yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

    yyjson_mut_val *cols = yyjson_mut_obj(doc);
    yyjson_mut_val *c_idx = yyjson_mut_arr(doc);
    yyjson_mut_val *c_st  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_pid = yyjson_mut_arr(doc);
    yyjson_mut_val *c_rss = yyjson_mut_arr(doc);
    yyjson_mut_val *c_act = yyjson_mut_arr(doc);
    yyjson_mut_val *c_al3 = yyjson_mut_arr(doc);
    yyjson_mut_val *c_dt  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_it  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_bt  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_hb  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_cmp = yyjson_mut_arr(doc);

    size_t row_i = 0U;
    yyjson_arr_foreach(w_arr, idx, max, item) {
        if (!item || !yyjson_is_obj(item)) continue;
        append_json_int_field(doc, c_idx, item, "index", (int64_t)row_i);
        yyjson_val *sv = yyjson_obj_get(item, "state");
        if (sv && yyjson_is_str(sv)) {
            yyjson_mut_arr_add_strncpy(doc, c_st, yyjson_get_str(sv), yyjson_get_len(sv));
        } else {
            yyjson_mut_arr_add_str(doc, c_st, "");
        }
        append_json_int_field(doc, c_pid, item, "pid", 0);
        if (rss_is_real) {
            yyjson_val *rv = yyjson_obj_get(item, "rss_mb");
            if (rv && yyjson_is_real(rv)) yyjson_mut_arr_add_real(doc, c_rss, yyjson_get_real(rv));
            else if (rv && yyjson_is_sint(rv)) yyjson_mut_arr_add_real(doc, c_rss, (double)yyjson_get_sint(rv));
            else if (rv && yyjson_is_uint(rv)) yyjson_mut_arr_add_real(doc, c_rss, (double)yyjson_get_uint(rv));
            else yyjson_mut_arr_add_real(doc, c_rss, 0.0);
        } else {
            append_json_int_field(doc, c_rss, item, "rss_mb", 0);
        }
        append_json_int_field(doc, c_act, item, "active", 0);
        append_json_int_field(doc, c_al3, item, "active_l3", 0);
        append_json_int_field(doc, c_dt,  item, "default_threads", 0);
        append_json_int_field(doc, c_it,  item, "interactive_threads", 0);
        append_json_int_field(doc, c_bt,  item, "blas_threads", 0);
        append_json_int_field(doc, c_hb,  item, "hb_rtt_ms", 0);
        append_json_int_field(doc, c_cmp, item, "completed", 0);
        row_i++;
    }

    yyjson_mut_obj_add_val(doc, cols, "index", c_idx);
    yyjson_mut_obj_add_val(doc, cols, "state", c_st);
    yyjson_mut_obj_add_val(doc, cols, "pid", c_pid);
    yyjson_mut_obj_add_val(doc, cols, "rss_mb", c_rss);
    yyjson_mut_obj_add_val(doc, cols, "active", c_act);
    yyjson_mut_obj_add_val(doc, cols, "active_l3", c_al3);
    yyjson_mut_obj_add_val(doc, cols, "default_threads", c_dt);
    yyjson_mut_obj_add_val(doc, cols, "interactive_threads", c_it);
    yyjson_mut_obj_add_val(doc, cols, "blas_threads", c_bt);
    yyjson_mut_obj_add_val(doc, cols, "hb_rtt_ms", c_hb);
    yyjson_mut_obj_add_val(doc, cols, "completed", c_cmp);
    yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
    yyjson_mut_arr_append(tables, tbl);
}

static void append_daemon_kv_table(
    yyjson_mut_doc *doc,
    yyjson_mut_val *tables,
    const char *name,
    yyjson_val *obj)
{
    size_t cap = yyjson_obj_size(obj);
    daemon_kv_t *kv = (daemon_kv_t *)calloc(cap > 0U ? cap : 1U, sizeof(daemon_kv_t));
    if (!kv) return;

    size_t count = 0U;
    size_t idx = 0U, max = 0U;
    yyjson_val *k = NULL, *v = NULL;
    yyjson_obj_foreach(obj, idx, max, k, v) {
        if (!k || !yyjson_is_str(k)) continue;
        if (count < cap) {
            kv[count].key = yyjson_get_str(k);
            kv[count].val = v;
            count++;
        }
    }
    if (count > 1U) {
        qsort(kv, count, sizeof(daemon_kv_t), cmp_daemon_kv);
    }

    int all_int = (count > 0U);
    int all_real = (count > 0U);
    for (size_t i = 0U; i < count; i++) {
        if (!kv[i].val || !yyjson_is_int(kv[i].val)) all_int = 0;
        if (!kv[i].val || !yyjson_is_real(kv[i].val)) all_real = 0;
    }
    const char *vtype = all_int ? "int64" : (all_real ? "float64" : "any");

    yyjson_mut_val *tbl = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_strcpy(doc, tbl, "name", name);
    yyjson_mut_obj_add_str(doc, tbl, "layout", "columnar");

    yyjson_mut_val *schema = yyjson_mut_arr(doc);
    add_schema_col(doc, schema, "metric", "string");
    add_schema_col(doc, schema, "value", vtype);
    yyjson_mut_obj_add_val(doc, tbl, "schema", schema);

    yyjson_mut_obj_add_uint(doc, tbl, "nrows_total", (uint64_t)count);
    yyjson_mut_obj_add_uint(doc, tbl, "nrows_returned", (uint64_t)count);
    yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

    yyjson_mut_val *cols = yyjson_mut_obj(doc);
    yyjson_mut_val *mcol = yyjson_mut_arr(doc);
    yyjson_mut_val *vcol = yyjson_mut_arr(doc);
    for (size_t i = 0U; i < count; i++) {
        yyjson_mut_arr_add_strcpy(doc, mcol, kv[i].key);
        append_json_scalar_cell(doc, vcol, kv[i].val);
    }
    yyjson_mut_obj_add_val(doc, cols, "metric", mcol);
    yyjson_mut_obj_add_val(doc, cols, "value", vcol);
    yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
    yyjson_mut_arr_append(tables, tbl);
    free(kv);
}

static void emit_daemon_lifecycle_envelope(
    const frdc_pack_t *pack,
    const char *op,
    yyjson_val *pobj,
    const char *sock_path,
    int running,
    int already_running_mode, /* 0 = omit, 1 = false, 2 = true */
    int restarted,
    uint64_t prev_pid,
    int text_mode,
    double elapsed_ms)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "ok");
    yyjson_mut_obj_add_str(doc, root, "op", op ? op : "daemon.status");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));

    yyjson_mut_val *tables = yyjson_mut_arr(doc);

    /* Table 0: "summary" — scalar fields only (no opaque Dict/Vector strings) */
    size_t cap = (pobj && yyjson_is_obj(pobj)) ? (yyjson_obj_size(pobj) + 6U) : 6U;
    daemon_kv_t *entries = (daemon_kv_t *)calloc(cap, sizeof(daemon_kv_t));
    yyjson_val *workers_arr = (pobj && yyjson_is_obj(pobj)) ? yyjson_obj_get(pobj, "workers") : NULL;
    if (workers_arr && !yyjson_is_arr(workers_arr)) workers_arr = NULL;

    if (entries) {
        size_t count = 0U;
        entries[count].key = "running";
        entries[count].synth_kind = running ? 1 : 2;
        count++;
        entries[count].key = "socket";
        entries[count].synth_kind = 3;
        count++;
        if (already_running_mode == 1 || already_running_mode == 2) {
            entries[count].key = "already_running";
            entries[count].synth_kind = (already_running_mode == 2) ? 1 : 2;
            count++;
        }
        if (restarted) {
            entries[count].key = "restarted";
            entries[count].synth_kind = 1;
            count++;
        }
        if (prev_pid > 0ULL) {
            entries[count].key = "previous_pid";
            entries[count].synth_kind = 4;
            entries[count].synth_u64 = prev_pid;
            count++;
        }

        int has_workers_count = 0;
        if (pobj && yyjson_is_obj(pobj)) {
            size_t idx = 0U, max = 0U;
            yyjson_val *k = NULL, *v = NULL;
            yyjson_obj_foreach(pobj, idx, max, k, v) {
                if (!k || !yyjson_is_str(k)) continue;
                if (v && (yyjson_is_obj(v) || yyjson_is_arr(v))) continue;
                const char *ks = yyjson_get_str(k);
                if (strcmp(ks, "workers_count") == 0) has_workers_count = 1;
                int replaced = 0;
                for (size_t j = 0U; j < count; j++) {
                    if (strcmp(entries[j].key, ks) == 0) {
                        entries[j].val = v;
                        entries[j].synth_kind = 0;
                        replaced = 1;
                        break;
                    }
                }
                if (!replaced && count < cap) {
                    entries[count].key = ks;
                    entries[count].val = v;
                    entries[count].synth_kind = 0;
                    count++;
                }
            }
        }
        if (workers_arr && !has_workers_count && count < cap) {
            entries[count].key = "workers_count";
            entries[count].synth_kind = 4;
            entries[count].synth_u64 = (uint64_t)yyjson_arr_size(workers_arr);
            count++;
        }
        if (count > 1U) {
            qsort(entries, count, sizeof(daemon_kv_t), cmp_daemon_kv);
        }

        yyjson_mut_val *stbl = yyjson_mut_obj(doc);
        yyjson_mut_obj_add_str(doc, stbl, "name", "summary");
        yyjson_mut_obj_add_str(doc, stbl, "layout", "columnar");
        yyjson_mut_val *sschema = yyjson_mut_arr(doc);
        add_schema_col(doc, sschema, "key", "string");
        add_schema_col(doc, sschema, "value", "any");
        yyjson_mut_obj_add_val(doc, stbl, "schema", sschema);
        yyjson_mut_obj_add_uint(doc, stbl, "nrows_total", (uint64_t)count);
        yyjson_mut_obj_add_uint(doc, stbl, "nrows_returned", (uint64_t)count);
        yyjson_mut_obj_add_bool(doc, stbl, "truncated", false);

        yyjson_mut_val *scols = yyjson_mut_obj(doc);
        yyjson_mut_val *kcol = yyjson_mut_arr(doc);
        yyjson_mut_val *vcol = yyjson_mut_arr(doc);
        for (size_t i = 0U; i < count; i++) {
            yyjson_mut_arr_add_strcpy(doc, kcol, entries[i].key);
            if (entries[i].synth_kind == 1) {
                yyjson_mut_arr_add_bool(doc, vcol, true);
            } else if (entries[i].synth_kind == 2) {
                yyjson_mut_arr_add_bool(doc, vcol, false);
            } else if (entries[i].synth_kind == 3) {
                yyjson_mut_arr_add_strcpy(doc, vcol, sock_path ? sock_path : "");
            } else if (entries[i].synth_kind == 4) {
                yyjson_mut_arr_add_uint(doc, vcol, entries[i].synth_u64);
            } else {
                append_json_scalar_cell(doc, vcol, entries[i].val);
            }
        }
        yyjson_mut_obj_add_val(doc, scols, "key", kcol);
        yyjson_mut_obj_add_val(doc, scols, "value", vcol);
        yyjson_mut_obj_add_val(doc, stbl, "columns", scols);
        yyjson_mut_arr_append(tables, stbl);
        free(entries);
    }

    /* Typed child tables when present in the ping JSON */
    if (pobj && yyjson_is_obj(pobj)) {
        if (workers_arr) {
            append_daemon_workers_table(doc, tables, workers_arr);
        }
        static const char *const known_objs[4] = {
            "queues", "scheduler", "cache", "compute_dedup"
        };
        for (size_t i = 0U; i < 4U; i++) {
            yyjson_val *sub = yyjson_obj_get(pobj, known_objs[i]);
            if (sub && yyjson_is_obj(sub)) {
                append_daemon_kv_table(doc, tables, known_objs[i], sub);
            }
        }
        size_t ecap = yyjson_obj_size(pobj);
        if (ecap > 0U) {
            daemon_kv_t *extras = (daemon_kv_t *)calloc(ecap, sizeof(daemon_kv_t));
            if (extras) {
                size_t ecount = 0U;
                size_t idx = 0U, max = 0U;
                yyjson_val *k = NULL, *v = NULL;
                yyjson_obj_foreach(pobj, idx, max, k, v) {
                    if (!k || !yyjson_is_str(k) || !v || !yyjson_is_obj(v)) continue;
                    const char *ks = yyjson_get_str(k);
                    if (strcmp(ks, "queues") == 0 || strcmp(ks, "scheduler") == 0 ||
                        strcmp(ks, "cache") == 0 || strcmp(ks, "compute_dedup") == 0) {
                        continue;
                    }
                    if (ecount < ecap) {
                        extras[ecount].key = ks;
                        extras[ecount].val = v;
                        ecount++;
                    }
                }
                if (ecount > 1U) {
                    qsort(extras, ecount, sizeof(daemon_kv_t), cmp_daemon_kv);
                }
                for (size_t i = 0U; i < ecount; i++) {
                    append_daemon_kv_table(doc, tables, extras[i].key, extras[i].val);
                }
                free(extras);
            }
        }
    }

    yyjson_mut_obj_add_val(doc, root, "tables", tables);
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "error");

    if (text_mode) {
        write_tables_text(doc);
    } else {
        write_mut_doc_stdout(doc);
    }
    yyjson_mut_doc_free(doc);
}

/* Direct C99 fast-path for `frdc daemon status` and `frdc daemon stop`.
 * Returns >= 0 (process exit code) if handled locally, or -1 to fall back to engine. */
static int daemon_control_cli(
    const frdc_pack_t *pack,
    int argc,
    char **argv,
    int first_cmd_idx,
    int env_format_text,
    double t0_ms,
    int is_stop)
{
    if (first_cmd_idx < 1 || first_cmd_idx >= argc || !argv[first_cmd_idx]) {
        return -1;
    }

    const char *op_name = is_stop ? "daemon.stop" : "daemon.status";
    const char *subcmd = is_stop ? "stop" : "status";
    int cmd_end_idx = first_cmd_idx;
    int text_mode = env_format_text;

    if (strcmp(argv[first_cmd_idx], op_name) == 0) {
        cmd_end_idx = first_cmd_idx;
    } else if (strcmp(argv[first_cmd_idx], "daemon") == 0 &&
               first_cmd_idx + 1 < argc &&
               argv[first_cmd_idx + 1] &&
               strcmp(argv[first_cmd_idx + 1], subcmd) == 0) {
        cmd_end_idx = first_cmd_idx + 1;
    } else {
        return -1;
    }

    const char *sock_override = NULL;
    for (int i = 1; i < argc; i++) {
        if (i >= first_cmd_idx && i <= cmd_end_idx) continue;
        const char *tok = argv[i];
        if (!tok) continue;
        if (strncmp(tok, "--", 2) != 0) {
            return -1;
        }

        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));

        if (strcmp(flag, "--no-daemon") == 0) {
            if (inline_val) {
                int bv = 0;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
            }
            continue;
        } else if (strcmp(flag, "--socket") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    frdc_emit_error_envelope(
                        pack, op_name, "usage/missing-value", 2, 1,
                        "Flag '--socket' requires a value.", "--socket", NULL, NULL,
                        "Provide a socket path after --socket.", frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            sock_override = val;
        } else if (is_format_flag(flag)) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[160], hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    frdc_emit_error_envelope(
                        pack, op_name, "usage/missing-value", 2, 1,
                        msg, flag, NULL, NULL, hint, frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            char fl[32];
            str_trim_lower(val, fl, sizeof(fl));
            if (strcmp(fl, "text") == 0) {
                text_mode = 1;
            } else if (strcmp(fl, "json") == 0) {
                text_mode = 0;
            } else {
                return -1; /* Let Julia engine render other formats */
            }
        } else {
            return -1; /* Delegate unknown or slicing flags to engine */
        }
    }

    char sock_path[FRDC_PATH_MAX];
    if (frdc_resolve_socket_path(sock_override, sock_path, sizeof(sock_path)) != 0) {
        frdc_emit_error_envelope(
            pack, op_name, "env/daemon-unavailable", 6, 1,
            "Unable to resolve daemon socket path.", NULL, NULL, NULL,
            "Pass --socket <path> or check FRDC_SOCKET.", frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    static const uint8_t empty_obj[2] = { '{', '}' };
    frdc_ipc_frame_t reply;
    memset(&reply, 0, sizeof(reply));
    char err_buf[256];
    err_buf[0] = '\0';

    int rc = frdc_ipc_exchange(
        sock_path,
        NULL,
        0,
        is_stop ? (uint8_t)FRDIPC_MSG_SHUTDOWN : (uint8_t)FRDIPC_MSG_PING,
        0U,
        1U,
        empty_obj,
        2U,
        &reply,
        err_buf,
        sizeof(err_buf));

    if (!is_stop) {
        if (rc == 0 && reply.msg_type == FRDIPC_MSG_PONG &&
            reply.payload && reply.payload_len > 0U) {
            yyjson_doc *pdoc = yyjson_read((const char *)reply.payload, (size_t)reply.payload_len, 0);
            yyjson_val *pobj = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
            if (pobj && yyjson_is_obj(pobj)) {
                emit_daemon_lifecycle_envelope(
                    pack, "daemon.status", pobj, sock_path, 1, 0, 0, 0ULL,
                    text_mode, frdc_monotonic_ms() - t0_ms);
                yyjson_doc_free(pdoc);
                frdc_ipc_frame_free(&reply);
                return 0;
            }
            if (pdoc) yyjson_doc_free(pdoc);
        }
        frdc_ipc_frame_free(&reply);

        emit_daemon_lifecycle_envelope(
            pack, "daemon.status", NULL, sock_path, 0, 0, 0, 0ULL,
            text_mode, frdc_monotonic_ms() - t0_ms);
        return 0;
    }

    /* daemon.stop */
    if (rc == 0 && reply.msg_type == FRDIPC_MSG_PONG &&
        reply.payload && reply.payload_len > 0U) {
        yyjson_doc *pdoc = yyjson_read((const char *)reply.payload, (size_t)reply.payload_len, 0);
        yyjson_val *pobj = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
        if (pobj && yyjson_is_obj(pobj)) {
            size_t cap = yyjson_obj_size(pobj) + 1U;
            daemon_kv_t *entries = (daemon_kv_t *)calloc(cap, sizeof(daemon_kv_t));
            if (entries) {
                size_t count = 0;
                size_t idx = 0, max = 0;
                yyjson_val *k = NULL, *v = NULL;
                yyjson_obj_foreach(pobj, idx, max, k, v) {
                    if (!k || !yyjson_is_str(k)) continue;
                    const char *ks = yyjson_get_str(k);
                    int replaced = 0;
                    for (size_t j = 0; j < count; j++) {
                        if (strcmp(entries[j].key, ks) == 0) {
                            entries[j].val = v;
                            entries[j].synth_kind = 0;
                            replaced = 1;
                            break;
                        }
                    }
                    if (!replaced && count < cap) {
                        entries[count].key = ks;
                        entries[count].val = v;
                        entries[count].synth_kind = 0;
                        count++;
                    }
                }
                emit_kv_table_envelope(
                    pack, "daemon.stop", entries, count, sock_path,
                    text_mode, frdc_monotonic_ms() - t0_ms);
                free(entries);
                yyjson_doc_free(pdoc);
                frdc_ipc_frame_free(&reply);
                return 0;
            }
        }
        if (pdoc) yyjson_doc_free(pdoc);
        frdc_ipc_frame_free(&reply);
        frdc_emit_error_envelope(
            pack, "daemon.stop", "env/daemon-eof", 6, 1,
            "Daemon closed connection before sending a valid response.",
            NULL, NULL, NULL, NULL, frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    frdc_ipc_frame_free(&reply);
    if (strncmp(err_buf, "Unable to connect", 17) == 0) {
        char msg[FRDC_PATH_MAX + 64];
        snprintf(msg, sizeof(msg), "Could not connect to daemon at '%s'.", sock_path);
        frdc_emit_error_envelope(
            pack, "daemon.stop", "env/daemon-unavailable", 6, 1,
            msg, NULL, NULL, NULL,
            "Start the daemon via 'frdc daemon start' or pass --no-daemon.",
            frdc_monotonic_ms() - t0_ms);
    } else {
        frdc_emit_error_envelope(
            pack, "daemon.stop", "env/daemon-eof", 6, 1,
            err_buf[0] ? err_buf : "Daemon closed connection before sending a response.",
            NULL, NULL, NULL, NULL, frdc_monotonic_ms() - t0_ms);
    }
    return 6;
}

int frdc_daemon_status_cli(
    const frdc_pack_t *pack,
    int argc,
    char **argv,
    int first_cmd_idx,
    double t0_ms)
{
    return daemon_control_cli(pack, argc, argv, first_cmd_idx, 0, t0_ms, 0);
}

int frdc_daemon_stop_cli(
    const frdc_pack_t *pack,
    int argc,
    char **argv,
    int first_cmd_idx,
    double t0_ms)
{
    return daemon_control_cli(pack, argc, argv, first_cmd_idx, 0, t0_ms, 1);
}

static int parse_nonneg_int_local(const char *s, int *out) {
    if (!s || !out) return -1;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    if (*s == '\0' || !isdigit((unsigned char)*s)) return -1;
    char *endp = NULL;
    errno = 0;
    long v = strtol(s, &endp, 10);
    if (errno != 0 || !endp || endp == s) return -1;
    while (*endp == ' ' || *endp == '\t' || *endp == '\r' || *endp == '\n') endp++;
    if (*endp != '\0' || v < 0L || v > 86400000L) return -1;
    *out = (int)v;
    return 0;
}

static int frdc_daemon_start_cli(
    const frdc_pack_t *pack,
    const char *engine_path,
    int argc,
    char **argv,
    int first_cmd_idx,
    int env_format_text,
    double t0_ms)
{
    if (first_cmd_idx < 1 || first_cmd_idx >= argc || !argv[first_cmd_idx]) {
        return -1;
    }

    int cmd_end_idx = first_cmd_idx;
    if (strcmp(argv[first_cmd_idx], "daemon.start") == 0) {
        cmd_end_idx = first_cmd_idx;
    } else if (strcmp(argv[first_cmd_idx], "daemon") == 0 &&
               first_cmd_idx + 1 < argc &&
               argv[first_cmd_idx + 1] &&
               strcmp(argv[first_cmd_idx + 1], "start") == 0) {
        cmd_end_idx = first_cmd_idx + 1;
    } else {
        return -1;
    }

    const char *sock_override = NULL;
    int idle_seconds = -1;
    int soft_rss_mb = -1;
    int hard_rss_mb = -1;
    int foreground = 0;
    int text_mode = env_format_text;

    for (int i = 1; i < argc; i++) {
        if (i >= first_cmd_idx && i <= cmd_end_idx) continue;
        const char *tok = argv[i];
        if (!tok) continue;
        if (strncmp(tok, "--", 2) != 0) return -1;

        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));
        if (strcmp(flag, "--foreground") == 0) {
            if (inline_val) {
                int bv = 0;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
                foreground = bv;
            } else {
                foreground = 1;
            }
            continue;
        } else if (strcmp(flag, "--no-daemon") == 0) {
            if (inline_val) {
                int bv = 0;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
            }
            continue;
        } else if (strcmp(flag, "--socket") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    frdc_emit_error_envelope(
                        pack, "daemon.start", "usage/missing-value", 2, 1,
                        "Flag '--socket' requires a value.", "--socket", NULL, NULL,
                        "Provide a socket path after --socket.", frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            sock_override = val;
        } else if (strcmp(flag, "--idle-seconds") == 0 ||
                   strcmp(flag, "--soft-rss-mb") == 0 ||
                   strcmp(flag, "--hard-rss-mb") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[128];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires an integer value.", flag);
                    frdc_emit_error_envelope(
                        pack, "daemon.start", "usage/missing-value", 2, 1,
                        msg, flag, "non-negative integer", NULL,
                        "Provide a non-negative integer value.", frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            int parsed_v = 0;
            if (parse_nonneg_int_local(val, &parsed_v) != 0) {
                char msg[160];
                snprintf(msg, sizeof(msg), "Invalid integer value '%s' for '%s'.", val, flag);
                frdc_emit_error_envelope(
                    pack, "daemon.start", "usage/invalid-type", 2, 1,
                    msg, flag, "non-negative integer", val,
                    "Pass a non-negative integer value.", frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            if (strcmp(flag, "--idle-seconds") == 0) idle_seconds = parsed_v;
            else if (strcmp(flag, "--soft-rss-mb") == 0) soft_rss_mb = parsed_v;
            else hard_rss_mb = parsed_v;
        } else if (is_format_flag(flag)) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[160], hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    frdc_emit_error_envelope(
                        pack, "daemon.start", "usage/missing-value", 2, 1,
                        msg, flag, NULL, NULL, hint, frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            char fl[32];
            str_trim_lower(val, fl, sizeof(fl));
            if (strcmp(fl, "text") == 0) {
                text_mode = 1;
            } else if (strcmp(fl, "json") == 0) {
                text_mode = 0;
            } else {
                return -1;
            }
        } else {
            return -1;
        }
    }

    if (foreground) {
        return -1; /* Explicit foreground execution delegates to Julia serve_daemon */
    }

    char sock_path[FRDC_PATH_MAX];
    if (frdc_resolve_socket_path(sock_override, sock_path, sizeof(sock_path)) != 0) {
        frdc_emit_error_envelope(
            pack, "daemon.start", "env/daemon-unavailable", 6, 1,
            "Unable to resolve daemon socket path.", NULL, NULL, NULL,
            "Pass --socket <path> or check FRDC_SOCKET.", frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    static const uint8_t empty_obj[2] = { '{', '}' };
    frdc_ipc_frame_t ping_reply;
    memset(&ping_reply, 0, sizeof(ping_reply));
    char err_buf[256];
    err_buf[0] = '\0';

    /* Idempotent check: return existing live Overwatch/daemon without disturbing it */
    int live_rc = frdc_ipc_exchange(
        sock_path, NULL, 0,
        (uint8_t)FRDIPC_MSG_PING, 0U, 1U,
        empty_obj, 2U, &ping_reply, err_buf, sizeof(err_buf));
    if (live_rc == 0 && ping_reply.msg_type == FRDIPC_MSG_PONG &&
        ping_reply.payload && ping_reply.payload_len > 0U) {
        yyjson_doc *pdoc = yyjson_read((const char *)ping_reply.payload, (size_t)ping_reply.payload_len, 0);
        yyjson_val *pobj = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
        if (pobj && yyjson_is_obj(pobj)) {
            emit_daemon_lifecycle_envelope(
                pack, "daemon.start", pobj, sock_path, 1, 2, 0, 0ULL,
                text_mode, frdc_monotonic_ms() - t0_ms);
            yyjson_doc_free(pdoc);
            frdc_ipc_frame_free(&ping_reply);
            return 0;
        }
        if (pdoc) yyjson_doc_free(pdoc);
    }
    frdc_ipc_frame_free(&ping_reply);

    frdc_unlink_autostart_lock(sock_path);
    err_buf[0] = '\0';
    if (frdc_daemon_force_start(sock_path, engine_path, idle_seconds, soft_rss_mb, hard_rss_mb, err_buf, sizeof(err_buf)) != 0) {
        frdc_emit_error_envelope(
            pack, "daemon.start", "env/daemon-unavailable", 6, 1,
            err_buf[0] ? err_buf : "Failed to start detached Overwatch daemon.",
            NULL, NULL, NULL,
            "Verify FRDC_ENGINE / executable permissions and retry.", frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    memset(&ping_reply, 0, sizeof(ping_reply));
    err_buf[0] = '\0';
    int ping_rc = frdc_ipc_exchange(
        sock_path, NULL, 0,
        (uint8_t)FRDIPC_MSG_PING, 0U, 2U,
        empty_obj, 2U, &ping_reply, err_buf, sizeof(err_buf));

    yyjson_doc *pdoc = NULL;
    yyjson_val *pobj = NULL;
    if (ping_rc == 0 && ping_reply.msg_type == FRDIPC_MSG_PONG &&
        ping_reply.payload && ping_reply.payload_len > 0U) {
        pdoc = yyjson_read((const char *)ping_reply.payload, (size_t)ping_reply.payload_len, 0);
        pobj = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
        if (pobj && !yyjson_is_obj(pobj)) pobj = NULL;
    }

    emit_daemon_lifecycle_envelope(
        pack, "daemon.start", pobj, sock_path, 1, 1, 0, 0ULL,
        text_mode, frdc_monotonic_ms() - t0_ms);

    if (pdoc) yyjson_doc_free(pdoc);
    frdc_ipc_frame_free(&ping_reply);
    return 0;
}

static int daemon_restart_cli_impl(
    const frdc_pack_t *pack,
    const char *engine_path,
    int argc,
    char **argv,
    int first_cmd_idx,
    int env_format_text,
    double t0_ms)
{
    if (first_cmd_idx < 1 || first_cmd_idx >= argc || !argv[first_cmd_idx]) {
        return -1;
    }

    int cmd_end_idx = first_cmd_idx;
    if (strcmp(argv[first_cmd_idx], "daemon.restart") == 0) {
        cmd_end_idx = first_cmd_idx;
    } else if (strcmp(argv[first_cmd_idx], "daemon") == 0 &&
               first_cmd_idx + 1 < argc &&
               argv[first_cmd_idx + 1] &&
               strcmp(argv[first_cmd_idx + 1], "restart") == 0) {
        cmd_end_idx = first_cmd_idx + 1;
    } else {
        return -1;
    }

    const char *sock_override = NULL;
    int idle_seconds = -1;
    int soft_rss_mb = -1;
    int hard_rss_mb = -1;
    int text_mode = env_format_text;

    for (int i = 1; i < argc; i++) {
        if (i >= first_cmd_idx && i <= cmd_end_idx) continue;
        const char *tok = argv[i];
        if (!tok) continue;
        if (strncmp(tok, "--", 2) != 0) {
            return -1;
        }

        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));

        if (strcmp(flag, "--no-daemon") == 0) {
            if (inline_val) {
                int bv = 0;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
            }
            continue;
        } else if (strcmp(flag, "--socket") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    frdc_emit_error_envelope(
                        pack, "daemon.restart", "usage/missing-value", 2, 1,
                        "Flag '--socket' requires a value.", "--socket", NULL, NULL,
                        "Provide a socket path after --socket.", frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            sock_override = val;
        } else if (strcmp(flag, "--idle-seconds") == 0 ||
                   strcmp(flag, "--soft-rss-mb") == 0 ||
                   strcmp(flag, "--hard-rss-mb") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[128];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires an integer value.", flag);
                    frdc_emit_error_envelope(
                        pack, "daemon.restart", "usage/missing-value", 2, 1,
                        msg, flag, "non-negative integer", NULL,
                        "Provide a non-negative integer value.", frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            int parsed_v = 0;
            if (parse_nonneg_int_local(val, &parsed_v) != 0) {
                char msg[160];
                snprintf(msg, sizeof(msg), "Invalid integer value '%s' for '%s'.", val, flag);
                frdc_emit_error_envelope(
                    pack, "daemon.restart", "usage/invalid-type", 2, 1,
                    msg, flag, "non-negative integer", val,
                    "Pass a non-negative integer value.", frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            if (strcmp(flag, "--idle-seconds") == 0) idle_seconds = parsed_v;
            else if (strcmp(flag, "--soft-rss-mb") == 0) soft_rss_mb = parsed_v;
            else hard_rss_mb = parsed_v;
        } else if (is_format_flag(flag)) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[160], hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    frdc_emit_error_envelope(
                        pack, "daemon.restart", "usage/missing-value", 2, 1,
                        msg, flag, NULL, NULL, hint, frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            char fl[32];
            str_trim_lower(val, fl, sizeof(fl));
            if (strcmp(fl, "text") == 0) {
                text_mode = 1;
            } else if (strcmp(fl, "json") == 0) {
                text_mode = 0;
            } else {
                return -1;
            }
        } else {
            return -1;
        }
    }

    char sock_path[FRDC_PATH_MAX];
    if (frdc_resolve_socket_path(sock_override, sock_path, sizeof(sock_path)) != 0) {
        frdc_emit_error_envelope(
            pack, "daemon.restart", "env/daemon-unavailable", 6, 1,
            "Unable to resolve daemon socket path.", NULL, NULL, NULL,
            "Pass --socket <path> or check FRDC_SOCKET.", frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    static const uint8_t empty_obj[2] = { '{', '}' };
    frdc_ipc_frame_t stop_reply;
    memset(&stop_reply, 0, sizeof(stop_reply));
    char err_buf[256];
    err_buf[0] = '\0';

    uint64_t prev_pid = 0ULL;
    int had_prev = 0;
    int stop_rc = frdc_ipc_exchange(
        sock_path, NULL, 0,
        (uint8_t)FRDIPC_MSG_SHUTDOWN, 0U, 1U,
        empty_obj, 2U, &stop_reply, err_buf, sizeof(err_buf));
    if (stop_rc == 0) {
        had_prev = 1;
        if (stop_reply.payload && stop_reply.payload_len > 0U) {
            yyjson_doc *sdoc = yyjson_read((const char *)stop_reply.payload, (size_t)stop_reply.payload_len, 0);
            yyjson_val *sobj = sdoc ? yyjson_doc_get_root(sdoc) : NULL;
            yyjson_val *pv = (sobj && yyjson_is_obj(sobj)) ? yyjson_obj_get(sobj, "pid") : NULL;
            if (pv && yyjson_is_uint(pv)) prev_pid = yyjson_get_uint(pv);
            else if (pv && yyjson_is_sint(pv) && yyjson_get_sint(pv) > 0) prev_pid = (uint64_t)yyjson_get_sint(pv);
            if (sdoc) yyjson_doc_free(sdoc);
        }
    } else if (strncmp(err_buf, "Unable to connect", 17) != 0) {
        had_prev = 1;
    }
    frdc_ipc_frame_free(&stop_reply);

    if (had_prev) {
        if (frdc_daemon_wait_stopped(sock_path, prev_pid, 15000U) != 0) {
            char msg[FRDC_PATH_MAX + 96];
            snprintf(msg, sizeof(msg), "Timed out waiting for existing daemon at '%s' to stop.", sock_path);
            frdc_emit_error_envelope(
                pack, "daemon.restart", "env/daemon-unavailable", 6, 1,
                msg, NULL, NULL, NULL,
                "Check running processes or stop the daemon before retrying.", frdc_monotonic_ms() - t0_ms);
            return 6;
        }
    } else {
        frdc_unlink_autostart_lock(sock_path);
    }

    err_buf[0] = '\0';
    if (frdc_daemon_force_start(sock_path, engine_path, idle_seconds, soft_rss_mb, hard_rss_mb, err_buf, sizeof(err_buf)) != 0) {
        frdc_emit_error_envelope(
            pack, "daemon.restart", "env/daemon-unavailable", 6, 1,
            err_buf[0] ? err_buf : "Failed to start fresh resident daemon.",
            NULL, NULL, NULL,
            "Verify FRDC_ENGINE / executable permissions and retry.", frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    frdc_ipc_frame_t ping_reply;
    memset(&ping_reply, 0, sizeof(ping_reply));
    err_buf[0] = '\0';
    int ping_rc = frdc_ipc_exchange(
        sock_path, NULL, 0,
        (uint8_t)FRDIPC_MSG_PING, 0U, 2U,
        empty_obj, 2U, &ping_reply, err_buf, sizeof(err_buf));

    yyjson_doc *pdoc = NULL;
    yyjson_val *pobj = NULL;
    if (ping_rc == 0 && ping_reply.msg_type == FRDIPC_MSG_PONG &&
        ping_reply.payload && ping_reply.payload_len > 0U) {
        pdoc = yyjson_read((const char *)ping_reply.payload, (size_t)ping_reply.payload_len, 0);
        pobj = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
        if (pobj && !yyjson_is_obj(pobj)) pobj = NULL;
    }

    emit_daemon_lifecycle_envelope(
        pack, "daemon.restart", pobj, sock_path, 1, 0, 1, prev_pid,
        text_mode, frdc_monotonic_ms() - t0_ms);

    if (pdoc) yyjson_doc_free(pdoc);
    frdc_ipc_frame_free(&ping_reply);
    return 0;
}

int frdc_daemon_restart_cli(
    const frdc_pack_t *pack,
    const char *engine_path,
    int argc,
    char **argv,
    int first_cmd_idx,
    double t0_ms)
{
    return daemon_restart_cli_impl(pack, engine_path, argc, argv, first_cmd_idx, 0, t0_ms);
}

/* -------------------------------------------------------------------------
 * L0 C99 CLI fast-path for `frdc job submit|status|wait|result|cancel|list`
 * ------------------------------------------------------------------------- */

static void emit_job_kv_envelope(
    const frdc_pack_t *pack,
    const char *op,
    yyjson_val *pobj,
    const char *result_json_str,
    double elapsed_ms)
{
    size_t cap = (pobj && yyjson_is_obj(pobj)) ? (yyjson_obj_size(pobj) + 1U) : 1U;
    daemon_kv_t *entries = (daemon_kv_t *)calloc(cap, sizeof(daemon_kv_t));
    if (!entries) return;

    size_t count = 0U;
    if (pobj && yyjson_is_obj(pobj)) {
        size_t idx = 0U, max = 0U;
        yyjson_val *k = NULL, *v = NULL;
        yyjson_obj_foreach(pobj, idx, max, k, v) {
            if (!k || !yyjson_is_str(k)) continue;
            if (count < cap) {
                entries[count].key = yyjson_get_str(k);
                entries[count].val = v;
                entries[count].synth_kind = 0;
                count++;
            }
        }
    }
    if (count > 1U) {
        qsort(entries, count, sizeof(daemon_kv_t), cmp_daemon_kv);
    }

    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        free(entries);
        return;
    }

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "ok");
    yyjson_mut_obj_add_str(doc, root, "op", op ? op : "");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));

    yyjson_mut_val *tables = yyjson_mut_arr(doc);
    if (count > 0U) {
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

        yyjson_mut_obj_add_uint(doc, tbl, "nrows_total", (uint64_t)count);
        yyjson_mut_obj_add_uint(doc, tbl, "nrows_returned", (uint64_t)count);
        yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

        yyjson_mut_val *cols = yyjson_mut_obj(doc);
        yyjson_mut_val *kcol = yyjson_mut_arr(doc);
        yyjson_mut_val *vcol = yyjson_mut_arr(doc);

        for (size_t i = 0U; i < count; i++) {
            yyjson_mut_arr_add_strcpy(doc, kcol, entries[i].key);
            yyjson_val *v = entries[i].val;
            if (!v || yyjson_is_null(v)) {
                yyjson_mut_arr_add_null(doc, vcol);
            } else if (yyjson_is_bool(v)) {
                yyjson_mut_arr_add_bool(doc, vcol, yyjson_get_bool(v));
            } else if (yyjson_is_sint(v)) {
                yyjson_mut_arr_add_sint(doc, vcol, yyjson_get_sint(v));
            } else if (yyjson_is_uint(v)) {
                yyjson_mut_arr_add_uint(doc, vcol, yyjson_get_uint(v));
            } else if (yyjson_is_real(v)) {
                yyjson_mut_arr_add_real(doc, vcol, yyjson_get_real(v));
            } else if (yyjson_is_str(v)) {
                yyjson_mut_arr_add_strncpy(doc, vcol, yyjson_get_str(v), yyjson_get_len(v));
            } else {
                size_t slen = 0U;
                char *s = yyjson_val_write(v, 0, &slen);
                if (s) {
                    yyjson_mut_arr_add_strncpy(doc, vcol, s, slen);
                    free(s);
                } else {
                    yyjson_mut_arr_add_null(doc, vcol);
                }
            }
        }

        yyjson_mut_obj_add_val(doc, cols, "key", kcol);
        yyjson_mut_obj_add_val(doc, cols, "value", vcol);
        yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
        yyjson_mut_arr_append(tables, tbl);
    }

    yyjson_mut_val *reports = yyjson_mut_obj(doc);
    if (result_json_str && result_json_str[0] != '\0') {
        yyjson_mut_obj_add_strcpy(doc, reports, "json", result_json_str);
    }

    yyjson_mut_obj_add_val(doc, root, "tables", tables);
    yyjson_mut_obj_add_val(doc, root, "reports", reports);
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "error");

    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
    free(entries);
}

static void add_schema_col(yyjson_mut_doc *doc, yyjson_mut_val *schema, const char *name, const char *type) {
    yyjson_mut_val *c = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, c, "name", name);
    yyjson_mut_obj_add_str(doc, c, "type", type);
    yyjson_mut_arr_append(schema, c);
}

static void emit_job_table_envelope(
    const frdc_pack_t *pack,
    const char *op,
    yyjson_val *jobs_arr,
    int is_wait,
    int include_result,
    const char *wait_mode,
    int timed_out,
    double elapsed_ms)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "ok");
    yyjson_mut_obj_add_str(doc, root, "op", op ? op : "");

    yyjson_mut_val *meta = build_envelope_meta(doc, pack, elapsed_ms);
    if (is_wait) {
        yyjson_mut_obj_add_str(doc, meta, "wait_mode", (wait_mode && wait_mode[0]) ? wait_mode : "all");
        yyjson_mut_obj_add_bool(doc, meta, "timed_out", timed_out != 0);
    }
    yyjson_mut_obj_add_val(doc, root, "meta", meta);

    size_t nrows = (jobs_arr && yyjson_is_arr(jobs_arr)) ? yyjson_arr_size(jobs_arr) : 0U;

    yyjson_mut_val *tables = yyjson_mut_arr(doc);
    yyjson_mut_val *tbl = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, tbl, "name", "jobs");
    yyjson_mut_obj_add_str(doc, tbl, "layout", "columnar");

    yyjson_mut_val *schema = yyjson_mut_arr(doc);
    add_schema_col(doc, schema, "job_id", "string");
    add_schema_col(doc, schema, "state", "string");
    add_schema_col(doc, schema, "op", "string");
    add_schema_col(doc, schema, "agent_id", "string");
    add_schema_col(doc, schema, "lane", "int64");
    add_schema_col(doc, schema, "exit_code", "int64");
    add_schema_col(doc, schema, "error_code", "string");
    if (is_wait) {
        add_schema_col(doc, schema, "elapsed_ms", "int64");
        add_schema_col(doc, schema, "result_path", "string");
        if (include_result) {
            add_schema_col(doc, schema, "result", "string");
        }
    } else {
        add_schema_col(doc, schema, "created_ms", "int64");
        add_schema_col(doc, schema, "finished_ms", "int64");
    }
    yyjson_mut_obj_add_val(doc, tbl, "schema", schema);
    yyjson_mut_obj_add_uint(doc, tbl, "nrows_total", (uint64_t)nrows);
    yyjson_mut_obj_add_uint(doc, tbl, "nrows_returned", (uint64_t)nrows);
    yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

    yyjson_mut_val *cols = yyjson_mut_obj(doc);
    yyjson_mut_val *c_jid = yyjson_mut_arr(doc);
    yyjson_mut_val *c_st  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_op  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_ag  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_ln  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_ec  = yyjson_mut_arr(doc);
    yyjson_mut_val *c_err = yyjson_mut_arr(doc);
    yyjson_mut_val *c_a   = yyjson_mut_arr(doc);
    yyjson_mut_val *c_b   = yyjson_mut_arr(doc);
    yyjson_mut_val *c_res = (is_wait && include_result) ? yyjson_mut_arr(doc) : NULL;

    if (jobs_arr && yyjson_is_arr(jobs_arr)) {
        size_t idx = 0U, max = 0U;
        yyjson_val *item = NULL;
        yyjson_arr_foreach(jobs_arr, idx, max, item) {
            if (!item || !yyjson_is_obj(item)) continue;
            yyjson_val *v;
            v = yyjson_obj_get(item, "job_id");
            yyjson_mut_arr_add_str(doc, c_jid, (v && yyjson_is_str(v)) ? yyjson_get_str(v) : "");
            v = yyjson_obj_get(item, "state");
            yyjson_mut_arr_add_str(doc, c_st, (v && yyjson_is_str(v)) ? yyjson_get_str(v) : "");
            v = yyjson_obj_get(item, "op");
            yyjson_mut_arr_add_str(doc, c_op, (v && yyjson_is_str(v)) ? yyjson_get_str(v) : "");
            v = yyjson_obj_get(item, "agent_id");
            yyjson_mut_arr_add_str(doc, c_ag, (v && yyjson_is_str(v)) ? yyjson_get_str(v) : "");
            v = yyjson_obj_get(item, "lane");
            yyjson_mut_arr_add_sint(doc, c_ln, (v && yyjson_is_int(v)) ? yyjson_get_sint(v) : 0);
            v = yyjson_obj_get(item, "exit_code");
            yyjson_mut_arr_add_sint(doc, c_ec, (v && yyjson_is_int(v)) ? yyjson_get_sint(v) : 0);
            v = yyjson_obj_get(item, "error_code");
            yyjson_mut_arr_add_str(doc, c_err, (v && yyjson_is_str(v)) ? yyjson_get_str(v) : "");

            if (is_wait) {
                v = yyjson_obj_get(item, "elapsed_ms");
                yyjson_mut_arr_add_uint(doc, c_a, (v && yyjson_is_uint(v)) ? yyjson_get_uint(v) : 0ULL);
                v = yyjson_obj_get(item, "result_path");
                yyjson_mut_arr_add_str(doc, c_b, (v && yyjson_is_str(v)) ? yyjson_get_str(v) : "");
                if (c_res) {
                    v = yyjson_obj_get(item, "result");
                    if (!v || yyjson_is_null(v)) {
                        yyjson_mut_arr_add_null(doc, c_res);
                    } else if (yyjson_is_str(v)) {
                        yyjson_mut_arr_add_strncpy(doc, c_res, yyjson_get_str(v), yyjson_get_len(v));
                    } else {
                        size_t slen = 0U;
                        char *s = yyjson_val_write(v, 0, &slen);
                        if (s) {
                            yyjson_mut_arr_add_strncpy(doc, c_res, s, slen);
                            free(s);
                        } else {
                            yyjson_mut_arr_add_null(doc, c_res);
                        }
                    }
                }
            } else {
                v = yyjson_obj_get(item, "created_ms");
                yyjson_mut_arr_add_uint(doc, c_a, (v && yyjson_is_uint(v)) ? yyjson_get_uint(v) : 0ULL);
                v = yyjson_obj_get(item, "finished_ms");
                yyjson_mut_arr_add_uint(doc, c_b, (v && yyjson_is_uint(v)) ? yyjson_get_uint(v) : 0ULL);
            }
        }
    }

    yyjson_mut_obj_add_val(doc, cols, "job_id", c_jid);
    yyjson_mut_obj_add_val(doc, cols, "state", c_st);
    yyjson_mut_obj_add_val(doc, cols, "op", c_op);
    yyjson_mut_obj_add_val(doc, cols, "agent_id", c_ag);
    yyjson_mut_obj_add_val(doc, cols, "lane", c_ln);
    yyjson_mut_obj_add_val(doc, cols, "exit_code", c_ec);
    yyjson_mut_obj_add_val(doc, cols, "error_code", c_err);
    if (is_wait) {
        yyjson_mut_obj_add_val(doc, cols, "elapsed_ms", c_a);
        yyjson_mut_obj_add_val(doc, cols, "result_path", c_b);
        if (c_res) yyjson_mut_obj_add_val(doc, cols, "result", c_res);
    } else {
        yyjson_mut_obj_add_val(doc, cols, "created_ms", c_a);
        yyjson_mut_obj_add_val(doc, cols, "finished_ms", c_b);
    }
    yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
    yyjson_mut_arr_append(tables, tbl);

    yyjson_mut_val *warns = yyjson_mut_arr(doc);
    if (is_wait && timed_out) {
        yyjson_mut_arr_add_str(doc, warns, "Wait timed out before all jobs reached a terminal state.");
    }

    yyjson_mut_obj_add_val(doc, root, "tables", tables);
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", warns);
    yyjson_mut_obj_add_null(doc, root, "error");

    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

static int parse_i64_local(const char *s, int64_t *out) {
    if (!s || !out || s[0] == '\0') return 0;
    char *endp = NULL;
    errno = 0;
    long long v = strtoll(s, &endp, 10);
    if (errno != 0 || !endp || endp == s || *endp != '\0') return 0;
    *out = (int64_t)v;
    return 1;
}

static void append_csv_job_ids(yyjson_mut_doc *doc, yyjson_mut_val *arr, const char *raw, size_t *count_out) {
    if (!raw || raw[0] == '\0') return;
    const char *cur = raw;
    for (;;) {
        const char *comma = strchr(cur, ',');
        size_t len = comma ? (size_t)(comma - cur) : strlen(cur);
        while (len > 0U && (*cur == ' ' || *cur == '\t')) { cur++; len--; }
        while (len > 0U && (cur[len - 1U] == ' ' || cur[len - 1U] == '\t')) len--;
        if (len > 0U) {
            yyjson_mut_arr_add_strncpy(doc, arr, cur, len);
            if (count_out) (*count_out)++;
        }
        if (!comma) break;
        cur = comma + 1;
    }
}

static const char *job_take_val(
    const frdc_pack_t *pack,
    const char *op_name,
    const char *flag,
    const char *inline_val,
    int argc,
    char **argv,
    int *idx_io,
    int first_cmd_idx,
    double t0_ms)
{
    if (inline_val) return inline_val;
    int nxt = *idx_io + 1;
    if (nxt >= argc || nxt == first_cmd_idx || !argv[nxt] ||
        strncmp(argv[nxt], "--", 2) == 0) {
        char msg[160], hint[160];
        snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
        snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
        frdc_emit_error_envelope(
            pack, op_name, "usage/missing-value", 2, 1,
            msg, flag, NULL,
            (nxt < argc && argv[nxt] && strncmp(argv[nxt], "--", 2) == 0) ? argv[nxt] : NULL,
            hint, frdc_monotonic_ms() - t0_ms);
        return NULL;
    }
    *idx_io = nxt;
    return argv[nxt];
}

static int job_status_is_valid(const char *s) {
    if (!s || s[0] == '\0') return 0;
    return strcmp(s, "queued") == 0 ||
           strcmp(s, "running") == 0 ||
           strcmp(s, "succeeded") == 0 ||
           strcmp(s, "failed") == 0 ||
           strcmp(s, "cancelled") == 0;
}

/* L0 C99 CLI fast-path for `frdc job <action>` and `frdc job.<action>`.
 * Returns >= 0 (process exit code) if handled locally, or -1 to fall back to engine. */
static int handle_job_cli(
    const frdc_pack_t *pack,
    const char *engine_path,
    int argc,
    char **argv,
    int first_cmd_idx,
    int saw_no_daemon,
    double t0_ms)
{
    if (first_cmd_idx < 1 || first_cmd_idx >= argc || !argv[first_cmd_idx]) return -1;

    const char *cmd = argv[first_cmd_idx];
    const char *action = NULL;
    int cmd_end_idx = first_cmd_idx;

    if (strncmp(cmd, "job.", 4) == 0) {
        action = cmd + 4;
        cmd_end_idx = first_cmd_idx;
    } else if (strcmp(cmd, "job") == 0 && first_cmd_idx + 1 < argc && argv[first_cmd_idx + 1]) {
        action = argv[first_cmd_idx + 1];
        cmd_end_idx = first_cmd_idx + 1;
    } else {
        return -1;
    }

    if (strcmp(action, "submit") != 0 && strcmp(action, "status") != 0 &&
        strcmp(action, "wait") != 0 && strcmp(action, "result") != 0 &&
        strcmp(action, "cancel") != 0 && strcmp(action, "list") != 0) {
        return -1;
    }

    char op_name[32];
    snprintf(op_name, sizeof(op_name), "job.%s", action);

    const char *sock_override = NULL;
    const char *agent_id_arg = NULL;
    const char *target_job_id = NULL;
    const char *submit_op = NULL;
    const char *submit_params = NULL;
    const char *submit_save = NULL;
    const char *list_status = NULL;
    const char *cancel_reason = "cancelled";
    int list_limit = 100;
    int wait_mode_any = 0;
    int wait_emit_result = 0;
    int64_t wait_timeout_ms = 30000;
    int has_budget_wall = 0;
    int64_t budget_wall_ms = 0;
    int has_budget_ram = 0;
    int64_t budget_ram_mb = 0;
    int submit_argv_start = -1;

    yyjson_mut_doc *qdoc = yyjson_mut_doc_new(NULL);
    if (!qdoc) return 6;
    yyjson_mut_val *qroot = yyjson_mut_obj(qdoc);
    yyjson_mut_doc_set_root(qdoc, qroot);
    yyjson_mut_val *wait_ids_arr = yyjson_mut_arr(qdoc);
    size_t wait_ids_count = 0U;

    for (int i = 1; i < argc; i++) {
        if (i >= first_cmd_idx && i <= cmd_end_idx) continue;
        const char *tok = argv[i];
        if (!tok) continue;

        if (strcmp(action, "submit") == 0 && i > cmd_end_idx) {
            if (strcmp(tok, "--") == 0) {
                submit_argv_start = i + 1;
                break;
            }
            if (strncmp(tok, "--", 2) != 0) {
                submit_argv_start = i;
                break;
            }
        }

        if (strncmp(tok, "--", 2) != 0) {
            if (strcmp(action, "wait") == 0) {
                append_csv_job_ids(qdoc, wait_ids_arr, tok, &wait_ids_count);
                continue;
            }
            if ((strcmp(action, "status") == 0 || strcmp(action, "result") == 0 ||
                 strcmp(action, "cancel") == 0) && !target_job_id) {
                target_job_id = tok;
                continue;
            }
            yyjson_mut_doc_free(qdoc);
            return -1;
        }

        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));

        if (strcmp(flag, "--no-daemon") == 0) {
            continue;
        } else if (is_format_flag(flag)) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            char fl[32];
            str_trim_lower(val, fl, sizeof(fl));
            if (strcmp(fl, "json") != 0) {
                yyjson_mut_doc_free(qdoc);
                return -1;
            }
        } else if (strcmp(flag, "--socket") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            sock_override = val;
        } else if (is_agent_id_flag(flag)) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            agent_id_arg = val;
        } else if (strcmp(flag, "--job-id") == 0 || strcmp(flag, "--id") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            if (strcmp(action, "wait") == 0) {
                append_csv_job_ids(qdoc, wait_ids_arr, val, &wait_ids_count);
            } else {
                target_job_id = val;
            }
        } else if (strcmp(flag, "--job-ids") == 0 && strcmp(action, "wait") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            append_csv_job_ids(qdoc, wait_ids_arr, val, &wait_ids_count);
        } else if (strcmp(flag, "--all") == 0 && strcmp(action, "wait") == 0) {
            wait_mode_any = 0;
        } else if (strcmp(flag, "--any") == 0 && strcmp(action, "wait") == 0) {
            wait_mode_any = 1;
        } else if (strcmp(flag, "--mode") == 0 && strcmp(action, "wait") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            char ml[16];
            str_trim_lower(val, ml, sizeof(ml));
            if (strcmp(ml, "any") == 0) wait_mode_any = 1;
            else if (strcmp(ml, "all") == 0) wait_mode_any = 0;
            else {
                yyjson_mut_doc_free(qdoc);
                frdc_emit_error_envelope(
                    pack, op_name, "usage/invalid-choice", 2, 1,
                    "Invalid wait mode; expected 'all' or 'any'.", "mode", "all, any", val,
                    "Use --all, --any, --mode all, or --mode any.", frdc_monotonic_ms() - t0_ms);
                return 2;
            }
        } else if (strcmp(flag, "--timeout-ms") == 0 && strcmp(action, "wait") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            if (!parse_i64_local(val, &wait_timeout_ms) || wait_timeout_ms < 0) {
                yyjson_mut_doc_free(qdoc);
                frdc_emit_error_envelope(
                    pack, op_name, "usage/invalid-type", 2, 1,
                    "Invalid --timeout-ms value; expected integer >= 0.", "timeout_ms", "int >= 0", val,
                    "Pass a non-negative integer in milliseconds.", frdc_monotonic_ms() - t0_ms);
                return 2;
            }
        } else if (strcmp(flag, "--emit-result") == 0 && strcmp(action, "wait") == 0) {
            if (inline_val) {
                int bv = 1;
                if (parse_bool_str_local(inline_val, &bv) == 0) wait_emit_result = bv;
            } else if (i + 1 < argc && argv[i + 1]) {
                int bv = 1;
                if (parse_bool_str_local(argv[i + 1], &bv) == 0) {
                    wait_emit_result = bv;
                    i++;
                } else {
                    wait_emit_result = 1;
                }
            } else {
                wait_emit_result = 1;
            }
        } else if (strcmp(flag, "--no-emit-result") == 0 && strcmp(action, "wait") == 0) {
            wait_emit_result = 0;
        } else if ((strcmp(flag, "--status") == 0 || strcmp(flag, "--state") == 0) &&
                   strcmp(action, "list") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            if (!job_status_is_valid(val)) {
                char msg[192];
                snprintf(msg, sizeof(msg),
                         "Invalid value '%.64s' for parameter 'status' (--status) in 'job.list'.", val);
                yyjson_mut_doc_free(qdoc);
                frdc_emit_error_envelope(
                    pack, op_name, "usage/invalid-choice", 2, 1,
                    msg, "status", "queued, running, succeeded, failed, cancelled", val,
                    "Allowed values: queued, running, succeeded, failed, cancelled.",
                    frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            list_status = val;
        } else if (strcmp(flag, "--limit") == 0 && strcmp(action, "list") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            int64_t lv = 100;
            if (!parse_i64_local(val, &lv) || lv <= 0) {
                yyjson_mut_doc_free(qdoc);
                frdc_emit_error_envelope(
                    pack, op_name, "usage/invalid-type", 2, 1,
                    "Invalid --limit value; expected integer > 0.", "limit", "int > 0", val,
                    "Pass a positive integer for --limit.", frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            list_limit = (int)lv;
        } else if (strcmp(flag, "--reason") == 0 && strcmp(action, "cancel") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            cancel_reason = val;
        } else if (strcmp(flag, "--op") == 0 && strcmp(action, "submit") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            submit_op = val;
        } else if (strcmp(flag, "--params") == 0 && strcmp(action, "submit") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            if (val[0] == '@') {
                yyjson_mut_doc_free(qdoc);
                return -1; /* Delegate @file.json confinement & parsing to Julia engine */
            }
            submit_params = val;
        } else if (strcmp(flag, "--save") == 0 && strcmp(action, "submit") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            submit_save = val;
        } else if (strcmp(flag, "--budget-wall-ms") == 0 && strcmp(action, "submit") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            if (!parse_i64_local(val, &budget_wall_ms) || budget_wall_ms <= 0) {
                yyjson_mut_doc_free(qdoc);
                frdc_emit_error_envelope(
                    pack, op_name, "usage/invalid-type", 2, 1,
                    "Invalid --budget-wall-ms value; expected integer > 0.", "budget_wall_ms", "int > 0", val,
                    "Pass a positive integer in milliseconds for --budget-wall-ms.",
                    frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            has_budget_wall = 1;
        } else if (strcmp(flag, "--budget-ram-mb") == 0 && strcmp(action, "submit") == 0) {
            const char *val = job_take_val(pack, op_name, flag, inline_val, argc, argv, &i, first_cmd_idx, t0_ms);
            if (!val) {
                yyjson_mut_doc_free(qdoc);
                return 2;
            }
            if (!parse_i64_local(val, &budget_ram_mb) || budget_ram_mb <= 0) {
                yyjson_mut_doc_free(qdoc);
                frdc_emit_error_envelope(
                    pack, op_name, "usage/invalid-type", 2, 1,
                    "Invalid --budget-ram-mb value; expected integer > 0.", "budget_ram_mb", "int > 0", val,
                    "Pass a positive integer in MiB for --budget-ram-mb.",
                    frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            has_budget_ram = 1;
        } else {
            yyjson_mut_doc_free(qdoc);
            return -1;
        }
    }

    yyjson_mut_obj_add_str(qdoc, qroot, "action", action);

    if (strcmp(action, "submit") == 0) {
        if (submit_argv_start > 0 && submit_argv_start < argc) {
            yyjson_mut_val *sargv = yyjson_mut_arr(qdoc);
            for (int k = submit_argv_start; k < argc; k++) {
                yyjson_mut_arr_add_str(qdoc, sargv, argv[k] ? argv[k] : "");
            }
            yyjson_mut_obj_add_val(qdoc, qroot, "argv", sargv);
        } else if (submit_op && submit_op[0] != '\0') {
            yyjson_mut_obj_add_str(qdoc, qroot, "op", submit_op);
            if (submit_params && submit_params[0] != '\0') {
                yyjson_doc *pdoc = yyjson_read(submit_params, strlen(submit_params), 0);
                yyjson_val *proot = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
                if (proot && yyjson_is_obj(proot)) {
                    yyjson_mut_val *cp = yyjson_val_mut_copy(qdoc, proot);
                    if (cp) yyjson_mut_obj_add_val(qdoc, qroot, "params", cp);
                } else {
                    yyjson_mut_obj_add_str(qdoc, qroot, "params", submit_params);
                }
                if (pdoc) yyjson_doc_free(pdoc);
            }
            if (submit_save && submit_save[0] != '\0') {
                yyjson_mut_obj_add_str(qdoc, qroot, "save", submit_save);
            }
        } else {
            yyjson_mut_doc_free(qdoc);
            frdc_emit_error_envelope(
                pack, op_name, "usage/missing-required", 2, 1,
                "job submit requires a command (e.g. 'frdc job submit -- <cmd> ...' or '--op <op_id>').",
                "op", "command argv or --op", NULL,
                "Pass target command tokens after 'frdc job submit' or supply --op <op_id>.",
                frdc_monotonic_ms() - t0_ms);
            return 2;
        }

        char cwd_buf[FRDC_PATH_MAX];
        cwd_buf[0] = '\0';
#ifdef _WIN32
        (void)_getcwd(cwd_buf, (int)sizeof(cwd_buf));
#else
        if (!getcwd(cwd_buf, sizeof(cwd_buf))) cwd_buf[0] = '\0';
#endif
        if (cwd_buf[0] != '\0') yyjson_mut_obj_add_strcpy(qdoc, qroot, "cwd", cwd_buf);
        const char *droot = getenv("FRDC_DATA_ROOT");
        if (droot && droot[0] != '\0') yyjson_mut_obj_add_str(qdoc, qroot, "data_root", droot);
        const char *eff_ag = agent_id_arg ? agent_id_arg : getenv("FRDC_AGENT_ID");
        if (eff_ag && eff_ag[0] != '\0') yyjson_mut_obj_add_str(qdoc, qroot, "agent_id", eff_ag);
        if (has_budget_wall) yyjson_mut_obj_add_sint(qdoc, qroot, "budget_wall_ms", budget_wall_ms);
        if (has_budget_ram) yyjson_mut_obj_add_sint(qdoc, qroot, "budget_ram_mb", budget_ram_mb);
    } else if (strcmp(action, "status") == 0 || strcmp(action, "result") == 0 ||
               strcmp(action, "cancel") == 0) {
        if (!target_job_id || target_job_id[0] == '\0') {
            yyjson_mut_doc_free(qdoc);
            frdc_emit_error_envelope(
                pack, op_name, "usage/missing-required", 2, 1,
                "Missing required job_id.", "job_id", "job_<hex>_<seq>", NULL,
                "Pass a job ID as positional argument or via --job-id <id>.",
                frdc_monotonic_ms() - t0_ms);
            return 2;
        }
        yyjson_mut_obj_add_str(qdoc, qroot, "job_id", target_job_id);
        if (strcmp(action, "cancel") == 0 && cancel_reason) {
            yyjson_mut_obj_add_str(qdoc, qroot, "reason", cancel_reason);
        }
    } else if (strcmp(action, "list") == 0) {
        if (list_status && list_status[0] != '\0') {
            yyjson_mut_obj_add_str(qdoc, qroot, "status", list_status);
        }
        if (agent_id_arg && agent_id_arg[0] != '\0') {
            yyjson_mut_obj_add_str(qdoc, qroot, "agent_id", agent_id_arg);
        }
        yyjson_mut_obj_add_int(qdoc, qroot, "limit", list_limit);
    } else if (strcmp(action, "wait") == 0) {
        if (wait_ids_count == 0U) {
            yyjson_mut_doc_free(qdoc);
            frdc_emit_error_envelope(
                pack, op_name, "usage/missing-required", 2, 1,
                "job wait requires at least one job ID.", "job_ids", "job_<hex>_<seq>", NULL,
                "Pass one or more job IDs: 'frdc job wait <id1> [<id2> ...] [--all|--any]'.",
                frdc_monotonic_ms() - t0_ms);
            return 2;
        }
        yyjson_mut_obj_add_val(qdoc, qroot, "job_ids", wait_ids_arr);
        yyjson_mut_obj_add_str(qdoc, qroot, "mode", wait_mode_any ? "any" : "all");
        yyjson_mut_obj_add_sint(qdoc, qroot, "timeout_ms", wait_timeout_ms);
        yyjson_mut_obj_add_bool(qdoc, qroot, "emit_result", wait_emit_result != 0);
    }

    size_t qlen = 0U;
    char *qjson = yyjson_mut_write(qdoc, 0, &qlen);
    yyjson_mut_doc_free(qdoc);
    if (!qjson || qlen > (size_t)FRDIPC_MAX_PAYLOAD) {
        free(qjson);
        return 6;
    }

    char sock_path[FRDC_PATH_MAX];
    if (frdc_resolve_socket_path(sock_override, sock_path, sizeof(sock_path)) != 0) {
        free(qjson);
        frdc_emit_error_envelope(
            pack, op_name, "env/overwatch-required", 6, 1,
            "Unable to resolve Overwatch socket path.", NULL, NULL, NULL,
            "Pass --socket <path> or check FRDC_SOCKET.", frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    frdc_ipc_frame_t reply;
    memset(&reply, 0, sizeof(reply));
    char err_buf[256];
    err_buf[0] = '\0';
    int allow_auto = (strcmp(action, "submit") == 0 && frdc_daemon_enabled(saw_no_daemon)) ? 1 : 0;

    int rc = frdc_ipc_exchange(
        sock_path,
        allow_auto ? engine_path : NULL,
        allow_auto,
        FRDIPC_MSG_JOB_QUERY,
        0U,
        1U,
        (const uint8_t *)qjson,
        (uint32_t)qlen,
        &reply,
        err_buf,
        sizeof(err_buf));
    free(qjson);

    if (rc != 0 ||
        (reply.msg_type != FRDIPC_MSG_JOB_ACCEPTED &&
         reply.msg_type != FRDIPC_MSG_JOB_STATE &&
         reply.msg_type != FRDIPC_MSG_REJECTED) ||
        !reply.payload || reply.payload_len == 0U) {
        frdc_ipc_frame_free(&reply);
        char msg[FRDC_PATH_MAX + 96];
        snprintf(msg, sizeof(msg),
                 "Overwatch async job broker is unavailable at '%s'.", sock_path);
        frdc_emit_error_envelope(
            pack, op_name, "env/overwatch-required", 6, 1,
            msg, NULL, NULL, NULL,
            "Start Overwatch or point --socket / FRDC_SOCKET to a live Overwatch broker.",
            frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    yyjson_doc *rdoc = yyjson_read((const char *)reply.payload, (size_t)reply.payload_len, 0);
    yyjson_val *rroot = rdoc ? yyjson_doc_get_root(rdoc) : NULL;
    if (!rroot || !yyjson_is_obj(rroot)) {
        if (rdoc) yyjson_doc_free(rdoc);
        frdc_ipc_frame_free(&reply);
        frdc_emit_error_envelope(
            pack, op_name, "env/daemon-eof", 6, 1,
            "Overwatch returned an invalid job response.", NULL, NULL, NULL, NULL,
            frdc_monotonic_ms() - t0_ms);
        return 6;
    }

    if (reply.msg_type == FRDIPC_MSG_REJECTED) {
        yyjson_val *vc = yyjson_obj_get(rroot, "code");
        yyjson_val *vm = yyjson_obj_get(rroot, "message");
        yyjson_val *vh = yyjson_obj_get(rroot, "fix_hint");
        yyjson_val *vr = yyjson_obj_get(rroot, "retryable");
        yyjson_val *ve = yyjson_obj_get(rroot, "exit_code");
        int ec = (ve && yyjson_is_int(ve) && yyjson_get_int(ve) > 0) ? yyjson_get_int(ve) : 6;
        frdc_emit_error_envelope(
            pack, op_name,
            (vc && yyjson_is_str(vc)) ? yyjson_get_str(vc) : "env/queue-full",
            ec,
            (vr && yyjson_is_bool(vr)) ? (yyjson_get_bool(vr) ? 1 : 0) : 1,
            (vm && yyjson_is_str(vm)) ? yyjson_get_str(vm) : "Async job request rejected.",
            NULL, NULL, NULL,
            (vh && yyjson_is_str(vh)) ? yyjson_get_str(vh) : NULL,
            frdc_monotonic_ms() - t0_ms);
        yyjson_doc_free(rdoc);
        frdc_ipc_frame_free(&reply);
        return ec;
    }

    yyjson_val *vok = yyjson_obj_get(rroot, "ok");
    if (vok && yyjson_is_bool(vok) && !yyjson_get_bool(vok)) {
        yyjson_val *vc = yyjson_obj_get(rroot, "error_code");
        yyjson_val *vm = yyjson_obj_get(rroot, "message");
        yyjson_val *vr = yyjson_obj_get(rroot, "retryable");
        yyjson_val *ve = yyjson_obj_get(rroot, "exit_code");
        int ec = (ve && yyjson_is_int(ve) && yyjson_get_int(ve) > 0) ? yyjson_get_int(ve) : 6;
        frdc_emit_error_envelope(
            pack, op_name,
            (vc && yyjson_is_str(vc)) ? yyjson_get_str(vc) : "env/job-failed",
            ec,
            (vr && yyjson_is_bool(vr)) ? (yyjson_get_bool(vr) ? 1 : 0) : 0,
            (vm && yyjson_is_str(vm)) ? yyjson_get_str(vm) : "Job query failed.",
            NULL, NULL, NULL, NULL, frdc_monotonic_ms() - t0_ms);
        yyjson_doc_free(rdoc);
        frdc_ipc_frame_free(&reply);
        return ec;
    }

    if (strcmp(action, "list") == 0) {
        emit_job_table_envelope(
            pack, op_name, yyjson_obj_get(rroot, "jobs"), 0, 0, NULL, 0,
            frdc_monotonic_ms() - t0_ms);
    } else if (strcmp(action, "wait") == 0) {
        yyjson_val *vm = yyjson_obj_get(rroot, "mode");
        yyjson_val *vt = yyjson_obj_get(rroot, "timed_out");
        emit_job_table_envelope(
            pack, op_name, yyjson_obj_get(rroot, "jobs"), 1, wait_emit_result,
            (vm && yyjson_is_str(vm)) ? yyjson_get_str(vm) : (wait_mode_any ? "any" : "all"),
            (vt && yyjson_is_bool(vt) && yyjson_get_bool(vt)) ? 1 : 0,
            frdc_monotonic_ms() - t0_ms);
    } else if (strcmp(action, "result") == 0) {
        char *res_str = NULL;
        yyjson_val *vr = yyjson_obj_get(rroot, "result");
        if (vr && !yyjson_is_null(vr)) {
            if (yyjson_is_str(vr)) {
                size_t rl = yyjson_get_len(vr);
                res_str = (char *)malloc(rl + 1U);
                if (res_str) {
                    memcpy(res_str, yyjson_get_str(vr), rl);
                    res_str[rl] = '\0';
                }
            } else {
                res_str = yyjson_val_write(vr, 0, NULL);
            }
        }
        emit_job_kv_envelope(pack, op_name, rroot, res_str, frdc_monotonic_ms() - t0_ms);
        free(res_str);
    } else {
        emit_job_kv_envelope(pack, op_name, rroot, NULL, frdc_monotonic_ms() - t0_ms);
    }

    yyjson_doc_free(rdoc);
    frdc_ipc_frame_free(&reply);
    return 0;
}

/* -------------------------------------------------------------------------
 * Zero-Julia C99 fast-path for `frdc skill print` & `frdc skill install`
 * ------------------------------------------------------------------------- */

static int skill_path_join(char *out, size_t cap, const char *a, const char *b) {
    if (!out || cap < 2U || !a || !b) return -1;
#ifdef _WIN32
    const char sep = '\\';
#else
    const char sep = '/';
#endif
    size_t alen = strlen(a);
    size_t blen = strlen(b);
    while (alen > 1U && (a[alen - 1U] == '/' || a[alen - 1U] == '\\')) {
#ifdef _WIN32
        if (alen == 3U && isalpha((unsigned char)a[0]) && a[1] == ':') break;
#endif
        alen--;
    }
    while (blen > 0U && (b[0] == '/' || b[0] == '\\')) {
        b++;
        blen--;
    }
    int need_sep = (alen > 0U && blen > 0U && a[alen - 1U] != '/' && a[alen - 1U] != '\\') ? 1 : 0;
    if (alen + (size_t)need_sep + blen + 1U > cap) return -1;
    if (alen > 0U) memcpy(out, a, alen);
    size_t pos = alen;
    if (need_sep) out[pos++] = sep;
    for (size_t i = 0U; i < blen; i++) {
#ifdef _WIN32
        out[pos++] = (b[i] == '/') ? '\\' : b[i];
#else
        out[pos++] = b[i];
#endif
    }
    out[pos] = '\0';
    return 0;
}

static int skill_rel_path_safe(const char *rel) {
    if (!rel || rel[0] == '\0') return 0;
    if (rel[0] == '/' || rel[0] == '\\') return 0;
    const char *p = rel;
    while (*p != '\0') {
        const char *seg_start = p;
        while (*p != '\0' && *p != '/') {
            if (*p == '\\' || *p == ':') return 0;
            p++;
        }
        size_t slen = (size_t)(p - seg_start);
        if (slen == 0U) return 0;
        if (slen == 1U && seg_start[0] == '.') return 0;
        if (slen == 2U && seg_start[0] == '.' && seg_start[1] == '.') return 0;
        if (*p == '/') {
            p++;
            if (*p == '\0') return 0;
        }
    }
    return 1;
}

static int skill_mkdir_p(const char *dir_path) {
    if (!dir_path || dir_path[0] == '\0') return -1;
    size_t len = strlen(dir_path);
    if (len >= FRDC_PATH_MAX) return -1;
    char tmp[FRDC_PATH_MAX];
    memcpy(tmp, dir_path, len + 1U);

#ifdef _WIN32
    for (size_t i = 0U; i < len; i++) {
        if (tmp[i] == '/') tmp[i] = '\\';
    }
    while (len > 1U && tmp[len - 1U] == '\\') {
        if (len == 3U && isalpha((unsigned char)tmp[0]) && tmp[1] == ':') break;
        tmp[--len] = '\0';
    }
    size_t start = 0U;
    if (len >= 3U && isalpha((unsigned char)tmp[0]) && tmp[1] == ':' && tmp[2] == '\\') {
        start = 3U;
    } else if (len >= 2U && tmp[0] == '\\' && tmp[1] == '\\') {
        start = 2U;
        while (start < len && tmp[start] != '\\') start++;
        if (start < len) start++;
        while (start < len && tmp[start] != '\\') start++;
        if (start < len) start++;
    } else if (tmp[0] == '\\') {
        start = 1U;
    }

    wchar_t wtmp[FRDC_PATH_MAX];
    for (size_t i = start; i <= len; i++) {
        if (tmp[i] == '\\' || tmp[i] == '\0') {
            char saved = tmp[i];
            tmp[i] = '\0';
            if (tmp[0] != '\0') {
                if (MultiByteToWideChar(CP_UTF8, 0, tmp, -1, wtmp, (int)FRDC_PATH_MAX) <= 0) {
                    return -1;
                }
                DWORD cur_attrs = GetFileAttributesW(wtmp);
                if (cur_attrs == INVALID_FILE_ATTRIBUTES ||
                    (cur_attrs & FILE_ATTRIBUTE_DIRECTORY) == 0UL) {
                    if (!CreateDirectoryW(wtmp, NULL)) {
                        DWORD err = GetLastError();
                        if (err != ERROR_ALREADY_EXISTS) return -1;
                    }
                }
            }
            tmp[i] = saved;
        }
    }
    if (MultiByteToWideChar(CP_UTF8, 0, tmp, -1, wtmp, (int)FRDC_PATH_MAX) <= 0) return -1;
    DWORD attrs = GetFileAttributesW(wtmp);
    return (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0UL) ? 0 : -1;
#else
    while (len > 1U && tmp[len - 1U] == '/') {
        tmp[--len] = '\0';
    }
    for (size_t i = 1U; i <= len; i++) {
        if (tmp[i] == '/' || tmp[i] == '\0') {
            char saved = tmp[i];
            tmp[i] = '\0';
            if (tmp[0] != '\0') {
                struct stat cur_st;
                memset(&cur_st, 0, sizeof(cur_st));
                if (!(stat(tmp, &cur_st) == 0 && S_ISDIR(cur_st.st_mode))) {
                    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) {
                        return -1;
                    }
                }
            }
            tmp[i] = saved;
        }
    }
    struct stat st;
    memset(&st, 0, sizeof(st));
    return (stat(tmp, &st) == 0 && S_ISDIR(st.st_mode)) ? 0 : -1;
#endif
}

static int skill_write_file(const char *path, const char *data, size_t len) {
    if (!path || path[0] == '\0') return -1;
#ifdef _WIN32
    wchar_t wpath[FRDC_PATH_MAX];
    if (MultiByteToWideChar(CP_UTF8, 0, path, -1, wpath, (int)FRDC_PATH_MAX) <= 0) return -1;
    HANDLE h = CreateFileW(
        wpath, GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (h == INVALID_HANDLE_VALUE) return -1;
    size_t sent = 0U;
    while (sent < len) {
        DWORD chunk = (len - sent > 65536U) ? 65536U : (DWORD)(len - sent);
        DWORD written = 0UL;
        if (!WriteFile(h, data + sent, chunk, &written, NULL) || written == 0UL) {
            CloseHandle(h);
            return -1;
        }
        sent += (size_t)written;
    }
    CloseHandle(h);
    return 0;
#else
    FILE *fp = fopen(path, "wb");
    if (!fp) return -1;
    if (len > 0U && fwrite(data, 1U, len, fp) != len) {
        (void)fclose(fp);
        return -1;
    }
    return (fclose(fp) == 0) ? 0 : -1;
#endif
}

#ifndef _WIN32
static int skill_norm_posix(const char *abs_in, char *out, size_t cap) {
    if (!abs_in || abs_in[0] != '/' || !out || cap < 2U) return -1;
    const char *seg_ptr[512];
    size_t seg_len[512];
    size_t depth = 0U;

    const char *p = abs_in;
    while (*p != '\0') {
        while (*p == '/') p++;
        if (*p == '\0') break;
        const char *end = p;
        while (*end != '\0' && *end != '/') end++;
        size_t slen = (size_t)(end - p);
        if (slen == 1U && p[0] == '.') {
            /* skip */
        } else if (slen == 2U && p[0] == '.' && p[1] == '.') {
            if (depth > 0U) depth--;
        } else {
            if (depth >= 512U) return -1;
            seg_ptr[depth] = p;
            seg_len[depth] = slen;
            depth++;
        }
        p = end;
    }

    if (depth == 0U) {
        out[0] = '/';
        out[1] = '\0';
        return 0;
    }
    size_t w = 0U;
    for (size_t i = 0U; i < depth; i++) {
        if (w + 1U + seg_len[i] >= cap) return -1;
        out[w++] = '/';
        memcpy(out + w, seg_ptr[i], seg_len[i]);
        w += seg_len[i];
    }
    out[w] = '\0';
    return 0;
}

static int skill_make_abs_norm_posix(const char *raw, char *out, size_t cap) {
    if (!raw || raw[0] == '\0' || !out || cap < 2U) return -1;
    char joined[FRDC_PATH_MAX];
    if (raw[0] == '/') {
        size_t rlen = strlen(raw);
        if (rlen >= sizeof(joined)) return -1;
        memcpy(joined, raw, rlen + 1U);
    } else {
        char cwd[FRDC_PATH_MAX];
        if (!getcwd(cwd, sizeof(cwd))) return -1;
        if (skill_path_join(joined, sizeof(joined), cwd, raw) != 0) return -1;
    }
    return skill_norm_posix(joined, out, cap);
}
#endif

static int skill_canonicalize_path(const char *raw, char *out, size_t cap) {
    if (!raw || raw[0] == '\0' || !out || cap < 2U) return -1;
#ifdef _WIN32
    wchar_t wraw[FRDC_PATH_MAX];
    wchar_t wfull[FRDC_PATH_MAX];
    if (MultiByteToWideChar(CP_UTF8, 0, raw, -1, wraw, (int)FRDC_PATH_MAX) <= 0) return -1;
    DWORD flen = GetFullPathNameW(wraw, (DWORD)FRDC_PATH_MAX, wfull, NULL);
    if (flen == 0UL || flen >= (DWORD)FRDC_PATH_MAX) return -1;
    int ulen = WideCharToMultiByte(CP_UTF8, 0, wfull, -1, out, (int)cap, NULL, NULL);
    if (ulen <= 0) return -1;
    size_t olen = strlen(out);
    while (olen > 1U && out[olen - 1U] == '\\') {
        if (olen == 3U && isalpha((unsigned char)out[0]) && out[1] == ':') break;
        out[--olen] = '\0';
    }
    return 0;
#else
    char norm[FRDC_PATH_MAX];
    if (skill_make_abs_norm_posix(raw, norm, sizeof(norm)) != 0) return -1;
    size_t cur_len = strlen(norm);
    if (cur_len >= FRDC_PATH_MAX) return -1;

    char cur[FRDC_PATH_MAX];
    memcpy(cur, norm, cur_len + 1U);

    size_t tail_off[512];
    size_t tail_len[512];
    size_t ntail = 0U;

    for (;;) {
        char *rp = realpath(cur, NULL);
        if (rp) {
            size_t rlen = strlen(rp);
            if (rlen >= cap) {
                free(rp);
                return -1;
            }
            memcpy(out, rp, rlen + 1U);
            free(rp);
            size_t w = rlen;
            for (size_t k = ntail; k > 0U; k--) {
                size_t toff = tail_off[k - 1U];
                size_t tlen = tail_len[k - 1U];
                int need_slash = (w > 0U && out[w - 1U] != '/') ? 1 : 0;
                if (w + (size_t)need_slash + tlen >= cap) return -1;
                if (need_slash) out[w++] = '/';
                memcpy(out + w, norm + toff, tlen);
                w += tlen;
                out[w] = '\0';
            }
            return 0;
        }
        if (cur_len <= 1U) break;
        size_t slash_idx = cur_len - 1U;
        while (slash_idx > 0U && cur[slash_idx] != '/') slash_idx--;
        size_t seg_start = slash_idx + 1U;
        size_t seg_l = cur_len - seg_start;
        if (ntail >= 512U) return -1;
        tail_off[ntail] = seg_start;
        tail_len[ntail] = seg_l;
        ntail++;
        cur_len = (slash_idx == 0U) ? 1U : slash_idx;
        cur[cur_len] = '\0';
    }
    return -1;
#endif
}

static int skill_path_within_root(const char *target, const char *root) {
    if (!target || !root || root[0] == '\0') return 0;
    size_t tlen = strlen(target);
    size_t rlen = strlen(root);
    if (tlen < rlen) return 0;
#ifdef _WIN32
    for (size_t i = 0U; i < rlen; i++) {
        if (tolower((unsigned char)target[i]) != tolower((unsigned char)root[i])) return 0;
    }
    if (tlen == rlen) return 1;
    if (root[rlen - 1U] == '\\') return 1;
    return (target[rlen] == '\\') ? 1 : 0;
#else
    if (memcmp(target, root, rlen) != 0) return 0;
    if (tlen == rlen) return 1;
    if (root[rlen - 1U] == '/') return 1;
    return (target[rlen] == '/') ? 1 : 0;
#endif
}

static int skill_resolve_target_dir(
    const char *raw_target,
    char *out,
    size_t cap,
    int *denied_out,
    char *root_out,
    size_t root_cap)
{
    if (denied_out) *denied_out = 0;
    if (root_out && root_cap > 0U) root_out[0] = '\0';
    if (!raw_target || raw_target[0] == '\0' || !out || cap < 2U) return -1;

    const char *env_root = getenv("FRDC_DATA_ROOT");
    char trimmed_root[FRDC_PATH_MAX];
    trimmed_root[0] = '\0';
    if (env_root) {
        const char *s = env_root;
        while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
        size_t slen = strlen(s);
        while (slen > 0U && (s[slen - 1U] == ' ' || s[slen - 1U] == '\t' ||
                             s[slen - 1U] == '\r' || s[slen - 1U] == '\n')) {
            slen--;
        }
        if (slen > 0U && slen < sizeof(trimmed_root)) {
            memcpy(trimmed_root, s, slen);
            trimmed_root[slen] = '\0';
        }
    }

    if (trimmed_root[0] != '\0') {
        char root_real[FRDC_PATH_MAX];
        char target_real[FRDC_PATH_MAX];
        if (skill_canonicalize_path(trimmed_root, root_real, sizeof(root_real)) != 0 ||
            skill_canonicalize_path(raw_target, target_real, sizeof(target_real)) != 0) {
            return -1;
        }
        if (!skill_path_within_root(target_real, root_real)) {
            if (denied_out) *denied_out = 1;
            if (root_out && root_cap > 0U) {
                size_t rn = strlen(trimmed_root);
                if (rn >= root_cap) rn = root_cap - 1U;
                memcpy(root_out, trimmed_root, rn);
                root_out[rn] = '\0';
            }
            return -1;
        }
        size_t trlen = strlen(target_real);
        if (trlen >= cap) return -1;
        memcpy(out, target_real, trlen + 1U);
        return 0;
    }

#ifdef _WIN32
    return skill_canonicalize_path(raw_target, out, cap);
#else
    return skill_make_abs_norm_posix(raw_target, out, cap);
#endif
}

static const char *skill_resolve_file_alias(const char *raw) {
    char low[128];
    str_trim_lower(raw ? raw : "", low, sizeof(low));
    for (size_t i = 0U; low[i] != '\0'; i++) {
        if (low[i] == '\\') low[i] = '/';
    }
    if (strcmp(low, "skill.md") == 0 || strcmp(low, "skill") == 0) {
        return "SKILL.md";
    }
    if (strcmp(low, "recipes") == 0 || strcmp(low, "recipes.md") == 0 ||
        strcmp(low, "references/recipes.md") == 0) {
        return "references/recipes.md";
    }
    if (strcmp(low, "structural-dsl") == 0 || strcmp(low, "structural-dsl.md") == 0 ||
        strcmp(low, "references/structural-dsl.md") == 0) {
        return "references/structural-dsl.md";
    }
    if (strcmp(low, "error-recovery") == 0 || strcmp(low, "error-recovery.md") == 0 ||
        strcmp(low, "references/error-recovery.md") == 0) {
        return "references/error-recovery.md";
    }
    if (strcmp(low, "overwatch-env") == 0 || strcmp(low, "overwatch-env.md") == 0 ||
        strcmp(low, "references/overwatch-env.md") == 0) {
        return "references/overwatch-env.md";
    }
    return NULL;
}

static void emit_skill_print_envelope(
    const frdc_pack_t *pack,
    const char *rel_file,
    const char *content,
    size_t content_len,
    double elapsed_ms)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "ok");
    yyjson_mut_obj_add_str(doc, root, "op", "skill.print");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));

    yyjson_mut_val *tables = yyjson_mut_arr(doc);
    yyjson_mut_val *tbl = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, tbl, "name", "result");
    yyjson_mut_obj_add_str(doc, tbl, "layout", "columnar");

    yyjson_mut_val *schema = yyjson_mut_arr(doc);
    add_schema_col(doc, schema, "file", "string");
    add_schema_col(doc, schema, "bytes", "int64");
    add_schema_col(doc, schema, "content", "string");
    yyjson_mut_obj_add_val(doc, tbl, "schema", schema);
    yyjson_mut_obj_add_int(doc, tbl, "nrows_total", 1);
    yyjson_mut_obj_add_int(doc, tbl, "nrows_returned", 1);
    yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

    yyjson_mut_val *cols = yyjson_mut_obj(doc);
    yyjson_mut_val *c_file = yyjson_mut_arr(doc);
    yyjson_mut_val *c_bytes = yyjson_mut_arr(doc);
    yyjson_mut_val *c_content = yyjson_mut_arr(doc);
    yyjson_mut_arr_add_str(doc, c_file, rel_file);
    yyjson_mut_arr_add_uint(doc, c_bytes, (uint64_t)content_len);
    yyjson_mut_arr_add_strncpy(doc, c_content, content ? content : "", content_len);
    yyjson_mut_obj_add_val(doc, cols, "file", c_file);
    yyjson_mut_obj_add_val(doc, cols, "bytes", c_bytes);
    yyjson_mut_obj_add_val(doc, cols, "content", c_content);
    yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
    yyjson_mut_arr_append(tables, tbl);

    yyjson_mut_obj_add_val(doc, root, "tables", tables);
    yyjson_mut_val *reports = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_strncpy(doc, reports, "text", content ? content : "", content_len);
    yyjson_mut_obj_add_val(doc, root, "reports", reports);
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "error");

    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

static void emit_skill_install_envelope(
    const frdc_pack_t *pack,
    const char *dest,
    const char *agent,
    size_t files_written,
    size_t total_bytes,
    double elapsed_ms)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return;

    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_int(doc, root, "schema_version", 2);
    yyjson_mut_obj_add_str(doc, root, "mode", "single");
    yyjson_mut_obj_add_str(doc, root, "status", "ok");
    yyjson_mut_obj_add_str(doc, root, "op", "skill.install");
    yyjson_mut_obj_add_val(doc, root, "meta", build_envelope_meta(doc, pack, elapsed_ms));

    yyjson_mut_val *tables = yyjson_mut_arr(doc);
    yyjson_mut_val *tbl = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_str(doc, tbl, "name", "result");
    yyjson_mut_obj_add_str(doc, tbl, "layout", "columnar");

    yyjson_mut_val *schema = yyjson_mut_arr(doc);
    add_schema_col(doc, schema, "dest", "string");
    add_schema_col(doc, schema, "agent", "string");
    add_schema_col(doc, schema, "files_written", "int64");
    add_schema_col(doc, schema, "total_bytes", "int64");
    yyjson_mut_obj_add_val(doc, tbl, "schema", schema);
    yyjson_mut_obj_add_int(doc, tbl, "nrows_total", 1);
    yyjson_mut_obj_add_int(doc, tbl, "nrows_returned", 1);
    yyjson_mut_obj_add_bool(doc, tbl, "truncated", false);

    yyjson_mut_val *cols = yyjson_mut_obj(doc);
    yyjson_mut_val *c_dest = yyjson_mut_arr(doc);
    yyjson_mut_val *c_agent = yyjson_mut_arr(doc);
    yyjson_mut_val *c_files = yyjson_mut_arr(doc);
    yyjson_mut_val *c_bytes = yyjson_mut_arr(doc);
    yyjson_mut_arr_add_strcpy(doc, c_dest, dest);
    yyjson_mut_arr_add_strcpy(doc, c_agent, agent);
    yyjson_mut_arr_add_uint(doc, c_files, (uint64_t)files_written);
    yyjson_mut_arr_add_uint(doc, c_bytes, (uint64_t)total_bytes);
    yyjson_mut_obj_add_val(doc, cols, "dest", c_dest);
    yyjson_mut_obj_add_val(doc, cols, "agent", c_agent);
    yyjson_mut_obj_add_val(doc, cols, "files_written", c_files);
    yyjson_mut_obj_add_val(doc, cols, "total_bytes", c_bytes);
    yyjson_mut_obj_add_val(doc, tbl, "columns", cols);
    yyjson_mut_arr_append(tables, tbl);

    yyjson_mut_obj_add_val(doc, root, "tables", tables);
    yyjson_mut_obj_add_val(doc, root, "reports", yyjson_mut_obj(doc));
    yyjson_mut_obj_add_val(doc, root, "artifacts", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "nodes");
    yyjson_mut_obj_add_val(doc, root, "warnings", yyjson_mut_arr(doc));
    yyjson_mut_obj_add_null(doc, root, "error");

    write_mut_doc_stdout(doc);
    yyjson_mut_doc_free(doc);
}

/* Fast-path `skill print` and `skill install` CLI handler.
 * Returns >= 0 (process exit code) if handled locally, or -1 to fall back to engine. */
static int handle_skill_cli(
    const frdc_pack_t *pack,
    int argc,
    char **argv,
    int first_cmd_idx,
    double t0_ms)
{
    if (!pack || !pack->skill_bundle || !yyjson_is_obj(pack->skill_bundle)) return -1;
    if (first_cmd_idx < 1 || first_cmd_idx >= argc || !argv[first_cmd_idx]) return -1;

    const char *cmd = argv[first_cmd_idx];
    int is_install = 0;
    int cmd_end_idx = first_cmd_idx;

    if (strcmp(cmd, "skill.print") == 0) {
        is_install = 0;
        cmd_end_idx = first_cmd_idx;
    } else if (strcmp(cmd, "skill.install") == 0) {
        is_install = 1;
        cmd_end_idx = first_cmd_idx;
    } else if (strcmp(cmd, "skill") == 0 &&
               first_cmd_idx + 1 < argc &&
               argv[first_cmd_idx + 1]) {
        if (strcmp(argv[first_cmd_idx + 1], "print") == 0) {
            is_install = 0;
            cmd_end_idx = first_cmd_idx + 1;
        } else if (strcmp(argv[first_cmd_idx + 1], "install") == 0) {
            is_install = 1;
            cmd_end_idx = first_cmd_idx + 1;
        } else {
            return -1;
        }
    } else {
        return -1;
    }

    const char *op_name = is_install ? "skill.install" : "skill.print";
    const char *schema_ref = is_install ? "frdc://schema/skill.install" : "frdc://schema/skill.print";
    const char *file_arg = "SKILL.md";
    const char *target_arg = NULL;
    const char *agent_arg = "generic";
    int force_flag = 0;
    int format_text = 0;

    for (int i = 1; i < argc; i++) {
        if (i >= first_cmd_idx && i <= cmd_end_idx) continue;
        const char *tok = argv[i];
        if (!tok) continue;
        if (strncmp(tok, "--", 2) != 0) {
            return -1;
        }

        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));

        if (strcmp(flag, "--no-daemon") == 0) {
            if (inline_val) {
                int bv = 0;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
            }
            continue;
        } else if (is_format_flag(flag)) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    char msg[160], hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    emit_error_envelope_ex(
                        pack, op_name, "usage/missing-value", 2, 1,
                        msg, flag, NULL, NULL,
                        hint, schema_ref,
                        NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            char fl[32];
            str_trim_lower(val, fl, sizeof(fl));
            if (strcmp(fl, "json") == 0) {
                format_text = 0;
            } else if (strcmp(fl, "text") == 0 && !is_install) {
                format_text = 1;
            } else {
                return -1;
            }
        } else if (!is_install && strcmp(flag, "--file") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    emit_error_envelope_ex(
                        pack, op_name, "usage/missing-value", 2, 1,
                        "Flag '--file' requires a value.", "--file",
                        "SKILL.md, recipes, structural-dsl, error-recovery, overwatch-env", NULL,
                        "Provide a skill file name after --file.", schema_ref,
                        NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            file_arg = val;
        } else if (is_install && strcmp(flag, "--target") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    emit_error_envelope_ex(
                        pack, op_name, "usage/missing-value", 2, 1,
                        "Flag '--target' requires a value.", "--target", NULL, NULL,
                        "Provide a directory path after --target.", schema_ref,
                        NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            target_arg = val;
        } else if (is_install && strcmp(flag, "--agent") == 0) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= argc || i + 1 == first_cmd_idx ||
                    !argv[i + 1] || strncmp(argv[i + 1], "--", 2) == 0) {
                    emit_error_envelope_ex(
                        pack, op_name, "usage/missing-value", 2, 1,
                        "Flag '--agent' requires a value.", "--agent",
                        "generic, claude, codex, antigravity, cursor", NULL,
                        "Provide an agent target after --agent.", schema_ref,
                        NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
                    return 2;
                }
                val = argv[++i];
            }
            agent_arg = val;
        } else if (is_install && strcmp(flag, "--force") == 0) {
            if (inline_val) {
                int bv = 1;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
                force_flag = bv;
            } else if (i + 1 < argc && i + 1 != first_cmd_idx && argv[i + 1]) {
                int bv = 1;
                if (parse_bool_str_local(argv[i + 1], &bv) == 0) {
                    force_flag = bv;
                    i++;
                } else {
                    force_flag = 1;
                }
            } else {
                force_flag = 1;
            }
        } else if (is_install && strcmp(flag, "--no-force") == 0) {
            if (inline_val) {
                int bv = 1;
                if (parse_bool_str_local(inline_val, &bv) != 0) return -1;
                force_flag = !bv;
            } else {
                force_flag = 0;
            }
        } else {
            return -1;
        }
    }

    if (!is_install) {
        const char *canon = skill_resolve_file_alias(file_arg);
        if (!canon) {
            char msg[320];
            snprintf(msg, sizeof(msg), "Unknown skill file '%.200s'.", file_arg ? file_arg : "");
            emit_error_envelope_ex(
                pack, "skill.print", "usage/invalid-choice", 2, 1,
                msg, "file",
                "SKILL.md, skill, recipes, structural-dsl, error-recovery, overwatch-env",
                file_arg,
                "Use --file SKILL.md, recipes, structural-dsl, error-recovery, or overwatch-env.",
                "frdc://schema/skill.print",
                NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
            return 2;
        }

        yyjson_val *val = yyjson_obj_get(pack->skill_bundle, canon);
        if (!val || !yyjson_is_str(val)) return -1;

        const char *content = yyjson_get_str(val);
        size_t content_len = yyjson_get_len(val);

        if (format_text) {
            if (content_len > 0U) {
                (void)fwrite(content, 1U, content_len, stdout);
                if (content[content_len - 1U] != '\n') {
                    (void)fputc('\n', stdout);
                }
            }
            (void)fflush(stdout);
            return 0;
        }

        emit_skill_print_envelope(
            pack, canon, content, content_len, frdc_monotonic_ms() - t0_ms);
        return 0;
    }

    /* skill.install */
    char agent_low[32];
    str_trim_lower(agent_arg ? agent_arg : "generic", agent_low, sizeof(agent_low));
    const char *agent_rel = NULL;
    if (strcmp(agent_low, "generic") == 0 ||
        strcmp(agent_low, "antigravity") == 0 ||
        strcmp(agent_low, "codex") == 0) {
        agent_rel = ".agents/skills/friedman-cli";
    } else if (strcmp(agent_low, "claude") == 0) {
        agent_rel = ".claude/skills/friedman-cli";
    } else if (strcmp(agent_low, "cursor") == 0) {
        agent_rel = ".cursor/skills/friedman-cli";
    } else {
        char msg[320];
        snprintf(msg, sizeof(msg), "Invalid agent target '%.200s'.", agent_arg ? agent_arg : "");
        emit_error_envelope_ex(
            pack, "skill.install", "usage/invalid-choice", 2, 1,
            msg, "agent", "generic, claude, codex, antigravity, cursor", agent_arg,
            "Use --agent generic, claude, codex, antigravity, or cursor.",
            "frdc://schema/skill.install",
            NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
        return 2;
    }

    char target_trimmed[FRDC_PATH_MAX];
    target_trimmed[0] = '\0';
    if (target_arg) {
        const char *ts = target_arg;
        while (*ts == ' ' || *ts == '\t' || *ts == '\r' || *ts == '\n') ts++;
        size_t tlen = strlen(ts);
        while (tlen > 0U && (ts[tlen - 1U] == ' ' || ts[tlen - 1U] == '\t' ||
                             ts[tlen - 1U] == '\r' || ts[tlen - 1U] == '\n')) {
            tlen--;
        }
        if (tlen >= sizeof(target_trimmed)) return -1;
        if (tlen > 0U) {
            memcpy(target_trimmed, ts, tlen);
            target_trimmed[tlen] = '\0';
        }
    }

    char dest[FRDC_PATH_MAX];
    dest[0] = '\0';
    if (target_trimmed[0] != '\0') {
        char resolved[FRDC_PATH_MAX];
        char root_str[256];
        int denied = 0;
        if (skill_resolve_target_dir(
                target_trimmed, resolved, sizeof(resolved),
                &denied, root_str, sizeof(root_str)) != 0) {
            if (denied) {
                char msg[600];
                char exp[320];
                snprintf(msg, sizeof(msg),
                         "Path '%.200s' resolves outside configured data root '%.200s'.",
                         target_trimmed, root_str);
                snprintf(exp, sizeof(exp), "path inside %.200s", root_str);
                emit_error_envelope_ex(
                    pack, "skill.install", "usage/path-denied", 2, 0,
                    msg, "path", exp, target_trimmed,
                    "Specify a path inside FRDC_DATA_ROOT or unset FRDC_DATA_ROOT.",
                    "frdc://schema/skill.install",
                    NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            return -1;
        }

        const char *slash = strrchr(resolved, '/');
#ifdef _WIN32
        const char *bslash = strrchr(resolved, '\\');
        if (bslash && (!slash || bslash > slash)) slash = bslash;
#endif
        const char *base = slash ? (slash + 1) : resolved;
        char cand[FRDC_PATH_MAX];
        if (strcmp(base, "friedman-cli") == 0) {
            size_t rlen = strlen(resolved);
            if (rlen >= sizeof(cand)) return -1;
            memcpy(cand, resolved, rlen + 1U);
        } else {
            if (skill_path_join(cand, sizeof(cand), resolved, "friedman-cli") != 0) return -1;
        }
        denied = 0;
        root_str[0] = '\0';
        if (skill_resolve_target_dir(
                cand, dest, sizeof(dest),
                &denied, root_str, sizeof(root_str)) != 0) {
            if (denied) {
                char msg[600];
                char exp[320];
                snprintf(msg, sizeof(msg),
                         "Path '%.200s' resolves outside configured data root '%.200s'.",
                         cand, root_str);
                snprintf(exp, sizeof(exp), "path inside %.200s", root_str);
                emit_error_envelope_ex(
                    pack, "skill.install", "usage/path-denied", 2, 0,
                    msg, "path", exp, cand,
                    "Specify a path inside FRDC_DATA_ROOT or unset FRDC_DATA_ROOT.",
                    "frdc://schema/skill.install",
                    NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
                return 2;
            }
            return -1;
        }
    } else {
#ifdef _WIN32
        const char *home = getenv("USERPROFILE");
        if (!home || home[0] == '\0') home = getenv("HOME");
#else
        const char *home = getenv("HOME");
#endif
        if (!home || home[0] == '\0') return -1;
        if (skill_path_join(dest, sizeof(dest), home, agent_rel) != 0) return -1;
    }

    char skill_md_path[FRDC_PATH_MAX];
    if (skill_path_join(skill_md_path, sizeof(skill_md_path), dest, "SKILL.md") != 0) return -1;
    if (file_exists(skill_md_path) && !force_flag) {
        char msg[512];
        snprintf(msg, sizeof(msg),
                 "Skill already installed at '%.380s' (SKILL.md exists).", dest);
        emit_error_envelope_ex(
            pack, "skill.install", "data/already-exists", 3, 1,
            msg, "force", "true", "false",
            "Pass --force to overwrite the existing skill installation.",
            "frdc://schema/skill.install",
            "add", "/params/force", 1, 1,
            frdc_monotonic_ms() - t0_ms);
        return 3;
    }

    if (skill_mkdir_p(dest) != 0) {
        char msg[512];
        snprintf(msg, sizeof(msg), "Failed to create destination directory '%.380s'.", dest);
        emit_error_envelope_ex(
            pack, "skill.install", "data/io-error", 3, 0,
            msg, "target", NULL, dest,
            "Verify directory permissions and parent path accessibility.",
            "frdc://schema/skill.install",
            NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
        return 3;
    }

    size_t files_written = 0U;
    size_t total_bytes = 0U;
    size_t idx = 0U;
    size_t max = 0U;
    yyjson_val *k = NULL;
    yyjson_val *v = NULL;
    yyjson_obj_foreach(pack->skill_bundle, idx, max, k, v) {
        if (!k || !yyjson_is_str(k) || !v || !yyjson_is_str(v)) continue;
        const char *rel = yyjson_get_str(k);
        if (!skill_rel_path_safe(rel)) return -1;

        char out_path[FRDC_PATH_MAX];
        if (skill_path_join(out_path, sizeof(out_path), dest, rel) != 0) return -1;

        char parent[FRDC_PATH_MAX];
        size_t olen = strlen(out_path);
        memcpy(parent, out_path, olen + 1U);
        char *sep = strrchr(parent, '/');
#ifdef _WIN32
        char *bsep = strrchr(parent, '\\');
        if (bsep && (!sep || bsep > sep)) sep = bsep;
#endif
        if (sep && sep != parent) {
            *sep = '\0';
            if (skill_mkdir_p(parent) != 0) {
                char msg[512];
                snprintf(msg, sizeof(msg),
                         "Failed to create skill subdirectory '%.380s'.", parent);
                emit_error_envelope_ex(
                    pack, "skill.install", "data/io-error", 3, 0,
                    msg, "target", NULL, parent,
                    "Verify directory permissions for the destination path.",
                    "frdc://schema/skill.install",
                    NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
                return 3;
            }
        }

        const char *fcontent = yyjson_get_str(v);
        size_t flen = yyjson_get_len(v);
        if (skill_write_file(out_path, fcontent, flen) != 0) {
            char msg[512];
            snprintf(msg, sizeof(msg), "Failed to write skill file '%.380s'.", out_path);
            emit_error_envelope_ex(
                pack, "skill.install", "data/io-error", 3, 0,
                msg, "target", NULL, out_path,
                "Verify write permissions and available disk space.",
                "frdc://schema/skill.install",
                NULL, NULL, 0, 0, frdc_monotonic_ms() - t0_ms);
            return 3;
        }
        files_written++;
        total_bytes += flen;
    }

    if (files_written == 0U) return -1;

    emit_skill_install_envelope(
        pack, dest, agent_low, files_written, total_bytes,
        frdc_monotonic_ms() - t0_ms);
    return 0;
}

/* -------------------------------------------------------------------------
 * Top-level entry point
 * ------------------------------------------------------------------------- */

/* Lazy FRDCACHE v3 loader: avoids disk read + zlib inflate + JSON parse on
 * invocations that do not inspect the 403-op catalog or skill bundle
 * (--version, short-flag rejection, daemon.*, job.*, and daemon compute calls). */
static int ensure_pack_loaded(
    const char *exe_dir,
    frdc_pack_t *pack,
    int *pack_attempted,
    int *pack_ok)
{
    if (*pack_attempted) return *pack_ok;
    *pack_attempted = 1;
    char pack_path[FRDC_PATH_MAX];
    pack_path[0] = '\0';
    if (exe_dir && exe_dir[0] != '\0' &&
        resolve_pack_path(exe_dir, pack_path, sizeof(pack_path)) == 0 &&
        frdc_pack_load(pack_path, pack) == 0) {
        *pack_ok = 1;
    }
    return *pack_ok;
}

static int pack_op_has_flag(yyjson_val *op_obj, const char *flag, int *out_is_bool) {
    if (out_is_bool) *out_is_bool = 0;
    if (!op_obj || !flag) return 0;
    yyjson_val *params = op_get_params_arr(op_obj);
    if (!params || !yyjson_is_arr(params)) return 0;
    int is_neg = (strncmp(flag, "--no-", 5) == 0);
    size_t pi = 0U, pm = 0U;
    yyjson_val *pr = NULL;
    yyjson_arr_foreach(params, pi, pm, pr) {
        yyjson_val *vf = yyjson_obj_get(pr, "flag");
        yyjson_val *vt = yyjson_obj_get(pr, "type");
        if (!vf || !yyjson_is_str(vf)) continue;
        const char *pf = yyjson_get_str(vf);
        int pbool = (vt && yyjson_is_str(vt) && strcmp(yyjson_get_str(vt), "bool") == 0);
        if (strcmp(pf, flag) == 0) {
            if (out_is_bool) *out_is_bool = pbool;
            return 1;
        }
        if (is_neg && pbool && pf[0] == '-' && pf[1] == '-' && strcmp(pf + 2, flag + 5) == 0) {
            if (out_is_bool) *out_is_bool = 1;
            return 1;
        }
    }
    if (strcmp(flag, "--data") == 0) {
        yyjson_val *vpil = yyjson_obj_get(op_obj, "pillar");
        if (vpil && yyjson_is_str(vpil)) {
            const char *pil = yyjson_get_str(vpil);
            if ((strcmp(pil, "data") == 0 || strcmp(pil, "io") == 0) &&
                pack_op_has_flag(op_obj, "--handle", NULL)) {
                if (out_is_bool) *out_is_bool = 0;
                return 1;
            }
        }
    }
    return 0;
}

static int validate_help_global_value(
    const frdc_pack_t *pack,
    const char *flag,
    const char *val,
    double t0)
{
    char low[64];
    str_trim_lower(val ? val : "", low, sizeof(low));
    if (is_format_flag(flag)) {
        if (strcmp(low, "json") != 0 && strcmp(low, "ndjson") != 0 &&
            strcmp(low, "csv") != 0 && strcmp(low, "text") != 0 &&
            strcmp(low, "latex") != 0 && strcmp(low, "html") != 0) {
            char msg[192];
            snprintf(msg, sizeof(msg), "Invalid output format '%s'.", val ? val : "");
            frdc_emit_error_envelope(
                pack, "", "usage/invalid-choice", 2, 1, msg,
                "format", "json, ndjson, csv, text, latex, html", val,
                "Use one of: json, ndjson, csv, text, latex, html.",
                frdc_monotonic_ms() - t0);
            return 2;
        }
    } else if (strcmp(flag, "--table-layout") == 0) {
        if (strcmp(low, "columnar") != 0 && strcmp(low, "rows") != 0) {
            frdc_emit_error_envelope(
                pack, "", "usage/invalid-choice", 2, 1, "Invalid table layout.",
                "table_layout", "columnar, rows", val,
                "Use 'columnar' or 'rows'.", frdc_monotonic_ms() - t0);
            return 2;
        }
    } else if (strcmp(flag, "--detail") == 0) {
        if (strcmp(low, "full") != 0 && strcmp(low, "summary") != 0) {
            frdc_emit_error_envelope(
                pack, "", "usage/invalid-choice", 2, 1, "Invalid detail level.",
                "detail", "full, summary", val,
                "Use 'full' or 'summary'.", frdc_monotonic_ms() - t0);
            return 2;
        }
    } else if (strcmp(flag, "--plot-theme") == 0) {
        if (strcmp(low, "default") != 0 && strcmp(low, "dark") != 0) {
            frdc_emit_error_envelope(
                pack, "", "usage/invalid-choice", 2, 1, "Invalid --plot-theme value.",
                "plot_theme", "default, dark", val,
                "Use 'default' or 'dark'.", frdc_monotonic_ms() - t0);
            return 2;
        }
    } else if (strcmp(flag, "--log-level") == 0) {
        if (strcmp(low, "debug") != 0 && strcmp(low, "info") != 0 &&
            strcmp(low, "warn") != 0 && strcmp(low, "warning") != 0 &&
            strcmp(low, "error") != 0) {
            frdc_emit_error_envelope(
                pack, "", "usage/invalid-choice", 2, 1, "Invalid log level.",
                "log_level", "debug, info, warn, error", val,
                "Use one of: debug, info, warn, error.", frdc_monotonic_ms() - t0);
            return 2;
        }
    } else if (strcmp(flag, "--budget-wall-ms") == 0 || strcmp(flag, "--budget-ram-mb") == 0) {
        char *endp = NULL;
        long lv = strtol(low, &endp, 10);
        if (!endp || endp == low || *endp != '\0' || lv < 1L) {
            char msg[192], hint[192];
            snprintf(msg, sizeof(msg), "Invalid %s value '%s': expected integer >= 1.", flag, val ? val : "");
            snprintf(hint, sizeof(hint), "Pass a positive integer (>= 1) for %s.", flag);
            frdc_emit_error_envelope(
                pack, "", "usage/out-of-range", 2, 1, msg,
                strcmp(flag, "--budget-wall-ms") == 0 ? "budget_wall_ms" : "budget_ram_mb",
                "integer >= 1", val, hint, frdc_monotonic_ms() - t0);
            return 2;
        }
    } else if (strcmp(flag, "--max-rows") == 0 || strcmp(flag, "--slice-max-rows") == 0 ||
               strcmp(flag, "--max-output-bytes") == 0 || strcmp(flag, "--wait-ms") == 0) {
        char *endp = NULL;
        long lv = strtol(low, &endp, 10);
        if (!endp || endp == low || *endp != '\0' || lv < 0L) {
            char msg[192];
            snprintf(msg, sizeof(msg), "Invalid %s value '%s': expected integer >= 0.", flag, val ? val : "");
            frdc_emit_error_envelope(
                pack, "", "usage/invalid-type", 2, 1, msg,
                flag, "integer >= 0", val, "Pass a non-negative integer.",
                frdc_monotonic_ms() - t0);
            return 2;
        }
    } else if (strcmp(flag, "--precision") == 0 && strcmp(low, "exact") != 0) {
        char *endp = NULL;
        long lv = strtol(low, &endp, 10);
        if (!endp || endp == low || *endp != '\0' || lv < 0L || lv > 16L) {
            frdc_emit_error_envelope(
                pack, "", "usage/invalid-type", 2, 1,
                "Invalid --precision value: expected 'exact' or integer 0..16.",
                "precision", "exact or integer 0..16", val,
                "Pass 'exact' or an integer from 0 to 16.", frdc_monotonic_ms() - t0);
            return 2;
        }
    }
    return 0;
}

static int validate_help_flag_range(
    const frdc_pack_t *pack,
    yyjson_val *op_obj,
    int start_idx,
    int end_idx,
    char **eff_argv,
    double t0)
{
    for (int i = start_idx; i < end_idx; i++) {
        const char *tok = eff_argv[i];
        if (!tok) continue;
        if (strncmp(tok, "--", 2) != 0) continue;
        char flag[64];
        const char *inline_val = split_flag_val(tok, flag, sizeof(flag));
        if (strcmp(flag, "--help") == 0 || strcmp(flag, "--no-daemon") == 0 ||
            strcmp(flag, "--unsafe-allow-heavy") == 0 || strcmp(flag, "--async") == 0 ||
            strcmp(flag, "--async-fallback") == 0) {
            continue;
        }
        if (is_known_global_value_flag(flag)) {
            const char *val = inline_val;
            if (!val) {
                if (i + 1 >= end_idx || !eff_argv[i + 1] || strncmp(eff_argv[i + 1], "--", 2) == 0) {
                    char msg[160], hint[160];
                    snprintf(msg, sizeof(msg), "Flag '%s' requires a value.", flag);
                    snprintf(hint, sizeof(hint), "Provide a value after %s.", flag);
                    frdc_emit_error_envelope(
                        pack, "", "usage/missing-value", 2, 1, msg,
                        flag, NULL, NULL, hint, frdc_monotonic_ms() - t0);
                    return 2;
                }
                val = eff_argv[++i];
            }
            if (validate_help_global_value(pack, flag, val, t0) != 0) return 2;
            continue;
        }
        if (op_obj != NULL) {
            int pbool = 0;
            if (pack_op_has_flag(op_obj, flag, &pbool)) {
                if (!inline_val && !pbool && i + 1 < end_idx &&
                    eff_argv[i + 1] && strncmp(eff_argv[i + 1], "--", 2) != 0) {
                    i++;
                }
                continue;
            }
        }
        char msg[192];
        snprintf(msg, sizeof(msg), "Unknown flag '%s'.", flag);
        frdc_emit_error_envelope(
            pack, "", "usage/unknown-flag", 2, 1, msg,
            flag, NULL, flag,
            "Run 'frdc --help' to inspect valid flags and commands.",
            frdc_monotonic_ms() - t0);
        return 2;
    }
    return 0;
}

static int frdc_run_main(int argc, char **argv) {
    double t0 = frdc_monotonic_ms();

    char exe_dir[FRDC_PATH_MAX];
    char engine_path[FRDC_PATH_MAX];
    exe_dir[0] = '\0';
    engine_path[0] = '\0';

    if (frdc_get_exe_dir(exe_dir, sizeof(exe_dir)) == 0) {
        (void)frdc_resolve_engine_path(exe_dir, engine_path, sizeof(engine_path));
    }

    frdc_pack_t pack;
    memset(&pack, 0, sizeof(pack));
    int pack_attempted = 0;
    int pack_ok = 0;

    /* 0. Internal Overwatch broker supervisor entry point */
    if (argc >= 2 && argv[1] && strcmp(argv[1], "__overwatch") == 0) {
        (void)ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok);
        int rc = frdc_overwatch_main(pack_ok ? &pack : NULL, engine_path, argc, argv);
        frdc_pack_free(&pack);
        return rc;
    }

    /* 1. Immediate single-letter short flag rejection (excluding negative numbers and flag values) */
    int prev_takes_val = 0;
    char prev_flag_buf[64];
    prev_flag_buf[0] = '\0';
    int saw_no_daemon = 0;
    int saw_no_overwatch = 0;
    int had_no_overwatch_arg = 0;
    int saw_version = 0;
    int saw_help = 0;
    int saw_warranty_or_cond = 0;
    int saw_explicit_format = 0;
    int format_text = 0;
    int format_other = 0;
    int first_cmd_idx = -1;

    char **filtered_argv = NULL;
    int eff_argc = argc;
    char **eff_argv = argv;

    for (int i = 1; i < argc; i++) {
        const char *tok = argv[i];
        if (!tok) continue;

        if (prev_takes_val) {
            if (strncmp(tok, "--", 2) == 0) {
                /* Long flags are never consumed as values; process tok as next flag */
                prev_takes_val = 0;
                prev_flag_buf[0] = '\0';
            } else if (frdc_is_short_flag(tok)) {
                /* Disambiguate whether prev_flag is actually an op bool flag via FRDCACHE */
                int prev_is_bool = 0;
                if (first_cmd_idx >= 0 && prev_flag_buf[0] != '\0' &&
                    !is_known_global_value_flag(prev_flag_buf) &&
                    ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok)) {
                    prev_is_bool = pack_op_has_bool_flag(&pack, argc, argv, first_cmd_idx, prev_flag_buf);
                }
                prev_takes_val = 0;
                prev_flag_buf[0] = '\0';
                if (!prev_is_bool) {
                    continue;
                }
            } else {
                prev_takes_val = 0;
                prev_flag_buf[0] = '\0';
                continue;
            }
        }

        if (frdc_is_short_flag(tok)) {
            char msg[256];
            char hint[384];
            snprintf(msg, sizeof(msg),
                     "Single-letter short flag '%s' is unsupported. Use canonical --kebab-case long flags.",
                     tok);
            if (strcmp(tok, "-h") == 0) {
                if (first_cmd_idx >= 0) {
                    char cbuf[192];
                    cbuf[0] = '\0';
                    int nc = 0;
                    for (int ci = first_cmd_idx; ci < i && nc < 3; ci++) {
                        if (!argv[ci] || strncmp(argv[ci], "-", 1) == 0) break;
                        size_t cl = strlen(cbuf);
                        snprintf(cbuf + cl, sizeof(cbuf) - cl, "%s%s", nc > 0 ? " " : "", argv[ci]);
                        nc++;
                    }
                    if (cbuf[0] != '\0') {
                        snprintf(hint, sizeof(hint),
                                 "Use 'frdc %s --help --out-format text' for readable help (or 'frdc --help --out-format text').",
                                 cbuf);
                    } else {
                        snprintf(hint, sizeof(hint),
                                 "Use 'frdc --help --out-format text' for readable help (or 'frdc <command> --help --out-format text' for a command).");
                    }
                } else {
                    snprintf(hint, sizeof(hint),
                             "Use 'frdc --help --out-format text' for readable help (or 'frdc <command> --help --out-format text' for a command).");
                }
            } else {
                snprintf(hint, sizeof(hint),
                         "Use canonical --kebab-case long flags (run 'frdc schema' to inspect valid flags).");
            }
            frdc_emit_error_envelope(
                pack_ok ? &pack : NULL, "", "usage/short-flag-unsupported", 2, 1,
                msg, tok, "--<kebab-case-flag>", tok,
                hint,
                frdc_monotonic_ms() - t0);
            frdc_pack_free(&pack);
            return 2;
        }

        if (strncmp(tok, "--", 2) == 0) {
            if (strcmp(tok, "--") == 0 && first_cmd_idx >= 0 &&
                argv[first_cmd_idx] && strcmp(argv[first_cmd_idx], "job") == 0) {
                break;
            }
            char flag[64];
            const char *inline_val = split_flag_val(tok, flag, sizeof(flag));
            if (strcmp(flag, "--no-daemon") == 0) {
                if (inline_val) {
                    int bv = 1;
                    if (parse_bool_str_local(inline_val, &bv) == 0) saw_no_daemon = bv;
                } else {
                    saw_no_daemon = 1;
                }
            } else if (strcmp(flag, "--no-overwatch") == 0) {
                had_no_overwatch_arg = 1;
                if (inline_val) {
                    int bv = 1;
                    if (parse_bool_str_local(inline_val, &bv) == 0) saw_no_overwatch = bv;
                } else {
                    saw_no_overwatch = 1;
                }
            } else if (strcmp(flag, "--version") == 0) {
                saw_version = 1;
            } else if (strcmp(flag, "--help") == 0) {
                saw_help = 1;
            } else if (strcmp(flag, "--warranty") == 0 || strcmp(flag, "--conditions") == 0) {
                saw_warranty_or_cond = 1;
            } else if (is_format_flag(flag)) {
                const char *fv = inline_val;
                if (!fv && i + 1 < argc && argv[i + 1] && strncmp(argv[i + 1], "--", 2) != 0) {
                    fv = argv[i + 1];
                    prev_takes_val = 1;
                    snprintf(prev_flag_buf, sizeof(prev_flag_buf), "%s", flag);
                }
                if (fv) {
                    char fl[32];
                    str_trim_lower(fv, fl, sizeof(fl));
                    saw_explicit_format = 1;
                    if (strcmp(fl, "text") == 0) {
                        format_text = 1;
                        format_other = 0;
                    } else if (strcmp(fl, "json") == 0) {
                        format_text = 0;
                        format_other = 0;
                    } else {
                        format_text = 0;
                        format_other = 1;
                    }
                }
            } else if (!inline_val && !is_known_bool_flag(flag)) {
                prev_takes_val = 1;
                snprintf(prev_flag_buf, sizeof(prev_flag_buf), "%s", flag);
            }
        } else if (first_cmd_idx < 0) {
            first_cmd_idx = i;
        }
    }

    if (!saw_explicit_format) {
        const char *env_fmt = getenv("FRDC_FORMAT");
        if (env_fmt && env_fmt[0] != '\0') {
            char fl[32];
            str_trim_lower(env_fmt, fl, sizeof(fl));
            if (fl[0] != '\0') {
                if (strcmp(fl, "text") == 0) {
                    format_text = 1;
                } else if (strcmp(fl, "json") == 0) {
                    format_text = 0;
                } else if (strcmp(fl, "ndjson") == 0 || strcmp(fl, "csv") == 0 ||
                           strcmp(fl, "latex") == 0 || strcmp(fl, "html") == 0) {
                    format_other = 1;
                } else {
                    char msg[192];
                    snprintf(msg, sizeof(msg), "Invalid FRDC_FORMAT value '%s'.", env_fmt);
                    frdc_emit_error_envelope(
                        pack_ok ? &pack : NULL, "", "usage/invalid-choice", 2, 1,
                        msg, "FRDC_FORMAT", "json, ndjson, csv, text, latex, html", env_fmt,
                        "Set FRDC_FORMAT to one of: json, ndjson, csv, text, latex, html (or unset it).",
                        frdc_monotonic_ms() - t0);
                    frdc_pack_free(&pack);
                    return 2;
                }
            }
        }
    }

    if (saw_no_overwatch) {
        frdc_set_overwatch_disabled(1);
#ifdef _WIN32
        (void)_putenv_s("FRDC_OVERWATCH", "0");
#else
        (void)setenv("FRDC_OVERWATCH", "0", 1);
#endif
    }

    /* Strip --no-overwatch tokens so downstream C99 and Julia parsers never reject them */
    if (had_no_overwatch_arg) {
        filtered_argv = (char **)calloc((size_t)argc + 1U, sizeof(char *));
        if (filtered_argv) {
            int dst = 0;
            filtered_argv[dst++] = argv[0];
            int f_prev_val = 0;
            int after_job_sep = 0;
            first_cmd_idx = -1;
            for (int i = 1; i < argc; i++) {
                const char *tok = argv[i];
                if (!tok) continue;
                if (after_job_sep) {
                    filtered_argv[dst++] = argv[i];
                    continue;
                }
                if (f_prev_val) {
                    f_prev_val = 0;
                    if (strncmp(tok, "--", 2) != 0) {
                        filtered_argv[dst++] = argv[i];
                        continue;
                    }
                }
                if (strncmp(tok, "--", 2) == 0) {
                    if (strcmp(tok, "--") == 0 && first_cmd_idx >= 0 &&
                        filtered_argv[first_cmd_idx] &&
                        strcmp(filtered_argv[first_cmd_idx], "job") == 0) {
                        after_job_sep = 1;
                        filtered_argv[dst++] = argv[i];
                        continue;
                    }
                    char flag[64];
                    const char *inline_val = split_flag_val(tok, flag, sizeof(flag));
                    if (strcmp(flag, "--no-overwatch") == 0) {
                        continue;
                    }
                    if (!inline_val && !is_known_bool_flag(flag)) {
                        f_prev_val = 1;
                    }
                    filtered_argv[dst++] = argv[i];
                } else {
                    if (first_cmd_idx < 0) first_cmd_idx = dst;
                    filtered_argv[dst++] = argv[i];
                }
            }
            filtered_argv[dst] = NULL;
            eff_argc = dst;
            eff_argv = filtered_argv;
        }
    }

    /* 2. Empty args -> agent-first JSON help (or text when FRDC_FORMAT=text) */
    if (eff_argc <= 1) {
        if (ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok)) {
            if (format_text) {
                emit_top_help_text(&pack);
            } else {
                emit_help_json(&pack);
            }
            frdc_pack_free(&pack);
            free(filtered_argv);
            return 0;
        }
        int rc = frdc_exec_engine_direct(engine_path, eff_argc, eff_argv);
        free(filtered_argv);
        return rc;
    }

    /* 3. Fast-path --version (zero pack load, ONLY when no command token is present) */
    if (saw_version && first_cmd_idx < 0 && !saw_warranty_or_cond && !format_other) {
        int ver_ok = 1;
        int ver_saw_fmt = 0;
        for (int i = 1; i < eff_argc; i++) {
            const char *tok = eff_argv[i];
            if (!tok || strncmp(tok, "--", 2) != 0) { ver_ok = 0; break; }
            char flag[64];
            const char *inline_val = split_flag_val(tok, flag, sizeof(flag));
            if (strcmp(flag, "--version") == 0) {
                if (inline_val) { ver_ok = 0; break; }
            } else if (strcmp(flag, "--no-daemon") == 0) {
                if (inline_val) {
                    int bv = 0;
                    if (parse_bool_str_local(inline_val, &bv) != 0) { ver_ok = 0; break; }
                }
            } else if (is_format_flag(flag)) {
                if (ver_saw_fmt) { ver_ok = 0; break; }
                ver_saw_fmt = 1;
                const char *fv = inline_val;
                if (!fv) {
                    if (i + 1 >= eff_argc || !eff_argv[i + 1] || strncmp(eff_argv[i + 1], "--", 2) == 0) {
                        ver_ok = 0;
                        break;
                    }
                    fv = eff_argv[++i];
                }
                char fl[32];
                str_trim_lower(fv, fl, sizeof(fl));
                if (strcmp(fl, "json") != 0 && strcmp(fl, "text") != 0) { ver_ok = 0; break; }
            } else {
                ver_ok = 0;
                break;
            }
        }
        if (ver_ok) {
            (void)ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok);
            emit_version_envelope(pack_ok ? &pack : NULL, format_text, frdc_monotonic_ms() - t0);
            frdc_pack_free(&pack);
            free(filtered_argv);
            return 0;
        }
    }

    /* 4. Fast-path --help (top-level, <prefix>, or <op> --help; strict flag & choice validation) */
    if (saw_help && !saw_warranty_or_cond) {
        int scan_end = (first_cmd_idx >= 0) ? first_cmd_idx : eff_argc;
        (void)ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok);
        if (validate_help_flag_range(pack_ok ? &pack : NULL, NULL, 1, scan_end, eff_argv, t0) != 0) {
            frdc_pack_free(&pack);
            free(filtered_argv);
            return 2;
        }
        if (pack_ok && !format_other) {
            if (first_cmd_idx >= 0) {
                const char *ctoks[3];
                int ntoks = 0;
                int after_cmd = first_cmd_idx;
                for (int i = first_cmd_idx; i < eff_argc && ntoks < 3; i++) {
                    if (!eff_argv[i] || strncmp(eff_argv[i], "--", 2) == 0) break;
                    ctoks[ntoks++] = eff_argv[i];
                    after_cmd = i + 1;
                }
                while (after_cmd < eff_argc && eff_argv[after_cmd] &&
                       strncmp(eff_argv[after_cmd], "--", 2) != 0) {
                    after_cmd++;
                }

                yyjson_val *matched_op = NULL;
                char matched_id[256];
                matched_id[0] = '\0';
                for (int k = ntoks; k >= 1; k--) {
                    char cand[256];
                    cand[0] = '\0';
                    for (int j = 0; j < k; j++) {
                        size_t cl = strlen(cand);
                        snprintf(cand + cl, sizeof(cand) - cl, "%s%s", (j > 0) ? "." : "", ctoks[j]);
                    }
                    yyjson_val *found = pack_find_op(&pack, cand);
                    if (found != NULL) {
                        matched_op = found;
                        snprintf(matched_id, sizeof(matched_id), "%s", cand);
                        break;
                    }
                }

                if (validate_help_flag_range(&pack, matched_op, after_cmd, eff_argc, eff_argv, t0) != 0) {
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return 2;
                }

                if (matched_op != NULL) {
                    if (format_text) {
                        emit_op_help_text(matched_op);
                    } else {
                        yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
                        if (doc) {
                            char ec[64], em[512], eh[1024];
                            yyjson_mut_val *res = frdc_build_schema_json(
                                doc, &pack, FRDC_PILLAR_ALL_MASK, NULL, matched_id, NULL, 15,
                                ec, sizeof(ec), em, sizeof(em), eh, sizeof(eh));
                            if (res) {
                                yyjson_mut_doc_set_root(doc, res);
                                write_mut_doc_stdout(doc);
                            }
                            yyjson_mut_doc_free(doc);
                        }
                    }
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return 0;
                }

                char full_dot[256];
                char full_space[256];
                full_dot[0] = '\0';
                full_space[0] = '\0';
                for (int j = 0; j < ntoks; j++) {
                    size_t dl = strlen(full_dot);
                    size_t sl = strlen(full_space);
                    snprintf(full_dot + dl, sizeof(full_dot) - dl, "%s%s", (j > 0) ? "." : "", ctoks[j]);
                    snprintf(full_space + sl, sizeof(full_space) - sl, "%s%s", (j > 0) ? " " : "", ctoks[j]);
                }
                if (pack_has_prefix_ops(&pack, full_dot)) {
                    if (format_text) {
                        emit_prefix_help_text(&pack, full_dot);
                    } else {
                        emit_prefix_help_json(&pack, full_dot);
                    }
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return 0;
                }

                if (!emit_suggested_op_error(
                        &pack, "", "usage/unknown-command", "command", full_space,
                        FRDC_PILLAR_ALL_MASK, NULL, t0)) {
                    char msg[320];
                    snprintf(msg, sizeof(msg), "Unknown command '%s'.", full_space);
                    frdc_emit_error_envelope(
                        &pack, "", "usage/unknown-command", 2, 0, msg,
                        "command", NULL, full_space,
                        "Run 'frdc schema' to inspect enabled pillars and operations.",
                        frdc_monotonic_ms() - t0);
                }
                frdc_pack_free(&pack);
                free(filtered_argv);
                return 2;
            }

            if (format_text) {
                emit_top_help_text(&pack);
            } else {
                emit_help_json(&pack);
            }
            frdc_pack_free(&pack);
            free(filtered_argv);
            return 0;
        }
    }

    /* 5. Fast-path `schema`, `serve --mcp`, `skill print|install`, and `daemon start|status|stop|restart` */
    if (first_cmd_idx >= 0 && !saw_warranty_or_cond && !saw_version && !saw_help) {
        const char *cmd = eff_argv[first_cmd_idx];
        if (strcmp(cmd, "schema") == 0 && !format_other) {
            int rc = handle_schema_cli(
                exe_dir, &pack, &pack_attempted, &pack_ok,
                eff_argc, eff_argv, first_cmd_idx, format_text, t0);
            if (rc >= 0) {
                frdc_pack_free(&pack);
                free(filtered_argv);
                return rc;
            }
        } else if (strcmp(cmd, "serve") == 0 &&
                   ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok)) {
            int rc = handle_serve_cli(&pack, engine_path, eff_argc, eff_argv, first_cmd_idx, saw_no_daemon, t0);
            if (rc >= 0) {
                frdc_pack_free(&pack);
                free(filtered_argv);
                return rc;
            }
        } else if (!format_other &&
                   (strcmp(cmd, "skill") == 0 ||
                    strcmp(cmd, "skill.print") == 0 ||
                    strcmp(cmd, "skill.install") == 0) &&
                   ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok) &&
                   pack.skill_bundle != NULL) {
            int rc = handle_skill_cli(&pack, eff_argc, eff_argv, first_cmd_idx, t0);
            if (rc >= 0) {
                frdc_pack_free(&pack);
                free(filtered_argv);
                return rc;
            }
        } else if (!format_other) {
            if (strcmp(cmd, "daemon.start") == 0 ||
                (strcmp(cmd, "daemon") == 0 && first_cmd_idx + 1 < eff_argc &&
                 eff_argv[first_cmd_idx + 1] && strcmp(eff_argv[first_cmd_idx + 1], "start") == 0)) {
                int rc = frdc_daemon_start_cli(
                    pack_ok ? &pack : NULL, engine_path, eff_argc, eff_argv, first_cmd_idx, format_text, t0);
                if (rc >= 0) {
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return rc;
                }
            } else if (strcmp(cmd, "daemon.status") == 0 ||
                (strcmp(cmd, "daemon") == 0 && first_cmd_idx + 1 < eff_argc &&
                 eff_argv[first_cmd_idx + 1] && strcmp(eff_argv[first_cmd_idx + 1], "status") == 0)) {
                int rc = daemon_control_cli(
                    pack_ok ? &pack : NULL, eff_argc, eff_argv, first_cmd_idx, format_text, t0, 0);
                if (rc >= 0) {
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return rc;
                }
            } else if (strcmp(cmd, "daemon.stop") == 0 ||
                       (strcmp(cmd, "daemon") == 0 && first_cmd_idx + 1 < eff_argc &&
                        eff_argv[first_cmd_idx + 1] && strcmp(eff_argv[first_cmd_idx + 1], "stop") == 0)) {
                int rc = daemon_control_cli(
                    pack_ok ? &pack : NULL, eff_argc, eff_argv, first_cmd_idx, format_text, t0, 1);
                if (rc >= 0) {
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return rc;
                }
            } else if (strcmp(cmd, "daemon.restart") == 0 ||
                       (strcmp(cmd, "daemon") == 0 && first_cmd_idx + 1 < eff_argc &&
                        eff_argv[first_cmd_idx + 1] && strcmp(eff_argv[first_cmd_idx + 1], "restart") == 0)) {
                int rc = daemon_restart_cli_impl(
                    pack_ok ? &pack : NULL, engine_path, eff_argc, eff_argv, first_cmd_idx, format_text, t0);
                if (rc >= 0) {
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return rc;
                }
            } else if (!format_text && (strcmp(cmd, "job") == 0 || strncmp(cmd, "job.", 4) == 0)) {
                int rc = handle_job_cli(
                    pack_ok ? &pack : NULL, engine_path, eff_argc, eff_argv,
                    first_cmd_idx, saw_no_daemon, t0);
                if (rc >= 0) {
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return rc;
                }
            }
        }
    }

    /* 5b. Fast-path incomplete command prefixes & alias-aware unknown-command self-healing */
    if (first_cmd_idx >= 0 && !saw_warranty_or_cond && !saw_version && !saw_help &&
        !format_other &&
        ensure_pack_loaded(exe_dir, &pack, &pack_attempted, &pack_ok)) {
        int lead_rc = check_leading_flags_fastpath(&pack, "", eff_argc, eff_argv, first_cmd_idx, 1, NULL, NULL, t0);
        if (lead_rc == 0) {
            const char *ctoks[3];
            int ntoks = 0;
            for (int i = first_cmd_idx; i < eff_argc && ntoks < 3; i++) {
                if (!eff_argv[i] || strncmp(eff_argv[i], "--", 2) == 0) break;
                ctoks[ntoks++] = eff_argv[i];
            }
            int found_any = 0;
            for (int k = ntoks; k >= 1; k--) {
                char cand[256];
                cand[0] = '\0';
                for (int j = 0; j < k; j++) {
                    size_t cl = strlen(cand);
                    snprintf(cand + cl, sizeof(cand) - cl, "%s%s", (j > 0) ? "." : "", ctoks[j]);
                }
                if (pack_find_op(&pack, cand) != NULL) {
                    found_any = 1;
                    break;
                }
            }
            if (!found_any && ntoks > 0) {
                char full_dot[256], full_space[256];
                full_dot[0] = '\0';
                full_space[0] = '\0';
                for (int j = 0; j < ntoks; j++) {
                    size_t dl = strlen(full_dot);
                    size_t sl = strlen(full_space);
                    snprintf(full_dot + dl, sizeof(full_dot) - dl, "%s%s", (j > 0) ? "." : "", ctoks[j]);
                    snprintf(full_space + sl, sizeof(full_space) - sl, "%s%s", (j > 0) ? " " : "", ctoks[j]);
                }
                if (pack_has_prefix_ops(&pack, full_dot)) {
                    emit_incomplete_prefix_error(&pack, full_dot, full_space, t0);
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return 2;
                }
                if (emit_suggested_op_error(
                        &pack, "", "usage/unknown-command", "command", full_space,
                        FRDC_PILLAR_ALL_MASK, NULL, t0)) {
                    frdc_pack_free(&pack);
                    free(filtered_argv);
                    return 2;
                }
            }
        }
    }

    /* 6. Compute / DAG / stateful commands: route via FRDIPC daemon/overwatch (default ON)
     *    unless --no-daemon, FRDC_DAEMON=0, or `daemon` lifecycle subcommand. */
    int is_daemon_mgmt = 0;
    if (first_cmd_idx >= 0) {
        const char *cmd = eff_argv[first_cmd_idx];
        if (strcmp(cmd, "daemon") == 0 || strncmp(cmd, "daemon.", 7) == 0) {
            is_daemon_mgmt = 1;
        }
    }

    frdc_pack_free(&pack);

    if (!is_daemon_mgmt && frdc_daemon_enabled(saw_no_daemon)) {
        int daemon_exit = 0;
        if (frdc_daemon_exec(engine_path, eff_argc, eff_argv, &daemon_exit) == 0) {
            free(filtered_argv);
            return daemon_exit;
        }
    }

    {
        int rc = frdc_exec_engine_direct(engine_path, eff_argc, eff_argv);
        free(filtered_argv);
        return rc;
    }
}

#if defined(_WIN32) && (defined(UNICODE) || defined(_UNICODE))
int wmain(int argc, wchar_t **wargv) {
    char **argv = (char **)calloc((size_t)argc + 1U, sizeof(char *));
    if (!argv) return 1;
    for (int i = 0; i < argc; i++) {
        int n = WideCharToMultiByte(CP_UTF8, 0, wargv[i], -1, NULL, 0, NULL, NULL);
        if (n <= 0) {
            for (int j = 0; j < i; j++) free(argv[j]);
            free(argv);
            return 1;
        }
        argv[i] = (char *)malloc((size_t)n);
        if (!argv[i] || WideCharToMultiByte(CP_UTF8, 0, wargv[i], -1, argv[i], n, NULL, NULL) <= 0) {
            for (int j = 0; j <= i; j++) free(argv[j]);
            free(argv);
            return 1;
        }
    }
    int rc = frdc_run_main(argc, argv);
    for (int i = 0; i < argc; i++) free(argv[i]);
    free(argv);
    return rc;
}
#else
int main(int argc, char **argv) {
    return frdc_run_main(argc, argv);
}
#endif
