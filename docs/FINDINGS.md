# 調査結果

README「8. ❓ 未確認事項」と「7. 📝 記事化のために記録すること」の受け皿。

- **A. ドキュメントで裏が取れたこと** — 実機を動かす前に確定した分
- **B. 実機で埋めること** — 動かさないと分からない分。2026-12-10 時点で、B-1 / B-2a / B-3 系は記入済み。
  B-2(手順 3 の負荷試験)と B-4(起動ログの貼り付け)はまだ空欄

---

## A. ドキュメントで裏が取れたこと

調査日: 2026-12-06

### A-1. `BEYLA_OPEN_PORT` のカンマ区切り(README 8 未確認事項 2)

**使える。** 公式ドキュメントの `open_port` の説明に
"Accepts comma-separated lists of ports and port ranges" とある。
`discovery.instrument[].open_ports` も同様で、`80,443,8000-8999` のような書き方ができる。

> 実行ファイルが複数のポートを開いている場合、そのうち 1 つを書けば
> 全アプリケーションポートの HTTP/gRPC が計測対象になる。

出典: [Configure Beyla service discovery](https://grafana.com/docs/beyla/latest/configure/service-discovery/) / [Beyla global configuration properties](https://grafana.com/docs/beyla/latest/configure/options/)

### A-2. サービス名の付け方(README 8 未確認事項 3)

**推測どおり、discovery 設定でポートごとに名前を付ける必要がある。**

Kubernetes メタデータがない環境では、Beyla は既定で実行ファイル名を `service.name` にする。
order-api も inventory-api も実行ファイルは `java` なので、何もしなければ両方 `java` になる。

`discovery.instrument` のエントリを分けて `name` を指定すれば回避できる。
`docker/beyla/beyla-config.yml` でそうしてある。

```yaml
discovery:
  instrument:
    - open_ports: 8080
      name: order-api
      namespace: shop
    - open_ports: 8081
      name: inventory-api
      namespace: shop
```

なお `name` / `namespace` は公式には deprecated 扱いで、
本来は `OTEL_SERVICE_NAME` などメタデータから自動で決めるのが推奨されている。
ただし今回のように「同じ実行ファイルの 2 プロセスをポートで区別したい」場合は
これが一番素直なので、deprecated を承知で使っている。

出典: [Configure Beyla service discovery](https://grafana.com/docs/beyla/latest/configure/service-discovery/)

### A-3. 仮想スレッド修正が入ったバージョン(README 8 未確認事項 4)

**OBI v0.10.0(2026-06-30 リリース)で入った。** PR #2261。

方式は README 3 に書いたとおりで、ByteBuddy で `VirtualThread.mount()` / `unmount()` の
exit に計装し、遷移のたびに ioctl で eBPF 側へマウント中の仮想スレッド ID を通知する。
トレースコンテキストはエージェントではなく eBPF のマップ側にあるので、
更新もカーネル側で行う必要がある、という構造。

Beyla は OBI のディストリビューションなので、Beyla 側のバージョンとの対応が要る。

| | |
| --- | --- |
| Beyla `main` が参照する OBI | `go.opentelemetry.io/obi v1.0.0` |
| このリポジトリで固定している Beyla | `3.46.0`(`.env` の `BEYLA_VERSION`) |

v1.0.0 > v0.10.0 なので、3.46.0 には修正が入っている。
ただし「入っているはず」であって、効いているかは手順 3 の数字で確かめる(B-2)。

出典: [OBI v0.10.0 リリースノート](https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/releases/tag/v0.10.0) / [grafana/beyla go.mod](https://github.com/grafana/beyla/blob/main/go.mod)

### A-4. HTTP ヘッダ伝播のカーネル要件

README 5 では非公式記事 [8] を根拠に「5.17 以降が必要」と書いていたが、
**公式ドキュメントに同じ記述がある。**

> HTTP header-based trace context propagation requires kernel 5.17 or later.
> Beyla uses the `bpf_loop` helper to parse incoming HTTP headers,
> and earlier kernels don't provide it.

Beyla 全体の最低要件(5.8)より厳しい。

あわせて、ネットワークレベルの伝播には 2 方式あることも分かった。

| 方式 | 中身 | カーネル要件 |
| --- | --- | --- |
| `headers` | HTTP ヘッダに W3C `traceparent` を注入。OTel SDK で計装された他サービスとも繋がる | 5.17 以上 |
| `tcp` | TCP オプション kind 25 に trace ID / span ID を載せる。**両端を Beyla が計測している必要がある** | 5.17 未満でも可 |
| `all` | 上の両方(`headers,tcp` と同じ) | — |

今回は order / inventory の両方を Beyla が計測しているので、
カーネルが 5.17 未満なら `tcp` に落として検証を続けられる。
`scripts/check-host.sh` がこの判定をする。

設定キーは `ebpf.context_propagation`(環境変数 `BEYLA_BPF_CONTEXT_PROPAGATION`)。
既定は無効。`CAP_NET_ADMIN` と `/sys/fs/cgroup` のマウントが要る。

出典: [Beyla requirements](https://grafana.com/docs/beyla/latest/requirements-and-security/requirements/) / [Distributed traces with Beyla](https://grafana.com/docs/beyla/latest/traces/)

### A-5. Java エージェントの設定項目

README 2 に書いた内容に加えて、設定で触れる部分が分かった。

| YAML | 環境変数 | 既定 | 用途 |
| --- | --- | --- | --- |
| `javaagent.enabled` | `BEYLA_JAVAAGENT_ENABLED` | true | 動的注入の ON / OFF |
| `javaagent.attach_timeout` | `BEYLA_JAVAAGENT_ATTACH_TIMEOUT` | 45s | 注入待ちの上限。JVM が重いときは伸ばす |

エージェントが提供するのは、コンテキスト伝播、TLS 通信のキャプチャ、
JVM のクラス / スレッド / CPU / GC メトリクス。
エージェントを切ると、HotSpot USDT 由来のメモリメトリクスだけが残る。

JVM メトリクスのうち `jvm.thread.count` は **platform スレッドの数**。
仮想スレッド ON ではここが増えないはずなので、
「本当に仮想スレッドで動いているか」の裏取りに使える。
Grafana ダッシュボードにパネルを置いてある。

出典: [Configure Beyla language specific agents](https://grafana.com/docs/beyla/latest/configure/language-agents/) / [Export data](https://grafana.com/docs/beyla/latest/configure/export-data/)

### A-6. ログへの trace ID 付与(README 8 未確認事項 5)

**まだ入っていない。** OBI issue #2284 は 2026-12-06 時点で open。
仮想スレッドで処理されたリクエストについては log enrichment がスキップされる。

README 3「使い分けの目安」3 のとおり、
ログと trace ID の相関が必須なら現時点では OpenTelemetry Java agent 側になる。

出典: [OBI issue #2284](https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/issues/2284)

---

## B. 実機で埋めること

### B-1. バージョン(README 7 記録事項 1)

`scripts/record-versions.sh` は**まだ実行していない**(`results/versions.md` はない)。
下の表は、リポジトリ内のファイルと 2026-12-06 の作業記録から拾った値。
次に Docker を起動したときに `scripts/record-versions.sh` で確かめて置き換える。

| 項目 | 値 | 出どころ |
| --- | --- | --- |
| Beyla イメージ | `grafana/beyla:3.46.0` | `.env.example` の `BEYLA_VERSION` |
| Spring Boot | 4.1.3 | `build.gradle.kts` |
| Kotlin | 2.3.21 | `build.gradle.kts` |
| JDK | 21(`eclipse-temurin:21-jdk-noble`) | Dockerfile / Gradle toolchain |
| Docker / Compose | 29.10.1 / 5.8.1 | B-3 の記録(2026-12-06) |
| カーネル(`docker run --rm alpine uname -r`) | 6.18.58.1-microsoft-standard-WSL2 | `results/vt-matrix.md`。B-3 の時点では 5.15.146.1 |
| ホスト OS | Windows + WSL2 + Docker Desktop(WSL Integration 有効) | B-3 |

### B-2a. 仮想スレッド × 並列呼び出しの 2×2(実測、2026-12-06)

カーネルを 6.18 に上げたあと、各構成 30 リクエストで測った結果。
生データは [`../results/vt-matrix.md`](../results/vt-matrix.md) と `results/ctl-*.json`。

環境: Beyla 3.46.0 / カーネル 6.18.58.1-microsoft-standard-WSL2 / `CONTEXT_PROPAGATION=all`

| 構成 | トレース数 | 根が client (断片) | 期待どおりの形 |
| --- | ---: | ---: | ---: |
| VT=OFF + 直列 | 33 | 0 (0.0%) | **33/33 (100%)** |
| VT=OFF + 並列 | 32 | 1 (3.1%) | **29/32 (90.6%)** |
| VT=ON + 直列 | 33 | 0 (0.0%) | **33/33 (100%)** |
| VT=ON + 並列 | 99 | 66 (66.7%) | **0/99 (0%)** |

VT=OFF + 並列の 3 件は計測開始直後の端数(1 スパンと 4 スパンのトレース)で、
実質は 100% とみてよい。

**壊れるのは 1 セルだけ。** 仮想スレッド ON かつ並列呼び出しのときだけ、
`POST /orders` が毎回 3 つのトレースに割れる。

```
正常 (10 スパン / 1 トレース)        VT=ON + 並列 (3 トレースに分裂)
─────────────────────────────        ──────────────────────────────
POST /orders (server)                POST /orders (server)   ← 4 スパン
├─ in queue                          ├─ in queue
└─ processing                        └─ processing
   ├─ GET /stock/* (client)             └─ INSERT orders
   │  └─ inventory GET /stock/{sku}
   │     └─ SELECT stock              GET /stock/* (client)   ← 3 スパン・別トレース
   ├─ GET /price/* (client)           └─ inventory GET /stock/{sku}
   │  └─ inventory GET /price/{sku}      └─ SELECT stock
   │     └─ SELECT price
   └─ INSERT orders                   GET /price/* (client)   ← 3 スパン・別トレース
                                      └─ inventory GET /price/{sku}
                                         └─ SELECT price
```

#### 読み取れること

1. **仮想スレッド自体は問題ない。**
   Tomcat のリクエストスレッドが仮想スレッドでも、直列に呼ぶ限り
   HTTP も SQL も 100% 繋がる。README 3 が引く論文の問題
   (`VirtualThread.mount()` / `unmount()` での載せ替え)は、
   Beyla 3.46.0 では確かに直っているとみられる。

2. **壊れるのは「別の仮想スレッドへ処理を渡したとき」。**
   `applicationTaskExecutor` に submit すると新しい仮想スレッドが作られ、
   そこにはコンテキストが引き継がれない。

3. **プラットフォームスレッドのプールでは引き継がれる。**
   同じ並列呼び出しでも VT=OFF(`ThreadPoolTaskExecutor`)なら繋がる。
   つまり「スレッドをまたぐから駄目」ではなく、仮想スレッド固有の挙動。

4. **親を失ったスパンの数を見ても気づけない。**
   4 セルすべてで orphan span は 0 件だった。
   断片は「根が 1 つで迷子もいない、一見きれいなトレース」として現れるため。
   `scripts/analyze-traces.py` に **根が client スパンかどうか**(`client_rooted_traces`)を
   足したのはこのため。client スパンは本来かならず server スパンの子になる。

#### 注意

README 3 の論文は「下流スパンの 63% が親を失う」としているが、
今回出た 0%(= 下流呼び出しの 100% が親を失う)は条件が違う。
論文は仮想スレッドの載せ替えそのものの話で、
今回測ったのは executor をまたぐケース。同じ数字として比べられない。

実運用での意味としては、「Spring Boot で
`spring.threads.virtual.enabled=true` にして、かつ
`@Async` や `applicationTaskExecutor` を使っているなら、
Beyla のトレースは分断される」ということになる。

### B-2. 手順 3 の数字(README 7 記録事項 2)

**未実施(2026-12-10 時点)。** `scripts/step3-load.sh` が `results/step3-summary.md` に書き出す。

B-2a で、単発のリクエストでも VT=ON + 並列のときにトレースが割れることが分かった。
そのため下の「OFF と ON でほぼ差が出ない」という予想は、並列(既定)のままでは外れる見込み。
負荷をかけるときは `PARALLEL_CALLS=true` と `false` の両方を測り、
指標には orphan 数ではなく `client_rooted_traces` と `well_formed_traces` を使う
(B-2a「読み取れること」4)。

| 指標 | OFF | ON |
| --- | --- | --- |
| トレース数 | | |
| スパン数 | | |
| 親を失ったスパン | | |
| 根が 2 つ以上のトレース | | |
| order から分離したトレース | | |
| 期待どおりの形のトレース | | |

比較の参考値: README 3 が引く arXiv 論文の OBI 事例では、
修正前に下流スパンの 63% が親を失っていた。
A-3 のとおり Beyla 3.46.0 には修正が入っているはずなので、
OFF と ON でほぼ差が出ない、というのが予想。
差が出た場合は、

1. `PARALLEL_CALLS=false` にして executor 経由のスレッド受け渡しを消す
2. それでも差が残るなら仮想スレッド由来

という順で切り分ける(RUNBOOK の「切り分け」節)。

### B-3. 手順 0 の結果(README 7 記録事項 3)

> **2026-12-10 追記:** この節はカーネル 5.15 の時点の記録。その後 WSL を更新して
> カーネルは **6.18.58.1-microsoft-standard-WSL2** になり、下の「決定的な問題」
> (`security_socket_accept` がない)は解消した。`CONTEXT_PROPAGATION` も `tcp` から `all` に戻した。
> 6.18 で Java のスパンが出ることは B-2a の計測で確認できている。
> ただし 6.18 で `scripts/check-host.sh` と `scripts/step0-smoke.sh` を流し直した記録は残っていない。

README 8 未確認事項 1 は「macOS + Docker Desktop で動くか」だった。
macOS はまだ試していないが、**WSL2 + Docker Desktop では動いた**(2026-12-06 実測)。

| 項目 | 内容 |
| --- | --- |
| 実行環境 | WSL2 + Docker Desktop(WSL Integration 有効) |
| Docker | 29.10.1 |
| Docker Compose | 5.8.1 |
| カーネル(`docker run --rm alpine uname -r`) | 5.15.146.1-microsoft-standard-WSL2 |
| BTF | あり(`/sys/kernel/btf/vmlinux`) |
| kernel lockdown | 無効 |
| `scripts/step0-smoke.sh` | **成功**。attach とスパン出力の両方を確認 |
| `CONTEXT_PROPAGATION` に使った値 | `tcp`(カーネルが 5.17 未満のため) |

Beyla が goblog に attach したログ:

```
level=INFO msg="instrumenting process" component=discover.traceAttacher \
  cmd=/goblog pid=1 ino=728783 type=go service="" logenricher=false
```

実際に出たスパン(`traceparent` が付いている):

```
2026-12-06 06:04:04 (380.851µs) HTTP(subType=0) 200 GET /(/) \
  [172.22.0.1:50826]->[172.22.0.2 as goblog:8443] svc=[goblog go] \
  traceparent=[00-654fa9f8ed5160c7f388106345a5ea1e-97c8473b6cadbfed[...]-01]
```

#### つまずいた点: goblog は HTTPS

公式ドキュメントの例に出てくる `mariomac/goblog:dev` は、
コンテナ内 8443 で **HTTPS** を話す(ドキュメントにも
"It serves HTTPS on container port 8443" と書いてある)。

`http://localhost:18443/` で叩くと Go の TLS サーバが 400 を返すだけで、
HTTP スパンは 1 本も出ない。Beyla 自体は正常に attach できているのに
「このホストでは動かない」と誤解しやすい。必ず `curl -k https://...` で叩く。

`scripts/step0-smoke.sh` は判定を 2 段階に分けて、この取り違えを防いでいる。

1. ログに `instrumenting process` があるか(= 環境が対応しているか)
2. ログに `HTTP(subType` の行があるか(= リクエストが届いたか)

#### 決定的な問題: WSL2 の既定カーネルでは Java が計測できない

手順 0(goblog)は通るのに、**本体の Kotlin アプリではスパンが 1 本も出ない。**

Beyla のログ:

```
level=WARN  msg="couldn't load tracer" required=true \
  error="instrumenting function \"security_socket_accept\": setting kprobe: \
  creating perf_kprobe PMU (arch-specific fallback for \"security_socket_accept\"): \
  token __x64_security_socket_accept: not found: no such file or directory"
level=ERROR msg="couldn't trace process. Stopping process tracer" ...
```

原因は、このカーネルに `security_socket_accept` というシンボルが存在しないこと。

```
$ docker run --rm --privileged --pid=host alpine \
    grep -c security_socket_accept /proc/kallsyms
0
$ docker run --rm --privileged --pid=host alpine \
    sh -c 'grep -c " t security_\| T security_" /proc/kallsyms'
185
$ docker run --rm --privileged --pid=host alpine cat /proc/sys/kernel/lsm
(ファイルなし)
```

他の `security_*` シンボルは 185 個あるのに、ソケット系の LSM フックだけがない。
WSL2 の既定カーネルが `CONFIG_SECURITY_NETWORK` を無効にしてビルドされているため。

**なぜ手順 0 は通ったのか。**
goblog は Go で、Beyla は Go アプリを専用の uprobe 経路で計測する。
この経路は `security_socket_accept` を必要としない。
Java を含むそれ以外の言語は汎用トレーサを使い、そちらが
この kprobe を `required=true` で要求する。
**手順 0 が通っても Java が動く保証にはならない。**

試して駄目だったこと:

| 試したこと | 結果 |
| --- | --- |
| `CONTEXT_PROPAGATION=disabled` | 変わらず。この kprobe は伝播設定と無関係に必須 |
| Beyla 2.8.5 に下げる | 同じエラー。しかも 2.x は OBI v0.10.0(仮想スレッド修正)より前なので、そもそも README の検証には使えない |

**打てる手**(`scripts/check-host.sh` が同じ内容を出す):

1. **WSL を更新する**(`wsl --update` → `wsl --shutdown`)。
   いまの 5.15 系は古い。最近の WSL2 は 6.6 系を配っており、
   `security_socket_accept` とカーネル 5.17 要件の両方が同時に解決する見込み
2. 本物の Linux(クラウド VM、Hyper-V / VirtualBox、multipass。macOS なら Lima / OrbStack)
3. `CONFIG_SECURITY=y` と `CONFIG_SECURITY_NETWORK=y` でカーネルを自前ビルドし、
   `.wslconfig` の `kernel=` で差し替える

#### 出るが無害な警告

| 警告 | 意味 |
| --- | --- |
| `bpf_link_uprobe_multi not supported (requires >= v6.6)` | カーネル 6.6 未満では uprobe を perf event として付ける経路に落ちるだけ |
| `creating or accessing OTEL namespace in bpffs failed` / `OBI will use process-internal maps` | コンテナ内に bpffs がマウントされていないため、pin したマップを使う機能(プロファイル相関)が無効になる。トレースとメトリクスには影響しない |
| `TCP socket iterator disabled: kernel versions < 6.4 have a locking bug...` | 起動時点で既に張られている接続は、コンテキスト伝播の対象にならない。**`CONTEXT_PROPAGATION=tcp` で検証するときは効いてくる**。HTTP クライアントが keep-alive で接続を使い回すと、Beyla 起動前に張られた接続のリクエストは親子が繋がらない。負荷をかける前にアプリ側を再起動すれば回避できる |
| `invalid Prometheus' exemplar_filter value. Defaulting to always_off` | exemplar を使わないので影響なし |

### B-3b. `pid: host` ではポート指定だけでは足りない(実測)

README 5 では `BEYLA_OPEN_PORT: "8080,8081"` と `pid: host` の組み合わせにしていたが、
**これだけでは全く別のプロセスを掴む。** 実測の結果:

```
msg="instrumenting process" cmd=/coredns       pid=2205 type=go   service=order-api
msg="instrumenting process" cmd=/usr/bin/dockerd pid=132 type=go   service=inventory-api
```

`pid: host` にすると Docker Desktop の VM 上の全プロセスが候補に入るため、
たまたま同じポートを開けている CoreDNS と dockerd が選ばれてしまった。
Beyla のメトリクスは `/health` と `/ready` のスパンで埋まり、
アプリのルート(`/orders` など)は 1 件も出ない状態だった。

対処として `exe_path` と `containers_only` を足した。

```yaml
discovery:
  instrument:
    - open_ports: 8080
      exe_path: "*/java"
      containers_only: true
      name: order-api
      namespace: shop
```

これで狙いどおり 2 つの Java プロセスだけが選ばれる。

```
msg="instrumenting process" cmd=/opt/java/openjdk/bin/java pid=15317 type=java service=order-api
msg="instrumenting process" cmd=/opt/java/openjdk/bin/java pid=15140 type=java service=inventory-api
```

### B-3c. Java エージェントの注入は成功した(README 7 記録事項 4)

カーネルの問題でスパンは出なかったが、**エージェントの注入自体は成功している。**
アプリ側のログに出る。

```
WARNING: A Java agent has been loaded dynamically (/tmp/obi-java-agent.jar)
WARNING: If a serviceability tool is in use, please run with -XX:+EnableDynamicAgentLoading to hide this warning
```

README 2「JVM での動作」に書いた
「対象プロセスのファイルシステムが書き込み可能である必要がある」も、
ルート FS を書き込み可のままにした判断が正しかったことになる。

### B-3d. Beyla コンテナが zombie で停止できなくなる(実測)

`docker compose up -d --force-recreate beyla` が次のエラーで失敗した。

```
Error response from daemon: cannot stop container: ... PID 10956 is zombie and
can not be killed. Use the --init option when creating containers to run an init
inside the container that forwards signals and reaps processes
```

その場は `docker rm -f` で抜けられる。恒久対処として compose の beyla に
`init: true` を入れた(tini を PID 1 に置いて zombie を reap させる)。

### B-3e. macOS + Docker Desktop(実測、2026-12-10)

README 8 未確認事項 1 への答え。**macOS でも動く。ただし tracefs のマウントが要る。**

| 項目 | 内容 |
| --- | --- |
| 実行環境 | macOS 27.2.1(arm64)+ Docker Desktop 29.9.2 / Compose 5.6.1 |
| カーネル(`docker run --rm alpine uname -r`) | 7.0.14-linuxkit |
| `scripts/check-host.sh` | 5.17 以上、BTF あり、`security_socket_accept` あり、lockdown 無効 |
| `scripts/step0-smoke.sh` | 成功(goblog に attach し、HTTP スパンが出た) |
| アプリのトレース(VT=OFF + 並列、10 リクエスト) | 10/10 が期待どおりの形 |
| VT=ON + 並列(5 リクエスト) | 0/15 が期待どおりの形。1 リクエストが 3 本に割れる。WSL2(B-2a)と同じ |

#### つまずいた点: tracefs がなく、コンテキスト伝播が無効になる

`compose.yaml` のままだと、Beyla の起動ログに次が出た。

```
level=WARN msg="kernel misreports ioctl(FIONREAD) for sockets in a sockhash (kernel commit 929e30f93125, present in 6.6.128+, 6.12.75+, 6.18.14+ and 6.19+); enabling BPF compensation for tracked sockets" component=tpinjector
level=ERROR msg="context propagation is disabled: the BPF compensation is ineffective (attach failed or blocked?). ..." component=tpinjector
```

Docker Desktop の VM は `/sys/kernel/tracing` に tracefs をマウントしていない
(`docker run --rm -v /sys/kernel/tracing:/t alpine ls /t` が空)。
`compose.mac.yaml` で tracefs をボリュームとして beyla にマウントしたところ、
`FIONREAD compensation verified` が出て伝播が有効になった。

なお、伝播が無効の状態でも 5/5 のトレースが期待どおりの形で繋がった。
同じホスト上の 2 サービスなので、Beyla が接続情報だけで親子を対応付けているためと推測される。
条件を WSL2 とそろえるため、計測は伝播を有効にした状態で行う。

#### つまずいた点: Tempo の検索に出る時間が限られる

1 リクエストを送って Tempo の `/api/search` を 5 秒おきに叩くと、
**送ってから約 35 秒で検索に出始め、約 70 秒で出なくなった**。
検索範囲を 5 秒に絞った場合は、その間も 0 件だった。

`/status/config` を見ると、ingester の `complete_block_timeout` が 1m(`docker/tempo/tempo.yaml` で設定)、
検索で backend を見るのは `query_backend_after: 15m` より古いデータだけだった。
1 分を過ぎたデータは ingester から消え、15 分たつまで backend 側でも検索されない、という隙間ができていると推測される。
`scripts/step1-2-trace.sh` が 0 件を報告するのもこれで説明がつく(15 秒待ち + 数秒の検索範囲)。
tempo.yaml は WSL2 と共通なので、WSL2 でも同じことが起きていると推測される。未修正。

### B-4. Beyla の起動ログ(README 7 記録事項 4)

Java エージェントの注入に成功したかの判断材料。
注入が成功したこと自体は B-3c で確認済み(アプリ側のログ)。Beyla 側のログは、まだ貼り付けていない。

```bash
docker compose logs beyla | grep -i "java\|agent\|inject\|attach"
```

(貼り付ける)

### B-5. コルーチンでのトレース伝播(README 8 未確認事項 6)

**今回の検証範囲外。** このリポジトリのアプリは README 5 の決めごとどおり
Spring MVC + RestClient + JDBC のブロッキング構成で、コルーチンを使っていない。

調べるなら、`Dispatchers.IO` 上で動くサービスを 1 つ足して
同じように親子関係を数えるのが最小の追試になる。
コルーチンもスレッドをまたぐので、仮想スレッドと同じ種類の問題が出る可能性が高い。
