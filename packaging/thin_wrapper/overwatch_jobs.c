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
#  include <dirent.h>
#  include <sys/stat.h>
#  include <time.h>
#  include <unistd.h>
#endif

#include "overwatch_jobs.h"

/* -------------------------------------------------------------------------
 * Portable clock, string, path, and atomic file I/O utilities
 * ------------------------------------------------------------------------- */

uint64_t ow_jobs_epoch_ms(void) {
#ifdef _WIN32
    FILETIME ft;
    ULARGE_INTEGER ui;
    GetSystemTimeAsFileTime(&ft);
    ui.LowPart = ft.dwLowDateTime;
    ui.HighPart = ft.dwHighDateTime;
    if (ui.QuadPart < 116444736000000000ULL) return 0ULL;
    return (uint64_t)((ui.QuadPart - 116444736000000000ULL) / 10000ULL);
#else
    struct timespec ts;
    memset(&ts, 0, sizeof(ts));
    if (clock_gettime(CLOCK_REALTIME, &ts) != 0) return 0ULL;
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
#endif
}

const char *ow_ajob_state_name(ow_ajob_state_t st) {
    switch (st) {
        case OW_AJOB_QUEUED:    return "queued";
        case OW_AJOB_RUNNING:   return "running";
        case OW_AJOB_SUCCEEDED: return "succeeded";
        case OW_AJOB_FAILED:    return "failed";
        case OW_AJOB_CANCELLED: return "cancelled";
        default:                return "failed";
    }
}

int ow_ajob_is_terminal(ow_ajob_state_t st) {
    return (st == OW_AJOB_SUCCEEDED || st == OW_AJOB_FAILED || st == OW_AJOB_CANCELLED) ? 1 : 0;
}

static int jobs_parse_state(const char *s, ow_ajob_state_t *out) {
    if (!s || !out) return 0;
    if (strcmp(s, "queued") == 0) { *out = OW_AJOB_QUEUED; return 1; }
    if (strcmp(s, "running") == 0) { *out = OW_AJOB_RUNNING; return 1; }
    if (strcmp(s, "succeeded") == 0 || strcmp(s, "done") == 0 || strcmp(s, "ok") == 0) {
        *out = OW_AJOB_SUCCEEDED;
        return 1;
    }
    if (strcmp(s, "failed") == 0 || strcmp(s, "error") == 0) {
        *out = OW_AJOB_FAILED;
        return 1;
    }
    if (strcmp(s, "cancelled") == 0 || strcmp(s, "canceled") == 0) {
        *out = OW_AJOB_CANCELLED;
        return 1;
    }
    return 0;
}

static uint64_t jobs_self_pid(void) {
#ifdef _WIN32
    return (uint64_t)GetCurrentProcessId();
#else
    return (uint64_t)getpid();
#endif
}

static char *jobs_strdup_n(const char *s, size_t n) {
    char *p = (char *)malloc(n + 1U);
    if (!p) return NULL;
    if (n > 0U && s) memcpy(p, s, n);
    p[n] = '\0';
    return p;
}

static char *jobs_strdup(const char *s) {
    if (!s) return NULL;
    return jobs_strdup_n(s, strlen(s));
}

static void jobs_trim_copy(const char *src, char *dst, size_t cap) {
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

static int jobs_join_path(char *out, size_t cap, const char *dir, const char *name) {
    if (!out || cap == 0U || !dir || !name) return -1;
    size_t dlen = strlen(dir);
    size_t nlen = strlen(name);
#ifdef _WIN32
    char sep = '\\';
    while (dlen > 1U && (dir[dlen - 1U] == '\\' || dir[dlen - 1U] == '/')) {
        if (dlen == 3U && dir[1] == ':') break;
        dlen--;
    }
#else
    char sep = '/';
    while (dlen > 1U && dir[dlen - 1U] == '/') dlen--;
#endif
    int need_sep = (dlen > 0U && dir[dlen - 1U] != '/' && dir[dlen - 1U] != '\\') ? 1 : 0;
    size_t total = dlen + (size_t)need_sep + nlen;
    if (total + 1U > cap) return -1;
    if (dlen > 0U) memcpy(out, dir, dlen);
    size_t pos = dlen;
    if (need_sep) out[pos++] = sep;
    if (nlen > 0U) memcpy(out + pos, name, nlen);
    out[pos + nlen] = '\0';
    return 0;
}

static void jobs_sanitized_user_tag(char *out, size_t cap) {
#ifdef _WIN32
    const char *raw = getenv("USERNAME");
#else
    const char *raw = getenv("USER");
#endif
    if (!raw || raw[0] == '\0') {
        snprintf(out, cap, "user");
        return;
    }
    size_t w = 0U;
    for (size_t i = 0U; raw[i] != '\0' && w < 16U && w + 1U < cap; i++) {
        unsigned char c = (unsigned char)raw[i];
        out[w++] = (isalnum(c) || c == '_' || c == '-') ? (char)c : '_';
    }
    if (w == 0U) snprintf(out, cap, "user");
    else out[w] = '\0';
}

#ifdef _WIN32
static int jobs_utf8_to_wide(const char *s, wchar_t *wout, int wcap) {
    if (!s || !wout || wcap <= 0) return -1;
    return (MultiByteToWideChar(CP_UTF8, 0, s, -1, wout, wcap) > 0) ? 0 : -1;
}

static FILE *jobs_fopen(const char *path, const char *mode) {
    wchar_t wpath[FRDC_PATH_MAX];
    wchar_t wmode[16];
    if (jobs_utf8_to_wide(path, wpath, (int)FRDC_PATH_MAX) != 0) return NULL;
    if (jobs_utf8_to_wide(mode, wmode, 16) != 0) return NULL;
    return _wfopen(wpath, wmode);
}

static int jobs_file_exists(const char *path) {
    if (!path || path[0] == '\0') return 0;
    wchar_t wpath[FRDC_PATH_MAX];
    if (jobs_utf8_to_wide(path, wpath, (int)FRDC_PATH_MAX) != 0) return 0;
    DWORD attr = GetFileAttributesW(wpath);
    return (attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY)) ? 1 : 0;
}

static int jobs_dir_exists(const char *path) {
    if (!path || path[0] == '\0') return 0;
    wchar_t wpath[FRDC_PATH_MAX];
    if (jobs_utf8_to_wide(path, wpath, (int)FRDC_PATH_MAX) != 0) return 0;
    DWORD attr = GetFileAttributesW(wpath);
    return (attr != INVALID_FILE_ATTRIBUTES && (attr & FILE_ATTRIBUTE_DIRECTORY)) ? 1 : 0;
}

static int jobs_mkdir_p(const char *dir) {
    if (!dir || dir[0] == '\0') return -1;
    char tmp[FRDC_PATH_MAX];
    size_t len = strlen(dir);
    if (len >= sizeof(tmp)) return -1;
    memcpy(tmp, dir, len + 1U);
    while (len > 1U && (tmp[len - 1U] == '\\' || tmp[len - 1U] == '/')) {
        if (len == 3U && tmp[1] == ':') break;
        tmp[--len] = '\0';
    }
    size_t start = (len >= 3U && tmp[1] == ':') ? 3U : 1U;
    for (size_t i = start; i < len; i++) {
        if (tmp[i] == '\\' || tmp[i] == '/') {
            char saved = tmp[i];
            tmp[i] = '\0';
            wchar_t wtmp[FRDC_PATH_MAX];
            if (jobs_utf8_to_wide(tmp, wtmp, (int)FRDC_PATH_MAX) == 0) {
                if (!CreateDirectoryW(wtmp, NULL)) {
                    DWORD err = GetLastError();
                    if (err != ERROR_ALREADY_EXISTS) return -1;
                }
            }
            tmp[i] = saved;
        }
    }
    wchar_t wfull[FRDC_PATH_MAX];
    if (jobs_utf8_to_wide(tmp, wfull, (int)FRDC_PATH_MAX) != 0) return -1;
    if (!CreateDirectoryW(wfull, NULL)) {
        DWORD err = GetLastError();
        if (err != ERROR_ALREADY_EXISTS) return -1;
    }
    return 0;
}

