"""Parse an Xcode .xip without extracting it: xar header and TOC, pbzx chunk table, odc cpio.

Promoted from the xip Range-probe spike (branch leo/xip-range-probe-7261); only the parse
and walk code lives here. A .xip is a xar archive (28-byte header, zlib TOC, heap) whose
"Content" file is a pbzx stream of independent xz chunks (raw when csize == usize)
holding an odc cpio of Xcode.app.
"""
from __future__ import annotations

import bisect
import lzma
import os
import posixpath
import re
import struct
import zlib
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from typing import Iterable, Iterator, Optional, Protocol

XAR_HEADER_LEN = 28
PBZX_PREAMBLE = 12  # "pbzx" + 8-byte flags
PBZX_CHUNK_HEADER = 16
MAX_TOC_BYTES = 64 << 20
TRAILER = "TRAILER!!!"
S_IFMT, S_IFREG, S_IFDIR, S_IFLNK = 0o170000, 0o100000, 0o040000, 0o120000
VALID_MODE_TYPES = {0o100000, 0o040000, 0o120000, 0o020000, 0o060000, 0o010000, 0o140000}
ODC_LEN = 76
MAX_NAMESIZE = 4096
OCT_RE = re.compile(rb"[0-7]{70}")
MAGIC_RE = re.compile(rb"070707")


class FormatError(Exception):
    pass


class RangeReader(Protocol):
    def read_range(self, start: int, length: int) -> bytes: ...


class LocalFile:
    """RangeReader over a file on local disk (opened read-only)."""

    def __init__(self, path: str):
        self._fd = os.open(path, os.O_RDONLY)
        self.total_size = os.fstat(self._fd).st_size

    def read_range(self, start: int, length: int) -> bytes:
        data = os.pread(self._fd, length, start)
        if len(data) != length:
            raise FormatError(f"short read at {start}: {len(data)}/{length}")
        return data

    def close(self) -> None:
        os.close(self._fd)


class BytesReader:
    """RangeReader over an in-memory archive (tests, fixtures)."""

    def __init__(self, data: bytes):
        self._data = data
        self.total_size = len(data)

    def read_range(self, start: int, length: int) -> bytes:
        data = self._data[start:start + length]
        if len(data) != length:
            raise FormatError(f"short read at {start}: {len(data)}/{length}")
        return data


# --------------------------------------------------------------------------
# xar


@dataclass(frozen=True)
class XarContent:
    offset: int  # absolute offset of the file's data in the .xip
    length: int
    size: int
    encoding: str


def parse_xar_header(raw: bytes) -> tuple[int, int, int]:
    """Return (header_size, toc_compressed_len, toc_uncompressed_len)."""
    if len(raw) < XAR_HEADER_LEN:
        raise FormatError("xar header truncated")
    magic, hsize, _ver, toc_c, toc_u, _alg = struct.unpack(">4sHHQQI", raw[:XAR_HEADER_LEN])
    if magic != b"xar!":
        raise FormatError("not a xar archive (bad magic)")
    if toc_c > MAX_TOC_BYTES or toc_u > 4 * MAX_TOC_BYTES:
        raise FormatError("implausible xar TOC size")
    return hsize, toc_c, toc_u


def parse_toc(toc_xml: bytes, heap_start: int) -> dict[str, XarContent]:
    """Top-level files of the TOC keyed by name, offsets made absolute."""
    toc = ET.fromstring(toc_xml).find("toc")
    if toc is None:
        raise FormatError("xar TOC has no <toc>")
    files = {}
    for f in toc.findall("file"):
        name, data = f.findtext("name"), f.find("data")
        if not name or data is None:
            continue
        enc = data.find("encoding")
        files[name] = XarContent(
            offset=heap_start + int(data.findtext("offset", "0")),
            length=int(data.findtext("length", "0")),
            size=int(data.findtext("size", "0")),
            encoding=enc.get("style", "") if enc is not None else "")
    return files


def read_xar_files(reader: RangeReader) -> dict[str, XarContent]:
    hsize, toc_c, toc_u = parse_xar_header(reader.read_range(0, XAR_HEADER_LEN))
    toc = zlib.decompress(reader.read_range(hsize, toc_c))
    if len(toc) != toc_u:
        raise FormatError("xar TOC length mismatch")
    return parse_toc(toc, hsize + toc_c)


