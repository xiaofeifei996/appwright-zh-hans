#!/usr/bin/env bash
# Swift packages through the real build pipeline (docs/plans/2026-12-06-swift-packages.md step 9): builds the Debug app for
# work/sim-udid and launches it with -package-build-check. The app copies the vendored fixture packages (WordKit with its
# TallyKit dependency, and swift-numerics' RealModule with its header-only C shim) into the package source cache, pins them in
# Packages.resolved, and builds one project per case through BuildService: cold, unchanged, then after an edit. The script
# asserts the cache behaviour (what compiled each time), then runs the linked guests in the simulator and checks their output.
# No network, no key. Results go to work/dist/sim-runs/package-build/.
#
# usage: sim-package-build.sh [--no-build]   (build is skipped when the app is already installed)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
UDID=$(cat "$ROOT/work/sim-udid")
BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-runs/package-build"
DD="$ROOT/work/build/dd"
POLL_SECONDS=1
MAX_POLLS=900

if [ "${1:-}" != "--no-build" ]; then
  HEAVY=(); command -v heavy >/dev/null && HEAVY=(heavy)
  "$ROOT/scripts/fetch-lc-deps.sh" >/dev/null
  (cd "$ROOT/host" && xcodegen generate >/dev/null)
  (cd "$ROOT/host" && "${HEAVY[@]}" xcodebuild -project OnDeviceSwift.xcodeproj -scheme OnDeviceSwift -sdk iphonesimulator \
    -destination "id=$UDID" -derivedDataPath "$DD" build) > "$ROOT/work/app-sim-build-package-build.log" 2>&1 \
    || { tail -30 "$ROOT/work/app-sim-build-package-build.log"; exit 1; }
  xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
  xcrun simctl install "$UDID" "$DD/Build/Products/Debug-iphonesimulator/Appwright.app" 2>/dev/null \
    || xcrun simctl install "$UDID" "$(ls -d "$DD"/Build/Products/Debug-iphonesimulator/*.app | head -1)"
fi
xcrun simctl boot "$UDID" >/dev/null 2>&1 || true

data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
dir="$data/Documents/package-build-check"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true
rm -rf "$dir"
xcrun simctl launch "$UDID" "$BUNDLE" -package-build-check >/dev/null

for _ in $(seq $MAX_POLLS); do
  [ -f "$dir/DONE" ] && break
  sleep $POLL_SECONDS
done
[ -f "$dir/DONE" ] || { echo "package build check: DONE never appeared (crash/timeout)"; exit 1; }
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$dir/." "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1 || true

python3 - "$OUT" <<'PY'
import json, os, sys
r = json.load(open(os.path.join(sys.argv[1], "report.json")))
rows = {(x["project"], x["build"]): x for x in r["rows"]}
for x in r["rows"]:
    skipped = " (executable reused)" if x["compileSkipped"] else ""
    print(f'{x["project"]:8} {x["build"]:11} {x["status"]:10} {x["milliseconds"]:>7.0f} ms  compiled packages: {x["compiledModules"] or "none"}{skipped}')
for e in r["errors"]: print("ERROR", e)
failures = list(r["errors"])
expected = {"wordkit": ["TallyCore", "WordCore", "WordKit"], "real": ["RealModule"], "greet": ["GreetKit"]}
for project, modules in expected.items():
    cold, same, edit = (rows.get((project, b)) for b in ("cold", "unchanged", "after-edit"))
    if not (cold and same and edit): failures.append(f"{project}: builds missing"); continue
    if cold["compiledModules"] != modules: failures.append(f'{project}: cold build compiled {cold["compiledModules"]}, expected {modules}')
    if not same["compileSkipped"] or same["compiledModules"]: failures.append(f"{project}: unchanged build should reuse everything")
    if edit["compiledModules"]: failures.append(f'{project}: an app edit recompiled packages {edit["compiledModules"]}')
    if edit["compileSkipped"]: failures.append(f"{project}: an app edit must recompile the app")
if failures:
    print("PACKAGE BUILD FAIL"); [print(" -", f) for f in failures]; sys.exit(2)
PY

run_guest() {  # run_guest <file> <expected stdout fragment>
  local guest="$OUT/$1" stdout
  [ -x "$guest" ] || { echo "package build check: no linked guest $1"; exit 1; }
  stdout=$(xcrun simctl spawn "$UDID" "$guest" 2>&1) || { echo "guest $1 failed: $stdout"; exit 1; }
  echo "guest $1 stdout: $stdout"
  case "$stdout" in
    *"$2"*) ;;
    *) echo "PACKAGE BUILD FAIL ($1: marker missing)"; exit 1 ;;
  esac
}
# GreetKit has resources: the packaged .app must carry its bundle (the guest itself needs an .app around it to run).
python3 - "$OUT/greet-app" <<'PY'
import os, plistlib, sys
app = sys.argv[1]
bundle = os.path.join(app, "GreetKit_GreetKit.bundle")
failures = []
for rel in ("Info.plist", "greeting.txt", "en.lproj/Localizable.strings", "fr.lproj/Localizable.strings"):
    if not os.path.isfile(os.path.join(bundle, rel)): failures.append(f"GreetKit_GreetKit.bundle/{rel} is missing")
if not failures:
    info = plistlib.load(open(os.path.join(bundle, "Info.plist"), "rb"))
    if not info.get("CFBundleIdentifier", "").endswith(".GreetKit.GreetKit"): failures.append(f'bundle id {info.get("CFBundleIdentifier")}')
    if info.get("CFBundlePackageType") != "BNDL": failures.append("bundle is not BNDL")
    if info.get("CFBundleDevelopmentRegion") != "en": failures.append(f'bundle region {info.get("CFBundleDevelopmentRegion")}')
    if open(os.path.join(bundle, "greeting.txt")).read().strip() != "Hello from GreetKit": failures.append("greeting.txt differs")
app_info = plistlib.load(open(os.path.join(app, "Info.plist"), "rb"))
if "CFBundleLocalizations" in app_info: failures.append(f'the package bundle leaked languages into the app: {app_info["CFBundleLocalizations"]}')
if failures:
    print("PACKAGE BUILD FAIL (greet app)"); [print(" -", f) for f in failures]; sys.exit(2)
print("greet app: GreetKit_GreetKit.bundle laid out (Info.plist, greeting.txt, en/fr tables); app plist has no package languages")
PY

run_guest wordkit-out "WORDKIT-OK 8 words, 5 unique, top: and,the"
run_guest real-out "REAL-OK 1.4142135623730951 2.718281828459045 0.7853981633974483 1024.0"
echo "PACKAGE BUILD PASS"
