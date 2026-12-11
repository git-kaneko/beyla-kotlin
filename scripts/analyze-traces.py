#!/usr/bin/env python3
"""Tempo のトレースを読んで「親を失ったスパン」の件数と割合を数える。

README 7 の記録事項 2(手順 3 の数字: 親を失ったスパンの件数と割合 OFF / ON)用。

数えているもの:

  orphan span  ... parentSpanId を持っているのに、その親が同じトレースに
                   いないスパン。
  multi-root   ... 根(parentSpanId なし)が 2 つ以上あるトレース。
  client-root  ... 根が client スパンのトレース。**断片化の主指標。**
                   client スパンは本来かならず server スパンの子になる。
                   それが根として現れるのは、親のコンテキストを失って
                   別トレースとして独立してしまったということ。
  detached     ... order-api のスパンを 1 つも含まないのに
                   inventory-api のスパンを含むトレース。
  entrypoint   ... 根が order-api の server スパンのトレース。
                   本来はリクエスト数と同じ数だけあるはず。

注意: 親を失ったスパンは「別トレースの根」になるため、orphan span の数だけを
      見ていると断片化を取り逃がす。断片それ自体は根が 1 つで迷子もいない、
      一見きれいなトレースに見えるため。client-root と entrypoint を併せて見る。

使い方:
    python3 scripts/analyze-traces.py --since 10m
    python3 scripts/analyze-traces.py --since 10m --json results/vt-on.json
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter

DEFAULT_TEMPO = "http://localhost:3200"

# span kind の表現は Tempo のバージョンで数値だったり文字列だったりする。
KIND_SERVER = {2, "2", "SPAN_KIND_SERVER"}
KIND_CLIENT = {3, "3", "SPAN_KIND_CLIENT"}


def parse_duration(text: str) -> int:
    """'10m' / '1h' / '90s' を秒に直す。"""
    m = re.fullmatch(r"(\d+)([smhd])", text.strip())
    if not m:
        raise argparse.ArgumentTypeError(f"期間の書式が不正です: {text} (例: 90s, 10m, 1h)")
    value, unit = int(m.group(1)), m.group(2)
    return value * {"s": 1, "m": 60, "h": 3600, "d": 86400}[unit]


def http_get_json(url: str, timeout: float = 30.0) -> dict:
    req = urllib.request.Request(url, headers={"Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def search_trace_ids(tempo: str, start: int, end: int, limit_per_page: int = 1000, slice_seconds: int = 1) -> list[str]:
    """時間範囲内のトレース ID を集める。

    Tempo の検索は 1 回あたりの返却数に上限があり、上限に達したときに
    どのトレースが返るかも決まっていない。負荷をかけたときに取りこぼさないよう、
    範囲を slice_seconds 秒ずつに区切って検索する。
    """
    query = '{resource.service.namespace="shop"}'
    seen: set[str] = set()
    ids: list[str] = []

    for slice_start in range(start, end, slice_seconds):
        slice_end = min(slice_start + slice_seconds, end)
        params = urllib.parse.urlencode(
            {"q": query, "start": slice_start, "end": slice_end, "limit": limit_per_page}
        )
        try:
            body = http_get_json(f"{tempo}/api/search?{params}")
        except urllib.error.HTTPError as e:
            sys.exit(f"Tempo の検索に失敗しました: {e} (url={tempo})")
        except urllib.error.URLError as e:
            sys.exit(f"Tempo に接続できません: {e} (url={tempo})")

        traces = body.get("traces") or []
        if len(traces) >= limit_per_page:
            print(f"  警告: {slice_start} からの {slice_seconds} 秒で検索の上限 {limit_per_page} 件に達した", file=sys.stderr)
        for t in traces:
            tid = t.get("traceID")
            if tid and tid not in seen:
                seen.add(tid)
                ids.append(tid)

    return ids


def attr(attrs: list[dict], key: str) -> str | None:
    for a in attrs or []:
        if a.get("key") == key:
            v = a.get("value") or {}
            for k in ("stringValue", "intValue", "boolValue", "doubleValue"):
                if k in v:
                    return str(v[k])
    return None


def fetch_trace(tempo: str, trace_id: str) -> list[dict]:
    """1 トレース分のスパンを、必要な項目だけに正規化して返す。"""
    body = None
    for path in (f"/api/v2/traces/{trace_id}", f"/api/traces/{trace_id}"):
        try:
            body = http_get_json(f"{tempo}{path}")
            break
        except urllib.error.HTTPError:
            continue
    if body is None:
        return []

    # Tempo のバージョンによって包み方が違うので、どれでも拾えるようにする。
    resource_spans = (
        body.get("trace", {}).get("resourceSpans")
        or body.get("resourceSpans")
        or body.get("batches")
        or []
    )

    spans: list[dict] = []
    for rs in resource_spans:
        service = attr(rs.get("resource", {}).get("attributes", []), "service.name") or "?"
        for ss in rs.get("scopeSpans") or rs.get("instrumentationLibrarySpans") or []:
            for s in ss.get("spans") or []:
                spans.append(
                    {
                        "spanId": s.get("spanId"),
                        "parentSpanId": s.get("parentSpanId") or "",
                        "name": s.get("name", ""),
                        "kind": s.get("kind", ""),
                        "service": service,
                        "start": int(s.get("startTimeUnixNano") or 0),
                        "end": int(s.get("endTimeUnixNano") or 0),
                    }
                )
    return spans


def wait_until_settled(tempo: str, start: int, end: int, timeout: int, interval: int = 5) -> None:
    deadline = time.time() + timeout
    last = -1
    stable = 0
    while time.time() < deadline:
        n = len(search_trace_ids(tempo, start, end))
        stable = stable + 1 if n == last and n > 0 else 0
        print(f"  Tempo の検索結果: {n} 件", file=sys.stderr)
        if stable >= 2:
            return
        last = n
        time.sleep(interval)


def analyze(tempo: str, start: int, end: int) -> dict:
    trace_ids = search_trace_ids(tempo, start, end)
    if not trace_ids:
        return {"traces": 0, "note": "この時間範囲にトレースがありません"}

    total_spans = 0
    orphan_spans = 0
    multi_root_traces = 0
    zero_root_traces = 0
    client_rooted_traces = 0
    detached_traces = 0
    entrypoint_traces = 0
    well_formed_traces = 0
    mixed_traces = 0
    by_calls: dict[str, Counter[str]] = {c: Counter() for c in ("par", "seq", "other")}
    spans_by_service: Counter[str] = Counter()
    orphans_by_service: Counter[str] = Counter()
    spans_per_trace: Counter[int] = Counter()
    root_names: Counter[str] = Counter()

    for tid in trace_ids:
        spans = fetch_trace(tempo, tid)
        if not spans:
            continue

        ids = {s["spanId"] for s in spans}
        roots = [s for s in spans if not s["parentSpanId"]]
        orphans = [s for s in spans if s["parentSpanId"] and s["parentSpanId"] not in ids]

        total_spans += len(spans)
        orphan_spans += len(orphans)
        spans_per_trace[len(spans)] += 1

        for s in spans:
            spans_by_service[s["service"]] += 1
        for s in orphans:
            orphans_by_service[s["service"]] += 1

        if len(roots) > 1:
            multi_root_traces += 1
        if len(roots) == 0:
            zero_root_traces += 1

        for r in roots:
            root_names[f"{r['service']} · {r['name']}"] += 1

        # 断片化の主指標。client スパンが根になっているなら親を失っている。
        if any(r["kind"] in KIND_CLIENT for r in roots):
            client_rooted_traces += 1

        services = {s["service"] for s in spans}
        if "order-api" not in services and "inventory-api" in services:
            detached_traces += 1

        is_entrypoint = (
            len(roots) == 1
            and roots[0]["service"] == "order-api"
            and roots[0]["kind"] in KIND_SERVER
        )
        if is_entrypoint:
            entrypoint_traces += 1

        # POST /orders の期待形:
        #   根が order-api の server スパン 1 つで、
        #   inventory-api の server スパンが 2 本(stock と price)あり、
        #   親なし迷子がいない。
        inventory_servers = sum(
            1 for sp in spans if sp["service"] == "inventory-api" and sp["kind"] in KIND_SERVER
        )
        well_formed = is_entrypoint and inventory_servers >= 2 and not orphans
        if well_formed:
            well_formed_traces += 1

        order_servers = sum(1 for sp in spans if sp["service"] == "order-api" and sp["kind"] in KIND_SERVER)
        order_clients = [sp for sp in spans if sp["service"] == "order-api" and sp["kind"] in KIND_CLIENT and sp["name"].startswith("GET ")]
        if order_servers >= 2 or inventory_servers >= 3 or len(order_clients) >= 3:
            mixed_traces += 1

        if is_entrypoint:
            if len(order_clients) == 2:
                a, b = order_clients
                calls = "par" if a["start"] < b["end"] and b["start"] < a["end"] else "seq"
            else:
                calls = "other"
            by_calls[calls]["entrypoint"] += 1
            if well_formed:
                by_calls[calls]["well_formed"] += 1

    traces = len(trace_ids)
    return {
        "tempo": tempo,
        "window": {
            "start": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(start)),
            "end": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(end)),
            "seconds": end - start,
        },
        "traces": traces,
        "total_spans": total_spans,
        "orphan_spans": orphan_spans,
        "orphan_span_ratio": round(orphan_spans / total_spans, 4) if total_spans else 0.0,
        "multi_root_traces": multi_root_traces,
        "multi_root_ratio": round(multi_root_traces / traces, 4) if traces else 0.0,
        "client_rooted_traces": client_rooted_traces,
        "client_rooted_ratio": round(client_rooted_traces / traces, 4) if traces else 0.0,
        "entrypoint_traces": entrypoint_traces,
        "zero_root_traces": zero_root_traces,
        "detached_traces": detached_traces,
        "detached_ratio": round(detached_traces / traces, 4) if traces else 0.0,
        "well_formed_traces": well_formed_traces,
        "well_formed_ratio": round(well_formed_traces / traces, 4) if traces else 0.0,
        "mixed_traces": mixed_traces,
        "entrypoint_by_calls": {c: dict(v) for c, v in by_calls.items()},
        "spans_by_service": dict(spans_by_service.most_common()),
        "orphans_by_service": dict(orphans_by_service.most_common()),
        "spans_per_trace_histogram": dict(sorted(spans_per_trace.items())),
        "root_span_names": dict(root_names.most_common()),
    }


def print_report(r: dict, label: str | None) -> None:
    if r.get("traces", 0) == 0:
        print(r.get("note", "トレースがありません"))
        return

    head = f"Tempo トレース集計{f' [{label}]' if label else ''}"
    print(f"\n{head}")
    print(f"  範囲       : {r['window']['start']} 〜 {r['window']['end']} ({r['window']['seconds']}s)")
    print(f"  トレース数 : {r['traces']}")
    print(f"  スパン数   : {r['total_spans']}")
    print()
    print(f"  親を失ったスパン   : {r['orphan_spans']:>7} / {r['total_spans']:<7} ({r['orphan_span_ratio']:.2%})")
    print(f"  根が 2 つ以上      : {r['multi_root_traces']:>7} / {r['traces']:<7} ({r['multi_root_ratio']:.2%})")
    print(f"  根が client (断片) : {r['client_rooted_traces']:>7} / {r['traces']:<7} ({r['client_rooted_ratio']:.2%})")
    print(f"  order から分離     : {r['detached_traces']:>7} / {r['traces']:<7} ({r['detached_ratio']:.2%})")
    print(f"  入口トレース       : {r['entrypoint_traces']:>7} / {r['traces']:<7}")
    print(f"  期待どおりの形     : {r['well_formed_traces']:>7} / {r['traces']:<7} ({r['well_formed_ratio']:.2%})")
    print(f"  混入               : {r['mixed_traces']:>7} / {r['traces']:<7}")
    print(f"  入口の呼び出し方別 : {r['entrypoint_by_calls']}")
    print(f"\n  根になったスパン: {r['root_span_names']}")
    if r["orphans_by_service"]:
        print(f"\n  親を失ったスパンの内訳: {r['orphans_by_service']}")
    print(f"  サービス別スパン数    : {r['spans_by_service']}")
    print(f"  1 トレースあたりスパン数の分布: {r['spans_per_trace_histogram']}")
    print()


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--tempo", default=DEFAULT_TEMPO, help=f"Tempo の HTTP API (既定: {DEFAULT_TEMPO})")
    p.add_argument("--since", default="10m", help="現在から遡る期間 (既定: 10m)")
    p.add_argument("--start", type=int, help="開始 unix 秒 (--since より優先)")
    p.add_argument("--end", type=int, help="終了 unix 秒")
    p.add_argument("--json", help="結果を JSON で書き出すパス")
    p.add_argument("--label", help="レポートの見出しに付けるラベル (例: VT=on)")
    p.add_argument("--settle", type=int, default=0, help="検索件数が 3 回続けて同じになるまで最大この秒数待つ")
    args = p.parse_args()

    end = args.end or int(time.time())
    start = args.start if args.start is not None else end - parse_duration(args.since)

    if end >= time.time():
        time.sleep(end - time.time() + 1)
    if args.settle:
        wait_until_settled(args.tempo, start, end, args.settle)
    result = analyze(args.tempo, start, end)
    if args.label:
        result["label"] = args.label
    print_report(result, args.label)

    if args.json:
        import os

        os.makedirs(os.path.dirname(args.json) or ".", exist_ok=True)
        with open(args.json, "w", encoding="utf-8") as f:
            json.dump(result, f, ensure_ascii=False, indent=2)
        print(f"JSON を書き出しました: {args.json}")


if __name__ == "__main__":
    main()
