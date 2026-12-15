"""Tests for diagnostics.py: pulling compiler errors out of a noisy compile log."""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import diagnostics as D  # noqa: E402

TIME_STATS = """        2.31 real         1.90 user         0.31 sys
           412090368  maximum resident set size
                   0  average shared memory size
          1048576000  peak memory footprint
"""
ERR = ("/x/Swift.swiftinterface:5:1: error: failed to build module 'Swift'; this SDK is not supported by the "
       "compiler (the SDK is built with 'Apple Swift version 6.5', while this compiler is 'Apple Swift version 6.4.2')\n"
       "/x/Swift.swiftinterface:5:1: note: compiler is in the same family\n"
       "  5 | import Foo\n    | `- note: here\n")


class ExtractTests(unittest.TestCase):
    def test_error_comes_with_its_notes_and_context_but_not_the_progress_noise(self):
        log = "installing 1/900\n" * 50 + ERR + "installing 2/900\n" + TIME_STATS
        out = D.extract_diagnostics(log)
        self.assertIn("error: failed to build module 'Swift'", out)
        self.assertIn("note: compiler is in the same family", out)
        self.assertIn("import Foo", out)
        self.assertNotIn("installing", out)

    def test_output_is_capped(self):
        log = "\n".join(f"f.swift:{i}:1: error: boom {i}\nf.swift:{i}:1: note: n {i}" for i in range(100))
        self.assertLessEqual(len(D.extract_diagnostics(log).splitlines()), D.MAX_DIAGNOSTIC_LINES)

    def test_no_errors_gives_empty(self):
        self.assertEqual(D.extract_diagnostics("all good\n" + TIME_STATS), "")

    def test_time_stats_are_dropped_and_other_lines_kept(self):
        out = D.strip_time_stats("before\n" + TIME_STATS + "after\n")
        self.assertEqual(out, "before\nafter\n")

    def test_failure_report_leads_with_diagnostics_then_a_tail_without_stats(self):
        log = "noise\n" * 100 + ERR + "tail line\n" + TIME_STATS
        rep = D.failure_report(log, tail_lines=5)
        self.assertLess(rep.index("error: failed to build"), rep.index("tail line"))
        self.assertNotIn("maximum resident", rep)


if __name__ == "__main__":
    unittest.main()
