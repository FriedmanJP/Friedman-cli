# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

struct GlobalOpts
    format::Symbol
    table_layout::Symbol
    detail::Symbol
    select::Union{Nothing,Vector{String}}
    horizons::Union{Nothing,Vector{Int}}
    shocks::Union{Nothing,Vector{String}}
    vars::Union{Nothing,Vector{String}}
    max_rows::Union{Nothing,Int}
    precision::Union{Nothing,Int}
    seed::UInt64
    save::Union{Nothing,String}
    save_plot::Union{Nothing,String}
    plot_theme::Symbol
    log_level::Logging.LogLevel
    no_daemon::Bool
    view::Union{Nothing,String}
    params_raw::Union{Nothing,String}
    unsafe_allow_heavy::Bool
    max_output_bytes::Union{Nothing,Int}
    agent_id::Union{Nothing,String}
    wait_ms::Union{Nothing,Int}
    async_mode::Bool
    async_fallback::Bool
    budget_wall_ms::Union{Nothing,Int}
    budget_ram_mb::Union{Nothing,Int}
    seen::Set{Symbol}
end

function GlobalOpts(
    format::Symbol,
    table_layout::Symbol,
    detail::Symbol,
    select::Union{Nothing,Vector{String}},
    horizons::Union{Nothing,Vector{Int}},
    shocks::Union{Nothing,Vector{String}},
    vars::Union{Nothing,Vector{String}},
    max_rows::Union{Nothing,Int},
    precision::Union{Nothing,Int},
    seed::UInt64,
    save::Union{Nothing,String},
    save_plot::Union{Nothing,String},
    plot_theme::Symbol,
    log_level::Logging.LogLevel,
    no_daemon::Bool,
    view::Union{Nothing,String},
    params_raw::Union{Nothing,String},
    unsafe_allow_heavy::Bool,
    max_output_bytes::Union{Nothing,Int},
    agent_id::Union{Nothing,String},
    wait_ms::Union{Nothing,Int},
    async_mode::Bool,
    async_fallback::Bool,
    budget_wall_ms::Union{Nothing,Int},
    budget_ram_mb::Union{Nothing,Int},
)
    return GlobalOpts(
        format, table_layout, detail, select, horizons, shocks, vars, max_rows,
        precision, seed, save, save_plot, plot_theme, log_level, no_daemon, view,
        params_raw, unsafe_allow_heavy, max_output_bytes, agent_id, wait_ms,
        async_mode, async_fallback, budget_wall_ms, budget_ram_mb, Set{Symbol}(),
    )
end

function GlobalOpts(;
    format::Symbol = :json,
    table_layout::Symbol = :columnar,
    detail::Symbol = :full,
    select::Union{Nothing,Vector{String}} = nothing,
    horizons::Union{Nothing,Vector{Int}} = nothing,
    shocks::Union{Nothing,Vector{String}} = nothing,
    vars::Union{Nothing,Vector{String}} = nothing,
    max_rows::Union{Nothing,Int} = nothing,
    precision::Union{Nothing,Int} = nothing,
    seed::UInt64 = UInt64(42),
    save::Union{Nothing,String} = nothing,
    save_plot::Union{Nothing,String} = nothing,
    plot_theme::Symbol = :default,
    log_level::Logging.LogLevel = Logging.Warn,
    no_daemon::Bool = false,
    view::Union{Nothing,String} = nothing,
    params_raw::Union{Nothing,String} = nothing,
    unsafe_allow_heavy::Bool = false,
    max_output_bytes::Union{Nothing,Int} = nothing,
    agent_id::Union{Nothing,String} = nothing,
    wait_ms::Union{Nothing,Int} = nothing,
    async_mode::Bool = false,
    async_fallback::Bool = false,
    budget_wall_ms::Union{Nothing,Int} = nothing,
    budget_ram_mb::Union{Nothing,Int} = nothing,
    seen::Set{Symbol} = Set{Symbol}(),
)
    return GlobalOpts(
        format, table_layout, detail, select, horizons, shocks, vars, max_rows,
        precision, seed, save, save_plot, plot_theme, log_level, no_daemon, view,
        params_raw, unsafe_allow_heavy, max_output_bytes, agent_id, wait_ms,
        async_mode, async_fallback, budget_wall_ms, budget_ram_mb, seen,
    )
