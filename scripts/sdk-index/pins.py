#!/usr/bin/env python3
"""Read and update the SDK pins in SDKCatalog.swift, the one place the pinned versions live.

usage: pins.py read [<name> [<field>]] [--file F]    JSON of all pins; one pin; or one field
               (name: iphoneos|testing; for iphoneos this is the newest entry;
                field: sdkVersion|indexSHA256|resourceName; exit 1 if absent)
       pins.py resources [--file F]                  the resourceName of every pin that exists, one per line
       pins.py add --sdk-version V --sha256 H --resource-name R [--file F]
       pins.py update testing --sdk-version V --sha256 H --resource-name R [--file F]

The device SDKs are `static let iphoneos: [Pin] = [ Pin(...), ... ]`, newest first, one literal per version.
The Testing pin is an optional `static let testing = Pin(sdkName:…, sdkVersion:…, indexSHA256:…, resourceName:…)`.
`add` inserts an iphoneos entry in numeric version order, or replaces the entry of the same version; nothing
else is removed. `update` rewrites the three literals of the testing pin. Every command fails, leaving the file
untouched, on any `Pin(` literal it can't parse in exactly that shape.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Optional

DEFAULT_FILE = Path(__file__).resolve().parents[2] / "host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKCatalog.swift"
NAMES = ("iphoneos", "testing")
FIELDS = {"sdkVersion": "sdk_version", "indexSHA256": "index_sha256", "resourceName": "resource_name"}
PIN_CALL_RE = re.compile(r"\bPin\(")
LITERAL_BODY = (
    r'(?P<head>Pin\(\s*sdkName: "(?P<sdk_name>[A-Za-z0-9._-]+)",\s*'
    r'sdkVersion: ")(?P<sdk_version>[0-9.]+)'
    r'(?P<mid1>",\s*indexSHA256: ")(?P<index_sha256>[0-9a-f]{64})'
    r'(?P<mid2>",\s*resourceName: ")(?P<resource_name>[A-Za-z0-9._-]+)'
    r'(?P<tail>"\s*\))')
LIST_RE = re.compile(r"static let iphoneos: \[Pin\] = \[(?P<body>.*?)\n[ \t]*\]", re.DOTALL)
ENTRY_RE = re.compile(LITERAL_BODY)
TESTING_RE = re.compile(r"static let testing = " + LITERAL_BODY)
VERSION_RE = re.compile(r"[0-9]+(?:\.[0-9]+)*")
SHA_RE = re.compile(r"[0-9a-f]{64}")
RESOURCE_RE = re.compile(r"[A-Za-z0-9._-]+")


class PinError(Exception):
    pass


@dataclass(frozen=True)
class Pin:
    sdk_name: str
    sdk_version: str
    index_sha256: str
    resource_name: str


def version_key(version: str) -> tuple:
    return tuple(int(part) for part in version.split("."))


@dataclass(frozen=True)
class Parsed:
    """Every pin literal in a catalog, with where it sits in the text."""
    entries: tuple  # (re.Match, offset into the text) in file order
    list_body_end: int  # offset of the end of the iphoneos list body
    testing: Optional[re.Match]


def _pin_of(m: re.Match) -> Pin:
    return Pin(m.group("sdk_name"), m.group("sdk_version"), m.group("index_sha256"), m.group("resource_name"))


def _parse(text: str) -> Parsed:
    """Fails unless every `Pin(` call is a recognised literal inside the iphoneos list or the testing pin."""
    lst = LIST_RE.search(text)
    if lst is None:
        raise PinError("no `static let iphoneos: [Pin] = [...]` list in the catalog")
    base = lst.start("body")
    entries = tuple(ENTRY_RE.finditer(lst.group("body")))
    testing = TESTING_RE.search(text)
    recognised = len(entries) + (1 if testing else 0)
    if len(PIN_CALL_RE.findall(text)) != recognised:
        raise PinError("a Pin(...) literal is not in the shape pins.py recognises "
                       "(sdkName, sdkVersion, indexSHA256, resourceName; plain string literals; "
                       "in the iphoneos list or the testing pin)")
    leftovers = ENTRY_RE.sub("", lst.group("body"))
    if re.sub(r"[\s,]|//[^\n]*", "", leftovers):
        raise PinError("the iphoneos list holds something other than Pin literals")
    return Parsed(tuple((m, base) for m in entries), lst.end("body"), testing)


def read_pins(path: Path = DEFAULT_FILE) -> dict:
    return read_pins_text(Path(path).read_text())


def read_pins_text(text: str) -> dict:
    """{"iphoneos": [Pin, ...] newest first, "testing": Pin or None}."""
    parsed = _parse(text)
    device = sorted((_pin_of(m) for m, _ in parsed.entries), key=lambda p: version_key(p.sdk_version), reverse=True)
    return {"iphoneos": device, "testing": _pin_of(parsed.testing) if parsed.testing else None}


def newest_iphoneos(path: Path = DEFAULT_FILE) -> Pin:
    device = read_pins(path)["iphoneos"]
    if not device:
        raise PinError("no iphoneos pin")
    return device[0]


def _check(sdk_version: str, index_sha256: str, resource_name: str) -> None:
    for label, value, rx in (("sdk version", sdk_version, VERSION_RE), ("sha256", index_sha256, SHA_RE),
                             ("resource name", resource_name, RESOURCE_RE)):
        if not rx.fullmatch(value):
            raise PinError(f"bad {label}")


def _rewrite(text: str, m: re.Match, offset: int, sdk_version: str, index_sha256: str, resource_name: str) -> str:
    def at(group: str) -> int:
        return offset + m.start(group)
    return (text[:at("sdk_version")] + sdk_version + m.group("mid1") + index_sha256 + m.group("mid2")
            + resource_name + text[at("tail"):])


def add_pin(path: Path, sdk_version: str, index_sha256: str, resource_name: str) -> None:
    """Add an iphoneos entry in numeric version order, or replace the entry of the same version."""
    _check(sdk_version, index_sha256, resource_name)
    path = Path(path)
    text = path.read_text()
    parsed = _parse(text)
    for m, offset in parsed.entries:
        if m.group("sdk_version") == sdk_version:
            path.write_text(_rewrite(text, m, offset, sdk_version, index_sha256, resource_name))
            return
    literal = (f'Pin(sdkName: "iphoneos", sdkVersion: "{sdk_version}",\n'
               f'            indexSHA256: "{index_sha256}",\n'
               f'            resourceName: "{resource_name}"),')
    older = next(((m, o) for m, o in parsed.entries if version_key(m.group("sdk_version")) < version_key(sdk_version)), None)
    if older is not None:
        m, offset = older
        line_start = text.rfind("\n", 0, offset + m.start()) + 1
        indent = text[line_start:offset + m.start()]
        path.write_text(text[:line_start] + indent + literal + "\n" + text[line_start:])
        return
    last = parsed.entries[-1] if parsed.entries else None
    indent = "        "
    if last is not None:
        m, offset = last
        line_start = text.rfind("\n", 0, offset + m.start()) + 1
        indent = text[line_start:offset + m.start()]
    insert_at = parsed.list_body_end
    path.write_text(text[:insert_at].rstrip(" \t") + "\n" + indent + literal + text[insert_at:])


def update_pin(path: Path, name: str, sdk_version: str, index_sha256: str, resource_name: str) -> None:
    """Rewrite the three literals of the testing pin. The device SDK list changes through add_pin."""
    _check(sdk_version, index_sha256, resource_name)
    if name != "testing":
        raise PinError(f"only the testing pin is updated in place; use `add` for {name}")
    path = Path(path)
    text = path.read_text()
    m = _parse(text).testing
    if m is None:
        raise PinError(f"no pin named {name} in {path.name}")
    path.write_text(_rewrite(text, m, 0, sdk_version, index_sha256, resource_name))


def _json_pin(pin: Optional[Pin]):
    return None if pin is None else {"sdkName": pin.sdk_name, "sdkVersion": pin.sdk_version,
                                     "indexSHA256": pin.index_sha256, "resourceName": pin.resource_name}


def _all_pins(pins: dict) -> list:
    return [*pins["iphoneos"], *([pins["testing"]] if pins["testing"] else [])]


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    rd = sub.add_parser("read")
    rd.add_argument("name", nargs="?", choices=NAMES)
    rd.add_argument("field", nargs="?", choices=tuple(FIELDS))
    res = sub.add_parser("resources")
    add = sub.add_parser("add")
    up = sub.add_parser("update")
    up.add_argument("name", choices=("testing",))
    for p in (add, up):
        p.add_argument("--sdk-version", required=True)
        p.add_argument("--sha256", required=True)
        p.add_argument("--resource-name", required=True)
    for p in (rd, add, up, res):
        p.add_argument("--file", type=Path, default=DEFAULT_FILE)
    args = ap.parse_args(argv)
    try:
        if args.cmd == "add":
            add_pin(args.file, args.sdk_version, args.sha256, args.resource_name)
            return 0
        if args.cmd == "update":
            update_pin(args.file, args.name, args.sdk_version, args.sha256, args.resource_name)
            return 0
        pins = read_pins(args.file)
        if args.cmd == "resources":
            if not pins["iphoneos"]:
                raise PinError("no iphoneos pin")
            print("\n".join(p.resource_name for p in _all_pins(pins)))
            return 0
        if args.name is None:
            print(json.dumps({"iphoneos": [_json_pin(p) for p in pins["iphoneos"]],
                              "testing": _json_pin(pins["testing"])}, indent=1))
            return 0
        pin = pins["iphoneos"][0] if args.name == "iphoneos" and pins["iphoneos"] else (
            pins["testing"] if args.name == "testing" else None)
        if pin is None:
            raise PinError(f"no pin named {args.name}")
        print(json.dumps(_json_pin(pin), indent=1) if args.field is None else getattr(pin, FIELDS[args.field]))
    except PinError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
