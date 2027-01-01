# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

"""
Reusable verification contract harnesses for Envelope v2 JSON, `report()` byte parity,
zero-`DataFrame` `Tables.jl` streaming, pure JLD2 v2 round-trips, headless plot export,
and self-healing structured error payloads.
"""
module TestContracts

using Test
using JSON3
using Tables
using TOML
using MacroEconometricModels
using Friedman

export assert_envelope_v2,
       assert_report_parity,
       assert_refs_catalog_parity,
       assert_tables_stream,
       assert_jld2_roundtrip,
       assert_plot_export,
       assert_error_self_healing

const _MEM = MacroEconometricModels

const _REQUIRED_ENV_KEYS = Set{String}([
    "schema_version",
    "mode",
    "status",
    "op",
    "meta",
    "tables",
    "reports",
    "artifacts",
    "nodes",
    "warnings",
    "error",
])

const _ERROR_CODE_RE = r"^(internal|usage|data|spec|model|env)/[a-z0-9][a-z0-9-]*$"
const _SHA256_RE = r"^[0-9a-f]{64}$"
const _PNG_MAGIC = UInt8[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]

function _to_str_dict(@nospecialize(x))::Dict{String,Any}
    if x isa AbstractString
        return _to_str_dict(JSON3.read(String(x)))
    end
    d = Dict{String,Any}()
    for (k, v) in pairs(x)
        d[string(k)] = v
    end
    return d
end

function _normalize_newlines(s::AbstractString)::String
    return replace(String(s), "\r\n" => "\n")
end

"""
    assert_error_self_healing(err_dict; expected_exit=nothing)

Assert that an `ErrorPayload` dictionary (or `FrdcError`) conforms to `schema/envelope-v2.json`
with canonical namespaced code, deterministic exit code in `1:6`, policy-exact boolean
`retryable` and `fixable_by_args`, and non-empty machine-actionable message.
"""
function assert_error_self_healing(@nospecialize(err_dict); expected_exit::Union{Nothing,Int} = nothing)
    d = err_dict isa Friedman.FrdcError ? Friedman.error_to_dict(err_dict) : _to_str_dict(err_dict)
    @test haskey(d, "code") && d["code"] isa AbstractString
    @test occursin(_ERROR_CODE_RE, String(d["code"]))
    @test haskey(d, "exit_code") && d["exit_code"] isa Integer
    @test Int(d["exit_code"]) in 1:6
    if expected_exit !== nothing
        @test Int(d["exit_code"]) == expected_exit
    end
    @test haskey(d, "message") && d["message"] isa AbstractString && !isempty(strip(String(d["message"])))
    @test haskey(d, "retryable") && d["retryable"] isa Bool
    @test haskey(d, "fixable_by_args") && d["fixable_by_args"] isa Bool
    pol = Friedman.error_policy(String(d["code"]))
    @test Int(d["exit_code"]) == pol.exit_code
    @test d["retryable"] === pol.retryable
    @test d["fixable_by_args"] === pol.fixable_by_args
    if haskey(d, "fix_hint") && d["fix_hint"] !== nothing
        @test d["fix_hint"] isa AbstractString && !isempty(strip(String(d["fix_hint"])))
    end
    return d
end

