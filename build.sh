#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
app="$PWD/XueScribe.app"
legacy_app="$PWD/LumaCaption.app"
if [[ ! -d "$app" && -d "$legacy_app" ]]; then
    mv "$legacy_app" "$app"
fi
if [[ ! -d "$app/Contents/Resources/Runtime" ]]; then
    print -u2 "Missing bundled runtime: $app/Contents/Resources/Runtime"
    exit 1
fi
runtime="$app/Contents/Resources/Runtime"
if [[ ! -f "$runtime/sherpa/lib/libsherpa-onnx-c-api.dylib" || ! -f Dependencies/include/sherpa-onnx/c-api/c-api.h ]]; then
    Scripts/fetch-sherpa-runtime.sh
fi
mkdir -p "$app/Contents/MacOS"
clang++ -O2 -std=c++17 Bridge/asr_bridge.cpp -I Dependencies/include -L "$runtime/nemo/lib" -lnemo_speech_asr_c -Wl,-rpath,@executable_path/../lib -o "$runtime/nemo/bin/asr-bridge"
mkdir -p "$runtime/sherpa/bin"
clang++ -O2 -std=c++17 Bridge/xasr_bridge.cpp -I Dependencies/include -L "$runtime/sherpa/lib" -lsherpa-onnx-c-api -Wl,-rpath,@executable_path/../lib -o "$runtime/sherpa/bin/xasr-bridge"
rm -f "$app/Contents/MacOS/LumaCaption"
Scripts/build-swatex.sh
swift_sources=(Sources/*.swift)
swift_sources=(${swift_sources:#Sources/LocalSecrets.swift})
swiftc -swift-version 5 -O -wmo -target arm64-apple-macos15.0 -I .build/swatex -L .build/swatex -lSwaTex $swift_sources -o "$app/Contents/MacOS/XueScribe" -framework SwiftUI -framework AppKit -framework AVFoundation -framework ScreenCaptureKit -framework Carbon -framework NaturalLanguage
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Resources/NOTICE.txt "$app/Contents/Resources/NOTICE.txt"
mkdir -p "$app/Contents/Resources/Licenses"
cp Resources/Licenses/*.txt "$app/Contents/Resources/Licenses/"
mkdir -p "$app/Contents/Resources/Fonts"
cp Dependencies/SwaTex/SwaTexRender/Resources/Fonts/* "$app/Contents/Resources/Fonts/"
# Models are downloaded and SHA-256 verified on first use. Never ship stale or
# accidentally licensed model binaries inside the application bundle.
bundled_models="$app/Contents/Resources/Models"
if [[ -d "$bundled_models" ]]; then
    rm -rf -- "$bundled_models"
fi
codesign --force --deep --sign - "$app"
# Ad-hoc signatures otherwise pin privacy grants (Screen Recording, Microphone) to this
# exact build's hash, so every rebuild would silently lose them. Requiring only the
# bundle identifier keeps a grant across rebuilds of this local app.
bundle_id=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$app/Contents/Info.plist")
codesign --force --sign - -r="designated => identifier \"$bundle_id\"" "$app"
codesign --verify --deep --strict "$app"
print "Built: $app"
