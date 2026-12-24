#!/bin/bash
# Builds build/Passage.dmg from build/Passage.app. Run build-app.sh first.
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
chmod 755 "$stage"
ditto build/Passage.app "$stage/Passage.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname Passage -srcfolder "$stage" -fs HFS+ -format UDZO -ov build/Passage.dmg
echo "Built build/Passage.dmg"
