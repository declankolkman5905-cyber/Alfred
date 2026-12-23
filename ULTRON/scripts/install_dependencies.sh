#!/bin/sh
# Installs what the project needs, without sudo and without touching
# anything outside your home folder and this repository:
#   * Rust targets for iPhone, Simulator and Mac, plus rustfmt and clippy
#     (rustup installs them under ~/.rustup)
#   * a project-local Python virtual environment (.venv) with the harness
# It never installs Rust itself or Apple's tools: those are machine-level
# installs the owner should run knowingly (the README gives the commands).
set -eu
. "$(dirname "$0")/common.sh"

if ! xcode-select -p >/dev/null 2>&1; then
  echo "Apple Command Line Tools are missing. Install them with:" >&2
  echo "    xcode-select --install" >&2
  exit 1
fi
if ! command -v rustup >/dev/null 2>&1; then
  echo "Rust is not installed. Install it from the official site (https://rustup.rs):" >&2
  echo "    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh" >&2
  echo "then open a new terminal and run this script again." >&2
  exit 1
fi

echo "==> Rust components and targets"
# shellcheck disable=SC2086
rustup target add $IOS_TARGETS
rustup component add rustfmt clippy

echo "==> Python virtual environment ($VENV)"
if [ ! -x "$VENV/bin/python" ]; then
  python3 -m venv "$VENV"
fi
"$VENV/bin/python" -m pip install --quiet --upgrade pip
"$VENV/bin/python" -m pip install --quiet -e "$ROOT/python[test]"
"$VENV/bin/python" -c 'import ultron_harness, pydantic; print("    ultron_harness OK, pydantic", pydantic.VERSION)'
echo "Done."
