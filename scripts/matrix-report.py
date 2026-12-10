#!/usr/bin/env python3
"""scripts/matrix.sh の結果 JSON を 1 枚の表にする。

使い方:
    python3 scripts/matrix-report.py results/mac/matrix
"""

from __future__ import annotations

import json
import sys
from pathlib import Path


def pct(n: int, d: int) -> str:
    return f"{n}/{d} ({n / d:.1%})" if d else "-"


def main() -> None:
    out_dir = Path(sys.argv[1])
    rows = []
    for path in sorted(out_dir.glob("*.json")):
        r = json.loads(path.read_text(encoding="utf-8"))
        if "cell" in r:
            rows.append(r)
    if not rows:
        sys.exit(f"結果 JSON がありません: {out_dir}")

    lines = [
        f"# {out_dir.name}: スレッドの受け渡し方ごとのトレースの形",
        "",
        "`scripts/matrix.sh` の出力から `scripts/matrix-report.py` で作った表。",
        "",
        "| VT | 呼び出し | Executor | Java エージェント | 負荷 | リクエスト | トレース | 根が client (断片) | 期待どおりの形 / リクエスト | carrier が変わったリクエスト |",
        "| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: |",
    ]
    for r in rows:
        c = r["cell"]
        req = r.get("requests", 0)
        traces = r.get("traces", 0)
        lines.append(
            "| "
            + " | ".join(
                [
                    c["vt"],
                    c["calls"],
                    c["executor"],
                    "ON" if c["agent"] == "agent" else "OFF",
                    r.get("load", "-"),
                    str(req),
                    str(traces),
                    pct(r.get("client_rooted_traces", 0), traces),
                    pct(r.get("well_formed_traces", 0), req),
                    pct(r.get("carrier_switched", 0), req),
                ]
            )
            + " |"
        )
    lines += [
        "",
        "## 根になったスパンの内訳",
        "",
    ]
    for r in rows:
        lines.append(f"- **{r['label']}**: `{r.get('root_span_names', {})}`")
    lines += ["", "## 1 トレースあたりのスパン数", ""]
    for r in rows:
        lines.append(f"- **{r['label']}**: `{r.get('spans_per_trace_histogram', {})}`")
    lines.append("")

    text = "\n".join(lines)
    (out_dir / "summary.md").write_text(text, encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