static int jobs_atomic_replace(const char *tmp_path, const char *dest_path) {
    wchar_t wtmp[FRDC_PATH_MAX];
    wchar_t wdest[FRDC_PATH_MAX];
    if (jobs_utf8_to_wide(tmp_path, wtmp, (int)FRDC_PATH_MAX) != 0 ||
        jobs_utf8_to_wide(dest_path, wdest, (int)FRDC_PATH_MAX) != 0) {
        return -1;
    }
    if (MoveFileExW(wtmp, wdest, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        return 0;
    }
    (void)DeleteFileW(wtmp);
    return -1;
}

static void jobs_unlink(const char *path) {
    wchar_t wpath[FRDC_PATH_MAX];
    if (jobs_utf8_to_wide(path, wpath, (int)FRDC_PATH_MAX) == 0) {
        (void)DeleteFileW(wpath);
    }
}
#else
static FILE *jobs_fopen(const char *path, const char *mode) {
    return fopen(path, mode);
}

static int jobs_file_exists(const char *path) {
    if (!path || path[0] == '\0') return 0;
    struct stat st;
    memset(&st, 0, sizeof(st));
    return (stat(path, &st) == 0 && S_ISREG(st.st_mode)) ? 1 : 0;
}

static int jobs_dir_exists(const char *path) {
    if (!path || path[0] == '\0') return 0;
    struct stat st;
    memset(&st, 0, sizeof(st));
    return (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
}

static int jobs_mkdir_p(const char *dir) {
    if (!dir || dir[0] == '\0') return -1;
    char tmp[FRDC_PATH_MAX];
    size_t len = strlen(dir);
    if (len >= sizeof(tmp)) return -1;
    memcpy(tmp, dir, len + 1U);
    while (len > 1U && tmp[len - 1U] == '/') tmp[--len] = '\0';
    for (size_t i = 1U; i < len; i++) {
        if (tmp[i] == '/') {
            tmp[i] = '\0';
            if (mkdir(tmp, 0700) != 0 && errno != EEXIST) return -1;
            tmp[i] = '/';
        }
    }
    if (mkdir(tmp, 0700) != 0 && errno != EEXIST) return -1;
    return 0;
}

static int jobs_atomic_replace(const char *tmp_path, const char *dest_path) {
    if (rename(tmp_path, dest_path) == 0) return 0;
    (void)unlink(tmp_path);
    return -1;
}

static void jobs_unlink(const char *path) {
    if (path) (void)unlink(path);
}
#endif

static int jobs_write_file_atomic(
    const char *dest_path,
    const char *data,
    size_t len,
    uint64_t seq)
{
    if (!dest_path || (!data && len > 0U)) return -1;
    char suffix[64];
    snprintf(suffix, sizeof(suffix), ".tmp.%llu.%llu",
             (unsigned long long)jobs_self_pid(),
             (unsigned long long)seq);
    size_t dlen = strlen(dest_path);
    size_t slen = strlen(suffix);
    if (dlen + slen + 1U > FRDC_PATH_MAX) return -1;

    char tmp_path[FRDC_PATH_MAX];
    memcpy(tmp_path, dest_path, dlen);
    memcpy(tmp_path + dlen, suffix, slen + 1U);

    FILE *fp = jobs_fopen(tmp_path, "wb");
    if (!fp) return -1;
    int ok = 1;
    if (len > 0U && fwrite(data, 1U, len, fp) != len) ok = 0;
    if (fflush(fp) != 0) ok = 0;
    if (fclose(fp) != 0) ok = 0;
    if (!ok) {
        jobs_unlink(tmp_path);
        return -1;
    }
    return jobs_atomic_replace(tmp_path, dest_path);
}

static char *jobs_read_file_all(const char *path, size_t max_bytes, size_t *len_out) {
    if (len_out) *len_out = 0U;
    if (!path || path[0] == '\0') return NULL;

    FILE *fp = jobs_fopen(path, "rb");
    if (!fp) return NULL;

    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return NULL;
    }
    long sz = ftell(fp);
    if (sz < 0 || (unsigned long)sz > (unsigned long)max_bytes) {
        fclose(fp);
        return NULL;
    }
    if (fseek(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return NULL;
    }

    size_t n = (size_t)sz;
    char *buf = (char *)malloc(n + 1U);
    if (!buf) {
        fclose(fp);
        return NULL;
    }
    if (n > 0U && fread(buf, 1U, n, fp) != n) {
        free(buf);
        fclose(fp);
        return NULL;
    }
    fclose(fp);
    buf[n] = '\0';
    if (len_out) *len_out = n;
    return buf;
}

static int jobs_resolve_state_dir(char *out, size_t cap) {
    if (!out || cap < 32U) return -1;
    out[0] = '\0';

    const char *env_state = getenv("FRDC_STATE_DIR");
    if (env_state) {
        jobs_trim_copy(env_state, out, cap);
        if (out[0] != '\0') return 0;
    }

    char user[32];
    jobs_sanitized_user_tag(user, sizeof(user));

#ifdef _WIN32
    const char *local_app = getenv("LOCALAPPDATA");
    if (local_app && local_app[0] != '\0') {
        char p1[FRDC_PATH_MAX];
        if (jobs_join_path(p1, sizeof(p1), local_app, "frdc") == 0 &&
            jobs_join_path(out, cap, p1, "jobs") == 0) {
            return 0;
        }
    }
    const char *tmp = getenv("TEMP");
    if (!tmp || tmp[0] == '\0') tmp = getenv("TMP");
    char tmp_buf[FRDC_PATH_MAX];
    if (!tmp || tmp[0] == '\0') {
        wchar_t wtmp[FRDC_PATH_MAX];
        DWORD n = GetTempPathW((DWORD)FRDC_PATH_MAX, wtmp);
        if (n > 0UL && n < (DWORD)FRDC_PATH_MAX &&
            WideCharToMultiByte(CP_UTF8, 0, wtmp, -1, tmp_buf, (int)sizeof(tmp_buf), NULL, NULL) > 0) {
            tmp = tmp_buf;
        } else {
            tmp = ".";
        }
    }
    char leaf[64];
    snprintf(leaf, sizeof(leaf), "frdc-jobs-%s", user);
    return jobs_join_path(out, cap, tmp, leaf);
#else
    const char *xdg = getenv("XDG_STATE_HOME");
    if (xdg && xdg[0] != '\0') {
        char p1[FRDC_PATH_MAX];
        if (jobs_join_path(p1, sizeof(p1), xdg, "frdc") == 0 &&
            jobs_join_path(out, cap, p1, "jobs") == 0) {
            return 0;
        }
    }
    const char *home = getenv("HOME");
    if (home && home[0] != '\0') {
        char p1[FRDC_PATH_MAX];
        char p2[FRDC_PATH_MAX];
        char p3[FRDC_PATH_MAX];
        if (jobs_join_path(p1, sizeof(p1), home, ".local") == 0 &&
            jobs_join_path(p2, sizeof(p2), p1, "state") == 0 &&
            jobs_join_path(p3, sizeof(p3), p2, "frdc") == 0 &&
            jobs_join_path(out, cap, p3, "jobs") == 0) {
            return 0;
        }
    }
    const char *tmp = getenv("TMPDIR");
    if (!tmp || tmp[0] == '\0') tmp = "/tmp";
    char leaf[64];
    snprintf(leaf, sizeof(leaf), "frdc-jobs-%s", user);
    return jobs_join_path(out, cap, tmp, leaf);
#endif
}

/* -------------------------------------------------------------------------
 * Results directory LRU / age pruning (<= 256 MiB and <= 1 h)
 * ------------------------------------------------------------------------- */

typedef struct {
    char     name[256];
    uint64_t size_bytes;
    uint64_t mtime_ms;
} jobs_file_rec_t;

static int cmp_file_rec_mtime(const void *a, const void *b) {
    const jobs_file_rec_t *fa = (const jobs_file_rec_t *)a;
    const jobs_file_rec_t *fb = (const jobs_file_rec_t *)b;
    if (fa->mtime_ms < fb->mtime_ms) return -1;
    if (fa->mtime_ms > fb->mtime_ms) return 1;
    return strcmp(fa->name, fb->name);
}

static void jobs_clear_result_file_flag(ow_job_mgr_t *mgr, const char *full_path) {
    if (!mgr || !mgr->jobs || !full_path) return;
    for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
        ow_async_job_t *j = &mgr->jobs[i];
        if (j->used && j->result_path && strcmp(j->result_path, full_path) == 0) {
            j->has_result_file = 0;
            break;
        }
    }
}

static void jobs_prune_results_dir(ow_job_mgr_t *mgr, uint64_t now_epoch_ms) {
    if (!mgr || !jobs_dir_exists(mgr->results_dir)) return;

    jobs_file_rec_t *recs = NULL;
    size_t count = 0U;
    size_t cap = 0U;
    uint64_t total_bytes = 0ULL;

#ifdef _WIN32
    char pattern[FRDC_PATH_MAX];
    if (jobs_join_path(pattern, sizeof(pattern), mgr->results_dir, "*.json") != 0) return;
    wchar_t wpat[FRDC_PATH_MAX];
    if (jobs_utf8_to_wide(pattern, wpat, (int)FRDC_PATH_MAX) != 0) return;

    WIN32_FIND_DATAW fd;
    HANDLE hFind = FindFirstFileW(wpat, &fd);
    if (hFind == INVALID_HANDLE_VALUE) return;
    do {
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
        char fname[256];
        int n = WideCharToMultiByte(CP_UTF8, 0, fd.cFileName, -1, fname, (int)sizeof(fname), NULL, NULL);
        if (n <= 0) continue;
        if (strstr(fname, ".tmp.") != NULL) continue;
        size_t flen = strlen(fname);
        if (flen >= sizeof(recs[0].name)) continue;

        ULARGE_INTEGER sz;
        sz.LowPart = fd.nFileSizeLow;
        sz.HighPart = fd.nFileSizeHigh;

        ULARGE_INTEGER ft;
        ft.LowPart = fd.ftLastWriteTime.dwLowDateTime;
        ft.HighPart = fd.ftLastWriteTime.dwHighDateTime;
        uint64_t mtime_ms = (ft.QuadPart >= 116444736000000000ULL)
            ? (uint64_t)((ft.QuadPart - 116444736000000000ULL) / 10000ULL)
            : 0ULL;

        if (now_epoch_ms > mtime_ms && (now_epoch_ms - mtime_ms) > OW_JOB_RESULTS_MAX_AGE_MS) {
            char fpath[FRDC_PATH_MAX];
            if (jobs_join_path(fpath, sizeof(fpath), mgr->results_dir, fname) == 0) {
                jobs_unlink(fpath);
                jobs_clear_result_file_flag(mgr, fpath);
            }
            continue;
        }

        if (count >= cap) {
            size_t ncap = (cap == 0U) ? 64U : (cap * 2U);
            jobs_file_rec_t *nr = (jobs_file_rec_t *)realloc(recs, ncap * sizeof(jobs_file_rec_t));
            if (!nr) break;
            recs = nr;
            cap = ncap;
        }
        memcpy(recs[count].name, fname, flen + 1U);
        recs[count].size_bytes = (uint64_t)sz.QuadPart;
        recs[count].mtime_ms = mtime_ms;
        total_bytes += recs[count].size_bytes;
        count++;
    } while (FindNextFileW(hFind, &fd));
    FindClose(hFind);
#else
    DIR *dp = opendir(mgr->results_dir);
    if (!dp) return;
    struct dirent *de = NULL;
    while ((de = readdir(dp)) != NULL) {
        const char *fname = de->d_name;
        size_t flen = strlen(fname);
        if (flen < 6U || strcmp(fname + flen - 5U, ".json") != 0) continue;
        if (strstr(fname, ".tmp.") != NULL) continue;

        char fpath[FRDC_PATH_MAX];
        if (jobs_join_path(fpath, sizeof(fpath), mgr->results_dir, fname) != 0) continue;
        struct stat st;
        memset(&st, 0, sizeof(st));
        if (stat(fpath, &st) != 0 || !S_ISREG(st.st_mode)) continue;

        uint64_t mtime_ms = (uint64_t)st.st_mtime * 1000ULL;
        if (now_epoch_ms > mtime_ms && (now_epoch_ms - mtime_ms) > OW_JOB_RESULTS_MAX_AGE_MS) {
            jobs_unlink(fpath);
            jobs_clear_result_file_flag(mgr, fpath);
            continue;
        }

        if (flen >= sizeof(recs[0].name)) continue;
        if (count >= cap) {
            size_t ncap = (cap == 0U) ? 64U : (cap * 2U);
            jobs_file_rec_t *nr = (jobs_file_rec_t *)realloc(recs, ncap * sizeof(jobs_file_rec_t));
            if (!nr) break;
            recs = nr;
            cap = ncap;
        }
        memcpy(recs[count].name, fname, flen + 1U);
        recs[count].size_bytes = (st.st_size > 0) ? (uint64_t)st.st_size : 0ULL;
        recs[count].mtime_ms = mtime_ms;
        total_bytes += recs[count].size_bytes;
        count++;
    }
    closedir(dp);
#endif

    if (total_bytes > OW_JOB_RESULTS_MAX_BYTES && count > 0U) {
        qsort(recs, count, sizeof(jobs_file_rec_t), cmp_file_rec_mtime);
        for (size_t i = 0U; i < count && total_bytes > OW_JOB_RESULTS_MAX_BYTES; i++) {
            char fpath[FRDC_PATH_MAX];
            if (jobs_join_path(fpath, sizeof(fpath), mgr->results_dir, recs[i].name) == 0) {
                jobs_unlink(fpath);
                jobs_clear_result_file_flag(mgr, fpath);
            }
            if (total_bytes >= recs[i].size_bytes) total_bytes -= recs[i].size_bytes;
            else total_bytes = 0ULL;
        }
    }
    free(recs);
}

/* -------------------------------------------------------------------------
 * In-memory job slot helpers & NDJSON WAL serialization / replay
 * ------------------------------------------------------------------------- */

static void job_slot_clear(ow_job_mgr_t *mgr, ow_async_job_t *j) {
    if (!j) return;
    if (j->result_inline) {
        if (mgr && mgr->inline_total_bytes >= j->result_inline_len) {
            mgr->inline_total_bytes -= j->result_inline_len;
        } else if (mgr) {
            mgr->inline_total_bytes = 0U;
        }
        free(j->result_inline);
    }
    free(j->result_path);
    memset(j, 0, sizeof(*j));
}

static void job_evict_inline_lru(ow_job_mgr_t *mgr) {
    while (mgr->inline_total_bytes > OW_JOB_INLINE_MAX_TOTAL) {
        int victim = -1;
        uint64_t best_seq = UINT64_MAX;
        for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
            ow_async_job_t *j = &mgr->jobs[i];
            if (j->used && j->result_inline && j->result_inline_seq < best_seq) {
                best_seq = j->result_inline_seq;
                victim = (int)i;
            }
        }
        if (victim < 0) break;
        ow_async_job_t *v = &mgr->jobs[victim];
        if (mgr->inline_total_bytes >= v->result_inline_len) {
            mgr->inline_total_bytes -= v->result_inline_len;
        } else {
            mgr->inline_total_bytes = 0U;
        }
        free(v->result_inline);
        v->result_inline = NULL;
        v->result_inline_len = 0U;
        v->result_inline_seq = 0ULL;
    }
}

