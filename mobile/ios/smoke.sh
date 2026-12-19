#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
udid="$(xcrun simctl list -j devices available | python3 -c 'import json,sys
groups = json.load(sys.stdin)["devices"]
for key in sorted(groups, reverse=True):
    for d in groups[key]:
        if "iOS" in key and "iPhone" in d["name"]:
            print(d["udid"])
            sys.exit(0)
raise SystemExit("No available iPhone simulator")')"
xcrun simctl boot "$udid" || xcrun simctl bootstatus "$udid" -b
xcodebuild -quiet -project LumaCullMobile.xcodeproj -scheme LumaCullMobile -configuration Debug -destination "platform=iOS Simulator,id=$udid" -derivedDataPath build/sim build
xcrun simctl bootstatus "$udid" -b
xcrun simctl install "$udid" build/sim/Build/Products/Debug-iphonesimulator/LumaCullMobile.app
xcrun simctl launch "$udid" app.lumacull.mobile --acceptance
data="$(xcrun simctl get_app_container "$udid" app.lumacull.mobile data)"
for _ in {1..35}; do
  if test -f "$data/Documents/QA.ok"; then
    echo "Simulator: UI, 16 looks, JS/native transfer and file equality passed"
    xcrun simctl io "$udid" screenshot build/ios.png
    exit 0
  fi
  sleep 1
done
xcrun simctl io "$udid" screenshot build/ios.png || true
xcrun simctl spawn "$udid" log show --last 50s --predicate 'process == "LumaCullMobile"' | tail -20 || true
exit 1
