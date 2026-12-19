#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${CONFIG:-release}"
app="${1:-$PWD/dist/AI4Paper.app}"
swift build -c "$config"
bin="$(swift build -c "$config" --show-bin-path)"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/AI4Paper" "$app/Contents/MacOS/AI4Paper"
cp Resources/Info.plist "$app/Contents/"
cp Resources/{Example.pdf,Example.json,AppIcon.icns,Mark.png} "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "$app"
