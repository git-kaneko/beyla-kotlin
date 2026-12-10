#!/usr/bin/env bash
# README 5「前提」/ README 8 未確認事項 1 の下調べ。
# Beyla を動かす前に、ホスト(= Docker が実際に使う Linux カーネル)の条件を見る。
set -uo pipefail

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
ng()   { printf '  \033[31m✗\033[0m %s\n' "$*"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; }

echo
echo "== Docker =="
if ! command -v docker >/dev/null 2>&1; then
  ng "docker コマンドが見つかりません"
  echo
  echo "  WSL2 なら Docker Desktop の Settings → Resources → WSL Integration で"
  echo "  このディストリを有効にしてください。"
  exit 1
fi
ok "docker: $(docker --version)"
if ! docker info >/dev/null 2>&1; then
  ng "docker デーモンに接続できません"
  exit 1
fi
ok "docker compose: $(docker compose version --short 2>/dev/null || echo '不明')"

echo
echo "== Docker が使うカーネル =="
# ホストの uname ではなく、コンテナから見えるカーネルを見る。
# macOS + Docker Desktop や WSL2 では、この 2 つが別物になる。
KERNEL=$(docker run --rm alpine uname -r 2>/dev/null)
if [[ -z "$KERNEL" ]]; then
  ng "コンテナからカーネル版数を取得できませんでした"
  exit 1
fi
echo "  カーネル: $KERNEL"

