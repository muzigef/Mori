#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="$project_dir/.build/RegionInteractionTests.app"
mkdir -p "$app_dir/Contents/MacOS"
/usr/bin/xcrun swiftc -swift-version 6 -O -warnings-as-errors -target "$(uname -m)-apple-macosx14.0" \
    "$project_dir/Sources/ClipboardWriter.swift" \
    "$project_dir/Sources/RegionSelector.swift" \
    "$project_dir/Sources/SelectionEscapeKey.swift" \
    "$project_dir/Tests/RegionInteractionTests.swift" \
    -framework AppKit -framework Carbon -o "$app_dir/Contents/MacOS/RegionInteractionTests"
python3 - "$app_dir" <<'PY'
from pathlib import Path
import plistlib
import subprocess
import sys
app = Path(sys.argv[1])
(app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': 'local.Mori.RegionInteractionTests',
    'CFBundleName': 'Mori Region Tests',
    'CFBundleExecutable': 'RegionInteractionTests',
    'CFBundlePackageType': 'APPL',
    'LSUIElement': True,
    'NSHighResolutionCapable': True,
}))
output = app.parent / 'region-tests.log'
errors = app.parent / 'region-tests-errors.log'
output.write_text('')
errors.write_text('')
# LaunchServices gives the fixture the same activation lifecycle as a real app.
subprocess.run(['/usr/bin/open', '-n', '-W', '--stdout', str(output), '--stderr', str(errors), str(app)], check=True, timeout=45)
print(output.read_text(), end='')
if errors.read_text():
    print(errors.read_text(), file=sys.stderr, end='')
if 'PASS: region interaction suite' not in output.read_text():
    raise SystemExit(1)
PY
