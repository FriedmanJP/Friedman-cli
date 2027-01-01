# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Deterministic SQLite + FTS5 search catalog builder for frdc_search.sqlite.
# Consumes tools/catalog_harvest.jl and writes via libfrdc_sqlite
# (Friedman.sqlite_build_*) matching packaging/thin_wrapper/search_sqlite.c.
#
# Usage:
#   julia --startup-file=no --project=. tools/gen_search_db.jl \
#       --output <path> [--source-stamp <uint64>] [--okf-dir <path>]

using Friedman

if !isdefined(@__MODULE__, :CatalogHarvest)
    include(joinpath(@__DIR__, "catalog_harvest.jl"))
end
if !isdefined(@__MODULE__, :OKFIngest)
    include(joinpath(@__DIR__, "okf_ingest.jl"))
end

const _SEARCH_DB_SCHEMA_VERSION = 210

const _GENERIC_CHOICE_STOPLIST = Set{String}([
    "all", "auto", "none", "default", "fixed", "random", "linear", "both", "mean", "sum", "min", "max",
    "yes", "no", "text", "html", "latex", "json", "csv", "svg", "png", "pdf", "constant", "trend",
    "daily", "weekly", "monthly", "quarterly", "semiannual", "yearly", "annual", "mixed", "other",
    "dummy", "diffuse", "stationary", "explicit", "kappa", "normal", "left", "right", "less", "greater",
    "two sided", "level", "diff", "log", "first", "last", "full", "open", "closed", "fast", "slow",
    "high", "low", "exact", "approx", "bootstrap", "asymptotic", "single", "multi", "multiple", "panel",
    "time", "unit", "twoway", "oneway", "joint", "wald", "score", "test", "run", "list", "info", "show",
    "help", "table", "plot", "data", "model", "rule", "policy", "series", "matrix", "vector", "scalar",
    "control", "core", "error", "omit", "warn", "drop", "keep", "zero", "one", "two", "equal", "unequal",
    "common", "free", "restricted", "unrestricted", "standard", "robust", "classical", "generalized",
    "conditional", "unconditional", "symmetric", "asymmetric", "positive", "negative", "additive",
    "multiplicative", "forward", "backward", "stepwise", "complete", "partial", "true", "false",
    "cluster", "white", "conic", "point", "window", "global", "local", "sample", "block", "medium",
    "small", "large", "basic", "simple", "nested", "pooled", "within", "between", "thanks", "controls",
    "vars", "aria", "empirical", "theoretical", "analytical", "numerical", "parametric", "nonparametric",
    "semiparametric", "bayesian", "frequentist", "absolute", "relative", "uniform", "gaussian",
    "student", "student t", "triangular", "quartic", "quadratic", "cubic", "manual", "adaptive",
    "iterative", "direct", "indirect", "recursive", "static", "dynamic", "short", "long", "inner",
    "outer", "upper", "lower", "ratio", "index", "count", "share", "power", "order", "stage", "period",
    "horizon", "method", "kernel", "metric", "basis", "weight", "weights", "price", "value", "values",
    "names", "labels", "format", "backend", "output", "input", "start", "final", "total", "hybrid",
    "paired", "unpaired", "median", "quantile", "percent", "degrees", "radians", "hours", "years",
    "months", "weeks", "days", "varying", "universal", "casewise", "pairwise", "never treated",
    "not yet treated", "unrestricted constant", "unrestricted trend", "unit effect", "unit variance",
    "rectangular", "bartlett", "euclidean", "haversine", "kfold", "timeseries", "bic", "aic", "hqic",
    "ebic", "adf", "sensitivity", "constrained", "loss", "slsqp", "projection", "minnorm", "surprise",
    "news", "administered", "market", "expansion", "recession", "trigonometric", "seats", "x11",
    "delta", "paths", "trace", "density", "running", "acf", "pacf", "ccf", "grid", "euler", "htm",
])

_norm_sep(raw::AbstractString)::String = strip(replace(lowercase(String(raw)), r"[\s_-]+" => " "))
_norm_dot(raw::AbstractString)::String = strip(replace(lowercase(String(raw)), r"\s+" => "."))

