# Error Recovery, RFC 6902 Patches & Spill Protocol (`frdc` v2.1.0)

Deterministic error handling contract for Envelope v2 (`schema/envelope-v2.json`), exit codes, MCP auto-spill, and silent `sweep` failures.

## 1. Exit Codes (`0..6`, `130`) & Error Namespaces

There is **no exit code `7`**. Every `FrdcError` maps its namespace prefix deterministically:

| Exit | Namespace | Retryable? | Meaning & Canonical Examples |
|:---|:---|:---|:---|
| `0` | — | — | Success (`status: "ok"`) or detached `--async` acceptance (`sweep` still requires checking row status!) |
| `1` | `internal/*` | `false` | Unexpected internal runtime error (`internal/unexpected`) |
| `2` | `usage/*` | Usually `true` | CLI grammar (`usage/short-flag-unsupported`, `usage/unexpected-positional`, `usage/unknown-flag`), schema/param (`usage/unknown-param`, `usage/missing-required`, `usage/invalid-choice`, `usage/invalid-type`, `usage/out-of-range`, `usage/conflicting-options`, `usage/ambiguous-view`), DAG validation, DSL sandbox (`usage/dsl-sandbox-denied`), confinement (`usage/path-denied`, including `--params @file` resolved relative to caller CWD with sanitized JSON parse errors), MCP cap (`usage/mcp-flat-cap`, `retryable=true`), or pre-flight memory guardrail (`usage/resource-limit-exceeded`) |
| `3` | `data/*` | Usually `false` | File/IO (`data/io-error`), format (`data/unsupported-format`, `data/not-serializable`), bundle key (`data/bundle-key-required`, `data/not-a-bundle`), or upstream `DataValidationError` (`data/validation`) / `SerializationError` (`data/serialization`); note `data/already-exists` (`skill.install`) is `retryable=true` (`--force`) |
| `4` | `spec/*` | Varies | Upstream `SpecificationError` (`spec/invalid`, `retryable=true`), `ArgumentError` (e.g. unestimated `vcov` on `RDDResult`/`EventStudyLP`/`LPDiDResult`), `DimensionMismatch` (`spec/dimension-mismatch`), or incompatible handle type (`spec/wrong-handle-type`, `retryable=false`) |
| `5` | `model/*` | Varies | Upstream `ConvergenceError` (`model/convergence`, retryable), `IdentificationError` (`model/identification`), `SingularSystemError` / `ZeroPivotException` (`model/singular`), `DSGESolveError` (`model/dsge-solve`), `StochasticSingularityError` (`model/stochastic-singularity`, not retryable), `DomainError` (`model/domain`) |
| `6` | `env/*` | Varies | Missing optional weak dep (`env/missing-optional-dep`; note `Ipopt`/`PATHSolver` are excluded from `GPL-3.0-only` standalone bundles), Overwatch/daemon faults (`env/overwatch-required`, `env/queue-full`, `env/agent-quota-exceeded`, `env/memory-pressure`, `env/oom-killed`, `env/budget-exceeded`, `env/broker-restarted`), `env/cancelled` (Envelope v2 cancellation), or `env/distributed-unsupported` |
| `130` | — | `true` | C99 `SIGINT` / signal termination (Envelope v2 `env/cancelled` uses exit `6`) |

## 2. `ErrorPayload` Schema & Self-Heal Algorithm

On failure, stdout emits one JSON Envelope v2 with `"status": "error"` and `"error"`:
`{code, exit_code, retryable, message, mems_exception?, field?, expected?, got?, fix_hint?, suggested_patch?, schema_ref?}`.

Note: 100% of `ErrorPayload.schema_ref` values across Julia and C99 use the canonical MCP URI `"frdc://schema/<op_id>"` (dereferenceable via `resources/read`; strip the prefix for `frdc schema --op <op_id>`).

### Automated Agent Self-Heal Loop
1. If `exit_code == 0`, verify `status == "ok"` (and for `sweep`, verify 0-based `tables[0].columns.status` below).
2. If `error.suggested_patch` is present (JSON array of canonical `/params/...` or virtual-ID `/op` RFC 6902 `{op, path, value?}` objects with `retryable == true`):
   - Apply `add` / `replace` / `remove` verbatim (e.g. `"estimate.regression.ols"` -> `estimate.regression.reg`, `"test.dm"` -> `test.diebold-mariano`, `"estimate.panel.fe"` -> `estimate.regression.panel-reg`).
   - Retry once (max 2 retries per operation).