static ow_async_job_t *jobs_alloc_slot(ow_job_mgr_t *mgr) {
    if (!mgr || !mgr->jobs) return NULL;
    int free_idx = -1;
    int evict_idx = -1;
    uint64_t oldest_seq = UINT64_MAX;

    for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
        ow_async_job_t *j = &mgr->jobs[i];
        if (!j->used) {
            free_idx = (int)i;
            break;
        }
        if (ow_ajob_is_terminal(j->state) && j->last_touch_seq < oldest_seq) {
            oldest_seq = j->last_touch_seq;
            evict_idx = (int)i;
        }
    }

    if (free_idx >= 0) {
        memset(&mgr->jobs[free_idx], 0, sizeof(mgr->jobs[free_idx]));
        return &mgr->jobs[free_idx];
    }
    if (evict_idx >= 0) {
        job_slot_clear(mgr, &mgr->jobs[evict_idx]);
        return &mgr->jobs[evict_idx];
    }
    return NULL;
}

static int jobs_ensure_dirs(ow_job_mgr_t *mgr) {
    if (!mgr) return -1;
    if (mgr->dirs_ready) return 0;
    if (jobs_mkdir_p(mgr->state_dir) != 0) return -1;
    if (jobs_mkdir_p(mgr->results_dir) != 0) return -1;
    mgr->dirs_ready = 1;
    return 0;
}

