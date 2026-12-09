#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product MailMinute
binary_dir=$(swift build -c release --show-bin-path)
app=".build/Mail & Minute.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_dir/MailMinute" "$app/Contents/MacOS/MailMinute"
cp Assets/MailMinute.icns "$app/Contents/Resources/MailMinute.icns"
cp Scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "Built $app"
