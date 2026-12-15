#!/usr/bin/env python3
"""Open the PR that adds a new SDK index (and Testing index) to the public repo.

usage: open_pr.py --detect <json> --sdk-index <json> --testing-index <json> --report <json> --verify-log <file>
                  [--toolchain <json>] [--dry-run] [--repo OWNER/NAME] [--scratch-root DIR] [--base REF]

Makes a scratch worktree at origin/main on branch sdk-index/<ref>, copies in the index files, moves the SDK
pin to the catalog with pins.py add (older SDKs stay listed), commits, checks that the branch is exactly one commit that touches only the expected paths,
pushes and runs `gh pr create` (a draft when verification failed, with the log tail in a collapsed block).
A leftover local branch, worktree or remote branch (without a PR) from an earlier failed run is replaced, and
the scratch worktree and local branch are removed afterwards, success or not. --base other than origin/main
is for --dry-run only. With nothing different from main it opens nothing and says "reproduces". --dry-run
prints the body and every command without running any of them (no token needed).

GH_TOKEN (a fine-grained PAT) is read from the environment, set by `op run` from an op:// reference; it is
passed to the push and `gh` steps only through their environment, never argv, and scrubbed from errors.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import string
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Mapping, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))
import diagnostics  # noqa: E402
import pins  # noqa: E402

DEFAULT_REPO = "blackpaw-studio/appwright"
BASE = "origin/main"
CATALOG_PATH = "host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKCatalog.swift"
INDEX_DIR = "scripts/sdk-index"
TEMPLATE = Path(__file__).resolve().parent / "pr_body.md.tmpl"
MAX_PATHS_SHOWN = 200
MAX_ADDED_SHOWN = 50
LARGE_ADDITION_FILES = 500
LARGE_ADDITION_BYTES = 20 * 1024 * 1024
LOG_TAIL_LINES = 60
MAX_LOG_TAIL_CHARS = 6000
VERIFY_RE = re.compile(r"^VERIFY RESULT: (pass|fail)\s*$", re.MULTILINE)
CONTROL_RE = re.compile(r"[\x00-\x1f\x7f]")

Command = list


class OpenPRError(Exception):
    pass


@dataclass(frozen=True)
class Inputs:
    detect: Mapping
    sdk_path: Path
    testing_path: Path
    report: Mapping
    verify_log: str
    toolchain: Optional[Mapping] = None  # toolchain_check.py's result; None when the caller has none


@dataclass(frozen=True)
class Result:
    status: str  # "opened" | "dry-run" | "reproduces"
    commands: tuple = ()
    body: str = ""


def verify_passed(log_text: str) -> bool:
    """Only an explicit, final `VERIFY RESULT: pass` counts."""
    found = VERIFY_RE.findall(log_text)
    return bool(found) and found[-1] == "pass"


def _plain(text: str) -> str:
    """One line of inert text: no control characters, no backticks to close a fence."""
    return CONTROL_RE.sub(" ", text).replace("`", "'")


def _paths_block(paths, limit: int = MAX_PATHS_SHOWN) -> str:
    paths = list(paths)
    if not paths:
        return ""
    shown = [_plain(p) for p in paths[:limit]]
    more = len(paths) - len(shown)
    tail = f"\n… and {more:,} more" if more > 0 else ""
    return "```\n" + "\n".join(shown) + tail + "\n```"


def _index_row(name: str, index: Mapping) -> str:
    t = index["totals"]
    dirs = sum(1 for e in index["entries"] if e["kind"] == "dir")
    return (f"| `{name}` | {t['files']:,} | {dirs:,} | {len(index['chunks']):,} | {t['downloadBytes']:,} B | "
            f"{t['installedBytes']:,} B |")


HOME_DIR_RE = re.compile(r"/(?:Users|home)/[^/\s]+")


def redact_home(text: str) -> str:
    """The runner's home directory and any /Users/<name> or /home/<name> become ~."""
    home = str(Path.home())
    if len(home) > 1:
        text = text.replace(home, "~")
    return HOME_DIR_RE.sub("~", text)


