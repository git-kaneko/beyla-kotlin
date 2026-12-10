#!/usr/bin/env bash
# README 6 手順 0:
#   Beyla + 適当な HTTP コンテナだけで起動し、BEYLA_TRACE_PRINTER でスパンが
#   標準出力に出るかを見る。アプリを書く前の疎通確認にあたる。
#
# このリポジトリのアプリは使わず、Beyla 公式ドキュメントと同じ構成
# (goblog + pid: service:<名前>) をそのまま試す。
# ここで出なければ、アプリ側の問題ではなく環境側の問題と切り分けられる。
#
# 注意: goblog はコンテナ内 8443 で **HTTPS** を話す。
#       http:// で叩くと Go の TLS サーバが 400 を返すだけで、
#       HTTP スパンは 1 本も出ない。必ず https + -k で叩く。
set -euo pipefail

cd "$(dirname "$0")/.."

BEYLA_VERSION=${BEYLA_VERSION:-3.46.0}
WORK=$(mktemp -d)
trap 'docker compose -f "$WORK/compose.yaml" down -v >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

cat > "$WORK/compose.yaml" <<YAML
name: beyla-smoke
services:
  goblog:
    image: mariomac/goblog:dev
    ports:
      - "18443:8443"
  beyla:
    image: grafana/beyla:${BEYLA_VERSION}
    pid: "service:goblog"
    privileged: true
    environment:
      BEYLA_TRACE_PRINTER: text
      BEYLA_OPEN_PORT: "8443"
      BEYLA_LOG_LEVEL: info
YAML

echo "== 手順 0: Beyla 単体の疎通確認 (beyla ${BEYLA_VERSION}) =="
echo
docker compose -f "$WORK/compose.yaml" up -d

echo "-- 起動待ち (15 秒) --"
sleep 15

echo "-- goblog を叩く (HTTPS、自己署名なので -k) --"
HTTP_OK=0
for i in 1 2 3 4 5; do
  CODE=$(curl -sk -o /dev/null -w '%{http_code}' "https://localhost:18443/" || echo "000")
  echo "  [$CODE] https://localhost:18443/"
  [[ "$CODE" == "200" ]] && HTTP_OK=$((HTTP_OK + 1))
done

echo
echo "-- 5 秒待ってから Beyla のログを見る --"
sleep 5
LOG=$(docker compose -f "$WORK/compose.yaml" logs --no-log-prefix beyla 2>&1)

echo "$LOG" | tail -30
echo

# 判定は 2 段階に分ける。
#   1. Beyla が対象プロセスに attach できたか (= 環境が対応しているか)
#   2. 実際に HTTP スパンが出たか (= リクエストが届いたか)
# この 2 つを混ぜると、curl の失敗を「Beyla が動かない」と誤判定する。
ATTACHED=no
SPANS=no
echo "$LOG" | grep -q "instrumenting process" && ATTACHED=yes
echo "$LOG" | grep -qE '\) HTTP\(subType' && SPANS=yes

echo "== 判定 =="
if [[ "$ATTACHED" == yes ]]; then
  echo "  ✓ Beyla が対象プロセスに attach できました。"
  echo "$LOG" | grep "instrumenting process" | sed 's/^/      /' | tail -3
else
  echo "  ✗ attach できていません(ログに \"instrumenting process\" がない)。"
fi

if [[ "$SPANS" == yes ]]; then
  echo "  ✓ HTTP スパンが標準出力に出ました。"
  echo "$LOG" | grep -E '\) HTTP\(subType' | tail -2 | sed 's/^/      /'
else
  echo "  ✗ HTTP スパンが出ていません。"
fi
echo

if [[ "$ATTACHED" == yes && "$SPANS" == yes ]]; then
  echo "  → goblog(Go)の計測はできています。"
  RESULT=ok

  # ここが通っても Java が動くとは限らない。
  # Go は専用の uprobe 経路を使うが、Java を含む他の言語は汎用トレーサを使い、
  # そちらは security_socket_accept への kprobe を必要とする。
  # WSL2 の既定カーネルのようにこのシンボルがないと、Go だけ動いて Java は
  # スパンが 1 本も出ない、という紛らわしい状態になる。
  HAS_LSM_SOCK=$(docker run --rm --privileged --pid=host alpine \
    sh -c 'grep -c "security_socket_accept" /proc/kallsyms 2>/dev/null || echo 0' 2>/dev/null | tr -d '[:space:]')
  if [[ "$HAS_LSM_SOCK" =~ ^[0-9]+$ ]] && (( HAS_LSM_SOCK > 0 )); then
    echo "  ✓ security_socket_accept もあるので、Java アプリも計測できます。"
    echo "    手順 1 以降に進めます。"
  else
    echo
    echo "  ✗ ただし security_socket_accept がカーネルにありません。"
    echo "    goblog は Go なので動きましたが、**Java アプリは計測できません**。"
    echo "    Go は専用の uprobe 経路を使うのに対し、Java は汎用トレーサを使い、"
    echo "    そちらがこの kprobe を必須としているためです。"
    echo
    echo "    → scripts/check-host.sh を実行して、打てる手を確認してください。"
    RESULT=ng
  fi
elif [[ "$ATTACHED" == yes ]]; then
  echo "  → Beyla 自体は動いていますが、リクエストが goblog に届いていません。"
  echo "     curl の成功回数: ${HTTP_OK}/5"
  echo "     http:// で叩いていないか、18443 が他と衝突していないかを確認してください。"
  RESULT=ng
else
  echo "  → 環境側の問題の可能性が高い。よくある原因:"
  echo "       - カーネルが 5.8 未満、または BTF が無効  → scripts/check-host.sh"
  echo "       - privileged が効いていない"
  echo "       - 起動が間に合っていない (sleep を伸ばして再実行)"
  RESULT=ng
fi

# 出るが実害のない警告は、毎回悩まなくて済むようここで説明しておく。
if echo "$LOG" | grep -q "bpffs"; then
  echo
  echo "  参考: \"creating or accessing OTEL namespace in bpffs failed\" が出ていますが、"
  echo "        これは pin したマップを使う機能(プロファイル相関)が無効になるだけで、"
  echo "        トレースとメトリクスには影響しません。"
fi
if echo "$LOG" | grep -q "uprobe_multi not supported"; then
  echo
  echo "  参考: \"bpf_link_uprobe_multi not supported\" も無害です。"
  echo "        カーネル 6.6 未満では uprobe を perf event として付ける経路に落ちるだけです。"
fi

echo
echo "  README 7 の記録事項 3 として、この結果とカーネル版数を控えておく。"
echo "  カーネル: $(docker run --rm alpine uname -r 2>/dev/null || echo '不明')"
echo

[[ "$RESULT" == ok ]]