function _stable_json(io::IO, x)::Nothing
    if x === nothing || x === missing
        write(io, "null")
    elseif x isa Bool
        write(io, x ? "true" : "false")
    elseif x isa Integer
        write(io, string(x))
    elseif x isa AbstractFloat
        write(io, isfinite(x) ? string(Float64(x)) : "null")
    elseif x isa AbstractString || x isa Symbol
        Friedman.write_json_value(io, string(x))
    elseif x isa AbstractVector || x isa Tuple
        write(io, '[')
        for (i, el) in enumerate(x)
            i > 1 && write(io, ',')
            _stable_json(io, el)
        end
        write(io, ']')
    elseif x isa AbstractDict
        ks = sort!(String[string(k) for k in keys(x)])
        write(io, '{')
        for (i, k) in enumerate(ks)
            i > 1 && write(io, ',')
            Friedman.write_json_value(io, k)
            write(io, ':')
            _stable_json(io, haskey(x, k) ? x[k] : x[Symbol(k)])
        end
        write(io, '}')
    else
        Friedman.write_json_value(io, string(x))
    end
    return nothing
end

function _stable_json_str(x)::String
    io = IOBuffer()
    _stable_json(io, x)
    return String(take!(io))
end

function _find_param_spec(spec::Friedman.OpSpec, raw_key::AbstractString)
    k = String(raw_key)
    k_snake = replace(k, "-" => "_")
    for p in spec.params
        (string(p.name) == k || string(p.name) == k_snake) && return p
    end
    return nothing
end

function _validate_implied_params!(
    spec::Friedman.OpSpec, implied, context_label::AbstractString, errors::Vector{String},
)::Union{Nothing,String}
    implied === nothing && return nothing
    if !(implied isa AbstractDict)
        push!(errors, "$(context_label): implied params must be a table/dict")
        return nothing
    end
    isempty(implied) && return nothing
    clean = Dict{String,Any}()
    for (rk, rv) in pairs(implied)
        k = String(rk)
        p = _find_param_spec(spec, k)
        if p === nothing
            push!(errors, "$(context_label): implied param '$(k)' does not exist on op '$(spec.id)'")
            continue
        end
        if p.choices !== nothing && !isempty(p.choices) && !(string(rv) in p.choices)
            push!(errors, "$(context_label): implied $(k)='$(rv)' not in choices $(p.choices) on '$(spec.id)'")
            continue
        end
        clean[string(p.name)] = CatalogHarvest.pack_json_safe(rv)
    end
    return isempty(clean) ? nothing : _stable_json_str(clean)
end

function _format_flags_hint(raw_hint)::Union{Nothing,String}
    raw_hint === nothing && return nothing
    if raw_hint isa AbstractString
        s = strip(String(raw_hint))
        return isempty(s) ? nothing : s
    elseif raw_hint isa AbstractVector
        parts = String[strip(String(x)) for x in raw_hint if !isempty(strip(String(x)))]
        return isempty(parts) ? nothing : join(parts, " ")
    end
    return nothing
end

_opt_str(v)::Union{Nothing,String} =
    (v === nothing || isempty(strip(string(v)))) ? nothing : strip(string(v))

