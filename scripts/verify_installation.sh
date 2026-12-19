#!/bin/sh
# Checks a finished installation: artifacts present and well-formed, the
# Python harness loads the release library, and an end-to-end smoke test
# (owner token -> kernel -> tool, replay refused, chess mate in 5).
set -u
. "$(dirname "$0")/common.sh"
cd "$ROOT"
failed=0
check() { # check DESCRIPTION COMMAND...
  d=$1; shift
  if "$@" >/dev/null 2>&1; then printf '  PASS  %s\n' "$d"; else printf '  FAIL  %s\n' "$d"; failed=1; fi
}
XCF=ios/UltronKit/UltronFFI.xcframework

check "release library target/release/libultron_ffi.dylib" test -f target/release/libultron_ffi.dylib
check "XCFramework Info.plist is valid" plutil -lint "$XCF/Info.plist"
for slice in ios-arm64 ios-arm64-simulator macos-arm64; do
  check "slice $slice: arm64 static library" sh -c "lipo -info '$XCF/$slice/libultron_ffi.a' | grep -q arm64"
  check "slice $slice: header" test -f "$XCF/$slice/Headers/ultron.h"
done
check "Python harness installed in .venv" "$VENV/bin/python" -c 'import ultron_harness'

printf '  ....  smoke test: '
if ULTRON_KERNEL_LIB="$ROOT/target/release/libultron_ffi.dylib" "$VENV/bin/python" - <<'PY'
import tempfile, time
from pathlib import Path
from ultron_harness import (ExecuteRequest, IssueRequest, Kernel, KernelConfig, chess_solve,
                            generate_seed, issue_token, parse_action, public_key)

seed = generate_seed()
now = int(time.time())
with tempfile.TemporaryDirectory() as d:
    root = str(Path(d).resolve())
    read = parse_action({"kind": "file_read", "path": root + "/hello.txt"})
    Path(root, "hello.txt").write_text("hello from ULTRON")
    cfg = KernelConfig(workspace_roots=[root], trusted_owner_keys=[public_key(seed).hex()], builtin_file_tools=True)
    with Kernel(cfg) as k:
        tok = issue_token(seed, IssueRequest(subject="jarvis", tool="files.read", action=read, ceiling="T0",
                                             not_before=now, expires_at=now + 60))
        req = ExecuteRequest(subject="jarvis", tool="files.read", action=read, token=tok)
        assert k.execute(req).output == b"hello from ULTRON"
        assert k.execute(req).reason == "token_already_used"
r = chess_solve("8/8/8/8/8/8/1k6/3K3R w - - 0 1", max_moves=5)
assert r["outcome"] == "mate" and r["moves"] == 5, r
print("ok (" + " ".join(r["line_san"]) + ")")
PY
then printf '  PASS  end-to-end smoke test\n'
else printf '  FAIL  end-to-end smoke test\n'; failed=1; fi

if [ "$failed" -eq 0 ]; then echo "Installation verified."; else echo "Installation has problems (see FAIL above)."; fi
exit "$failed"
