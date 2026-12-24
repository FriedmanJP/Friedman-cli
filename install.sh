#!/bin/bash
set -euo pipefail

# Friedman-cli (frdc) v2.1.0 standalone installer for Linux (x86_64 and ARM64)
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.sh | bash -s -- --version 2.1.0

REPO="FriedmanJP/Friedman-cli"
INSTALL_DIR="$HOME/.frdc"
BIN_DIR="$HOME/.local/bin"

# --- Parse arguments ---
VERSION=""
while [ $# -gt 0 ]; do
    case "$1" in
        --version)
            if [ $# -lt 2 ]; then
                echo "Error: --version requires an argument" >&2
                exit 1
            fi
            VERSION="${2#v}"
            shift 2
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

# --- Detect platform ---
OS="$(uname -s)"
ARCH="$(uname -m)"

case "$OS" in
    Darwin)
        cat <<'EOF'
Pre-built standalone binaries are distributed for Linux (x86_64, ARM64) and
Windows (x64 & ARM64 via Microsoft Store). Pre-built macOS binaries are not distributed.

Run Friedman-cli from source on macOS (requires Julia 1.13+):
  git clone https://github.com/FriedmanJP/Friedman-cli.git
  cd Friedman-cli
  julia --project -e 'using Pkg; Pkg.instantiate()'
  julia --project tools/build_thin_wrapper.jl --output-dir build/dev-wrapper
  ./build/dev-wrapper/bin/frdc --version
EOF
        exit 0
        ;;
    Linux)
        PLATFORM="linux"
        ;;
    *)
        echo "Error: Unsupported OS: $OS" >&2
        echo "Pre-built binaries support Linux (x86_64, ARM64) and Windows (x64 & ARM64 via Microsoft Store: winget install 9NBBQSNP6W44 --source msstore)." >&2
        exit 1
        ;;
esac

case "$ARCH" in
    x86_64|amd64)
        ARCH_NAME="x86_64"
        ;;
    aarch64|arm64)
        ARCH_NAME="arm64"
        ;;
    *)
        echo "Error: Pre-built Linux binaries support x86_64 and arm64 (detected: $ARCH)." >&2
        echo "To run from source on $ARCH (requires Julia 1.13+):" >&2
        echo "  git clone https://github.com/${REPO}.git && cd Friedman-cli" >&2
        echo "  julia --project -e 'using Pkg; Pkg.instantiate()'" >&2
        echo "  julia --project -m Friedman --version" >&2
        exit 1
        ;;
esac

echo "Detected platform: ${PLATFORM}-${ARCH_NAME}"

# --- Check prerequisites ---
if ! command -v curl >/dev/null 2>&1; then
    echo "Error: curl is required but not found." >&2
    echo "Install it via your package manager:" >&2
    echo "  Ubuntu/Debian: sudo apt install curl" >&2
    echo "  RHEL/Fedora:   sudo dnf install curl" >&2
    exit 1
fi

# --- Resolve release version ---
if [ -z "$VERSION" ]; then
    echo "Fetching latest release..."
    RELEASE_JSON=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null) || {
        echo "Error: Failed to fetch latest release from GitHub API." >&2
        echo "You may be rate-limited. Specify a version explicitly:" >&2
        echo "  curl -fsSL https://raw.githubusercontent.com/${REPO}/master/install.sh | bash -s -- --version 2.1.0" >&2
        exit 1
    }
    VERSION=$(echo "$RELEASE_JSON" | grep '"tag_name"' | head -1 | sed 's/.*"tag_name": *"v\{0,1\}\([^"]*\)".*/\1/')
    if [ -z "$VERSION" ]; then
        echo "Error: Could not parse version from GitHub API response." >&2
        exit 1
    fi
fi

echo "Installing standalone Friedman-cli (frdc) v${VERSION} (zero Julia required)..."

# --- Download archive ---
ARCHIVE_NAME="frdc-v${VERSION}-${PLATFORM}-${ARCH_NAME}.tar.gz"
DOWNLOAD_URL="https://github.com/${REPO}/releases/download/v${VERSION}/${ARCHIVE_NAME}"

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

