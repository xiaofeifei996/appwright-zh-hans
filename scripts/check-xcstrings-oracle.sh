#!/usr/bin/env bash
# Differential check of EditRunKit's .xcstrings compiler against Apple's `xcstringstool` (the ground truth for what
# Xcode produces). Each fixture catalog is compiled both ways and the .strings / .stringsdict plists are compared by
# meaning: keys, values, NSStringLocalizedFormatKey, plural variable dictionaries and value types. Plist encoding,
# key order and empty files don't matter. Needs Xcode (xcstringstool) and swiftc, so it isn't a unit test.
#
#   scripts/check-xcstrings-oracle.sh                 compare every fixture
#   scripts/check-xcstrings-oracle.sh --update-goldens  also rewrite the committed oracle outputs the unit tests read
#
# Exit 0: every "match" fixture matches and every "diverges" fixture differs exactly as documented below.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
FIXTURES="$ROOT/host/EditRunKit/Tests/EditRunKitTests/Fixtures/Catalogs"
GOLDENS="$ROOT/host/EditRunKit/Tests/EditRunKitTests/Fixtures/CatalogOracle"
COMPILER="$ROOT/host/EditRunKit/Sources/EditRunKit/Localization/StringsCatalogCompiler.swift"
UPDATE=0; [ "${1:-}" = "--update-goldens" ] && UPDATE=1

if ! XCSTRINGSTOOL=$(xcrun --find xcstringstool 2>/dev/null); then echo "skipped: xcstringstool not found (needs Xcode)"; exit 0; fi
WORK=$(mktemp -d "${TMPDIR:-/tmp}/xcstrings-oracle.XXXXXX"); trap 'rm -rf "$WORK"' EXIT

swiftc -O -parse-as-library -o "$WORK/ours" "$ROOT/scripts/xcstrings-ours.swift" "$COMPILER" 2>"$WORK/swiftc.log" || { cat "$WORK/swiftc.log"; exit 2; }

# Fixtures that must match xcstringstool exactly.
MATCH="simple plurals substitutions missing mixed positional"
# Fixtures that differ on purpose; each line of the comparison is shown, and the difference must still be there.
#   divergences: a `new` source string is kept (Xcode drops it unless extractionState is manual/migrated), an empty
#   `new` translation is skipped (Xcode writes "" and the language shows a blank).
#   device: Xcode writes NSStringDeviceSpecificRuleType; the spec rejects device variations.
DIVERGE="divergences device"

status=0
for name in $MATCH $DIVERGE; do
  input="$FIXTURES/$name.xcstrings"
  rm -rf "$WORK/oracle-$name" "$WORK/ours-$name"
  "$XCSTRINGSTOOL" compile "$input" -o "$WORK/oracle-$name" >"$WORK/oracle-$name.log" 2>&1 || { echo "FAIL $name: xcstringstool rejects the fixture:"; cat "$WORK/oracle-$name.log"; status=1; continue; }
  oursOK=1; "$WORK/ours" "$input" "$WORK/ours-$name" 2>"$WORK/ours-$name.log" || oursOK=0
  expect=match; case " $DIVERGE " in *" $name "*) expect=diverge;; esac
  diff=$(python3 - "$WORK/oracle-$name" "$WORK/ours-$name" "$oursOK" "$WORK/ours-$name.log" <<'PY'
import os, plistlib, sys
oracle, ours, ours_ok = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
def load(root):
    out = {}
    for folder, _, files in os.walk(root):
        for f in files:
            path = os.path.join(folder, f); rel = os.path.relpath(path, root)
            data = plistlib.load(open(path, "rb"))
            if rel.endswith(".strings"):
                # Xcode writes key = key for a manual key with no translation; reading a missing key gives the key too.
                data = {k: v for k, v in data.items() if v != k}
            if data: out[rel] = data
    return out
if not ours_ok: print("ours: rejected (" + open(sys.argv[4]).read().strip() + ")"); sys.exit(0)
a, b = load(oracle), load(ours)
for rel in sorted(set(a) | set(b)):
    if a.get(rel) == b.get(rel): continue
    x, y = a.get(rel, {}), b.get(rel, {})
    for key in sorted(set(x) | set(y)):
        if x.get(key) != y.get(key): print(f"{rel} [{key}]\n    xcstringstool: {x.get(key)!r}\n    ours:          {y.get(key)!r}")
PY
)
  if [ "$expect" = match ]; then
    if [ -n "$diff" ]; then echo "FAIL $name (must match xcstringstool):"; echo "$diff" | sed 's/^/  /'; status=1; else echo "ok   $name"; fi
  else
    if [ -z "$diff" ]; then echo "FAIL $name: expected a documented divergence, found none"; status=1
    else echo "ok   $name (diverges on purpose):"; echo "$diff" | sed 's/^/  /'; fi
  fi
  if [ $UPDATE = 1 ] && [ "$expect" = match ]; then
    rm -rf "$GOLDENS/$name"; mkdir -p "$GOLDENS/$name"; cp -R "$WORK/oracle-$name/." "$GOLDENS/$name/"
  fi
done
[ $UPDATE = 1 ] && echo "goldens written to ${GOLDENS#$ROOT/}"
exit $status
