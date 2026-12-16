#!/bin/zsh
# Installs the pinned sherpa-onnx C API runtime (used by the X-ASR Chinese/English
# recognizer) into XueScribe.app/Contents/Resources/Runtime/sherpa.
set -euo pipefail
cd "${0:A:h}/.."
version="v2.0.1"
archive="sherpa-onnx-${version}-osx-arm64-shared-no-tts-lib.tar.bz2"
sha256="ac5594ad237db56ec4a6c4b3fc48700441b33a07bb71c235f35530a52a93f2e3"
destination="XueScribe.app/Contents/Resources/Runtime/sherpa"
staging="$(mktemp -d)"
trap 'rm -rf -- "$staging"' EXIT
curl -fsSL -o "$staging/$archive" "https://github.com/k2-fsa/sherpa-onnx/releases/download/${version}/${archive}"
actual="$(shasum -a 256 "$staging/$archive" | cut -d' ' -f1)"
if [[ "$actual" != "$sha256" ]]; then
    print -u2 "sherpa-onnx checksum mismatch: $actual"
    exit 1
fi
tar -xjf "$staging/$archive" -C "$staging"
mkdir -p "$destination/lib" "$destination/bin"
cp "$staging/${archive%.tar.bz2}/lib/libsherpa-onnx-c-api.dylib" "$staging/${archive%.tar.bz2}/lib/libonnxruntime.dylib" "$destination/lib/"
mkdir -p Dependencies/include/sherpa-onnx/c-api
curl -fsSL -o Dependencies/include/sherpa-onnx/c-api/c-api.h "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/${version}/sherpa-onnx/c-api/c-api.h"
print "Installed sherpa-onnx ${version} runtime into $destination"
