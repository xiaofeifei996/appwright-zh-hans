#!/usr/bin/env python3
"""Pull the compiler's diagnostics out of a compile log, and drop `/usr/bin/time -l` stats.

usage: diagnostics.py <log>   prints the diagnostics, then a tail of the log without the time stats
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

MAX_DIAGNOSTIC_LINES = 40
TAIL_LINES = 20
ERROR_RE = re.compile(r"(^|: )error: ")
NOTE_RE = re.compile(r": note: ")
CONTEXT_RE = re.compile(r"^(\s|\d+\s*\|)")  # indented source/caret lines
# `/usr/bin/time -l`: "  2.31 real  1.90 user  0.31 sys", then "  <n>  <label>" rows
TIME_RE = re.compile(r"^\s+[\d.]+ real\s+[\d.]+ user\s+[\d.]+ sys\s*$|^\s+\d+\s+[a-z][a-z ]+$")


def strip_time_stats(text: str) -> str:
    return "".join(l for l in text.splitlines(keepends=True) if not TIME_RE.match(l))


def extract_diagnostics(text: str, cap: int = MAX_DIAGNOSTIC_LINES) -> str:
    """Each `error:` line with the note and source-context lines that follow it, at most `cap` lines."""
    lines = strip_time_stats(text).splitlines()
    out: list[str] = []
    i = 0
    while i < len(lines) and len(out) < cap:
        if ERROR_RE.search(lines[i]):
            out.append(lines[i])
            i += 1
            while i < len(lines) and (NOTE_RE.search(lines[i]) or CONTEXT_RE.match(lines[i])):
                out.append(lines[i])
                i += 1
        else:
            i += 1
    return "\n".join(out[:cap])


def failure_report(text: str, tail_lines: int = TAIL_LINES) -> str:
    diag = extract_diagnostics(text)
    tail = "\n".join(strip_time_stats(text).splitlines()[-tail_lines:])
    return (f"{diag}\n--- log tail ---\n" if diag else "") + tail


if __name__ == "__main__":
    print(failure_report(Path(sys.argv[1]).read_text(errors="replace")))
