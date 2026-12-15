#!/usr/bin/env bash
# Package the "frontend kit": everything SDK-index verify needs to compile Swift like the app does, as one
# deterministic tarball (uploaded by hand as a release asset; see docs/sdk-index-runner.md).
#
#   bin/swift-frontend                    the macOS host build of the app's compiler
#   lib/swift/host/compiler/              the non-OS dylibs it loads (lib_Compiler*.dylib)
#   lib/swift/host/*.dylib                Xcode's swift-syntax host dylibs + libSwiftInProcPluginServer (macOS, un-retagged),
#                                         the set retag-plugins.sh ships, @rpath refs flattened so they load from here
#   lib/swift/host/plugins/*.dylib        Xcode's macro plugins (macOS), loading their dependencies from ..
#   resource-dir/                         the app's -resource-dir, as make-resource-dir.sh builds it
#   KIT.json                              what was packed (frontend version, Xcode build, file hashes)
#
# usage: package_frontend.sh <work-dir> [out-dir]
#   work-dir  a checkout's work/ directory holding build/host/swift-macosx-arm64 and dist/resource-dir (read only)
#   out-dir   default: ./frontend-kit; gets frontend-kit-<swiftVersion>.tar.gz and a staging dir that is removed
# env: PIN_FILE (default scripts/sdk-index/frontend.json; names the swiftVersion and asset), XCODE (default: xcode-select -p)
# Prints the asset's sha256 and byte size: copy them into frontend.json. The same inputs give the same bytes.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${1:?usage: package_frontend.sh <work-dir> [out-dir]}"
OUT="${2:-$PWD/frontend-kit}"
PIN_FILE="${PIN_FILE:-$HERE/frontend.json}"
XC="${XCODE:-$(xcode-select -p)}"

HOST_BUILD="$WORK/build/host/swift-macosx-arm64"
FRONTEND="$HOST_BUILD/bin/swift-frontend"
COMPILER_LIBS="$HOST_BUILD/lib/swift/host/compiler"
RESOURCE_DIR="$WORK/dist/resource-dir"
PLUGINS="$XC/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host/plugins"
PLATHOST="$XC/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host"
HOST="$XC/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host"
FIXED_TIME=202001010000  # touch -t: every file gets this mtime so the tarball is reproducible
FRONTEND_BANNER_RE='^Swift version 6\.4\.2 \(swift-6\.4\.2-RELEASE\)$'  # the host build; Xcode's own says swiftlang-6.4.2.1.9

die() { echo "error: $*" >&2; exit 1; }
[ -x "$FRONTEND" ] || die "no host swift-frontend at $FRONTEND"
[ -d "$COMPILER_LIBS" ] || die "no compiler dylibs at $COMPILER_LIBS"
[ -d "$RESOURCE_DIR/clang" ] || die "no resource dir at $RESOURCE_DIR (run scripts/make-resource-dir.sh)"
[ -d "$PLUGINS" ] || die "no macro plugins at $PLUGINS"
SWIFT_VERSION="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["swiftVersion"])' "$PIN_FILE")"
ASSET="frontend-kit-$SWIFT_VERSION.tar.gz"
BANNER="$("$FRONTEND" -version 2>&1 | head -1)"
grep -Eq "$FRONTEND_BANNER_RE" <<<"$BANNER" || die "frontend reports '$BANNER', expected the 6.4.2 host build"
XCODE_COMPILER="$(DEVELOPER_DIR="$XC" xcrun --sdk macosx swift-frontend -version 2>&1 | head -1 | sed -E 's/.*\((swiftlang-[0-9.]+).*/\1/')"
[ "$XCODE_COMPILER" = "$SWIFT_VERSION" ] || die "Xcode's compiler is $XCODE_COMPILER, but the pin is $SWIFT_VERSION: plugins must come from the Xcode the app was built with"

mkdir -p "$OUT"
STAGE="$(mktemp -d "$OUT/stage.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
KIT="$STAGE/kit"
mkdir -p "$KIT/bin" "$KIT/lib/swift/host/compiler" "$KIT/lib/swift/host/plugins"

# 1. The frontend and every non-OS dylib it loads. Its rpath @executable_path/../lib/swift/host/compiler already
#    resolves inside the kit, so nothing is rewritten; the closure check below proves no load path leaves the kit.
cp "$FRONTEND" "$KIT/bin/swift-frontend"
cp "$COMPILER_LIBS"/lib_Compiler*.dylib "$KIT/lib/swift/host/compiler/"

