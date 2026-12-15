#!/usr/bin/env python3
"""Type-check an import of every cross-import overlay pair left in an SDK slice.

usage: check-overlay-pairs.py <slice-dir> <ios|sim>

Each `X.swiftcrossimport/Y.swiftoverlay` means "when X and Y are both imported, load an overlay".
With the on-device frontend's `-enable-cross-import-overlays`, an overlay file whose module is
missing from the slice turns a working `import X; import Y` into "no such module". This compiles
`import X` + `import Y` against the slice alone, with the flag on, for every pair whose two modules
are both in the slice (pairs with a module the slice lacks cannot be imported at all, so they are
only listed). Exits 1 if any checked pair fails.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TRIPLES = {"ios": "arm64-apple-ios17.0", "sim": "arm64-apple-ios17.0-simulator"}


def overlay_pairs(slice_dir: Path) -> list[tuple[str, str, Path]]:
    pairs = []
    for f in sorted(slice_dir.rglob("*.swiftoverlay")):
        owner = next((p for p in f.parents if p.name.endswith(".swiftcrossimport")), None)
        if owner is not None:
            pairs.append((owner.name.removesuffix(".swiftcrossimport"), f.stem, f.relative_to(slice_dir)))
    return pairs


def importable(slice_dir: Path, module: str) -> bool:
    framework = slice_dir / "System/Library/Frameworks" / f"{module}.framework" / "Modules"
    return framework.is_dir() or (slice_dir / "usr/lib/swift" / f"{module}.swiftmodule").is_dir()


def split_checkable(slice_dir: Path, pairs):
    checkable = [p for p in pairs if importable(slice_dir, p[0]) and importable(slice_dir, p[1])]
    return checkable, [p for p in pairs if p not in checkable]


def typecheck(slice_dir: Path, target: str, x: str, y: str, cache: Path, work: Path) -> subprocess.CompletedProcess:
    source = work / f"{x}_{y}.swift"
    source.write_text(f"import {x}\nimport {y}\n")
    frontend = subprocess.run(["xcrun", "-f", "swift-frontend"], capture_output=True, text=True, check=True).stdout.strip()
    return subprocess.run(
        [frontend, "-frontend", "-typecheck", str(source), "-target", TRIPLES[target], "-sdk", str(slice_dir),
         "-resource-dir", str(ROOT / "work/dist/resource-dir"), "-module-name", f"{x}_{y}_check", "-swift-version", "5",
         "-module-cache-path", str(cache), "-enable-cross-import-overlays", "-parse-as-library"],
        capture_output=True, text=True)


def main() -> int:
    if len(sys.argv) != 3 or sys.argv[2] not in TRIPLES:
        print(__doc__, file=sys.stderr)
        return 2
    slice_dir = Path(sys.argv[1]).resolve()
    checkable, skipped = split_checkable(slice_dir, overlay_pairs(slice_dir))
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for x, y, rel in checkable:
            result = typecheck(slice_dir, sys.argv[2], x, y, work / "cache", work)
            if result.returncode != 0:
                failures += 1
                first = next((l for l in result.stderr.splitlines() if "error" in l), result.stderr[:200])
                print(f"OVERLAY PAIR FAIL {x}+{y} ({rel}): {first}")
    print(f"overlay pairs: {len(checkable) - failures} ok, {failures} failed, {len(skipped)} skipped "
          f"(a module not in the slice: {', '.join(f'{x}+{y}' for x, y, _ in skipped) or 'none'})")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
