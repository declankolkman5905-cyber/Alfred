# Shared helpers for the ULTRON scripts (sourced, not executed).
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VENV="$ROOT/.venv"
# rustup puts cargo in ~/.cargo/bin; load it if the shell has not.
if ! command -v cargo >/dev/null 2>&1 && [ -f "$HOME/.cargo/env" ]; then
  . "$HOME/.cargo/env"
fi
IOS_TARGETS="aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin"
MIN_RUST="1.85"
MIN_PYTHON="3.9"

# version_ge A B: true if dotted version A >= B.
version_ge() {
  [ "$(printf '%s\n%s\n' "$2" "$1" | sort -t. -k1,1n -k2,2n -k3,3n | head -n1)" = "$2" ]
}

has_full_xcode() {
  command -v xcodebuild >/dev/null 2>&1 && xcodebuild -version >/dev/null 2>&1
}
