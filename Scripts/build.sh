#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${CONFIG:-release}"
app="${1:-$PWD/dist/AI4Paper.app}"
# Swift Build on standalone Command Line Tools can stamp the deployment
# target as the SDK. AppKit uses the linked SDK to choose its control style.
minimum="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
swift build -c "$config" -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum" -Xlinker "$(xcrun --sdk macosx --show-sdk-version)"
bin="$(swift build -c "$config" --show-bin-path)"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/AI4Paper" "$app/Contents/MacOS/AI4Paper"
cp Resources/Info.plist "$app/Contents/"
if [[ "$config" == debug ]]; then
    plutil -replace CFBundleIdentifier -string com.lljjcc426.AI4Paper.debug "$app/Contents/Info.plist"
fi
cp Resources/{Example.pdf,Example.json,Article.html,Answer.html,katex.min.js,KaTeX-LICENSE.txt,markdown-it.min.js,markdown-it-LICENSE.txt,AppIcon.icns,Mark.png} "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "$app"
