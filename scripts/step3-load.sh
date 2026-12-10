#!/usr/bin/env bash
# README 6 手順 3:
#   負荷をかけて(k6 で同時 50 以上)、親を失ったスパンの割合を OFF / ON で比較する。
#
# README 6 の注記にあるとおり、単発リクエストでは carrier の載せ替えが
# 起きにくく差が出ない。ここで初めて数字として出るはず。
#
# 結果は $RESULTS_DIR/step3-{false,true}.json と step3-summary.md に残る(既定は results/、mac は results/mac/)。
# README 7 の記録事項 2 がこれにあたる。
source "$(dirname "$0")/lib.sh"

require_env_file
K6_VUS=${K6_VUS:-50}
K6_DURATION=${K6_DURATION:-60s}

say "スタックを起動する"
docker compose up -d
wait_for_tempo
wait_for_apps

run_load() {
  local vt=$1 label=$2
  restart_apps_with_vt "$vt"

  say "$label: ウォームアップ (10 秒)"
  K6_VUS=5 K6_DURATION=10s docker compose --profile load run --rm \
    -e K6_VUS=5 -e K6_DURATION=10s k6 >/dev/null 2>&1 || true
  sleep 5

  say "$label: 本番負荷 (VUs=${K6_VUS}, duration=${K6_DURATION})"
  local t0=$(date +%s)
  docker compose --profile load run --rm \
    -e "K6_VUS=${K6_VUS}" -e "K6_DURATION=${K6_DURATION}" k6 || true
  local t1=$(date +%s)

  info "Tempo への書き込みが落ち着くまで待つ (30 秒)"
  sleep 30

  python3 scripts/analyze-traces.py \
    --tempo "$TEMPO_URL" \
    --start "$t0" --end "$t1" \
    --label "$label" \
    --json "$RESULTS_DIR/step3-${vt}.json"
}

run_load false "仮想スレッド OFF"
run_load true  "仮想スレッド ON"

show_beyla_agent_log

say "OFF / ON の比較表を作る"
RESULTS_DIR="$RESULTS_DIR" python3 - <<'PYEOF'
import json, os

rows = []
for vt, label in (("false", "OFF"), ("true", "ON")):
    path = os.path.join(os.environ["RESULTS_DIR"], f"step3-{vt}.json")
    if os.path.exists(path):
        rows.append((label, json.load(open(path))))

if not rows:
    raise SystemExit("結果 JSON がありません")

def pct(x): return f"{x:.2%}"

lines = [
    "# 手順 3: 負荷をかけたときの親子関係 (README 7 記録事項 2)",
    "",
    "| 指標 | " + " | ".join(l for l, _ in rows) + " |",
    "| --- | " + " | ".join("---" for _ in rows) + " |",
    "| トレース数 | " + " | ".join(str(r['traces']) for _, r in rows) + " |",
    "| スパン数 | " + " | ".join(str(r['total_spans']) for _, r in rows) + " |",
    "| 親を失ったスパン | " + " | ".join(f"{r['orphan_spans']} ({pct(r['orphan_span_ratio'])})" for _, r in rows) + " |",
    "| 根が 2 つ以上のトレース | " + " | ".join(f"{r['multi_root_traces']} ({pct(r['multi_root_ratio'])})" for _, r in rows) + " |",
    "| order から分離したトレース | " + " | ".join(f"{r['detached_traces']} ({pct(r['detached_ratio'])})" for _, r in rows) + " |",
    "| 期待どおりの形のトレース | " + " | ".join(f"{r['well_formed_traces']} ({pct(r['well_formed_ratio'])})" for _, r in rows) + " |",
    "",
]
out = os.path.join(os.environ["RESULTS_DIR"], "step3-summary.md")
open(out, "w", encoding="utf-8").write("\n".join(lines))
print("\n".join(lines))
print(f"書き出しました: {out}")
PYEOF
