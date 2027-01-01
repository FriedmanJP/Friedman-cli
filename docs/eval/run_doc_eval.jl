# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using JSON3

const _C99_BIN_ARG = let idx = findfirst(a -> a == "--c99-bin" || startswith(a, "--c99-bin="), ARGS)
    idx === nothing ? nothing : startswith(ARGS[idx], "--c99-bin=") ? ARGS[idx][11:end] :
        (idx + 1 <= length(ARGS) ? ARGS[idx + 1] : error("--c99-bin requires a binary path"))
end
_C99_BIN_ARG === nothing && (import Friedman)

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const _PROJECT_VERSION = let m = match(r"(?m)^version\s*=\s*\"([^\"]+)\"", read(joinpath(ROOT, "Project.toml"), String)); m === nothing ? "2.1.2" : String(m.captures[1]) end
const EVAL_JSON_PATH = joinpath(@__DIR__, "agent_doc_eval.json")
const SMOKE_DOC_FILES = ("README.md", "docs/src/recipes.md", "docs/src/orchestration.md", "docs/src/structural-macro.md", "skills/friedman-cli/references/recipes.md")
const _MCP_RESOURCES_PROBE_NDJSON = join((
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"eval-agent\",\"version\":\"1.0\"}}}",
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"resources/list\",\"params\":{}}",
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"resources/templates/list\",\"params\":{}}",
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"resources/read\",\"params\":{\"uri\":\"frdc://docs/quickref\"}}",
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"resources/read\",\"params\":{\"uri\":\"frdc://schema/estimate.multivariate.var\"}}",
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"resources/read\",\"params\":{\"uri\":\"frdc://docs/nonexistent\"}}",
), "\n") * "\n"
struct EvalFailure; suite::String; label::String; reason::String; end
struct FencedBlock; rel::String; line::Int; lang::String; tag::Union{Nothing,String}; body::String; end
struct SmokeCmd; rel::String; line::Int; argv::Vector{String}; stdin_text::Union{Nothing,String}; raw::String; end

function _materialize(x)
    x isa AbstractDict && return Dict{String,Any}(string(k) => _materialize(v) for (k, v) in pairs(x))
    x isa AbstractVector && return Any[_materialize(el) for el in x]
    return x
end

function _strip_unquoted_comment(line::AbstractString)::String
    s, in_sq, in_dq, esc = String(line), false, false, false
    i, last_i = firstindex(s), lastindex(s)
    while i <= last_i
        c = s[i]
        if esc; esc = false
        elseif in_sq; c == '\'' && (in_sq = false)
        elseif in_dq; c == '\\' ? (esc = true) : (c == '"' && (in_dq = false))
        elseif c == '\\'; esc = true
        elseif c == '\''; in_sq = true
        elseif c == '"'; in_dq = true
        elseif c == '#' && (i == firstindex(s) || isspace(s[prevind(s, i)]))
            return rstrip(s[firstindex(s):prevind(s, i)])
        end
        i = nextind(s, i)
    end
    return s
end

function _split_unquoted_and(cmd::AbstractString)::Vector{String}
    s, out, buf = String(cmd), String[], IOBuffer()
    in_sq, in_dq, esc, i, last_i = false, false, false, firstindex(s), lastindex(s)
    while i <= last_i
        c = s[i]
        if esc; write(buf, c); esc = false
        elseif in_sq; write(buf, c); c == '\'' && (in_sq = false)
        elseif in_dq; write(buf, c); c == '\\' ? (esc = true) : (c == '"' && (in_dq = false))
        elseif c == '\\'; write(buf, c); esc = true
        elseif c == '\''; write(buf, c); in_sq = true
        elseif c == '"'; write(buf, c); in_dq = true
        elseif c == '&' && nextind(s, i) <= last_i && s[nextind(s, i)] == '&'
            seg = strip(String(take!(buf)))
            !isempty(seg) && push!(out, seg)
            i = nextind(s, i)
        else
            write(buf, c)
        end
        i = nextind(s, i)
    end
    tail = strip(String(take!(buf)))
    !isempty(tail) && push!(out, tail)
    return out
end

function _shell_split(cmd::AbstractString)::Vector{String}
    s, toks, buf = String(cmd), String[], IOBuffer()
    has_tok, in_sq, in_dq, esc, i, last_i = false, false, false, false, firstindex(s), lastindex(s)
    while i <= last_i
        c = s[i]
        if esc; write(buf, c); has_tok = true; esc = false
        elseif in_sq; c == '\'' ? (in_sq = false) : (write(buf, c); has_tok = true)
        elseif in_dq
            if c == '\\'
                ni = nextind(s, i)
                (ni <= last_i && s[ni] in ('"', '\\', '$', '`')) ? (write(buf, s[ni]); i = ni) : write(buf, c)
                has_tok = true
            elseif c == '"'; in_dq = false
            else; write(buf, c); has_tok = true
            end
        elseif c == '\\'; esc = true
        elseif c == '\''; in_sq = true; has_tok = true
        elseif c == '"'; in_dq = true; has_tok = true
        elseif isspace(c); has_tok && (push!(toks, String(take!(buf))); has_tok = false)
        else; write(buf, c); has_tok = true
        end
        i = nextind(s, i)
    end
    has_tok && push!(toks, String(take!(buf)))
    return toks
end

