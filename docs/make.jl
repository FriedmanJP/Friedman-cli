# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

using Documenter

makedocs(;
    sitename = "Friedman-cli",
    repo = Remotes.GitHub("FriedmanJP", "Friedman-cli"),
    checkdocs = :none,
    warnonly = false,
    pages = [
        "Overview" => "index.md",
        "Agent Contract" => "AGENT_CONTRACT.md",
        "DAG Pipelines & MCP" => "dag-and-mcp.md",
        "Structural Macro & DSL" => "structural-dsl.md",
        "Internals" => [
            "Runtime Architecture" => "internals/architecture.md",
        ],
    ],
    format = Documenter.HTML(;
        prettyurls = get(ENV, "CI", "false") == "true",
        canonical = "https://api.friedman.jp/Friedman-cli/stable/",
        edit_link = "master",
        size_threshold = 750 * 2^10,
        size_threshold_warn = 500 * 2^10,
    ),
)

deploydocs(;
    repo = "github.com/FriedmanJP/Friedman-cli.git",
    devbranch = "master",
    push_preview = true,
)
