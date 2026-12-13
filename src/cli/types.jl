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
)
    return GlobalOpts(
        format,
        table_layout,
        detail,
        select,
        horizons,
        shocks,
        vars,
        max_rows,
        precision,
        seed,
        save,
        save_plot,
        plot_theme,
        log_level,
        no_daemon,
        view,
        params_raw,
        unsafe_allow_heavy,
        max_output_bytes,
        agent_id,
        wait_ms,
        async_mode,
        async_fallback,
        budget_wall_ms,
        budget_ram_mb,
    )
end

struct ParsedCommand
    op_id::String
    op::Union{Nothing,OpSpec}
    raw_params::Dict{String,Any}
    globals::GlobalOpts
    meta_action::Union{Nothing,Symbol}
end