def _log_tail(log_text: str) -> str:
    """The compiler's diagnostics first, then the end of the log without `time -l` stats."""
    return _plain_log(redact_home(diagnostics.failure_report(log_text, LOG_TAIL_LINES)[-MAX_LOG_TAIL_CHARS:]))


UNKNOWN_TOOLCHAIN = {"status": "unknown", "reason": "no toolchain check result"}


def large_addition(report: Mapping) -> bool:
    """More new SDK files than a person should merge unread: draft it so someone looks."""
    return (len(report.get("added", [])) > LARGE_ADDITION_FILES
            or report.get("addedBytes", 0) > LARGE_ADDITION_BYTES)


def large_addition_note(report: Mapping) -> str:
    if not large_addition(report):
        return ""
    return (f"**Large SDK addition. This PR is a draft.** The new SDK has {len(report['added']):,} files "
            f"({report.get('addedBytes', 0):,} bytes) the previous index lacks; the limit is "
            f"{LARGE_ADDITION_FILES} files or {LARGE_ADDITION_BYTES // (1024 * 1024)} MB. The index is built in "
            "full: review the list below and decide whether to merge.\n\n")


def toolchain_unverified(toolchain: Optional[Mapping]) -> bool:
    """Fail closed: anything but a definite ok or newer (unknown, missing, malformed) is a draft."""
    return not toolchain or toolchain.get("status") not in ("ok", "newer")


def app_compiler_unavailable(toolchain: Optional[Mapping]) -> bool:
    """The comparison is known, but verify didn't compile with the app's own compiler (frontend kit missing,
    hash mismatch, none configured). A report without a `verifier` field counts as unavailable."""
    return not toolchain_unverified(toolchain) and toolchain.get("verifier") != "app"


def app_verified(toolchain: Optional[Mapping], verify_passed_: bool) -> bool:
    """Verify passed with the app's own compiler: the only state that can make a PR ready."""
    return verify_passed_ and not toolchain_unverified(toolchain) and not app_compiler_unavailable(toolchain)


def needs_toolchain_bump(toolchain: Optional[Mapping], verify_passed_: bool) -> bool:
    """The SDK's compiler is newer than the app's and the app's compiler didn't verify it."""
    return bool(toolchain) and toolchain.get("status") == "newer" and not app_verified(toolchain, verify_passed_)


def toolchain_note(toolchain: Optional[Mapping], verify_passed_: bool) -> str:
    """What leads the body: how the SDK's compiler compares with the app's and what verify proved."""
    if toolchain_unverified(toolchain):
        toolchain = {**UNKNOWN_TOOLCHAIN, **(toolchain or {}), "status": "unknown"}
        return (f"**Warning:** Could not compare the SDK's compiler with the app's ({_plain(str(toolchain.get('reason', 'unknown')))}). "
                "Check the toolchain by hand before merging.\n\n")
    newer = toolchain["status"] == "newer"
    sdk, app = (_plain(toolchain.get("sdkCompiler", "?")), _plain(toolchain.get("appCompiler", "?")))
    if app_compiler_unavailable(toolchain):
        reason = _plain(str(toolchain.get("verifierReason") or "no reason given"))
        built = f"Built by {sdk}; the app's compiler is {app}. " if newer else ""
        return (f"{built}**The app's compiler was not available:** {reason}. Verification could not run with it, "
                "so this PR is a draft.\n\n")
    if not newer:
        return ""
    if verify_passed_:
        return f"Built by {sdk}; verified with the app's compiler {app}.\n\n"
    return (f"Built by {sdk}; the app's compiler is {app}. "
            "Moving to this SDK needs an app release with a rebuilt toolchain.\n\n")


def _plain_log(text: str) -> str:
    return CONTROL_RE.sub(lambda m: "\n" if m.group() == "\n" else " ", text).replace("```", "'''")


def file_names(detect: Mapping) -> tuple[str, str]:
    return f"iphoneos-{detect['sdkVersion']}.json", f"iphoneos-{detect['sdkVersion']}-testing.json"


RC_REF_RE = re.compile(r"-rc(\d+)$")


def rc_number(detect: Mapping) -> Optional[int]:
    """The candidate number when detect's ref names a release candidate (<version>-rc<N>), else None."""
    m = RC_REF_RE.search(detect["ref"])
    return int(m.group(1)) if m else None