"""
    assert_envelope_v2(json_obj) -> Dict{String,Any}

Validate a JSON string or parsed JSON dictionary against the Envelope v2 contract
defined in `schema/envelope-v2.json`.
"""
function assert_envelope_v2(@nospecialize(json_obj))::Dict{String,Any}
    env = _to_str_dict(json_obj)
    @test Set(keys(env)) == _REQUIRED_ENV_KEYS
    @test env["schema_version"] == 2
    @test env["mode"] in ("single", "dag")
    @test env["status"] in ("ok", "partial", "error")
    @test env["op"] isa AbstractString

    meta = _to_str_dict(env["meta"])
    @test haskey(meta, "cli_version") && meta["cli_version"] isa AbstractString
    @test haskey(meta, "mems_version") && meta["mems_version"] isa AbstractString
    @test haskey(meta, "julia_version") && meta["julia_version"] isa AbstractString
    @test haskey(meta, "elapsed_ms") && meta["elapsed_ms"] isa Real && Float64(meta["elapsed_ms"]) >= 0.0

    @test env["tables"] isa AbstractVector
    for raw_t in env["tables"]
        t = _to_str_dict(raw_t)
        @test haskey(t, "name") && !isempty(String(t["name"]))
        @test haskey(t, "layout") && t["layout"] in ("columnar", "rows")
        @test haskey(t, "schema") && t["schema"] isa AbstractVector
        @test haskey(t, "nrows_total") && Int(t["nrows_total"]) >= 0
        @test haskey(t, "nrows_returned") && Int(t["nrows_returned"]) >= 0
        @test haskey(t, "truncated") && t["truncated"] isa Bool
        if t["layout"] == "columnar"
            @test haskey(t, "columns") && t["columns"] isa AbstractDict
        else
            @test haskey(t, "rows") && t["rows"] isa AbstractVector
        end
    end

    @test env["reports"] isa AbstractDict
    @test env["artifacts"] isa AbstractVector
    for raw_a in env["artifacts"]
        a = _to_str_dict(raw_a)
        @test haskey(a, "kind") && a["kind"] in ("data", "model", "result", "bundle", "plot", "report", "export", "spill")
        @test haskey(a, "format") && a["format"] in ("jld2", "svg", "png", "pdf", "html", "csv", "tex", "txt", "json")
        @test haskey(a, "path") && !isempty(String(a["path"]))
        @test haskey(a, "mime_type") && !isempty(String(a["mime_type"]))
        @test haskey(a, "bytes") && Int(a["bytes"]) >= 0
        @test haskey(a, "sha256") && occursin(_SHA256_RE, String(a["sha256"]))
        @test haskey(a, "meta") && a["meta"] isa AbstractDict
    end

    @test env["warnings"] isa AbstractVector
    if env["mode"] == "single"
        @test env["nodes"] === nothing
    else
        @test env["nodes"] isa AbstractDict
    end
    if env["status"] == "ok"
        @test env["error"] === nothing
    elseif env["status"] == "error"
        @test env["error"] !== nothing
        assert_error_self_healing(env["error"])
    end

    return env
end

"""
    assert_report_parity(obj, cli_text; backend=:text)

Assert byte-for-byte equality (modulo CRLF normalization) between `cli_text` and
direct `MacroEconometricModels.with_display_backend(backend)` + `report(io, obj)`.
"""
function assert_report_parity(@nospecialize(obj), cli_text::AbstractString; backend::Symbol = :text)
    raw_ref = _MEM.with_display_backend(backend) do
        sprint() do io
            eff_cl = Friedman.default_coef_conf_level(obj)
            if eff_cl !== nothing
                try
                    _MEM.report(io, obj; conf_level = eff_cl)
                catch
                    _MEM.report(io, obj)
                end
            else
                _MEM.report(io, obj)
            end
        end
    end
    ref_text = Friedman.normalize_upstream_report(obj, raw_ref, backend)
    norm_cli = _normalize_newlines(cli_text)
    norm_ref = _normalize_newlines(ref_text)
    @test !isempty(norm_ref)
    @test norm_cli == norm_ref
    return norm_ref
end

function _cells_equivalent(
    @nospecialize(ref_val),
    @nospecialize(wire_val);
    nf_label::Union{Nothing,String} = nothing,
)::Bool
    if ref_val === nothing || ref_val isa Missing
        return (wire_val === nothing || wire_val isa Missing) && nf_label === nothing
    elseif ref_val isa AbstractFloat
        if isnan(ref_val)
            return (wire_val isa AbstractFloat && isnan(wire_val)) ||
                   (wire_val === nothing && nf_label == "NaN")
        elseif isinf(ref_val)
            expected = ref_val > 0 ? "Inf" : "-Inf"
            return (wire_val isa AbstractFloat && wire_val == ref_val) ||
                   (wire_val === nothing && nf_label == expected)
        elseif wire_val isa Real
            return isapprox(Float64(ref_val), Float64(wire_val); rtol = 1e-12, atol = 1e-12)
        end
        return false
    elseif ref_val isa Symbol
        return string(ref_val) == string(wire_val)
    end
    return isequal(ref_val, wire_val) || string(ref_val) == string(wire_val)
end

function _wire_nonfinite_label(td::AbstractDict, col_name::String, row_1based::Int)::Union{Nothing,String}
    nf_all = get(td, "nonfinite", nothing)
    nf_all isa AbstractDict || return nothing
    nf_col = get(nf_all, col_name, nothing)
    nf_col === nothing && (nf_col = get(nf_all, Symbol(col_name), nothing))
    nf_col isa AbstractDict || return nothing
    rk = string(row_1based - 1)
    lbl = get(nf_col, rk, nothing)
    lbl === nothing && (lbl = get(nf_col, Symbol(rk), nothing))
    return lbl === nothing ? nothing : String(lbl)
