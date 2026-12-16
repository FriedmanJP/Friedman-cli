## Summary

<!-- Describe what changed and why. -->

## Verification Checklist

- [ ] Constitutional lint suite passes (`--lint`):
  ```bash
  julia --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--lint", "--jobs=1"])'
  ```
- [ ] Unit suite passes (`--unit`):
  ```bash
  julia --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--unit", "--jobs=2"])'
  ```
- [ ] Live contract suite passes against real `MacroEconometricModels` with zero mocks (`--contracts`):
  ```bash
  julia --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--contracts", "--jobs=2"])'
  ```
- [ ] Concurrency and chaos suite passes (`--concurrency`):
  ```bash
  julia --project=. --check-bounds=yes -e 'using Pkg; Pkg.test(; julia_args=["--check-bounds=yes"], test_args=["--concurrency", "--jobs=1", "--worker-threads=4"])'
  ```
- [ ] Every modified or added `.jl` file is `<= 800 LOC` and starts with the 6-line `GPL-3.0-only` license header
- [ ] Zero mocks, zero GPL-incompatible dependencies, and zero legacy format/history references
- [ ] No tracked gitignored files (`test -z "$(git ls-files -i -c --exclude-standard)"`) and security scanners (`gitleaks`, `semgrep`) are clean

## Conditional Checks

- [ ] **C99 thin wrapper / driver changes**: `julia --startup-file=no --project=. tools/build_thin_wrapper.jl --strict --sanitize` compiles cleanly with zero warnings and `packaging/c_driver/frdc_driver.c` passes `-std=c99 -Wall -Wextra -Werror -fsyntax-only`
- [ ] **Documentation changes**: `julia --project=. docs/lint_docs.jl` and `julia --project=docs -e 'push!(LOAD_PATH, abspath(".")); include("docs/make.jl")'` both pass strictly
- [ ] **`MacroEconometricModels` bump**: exact `[compat]` pin updated in `Project.toml`, `Manifest.toml` re-resolved from General registry, all 4 test tiers pass, and license/SBOM notices refreshed via `tools/gen_license_bundle.jl`