end

struct ParsedCommand
    op_id::String
    op::Union{Nothing,OpSpec}
    raw_params::Dict{String,Any}
    globals::GlobalOpts
    meta_action::Union{Nothing,Symbol}
end

const _GLOBAL_VALUE_FLAGS = (
    "--format", "--table-layout", "--detail", "--select", "--horizons",
    "--shocks", "--vars", "--max-rows", "--precision", "--seed",
    "--save", "--save-plot", "--plot-theme", "--log-level", "--view",
    "--params", "--max-output-bytes", "--agent-id",
    "--wait-ms", "--budget-wall-ms", "--budget-ram-mb",
)

const _GLOBAL_ALIAS_FLAGS = (
    "--out-format",
    "--slice-horizons",
    "--slice-shocks",
    "--slice-vars",
    "--slice-view",
    "--slice-max-rows",
    "--caller-agent-id",
)

const _GLOBAL_BOOL_FLAGS = ("--no-daemon", "--unsafe-allow-heavy", "--async", "--async-fallback")
const _META_FLAGS = ("--version", "--help", "--warranty", "--conditions")

const _GLOBAL_FLAG_KEY = Dict{String,Symbol}(
    "--format" => :format,
    "--out-format" => :format,
    "--table-layout" => :table_layout,
    "--detail" => :detail,
    "--select" => :select,
    "--horizons" => :horizons,
    "--slice-horizons" => :horizons,
    "--shocks" => :shocks,
    "--slice-shocks" => :shocks,
    "--vars" => :vars,
    "--slice-vars" => :vars,
    "--max-rows" => :max_rows,
    "--slice-max-rows" => :max_rows,
    "--precision" => :precision,
    "--seed" => :seed,
    "--save" => :save,
    "--save-plot" => :save_plot,
    "--plot-theme" => :plot_theme,
    "--log-level" => :log_level,
    "--view" => :view,
    "--slice-view" => :view,
    "--params" => :params,
    "--max-output-bytes" => :max_output_bytes,
    "--agent-id" => :agent_id,
    "--caller-agent-id" => :agent_id,
    "--wait-ms" => :wait_ms,
    "--budget-wall-ms" => :budget_wall_ms,
    "--budget-ram-mb" => :budget_ram_mb,
    "--no-daemon" => :no_daemon,
    "--unsafe-allow-heavy" => :unsafe_allow_heavy,
    "--async" => :async_mode,
    "--async-fallback" => :async_fallback,
)

@inline _is_global_flag(flag::String)::Bool = haskey(_GLOBAL_FLAG_KEY, flag)

mutable struct _GlobalBuilder
    format::Symbol
    table_layout::Symbol
    detail::Symbol
    select::Union{Nothing,Vector{String}}
    horizons::Union{Nothing,Vector{Int}}
    shocks::Union{Nothing,Vector{String}}
    vars::Union{Nothing,Vector{String}}
    max_rows::Union{Nothing,Int}
    precision::Union{Nothing,Int}
    seed::UInt64
    save::Union{Nothing,String}
    save_plot::Union{Nothing,String}
    plot_theme::Symbol
    log_level::Logging.LogLevel
    no_daemon::Bool
    view::Union{Nothing,String}
    params_raw::Union{Nothing,String}
    unsafe_allow_heavy::Bool
    max_output_bytes::Union{Nothing,Int}
    agent_id::Union{Nothing,String}
    wait_ms::Union{Nothing,Int}
    async_mode::Bool
    async_fallback::Bool
    budget_wall_ms::Union{Nothing,Int}
    budget_ram_mb::Union{Nothing,Int}
    seen::Set{Symbol}
    seen_flags::Dict{Symbol,String}
end

function _GlobalBuilder()
    return _GlobalBuilder(
        :json, :columnar, :full, nothing, nothing, nothing, nothing,
        nothing, nothing, UInt64(42), nothing, nothing, :default,
        Logging.Warn, false, nothing, nothing, false, nothing, nothing,
        nothing, false, false, nothing, nothing, Set{Symbol}(), Dict{Symbol,String}(),
    )
end