end

"""
    assert_tables_stream(obj, envelope_tables)

Verify that `envelope_tables` faithfully stream `Tables.columntable(obj)` column names,
row counts, and cell values (including RFC 8259 `null` + 0-based `nonfinite` side-channel
for `"NaN"`/`"Inf"`/`"-Inf"` distinct from `null` for `missing`).
"""
function assert_tables_stream(@nospecialize(obj), @nospecialize(envelope_tables); conf_level::Union{Nothing,Real} = nothing)
    @test envelope_tables isa AbstractVector
    @test !isempty(envelope_tables)
    first_tbl = envelope_tables[1]

    if Tables.istable(obj)
        ct = Friedman.reconcile_table_confint(obj, Tables.columntable(obj), conf_level)
        ref_cols = keys(ct)
        ref_nrows = isempty(ref_cols) ? 0 : length(first(values(ct)))

        if first_tbl isa Friedman.TablePayload
            @test first_tbl.nrows_total == ref_nrows
            @test collect(keys(first_tbl.columns)) == collect(ref_cols)
            for c in ref_cols
                ref_vec = getfield(ct, c)
                got_vec = getfield(first_tbl.columns, c)
                for i in 1:first_tbl.nrows_returned
                    @test _cells_equivalent(ref_vec[i], got_vec[i])
                end
            end
        else
            td = _to_str_dict(first_tbl)
            @test Int(td["nrows_total"]) == ref_nrows
            schema_names = String[String(s["name"]) for s in td["schema"]]
            @test schema_names == String[String(c) for c in ref_cols]
            nret = Int(td["nrows_returned"])
            if td["layout"] == "columnar"
                cols_d = _to_str_dict(td["columns"])
                for c in ref_cols
                    cname = String(c)
                    ref_vec = getfield(ct, c)
                    got_vec = cols_d[cname]
                    @test length(got_vec) == nret
                    for i in 1:nret
                        @test _cells_equivalent(ref_vec[i], got_vec[i]; nf_label = _wire_nonfinite_label(td, cname, i))
                    end
                end
            else
                rows_v = td["rows"]
                @test length(rows_v) == nret
                for i in 1:nret
                    for (j, c) in enumerate(ref_cols)
                        @test _cells_equivalent(getfield(ct, c)[i], rows_v[i][j]; nf_label = _wire_nonfinite_label(td, String(c), i))
                    end
                end
            end
        end
    else
        if first_tbl isa Friedman.TablePayload
            @test !isempty(first_tbl.schema)
            @test first_tbl.nrows_returned >= 0
        else
            td = _to_str_dict(first_tbl)
            @test !isempty(td["schema"])
        end
    end
    return true
end

"""
    assert_jld2_roundtrip(obj, tmpdir; expected_report=nothing, check_report=true)

Persist `obj` to a temporary `.jld2` archive via `Friedman.save_handle`, inspect its
O(1) header via `Friedman.inspect_handle`, reload via `Friedman.load_handle` with
SHA-256 verification, and assert type and report/table fidelity. Pass `expected_report`
when the caller already rendered `obj`'s `:text` report to skip a duplicate render.
"""
function assert_jld2_roundtrip(
    @nospecialize(obj),
    tmpdir::AbstractString;
    expected_report::Union{Nothing,AbstractString} = nothing,
    check_report::Bool = true,
)
    ctx = Friedman.ExecutionContext(; cwd = String(tmpdir), data_root = String(tmpdir))
    fname = "roundtrip_$(string(nameof(typeof(obj)))).jld2"
    art = Friedman.save_handle(obj, fname; ctx = ctx)
    @test art.format == "jld2"
    @test art.bytes > 0
    @test occursin(_SHA256_RE, art.sha256)
    @test art.meta["format_version"] == 2
    @test isfile(art.path)

    info = Friedman.inspect_handle(fname; ctx = ctx)
    @test info["format_version"] == 2
    @test info["type"] == string(nameof(typeof(obj)))

    reloaded = Friedman.load_handle(fname; ctx = ctx, verify_integrity = true, cache = nothing)
    @test typeof(reloaded) == typeof(obj)
    if check_report && hasmethod(_MEM.report, Tuple{IO,typeof(obj)})
        orig_rep = expected_report === nothing ? first(Friedman.render_report(obj; backend = :text)) : expected_report
        rel_rep, _ = Friedman.render_report(reloaded; backend = :text)
        @test _normalize_newlines(rel_rep) == _normalize_newlines(orig_rep)
    end
    return reloaded
