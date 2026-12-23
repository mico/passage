#!/bin/bash
# Builds build/Passage.app
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Passage
app=build/Passage.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Passage" "$app/Contents/MacOS/Passage"
swift scripts/icon.swift build/Passage.iconset
iconutil -c icns build/Passage.iconset -o "$app/Contents/Resources/Passage.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.mico.passage</string>
<key>CFBundleName</key><string>Passage</string>
<key>CFBundleExecutable</key><string>Passage</string>
<key>CFBundleIconFile</key><string>Passage</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<!-- Some providers only offer plain http subscription addresses. -->
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "Built $app"