function _validate_and_collect_records(harvest)
    ops_raw = harvest.ops_raw
    op_by_id = Dict{String,Friedman.OpSpec}(s.id => s for s in ops_raw)
    real_op_ids = Set{String}(keys(op_by_id))
    cat = harvest.search_toml
    cat_ops = get(cat, "ops", Dict{String,Any}())
    cat_concepts = get(cat, "concepts", Dict{String,Any}())
    cat_edges = get(cat, "workflow_edges", Any[])
    references = harvest.references
    errors = String[]

    # 1. Zero-orphan & stale-key gate
    for s in ops_raw
        if !haskey(cat_ops, s.id)
            push!(errors, "ORPHAN OP: '$(s.id)' missing from schema/search_catalog.toml [ops]")
            continue
        end
        entry = cat_ops[s.id]
        cid = strip(string(get(entry, "concept", "")))
        if isempty(cid)
            push!(errors, "MISSING CONCEPT: op '$(s.id)' has empty concept")
        elseif !haskey(cat_concepts, cid)
            push!(errors, "INVALID CONCEPT: op '$(s.id)' references unknown concept '$(cid)'")
        end
        auth = get(entry, "authority", nothing)
        if !(auth isa Real) || auth isa Bool || !(0.1 <= Float64(auth) <= 1.0)
            push!(errors, "INVALID AUTHORITY: op '$(s.id)' authority=$(repr(auth)) must be in [0.1, 1.0]")
        end
    end
    for oid in sort!(collect(keys(cat_ops)))
        !(oid in real_op_ids) && push!(errors, "STALE OP: schema/search_catalog.toml lists nonexistent op '$(oid)'")
    end

    # 2. Citation gate + alias / virtual_id / implied-param gate
    alias_rows = Dict{Tuple{String,String},Tuple{Int,String,Union{Nothing,String},Union{Nothing,String},Union{Nothing,String}}}()
    function add_alias!(anorm, op_id, prio, kind, imp_json, fhint, note)
        (isempty(anorm) || anorm in real_op_ids) && return
        key = (anorm, op_id)
        (haskey(alias_rows, key) && prio <= alias_rows[key][1]) && return
        alias_rows[key] = (prio, kind, imp_json, fhint, note)
    end

    op_alias_tokens = Dict{String,Vector{String}}()
    op_ref_authors = Dict{String,Vector{String}}()
    op_ref_titles = Dict{String,Vector{String}}()

    for s in ops_raw
        haskey(cat_ops, s.id) || continue
        entry = cat_ops[s.id]
        atoks, seen_a = String[], Set{String}()
        push_atok!(txt) = (t = strip(String(txt)); (!isempty(t) && !(t in seen_a)) && (push!(seen_a, t); push!(atoks, t)))

        for raw_rk in get(entry, "ref_keys", Any[])
            rk = String(raw_rk)
            if !haskey(references, rk)
                push!(errors, "MISSING REF: op '$(s.id)' cites unknown ref_key '$(rk)'")
                continue
            end
            rinfo = references[rk]
            append!(get!(op_ref_authors, s.id, String[]), rinfo["surnames"])
            rinfo["year"] > 0 && push!(get!(op_ref_authors, s.id, String[]), string(rinfo["year"]))
            push!(get!(op_ref_titles, s.id, String[]), rinfo["title_ascii"])
        end

        for raw_a in get(entry, "aliases", Any[])
            if raw_a isa AbstractString
                push_atok!(raw_a)
                add_alias!(_norm_sep(raw_a), s.id, 90, "acronym", nothing, nothing, nothing)
            elseif raw_a isa AbstractDict
                astr = strip(string(get(raw_a, "alias", "")))
                if isempty(astr)
                    push!(errors, "EMPTY ALIAS: op '$(s.id)' has alias table with empty 'alias'")
                    continue
                end
                imp_json = _validate_implied_params!(s, get(raw_a, "implied", nothing), "alias '$(astr)' -> '$(s.id)'", errors)
                fhint = _format_flags_hint(get(raw_a, "required_flags_hint", nothing))
                note = _opt_str(get(raw_a, "note", nothing))
                prio = Int(get(raw_a, "priority", imp_json === nothing ? 90 : 88))
                push_atok!(astr)
                add_alias!(_norm_sep(astr), s.id, prio, "acronym", imp_json, fhint, note)
            else
                push!(errors, "INVALID ALIAS: op '$(s.id)' contains non-string/non-table alias")
            end
        end

        for raw_v in get(entry, "virtual_ids", Any[])
            vid, imp_raw, fhint, note = if raw_v isa AbstractString
                (strip(String(raw_v)), nothing, nothing, nothing)
            elseif raw_v isa AbstractDict
                (strip(string(get(raw_v, "id", ""))), get(raw_v, "implied", nothing),
                 _format_flags_hint(get(raw_v, "required_flags_hint", nothing)), _opt_str(get(raw_v, "note", nothing)))
            else
                push!(errors, "INVALID VIRTUAL_ID: op '$(s.id)' contains non-string/non-table virtual_id")
                continue
            end
            if isempty(vid)
                push!(errors, "EMPTY VIRTUAL_ID: op '$(s.id)' has empty virtual_id")
                continue
            end
            vn = _norm_dot(vid)
            if vn in real_op_ids
                push!(errors, "VIRTUAL_ID COLLISION: '$(vid)' on '$(s.id)' collides with a real op ID")
                continue
            end
            imp_json = _validate_implied_params!(s, imp_raw, "virtual_id '$(vid)' -> '$(s.id)'", errors)
            push_atok!(replace(vid, "." => " "))
            add_alias!(vn, s.id, 100, "virtual_op", imp_json, fhint, note)
        end
        op_alias_tokens[s.id] = atoks
    end

    # 3. Auto-harvest discriminative ParamSpec.choices as param_choice aliases
    choice_owners = Dict{String,Vector{Tuple{String,String}}}()
    for s in ops_raw, p in s.params
        (p.choices === nothing || isempty(p.choices)) && continue
        for ch in p.choices
            cn = _norm_sep(ch)
            isempty(cn) && continue
            (length(cn) >= 5 || (occursin('_', ch) && length(cn) >= 4)) || continue
            (cn in _GENERIC_CHOICE_STOPLIST) && continue
            push!(get!(choice_owners, cn, Tuple{String,String}[]), (s.id, p.cli_flag))
        end
    end
    for (cn, owners) in choice_owners
        if 1 <= length(unique(first.(owners))) <= 3
            for (oid, flag) in owners
                add_alias!(cn, oid, 50, "param_choice", nothing, "$(flag) $(replace(cn, ' ' => '_'))", nothing)
            end
        end
    end

    # 4. Concept graph validation
    concept_rows = Tuple{String,String,String,String}[]
    concept_op_rows = Tuple{String,String,Int,String}[]
    concept_meta = Dict{String,Tuple{String,Vector{String},String}}()
    for cid in sort!(collect(keys(cat_concepts)))
        cdict = cat_concepts[cid]
        title = strip(string(get(cdict, "title", cid)))
        summ = strip(string(get(cdict, "summary", "")))
        phrases = String[strip(string(p)) for p in get(cdict, "phrases", Any[]) if !isempty(strip(string(p)))]
        listed_ops = String[strip(string(o)) for o in get(cdict, "ops", Any[]) if !isempty(strip(string(o)))]
        for oid in listed_ops
            !(oid in real_op_ids) && push!(errors, "STALE CONCEPT OP: concept '$(cid)' references nonexistent op '$(oid)'")
        end
        assigned = String[s.id for s in ops_raw if haskey(cat_ops, s.id) && string(get(cat_ops[s.id], "concept", "")) == cid]
        seen_c = Set{String}(listed_ops)
        extras = sort!(String[oid for oid in assigned if !(oid in seen_c)];
                       by = oid -> (-Float64(get(cat_ops[oid], "authority", 0.5)), oid))
        for (idx, oid) in enumerate(vcat(filter(oid -> oid in real_op_ids, listed_ops), extras))
            push!(concept_op_rows, (cid, oid, idx, idx == 1 ? "primary" : (idx <= 3 ? "core" : "variant")))
        end
        push!(concept_rows, (cid, title, _stable_json_str(phrases), summ))
        concept_meta[cid] = (title, phrases, summ)
    end
    sort!(concept_op_rows; by = t -> (t[1], t[3], t[2]))

    # 5. Workflow edges validation
    edge_rows = Tuple{String,String,String,Float64}[]
    seen_edges = Set{Tuple{String,String,String}}()
    for raw_e in cat_edges
        from_id = strip(string(get(raw_e, "from", "")))
        to_id = strip(string(get(raw_e, "to", "")))
        rel = strip(string(get(raw_e, "relation", "")))
        w = Float64(get(raw_e, "weight", 1.0))
        if !(from_id in real_op_ids) || !(to_id in real_op_ids)
            push!(errors, "INVALID EDGE: unknown endpoint $(from_id) -> $(to_id)")
            continue
        elseif isempty(rel) || !isfinite(w) || w <= 0.0
            push!(errors, "INVALID EDGE: $(from_id) -> $(to_id) relation='$(rel)' weight=$(w)")
            continue
        end
        ek = (from_id, to_id, rel)
        ek in seen_edges && continue
        push!(seen_edges, ek)
        push!(edge_rows, (from_id, to_id, rel, w))
    end
    sort!(edge_rows; by = t -> (t[1], t[2], t[3]))

    if !isempty(errors)
        msg = "Search catalog validation failed with $(length(errors)) error(s):\n  - " *
              join(errors[1:min(end, 40)], "\n  - ")
        length(errors) > 40 && (msg *= "\n  ... ($(length(errors) - 40) more)")
        error(msg)
    end

    return (
        cat_ops = cat_ops,
        alias_rows = sort!(collect(pairs(alias_rows)); by = p -> (p.first[1], p.first[2])),
        concept_rows = concept_rows,
        concept_op_rows = concept_op_rows,
        concept_meta = concept_meta,
        edge_rows = edge_rows,
        op_alias_tokens = op_alias_tokens,
        op_ref_authors = op_ref_authors,
        op_ref_titles = op_ref_titles,
    )
