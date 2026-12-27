# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _SQLITE_OK = Cint(0)
const _SQLITE_ROW = Cint(100)
const _SQLITE_DONE = Cint(101)
const _SQLITE_INTEGER = Cint(1)
const _SQLITE_FLOAT = Cint(2)
const _SQLITE_TEXT = Cint(3)
const _SQLITE_NULL = Cint(5)

const _SQLITE_LIB_HANDLES = Base.Lockable(Dict{String,Ptr{Cvoid}}())

function _sqlite_lib_filename()::String
    @static if Sys.iswindows()
        return "libfrdc_sqlite.dll"
    elseif Sys.isapple()
        return "libfrdc_sqlite.dylib"
    else
        return "libfrdc_sqlite.so"
    end
end

function _repo_root_from_bridge()::String
    return normpath(joinpath(@__DIR__, "..", ".."))
end

function _candidate_sqlite_lib_paths()::Vector{String}
    libname = _sqlite_lib_filename()
    cands = String[]
    env_lib = strip(get(ENV, "FRDC_SQLITE_LIB", ""))
    !isempty(env_lib) && push!(cands, env_lib)

    app_root = normpath(joinpath(Sys.BINDIR, ".."))
    push!(cands, joinpath(app_root, "lib", libname))
    push!(cands, joinpath(Sys.BINDIR, "lib", libname))
    @static if Sys.iswindows()
        push!(cands, joinpath(Sys.BINDIR, libname))
    end
    push!(cands, joinpath(_repo_root_from_bridge(), "build", "dev-wrapper", "lib", libname))
    push!(cands, joinpath(pwd(), "build", "dev-wrapper", "lib", libname))
    return cands
end

function _resolve_sqlite_lib_path()::String
    env_lib = strip(get(ENV, "FRDC_SQLITE_LIB", ""))
    if !isempty(env_lib)
        return env_lib
    end
    for p in _candidate_sqlite_lib_paths()
        isfile(p) && return p
    end
    return _sqlite_lib_filename()
end

function _open_sqlite_lib()::Ptr{Cvoid}
    target = _resolve_sqlite_lib_path()
    return lock(_SQLITE_LIB_HANDLES) do cache
        existing = get(cache, target, C_NULL)
        existing != C_NULL && return existing

        h = Base.Libc.Libdl.dlopen(target; throw_error = false)
        if h === nothing || h == C_NULL
            throw(FrdcError(
                "env/sqlite-lib-missing",
                "Could not load libfrdc_sqlite from '$(target)'.";
                exit_code = 6,
                fix_hint = "Build libfrdc_sqlite via tools/build_thin_wrapper.jl or set FRDC_SQLITE_LIB.",
            ))
        end
        cache[target] = h
        return h
    end
end

function _sqlite_sym(name::Symbol)::Ptr{Cvoid}
    h = _open_sqlite_lib()
    fn = Base.Libc.Libdl.dlsym(h, name; throw_error = false)
    if fn === nothing || fn == C_NULL
        throw(FrdcError(
            "env/sqlite-symbol-missing",
            "Missing exported symbol '$(name)' in libfrdc_sqlite.";
            exit_code = 6,
            fix_hint = "Rebuild libfrdc_sqlite via tools/build_thin_wrapper.jl.",
        ))
    end
    return fn
end

function _candidate_search_db_paths()::Vector{String}
    cands = String[]
    env_db = strip(get(ENV, "FRDC_SEARCH_DB", ""))
    !isempty(env_db) && push!(cands, env_db)

    app_root = normpath(joinpath(Sys.BINDIR, ".."))
    push!(cands, joinpath(app_root, "share", "frdc", "frdc_search.sqlite"))
    push!(cands, joinpath(Sys.BINDIR, "share", "frdc", "frdc_search.sqlite"))
    push!(cands, joinpath(_repo_root_from_bridge(), "build", "dev-wrapper", "share", "frdc", "frdc_search.sqlite"))
    push!(cands, joinpath(pwd(), "build", "dev-wrapper", "share", "frdc", "frdc_search.sqlite"))
    return cands