static char *job_serialize_wal_record(const ow_async_job_t *j, size_t *len_out) {
    if (len_out) *len_out = 0U;
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return NULL;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_obj_add_uint(doc, root, "ts_ms", ow_jobs_epoch_ms());
    yyjson_mut_obj_add_str(doc, root, "job_id", j->job_id);
    yyjson_mut_obj_add_str(doc, root, "state", ow_ajob_state_name(j->state));
    yyjson_mut_obj_add_str(doc, root, "agent_id", j->agent_id[0] ? j->agent_id : "default");
    yyjson_mut_obj_add_int(doc, root, "lane", j->lane);
    yyjson_mut_obj_add_str(doc, root, "op", j->op);
    yyjson_mut_obj_add_uint(doc, root, "created_ms", j->created_ms);
    yyjson_mut_obj_add_uint(doc, root, "started_ms", j->started_ms);
    yyjson_mut_obj_add_uint(doc, root, "finished_ms", j->finished_ms);
    yyjson_mut_obj_add_int(doc, root, "exit_code", j->exit_code);
    yyjson_mut_obj_add_str(doc, root, "error_code", j->error_code);
    if (j->error_message[0] != '\0') {
        yyjson_mut_obj_add_str(doc, root, "error_message", j->error_message);
    }
    yyjson_mut_obj_add_str(doc, root, "result_path", j->result_path ? j->result_path : "");

    char *s = yyjson_mut_write(doc, 0, len_out);
    yyjson_mut_doc_free(doc);
    return s;
}

static void jobs_compact_wal(ow_job_mgr_t *mgr) {
    if (!mgr || !mgr->jobs || jobs_ensure_dirs(mgr) != 0) return;

    size_t cap = 4096U;
    size_t len = 0U;
    char *buf = (char *)malloc(cap);
    if (!buf) return;

    for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
        const ow_async_job_t *j = &mgr->jobs[i];
        if (!j->used) continue;
        size_t rlen = 0U;
        char *rec = job_serialize_wal_record(j, &rlen);
        if (!rec) continue;
        if (len + rlen + 2U > cap) {
            size_t ncap = cap * 2U;
            while (ncap < len + rlen + 2U) ncap *= 2U;
            char *nb = (char *)realloc(buf, ncap);
            if (!nb) {
                free(rec);
                free(buf);
                return;
            }
            buf = nb;
            cap = ncap;
        }
        memcpy(buf + len, rec, rlen);
        len += rlen;
        buf[len++] = '\n';
        free(rec);
    }

    if (jobs_write_file_atomic(mgr->wal_path, buf, len, ++mgr->touch_seq) == 0) {
        mgr->wal_approx_bytes = (uint64_t)len;
    }
    free(buf);
}

static void jobs_wal_append(ow_job_mgr_t *mgr, const ow_async_job_t *j) {
    if (!mgr || !j) return;
    if (jobs_ensure_dirs(mgr) != 0) return;

    size_t rlen = 0U;
    char *rec = job_serialize_wal_record(j, &rlen);
    if (!rec) return;

    FILE *fp = jobs_fopen(mgr->wal_path, "ab");
    if (fp) {
        if (rlen > 0U) (void)fwrite(rec, 1U, rlen, fp);
        (void)fputc('\n', fp);
        (void)fflush(fp);
        (void)fclose(fp);
        mgr->wal_approx_bytes += (uint64_t)(rlen + 1U);
    }
    free(rec);

    if (mgr->wal_approx_bytes >= (uint64_t)OW_JOB_WAL_COMPACT_BYTES) {
        jobs_compact_wal(mgr);
    }
}

static void jobs_track_replayed_id_seq(ow_job_mgr_t *mgr, const char *job_id) {
    if (!mgr || !job_id || strncmp(job_id, "job_", 4) != 0) return;
    const char *us = strchr(job_id + 4, '_');
    if (!us || us[1] == '\0') return;
    char *endp = NULL;
    unsigned long seq_v = strtoul(us + 1, &endp, 16);
    if (endp && *endp == '\0' && (uint32_t)seq_v >= mgr->id_seq) {
        mgr->id_seq = (uint32_t)seq_v;
    }
}

static void jobs_replay_wal(ow_job_mgr_t *mgr) {
    if (!mgr || !jobs_file_exists(mgr->wal_path)) return;

    size_t flen = 0U;
    char *content = jobs_read_file_all(mgr->wal_path, (size_t)FRDIPC_MAX_PAYLOAD, &flen);
    if (!content) return;
    mgr->wal_approx_bytes = (uint64_t)flen;

    const char *p = content;
    const char *end = content + flen;
    while (p < end) {
        const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
        size_t llen = nl ? (size_t)(nl - p) : (size_t)(end - p);
        while (llen > 0U && (p[llen - 1U] == '\r' || p[llen - 1U] == ' ' || p[llen - 1U] == '\t')) {
            llen--;
        }
        const char *ls = p;
        while (llen > 0U && (*ls == ' ' || *ls == '\t')) {
            ls++;
            llen--;
        }

        if (llen > 2U) {
            yyjson_doc *doc = yyjson_read(ls, llen, 0);
            yyjson_val *root = doc ? yyjson_doc_get_root(doc) : NULL;
            if (root && yyjson_is_obj(root)) {
                yyjson_val *vid = yyjson_obj_get(root, "job_id");
                if (!vid || !yyjson_is_str(vid)) vid = yyjson_obj_get(root, "id");
                const char *jid = (vid && yyjson_is_str(vid)) ? yyjson_get_str(vid) : NULL;

                if (jid && jid[0] != '\0' && strlen(jid) < OW_JOB_ID_MAX) {
                    ow_async_job_t *j = ow_jobs_find(mgr, jid);
                    if (!j) {
                        j = jobs_alloc_slot(mgr);
                        if (j) {
                            j->used = 1;
                            snprintf(j->job_id, sizeof(j->job_id), "%s", jid);
                            snprintf(j->agent_id, sizeof(j->agent_id), "default");
                            j->lane = 2;
                        }
                    }
                    if (j) {
                        j->last_touch_seq = ++mgr->touch_seq;
                        jobs_track_replayed_id_seq(mgr, jid);

                        yyjson_val *vst = yyjson_obj_get(root, "state");
                        if (!vst || !yyjson_is_str(vst)) vst = yyjson_obj_get(root, "status");
                        if (vst && yyjson_is_str(vst)) {
                            ow_ajob_state_t parsed_st = OW_AJOB_FAILED;
                            if (jobs_parse_state(yyjson_get_str(vst), &parsed_st)) {
                                j->state = parsed_st;
                            }
                        }

                        yyjson_val *vag = yyjson_obj_get(root, "agent_id");
                        if (vag && yyjson_is_str(vag) && yyjson_get_len(vag) > 0U) {
                            jobs_trim_copy(yyjson_get_str(vag), j->agent_id, sizeof(j->agent_id));
                        }

                        yyjson_val *vl = yyjson_obj_get(root, "lane");
                        if (vl && yyjson_is_int(vl)) {
                            int lv = yyjson_get_int(vl);
                            if (lv >= 1 && lv <= 3) j->lane = lv;
                            else if (lv == 0) j->lane = 1;
                        } else if (vl && yyjson_is_str(vl)) {
                            const char *ls_v = yyjson_get_str(vl);
                            if (strcmp(ls_v, "L1") == 0 || strcmp(ls_v, "fast") == 0) j->lane = 1;
                            else if (strcmp(ls_v, "L3") == 0 || strcmp(ls_v, "heavy") == 0) j->lane = 3;
                            else j->lane = 2;
                        }

                        yyjson_val *vop = yyjson_obj_get(root, "op");
                        if (!vop || !yyjson_is_str(vop)) vop = yyjson_obj_get(root, "op_id");
                        if (vop && yyjson_is_str(vop)) {
                            snprintf(j->op, sizeof(j->op), "%s", yyjson_get_str(vop));
                        }

                        yyjson_val *vcr = yyjson_obj_get(root, "created_ms");
                        if (vcr && yyjson_is_uint(vcr)) j->created_ms = yyjson_get_uint(vcr);
                        yyjson_val *vsr = yyjson_obj_get(root, "started_ms");
                        if (vsr && yyjson_is_uint(vsr)) j->started_ms = yyjson_get_uint(vsr);
                        yyjson_val *vfn = yyjson_obj_get(root, "finished_ms");
                        if (vfn && yyjson_is_uint(vfn)) j->finished_ms = yyjson_get_uint(vfn);

                        yyjson_val *vec = yyjson_obj_get(root, "exit_code");
                        if (vec && yyjson_is_int(vec)) j->exit_code = yyjson_get_int(vec);

                        yyjson_val *verr = yyjson_obj_get(root, "error_code");
                        if (verr && yyjson_is_str(verr)) {
                            snprintf(j->error_code, sizeof(j->error_code), "%s", yyjson_get_str(verr));
                        }
                        yyjson_val *vmsg = yyjson_obj_get(root, "error_message");
                        if (!vmsg || !yyjson_is_str(vmsg)) vmsg = yyjson_obj_get(root, "message");
                        if (vmsg && yyjson_is_str(vmsg)) {
                            snprintf(j->error_message, sizeof(j->error_message), "%s", yyjson_get_str(vmsg));
                        }

                        yyjson_val *vrp = yyjson_obj_get(root, "result_path");
                        if (vrp && yyjson_is_str(vrp) && yyjson_get_len(vrp) > 0U) {
                            free(j->result_path);
                            j->result_path = jobs_strdup_n(yyjson_get_str(vrp), yyjson_get_len(vrp));
                            j->has_result_file = (j->result_path && jobs_file_exists(j->result_path)) ? 1 : 0;
                        }
                    }
                }
            }
            if (doc) yyjson_doc_free(doc);
        }

        if (!nl) break;
        p = nl + 1;
    }
    free(content);

    /* Reconcile any orphaned queued/running jobs from a prior crashed broker */
    uint64_t now_epoch = ow_jobs_epoch_ms();
    for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
        ow_async_job_t *j = &mgr->jobs[i];
        if (!j->used) continue;
        if (j->state == OW_AJOB_QUEUED || j->state == OW_AJOB_RUNNING) {
            j->state = OW_AJOB_FAILED;
            j->exit_code = 6;
            j->finished_ms = now_epoch;
            j->dispatch_id = 0ULL;
            snprintf(j->error_code, sizeof(j->error_code), "env/broker-restarted");
            snprintf(j->error_message, sizeof(j->error_message),
                     "Overwatch broker restarted while job was in flight.");
            j->last_touch_seq = ++mgr->touch_seq;
            jobs_wal_append(mgr, j);
        }
    }

    jobs_prune_results_dir(mgr, now_epoch);
}

