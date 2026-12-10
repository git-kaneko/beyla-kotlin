# 実行手順

README の設計をそのまま動かすための手順。
各見出しの番号は README「6. ✅ 検証手順」の手順番号に対応している。

## 前提

- Docker と Docker Compose
- Python 3(`scripts/*.py` 用。標準ライブラリしか使わない)
- Java や Gradle はホストに不要。コンテナの中でビルドする

```bash
cp .env.example .env
```

### macOS + Docker Desktop の場合

WSL2(Linux)用の構成はそのままにして、macOS では `compose.mac.yaml` を重ねる。
`.env` に次の 2 行を入れる(`.env` がない状態でスクリプトを流すと `scripts/lib.sh` が自動で入れる)。

```bash
COMPOSE_FILE=compose.yaml:compose.mac.yaml   # tracefs をマウントする
RESULTS_DIR=results/mac                      # WSL2 の results/ と分けて残す
```

| 違い | 内容 |
| --- | --- |
| tracefs | Docker Desktop の VM は `/sys/kernel/tracing` に tracefs をマウントしていない。そのままだと Beyla が FIONREAD の補償を付けられず、コンテキスト伝播が無効になる。`compose.mac.yaml` が tracefs をボリュームとしてマウントする |
| 計測結果 | `RESULTS_DIR` で `results/mac/` に出す |
| ポート | ホストの 9090 が埋まっているときは `.env` に `PROMETHEUS_PORT=19090` などを足す |
| シェル | macOS の bash 3.2 と BSD の grep / sed で動くようにしてある |

2026-12-10 に macOS 27.2.1(arm64)+ Docker Desktop 29.9.2(VM カーネル 7.0.14-linuxkit)で、
`check-host.sh` と `step0-smoke.sh` が通り、アプリのトレースが繋がることを確かめた。

---

## 手順 0: ホストと Beyla の下調べ

まずホスト側の条件を見る。

```bash
scripts/check-host.sh
```

見ているもの:

| 項目 | なぜ |
| --- | --- |
| Docker が使うカーネル版数 | `docker run --rm alpine uname -r`。macOS や WSL2 では `uname -r` の結果と別物になる |
| 5.8 以上か | Beyla の最低要件 |
| 5.17 以上か | HTTP ヘッダへの `traceparent` 注入に `bpf_loop` が要る |
| BTF | `/sys/kernel/btf/vmlinux` |
| kernel lockdown | 有効だと Go 向けのライブラリレベル伝播が無効になる(今回は Java なので影響は小さい) |

**`security_socket_accept` が ✗ だった場合はここで止まる。**
そのカーネルでは Beyla の汎用トレーサが読み込めず、Java アプリのスパンが 1 本も出ない
(Go アプリだけは別経路なので動く)。WSL2 の既定カーネルがこれに該当する。
スクリプトが出す対処(`wsl --update` / 本物の Linux / カーネル自前ビルド)を参照。
詳細は [`FINDINGS.md`](FINDINGS.md) の B-3。

5.17 未満だった場合は、スクリプトの指示どおり `.env` を書き換える。

```bash
sed -i 's/^CONTEXT_PROPAGATION=.*/CONTEXT_PROPAGATION=tcp/' .env
```

TCP オプション経由の伝播は両端を Beyla が計測している必要があるが、
今回は order / inventory の両方がそうなので分散トレースは成立する。

次に Beyla 単体でスパンが出るかを見る。README 手順 0 そのもの。

```bash
scripts/step0-smoke.sh
```

公式ドキュメントと同じ goblog + `pid: "service:goblog"` の構成を一時的に立てて、
`BEYLA_TRACE_PRINTER=text` でスパンが標準出力に出るかだけを見る。
ここで出なければアプリ側ではなく環境側の問題。

判定は 2 段階になっている。

1. ログに `instrumenting process` があるか — Beyla が attach できたか(= 環境が対応しているか)
2. ログに `HTTP(subType` の行があるか — 実際にスパンが出たか(= リクエストが届いたか)

1 が ✓ で 2 が ✗ なら、環境ではなくリクエスト側の問題。
**goblog は 8443 で HTTPS を話す**ので、`http://` で叩くと 400 が返るだけでスパンは出ない。
スクリプトは `curl -k https://localhost:18443/` を使っている。

次の 2 つの WARN は出ても無害。