end

function _resolve_search_db_path(db_path::Union{Nothing,AbstractString} = nothing)::String
    if db_path !== nothing
        p = strip(String(db_path))
        !isempty(p) && return p
    end
    env_db = strip(get(ENV, "FRDC_SEARCH_DB", ""))
    if !isempty(env_db)
        return env_db
    end
    for p in _candidate_search_db_paths()
        isfile(p) && return p
    end
    throw(FrdcError(
        "env/search-db-missing",
        "Could not locate SQLite search catalog 'frdc_search.sqlite'.";
        exit_code = 6,
        fix_hint = "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB to a valid catalog path.",
    ))
end

function _json_to_plain(x)
    if x isa AbstractDict
        out = Dict{String,Any}()
        for (k, v) in pairs(x)
            out[string(k)] = _json_to_plain(v)
        end
        return out
    elseif x isa AbstractVector
        return Any[_json_to_plain(v) for v in x]
    else
        return x
    end
end

function _take_c_json_dict(out_ptr::Ref{Ptr{Cchar}}, out_len::Ref{Csize_t}, rc::Cint, op_name::AbstractString)::Dict{String,Any}
    free_fn = _sqlite_sym(:frdc_search_free)
    ptr = out_ptr[]
    try
        if rc != _SQLITE_OK || ptr == C_NULL
            throw(FrdcError(
                "env/search-engine-error",
                "$(op_name) failed with C ABI status $(rc).";
                exit_code = 6,
                fix_hint = "Verify frdc_search.sqlite exists and matches the current schema version.",
            ))
        end
        nbytes = Int(out_len[])
        raw = nbytes > 0 ? unsafe_string(Ptr{UInt8}(ptr), nbytes) : unsafe_string(ptr)
        parsed = JSON3.read(raw)
        plain = _json_to_plain(parsed)
        plain isa Dict{String,Any} && return plain
        throw(FrdcError(
            "env/search-engine-error",
            "$(op_name) returned non-object JSON payload.";
            exit_code = 6,
        ))
    finally
        if ptr != C_NULL
            ccall(free_fn, Cvoid, (Ptr{Cchar},), ptr)
        end
    end
end

"""
    sqlite_search_query(query; pillar_mask, limit, include_okf, db_path) -> Dict{String,Any}

Execute the unified Tier 1 + Tier 2 (+ optional Tier 3) SQLite+FTS5 query
engine in `libfrdc_sqlite` via `frdc_search_query_json`. Contains zero SQL or
scoring logic on the Julia side.
"""
function sqlite_search_query(
    query::AbstractString;
    pillar_mask::Integer = UInt32(PILLAR_ALL_MASK),
    limit::Int = 15,
    include_okf::Bool = false,
    db_path::Union{Nothing,AbstractString} = nothing,
)::Dict{String,Any}
    resolved_db = _resolve_search_db_path(db_path)
    isfile(resolved_db) || throw(FrdcError(
        "env/search-db-missing",
        "SQLite search catalog does not exist at '$(resolved_db)'.";
        exit_code = 6,
        fix_hint = "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB.",
    ))
    fn = _sqlite_sym(:frdc_search_query_json)
    out_ptr = Ref{Ptr{Cchar}}(C_NULL)
    out_len = Ref{Csize_t}(0)
    rc = ccall(
        fn,
        Cint,
        (Cstring, Cstring, UInt32, Cint, Cint, Ref{Ptr{Cchar}}, Ref{Csize_t}),
        resolved_db,
        String(query),
        UInt32(pillar_mask),
        Cint(limit),
        Cint(include_okf ? 1 : 0),
        out_ptr,
        out_len,
    )
    return _take_c_json_dict(out_ptr, out_len, rc, "frdc_search_query_json")
end

