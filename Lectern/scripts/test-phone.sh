#!/bin/bash
# Tap through the iPhone app in a simulator. Local only, like test-app.sh.
#
# Pass a simulator's UDID to choose one, an iPad included; the default is the
# first iPhone of the newest installed iOS. Build products are shared with
# build-ios.sh. The test starts Lectern afresh, so this refuses while Lectern is
# open in that simulator.
set -euo pipefail
cd "$(dirname "$0")/.."

device="${1:-$(xcrun simctl list devices available --json | python3 -c '
import json, re, sys
found = [([int(n) for n in re.findall(r"\d+", runtime)], device["udid"])
         for runtime, devices in json.load(sys.stdin)["devices"].items() if ".iOS-" in runtime
         for device in devices if device["name"].startswith("iPhone")]
print(max(found, key=lambda item: item[0])[1] if found else "")')}"
if [ -z "$device" ]; then
  echo "error: No iPhone simulator is installed. Add one in Xcode > Settings > Components." >&2
  exit 1
fi

require_closed_app() {
  local jobs
  if [[ "$(xcrun simctl list devices)" == *"($device) (Shutdown)"* ]]; then
    return   # nothing can be running in it
  fi
  if ! jobs="$(xcrun simctl spawn "$device" launchctl list)"; then
    echo "error: Could not check whether Lectern is running in simulator $device; the phone test was not started." >&2
    exit 1
  fi
  if [[ "$jobs" == *"UIKitApplication:com.lectern.app["* ]]; then
    echo "error: Lectern is running in simulator $device. Finish your work and close it before running the phone test; no process was stopped." >&2
    exit 1
  fi
}

arguments=(-project Lectern.xcodeproj -scheme LecternPhoneTests -configuration Debug
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath .build-xcode-ios
  CODE_SIGN_IDENTITY=- CODE_SIGN_ENTITLEMENTS=App/Lectern-iOS-Sim.entitlements)
require_closed_app
bash scripts/generate-project.sh
xcodebuild build-for-testing "${arguments[@]}"
# Again after the build, which leaves time to open the app.
require_closed_app
xcodebuild test-without-building "${arguments[@]}"
