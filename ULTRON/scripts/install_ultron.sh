#!/bin/sh
# Mac-side installation for iPhone development: checks the machine,
# installs project dependencies, builds everything, runs every test gate
# and verifies the result. Then prints the Xcode steps that put ULTRON on
# the iPhone inside the Jarvis app (those need Xcode and your Apple ID).
set -eu
. "$(dirname "$0")/common.sh"
S="$ROOT/scripts"

"$S/install_dependencies.sh"
"$S/check_environment.sh"
"$S/build_release.sh"
"$S/run_tests.sh"
"$S/verify_installation.sh"

cat <<'TXT'

ULTRON is built and verified on this Mac. To put it on your iPhone:
  1. Install Xcode from the App Store and open the Jarvis project.
  2. File > Add Package Dependencies > Add Local... > choose ios/UltronKit.
  3. Add UltronKit to the Jarvis app target (and the broadcast extension
     only if it needs it).
  4. Signing & Capabilities: your team, App Groups (group.com.myjarvis.app)
     on the app and the broadcast extension, Keychain Sharing not needed.
  5. On the iPhone: Settings > Privacy & Security > Developer Mode > On
     (iOS asks to restart).
  6. Connect the iPhone, select it as the run destination, press Run.
See README.md, "Install on iPhone", for details and troubleshooting.
TXT