# 2. Macro plugins and the swift-syntax host closure (retag-plugins.sh's source set), kept on macOS.
H="$KIT/lib/swift/host"
for s in "$PLUGINS"/*.dylib; do cp "$s" "$H/plugins/"; done
cp "$PLATHOST/libAppIntentSchemas.dylib" "$HOST/libSwiftInProcPluginServer.dylib" "$H/"
chmod -R u+w "$KIT"
while :; do  # copy the @rpath closure of everything shipped so far
  added=0
  for f in "$H"/*.dylib "$H"/plugins/*.dylib; do
    for dep in $(otool -L "$f" | awk 'NR>1 && $1 ~ /^@rpath\//{print $1}'); do
      name="$(basename "$dep")"
      [ -f "$H/$name" ] || [ -f "$H/plugins/$name" ] && continue
      src=""
      for cand in "$HOST/$name" "$PLATHOST/$name"; do [ -f "$cand" ] && { src="$cand"; break; }; done
      [ -n "$src" ] || die "unresolved $dep (from $(basename "$f"))"
      cp "$src" "$H/"; chmod u+w "$H/$name"; added=1
    done
  done
  [ $added = 1 ] || break
done

# Rewrite load paths so every dylib finds its neighbours from where it sits: the server's
# `@rpath/XcodeDefaultTools-*/../libX` becomes `@rpath/libX`; plugins look in .. and the host dir looks beside itself.
for f in "$H"/*.dylib "$H"/plugins/*.dylib; do
  codesign --remove-signature "$f" 2>/dev/null || true
  args=(-id "@rpath/$(basename "$f")")  # a shorter install name also frees the header room an added rpath needs
  while read -r dep; do
    case "$dep" in @rpath/*/../*) args+=(-change "$dep" "@rpath/$(basename "$dep")") ;; esac
  done < <(otool -L "$f" | awk 'NR>1{print $1}')
  case "$f" in */plugins/*) rp='@loader_path/..' ;; *) rp='@loader_path' ;; esac
  otool -l "$f" | grep -A2 LC_RPATH | grep -qF "path $rp " || args+=(-add_rpath "$rp")
  [ ${#args[@]} -eq 0 ] || install_name_tool "${args[@]}" "$f" 2>/dev/null || die "install_name_tool failed on $(basename "$f")"
  codesign -f -s - "$f" 2>/dev/null || die "codesign failed on $(basename "$f")"
done

# 3. The app's resource dir, as shipped.
rsync -a "$RESOURCE_DIR/" "$KIT/resource-dir/"

# 4. Closure check: nothing in the kit may load a non-OS library from outside it. A dylib's own install name
#    (the first line otool prints) and @rpath refs that resolve inside the kit are fine.
check_loads() {  # check_loads <binary> <dir that @rpath entries resolve in>...
  local f="$1"; shift
  while read -r dep; do
    case "$dep" in
      /usr/lib/*|/System/*) ;;
      @rpath/*) local ok=0 d; for d in "$@"; do [ -f "$d/${dep#@rpath/}" ] && ok=1; done
                [ $ok = 1 ] || die "$(basename "$f") loads $dep, which the kit does not hold" ;;
      @loader_path/*|@executable_path/*) die "$(basename "$f") loads $dep" ;;
      *) die "$(basename "$f") loads $dep from outside the kit" ;;
    esac
  done < <(otool -L "$f" | awk 'NR>2{print $1}')
}
check_loads "$KIT/bin/swift-frontend" "$KIT/lib/swift/host/compiler"
for f in "$KIT"/lib/swift/host/compiler/*.dylib "$H"/*.dylib; do check_loads "$f" "$H" "$KIT/lib/swift/host/compiler"; done
for f in "$H"/plugins/*.dylib; do check_loads "$f" "$H"; done

# 5. Manifest, then a deterministic archive: sorted names, fixed owner and mtime, no extended attributes, gzip -n.
python3 -I - "$KIT" "$SWIFT_VERSION" "$BANNER" "$(basename "$XC")" "$(DEVELOPER_DIR="$XC" /usr/bin/xcodebuild -version 2>/dev/null | tr '\n' ' ' || true)" <<'PY'
import hashlib, json, os, sys
kit, swift_version, banner, xcode_app, xcode_version = sys.argv[1:6]
files = {}
for root, _, names in os.walk(kit):
    for n in names:
        p = os.path.join(root, n)
        files[os.path.relpath(p, kit)] = hashlib.sha256(open(p, "rb").read()).hexdigest()
manifest = {"swiftVersion": swift_version, "frontendVersion": banner, "xcodeApp": xcode_app,
            "xcodeVersion": xcode_version.strip(), "files": dict(sorted(files.items()))}
open(os.path.join(kit, "KIT.json"), "w").write(json.dumps(manifest, indent=1, sort_keys=True) + "\n")
PY
export TZ=UTC  # touch -t reads the time in the local zone
find "$KIT" -exec touch -h -t "$FIXED_TIME" {} +
(cd "$KIT" && find . -mindepth 1 | LC_ALL=C sort | sed 's|^\./||') > "$STAGE/list.txt"
rm -f "$OUT/$ASSET"
(cd "$KIT" && COPYFILE_DISABLE=1 tar --no-recursion --uid 0 --gid 0 --uname '' --gname '' --no-xattrs \
  -cf - -T "$STAGE/list.txt") | gzip -n -9 > "$OUT/$ASSET"

echo "asset:  $OUT/$ASSET"
echo "sha256: $(shasum -a 256 "$OUT/$ASSET" | cut -d' ' -f1)"
echo "bytes:  $(stat -f%z "$OUT/$ASSET")"
