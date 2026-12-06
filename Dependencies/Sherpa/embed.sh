#!/bin/bash
set -euo pipefail

release='v2.0.3'
archive="sherpa-onnx-${release}-osx-universal2-shared-no-tts-lib"
checksum='749acfadb36f044c5bb4fb11903a7fde2f8468cb3c183a05bb881326982d3af7'
cache="${MURR_DEPENDENCY_CACHE:-${SRCROOT}/.build/native-dependencies}"
mkdir -p "$cache"
if [[ ! -f "$cache/$archive.tar.bz2" ]]; then
    temporary="$(mktemp "$cache/$archive.XXXXXXXX")"
    trap 'rm -f "$temporary"' EXIT
    curl --fail --location --silent --show-error --retry 2 \
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/$release/$archive.tar.bz2" \
        --output "$temporary"
    printf '%s  %s\n' "$checksum" "$temporary" | shasum -a 256 -c -
    mv -f "$temporary" "$cache/$archive.tar.bz2"
    trap - EXIT
fi

bundle="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}"
temporary="$(mktemp -d "${DERIVED_FILE_DIR}/sherpa.XXXXXXXX")"
trap 'rm -rf "$temporary"' EXIT
printf '%s  %s\n' "$checksum" "$cache/$archive.tar.bz2" | shasum -a 256 -c -
tar -xjf "$cache/$archive.tar.bz2" -C "$temporary" \
    "$archive/lib/libsherpa-onnx-c-api.dylib" "$archive/lib/libonnxruntime.dylib"
mkdir -p "$bundle"

for library in libonnxruntime.dylib libsherpa-onnx-c-api.dylib; do
    cp -f "$temporary/$archive/lib/$library" "$bundle/$library"
    /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none "$bundle/$library"
done
