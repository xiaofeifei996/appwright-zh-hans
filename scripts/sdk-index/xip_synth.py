"""Build small synthetic .xip archives (xar + pbzx + odc cpio) for tests and fixtures."""
from __future__ import annotations

import hashlib
import lzma
import struct
import zlib
from dataclasses import dataclass
from typing import Iterable, Sequence

import xip_format as X

DIR, REG, LNK = 0o040755, 0o100644, 0o120777


def blob(seed: str, n: int) -> bytes:
    """Deterministic incompressible bytes."""
    out = b""
    while len(out) < n:
        out += hashlib.sha256(f"{seed}{len(out)}".encode()).digest()
    return out[:n]


def odc(path: str, mode: int, data: bytes = b"", ino: int = 1, nlink: int = 1) -> bytes:
    name = path.encode() + b"\0"
    hdr = b"070707%06o%06o%06o%06o%06o%06o%06o%011o%06o%011o" % (
        0, ino, mode, 0, 0, nlink, 0, 0, len(name), len(data))
    return hdr + name + data


@dataclass(frozen=True)
class SynthXip:
    data: bytes
    cpio: bytes
    content_off: int
    content_len: int
    chunks: tuple[tuple[int, int, int, int], ...]  # (file offset, csize, usize, uoff)
    headers: dict  # normalised name -> header offset in the cpio stream


def build_xip(entries: Sequence[tuple], cuts: Iterable[int] = (), chunk_bytes: int = 700,
              raw_chunks: Iterable[int] = (3,)) -> SynthXip:
    """entries: (name, mode, data[, ino, nlink]). Chunks are cut every `chunk_bytes` plus `cuts`;
    chunks listed in `raw_chunks` are stored raw, the rest as independent xz streams."""
    cpio, headers = b"", {}
    for name, mode, data, *meta in entries:
        headers[X.normalize_cpio_name(name)] = len(cpio)
        cpio += odc(name, mode, data, *meta)
    bounds = sorted({c for c in set(range(0, len(cpio), chunk_bytes)) | set(cuts) if 0 <= c < len(cpio)})
    bounds += [len(cpio)]
    raw_set = set(raw_chunks)
    pbzx, table = b"pbzx" + struct.pack(">Q", chunk_bytes), []
    for i, (a, b) in enumerate(zip(bounds, bounds[1:])):
        piece = cpio[a:b]
        comp = piece if i in raw_set else lzma.compress(piece, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC64)
        if len(comp) >= len(piece):
            comp = piece  # pbzx marks raw by csize == usize; never store an xz stream that size
        pbzx += struct.pack(">QQ", len(piece), len(comp))
        table.append((len(pbzx), len(comp), len(piece), a))
        pbzx += comp
    metadata = b"<metadata/>"
    toc_xml = (
        "<xar><toc>"
        f"<file id='1'><name>Metadata</name><data><length>{len(metadata)}</length><offset>0</offset>"
        f"<size>{len(metadata)}</size><encoding style='application/octet-stream'/></data></file>"
        f"<file id='2'><name>Content</name><data><length>{len(pbzx)}</length><offset>{len(metadata)}</offset>"
        f"<size>{len(pbzx)}</size><encoding style='application/octet-stream'/></data></file>"
        "</toc></xar>").encode()
    toc = zlib.compress(toc_xml)
    header = struct.pack(">4sHHQQI", b"xar!", 28, 1, len(toc), len(toc_xml), 1)
    content_off = 28 + len(toc) + len(metadata)
    chunks = tuple((content_off + o, c, u, uo) for o, c, u, uo in table)
    return SynthXip(header + toc + metadata + pbzx, cpio, content_off, len(pbzx), chunks, headers)


# --------------------------------------------------------------------------
# A small SDK-shaped sample shared by the builder tests and the Swift fixture.

