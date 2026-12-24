---
page_id: index
tier: core
pillars: [all]
live_cmd: "frdc schema"
mems_ref: "https://api.friedman.jp/MacroEconometricModels.jl/stable/"
source_url: "https://api.friedman.jp/Friedman-cli/stable/index.md"
---

# Friedman-cli (`frdc`)

`Friedman-cli` (`frdc` **v2.1.0**) is an agent-native econometric and structural-macro CLI/MCP runtime over [MacroEconometricModels.jl](https://api.friedman.jp/MacroEconometricModels.jl/stable/) (`=2.2.0`) and Julia `1.13+`: **461** deterministic operations, pure JLD2 v2 storage, SQLite+FTS5 discovery (`frdc_search.sqlite`), zero-GC C99 Overwatch (`FRDIPC v3`), **4** non-stdlib `[deps]` (`MacroEconometricModels`, `JLD2`, `JSON3`, `Tables`), and **`GPL-3.0-only`** licensing.

## Progressive 3-Depth Discovery

All 461 operation schemas exceed a typical context window combined; never bulk-load them. Query Draft 2020-12 contracts on demand (`< 10 ms` cold C99 CLI; `< 1 ms` in-process MCP & `--version`/`daemon.*`):

```bash
frdc schema                                  # Depth 0: 12 pillars & op counts
frdc schema --search "cointegration rank"    # SQLite + FTS5 search across all 461 ops
frdc schema --op estimate.multivariate.var   # Depth 2: full JSON Schema + CLI flags
```

Use `frdc schema --pillar <name>` for Depth 1 operation listings inside one pillar.

## 12-Pillar Map (461 Operations)

Every op maps to a 12-bit `--pillars` bitmask (`0x0FFF` = all 461; `control` `0x0800` is always active).

| Bit | Pillar | Ops | Scope | MEMs API |
| :--- | :--- | :--- | :--- | :--- |
| `0x0001` | `core` | `8` | JLD2 v2 handle inspect, keys, show, compare, manifest & repro | [core](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/) |
| `0x0002` | `math` | `9` | HAC/LRV covariance, robust SEs, Conley spatial, wild bootstrap | [math](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/math/) |
| `0x0004` | `data` | `66` | 23 example datasets, CSV/JSON I/O, FRED tcodes, 36 DGPs, 8 oracles | [data](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/data/) |
| `0x0008` | `timeseries` | `56` | ARMA/ARIMA/SARIMAX/ARDL/MIDAS, filters, spectral, GARCH/SV, nonlinear | [timeseries](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/timeseries/) |
| `0x0010` | `multivariate` | `83` | VAR/BVAR/TVP/MF-VAR, VECM, PVAR, SVAR (28 IDs), LP, factors, IRF/FEVD/HD | [multivariate](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/multivariate/) |
| `0x0020` | `regression` | `45` | OLS, IV/2SLS/LIML, quantile, RDD, logit/probit/count, panel FE/RE, DiD, GMM | [regression](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/regression/) |
| `0x0040` | `teststat` | `111` | Unit-root, cointegration, breaks, panel UR/coint, forecast & residual tests | [teststat](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/teststat/) |
| `0x0080` | `structural` | `38` | 33 models + 15 blocks (48 total), zero-eval DSL, 16 solvers, 10 est, OPP | [structural](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/) |
| `0x0100` | `io` | `24` | Leontief/Ghosh multipliers, RAS, linkages, SDA, Baqaee-Farhi networks | [io](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/io/) |
| `0x0200` | `reporting` | `2` | Polymorphic tri-backend report (text/latex/html) & citations | [reporting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/reporting/) |
| `0x0400` | `plotting` | `1` | Headless SVG/PNG/PDF/HTML plotting (--describe, --var-labels, --batch) | [plotting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/plotting/) |
| `0x0800` | `control` | `18` | schema, run (DAG), sweep, job.*, serve (MCP), daemon.*, cache.* | — |
| `0x0FFF` | **Total** | **461** | `443` domain + `18` control (`frdc` v2.1.0 / MEMs v2.2.0) | [docs](https://api.friedman.jp/MacroEconometricModels.jl/stable/) |

## Guide Navigation Matrix

| Guide | Tier | Scope |
|:---|:---|:---|
| [Agent Quickref](https://api.friedman.jp/Friedman-cli/stable/quickref.md) | `core` | Single-file cheat sheet: grammar, flags, URIs, 5 recipes, exits, Top-16 footguns |
| [Agent Contract](https://api.friedman.jp/Friedman-cli/stable/agent-contract.md) | `core` | CLI grammar, shadowing, Envelope v2, 64 KiB spill, exits `0..6`/`130`, RFC 6902, JLD2 v2 |
| [Orchestration](https://api.friedman.jp/Friedman-cli/stable/orchestration.md) | `core` | Decision tree, `frdc run` DAG v2, `frdc job.*` WAL, `frdc sweep`, `frdc serve --mcp` |
| [Structural Macro & DSL](https://api.friedman.jp/Friedman-cli/stable/structural-macro.md) | `core` | Mode A JSON vs Mode B AST DSL sandbox, solvers/estimators/filters, `--scout`, OPP |
| [Canonical Recipes](https://api.friedman.jp/Friedman-cli/stable/recipes.md) | `core` | 13 verified copy-paste recipes across all 11 pillars, DAG, sweep, jobs & MCP |
| [Footguns & Recovery](https://api.friedman.jp/Friedman-cli/stable/footguns-and-recovery.md) | `core` | Top-16 LLM agent footguns + symptom -> `error.code` -> RFC 6902 playbook |
| [Presets & Datasets](https://api.friedman.jp/Friedman-cli/stable/reference/presets-and-datasets.md) | `core` | Auto-generated 48 presets/blocks (33 models + 15 blocks: 40 `MEM.Presets` + 8 DMP/SAM), 16 solvers, 10 est, 23 datasets (20 TOMLs), 36 DGPs |
| [Errors & Env Vars](https://api.friedman.jp/Friedman-cli/stable/reference/errors-and-env.md) | `core` | Auto-generated canonical `FrdcError` codes by namespace & 35 `FRDC_*` env vars |
| [Operations Index](https://api.friedman.jp/Friedman-cli/stable/reference/ops-index.md) | `optional` | Auto-generated 1-line index of all 461 operations by pillar |
| [Runtime Architecture](https://api.friedman.jp/Friedman-cli/stable/internals/architecture.md) | `optional` | C99 `FRDCACHE v3`, Overwatch `T0`–`T4`/DRR/AIMD, `FRDIPC v3`, atomic JLD2, packaging |

## Machine Endpoints & Agent Skill

| Resource | Endpoint / Repo Path | Purpose |
|:---|:---|:---|
| `llms.txt` | [stable/llms.txt](https://api.friedman.jp/Friedman-cli/stable/llms.txt) / [root llms.txt](https://api.friedman.jp/Friedman-cli/llms.txt) | `llmstxt.org` index of lowered `.md` mirrors & schemas |
| `llms-full.txt` | [stable/llms-full.txt](https://api.friedman.jp/Friedman-cli/stable/llms-full.txt) | Concatenated 9 `core` pages (`<= 32.5k tok`) |
| `.md` Mirrors | `https://api.friedman.jp/Friedman-cli/stable/<page>.md` | Clean YAML-frontmatter Markdown per page |
| JSON Schemas | [envelope-v2.json](https://api.friedman.jp/Friedman-cli/stable/schema/envelope-v2.json) & [dag-v2.json](https://api.friedman.jp/Friedman-cli/stable/schema/dag-v2.json) | Normative Draft 2020-12 wire & DAG schemas |
| Agent Skill | `skills/friedman-cli/SKILL.md`, `frdc skill install\|print` | Offline `agentskills.io` bundle (`< 10 ms` C99 CLI / `< 1 ms` MCP, zero repo checkout) & `AGENTS.md` |
| MCP Resources | `frdc://docs/{quickref,footguns,recipes,skill}`, `frdc://schema/{op_id}` | Zero-Julia `InitializeResult.instructions` + on-demand docs & live schemas |
