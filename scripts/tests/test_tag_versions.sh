#!/usr/bin/env bash
# Tests for tag_versions / tag_slug in scripts/sideload/lib.sh. Run: bash scripts/tests/test_tag_versions.sh
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
. "$ROOT/scripts/sideload/lib.sh"
fails=0
expect() {  # expect <tag> <want output>
  local got; got=$(tag_versions "$1" 2>/dev/null) || got="<error>"
  [ "$got" = "$2" ] || { echo "FAIL tag_versions '$1': got '$got', want '$2'"; fails=$((fails+1)); }
}
expect s11 "0.11 11"
expect s11-hotfix "0.11 11"
expect s007 "0.7 7"
expect v1.0+45 "1.0 45"
expect v1.2.3+7 "1.2.3 7"
for bad in gate0 v1.0 v1+45 v1.0+ v1.0+4a 1.0+45 v1.0+45-rc "" ../x; do expect "$bad" "<error>"; done
msg=$(tag_versions gate0 2>&1 >/dev/null); [[ $msg == *"unsupported tag 'gate0'"* ]] || { echo "FAIL error message: $msg"; fails=$((fails+1)); }
[ "$(tag_slug v1.0+45)" = "v1.0-45" ] || { echo "FAIL tag_slug"; fails=$((fails+1)); }
[ "$(tag_slug s11)" = "s11" ] || { echo "FAIL tag_slug s11"; fails=$((fails+1)); }
[ "$fails" = 0 ] && echo "ok" || exit 1
