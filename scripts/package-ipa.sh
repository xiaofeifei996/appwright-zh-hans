#!/usr/bin/env bash
# Package an unsigned device xcarchive as a sideload-ready IPA (SideStore or AltStore Classic): copy the .app into
# Payload/, sign ad hoc inside-out (embedded dylibs/frameworks, then PlugIns/*.appex with
# host/<Name>/<Name>.entitlements, then the app with host/OnDeviceSwift.entitlements), zip, and print size + sha256.
# The store (SideStore or AltStore) re-signs everything with the user's certificate on install.
#
# usage: package-ipa.sh <xcarchive> <out.ipa>
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ARCHIVE=${1:?xcarchive}
IPA=${2:?out.ipa}
STAGE="$ROOT/work/dist/ipa-stage"
APP_NAME=Appwright.app

rm -rf "$STAGE"; mkdir -p "$STAGE/Payload"
ditto "$ARCHIVE/Products/Applications/$APP_NAME" "$STAGE/Payload/$APP_NAME"
APP="$STAGE/Payload/$APP_NAME"

# Inside-out: nested bundles/dylibs before the app itself.
find "$APP/Frameworks" -maxdepth 1 \( -name '*.dylib' -o -name '*.framework' \) -print0 2>/dev/null |
  xargs -0 -n 16 codesign -f -s - --timestamp=none
# Stage 6: the embedded LiveContainer LiveProcess extension (links ../../Frameworks).
# Entitlements live under the target directories, whose names differ from the product names.
for appex in "$APP"/PlugIns/*.appex; do
  [ -d "$appex" ] || continue
  case "$(basename "$appex" .appex)" in
    AppwrightActivity) TARGET=OnDeviceSwiftActivity ;;
    *) TARGET=$(basename "$appex" .appex) ;;
  esac
  codesign -f -s - --timestamp=none --entitlements "$ROOT/host/$TARGET/$TARGET.entitlements" "$appex"
done
codesign -f -s - --timestamp=none --entitlements "$ROOT/host/OnDeviceSwift.entitlements" "$APP"
codesign --verify --deep --strict "$APP"

rm -f "$IPA"
(cd "$STAGE" && zip -qry -X "$IPA" Payload)
printf 'ipa: %s\nbytes: %s\nsha256: %s\napp: %s\n' "$IPA" "$(stat -f%z "$IPA")" \
  "$(shasum -a 256 "$IPA" | cut -d' ' -f1)" "$(du -sh "$APP" | cut -f1)"
