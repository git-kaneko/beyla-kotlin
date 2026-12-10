# 各 step スクリプトが source して使う共通処理。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

env_value() {
  local key=$1 default=$2 val=""
  [[ -f .env ]] && val=$(grep -E "^${key}=" .env | tail -1 | cut -d= -f2- || true)
  echo "${val:-$default}"
}

ORDER_URL=${ORDER_URL:-http://localhost:8080}
INVENTORY_URL=${INVENTORY_URL:-http://localhost:8081}
TEMPO_URL=${TEMPO_URL:-http://localhost:3200}
PROMETHEUS_URL=${PROMETHEUS_URL:-http://localhost:$(env_value PROMETHEUS_PORT 9090)}

say()  { printf '\n\033[1m%s\033[0m\n' "$*"; }
info() { printf '  %s\n' "$*"; }

require_env_file() {
  if [[ ! -f .env ]]; then
    info ".env がないので .env.example からコピーします"
    cp .env.example .env
    if [[ "$(uname -s)" == Darwin ]]; then
      info "macOS なので compose.mac.yaml と results/mac を使う設定にします"
      sed -i '' -e 's/^# COMPOSE_FILE=/COMPOSE_FILE=/' -e 's/^# RESULTS_DIR=/RESULTS_DIR=/' .env
    fi
  fi
  RESULTS_DIR=$(env_value RESULTS_DIR results)
  mkdir -p "$RESULTS_DIR"
}

# 仮想スレッドの ON / OFF を切り替えてアプリだけ入れ替える。
# Beyla / Tempo / Prometheus は落とさない(トレースを残したまま比較するため)。
restart_apps_with_vt() {
  local vt=$1
  say "アプリを VT=${vt} で入れ替える"
  VT="$vt" docker compose up -d --force-recreate --no-deps order-api inventory-api
  wait_for_apps
  # Beyla が新しいプロセスを見つけて Java エージェントを注入し終わるまで待つ。
  info "Beyla の discovery とエージェント注入を待つ (20 秒)"
  sleep 20
}

wait_for_apps() {
  local i
  for i in $(seq 1 60); do
    if curl -sf "$ORDER_URL/healthz" >/dev/null 2>&1 \
       && curl -sf "$INVENTORY_URL/healthz" >/dev/null 2>&1; then
      info "両サービスが応答しました"
      info "order-api:     $(curl -s "$ORDER_URL/healthz")"
      info "inventory-api: $(curl -s "$INVENTORY_URL/healthz")"
      return 0
    fi
    sleep 2
  done
  echo "アプリが起動しませんでした。docker compose logs order-api inventory-api を見てください。" >&2
  return 1
}

wait_for_tempo() {
  local i
  for i in $(seq 1 60); do
    if curl -sf "$TEMPO_URL/ready" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  echo "Tempo が ready になりません。" >&2
  return 1
}

# Beyla のログから Java エージェント注入の形跡を拾う。
# README 7 の記録事項 4(Beyla の起動ログ)にあたる。
show_beyla_agent_log() {
  say "Beyla のログ(Java エージェント関連)"
  docker compose logs --no-log-prefix beyla 2>&1 \
    | grep -iE "java|agent|inject|attach|discover|instrument" \
    | tail -25 \
    || info "(該当する行はありませんでした)"
}

post_order() {
  local sku=${1:-SKU-001}
  curl -sS -X POST "$ORDER_URL/orders" \
    -H 'Content-Type: application/json' \
    -d "{\"sku\":\"$sku\",\"quantity\":1}"
}
