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
#  include <sys/wait.h>
#  include <unistd.h>
#endif

#include "frdc_thin.h"

/* -------------------------------------------------------------------------
 * Subprocess fallback handle for `frdc-engine serve --mcp`
 * ------------------------------------------------------------------------- */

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

static const char *mcp_mode_str(int mode) {
    if (mode == FRDC_MCP_MODE_MINIMAL) return "minimal";
    if (mode == FRDC_MCP_MODE_FLAT) return "flat";
    return "all";
}

static void mcp_write_line(const char *json, size_t len) {
    if (!json || len == 0) return;
    (void)fwrite(json, 1, len, stdout);
    if (json[len - 1] != '\n') {
        (void)fputc('\n', stdout);
    }
    (void)fflush(stdout);
}

static void mcp_write_mut_doc(yyjson_mut_doc *doc) {
    size_t out_len = 0;
    char *s = yyjson_mut_write(doc, 0, &out_len);
    if (s) {
        mcp_write_line(s, out_len);
        free(s);
    }
}

static yyjson_mut_val *mcp_copy_id(yyjson_mut_doc *doc, yyjson_val *id_val) {
    if (!id_val) return yyjson_mut_null(doc);
    yyjson_mut_val *cp = yyjson_val_mut_copy(doc, id_val);
    return cp ? cp : yyjson_mut_null(doc);
}

static void mcp_send_error(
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
    mcp_write_mut_doc(doc);
    yyjson_mut_doc_free(doc);
}

static void mcp_send_ok_result(yyjson_val *id_val, yyjson_mut_doc *doc, yyjson_mut_val *result) {
    yyjson_mut_val *root = yyjson_mut_obj(doc);
    yyjson_mut_doc_set_root(doc, root);
    yyjson_mut_obj_add_str(doc, root, "jsonrpc", "2.0");
    yyjson_mut_obj_add_val(doc, root, "id", mcp_copy_id(doc, id_val));
    yyjson_mut_obj_add_val(doc, root, "result", result);
    mcp_write_mut_doc(doc);
}

/* -------------------------------------------------------------------------
 * Dynamic line reader for stdin (handles arbitrarily large JSON-RPC lines)
 * ------------------------------------------------------------------------- */

static int mcp_read_line(FILE *fp, char **buf_ptr, size_t *cap_ptr, size_t *len_out) {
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
    for (size_t i = 0; pfx[i] != '\0' && w + 1 < cap; i++) {
        out[w++] = pfx[i];
    }
    for (size_t i = 0; op_id[i] != '\0' && w + 1 < cap; i++) {
        char c = op_id[i];
        out[w++] = (c == '.' || c == '-') ? '_' : c;
    }
    out[w] = '\0';
}

static void mcp_handle_tools_list(
    const frdc_pack_t *pack,
    const frdc_mcp_opts_t *opts,
    yyjson_val *id_val)
{
    yyjson_mut_doc *doc = yyjson_mut_doc_new(NULL);
    if (!doc) {
        mcp_send_error(id_val, -32603, "Internal error: out of memory", NULL, NULL);
        return;
    }

    yyjson_mut_val *tools_arr = yyjson_mut_arr(doc);

    if (opts->mode == FRDC_MCP_MODE_MINIMAL) {
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_exec");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");
    } else if (opts->mode == FRDC_MCP_MODE_ALL) {
        int all_domain = ((opts->pillar_mask & FRDC_PILLAR_DOMAIN_MASK) == FRDC_PILLAR_DOMAIN_MASK);
        if (all_domain) {
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_exec");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_schema");
        } else {
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
            mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");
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
        /* FRDC_MCP_MODE_FLAT: 3 control tools + filtered leaf ops, hard cap <= 64 */
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_discover");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_run_dag");
        mcp_add_control_tool(doc, tools_arr, pack, "frdc_handle");

        char seen_names[FRDC_MCP_FLAT_CAP][128];
        size_t seen_count = 0;
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_discover");
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_run_dag");
        snprintf(seen_names[seen_count++], sizeof(seen_names[0]), "frdc_handle");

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
                mcp_send_error(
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
                if (scp) yyjson_mut_obj_add_val(doc, t, "inputSchema", scp);
            } else {
                yyjson_mut_val *empty_s = yyjson_mut_obj(doc);
                yyjson_mut_obj_add_str(doc, empty_s, "type", "object");
                yyjson_mut_obj_add_val(doc, t, "inputSchema", empty_s);
            }
            yyjson_mut_arr_append(tools_arr, t);
        }
    }

    yyjson_mut_val *res = yyjson_mut_obj(doc);
    yyjson_mut_obj_add_val(doc, res, "tools", tools_arr);
    mcp_send_ok_result(id_val, doc, res);
    yyjson_mut_doc_free(doc);
}

