#!/usr/bin/env bash
# Export e2e: launch the installed Debug app with -export-e2e, which builds a project through the real
# BuildService, launches it once, then exports it twice through the packaging code the sheet uses. This script unpacks
# the second .ipa into work/dist/sim-runs/export-e2e/unzipped/ and checks the archive, the Mach-O type, the plist, the
# usage strings against the installed host's own Info.plist, and the icon files. Any failing check exits non-zero.
# The scenario patches the installed copy to MH_DYLIB first, as LiveContainer does on a device; the export must still
# be MH_EXECUTE because it reads the pristine snapshot.
#
# usage: sim-export-e2e.sh   (expects the Debug app installed on work/sim-udid)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/export-e2e"
POLL_SECONDS=1
MAX_POLLS=900
FAILS=0

pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILS=$((FAILS + 1)); }
check() {  # check <description> <command...>
  local description=$1; shift
  if "$@" >/dev/null 2>&1; then pass "$description"; else fail "$description"; fi
}

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
host_app=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" app)
e2e="$data/Documents/export-e2e"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$e2e"
xcrun simctl launch "$UDID" "$BUNDLE" -export-e2e >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$e2e/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$e2e/DONE" ] || { echo "export e2e: DONE never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$e2e/." "$OUT/"
JSON="$OUT/export-e2e.json"

jget() { python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("" if v is None else v)' "$JSON" "$1"; }
error=$(jget error)
[ -z "$error" ] || { echo "FAIL  scenario error: $error"; exit 2; }
ipa="$OUT/$(jget ipaName)"
bundle_id=$(jget bundleID)
echo "ipa=$(basename "$ipa") bundleID=$bundle_id installedBuild=$(jget installedBuildNumber) versions=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["versions"])' "$JSON")"

# The installed copy. On a device LiveContainer patches it in place into an MH_DYLIB; the simulator never does, so the
# scenario patches the file type itself (2 = MH_EXECUTE, 6 = MH_DYLIB) before exporting. The export must still be an
# executable, because it comes from the pristine snapshot, not from this copy.
installed="$data/Documents/Applications/$bundle_id.app"
installed_exe="$installed/$(plutil -extract CFBundleExecutable raw "$installed/Info.plist")"
check "installed copy was MH_EXECUTE before the patch" test "$(jget installedFileTypeBefore)" = "2"
check "scenario patched the installed copy to MH_DYLIB" test "$(jget installedFileTypeAfterPatch)" = "6"
check "installed copy is MH_DYLIB on disk (patched, as LiveContainer leaves it)" bash -c "otool -hv '$installed_exe' | grep -q DYLIB"
check "installed Info.plist has no LC* keys" bash -c "! plutil -convert xml1 -o - '$installed/Info.plist' | grep -q '<key>LC'"
pristine="$data/Documents/Pristine/$bundle_id.app"
pristine_exe="$pristine/$(plutil -extract CFBundleExecutable raw "$pristine/Info.plist")"
check "pristine snapshot is still MH_EXECUTE" bash -c "otool -hv '$pristine_exe' | grep -q EXECUTE"

# The archive.
check "unzip -t" unzip -tq "$ipa"
rm -rf "$OUT/unzipped"; mkdir -p "$OUT/unzipped"
ditto -x -k "$ipa" "$OUT/unzipped"
apps=("$OUT"/unzipped/Payload/*.app)
if [ ${#apps[@]} -eq 1 ] && [ -d "${apps[0]}" ]; then pass "exactly one Payload/*.app"; else fail "exactly one Payload/*.app (${#apps[@]})"; fi
app="${apps[0]}"
plist="$app/Info.plist"
exe_name=$(plutil -extract CFBundleExecutable raw "$plist")
exe="$app/$exe_name"

check "exported executable is MH_EXECUTE" bash -c "otool -hv '$exe' | grep -q EXECUTE"
check "exported Info.plist has no LC* keys" bash -c "! plutil -convert xml1 -o - '$plist' | grep -q '<key>LC'"
check "executable is mode 755 in the archive" bash -c "zipinfo '$ipa' | grep -E '^-rwxr-xr-x.*/$exe_name\$'"
check "bundle ID unchanged" test "$(plutil -extract CFBundleIdentifier raw "$plist")" = "$bundle_id"
check "CFBundleDisplayName is the project name" test "$(plutil -extract CFBundleDisplayName raw "$plist")" = "$(jget projectName)"

version=$(plutil -extract CFBundleVersion raw "$plist")
check "CFBundleVersion is N.M ($version)" bash -c "[[ '$version' =~ ^[0-9]+\\.[0-9]+\$ ]]"
check "two exports of one build rise" python3 - "$JSON" <<'PY'
import json, sys
v = json.load(open(sys.argv[1]))["versions"]
key = lambda s: tuple(int(p) for p in s.split("."))
sys.exit(0 if len(v) == 2 and key(v[1]) > key(v[0]) else 1)
PY
check "plist version matches the last export" test "$version" = "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["versions"][-1])' "$JSON")"
check "CFBundleShortVersionString is 1.0" test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "1.0"
check "iPhone CFBundleIconFiles" test "$(plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconFiles.0 raw "$plist")" = "AppIcon60x60"
check "iPad CFBundleIconFiles" test "$(plutil -extract 'CFBundleIcons~ipad.CFBundlePrimaryIcon.CFBundleIconFiles.2' raw "$plist")" = "AppIcon83.5x83.5"

# Usage strings equal the installed host's own.
check "every host NS*UsageDescription is in the export, same text" python3 - "$host_app/Info.plist" "$plist" <<'PY'
import plistlib, sys
host = plistlib.load(open(sys.argv[1], "rb"))
exported = plistlib.load(open(sys.argv[2], "rb"))
keys = [k for k, v in host.items() if k.startswith("NS") and k.endswith("UsageDescription") and isinstance(v, str) and v]
print(f"{len(keys)} usage keys", file=sys.stderr)
sys.exit(0 if len(keys) >= 14 and all(exported.get(k) == host[k] for k in keys) else 1)
PY

# Icons.
for spec in "AppIcon60x60@2x.png:120" "AppIcon60x60@3x.png:180" "AppIcon76x76@2x.png:152" "AppIcon83.5x83.5@2x.png:167"; do
  name=${spec%%:*}; px=${spec#*:}
  check "$name is ${px}x${px}" bash -c "[ \"\$(sips -g pixelWidth -g pixelHeight '$app/$name' | awk '/pixel(Width|Height)/{print \$2}' | tr '\n' ' ')\" = '$px $px ' ]"
done

if [ "$FAILS" -eq 0 ]; then echo "EXPORT E2E PASS"; else echo "EXPORT E2E FAIL ($FAILS)"; exit 2; fi