3. If `error.suggested_patch` is absent and `error.retryable == true`:
   - Inspect `error.field`, `error.expected`, `error.fix_hint`, and `frdc schema --op <id>`.
   - Adjust inputs (e.g. switch handle type, add `--view`, change choice, increase `--max-iter`, or run `--scout`).
4. If `error.retryable == false` (exit `1`, most `data/*` except `data/already-exists`, `spec/wrong-handle-type`, `model/stochastic-singularity`, `env/missing-optional-dep`):
   - Do **not** blindly retry; fix the underlying data/file/model/environment issue first.

## 3. Common RFC 6902 `suggested_patch` Patterns

| Trigger Condition | Error Code | Emitted `suggested_patch` Pattern (`retryable = true`) |
|:---|:---|:---|
| Misspelled/unknown param | `usage/unknown-param` | Two-op `remove`+`add` on close typo match; safe `remove`-only when no close match |
| Missing required param | `usage/missing-required` | `add` `/params/<key>` with placeholder/default |
| Invalid enum / preset / solver / estimator / filter | `usage/invalid-choice`, `usage/unknown-*` | `replace` `/params/<field>` with closest canonical candidate |
| Invalid preset override kwarg | `usage/invalid-preset-override` | Two-op `remove` `/params/overrides/<bad>` + `add` `/params/overrides/<closest>` |
| Same key in `--params` and CLI flag | `usage/conflicting-options` | `remove` `/params/<key>` |
| Estimator option trap (`n_warmup`, `SMC n_particles`, `DSGEVAR n_smc`) | `usage/invalid-estimator-option` | Two-op `remove` `/params/estimator_opts/<bad>` + `add` `/params/estimator_opts/<canon>` (`burnin`, `n_smc`, `n_particles`) |
| Pre-flight memory guardrail tripped (`bvar`, `smc`, huge grid) | `usage/resource-limit-exceeded` | `replace` `/params/n_draws` (etc.) with safe clamped ceiling (or bypass via `--unsafe-allow-heavy`) |
| `Distributed` worker RAM ceiling exceeded | `usage/resource-limit-exceeded` | `replace` `/params/dist_workers` with safe worker count |
| Iterative solver/estimator failed to converge | `model/convergence` | `[{"op":"add","path":"/params/solver_opts/max_iter","value":2000}]` on `structural.solve` or `/params/max_iter` if present (`2000` floor when `<= 1000`, else `2x`) |

## 4. MCP `64 KiB` Auto-Spill Recovery

- **Default limits**: CLI `--max-output-bytes` is unlimited; MCP defaults to **`65536` bytes (`64 KiB`)** (`args.max_output_bytes > session > FRDC_MAX_OUTPUT_BYTES > 65536`; set `0` to disable).
- **What happens on overflow**: On `format == json` and `status == "ok"`, `frdc` atomically writes full output into `.frdc-spill/<sanitized_agent_id>/spill_<pid>_<ns>_<seq>.jld2` (confined inside `FRDC_DATA_ROOT`), appends an artifact with `kind == "spill"`, and progressively shrinks inline tables (head steps `100 -> 50 -> 20 -> 10 -> 5 -> 3 -> spill_summary -> []`).
- **How to recover cleanly**:
  1. Check `envelope.artifacts` for `kind == "spill"` and capture its `path`.
  2. Read targeted slices from any spill `.jld2` (including table-only fallback and DAG spills) via `frdc handle show --handle <spill_path> --view <view> --select <cols> --max-rows 20` or `data.export` (or pass model spills directly as `--handle` to `irf`, `forecast.run`, `report`, `plot`).
  3. To avoid future spills, pass `--horizons`/`--slice-horizons`, `--vars`/`--slice-vars`, `--select`, `--view`/`--slice-view`, `--max-rows`/`--slice-max-rows`, or `--detail summary` (same narrowing args on MCP `frdc_exec` / pillar routers, or `emit: false` on intermediate DAG nodes).

## 5. Silent `sweep` Exit-0 Verification Rule

`frdc sweep` returns **exit code `0` and envelope `"status": "ok"` even if 100% of grid points error** (e.g., bad preset parameter name or non-determinate calibration). Agents MUST always execute this check after every `sweep`:

1. Read 0-based `tables[0].columns.status` and count entries != `"ok"` (`"error"` indicates failed grid points).
2. Inspect `envelope.warnings` for `"point <i>: <reason>"` messages.
3. Never treat `exit_code == 0` alone as proof that a `sweep` succeeded or that `--save-bundle` wrote all points.
