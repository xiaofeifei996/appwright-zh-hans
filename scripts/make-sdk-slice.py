#!/usr/bin/env python3
"""Build a minimal SDK slice from traced compile+link runs.

usage: make-sdk-slice.py <sdk-root> <out-dir> <run-dir>...
       make-sdk-slice.py --zip <out.zip> --index <index.json> <sdk-root>

The --zip form is for "Import from a Mac": it copies the files a pinned SDK index lists from
your own Xcode's iPhoneOS.sdk, applies the same .tbd fix, checks every file's sha256 against
the index, and writes them to one deflated zip for the app to import.

Each run dir is a dryrun.sh output dir: <sample>.d, <sample>.trace.json,
link.trace, cache/**/*.pcm. Every SDK path those mention is copied (keeping
the relative layout), plus SDKSettings and the Swift shims. Headers (absent
from the Swift .d file) come from each clang .pcm's exact input-file list
(`clang -cc1 -module-file-info`).
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ALWAYS = ["SDKSettings.json", "SDKSettings.plist", "usr/lib/swift/shims"]
# Module maps clang consults during lookup but does not record as pcm inputs
# (usr/include/module.modulemap pulls in Darwin.modulemap etc.).
ALWAYS_GLOBS = ["usr/include/*.modulemap"]


def sdk_prefixes(sdk: Path) -> list[str]:
    """The SDK can be referenced by its versioned or unversioned name."""
    real = str(sdk.resolve())
    unversioned = re.sub(r"\d+(\.\d+)*\.sdk$", ".sdk", real)
    return sorted({str(sdk), real, unversioned}, key=len, reverse=True)


def rel_paths_in(text: str, prefixes: list[str]) -> set[str]:
    found = set()
    for p in prefixes:
        for m in re.finditer(re.escape(p) + r"/([^\s\"'\\\x00-\x1f]+)", text):
            found.add(m.group(1).rstrip("),"))
    return found


def pcm_input_files(pcm: Path) -> str:
    info = subprocess.run(["xcrun", "clang", "-cc1", "-module-file-info", str(pcm)],
                          capture_output=True, text=True, check=True).stdout
    return "\n".join(line.split("Input file:", 1)[1].split(" [")[0].strip()
                     for line in info.splitlines() if "Input file:" in line)


def collect(run: Path, prefixes: list[str]) -> set[str]:
    texts = []
    for f in list(run.glob("*.d")) + list(run.glob("*.trace.json")) + [run / "link.trace"]:
        if f.exists():
            texts.append(f.read_text(errors="replace"))
    for pcm in (run / "cache").rglob("*.pcm"):
        texts.append(pcm_input_files(pcm))
    rels = set()
    for t in texts:
        rels |= rel_paths_in(t, prefixes)
    # ld -t prints archive members as path(member.o)
    return {re.sub(r"\(.*$", "", r) for r in rels}


def copy_file(src: str, dst: str) -> str:
    """Copy one file (following symlinks), skip if present, keep it writable."""
    if not os.path.exists(dst):
        shutil.copyfile(src, dst, follow_symlinks=True)
        os.chmod(dst, 0o644)
    return dst


def copy_rel(sdk: Path, out: Path, rel: str) -> int:
    """Copy a traced file; only ALWAYS entries are copied as whole dirs."""
    src = sdk / rel
    if not src.exists():
        return 0
    if src.is_dir() and rel not in ALWAYS:
        return 0
    dst = out / rel
    dst.parent.mkdir(parents=True, exist_ok=True)
    if src.is_dir():
        shutil.copytree(src, dst, dirs_exist_ok=True, copy_function=copy_file)
    else:
        copy_file(str(src), str(dst))
    return 1


MODMAP_REF = re.compile(r'(?:\bheader|\bumbrella|\bextern\s+module\s+\S+)\s+"([^"]+)"')


def modulemap_closure(sdk: Path, rels: set[str]) -> set[str]:
    """Clang requires every header a module map declares (and the files of
    `extern module`s) to exist, even ones the build never read: add them."""
    found, todo = set(), [r for r in rels if r.endswith(".modulemap")]
    seen = set()
    while todo:
        rel = todo.pop()
        if rel in seen or not (sdk / rel).is_file():
            continue
        seen.add(rel)
        mm = sdk / rel
        base = mm.parent.parent / "Headers" if mm.parent.name == "Modules" else mm.parent
        for ref in MODMAP_REF.findall(mm.read_text(errors="replace")):
            for root in (base, mm.parent):
                target = (root / ref)
                if target.is_file():
                    r = str(target.relative_to(sdk))
                    found.add(r)
                    if r.endswith(".modulemap"):
                        todo.append(r)
                    break
                if target.is_dir():
                    found |= {str(f.relative_to(sdk)) for f in target.rglob("*.h")}
                    break
    return found


CROSSIMPORT_OWNER = re.compile(
    r"^(System/Library/Frameworks/([^/]+)\.framework/Modules)/|^(usr/lib/swift)/([^/]+)\.swiftmodule(?:/|$)")
OVERLAY_MODULE = re.compile(r"^\s*-\s*name:\s*(\S+)\s*$", re.M)


def module_in_slice(rels: set[str], module: str) -> bool:
    """A module can be loaded from the slice when its Swift module files are in it."""
    framework = f"System/Library/Frameworks/{module}.framework/Modules/"
    runtime = f"usr/lib/swift/{module}.swiftmodule/"
    return any(r.startswith(framework) or r.startswith(runtime) for r in rels)


def crossimport_closure(sdk: Path, rels: set[str]) -> set[str]:
    """`X.swiftcrossimport/*.swiftoverlay` tells the compiler to load an overlay
    (e.g. _AVKit_SwiftUI for VideoPlayer) when X and another module are both
    imported. The compiler's `.d` file doesn't list it, so a slice without it
    compiles on the full SDK and fails on device with "cannot find in scope".
    Add the crossimport files of every traced module (framework or runtime, with
    or without a .swiftmodule dir), but only those whose declared overlay modules
    are themselves in the slice: with `-enable-cross-import-overlays` the compiler
    fails with "no such module" on an overlay it cannot load."""
    found = set()
    for rel in rels:
        m = CROSSIMPORT_OWNER.match(rel)
        if not m:
            continue
        base, name = (m.group(1), m.group(2)) if m.group(1) else (m.group(3), m.group(4))
        cross = sdk / base / f"{name}.swiftcrossimport"
        if not cross.is_dir():
            continue
        for f in cross.rglob("*.swiftoverlay"):
            declared = OVERLAY_MODULE.findall(f.read_text(errors="replace"))
            if declared and all(module_in_slice(rels, d) for d in declared):
                found.add(str(f.relative_to(sdk)))
    return found


TBD_TARGET_LIST = re.compile(r"\[([^\[\]]*-ios[^\[\]]*)\]")


def add_arm64_to_tbd_targets(text: str) -> str:
    """iPhoneOS 27.2 .tbd files list only arm64e-ios / arm64e.x1-ios.
    Apple's ld links arm64 against them; LLVM TextAPI rejects the unknown
    `arm64e.x1` arch and lld needs an arm64 slice. Drop arm64e.x1 and give
    every arm64e-ios list an arm64-ios twin (same symbols)."""
    def fix(m: re.Match) -> str:
        toks = [t.strip() for t in m.group(1).split(",") if t.strip()]
        toks = [t for t in toks if not t.startswith("arm64e.x1-")]
        if "arm64e-ios" in toks and "arm64-ios" not in toks:
            toks.insert(0, "arm64-ios")
        return "[ " + ", ".join(toks) + " ]"
    return TBD_TARGET_LIST.sub(fix, text)


def normalize_tbds(out: Path) -> int:
    changed = 0
    for tbd in out.rglob("*.tbd"):
        text = tbd.read_text()
        fixed = add_arm64_to_tbd_targets(text)
        if fixed != text:
            tbd.write_text(fixed)
            changed += 1
    return changed


def tbd_reexports(text: str) -> list[str]:
    """Install names listed under a tbd's top-level `reexported-libraries:`."""
    block = re.search(r"^reexported-libraries:\n((?:[ -].*\n)+)", text, re.M)
    return re.findall(r"'(/[^']+)'", block.group(1)) if block else []


