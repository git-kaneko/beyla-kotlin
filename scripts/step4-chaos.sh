#!/usr/bin/env bash
# README 6 手順 4:
#   /chaos を叩いて、Grafana で Errors と Duration が動くかを見る。
source "$(dirname "$0")/lib.sh"

require_env_file

say "スタックを起動する"
docker compose up -d
wait_for_apps

say "正常系: delayMs=0 status=200 を 20 回"
for i in $(seq 1 20); do
  curl -sS -o /dev/null -w "  [%{http_code}] %{time_total}s\n" \
    "$INVENTORY_URL/chaos?delayMs=0&status=200"
done

say "遅延: delayMs=800 を 20 回 (Duration が動くはず)"
for i in $(seq 1 20); do
  curl -sS -o /dev/null -w "  [%{http_code}] %{time_total}s\n" \
    "$INVENTORY_URL/chaos?delayMs=800&status=200"
done

say "エラー: status=500 を 20 回 (Errors が動くはず)"
for i in $(seq 1 20); do
  curl -sS -o /dev/null -w "  [%{http_code}] %{time_total}s\n" \
    "$INVENTORY_URL/chaos?delayMs=0&status=500"
done

say "存在しない SKU で order-api 経由のエラーも出す (20 回)"
for i in $(seq 1 20); do
  curl -sS -o /dev/null -w "  [%{http_code}]\n" \
    -X POST "$ORDER_URL/orders" -H 'Content-Type: application/json' \
    -d '{"sku":"NO-SUCH-SKU","quantity":1}'
done

say "Prometheus 側の見え方"
info "5xx のレート:"
curl -sG "http://localhost:9090/api/v1/query" \
  --data-urlencode 'query=sum by (service_name) (rate(http_server_request_duration_seconds_count{http_response_status_code=~"5.."}[1m]))' \
  | python3 -m json.tool 2>/dev/null | head -40 || true

say "まとめ"
info "Grafana: http://localhost:3000 → Dashboards → Beyla → 'Beyla RED'"
info "メトリクスが出てこないときは、まず Beyla の raw メトリクスを見る:"
info "  curl -s http://localhost:8999/metrics | grep http_server_request_duration"