APP = "Xcode.app"
DEV = f"{APP}/Contents/Developer/Platforms/iPhoneOS.platform/Developer"
SDKS = f"{DEV}/SDKs"
ROOT = f"{SDKS}/iPhoneOS.sdk"  # Apple ships the real dir unversioned
TBD_IN = (
    "--- !tapi-tbd\ntbd-version: 4\ntargets: [ arm64e-ios, arm64e.x1-ios ]\n"
    "install-name: '/System/Library/Frameworks/Big.framework/Big'\nexports:\n"
    "  - targets: [ arm64e-ios, arm64e.x1-ios ]\n    symbols: [ _big ]\n...\n")
VERSION_PLIST = (
    '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
    "<key>ProductBuildVersion</key><string>99A123</string></dict></plist>\n").encode()


def testing_entries() -> list[tuple]:
    """Swift Testing files beside the SDK, as Xcode lays them out under iPhoneOS.platform/Developer, plus
    decoys the globs must skip. One Info.plist is a hardlink of the other (data on the first link only) and
    one framework binary is an archive symlink to a dylib."""
    fw, mods = f"{DEV}/Library/Frameworks/Testing.framework", f"{DEV}/Library/Frameworks/Testing.framework/Modules"
    plist = blob("testing-plist", 300)
    return [
        (f"./{DEV}/Library", DIR, b""), (f"./{DEV}/Library/Frameworks", DIR, b""), (f"./{fw}", DIR, b""),
        (f"./{fw}/Testing", REG, blob("testing-bin", 800)),
        (f"./{fw}/Info.plist", REG, plist, 88, 2),
        (f"./{mods}/Testing.swiftmodule/arm64-apple-ios.swiftmodule", REG, blob("tm-arm", 400)),
        (f"./{mods}/Testing.swiftmodule/arm64-apple-ios.swiftinterface", REG, blob("tm-iface", 350)),
        (f"./{mods}/Testing.swiftmodule/x86_64-apple-ios-simulator.swiftmodule", REG, blob("tm-x86", 400)),
        (f"./{mods}/Testing.swiftcrossimport/Foundation.swiftoverlay", REG, blob("overlay", 120)),
        (f"./{DEV}/Library/Frameworks/_Testing_Foundation.framework/Info.plist", REG,
         b"NULLcanary".ljust(len(plist), b"\0"), 88, 2),
        (f"./{DEV}/Library/Frameworks/_Testing_Foundation.framework/_Testing_Foundation", LNK,
         b"../../../usr/lib/lib_TestingInterop.dylib"),
        (f"./{DEV}/usr/lib/lib_TestingInterop.dylib", REG, blob("interop", 600)),
        (f"./{DEV}/usr/lib/libother.dylib", REG, blob("other", 300)),
        (f"./{DEV}/Library/Frameworks/XCTest.framework/XCTest", REG, blob("xctest", 500)),
    ]