end

"""
    assert_plot_export(obj, tmpdir; formats=(:svg, :png, :pdf, :html)) -> Dict{Symbol,Friedman.ArtifactPayload}

Export `obj` headlessly via `Friedman.export_plot` across all requested formats and
validate file existence, SHA-256 digests, and binary/XML/HTML headers.
"""
function assert_plot_export(
    @nospecialize(obj),
    tmpdir::AbstractString;
    formats::Tuple = (:svg, :png, :pdf, :html),
)::Dict{Symbol,Friedman.ArtifactPayload}
    ctx = Friedman.ExecutionContext(; cwd = String(tmpdir), data_root = String(tmpdir))
    out = Dict{Symbol,Friedman.ArtifactPayload}()
    for fmt in formats
        ext = string(fmt)
        art = Friedman.export_plot(obj, "figure.$(ext)"; ctx = ctx)
        @test art.kind == "plot"
        @test art.format == ext
        @test art.bytes > 0
        @test occursin(_SHA256_RE, art.sha256)
        @test isfile(art.path)

        raw = read(art.path)
        if fmt === :svg
            s = String(raw)
            @test occursin("<svg", s)
            @test occursin("</svg>", s)
        elseif fmt === :png
            @test length(raw) >= 24
            @test raw[1:8] == _PNG_MAGIC
            @test get(art.meta, "width", 0) > 0
            @test get(art.meta, "height", 0) > 0
        elseif fmt === :pdf
            @test length(raw) >= 7
            @test startswith(String(raw[1:7]), "%PDF-1.")
        elseif fmt === :html
            s = String(raw)
            @test occursin("<!DOCTYPE html>", s) || occursin("<html", s)
        end
        out[fmt] = art
    end
    return out
end

const _BIBTEX_KEY_RE = r"^@(?:article|book|incollection|techreport|misc)\{([^,\s]+)\s*,"im
const _SEARCH_CATALOG_REFS_CACHE = Base.Lockable(Dict{String,Dict{String,Vector{String}}}())

function _load_catalog_ref_keys(catalog_path::AbstractString)::Dict{String,Vector{String}}
    p = normpath(abspath(String(catalog_path)))
    return lock(_SEARCH_CATALOG_REFS_CACHE) do cache
        cached = get(cache, p, nothing)
        cached !== nothing && return cached
        parsed = TOML.parsefile(p)
        ops_tbl = get(parsed, "ops", Dict{String,Any}())
        out = Dict{String,Vector{String}}()
        for (op_id, entry) in pairs(ops_tbl)
            rks = get(entry, "ref_keys", Any[])
            out[String(op_id)] = String[String(k) for k in rks]
        end
        cache[p] = out
        return out
    end
end

"""
    assert_refs_catalog_parity(op_id::AbstractString, obj; catalog_path=...)

Parse BibTeX citation keys emitted by `MacroEconometricModels.refs(io, obj; format=:bibtex)`
and assert exact set equality against `schema/search_catalog.toml`'s `[ops.<op_id>].ref_keys`.
Returns `true` cleanly when `obj` has no `refs` method or produces empty BibTeX output
(e.g., synthetic DGP containers without `source_refs`).
"""
function assert_refs_catalog_parity(
    op_id::AbstractString,
    @nospecialize(obj);
    catalog_path::AbstractString = normpath(joinpath(@__DIR__, "..", "..", "schema", "search_catalog.toml")),
)
    hasmethod(_MEM.refs, Tuple{IO,typeof(obj)}) || return true
    bib = try
        sprint() do io
            _MEM.refs(io, obj; format = :bibtex)
        end
    catch ex
        ex isa ArgumentError && return true
        rethrow()
    end
    isempty(strip(bib)) && return true
    actual_keys = String[String(m.captures[1]) for m in eachmatch(_BIBTEX_KEY_RE, bib)]
    isempty(actual_keys) && return true
    catalog_refs = _load_catalog_ref_keys(catalog_path)
    oid = String(op_id)
    @test haskey(catalog_refs, oid)
    expected_keys = get(catalog_refs, oid, String[])
    @test Set(actual_keys) == Set(expected_keys)
    return actual_keys
end

end # module TestContracts