def release_label(detect: Mapping) -> str:
    n = rc_number(detect)
    return detect["xcodeVersion"] if n is None else f"{detect['xcodeVersion']} release candidate {n}"


def superseded_prs(query: Callable[[Command], str], repo: str, detect: Mapping) -> list:
    """Open PRs from this job's own branches (same repo, sdk-index/<version>[-rc<N>]) for the new release's
    Xcode version, other than the new branch itself; a newer ref of the version supersedes them."""
    listing = json.loads(query(["gh", "pr", "list", "--repo", repo, "--state", "open", "--limit", "100",
                                "--json", "number,headRefName,url,isCrossRepository"]) or "[]")
    own = re.compile(rf"sdk-index/{re.escape(detect['xcodeVersion'])}(-rc\d+)?")
    return [pr for pr in listing if isinstance(pr, dict) and not pr.get("isCrossRepository")
            and own.fullmatch(str(pr.get("headRefName"))) and pr["headRefName"] != f"sdk-index/{detect['ref']}"]


def render_body(inputs: Inputs, verified: bool, has_testing_pin: bool = False) -> str:
    sdk, testing = (json.loads(p.read_bytes()) for p in (inputs.sdk_path, inputs.testing_path))
    sdk_name, testing_name = file_names(inputs.detect)
    missing, changed = inputs.report.get("missing", []), inputs.report.get("changed", [])
    report = ""
    if missing:
        report += f"**Missing from the new archive ({len(missing):,}).** Left out of the index:\n\n{_paths_block(missing)}\n\n"
    if changed:
        report += f"**Changed content ({len(changed):,}).** Same path, different hash:\n\n{_paths_block(changed)}\n\n"
    added = inputs.report.get("added", [])
    if added:
        report += (f"**Added files ({len(added):,}).** New in this SDK, beside already-indexed files "
                   f"({inputs.report.get('addedBytes', 0):,} bytes installed):\n\n"
                   f"{_paths_block(added, MAX_ADDED_SHOWN)}\n\n")
    if not report:
        report = "No missing, changed or added files."
    if app_compiler_unavailable(inputs.toolchain):
        verification = ("**Verification incomplete. This PR is a draft.** The samples were compiled with the runner's Xcode only "
                        "(see the first paragraph); the log tail below shows how that went.")
        log_section = f"<details>\n<summary>Verification log (diagnostics, then tail)</summary>\n\n```\n{_log_tail(inputs.verify_log)}\n```\n\n</details>"
    elif verified:
        verification = "**Verification passed:** the SDK installs from the new index and the samples compile against it."
        log_section = ""
    else:
        verification = ("**Verification failed. This PR is a draft.** A toolchain or SDK mismatch is the usual cause; "
                        "see the diagnostics and log tail below.")
        log_section = f"<details>\n<summary>Verification log (diagnostics, then tail)</summary>\n\n```\n{_log_tail(inputs.verify_log)}\n```\n\n</details>"
    pin_note = "" if has_testing_pin else (f"The Testing index (`{testing_name}`) is added but not pinned in the app yet.")
    d = inputs.detect
    n = rc_number(d)
    rc_banner = large_addition_note(inputs.report) + ("" if n is None else (
        f"**This is a release candidate (RC {n}), not a final Xcode release.** Merging adds the RC's SDK "
        "index to the catalog. A newer RC or the final will replace this PR automatically.\n\n"))
    return string.Template(TEMPLATE.read_text()).substitute(
        toolchain_note=toolchain_note(inputs.toolchain, verified), rc_banner=rc_banner, verification=verification, xcode_version=_plain(d["xcodeVersion"]), xcode_build=_plain(d["xcodeBuild"]),
        sdk_version=_plain(d["sdkVersion"]), url=_plain(d["url"]), xip_size=f"{sdk['xip']['size']:,}",
        index_rows="\n".join([_index_row(sdk_name, sdk), _index_row(testing_name, testing)]),
        pin_note=pin_note, report=report, log_section=log_section).strip() + "\n"



