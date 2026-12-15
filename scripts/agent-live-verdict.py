#!/usr/bin/env python3
"""Verdict for `-agent-live` results (agent-live.json), used by sim-agent-live.sh.

Exit codes: 0 pass; 2 app setup failed; 4 needs_key (the API rejected the key); 5 any other failure.
(1 harness failure and 3 key leak are decided by the shell script.)

One request (no follow-up): succeeded, cacheRead > 0, cost present, at least one launch recorded by the stub
runtime (launchCount >= 1 and launchRuntime == "stub").
Two requests (`-agent-followup`): both succeed; request 2's FIRST turn has cacheRead > 0 and cacheRead >= 50% of that
turn's total input (input + cacheRead + cacheWrite); no HTTP 400 (including a rejected thinking signature); cost
present; at least one launch recorded by the stub runtime.

Asks (`-agent-answers you-decide`): `asks` lists each question batch (round, count, beforeFirstWrite). The verdict
prints `asked_before_write=yes/no` and the cost; asking never changes the exit code.

Runs: the verdict prints `ran=yes/no final_check=yes/no runs=<n>` (agent-initiated `run` calls); reported only.

usage: agent-live-verdict.py <dir containing agent-live.json>
"""
import json
import os
import sys

CACHE_SHARE_MIN = 0.5


def fmt_cost(cost):
    return f"{cost:.4f}" if cost is not None else "n/a"


def total_input(usage):
    return usage["input"] + usage["cacheRead"] + usage["cacheWrite"]


def launch_problems(r):
    """The simulator launches through the stub runtime: at least one launch, and it was the stub's."""
    problems = []
    if r["launchCount"] < 1:
        problems.append("no launch was recorded")
    elif r.get("launchRuntime") != "stub":
        problems.append(f'the launch ran on {r.get("launchRuntime")!r}, expected the stub runtime')
    return problems


def rejected_with_400(request):
    detail = (request.get("outcomeDetail") or "").lower()
    return request["outcome"] == "new_chat_needed" or "400" in detail or "signature" in detail


def report_asks(r, cost):
    """Asking is reported, never gated: the run passes or fails on its own criteria."""
    asks = r.get("asks") or []
    if not asks:
        print(f"asks=0 asked_before_write=no cost=${fmt_cost(cost)}")
        return
    rounds = ", ".join(
        f'round {a["round"]}: {a["count"]} question(s)' + (" before the first write" if a["beforeFirstWrite"] else " after a write")
        for a in asks)
    asked_first = any(a["beforeFirstWrite"] for a in asks)
    print(f'asks={len(asks)} ({rounds}) asked_before_write={"yes" if asked_first else "no"} cost=${fmt_cost(cost)}')


def report_runs(r):
    """Reported, never gated: whether the agent called `run`, and whether the final check ran."""
    runs = r.get("appRuns", 0)
    finals = r.get("finalChecks", 0)
    print(f'ran={"yes" if runs > 0 else "no"} final_check={"yes" if finals > 0 else "no"} runs={runs}')


def single(r):
    u = r["usage"]
    print(f'AGENT LIVE: {r["outcome"]} turns={r["turns"]} builds={r["builds"]} failed={r["failedBuilds"]} '
          f'cost=${fmt_cost(r.get("costUSD"))} cacheRead={u["cacheRead"]}')
    if r.get("outcomeDetail"):
        print("detail:", r["outcomeDetail"][:300])
    print(f'model={r["model"]} launches recorded={r["launchCount"]} ({r.get("launchRuntime")}) recorded streams={r["recordedStreams"]}')
    report_asks(r, r.get("costUSD"))
    report_runs(r)
    if r["outcome"] == "needs_key":
        print("AGENT LIVE FAIL: the API rejected the key (needs_key)")
        return 4
    reasons = []
    if r["outcome"] != "succeeded":
        reasons.append(f'outcome is {r["outcome"]}, expected succeeded')
    if u["cacheRead"] <= 0:
        reasons.append("cacheRead is 0")
    if r.get("costUSD") is None:
        reasons.append("no cost in the run record")
    reasons += launch_problems(r)
    if reasons:
        print("AGENT LIVE FAIL: " + "; ".join(reasons))
        return 5
    print("AGENT LIVE PASS")
    return 0


def chat(r):
    requests = r["requests"]
    for n, q in enumerate(requests, 1):
        u = q["usage"]
        print(f'AGENT LIVE request {n}: {q["outcome"]} turns={q["turns"]} builds={q["builds"]} '
              f'failed={q["failedBuilds"]} cost=${fmt_cost(q.get("costUSD"))} cacheRead={u["cacheRead"]}')
        if q.get("outcomeDetail"):
            print(f"  detail: {q['outcomeDetail'][:300]}")
    costs = [q.get("costUSD") for q in requests]
    total = None if any(c is None for c in costs) else sum(costs)
    first = requests[1].get("firstTurnUsage") if len(requests) > 1 else None
    share = None
    if first and total_input(first) > 0:
        share = first["cacheRead"] / total_input(first)
    share_text = f"{share:.0%}" if share is not None else "n/a"
    print(f'AGENT LIVE SUMMARY: model={r["model"]} requests={len(requests)} total cost=${fmt_cost(total)} '
          f'request 2 first-turn cache share={share_text} launches recorded={r["launchCount"]} ({r.get("launchRuntime")})')
    report_asks(r, total)
    report_runs(r)
    if requests and requests[0]["outcome"] == "needs_key":
        print("AGENT LIVE FAIL: the API rejected the key (needs_key)")
        return 4
    reasons = []
    if len(requests) < 2:
        reasons.append(f"only {len(requests)} request(s) ran, expected 2")
    for n, q in enumerate(requests, 1):
        if q["outcome"] != "succeeded":
            reasons.append(f'request {n} ended {q["outcome"]}, expected succeeded')
        if rejected_with_400(q):
            reasons.append(f"request {n} was rejected with a 400")
        if q.get("costUSD") is None:
            reasons.append(f"request {n} has no cost")
    if len(requests) > 1:
        if first is None:
            reasons.append("request 2 recorded no first-turn usage")
        else:
            if first["cacheRead"] <= 0:
                reasons.append("request 2's first turn read nothing from the cache")
            elif share is not None and share < CACHE_SHARE_MIN:
                reasons.append(f"request 2's first-turn cache share is {share:.0%}, expected at least {CACHE_SHARE_MIN:.0%}")
    reasons += launch_problems(r)
    if reasons:
        print("AGENT LIVE FAIL: " + "; ".join(reasons))
        return 5
    print("AGENT LIVE PASS")
    return 0


def main(out):
    r = json.load(open(os.path.join(out, "agent-live.json")))
    if r.get("setupError"):
        print("AGENT LIVE: setup failed: " + r["setupError"])
        return 2
    missing = [k for k in ("appRuns", "finalChecks", "asks") if k not in r]
    if missing:
        print("AGENT LIVE FAIL: agent-live.json lacks appRuns/finalChecks/asks: the installed app is stale; rebuild it "
              f"(missing: {', '.join(missing)})")
        return 5
    return chat(r) if r.get("followup") else single(r)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        sys.exit(64)
    sys.exit(main(sys.argv[1]))
