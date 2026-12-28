#!/bin/bash
# Builds build/Passage.app, with the Xray core and site lists inside
# VERSION and BUILD set the version numbers. UNIVERSAL=1 builds for both Apple silicon and Intel.
set -euo pipefail
cd "$(dirname "$0")/.."
version=${VERSION:-0.1.0}
number=${BUILD:-1}
flags=(-c release)
if [ "${UNIVERSAL:-}" = 1 ]; then flags+=(--arch arm64 --arch x86_64); fi
./scripts/fetch-core.sh
swift build "${flags[@]}" --product Passage
app=build/Passage.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build "${flags[@]}" --show-bin-path)/Passage" "$app/Contents/MacOS/Passage"
ditto .build/core "$app/Contents/Resources/bin"
cp -R licenses "$app/Contents/Resources/licenses"
swift scripts/icon.swift build/Passage.iconset
iconutil -c icns build/Passage.iconset -o "$app/Contents/Resources/Passage.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.mico.passage</string>
<key>CFBundleName</key><string>Passage</string>
<key>CFBundleExecutable</key><string>Passage</string>
<key>CFBundleIconFile</key><string>Passage</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$number</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<!-- Some providers only offer plain http subscription addresses. -->
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "Built $app"
