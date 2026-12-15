#!/usr/bin/env python3
"""Check that every autolink entry of an object file resolves inside an SDK slice.

usage: check-autolink.py <slice-dir> <obj>...

Reads LC_LINKER_OPTION (`otool -l`): every `-lX` must resolve to
usr/lib/swift/libX.tbd or usr/lib/libX.tbd, every `-framework X` to
System/Library/Frameworks/X.framework/X.tbd, and every library a resolved tbd
re-exports must exist under its install-name path (lld loads those eagerly).
Only libraries the full SDK ships count: an autolink entry the SDK itself can't resolve
(CoreAudioTypes, UIUtilities, SwiftUI's private re-exports) is ignored by the linker too.
The reference SDK is `xcrun --show-sdk-path --sdk <slice dir name>` (override: AUTOLINK_REFERENCE_SDK).
Prints what is unresolved and exits 1 if anything is.
"""
import os
import re
import subprocess
import sys
from pathlib import Path


def linker_options(obj: Path) -> list[list[str]]:
    out = subprocess.run(["otool", "-l", str(obj)], capture_output=True, text=True, check=True).stdout
    options, current = [], None
    for line in out.splitlines():
        line = line.strip()
        if line.startswith("cmd "):
            current = [] if line == "cmd LC_LINKER_OPTION" else None
            if current is not None:
                options.append(current)
        elif current is not None and (m := re.match(r"string #\d+ (.*)$", line)):
            current.append(m.group(1))
    return options


def requested_libraries(options: list[list[str]]) -> list[tuple[str, list[str]]]:
    """(label, candidate tbd paths) per request; -framework X is a two-string entry."""
    found = []
    for opt in options:
        if opt[:1] == ["-framework"] and len(opt) == 2:
            name = opt[1]
            found.append((f"-framework {name}", [f"System/Library/Frameworks/{name}.framework/{name}.tbd"]))
        elif len(opt) == 1 and opt[0].startswith("-l"):
            name = opt[0][2:]
            found.append((opt[0], [f"usr/lib/swift/lib{name}.tbd", f"usr/lib/lib{name}.tbd"]))
    return found


def tbd_reexports(text: str) -> list[str]:
    block = re.search(r"^reexported-libraries:\n((?:[ -].*\n)+)", text, re.M)
    return re.findall(r"'(/[^']+)'", block.group(1)) if block else []


def install_name_to_tbd(name: str) -> str:
    rel = name.lstrip("/")
    return rel[: -len(".dylib")] + ".tbd" if rel.endswith(".dylib") else rel + ".tbd"


def reference_sdk(slice_dir: Path) -> Path:
    override = os.environ.get("AUTOLINK_REFERENCE_SDK")
    if override:
        return Path(override)
    out = subprocess.run(["xcrun", "--show-sdk-path", "--sdk", slice_dir.resolve().name],
                         capture_output=True, text=True, check=True).stdout.strip()
    return Path(out)


def unresolved(slice_dir: Path, objs: list[Path], reference: Path | None = None) -> list[str]:
    reference = reference or reference_sdk(slice_dir)
    problems, checked = [], set()
    for obj in objs:
        for label, candidates in requested_libraries(linker_options(obj)):
            if not any((reference / c).is_file() for c in candidates):
                continue
            hit = next((c for c in candidates if (slice_dir / c).is_file()), None)
            if hit is None:
                problems.append(f"{obj.name}: {label} -> none of {candidates}")
                continue
            todo = [hit]
            while todo:
                rel = todo.pop()
                if rel in checked:
                    continue
                checked.add(rel)
                for name in tbd_reexports((slice_dir / rel).read_text(errors="replace")):
                    dep = install_name_to_tbd(name)
                    if not (reference / dep).is_file():
                        continue
                    if not (slice_dir / dep).is_file():
                        problems.append(f"{obj.name}: {label} re-exports {name} -> missing {dep}")
                    else:
                        todo.append(dep)
    return sorted(set(problems))


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    problems = unresolved(Path(sys.argv[1]), [Path(a) for a in sys.argv[2:]])
    for p in problems:
        print("UNRESOLVED", p)
    if not problems:
        print(f"autolink ok: {', '.join(Path(a).name for a in sys.argv[2:])}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
