"""Check an index against its archive using only what the index itself lists.

This is what the app has to do: it knows the chunks and each file's header offset, nothing else.
Used by the 27.2 regression; kept apart so a synthetic archive can test it without Apple.
"""
from __future__ import annotations

import hashlib

import xip_format as X


def bad_files(index: dict, reader: X.RangeReader) -> list[str]:
    """Paths whose bytes, read via the index's chunks and `hdr`, don't match size, sha256 or archive name.
    Files that need a tbd transform are skipped (the hash is of the transformed bytes)."""
    stream = {c["i"]: X.decode_chunk(reader, X.Chunk(c["i"], c["off"], c["clen"], c["ulen"], c["uoff"]))
              for c in index["chunks"]}
    spans = [(c["uoff"], c["uoff"] + c["ulen"], stream[c["i"]]) for c in index["chunks"]]

    def cpio(start: int, end: int) -> bytes:
        out = b"".join(data[max(start, lo) - lo:min(end, hi) - lo] for lo, hi, data in spans if max(start, lo) < min(end, hi))
        if len(out) != end - start:
            raise ValueError("bytes outside the chunks the index lists")
        return out

    bad = []
    for e in (e for e in index["entries"] if e["kind"] == "file"):
        try:
            namesize = int(cpio(e["hdr"] + 59, e["hdr"] + 65), 8)
            status, h = X.parse_header(cpio(e["hdr"], e["hdr"] + X.ODC_LEN + namesize), 0)
            data = cpio(e["hdr"] + h.data_off, e["hdr"] + h.next_off)
        except (ValueError, X.FormatError):
            bad.append(e["path"])
            continue
        archive_name = e.get("src", f"{index['sdkPrefix']}/{e['path']}")
        ok = status == "ok" and h.path == archive_name and len(data) == e["size"]
        if ok and "transform" not in e:
            ok = hashlib.sha256(data).hexdigest() == e["sha256"]
        if not ok:
            bad.append(e["path"])
    return sorted(bad)
