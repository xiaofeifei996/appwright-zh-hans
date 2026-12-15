#!/usr/bin/env bash
# Fails if the IPA holds a file a third-party signer (BariStore, Sideloadly, ...) would choke on: a fat
# binary/archive (CAFEBABE / BEBAFECA) or a Mach-O that isn't thin 64-bit little-endian (CFFAEDFE).
#
# usage: check-ipa-signable.sh <ipa>
set -euo pipefail
IPA=${1:?usage: check-ipa-signable.sh <ipa>}
[ -f "$IPA" ] || { echo "no such file: $IPA" >&2; exit 2; }
DIR=$(mktemp -d "${TMPDIR:-/tmp}/ipa-signable.XXXXXX")
trap 'rm -rf "$DIR"' EXIT
unzip -q "$IPA" -d "$DIR"

bad=0
while IFS= read -r -d '' f; do
  [ -s "$f" ] || continue
  magic=$(head -c 4 "$f" | xxd -p)
  case "$magic" in
    cafebabe|bebafeca) reason="fat file (thin it with lipo -thin arm64)" ;;
    cffaedfe) continue ;;                                  # thin 64-bit little-endian Mach-O
    feedface|cefaedfe|feedfacf) reason="Mach-O that isn't thin 64-bit little-endian ($magic)" ;;
    *) continue ;;
  esac
  echo "NOT SIGNABLE: ${f#"$DIR"/}: $reason"
  bad=$((bad + 1))
done < <(find "$DIR" -type f -print0)

[ "$bad" -eq 0 ] && echo "ok: every Mach-O in $(basename "$IPA") is thin 64-bit"
[ "$bad" -eq 0 ]