# --------------------------------------------------------------------------
# pbzx chunk table


@dataclass(frozen=True)
class Chunk:
    idx: int
    offset: int  # absolute offset of the chunk data in the .xip
    csize: int
    usize: int
    uoff: int  # offset of the chunk's output in the concatenated cpio stream

    @property
    def raw(self) -> bool:
        return self.csize == self.usize


class ChunkTable:
    def __init__(self, triples: Iterable[tuple[int, int, int]]):
        chunks, uoff = [], 0
        for i, (off, cs, us) in enumerate(triples):
            chunks.append(Chunk(i, off, cs, us, uoff))
            uoff += us
        self.chunks: tuple[Chunk, ...] = tuple(chunks)
        self.total_usize = uoff
        self._uoffs = [c.uoff for c in chunks]

    def chunk_at(self, uoff: int) -> int:
        return min(bisect.bisect_right(self._uoffs, uoff) - 1, len(self.chunks) - 1)


def walk_chunks(reader: RangeReader, content: XarContent) -> ChunkTable:
    """Read every pbzx chunk header (16-byte reads); serial, since each offset depends on the last."""
    if content.length < PBZX_PREAMBLE + PBZX_CHUNK_HEADER:
        raise FormatError("Content too short for pbzx")
    if reader.read_range(content.offset, 4) != b"pbzx":
        raise FormatError("Content is not a pbzx stream")
    triples, pos = [], PBZX_PREAMBLE
    while pos + PBZX_CHUNK_HEADER <= content.length:
        usize, csize = struct.unpack(">QQ", reader.read_range(content.offset + pos, PBZX_CHUNK_HEADER))
        data_pos = pos + PBZX_CHUNK_HEADER
        if csize == 0 or usize == 0 or data_pos + csize > content.length:
            raise FormatError(f"corrupt pbzx chunk header at +{pos}")
        triples.append((content.offset + data_pos, csize, usize))
        pos = data_pos + csize
    return ChunkTable(triples)


def decode_chunk(reader: RangeReader, c: Chunk) -> bytes:
    raw = reader.read_range(c.offset, c.csize)
    out = raw if c.raw else lzma.LZMADecompressor(format=lzma.FORMAT_XZ).decompress(raw)
    if len(out) != c.usize:
        raise FormatError(f"chunk {c.idx}: decompressed {len(out)} bytes, expected {c.usize}")
    return out


# --------------------------------------------------------------------------
# cpio (odc)


@dataclass(frozen=True)
class Header:
    mode: int
    filesize: int
    path: str
    data_off: int  # relative to header start
    next_off: int
    ino: int = 0
    nlink: int = 1
    dev: int = 0


@dataclass(frozen=True)
class Entry:
    name: str  # archive name, normalised (no leading "./", no trailing "/")
    mode: int
    size: int
    header_off: int  # offsets in the concatenated (uncompressed) cpio stream
    data_off: int
    link: Optional[str]
    ino: int = 0
    nlink: int = 1
    dev: int = 0

    @property
    def link_key(self) -> tuple[int, int, int, int]:
        """Groups the links of one file. odc inode numbers are 18 bits and collide across a large
        archive, so size and link count are part of the key."""
        return self.dev, self.ino, self.size, self.nlink

    @property
    def kind(self) -> int:
        return self.mode & S_IFMT

    @property
    def data_end(self) -> int:
        return self.data_off + self.size


def normalize_cpio_name(name: str) -> str:
    while name.startswith("./"):
        name = name[2:]
    return "" if name == "." else name.rstrip("/")