def sample_entries(with_testing: bool = True) -> list[tuple]:
    big_h = blob("big.h", 3000)
    decoy = blob("foo", 300) + b"070707" + b"0" * 70 + blob("foo2", 300)  # looks like a header
    e = [(".", DIR, b""), (f"./{APP}", DIR, b""), (f"./{APP}/Contents", DIR, b""),
         (f"./{APP}/Contents/version.plist", REG, VERSION_PLIST)]
    e += [(f"./{APP}/Contents/Applications/App{i}.app/f", REG, blob(f"app{i}", 400)) for i in range(4)]
    e += [(f"./{APP}/Contents/Applications/Collide.h", REG, blob("collide", 300), 77, 2)]  # odc inodes wrap
    e += [(f"./{SDKS}", DIR, b""),
          (f"./{ROOT}", DIR, b""),
          (f"./{ROOT}/SDKSettings.json", REG, b'{"Version":"99.0"}\n'),
          (f"./{ROOT}/System", DIR, b""), (f"./{ROOT}/System/Library", DIR, b""),
          (f"./{ROOT}/System/Library/Frameworks", DIR, b""),
          (f"./{ROOT}/System/Library/Frameworks/Big.framework", DIR, b""),
          (f"./{ROOT}/System/Library/Frameworks/Big.framework/Big.tbd", REG, TBD_IN.encode()),
          (f"./{ROOT}/System/Library/Frameworks/Big.framework/Headers", DIR, b""),
          (f"./{ROOT}/System/Library/Frameworks/Big.framework/Headers/Big.h", REG, big_h),
          (f"./{ROOT}/System/Library/Frameworks/Unused.framework/Unused", REG, blob("unused", 2600)),  # a gap
          (f"./{ROOT}/usr", DIR, b""), (f"./{ROOT}/usr/lib", DIR, b""),
          (f"./{ROOT}/usr/lib/data.bin", REG, blob("data", 500), 77, 2),
          (f"./{ROOT}/usr/lib/swift", DIR, b""),
          (f"./{ROOT}/usr/lib/swift/Foo.swiftmodule", REG, decoy),
          (f"./{ROOT}/usr/lib/swift/shims", DIR, b""),
          (f"./{ROOT}/usr/lib/swift/shims/a.h", REG, blob("a.h", 200)),
          (f"./{ROOT}/usr/lib/swift/shims/b.h", REG, blob("b.h", 200)),
          (f"./{ROOT}/usr/lib/swiftlink", LNK, b"swift"),
          # Apple's cpio keeps a hardlink's data on its first link; later links carry a placeholder
          (f"./{ROOT}/usr/lib/zalias.bin", REG, b"NULLcanary".ljust(500, b"\0"), 77, 2),
          (f"./{ROOT}/usr/lib/unneeded.dylib", REG, blob("unneeded", 1500))]
    e += [(f"./{SDKS}/iPhoneOS99.0.sdk", LNK, b"iPhoneOS.sdk")]
    e += [(f"./{APP}/Contents/Developer/Toolchains/T{i}/f", REG, blob(f"t{i}", 400)) for i in range(4)]
    if with_testing:
        e += testing_entries()  # after everything the SDK fixture covers, so its offsets don't move
    e += [("TRAILER!!!", 0, b"")]  # Apple's trailer carries mode 0
    return e


def sample_xip(entries: Sequence[tuple] = None) -> SynthXip:
    entries = sample_entries() if entries is None else entries
    probe = build_xip(entries, chunk_bytes=1 << 30)  # one chunk: just to learn header offsets
    a_h = probe.headers[f"{ROOT}/usr/lib/swift/shims/a.h"]
    return build_xip(entries, cuts=[a_h + 30], chunk_bytes=900, raw_chunks=(3,))


def write_sample_slice(out, transform) -> None:
    """The slice the sample xip should install to: dereferenced files, plus one symlink."""
    import os
    from pathlib import Path
    data = {X.normalize_cpio_name(n): d for n, _m, d, *_ in sample_entries()}
    rel = lambda p: data[f"{ROOT}/{p}"]  # noqa: E731
    files = {
        "SDKSettings.json": rel("SDKSettings.json"),
        "System/Library/Frameworks/Big.framework/Big.tbd": transform(TBD_IN).encode(),
        "System/Library/Frameworks/Big.framework/Headers/Big.h": rel("System/Library/Frameworks/Big.framework/Headers/Big.h"),
        "usr/lib/swift/Foo.swiftmodule": rel("usr/lib/swift/Foo.swiftmodule"),
        "usr/lib/swiftlink/shims/a.h": rel("usr/lib/swift/shims/a.h"),
        "usr/lib/zalias.bin": rel("usr/lib/data.bin"),
        "usr/lib/data.bin": rel("usr/lib/data.bin"),
    }
    root = Path(out)
    for p, d in files.items():
        (root / p).parent.mkdir(parents=True, exist_ok=True)
        (root / p).write_bytes(d)
    os.symlink("swift", root / "usr/lib/current")