def _differs_from_main(inputs: Inputs, read_main: Callable[[str], Optional[bytes]], main_catalog: str) -> bool:
    sdk_name, testing_name = file_names(inputs.detect)
    sdk_bytes = inputs.sdk_path.read_bytes()
    for name, data in ((sdk_name, sdk_bytes), (testing_name, inputs.testing_path.read_bytes())):
        if read_main(f"{INDEX_DIR}/{name}") != data:
            return True
    want = pins.Pin("iphoneos", inputs.detect["sdkVersion"], hashlib.sha256(sdk_bytes).hexdigest(),
                    sdk_name.removesuffix(".json"))
    return want not in pins.read_pins_text(main_catalog)["iphoneos"]


@dataclass(frozen=True)
class Plan:
    stale: tuple  # clears what an earlier failed run left behind; each step may fail harmlessly
    prepare: tuple  # worktree, files, pin, commit
    publish: tuple  # push, PR
    cleanup: tuple  # always runs; each step may fail harmlessly
    expected_paths: frozenset
    branch: str

    @property
    def all(self) -> tuple:
        return self.stale + self.prepare + self.publish + self.cleanup


def plan_commands(inputs: Inputs, repo_root: Path, scratch: Path, repo: str, draft: bool, body_file: Path,
                  base: str = BASE, needs_bump: bool = False, large: bool = False) -> Plan:
    d = inputs.detect
    branch = f"sdk-index/{d['ref']}"
    sdk_name, testing_name = file_names(d)
    sha = hashlib.sha256(inputs.sdk_path.read_bytes()).hexdigest()
    index_dir, catalog = scratch / INDEX_DIR, scratch / CATALOG_PATH
    title = f"chore: SDK index for Xcode {release_label(d)} ({d['xcodeBuild']})"
    title += " (needs toolchain bump)" if needs_bump else ""
    title += " (large SDK addition)" if large else ""
    git = ["git", "-C", str(repo_root)]
    pr = ["gh", "pr", "create", "--repo", repo, "--base", "main", "--head", branch, "--title", title,
          "--body-file", str(body_file)]
    listing_name = sdk_name.removesuffix(".json") + "-paths.txt"
    paths = (f"{INDEX_DIR}/{sdk_name}", f"{INDEX_DIR}/{testing_name}", f"{INDEX_DIR}/{listing_name}", CATALOG_PATH)
    remove_worktree = [*git, "worktree", "remove", "--force", str(scratch)]
    return Plan(
        stale=(remove_worktree, ["rm", "-rf", str(scratch)], [*git, "worktree", "prune"],
               [*git, "branch", "-D", branch]),
        prepare=(
            [*git, "fetch", "origin", "main"],
            [*git, "worktree", "add", "-b", branch, str(scratch), base],
            ["cp", str(inputs.sdk_path), str(index_dir / sdk_name)],
            ["cp", str(inputs.testing_path), str(index_dir / testing_name)],
            ["cp", str(inputs.sdk_path.with_name(listing_name)), str(index_dir / listing_name)],
            ["python3", "-I", str(index_dir / "pins.py"), "add", "--sdk-version", d["sdkVersion"],
             "--sha256", sha, "--resource-name", sdk_name.removesuffix(".json"), "--file", str(catalog)],
            ["git", "-C", str(scratch), "add", "--", *paths],
            ["git", "-C", str(scratch), "commit", "-m", title],
        ),
        publish=(
            # A remote branch with no PR is what an earlier run died with: replace it (the guard above has
            # just proven this branch is the one verified commit).
            ["git", "-C", str(scratch), "-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential",
             "push", "--force", f"https://github.com/{repo}.git", branch],
            pr + (["--draft"] if draft else []),
        ),
        cleanup=(remove_worktree, [*git, "branch", "-D", branch]),
        expected_paths=frozenset(paths), branch=branch)


def check_before_push(query: Callable[[Command], str], repo_root: Path, plan: Plan, base: str) -> None:
    """The pushed branch must be exactly one commit on `base` that touches only the expected paths."""
    git = ["git", "-C", str(repo_root)]
    count = query([*git, "rev-list", "--count", f"{base}..{plan.branch}"]).strip()
    if count != "1":
        raise OpenPRError(f"{plan.branch} must be exactly 1 commit on {base}, found {count or 'an unreadable count'}")
    changed = {p for p in query([*git, "diff", "--name-only", f"{base}..{plan.branch}"]).splitlines() if p}
    if not changed:
        raise OpenPRError(f"{plan.branch} has no changes against {base}")
    extra = sorted(changed - plan.expected_paths)
    if extra:
        raise OpenPRError(f"{plan.branch} touches unexpected paths: {', '.join(extra[:5])}")


