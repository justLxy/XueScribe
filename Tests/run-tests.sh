#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p .build/tests
sources=(Sources/*.swift)
sources=(${sources:#Sources/App.swift})
sources=(${sources:#Sources/LocalSecrets.swift})
swiftc -swift-version 5 -module-cache-path .build/module-cache $sources Tests/MeetingScenarios.swift Tests/main.swift -framework NaturalLanguage -o .build/tests/segmentation
.build/tests/segmentation
