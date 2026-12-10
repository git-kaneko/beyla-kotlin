#!/usr/bin/env python3
"""Tempo から直近のトレースを引いて、親子関係を木で表示する。

README 6 手順 1 / 2 の「order → inventory ×2 → SQL が 1 トレースに繋がるか」を
Grafana を開かずに確認するためのもの。

使い方:
    python3 scripts/show-trace.py --since 2m            # 直近のトレースを 1 本
    python3 scripts/show-trace.py --since 2m --count 3  # 3 本
    python3 scripts/show-trace.py --trace-id <id>
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

DEFAULT_TEMPO = "http://localhost:3200"
KIND_LABEL = {
    0: "",
    1: "internal",
    2: "server",
    3: "client",
    4: "producer",
    5: "consumer",
    "SPAN_KIND_INTERNAL": "internal",
    "SPAN_KIND_SERVER": "server",
    "SPAN_KIND_CLIENT": "client",
}


def get_json(url: str) -> dict:
    req = urllib.request.Request(url, headers={"Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode())


def attr(attrs, key):
    for a in attrs or []:
        if a.get("key") == key:
            v = a.get("value") or {}
            for k in ("stringValue", "intValue", "boolValue", "doubleValue"):
                if k in v:
                    return str(v[k])
    return None


def fetch(tempo: str, trace_id: str):
    body = None
    for path in (f"/api/v2/traces/{trace_id}", f"/api/traces/{trace_id}"):
        try:
            body = get_json(f"{tempo}{path}")
            break
        except urllib.error.HTTPError:
            continue
    if body is None:
        return []
    rss = (
        body.get("trace", {}).get("resourceSpans")
        or body.get("resourceSpans")
        or body.get("batches")
        or []
    )
    spans = []
    for rs in rss:
        svc = attr(rs.get("resource", {}).get("attributes", []), "service.name") or "?"
        for ss in rs.get("scopeSpans") or rs.get("instrumentationLibrarySpans") or []:
            for s in ss.get("spans") or []:
                start = int(s.get("startTimeUnixNano", 0))
                end = int(s.get("endTimeUnixNano", 0))
                spans.append(
                    {
                        "id": s.get("spanId"),
                        "parent": s.get("parentSpanId") or "",
                        "name": s.get("name", ""),
                        "kind": KIND_LABEL.get(s.get("kind"), str(s.get("kind", ""))),
                        "service": svc,
                        "start": start,
                        "ms": (end - start) / 1e6 if end and start else 0.0,
                        "status": attr(s.get("attributes"), "http.response.status_code"),
                    }
                )
    return spans


def render(spans, trace_id: str):
    ids = {s["id"] for s in spans}
    children: dict[str, list] = {}
    roots = []
    orphans = []
    for s in sorted(spans, key=lambda x: x["start"]):
        if not s["parent"]:
            roots.append(s)
        elif s["parent"] in ids:
            children.setdefault(s["parent"], []).append(s)
        else:
            orphans.append(s)

    print(f"\ntrace {trace_id}  —  spans={len(spans)}  roots={len(roots)}  orphans={len(orphans)}")

    def walk(span, depth=0, last=True, prefix=""):
        branch = "" if depth == 0 else ("└─ " if last else "├─ ")
        status = f" [{span['status']}]" if span["status"] else ""
        kind = f" ({span['kind']})" if span["kind"] else ""
        print(f"  {prefix}{branch}{span['service']} · {span['name']}{kind}{status}  {span['ms']:.1f}ms")
        kids = children.get(span["id"], [])
        for i, k in enumerate(kids):
            nxt = prefix if depth == 0 else prefix + ("   " if last else "│  ")
            walk(k, depth + 1, i == len(kids) - 1, nxt)

    for r in roots:
        walk(r)

    if orphans:
        print("\n  親を失ったスパン (親の spanId がこのトレースにいない):")
        for o in orphans:
            print(f"    - {o['service']} · {o['name']} ({o['kind']}) parent={o['parent']}")

    if len(roots) > 1:
        print("\n  ! 根が 2 つ以上あります。コンテキストが途中で切れた可能性があります。")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--tempo", default=DEFAULT_TEMPO)
    p.add_argument("--since", default="5m", help="直近いくつ遡るか (例: 2m, 1h)")
    p.add_argument("--count", type=int, default=1, help="表示するトレース本数")
    p.add_argument("--trace-id", help="トレース ID を直接指定")
    p.add_argument("--service", default="order-api", help="検索対象のサービス名")
    args = p.parse_args()

    if args.trace_id:
        render(fetch(args.tempo, args.trace_id), args.trace_id)
        return

    unit = args.since[-1]
    secs = int(args.since[:-1]) * {"s": 1, "m": 60, "h": 3600}[unit]
    end = int(time.time())
    start = end - secs
    q = urllib.parse.urlencode(
        {
            "q": '{resource.service.name="%s"}' % args.service,
            "start": start,
            "end": end,
            "limit": max(args.count, 1),
        }
    )
    try:
        body = get_json(f"{args.tempo}/api/search?{q}")
    except urllib.error.URLError as e:
        sys.exit(f"Tempo に接続できません: {e}")

    traces = body.get("traces") or []
    if not traces:
        sys.exit(f"直近 {args.since} に {args.service} のトレースがありません。")

    for t in traces[: args.count]:
        render(fetch(args.tempo, t["traceID"]), t["traceID"])
    print()


if __name__ == "__main__":
    main()