end

const _SCHEMA_SQL = """
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
CREATE TABLE strict_aliases (
    alias_norm TEXT NOT NULL, op_id TEXT NOT NULL, priority INTEGER NOT NULL,
    match_kind TEXT NOT NULL CHECK (match_kind IN ('acronym', 'virtual_op', 'param_choice')),
    implied_params_json TEXT, required_flags_hint TEXT, note TEXT,
    PRIMARY KEY (alias_norm, op_id)
) WITHOUT ROWID;
CREATE TABLE ops (
    op_row INTEGER PRIMARY KEY, op_id TEXT NOT NULL UNIQUE, path_json TEXT NOT NULL,
    pillar TEXT NOT NULL, pillar_bit INTEGER NOT NULL, authority REAL NOT NULL,
    accepts_handle INTEGER NOT NULL, produces_handle INTEGER NOT NULL, supports_plot INTEGER NOT NULL,
    upstream_fn TEXT, summary TEXT NOT NULL, tags_json TEXT NOT NULL, primary_concept_id TEXT NOT NULL,
    flags_json TEXT NOT NULL, bool_flags_json TEXT NOT NULL
);
CREATE TABLE concepts (
    concept_id TEXT PRIMARY KEY, title TEXT NOT NULL, phrases_json TEXT NOT NULL, summary TEXT NOT NULL
) WITHOUT ROWID;
CREATE TABLE concept_ops (
    concept_id TEXT NOT NULL, op_id TEXT NOT NULL, rank INTEGER NOT NULL, role TEXT NOT NULL,
    PRIMARY KEY (concept_id, op_id)
) WITHOUT ROWID;
CREATE TABLE workflow_edges (
    from_op_id TEXT NOT NULL, to_op_id TEXT NOT NULL, relation TEXT NOT NULL, weight REAL NOT NULL,
    PRIMARY KEY (from_op_id, to_op_id, relation)
) WITHOUT ROWID;
CREATE VIRTUAL TABLE ops_exact_fts USING fts5(
    op_id, path_tokens, aliases_and_tags, choices_and_flags, authors,
    tokenize = 'unicode61 remove_diacritics 2'
);
CREATE VIRTUAL TABLE ops_prose_fts USING fts5(
    summary, param_descriptions, concept_context,
    tokenize = 'porter unicode61 remove_diacritics 2'
);
"""

