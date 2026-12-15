#!/usr/bin/env bash
# Build a sideload-ready device IPA (installs through SideStore or AltStore Classic): xcodegen, unsigned Release archive, ad-hoc package.
# Output: work/dist/<AppName>-<tag slug>.ipa (slug: "+" becomes "-") (AppName = APP_DISPLAY_NAME in host/project.yml, spaces removed) (sha256 printed by package-ipa.sh).
# Needs work/dist/ToolchainKit.xcframework with an `ios` slice (scripts/package-toolchain.sh).
#
# Tag sN (or sN<suffix>) sets version 0.N / build N on the app and every appex (strictly increasing, so the store sees updates);
# tag vMAJOR.MINOR[.PATCH]+BUILD (v1.0+45) sets version 1.0 / build 45; any other tag is an error.
#
# usage: build-device-ipa.sh <tag>      (run under `heavy` / in the background: it archives)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TAG=${1:?tag, e.g. gate0}
# shellcheck source=sideload/lib.sh
. "$ROOT/scripts/sideload/lib.sh"
APP_NAME_SAFE=$(app_file_name "$ROOT")
read -r MARKETING BUILD < <(tag_versions "$TAG")   # exits on an unsupported tag (set -e does not see process substitution, so check below)
tag_versions "$TAG" >/dev/null
SLUG=$(tag_slug "$TAG")
ARCHIVE="$ROOT/work/dist/$APP_NAME_SAFE-$SLUG.xcarchive"
IPA="$ROOT/work/dist/$APP_NAME_SAFE-$SLUG.ipa"
HEAVY=(); command -v heavy >/dev/null && HEAVY=(heavy)
# macOS ships bash 3.2, where "${HEAVY[@]}" on an empty array is an unbound-variable error under set -u.
HEAVY_XCODEBUILD=${HEAVY[@]+"${HEAVY[@]}"}

"$ROOT/scripts/fetch-lc-deps.sh"   # OpenSSL.xcframework for the vendored LiveContainer ZSign
(cd "$ROOT/host" && xcodegen generate)
rm -rf "$ARCHIVE"
(cd "$ROOT/host" && ${HEAVY_XCODEBUILD} xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift \
  -configuration Release -sdk iphoneos -destination generic/platform=iOS \
  -derivedDataPath "$ROOT/work/build/host-app-device" -archivePath "$ARCHIVE" \
  archive CODE_SIGNING_ALLOWED=NO \
  MARKETING_VERSION="$MARKETING" CURRENT_PROJECT_VERSION="$BUILD") > "$ROOT/work/app-device-archive-$SLUG.log" 2>&1 \
  || { tail -30 "$ROOT/work/app-device-archive-$SLUG.log"; exit 1; }
"$ROOT/scripts/package-ipa.sh" "$ARCHIVE" "$IPA"
"$ROOT/scripts/check-ipa-signable.sh" "$IPA" || { rm -f "$IPA"; exit 1; }
# Record the build commit next to the IPA (publish.sh tags the GitHub release with it); "dirty" if the tree had changes.
printf '%s %s\n' "$(git -C "$ROOT" rev-parse HEAD)" "$([ -n "$(git -C "$ROOT" status --porcelain)" ] && echo dirty || echo clean)" > "${IPA%.ipa}.sha"
# The iOS SDK is Apple's to distribute; users download it. BUNDLE_IPHONEOS_SDK=1 is for dev builds only.
if [ "${BUNDLE_IPHONEOS_SDK:-0}" != 1 ] && unzip -Z1 "$IPA" | grep '^Payload/[^/]*\.app/SDK/iphoneos/' >/dev/null; then
  echo "error: $IPA bundles SDK/iphoneos; the release IPA must not ship Apple's SDK" >&2
  rm -f "$IPA"; exit 1
fi
