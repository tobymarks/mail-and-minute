#!/bin/sh
# Regenerate the bundled icon with macOS system tools after editing MailMinute.svg.
set -eu
cd "$(dirname "$0")"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/MailMinute.iconset"
sips -s format png MailMinute.svg --out "$stage/master.png" >/dev/null
for points in 16 32 128 256 512; do
    sips -z "$points" "$points" "$stage/master.png" \
        --out "$stage/MailMinute.iconset/icon_${points}x${points}.png" >/dev/null
    pixels=$((points * 2))
    sips -z "$pixels" "$pixels" "$stage/master.png" \
        --out "$stage/MailMinute.iconset/icon_${points}x${points}@2x.png" >/dev/null
done
iconutil -c icns "$stage/MailMinute.iconset" -o MailMinute.icns
