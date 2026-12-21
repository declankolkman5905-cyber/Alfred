#!/bin/sh
# Builds UltronFFI.xcframework (static libraries + C header + module map)
# for the iPhone (device), the iOS Simulator (Apple silicon) and macOS
# (Apple silicon, so the Swift package's tests can run on a Mac).
#
# Uses `xcodebuild -create-xcframework` when Xcode is installed; otherwise
# assembles the same layout by hand (the format is a directory with an
# Info.plist), so the libraries can be built on a Mac with only the
# Command Line Tools. Linking the app itself always needs Xcode.
#
# Output: ios/UltronKit/UltronFFI.xcframework
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/ios/UltronKit/UltronFFI.xcframework"
STAGE="$ROOT/build/xcframework"
# Load rustup's environment only if it exists: sh exits when "." cannot find the file,
# even with "|| true" (GitHub's macOS runners have no ~/.cargo/env).
if [ -f "$HOME/.cargo/env" ]; then . "$HOME/.cargo/env"; fi

TARGETS="aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin"
for t in $TARGETS; do
  rustup target list --installed | grep -qx "$t" || {
    echo "missing Rust target $t: run scripts/install_dependencies.sh" >&2; exit 1; }
done

export IPHONEOS_DEPLOYMENT_TARGET=17.0
export MACOSX_DEPLOYMENT_TARGET=14.0
for t in $TARGETS; do
  echo "==> building libultron_ffi.a for $t"
  # --crate-type staticlib: the dylib form would need the iOS SDK linker.
  (cd "$ROOT" && cargo rustc -q -p ultron-ffi --release --target "$t" --crate-type staticlib)
done

rm -rf "$STAGE" "$OUT"
mkdir -p "$STAGE/headers"
cp "$ROOT/crates/ffi/include/ultron.h" "$ROOT/crates/ffi/include/module.modulemap" "$STAGE/headers/"

if command -v xcodebuild >/dev/null 2>&1 && xcodebuild -version >/dev/null 2>&1; then
  echo "==> assembling with xcodebuild"
  args=""
  for t in $TARGETS; do
    args="$args -library $ROOT/target/$t/release/libultron_ffi.a -headers $STAGE/headers"
  done
  # shellcheck disable=SC2086
  xcodebuild -create-xcframework $args -output "$OUT"
else
  echo "==> Xcode not found: assembling the XCFramework layout by hand"
  slice() { # slice ID TARGET
    mkdir -p "$OUT/$1/Headers"
    cp "$ROOT/target/$2/release/libultron_ffi.a" "$OUT/$1/"
    cp "$STAGE/headers/"* "$OUT/$1/Headers/"
  }
  slice ios-arm64 aarch64-apple-ios
  slice ios-arm64-simulator aarch64-apple-ios-sim
  slice macos-arm64 aarch64-apple-darwin
  entry() { # entry ID PLATFORM [VARIANT]
    variant=""
    [ $# -ge 3 ] && variant="<key>SupportedPlatformVariant</key><string>$3</string>"
    cat <<PL
    <dict>
      <key>BinaryPath</key><string>libultron_ffi.a</string>
      <key>HeadersPath</key><string>Headers</string>
      <key>LibraryIdentifier</key><string>$1</string>
      <key>LibraryPath</key><string>libultron_ffi.a</string>
      <key>SupportedArchitectures</key><array><string>arm64</string></array>
      <key>SupportedPlatform</key><string>$2</string>
      $variant
    </dict>
PL
  }
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0"><dict><key>AvailableLibraries</key><array>'
    entry ios-arm64 ios
    entry ios-arm64-simulator ios simulator
    entry macos-arm64 macos
    echo '</array><key>CFBundlePackageType</key><string>XFWK</string>'
    echo '<key>XCFrameworkFormatVersion</key><string>1.0</string></dict></plist>'
  } > "$OUT/Info.plist"
  plutil -lint "$OUT/Info.plist" >/dev/null
fi
echo "==> $OUT"
for t in $TARGETS; do
  printf '    %-22s %s\n' "$t" "$(lipo -info "$ROOT/target/$t/release/libultron_ffi.a" 2>/dev/null | sed 's/.*: //')"
done
