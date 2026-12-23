#!/bin/zsh
# Compiles SwaTex, which typesets the formulas in answers, into .build/swatex. The app and
# the tests link the result, so the half minute this takes is only spent once per compiler.
set -euo pipefail
cd "${0:A:h}/.."
version="0.6.0"
commit="153738a2bcdcb62450ead9ab292989e3de0a449f"
source="Dependencies/SwaTex"
if [[ "$(cat "$source/COMMIT" 2>/dev/null)" != "$commit" ]]; then
    staging="$(mktemp -d)"
    trap 'rm -rf -- "$staging"' EXIT
    git -c advice.detachedHead=false clone -q --depth 1 --branch "$version" --filter=blob:none --sparse https://github.com/PhraseHQ/SwaTex "$staging/SwaTex"
    actual="$(git -C "$staging/SwaTex" rev-parse HEAD)"
    if [[ "$actual" != "$commit" ]]; then
        print -u2 "SwaTex ${version} is not the pinned commit: $actual"
        exit 1
    fi
    git -C "$staging/SwaTex" sparse-checkout set Sources/SwaTex Sources/SwaTexRender
    mkdir -p "$source"
    cp -R "$staging/SwaTex/Sources/." "$staging/SwaTex/LICENSE" "$staging/SwaTex/THIRD_PARTY_NOTICES.md" "$source/"
    print "$commit" > "$source/COMMIT"
fi
output=".build/swatex"
built="$commit $(swiftc --version 2>/dev/null | head -1)"
if [[ "$(cat "$output/BUILT" 2>/dev/null)" != "$built" ]]; then
    mkdir -p "$output"
    # The Swift package manager would generate this; the fonts are copied next to the app's other resources.
    print 'import Foundation\nextension Bundle { static let module = Bundle.main }' > "$output/Bundle.swift"
    swiftc -parse-as-library -swift-version 6 -O -wmo -suppress-warnings -target arm64-apple-macos15.0 -module-cache-path .build/module-cache \
        -module-name SwaTex -emit-library -static -emit-module -emit-module-path "$output/SwaTex.swiftmodule" -o "$output/libSwaTex.a" \
        "$source"/SwaTex/**/*.swift "$source"/SwaTexRender/{DisplayListRenderer,KaTeXFontProvider}.swift "$output/Bundle.swift"
    print "$built" > "$output/BUILT"
fi
