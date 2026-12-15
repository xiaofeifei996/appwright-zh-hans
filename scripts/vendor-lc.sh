#!/usr/bin/env bash
# Vendor the LiveContainer runtime files Stage 6 needs into vendor/LiveContainer/.
#
# usage: vendor-lc.sh <lc-clone> [--check]
#   (no flag)  copy the pristine upstream files (overwrites local patches!)
#   --check    copy nothing; print each vendored file that differs from upstream
#
# The clone must be at the pinned commit with the litehook submodule checked out at its pin.
# See vendor/LiveContainer/UPSTREAM.md.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEST="$ROOT/vendor/LiveContainer"
LC_PIN=f7965ef83fe281f008de180c2ac4a90f093451f9
LITEHOOK_PIN=a7e9f599d7f0b3d77008ad62bf10cb10dab6eca9

CLONE=${1:?usage: vendor-lc.sh <lc-clone> [--check]}
MODE=${2:-copy}
CLONE=$(cd "$CLONE" && pwd)

head_of() { git -C "$1" rev-parse HEAD; }
[[ $(head_of "$CLONE") == "$LC_PIN" ]] || { echo "LC clone HEAD is $(head_of "$CLONE"), want $LC_PIN" >&2; exit 1; }
[[ -f "$CLONE/litehook/src/litehook.c" ]] || { echo "litehook submodule missing: git -C $CLONE submodule update --init litehook" >&2; exit 1; }
[[ $(head_of "$CLONE/litehook") == "$LITEHOOK_PIN" ]] || { echo "litehook HEAD is $(head_of "$CLONE/litehook"), want $LITEHOOK_PIN" >&2; exit 1; }

# Upstream-relative paths. Directories are vendored whole.
file_list() {
  local f
  (cd "$CLONE" && {
    printf '%s\n' \
      LiveContainer/LCBootstrap.m LiveContainer/LCSharedUtils.m LiveContainer/LCMachOUtils.m \
      LiveContainer/dyld_bypass_validation.m LiveContainer/Localization.m LiveContainer/utils.m \
      LiveProcess/main.m \
      litehook/src/litehook.c litehook/src/litehook.h \
      litehook/external/include/dyld_cache_format.h litehook/external/include/fixup-chains.h \
      LiveContainerSwiftUI/Models/LCAppInfo.h LiveContainerSwiftUI/Models/LCAppInfo.m \
      LiveContainerSwiftUI/Models/LCContainer.swift \
      LiveContainerSwiftUI/Utilities/LCUtils.h LiveContainerSwiftUI/Utilities/LCUtils.m \
      LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.h \
      LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m \
      LiveContainerSwiftUI/MultitaskSupport/UIKitHooks.m \
      LiveContainerSwiftUI/MultitaskSupport/UIKitPrivate+MultitaskSupport.h
    for f in LiveContainer/*.h; do echo "$f"; done
    find LiveContainer/Tweaks LiveContainer/LivePlugInSupport ZSign -type f ! -name .DS_Store | sort
  })
}

case "$MODE" in
  copy)
    file_list | while read -r f; do
      mkdir -p "$DEST/$(dirname "$f")"
      cp "$CLONE/$f" "$DEST/$f"
    done
    echo "vendored $(file_list | wc -l | tr -d ' ') files into $DEST"
    ;;
  --check)
    file_list | while read -r f; do
      if [[ ! -f "$DEST/$f" ]]; then echo "missing: $f"
      elif ! cmp -s "$CLONE/$f" "$DEST/$f"; then echo "differs: $f"; fi
    done
    ;;
  *) echo "unknown mode: $MODE" >&2; exit 2 ;;
esac
