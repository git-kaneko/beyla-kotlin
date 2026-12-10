#!/usr/bin/env bash
# README 7 の記録事項 1:
#   Beyla のイメージタグ、JDK、Spring Boot、Docker、カーネル。
# 記事に貼れる形で results/versions.md に書き出す。
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p results
OUT=results/versions.md

bootver=$(grep -oP 'id\("org\.springframework\.boot"\) version "\K[^"]+' build.gradle.kts)
ktver=$(grep -oP 'kotlin\("jvm"\) version "\K[^"]+' build.gradle.kts)
beylaver=$(grep -E '^BEYLA_VERSION=' .env 2>/dev/null | cut -d= -f2 || echo "(.env なし)")

{
  echo "# 検証環境のバージョン"
  echo
  echo "記録日時: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo
  echo "| 項目 | 値 |"
  echo "| --- | --- |"
  echo "| Beyla イメージ | grafana/beyla:${beylaver} |"
  echo "| Spring Boot | ${bootver} |"
  echo "| Kotlin | ${ktver} |"
  echo "| JDK (コンテナ) | $(docker run --rm eclipse-temurin:21-jdk-noble java -version 2>&1 | head -1) |"
  echo "| Docker | $(docker --version) |"
  echo "| Docker Compose | $(docker compose version --short 2>/dev/null || echo '不明') |"
  echo "| カーネル (コンテナから) | $(docker run --rm alpine uname -r 2>/dev/null || echo '不明') |"
  echo "| カーネル (ホストの uname) | $(uname -r) |"
  echo "| OS | $(uname -s) $(uname -m) |"
  echo
  echo "## コンテナイメージ"
  echo
  echo '```'
  grep -E '^\s+image: ' compose.yaml | sed 's/^\s*image: /  /'
  echo '```'
  echo
  echo "## .env"
  echo
  echo '```'
  grep -vE '^\s*(#|$)' .env 2>/dev/null || echo '(.env なし)'
  echo '```'
} > "$OUT"

cat "$OUT"
echo
echo "書き出しました: $OUT"
