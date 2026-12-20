#!/bin/sh
# Runs the C ABI test under AddressSanitizer and UndefinedBehaviorSanitizer,
# then runs a plain build of it under leaks(1). Any sanitizer report, any
# leak or any missing tool fails. Used by scripts/run_tests.sh and by CI.
# macOS only: leaks(1) ships with macOS, and ASan cannot find leaks there.
set -eu
. "$(dirname "$0")/common.sh"
cd "$ROOT"
mkdir -p build

command -v clang >/dev/null 2>&1 || { echo "clang not found"; exit 1; }
command -v leaks >/dev/null 2>&1 || { echo "leaks not found (it ships with macOS)"; exit 1; }

cargo build -p ultron-ffi

# Address and undefined-behaviour checks. -fno-sanitize-recover makes the
# first finding abort, so it cannot scroll past as a warning.
clang -std=c11 -Wall -Wextra -Werror -g \
  -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer \
  -I crates/ffi/include crates/ffi/tests/c/abi_test.c target/debug/libultron_ffi.a \
  -o build/abi_test_asan
ASAN_OPTIONS=halt_on_error=1:abort_on_error=1 ./build/abi_test_asan

# Leak check on a build without ASan, whose allocator would hide leaks from
# leaks(1). leaks exits non-zero if it finds any.
clang -std=c11 -Wall -Wextra -Werror -g \
  -I crates/ffi/include crates/ffi/tests/c/abi_test.c target/debug/libultron_ffi.a \
  -o build/abi_test_leaks
leaks --atExit -- ./build/abi_test_leaks
