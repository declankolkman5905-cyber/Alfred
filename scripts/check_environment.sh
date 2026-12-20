#!/bin/sh
# Reports whether this Mac can build and test ULTRON. Changes nothing.
# Exit status: 0 if every required tool is present, 1 otherwise.
set -u
. "$(dirname "$0")/common.sh"

missing=0
ok()   { printf '  [ok]       %-26s %s\n' "$1" "$2"; }
note() { printf '  [optional] %-26s %s\n' "$1" "$2"; }
bad()  { printf '  [MISSING]  %-26s %s\n' "$1" "$2"; missing=1; }

echo "System"
if [ "$(uname -s)" != "Darwin" ]; then
  bad "macOS" "this project builds iPhone libraries and needs a Mac"
else
  ok "macOS" "$(sw_vers -productVersion) ($(uname -m))"
fi
ok "Processor" "$(sysctl -n machdep.cpu.brand_string 2>/dev/null)"
mem=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
ok "Memory" "$((mem / 1073741824)) GB"
gpu_info=$(system_profiler SPDisplaysDataType 2>/dev/null)
gpu=$(printf '%s\n' "$gpu_info" | awk -F': ' '/Chipset Model/ {print $2; exit}')
metal=$(printf '%s\n' "$gpu_info" | awk -F': ' '/Metal/ {print $2; exit}')
if [ -n "$gpu" ]; then ok "GPU" "$gpu${metal:+, $metal} (not required: ULTRON runs on the CPU)"
else note "GPU" "none found (not required: ULTRON runs on the CPU)"; fi
free_kb=$(df -k "$ROOT" | awk 'NR==2 {print $4}')
if [ "$free_kb" -lt 5242880 ]; then
  bad "Free disk" "$((free_kb / 1048576)) GB (need about 5 GB for builds)"
else
  ok "Free disk" "$((free_kb / 1048576)) GB"
fi

echo "Apple developer tools"
if xcode-select -p >/dev/null 2>&1; then ok "Command Line Tools" "$(xcode-select -p)"
else bad "Command Line Tools" "run: xcode-select --install"; fi
for tool in clang git swift lipo plutil; do
  if command -v "$tool" >/dev/null 2>&1; then ok "$tool" "$(command -v "$tool")"
  else bad "$tool" "comes with the Command Line Tools"; fi
done
if has_full_xcode; then ok "Xcode" "$(xcodebuild -version | head -n1)"
else note "Xcode" "not installed: needed to build the Jarvis app and install it on iPhone"; fi

echo "Rust"
if command -v rustup >/dev/null 2>&1 && command -v cargo >/dev/null 2>&1; then
  v=$(rustc --version | awk '{print $2}')
  if version_ge "$v" "$MIN_RUST"; then ok "rustc" "$v"; else bad "rustc" "$v (need >= $MIN_RUST: rustup update)"; fi
  installed=$(rustup target list --installed)
  for t in $IOS_TARGETS; do
    if printf '%s\n' "$installed" | grep -qx "$t"; then ok "target $t" "installed"
    else bad "target $t" "run scripts/install_dependencies.sh"; fi
  done
  for c in rustfmt clippy; do
    if rustup component list --installed 2>/dev/null | grep -q "^$c"; then ok "$c" "installed"
    else bad "$c" "run scripts/install_dependencies.sh"; fi
  done
else
  bad "Rust (rustup)" "see README: Install Rust"
fi

echo "Python"
if command -v python3 >/dev/null 2>&1; then
  pv=$(python3 -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])')
  if version_ge "$pv" "$MIN_PYTHON"; then ok "python3" "$pv"; else bad "python3" "$pv (need >= $MIN_PYTHON)"; fi
else
  bad "python3" "comes with the Command Line Tools"
fi
if [ -x "$VENV/bin/python" ] && "$VENV/bin/python" -c 'import ultron_harness' 2>/dev/null; then
  ok "ultron_harness" "installed in .venv"
else
  note "ultron_harness" "not installed yet: run scripts/install_dependencies.sh"
fi

echo
if [ "$missing" -eq 0 ]; then echo "Environment ready."; else echo "Environment incomplete (see MISSING above)."; fi
exit "$missing"
