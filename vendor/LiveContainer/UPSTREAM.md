# Vendored LiveContainer runtime

Source of every file under this directory except `PATCHES.md`, `UPSTREAM.md`, `LICENSES/` and `Shim/`.

| Component | Upstream | Pin |
|---|---|---|
| LiveContainer | https://github.com/LiveContainer/LiveContainer | `f7965ef83fe281f008de180c2ac4a90f093451f9` (nightly 2026-11-27) |
| litehook (LC submodule) | https://github.com/LiveContainer/litehook | `a7e9f599d7f0b3d77008ad62bf10cb10dab6eca9` |
| OpenSSL.xcframework (not committed) | https://github.com/krzyzanowskim/OpenSSL/releases/download/3.6.5000/OpenSSL.xcframework.zip | sha256 `f50188506490c643715489217d32e458d06cee5579399ff616f0ce2038169fea` |

Paths are the same as upstream (litehook files keep their `litehook/` prefix). OpenSSL lands in
`Dependencies/` (gitignored) via `scripts/fetch-lc-deps.sh`, which `scripts/build-device-ipa.sh` runs.

## Re-vendor
```sh
git clone https://github.com/LiveContainer/LiveContainer lc
git -C lc checkout f7965ef83fe281f008de180c2ac4a90f093451f9
git -C lc submodule update --init litehook      # lands on a7e9f599
scripts/vendor-lc.sh lc --check                 # lists exactly the files PATCHES.md names
```
`scripts/vendor-lc.sh lc` (no flag) overwrites the vendored files with pristine upstream; re-apply
`PATCHES.md` afterwards. To move the pin, change `LC_PIN`/`LITEHOOK_PIN` in the script and here.