| 警告 | 意味 |
| --- | --- |
| `bpf_link_uprobe_multi not supported (requires >= v6.6)` | uprobe を perf event として付ける経路に落ちるだけ |
| `creating or accessing OTEL namespace in bpffs failed` | プロファイル相関が無効になるだけ。トレースとメトリクスには影響しない |

バージョンを記録しておく(README 7 の記録事項 1)。

```bash
scripts/record-versions.sh     # results/versions.md に書き出す
```

---

## 起動

```bash
docker compose up -d --build
```

初回はコンテナ内で Gradle ビルドが走るので数分かかる。

| URL | 中身 |
| --- | --- |
| http://localhost:8080 | order-api |
| http://localhost:8081 | inventory-api |
| http://localhost:3000 | Grafana(匿名で Admin。ログイン不要) |
| http://localhost:3200 | Tempo の HTTP API |
| http://localhost:9090 | Prometheus |
| http://localhost:8999/metrics | Beyla の生メトリクス |

動作確認:

```bash
curl localhost:8080/healthz
curl -X POST localhost:8080/orders -H 'Content-Type: application/json' \
     -d '{"sku":"SKU-001","quantity":1}'
```

---

## 手順 1 / 2: 仮想スレッド OFF と ON でトレースの形を見る

```bash
scripts/step1-2-trace.sh        # OFF → ON の順に両方
scripts/step1-2-trace.sh off    # 片方だけ
```

やっていること:

1. `VT=false` でアプリだけ入れ替える(Beyla / Tempo は落とさない)
2. Beyla が新しいプロセスを見つけてエージェントを注入するのを待つ
3. `POST /orders` を数回
4. Tempo からトレースを引いて木で表示する
5. `VT=true` で同じことをする

期待する形:

```
order-api · POST /orders (server)
  ├─ order-api · GET (client)
  │   └─ inventory-api · GET /stock/{sku} (server)
  │       └─ inventory-api · SELECT stock (client)
  ├─ order-api · GET (client)
  │   └─ inventory-api · GET /price/{sku} (server)
  │       └─ inventory-api · SELECT price (client)
  └─ order-api · INSERT orders (client)
```

Grafana で見る場合は http://localhost:3000 → Explore → Tempo → Search。

> **実測(2026-12-06):** VT=true かつ並列(既定)だと、この形にならない。
> `POST /orders` / `GET /stock/*` / `GET /price/*` の 3 本のトレースに割れる。
> 詳細は [`FINDINGS.md`](FINDINGS.md) の B-2a。
>
> **既知の問題:** このスクリプトの集計(`results/step1-2-*.json`)が、トレースを 0 件と報告したことがある。
> 原因は未調査。その場合は `python3 scripts/analyze-traces.py --since 5m` で集計し直す。

単発で木を見たいだけなら:

```bash
python3 scripts/show-trace.py --since 5m --count 3
```

---

## 手順 3: 負荷をかけて親を失ったスパンを数える

README 6 の注記では「単発では差が出ず、負荷をかけて初めて数字になる」と予想していた。
実際には、並列呼び出しありだと単発の時点で差が出た(FINDINGS B-2a)。
手順 3 では、負荷をかけたときに直列でも差が出るかを確かめる。

```bash
scripts/step3-load.sh
```

`K6_VUS` と `K6_DURATION` で負荷を変えられる。

```bash
K6_VUS=100 K6_DURATION=120s scripts/step3-load.sh
```

出力:

| ファイル | 中身 |
| --- | --- |
| `results/step3-false.json` | 仮想スレッド OFF の集計 |
| `results/step3-true.json` | 仮想スレッド ON の集計 |
| `results/step3-summary.md` | OFF / ON の比較表(README 7 記録事項 2 がこれ) |

数えている指標:

| 指標 | 定義 |
| --- | --- |
| 親を失ったスパン | `parentSpanId` はあるのに、その親が同じトレースにいないスパン |
| 根が 2 つ以上のトレース | 1 リクエスト = 1 根が期待値なので、2 つ以上は壊れている |
| order から分離したトレース | order-api のスパンを含まないのに inventory-api のスパンを含むトレース |
| 期待どおりの形のトレース | order と inventory の両方を含み、根が 1 つで、親なし迷子がいない |
| 根が client のトレース(`client_rooted_traces`) | 根が client スパンのトレース。分断されたトレースの断片 |

**親を失ったスパンの数だけを見ないこと。** VT=ON + 並列では、トレースが 3 つに割れても
orphan は 0 件だった。断片が「根が 1 つできれいな」トレースとして出るため。
`client_rooted_traces` と「期待どおりの形」で判断する。

