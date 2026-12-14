#!/bin/sh
# Sign a fresh copy of the Debug build for local use. Never modify the
# Xcode build products or the checked-in TraceStreamer manifest.
set -eu
if [ "$#" -ne 3 ]; then
  echo "usage: sh hack/ci/sign-local-app.sh <built.app> <new.app> <signing-identity>" >&2
  exit 64
fi
source_app=$1
app=$2
identity=$3
resources=$(cd "$(dirname "$0")/../../apple/ArkDeckApp" && pwd)
if [ -e "$app" ] || [ -L "$app" ]; then
  echo "destination already exists: $app" >&2
  exit 73
fi
helper=Contents/Helpers/trace_streamer
manifest=Contents/Resources/TraceStreamer/manifest.json
digest() {
  /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}'
}
verify_parser() {
  [ -x "$1/$helper" ] && [ ! -L "$1/$helper" ] &&
    [ -f "$1/$manifest" ] && [ ! -L "$1/$manifest" ] &&
    [ "$(plutil -extract binarySHA256 raw "$1/$manifest")" = "$(digest "$1/$helper")" ] || {
      echo "TraceStreamer does not match its build manifest: $1" >&2
      exit 1
    }
}
ditto "$source_app" "$app"
verify_parser "$app"
for library in "$app"/Contents/MacOS/*.dylib; do
  [ -f "$library" ] || continue
  codesign --force --options runtime --timestamp=none --sign "$identity" "$library"
done
codesign --force --options runtime --timestamp=none --sign "$identity" \
  --identifier com.arkdeck.desktop.trace-streamer \
  --entitlements "$resources/TraceStreamerHelper.entitlements" "$app/$helper"
# Signing changes Mach-O bytes. Seal the resulting digest in the outer signature.
plutil -replace binarySHA256 -string "$(digest "$app/$helper")" "$app/$manifest"
codesign --force --options runtime --timestamp=none --sign "$identity" \
  --entitlements "$resources/ArkDeckApp.entitlements" "$app"
codesign --verify --deep --strict "$app"
verify_parser "$app"
