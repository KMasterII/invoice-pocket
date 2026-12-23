#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
out="$PWD/.build"
mkdir -p "$out"
target="$out/票夹.app"
tmp=$(mktemp -d "$out/package.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
app="$tmp/票夹.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -module-name InvoicePocket Sources/*.swift -o "$app/Contents/MacOS/InvoicePocket"
swift Tools/Icon.swift "$tmp/AppIcon.icns"
cp "$tmp/AppIcon.icns" Resources/mail.py "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/"
plutil -lint "$app/Contents/Info.plist"
codesign --force -s - --identifier io.github.kmasterii.invoicepocket "$app"
codesign --verify --deep --strict "$app"
if [[ -e "$target" ]]; then mv "$target" "$tmp/previous.app"; fi
mv "$app" "$target"
echo "$target"
