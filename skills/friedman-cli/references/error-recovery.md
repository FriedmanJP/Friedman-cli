# Error Recovery, RFC 6902 Patches & Spill Protocol (`frdc` v2.1.2)

Deterministic error handling contract for Envelope v2 (`schema/envelope-v2.json`), exit codes, `nonfinite` maps, MCP auto-spill, and silent `sweep` failures.

## 1. Exit Codes (`0..6`, `130`) & Error Namespaces

There is **no exit code `7`**. Every `FrdcError` maps its namespace deterministically via `error_policy` (1:1 Julia/C99 parity): `retryable` is `true` **strictly** for transient `env/*` faults (excl. `unsupported-platform`, `missing-binary`, `permission-denied`); `fixable_by_args` is `true` for `usage/*`, `spec/*`, `model/*`, most `data/*` (excl. `corrupt-handle`, `integrity-failed`, `io-error`), and `env/budget-exceeded`/`env/timeout`.

| Exit | Namespace | `retryable` / `fixable_by_args` | Meaning & Canonical Examples |
|:---|:---|:---|:---|
| `0` | — | — | Success (`status: "ok"`) or detached `--async` acceptance (`sweep` still requires checking row status!) |
| `1` | `internal/*` | `false` / `false` | Unexpected internal runtime error (`internal/unexpected`) |
| `2` | `usage/*` | `false` / `true` | CLI grammar (`usage/short-flag-unsupported`, `usage/unexpected-positional`, `usage/unknown-flag`), schema/param (`usage/unknown-param`, `usage/missing-required`, `usage/invalid-choice`, `usage/invalid-type`, `usage/out-of-range`, `usage/conflicting-options`, `usage/ambiguous-view`), DAG validation, DSL sandbox (`usage/dsl-sandbox-denied`), confinement (`usage/path-denied`, incl. `--params @file` relative to caller CWD), MCP cap (`usage/mcp-flat-cap`), or pre-flight memory guardrail (`usage/resource-limit-exceeded`) |
| `3` | `data/*` | `false` / most `true` | File/IO (`data/io-error`, `corrupt-handle`, `integrity-failed` -> `fixable=false`), format (`data/unsupported-format`, `data/not-serializable`), bundle key (`data/bundle-key-required`, `data/not-a-bundle`), `data/already-exists` (`skill.install --force`), or upstream `DataValidationError` (`data/validation`) / `SerializationError` (`data/serialization`) |
| `4` | `spec/*` | `false` / `true` | Upstream `SpecificationError` (`spec/invalid`), `ArgumentError`, `DimensionMismatch` (`spec/dimension-mismatch`), incompatible `--ci-method` (`spec/unsupported-model`), or wrong handle type (`spec/wrong-handle-type`) |
| `5` | `model/*` | `false` / `true` | Upstream `ConvergenceError` (`model/convergence`), `IdentificationError` (`model/identification`), `SingularSystemError` / pre-fit `cond(X) > 1e7` (`model/singular`), `DSGESolveError` (`model/dsge-solve`), `StochasticSingularityError` (`model/stochastic-singularity`), `DomainError` (`model/domain`) |
| `6` | `env/*` | transient `true` / `budget`/`timeout` `true` | Missing optional weak dep (`env/missing-optional-dep`; `Ipopt`/`PATHSolver` excluded from `GPL-3.0-only` standalone bundles), Overwatch/daemon faults (`env/overwatch-required`, `env/queue-full`, `env/agent-quota-exceeded`, `env/memory-pressure`, `env/oom-killed`, `env/budget-exceeded`, `env/broker-restarted`), `env/cancelled`, or `env/distributed-unsupported` |
| `130` | — | `true` / `false` | C99 `SIGINT` / signal termination (Envelope v2 `env/cancelled` uses exit `6`) |

## 2. `ErrorPayload` Schema & Self-Heal Algorithm

On failure, stdout emits one JSON Envelope v2 with `"status": "error"` and `"error"`:
`{code, exit_code, retryable, fixable_by_args, message, mems_exception?, field?, expected?, got?, fix_hint?, suggested_patch?, schema_ref?}`.

Note: 100% of `ErrorPayload.schema_ref` values across Julia and C99 use the canonical MCP URI `"frdc://schema/<op_id>"` (dereferenceable via `resources/read`; strip the prefix for `frdc schema --op <op_id>`).

### Automated Agent Self-Heal Loop
1. If `exit_code == 0`, verify `status == "ok"` (and for `sweep`, verify 0-based `tables[0].columns.status` below).
2. If `error.suggested_patch` is present (JSON array of canonical `/params/...` or virtual-ID `/op` RFC 6902 `{op, path, from?, value?}` objects):
   - Apply `move` (`from` -> `path`), `add`, `replace`, or `remove` verbatim (e.g. `"estimate.regression.ols"` -> `estimate.regression.reg`, `"test.dm"` -> `test.diebold-mariano`, `"estimate.panel.fe"` -> `estimate.regression.panel-reg`, or typo rename `move`).
   - Retry once (max 2 retries per operation).
3. If `error.suggested_patch` is absent and `error.fixable_by_args == true`:
   - Inspect `error.field`, `error.expected`, `error.fix_hint`, and `frdc schema --op <id>`, adjust inputs, and retry.
4. If `error.retryable == true` (transient `env/*`), retry after backoff/wait; if both flags are `false`, do **not** blindly retry.

## 3. Common RFC 6902 `suggested_patch` Patterns

| Trigger Condition | Error Code | Emitted `suggested_patch` Pattern (`fixable_by_args = true`) |
|:---|:---|:---|
| Misspelled/unknown param | `usage/unknown-param` | `move` (`from` -> `path`) on close typo/synonym match; safe `remove`-only when no close match |
| Missing required param | `usage/missing-required` | `add` `/params/<key>` with placeholder/default |
| Invalid enum / preset / solver / estimator / filter | `usage/invalid-choice`, `usage/unknown-*` | `replace` `/params/<field>` with closest canonical candidate |
| Invalid preset override kwarg | `usage/invalid-preset-override` | `move` `/params/overrides/<bad>` -> `/params/overrides/<closest>` (`remove` if target exists) |
| Same key in `--params` and CLI flag | `usage/conflicting-options` | `remove` `/params/<key>` |
| Estimator option trap (`n_warmup`, `SMC n_particles`, `DSGEVAR n_smc`) | `usage/invalid-estimator-option` | `move` `/params/estimator_opts/<bad>` -> `/params/estimator_opts/<canon>` (`burnin`, `n_smc`, `n_particles`; `remove` if target exists) |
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