"""
    sqlite_suggest_op(attempted; pillar_mask, db_path) -> Dict{String,Any}

Resolve unknown or virtual operation IDs and produce RFC 6902 patch suggestions
via `frdc_search_suggest_op_json` in `libfrdc_sqlite`.
"""
function sqlite_suggest_op(
    attempted::AbstractString;
    pillar_mask::Integer = UInt32(PILLAR_ALL_MASK),
    db_path::Union{Nothing,AbstractString} = nothing,
)::Dict{String,Any}
    resolved_db = _resolve_search_db_path(db_path)
    isfile(resolved_db) || throw(FrdcError(
        "env/search-db-missing",
        "SQLite search catalog does not exist at '$(resolved_db)'.";
        exit_code = 6,
        fix_hint = "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB.",
    ))
    fn = _sqlite_sym(:frdc_search_suggest_op_json)
    out_ptr = Ref{Ptr{Cchar}}(C_NULL)
    out_len = Ref{Csize_t}(0)
    rc = ccall(
        fn,
        Cint,
        (Cstring, Cstring, UInt32, Ref{Ptr{Cchar}}, Ref{Csize_t}),
        resolved_db,
        String(attempted),
        UInt32(pillar_mask),
        out_ptr,
        out_len,
    )
    return _take_c_json_dict(out_ptr, out_len, rc, "frdc_search_suggest_op_json")
end

"""
    sqlite_read_concept(concept_id; pillar_mask, db_path) -> Dict{String,Any}

Fetch a concept graph entry and its pillar-filtered ranked operations via
`frdc_search_read_concept_json` in `libfrdc_sqlite`.
"""
function sqlite_read_concept(
    concept_id::AbstractString;
    pillar_mask::Integer = UInt32(PILLAR_ALL_MASK),
    db_path::Union{Nothing,AbstractString} = nothing,
)::Dict{String,Any}
    resolved_db = _resolve_search_db_path(db_path)
    isfile(resolved_db) || throw(FrdcError(
        "env/search-db-missing",
        "SQLite search catalog does not exist at '$(resolved_db)'.";
        exit_code = 6,
        fix_hint = "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB.",
    ))
    fn = _sqlite_sym(:frdc_search_read_concept_json)
    out_ptr = Ref{Ptr{Cchar}}(C_NULL)
    out_len = Ref{Csize_t}(0)
    rc = ccall(
        fn,
        Cint,
        (Cstring, Cstring, UInt32, Ref{Ptr{Cchar}}, Ref{Csize_t}),
        resolved_db,
        String(concept_id),
        UInt32(pillar_mask),
        out_ptr,
        out_len,
    )
    return _take_c_json_dict(out_ptr, out_len, rc, "frdc_search_read_concept_json")
end

"""
    sqlite_read_okf(okf_id; db_path=nothing) -> Dict{String,Any}

Fetch a Tier-3 OKF v0.3 concept card (including `body_md`) via
`frdc_search_read_okf_json` in `libfrdc_sqlite`.
"""
function sqlite_read_okf(
    okf_id::AbstractString;
    db_path::Union{Nothing,AbstractString} = nothing,
)::Dict{String,Any}
    resolved_db = _resolve_search_db_path(db_path)
    isfile(resolved_db) || throw(FrdcError(
        "env/search-db-missing",
        "SQLite search catalog does not exist at '$(resolved_db)'.";
        exit_code = 6,
        fix_hint = "Run tools/build_thin_wrapper.jl or set FRDC_SEARCH_DB.",
    ))
    fn = _sqlite_sym(:frdc_search_read_okf_json)
    out_ptr = Ref{Ptr{Cchar}}(C_NULL)
    out_len = Ref{Csize_t}(0)
    rc = ccall(
        fn,
        Cint,
        (Cstring, Cstring, Ref{Ptr{Cchar}}, Ref{Csize_t}),
        resolved_db,
        String(okf_id),
        out_ptr,
        out_len,
    )
    return _take_c_json_dict(out_ptr, out_len, rc, "frdc_search_read_okf_json")
end

