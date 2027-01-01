# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

# Precompile execution workload for PackageCompiler.create_app (build_release.jl).
# Exercises metadata/schema discovery, core estimation/post-estimation paths,
# Tier-A high-JIT estimators on built-in datasets, tri-backend reports, 4-format
# headless plotting, structural macro solve, DAG execution, IPC framing, and MCP.

using Friedman

function _pc_run(args::Vector{String}; stdin_io::Union{Nothing,IO} = nothing)::String
    rc, out = Friedman.dispatch(args; stdin_io = stdin_io)
    rc == 0 || error("Precompile dispatch failed (rc=$(rc)) for $(join(args, ' ')): $(first(out, 400))")
    return out
end

outdir = mktempdir()
try
    # Metadata, help, and progressive schema discovery
    _pc_run(["--version"])
    _pc_run(["--version", "--format", "text"])
    _pc_run(["--help"])
    _pc_run(["schema"])
    _pc_run(["schema", "--pillar", "multivariate"])
    _pc_run(["schema", "--op", "estimate.multivariate.var"])
    _pc_run(["schema", "--search", "huggett"])

    # Bundled dataset loading, diagnostics, and JLD2 handle round-trip
    denmark_jld2 = joinpath(outdir, "denmark.jld2")
    _pc_run(["data", "example", "--list"])
    _pc_run(["data", "example", "--dataset", "denmark", "--save", denmark_jld2])
    _pc_run(["data", "describe", "--handle", denmark_jld2])
    _pc_run(["data", "diagnose", "--handle", denmark_jld2])

    # Regression, multivariate estimation, identification, post-estimation, reporting, and plotting
    _pc_run(["estimate", "regression", "reg", "--data", ":stackloss", "--depvar", "stack.loss"])
    var_jld2, ws_jld2, irf_jld2 = joinpath(outdir, "var.jld2"), joinpath(outdir, "ws.jld2"), joinpath(outdir, "irf.jld2")
    _pc_run(["estimate", "multivariate", "var", "--data", denmark_jld2, "--lags", "2", "--save", var_jld2])
    _pc_run(["estimate", "multivariate", "var", "--data", denmark_jld2, "--lags", "2", "--save", ws_jld2 * "#v1"])
    _pc_run(["estimate", "multivariate", "var", "--data", denmark_jld2, "--lags", "2", "--format", "text"])
    _pc_run(["estimate", "multivariate", "var", "--data", denmark_jld2, "--lags", "2", "--format", "csv"])
    _pc_run(["estimate", "multivariate", "var", "--data", denmark_jld2, "--lags", "2", "--table-layout", "rows"])
    _pc_run(["identify", "cholesky", "--handle", var_jld2])
    _pc_run(["irf", "--handle", var_jld2, "--horizons", "8", "--save", irf_jld2])
    _pc_run(["fevd", "--handle", var_jld2, "--horizons", "8"])
    _pc_run(["hd", "--handle", var_jld2])
    _pc_run(["forecast", "run", "--handle", var_jld2, "--horizons", "4"])
    _pc_run(["predict", "--handle", var_jld2])
    _pc_run(["residuals", "--handle", var_jld2])

    # Handle inspection, bundle keys, script export, tri-backend reports, citations, and 4-format plots
    _pc_run(["handle", "info", "--handle", var_jld2])
    _pc_run(["handle", "info", "--handle", ws_jld2])
    _pc_run(["handle", "keys", "--handle", ws_jld2])
    _pc_run(["handle", "manifest", "--handle", var_jld2])
    _pc_run(["handle", "reproduce", "--handle", var_jld2])
    _pc_run(["handle", "export-script", "--handle", var_jld2])
    for b in ("text", "latex", "html")
        _pc_run(["report", "--handle", var_jld2, "--backend", b])
    end
    _pc_run(["report", "refs", "--handle", var_jld2, "--format", "bibtex"])
    _pc_run(["report", "refs", "--key", "johansen"])
    for ext in ("svg", "png", "pdf", "html")
        _pc_run(["plot", "--handle", irf_jld2, "--out", joinpath(outdir, "irf." * ext)])
    end

    # Tier-A high-JIT estimators on built-in datasets (kept compact for 8 GiB Mac mini RSS)
    ms_jld2 = joinpath(outdir, "ms_ar.jld2")
    _pc_run(["estimate", "timeseries", "ms-ar", "--data", ":gnp_hamilton", "--ar-order", "2", "--switching-variance", "false", "--save", ms_jld2])
    _pc_run(["report", "--handle", ms_jld2, "--backend", "text"])
    _pc_run(["handle", "show", "--handle", ms_jld2, "--view", "transition"])

    _pc_run(["--seed", "7", "estimate", "regression", "did", "--data", ":mpdta", "--outcome", "lemp", "--treatment", "first_treat", "--method", "callaway_santanna", "--horizon", "2", "--leads", "2", "--n-boot", "50"])
    _pc_run(["estimate", "regression", "did", "--data", ":mpdta", "--outcome", "lemp", "--treatment", "first_treat", "--method", "twfe", "--horizon", "2", "--leads", "2"])

    _pc_run(["estimate", "timeseries", "local-level", "--data", ":nile", "--init-mode", "diffuse"])

    mroz_jld2 = joinpath(outdir, "mroz_clean.jld2")
    _pc_run(["data", "dropna", "--handle", ":mroz", "--vars", "lwage,educ,exper,expersq,fatheduc,motheduc", "--save", mroz_jld2])
    _pc_run(["estimate", "regression", "iv", "--data", mroz_jld2, "--depvar", "lwage", "--exog", "exper,expersq", "--endog", "educ", "--instruments", "fatheduc,motheduc", "--cov-type", "hc1"])

    _pc_run(["estimate", "timeseries", "arima", "--data", ":nile", "--ar-order", "1", "--diff-order", "0", "--ma-order", "0"])
    _pc_run(["estimate", "timeseries", "garch", "--data", ":denmark", "--col", "IBO", "--garch-order", "1", "--arch-order", "1"])

    _pc_run(["estimate", "regression", "panel-reg", "--data", ":grunfeld", "--depvar", "invest", "--indepvars", "value,capital", "--model", "fe", "--twoway"])
    _pc_run(["test", "adf", "--data", ":nile", "--lags", "1", "--trend", "constant"])

    # Additional high-traffic multivariate, filter, cointegration, and IO paths
    bvar_jld2 = joinpath(outdir, "bvar.jld2")
    _pc_run(["--seed", "7", "estimate", "multivariate", "bvar", "--data", denmark_jld2, "--lags", "2", "--n-draws", "20", "--save", bvar_jld2])
    _pc_run(["--seed", "7", "irf", "--handle", bvar_jld2, "--horizons", "4"])
    _pc_run(["estimate", "multivariate", "vecm", "--data", denmark_jld2, "--lags", "2"])
    _pc_run(["estimate", "multivariate", "lp", "--data", denmark_jld2, "--shock", "1", "--horizons", "4"])
    _pc_run(["filter", "hp", "--data", denmark_jld2])
    _pc_run(["test", "johansen", "--data", denmark_jld2, "--lags", "2"])
    _pc_run(["io", "leontief", "--data", ":wiot"])
    _pc_run(["io", "ghosh", "--handle", ":wiot"])

    # Structural macro presets and lightweight 3-equation woodford_2003 solver
    wf_jld2, wf_sol_jld2 = joinpath(outdir, "woodford_2003.jld2"), joinpath(outdir, "woodford_2003_sol.jld2")
    _pc_run(["structural", "preset", "--list"])
    _pc_run(["structural", "preset", "--name", "woodford_2003", "--save", wf_jld2])
    _pc_run(["handle", "show", "--handle", wf_jld2, "--view", "parameters"])
    _pc_run(["structural", "compile", "--handle", wf_jld2])
    _pc_run(["structural", "solve", "--handle", wf_jld2, "--save", wf_sol_jld2])

    # Single-shot parallel JSON DAG execution (no duplicate VARModel irf/fevd trace)
    dag_json = raw"""
    {
      "schema_version": 2,
      "seed": 42,
      "on_error": "fail_fast",
      "nodes": [
        {"id": "d", "op": "data.example", "params": {"dataset": "denmark"}},
        {"id": "v", "op": "estimate.multivariate.var", "params": {"data": "$d", "lags": 2}},
        {"id": "r_rep", "op": "report", "params": {"handle": "$v", "backend": "text"}}
      ]
    }
    """
    _pc_run(["run", "--spec", dag_json])

    # In-process daemon IPC framing & MCP protocol precompile
    ipc_io = IOBuffer()
    Friedman.write_frame(ipc_io, Friedman.IPCFrame(Friedman.MSG_EXEC_REQ, "{\"args\":[\"--version\"]}"; req_id = 1))
    seekstart(ipc_io)
    Friedman.read_frame(ipc_io) !== nothing || error("Precompile IPC frame round-trip failed")
    mcp_in = IOBuffer(
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"clientInfo\":{\"name\":\"precompile\",\"version\":\"1.0\"},\"capabilities\":{}}}\n" *
        "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n" *
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}\n",
    )
    _pc_run(["serve", "--mcp", "--mode", "all"]; stdin_io = mcp_in)
finally
    rm(outdir; force = true, recursive = true)
end
