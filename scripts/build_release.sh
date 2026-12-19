#!/bin/sh
# Release build: the Rust workspace, the native library for Python and the
# Mac, and UltronFFI.xcframework for the iPhone.
set -eu
. "$(dirname "$0")/common.sh"
cd "$ROOT"
echo "==> cargo build --workspace --release"
cargo build --workspace --release
"$ROOT/scripts/build_xcframework.sh"
echo
echo "Artifacts:"
for f in target/release/libultron_ffi.dylib target/release/libultron_ffi.a; do
  [ -f "$f" ] && printf '    %-40s %s\n' "$f" "$(du -h "$f" | cut -f1)"
done
printf '    %-40s %s\n' "ios/UltronKit/UltronFFI.xcframework" "$(du -sh ios/UltronKit/UltronFFI.xcframework | cut -f1)"
