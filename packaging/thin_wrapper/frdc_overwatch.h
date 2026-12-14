/*
 * Friedman-cli
 * Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
 *
 * This file is part of Friedman-cli.
 * Licensed under GPL-3.0-only. See LICENSE for details.
 */

#ifndef FRDC_OVERWATCH_H
#define FRDC_OVERWATCH_H

#include <stddef.h>
#include <stdint.h>

#include "frdc_thin.h"
#include "frdc_hw_detect.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    FRDC_MEM_PRESSURE_NONE = 0,
    FRDC_MEM_PRESSURE_WARN = 1,
    FRDC_MEM_PRESSURE_CRIT = 2
} frdc_mem_pressure_t;

typedef enum {
    FRDC_EV_NONE = 0,
    FRDC_EV_CLIENT_ACCEPT = 1,
    FRDC_EV_WORKER_ACCEPT = 2,
    FRDC_EV_READ = 3,
    FRDC_EV_WRITE = 4,
    FRDC_EV_CLOSE = 5,
    FRDC_EV_WORKER_EXIT = 6,
    FRDC_EV_SIGNAL = 7
} frdc_ev_kind_t;

typedef struct {
    frdc_ev_kind_t kind;
    uintptr_t      tag;
    intptr_t       handle;
    const uint8_t *data;   /* Windows IOCP delivers completed read buffer here; NULL on POSIX */
    size_t         len;
    int            status; /* exit code for WORKER_EXIT, errno/error on CLOSE */
} frdc_ow_event_t;

typedef struct {
    uint64_t pid;
    uint64_t pgid;
    intptr_t proc_handle;
    intptr_t listen_handle;
    intptr_t ipc_handle;
    int      alive;
    int      numa_node;
    char     pipe_path[256];
} frdc_sys_worker_t;

typedef struct {
    const char *engine_path;
    int         worker_index;
    int         t_def;
    int         t_int;
    int         gc_mark;
    int         gc_sweep;
    uint64_t    heap_hint_mb;
    uint64_t    worker_budget_mb;
    uint64_t    cache_max_mb;
    int         blas_threads;
    int         numa_node;
    int         numa_pin;
    int         objcache_enabled;
} frdc_worker_spawn_spec_t;

typedef struct frdc_ow_loop frdc_ow_loop_t;

uint64_t frdc_sys_now_ms(void);
uint64_t frdc_sys_worker_rss_mb(const frdc_sys_worker_t *w, int accurate);
frdc_mem_pressure_t frdc_sys_host_mem_pressure(uint64_t *used_mb, uint64_t *limit_mb);

frdc_ow_loop_t *frdc_sys_loop_create(const char *listen_path, char *err_buf, size_t err_cap);
void frdc_sys_loop_destroy(frdc_ow_loop_t *loop);

int frdc_sys_loop_add_conn(frdc_ow_loop_t *loop, intptr_t handle, uintptr_t tag);
int frdc_sys_loop_del_conn(frdc_ow_loop_t *loop, intptr_t handle);
int frdc_sys_loop_set_write(frdc_ow_loop_t *loop, intptr_t handle, int want_write);

/* POSIX non-blocking read (returns 0 on data/EAGAIN with *nread >= 0, -1 on EOF/error).
 * On Windows IOCP, FRDC_EV_READ already delivers (ev.data, ev.len); frdc_sys_conn_read returns 0 with *nread=0. */
int frdc_sys_conn_read(intptr_t handle, uint8_t *buf, size_t cap, int64_t *nread);

/* Write bytes: on POSIX non-blocking write() returning partial *written;
 * on Windows IOCP posts overlapped WriteFile (copying buf internally) and sets *written = len (returns 0). */
int frdc_sys_conn_write(
    frdc_ow_loop_t *loop,
    intptr_t handle,
    uintptr_t tag,
    const uint8_t *buf,
    size_t len,
    size_t *written);

void frdc_sys_conn_close(frdc_ow_loop_t *loop, intptr_t handle);

int frdc_sys_spawn_worker(
    frdc_ow_loop_t *loop,
    const frdc_worker_spawn_spec_t *spec,
    uintptr_t worker_tag,
    frdc_sys_worker_t *out,
    char *err_buf,
    size_t err_cap);

void frdc_sys_worker_update_pid(frdc_sys_worker_t *w, uint64_t real_pid);
void frdc_sys_worker_kill(frdc_sys_worker_t *w, int hard);
void frdc_sys_worker_close(frdc_ow_loop_t *loop, frdc_sys_worker_t *w);

int frdc_sys_loop_wait(
    frdc_ow_loop_t *loop,
    frdc_ow_event_t *events,
    int max_events,
    int timeout_ms);

int frdc_overwatch_main(const frdc_pack_t *pack, const char *engine_path, int argc, char **argv);

#ifdef __cplusplus
}
#endif

#endif /* FRDC_OVERWATCH_H */