function _build_globals(gb::_GlobalBuilder)::GlobalOpts
    return GlobalOpts(
        gb.format, gb.table_layout, gb.detail, gb.select, gb.horizons,
        gb.shocks, gb.vars, gb.max_rows, gb.precision, gb.seed,
        gb.save, gb.save_plot, gb.plot_theme, gb.log_level, gb.no_daemon,
        gb.view, gb.params_raw, gb.unsafe_allow_heavy, gb.max_output_bytes,
        gb.agent_id, gb.wait_ms, gb.async_mode, gb.async_fallback,
        gb.budget_wall_ms, gb.budget_ram_mb, copy(gb.seen),
    )
end

function _meta_flag_sym(flag::String)::Union{Nothing,Symbol}
    flag == "--version" && return :version
    flag == "--help" && return :help
    flag == "--warranty" && return :warranty
    flag == "--conditions" && return :conditions
    return nothing
end

function _is_negative_number(tok::AbstractString)::Bool
    s = String(tok)
    length(s) >= 2 || return false
    s[1] == '-' || return false
    c2 = s[2]
    if isdigit(c2) || (c2 == '.' && length(s) >= 3 && isdigit(s[3]))
        return tryparse(Float64, s) !== nothing
    end
    return false
end

function _is_short_flag(tok::AbstractString)::Bool
    return startswith(tok, "-") && !startswith(tok, "--") && length(tok) >= 2 && !_is_negative_number(tok)
end

function _reject_short_flag(tok::AbstractString; cmd_prefix::Union{Nothing,AbstractString} = nothing)
    hint = if tok == "-h"
        if cmd_prefix !== nothing && !isempty(strip(String(cmd_prefix)))
            "Use 'frdc $(strip(String(cmd_prefix))) --help --out-format text' for readable help (or 'frdc --help --out-format text')."
        else
            "Use 'frdc --help --out-format text' for readable help (or 'frdc <command> --help --out-format text' for a command)."
        end
    else
        "Use canonical --kebab-case long flags (run 'frdc schema' to inspect valid flags)."
    end
    throw(FrdcError(
        "usage/short-flag-unsupported",
        "Single-letter short flag '$(tok)' is unsupported. Use canonical --kebab-case long flags.";
        exit_code = 2,
        retryable = true,
        field = String(tok),
        expected = "--<kebab-case-flag>",
        got = String(tok),
        fix_hint = hint,
        schema_ref = "frdc://docs/quickref",
    ))
end

function _split_flag_token(tok::AbstractString)::Tuple{String,Union{Nothing,String}}
    idx = findfirst('=', tok)
    idx === nothing && return (String(tok), nothing)
    return (String(tok[1:prevind(tok, idx)]), String(tok[nextind(tok, idx):end]))
end

function _parse_bool_str(flag::AbstractString, raw::AbstractString)::Bool
    low = lowercase(strip(String(raw)))
    low in ("true", "1", "yes") && return true
    low in ("false", "0", "no") && return false
    throw(FrdcError(
        "usage/invalid-type",
        "Invalid boolean value '$(raw)' for '$(flag)'.";
        exit_code = 2,
        retryable = true,
        field = String(flag),
        expected = "true or false",
        got = String(raw),
        fix_hint = "Pass true or false for $(flag).",
    ))
end

function _parse_log_level(raw::AbstractString)::Logging.LogLevel
    low = lowercase(strip(String(raw)))
    low == "debug" && return Logging.Debug
    low == "info" && return Logging.Info
    (low == "warn" || low == "warning") && return Logging.Warn
    low == "error" && return Logging.Error
    throw(FrdcError(
        "usage/invalid-choice",
        "Invalid log level '$(raw)'.";
        exit_code = 2,
        retryable = true,
        field = "log_level",
        expected = "debug, info, warn, error",
        got = String(raw),
        fix_hint = "Use one of: debug, info, warn, error.",
    ))
end

function _parse_csv_strings(raw::AbstractString)::Vector{String}
    s = strip(String(raw))
    isempty(s) && return String[]
    return String[strip(String(p)) for p in split(s, ",") if !isempty(strip(p))]
end

const _VALID_OUTPUT_FORMATS = ("json", "ndjson", "csv", "text", "latex", "html")

