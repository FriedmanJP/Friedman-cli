/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#ifndef FRDC_OVERWATCH_JOBS_H
#define FRDC_OVERWATCH_JOBS_H

#include <stddef.h>
#include <stdint.h>

#include "frdc_thin.h"

#ifdef __cplusplus
extern "C" {
#endif

#define OW_JOB_TABLE_CAP          1024U
#define OW_JOB_ID_MAX             48U
#define OW_JOB_MAX_WAITERS        128U
#define OW_JOB_MAX_WAIT_IDS       128U
#define OW_JOB_INLINE_MAX_ONE     (256U * 1024U)
#define OW_JOB_INLINE_MAX_TOTAL   (8U * 1024U * 1024U)
#define OW_JOB_RESULTS_MAX_BYTES  (256ULL * 1024ULL * 1024ULL)
#define OW_JOB_RESULTS_MAX_AGE_MS (3600ULL * 1000ULL)
#define OW_JOB_WAL_COMPACT_BYTES  (16U * 1024U * 1024U)
#define OW_JOB_PRUNE_INTERVAL_MS  60000ULL

typedef enum {
    OW_AJOB_QUEUED    = 0,
    OW_AJOB_RUNNING   = 1,
    OW_AJOB_SUCCEEDED = 2,
    OW_AJOB_FAILED    = 3,
    OW_AJOB_CANCELLED = 4
} ow_ajob_state_t;

typedef struct {
    int             used;
    char            job_id[OW_JOB_ID_MAX];
    ow_ajob_state_t state;
    char            agent_id[64];
    int             lane; /* 1=L1, 2=L2, 3=L3 */
    char            op[96];
    uint64_t        created_ms;
    uint64_t        started_ms;
    uint64_t        finished_ms;
    int             exit_code;
    char            error_code[64];
    char            error_message[256];
    char           *result_path;
    char           *result_inline;
    size_t          result_inline_len;
    uint64_t        result_inline_seq;
    uint64_t        result_bytes;
    int             has_result_file;
    uint64_t        dispatch_id;
    int             queue_position;
    uint64_t        last_touch_seq;
} ow_async_job_t;

typedef struct {
    int      active;
    int      client_idx;
    uint32_t client_gen;
    uint8_t  wire_version;
    uint64_t stream_id;
    int      mode_any;    /* 0 = all, 1 = any */
    int      emit_result; /* 1 = include terminal result payloads */
    uint64_t deadline_ms; /* monotonic ms from frdc_sys_now_ms() */
    size_t   n_ids;
    char   (*job_ids)[OW_JOB_ID_MAX];
} ow_job_waiter_t;

typedef void (*ow_job_send_fn)(
    void *broker_ctx,
    int client_idx,
    uint32_t client_gen,
    uint8_t wire_version,
    uint8_t msg_type,
    uint64_t stream_id,
    yyjson_mut_doc *doc);

typedef struct {
    char             state_dir[FRDC_PATH_MAX];
    char             wal_path[FRDC_PATH_MAX];
    char             results_dir[FRDC_PATH_MAX];
    int              dirs_ready;
    uint64_t         last_id_ms;
    uint32_t         id_seq;
    uint64_t         touch_seq;
    uint64_t         inline_seq;
    size_t           inline_total_bytes;
    uint64_t         last_prune_mono_ms;
    uint64_t         wal_approx_bytes;
    ow_async_job_t  *jobs;
    ow_job_waiter_t  waiters[OW_JOB_MAX_WAITERS];
    ow_job_send_fn   send_fn;
    void            *broker_ctx;
} ow_job_mgr_t;

uint64_t    ow_jobs_epoch_ms(void);
const char *ow_ajob_state_name(ow_ajob_state_t st);
int         ow_ajob_is_terminal(ow_ajob_state_t st);

int  ow_jobs_init(ow_job_mgr_t *mgr, ow_job_send_fn send_fn, void *broker_ctx);
void ow_jobs_destroy(ow_job_mgr_t *mgr);

ow_async_job_t *ow_jobs_create(
    ow_job_mgr_t *mgr,
    const char *agent_id,
    int lane,
    const char *op,
    int queue_position,
    int already_running,
    uint64_t dispatch_id);

ow_async_job_t *ow_jobs_find(ow_job_mgr_t *mgr, const char *job_id);

void ow_jobs_mark_running(ow_job_mgr_t *mgr, const char *job_id, uint64_t dispatch_id);

void ow_jobs_mark_terminal(
    ow_job_mgr_t *mgr,
    const char *job_id,
    ow_ajob_state_t term_state,
    int exit_code,
    const char *error_code,
    const char *error_message,
    const char *result_text,
    size_t result_len);

void ow_jobs_cancel_client_waiters(ow_job_mgr_t *mgr, int client_idx, uint32_t client_gen);

void ow_jobs_tick(ow_job_mgr_t *mgr, uint64_t now_mono_ms);

uint64_t ow_jobs_next_waiter_deadline_ms(const ow_job_mgr_t *mgr);

int ow_jobs_register_waiter(
    ow_job_mgr_t *mgr,
    int client_idx,
    uint32_t client_gen,
    uint8_t wire_version,
    uint64_t stream_id,
    const char *const *job_ids,
    size_t n_ids,
    int mode_any,
    int emit_result,
    uint64_t timeout_ms,
    uint64_t now_mono_ms);

yyjson_mut_doc *ow_jobs_build_accepted_doc(const ow_async_job_t *j);
yyjson_mut_doc *ow_jobs_build_status_doc(ow_job_mgr_t *mgr, const char *job_id);
yyjson_mut_doc *ow_jobs_build_result_doc(ow_job_mgr_t *mgr, const char *job_id);
yyjson_mut_doc *ow_jobs_build_list_doc(
    ow_job_mgr_t *mgr,
    const char *status_filter,
    const char *agent_filter,
    int limit);

#ifdef __cplusplus
}
#endif

#endif /* FRDC_OVERWATCH_JOBS_H */