def install_name_to_tbd(name: str) -> str:
    rel = name.lstrip("/")
    return rel[: -len(".dylib")] + ".tbd" if rel.endswith(".dylib") else rel + ".tbd"


def reexport_closure(sdk: Path, rels: set[str]) -> set[str]:
    """lld loads every re-exported library of a linked tbd eagerly (ld64 does
    not), so the slice needs those tbds under their install-name paths."""
    found, todo = set(), [r for r in rels if r.endswith(".tbd")]
    while todo:
        rel = todo.pop()
        f = sdk / rel
        if not f.is_file():
            continue
        for name in tbd_reexports(f.read_text(errors="replace")):
            dep = install_name_to_tbd(name)
            if dep not in found and dep not in rels and (sdk / dep).is_file():
                found.add(dep)
                todo.append(dep)
    return found


class SliceMismatch(Exception):
    """The SDK doesn't hold the file the index expects (another Xcode version, or edited)."""


ZIP_DATE = (1980, 1, 1, 0, 0, 0)


def slice_file_bytes(sdk: Path, entry: dict) -> bytes:
    src = sdk / entry["path"]
    if not src.is_file():
        raise SliceMismatch(f"{entry['path']}: missing from {sdk}")
    data = src.read_bytes()
    if entry.get("transform") == "tbd-arm64":
        data = add_arm64_to_tbd_targets(data.decode()).encode()
    if hashlib.sha256(data).hexdigest() != entry["sha256"]:
        raise SliceMismatch(f"{entry['path']}: differs from the index (is this Xcode the pinned version?)")
    return data