function _extract_fenced_blocks(rel::String, path::String)::Vector{FencedBlock}
    blocks, lines = FencedBlock[], readlines(path)
    n, i, pending_tag, blank_gap = length(lines), 1, nothing, 0
    while i <= n
        s = strip(lines[i])
        m_tag = match(r"^<!--\s*(frdc-(?:op|dag|dsl|c99)-smoke)\s*-->$", s)
        if m_tag !== nothing
            pending_tag, blank_gap = String(m_tag.captures[1]), 0
            i += 1
            continue
        end
        m_open = match(r"^(`{3,}|~{3,})(.*)$", lstrip(lines[i]))
        if m_open !== nothing
            ftok, rest = m_open.captures[1], strip(String(m_open.captures[2]))
            fch, flen = ftok[1], length(ftok)
            lang = lowercase(isempty(rest) ? "" : first(split(rest)))
            start_ln, body_lines = i, String[]
            i += 1
            while i <= n
                mc = match(r"^(`{3,}|~{3,})(.*)$", lstrip(lines[i]))
                if mc !== nothing && mc.captures[1][1] == fch && length(mc.captures[1]) >= flen && isempty(strip(mc.captures[2]))
                    i += 1; break
                end
                push!(body_lines, lines[i]); i += 1
            end
            body_str = join(body_lines, "\n")
            if lowercase(rest) == "@raw html"
                m_raw_tag = match(r"^<!--\s*(frdc-(?:op|dag|dsl|c99)-smoke)\s*-->$", strip(body_str))
                if m_raw_tag !== nothing
                    pending_tag, blank_gap = String(m_raw_tag.captures[1]), 0
                    continue
                end
            end
            push!(blocks, FencedBlock(rel, start_ln, lang, pending_tag, body_str))
            pending_tag, blank_gap = nothing, 0
            continue
        end
        if isempty(s)
            blank_gap += 1
            blank_gap > 2 && (pending_tag = nothing)
        else
            pending_tag, blank_gap = nothing, 0
        end
        i += 1
    end
    return blocks
end

