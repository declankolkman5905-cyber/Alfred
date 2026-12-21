  # Rebuild the xcframework when it is missing or older than any Rust source or manifest, so the
  # Swift tests never run against a stale library (a stale one once hid a new FFI function).
  x=ios/UltronKit/UltronFFI.xcframework/Info.plist
  if [ ! -f "$x" ] || [ -n "$(find crates Cargo.toml Cargo.lock -newer "$x" -print 2>/dev/null | head -1)" ]; then
    scripts/build_xcframework.sh || return 1
  fi
#!/bin/sh
# Runs every build gate and prints a PASS/FAIL table. A gate whose tool is
# missing counts as FAIL: a skipped security check is a silent hole.
# Usage: scripts/run_tests.sh [--release]   (--release also runs the
# Rust tests with optimizations)
set -u
. "$(dirname "$0")/common.sh"
cd "$ROOT"
LOG="$ROOT/build/test-logs"
mkdir -p "$LOG"
results=""
failed=0

gate() { # gate NAME COMMAND...
  name=$1; shift
  printf '==> %s\n' "$name"
  logfile="$LOG/$(printf '%s' "$name" | tr -c 'A-Za-z0-9' '_').log"
  if "$@" >"$logfile" 2>&1; then
    results="$results
  PASS  $name"
  else
    results="$results
  FAIL  $name   (log: ${logfile#"$ROOT"/})"
    failed=1
    tail -n 25 "$logfile"
  fi
}

c_abi() {
  cargo build -p ultron-ffi &&
  clang -std=c11 -Wall -Wextra -Werror -I crates/ffi/include \
    crates/ffi/tests/c/abi_test.c target/debug/libultron_ffi.a -o build/abi_test &&
  ./build/abi_test
}
pytest_gate() {
  [ -x "$VENV/bin/python" ] || { echo ".venv missing: run scripts/install_dependencies.sh"; return 1; }
  cargo build -p ultron-ffi && "$VENV/bin/python" -m pytest
}
swift_gate() {
  command -v swift >/dev/null 2>&1 || { echo "swift not found"; return 1; }
  [ -d ios/UltronKit/UltronFFI.xcframework ] || scripts/build_xcframework.sh || return 1
  (cd ios/UltronKit && swift test)
}

gate "cargo fmt --check" cargo fmt --all -- --check
gate "cargo clippy -D warnings" cargo clippy --workspace --all-targets -- -D warnings
gate "cargo test" cargo test --workspace
if [ "${1:-}" = "--release" ]; then
  gate "cargo test --release" cargo test --workspace --release
fi
gate "C ABI test" c_abi
gate "C ABI under ASan, UBSan and leaks" sh scripts/sanitize_c_abi.sh
gate "pytest" pytest_gate
gate "swift test (UltronKit)" swift_gate

printf '\nResults:%s\n' "$results"
exit "$failed"
