"""Tests for open_pr.py: PR body, the git/gh command plan, the no-diff case and token handling.

Run: python3 -I -m unittest discover -s scripts/sdk-index
"""
import hashlib
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import open_pr as O  # noqa: E402
import pins as P  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
CATALOG = (REPO / "host/EditRunKit/Sources/EditRunKit/SDK/Index/SDKCatalog.swift").read_text()
TOKEN = "ghp_SECRETTOKENVALUE"
DETECT = {"xcodeVersion": "27.3", "xcodeBuild": "27C47", "sdkVersion": "27.3", "ref": "27.3-rc1",
          "url": "https://download.developer.apple.com/Developer_Tools/Xcode_27.3/Xcode_27.3.xip"}


def index(version="27.3", files=3):
    return {"format": 1, "sdkName": "iphoneos", "sdkVersion": version, "xcodeBuild": "27C47",
            "xip": {"url": DETECT["url"], "size": 2_072_504_600, "contentOffset": 1, "contentLength": 2},
            "totals": {"downloadBytes": 308_000_000, "installedBytes": 83_000_000, "files": files},
            "chunks": [{"i": 1}], "entries": [{"kind": "file"}] * files + [{"kind": "dir"}] * 2}


OK = {"status": "ok", "sdkCompiler": "swiftlang-6.4.2.1.9", "appCompiler": "swiftlang-6.4.2.1.9", "reason": "",
      "verifier": "app", "verifierReason": ""}


