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
# Replacing a running executable breaks macOS's lookup of the client of the file picker.
executable="$app/Contents/MacOS/AI4Paper"
if [[ -f "$executable" ]] && /usr/sbin/lsof -a -t -c AI4Paper "$executable" >/dev/null; then
    printf '目标应用正在运行，未覆盖 %s。请按 ⌘Q 退出后重新安装。\n' "$app" >&2
    exit 1
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/AI4Paper" "$executable"
cp Resources/Info.plist "$app/Contents/"
if [[ "$config" == debug ]]; then
    plutil -replace CFBundleIdentifier -string com.lljjcc426.AI4Paper.debug "$app/Contents/Info.plist"
fi
cp Resources/{Example.pdf,Example.json,Article.html,Answer.html,AnswerVisuals.js,katex.min.js,KaTeX-LICENSE.txt,markdown-it.min.js,markdown-it-LICENSE.txt,AppIcon.icns,Mark.png} "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "$app"
