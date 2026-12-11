#!/bin/bash
# Uninstall Friedman-cli (frdc): stops any running resident frdc-engine daemon
# and removes ~/.frdc (including bin/frdc and bin/frdc-engine) plus ~/.local/bin symlinks.
set -euo pipefail

INSTALL_DIR="$HOME/.frdc"
BIN_DIR="$HOME/.local/bin"

if [ -x "$INSTALL_DIR/bin/frdc" ]; then
    "$INSTALL_DIR/bin/frdc" daemon stop >/dev/null 2>&1 || true
elif command -v frdc >/dev/null 2>&1; then
    frdc daemon stop >/dev/null 2>&1 || true
fi

for LINK in "$BIN_DIR/frdc" "$BIN_DIR/frdc-engine"; do
    if [ -L "$LINK" ] || [ -f "$LINK" ]; then
        rm -f "$LINK"
        echo "Removed binary link: $LINK"
    fi
done

if [ -d "$INSTALL_DIR" ]; then
    rm -rf "$INSTALL_DIR"
    echo "Removed installation directory: $INSTALL_DIR"
fi

echo "Friedman-cli (frdc) uninstalled."
