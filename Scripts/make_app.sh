#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/StableGitHub.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/StableGitHub "$APP/Contents/MacOS/StableGitHub"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.yuli.stablegithub</string>
    <key>CFBundleName</key>
    <string>StableGitHub</string>
    <key>CFBundleDisplayName</key>
    <string>StableGitHub</string>
    <key>CFBundleExecutable</key>
    <string>StableGitHub</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>StableGitHub 通过本机回环代理优化 GitHub 连接，不访问局域网内其他设备。</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "完成: $APP"

if [ "${1:-}" = "--install" ]; then
    pkill -x StableGitHub 2>/dev/null || true
    sleep 1
    rm -rf /Applications/StableGitHub.app
    cp -R "$APP" /Applications/
    codesign --force --sign - /Applications/StableGitHub.app
    open /Applications/StableGitHub.app
    echo "已安装并启动: /Applications/StableGitHub.app"
fi