# ---------------------------------------------------------------------------
# Build-time writer wrapper (used by tools/gen_search_db.jl and verification)
# ---------------------------------------------------------------------------

"""
    SqliteWriterDB

Handle to a writable SQLite connection opened through `libfrdc_sqlite` for
build-time catalog generation (`tools/gen_search_db.jl`).
"""
mutable struct SqliteWriterDB
    ptr::Ptr{Cvoid}
end

"""
    SqliteWriterStmt

Handle to a prepared SQLite statement bound to a `SqliteWriterDB`.
"""
mutable struct SqliteWriterStmt
    db::SqliteWriterDB
    ptr::Ptr{Cvoid}
end

function sqlite_build_errmsg(db::SqliteWriterDB)::String
    db.ptr == C_NULL && return "closed sqlite database handle"
    fn = _sqlite_sym(:frdc_sqlite_errmsg)
    p = ccall(fn, Cstring, (Ptr{Cvoid},), db.ptr)
    return p == C_NULL ? "unknown sqlite error" : unsafe_string(p)
end

function _check_writer_db_open(db::SqliteWriterDB)::Nothing
    db.ptr != C_NULL && return nothing
    throw(FrdcError("env/sqlite-closed", "SQLite writer database handle is closed."; exit_code = 6))
end

function _check_writer_stmt_open(stmt::SqliteWriterStmt)::Nothing
    stmt.ptr != C_NULL && return nothing
    throw(FrdcError("env/sqlite-closed", "SQLite prepared statement handle is finalized."; exit_code = 6))
end

"""
    sqlite_build_open(path::AbstractString) -> SqliteWriterDB
    sqlite_build_open(f::Function, path::AbstractString)

Open or create a writable SQLite catalog file via `libfrdc_sqlite`.
"""
function sqlite_build_open(path::AbstractString)::SqliteWriterDB
    fn = _sqlite_sym(:frdc_sqlite_open_rw)
    out = Ref{Ptr{Cvoid}}(C_NULL)
    rc = ccall(fn, Cint, (Cstring, Ref{Ptr{Cvoid}}), String(path), out)
    if rc != _SQLITE_OK || out[] == C_NULL
        db_tmp = SqliteWriterDB(out[])
        msg = out[] != C_NULL ? sqlite_build_errmsg(db_tmp) : "status=$(rc)"
        out[] != C_NULL && sqlite_build_close!(db_tmp)
        throw(FrdcError(
            "env/sqlite-open-failed",
            "Failed to open SQLite catalog '$(path)' for writing: $(msg).";
            exit_code = 6,
        ))
    end
    return SqliteWriterDB(out[])
end

function sqlite_build_open(f::Function, path::AbstractString)
    db = sqlite_build_open(path)
    try
        return f(db)
    finally
        sqlite_build_close!(db)
    end
end

"""
    sqlite_build_close!(db::SqliteWriterDB) -> Nothing

Close a `SqliteWriterDB` handle idempotently.
"""
function sqlite_build_close!(db::SqliteWriterDB)::Nothing
    db.ptr == C_NULL && return nothing
    fn = _sqlite_sym(:frdc_sqlite_close)
    p = db.ptr
    db.ptr = C_NULL
    ccall(fn, Cint, (Ptr{Cvoid},), p)
    return nothing
end

"""
    sqlite_build_exec!(db::SqliteWriterDB, sql::AbstractString) -> Nothing

Execute one or more semicolon-separated SQL statements on `db`.
"""
function sqlite_build_exec!(db::SqliteWriterDB, sql::AbstractString)::Nothing
    _check_writer_db_open(db)
    fn = _sqlite_sym(:frdc_sqlite_exec)
    rc = ccall(fn, Cint, (Ptr{Cvoid}, Cstring), db.ptr, String(sql))
    if rc != _SQLITE_OK
        throw(FrdcError(
            "env/sqlite-exec-failed",
            "SQLite exec failed (rc=$(rc)): $(sqlite_build_errmsg(db)).";
            exit_code = 6,
        ))
    end
    return nothing
