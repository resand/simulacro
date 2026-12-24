#!/bin/sh
# Builds TestApp for the simulator and installs it on the booted one. Usage: TestApp/build.sh
set -e
cd "$(dirname "$0")"
APP=../.build/TestApp.app
rm -rf "$APP" && mkdir -p "$APP"
xcrun -sdk iphonesimulator swiftc -target arm64-apple-ios17.0-simulator -parse-as-library -Onone -g TestApp.swift -o "$APP/TestApp"
cp Info.plist "$APP/"
codesign -s - --force "$APP" >/dev/null 2>&1
xcrun simctl install booted "$APP"
echo "Installed: dev.renes.simulacro.testapp"
