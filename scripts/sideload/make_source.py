#!/usr/bin/env python3
"""Generate an AltStore/SideStore source.json from a built IPA.

usage: SIDELOAD_PUBLIC_BASE=https://host/<prefix> python3 -I make_source.py --ipa X.ipa --notes "..."
           --history sideload/versions.json --out-source source.json [--out-history PATH]
           [--max-versions N] [--screenshots-dir DIR]

The base URL (which carries a secret path prefix) comes from the environment, not argv, and is only
expanded into source.json; the committed history stores relative object paths.
sourceURL, downloadURL, iconURL and the screenshot URLs (<base>/screenshots/<file>) all derive from that one base.
Optional env: SIDELOAD_WEBSITE, the source's website, a plain metadata field (default https://apps.blackpaw.studio).

Field names follow https://faq.altstore.io/developers/make-a-source plus the top-level `identifier` that
SideStore requires (https://github.com/SideStore/sidestore-source-types/blob/main/types/source.d.ts).

Permissions are derived from the IPA (Info.plists + signed entitlements), never by hand:
AltStore refuses to install when appPermissions disagrees with the binary. Stdlib only.
"""
import argparse
import datetime
import json
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

DEVELOPER = "Blackpaw Studio"
SOURCE_NAME = "Blackpaw Studio"
SOURCE_IDENTIFIER = "studio.blackpaw.source"
SOURCE_SUBTITLE = "Open-source apps from Blackpaw Studio"
SOURCE_DESCRIPTION = (
    "Open-source iOS apps from Blackpaw Studio. Each one is built from the public repositories linked "
    "on its page."
)
DEFAULT_WEBSITE = "https://apps.blackpaw.studio"
PUBLIC_BASE = "https://apps.blackpaw.studio"  # the public source; any other base is the private dev channel
DEV_SOURCE_NAME = SOURCE_NAME + " (Dev)"
DEV_SOURCE_SUBTITLE = "Private test builds, not the public source"
REPO_URL = "https://github.com/blackpaw-studio/appwright"
APP_SUBTITLE = "Build SwiftUI apps on your iPhone"
APP_DESCRIPTION = (
    "{name} builds SwiftUI apps on your iPhone. Write Swift in the editor, compile it on the device with "
    "the real Swift compiler, and run the result as its own app. An optional AI agent can write, build and "
    "fix the code for you; it uses your own API key (Anthropic, OpenAI, DeepSeek, OpenRouter or a server "
    "you run), and the key stays in the Keychain.\n\n"
    "On first run {name} downloads Apple's iOS SDK from Apple with your Apple ID (about 309 MB), and apps "
    "you build are signed with a certificate you import from SideStore, AltStore or a .p12 file.\n\n"
    "Open source under AGPL-3.0: " + REPO_URL
)
TINT = "#5B8DEF"
DEFAULT_MAX_VERSIONS = 5
LAUNCH_NEWS = {
    "title": "{name} is open source",
    "identifier": "appwright-open-source",
    "caption": "Build SwiftUI apps on your iPhone, with an optional AI agent. Source and privacy policy are public.",
    "date": "2026-12-10",
}
DEFAULT_SCREENSHOTS_DIR = Path(__file__).resolve().parents[2] / "site" / "screenshots"
IGNORED_ENTITLEMENTS = frozenset({"application-identifier", "com.apple.developer.team-identifier"})


class SourceError(Exception):
    pass


# ---- pure parts ----

def union_entitlements(entitlement_dicts):
    keys = {k for d in entitlement_dicts for k in d} - IGNORED_ENTITLEMENTS
    return sorted(keys)


def union_privacy(plists):
    out = {}
    for plist in plists:
        for key, value in plist.items():
            if key.startswith("NS") and key.endswith("UsageDescription") and key not in out:
                out[key] = value
    return dict(sorted(out.items()))


def check_versions_match(plists):
    pairs = {(p.get("CFBundleShortVersionString"), p.get("CFBundleVersion")) for p in plists}
    if len(pairs) != 1 or None in next(iter(pairs)):
        raise SourceError(f"app and appex versions disagree or are missing: {sorted(map(str, pairs))}")
    return next(iter(pairs))


def _build_number(entry):
    try:
        return int(entry["buildVersion"])
    except (KeyError, ValueError) as e:
        raise SourceError(f"non-numeric buildVersion in {entry!r}") from e


def merge_versions(history, new):
    """New list, newest first. Same build as the newest replaces it; anything not above the newest is rejected."""
    new_build = _build_number(new)
    rest = list(history)
    if rest:
        newest = _build_number(rest[0])
        if new_build < newest:
            raise SourceError(f"build {new_build} is lower than the newest published build {newest}")
        if new_build == newest:
            rest = rest[1:]
    return [new] + rest


def prune_versions(versions, max_versions):
    """The newest `max_versions` entries (the list is newest first)."""
    if max_versions < 1:
        raise SourceError(f"--max-versions must be at least 1, got {max_versions}")
    return list(versions)[:max_versions]


def png_size(path):
    """(width, height) from a PNG's IHDR chunk, or SourceError for anything else."""
    head = Path(path).read_bytes()[:24]
    if len(head) < 24 or head[:8] != b"\x89PNG\r\n\x1a\n" or head[12:16] != b"IHDR":
        raise SourceError(f"{path} is not a PNG")
    return struct.unpack(">II", head[16:24])


def screenshot_entries(directory, base_url):
    """iPhone screenshots for every PNG in `directory`, in file-name order. A missing directory means none."""
    folder = Path(directory)
    if not folder.is_dir():
        return []
    base = base_url.rstrip("/")
    entries = []
    for png in sorted(folder.glob("*.png")):
        width, height = png_size(png)
        entries.append({"imageURL": f"{base}/{png.name}", "width": width, "height": height})
    return entries