const _OKF_SCHEMA_SQL = """
CREATE TABLE okf_concepts (
    okf_row INTEGER PRIMARY KEY,
    okf_id TEXT NOT NULL UNIQUE,
    title TEXT NOT NULL,
    summary TEXT NOT NULL,
    domain TEXT NOT NULL,
    primary_ops_json TEXT NOT NULL,
    body_md TEXT NOT NULL,
    source_url TEXT NOT NULL
);
CREATE VIRTUAL TABLE okf_fts USING fts5(
    okf_id, title, summary, domain, tags, body_md,
    tokenize = 'porter unicode61 remove_diacritics 2'
);
"""

function _exec_row!(st::Friedman.SqliteWriterStmt, vals...)::Nothing
    for (i, v) in enumerate(vals)
        Friedman.sqlite_build_bind!(st, i, v)
    end
    rc = Friedman.sqlite_build_step!(st)
    rc == 101 || error("Expected SQLITE_DONE (101), got $(rc)")
    Friedman.sqlite_build_reset!(st)
    Friedman.sqlite_build_clear_bindings!(st)
    return nothing
end

function _extra_meta_facets(spec::Friedman.OpSpec, harvest)
    alias_extra, author_extra, prose_extra = String[], String[], String[]
    if spec.id == "structural.preset"
        for p in harvest.presets
            push!(alias_extra, replace(p["name"], "_" => " "))
            push!(author_extra, replace(p["name"], "_" => " "))
            push!(prose_extra, p["description"])
        end
    elseif spec.id == "data.example"
        for d in harvest.datasets
            push!(alias_extra, replace(d["name"], "_" => " "))
            push!(prose_extra, d["description"])
        end
    elseif spec.id == "data.simulate"
        for g in harvest.dgps
            push!(alias_extra, replace(g["name"], "_" => " "))
            push!(prose_extra, g["container"])
        end
    elseif spec.id == "data.truth" && isdefined(Friedman, :_TRUTH_SPECS)
        for t in getfield(Friedman, :_TRUTH_SPECS)
            push!(alias_extra, replace(String(t.name), "_" => " "))
            push!(prose_extra, String(t.inputs))
        end
    end
    return (alias_extra, author_extra, prose_extra)
