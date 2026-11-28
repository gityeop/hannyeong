#!/usr/bin/env bash
# Types into a game-style chat box (NSTextInputClient, no accessibility text field) with the
# installed Hannyeong: automatic language, ⌥⌫/⌘⌫ emulation and right ⌘ on committed text.
# Pass --plain to run the same box without the games category (baseline).
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$TASK_ROOT"
category='<key>LSApplicationCategoryType</key><string>public.app-category.role-playing-games</string>'
name=GameChatQA
args=()
if [[ "${1:-}" == "--plain" ]]; then category=""; name=PlainChatQA; args=("${2:-안녕 hello }"); fi
TASK_APP="$TASK_ROOT/.build/marked-text-host-qa/$name.app"
mkdir -p "$TASK_APP/Contents/MacOS"
cat > "$TASK_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.yeop.Hannyeong$name</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
$category
</dict></plist>
PLIST
xcrun swiftc Tests/NativeSession/MarkedTextHostQA.swift -o "$TASK_APP/Contents/MacOS/$name"
"$TASK_APP/Contents/MacOS/$name" ${args[@]+"${args[@]}"}