/* -------------------------------------------------------------------------
 * JSON payload builders & waiter wakeup engine
 * ------------------------------------------------------------------------- */

static uint64_t job_elapsed_ms(const ow_async_job_t *j) {
    uint64_t base = (j->started_ms > 0ULL) ? j->started_ms : j->created_ms;
    if (base == 0ULL) return 0ULL;
    uint64_t end = (j->finished_ms > 0ULL) ? j->finished_ms : ow_jobs_epoch_ms();
    return (end >= base) ? (end - base) : 0ULL;
}

static char *job_load_result_text(ow_async_job_t *j, size_t *len_out, int *needs_free_out) {
    if (len_out) *len_out = 0U;
    if (needs_free_out) *needs_free_out = 0;
    if (!j) return NULL;
    if (j->result_inline) {
        if (len_out) *len_out = j->result_inline_len;
        return j->result_inline;
    }
    if (j->result_path && j->result_path[0] != '\0' && jobs_file_exists(j->result_path)) {
        size_t flen = 0U;
        char *raw = jobs_read_file_all(j->result_path, (size_t)FRDIPC_MAX_PAYLOAD, &flen);
        if (raw) {
            j->has_result_file = 1;
            if (len_out) *len_out = flen;
            if (needs_free_out) *needs_free_out = 1;
            return raw;
        }
    }
    return NULL;
}

static void job_attach_result_field(
    yyjson_mut_doc *doc,
    yyjson_mut_val *obj,
    ow_async_job_t *j)
{
    size_t rlen = 0U;
    int needs_free = 0;
    char *rtxt = job_load_result_text(j, &rlen, &needs_free);
    if (!rtxt || rlen == 0U) {
        yyjson_mut_obj_add_null(doc, obj, "result");
        if (needs_free) free(rtxt);
        return;
    }

    yyjson_doc *pdoc = yyjson_read(rtxt, rlen, 0);
    yyjson_val *proot = pdoc ? yyjson_doc_get_root(pdoc) : NULL;
    if (proot) {
        yyjson_mut_val *cp = yyjson_val_mut_copy(doc, proot);
        if (cp) {
            yyjson_mut_obj_add_val(doc, obj, "result", cp);
        } else {
            yyjson_mut_obj_add_strncpy(doc, obj, "result", rtxt, rlen);
        }
    } else {
        yyjson_mut_obj_add_strncpy(doc, obj, "result", rtxt, rlen);
    }
    if (pdoc) yyjson_doc_free(pdoc);
    if (needs_free) free(rtxt);
}

static void job_populate_meta_fields(
    yyjson_mut_doc *doc,
    yyjson_mut_val *obj,
    ow_async_job_t *j,
    int include_result)
{
    yyjson_mut_obj_add_strcpy(doc, obj, "job_id", j->job_id);
    yyjson_mut_obj_add_str(doc, obj, "state", ow_ajob_state_name(j->state));
    yyjson_mut_obj_add_strcpy(doc, obj, "op", j->op);
    yyjson_mut_obj_add_strcpy(doc, obj, "agent_id", j->agent_id[0] ? j->agent_id : "default");
    yyjson_mut_obj_add_int(doc, obj, "lane", j->lane);
    yyjson_mut_obj_add_uint(doc, obj, "created_ms", j->created_ms);
    yyjson_mut_obj_add_uint(doc, obj, "started_ms", j->started_ms);
    yyjson_mut_obj_add_uint(doc, obj, "finished_ms", j->finished_ms);
    yyjson_mut_obj_add_uint(doc, obj, "elapsed_ms", job_elapsed_ms(j));
    yyjson_mut_obj_add_int(doc, obj, "exit_code", j->exit_code);
    yyjson_mut_obj_add_strcpy(doc, obj, "error_code", j->error_code);
    if (j->error_message[0] != '\0') {
        yyjson_mut_obj_add_strcpy(doc, obj, "error_message", j->error_message);
    }
    yyjson_mut_obj_add_strcpy(doc, obj, "result_path", j->result_path ? j->result_path : "");
    if (include_result && ow_ajob_is_terminal(j->state)) {
        job_attach_result_field(doc, obj, j);
    }
}