/* -------------------------------------------------------------------------
 * Local pure-C99 execution for frdc_discover / frdc_schema
 * ------------------------------------------------------------------------- */

static void mcp_send_tool_text(yyjson_val *id_val, const char *text, size_t text_len, bool is_error) {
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

    mcp_send_ok_result(id_val, doc, res);
    yyjson_mut_doc_free(doc);
}

static void mcp_handle_local_discover(
    const frdc_pack_t *pack,
    const frdc_mcp_opts_t *opts,
    yyjson_val *id_val,
    yyjson_val *args_val)
{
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
        if (vl && yyjson_is_int(vl)) limit = yyjson_get_int(vl);
    }

    uint16_t eff_mask = opts->pillar_mask;
    if (pillars_arg && pillars_arg[0] != '\0') {
        uint16_t arg_mask = 0;
        char perr[256];
        if (frdc_parse_pillar_mask(pillars_arg, &arg_mask, perr, sizeof(perr)) != 0) {
            yyjson_mut_doc *edoc = yyjson_mut_doc_new(NULL);
            if (!edoc) return;
            yyjson_mut_val *eroot = yyjson_mut_obj(edoc);
            yyjson_mut_val *eo = yyjson_mut_obj(edoc);
            yyjson_mut_obj_add_str(edoc, eo, "code", "usage/invalid-pillar");
            yyjson_mut_obj_add_int(edoc, eo, "exit_code", 2);
            yyjson_mut_obj_add_bool(edoc, eo, "retryable", true);
            yyjson_mut_obj_add_str(edoc, eo, "message", perr);
            yyjson_mut_obj_add_val(edoc, eroot, "error", eo);
            yyjson_mut_doc_set_root(edoc, eroot);
            size_t elen = 0;
            char *es = yyjson_mut_write(edoc, 0, &elen);
            yyjson_mut_doc_free(edoc);
            if (es) {
                mcp_send_tool_text(id_val, es, elen, true);
                free(es);
            }
            return;
        }
        eff_mask = (uint16_t)(eff_mask & arg_mask);
    }

    yyjson_mut_doc *sdoc = yyjson_mut_doc_new(NULL);
    if (!sdoc) {
        mcp_send_error(id_val, -32603, "Internal error: out of memory", NULL, NULL);
        return;
    }

    char err_code[64];
    char err_msg[256];
    char err_hint[256];
    err_code[0] = '\0';
    err_msg[0] = '\0';
    err_hint[0] = '\0';

    yyjson_mut_val *payload = frdc_build_schema_json(
        sdoc, pack, eff_mask, pillar, op, search, limit,
        err_code, sizeof(err_code),
        err_msg, sizeof(err_msg),
        err_hint, sizeof(err_hint));

    if (!payload) {
        yyjson_mut_val *eroot = yyjson_mut_obj(sdoc);
        yyjson_mut_val *eo = yyjson_mut_obj(sdoc);
        yyjson_mut_obj_add_str(sdoc, eo, "code", err_code[0] ? err_code : "usage/invalid-schema-query");
        yyjson_mut_obj_add_int(sdoc, eo, "exit_code", 2);
        yyjson_mut_obj_add_bool(sdoc, eo, "retryable",
                                strcmp(err_code, "usage/pillar-denied") != 0);
        yyjson_mut_obj_add_str(sdoc, eo, "message", err_msg[0] ? err_msg : "Schema query failed.");
        if (err_hint[0] != '\0') {
            yyjson_mut_obj_add_str(sdoc, eo, "fix_hint", err_hint);
        }
        yyjson_mut_obj_add_val(sdoc, eroot, "error", eo);
        yyjson_mut_doc_set_root(sdoc, eroot);

        size_t elen = 0;
        char *es = yyjson_mut_write(sdoc, 0, &elen);
        yyjson_mut_doc_free(sdoc);
        if (es) {
            mcp_send_tool_text(id_val, es, elen, true);
            free(es);
        }
        return;
    }

    yyjson_mut_doc_set_root(sdoc, payload);
    size_t slen = 0;
    char *ss = yyjson_mut_write(sdoc, 0, &slen);
    yyjson_mut_doc_free(sdoc);
    if (ss) {
        mcp_send_tool_text(id_val, ss, slen, false);
        free(ss);
    } else {
        mcp_send_error(id_val, -32603, "Failed to serialize schema payload", NULL, NULL);
    }
}

