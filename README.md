<img width="1760" height="600" alt="Friedman-cli" src="banner.png" />

# Friedman-cli (`frdc`)

[![CI](https://github.com/FriedmanJP/Friedman-cli/actions/workflows/CI.yml/badge.svg?branch=master&event=push)](https://github.com/FriedmanJP/Friedman-cli/actions/workflows/CI.yml)
[![Documentation](https://img.shields.io/badge/docs-stable-blue.svg)](https://api.friedman.jp/Friedman-cli/stable/)
[![codecov](https://codecov.io/gh/FriedmanJP/Friedman-cli/graph/badge.svg)](https://app.codecov.io/gh/FriedmanJP/Friedman-cli)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://www.gnu.org/licenses/gpl-3.0)

`frdc` **v2.0.2**: agent-first econometric & structural-macro CLI/MCP engine over [MacroEconometricModels.jl](https://github.com/FriedmanJP/MacroEconometricModels.jl) (`=2.1.4`, Julia `1.13+`) — **403 ops**, pure JLD2 v2 handles, FRDIPC v3 Overwatch pool.

## Install

Pre-built bundles (zero Julia): Linux (`x86_64`/`ARM64`) and Windows (`x86_64`/MSIX). Pre-built macOS binaries are not distributed; build from source with Julia `1.13+`.

```bash
# Linux (x86_64 / ARM64) -> ~/.frdc & ~/.local/bin/frdc
curl -fsSL https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.sh | bash
```

```powershell
# Windows (x86_64): MSIX (Microsoft Store) or Releases zip
winget install 9NBBQSNP6W44 --source msstore
irm https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.ps1 | iex
```

```bash
# Source / macOS (C99 wrapper + FRDCACHE v3 + Overwatch; Julia 1.13+)
git clone https://github.com/FriedmanJP/Friedman-cli.git && cd Friedman-cli
julia --project -e 'using Pkg; Pkg.instantiate()'
julia --project tools/build_thin_wrapper.jl --output-dir build/dev-wrapper
./build/dev-wrapper/bin/frdc --version
# Optional full local app (-> build/frdc/): julia build_release.jl
```

`./bin/frdc` in a git clone is a dev Julia shim without C99 fast path or Overwatch.

## 3-Step Progressive Discovery

```bash
frdc schema                                # Depth 0: 12 pillars & counts # frdc-c99-smoke
frdc schema --search "huggett"             # BM25 keyword search # frdc-c99-smoke
frdc schema --op estimate.multivariate.var # Depth 2: Draft 2020-12 JSON Schema # frdc-c99-smoke
```

## 12-Pillar Overview (403 Operations)

<!-- BEGIN GENERATED: PILLAR_TABLE -->
| Bit | Pillar | Ops | Scope | MEMs API |
| :--- | :--- | :--- | :--- | :--- |
| `0x0001` | `core` | `8` | JLD2 v2 handle inspect, keys, show, compare, manifest & repro | [core](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/core/) |
| `0x0002` | `math` | `9` | HAC/LRV covariance, robust SEs, Conley spatial, wild bootstrap | [math](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/math/) |
| `0x0004` | `data` | `16` | 13 example datasets, CSV/JSON I/O, FRED tcodes, 36 DGPs, 8 oracles | [data](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/data/) |
| `0x0008` | `timeseries` | `54` | ARMA/ARIMA/SARIMAX/ARDL/MIDAS, filters, spectral, GARCH/SV, nonlinear | [timeseries](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/timeseries/) |
| `0x0010` | `multivariate` | `83` | VAR/BVAR/TVP/MF-VAR, VECM, PVAR, SVAR (28 IDs), LP, factors, IRF/FEVD/HD | [multivariate](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/multivariate/) |
| `0x0020` | `regression` | `45` | OLS, IV/2SLS/LIML, quantile, RDD, logit/probit/count, panel FE/RE, DiD, GMM | [regression](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/regression/) |
| `0x0040` | `teststat` | `109` | Unit-root, cointegration, breaks, panel UR/coint, forecast & residual tests | [teststat](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/teststat/) |
| `0x0080` | `structural` | `34` | 33 models + 15 blocks (48 total), zero-eval DSL, 16 solvers, 10 est, OPP | [structural](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/structural/) |
| `0x0100` | `io` | `24` | Leontief/Ghosh multipliers, RAS, linkages, SDA, Baqaee-Farhi networks | [io](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/io/) |
| `0x0200` | `reporting` | `2` | Polymorphic tri-backend report (text/latex/html) & citations | [reporting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/reporting/) |
| `0x0400` | `plotting` | `1` | Headless SVG/PNG/PDF/HTML plotting (--describe, --var-labels, --batch) | [plotting](https://api.friedman.jp/MacroEconometricModels.jl/stable/api/plotting/) |
| `0x0800` | `control` | `18` | schema, run (DAG), sweep, job.*, serve (MCP), daemon.*, cache.* | — |
| `0x0FFF` | **Total** | **403** | `385` domain + `18` control (`frdc` v2.0.2 / MEMs v2.1.4) | [docs](https://api.friedman.jp/MacroEconometricModels.jl/stable/) |
<!-- END GENERATED: PILLAR_TABLE -->

## Single-Shot Parallel DAG (`frdc run`)

Run via `frdc run @pipeline.json` or `frdc run --spec - < pipeline.json` (zero-copy `$fit`; Wave 1 fits `VAR(2)`, Wave 2 runs `irf` + `forecast.run` in parallel):

<!-- frdc-dag-smoke -->
```json
{
  "schema_version": 2,
  "seed": 42,
  "on_error": "fail_fast",
  "nodes": [
    {"id": "fit", "op": "estimate.multivariate.var", "params": {"data": ":denmark", "cols": ["LRM", "LRY", "IBO", "IDE"], "lags": 2}, "persist": "ws.jld2#var2", "emit": false},
    {"id": "irf", "op": "irf", "params": {"handle": "$fit", "horizons": 20, "method": "cholesky"}, "plot": {"out": "irf.svg", "theme": "default"}, "emit": {"horizons": [0, 1, 4, 8, 12]}},
    {"id": "fc", "op": "forecast.run", "params": {"handle": "$fit", "horizons": 8}, "report": "latex"}
  ]
}
```

## MCP Server (`frdc serve --mcp`)

Multiplexed stdio JSON-RPC `2.0` (`2024-11-05`, `128` slots, `64 KiB` auto-spill -> `.frdc-spill/<agent>/`). `initialize` automatically delivers `instructions` + zero-Julia `resources` (`frdc://docs/{quickref,footguns,recipes,skill}`, `frdc://schema/{op_id}`):

```json
{"mcpServers": {"friedman": {"command": "frdc", "args": ["serve", "--mcp", "--mode", "all", "--pillars", "all"], "env": {"FRDC_DATA_ROOT": "/path/to/workspace", "FRDC_MAX_OUTPUT_BYTES": "65536"}}}}
```

| Mode & Scoping | Tools | Use |
|:---|:---|:---|
| `--mode minimal` | `6` | Minimal (`frdc_discover`, `frdc_exec`, `frdc_run_dag`, `frdc_handle`, `frdc_job`, `frdc_sweep`) |
| `--mode all --pillars all` *(default)* | `18` | `7` control + `11` pillar routers (403 ops) |
| `--mode all --pillars multivariate,structural` | `7` | `5` core control + `k` pillar routers (`5 + k`) |
| `--mode flat --pillars structural` | `39` | `5` control + leaf tools (`<= 64` cap; or `--ops`) |

## Exit Codes & Error Self-Heal

Stdout emits one [Envelope v2](schema/envelope-v2.json) JSON object (`"NaN"`/`"Inf"`/`"-Inf"` vs `null`); logs go to stderr. On error, inspect `error.retryable`, apply RFC 6902 `error.suggested_patch`, and check `error.schema_ref`:

| Exit | Namespace | Meaning |
|:---|:---|:---|
| `0` | — | OK (`sweep`: also verify `tables[1].columns.status`) |
| `1` | `internal/*` | Unexpected runtime fault |
| `2` | `usage/*` | Grammar, short flag, schema, DAG, DSL, path confinement, guardrail |
| `3` | `data/*` | Missing file, `DataValidationError`, `SerializationError`, bundle key |
| `4` | `spec/*` | `SpecificationError`, dimension mismatch, wrong handle type |
| `5` | `model/*` | `ConvergenceError`, `IdentificationError`, `SingularSystemError`, `DSGESolveError`, `StochasticSingularityError` |
| `6` | `env/*` | Missing weak dep, Overwatch RSS/queue/budget/restart, `env/cancelled`, `env/distributed-unsupported` |
| `130` | — | C99 `SIGINT`/signal termination (Envelope v2 `env/cancelled` uses exit `6`) |

## Agent Docs & Skill Endpoints

- [llms.txt](https://api.friedman.jp/Friedman-cli/llms.txt) | [llms-full.txt](https://api.friedman.jp/Friedman-cli/stable/llms-full.txt) | [AGENTS.md](AGENTS.md) | [SKILL.md](skills/friedman-cli/SKILL.md)
- Offline Skill (`< 10 ms` C99 CLI / `< 1 ms` in-process MCP, zero checkout): `frdc skill install` (`--agent generic|claude|codex|antigravity|cursor`) or `frdc --format text skill print`
- [Friedman-cli Docs](https://api.friedman.jp/Friedman-cli/stable/) | [MacroEconometricModels.jl Docs](https://api.friedman.jp/MacroEconometricModels.jl/stable/)
- [envelope-v2.json](schema/envelope-v2.json) | [dag-v2.json](schema/dag-v2.json) | [clirule.md](docs/clirule.md) | [CHANGELOG.md](CHANGELOG.md)

## License

**`GPL-3.0-only`**: [LICENSE](LICENSE), [DATA_LICENSES.md](DATA_LICENSES.md), [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md), [SOURCE_OFFER.txt](SOURCE_OFFER.txt).
