# SDK index format (v1)

One index per component per Xcode release, built on a Mac by `scripts/sdk-index/build_sdk_index.py`
from the .xip and, for the first SDK index, the reference slice (`work/dist/slice/iphoneos`). It holds offsets and hashes, never
Apple file content. The app pins the sha256 of the exact bytes in `SDKCatalog`.

## Components
Format 1 holds two kinds of index, told apart only by the file name and the app's pin (no new key):
- **sdk**, `iphoneos-<ver>.json`: the `iPhoneOS.sdk` slice. `sdkPrefix` is the SDK dir. Its entry set comes
  from a slice (`--slice-dir`) or from the previous index (`--from-index`, with a paths-only `--report` of
  files that went missing or changed).
- **testing**, `iphoneos-<ver>-testing.json`: Swift Testing (`--component testing`). `sdkPrefix` is the
  platform's Developer dir (`…/iPhoneOS.platform/Developer`, the parent of `SDKs`), and entry paths are
  relative to it. The files are chosen from the archive by the globs in `components.py`; archive
  symlinks they match become file entries with `src`, and the directories are the files' parents.

Both builds take the same `Scan` of the .xip, so a driver can build them from one pass. `build_sdk_index.py --xip` takes a path or an https URL
(`http_range.py`, with the Apple cookie from the `APPLE_DOWNLOAD_COOKIE` environment variable).

## Encoding
Canonical JSON: UTF-8, sorted keys, no whitespace (`json.dumps(sort_keys=True,
separators=(",", ":"), ensure_ascii=False)`). The pin is the sha256 of the file bytes.

## Top level
| key | meaning |
|---|---|
| `format` | `1`. An unknown value fails as "update the app". |
| `sdkName`, `sdkVersion` | `"iphoneos"`, e.g. `"27.2"` (from the versioned `iPhoneOS<ver>.sdk` name). |
| `xcodeBuild` | `ProductBuildVersion` from `Xcode.app/Contents/version.plist`. |
| `sdkPrefix` | in-archive path of the real SDK dir (`…/SDKs/iPhoneOS.sdk`); entry paths are relative to it. |
| `xip` | `{url, size, contentOffset, contentLength}`: the xar `Content` heap data's absolute offset and length. |
| `totals` | `{downloadBytes, installedBytes, files}`: sum of needed `clen`, sum of final file sizes, file count. |
| `chunks[]` | needed pbzx chunks, sorted by `i`. |
| `entries[]` | files sorted by `hdr` (then path), then dirs and symlinks. |

## `chunks[]`
`{i, off, clen, ulen, uoff, raw}`: chunk number, absolute offset of its data in the .xip,
compressed and uncompressed length, offset of its output in the decompressed cpio stream, and
`raw` (`clen == ulen`, stored uncompressed). Other chunks are independent xz streams
(27.2: check type none, one LZMA2 filter).

## `entries[]`
- `file`: `{path, kind, mode, chunk, hdr, size, sha256, src?, transform?}`.
  - `hdr` is the odc cpio header's offset in the decompressed stream; `chunk` holds `hdr`.
    Every chunk from `chunk` to the one holding the entry's last data byte is in `chunks`.
  - `size` is the archive entry's data size. `sha256` is the hash of the bytes written,
    after `transform`.
  - `src` is the archive name of the header at `hdr`, present only when it isn't
    `sdkPrefix + "/" + path`. That happens when the slice path runs through an archive
    symlink, or when the file is a hardlink: Apple's cpio keeps a hardlink's data on its first
    link only, and later links carry a `NULLcanary` placeholder of the same size. Links are
    grouped by (dev, ino, size, nlink), because odc's 18-bit inode numbers collide.
    Several entries can share one `hdr`.
  - `transform: "tbd-arm64"`: apply `add_arm64_to_tbd_targets` (make-sdk-slice.py) before
    hashing and writing. It's set only when the transform changes the bytes.
- `dir`: `{path, kind, mode}`. `symlink`: `{path, kind, target}`. These come from the slice,
  not the archive, so they have no `hdr`. The 27.2 slice has no symlinks; the extractor
  dereferences archive symlinks into real files, like `make-sdk-slice.py`.

## Invariants (builder enforces, app validates)
- Paths are relative and NFC, with no empty, `.` or `..` component; no duplicate paths.
- Symlink targets are relative and resolve inside the root.
- Each file's chunk range is covered by `chunks`.

## 27.2
3,255 files, 375 dirs, 161 chunks in 61 contiguous runs, 308.7 MB to download, 83.1 MB
installed. 121 .tbd files are transformed.
