# Friedman-cli (`frdc`)

[![CI](https://github.com/FriedmanJP/Friedman-cli/actions/workflows/CI.yml/badge.svg)](https://github.com/FriedmanJP/Friedman-cli/actions/workflows/CI.yml)
[![Documentation](https://img.shields.io/badge/docs-stable-blue.svg)](https://api.friedman.jp/Friedman-cli/stable/)
[![codecov](https://codecov.io/gh/FriedmanJP/Friedman-cli/graph/badge.svg)](https://app.codecov.io/gh/FriedmanJP/Friedman-cli)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)

`frdc` (**v2.0.0**) is an agent-native econometric runtime for [MacroEconometricModels.jl](https://github.com/FriedmanJP/MacroEconometricModels.jl) (`=2.1.0`, Julia `1.13+`). It exposes **393 canonical operations** across **11 econometric pillars plus control** through a pure-C99 thin frontend (`bin/frdc`), a concurrent resident engine (`frdc-engine`), single-shot parallel JSON DAG pipelines (`frdc run`), and a composable pillar-scoped MCP server (`frdc serve --mcp`).

Full documentation lives at [api.friedman.jp/Friedman-cli/stable/](https://api.friedman.jp/Friedman-cli/stable/).

---

## Architecture Highlights

- **Pure-C99 Fast Frontend (`~333 KiB`, `5.4 ms` warm)**: `bin/frdc` embeds `yyjson` and `miniz_tinfl` to serve `--version`, `--help`, progressive 3-depth `schema` + BM25 search, and MCP discovery (`initialize`, `ping`, `tools/list`, `frdc_discover`, `frdc_schema`) directly from a zlib-compressed **`FRDCACHE v3`** catalog (`~100 KiB`, `9.6×` compression) with zero Julia startup.
- **Concurrent Resident Engine (`FRDIPC v2`)**: Compute commands and MCP `tools/call` requests multiplex over a 16-byte big-endian binary protocol (`FRDIPC v2`) on POSIX Unix domain sockets (`flock` autostart) and Win32 Overlapped Named Pipes. Request isolation uses `Base.ScopedValues` (`ExecutionContext`), `:interactive`/`:default` thread pools (`_IN_PARALLEL_REGION`), and a `Base.Lockable` SHA-256 singleflight handle cache.
- **Single-Shot Parallel DAGs (`frdc run`)**: Execute multi-step econometric workflows in one warm call with Kahn topological wave fan-out, zero-copy `ObjectArena` (`$step` references), deterministic per-node `Xoshiro` seeding, and `fail_fast` or `continue_independent` error policies.
- **Composable MCP (`frdc serve --mcp`)**: Combine `--mode all|minimal|flat` with 12-bit `--pillars` bitmask scoping (`16` tools by default across all pillars, `4` tools in `minimal`, or hard-capped `<= 64` flat leaf tools) and `< 2 ms` C99 schema discovery.
- **Zero-`eval` Structural Macro DSL & Presets**: Author DSGE, Epstein–Zin macro-finance, sticky/dispersed information, GE rational inattention, DMP/SAM labor-market, sovereign-default, HANK, OLG, and continuous-time models either in pure JSON across **33 canonical Presets** and **15 reusable blocks** (**48** catalog entries), or in `.jl` DSL (`@model`, `@block`, `@agent`, `@observe`, `@priors`) executed by a 3-stage capability-bound AST interpreter with zero world-age churn.
- **Pure JLD2 v2 Storage & Direct Output**: 100% native JLD2 v2 handles (`file.jld2`, `workspace.jld2#key`, `$step`) with SHA-256 verification and `ReproManifest`, direct `MacroEconometricModels.report()` (`text`, `latex`, `html`), `Tables.jl` columnar JSON with lossless `"NaN"`/`"Inf"`/`"-Inf"` vs `null`, and headless `.svg`/`.png`/`.pdf`/`.html` plotting.
- **Minimal Dependency Footprint**: Exactly **4 non-stdlib `[deps]`** (`MacroEconometricModels`, `JLD2`, `JSON3`, `Tables`), licensed under **`GPL-3.0-only`**.

---

## Installation

Pre-built standalone bundles include a private Julia runtime, `bin/frdc`, `bin/frdc-engine`, `FRDCACHE v3`, and relocated `MEMS_DATA_DIR` / `MEMS_ASSETS_DIR` assets (zero runtime Julia or network access required). Standalone releases target **3 platforms**: **Linux x86_64**, **Linux ARM64**, and **Windows x86_64 (+ MSIX)**.

### Linux (`x86_64` and `ARM64`)

Downloads the standalone `.tar.gz` bundle into `~/.frdc/` and links `~/.local/bin/frdc`:

```bash
curl -fsSL https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.sh | bash
```

### Windows (`x86_64` / MSIX)

Install the Microsoft-signed MSIX package from Microsoft Store (places `frdc` on `PATH` with automatic updates):

```powershell
winget install 9NBBQSNP6W44 --source msstore
```

Or install the GitHub Releases `.zip` bundle into `%USERPROFILE%\.frdc`:

```powershell
irm https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.ps1 | iex
```

### From Source (macOS and Any Julia `1.13+` Environment)

Clone the repository and run directly with Julia `1.13+`:

```bash
git clone https://github.com/FriedmanJP/Friedman-cli.git
cd Friedman-cli
julia --project -e 'using Pkg; Pkg.instantiate()'
./bin/frdc --version
./bin/frdc schema
```

---

## Quick Start: Single-Shot Parallel DAG (`frdc run`)

Every CLI parameter uses canonical long-only `--kebab-case` flags (or `--params '{...}'`), and multi-step workflows run in-memory via `frdc run`:

```bash
frdc run --spec - <<'EOF'
{
  "schema_version": 2,
  "seed": 42,
  "on_error": "fail_fast",
  "nodes": [
    {
      "id": "denmark",
      "op": "data.example",
      "params": { "dataset": "denmark" },
      "emit": false
    },
    {
      "id": "fit",
      "op": "estimate.multivariate.var",
      "params": { "data": "$denmark", "lags": 2 },
      "persist": "workspace.jld2#var2",
      "report": "text"
    },
    {
      "id": "irf",
      "op": "irf",
      "params": { "handle": "$fit", "horizons": 12, "method": "cholesky" },
      "plot": { "out": "irf.svg", "theme": "default" },
      "emit": { "horizons": [0, 1, 4, 8, 12] }
    },
    {
      "id": "fc",
      "op": "forecast.run",
      "params": { "handle": "$fit", "horizons": 8 },
      "report": "latex"
    }
  ]
}
EOF
```

Wave 1 loads `:denmark` into the in-memory `ObjectArena`; Wave 2 fits `VAR(2)` and checkpoints `workspace.jld2#var2`; Wave 3 fans out `irf` (exporting a headless SVG) and `forecast.run` (rendering a LaTeX report) concurrently in parallel.

Inspect schemas progressively at any time:

```bash
frdc schema                                  # Depth 0: 11 pillars + control (393 ops)
frdc schema --pillar structural              # Depth 1: all 34 structural operations
frdc schema --op estimate.multivariate.var   # Depth 2: full Draft 2020-12 JSON Schema
frdc schema --search huggett                 # Ranked BM25 keyword search
```

---

## Composable MCP Setup (`frdc serve --mcp`)

`frdc serve --mcp` exposes a compact, pillar-scoped tool catalog over stdio JSON-RPC `2.0` (`2024-11-05`):

```json
{
  "mcpServers": {
    "friedman": {
      "command": "frdc",
      "args": ["serve", "--mcp", "--mode", "all", "--pillars", "all"]
    }
  }
}
```

| Configuration | Exposed Tools | Intended Use |
|---|---:|---|
| `--mode all --pillars all` *(default)* | `16` | `5` control tools + `11` pillar routers across all 393 ops |
| `--mode all --pillars multivariate,structural` | `5` | `3` control tools + `frdc_multivariate` + `frdc_structural` |
| `--mode minimal` | `4` | Minimal context footprint (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`) |
| `--mode flat --pillars structural` | `37` | `3` control + `34` direct leaf tools (`frdc_structural_*`), hard-capped at `<= 64` tools |

---

## Envelope v2 & Deterministic Exit Codes

With default `--format json`, stdout emits strictly one **Envelope v2** JSON object matching [schema/envelope-v2.json](schema/envelope-v2.json) (tables default to compact columnar layout; non-finite IEEE-754 floats encode strictly as `"NaN"`, `"Inf"`, and `"-Inf"`, distinct from `null` for `missing`/`nothing`). Logs go strictly to stderr.

| Exit Code | Error Namespace | Meaning |
|---:|---|---|
| `0` | — | Success (`status: "ok"`) |
| `1` | `internal/*` | Unexpected internal runtime failure |
| `2` | `usage/*` | CLI grammar, short flag, schema, DAG validation, or DSL sandbox denial (includes RFC 6902 `suggested_patch` when auto-correctable) |
| `3` | `data/*` | Missing/unreadable file, `DataValidationError`, `SerializationError`, or handle integrity failure |
| `4` | `spec/*` | `SpecificationError`, dimension mismatch, or incompatible handle type |
| `5` | `model/*` | `ConvergenceError`, `IdentificationError`, `SingularSystemError`, `DSGESolveError`, or `StochasticSingularityError` |
| `6` | `env/*` | Missing optional weak dependency, IPC/daemon fault, or request cancellation |

---

## Documentation & Governance

- [Overview & 11-Pillar Map](docs/src/index.md) — Complete 393-operation pillar breakdown and quick reference
- [Agent Contract](docs/src/AGENT_CONTRACT.md) — Canonical grammar, Envelope v2, exit codes, RFC 6902 patches, JLD2 v2 handles, `report()`, and headless `plot`
- [DAG Pipelines & MCP](docs/src/dag-and-mcp.md) — Parallel `frdc run` JSON DAGs and composable `frdc serve --mcp`
- [Structural Macro & DSL](docs/src/structural-dsl.md) — 33 Presets, 15 reusable blocks, 16 solvers, 10 estimators, 4 nonlinear filters, Epstein–Zin, Sticky/Dispersed/GE-RI, DMP/SAM, sovereign default, OPP, and the zero-`eval` AST DSL sandbox
- [Runtime Architecture](docs/src/internals/architecture.md) — C99 `FRDCACHE v3`, `FRDIPC v2`, `ExecutionContext`, thread scheduler, SHA-256 singleflight cache, and standalone packaging
- [Constitutional Engineering Rules](docs/clirule.md) — Laws C1–C6 enforced by CI
- [Envelope v2 Schema](schema/envelope-v2.json) | [DAG v2 Schema](schema/dag-v2.json) | [Changelog](CHANGELOG.md)

---

## License

`Friedman-cli` is free software licensed under the GNU General Public License, version 3 (**`GPL-3.0-only`**). See [LICENSE](LICENSE), [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md), [DATA_LICENSES.md](DATA_LICENSES.md), and [SOURCE_OFFER.txt](SOURCE_OFFER.txt).
