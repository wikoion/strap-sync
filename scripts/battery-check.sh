#!/usr/bin/env bash
# The Simulator check of the low-battery warning: plays controlled 2A19 readings through the app's own strap-event
# handler (App/WhoopSync/Support/BatteryCheck.swift) with notifications allowed, then denied, each in a new Simulator
# that's deleted afterwards, and checks the stale-sync notice still reschedules and clears. Nothing touches a phone.
set -euo pipefail
cd "$(dirname "$0")/battery-check"
unset CC CXX
xcodegen generate --quiet
SDK=$(xcrun --sdk iphonesimulator --show-sdk-version | cut -d. -f1)
RUNTIME=$(xcrun simctl list runtimes available | grep -E "^iOS $SDK\." | tail -1 | sed -E 's/.* - (com\.apple[^ ]+).*/\1/')
UDID=""
cleanup() { [ -n "$UDID" ] && { xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true; xcrun simctl delete "$UDID"; }; UDID=""; }
trap cleanup EXIT
# One at a time, each with its notification prompt unanswered.
for test in testWarningsWithPermission testNoWarningWithoutPermission; do
  UDID=$(xcrun simctl create "strapsync-battery-check" "iPhone 16 Pro" "$RUNTIME")
  xcodebuild test -project BatteryCheck.xcodeproj -scheme BatteryCheck -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath ../../build/BatteryCheck -only-testing:"BatteryCheckUITests/BatteryCheckUITests/$test" 2>&1 \
    | grep -E "BATTERYCHECK|error:|\*\* TEST"
  cleanup
done
