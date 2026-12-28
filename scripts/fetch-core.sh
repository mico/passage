#!/bin/bash
# Downloads the Xray core and the site lists into .build/core, laid out like v2rayN's bin folder.
# UNIVERSAL=1 fetches Xray for both Apple silicon and Intel.
set -euo pipefail
cd "$(dirname "$0")/.."

# To update Xray, change the version and both checksums. The .dgst files on its release page list them.
version=v26.12.22
arm64=c3557df4142391c5d10e9f05ef35bd7ed5ea0bb6e6d847eeb03ec350db2f130d
x86_64=feb840618e02b5df981a920f19b00222c5ff939dfde8e56ac2f7b2cf5a91e6da

if [ "${UNIVERSAL:-}" = 1 ]; then archs="arm64 x86_64"; else archs=$(uname -m); fi
cache=.build/core-downloads/$version
out=.build/core
mkdir -p "$cache"

get() { curl --fail --silent --show-error --location --retry 3 --connect-timeout 20 --remote-time -o "$2" "$1"; }
matches() { [ -f "$1" ] && [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$2" ]; }

slices=()
for arch in $archs; do
  case $arch in
    arm64) name=Xray-macos-arm64-v8a sum=$arm64 ;;
    x86_64) name=Xray-macos-64 sum=$x86_64 ;;
  esac
  zip=$cache/$name.zip
  if ! matches "$zip" "$sum"; then
    get "https://github.com/XTLS/Xray-core/releases/download/$version/$name.zip" "$zip"
    matches "$zip" "$sum" || { echo "$name.zip doesn't match its checksum" >&2; rm -f "$zip"; exit 1; }
  fi
  mkdir -p "$cache/$arch"
  unzip -oq "$zip" xray -d "$cache/$arch"
  slices+=("$cache/$arch/xray")
done

# The lists are rebuilt daily, so take the newest and check them against the published checksums.
lists=https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download
for name in geosite.dat geoip.dat; do
  sum=$(curl --fail --silent --show-error --location --retry 3 --connect-timeout 20 "$lists/$name.sha256sum" | cut -d' ' -f1)
  if ! matches "$cache/$name" "$sum"; then
    get "$lists/$name" "$cache/$name"
    matches "$cache/$name" "$sum" || { echo "$name doesn't match its checksum" >&2; rm -f "$cache/$name"; exit 1; }
  fi
done

rm -rf "$out"
mkdir -p "$out/xray"
lipo -create "${slices[@]}" -output "$out/xray/xray"
chmod 755 "$out/xray/xray"
codesign --force --sign - "$out/xray/xray"
cp -p "$cache/geosite.dat" "$cache/geoip.dat" "$out/"
echo "Xray $version ($archs) and the site lists are in $out"
