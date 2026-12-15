#!/usr/bin/env python3
"""Group an SDK slice's bytes by owner and diff against a baseline.

usage: slice-sizes.py <slice-dir> [--baseline <json>] [--json <out>] [--top N]

Owners: System/Library/Frameworks/<X>.framework -> "X"; usr/lib/swift/<X> (overlay
.tbd/.swiftmodule/.swiftinterface/.swiftcrossimport) and usr/lib/swift/libswift<X>.tbd
-> "X"; usr/include/<x> -> "include/<x>"; everything else -> "other".
"""
import argparse
import json
import re
import sys
from pathlib import Path


def owner(rel: str) -> str:
    parts = rel.split("/")
    if rel.startswith("System/Library/Frameworks/") and len(parts) > 3:
        return parts[3].removesuffix(".framework")
    if rel.startswith("System/Library/PrivateFrameworks/") and len(parts) > 3:
        return "private:" + parts[3].removesuffix(".framework")
    if rel.startswith("usr/lib/swift/") and len(parts) > 3:
        name = parts[3]
        m = re.match(r"lib(?:swift)?(.+)\.tbd$", name)
        if m:
            return m.group(1).lstrip("_")
        return re.sub(r"\.(swiftmodule|swiftcrossimport)$", "", name).lstrip("_")
    if rel.startswith("usr/lib/swift/"):
        return "swift-runtime"
    if rel.startswith("usr/include/") and len(parts) > 3:
        return "include/" + parts[2]
    return "other"


def sizes(slice_dir: Path) -> dict:
    groups: dict[str, int] = {}
    files = 0
    for f in slice_dir.rglob("*"):
        if f.is_file() and f.name != ".slice-files.txt":
            groups[owner(str(f.relative_to(slice_dir)))] = groups.get(owner(str(f.relative_to(slice_dir))), 0) + f.stat().st_size
            files += 1
    return {"files": files, "total": sum(groups.values()), "groups": dict(sorted(groups.items()))}


def mb(n: int) -> str:
    return f"{n / 1e6:.2f}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("slice")
    ap.add_argument("--baseline")
    ap.add_argument("--json")
    ap.add_argument("--top", type=int, default=0)
    a = ap.parse_args()
    cur = sizes(Path(a.slice))
    base = None
    if a.baseline:
        base = json.loads(Path(a.baseline).read_text()).get(Path(a.slice).name)
    if a.json:
        Path(a.json).write_text(json.dumps(cur, indent=1, sort_keys=True) + "\n")
    name = Path(a.slice).name
    print(f"{name}: {cur['files']} files, {mb(cur['total'])} MB" +
          (f" (baseline {base['files']} files, {mb(base['total'])} MB; delta {mb(cur['total'] - base['total'])} MB)" if base else ""))
    keys = set(cur["groups"]) | set(base["groups"] if base else {})
    rows = []
    for k in keys:
        c = cur["groups"].get(k, 0)
        b = base["groups"].get(k, 0) if base else 0
        rows.append((c - b if base else c, k, b, c))
    rows.sort(reverse=True)
    if a.top:
        rows = rows[: a.top]
    print("| group | baseline MB | now MB | delta MB |\n|---|---|---|---|")
    for delta, k, b, c in rows:
        print(f"| {k} | {mb(b)} | {mb(c)} | {mb(c - b)} |")
    return 0


if __name__ == "__main__":
    sys.exit(main())