NEEDS_TOKEN = ("push", "pr")


def _scrub(text: str, token: str) -> str:
    return text.replace(token, "***") if token else text


def real_runner(token: str) -> Callable[[Command, Mapping], None]:
    def run(argv: Command, env: Mapping) -> None:
        out = subprocess.run(argv, env=dict(env), capture_output=True, text=True, check=False)
        if out.returncode != 0:
            raise OpenPRError(f"{argv[0]} {' '.join(a for a in argv[1:4])} failed: "
                              f"{_scrub((out.stderr or out.stdout).strip()[-400:], token)}")
    return run


def real_query(argv: Command) -> str:
    out = subprocess.run(argv, capture_output=True, text=True, check=False)
    if out.returncode != 0:
        raise OpenPRError(f"{argv[0]} {' '.join(argv[3:5])} failed: {out.stderr.strip()[-300:]}")
    return out.stdout


def _tolerant(runner: Callable[[Command, Mapping], None], argv: Command, env: Mapping) -> None:
    try:
        runner(argv, env)
    except OpenPRError:
        pass  # nothing stale to clear, or already gone


def run(inputs: Inputs, *, dry_run: bool, runner: Callable[[Command, Mapping], None],
        query: Callable[[Command], str], repo_root: Path, read_main: Callable[[str], Optional[bytes]], main_catalog: str, scratch_root: Path, env: Mapping,
        out: Callable[[str], None], repo: str = DEFAULT_REPO, base: str = BASE) -> Result:
    d = inputs.detect
    if not dry_run and base != BASE:
        raise OpenPRError(f"--base {base} is for --dry-run only: a real run is based on {BASE}")
    sdk_version = json.loads(inputs.sdk_path.read_bytes())["sdkVersion"]
    if sdk_version != d["sdkVersion"]:
        raise OpenPRError(f"detect sdkVersion {d['sdkVersion']} does not match the index's {sdk_version}")
    if not _differs_from_main(inputs, read_main, main_catalog):
        out(f"reproduces: the Xcode {d['xcodeVersion']} indexes and pin are identical to {base}; no PR")
        return Result("reproduces")
    verified = verify_passed(inputs.verify_log)
    has_testing_pin = pins.read_pins_text(main_catalog)["testing"] is not None
    body = render_body(inputs, verified, has_testing_pin)
    scratch = scratch_root / f"sdk-index-{d['ref']}"
    body_file = scratch_root / f"sdk-index-{d['ref']}.body.md"
    bump = needs_toolchain_bump(inputs.toolchain, verified)
    large = large_addition(inputs.report)
    is_draft = large or not app_verified(inputs.toolchain, verified)
    plan = plan_commands(inputs, repo_root, scratch, repo, draft=is_draft, body_file=body_file, base=base,
                         needs_bump=bump, large=large)
    commands = plan.all
    if dry_run:
        try:
            older = superseded_prs(query, repo, d)
        except (OpenPRError, ValueError):
            older = []
            out("could not list open PRs to supersede")
        for pr in older:
            out(f"would close #{pr['number']} ({pr['headRefName']}) as superseded by {plan.branch}, and delete its branch")
        out("== PR body ==\n" + body + "== commands (not run; stale-state clearing may fail harmlessly) ==\n"
            + "\n".join(" ".join(c) for c in commands)
            + f"\n== before the push: {base}..{plan.branch} must be 1 commit touching only: "
            + ", ".join(sorted(plan.expected_paths)))
        return Result("dry-run", tuple(tuple(c) for c in commands), body)
    token = env.get("GH_TOKEN", "")
    if not token:
        raise OpenPRError("GH_TOKEN is not set (run under op run with the PAT reference)")
    scratch_root.mkdir(parents=True, exist_ok=True)
    body_file.write_text(body)
    plain_env = {k: v for k, v in env.items() if k != "GH_TOKEN"}
    with_token = {**plain_env, "GH_TOKEN": token}
    try:
        for argv in plan.stale:
            _tolerant(runner, argv, plain_env)
        for argv in plan.prepare:
            runner(argv, plain_env)
        check_before_push(query, repo_root, plan, base)
        for argv in plan.publish:
            runner(argv, with_token)
    finally:
        for argv in plan.cleanup:
            _tolerant(runner, argv, plain_env)
        body_file.unlink(missing_ok=True)
    out(f"opened {'draft ' if is_draft else ''}PR for {plan.branch}")
    close_superseded(runner, query, repo, d, plan.branch, with_token, out)
    return Result("opened", tuple(tuple(c) for c in commands), body)