end

"""
    generate_search_db(output_path; source_stamp=0, repo_root=..., catalog_path=..., okf_dir=nothing)

Validate `schema/search_catalog.toml` against the live registry and
`MacroEconometricModels/data/references.toml`, then write a deterministic
`frdc_search.sqlite` catalog using `libfrdc_sqlite`. When `okf_dir` (or
`FRDC_OKF_DIR`) points to an OKF v0.3 bundle directory, optionally populates
`okf_concepts` and `okf_fts`; otherwise omits both tables cleanly.
"""
function generate_search_db(
    output_path::AbstractString;
    source_stamp::UInt64 = UInt64(0),
    repo_root::AbstractString = normpath(joinpath(@__DIR__, "..")),
    catalog_path::AbstractString = joinpath(repo_root, "schema", "search_catalog.toml"),
    okf_dir::Union{Nothing,AbstractString} = nothing,
)
    harvest = CatalogHarvest.harvest_catalog(;
        repo_root = repo_root, catalog_path = catalog_path,
        include_mcp = false, require_search_toml = true,
    )
    recs = _validate_and_collect_records(harvest)
    resolved_okf = OKFIngest.resolve_okf_dir(; cli_dir = okf_dir)
    real_op_ids = Set{String}(s.id for s in harvest.ops_raw)
    okf_rows = resolved_okf === nothing ? NamedTuple[] : OKFIngest.ingest_okf_bundle(resolved_okf, real_op_ids)
    has_okf = !isempty(okf_rows)

    abs_out = abspath(String(output_path))
    isdir(dirname(abs_out)) || mkpath(dirname(abs_out))
    tmp_path = abs_out * ".tmp." * string(getpid()) * "." * string(time_ns())
    isfile(tmp_path) && rm(tmp_path; force = true)

    try
        Friedman.sqlite_build_open(tmp_path) do db
            Friedman.sqlite_build_exec!(db, "PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;")
            Friedman.sqlite_build_exec!(db, _SCHEMA_SQL)
            has_okf && Friedman.sqlite_build_exec!(db, _OKF_SCHEMA_SQL)
            Friedman.sqlite_build_exec!(db, "BEGIN IMMEDIATE;")

            meta_pairs = Tuple{String,String}[
                ("cli_version", harvest.cli_version), ("concept_count", string(length(recs.concept_rows))),
                ("dataset_count", string(length(harvest.datasets))), ("dgp_count", string(length(harvest.dgps))),
                ("mems_version", harvest.mems_version), ("op_count", string(length(harvest.ops_raw))),
                ("preset_count", string(length(harvest.presets))), ("ref_count", string(length(harvest.references))),
                ("schema_version", string(_SEARCH_DB_SCHEMA_VERSION)), ("source_stamp", string(source_stamp)),
                ("strict_alias_count", string(length(recs.alias_rows))),
                ("workflow_edge_count", string(length(recs.edge_rows))),
            ]
            has_okf && push!(meta_pairs, ("okf_concept_count", string(length(okf_rows))))
            sort!(meta_pairs; by = first)
            Friedman.sqlite_build_prepare(db, "INSERT INTO meta(key, value) VALUES (?1, ?2);") do st
                for (k, v) in meta_pairs; _exec_row!(st, k, v); end
            end
            Friedman.sqlite_build_prepare(
                db, "INSERT INTO concepts(concept_id, title, phrases_json, summary) VALUES (?1, ?2, ?3, ?4);",
            ) do st
                for row in recs.concept_rows; _exec_row!(st, row...); end
            end

            sql_op = "INSERT INTO ops(op_row, op_id, path_json, pillar, pillar_bit, authority, accepts_handle, " *
                     "produces_handle, supports_plot, upstream_fn, summary, tags_json, primary_concept_id, " *
                     "flags_json, bool_flags_json) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15);"
            sql_ex = "INSERT INTO ops_exact_fts(rowid, op_id, path_tokens, aliases_and_tags, " *
                     "choices_and_flags, authors) VALUES (?1,?2,?3,?4,?5,?6);"
            sql_pr = "INSERT INTO ops_prose_fts(rowid, summary, param_descriptions, concept_context) " *
                     "VALUES (?1,?2,?3,?4);"
            Friedman.sqlite_build_prepare(db, sql_op) do st_op
                Friedman.sqlite_build_prepare(db, sql_ex) do st_ex
                    Friedman.sqlite_build_prepare(db, sql_pr) do st_pr
                        for (row_idx, spec) in enumerate(harvest.ops_raw)
                            entry = recs.cat_ops[spec.id]
                            cid = String(entry["concept"])
                            ufn = spec.upstream_fn === nothing ? nothing : string(spec.upstream_fn)
                            flag_names = sort!(unique!(String[lstrip(lowercase(p.cli_flag), '-') for p in spec.params if !isempty(lstrip(p.cli_flag, '-'))]))
                            bool_flag_names = sort!(unique!(String[lstrip(lowercase(p.cli_flag), '-') for p in spec.params if p.type == :bool && !isempty(lstrip(p.cli_flag, '-'))]))
                            _exec_row!(st_op, row_idx, spec.id, _stable_json_str(spec.path),
                                       string(spec.pillar), Int(Friedman.PILLAR_BITS[spec.pillar]),
                                       Float64(entry["authority"]), spec.accepts_handle,
                                       spec.produces_handle, spec.supports_plot, ufn,
                                       spec.summary, _stable_json_str(spec.tags), cid,
                                       _stable_json_str(flag_names), _stable_json_str(bool_flag_names))

                            alias_extra, author_extra, prose_extra = _extra_meta_facets(spec, harvest)
                            id_toks = replace(spec.id, r"[._-]" => " ") * " " * spec.id
                            path_toks = join(spec.path, " ") * " " * replace(join(spec.path, " "), "-" => " ")
                            at_parts = vcat(get(recs.op_alias_tokens, spec.id, String[]), spec.tags, alias_extra)
                            cf_parts, pd_parts = String[], String[]
                            for p in spec.params
                                push!(cf_parts, replace(string(p.name), "_" => " "))
                                push!(cf_parts, replace(p.cli_flag, "-" => " "))
                                p.choices !== nothing && append!(cf_parts, [replace(ch, "_" => " ") for ch in p.choices])
                                push!(pd_parts, p.description)
                            end
                            author_parts = unique(vcat(get(recs.op_ref_authors, spec.id, String[]), author_extra))
                            ctitle, cphrases, csumm = get(recs.concept_meta, cid, ("", String[], ""))
                            ctx_parts = vcat([ctitle, csumm], cphrases, get(recs.op_ref_titles, spec.id, String[]), prose_extra)

                            _exec_row!(st_ex, row_idx, id_toks, path_toks, join(at_parts, " "),
                                       join(cf_parts, " "), join(author_parts, " "))
                            _exec_row!(st_pr, row_idx, spec.summary, join(pd_parts, " "), join(ctx_parts, " "))
                        end
                    end
                end
            end

            Friedman.sqlite_build_prepare(
                db, "INSERT INTO concept_ops(concept_id, op_id, rank, role) VALUES (?1, ?2, ?3, ?4);",
            ) do st
                for row in recs.concept_op_rows; _exec_row!(st, row...); end
            end
            Friedman.sqlite_build_prepare(
                db, "INSERT INTO workflow_edges(from_op_id, to_op_id, relation, weight) VALUES (?1, ?2, ?3, ?4);",
            ) do st
                for row in recs.edge_rows; _exec_row!(st, row...); end
            end
            Friedman.sqlite_build_prepare(
                db, "INSERT INTO strict_aliases(alias_norm, op_id, priority, match_kind, " *
                    "implied_params_json, required_flags_hint, note) VALUES (?1,?2,?3,?4,?5,?6,?7);",
            ) do st
                for ((anorm, oid), (prio, kind, imp, fhint, note)) in recs.alias_rows
                    _exec_row!(st, anorm, oid, prio, kind, imp, fhint, note)
                end
            end

            if has_okf
                sql_oc = "INSERT INTO okf_concepts(okf_row, okf_id, title, summary, domain, " *
                         "primary_ops_json, body_md, source_url) VALUES (?1,?2,?3,?4,?5,?6,?7,?8);"
                sql_of = "INSERT INTO okf_fts(rowid, okf_id, title, summary, domain, tags, body_md) " *
                         "VALUES (?1,?2,?3,?4,?5,?6,?7);"
                Friedman.sqlite_build_prepare(db, sql_oc) do st_oc
                    Friedman.sqlite_build_prepare(db, sql_of) do st_of
                        for (oidx, r) in enumerate(okf_rows)
                            _exec_row!(st_oc, oidx, r.okf_id, r.title, r.summary, r.domain,
                                       _stable_json_str(r.primary_ops), r.body_md, r.source_url)
                            _exec_row!(st_of, oidx, replace(r.okf_id, r"[/_-]" => " ") * " " * r.okf_id,
                                       r.title, r.summary, r.domain, r.tags, r.body_md)
                        end
                    end
                end
            end

            Friedman.sqlite_build_exec!(db, "COMMIT;")
            Friedman.sqlite_build_exec!(db, "INSERT INTO ops_exact_fts(ops_exact_fts) VALUES('optimize');")
            Friedman.sqlite_build_exec!(db, "INSERT INTO ops_prose_fts(ops_prose_fts) VALUES('optimize');")
            has_okf && Friedman.sqlite_build_exec!(db, "INSERT INTO okf_fts(okf_fts) VALUES('optimize');")
            Friedman.sqlite_build_exec!(db, "PRAGMA user_version = $(_SEARCH_DB_SCHEMA_VERSION);")
            Friedman.sqlite_build_exec!(db, "VACUUM;")
        end
        mv(tmp_path, abs_out; force = true)
    catch
        isfile(tmp_path) && rm(tmp_path; force = true)
        rethrow()
    end

    return (
        path = abs_out, bytes = filesize(abs_out), op_count = length(harvest.ops_raw),
        concept_count = length(recs.concept_rows), alias_count = length(recs.alias_rows),
        edge_count = length(recs.edge_rows), okf_count = length(okf_rows),
        source_stamp = source_stamp,
    )