VER=${KERNEL%%-*}
MAJOR=${VER%%.*}
REST=${VER#*.}
MINOR=${REST%%.*}
[[ "$MAJOR" =~ ^[0-9]+$ ]] || MAJOR=0
[[ "$MINOR" =~ ^[0-9]+$ ]] || MINOR=0
KNUM=$((MAJOR * 1000 + MINOR))

PROP="all"
if (( KNUM >= 5017 )); then
  ok "5.17 以上 → HTTP ヘッダでのコンテキスト伝播が使える (CONTEXT_PROPAGATION=all)"
elif (( KNUM >= 5008 )); then
  warn "5.8 以上 5.17 未満 → Beyla は動くが、HTTP ヘッダ注入には bpf_loop が要るため使えない"
  echo "      .env を CONTEXT_PROPAGATION=tcp にしてください。"
  echo "      今回は order / inventory の両方を Beyla が計測しているので、"
  echo "      TCP オプション経由の伝播で分散トレースは成立します。"
  PROP="tcp"
else
  ng "5.8 未満 → Beyla の要件を満たしません"
  PROP="disabled"
fi

echo
echo "== BTF =="
if docker run --rm -v /sys/kernel/btf:/btf:ro alpine test -e /btf/vmlinux 2>/dev/null; then
  ok "/sys/kernel/btf/vmlinux があります"
else
  warn "/sys/kernel/btf/vmlinux を確認できませんでした (CONFIG_DEBUG_INFO_BTF=y が必要)"
fi

echo
echo "== LSM のソケットフック (Java / 非 Go アプリに必須) =="
# Beyla の汎用トレーサ(Go 以外のすべての言語)は security_socket_accept に
# kprobe を張る。このシンボルは CONFIG_SECURITY_NETWORK=y のときだけ存在する。
# WSL2 の既定カーネル(5.15 系)はこれを無効にしてビルドされているため、
# Go アプリは計測できるのに Java アプリはスパンが 1 本も出ない、という状態になる。
#
# Go は専用の uprobe 経路を使うのでこの kprobe を必要としない。
# つまり goblog を使った手順 0 が通っても、Java が動く保証にはならない。
HAS_LSM_SOCK=$(docker run --rm --privileged --pid=host alpine   sh -c 'grep -c "security_socket_accept" /proc/kallsyms 2>/dev/null || echo 0' 2>/dev/null | tr -d '[:space:]')
JAVA_OK=yes
if [[ "$HAS_LSM_SOCK" =~ ^[0-9]+$ ]] && (( HAS_LSM_SOCK > 0 )); then
  ok "security_socket_accept あり → Java アプリも計測できます"
else
  ng "security_socket_accept がカーネルに存在しません"
  JAVA_OK=no
  echo "      このカーネルでは Beyla の汎用トレーサが読み込めず、"
  echo "      Java アプリのスパンが 1 本も出ません(Go アプリだけは動きます)。"
  echo "      実測したエラー:"
  echo "        couldn't load tracer ... instrumenting function \"security_socket_accept\": ..."
  echo "        ... token __x64_security_socket_accept: not found"
fi

echo
echo "== kernel lockdown =="
LOCKDOWN=$(docker run --rm --privileged alpine sh -c 'cat /sys/kernel/security/lockdown 2>/dev/null' || true)
if [[ -z "$LOCKDOWN" ]]; then
  ok "lockdown は無効 (ファイルなし)"
elif [[ "$LOCKDOWN" == *"[none]"* ]]; then
  ok "lockdown: $LOCKDOWN"
else
  warn "lockdown: $LOCKDOWN  → Go 向けのライブラリレベル伝播は無効になります"
  echo "      今回のアプリは Java なので実害は小さいはずです。"
fi

echo
echo "== tracefs =="
# Beyla はカーネルの FIONREAD バグ(6.6.128+ / 6.12.75+ / 6.18.14+ / 6.19+)を
# BPF で補償する。その取り付けに tracefs が要り、取り付けられないと
# "context propagation is disabled: the BPF compensation is ineffective" で伝播が止まる。
# Docker Desktop for Mac の VM は /sys/kernel/tracing に tracefs をマウントしていない。
if docker run --rm -v /sys/kernel/tracing:/t:ro alpine sh -c 'ls /t | grep -q .' 2>/dev/null; then
  ok "/sys/kernel/tracing に tracefs がマウントされています"
else
  if [[ -f .env ]] && grep -qE '^COMPOSE_FILE=.*compose\.mac\.yaml' .env; then
    ok "/sys/kernel/tracing は空ですが、.env で compose.mac.yaml を重ねているので Beyla 側でマウントされます"
  else
    warn "/sys/kernel/tracing が空です → Beyla のコンテキスト伝播が無効になります"
    echo "      .env に COMPOSE_FILE=compose.yaml:compose.mac.yaml を入れてください"
    echo "      (compose.mac.yaml が tracefs をボリュームとしてマウントします)。"
  fi
fi

echo
echo "== まとめ =="
echo "  .env に入れる値: CONTEXT_PROPAGATION=$PROP"
echo
if [[ "$JAVA_OK" == no ]]; then
  ng "このホストでは README の検証(Kotlin/JVM アプリ)は実行できません"
  echo
  echo "  打てる手(上から順に試す価値がある):"
  echo
  echo "  1. WSL を更新してカーネルを上げる"
  echo "       PowerShell で:  wsl --update   そのあと  wsl --shutdown"
  echo "     いまのカーネルは $KERNEL。最近の WSL2 は 6.6 系を配っていて、"
  echo "     そちらなら security_socket_accept も 5.17 要件も同時に解決する見込み。"
  echo "     更新後にこのスクリプトをもう一度流して確認してください。"
  echo
  echo "  2. 本物の Linux を使う"
  echo "     クラウドの VM、Hyper-V / VirtualBox の Ubuntu、multipass など。"
  echo "     一番確実。macOS なら Lima や OrbStack。"
  echo
  echo "  3. カーネルを自前でビルドする"
  echo "     CONFIG_SECURITY=y と CONFIG_SECURITY_NETWORK=y を有効にして、"
  echo "     .wslconfig の kernel= で差し替える。手間は大きい。"
  echo
  echo "  参考: Beyla を 2.x に下げても同じエラーになることは実測済み(2.8.5 で確認)。"
  echo "        そもそも 2.x は仮想スレッド修正(OBI v0.10.0)より前なので、"
  echo "        README の検証目的には使えません。"
  echo
fi
if [[ -f .env ]]; then
  CUR=$(grep -E '^CONTEXT_PROPAGATION=' .env | tail -1 | cut -d= -f2 || true)
  if [[ "$CUR" != "$PROP" ]]; then
    warn "いまの .env は CONTEXT_PROPAGATION=$CUR です。書き換えるならこちら:"
    if [[ "$(uname -s)" == Darwin ]]; then
      echo "      sed -i '' 's/^CONTEXT_PROPAGATION=.*/CONTEXT_PROPAGATION=$PROP/' .env"
    else
      echo "      sed -i 's/^CONTEXT_PROPAGATION=.*/CONTEXT_PROPAGATION=$PROP/' .env"
    fi
  else
    ok ".env は CONTEXT_PROPAGATION=$PROP になっています"
  fi
fi
echo
