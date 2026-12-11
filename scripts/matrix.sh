#!/usr/bin/env bash
# 仮想スレッド × 呼び出し方 × Executor × Java エージェントの組み合わせを測る。
#
# 使い方:
#   scripts/matrix.sh                                  # 既定の 7 セル(2×2 + 切り分け 3 セル)
#   scripts/matrix.sh on:seq:spring-default:noagent    # セルを指定
#   LOAD=k6 OUT=load scripts/matrix.sh on:seq:spring-default:agent on:seq:spring-default:noagent
#
# セルの書式: <vt>:<calls>:<executor>:<agent>
#   vt       on | off
#   calls    seq | par | mix(k6 のみ。リクエストごとに X-Calls: par / seq を半々で送る)
#   executor spring-default | jdk-vt-per-task | platform-per-task | fixed-pool
#   agent    agent | noagent
#
# 環境変数:
#   LOAD      curl(既定。REQUESTS 件を直列に送る)| k6(K6_VUS / K6_DURATION / K6_SLEEP で負荷)
#   REQUESTS  curl のときの件数(既定 30)
#   WARMUP    curl のときの捨てリクエスト数(既定 3。集計の時間窓には入れない)
#   OUT       結果の置き場所 $RESULTS_DIR/$OUT(既定 matrix)
source "$(dirname "$0")/lib.sh"

LOAD=${LOAD:-curl}
REQUESTS=${REQUESTS:-30}
WARMUP=${WARMUP:-3}
OUT=${OUT:-matrix}
K6_VUS=${K6_VUS:-50}
K6_DURATION=${K6_DURATION:-20s}
K6_SLEEP=${K6_SLEEP:-0.2}

DEFAULT_CELLS=(
  off:seq:spring-default:agent
  off:par:spring-default:agent
  on:seq:spring-default:agent
  on:par:spring-default:agent
  on:par:jdk-vt-per-task:agent
  off:par:platform-per-task:agent
  on:par:fixed-pool:agent
)
if [[ $# -gt 0 ]]; then CELLS=("$@"); else CELLS=("${DEFAULT_CELLS[@]}"); fi

require_env_file
OUT_DIR="$RESULTS_DIR/$OUT"
mkdir -p "$OUT_DIR"

say "スタックを起動する"
docker compose up -d
wait_for_tempo
wait_for_apps

CURRENT_AGENT=""

set_agent() {
  local agent=$1
  [[ "$CURRENT_AGENT" == "$agent" ]] && return 0
  say "Beyla を JAVAAGENT=${agent} で入れ替える"
  JAVAAGENT="$agent" docker compose up -d --force-recreate --no-deps beyla
  sleep 10
  CURRENT_AGENT=$agent
}

restart_apps() {
  local vt=$1 par=$2 exec=$3
  say "アプリを VT=${vt} PARALLEL_CALLS=${par} EXECUTOR_MODE=${exec} で入れ替える"
  VT="$vt" PARALLEL_CALLS="$par" EXECUTOR_MODE="$exec" JAVAAGENT="$CURRENT_AGENT" \
    docker compose up -d --force-recreate --no-deps order-api inventory-api
  wait_for_apps
  info "Beyla の discovery とエージェント注入を待つ (20 秒)"
  sleep 20
}

send_curl() {
  local n=$1 i
  for i in $(seq 1 "$n"); do
    curl -s -o /dev/null -X POST "$ORDER_URL/orders" \
      -H 'Content-Type: application/json' -d '{"sku":"SKU-001","quantity":1}'
    sleep 0.2
  done
}

send_k6() {
  local vus=$1 duration=$2
  docker compose --profile load run --rm -e "K6_VUS=${vus}" -e "K6_DURATION=${duration}" -e "K6_SLEEP=${K6_SLEEP}" -e "K6_CALLS=${K6_CALLS:-}" k6
}

run_cell() {
  local cell=$1 vt par exec agent
  IFS=: read -r vt par exec agent <<<"$cell"
  local vt_b par_b agent_b
  case "$vt" in on) vt_b=true ;; off) vt_b=false ;; *) echo "vt が不正: $cell" >&2; return 2 ;; esac
  K6_CALLS=""
  case "$par" in par) par_b=true ;; seq) par_b=false ;; mix) par_b=true; K6_CALLS=mix ;; *) echo "calls が不正: $cell" >&2; return 2 ;; esac
  case "$agent" in agent) agent_b=true ;; noagent) agent_b=false ;; *) echo "agent が不正: $cell" >&2; return 2 ;; esac

  set_agent "$agent_b"
  local app_start=$(date +%s)
  restart_apps "$vt_b" "$par_b" "$exec"

  say "$cell: ウォームアップ"
  if [[ "$LOAD" == k6 ]]; then send_k6 5 10s >/dev/null 2>&1 || true; else send_curl "$WARMUP"; fi
  sleep 3

  say "$cell: 計測 (LOAD=$LOAD)"
  local t0=$(date +%s)
  if [[ "$LOAD" == k6 ]]; then send_k6 "$K6_VUS" "$K6_DURATION" | tail -25 || true; else send_curl "$REQUESTS"; fi
  local t1=$(( $(date +%s) + 1 ))

  local applog="$OUT_DIR/$cell.order-api.log"
  docker compose logs --no-log-prefix --since "$t0" --until "$t1" order-api 2>/dev/null | grep ' carrier ' >"$applog" || true
  local injections
  injections=$(docker compose logs --no-log-prefix --since "$app_start" beyla 2>/dev/null \
    | grep -c 'injecting OpenTelemetry eBPF instrumentation for Java process' || true)

  python3 scripts/analyze-traces.py \
    --tempo "$TEMPO_URL" --start "$t0" --end "$t1" \
    --settle 180 --label "$cell" --json "$OUT_DIR/$cell.json"

  CELL="$cell" LOAD="$LOAD" INJECTIONS="$injections" APPLOG="$applog" JSON="$OUT_DIR/$cell.json" python3 - <<'PYEOF'
import json, os
path = os.environ["JSON"]
r = json.load(open(path))
lines = open(os.environ["APPLOG"]).read().splitlines()
vt, calls, executor, agent = os.environ["CELL"].split(":")
r.update(
    cell={"vt": vt, "calls": calls, "executor": executor, "agent": agent},
    load=os.environ["LOAD"],
    requests=len(lines),
    carrier_switched=sum(1 for l in lines if "switched=true" in l),
    requests_by_calls={c: sum(1 for l in lines if f"calls={c} " in l) for c in ("par", "seq")},
    java_agent_injections=int(os.environ["INJECTIONS"] or 0),
)
json.dump(r, open(path, "w"), ensure_ascii=False, indent=2)
print(f"  リクエスト数 {r['requests']} / carrier が変わった {r['carrier_switched']} / エージェント注入 {r['java_agent_injections']} 回")
PYEOF
}

for cell in "${CELLS[@]}"; do
  run_cell "$cell"
done

if [[ "$CURRENT_AGENT" != true ]]; then
  set_agent true
  restart_apps "$(env_value VT false)" "$(env_value PARALLEL_CALLS true)" "$(env_value EXECUTOR_MODE spring-default)"
fi

python3 scripts/matrix-report.py "$OUT_DIR"
