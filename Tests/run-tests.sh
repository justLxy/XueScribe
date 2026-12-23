#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
Scripts/build-swatex.sh
mkdir -p .build/tests/Fonts
cp Dependencies/SwaTex/SwaTexRender/Resources/Fonts/* .build/tests/Fonts/
sources=(Sources/*.swift)
sources=(${sources:#Sources/App.swift})
sources=(${sources:#Sources/LocalSecrets.swift})
swiftc -swift-version 5 -module-cache-path .build/module-cache -I .build/swatex -L .build/swatex -lSwaTex $sources Tests/MeetingScenarios.swift Tests/main.swift -framework NaturalLanguage -o .build/tests/segmentation
.build/tests/segmentation
