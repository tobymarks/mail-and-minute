#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Postfach
binary_dir=$(swift build -c release --show-bin-path)
app=.build/Postfach.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_dir/Postfach" "$app/Contents/MacOS/Postfach"
cp Assets/Postfach.icns "$app/Contents/Resources/Postfach.icns"
cp Scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "Built $app"
