#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$project_dir/.build"
/usr/bin/xcrun swiftc -swift-version 6 -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" \
    "$project_dir/Sources/ClipboardWriter.swift" \
    "$project_dir/Sources/CaptureService.swift" \
    "$project_dir/Sources/RegionSelector.swift" \
    "$project_dir/Sources/SelectionEscapeKey.swift" \
    "$project_dir/Sources/CopyController.swift" \
    "$project_dir/Sources/InstanceLock.swift" \
    "$project_dir/Sources/CaptureDiagnostics.swift" \
    "$project_dir/Tests/CoreSmokeTests.swift" \
    -framework AppKit -framework Carbon -framework ScreenCaptureKit -framework Vision -framework Security \
    -o "$project_dir/.build/CoreSmokeTests"
"$project_dir/.build/CoreSmokeTests"
python3 "$project_dir/Tests/ToolingTests.py"
