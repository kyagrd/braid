#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  make \
  swi-prolog \
  curl \
  xz-utils \
  ca-certificates \
  fontconfig \
  fonts-noto-cjk \
  fonts-dejavu-core

# The Hack font may not be available in the repositories, so install it best-effort.
# Continue if installation fails and fall back to DejaVu Sans Mono.
sudo apt-get install -y --no-install-recommends fonts-hack || echo "fonts-hack unavailable; falling back to DejaVu Sans Mono"

fc-cache -f

# Install Typst 0.15.0 or later using the official install script.
if ! command -v typst >/dev/null 2>&1; then
  curl -fsSL https://raw.githubusercontent.com/typst-community/typst-install/main/install.sh | sh
fi

# Add the install script's default path to PATH.
if [ -d "$HOME/.typst/bin" ] && [[ ":$PATH:" != *":$HOME/.typst/bin:"* ]]; then
  echo 'export TYPST_INSTALL="$HOME/.typst"' >> "$HOME/.bashrc"
  echo 'export PATH="$TYPST_INSTALL/bin:$PATH"' >> "$HOME/.bashrc"
  export PATH="$HOME/.typst/bin:$PATH"
fi

# Check the Typst version (0.15.0 or later is required).
if command -v typst >/dev/null 2>&1; then
  INSTALLED="$(typst --version | awk '{print $2}')"
  REQUIRED="0.15.0"
  if [ "$(printf '%s\n' "$REQUIRED" "$INSTALLED" | sort -V | head -n1)" != "$REQUIRED" ]; then
    echo "Typst version $INSTALLED is lower than required $REQUIRED"
    exit 1
  fi
else
  echo "Typst installation failed"
  exit 1
fi

# Check that sha256sum, make, and swipl are available.
command -v sha256sum >/dev/null 2>&1 || (echo "sha256sum not found" && exit 1)
command -v make >/dev/null 2>&1 || (echo "make not found" && exit 1)
command -v swipl >/dev/null 2>&1 || (echo "SWI Prolog (swipl) not found" && exit 1)

# Verify that the required Korean CJK fonts are installed.
fc-list | grep -qi "Noto Sans CJK KR" || (echo "Noto Sans CJK KR not found" && exit 1)
fc-list | grep -qi "Noto Serif CJK KR" || (echo "Noto Serif CJK KR not found" && exit 1)

# Log whether the optional monospaced Hack font is installed; otherwise DejaVu Sans Mono is used.
fc-list | grep -qi "Hack" && echo "Hack font installed" || echo "Hack font unavailable; falling back to DejaVu Sans Mono"
fc-list | grep -qi "DejaVu Sans Mono" || (echo "DejaVu Sans Mono not found" && exit 1)

echo "✅ Devcontainer setup complete"
make --version | head -n1
sha256sum --version | head -n1
swipl --version
typst --version