end

"""
    sqlite_build_prepare(db::SqliteWriterDB, sql::AbstractString) -> SqliteWriterStmt
    sqlite_build_prepare(f::Function, db::SqliteWriterDB, sql::AbstractString)

Prepare a single SQL statement against `db`.
"""
function sqlite_build_prepare(db::SqliteWriterDB, sql::AbstractString)::SqliteWriterStmt
    _check_writer_db_open(db)
    fn = _sqlite_sym(:frdc_sqlite_prepare)
    out = Ref{Ptr{Cvoid}}(C_NULL)
    rc = ccall(fn, Cint, (Ptr{Cvoid}, Cstring, Ref{Ptr{Cvoid}}), db.ptr, String(sql), out)
    if rc != _SQLITE_OK || out[] == C_NULL
        throw(FrdcError(
            "env/sqlite-prepare-failed",
            "SQLite prepare failed (rc=$(rc)): $(sqlite_build_errmsg(db)).";
            exit_code = 6,
        ))
    end
    return SqliteWriterStmt(db, out[])
end

function sqlite_build_prepare(f::Function, db::SqliteWriterDB, sql::AbstractString)
    stmt = sqlite_build_prepare(db, sql)
    try
        return f(stmt)
    finally
        sqlite_build_finalize!(stmt)
    end
end

"""
    sqlite_build_bind!(stmt::SqliteWriterStmt, idx::Integer, val) -> Nothing

Bind a parameter value (`idx` is 1-based) to `stmt`. Supports `Nothing`,
`Missing`, `AbstractString`, `Symbol`, `Bool`, `Integer`, and `AbstractFloat`.
"""
function sqlite_build_bind!(stmt::SqliteWriterStmt, idx::Integer, val)::Nothing
    _check_writer_stmt_open(stmt)
    i = Cint(idx)
    rc = if val === nothing || val === missing
        ccall(_sqlite_sym(:frdc_sqlite_bind_null), Cint, (Ptr{Cvoid}, Cint), stmt.ptr, i)
    elseif val isa AbstractString || val isa Symbol
        s = String(val)
        ccall(
            _sqlite_sym(:frdc_sqlite_bind_text),
            Cint,
            (Ptr{Cvoid}, Cint, Ptr{UInt8}, Cint),
            stmt.ptr,
            i,
            s,
            Cint(ncodeunits(s)),
        )
    elseif val isa Bool
        ccall(
            _sqlite_sym(:frdc_sqlite_bind_int64),
            Cint,
            (Ptr{Cvoid}, Cint, Int64),
            stmt.ptr,
            i,
            Int64(val ? 1 : 0),
        )
    elseif val isa Integer
        ccall(
            _sqlite_sym(:frdc_sqlite_bind_int64),
            Cint,
            (Ptr{Cvoid}, Cint, Int64),
            stmt.ptr,
            i,
            Int64(val),
        )
    elseif val isa AbstractFloat
        ccall(
            _sqlite_sym(:frdc_sqlite_bind_double),
            Cint,
            (Ptr{Cvoid}, Cint, Cdouble),
            stmt.ptr,
            i,
            Cdouble(val),
        )
    else
        throw(FrdcError(
            "env/sqlite-bind-type",
            "Unsupported SQLite bind value type '$(typeof(val))'.";
            exit_code = 6,
        ))
    end
    if rc != _SQLITE_OK
        throw(FrdcError(
            "env/sqlite-bind-failed",
            "SQLite bind failed at index $(idx) (rc=$(rc)): $(sqlite_build_errmsg(stmt.db)).";
            exit_code = 6,
        ))
    end
    return nothing
end