end

function _parse_cli_args(args::Vector{String})
    out, stamp, okf_dir, i = "", UInt64(0), nothing, 1
    while i <= length(args)
        a = args[i]
        if a == "--output"
            i + 1 <= length(args) || error("--output requires a file path")
            out = args[i + 1]; i += 2
        elseif startswith(a, "--output=")
            out = a[10:end]; i += 1
        elseif a == "--source-stamp"
            i + 1 <= length(args) || error("--source-stamp requires an unsigned integer")
            stamp = parse(UInt64, args[i + 1]); i += 2
        elseif startswith(a, "--source-stamp=")
            stamp = parse(UInt64, a[16:end]); i += 1
        elseif a == "--okf-dir"
            i + 1 <= length(args) || error("--okf-dir requires a directory path")
            okf_dir = args[i + 1]; i += 2
        elseif startswith(a, "--okf-dir=")
            okf_dir = a[11:end]; i += 1
        else
            error("Unknown argument: $(a)")
        end
    end
    isempty(out) && error("Usage: julia --startup-file=no --project=. tools/gen_search_db.jl --output <path> [--source-stamp <uint64>] [--okf-dir <path>]")
    return (output = out, source_stamp = stamp, okf_dir = okf_dir)
end

if abspath(PROGRAM_FILE) == @__FILE__
    opts = _parse_cli_args(ARGS)
    stats = generate_search_db(opts.output; source_stamp = opts.source_stamp, okf_dir = opts.okf_dir)
    println("Generated frdc_search.sqlite: $(stats.path) ($(round(stats.bytes / 1024; digits = 1)) KiB, " *
            "ops=$(stats.op_count), concepts=$(stats.concept_count), aliases=$(stats.alias_count), " *
            "edges=$(stats.edge_count), okf=$(stats.okf_count), stamp=$(stats.source_stamp))")
end
