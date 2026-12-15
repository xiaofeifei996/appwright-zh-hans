#!/usr/bin/env python3
"""Copy an SDK index with its sdkVersion rewritten, for the Debug-only second catalog entry (-fake-sdk-pin).

usage: make_fake_pin.py <source index.json> <dest index.json> <fake version>

The fake version serves the same xip as the source, so a Debug build can exercise two catalog versions.
"""
import json
import sys
from pathlib import Path


def main(argv):
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    src, dest, version = Path(argv[1]), Path(argv[2]), argv[3]
    try:
        index = json.loads(src.read_text())
    except (OSError, ValueError) as error:
        print(f"make_fake_pin: can't read {src}: {error}", file=sys.stderr)
        return 1
    if index.get("sdkVersion") == version:
        print(f"make_fake_pin: {version} is the source's own version", file=sys.stderr)
        return 1
    dest.write_text(json.dumps({**index, "sdkVersion": version}, indent=2, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
