#!/bin/bash
# Builds, installs and launches in the simulator with the given launch
# arguments, records a few seconds and writes a contact sheet of frames.
# Usage: Tools/sim-record.sh <name> <seconds> <start> <fps> [launch args...]
set -euo pipefail
cd "$(dirname "$0")/.."
SIM=${SIM:-B5294E07-54E5-4B97-AE3E-9B80F315134B}
NAME=$1; SECONDS_TO_RECORD=$2; START=$3; FPS=$4; shift 4
mkdir -p build/shots
xcrun simctl terminate "$SIM" com.earchibald.poddice >/dev/null 2>&1 || true
xcrun simctl install "$SIM" build/Build/Products/Debug-iphonesimulator/PodDice.app
rm -f "build/shots/$NAME.mp4"
xcrun simctl io "$SIM" recordVideo --codec h264 --force "build/shots/$NAME.mp4" >/dev/null 2>&1 &
REC=$!
sleep 1
xcrun simctl launch "$SIM" com.earchibald.poddice "$@" >/dev/null
sleep "$SECONDS_TO_RECORD"
xcrun simctl io "$SIM" screenshot "build/shots/$NAME-end.png" >/dev/null 2>&1
kill -INT $REC; wait $REC 2>/dev/null || true
ffmpeg -loglevel error -y -ss "$START" -i "build/shots/$NAME.mp4" -vf "fps=$FPS,crop=iw:ih*0.56:0:ih*0.20,scale=300:-1,tile=6x2" -frames:v 1 "build/shots/$NAME-sheet.png"
echo "build/shots/$NAME-sheet.png"
