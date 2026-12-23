#!/bin/sh
# Starts Alfred's hand, the helper that taps for him, on an iPhone connected to this Mac. It runs until Control-C.
# usage: sh tools/hand.sh [DEVICE_ID]     In the folder with Jarvis.xcodeproj, signing on, Alfred already installed.
# Each start makes a new secret key and gives it to Alfred and to the helper; it is never shown. Xcode writes it into its test
# report, so that report lies in a temporary folder and is deleted at the end.
set -u
cd "$(dirname "$0")/.." || exit 1
[ -d Jarvis.xcodeproj ] || { echo "Jarvis.xcodeproj is missing in $(pwd)"; exit 2; }
APP=$(sed -n 's/^ *PRODUCT_BUNDLE_IDENTIFIER: *\(.*\)\.hand *$/\1/p' project.yml | head -1)
[ -n "$APP" ] || { echo "project.yml names no helper"; exit 2; }
W=$(mktemp -d "${TMPDIR:-/tmp}/alfred-hand.XXXXXX") || exit 1
trap 'rm -rf "${W:?}"' EXIT
trap 'exit 130' INT TERM

DEVICE=${1:-}
if [ -z "$DEVICE" ]; then
  xcrun devicectl list devices --json-output "$W/devices.json" >/dev/null 2>&1
  DEVICE=$(python3 -I - "$W/devices.json" <<'PY'
import json, sys
try: found = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception: found = []
ids = [d["hardwareProperties"]["udid"] for d in found
       if d.get("hardwareProperties", {}).get("deviceType") == "iPhone"
       and d["hardwareProperties"].get("reality") != "simulated"   # Xcode lists its simulated iPhones too
       and d.get("connectionProperties", {}).get("tunnelState") != "unavailable"]
print(ids[0] if len(ids) == 1 else "")
PY
)
  [ -n "$DEVICE" ] || { echo "Connect one iPhone with the cable and unlock it, or name its ID."; exit 3; }
fi

echo "Building the helper..."
xcodebuild -project Jarvis.xcodeproj -scheme AlfredHand -destination "id=$DEVICE" -derivedDataPath build/hand -allowProvisioningUpdates \
  build-for-testing > "$W/build.log" 2>&1 || { grep -E "error:|TEST BUILD" "$W/build.log" | sort -u | head -20; exit 4; }
RUN=$(ls -t build/hand/Build/Products/*AlfredHand*.xctestrun 2>/dev/null | head -1)
[ -n "$RUN" ] || { echo "The build left no test file."; exit 4; }

KEY=$(openssl rand -hex 32) || exit 1
DEVICECTL_CHILD_ALFRED_HAND_KEY=$KEY xcrun devicectl device process launch --terminate-existing --device "$DEVICE" "$APP" > "$W/launch.log" 2>&1 \
  || { echo "Alfred could not be started. Is he installed, and is the iPhone unlocked?"; exit 5; }
echo "Alfred has the new key. The helper starts now; the iPhone may ask for its passcode once."
echo "It works while this window is open. Control-C ends it."
TEST_RUNNER_ALFRED_HAND_KEY=$KEY caffeinate -i xcodebuild test-without-building -xctestrun "$RUN" -destination "id=$DEVICE" \
  -derivedDataPath "$W/dd" -resultBundlePath "$W/result.xcresult" 2>&1 \
  | grep --line-buffered -E "ALFRED HAND READY|error:|TEST EXECUTE"
