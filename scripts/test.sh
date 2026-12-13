#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc src/ShelfLayout.swift src/MenuBarItems.swift src/MenuBarInteraction.swift tests/main.swift -o .build/tests
.build/tests