def new_entry(info, notes, ipa_name, size, stamp):
    """A history entry; downloadURL is a path relative to the public base so the history is safe to commit."""
    return {
        "version": info["version"],
        "buildVersion": info["build"],
        "date": stamp,
        "localizedDescription": notes,
        "downloadURL": f"ipa/{ipa_name}",
        "size": size,
        "minOSVersion": info["min_os"],
    }


def expand_versions(versions, base):
    return [{**v, "downloadURL": v["downloadURL"] if "://" in v["downloadURL"]
             else f"{base}/{v['downloadURL'].lstrip('/')}"} for v in versions]


def build_source(base_url, app_name, bundle_id, versions, entitlements, privacy,
                 website=DEFAULT_WEBSITE, screenshots=()):
    base = base_url.rstrip("/")
    versions = expand_versions(versions, base)
    app = {
        "name": app_name,
        "bundleIdentifier": bundle_id,
        "developerName": DEVELOPER,
        "subtitle": APP_SUBTITLE,
        "localizedDescription": APP_DESCRIPTION.format(name=app_name),
        "iconURL": f"{base}/icon.png",
        "tintColor": TINT,
        "category": "developer",
        "versions": versions,
        "appPermissions": {"entitlements": entitlements, "privacy": privacy},
    }
    if screenshots:
        app["screenshots"] = list(screenshots)
    is_public = base == PUBLIC_BASE
    return {
        "name": SOURCE_NAME if is_public else DEV_SOURCE_NAME,
        "identifier": SOURCE_IDENTIFIER,
        "sourceURL": f"{base}/source.json",
        "subtitle": SOURCE_SUBTITLE if is_public else DEV_SOURCE_SUBTITLE,
        "description": SOURCE_DESCRIPTION,
        "website": website,
        "iconURL": f"{base}/icon.png",
        "tintColor": TINT,
        "apps": [app],
        "news": [{**LAUNCH_NEWS, "title": LAUNCH_NEWS["title"].format(name=app_name),
                  "tintColor": TINT, "url": REPO_URL, "appID": bundle_id}],
    }


# ---- IPA inspection ----

def _extract(ipa, dest):
    subprocess.run(["ditto", "-x", "-k", str(ipa), str(dest)], check=True)


def _bundles(payload_app):
    return [payload_app, *sorted((payload_app / "PlugIns").glob("*.appex"))]


def _signed_entitlements(bundle, run=subprocess.run):
    proc = run(["codesign", "-d", "--entitlements", ":-", "--xml", str(bundle)], capture_output=True)
    if proc.returncode != 0:
        raise SourceError(f"codesign failed on {bundle.name}: {proc.stderr.decode(errors='replace').strip()}")
    if not proc.stdout.strip():
        return {}
    return plistlib.loads(proc.stdout)


def inspect_ipa(ipa):
    with tempfile.TemporaryDirectory(prefix="sideload-") as tmp:
        _extract(ipa, tmp)
        apps = list((Path(tmp) / "Payload").glob("*.app"))
        if len(apps) != 1:
            raise SourceError(f"expected exactly one .app in Payload/, found {len(apps)}")
        bundles = _bundles(apps[0])
        plists = [plistlib.loads((b / "Info.plist").read_bytes()) for b in bundles]
        version, build = check_versions_match(plists)
        main = plists[0]
        return {
            "name": main.get("CFBundleDisplayName") or main["CFBundleName"],
            "bundle_id": main["CFBundleIdentifier"],
            "version": version,
            "build": build,
            "min_os": main.get("MinimumOSVersion", "17.0"),
            "entitlements": union_entitlements([_signed_entitlements(b) for b in bundles]),
            "privacy": union_privacy(plists),
        }


def _load_history(path):
    p = Path(path)
    return json.loads(p.read_text()) if p.exists() else []


def _write_json(path, data):
    Path(path).write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")


def main(argv=None, now=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--ipa", required=True)
    ap.add_argument("--notes", required=True)
    ap.add_argument("--history", required=True)
    ap.add_argument("--out-source", required=True)
    ap.add_argument("--out-history", help="defaults to overwriting --history")
    ap.add_argument("--max-versions", type=int, default=DEFAULT_MAX_VERSIONS,
                    help="keep only the newest N versions (default %(default)s)")
    ap.add_argument("--screenshots-dir", default=str(DEFAULT_SCREENSHOTS_DIR),
                    help="PNG iPhone screenshots listed in the source (default site/screenshots)")
    args = ap.parse_args(argv)

    base = os.environ.get("SIDELOAD_PUBLIC_BASE", "").rstrip("/")
    if not base:
        raise SourceError("SIDELOAD_PUBLIC_BASE is not set")
    info = inspect_ipa(args.ipa)
    stamp = (now or datetime.datetime.now(datetime.timezone.utc)).strftime("%Y-%m-%dT%H:%M:%SZ")
    new = new_entry(info, args.notes, Path(args.ipa).name, os.path.getsize(args.ipa), stamp)
    versions = prune_versions(merge_versions(_load_history(args.history), new), args.max_versions)
    website = os.environ.get("SIDELOAD_WEBSITE", "").rstrip("/") or DEFAULT_WEBSITE
    source = build_source(base, info["name"], info["bundle_id"], versions,
                          info["entitlements"], info["privacy"], website=website,
                          screenshots=screenshot_entries(args.screenshots_dir, f"{base}/screenshots"))
    _write_json(args.out_source, source)
    _write_json(args.out_history or args.history, versions)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SourceError as e:
        print(f"make-source: {e}", file=sys.stderr)
        sys.exit(2)