def close_superseded(runner, query, repo: str, detect: Mapping, branch: str, env: Mapping,
                     out: Callable[[str], None]) -> None:
    """Best effort: the new PR is already open, so a failure here is reported, never raised."""
    try:
        new = next((pr for pr in json.loads(query(["gh", "pr", "list", "--repo", repo, "--state", "open", "--head", branch,
                                                   "--json", "number,url"]) or "[]")), None)
        for pr in superseded_prs(query, repo, detect):
            link = new["url"] if new else branch
            runner(["gh", "pr", "close", str(pr["number"]), "--repo", repo, "--delete-branch", "--comment",
                    f"Superseded by {link} (Xcode {detect['xcodeVersion']}, build {detect['xcodeBuild']})."], env)
            out(f"closed #{pr['number']} ({pr['headRefName']}), superseded by {branch}")
    except (OpenPRError, ValueError, KeyError) as e:
        out(f"warning: could not close superseded PRs ({e})")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--detect", required=True, type=Path)
    ap.add_argument("--sdk-index", required=True, type=Path)
    ap.add_argument("--testing-index", required=True, type=Path)
    ap.add_argument("--report", required=True, type=Path)
    ap.add_argument("--verify-log", required=True, type=Path)
    ap.add_argument("--toolchain", type=Path, help="toolchain_check.py's JSON; a missing file counts as unknown")
    ap.add_argument("--repo", default=DEFAULT_REPO)
    ap.add_argument("--scratch-root", type=Path, default=Path(os.environ.get("TMPDIR", "/tmp")))
    ap.add_argument("--base", default=BASE, help="ref the PR branches from and is compared with (default origin/main)")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args(argv)
    repo_root = Path(__file__).resolve().parents[2]
    try:
        inputs = Inputs(json.loads(args.detect.read_text()), args.sdk_index, args.testing_index,
                        json.loads(args.report.read_text()), args.verify_log.read_text(errors="replace"),
                        _read_toolchain(args.toolchain))
        if not inputs.detect:
            print("nothing to do: no new release")
            return 0
        catalog = subprocess.run(["git", "-C", str(repo_root), "show", f"{args.base}:{CATALOG_PATH}"],
                                 capture_output=True, text=True, check=True).stdout
        token = os.environ.get("GH_TOKEN", "")
        run(inputs, dry_run=args.dry_run, runner=real_runner(token), query=real_query, repo_root=repo_root,
            read_main=lambda rel: _read_main_at(repo_root, args.base, rel), main_catalog=catalog,
            scratch_root=args.scratch_root, env=os.environ, out=print, repo=args.repo, base=args.base)
    except (OpenPRError, pins.PinError, subprocess.CalledProcessError, OSError, ValueError, KeyError) as e:
        print(f"error: {_scrub(str(e), os.environ.get('GH_TOKEN', ''))}", file=sys.stderr)
        return 1
    return 0


def _read_toolchain(path: Optional[Path]) -> Optional[dict]:
    if path is None:
        return None
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {"status": "unknown", "reason": f"no toolchain check result at {path.name}"}


def _read_main_at(repo_root: Path, base: str, rel: str) -> Optional[bytes]:
    out = subprocess.run(["git", "-C", str(repo_root), "show", f"{base}:{rel}"], capture_output=True, check=False)
    return out.stdout if out.returncode == 0 else None


if __name__ == "__main__":
    sys.exit(main())
