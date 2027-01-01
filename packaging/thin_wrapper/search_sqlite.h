/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#ifndef FRDC_SEARCH_SQLITE_H
#define FRDC_SEARCH_SQLITE_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32) || defined(__CYGWIN__)
#  if defined(FRDC_SQLITE_BUILD_SHARED)
#    define FRDC_SQLITE_API __declspec(dllexport)
#  elif defined(FRDC_SQLITE_USE_SHARED)
#    define FRDC_SQLITE_API __declspec(dllimport)
#  else
#    define FRDC_SQLITE_API
#  endif
#else
#  if defined(__GNUC__) && __GNUC__ >= 4 && defined(FRDC_SQLITE_BUILD_SHARED)
#    define FRDC_SQLITE_API __attribute__((visibility("default")))
#  else
#    define FRDC_SQLITE_API
#  endif
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* Status codes returned by frdc_search_* functions. */
#define FRDC_SEARCH_OK          0
#define FRDC_SEARCH_ERR_ARGS   -1
#define FRDC_SEARCH_ERR_OPEN   -2
#define FRDC_SEARCH_ERR_SQL    -3
#define FRDC_SEARCH_ERR_NOMEM  -4

/*
 * Schema contract (frdc_search.sqlite, PRAGMA user_version = 210):
 *   meta(key/value or metadata columns)
 *   strict_aliases(alias_norm, op_id, priority, match_kind,
 *                  implied_params_json, required_flags_hint, note) WITHOUT ROWID
 *     - priority: higher numeric value ranks first on alias ties.
 *     - match_kind: 'acronym' | 'virtual_op' | 'param_choice'.
 *   ops(op_row, op_id, path_json, pillar, pillar_bit, authority,
 *       accepts_handle, produces_handle, supports_plot, upstream_fn,
 *       summary, tags_json, primary_concept_id,
 *       flags_json, bool_flags_json)               [flag cols optional on older DBs]
 *   concepts(concept_id, title, phrases_json, summary)          [optional]
 *   concept_ops(concept_id, op_id, rank, role)                  [optional]
 *   workflow_edges(from_op_id, to_op_id, relation, weight)      [optional]
 *   ops_exact_fts(op_id, path_tokens, aliases_and_tags,
 *                 choices_and_flags, authors)  [rowid = ops.op_row]
 *   ops_prose_fts(summary, param_descriptions, concept_context) [rowid = ops.op_row]
 *   okf_concepts(okf_row, okf_id, title, summary, domain,
 *                primary_ops_json, body_md, source_url)       [optional Tier 3]
 *   okf_fts(okf_id, title, summary, domain, tags, body_md)    [optional Tier 3]
 *
 * All query functions open db_path strictly read-only via SQLite URI
 * (?immutable=1), quote every FTS5 token safely, and never append prefix '*'
 * to tokens shorter than 4 Unicode codepoints.
 */

/*
 * Run unified Tier 1 (strict_aliases) + Tier 2 (concepts + two-table BM25 +
 * authority prior + workflow_edges) + optional Tier 3 (okf_fts) search.
 * Caller must release *out_json using frdc_search_free().
 */
FRDC_SQLITE_API int frdc_search_query_json(
    const char *db_path,
    const char *query_utf8,
    uint32_t pillar_mask,
    int limit,
    int include_okf,
    char **out_json,
    size_t *out_len);

/*
 * Resolve an unknown or virtual operation ID (e.g. "estimate.regression.ols",
 * "estimate.panel.fe", "test.dm") or suggest nearest matching ops with
 * RFC 6902 suggested_patch entries.
 * Caller must release *out_json using frdc_search_free().
 */
FRDC_SQLITE_API int frdc_search_suggest_op_json(
    const char *db_path,
    const char *attempted_utf8,
    uint32_t pillar_mask,
    char **out_json,
    size_t *out_len);

/*
 * Read a concept graph node and its pillar-filtered ranked operations,
 * enriching from or falling back to optional Tier-3 okf_concepts when present.
 * Caller must release *out_json using frdc_search_free().
 */
FRDC_SQLITE_API int frdc_search_read_concept_json(
    const char *db_path,
    const char *concept_id_utf8,
    uint32_t pillar_mask,
    char **out_json,
    size_t *out_len);

/*
 * Read a full Tier-3 OKF v0.3 concept card (including markdown body_md) by
 * okf_id from optional okf_concepts.
 * Caller must release *out_json using frdc_search_free().
 */
FRDC_SQLITE_API int frdc_search_read_okf_json(
    const char *db_path,
    const char *okf_id_utf8,
    char **out_json,
    size_t *out_len);

/* Free a buffer returned by any frdc_search_*_json function. NULL is a no-op. */
FRDC_SQLITE_API void frdc_search_free(char *ptr);

/* -------------------------------------------------------------------------
 * Minimal build-time writer C ABI (exported explicitly for Windows DLLs)
 * ------------------------------------------------------------------------- */

typedef struct sqlite3 frdc_sqlite_db;
typedef struct sqlite3_stmt frdc_sqlite_stmt;

FRDC_SQLITE_API int frdc_sqlite_open_rw(const char *path_utf8, frdc_sqlite_db **out_db);
FRDC_SQLITE_API int frdc_sqlite_close(frdc_sqlite_db *db);
FRDC_SQLITE_API int frdc_sqlite_exec(frdc_sqlite_db *db, const char *sql_utf8);
FRDC_SQLITE_API int frdc_sqlite_prepare(
    frdc_sqlite_db *db,
    const char *sql_utf8,
    frdc_sqlite_stmt **out_stmt);
FRDC_SQLITE_API int frdc_sqlite_bind_text(
    frdc_sqlite_stmt *stmt,
    int idx,
    const char *text_utf8,
    int n_bytes);
FRDC_SQLITE_API int frdc_sqlite_bind_int64(frdc_sqlite_stmt *stmt, int idx, int64_t val);
FRDC_SQLITE_API int frdc_sqlite_bind_double(frdc_sqlite_stmt *stmt, int idx, double val);
FRDC_SQLITE_API int frdc_sqlite_bind_null(frdc_sqlite_stmt *stmt, int idx);
FRDC_SQLITE_API int frdc_sqlite_step(frdc_sqlite_stmt *stmt);
FRDC_SQLITE_API int frdc_sqlite_reset(frdc_sqlite_stmt *stmt);
FRDC_SQLITE_API int frdc_sqlite_clear_bindings(frdc_sqlite_stmt *stmt);
FRDC_SQLITE_API int frdc_sqlite_finalize(frdc_sqlite_stmt *stmt);
FRDC_SQLITE_API const char *frdc_sqlite_errmsg(frdc_sqlite_db *db);
FRDC_SQLITE_API int frdc_sqlite_column_count(frdc_sqlite_stmt *stmt);
FRDC_SQLITE_API int frdc_sqlite_column_type(frdc_sqlite_stmt *stmt, int col);
FRDC_SQLITE_API const char *frdc_sqlite_column_text(frdc_sqlite_stmt *stmt, int col);
FRDC_SQLITE_API int64_t frdc_sqlite_column_int64(frdc_sqlite_stmt *stmt, int col);
FRDC_SQLITE_API double frdc_sqlite_column_double(frdc_sqlite_stmt *stmt, int col);

#ifdef __cplusplus
}
#endif

#endif /* FRDC_SEARCH_SQLITE_H */
