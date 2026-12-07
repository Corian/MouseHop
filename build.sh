#!/bin/bash
# Builds MouseHop.app for this Mac's chip (Apple Silicon or Intel).
# Needs Xcode or the Command Line Tools:  xcode-select --install
# For a universal build (arm64 + x86_64) run:  bash build.sh --universal
# (requires full Xcode; the Command Line Tools alone lack some x86_64 Swift libraries)
set -euo pipefail
cd "$(dirname "$0")"

APP="MouseHop.app"
ARCH="$(uname -m)"          # arm64 or x86_64
MIN_OS="12"

rm -rf build "$APP"
mkdir -p build "$APP/Contents/MacOS"

if [[ "${1:-}" == "--universal" ]]; then
    swiftc -O -target "arm64-apple-macos$MIN_OS"  -o build/MouseHop-arm64  main.swift
    swiftc -O -target "x86_64-apple-macos$MIN_OS" -o build/MouseHop-x86_64 main.swift
    lipo -create build/MouseHop-arm64 build/MouseHop-x86_64 -output "$APP/Contents/MacOS/MouseHop"
else
    swiftc -O -target "$ARCH-apple-macos$MIN_OS" -o "$APP/Contents/MacOS/MouseHop" main.swift
fi

cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"     # ad-hoc signature so macOS will run it locally
rm -rf build

echo "Built $APP"
echo "Install:  mv $APP /Applications/ && open /Applications/$APP"
