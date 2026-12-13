#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc src/ShelfSettings.swift src/MenuBarItems.swift src/MenuBarVisibility.swift src/MenuBarInteraction.swift tests/main.swift -o .build/tests
.build/tests