def write_slice_zip(sdk: Path, index: dict, out: Path) -> int:
    """Writes the index's files from `sdk` to `out`; nothing is left at `out` on failure."""
    files = [e for e in index["entries"] if e["kind"] == "file"]
    partial = out.with_name(out.name + ".partial")
    try:
        with zipfile.ZipFile(partial, "w", zipfile.ZIP_DEFLATED, allowZip64=False) as z:
            for entry in sorted(files, key=lambda e: e["path"]):
                info = zipfile.ZipInfo(entry["path"], ZIP_DATE)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = (0o100000 | (entry["mode"] & 0o755)) << 16
                z.writestr(info, slice_file_bytes(sdk, entry))
        partial.replace(out)
    finally:
        partial.unlink(missing_ok=True)
    return len(files)


def zip_main(args: list[str]) -> int:
    try:
        out = Path(args[args.index("--zip") + 1])
        index = json.loads(Path(args[args.index("--index") + 1]).read_text())
        sdk = Path(args[-1])
    except (ValueError, IndexError):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        count = write_slice_zip(sdk, index, out)
    except SliceMismatch as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(json.dumps({"zip": str(out), "files": count, "bytes": out.stat().st_size}))
    return 0


def main() -> int:
    if "--zip" in sys.argv:
        return zip_main(sys.argv[1:])
    if len(sys.argv) < 4:
        print(__doc__, file=sys.stderr)
        return 2
    sdk, out = Path(sys.argv[1]), Path(sys.argv[2])
    prefixes = sdk_prefixes(sdk)
    rels = set(ALWAYS)
    for pattern in ALWAYS_GLOBS:
        rels |= {str(p.relative_to(sdk)) for p in sdk.glob(pattern)}
    for run in sys.argv[3:]:
        rels |= collect(Path(run), prefixes)
    rels |= modulemap_closure(sdk, rels)
    rels |= crossimport_closure(sdk, rels)
    rels |= reexport_closure(sdk, rels)
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    copied = sum(copy_rel(sdk, out, r) for r in sorted(rels))
    (out / ".slice-files.txt").write_text("\n".join(sorted(rels)) + "\n")
    tbds = normalize_tbds(out)
    print(json.dumps({"sdk": str(sdk), "out": str(out), "paths": len(rels),
                      "copied": copied, "tbds_normalized": tbds}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
