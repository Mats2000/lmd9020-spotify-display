#!/bin/sh
# Redraws rest.bin from Show Control's drawing code (run tools/showcontrol/build.sh once first),
# then tests that the bridge's side reads it. Needed only when a loop or page changes.
set -e
cd "$(dirname "$0")"
APP=../../tools/showcontrol
OUT=../.pio/rest
mkdir -p "$OUT"
SOURCES=$(cd "$APP" && ls *.swift | grep -v '^main.swift$')
(cd "$APP" && xcrun swiftc -O -swift-version 5 -import-objc-header DemoBridge.h $SOURCES ../../panel-bridge/rest/main.swift \
    build/obj/*.o -lc++ -o ../../panel-bridge/.pio/rest/draw)
"$OUT/draw" . "$OUT"
xcrun clang++ -std=c++17 -O2 -Wall -I../src test.cpp -o "$OUT/test"
"$OUT/test" rest.bin "$OUT"
