#!/bin/bash
# Builds a signed Release build and installs and launches it on the iPhone.
# The phone must be unlocked. Usage: Tools/install-device.sh [device-udid]
set -euo pipefail
cd "$(dirname "$0")/.."
DEVICE=${1:-00008140-001208E90C8B001C}
xcodegen generate >/dev/null
xcodebuild -project PodDice.xcodeproj -scheme PodDice -destination 'generic/platform=iOS' \
  -derivedDataPath build -configuration Release -allowProvisioningUpdates build \
  | grep -E "error:|BUILD" || true
xcrun devicectl device install app --device "$DEVICE" build/Build/Products/Release-iphoneos/PodDice.app
xcrun devicectl device process launch --device "$DEVICE" com.earchibald.poddice
