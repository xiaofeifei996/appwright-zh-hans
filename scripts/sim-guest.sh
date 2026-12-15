#!/usr/bin/env bash
# Spike 2b sim check: build <sample> in-app for -target sim (packages the guest .app in-process), then:
#   1. verify the .app (Info.plist, Mach-O flags),
#   2. simctl-install the .app, launch it, screenshot it.
# Results land in work/dist/sim-guests/<sample>/; the screenshot in notes/.
#
# usage: sim-guest.sh <app|macros> [cold|warm] [fixed|perBuild]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SAMPLE=${1:?sample}
CACHE=${2:-cold}
MODE=${3:-fixed}
UDID=$(cat "$ROOT/work/sim-udid")
HOST_BUNDLE=studio.blackpaw.appwright
OUT="$ROOT/work/dist/sim-guests/$SAMPLE"
POLL_SECONDS=2
MAX_POLLS=300
GUEST_SETTLE_SECONDS=4

rm -rf "$OUT"; mkdir -p "$OUT"
runs="$(xcrun simctl get_app_container "$UDID" "$HOST_BUNDLE" data)/Documents/runs"
before=$(ls "$runs" 2>/dev/null | wc -l)
xcrun simctl terminate "$UDID" "$HOST_BUNDLE" >/dev/null 2>&1 || true
xcrun simctl launch "$UDID" "$HOST_BUNDLE" -autorun "$SAMPLE" -target sim -cache "$CACHE" -bundle-id "$MODE" >/dev/null

dir=""
for _ in $(seq $MAX_POLLS); do
  if [ "$(ls "$runs" 2>/dev/null | wc -l)" -gt "$before" ]; then
    dir="$runs/$(ls -t "$runs" | head -1)"
    [ -f "$dir/DONE" ] && break
  fi
  sleep $POLL_SECONDS
done
[ -f "$dir/DONE" ] || { echo "run never finished (see $dir/log.txt)"; tail -20 "$dir/log.txt"; exit 1; }

app=$(ls -d "$dir"/*.app)
echo "run: $dir"
grep -E "^=== (link|package)" "$dir/log.txt"

# 1. .app structure
plutil -p "$app/Info.plist" | tee "$OUT/Info.plist.txt"
exe="$app/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Info.plist")"
otool -hl "$exe" > "$OUT/otool-hl.txt"
codesign -dv "$exe" 2>&1 | tee "$OUT/codesign.txt"
grep -E "LC_MAIN|LC_CODE_SIGNATURE|platform|minos" "$OUT/otool-hl.txt" | sort | uniq -c
python3 - "$exe" <<'EOF'
import struct, sys
d = open(sys.argv[1], 'rb').read()
_, _, _, ft, ncmds, size, _, _ = struct.unpack('<IiiIIIII', d[:32])
off, first = 32, None
for _ in range(ncmds):
    cmd, sz = struct.unpack('<II', d[off:off+8])
    if cmd == 0x19:  # LC_SEGMENT_64: lowest section offset > 0 is where content starts
        nsect = struct.unpack('<I', d[off+64:off+68])[0]
        for i in range(nsect):
            s = off + 72 + i * 80
            o = struct.unpack('<I', d[s+48:s+52])[0]
            if o and (first is None or o < first): first = o
    off += sz
print(f"filetype={ft} ncmds={ncmds} sizeofcmds={size} header-end={32+size} first-section={first} headerpad={first-(32+size)}B")
EOF

# 2. install + run the guest directly with simctl (the in-app runtime isn't involved)
bid=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
xcrun simctl uninstall "$UDID" "$bid" >/dev/null 2>&1 || true
xcrun simctl install "$UDID" "$app"
xcrun simctl launch "$UDID" "$bid" | tee "$OUT/launch.txt"
sleep $GUEST_SETTLE_SECONDS
xcrun simctl spawn "$UDID" launchctl list | grep -F "$bid" | tee "$OUT/running.txt" || { echo "guest not running"; exit 1; }
xcrun simctl io "$UDID" screenshot "$ROOT/notes/sim-2b-$SAMPLE-guest.png" >/dev/null
cp "$dir/log.txt" "$dir/result.json" "$OUT/"
echo "OK $SAMPLE: bundleId=$bid"
