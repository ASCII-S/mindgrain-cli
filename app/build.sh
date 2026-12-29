#!/bin/sh
# 编译成独立的 Mindgrain.app，核心和 Node 都打包在内。只需要 Xcode 命令行工具和 Node。
# 加 --install 装到“应用程序”，加 --dmg 生成安装包。
set -eu
cd "$(dirname "$0")"
root=$(cd .. && pwd)
swift build -c release
app=build/Mindgrain.app
res="$app/Contents/Resources"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$res/core/skills/mindgrain-review"
cp "$(swift build -c release --show-bin-path)/Mindgrain" "$app/Contents/MacOS/"
cp -R "$root/src" "$root/templates" "$root/package.json" "$root/pnpm-lock.yaml" "$res/core/"
cp "$root/skills/mindgrain-review/SKILL.md" "$res/core/skills/mindgrain-review/"
(cd "$res/core" && pnpm install --prod --frozen-lockfile --prefer-offline --ignore-scripts --node-linker=hoisted --package-import-method=copy --silent)
[ -f build/Mindgrain.icns ] || { swift icon.swift build/Mindgrain.iconset && iconutil -c icns build/Mindgrain.iconset -o build/Mindgrain.icns; }
cp build/Mindgrain.icns "$res/"
node=$(node -p process.execPath)
arch=$(uname -m)
if lipo -archs "$node" | grep -q ' '; then lipo "$node" -thin "$arch" -output "$res/node"; else cp "$node" "$res/node"; fi
chmod 755 "$res/node"
cat > "$app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.mindgrain.app</string>
<key>CFBundleName</key><string>Mindgrain</string>
<key>CFBundleExecutable</key><string>Mindgrain</string>
<key>CFBundleIconFile</key><string>Mindgrain</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSDocumentsFolderUsageDescription</key><string>读取和写入你选择的知识库</string>
</dict></plist>
P
codesign --force --sign - "$res/node"
# 自检：只用包里的东西能启动核心
(cd / && env -i HOME="$HOME" "$OLDPWD/$res/node" "$OLDPWD/$res/core/src/cli.ts" --help > /dev/null)
# 没有开发者证书时，让系统按标识认这个应用，重新编译后不用重新授权
codesign --force --sign - -r='designated => identifier "dev.mindgrain.app"' "$app"
for a in "$@"; do case $a in
  --install)
    rm -rf /Applications/Mindgrain.app
    cp -R "$app" /Applications/
    echo "已安装到 /Applications/Mindgrain.app" ;;
  --dmg)
    rm -rf build/dmg && mkdir build/dmg
    cp -R "$app" build/dmg/ && ln -s /Applications build/dmg/Applications
    hdiutil create -quiet -ov -volname Mindgrain -srcfolder build/dmg -format UDZO build/Mindgrain.dmg
    rm -rf build/dmg
    echo "安装包：$(pwd)/build/Mindgrain.dmg" ;;
esac; done