function _extract_tagged_shell_cmds(blk::FencedBlock, tag_name::String)::Vector{SmokeCmd}
    cmds, lines = SmokeCmd[], split(blk.body, '\n')
    n = length(lines)
    tag_rx = Regex("#\\s*" * tag_name * "\\b")
    other_rx = tag_name == "frdc-op-smoke" ? r"#\s*frdc-c99-smoke\b" : r"#\s*frdc-op-smoke\b"
    first_ne = findfirst(l -> !isempty(strip(l)), lines)
    block_tagged = (blk.tag == tag_name) || (first_ne !== nothing && occursin(Regex("^\\s*#\\s*" * tag_name * "\\b"), lines[first_ne]))
    i, next_tagged = 1, false
    while i <= n
        raw_l, st = String(lines[i]), strip(lines[i])
        if isempty(st); next_tagged = false; i += 1; continue; end
        if startswith(st, '#')
            occursin(tag_rx, st) ? (next_tagged = true) : (occursin(other_rx, st) && (next_tagged = false))
            i += 1; continue
        end
        start_i, joined = i, String[raw_l]
        while endswith(rstrip(joined[end]), '\\') && i < n
            joined[end] = rstrip(joined[end])[1:(end - 1)]
            i += 1
            push!(joined, String(lines[i]))
        end
        full_cmd = join(joined, " ")
        i += 1
        heredoc = nothing
        m_hd = match(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", full_cmd)
        if m_hd !== nothing
            delim, hd_lines = String(m_hd.captures[1]), String[]
            while i <= n
                if strip(lines[i]) == delim; i += 1; break; end
                push!(hd_lines, String(lines[i])); i += 1
            end
            heredoc = join(hd_lines, "\n")
            full_cmd = replace(full_cmd, r"<<-?\s*['\"]?[A-Za-z_][A-Za-z0-9_]*['\"]?" => "")
        end
        selected = occursin(tag_rx, full_cmd) || next_tagged || (block_tagged && !occursin(other_rx, full_cmd))
        next_tagged = false
        selected || continue
        cleaned = strip(_strip_unquoted_comment(full_cmd))
        isempty(cleaned) && continue
        for sub in _split_unquoted_and(cleaned)
            toks = _shell_split(sub)
            k = 1
            while k <= length(toks) && occursin(r"^[A-Za-z_][A-Za-z0-9_]*=", toks[k]); k += 1; end
            k <= length(toks) || continue
            prog = toks[k]
            (prog == "frdc" || prog == "./bin/frdc" || endswith(prog, "/frdc")) || continue
            argv = toks[(k + 1):end]
            !isempty(argv) && push!(cmds, SmokeCmd(blk.rel, blk.line + start_i, argv, heredoc, sub))
        end
    end
    return cmds
end

function _extract_dag_json_from_block(blk::FencedBlock)::Union{Nothing,String}
    s = strip(blk.body)
    startswith(s, '{') && return s
    lines = split(blk.body, '\n')
    for (idx, line) in enumerate(lines)
        m_hd = match(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?", line)
        m_hd === nothing && continue
        delim, hd = String(m_hd.captures[1]), String[]
        for j in (idx + 1):length(lines)
            strip(lines[j]) == delim && break
            push!(hd, String(lines[j]))
        end
        cand = strip(join(hd, "\n"))
        startswith(cand, '{') && return cand
    end
    fb, lb = findfirst('{', s), findlast('}', s)
    return (fb !== nothing && lb !== nothing && fb < lb) ? s[fb:lb] : nothing
end

function _assert_sweep_rows_ok(parsed::Dict{String,Any})::Union{Nothing,String}
    tables = get(parsed, "tables", Any[])
    (tables isa AbstractVector && !isempty(tables)) || return "sweep returned empty tables[]"
    cols = tables[1] isa Dict ? get(tables[1], "columns", nothing) : nothing
    st = cols isa Dict ? get(cols, "status", nothing) : nothing
    (st isa AbstractVector && !isempty(st)) || return "sweep tables[0].columns.status missing or empty"
    bad = [string(v) for v in st if string(v) != "ok"]
    return isempty(bad) ? nothing : "sweep had $(length(bad))/$(length(st)) non-ok row(s): $(join(unique(bad), ", "))"
end

function _check_file_assertions(asrt::Dict{String,Any}, workdir::String)::Union{Nothing,String}
    for fname in get(asrt, "files_exist", Any[])
        p = joinpath(workdir, String(fname))
        (isfile(p) && filesize(p) > 0) || return "expected artifact file '$(fname)' missing or empty"
    end
    for (fname, prefixes) in pairs(get(asrt, "file_prefixes", Dict{String,Any}()))
        p = joinpath(workdir, String(fname))
        (isfile(p) && filesize(p) > 0) || return "expected artifact file '$(fname)' missing or empty"
        head = lstrip(read(p, String))
        any(pr -> startswith(head, String(pr)), prefixes) || return "artifact '$(fname)' did not start with any of $(prefixes)"
    end
    return nothing
end

function _check_envelope_assertions(parsed::Dict{String,Any}, asrt::Dict{String,Any})::Union{Nothing,String}
    get(parsed, "schema_version", nothing) == 2 || return "envelope schema_version != 2"
    for k in ("status", "mode", "op")
        if haskey(asrt, k) && get(parsed, k, nothing) != asrt[k]
            return "envelope $(k)=$(repr(get(parsed, k, nothing))) != $(repr(asrt[k]))"
        end
    end
    tbls = get(parsed, "tables", Any[])
    if haskey(asrt, "min_tables") && (!(tbls isa AbstractVector) || length(tbls) < Int(asrt["min_tables"]))
        return "expected >= $(asrt["min_tables"]) tables, got $(tbls isa AbstractVector ? length(tbls) : 0)"
    end
    (tbls isa AbstractVector && !isempty(tbls)) ||
        (!(haskey(asrt, "table1_name") || haskey(asrt, "table1_min_rows") || haskey(asrt, "table1_nrows") ||
           haskey(asrt, "table1_col_all_eq") || haskey(asrt, "table1_col_values_subset")) || return "missing tables[1]")
    if haskey(asrt, "table1_name") && get(tbls[1], "name", nothing) != asrt["table1_name"]
        return "tables[1].name=$(repr(get(tbls[1], "name", nothing))) != $(repr(asrt["table1_name"]))"
    end
    if haskey(asrt, "table1_min_rows") && Int(get(tbls[1], "nrows_total", 0)) < Int(asrt["table1_min_rows"])
        return "tables[1].nrows_total < $(asrt["table1_min_rows"])"
    end
    if haskey(asrt, "table1_nrows") && get(tbls[1], "nrows_total", nothing) != Int(asrt["table1_nrows"])
        return "tables[1].nrows_total=$(get(tbls[1], "nrows_total", nothing)) != $(asrt["table1_nrows"])"
    end
    if haskey(asrt, "table1_col_all_eq")
        cols = get(tbls[1], "columns", Dict{String,Any}())
        for (cname, exp_val) in pairs(asrt["table1_col_all_eq"])
            cvec = get(cols, cname, nothing)
            (cvec isa AbstractVector && !isempty(cvec)) || return "tables[1].columns.$(cname) missing or empty"
            all(==(exp_val), cvec) || return "tables[1].columns.$(cname) has values != $(repr(exp_val)): $(cvec)"
        end
    end
    if haskey(asrt, "table1_col_values_subset")
        cols = get(tbls[1], "columns", Dict{String,Any}())
        for (cname, allowed) in pairs(asrt["table1_col_values_subset"])
            cvec = get(cols, cname, nothing)
            (cvec isa AbstractVector && !isempty(cvec)) || return "tables[1].columns.$(cname) missing or empty"
            all(v -> v in Set(allowed), cvec) || return "tables[1].columns.$(cname) outside $(allowed): $(unique(cvec))"
        end
    end
    if get(asrt, "empty_warnings", false) === true && !isempty(get(parsed, "warnings", Any[]))
        return "expected empty warnings[], got $(parsed["warnings"])"
    end
    for (ak, nk) in (("nodes_status", "status"), ("nodes_emitted", "emitted"))
        haskey(asrt, ak) || continue
        nodes = get(parsed, "nodes", nothing)
        nodes isa Dict || return "DAG envelope missing nodes object"
        for (nid, exp_v) in pairs(asrt[ak])
            nd = get(nodes, nid, nothing)
            (nd isa Dict && get(nd, nk, nothing) == exp_v) ||
                return "DAG node '$(nid)' $(nk)=$(nd isa Dict ? get(nd, nk, nothing) : nothing) != $(exp_v)"
        end
    end
    if haskey(asrt, "error")
        err = get(parsed, "error", nothing)
        err isa Dict || return "expected non-null error payload"
        ea = asrt["error"]
        for k in ("code", "exit_code", "retryable", "fixable_by_args", "field")
            if haskey(ea, k) && get(err, k, nothing) != ea[k]
                return "error.$(k)=$(repr(get(err, k, nothing))) != $(repr(ea[k]))"
            end
        end
        if haskey(ea, "expected_contains")
            exp_s = string(get(err, "expected", ""))
            occursin(String(ea["expected_contains"]), exp_s) || return "error.expected missing $(repr(ea["expected_contains"]))"
        end
        if get(ea, "has_suggested_patch", false) === true
            sp = get(err, "suggested_patch", nothing)
            (sp isa AbstractVector && !isempty(sp) && all(p -> p isa Dict && haskey(p, "op") && haskey(p, "path"), sp)) ||
                return "error.suggested_patch missing or invalid: $(repr(sp))"
        end
        if haskey(ea, "patch_op_value")
            sp = get(err, "suggested_patch", Any[])
            (sp isa AbstractVector && any(p -> p isa Dict && get(p, "path", nothing) == "/op" && get(p, "value", nothing) == ea["patch_op_value"], sp)) || return "error.suggested_patch missing /op -> $(repr(ea["patch_op_value"])): $(repr(sp))"
        end
    end
    return nothing
end

function _verify_mcp_resources_ndjson(out::String)::Union{Nothing,String}
    by_id = Dict{Int,Dict{String,Any}}()
    for raw_line in split(out, '\n')
        line = strip(raw_line)
        isempty(line) && continue
        parsed = try _materialize(JSON3.read(line)) catch ex
            return "invalid MCP JSON-RPC line ($(sprint(showerror, ex))): $(first(line, 160))"
        end
        (parsed isa Dict{String,Any} && get(parsed, "jsonrpc", nothing) == "2.0") ||
            return "MCP line missing jsonrpc=2.0: $(first(line, 160))"
        rid = get(parsed, "id", nothing)
        rid isa Integer && (by_id[Int(rid)] = parsed)
    end
    for req_id in 1:6
        haskey(by_id, req_id) || return "missing MCP JSON-RPC response for id=$(req_id)"
    end
    r1 = get(by_id[1], "result", nothing)
    r1 isa Dict || return "initialize missing result object"
    caps = get(r1, "capabilities", nothing)
    (caps isa Dict && get(caps, "resources", nothing) isa Dict) || return "initialize missing capabilities.resources"
    instr = get(r1, "instructions", nothing)
    (instr isa AbstractString && !isempty(strip(instr))) || return "initialize missing non-empty instructions"
    ceil(Int, ncodeunits(instr) / 4) <= 350 || return "initialize instructions exceed 350 tok ($(ceil(Int, ncodeunits(instr) / 4)))"
    r2 = get(by_id[2], "result", nothing)
    res_list = r2 isa Dict ? get(r2, "resources", nothing) : nothing
    res_list isa AbstractVector || return "resources/list missing resources array"
    uris = Set(String[string(get(x, "uri", "")) for x in res_list if x isa Dict])
    for req_uri in ("frdc://docs/quickref", "frdc://docs/footguns", "frdc://docs/recipes", "frdc://docs/skill")
        req_uri in uris || return "resources/list missing $(req_uri)"
    end
    any(x -> x isa Dict && haskey(x, "text"), res_list) && return "resources/list items must omit text body"
    r3 = get(by_id[3], "result", nothing)
    tmpls = r3 isa Dict ? get(r3, "resourceTemplates", nothing) : nothing
    (tmpls isa AbstractVector && any(t -> t isa Dict && get(t, "uriTemplate", nothing) == "frdc://schema/{op_id}", tmpls)) ||
        return "resources/templates/list missing frdc://schema/{op_id}"
    r4 = get(by_id[4], "result", nothing)
    c4 = r4 isa Dict ? get(r4, "contents", nothing) : nothing
    (c4 isa AbstractVector && !isempty(c4) && c4[1] isa Dict) || return "resources/read quickref missing contents[1]"
    (get(c4[1], "uri", nothing) == "frdc://docs/quickref" && get(c4[1], "mimeType", nothing) == "text/markdown") ||
        return "resources/read quickref wrong uri/mimeType"
    txt4 = get(c4[1], "text", nothing)
    (txt4 isa AbstractString && occursin("Invocation Grammar", txt4)) || return "resources/read quickref missing expected markdown body"
    (occursin("(@id", txt4) || occursin("(@ref", txt4) || occursin("```@raw", txt4)) &&
        return "resources/read quickref leaked Documenter syntax"
    r5 = get(by_id[5], "result", nothing)
    c5 = r5 isa Dict ? get(r5, "contents", nothing) : nothing
    (c5 isa AbstractVector && !isempty(c5) && c5[1] isa Dict) || return "resources/read schema missing contents[1]"
    (get(c5[1], "uri", nothing) == "frdc://schema/estimate.multivariate.var" && get(c5[1], "mimeType", nothing) == "application/json") ||
        return "resources/read schema wrong uri/mimeType"
    txt5 = get(c5[1], "text", nothing)
    sch = txt5 isa AbstractString ? (try _materialize(JSON3.read(txt5)) catch; nothing end) : nothing
    (sch isa Dict && get(sch, "op", nothing) == "estimate.multivariate.var" && haskey(sch, "json_schema") &&
     get(sch, "cli_flags", nothing) isa AbstractVector && !isempty(sch["cli_flags"])) ||
        return "resources/read schema payload invalid"
    e6 = get(by_id[6], "error", nothing)
    (e6 isa Dict && get(e6, "code", nothing) == -32002) || return "unknown URI expected JSON-RPC error -32002, got $(repr(by_id[6]))"
    return nothing
end

function _check_step_assertions(step::Dict{String,Any}, code::Int, out::String, workdir::String)::Union{Nothing,String}
    exp_exit = Int(get(step, "expect_exit", 0))
    code == exp_exit || return "exit code $(code) != expected $(exp_exit); output=$(first(out, 240))"
    kind = String(get(step, "output_kind", "envelope"))
    asrt = get(step, "assert", Dict{String,Any}())
    asrt isa Dict || return "malformed assert block in agent_doc_eval.json"
    if kind == "mcp_ndjson"
        if get(asrt, "mcp_resources_probe", false) === true
            merr = _verify_mcp_resources_ndjson(out)
            merr !== nothing && return merr
        end
        return _check_file_assertions(asrt, workdir)
    end
    for sub in get(asrt, "raw_not_contains", Any[])
        occursin(String(sub), out) && return "stdout unexpectedly contained forbidden substring $(repr(sub))"
    end
    if kind == "raw_text"
        for sub in get(asrt, "text_contains", Any[])
            occursin(String(sub), out) || return "raw text missing $(repr(sub))"
        end
        for sub in get(asrt, "text_not_contains", Any[])
            occursin(String(sub), out) && return "raw text contained forbidden $(repr(sub))"
        end
        any_list = get(asrt, "text_contains_any", Any[])
        (!isempty(any_list) && !any(sub -> occursin(String(sub), out), any_list)) &&
            return "raw text matched none of $(any_list); snippet=$(first(out, 200))"
        return _check_file_assertions(asrt, workdir)
    end
    parsed = try _materialize(JSON3.read(out)) catch ex
        return "invalid JSON stdout ($(sprint(showerror, ex))); snippet=$(first(out, 200))"
    end
    parsed isa Dict{String,Any} || return "stdout JSON root is not an object"
    if kind == "envelope"
        err = _check_envelope_assertions(parsed, asrt)
        err !== nothing && return err
    else
        for (k, v) in pairs(get(asrt, "json_eq", Dict{String,Any}()))
            get(parsed, k, nothing) == v || return "json.$(k)=$(repr(get(parsed, k, nothing))) != $(repr(v))"
        end
        for (k, mn) in pairs(get(asrt, "json_min_len", Dict{String,Any}()))
            val = get(parsed, k, nothing)
            (val isa AbstractVector && length(val) >= Int(mn)) || return "json.$(k) length < $(mn)"
        end
        for (k, mn) in pairs(get(asrt, "json_min_val", Dict{String,Any}()))
            val = get(parsed, k, nothing)
            (val isa Number && val >= mn) || return "json.$(k)=$(repr(val)) < $(mn)"
        end
        if haskey(asrt, "json_first_match_op")
            ms = get(parsed, "matches", Any[])
            (ms isa AbstractVector && !isempty(ms) && ms[1] isa Dict && get(ms[1], "op", nothing) == asrt["json_first_match_op"]) || return "matches[0].op != $(repr(asrt["json_first_match_op"]))"
        end
        for k in get(asrt, "json_has_keys", Any[])
            (haskey(parsed, String(k)) && parsed[String(k)] !== nothing) || return "json missing key '$(k)'"
        end
    end
    return _check_file_assertions(asrt, workdir)
end

function _make_ctx(workdir::String)::Any
    env_map = Dict{String,String}(String(k) => String(v) for (k, v) in ENV)
    env_map["FRDC_DATA_ROOT"] = workdir
    return Friedman.ExecutionContext(; cwd = workdir, data_root = workdir, env = env_map)
end

function _run_doc_smoke_blocks!(failures::Vector{EvalFailure}, root_workdir::String)::Tuple{Int,Int,Int}
    op_ran, dag_ran, dsl_ran = 0, 0, 0
    for (fidx, rel) in enumerate(SMOKE_DOC_FILES)
        fpath = joinpath(ROOT, rel)
        isfile(fpath) || continue
        workdir = joinpath(root_workdir, "smoke_$(fidx)")
        mkpath(workdir)
        for blk in _extract_fenced_blocks(rel, fpath)
            if blk.tag == "frdc-dag-smoke"
                dag_ran += 1
                jtxt = _extract_dag_json_from_block(blk)
                if jtxt === nothing
                    push!(failures, EvalFailure("dag-smoke", "$(rel):$(blk.line)", "could not extract JSON DAG"))
                    continue
                end
                ctx = _make_ctx(workdir)
                try
                    Friedman.with_execution_context(ctx) do
                        Friedman.validate_dag(Friedman.parse_dag_spec(jtxt), ctx)
                    end
                    code, out = Friedman.dispatch(["run", "--spec", jtxt]; ctx = ctx)
                    if code != 0
                        push!(failures, EvalFailure("dag-smoke", "$(rel):$(blk.line)", "DAG exited $(code): $(first(out, 240))"))
                        continue
                    end
                    parsed = _materialize(JSON3.read(out))
                    if !(parsed isa Dict) || get(parsed, "status", nothing) != "ok" || get(parsed, "mode", nothing) != "dag"
                        push!(failures, EvalFailure("dag-smoke", "$(rel):$(blk.line)", "DAG status != ok"))
                    else
                        for (nid, nd) in pairs(get(parsed, "nodes", Dict{String,Any}()))
                            (nd isa Dict && get(nd, "status", nothing) == "ok") || (push!(failures, EvalFailure("dag-smoke", "$(rel):$(blk.line)", "DAG node '$(nid)' status != ok")); break)
                        end
                    end
                catch ex
                    push!(failures, EvalFailure("dag-smoke", "$(rel):$(blk.line)", sprint(showerror, ex)))
                end
            elseif blk.tag == "frdc-dsl-smoke"
                dsl_ran += 1
                ctx = _make_ctx(workdir)
                if blk.lang in ("bash", "sh", "zsh", "shell")
                    cmds = _extract_tagged_shell_cmds(blk, "frdc-dsl-smoke")
                    isempty(cmds) && push!(failures, EvalFailure("dsl-smoke", "$(rel):$(blk.line)", "no frdc cmd in bash dsl-smoke block"))
                    for cmd in cmds
                        code, out = Friedman.dispatch(cmd.argv; ctx = ctx, stdin_io = cmd.stdin_text === nothing ? nothing : IOBuffer(cmd.stdin_text))
                        code == 0 || push!(failures, EvalFailure("dsl-smoke", "$(rel):$(cmd.line)", "exit $(code): $(first(out, 200))"))
                    end
                else
                    try
                        res = Friedman.with_execution_context(ctx) do
                            Friedman.eval_dsl_string(blk.body; filename = basename(rel))
                        end
                        res === nothing && push!(failures, EvalFailure("dsl-smoke", "$(rel):$(blk.line)", "eval_dsl_string returned nothing"))
                    catch ex
                        push!(failures, EvalFailure("dsl-smoke", "$(rel):$(blk.line)", sprint(showerror, ex)))
                    end
                end
            elseif blk.lang in ("bash", "sh", "zsh", "shell", "console", "")
                for cmd in _extract_tagged_shell_cmds(blk, "frdc-op-smoke")
                    op_ran += 1
                    ctx = _make_ctx(workdir)
                    code, out = Friedman.dispatch(cmd.argv; ctx = ctx, stdin_io = cmd.stdin_text === nothing ? nothing : IOBuffer(cmd.stdin_text))
                    if code != 0
                        push!(failures, EvalFailure("op-smoke", "$(rel):$(cmd.line)", "cmd=$(cmd.raw) exited $(code): $(first(out, 220))"))
                        continue
                    end
                    sout = strip(out)
                    if startswith(sout, '{')
                        parsed = try _materialize(JSON3.read(sout)) catch ex
                            push!(failures, EvalFailure("op-smoke", "$(rel):$(cmd.line)", "invalid JSON: $(sprint(showerror, ex))"))
                            nothing
                        end
                        if parsed isa Dict{String,Any} && haskey(parsed, "schema_version")
                            if get(parsed, "status", nothing) != "ok"
                                push!(failures, EvalFailure("op-smoke", "$(rel):$(cmd.line)", "envelope status != ok for $(cmd.raw)"))
                            elseif get(parsed, "op", nothing) == "sweep" || ("sweep" in cmd.argv)
                                sw_err = _assert_sweep_rows_ok(parsed)
                                sw_err !== nothing && push!(failures, EvalFailure("op-smoke", "$(rel):$(cmd.line)", sw_err))
                            end
                        end
                    end
                end
            end
        end
    end
    return (op_ran, dag_ran, dsl_ran)
end

function _expand_eval_arg(a::String, workdir::String)::String
    a == "__EVAL_DEAD_SOCK__" && return joinpath(workdir, "eval_dead_$(getpid()).sock")
    if a == "__DAG_501__"
        nodes = [Dict{String,Any}("id" => "n$(i)", "op" => "data.example", "params" => Dict{String,Any}("dataset" => "denmark")) for i in 1:501]
        return JSON3.write(Dict{String,Any}("schema_version" => 2, "nodes" => nodes))
    end
    return a
end

function _apply_patch_and_retry(argv::Vector{String}, out::String, workdir::String)::Union{Nothing,String}
    pidx = findfirst(==("--params"), argv)
    (pidx === nothing || pidx >= length(argv)) && return "apply_patch_and_retry requires --params <json>"
    env = _materialize(JSON3.read(out))
    sp = get(get(env, "error", Dict{String,Any}()), "suggested_patch", Any[])
    (sp isa AbstractVector && !isempty(sp)) || return "missing suggested_patch for self-heal retry"
    doc = Dict{String,Any}("params" => _materialize(JSON3.read(argv[pidx + 1])))
    for op_d in sp
        path = String(op_d["path"])
        startswith(path, "/params/") || return "suggested_patch path '$(path)' is not canonical /params/..."
        segs = split(path, "/")[2:end]
        cur = doc
        for s in segs[1:(end - 1)]; cur = cur[String(s)]; end
        op_d["op"] == "remove" ? delete!(cur, String(segs[end])) : op_d["op"] == "move" ? (fsegs = split(String(op_d["from"]), "/")[2:end]; fc = doc; for s in fsegs[1:(end - 1)]; fc = fc[String(s)]; end; cur[String(segs[end])] = pop!(fc, String(fsegs[end]))) : (cur[String(segs[end])] = deepcopy(op_d["value"]))
    end
    retry_argv = copy(argv)
    retry_argv[pidx + 1] = JSON3.write(doc["params"])
    rc2, out2 = Friedman.dispatch(retry_argv; ctx = _make_ctx(workdir))
    rc2 == 0 || return "self-heal retry exited $(rc2): $(first(out2, 220))"
    p2 = try _materialize(JSON3.read(out2)) catch; nothing end
    (p2 isa Dict && get(p2, "status", nothing) == "ok") ? nothing : "self-heal retry status != ok"
end

function _check_live_daemon_status!(failures::Vector{EvalFailure})::Nothing
    sock = Sys.iswindows() ? "\\\\.\\pipe\\frdc-eval-$(getpid())" : joinpath(tempdir(), "frdc_eval_$(getpid()).sock")
    Sys.iswindows() || (ispath(sock) && rm(sock; force = true))
    task = @async Friedman.serve_daemon(; socket = sock, idle_seconds = 0, soft_rss_mb = 32768, hard_rss_mb = 65536)
    try
        ready = any(_ -> ((try Friedman.daemon_ping(sock); true catch; false end) || (sleep(0.05); false)), 1:60)
        if !ready
            push!(failures, EvalFailure("eval", "live_daemon_status", "in-process daemon did not become ready")); return nothing
        end
        rc, out = Friedman.dispatch(String["daemon", "status", "--socket", sock])
        p = rc == 0 ? (try _materialize(JSON3.read(out)) catch; nothing end) : nothing
        tnames = (p isa Dict && get(p, "tables", nothing) isa AbstractVector) ? String[string(get(t, "name", "")) for t in p["tables"]] : String[]
        if rc != 0 || !(p isa Dict) || get(p, "status", nothing) != "ok" || tnames != String["summary", "scheduler", "cache", "compute_dedup"] || occursin("Dict(", out) || occursin("Vector{Any}(", out)
            push!(failures, EvalFailure("eval", "live_daemon_status", "rc=$(rc) tables=$(tnames) out=$(first(out, 220))"))
        end
    finally
        try Friedman.daemon_stop(sock) catch; end
        try wait(task) catch; end
        Sys.iswindows() || (ispath(sock) && rm(sock; force = true))
    end
    return nothing
end

function _run_gold_eval_suite!(failures::Vector{EvalFailure}, root_workdir::String)::Tuple{Int,Int}
    isfile(EVAL_JSON_PATH) || error("Missing eval suite file: $(EVAL_JSON_PATH)")
    workdir = joinpath(root_workdir, "eval_suite")
    mkpath(workdir)
    suite = _materialize(JSON3.read(read(EVAL_JSON_PATH, String)))
    tasks = suite["tasks"]
    passed = 0
    for task in tasks
        tid, task_ok = String(task["id"]), true
        for (si, step) in enumerate(task["steps"])
            argv = String[_expand_eval_arg(String(a), workdir) for a in step["args"]]
            stdin_io = haskey(step, "stdin_lines") ? IOBuffer(join(String[String(l) for l in step["stdin_lines"]], "\n") * "\n") :
                       haskey(step, "stdin") ? IOBuffer(String(step["stdin"])) : nothing
            code, out = Friedman.dispatch(argv; ctx = _make_ctx(workdir), stdin_io = stdin_io)
            err = _check_step_assertions(step, code, out, workdir)
            if err === nothing && get(get(step, "assert", Dict{String,Any}()), "apply_patch_and_retry", false) === true
                err = _apply_patch_and_retry(argv, out, workdir)
            end
            if err !== nothing
                push!(failures, EvalFailure("eval", "$(tid)[step $(si)]", err))
                task_ok = false
                break
            end
        end
        task_ok && (passed += 1)
    end
    _check_live_daemon_status!(failures)
    return (passed, length(tasks))
end

function _run_c99_exec(
    c99_bin::String, argv::Vector{String}, workdir::String, env_dict::Dict{String,String};
    stdin_text::Union{Nothing,String} = nothing,
)::Tuple{Int,String,String}
    out_buf, err_buf = IOBuffer(), IOBuffer()
    base_cmd = Cmd(vcat(String[c99_bin], argv))
    cmd = Cmd(setenv(base_cmd, env_dict); dir = workdir)
    proc = stdin_text === nothing ?
        run(pipeline(ignorestatus(cmd); stdout = out_buf, stderr = err_buf)) :
        run(pipeline(ignorestatus(cmd); stdin = IOBuffer(stdin_text), stdout = out_buf, stderr = err_buf))
    return (proc.exitcode, String(take!(out_buf)), String(take!(err_buf)))
end

function _run_c99_mode(c99_bin::String)::Nothing
    bin_abs = abspath(c99_bin)
    isfile(bin_abs) || error("C99 binary not found: $(bin_abs)")
    failures, baseline_ran, smoke_ran = EvalFailure[], 0, 0
    mktempdir() do workdir
        sock_path, state_dir = joinpath(workdir, "eval_c99.sock"), joinpath(workdir, "state")
        mkpath(state_dir)
        env_dict = Dict{String,String}(String(k) => String(v) for (k, v) in ENV)
        env_dict["FRDC_DATA_ROOT"] = workdir
        env_dict["FRDC_SOCKET"] = sock_path
        env_dict["FRDC_STATE_DIR"] = state_dir
        env_dict["FRDC_JULIA"] = Base.julia_cmd().exec[1]
        try
            _try_json(s) = try _materialize(JSON3.read(s)) catch; nothing end
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["--version"], workdir, env_dict)
            (rc != 0 || (!occursin(_PROJECT_VERSION, out) && !occursin("cli_version", out))) &&
                push!(failures, EvalFailure("c99-base", "--version", "rc=$(rc) out=$(first(out, 160)) err=$(first(err, 120))"))
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["schema"], workdir, env_dict)
            p = rc == 0 ? _try_json(out) : nothing
            (rc != 0 || !(p isa Dict) || get(p, "depth", nothing) != 0 || !(get(p, "pillars", nothing) isa AbstractVector) || length(p["pillars"]) < 11) &&
                push!(failures, EvalFailure("c99-base", "schema", "rc=$(rc) invalid depth-0 schema: $(first(out, 160)) $(first(err, 120))"))
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["schema", "--op", "estimate.multivariate.var"], workdir, env_dict)
            p = rc == 0 ? _try_json(out) : nothing
            (rc != 0 || !(p isa Dict) || get(p, "depth", nothing) != 2 || get(p, "op", nothing) != "estimate.multivariate.var" || !(get(p, "cli_flags", nothing) isa AbstractVector)) &&
                push!(failures, EvalFailure("c99-base", "schema --op", "rc=$(rc) invalid depth-2 schema: $(first(out, 160)) $(first(err, 120))"))
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["--format", "text", "skill", "print"], workdir, env_dict)
            (rc != 0 || !occursin("name: friedman-cli", out) || !occursin("# Friedman-cli", out)) &&
                push!(failures, EvalFailure("c99-base", "skill print text", "rc=$(rc) unexpected SKILL.md text: $(first(out, 160)) $(first(err, 120))"))
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["skill", "print", "--file", "recipes"], workdir, env_dict)
            p = rc == 0 ? _try_json(out) : nothing
            (rc != 0 || !(p isa Dict) || get(p, "schema_version", nothing) != 2 || get(p, "status", nothing) != "ok" || get(p, "op", nothing) != "skill.print") &&
                push!(failures, EvalFailure("c99-base", "skill print json", "rc=$(rc) invalid skill.print envelope: $(first(out, 160)) $(first(err, 120))"))
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["--format", "text", "skill", "print", "--file", "structural-dsl"], workdir, env_dict)
            (rc != 0 || !occursin("--economy prob.jld2", out) || occursin("--handle prob.jld2", out)) &&
                push!(failures, EvalFailure("c99-base", "skill print structural-dsl", "rc=$(rc) stale or missing --economy prob.jld2"))
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["daemon", "status", "--socket", sock_path], workdir, env_dict)
            p = rc == 0 ? _try_json(out) : nothing
            (rc != 0 || !(p isa Dict) || get(p, "status", nothing) != "ok" || isempty(get(p, "tables", Any[])) || get(p["tables"][1], "name", nothing) != "summary" || occursin("Dict(", out)) &&
                push!(failures, EvalFailure("c99-base", "daemon status", "rc=$(rc) invalid daemon.status envelope: $(first(out, 160))"))
            baseline_ran += 1
            rc, out, err = _run_c99_exec(bin_abs, ["serve", "--mcp"], workdir, env_dict; stdin_text = _MCP_RESOURCES_PROBE_NDJSON)
            merr = rc == 0 ? _verify_mcp_resources_ndjson(out) : "exit $(rc); stderr=$(first(err, 200))"
            merr !== nothing ? push!(failures, EvalFailure("c99-base", "serve --mcp resources", merr)) :
                (ispath(sock_path) && push!(failures, EvalFailure("c99-base", "serve --mcp resources", "unexpected Overwatch/daemon socket spawned on zero-Julia MCP resource calls")))
            for (q, exp_op) in (("did", "estimate.regression.did"), ("lp", "estimate.multivariate.lp"), ("output gap", "filter.hp"), ("multiple imputation", "data.impute-multiple"))
                baseline_ran += 1; rc, out, _ = _run_c99_exec(bin_abs, ["schema", "--search", q], workdir, env_dict); p = rc == 0 ? _try_json(out) : nothing; ms = p isa Dict ? get(p, "matches", Any[]) : Any[]
                (rc != 0 || !(ms isa AbstractVector) || isempty(ms) || !(ms[1] isa Dict) || get(ms[1], "op", nothing) != exp_op) && push!(failures, EvalFailure("c99-base", "search $(q)", "rc=$(rc) expected $(exp_op) got=$(first(out, 160))"))
            end
            for (vid, exp_op) in (("estimate.regression.ols", "estimate.regression.reg"), ("test.dm", "test.diebold-mariano"))
                baseline_ran += 1; rc, out, _ = _run_c99_exec(bin_abs, ["schema", "--op", vid], workdir, env_dict); p = _try_json(out); sp = p isa Dict ? get(get(p, "error", Dict{String,Any}()), "suggested_patch", Any[]) : Any[]
                (rc != 2 || !(sp isa AbstractVector) || !any(d -> d isa Dict && get(d, "path", nothing) == "/op" && get(d, "value", nothing) == exp_op, sp)) && push!(failures, EvalFailure("c99-base", "virtual-id $(vid)", "rc=$(rc) expected /op -> $(exp_op) got=$(first(out, 180))"))
            end
            for rel in SMOKE_DOC_FILES
                fpath = joinpath(ROOT, rel)
                isfile(fpath) || continue
                for blk in _extract_fenced_blocks(rel, fpath)
                    blk.lang in ("bash", "sh", "zsh", "shell", "console", "") || continue
                    for cmd in _extract_tagged_shell_cmds(blk, "frdc-c99-smoke")
                        smoke_ran += 1
                        rc, out, err = _run_c99_exec(bin_abs, cmd.argv, workdir, env_dict; stdin_text = cmd.stdin_text)
                        if rc != 0
                            push!(failures, EvalFailure("c99-smoke", "$(rel):$(cmd.line)", "cmd=$(cmd.raw) exit=$(rc); stderr=$(first(err, 200))"))
                        elseif startswith(strip(out), '{')
                            try _materialize(JSON3.read(strip(out))) catch ex
                                push!(failures, EvalFailure("c99-smoke", "$(rel):$(cmd.line)", "invalid JSON: $(sprint(showerror, ex))"))
                            end
                        end
                    end
                end
            end
        finally
            ispath(sock_path) && (try _run_c99_exec(bin_abs, ["daemon", "stop"], workdir, env_dict) catch; end)
        end
    end
    if !isempty(failures)
        println(stderr, "run_doc_eval --c99-bin: $(length(failures)) failure(s):")
        for f in failures; println(stderr, "  [$(f.suite)] $(f.label): $(f.reason)"); end
        exit(1)
    end
    println("run_doc_eval --c99-bin: OK (baseline=$(baseline_ran)/14, tagged-c99-smoke=$(smoke_ran))")
    return nothing