任意の時間範囲で後から集計し直すこともできる。

```bash
python3 scripts/analyze-traces.py --since 10m --label "VT=on"
```

### 切り分け: 並列呼び出しをやめてみる

`/orders` は既定で `/stock` と `/price` を `applicationTaskExecutor` 経由で並列に呼ぶ。
このとき「スレッドをまたぐ」要因が 2 つ混ざる。

- (a) 仮想スレッドが carrier を載せ替える ← 検証したいのはこっち
- (b) リクエストスレッドから executor スレッドへ処理を渡す ← 仮想スレッド OFF でも起きる

(b) を消して (a) だけを見たいときは直列にする。

```bash
PARALLEL_CALLS=false docker compose up -d --force-recreate --no-deps order-api
scripts/step3-load.sh
```

---

## 組み合わせをまとめて測る(`scripts/matrix.sh`)

VT、呼び出し方、Executor、Java エージェントの組み合わせを 1 セルずつ入れ替えて測る。
リクエスト数は order-api のログ(`carrier ...` の行)から数え、ウォームアップは集計の時間窓に入れない。

```bash
scripts/matrix.sh                                   # 2×2 + 切り分け 3 セル(curl で各 30 件)
OUT=control scripts/matrix.sh on:seq:spring-default:noagent   # セルを指定する
LOAD=k6 OUT=load scripts/matrix.sh on:seq:spring-default:agent on:seq:spring-default:noagent
```

セルは `<vt>:<calls>:<executor>:<agent>` で書く(on|off : seq|par : spring-default|jdk-vt-per-task|platform-per-task|fixed-pool : agent|noagent)。
結果は `$RESULTS_DIR/$OUT/`(macOS なら `results/mac/matrix/`)に、セルごとの JSON と carrier のログ、`summary.md` が残る。
`noagent` のセルは Beyla を `BEYLA_JAVAAGENT_ENABLED=false` で入れ替える。最後にエージェントありへ戻す。

## Grafana で見る

http://localhost:3000 (匿名で Admin。ログイン不要)

### ダッシュボード

| ダッシュボード | 中身 |
| --- | --- |
| **仮想スレッドとトレース分断** (`/d/beyla-vthread`) | 分断が起きているかを一目で見る。README 3 の検証はこちら |
| **Beyla RED** (`/d/beyla-red`) | Rate / Errors / Duration。README 2 の RED メトリクス |

「仮想スレッドとトレース分断」の読み方:

- **✅ 正常な入口トレース** — 根が `POST /orders` のトレース。リクエスト数と同じ数だけあるのが正しい
- **❌ 断片トレース** — 根が `GET /stock/*` や `GET /price/*` のトレース。
  **1 行でもあれば壊れている**。client スパンは本来かならず server スパンの子になるので、
  根に出ているなら親を失ったということ
- **スパンは失われていない** — 分断してもスパン自体は出続ける。欠けるのは親子関係だけ。
  メトリクスだけ見ていても気づけないことが分かる
- **サービスグラフのエッジ** — `order-api → inventory-api` が出るか、
  `incoming → inventory-api` になっているか
- **JVM の platform スレッド数** — 仮想スレッド ON なら増えない。切り替えが効いているかの裏取り

切り替えて見比べる:

```bash
VT=true  docker compose up -d --force-recreate --no-deps order-api inventory-api   # 壊れる
VT=false docker compose up -d --force-recreate --no-deps order-api inventory-api   # 直る
```

切り替え後、Beyla が再 attach するのに 20 秒ほどかかる。

### Explore で 1 本ずつ見る

Explore → データソース **Tempo** → クエリタイプ **TraceQL**。

| クエリ | 見えるもの |
| --- | --- |
| `{rootName="POST /orders"}` | 正常な入口トレース。開くと 10 スパンの木になる |
| `{rootName=~"GET /stock.*\|GET /price.*"}` | 断片。開くと 3 スパンしかない |
| `{resource.service.namespace="shop"}` | このアプリの全トレース |
| `{resource.service.name="inventory-api"}` | inventory-api を含むトレース |

正常なトレースを開くとこの形になる。

```
order-api  POST /orders (server)
├─ order-api  in queue
└─ order-api  processing
   ├─ order-api  GET /stock/* (client)
   │  └─ inventory-api  GET /stock/{sku} (server)
   │     └─ inventory-api  SELECT stock
   ├─ order-api  GET /price/* (client)
   │  └─ inventory-api  GET /price/{sku} (server)
   │     └─ inventory-api  SELECT price
   └─ order-api  INSERT orders
```