function _resolve_env_format(env::AbstractDict)::Union{Nothing,Symbol}
    raw = strip(String(get(env, "FRDC_FORMAT", "")))
    isempty(raw) && return nothing
    low = lowercase(raw)
    low in _VALID_OUTPUT_FORMATS || throw(FrdcError(
        "usage/invalid-choice",
        "Invalid FRDC_FORMAT value '$(raw)'.";
        exit_code = 2,
        retryable = true,
        field = "FRDC_FORMAT",
        expected = "json, ndjson, csv, text, latex, html",
        got = raw,
        fix_hint = "Set FRDC_FORMAT to one of: json, ndjson, csv, text, latex, html (or unset it).",
        schema_ref = "frdc://docs/quickref",
    ))
    return Symbol(low)
end

function _parse_cli_array_arg(
    raw::AbstractString,
    ptype::Symbol;
    flag::AbstractString = "",
    op_id::AbstractString = "",
)
    s = strip(String(raw))
    if startswith(s, "[") && endswith(s, "]")
        parsed = try
            JSON3.read(s)
        catch
            sref = isempty(op_id) ? "frdc://docs/quickref" : "frdc://schema/$(op_id)"
            throw(FrdcError(
                "usage/invalid-type",
                "Malformed JSON array '$(raw)' for '$(flag)'.";
                exit_code = 2,
                retryable = true,
                field = isempty(flag) ? nothing : replace(lstrip(String(flag), '-'), "-" => "_"),
                expected = "valid JSON array (e.g. [0.1,-0.05] or [\"a\",\"b\"])",
                got = String(raw),
                fix_hint = "Pass valid JSON array syntax or comma-separated values without brackets.",
                schema_ref = sref,
            ))
        end
        if !(parsed isa AbstractVector)
            sref = isempty(op_id) ? "frdc://docs/quickref" : "frdc://schema/$(op_id)"
            throw(FrdcError(
                "usage/invalid-type",
                "Expected a JSON array for '$(flag)'.";
                exit_code = 2,
                retryable = true,
                field = isempty(flag) ? nothing : replace(lstrip(String(flag), '-'), "-" => "_"),
                expected = "JSON array",
                got = String(raw),
                schema_ref = sref,
            ))
        end
        mat = _materialize_json(parsed)
        if ptype === :array_string && all(el -> el isa AbstractString, mat)
            return String[String(el) for el in mat]
        end
        return mat
    end
    return _parse_csv_strings(s)
end

function _parse_horizons_arg(raw::AbstractString; flag::String = "--horizons")::Vector{Int}
    s = strip(String(raw))
    isempty(s) && return Int[]
    out = Int[]
    for part in split(s, ",")
        tok = strip(String(part))
        isempty(tok) && continue
        vals = _parse_int_range_or_value(tok)
        if isempty(vals)
            throw(FrdcError(
                "usage/invalid-type",
                "Invalid horizon entry '$(tok)' in '$(flag) $(raw)'.";
                exit_code = 2,
                retryable = true,
                field = "horizons",
                expected = "comma-separated integers or start:step:stop ranges",
                got = tok,
                fix_hint = "Example: $(flag) 0,1,4,8 or $(flag) 0:4:20.",
            ))
        end
        append!(out, vals)
    end
    return out
end

function _consume_flag_value(
    args::Vector{String},
    idx::Int,
    flag::String,
    inline_val::Union{Nothing,String},
)::Tuple{String,Int}
    inline_val !== nothing && return (inline_val, idx + 1)
    if idx + 1 > length(args)
        throw(FrdcError(
            "usage/missing-value",
            "Flag '$(flag)' requires a value.";
            exit_code = 2,
            retryable = true,
            field = flag,
            fix_hint = "Provide a value after $(flag), e.g. $(flag) <value>.",
        ))
    end
    nxt = args[idx + 1]
    if startswith(nxt, "--")
        throw(FrdcError(
            "usage/missing-value",
            "Flag '$(flag)' requires a value, but got next flag '$(nxt)'.";
            exit_code = 2,
            retryable = true,
            field = flag,
            got = nxt,
            fix_hint = "Provide a value after $(flag).",
        ))
    end
    return (nxt, idx + 2)
end

function _parse_nonneg_int_opt(flag::String, field::String, val::String)::Int
    n = tryparse(Int, strip(val))
    if n === nothing || n < 0
        throw(FrdcError(
            "usage/invalid-type",
            "Invalid $(flag) value '$(val)': expected integer >= 0.";
            exit_code = 2, retryable = true, field = field,
            expected = "integer >= 0", got = val,
        ))
    end
    return n
end
