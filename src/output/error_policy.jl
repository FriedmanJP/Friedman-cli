# Friedman-cli
# Copyright (C) 2025-2026 Wookyung Chung <chung@friedman.jp>
#
# This file is part of Friedman-cli.
# Licensed under GPL-3.0-only. See LICENSE for details.

const _NON_RETRYABLE_ENV_CODES = (
    "env/unsupported-platform",
    "env/missing-binary",
    "env/permission-denied",
)

const _NON_FIXABLE_DATA_CODES = (
    "data/corrupt-handle",
    "data/integrity-failed",
    "data/io-error",
)

const _FIXABLE_ENV_CODES = (
    "env/budget-exceeded",
    "env/timeout",
)

"""
    error_policy(code::AbstractString) -> NamedTuple{(:exit_code, :retryable, :fixable_by_args), Tuple{Int, Bool, Bool}}

Canonical 1-to-1 policy mapping from a namespaced `frdc` error code to its
deterministic `(exit_code, retryable, fixable_by_args)` tuple.

Must match C99 `frdc_error_policy` identically:
- `exit_code`: `usage/* -> 2`, `data/* -> 3`, `spec/* -> 4`, `model/* -> 5`,
  `env/* -> 6`, otherwise (`internal/*`) `-> 1`.
- `retryable`: `true` strictly for transient `env/*` runtime conditions
  (excluding `env/unsupported-platform`, `env/missing-binary`, and
  `env/permission-denied`); `false` for all other namespaces.
- `fixable_by_args`: `true` for `usage/*`, `spec/*`, `model/*`, `data/*`
  (excluding `data/corrupt-handle`, `data/integrity-failed`, `data/io-error`),
  and `env/budget-exceeded` / `env/timeout`; `false` otherwise.
"""
function error_policy(
    code::AbstractString,
)::NamedTuple{(:exit_code, :retryable, :fixable_by_args),Tuple{Int,Bool,Bool}}
    is_usage = startswith(code, "usage/")
    is_data = startswith(code, "data/")
    is_spec = startswith(code, "spec/")
    is_model = startswith(code, "model/")
    is_env = startswith(code, "env/")

    exit_code = is_usage ? 2 :
                is_data ? 3 :
                is_spec ? 4 :
                is_model ? 5 :
                is_env ? 6 : 1

    retryable = is_env && !(code in _NON_RETRYABLE_ENV_CODES)

    fixable_by_args = is_usage ||
                      is_spec ||
                      is_model ||
                      (is_data && !(code in _NON_FIXABLE_DATA_CODES)) ||
                      (code in _FIXABLE_ENV_CODES)

    return (
        exit_code = exit_code,
        retryable = retryable,
        fixable_by_args = fixable_by_args,
    )
end