断片のほうを開くと、`GET /stock/*` が根になっていて `POST /orders` が親にいない。

### 反映の遅れ

Tempo は検索に出るまで **1〜2 分**かかる(ブロックを切るまで待つため)。
叩いた直後にテーブルが空でも、少し待てば出てくる。
時間範囲は `now-30m` のままにしておくのが楽。

Prometheus 側(メトリクス)は scrape 間隔が 5 秒なのですぐ反映される。

### ターミナルで同じものを見る

Grafana を開かずに済ませたいとき。

```bash
python3 scripts/show-trace.py --since 10m --count 3     # トレースの木
python3 scripts/analyze-traces.py --since 10m           # 分断の集計
```

---

## 手順 4: /chaos で Errors と Duration を動かす

```bash
scripts/step4-chaos.sh
```

Grafana の Dashboards → Beyla → 「Beyla RED」で、
Rate / Errors / Duration が動くのを見る。

手で叩く場合:

```bash
curl "localhost:8081/chaos?delayMs=800&status=200"
curl "localhost:8081/chaos?delayMs=0&status=500"
```

---

## うまくいかないとき

### スパンがまったく出ない

```bash
docker compose logs beyla | tail -50
```

まず次の行がないか見る。あればカーネル側の問題で、設定では直らない。

```
couldn't load tracer ... "security_socket_accept" ... not found  required=true
```

→ `scripts/check-host.sh` と [`FINDINGS.md`](FINDINGS.md) の B-3 を参照。

次に、関係ないプロセスを掴んでいないか見る。

```bash
docker compose logs beyla | grep "instrumenting process"
```

`cmd=/opt/java/openjdk/bin/java` が 2 つ出ていれば正しい。
`coredns` や `dockerd` が出ていたら `discovery.instrument` の絞り込みが効いていない。

- `scripts/check-host.sh` を先に通す
- `BEYLA_TRACE_PRINTER=text` にして生のスパンが出るか見る

  ```bash
  BEYLA_TRACE_PRINTER=text docker compose up -d --force-recreate beyla
  docker compose logs -f beyla
  ```

### Beyla のログに "context propagation is disabled" が出る

```
level=ERROR msg="context propagation is disabled: the BPF compensation is ineffective (attach failed or blocked?). ..." component=tpinjector
```

カーネルの FIONREAD のバグ(6.6.128+ / 6.12.75+ / 6.18.14+ / 6.19+)を補う BPF が付けられず、
Beyla が伝播を止めている。macOS + Docker Desktop では `/sys/kernel/tracing` が空なのが原因だった。
`.env` に `COMPOSE_FILE=compose.yaml:compose.mac.yaml` を入れて Beyla を作り直し、
ログに `FIONREAD compensation verified` が出ればよい。`scripts/check-host.sh` の「tracefs」でも判定できる。

### サービス名が両方とも `java` になる

`docker/beyla/beyla-config.yml` の `discovery.instrument` が効いていない。
ポートごとに `name` を付けてある(README 8 未確認事項 3 への対処)。

```bash
curl -s localhost:8999/metrics | grep -o 'service_name="[^"]*"' | sort -u
```

### トレースは出るが親子が繋がらない

1. カーネルが 5.17 未満 → `.env` を `CONTEXT_PROPAGATION=tcp` に
2. それでも繋がらない → `BEYLA_LOG_LEVEL=debug` で Beyla のログを見る
3. Java エージェントの注入に失敗している可能性

   ```bash
   docker compose logs beyla | grep -i "java\|agent\|inject\|attach"
   ```

   コンテナのルート FS が書き込み可能である必要がある。
   このリポジトリの compose は `read_only` を付けていない。

### メトリクスが Prometheus に出てこない

```bash
curl -s localhost:8999/metrics | head -30            # Beyla 側に出ているか
curl -s 'localhost:9090/api/v1/targets' | python3 -m json.tool | grep -A3 beyla
```

---

### Beyla コンテナが停止できない

```
cannot stop container: ... PID ... is zombie and can not be killed
```

その場は `docker rm -f beyla-kotlin-beyla-1` で抜ける。
compose の beyla には `init: true` を入れてあるので、通常は起きない。

## 後片付け

```bash
docker compose --profile load down -v
```