static yyjson_mut_doc *jobs_build_wait_doc(
    ow_job_mgr_t *mgr,
    char (*job_ids)[OW_JOB_ID_MAX],
    size_t n_ids,
    int mode_any,
    int emit_result,
    int timed_out)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return NULL;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    size_t completed = 0U;

    for (size_t i = 0U; i < n_ids; i++) {
        const char *jid = job_ids[i];
        ow_async_job_t *j = ow_jobs_find(mgr, jid);
        yyjson_mut_val *item = yyjson_mut_obj(doc);
        if (j) {
            if (ow_ajob_is_terminal(j->state)) completed++;
            job_populate_meta_fields(doc, item, j, emit_result);
        } else {
            completed++;
            yyjson_mut_obj_add_strcpy(doc, item, "job_id", jid);
            yyjson_mut_obj_add_str(doc, item, "state", "not_found");
            yyjson_mut_obj_add_str(doc, item, "op", "");
            yyjson_mut_obj_add_str(doc, item, "agent_id", "");
            yyjson_mut_obj_add_int(doc, item, "lane", 0);
            yyjson_mut_obj_add_uint(doc, item, "created_ms", 0ULL);
            yyjson_mut_obj_add_uint(doc, item, "started_ms", 0ULL);
            yyjson_mut_obj_add_uint(doc, item, "finished_ms", 0ULL);
            yyjson_mut_obj_add_uint(doc, item, "elapsed_ms", 0ULL);
            yyjson_mut_obj_add_int(doc, item, "exit_code", 2);
            yyjson_mut_obj_add_str(doc, item, "error_code", "usage/job-not-found");
            yyjson_mut_obj_add_str(doc, item, "result_path", "");
        }
        yyjson_mut_arr_append(arr, item);
    }

    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_str(doc, root, "mode", mode_any ? "any" : "all");
    yyjson_mut_obj_add_bool(doc, root, "timed_out", timed_out != 0);
    yyjson_mut_obj_add_uint(doc, root, "completed", (uint64_t)completed);
    yyjson_mut_obj_add_uint(doc, root, "total", (uint64_t)n_ids);
    if (n_ids == 1U) {
        ow_async_job_t *single = ow_jobs_find(mgr, job_ids[0]);
        yyjson_mut_obj_add_strcpy(doc, root, "job_id", job_ids[0]);
        yyjson_mut_obj_add_str(doc, root, "state", single ? ow_ajob_state_name(single->state) : "not_found");
        yyjson_mut_obj_add_int(doc, root, "exit_code", single ? single->exit_code : 2);
        yyjson_mut_obj_add_strcpy(doc, root, "error_code", single ? single->error_code : "usage/job-not-found");
    }
    yyjson_mut_obj_add_val(doc, root, "jobs", arr);
    return doc;
}

static int jobs_waiter_is_satisfied(ow_job_mgr_t *mgr, const ow_job_waiter_t *w) {
    if (!w || w->n_ids == 0U) return 1;
    size_t n_term = 0U;
    for (size_t i = 0U; i < w->n_ids; i++) {
        ow_async_job_t *j = ow_jobs_find(mgr, w->job_ids[i]);
        if (!j || ow_ajob_is_terminal(j->state)) {
            n_term++;
        }
    }
    if (w->mode_any) return (n_term >= 1U) ? 1 : 0;
    return (n_term == w->n_ids) ? 1 : 0;
}

static int jobs_waiter_watches_id(const ow_job_waiter_t *w, const char *job_id) {
    if (!w || !w->active || !job_id) return 0;
    for (size_t i = 0U; i < w->n_ids; i++) {
        if (strcmp(w->job_ids[i], job_id) == 0) return 1;
    }
    return 0;
}

static void jobs_waiter_clear(ow_job_waiter_t *w) {
    if (!w) return;
    free(w->job_ids);
    memset(w, 0, sizeof(*w));
}

static void jobs_notify_waiter(ow_job_mgr_t *mgr, ow_job_waiter_t *w, int timed_out) {
    if (!mgr || !w || !w->active) return;

    int client_idx = w->client_idx;
    uint32_t client_gen = w->client_gen;
    uint8_t wire_ver = w->wire_version;
    uint64_t stream_id = w->stream_id;

    yyjson_mut_doc *doc = jobs_build_wait_doc(
        mgr,
        w->job_ids,
        w->n_ids,
        w->mode_any,
        w->emit_result,
        timed_out);
    jobs_waiter_clear(w);

    if (doc) {
        if (mgr->send_fn) {
            mgr->send_fn(mgr->broker_ctx, client_idx, client_gen, wire_ver,
                         FRDIPC_MSG_JOB_STATE, stream_id, doc);
        }
        yyjson_mut_doc_free(doc);
    }
}

static void jobs_wake_waiters_for(ow_job_mgr_t *mgr, const char *job_id) {
    if (!mgr || !job_id) return;
    for (size_t i = 0U; i < OW_JOB_MAX_WAITERS; i++) {
        ow_job_waiter_t *w = &mgr->waiters[i];
        if (!w->active) continue;
        if (jobs_waiter_watches_id(w, job_id) && jobs_waiter_is_satisfied(mgr, w)) {
            jobs_notify_waiter(mgr, w, 0);
        }
    }
}

/* -------------------------------------------------------------------------
 * Public lifecycle & query API
 * ------------------------------------------------------------------------- */

int ow_jobs_init(ow_job_mgr_t *mgr, ow_job_send_fn send_fn, void *broker_ctx) {
    if (!mgr) return -1;
    memset(mgr, 0, sizeof(*mgr));
    mgr->send_fn = send_fn;
    mgr->broker_ctx = broker_ctx;

    if (jobs_resolve_state_dir(mgr->state_dir, sizeof(mgr->state_dir)) != 0 ||
        jobs_join_path(mgr->wal_path, sizeof(mgr->wal_path), mgr->state_dir, "journal.wal") != 0 ||
        jobs_join_path(mgr->results_dir, sizeof(mgr->results_dir), mgr->state_dir, "results") != 0) {
        return -1;
    }

    mgr->jobs = (ow_async_job_t *)calloc((size_t)OW_JOB_TABLE_CAP, sizeof(ow_async_job_t));
    if (!mgr->jobs) return -1;

    jobs_replay_wal(mgr);
    return 0;
}

void ow_jobs_destroy(ow_job_mgr_t *mgr) {
    if (!mgr) return;
    for (size_t i = 0U; i < OW_JOB_MAX_WAITERS; i++) {
        jobs_waiter_clear(&mgr->waiters[i]);
    }
    if (mgr->jobs) {
        for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
            job_slot_clear(mgr, &mgr->jobs[i]);
        }
        free(mgr->jobs);
        mgr->jobs = NULL;
    }
    mgr->inline_total_bytes = 0U;
}

ow_async_job_t *ow_jobs_find(ow_job_mgr_t *mgr, const char *job_id) {
    if (!mgr || !mgr->jobs || !job_id || job_id[0] == '\0') return NULL;
    for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
        if (mgr->jobs[i].used && strcmp(mgr->jobs[i].job_id, job_id) == 0) {
            return &mgr->jobs[i];
        }
    }
    return NULL;
}

ow_async_job_t *ow_jobs_create(
    ow_job_mgr_t *mgr,
    const char *agent_id,
    int lane,
    const char *op,
    int queue_position,
    int already_running,
    uint64_t dispatch_id)
{
    if (!mgr || !mgr->jobs) return NULL;
    ow_async_job_t *j = jobs_alloc_slot(mgr);
    if (!j) return NULL;

    uint64_t now_epoch = ow_jobs_epoch_ms();
    if (now_epoch < mgr->last_id_ms) {
        now_epoch = mgr->last_id_ms;
    }
    mgr->last_id_ms = now_epoch;
    mgr->id_seq++;
    if (mgr->id_seq == 0U) mgr->id_seq = 1U;

    j->used = 1;
    snprintf(j->job_id, sizeof(j->job_id), "job_%012llx_%08x",
             (unsigned long long)(now_epoch & 0xFFFFFFFFFFFFULL),
             (unsigned int)mgr->id_seq);
    j->state = already_running ? OW_AJOB_RUNNING : OW_AJOB_QUEUED;
    jobs_trim_copy((agent_id && agent_id[0]) ? agent_id : "default", j->agent_id, sizeof(j->agent_id));
    if (j->agent_id[0] == '\0') snprintf(j->agent_id, sizeof(j->agent_id), "default");
    j->lane = (lane >= 1 && lane <= 3) ? lane : 2;
    snprintf(j->op, sizeof(j->op), "%s", op ? op : "");
    j->created_ms = now_epoch;
    j->started_ms = already_running ? now_epoch : 0ULL;
    j->finished_ms = 0ULL;
    j->exit_code = 0;
    j->error_code[0] = '\0';
    j->error_message[0] = '\0';
    j->dispatch_id = dispatch_id;
    j->queue_position = (queue_position >= 0) ? queue_position : 0;
    j->last_touch_seq = ++mgr->touch_seq;

    jobs_wal_append(mgr, j);
    return j;
}