def parse_header(buf, pos: int):
    """Return (status, Header|None); status is 'ok', 'bad' or 'short' (need more bytes)."""
    raw = bytes(buf[pos:pos + ODC_LEN])
    if len(raw) < 6:
        return "short", None
    if raw[:6] != b"070707":
        return "bad", None
    if len(raw) < ODC_LEN:
        return "short", None
    if not OCT_RE.fullmatch(raw[6:]):
        return "bad", None
    dev, ino, mode, nlink = int(raw[6:12], 8), int(raw[12:18], 8), int(raw[18:24], 8), int(raw[36:42], 8)
    namesize, filesize = int(raw[59:65], 8), int(raw[65:76], 8)
    if not 2 <= namesize <= MAX_NAMESIZE or filesize >= 1 << 40:
        return "bad", None
    if mode & S_IFMT not in VALID_MODE_TYPES and not (mode == 0 and namesize == len(TRAILER) + 1):
        return "bad", None  # only the trailer may carry mode 0
    name_end = pos + ODC_LEN + namesize
    if len(buf) < name_end:
        return "short", None
    name = bytes(buf[pos + ODC_LEN:name_end])
    if name[-1] != 0 or 0 in name[:-1]:
        return "bad", None
    try:
        text = name[:-1].decode("utf-8")
    except UnicodeDecodeError:
        return "bad", None
    if any(ord(ch) < 0x20 for ch in text) or (mode == 0 and text != TRAILER):
        return "bad", None
    data_off = ODC_LEN + namesize
    path = TRAILER if text == TRAILER else normalize_cpio_name(text)
    return "ok", Header(mode, filesize, path, data_off, data_off + filesize, ino, nlink, dev)


def find_first_entry(buf, start: int = 0) -> tuple[Optional[Header], int]:
    """Resync to the first valid header at/after `start` that is followed by another valid header."""
    pos = start
    while True:
        m = MAGIC_RE.search(buf, pos)
        if not m:
            return None, max(start, len(buf) - 5)
        status, h = parse_header(buf, m.start())
        if status == "short":
            return None, m.start()
        if status == "ok":
            nxt = m.start() + h.next_off
            if nxt >= len(buf) or parse_header(buf, nxt)[0] != "bad":
                return h, m.start()
        pos = m.start() + 1


def iter_entries(chunks: Iterable[tuple[int, bytes]]) -> Iterator[Entry]:
    """Stream cpio entries from consecutive decompressed chunks (uoff, data).

    The first header is found by resync (a run may start mid-entry). File data is
    skipped, never buffered, except symlink targets.
    """
    buf, base, pos = b"", 0, 0
    started = synced = False
    skip = 0
    for uoff, data in chunks:
        if not started:
            base, started = uoff, True
        buf = buf[pos:] + data
        base, pos = base + pos, 0
        while True:
            if not synced:
                h, found = find_first_entry(buf, pos)
                pos = found
                if h is None:
                    break
                synced = True
            if skip:
                take = min(skip, len(buf) - pos)
                pos, skip = pos + take, skip - take
                if skip:
                    break
            status, h = parse_header(buf, pos)
            if status == "short":
                break
            if status == "bad":
                raise FormatError(f"bad cpio header at stream offset {base + pos}")
            is_link = h.mode & S_IFMT == S_IFLNK
            if is_link and pos + h.data_off + h.filesize > len(buf):
                break
            header_off = base + pos
            link = (bytes(buf[pos + h.data_off:pos + h.data_off + h.filesize]).decode("utf-8", "replace")
                    if is_link else None)
            yield Entry(h.path, h.mode, h.filesize, header_off, header_off + h.data_off, link, h.ino, h.nlink,
                        h.dev)
            if h.path == TRAILER:
                return
            skip = h.next_off - h.data_off
            pos += h.data_off


def resolve_path(path: str, entries: dict[str, Entry], max_hops: int = 40) -> Optional[str]:
    """Walk `path` component by component through archive symlinks; the real path, or None."""
    queue, cur, hops = path.split("/"), "", 0
    while queue:
        comp = queue.pop(0)
        if comp in ("", "."):
            continue
        if comp == "..":
            cur = posixpath.dirname(cur)
            continue
        nxt = f"{cur}/{comp}" if cur else comp
        e = entries.get(nxt)
        if e is not None and e.kind == S_IFLNK:
            hops += 1
            if hops > max_hops or not e.link or e.link.startswith("/"):
                return None
            queue = e.link.split("/") + queue
            continue
        cur = nxt
    return cur