"""
    sqlite_build_step!(stmt::SqliteWriterStmt) -> Int

Advance `stmt` by one step. Returns `100` (`SQLITE_ROW`) or `101` (`SQLITE_DONE`),
throwing `FrdcError` on error codes.
"""
function sqlite_build_step!(stmt::SqliteWriterStmt)::Int
    _check_writer_stmt_open(stmt)
    rc = ccall(_sqlite_sym(:frdc_sqlite_step), Cint, (Ptr{Cvoid},), stmt.ptr)
    if rc != _SQLITE_ROW && rc != _SQLITE_DONE
        throw(FrdcError(
            "env/sqlite-step-failed",
            "SQLite step failed (rc=$(rc)): $(sqlite_build_errmsg(stmt.db)).";
            exit_code = 6,
        ))
    end
    return Int(rc)
end

"""
    sqlite_build_reset!(stmt::SqliteWriterStmt) -> Nothing

Reset `stmt` so it can be re-executed.
"""
function sqlite_build_reset!(stmt::SqliteWriterStmt)::Nothing
    _check_writer_stmt_open(stmt)
    rc = ccall(_sqlite_sym(:frdc_sqlite_reset), Cint, (Ptr{Cvoid},), stmt.ptr)
    if rc != _SQLITE_OK
        throw(FrdcError(
            "env/sqlite-reset-failed",
            "SQLite reset failed (rc=$(rc)): $(sqlite_build_errmsg(stmt.db)).";
            exit_code = 6,
        ))
    end
    return nothing
end

"""
    sqlite_build_clear_bindings!(stmt::SqliteWriterStmt) -> Nothing

Clear all bound parameter values on `stmt` back to `NULL`.
"""
function sqlite_build_clear_bindings!(stmt::SqliteWriterStmt)::Nothing
    _check_writer_stmt_open(stmt)
    rc = ccall(_sqlite_sym(:frdc_sqlite_clear_bindings), Cint, (Ptr{Cvoid},), stmt.ptr)
    if rc != _SQLITE_OK
        throw(FrdcError(
            "env/sqlite-reset-failed",
            "SQLite clear_bindings failed (rc=$(rc)): $(sqlite_build_errmsg(stmt.db)).";
            exit_code = 6,
        ))
    end
    return nothing
end

"""
    sqlite_build_finalize!(stmt::SqliteWriterStmt) -> Nothing

Finalize a `SqliteWriterStmt` idempotently.
"""
function sqlite_build_finalize!(stmt::SqliteWriterStmt)::Nothing
    stmt.ptr == C_NULL && return nothing
    p = stmt.ptr
    stmt.ptr = C_NULL
    ccall(_sqlite_sym(:frdc_sqlite_finalize), Cint, (Ptr{Cvoid},), p)
    return nothing
end

"""
    sqlite_build_column(stmt::SqliteWriterStmt, col::Integer)

Read column `col` (0-based, matching SQLite C API) from the current row of `stmt`.
"""
function sqlite_build_column(stmt::SqliteWriterStmt, col::Integer)
    _check_writer_stmt_open(stmt)
    c = Cint(col)
    ctype = ccall(_sqlite_sym(:frdc_sqlite_column_type), Cint, (Ptr{Cvoid}, Cint), stmt.ptr, c)
    if ctype == _SQLITE_INTEGER
        return ccall(_sqlite_sym(:frdc_sqlite_column_int64), Int64, (Ptr{Cvoid}, Cint), stmt.ptr, c)
    elseif ctype == _SQLITE_FLOAT
        return ccall(_sqlite_sym(:frdc_sqlite_column_double), Cdouble, (Ptr{Cvoid}, Cint), stmt.ptr, c)
    elseif ctype == _SQLITE_TEXT
        p = ccall(_sqlite_sym(:frdc_sqlite_column_text), Cstring, (Ptr{Cvoid}, Cint), stmt.ptr, c)
        return p == C_NULL ? "" : unsafe_string(p)
    elseif ctype == _SQLITE_NULL
        return nothing
    else
        p = ccall(_sqlite_sym(:frdc_sqlite_column_text), Cstring, (Ptr{Cvoid}, Cint), stmt.ptr, c)
        return p == C_NULL ? nothing : unsafe_string(p)
    end
end