void ow_jobs_mark_running(ow_job_mgr_t *mgr, const char *job_id, uint64_t dispatch_id) {
    ow_async_job_t *j = ow_jobs_find(mgr, job_id);
    if (!j || ow_ajob_is_terminal(j->state)) return;

    j->state = OW_AJOB_RUNNING;
    j->started_ms = ow_jobs_epoch_ms();
    j->dispatch_id = dispatch_id;
    j->last_touch_seq = ++mgr->touch_seq;
    jobs_wal_append(mgr, j);
}

void ow_jobs_mark_terminal(
    ow_job_mgr_t *mgr,
    const char *job_id,
    ow_ajob_state_t term_state,
    int exit_code,
    const char *error_code,
    const char *error_message,
    const char *result_text,
    size_t result_len)
{
    ow_async_job_t *j = ow_jobs_find(mgr, job_id);
    if (!j || ow_ajob_is_terminal(j->state)) return;

    j->state = ow_ajob_is_terminal(term_state) ? term_state : OW_AJOB_FAILED;
    j->exit_code = exit_code;
    j->finished_ms = ow_jobs_epoch_ms();
    j->dispatch_id = 0ULL;
    snprintf(j->error_code, sizeof(j->error_code), "%s", error_code ? error_code : "");
    snprintf(j->error_message, sizeof(j->error_message), "%s", error_message ? error_message : "");
    j->last_touch_seq = ++mgr->touch_seq;

    if (result_text && result_len > 0U) {
        if (jobs_ensure_dirs(mgr) == 0) {
            char fname[80];
            char rpath[FRDC_PATH_MAX];
            snprintf(fname, sizeof(fname), "%s.json", j->job_id);
            if (jobs_join_path(rpath, sizeof(rpath), mgr->results_dir, fname) == 0) {
                if (jobs_write_file_atomic(rpath, result_text, result_len, ++mgr->touch_seq) == 0) {
                    free(j->result_path);
                    j->result_path = jobs_strdup(rpath);
                    j->has_result_file = 1;
                    j->result_bytes = (uint64_t)result_len;
                }
            }
        }

        if (result_len <= (size_t)OW_JOB_INLINE_MAX_ONE) {
            char *cp = jobs_strdup_n(result_text, result_len);
            if (cp) {
                if (j->result_inline) {
                    if (mgr->inline_total_bytes >= j->result_inline_len) {
                        mgr->inline_total_bytes -= j->result_inline_len;
                    } else {
                        mgr->inline_total_bytes = 0U;
                    }
                    free(j->result_inline);
                }
                j->result_inline = cp;
                j->result_inline_len = result_len;
                j->result_inline_seq = ++mgr->inline_seq;
                mgr->inline_total_bytes += result_len;
                job_evict_inline_lru(mgr);
            }
        }
    }

    jobs_wal_append(mgr, j);
    jobs_wake_waiters_for(mgr, j->job_id);
}

void ow_jobs_cancel_client_waiters(ow_job_mgr_t *mgr, int client_idx, uint32_t client_gen) {
    if (!mgr) return;
    for (size_t i = 0U; i < OW_JOB_MAX_WAITERS; i++) {
        ow_job_waiter_t *w = &mgr->waiters[i];
        if (w->active && w->client_idx == client_idx && w->client_gen == client_gen) {
            jobs_waiter_clear(w);
        }
    }
}

void ow_jobs_tick(ow_job_mgr_t *mgr, uint64_t now_mono_ms) {
    if (!mgr) return;
    for (size_t i = 0U; i < OW_JOB_MAX_WAITERS; i++) {
        ow_job_waiter_t *w = &mgr->waiters[i];
        if (w->active && w->deadline_ms > 0ULL && now_mono_ms >= w->deadline_ms) {
            jobs_notify_waiter(mgr, w, 1);
        }
    }
    if (mgr->dirs_ready &&
        (mgr->last_prune_mono_ms == 0ULL ||
         (now_mono_ms >= mgr->last_prune_mono_ms &&
          (now_mono_ms - mgr->last_prune_mono_ms) >= OW_JOB_PRUNE_INTERVAL_MS))) {
        mgr->last_prune_mono_ms = now_mono_ms;
        jobs_prune_results_dir(mgr, ow_jobs_epoch_ms());
    }
}

uint64_t ow_jobs_next_waiter_deadline_ms(const ow_job_mgr_t *mgr) {
    if (!mgr) return 0ULL;
    uint64_t earliest = 0ULL;
    for (size_t i = 0U; i < OW_JOB_MAX_WAITERS; i++) {
        const ow_job_waiter_t *w = &mgr->waiters[i];
        if (w->active && w->deadline_ms > 0ULL) {
            if (earliest == 0ULL || w->deadline_ms < earliest) {
                earliest = w->deadline_ms;
            }
        }
    }
    return earliest;
}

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
    uint64_t now_mono_ms)
{
    if (!mgr) return -1;
    if (n_ids > (size_t)OW_JOB_MAX_WAIT_IDS) n_ids = (size_t)OW_JOB_MAX_WAIT_IDS;

    char (*ids_copy)[OW_JOB_ID_MAX] = NULL;
    if (n_ids > 0U) {
        ids_copy = (char (*)[OW_JOB_ID_MAX])calloc(n_ids, OW_JOB_ID_MAX);
        if (!ids_copy) return -1;
        for (size_t i = 0U; i < n_ids; i++) {
            snprintf(ids_copy[i], OW_JOB_ID_MAX, "%s", (job_ids && job_ids[i]) ? job_ids[i] : "");
        }
    }

    ow_job_waiter_t probe;
    memset(&probe, 0, sizeof(probe));
    probe.active = 1;
    probe.mode_any = mode_any ? 1 : 0;
    probe.emit_result = emit_result ? 1 : 0;
    probe.n_ids = n_ids;
    probe.job_ids = ids_copy;

    /* Immediate zero-park reply when already satisfied or zero timeout */
    int already_done = jobs_waiter_is_satisfied(mgr, &probe);
    if (already_done || timeout_ms == 0ULL) {
        yyjson_mut_doc *doc = jobs_build_wait_doc(
            mgr,
            ids_copy,
            n_ids,
            mode_any,
            emit_result,
            already_done ? 0 : 1);
        free(ids_copy);
        if (doc) {
            if (mgr->send_fn) {
                mgr->send_fn(mgr->broker_ctx, client_idx, client_gen, wire_version,
                             FRDIPC_MSG_JOB_STATE, stream_id, doc);
            }
            yyjson_mut_doc_free(doc);
        }
        return 0;
    }

    int slot = -1;
    for (size_t i = 0U; i < OW_JOB_MAX_WAITERS; i++) {
        if (!mgr->waiters[i].active) {
            slot = (int)i;
            break;
        }
    }
    if (slot < 0) {
        free(ids_copy);
        return -1;
    }

    ow_job_waiter_t *w = &mgr->waiters[slot];
    memset(w, 0, sizeof(*w));
    w->active = 1;
    w->client_idx = client_idx;
    w->client_gen = client_gen;
    w->wire_version = wire_version;
    w->stream_id = stream_id;
    w->mode_any = mode_any ? 1 : 0;
    w->emit_result = emit_result ? 1 : 0;
    w->deadline_ms = now_mono_ms + timeout_ms;
    w->n_ids = n_ids;
    w->job_ids = ids_copy;
    return 0;
}

yyjson_mut_doc *ow_jobs_build_accepted_doc(const ow_async_job_t *j) {
    if (!j) return NULL;
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return NULL;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    char next_act[96];
    snprintf(next_act, sizeof(next_act), "frdc job wait %s", j->job_id);

    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_strcpy(doc, root, "job_id", j->job_id);
    yyjson_mut_obj_add_str(doc, root, "state", ow_ajob_state_name(j->state));
    yyjson_mut_obj_add_strcpy(doc, root, "op", j->op);
    yyjson_mut_obj_add_strcpy(doc, root, "agent_id", j->agent_id[0] ? j->agent_id : "default");
    yyjson_mut_obj_add_int(doc, root, "lane", j->lane);
    yyjson_mut_obj_add_int(doc, root, "queue_position", j->queue_position);
    yyjson_mut_obj_add_strcpy(doc, root, "next_action", next_act);
    return doc;
}

