#!/usr/bin/env python3
"""Download metrics for the public sideload source (read-only).

Usage: op run --env-file=scripts/sideload/.env.op.analytics.local -- scripts/sideload/downloads.py [--days N]

Queries the Cloudflare GraphQL Analytics API (httpRequestsAdaptiveGroups) for the host in
SIDELOAD_PUBLIC_BASE (default https://apps.blackpaw.studio). Needs CF_ANALYTICS_TOKEN with
Zone:Read + Analytics:Read. Adaptive data is sampled by Cloudflare; counts are estimates.
"""
import argparse, collections, json, os, sys, urllib.error, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

API = "https://api.cloudflare.com/client/v4"
OK_STATUSES = [200, 206]
ROW_LIMIT = 10000
FMT = "%Y-%m-%dT%H:%M:%SZ"

def call(token, url, body=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode() if body else None,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        raise SystemExit(f"error: HTTP {e.code} from {url.split('?')[0]}: {e.read().decode()[:300]}")
    except urllib.error.URLError as e:
        raise SystemExit(f"error: cannot reach Cloudflare: {e.reason}")

def graphql(token, query, variables):
    d = call(token, f"{API}/graphql", {"query": query, "variables": variables})
    if d.get("errors"):
        raise SystemExit(f"error: GraphQL: {json.dumps(d['errors'])}")
    return d["data"]["viewer"]["zones"]

def find_zone(token, host):
    labels = host.split(".")
    for i in range(len(labels) - 1):  # most specific parent first
        name = ".".join(labels[i:])
        d = call(token, f"{API}/zones?name={urllib.parse.quote(name)}")
        if not d.get("success"):
            raise SystemExit(f"error: zones lookup failed: {d.get('errors')}")
        if d["result"]:
            return d["result"][0]["id"], name
    raise SystemExit(f"error: token cannot see a zone containing {host} (needs Zone:Read)")

SETTINGS_Q = """query($z:String!){viewer{zones(filter:{zoneTag:$z}){settings{httpRequestsAdaptiveGroups{enabled maxDuration notOlderThan}}}}}"""
GROUPS_Q = """query($z:String!,$from:Time!,$to:Time!,$host:String!,$path:String!,$st:[Int!],$lim:Int!){viewer{zones(filter:{zoneTag:$z}){
 g:httpRequestsAdaptiveGroups(limit:$lim,filter:{datetime_geq:$from,datetime_leq:$to,clientRequestHTTPHost:$host,clientRequestPath_like:$path,edgeResponseStatus_in:$st}){
  count dimensions{date clientRequestPath clientIP}}}}}"""

def fetch(token, zone, host, path_like, start, end):
    """One query per UTC day: wide windows make Cloudflare serve coarser sampled data (rows go missing)."""
    t0 = datetime.strptime(start, FMT).replace(tzinfo=timezone.utc)
    t1 = datetime.strptime(end, FMT).replace(tzinfo=timezone.utc)
    rows = []
    while t0 < t1:
        nxt = min((t0 + timedelta(days=1)).replace(hour=0, minute=0, second=0), t1)
        rows += fetch_window(token, zone, host, path_like, t0.strftime(FMT), nxt.strftime(FMT))
        t0 = nxt
    return rows

def fetch_window(token, zone, host, path_like, start, end):
    z = graphql(token, GROUPS_Q, {"z": zone, "from": start, "to": end, "host": host,
        "path": path_like, "st": OK_STATUSES, "lim": ROW_LIMIT})[0]["g"]
    if len(z) >= ROW_LIMIT:
        print(f"warning: {path_like} hit the {ROW_LIMIT}-row cap; counts truncated", file=sys.stderr)
    return z

def table(title, header, rows):
    print(f"\n{title}")
    if not rows:
        print("  (no data)"); return
    w = [max(len(str(r[i])) for r in [header] + rows) for i in range(len(header))]
    for r in [header] + rows:
        print("  " + "  ".join(str(c).rjust(w[i]) if i else str(c).ljust(w[i]) for i, c in enumerate(r)))

def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--days", type=int, default=7)
    a = ap.parse_args()
    if a.days < 1: ap.error("--days must be >= 1")
    token = os.environ.get("CF_ANALYTICS_TOKEN")
    if not token: raise SystemExit("error: CF_ANALYTICS_TOKEN not set (run under `op run --env-file=scripts/sideload/.env.op.analytics.local --`)")
    host = urllib.parse.urlparse(os.environ.get("SIDELOAD_PUBLIC_BASE", "https://apps.blackpaw.studio")).hostname
    zone, zname = find_zone(token, host)
    s = graphql(token, SETTINGS_Q, {"z": zone})[0]["settings"]["httpRequestsAdaptiveGroups"]
    if not s["enabled"]: raise SystemExit("error: httpRequestsAdaptiveGroups is not enabled for this zone/plan")
    max_days = min(s["maxDuration"], s["notOlderThan"]) // 86400
    days = a.days
    if days > max_days:
        print(f"note: plan lookback for per-path analytics is {max_days} days; clamping --days {days} -> {max_days}")
        days = max_days
    now = datetime.now(timezone.utc)
    # keep the window strictly inside maxDuration
    start = (now - timedelta(days=days) + timedelta(minutes=5)).strftime(FMT)
    end = now.strftime(FMT)
    print(f"{host} (zone {zname}), {start} .. {end}, status 200/206 only; Cloudflare adaptive data is sampled")

    # IPAs: requests (raw) and downloads (distinct clientIP per day+path; collapses ranged 206 pieces of one fetch)
    raw, ips = collections.defaultdict(int), collections.defaultdict(set)
    for r in fetch(token, zone, host, "/ipa/%", start, end):
        k = (r["dimensions"]["clientRequestPath"], r["dimensions"]["date"])
        raw[k] += r["count"]; ips[k].add(r["dimensions"]["clientIP"])
    for path in sorted({p for p, _ in raw}):
        days_ = sorted(d for p, d in raw if p == path)
        rows = [(d, raw[(path, d)], len(ips[(path, d)])) for d in days_]
        rows.append(("total", sum(r[1] for r in rows), sum(r[2] for r in rows)))
        table(path, ("day", "requests", "downloads (distinct IP)"), rows)
    if not raw: table("/ipa/*", ("day", "requests", "downloads (distinct IP)"), [])

    for title, like in (("/source.json", "/source.json"), ("/ (landing page)", "/")):
        rq, ip = collections.defaultdict(int), collections.defaultdict(set)
        for r in fetch(token, zone, host, like, start, end):
            d = r["dimensions"]["date"]; rq[d] += r["count"]; ip[d].add(r["dimensions"]["clientIP"])
        rows = [(d, rq[d], len(ip[d])) for d in sorted(rq)]
        if rows: rows.append(("total", sum(r[1] for r in rows), "-"))
        table(title, ("day", "requests", "distinct IPs"), rows)
    print("\nMethod: 'downloads' = distinct clientIP per day per IPA path (a ranged download = many 206s from one IP); "
          "re-downloads from one IP on the same day count once.")

if __name__ == "__main__":
    main()
