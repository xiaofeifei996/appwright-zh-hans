#!/usr/bin/env python3
"""Spike 2a step 1: dependency closure of Xcode's macro plugins, checked against an iOS SDK.

For each Mach-O given (plugins + the host swift-syntax dylibs they pull in), list its
LC_*_DYLIB load commands and every bound import (chained fixups) with the library it binds to, then
check each symbol against (a) the exports of the bundled host dylibs, or (b) the
exports of every .tbd in the given iOS SDK. Prints a markdown report.

usage: macro-deps.py <iOS SDK path> <host dylib dir> <mach-o>...
"""
import re
import subprocess
import sys
from pathlib import Path

OBJC_PREFIXES = {
    "objc-classes": ["_OBJC_CLASS_$_", "_OBJC_METACLASS_$_"],
    "objc-eh-types": ["_OBJC_EHTYPE_$_"],
    "objc-ivars": ["_OBJC_IVAR_$_"],
}
TOKEN = re.compile(r"'([^']*)'|([^\s,\[\]']+)")


def tbd_exports(path: Path) -> set[str]:
    """Exported symbol names from a tbd-v4 file (symbols, weak-symbols, objc-*)."""
    out, key, in_exports = set(), None, False
    for line in path.read_text(errors="replace").splitlines():
        top = re.match(r"^(\S[^:]*):", line)
        if top:
            in_exports = top.group(1) in ("exports", "reexports")
            key = None
        m = re.match(r"^\s+-?\s*([a-z-]+):\s*(.*)$", line)
        body = line
        if m:
            key, body = m.group(1), m.group(2)
        if not in_exports or key not in ("symbols", "weak-symbols", "thread-local-symbols", *OBJC_PREFIXES):
            continue
        for q, u in TOKEN.findall(body):
            name = q or u
            if not name:
                continue
            for prefix in OBJC_PREFIXES.get(key, [""]):
                out.add(prefix + name)
    return out


def sdk_exports(sdk: Path) -> set[str]:
    syms = set()
    for tbd in sdk.rglob("*.tbd"):
        syms |= tbd_exports(tbd)
    return syms


def macho_exports(path: Path) -> set[str]:
    res = subprocess.run(["nm", "-gUj", str(path)], capture_output=True, text=True, check=True)
    return set(res.stdout.split())


def load_commands(path: Path) -> list[tuple[str, str]]:
    res = subprocess.run(["otool", "-l", str(path)], capture_output=True, text=True, check=True)
    cmds, cur = [], None
    for line in res.stdout.splitlines():
        s = line.strip()
        if s.startswith("cmd "):
            cur = s.split()[1]
        elif s.startswith("name ") and cur and "DYLIB" in cur and cur != "LC_ID_DYLIB":
            cmds.append((cur.replace("LC_", "").replace("_DYLIB", ""), s.split()[1]))
    return cmds


def imports(path: Path) -> list[tuple[str, str, bool]]:
    """Unique (library, symbol, weak) binds from the chained fixups (`nm -u` misses most)."""
    res = subprocess.run(["dyld_info", "-fixups", str(path)], capture_output=True, text=True, check=True)
    seen: dict[tuple[str, str], bool] = {}
    for line in res.stdout.splitlines():
        m = re.search(r"\bbind\s+([^/\s]+)/(\S+)( \[weak-import\])?", line)
        if m:
            key = (m.group(1), m.group(2))
            seen[key] = seen.get(key, True) and bool(m.group(3))
    return [(lib, sym, weak) for (lib, sym), weak in seen.items()]


def main() -> None:
    sdk, host = Path(sys.argv[1]), Path(sys.argv[2])
    files = [Path(p) for p in sys.argv[3:]]
    ios = sdk_exports(sdk)
    bundled = {p.stem: macho_exports(p) for p in host.glob("*.dylib")}
    bundled |= {p.stem: macho_exports(p) for p in files}
    print(f"iOS SDK: {sdk} ({len(ios)} exported symbols)\n")
    for f in files:
        print(f"## {f.name} ({f.stat().st_size:,} B)\n")
        print("Load commands: " + ", ".join(f"{k.lower()} `{n}`" for k, n in load_commands(f)) + "\n")
        missing = []
        by_lib: dict[str, int] = {}
        for lib, sym, weak in imports(f):
            by_lib[lib] = by_lib.get(lib, 0) + 1
            pool = bundled.get(lib) if lib in bundled else ios
            if sym not in pool:
                missing.append((lib, sym, weak))
        print("Imports: " + ", ".join(f"{k} {v}" for k, v in sorted(by_lib.items(), key=lambda x: -x[1])) + "\n")
        if missing:
            print(f"**Not exported by iOS SDK / bundle: {len(missing)}**\n")
            for lib, sym, weak in missing:
                print(f"- `{sym}` from {lib}{' (weak)' if weak else ''}")
            print()
        else:
            print("All imports resolve against the iOS SDK + bundled host dylibs.\n")


if __name__ == "__main__":
    main()
