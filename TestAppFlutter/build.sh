#!/bin/sh
# Builds the Flutter test app for the simulator and installs it on the booted one. Usage: TestAppFlutter/build.sh
set -e
cd "$(dirname "$0")"
[ -d ios ] || flutter create --platforms=ios --org dev.renes.simulacro --project-name testapp_flutter . >/dev/null
flutter build ios --simulator --debug
xcrun simctl install booted build/ios/iphonesimulator/Runner.app
echo "Installed: dev.renes.simulacro.testappFlutter"