end

function main()
    _C99_BIN_ARG !== nothing && (_run_c99_mode(_C99_BIN_ARG); return nothing)
    failures, op_ran, dag_ran, dsl_ran, eval_passed, eval_total = EvalFailure[], 0, 0, 0, 0, 0
    need_tmp = !isfile(Friedman._resolve_sqlite_lib_path()) || !(try isfile(Friedman._resolve_search_db_path()) catch; false end)
    tmp_wrap = need_tmp ? mktempdir() : nothing
    try
        extra_env = tmp_wrap === nothing ? Pair{String,String}[] : begin
            run(`$(Base.julia_cmd()) --startup-file=no --project=$(ROOT) $(joinpath(ROOT, "tools", "build_thin_wrapper.jl")) --output-dir $(tmp_wrap) --obj-cache-dir $(joinpath(tmp_wrap, "objcache")) --no-shim`)
            Pair{String,String}["FRDC_SQLITE_LIB" => joinpath(tmp_wrap, "lib", Friedman._sqlite_lib_filename()), "FRDC_SEARCH_DB" => joinpath(tmp_wrap, "share", "frdc", "frdc_search.sqlite")]
        end
        mktempdir() do workdir; withenv("FRDC_DATA_ROOT" => workdir, extra_env...) do
            op_ran, dag_ran, dsl_ran = _run_doc_smoke_blocks!(failures, workdir); eval_passed, eval_total = _run_gold_eval_suite!(failures, workdir)
        end; end
    finally
        tmp_wrap === nothing || (lock(Friedman._SQLITE_LIB_HANDLES) do cache; for h in values(cache); fn = h == C_NULL ? nothing : Base.Libc.Libdl.dlsym(h, :frdc_search_reset_cache; throw_error = false); (fn !== nothing && fn != C_NULL) && ccall(fn, Cvoid, ()); end; end; try rm(tmp_wrap; recursive = true, force = true) catch; end)
    end
    if !isempty(failures); println(stderr, "run_doc_eval: $(length(failures)) failure(s):"); for f in failures; println(stderr, "  [$(f.suite)] $(f.label): $(f.reason)"); end; exit(1); end
    println("run_doc_eval: OK ($(eval_total)-task eval=$(eval_passed)/$(eval_total), smoke: op=$(op_ran), dag=$(dag_ran), dsl=$(dsl_ran))"); return nothing
end
abspath(PROGRAM_FILE) == (@__FILE__) && main()