class Fixture(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.sdk = self.dir / "iphoneos-27.3.json"
        self.sdk.write_bytes(json.dumps(index(), sort_keys=True).encode())
        self.testing = self.dir / "iphoneos-27.3-testing.json"
        self.testing.write_bytes(json.dumps(index(files=2), sort_keys=True).encode())
        self.ran = []
        self.queries = []
        self.main_files = {}
        self.commit_count = "1"
        self.changed_paths = [f"{O.INDEX_DIR}/iphoneos-27.3.json", f"{O.INDEX_DIR}/iphoneos-27.3-testing.json",
                              f"{O.INDEX_DIR}/iphoneos-27.3-paths.txt", O.CATALOG_PATH]
        self.open_prs = []  # what `gh pr list --state open` returns
        self.fail_on = None  # substring of a command line whose run raises

    def inputs(self, missing=(), changed=(), verify="VERIFY RESULT: pass\n", detect=None, toolchain=OK,
               added=(), added_bytes=0):
        return O.Inputs(detect=detect or DETECT, sdk_path=self.sdk, testing_path=self.testing,
                        report={"missing": list(missing), "changed": list(changed), "added": list(added),
                                "addedBytes": added_bytes}, verify_log=verify,
                        toolchain=toolchain)

    def runner(self, argv, env):
        self.ran.append((list(argv), dict(env)))
        if self.fail_on and self.fail_on in " ".join(argv):
            raise O.OpenPRError(f"{argv[0]} failed")

    def query(self, argv):
        self.queries.append(list(argv))
        if argv[:3] == ["gh", "pr", "list"]:
            head = argv[argv.index("--head") + 1] if "--head" in argv else None
            return json.dumps([p for p in self.open_prs if head in (None, p["headRefName"])])
        return self.commit_count if "rev-list" in argv else "\n".join(self.changed_paths)

    def go(self, dry_run=True, env=None, base=O.BASE, **kw):
        return O.run(self.inputs(**kw), dry_run=dry_run, runner=self.runner, query=self.query, repo_root=REPO,
                     read_main=self.main_files.get, main_catalog=CATALOG, scratch_root=self.dir / "scratch",
                     env=env if env is not None else {}, out=lambda _t: None, base=base)


NEWER = {**OK, "status": "newer", "sdkCompiler": "swiftlang-6.5.0.2.4"}
NO_KIT = {"verifier": "unavailable", "verifierReason": "asset frontend-kit-x.tar.gz is not in release frontend-x"}
PASS, FAIL = "VERIFY RESULT: pass\n", "VERIFY RESULT: fail\n"
BUILT_BY_NEWER = "Built by swiftlang-6.5.0.2.4; the app's compiler is swiftlang-6.4.2.1.9."


class ToolchainTests(Fixture):
    def title_and_draft(self, **kw):
        res = self.go(**kw)
        pr = next(c for c in res.commands if c[:3] == ("gh", "pr", "create"))
        return pr[pr.index("--title") + 1], "--draft" in pr, res.body

    def test_over_500_files_makes_a_large_addition_draft_even_when_verify_passed(self):
        title, draft, body = self.title_and_draft(added=[f"a/{i}.h" for i in range(501)], added_bytes=10)
        self.assertTrue(title.endswith("(large SDK addition)"))
        self.assertTrue(draft)
        self.assertIn("Large SDK addition", body)
        self.assertIn("501", body)

    def test_over_20_mb_makes_a_large_addition_draft(self):
        title, draft, _ = self.title_and_draft(added=["a/b.h"], added_bytes=20 * 1024 * 1024 + 1)
        self.assertTrue(title.endswith("(large SDK addition)"))
        self.assertTrue(draft)

    def test_a_modest_addition_is_not_a_draft(self):
        title, draft, _ = self.title_and_draft(added=[f"a/{i}.h" for i in range(500)], added_bytes=20 * 1024 * 1024)
        self.assertNotIn("large", title)
        self.assertFalse(draft)

    def test_large_addition_combines_with_the_other_draft_reasons(self):
        title, draft, body = self.title_and_draft(toolchain=NEWER, verify="VERIFY RESULT: fail\n",
                                                  added=[f"a/{i}.h" for i in range(501)])
        self.assertIn("(needs toolchain bump)", title)
        self.assertTrue(title.endswith("(large SDK addition)"))
        self.assertTrue(draft)
        self.assertIn("Verification failed", body)
        self.assertIn("release candidate", body)  # DETECT is an RC

    # The toolchain decision table: SDK compiler vs the app's, whether the app's own compiler passed verify.
    def test_row1_same_or_older_and_passing_is_ready(self):
        title, draft, body = self.title_and_draft(toolchain=OK)
        self.assertNotIn("toolchain bump", title)
        self.assertFalse(draft)
        self.assertNotIn("swiftlang", body)

    def test_row2_newer_and_passing_with_the_app_compiler_is_ready_and_says_so(self):
        title, draft, body = self.title_and_draft(toolchain=NEWER)
        self.assertNotIn("toolchain bump", title)
        self.assertFalse(draft)
        self.assertTrue(body.startswith("Built by swiftlang-6.5.0.2.4; verified with the app's compiler "
                                        "swiftlang-6.4.2.1.9."))

    def test_row3_newer_and_failing_is_a_draft_titled_needs_toolchain_bump(self):
        title, draft, body = self.title_and_draft(toolchain=NEWER, verify=FAIL)
        self.assertTrue(title.endswith("(needs toolchain bump)"))
        self.assertTrue(draft)
        self.assertTrue(body.startswith(BUILT_BY_NEWER))
        self.assertIn("rebuilt toolchain", body)
        self.assertIn("Verification failed", body)

    def test_row3_same_or_older_and_failing_is_the_plain_verify_failed_draft(self):
        title, draft, body = self.title_and_draft(toolchain=OK, verify=FAIL)
        self.assertNotIn("toolchain bump", title)
        self.assertTrue(draft)
        self.assertIn("Verification failed", body)
        self.assertNotIn("swiftlang", body)

    def test_row4_unknown_fails_closed_to_a_draft_with_a_warning_whatever_verify_says(self):
        for verify in (PASS, FAIL):
            title, draft, body = self.title_and_draft(toolchain={**OK, "status": "unknown", "reason": "no interface"},
                                                      verify=verify)
            self.assertNotIn("toolchain bump", title)
            self.assertTrue(draft)
            self.assertIn("Could not compare", body)
            self.assertIn("no interface", body)

    def test_a_missing_or_old_format_report_is_treated_as_unknown(self):
        _, draft, body = self.title_and_draft(toolchain=None)
        self.assertTrue(draft)
        self.assertIn("Could not compare", body)

    def test_a_report_without_verifier_counts_as_the_kit_being_unavailable(self):
        old = {k: v for k, v in OK.items() if k not in ("verifier", "verifierReason")}
        _, draft, body = self.title_and_draft(toolchain=old)
        self.assertTrue(draft)
        self.assertIn("app's compiler was not available", body)

    def test_an_unavailable_kit_with_a_passing_xcode_verify_is_still_a_draft_not_ready(self):
        title, draft, body = self.title_and_draft(toolchain={**OK, **NO_KIT}, verify=PASS)
        self.assertNotIn("toolchain bump", title)
        self.assertTrue(draft)
        self.assertIn("app's compiler was not available", body)
        self.assertIn(NO_KIT["verifierReason"], body)
        self.assertNotIn("Verification passed", body)
        self.assertNotIn("Verification failed", body)

    def test_an_unavailable_kit_with_a_newer_sdk_is_titled_needs_toolchain_bump(self):
        title, draft, body = self.title_and_draft(toolchain={**NEWER, **NO_KIT}, verify=PASS)
        self.assertTrue(title.endswith("(needs toolchain bump)"))
        self.assertTrue(draft)
        self.assertTrue(body.startswith(BUILT_BY_NEWER))
        self.assertIn("app's compiler was not available", body)

    def test_an_unavailable_kit_with_an_unknown_toolchain_keeps_the_unknown_warning(self):
        _, draft, body = self.title_and_draft(toolchain={**OK, **NO_KIT, "status": "unknown", "reason": "no interface"})
        self.assertTrue(draft)
        self.assertIn("Could not compare", body)

    def test_a_failed_verify_with_a_newer_compiler_keeps_the_toolchain_text_first(self):
        _, draft, body = self.title_and_draft(toolchain=NEWER, verify=FAIL)
        self.assertTrue(draft)
        self.assertTrue(body.startswith("Built by swiftlang-6.5.0.2.4"))


class LogSectionTests(Fixture):
    def test_errors_lead_the_log_section_and_time_stats_are_dropped(self):
        log = ("installing 1/9\n" * 100 + "/x/Swift.swiftinterface:5:1: error: module compiled with newer compiler\n"
               "/x/Swift.swiftinterface:5:1: note: see here\n" + "later progress\n" * 30 +
               "   2.3 real   1.9 user   0.3 sys\n   412090368  maximum resident set size\nVERIFY RESULT: fail\n")
        body = O.render_body(self.inputs(verify=log), verified=False)
        self.assertIn("error: module compiled with newer compiler", body)
        self.assertIn("note: see here", body)
        self.assertLess(body.index("error: module compiled"), body.index("later progress"))
        self.assertNotIn("maximum resident", body)


class BodyTests(Fixture):
    def test_the_body_lists_version_build_url_size_totals_and_paths(self):
        body = O.render_body(self.inputs(missing=["usr/lib/gone.h"], changed=["usr/lib/new.h"]), verified=True)
        for want in ("27.3", "27C47", DETECT["url"], "2,072,504,600", "usr/lib/gone.h", "usr/lib/new.h",
                     "308,000,000", "iphoneos-27.3-testing.json"):
            self.assertIn(want, body)
        self.assertIn("Verification passed", body)
        self.assertNotIn("draft", body.lower())

    def test_an_rc_says_release_candidate_in_the_body_and_a_final_does_not(self):
        body = O.render_body(self.inputs(), verified=True)
        self.assertIn("release candidate", body.lower())
        self.assertIn("RC 1", body)
        final = {**DETECT, "ref": "27.3", "xcodeBuild": "27C50"}
        self.assertNotIn("candidate", O.render_body(self.inputs(detect=final), verified=True).lower())

    def test_a_final_keeps_the_plain_title(self):
        final = {**DETECT, "ref": "27.3", "xcodeBuild": "27C50"}
        flat = [" ".join(c) for c in self.go(detect=final).commands]
        self.assertTrue(any("chore: SDK index for Xcode 27.3 (27C50)" in l for l in flat))

    def test_a_failed_verification_uses_draft_wording_and_a_collapsed_log_tail(self):
        log = "\n".join(f"line {i}" for i in range(500)) + "\nVERIFY RESULT: fail\n"
        body = O.render_body(self.inputs(verify=log), verified=False)
        self.assertIn("draft", body.lower())
        self.assertIn("<details>", body)
        self.assertIn("line 499", body)
        self.assertNotIn("line 10\n", body)  # only the tail
        self.assertLess(len(body), 20_000)

    def test_a_10k_path_list_is_truncated_with_a_count(self):
        paths = [f"usr/lib/file{i}.h" for i in range(10_000)]
        body = O.render_body(self.inputs(missing=paths), verified=True)
        self.assertIn("usr/lib/file0.h", body)
        self.assertNotIn("usr/lib/file9999.h", body)
        self.assertIn("and 9,800 more", body)
        self.assertLess(len(body), 60_000)  # GitHub's limit is 65,536

    def test_paths_cannot_break_out_of_their_code_block_or_inject_markup(self):
        body = O.render_body(self.inputs(missing=["a```\n# injected @someone\x1b[31m"]), verified=True)
        self.assertNotIn("```\n# injected", body)
        self.assertNotIn("\x1b", body)
        self.assertEqual(body.count("```") % 2, 0)

    def test_added_files_get_a_section_with_count_bytes_and_a_list(self):
        body = O.render_body(self.inputs(added=["usr/include/os/recursive_lock.h"], added_bytes=2048), verified=True)
        self.assertIn("Added files (1)", body)
        self.assertIn("2,048 bytes", body)
        self.assertIn("usr/include/os/recursive_lock.h", body)
        self.assertNotIn("No missing, changed or added files", body)

    def test_the_added_list_stops_at_50_with_a_count_of_the_rest(self):
        added = [f"usr/include/os/f{i:03}.h" for i in range(120)]
        body = O.render_body(self.inputs(added=added, added_bytes=1000), verified=True)
        self.assertIn("usr/include/os/f049.h", body)
        self.assertNotIn("usr/include/os/f050.h", body)
        self.assertIn("and 70 more", body)

    def test_no_additions_means_no_added_section(self):
        self.assertNotIn("Added files", O.render_body(self.inputs(), verified=True))

    def test_an_empty_report_says_so(self):
        self.assertIn("No missing, changed or added files", O.render_body(self.inputs(), verified=True))


class VerifyLogTests(unittest.TestCase):
    def test_only_an_explicit_pass_line_counts(self):
        self.assertTrue(O.verify_passed("x\nVERIFY RESULT: pass\n"))
        self.assertFalse(O.verify_passed("x\nVERIFY RESULT: fail\n"))
        self.assertFalse(O.verify_passed("no result line"))
        self.assertFalse(O.verify_passed("VERIFY RESULT: pass\nVERIFY RESULT: fail\n"))  # the last one wins


class PlanTests(Fixture):
    def commands(self, **kw):
        return [c for c, _ in self.ran] if not kw.get("dry") else None

    def test_dry_run_runs_nothing_and_needs_no_token(self):
        result = self.go(dry_run=True)
        self.assertEqual(self.ran, [])
        self.assertEqual(result.status, "dry-run")
        self.assertTrue(result.commands)

    def test_the_command_plan_is_branch_commit_push_and_pr(self):
        cmds = [c for c in self.go(dry_run=True).commands]
        flat = [" ".join(c) for c in cmds]
        wanted = ["fetch origin main", "worktree add -b sdk-index/27.3-rc1",
                  "pins.py add --sdk-version 27.3", "chore: SDK index for Xcode 27.3 release candidate 1 (27C47)",
                  "push --force https://github.com/blackpaw-studio/appwright.git sdk-index/27.3-rc1",
                  "gh pr create --repo blackpaw-studio/appwright --base main --head sdk-index/27.3-rc1"]
        for w in wanted:
            self.assertTrue(any(w in line for line in flat), w)
        pos = [next(i for i, line in enumerate(flat) if w in line) for w in wanted]
        self.assertEqual(pos, sorted(pos), "steps run in order")
        self.assertFalse(any("--draft" in line for line in flat))

    def test_a_failed_verification_opens_a_draft(self):
        flat = [" ".join(c) for c in self.go(verify="VERIFY RESULT: fail\n").commands]
        self.assertTrue(any("gh pr create" in line and "--draft" in line for line in flat))

    def test_the_new_files_and_the_pin_are_what_gets_committed(self):
        flat = [" ".join(c) for c in self.go().commands]
        self.assertTrue(any("cp" in l and "iphoneos-27.3.json" in l for l in flat))
        self.assertTrue(any("cp" in l and "iphoneos-27.3-testing.json" in l for l in flat))
        sha = hashlib.sha256(self.sdk.read_bytes()).hexdigest()
        self.assertTrue(any(f"--sha256 {sha}" in l and "--resource-name iphoneos-27.3" in l for l in flat))

    def test_the_token_is_only_ever_in_the_environment(self):
        result = self.go(dry_run=False, env={"GH_TOKEN": TOKEN, "PATH": "/usr/bin"})
        self.assertEqual(result.status, "opened")
        self.assertTrue(self.ran)
        for argv, _env in self.ran:
            self.assertFalse(any(TOKEN in a for a in argv), argv)
        push_envs = [env for argv, env in self.ran if "push" in argv or "pr" in argv]
        self.assertTrue(all(env.get("GH_TOKEN") == TOKEN for env in push_envs))
        self.assertTrue(all("GH_TOKEN" not in env for argv, env in self.ran if "cp" in argv or "update" in argv))
        self.assertNotIn(TOKEN, " ".join(result.commands and [" ".join(c) for c in result.commands]))

    def test_a_real_run_without_a_token_fails_before_running_anything(self):
        with self.assertRaisesRegex(O.OpenPRError, "GH_TOKEN"):
            self.go(dry_run=False, env={})
        self.assertEqual(self.ran, [])

    def test_mismatched_detect_and_index_versions_are_rejected(self):
        with self.assertRaisesRegex(O.OpenPRError, "sdkVersion"):
            self.go(detect={**DETECT, "sdkVersion": "27.4"})


REAL = {"GH_TOKEN": TOKEN, "PATH": "/usr/bin"}


class PushGuardTests(Fixture):
    def pushed(self):
        return any("push" in argv for argv, _ in self.ran)

    def test_exactly_one_commit_on_origin_main_is_pushed(self):
        self.go(dry_run=False, env=REAL)
        rev = next(q for q in self.queries if "rev-list" in q)
        self.assertEqual(rev[-2:], ["--count", "origin/main..sdk-index/27.3-rc1"])
        self.assertTrue(self.pushed())

    def test_the_guard_runs_after_the_commit_and_before_the_push(self):
        events = []
        runner, query = self.runner, self.query

        def run(argv, env):
            events.extend(w for w in ("commit", "push") if w in argv)
            runner(argv, env)

        self.runner = run
        self.query = lambda argv: (events.append("query") if argv[:3] != ["gh", "pr", "list"] else None, query(argv))[1]
        self.go(dry_run=False, env=REAL)
        last_query = max(i for i, e in enumerate(events) if e == "query")
        self.assertLess(events.index("commit"), events.index("query"))
        self.assertLess(last_query, events.index("push"))

    def test_more_than_one_commit_aborts_before_the_push(self):
        self.commit_count = "2"
        with self.assertRaisesRegex(O.OpenPRError, "1 commit"):
            self.go(dry_run=False, env=REAL)
        self.assertFalse(self.pushed())

    def test_an_unreadable_commit_count_aborts(self):
        self.commit_count = ""
        with self.assertRaisesRegex(O.OpenPRError, "commit"):
            self.go(dry_run=False, env=REAL)
        self.assertFalse(self.pushed())

    def test_a_path_outside_the_expected_set_aborts_before_the_push(self):
        self.changed_paths.append("scripts/build-device-ipa.sh")
        with self.assertRaisesRegex(O.OpenPRError, "build-device-ipa.sh"):
            self.go(dry_run=False, env=REAL)
        self.assertFalse(self.pushed())

    def test_the_new_paths_listing_is_copied_committed_and_allowed(self):
        res = self.go()
        flat = [" ".join(c) for c in res.commands]
        self.assertTrue(any(l.startswith("cp ") and l.endswith(f"{O.INDEX_DIR}/iphoneos-27.3-paths.txt") for l in flat))
        add = next(l for l in flat if " add -- " in l)
        self.assertIn(f"{O.INDEX_DIR}/iphoneos-27.3-paths.txt", add)

    def test_an_empty_diff_aborts(self):
        self.changed_paths = []
        with self.assertRaisesRegex(O.OpenPRError, "no changes"):
            self.go(dry_run=False, env=REAL)

    def test_an_unchanged_testing_file_may_be_absent_from_the_diff(self):
        self.changed_paths = [f"{O.INDEX_DIR}/iphoneos-27.3.json", O.CATALOG_PATH]
        self.assertEqual(self.go(dry_run=False, env=REAL).status, "opened")

    def test_a_real_run_bases_on_origin_main_only(self):
        with self.assertRaisesRegex(O.OpenPRError, "--base"):
            self.go(dry_run=False, env=REAL, base="HEAD")
        self.assertEqual(self.ran, [])

    def test_base_is_allowed_with_a_dry_run(self):
        flat = [" ".join(c) for c in self.go(dry_run=True, base="HEAD").commands]
        self.assertTrue(any("worktree add -b sdk-index/27.3-rc1" in l and l.endswith(" HEAD") for l in flat))


class CleanupTests(Fixture):
    def flat(self):
        return [" ".join(a) for a, _ in self.ran]

    def test_stale_state_is_cleared_before_the_worktree_is_made(self):
        self.go(dry_run=False, env=REAL)
        flat = self.flat()
        add = next(i for i, l in enumerate(flat) if "worktree add" in l)
        self.assertTrue(any("worktree remove --force" in l for l in flat[:add]))
        self.assertTrue(any("branch -D sdk-index/27.3-rc1" in l for l in flat[:add]))

    def test_the_scratch_worktree_and_branch_are_removed_after_success(self):
        self.go(dry_run=False, env=REAL)
        flat = self.flat()
        self.assertIn("worktree remove --force", flat[-2])
        self.assertIn("branch -D sdk-index/27.3-rc1", flat[-1])

    def test_they_are_removed_when_a_step_fails(self):
        self.fail_on = "gh pr create"
        with self.assertRaises(O.OpenPRError):
            self.go(dry_run=False, env=REAL)
        self.assertIn("branch -D sdk-index/27.3-rc1", self.flat()[-1])

    def test_they_are_removed_when_the_guard_aborts(self):
        self.commit_count = "3"
        with self.assertRaises(O.OpenPRError):
            self.go(dry_run=False, env=REAL)
        self.assertIn("worktree remove --force", self.flat()[-2])

    def test_a_failing_cleanup_does_not_mask_the_real_error(self):
        self.fail_on = "gh pr create"
        orig = self.runner
        def runner(argv, env):
            if "worktree" in argv and "remove" in argv or "branch" in argv:
                raise O.OpenPRError("cleanup broke")
            orig(argv, env)
        self.runner = runner
        with self.assertRaisesRegex(O.OpenPRError, "gh failed"):
            self.go(dry_run=False, env=REAL)

    def test_a_leftover_remote_branch_without_a_pr_is_overwritten(self):
        push = next(c for c in self.go().commands if "push" in c)
        self.assertIn("--force", push)

    def test_the_pushed_ref_is_only_the_job_branch(self):
        push = next(c for c in self.go().commands if "push" in c)
        self.assertEqual(list(push[-2:]), ["https://github.com/blackpaw-studio/appwright.git", "sdk-index/27.3-rc1"])


class HomePathTests(Fixture):
    def test_the_log_tail_hides_the_home_directory(self):
        log = "ran /Users/evan/work/x\nHOME=/srv/runner/home/job\n/home/ci/y\nVERIFY RESULT: fail\n"
        with mock.patch.dict(os.environ, {"HOME": "/srv/runner/home"}):
            body = O.render_body(self.inputs(verify=log), verified=False)
        for leaked in ("/Users/evan", "/srv/runner/home", "/home/ci"):
            self.assertNotIn(leaked, body)
        self.assertIn("~/work/x", body)
        self.assertIn("~/job", body)


class ReproducesTests(Fixture):
    def reproducing(self):
        """main already holds these exact files and the pin for them."""
        sdk = self.sdk.read_bytes()
        pin = P.read_pins_text(CATALOG)["iphoneos"][0]
        catalog = CATALOG.replace(f'sdkVersion: "{pin.sdk_version}"', 'sdkVersion: "27.3"') \
            .replace(pin.index_sha256, hashlib.sha256(sdk).hexdigest()) \
            .replace(f'resourceName: "{pin.resource_name}"', 'resourceName: "iphoneos-27.3"')
        self.main_files = {"scripts/sdk-index/iphoneos-27.3.json": sdk,
                           "scripts/sdk-index/iphoneos-27.3-testing.json": self.testing.read_bytes()}
        return catalog

    def test_nothing_differs_from_main_opens_no_pr_and_says_reproduces(self):
        catalog = self.reproducing()
        out = []
        result = O.run(self.inputs(), dry_run=False, runner=self.runner, query=self.query, repo_root=REPO, read_main=self.main_files.get,
                       main_catalog=catalog, scratch_root=self.dir / "s", env={"GH_TOKEN": TOKEN}, out=out.append)
        self.assertEqual(result.status, "reproduces")
        self.assertEqual(self.ran, [])
        self.assertIn("reproduces", " ".join(out))

    def test_a_different_testing_file_is_a_diff(self):
        catalog = self.reproducing()
        self.main_files["scripts/sdk-index/iphoneos-27.3-testing.json"] = b"old"
        result = O.run(self.inputs(), dry_run=True, runner=self.runner, query=self.query, repo_root=REPO, read_main=self.main_files.get,
                       main_catalog=catalog, scratch_root=self.dir / "s", env={}, out=lambda _t: None)
        self.assertEqual(result.status, "dry-run")

    def catalog_with(self, *extra):
        """The real catalog plus `extra` (version, sha, resource) entries added the way the automation adds them."""
        path = self.dir / "Catalog.swift"
        path.write_text(CATALOG)
        for version, sha, resource in extra:
            P.add_pin(path, version, sha, resource)
        return path.read_text()

    def test_a_list_that_already_holds_this_version_and_hash_beside_older_ones_reproduces(self):
        self.reproducing()  # main's files match
        sha = hashlib.sha256(self.sdk.read_bytes()).hexdigest()
        catalog = self.catalog_with(("27.3", sha, "iphoneos-27.3"))
        result = O.run(self.inputs(), dry_run=False, runner=self.runner, query=self.query, repo_root=REPO, read_main=self.main_files.get,
                       main_catalog=catalog, scratch_root=self.dir / "s", env={"GH_TOKEN": TOKEN}, out=lambda _t: None)
        self.assertEqual(result.status, "reproduces")

    def test_the_same_version_with_another_hash_in_the_list_is_a_diff(self):
        self.reproducing()
        catalog = self.catalog_with(("27.3", "d" * 64, "iphoneos-27.3"))
        result = O.run(self.inputs(), dry_run=True, runner=self.runner, query=self.query, repo_root=REPO, read_main=self.main_files.get,
                       main_catalog=catalog, scratch_root=self.dir / "s", env={}, out=lambda _t: None)
        self.assertEqual(result.status, "dry-run")

    def test_the_plan_adds_to_the_catalog_and_never_replaces_the_device_pin(self):
        flat = [" ".join(c) for c in self.go(dry_run=True).commands]
        self.assertFalse(any("pins.py update" in line for line in flat))

    def test_a_different_pin_is_a_diff_even_with_identical_files(self):
        self.reproducing()
        result = self.go(dry_run=True)  # main_catalog is the real catalog: pinned to 27.2, not 27.3
        self.assertEqual(result.status, "dry-run")


if __name__ == "__main__":
    unittest.main()


def open_pr(number, branch, cross=False):
    return {"number": number, "headRefName": branch, "isCrossRepository": cross,
            "url": f"https://github.com/blackpaw-studio/appwright/pull/{number}"}


class SupersedeTests(Fixture):
    def closes(self, result_or_ran):
        return [" ".join(a) for a, _ in self.ran if a[:3] == ["gh", "pr", "close"]]

    def test_a_newer_ref_closes_the_open_pr_of_the_same_version_with_a_link_and_deletes_its_branch(self):
        self.open_prs = [open_pr(7, "sdk-index/27.3-rc1"), open_pr(9, "sdk-index/27.3-rc2")]
        new = {**DETECT, "ref": "27.3-rc2", "xcodeBuild": "27C48"}
        self.go(dry_run=False, env={"GH_TOKEN": TOKEN}, detect=new)
        closes = self.closes(self.ran)
        self.assertEqual(len(closes), 1)
        self.assertIn("close 7 --repo blackpaw-studio/appwright", closes[0])
        self.assertIn("--delete-branch", closes[0])
        self.assertIn("pull/9", closes[0])  # the comment links the new PR
        close_env = next(e for a, e in self.ran if a[:3] == ["gh", "pr", "close"])
        self.assertEqual(close_env.get("GH_TOKEN"), TOKEN)

    def test_only_this_versions_own_branches_are_closed(self):
        self.open_prs = [open_pr(1, "sdk-index/27.2"), open_pr(2, "sdk-index/27.30-rc1"), open_pr(3, "feature/sdk-index/27.3"),
                         open_pr(4, "sdk-index/27.3-rc1", cross=True), open_pr(5, "sdk-index/27.3-beta1"),
                         open_pr(9, "sdk-index/27.3")]
        final = {**DETECT, "ref": "27.3", "xcodeBuild": "27C50"}
        self.go(dry_run=False, env={"GH_TOKEN": TOKEN}, detect=final)
        self.assertEqual(self.closes(self.ran), [])

    def test_the_final_closes_an_open_rc_pr(self):
        self.open_prs = [open_pr(7, "sdk-index/27.3-rc1"), open_pr(9, "sdk-index/27.3")]
        final = {**DETECT, "ref": "27.3", "xcodeBuild": "27C50"}
        self.go(dry_run=False, env={"GH_TOKEN": TOKEN}, detect=final)
        self.assertEqual(len(self.closes(self.ran)), 1)

    def test_a_dry_run_says_what_it_would_close_and_closes_nothing(self):
        self.open_prs = [open_pr(7, "sdk-index/27.3-rc1"), open_pr(9, "sdk-index/27.3-rc2")]
        lines = []
        O.run(self.inputs(detect={**DETECT, "ref": "27.3-rc2"}), dry_run=True, runner=self.runner, query=self.query,
              repo_root=REPO, read_main=self.main_files.get, main_catalog=CATALOG, scratch_root=self.dir / "s",
              env={}, out=lines.append)
        self.assertEqual(self.closes(self.ran), [])
        self.assertTrue(any("would close" in l and "#7" in l for l in lines))

    def test_a_failure_to_close_does_not_fail_the_run(self):
        self.open_prs = [open_pr(7, "sdk-index/27.3-rc1"), open_pr(9, "sdk-index/27.3-rc2")]
        self.fail_on = "pr close"
        r = self.go(dry_run=False, env={"GH_TOKEN": TOKEN}, detect={**DETECT, "ref": "27.3-rc2"})
        self.assertEqual(r.status, "opened")

    def test_an_rc_banner_promises_replacement(self):
        self.assertIn("newer RC or the final will replace this PR automatically", O.render_body(self.inputs(), verified=True))
