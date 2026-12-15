#!/usr/bin/env bash
# Xcode build phase: copy the resource dir, SDK slice(s), the SDK index, samples and macro
# plugins into the app bundle. Device builds get no SDK: users download it from Apple (the
# bundled index says what to fetch). BUNDLE_IPHONEOS_SDK=1 bundles the iphoneos slice anyway,
# for dev builds. Simulator builds get both slices so they can emit -target ios and -target sim.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIST="$ROOT/work/dist"
DEST="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}"
mkdir -p "$DEST/SDK" "$DEST/ResourceDir" "$DEST/Samples"

rsync -a --delete "$ROOT/samples/" "$DEST/Samples/"

# Spike 2a: re-tagged Xcode macro plugins + in-proc server (scripts/retag-plugins.sh)
# as bare dylibs in Frameworks/, signed with the app's identity.
PLUGINS="$DIST/macro-plugins/$([ "${PLATFORM_NAME:-}" = iphonesimulator ] && echo sim || echo ios)"
FW="${TARGET_BUILD_DIR:?}/${FRAMEWORKS_FOLDER_PATH:?}"
[ -f "$PLUGINS/libSwiftInProcPluginServer.dylib" ] || { echo "error: run scripts/retag-plugins.sh first ($PLUGINS)" >&2; exit 1; }
mkdir -p "$FW"
rsync -a "$PLUGINS/" "$FW/"
codesign -f -s "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$FW"/*.dylib
rsync -a --delete --exclude 'libclang_rt.*' "$DIST/resource-dir/" "$DEST/ResourceDir/"
cp "$DIST/resource-dir/libclang_rt.ios.a" "$DEST/ResourceDir/"
mkdir -p "$DEST/SDKIndex"
# The pinned indexes (SDKCatalog.swift is the one place their names live).
INDEX_NAMES="$(python3 -I "$ROOT/scripts/sdk-index/pins.py" resources)"  # fails the build on an unreadable pin
rm -f "$DEST/SDKIndex/"*.json
for name in $INDEX_NAMES; do
  cp "$ROOT/scripts/sdk-index/$name.json" "$DEST/SDKIndex/"
done
# Debug builds also carry a fake second SDK (-fake-sdk-pin): the 27.2 index relabeled 27.1, so the real xip serves it.
if [ "${CONFIGURATION:-}" = Debug ]; then
  python3 -I "$ROOT/scripts/sdk-index/make_fake_pin.py" "$ROOT/scripts/sdk-index/iphoneos-27.2.json" \
    "$DEST/SDKIndex/iphoneos-27.1-fake.json" 27.1
fi
if [ "${PLATFORM_NAME:-}" = iphonesimulator ] || [ "${BUNDLE_IPHONEOS_SDK:-0}" = 1 ]; then
  rsync -a --delete "$DIST/slice/iphoneos/" "$DEST/SDK/iphoneos/"
else
  rm -rf "$DEST/SDK/iphoneos"
fi
if [ "${PLATFORM_NAME:-}" = iphonesimulator ]; then
  cp "$DIST/resource-dir/libclang_rt.iossim.a" "$DEST/ResourceDir/"
  rsync -a --delete "$DIST/slice/iphonesimulator/" "$DEST/SDK/iphonesimulator/"
else
  rm -rf "$DEST/SDK/iphonesimulator" "$DEST/ResourceDir/libclang_rt.iossim.a"
fi