/* -------------------------------------------------------------------------
 * Subprocess fallback for compute tools when daemon is disabled/unavailable
 * ------------------------------------------------------------------------- */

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
    int is_cmd = (ep_len >= 4 &&
                  (tolower((unsigned char)opts->engine_path[ep_len - 4]) == '.') &&
                  (tolower((unsigned char)opts->engine_path[ep_len - 3]) == 'c'));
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
    mcp_child_t *ch,
    const frdc_mcp_opts_t *opts,
    const char *req_line,
    size_t req_len)
{
    if (mcp_child_ensure(ch, opts) != 0) return -1;

#ifdef _WIN32
    DWORD written = 0;
    if (!WriteFile(ch->h_in_wr, req_line, (DWORD)req_len, &written, NULL) ||
        written != (DWORD)req_len) {
        mcp_child_close(ch);
        return -1;
    }
    const char nl = '\n';
    if (!WriteFile(ch->h_in_wr, &nl, 1, &written, NULL) || written != 1) {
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
            size_t ncap = cap * 2U;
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
    mcp_write_line(rbuf, len);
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
    int rr = mcp_read_line(ch->from_child, &rbuf, &rcap, &rlen);
    if (rr <= 0) {
        free(rbuf);
        mcp_child_close(ch);
        return -1;
    }
    mcp_write_line(rbuf, rlen);
    free(rbuf);
    return 0;
#endif
}

/* -------------------------------------------------------------------------
 * Forward compute tools/call over FRDIPC v2 MSG_MCP_CALL (with fallback)
 * ------------------------------------------------------------------------- */

static void mcp_forward_compute_call(
    const frdc_mcp_opts_t *opts,
    mcp_child_t *child,
    uint32_t *req_counter,
    yyjson_val *msg_root,
    yyjson_val *id_val,
    const char *raw_line,
    size_t raw_len)
{
    if (opts->use_daemon) {
        char sock_path[FRDC_PATH_MAX];
        if (frdc_resolve_socket_path(NULL, sock_path, sizeof(sock_path)) == 0) {
            char cwd_buf[FRDC_PATH_MAX];
            cwd_buf[0] = '\0';
#ifdef _WIN32
            if (!_getcwd(cwd_buf, (int)sizeof(cwd_buf))) cwd_buf[0] = '\0';
#else
            if (!getcwd(cwd_buf, sizeof(cwd_buf))) cwd_buf[0] = '\0';
#endif
            yyjson_mut_doc *wdoc = yyjson_mut_doc_new(NULL);
            if (wdoc) {
                yyjson_mut_val *wroot = yyjson_mut_obj(wdoc);
                yyjson_mut_doc_set_root(wdoc, wroot);
                yyjson_mut_obj_add_str(wdoc, wroot, "mode", mcp_mode_str(opts->mode));
                yyjson_mut_obj_add_str(
                    wdoc, wroot, "pillars",
                    (opts->pillars_raw && opts->pillars_raw[0]) ? opts->pillars_raw : "all");
                if (opts->ops_filter && opts->ops_filter[0]) {
                    yyjson_mut_obj_add_str(wdoc, wroot, "ops_filter", opts->ops_filter);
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
                const char *agent_id = getenv("FRDC_AGENT_ID");
                if (agent_id && agent_id[0] != '\0') {
                    yyjson_mut_obj_add_str(wdoc, wroot, "agent_id", agent_id);
                }
                yyjson_mut_val *msg_cp = yyjson_val_mut_copy(wdoc, msg_root);
                if (msg_cp) {
                    yyjson_mut_obj_add_val(wdoc, wroot, "message", msg_cp);
                }

                size_t plen = 0;
                char *pjson = yyjson_mut_write(wdoc, 0, &plen);
                yyjson_mut_doc_free(wdoc);

                if (pjson && plen <= FRDIPC_MAX_PAYLOAD) {
                    uint32_t rid = ++(*req_counter);
                    if (rid == 0U) rid = ++(*req_counter);

                    frdc_ipc_frame_t reply;
                    char err_buf[256];
                    int rc = frdc_ipc_exchange(
                        sock_path,
                        opts->engine_path,
                        1,
                        FRDIPC_MSG_MCP_CALL,
                        0U,
                        rid,
                        (const uint8_t *)pjson,
                        (uint32_t)plen,
                        &reply,
                        err_buf,
                        sizeof(err_buf));
                    free(pjson);

                    if (rc == 0 && reply.msg_type == FRDIPC_MSG_MCP_RESULT &&
                        reply.payload && reply.payload_len > 0) {
                        mcp_write_line((const char *)reply.payload, (size_t)reply.payload_len);
                        frdc_ipc_frame_free(&reply);
                        return;
                    }
                    frdc_ipc_frame_free(&reply);
                } else {
                    free(pjson);
                }
            }
        }
    }

    if (mcp_child_exchange(child, opts, raw_line, raw_len) == 0) {
        return;
    }

    mcp_send_error(
        id_val,
        -32000,
        "Engine unavailable for MCP compute tool call.",
        "env/daemon-unavailable",
        "Start the daemon via 'frdc daemon start' or ensure sibling frdc-engine is installed.");
}

/* -------------------------------------------------------------------------
 * Main MCP JSON-RPC 2.0 stdin/stdout loop
 * ------------------------------------------------------------------------- */

int frdc_mcp_serve(const frdc_pack_t *pack, const frdc_mcp_opts_t *opts) {
    if (!pack || !opts) return 1;

    mcp_child_t child;
    memset(&child, 0, sizeof(child));

    char *line = NULL;
    size_t line_cap = 0;
    size_t line_len = 0;
    uint32_t req_counter = 0;

    for (;;) {
        int r = mcp_read_line(stdin, &line, &line_cap, &line_len);
        if (r == 0) break;
        if (r < 0) {
            mcp_send_error(NULL, -32700, "Parse error: line read failed", NULL, NULL);
            break;
        }

        const char *p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '\0') continue;

        size_t trimmed_len = strlen(p);
        yyjson_doc *doc = yyjson_read(p, trimmed_len, 0);
        if (!doc) {
            mcp_send_error(NULL, -32700, "Parse error: invalid JSON", NULL, NULL);
            continue;
        }

        yyjson_val *root = yyjson_doc_get_root(doc);
        if (!root || !yyjson_is_obj(root)) {
            yyjson_doc_free(doc);
            mcp_send_error(NULL, -32600, "Invalid Request", NULL, NULL);
            continue;
        }

        yyjson_val *id_val = yyjson_obj_get(root, "id");
        int has_id = (id_val != NULL);
        yyjson_val *method_val = yyjson_obj_get(root, "method");

        if (!method_val || !yyjson_is_str(method_val)) {
            if (has_id) {
                mcp_send_error(id_val, -32600, "Invalid Request: missing method", NULL, NULL);
            }
            yyjson_doc_free(doc);
            continue;
        }

        const char *method = yyjson_get_str(method_val);

        if (strcmp(method, "initialize") == 0) {
            yyjson_mut_doc *rdoc = yyjson_mut_doc_new(NULL);
            if (rdoc) {
                yyjson_mut_val *res = yyjson_mut_obj(rdoc);
                yyjson_mut_obj_add_str(
                    rdoc, res, "protocolVersion",
                    pack->mcp_protocol_version ? pack->mcp_protocol_version : "2024-11-05");

                yyjson_mut_val *caps = yyjson_mut_obj(rdoc);
                yyjson_mut_val *tools_cap = yyjson_mut_obj(rdoc);
                yyjson_mut_obj_add_bool(rdoc, tools_cap, "listChanged", false);
                yyjson_mut_obj_add_val(rdoc, caps, "tools", tools_cap);
                yyjson_mut_obj_add_val(rdoc, res, "capabilities", caps);

                yyjson_mut_val *info = yyjson_mut_obj(rdoc);
                yyjson_mut_obj_add_str(rdoc, info, "name", "friedman-cli");
                yyjson_mut_obj_add_str(
                    rdoc, info, "version",
                    pack->cli_version ? pack->cli_version : "2.0.0");
                yyjson_mut_obj_add_val(rdoc, res, "serverInfo", info);

                mcp_send_ok_result(id_val, rdoc, res);
                yyjson_mut_doc_free(rdoc);
            }
        } else if (strcmp(method, "notifications/initialized") == 0 ||
                   strcmp(method, "notifications/cancelled") == 0) {
            /* Notifications produce no JSON-RPC response */
        } else if (strcmp(method, "ping") == 0) {
            yyjson_mut_doc *rdoc = yyjson_mut_doc_new(NULL);
            if (rdoc) {
                yyjson_mut_val *res = yyjson_mut_obj(rdoc);
                mcp_send_ok_result(id_val, rdoc, res);
                yyjson_mut_doc_free(rdoc);
            }
        } else if (strcmp(method, "tools/list") == 0) {
            mcp_handle_tools_list(pack, opts, id_val);
        } else if (strcmp(method, "tools/call") == 0) {
            yyjson_val *params_val = yyjson_obj_get(root, "params");
            if (!params_val || !yyjson_is_obj(params_val)) {
                mcp_send_error(id_val, -32602, "Invalid params: expected object", NULL, NULL);
            } else {
                yyjson_val *name_val = yyjson_obj_get(params_val, "name");
                if (!name_val || !yyjson_is_str(name_val) || yyjson_get_len(name_val) == 0) {
                    mcp_send_error(id_val, -32602, "Invalid params: missing tool name", NULL, NULL);
                } else {
                    const char *tname = yyjson_get_str(name_val);
                    if (strcmp(tname, "frdc_discover") == 0 ||
                        strcmp(tname, "frdc_schema") == 0) {
                        yyjson_val *args_val = yyjson_obj_get(params_val, "arguments");
                        mcp_handle_local_discover(pack, opts, id_val, args_val);
                    } else {
                        mcp_forward_compute_call(
                            opts, &child, &req_counter, root, id_val, p, trimmed_len);
                    }
                }
            }
        } else if (has_id) {
            char msg[192];
            snprintf(msg, sizeof(msg), "Method not found: %s", method);
            mcp_send_error(id_val, -32601, msg, NULL, NULL);
        }

        yyjson_doc_free(doc);
    }

    free(line);
    mcp_child_close(&child);
    return 0;
}
