#!/bin/sh
# Builds the library Simulacro injects into simulator apps. Usage: Injected/build.sh
set -e
cd "$(dirname "$0")"
OUT=../.build/SimulacroInjected.dylib
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
# One Swift file (Reflect.swift): reading what a SwiftUI `AnyView` wraps needs Swift's reflection. Its runtime is part
# of iOS, so the library still loads into an app with no Swift of its own.
TOOLCHAIN=$(dirname "$(dirname "$(xcrun -f swiftc)")")
# Both: an app with a dependency that has no arm64 for the simulator runs as an Intel one, and there a library without
# its architecture is left out in silence.
slice() {
  xcrun -sdk iphonesimulator swiftc -target "$1-apple-ios17.0-simulator" -parse-as-library -O -emit-object \
    -module-name SimulacroReflect Reflect.swift -o "../.build/SimulacroReflect-$1.o"
  xcrun clang -dynamiclib -arch "$1" -target "$1-apple-ios17.0-simulator" -isysroot "$SDK" -fobjc-arc -O2 \
    -Wno-deprecated-declarations -Wno-objc-protocol-method-implementation \
    -framework AVFoundation -framework VideoToolbox -framework UIKit -framework Vision -framework CoreImage -framework CoreMedia \
    -framework CoreVideo -framework CoreGraphics -framework QuartzCore -framework Accelerate -framework Foundation -framework WebKit -framework OSLog -framework Security \
    -Wl,-U,_ccgcm_init -Wl,-U,_ccchacha20poly1305_init \
    -Wl,-sectcreate,__TEXT,__smc_webjs,Web.js \
    Camera.m Movie.m Network.m ImagePicker.m Web.m SessionLog.m SystemLog.m Appearance.m Inspector.m Agent.m WebSocket.m Recorder.m Touch.m Runtime.m Events.m Keys.m Memory.m Hangs.m \
    Flutter/Flutter.m Flutter/Dart.m Flutter/Widgets.m Flutter/Alive.m Flutter/Typing.m Flutter/Sockets.m \
    "../.build/SimulacroReflect-$1.o" -L "$SDK/usr/lib/swift" -L "$TOOLCHAIN/lib/swift/iphonesimulator" -o "$OUT.$1"
}
slice arm64 &
ARM=$!
slice x86_64
wait $ARM
lipo -create "$OUT.arm64" "$OUT.x86_64" -output "$OUT"
rm -f "$OUT.arm64" "$OUT.x86_64"
codesign -s - --force "$OUT" 2>/dev/null
echo "$(cd ../.build && pwd)/SimulacroInjected.dylib"
