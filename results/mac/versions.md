# 検証環境のバージョン

記録日時: 2026-12-10 22:36:13 JST

| 項目 | 値 |
| --- | --- |
| Beyla イメージ | grafana/beyla:3.46.0 |
| Spring Boot | 4.1.3 |
| Kotlin | 2.3.21 |
| JDK (コンテナ) | openjdk version "21.0.13.1" 2026-11-17 LTS |
| Docker | Docker version 29.9.2, build a82e528 |
| Docker Compose | 5.6.1 |
| カーネル (コンテナから) | 7.0.14-linuxkit |
| カーネル (ホストの uname) | 27.2.0 |
| OS | Darwin arm64 |

## コンテナイメージ

```
  grafana/k6:1.8.3
  beyla-kotlin-inventory-api
  grafana/beyla:3.46.0
  grafana/tempo:2.10.10
  postgres:18.7-alpine
  prom/prometheus:v3.16.0
  grafana/grafana:13.2.7
  beyla-kotlin-order-api
```

## .env

```
VT=false
PARALLEL_CALLS=true
BEYLA_VERSION=3.46.0
CONTEXT_PROPAGATION=all
BEYLA_TRACE_PRINTER=disabled
BEYLA_LOG_LEVEL=info
K6_VUS=50
K6_DURATION=60s
DB_POOL_SIZE=30
WORKER_POOL_SIZE=64
COMPOSE_FILE=compose.yaml:compose.mac.yaml
RESULTS_DIR=results/mac
PROMETHEUS_PORT=19090
```