echo "Downloading ${ARCHIVE_NAME}..."
curl -fSL "$DOWNLOAD_URL" -o "$TMPDIR/$ARCHIVE_NAME" || {
    echo "Error: Failed to download ${DOWNLOAD_URL}" >&2
    echo "Check available releases at: https://github.com/${REPO}/releases" >&2
    exit 1
}

# --- Verify SHA-256 checksum ---
CHECKSUM_URL="https://github.com/${REPO}/releases/download/v${VERSION}/SHA256SUMS.txt"
echo "Verifying SHA-256 checksum..."
if curl -fsSL "$CHECKSUM_URL" -o "$TMPDIR/SHA256SUMS.txt" 2>/dev/null; then
    (
        cd "$TMPDIR"
        grep " ${ARCHIVE_NAME}\$" SHA256SUMS.txt > check.sha256 || grep "${ARCHIVE_NAME}" SHA256SUMS.txt > check.sha256 || true
        if [ -s check.sha256 ]; then
            if command -v sha256sum >/dev/null 2>&1; then
                sha256sum -c check.sha256
            elif command -v shasum >/dev/null 2>&1; then
                shasum -a 256 -c check.sha256
            else
                echo "Warning: Neither sha256sum nor shasum found; skipping checksum verification." >&2
            fi
        else
            echo "Warning: ${ARCHIVE_NAME} not listed in SHA256SUMS.txt; skipping verification." >&2
        fi
    ) || {
        echo "Error: Checksum verification failed! The download may be corrupted." >&2
        exit 1
    }
else
    echo "Warning: Could not download SHA256SUMS.txt; skipping checksum verification." >&2
fi

# --- Stop any running resident daemon before upgrading ---
if [ -x "$INSTALL_DIR/bin/frdc" ]; then
    "$INSTALL_DIR/bin/frdc" daemon stop >/dev/null 2>&1 || true
fi

# --- Extract and install ---
echo "Installing to ${INSTALL_DIR}..."
mkdir -p "$TMPDIR/extract"
tar -xzf "$TMPDIR/$ARCHIVE_NAME" -C "$TMPDIR/extract"

if [ -d "$TMPDIR/extract/frdc" ]; then
    EXTRACTED="$TMPDIR/extract/frdc"
else
    EXTRACTED="$TMPDIR/extract"
fi

if [ ! -x "$EXTRACTED/bin/frdc" ] || [ ! -x "$EXTRACTED/bin/frdc-engine" ]; then
    echo "Error: Archive missing required bin/frdc or bin/frdc-engine executable." >&2
    exit 1
fi

rm -rf "$INSTALL_DIR"
mv "$EXTRACTED" "$INSTALL_DIR"

# --- Install PATH symlink ---
mkdir -p "$BIN_DIR"
ln -sfn "$INSTALL_DIR/bin/frdc" "$BIN_DIR/frdc"

# --- Verify ---
echo ""
"$INSTALL_DIR/bin/frdc" --version --format text
echo "Friedman-cli (frdc) installed successfully!"

# --- PATH guidance ---
if ! echo "$PATH" | tr ':' '\n' | grep -qx "$BIN_DIR"; then
    echo ""
    echo "Add ${BIN_DIR} to your PATH:"
    SHELL_NAME="$(basename "${SHELL:-sh}")"
    case "$SHELL_NAME" in
        zsh)  echo "  echo 'export PATH=\"${BIN_DIR}:\$PATH\"' >> ~/.zshrc" ;;
        bash) echo "  echo 'export PATH=\"${BIN_DIR}:\$PATH\"' >> ~/.bashrc" ;;
        fish) echo "  fish_add_path ${BIN_DIR}" ;;
        *)    echo "  export PATH=\"${BIN_DIR}:\$PATH\"" ;;
    esac
    echo ""
    echo "Then restart your shell or run: export PATH=\"${BIN_DIR}:\$PATH\""
fi

echo ""
echo "To uninstall: curl -fsSL https://raw.githubusercontent.com/${REPO}/master/uninstall.sh | bash"