yyjson_mut_doc *ow_jobs_build_status_doc(ow_job_mgr_t *mgr, const char *job_id) {
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return NULL;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    ow_async_job_t *j = ow_jobs_find(mgr, job_id);
    if (!j) {
        char msg[128];
        snprintf(msg, sizeof(msg), "Async job '%.47s' not found.", job_id ? job_id : "");
        yyjson_mut_obj_add_bool(doc, root, "ok", false);
        yyjson_mut_obj_add_strcpy(doc, root, "job_id", job_id ? job_id : "");
        yyjson_mut_obj_add_str(doc, root, "state", "not_found");
        int eff_retryable = 0;
        int eff_fixable = 0;
        frdc_error_policy("usage/job-not-found", &eff_retryable, &eff_fixable);
        yyjson_mut_obj_add_str(doc, root, "error_code", "usage/job-not-found");
        yyjson_mut_obj_add_int(doc, root, "exit_code", 2);
        yyjson_mut_obj_add_bool(doc, root, "retryable", eff_retryable != 0);
        yyjson_mut_obj_add_bool(doc, root, "fixable_by_args", eff_fixable != 0);
        yyjson_mut_obj_add_strcpy(doc, root, "message", msg);
        return doc;
    }

    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    job_populate_meta_fields(doc, root, j, 0);
    return doc;
}

yyjson_mut_doc *ow_jobs_build_result_doc(ow_job_mgr_t *mgr, const char *job_id) {
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return NULL;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    ow_async_job_t *j = ow_jobs_find(mgr, job_id);
    if (!j) {
        char msg[128];
        snprintf(msg, sizeof(msg), "Async job '%.47s' not found.", job_id ? job_id : "");
        yyjson_mut_obj_add_bool(doc, root, "ok", false);
        yyjson_mut_obj_add_strcpy(doc, root, "job_id", job_id ? job_id : "");
        yyjson_mut_obj_add_str(doc, root, "state", "not_found");
        int eff_retryable = 0;
        int eff_fixable = 0;
        frdc_error_policy("usage/job-not-found", &eff_retryable, &eff_fixable);
        yyjson_mut_obj_add_str(doc, root, "error_code", "usage/job-not-found");
        yyjson_mut_obj_add_int(doc, root, "exit_code", 2);
        yyjson_mut_obj_add_bool(doc, root, "retryable", eff_retryable != 0);
        yyjson_mut_obj_add_bool(doc, root, "fixable_by_args", eff_fixable != 0);
        yyjson_mut_obj_add_strcpy(doc, root, "message", msg);
        return doc;
    }

    if (!ow_ajob_is_terminal(j->state)) {
        char msg[256];
        snprintf(msg, sizeof(msg),
                 "Job '%.47s' is still %.16s; wait for completion via 'frdc job wait %.47s'.",
                 j->job_id, ow_ajob_state_name(j->state), j->job_id);
        yyjson_mut_obj_add_bool(doc, root, "ok", false);
        yyjson_mut_obj_add_strcpy(doc, root, "job_id", j->job_id);
        yyjson_mut_obj_add_str(doc, root, "state", ow_ajob_state_name(j->state));
        int eff_retryable = 0;
        int eff_fixable = 0;
        frdc_error_policy("env/job-not-ready", &eff_retryable, &eff_fixable);
        yyjson_mut_obj_add_str(doc, root, "error_code", "env/job-not-ready");
        yyjson_mut_obj_add_int(doc, root, "exit_code", 6);
        yyjson_mut_obj_add_bool(doc, root, "retryable", eff_retryable != 0);
        yyjson_mut_obj_add_bool(doc, root, "fixable_by_args", eff_fixable != 0);
        yyjson_mut_obj_add_strcpy(doc, root, "message", msg);
        return doc;
    }

    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    job_populate_meta_fields(doc, root, j, 1);
    return doc;
}

static int cmp_job_ptr_desc(const void *a, const void *b) {
    const ow_async_job_t *ja = *(const ow_async_job_t *const *)a;
    const ow_async_job_t *jb = *(const ow_async_job_t *const *)b;
    return strcmp(jb->job_id, ja->job_id);
}

static int jobs_parse_strict_state(const char *s, ow_ajob_state_t *out) {
    if (!s || !out) return 0;
    if (strcmp(s, "queued") == 0) { *out = OW_AJOB_QUEUED; return 1; }
    if (strcmp(s, "running") == 0) { *out = OW_AJOB_RUNNING; return 1; }
    if (strcmp(s, "succeeded") == 0) { *out = OW_AJOB_SUCCEEDED; return 1; }
    if (strcmp(s, "failed") == 0) { *out = OW_AJOB_FAILED; return 1; }
    if (strcmp(s, "cancelled") == 0) { *out = OW_AJOB_CANCELLED; return 1; }
    return 0;
}

yyjson_mut_doc *ow_jobs_build_list_doc(
    ow_job_mgr_t *mgr,
    const char *status_filter,
    const char *agent_filter,
    int limit)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) return NULL;
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);

    if (limit <= 0) limit = 100;
    if (limit > (int)OW_JOB_TABLE_CAP) limit = (int)OW_JOB_TABLE_CAP;

    int filter_state_valid = 0;
    ow_ajob_state_t filter_st = OW_AJOB_QUEUED;
    if (status_filter && status_filter[0] != '\0') {
        filter_state_valid = jobs_parse_strict_state(status_filter, &filter_st);
        if (!filter_state_valid) {
            char msg[192];
            snprintf(msg, sizeof(msg),
                     "Invalid job status '%.64s'; expected one of: queued, running, succeeded, failed, cancelled.",
                     status_filter);
            yyjson_mut_obj_add_bool(doc, root, "ok", false);
            int eff_retryable = 0;
            int eff_fixable = 0;
            frdc_error_policy("usage/invalid-choice", &eff_retryable, &eff_fixable);
            yyjson_mut_obj_add_str(doc, root, "error_code", "usage/invalid-choice");
            yyjson_mut_obj_add_int(doc, root, "exit_code", 2);
            yyjson_mut_obj_add_bool(doc, root, "retryable", eff_retryable != 0);
            yyjson_mut_obj_add_bool(doc, root, "fixable_by_args", eff_fixable != 0);
            yyjson_mut_obj_add_strcpy(doc, root, "message", msg);
            return doc;
        }
    }

    ow_async_job_t **matches = (ow_async_job_t **)malloc(
        (size_t)OW_JOB_TABLE_CAP * sizeof(ow_async_job_t *));
    size_t n_match = 0U;

    if (matches && mgr && mgr->jobs) {
        for (size_t i = 0U; i < OW_JOB_TABLE_CAP; i++) {
            ow_async_job_t *j = &mgr->jobs[i];
            if (!j->used) continue;
            if (status_filter && status_filter[0] != '\0') {
                if (!filter_state_valid || j->state != filter_st) continue;
            }
            if (agent_filter && agent_filter[0] != '\0' &&
                strcmp(j->agent_id, agent_filter) != 0) {
                continue;
            }
            matches[n_match++] = j;
        }
        if (n_match > 1U) {
            qsort(matches, n_match, sizeof(ow_async_job_t *), cmp_job_ptr_desc);
        }
    }

    size_t emit_n = (n_match < (size_t)limit) ? n_match : (size_t)limit;
    yyjson_mut_val *arr = yyjson_mut_arr(doc);
    for (size_t i = 0U; i < emit_n; i++) {
        yyjson_mut_val *item = yyjson_mut_obj(doc);
        job_populate_meta_fields(doc, item, matches[i], 0);
        yyjson_mut_arr_append(arr, item);
    }
    free(matches);

    yyjson_mut_obj_add_bool(doc, root, "ok", true);
    yyjson_mut_obj_add_uint(doc, root, "count", (uint64_t)emit_n);
    yyjson_mut_obj_add_uint(doc, root, "total", (uint64_t)n_match);
    yyjson_mut_obj_add_val(doc, root, "jobs", arr);
    return doc;
}
