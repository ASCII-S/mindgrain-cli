#!/bin/sh
# 编译并打包成 Mindgrain.app，只需要 Xcode 命令行工具。加 --install 装到 ~/Applications。
set -eu
cd "$(dirname "$0")"
swift build -c release
app=build/Mindgrain.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/Mindgrain" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.mindgrain.app</string>
<key>CFBundleName</key><string>Mindgrain</string>
<key>CFBundleExecutable</key><string>Mindgrain</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSDocumentsFolderUsageDescription</key><string>读取你选择的知识库</string>
<key>MindgrainCLI</key><string>$(cd .. && pwd)/src/cli.ts</string>
</dict></plist>
P
codesign --force --sign - "$app"
if [ "${1:-}" = --install ]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Mindgrain.app
  cp -R "$app" ~/Applications/
  echo "已安装到 ~/Applications/Mindgrain.app"
fi
