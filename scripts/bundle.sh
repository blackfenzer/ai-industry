#!/bin/sh
# Builds build/AI Industry.app (ad-hoc signed) and build/AI-Industry-<version>-macos-arm64.zip.
set -eu
cd "$(dirname "$0")/.."
version=$(cat VERSION)
swift build -c release --arch arm64
bin="$(swift build -c release --arch arm64 --show-bin-path)/AIIndustry"

app="build/AI Industry.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/AIIndustry"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>AIIndustry</string>
  <key>CFBundleIdentifier</key><string>dev.blackfenzer.aiindustry</string>
  <key>CFBundleName</key><string>AI Industry</string>
  <key>CFBundleDisplayName</key><string>AI Industry</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"

zip="build/AI-Industry-$version-macos-arm64.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
echo "$zip"
