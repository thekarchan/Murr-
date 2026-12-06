#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

build="$PWD/.build/property-tests"
packages="$PWD/.build/dependencies"
whisper="$packages/artifacts/whisperbridge/whisper/whisper.xcframework/macos-arm64_x86_64"
testing="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/Library/Frameworks"
swift_bin="$(dirname "$(xcrun --find swiftc)")"
if [[ ! -d "$whisper/whisper.framework" ]]; then
    xcodebuild -resolvePackageDependencies -project Murr.xcodeproj -scheme Murr -clonedSourcePackagesDirPath "$packages"
fi
mkdir -p "$build"

sources=()
while IFS= read -r -d '' path; do
    sources+=("$path")
done < <(find Murr -name '*.swift' ! -name MurrApp.swift -print0)

xcrun --sdk macosx clang -c -O2 Murr/Core/Audio/AudioRing.c -o "$build/AudioRing.o"
xcrun --sdk macosx clang -c -O2 Murr/Core/Speech/Native/SenseVoiceBridge.c -o "$build/SenseVoiceBridge.o"
xcrun --sdk macosx swiftc -swift-version 6 -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature InferIsolatedConformances \
    -parse-as-library -O -whole-module-optimization -import-objc-header Murr/Resources/Murr-Bridging-Header.h \
    -load-plugin-library "$swift_bin/../lib/swift/host/plugins/testing/libTestingMacros.dylib" \
    -F "$testing" -F "$whisper" -Xlinker -rpath -Xlinker "$testing" -Xlinker -rpath -Xlinker "$whisper" \
    -framework Testing -framework whisper -lsqlite3 \
    "${sources[@]}" Tests/*.swift "$build/AudioRing.o" "$build/SenseVoiceBridge.o" -o "$build/MurrProperties"
exec "$build/MurrProperties" "$@"
