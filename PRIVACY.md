# Privacy Policy — Friedman-cli (`frdc`)

**Effective Date:** December 16, 2026  
**Publisher:** FriedmanJP (Wookyung Chung)  
**Product:** Friedman-cli (`frdc`, Microsoft Store ID `9NBBQSNP6W44`)  
**Website:** <https://api.friedman.jp/Friedman-cli/stable/>  
**Source Code:** <https://github.com/FriedmanJP/Friedman-cli>

## 1. No Personal Data Collection

**Friedman-cli (`frdc`) does not collect, store, transmit, share, or sell any personal data, usage analytics, diagnostics, or telemetry.**

## 2. Offline, Local-Only Execution

`frdc` is an open-source (`GPL-3.0-only`) local command-line and Model Context Protocol (MCP) econometric runtime. It performs all statistical estimation, structural-macro simulation, reporting, and plotting entirely on your local machine and makes **no automatic outbound network connections**.

## 3. Local Files, Cache, and Inter-Process Communication

During normal operation, `frdc` accesses only:

- **User-specified files**: Input datasets, structural model files, JLD2 handles, and output tables or figures explicitly provided by you via CLI arguments or MCP tool calls (optionally confined to `FRDC_DATA_ROOT`).
- **Local per-user runtime state**: Owner-scoped local Windows Named Pipes or POSIX Unix domain sockets for the optional resident Overwatch daemon (`frdc daemon`), plus local temporary job/spill/cache directories under your user profile (`%LOCALAPPDATA%\frdc` on Windows, `~/Library/Caches/frdc` on macOS, or `$XDG_CACHE_HOME/frdc` on Linux).

None of these files or messages ever leave your device.

## 4. Third-Party Services

`frdc` does not integrate with third-party advertising, analytics, or cloud tracking services. When installed through the Microsoft Store or `winget`, download and update distribution is governed by the [Microsoft Privacy Statement](https://privacy.microsoft.com/privacystatement).

## 5. Changes to This Policy

Any material updates to this privacy policy will be published at <https://api.friedman.jp/Friedman-cli/privacy/> and recorded in the repository's public Git history (`PRIVACY.md`).

## 6. Contact

For privacy questions or inquiries, contact **Wookyung Chung** at <mailto:chung@friedman.jp> or open an issue at <https://github.com/FriedmanJP/Friedman-cli/issues>.
