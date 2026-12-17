# Privacy Policy — Friedman-cli (`frdc`)

**Effective Date:** December 16, 2026  
**Publisher:** FriedmanJP (Wookyung Chung)  
**Product:** Friedman-cli (`frdc`, Microsoft Store ID `9NBBQSNP6W44`)  
**Documentation:** <https://api.friedman.jp/Friedman-cli/stable/>  
**Source Code:** <https://github.com/FriedmanJP/Friedman-cli> (`GPL-3.0-only`)

## 1. Scope

This Privacy Policy applies to official, unmodified releases of **Friedman-cli (`frdc`)** distributed by **FriedmanJP** via the Microsoft Store and official GitHub Releases. It does not govern third-party forks, modified builds, external Model Context Protocol (MCP) or AI clients, user-initiated Julia package-manager downloads during source builds, or external platforms such as Microsoft Store, `winget`, or GitHub. Nothing in this Privacy Policy limits or modifies any rights granted under the GNU General Public License v3.0 (`GPL-3.0-only`).

## 2. No Personal Data Collection, Sale, or Third-Party Disclosure

**Friedman-cli (`frdc`) does not collect, store, transmit, share, disclose, or sell any personal data, usage analytics, crash diagnostics, or telemetry to FriedmanJP or to any third party.**

## 3. Offline, Local-Only Execution and User Datasets

`frdc` is an open-source (`GPL-3.0-only`) local command-line and MCP econometric runtime. It performs all statistical estimation, structural-macro simulation, reporting, and headless plotting (including offline self-contained SVG, PNG, PDF, and HTML exports) entirely on your local device and makes **no outbound internet connections**.

If you process datasets that contain personal or confidential information (for example, microdata or survey files), `frdc` executes solely on your device under your sole control. FriedmanJP never receives, accesses, stores, or acts as a data controller or data processor for your datasets or outputs under applicable privacy laws (including GDPR, UK GDPR, CCPA/CPRA, and Japan's APPI).

## 4. Local Files, Runtime State, and Inter-Process Communication

During normal operation, `frdc` accesses only:

- **User-specified files**: Input datasets, structural model files, JLD2 handles, optional `frdc skill install` documentation exports, and output tables or figures explicitly provided by you via CLI arguments or MCP tool calls (optionally confined to `FRDC_DATA_ROOT`), plus local `.frdc-spill/<agent_id>/` JLD2 spill files inside your working directory (or `FRDC_DATA_ROOT`) when an oversized response exceeds the inline output budget.
- **Local per-user runtime state**: Owner-scoped local Windows Named Pipes or POSIX Unix domain sockets for the optional resident Overwatch daemon (`frdc daemon`, plus local loopback worker processes if you explicitly request `--parallel distributed`), along with local state, lock, and cache directories under your user profile or temporary directory (`%LOCALAPPDATA%\frdc\{cache,jobs,locks}` on Windows; `~/Library/Caches/frdc`, `$XDG_CACHE_HOME/frdc` or `~/.cache/frdc`, `$XDG_STATE_HOME/frdc/jobs` or `~/.local/state/frdc/jobs`, and `$XDG_RUNTIME_DIR/frdc-locks` / temp fallback on macOS and Linux, overridable via `FRDC_CACHE_DIR` / `FRDC_STATE_DIR`).

`frdc` itself never transmits these files or messages off your device. If you connect `frdc serve --mcp` to an external MCP or AI client, or store input/output files in a cloud-synced or network directory (such as OneDrive, iCloud Drive, or Dropbox), any onward transmission is controlled by you and governed by that client or storage provider's privacy policy.

## 5. Data Security, Retention, and User Controls

Because FriedmanJP does not collect or store any user data on remote servers, server-side retention is zero. All local files, caches, locks, and IPC endpoints remain on your device under your operating system's standard per-user access controls (owner-scoped pipes/sockets).

You retain full control over local data at all times:

- **Confine filesystem access**: Set `FRDC_DATA_ROOT` to restrict file reads and writes to a chosen directory.
- **Disable local caching / background daemon**: Set `FRDC_OBJCACHE=0`, use `--no-daemon`, or stop active background processes with `frdc daemon stop`.
- **Inspect or delete data**: Delete any user outputs, `.frdc-spill/` directories, or per-user cache/state/lock directories directly at any time, or uninstall Friedman-cli.

## 6. Third-Party Distribution Platforms and External Services

`frdc` does not integrate with third-party advertising, analytics, or cloud tracking services. When you install or update `frdc` through the Microsoft Store or `winget`, platform distribution is governed by the [Microsoft Privacy Statement](https://privacy.microsoft.com/privacystatement).

## 7. Voluntary Support Communications

If you choose to email **Wookyung Chung** at <mailto:chung@friedman.jp>, your email address and message are used solely to respond to your inquiry and are never sold or shared for marketing; you may request deletion of your email correspondence at any time. Public issues or discussions opened on GitHub are visible publicly and governed by the [GitHub Privacy Statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).

## 8. Children's Privacy

Because `frdc` collects no personal information from any user, it does not knowingly collect personal information from children under 13 (or the applicable age of digital consent in your jurisdiction).

## 9. Changes to This Policy

Any material updates to this Privacy Policy will be published at <https://api.friedman.jp/Friedman-cli/privacy/> and recorded in the repository's public Git history (`PRIVACY.md`).

## 10. Contact

For privacy questions or deletion requests regarding support emails, contact **Wookyung Chung (FriedmanJP)** at <mailto:chung@friedman.jp> or open an issue at <https://github.com/FriedmanJP/Friedman-cli/issues>.
