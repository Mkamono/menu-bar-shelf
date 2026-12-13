#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun swiftc -warnings-as-errors src/{ShelfPanel,ShelfLayout,MenuBarItems}.swift tests/PanelSmoke.swift -o .build/panel
.build/panel
