#!/usr/bin/env bash
# README 6 手順 1 と 2:
#   手順 1 = 仮想スレッド OFF で POST /orders
#   手順 2 = 仮想スレッド ON  で同じ操作
# どちらも「order → inventory ×2 → SQL が 1 トレースに繋がるか」を見る。
#
# 使い方:
#   scripts/step1-2-trace.sh          # OFF → ON の順に両方
#   scripts/step1-2-trace.sh off      # OFF だけ
#   scripts/step1-2-trace.sh on       # ON だけ
source "$(dirname "$0")/lib.sh"

MODE=${1:-both}
REQUESTS=${REQUESTS:-5}

require_env_file

say "スタックを起動する"
docker compose up -d
wait_for_tempo
wait_for_apps

run_one() {
  local vt=$1 label=$2
  restart_apps_with_vt "$vt"

  say "$label: POST /orders を ${REQUESTS} 回"
  local t0=$(date +%s)
  for i in $(seq 1 "$REQUESTS"); do
    info "$(post_order SKU-001)"
    sleep 0.5
  done

  local t1=$(( $(date +%s) + 1 ))

  say "$label: 集計 (Tempo の検索に出そろうまで最大 120 秒待つ)"
  python3 scripts/analyze-traces.py \
    --tempo "$TEMPO_URL" \
    --start "$t0" --end "$t1" \
    --settle 120 \
    --label "$label" \
    --json "$RESULTS_DIR/step1-2-${vt}.json" || true

  say "$label: トレースの形"
  python3 scripts/show-trace.py --since 5m --count 3 --tempo "$TEMPO_URL" || true
}

case "$MODE" in
  off)  run_one false "手順 1 (仮想スレッド OFF)" ;;
  on)   run_one true  "手順 2 (仮想スレッド ON)" ;;
  both)
    run_one false "手順 1 (仮想スレッド OFF)"
    run_one true  "手順 2 (仮想スレッド ON)"
    ;;
  *) echo "使い方: $0 [off|on|both]" >&2; exit 2 ;;
esac

show_beyla_agent_log

say "まとめ"
info "結果 JSON: $RESULTS_DIR/step1-2-*.json"
info "Grafana でも見る: http://localhost:3000 → Explore → Tempo"
