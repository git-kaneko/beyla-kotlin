# 調査結果

README「8. ❓ 未確認事項」と「7. 📝 記事化のために記録すること」の受け皿。

- **A. ドキュメントで裏が取れたこと** — 実機を動かす前に確定した分
- **B. 実機で埋めること** — 動かさないと分からない分。2026-12-10 時点で、B-1 / B-2 / B-2a〜c / B-3 系は記入済み。
  B-4(起動ログの貼り付け)はまだ空欄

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

1. **仮想スレッド自体は問題ない(単発の範囲では)。**
   Tomcat のリクエストスレッドが仮想スレッドでも、直列に呼ぶ限り
   HTTP も SQL も 100% 繋がる。
   ただし、これだけでは README 3 が引く論文の問題
   (`VirtualThread.mount()` / `unmount()` での載せ替え)が直っている根拠にならない。
   単発のリクエストで carrier の載せ替えが実際に起きたかを確かめていないため
   (2026-12-10 追記。B-2c で確かめた)。

2. **壊れるのは「別の仮想スレッドへ処理を渡したとき」。**
   `applicationTaskExecutor` に submit すると新しい仮想スレッドが作られ、
   そこにはコンテキストが引き継がれない。
   (2026-12-10 追記: 渡し先がプラットフォームスレッドのプールでも切れた。
   正しくは「仮想スレッド**から**処理を渡したとき」。B-2b)

3. **プラットフォームスレッドのプールでは引き継がれる。**
   同じ並列呼び出しでも VT=OFF(`ThreadPoolTaskExecutor`)なら繋がる。
   ただし VT を切り替えると、スレッドの種類と一緒に Executor の実装
   (`SimpleAsyncTaskExecutor` か `ThreadPoolTaskExecutor` か)も変わる。
   この 2×2 だけでは「仮想スレッド固有」とは言えない(2026-12-10 追記。B-2b で切り分けた)。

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

### B-2b. どの受け渡しで切れるのか(実測、2026-12-10、macOS)

B-2a の 2×2 では、`VT` を切り替えるとスレッドの種類と一緒に Executor の実装も変わる。
そこで `app.executor-mode`(`.env` の `EXECUTOR_MODE`)を足し、並列呼び出しに使う Executor だけを差し替えて測った。

環境: macOS + Docker Desktop(B-3e、カーネル 7.0.14-linuxkit)/ Beyla 3.46.0 / `CONTEXT_PROPAGATION=all` / 各セル 30 リクエスト。
実行は `scripts/matrix.sh`(既定の 7 セル)。生データは `results/mac/matrix/`、表は `results/mac/matrix/summary.md`。

| リクエストスレッド | 並列呼び出しの Executor | 渡し先のスレッド | 期待どおりの形 / リクエスト |
| --- | --- | --- | ---: |
| プラットフォーム | (直列) | — | 30/30 |
| プラットフォーム | `ThreadPoolTaskExecutor`(Spring 既定) | プラットフォーム(プール) | 30/30 |
| プラットフォーム | `SimpleAsyncTaskExecutor`(`platform-per-task`) | プラットフォーム(毎回作る) | 30/30 |
| 仮想 | (直列) | — | 30/30 |
| 仮想 | `SimpleAsyncTaskExecutor`(Spring 既定) | 仮想(毎回作る) | **0/30** |
| 仮想 | `Executors.newVirtualThreadPerTaskExecutor()`(`jdk-vt-per-task`) | 仮想(毎回作る) | **0/30** |
| 仮想 | `ThreadPoolTaskExecutor`(`fixed-pool`) | プラットフォーム(プール) | **0/30** |

切れたセルはどれも B-2a と同じ形で、1 リクエストが 3 トレース(`POST /orders` 4 スパン + `GET /stock/*` 3 スパン + `GET /price/*` 3 スパン)に割れた。
B-2a の 4 セルの結果は macOS でも再現した。

#### 読み取れること

1. **Executor の実装は関係ない。** JDK 標準の `newVirtualThreadPerTaskExecutor()` でも切れる。
   「Spring の既定 Executor を JDK 標準に差し替えれば繋がる」という回避策は成り立たない
2. **渡し先の種類も関係ない。** リクエストスレッドが仮想スレッドなら、渡し先がプラットフォームスレッドのプールでも切れる
3. **「スレッドを毎回作る」こと自体も関係ない。** プラットフォームスレッドなら `SimpleAsyncTaskExecutor` でも繋がる
4. つまり切れる条件は **「受け渡しの元が仮想スレッドであること」**。B-2a の「仮想スレッド固有」は、この意味でなら言える

なぜ元が仮想スレッドだと切れるのかは確かめていない。
OBI のドキュメントは、Java では `Executor` / `Runnable` / `Callable` / `ForkJoinTask` を通した受け渡しを追跡するとし、
仮想スレッドでは mount / unmount を追ってコンテキストを carrier ではなく仮想スレッドに紐付けると書いている
([Trace context association in OBI](https://opentelemetry.io/docs/zero-code/obi/context-propagation/))。
仮想スレッドに紐付いたコンテキストが、タスクの受け渡しの追跡では親として引けていない、と推測される。

### B-2c. carrier の載せ替えをまたいで繋がるか(実測、2026-12-10、macOS)

B-2a の「VT=ON + 直列なら 100%」は、載せ替えへの対処が効いている根拠としては弱かった。
単発のリクエストで載せ替えが起きたかを確かめておらず、Java エージェントなしと比べてもいなかったため。

そこで order-api が `POST /orders` の処理中に 4 回(開始、`/stock` の後、`/price` の後、`INSERT` の後)
`Thread.currentThread()` の carrier 名を記録し、`carrier virtual=… switched=… path=…` としてログに出すようにした。
陰性対照には Beyla の `BEYLA_JAVAAGENT_ENABLED=false`(`.env` の `JAVAAGENT=false`)を使う
([Configure Beyla language specific agents](https://grafana.com/docs/beyla/latest/configure/language-agents/))。

#### 単発(curl で 30 件を直列に送る)

| 構成 | Java エージェント | carrier が変わったリクエスト | 期待どおりの形 / リクエスト |
| --- | --- | ---: | ---: |
| VT=ON + 直列 | ON | 0/30 | 30/30 |
| VT=ON + 直列 | **OFF** | 0/30 | **30/30** |

**単発では載せ替えが 1 件も起きない。** そのためエージェントを切っても 100% になり、この試験では対処が効いているかを判定できない。
B-2a の「直列なら 100%」も同じ条件だったので、載せ替えへの対処の根拠にはならない。

ただし並列の場合は、`join()` で待つ間にリクエストスレッドが carrier から外れるため、単発でも載せ替えが起きた。

| 構成 | Java エージェント | carrier が変わったリクエスト | `INSERT orders` が根になった数 | 根が 1 つの `POST /orders` トレース |
| --- | --- | ---: | ---: | ---: |
| VT=ON + 並列 | ON | 24/30 | 0 | 30(すべて `INSERT orders` を含む 4 スパン) |
| VT=ON + 並列 | **OFF** | 29/30 | **29** | **3**(残りは根が複数あるトレースに混ざった) |

`join()` の後の `INSERT orders` は、エージェントありなら載せ替えをまたいでも `POST /orders` に繋がり、エージェントなしだと外れる。

#### 負荷(k6、50 VU、20 秒、1 リクエストごとに 0.2 秒待つ)

`LOAD=k6 OUT=load scripts/matrix.sh …` で測った。生データは `results/mac/load/`。

| 構成 | Java エージェント | リクエスト | carrier が変わった | トレース | 根が client (断片) | 期待どおりの形 / リクエスト |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| VT=OFF + 直列 | ON | 4850 | 0 | 4850 | 0 | 4848 (99.96%) |
| VT=OFF + 直列 | OFF | 4800 | 0 | 4800 | 0 | 4800 (100%) |
| VT=ON + 直列 | ON | 4800 | 4709 (98.1%) | 4800 | 0 | **4796 (99.9%)** |
| VT=ON + 直列 | **OFF** | 4765 | 4611 (96.8%) | 12266 | 8035 (65.5%) | **967 (20.3%)** |

#### 読み取れること

1. **負荷をかけると、ほぼすべてのリクエストで carrier の載せ替えが起きる(98%)。** それでもエージェントありなら 99.9% 繋がる
2. **エージェントを切ると 20% まで落ちる。** 断片の根は `INSERT orders`、`SELECT stock` / `price`、`GET /stock/*` / `/price/*` に散らばる。
   1 トレースに 90 スパンまで入るものもあり、別のリクエストのスパンが混ざっていると推測される(同じ carrier を使った別の仮想スレッドのコンテキストを拾っている)
3. VT=OFF ではエージェントの有無で差がない。プラットフォームスレッドでは載せ替えが起きないため
4. 以上から、**Beyla 3.46.0 の Java エージェントは carrier の載せ替えをまたいでトレースを繋げている**と言える。陰性対照つきで確かめた

#### 未確認

- 負荷時は正常なトレースのほとんどが 10 スパンではなく 8 スパンだった(エージェントの有無、VT の有無によらない)。
  `well_formed`(根が order-api の server で、inventory-api の server が 2 本)は満たしている。欠けている 2 本が何かは見ていない
- pinning(JDK 21 で `synchronized` の中だと仮想スレッドが carrier から降りられない)は確かめていない。
  負荷時に 98% のリクエストで載せ替えが起きているので、この試験が甘くなっているわけではない
- 計測は macOS だけ。WSL2(B-2a)では流していない

### B-2d. 原因と、OBI を直した場合の結果(2026-12-11、macOS)

B-2b の「なぜ元が仮想スレッドだと切れるのか」の答えと、直したときの結果は [`OBI-ISSUE-DRAFT.md`](OBI-ISSUE-DRAFT.md) にまとめた。要点は次のとおり。

1. **原因は OBI の Java エージェントの除外処理。**
   Beyla 3.46.0 が同梱する OBI(`965f4517`)は、仮想スレッド上で行われた submit / execute / `run()` を追跡しない(`ThreadInfo.loomTaskOrVirtualThread()`)。
   OBI PR #2261 で、Loom 内部のタスクが `java_tasks` を汚さないように入った除外が、ユーザーのタスクまで落としている
2. **直すと繋がる。** 仮想スレッドの論理 ID で親子を記録するようにエージェントと eBPF を直した Beyla をビルドしたところ、
   B-2b で 0/30 だった 3 セルがすべて 30/30 になった。k6 の負荷でも VT=ON + 並列が 4,801/4,801 だった
3. **B-2c の「未確認」の 8 スパン。** 欠けている 2 本は `in queue` / `processing` のスパンだった。負荷時はこの 2 本が付かないトレースが多い

### B-2e. Grafana(TraceQL)で断片を見つける(実測、2026-12-11、Tempo 2.10.10)

`client_rooted_traces`(根が client スパンのトレース)を、スクリプトではなく TraceQL で数えられるかを確かめた。
壊れた窓は k6-base の VT=ON + 並列(2026-12-11 00:49:00 からの 1 秒)、正常な窓は k6-fix の VT=ON + 並列(01:12:00 からの 10 秒)。

| クエリ | 壊れた窓 | 正常な窓 | ドキュメント |
| --- | ---: | ---: | --- |
| `{ span:kind = client && nestedSetParent < 0 }` | 490 | 0 | 載っていない |
| `{ trace:rootService = "order-api" && trace:rootName != "POST /orders" }` | 490 | 0 | 載っている |
| `{ span:parentID = "" && span:kind = client }` | 0 | 0 | `span:parentID` は載っている |

- 1 本目は根のスパンを `nestedSetParent < 0` で選ぶ。アプリによらず使えるが、`nestedSetParent` は
  [Construct a TraceQL query](https://grafana.com/docs/tempo/latest/traceql/construct-traceql-queries/) の intrinsic の表に載っていない
- 2 本目は `trace:rootService` / `trace:rootName` を使う。どちらも同じページの表に載っている。ただし入口のスパン名をアプリごとに書く必要がある
- 3 本目は根のスパンを選べなかった
- 壊れた窓の 490 件の根は `GET /stock/*` と `GET /price/*`。同じ窓の `{ span:kind = server && nestedSetParent < 0 }` は 246 件で、ほぼ 2:1 になる(1 リクエストが 3 本に割れるため)

### B-2f. 計測直後の集計の取りこぼしは、イメージによらない(実測、2026-12-11)

作業ログ(2026-12-10)7 節の 3 で、`matrix.sh` の `--settle` が Tempo の検索に出そろう前に止まることが分かっていた。
これが修正版のイメージのせいではないかを、k6 の VT=ON + 直列(OFF + 直列も 1 回)で確かめた。

| イメージ | 構成 | リクエスト | 計測直後に数えたトレース | 後から数え直したトレース |
| --- | --- | ---: | ---: | ---: |
| `grafana/beyla:3.46.0` | VT=ON + 直列 | 4,871 | 4,871 | — |
| `local-base` | VT=ON + 直列 | 4,582 | 4,582 | — |
| `local-vtfix` | VT=ON + 直列 | 4,415 | 3,960 | 4,415 |
| `local-vtfix` | VT=OFF + 直列 | 4,852 | 4,378 | 4,852 |

- 修正版では 3 回続けて約 1 割が足りなかった。ただし VT=OFF でも足りず、修正したコードはプラットフォームスレッドでは動きが変わらない
- 足りなかった窓を後から数え直すと、リクエストと同じ数がそろっていた。1 秒ごとに数えても、アプリのログの件数と Tempo の件数は一致した
- Beyla の RED メトリクス(`http_server_request_duration_seconds_count`)も、アプリのログと同じ 5,057 件だった。Beyla はすべて捉えている
- 以上から、足りなかったのは集計のタイミングのせいで、修正版のせいではない。
  修正版のときだけ足りなかった理由は分かっていない。前日の未修正版(k6-base の直列)でも足りなかったので、偶然と推測される
- 修正版の VT=ON + 並列も k6 でもう 1 回測った(`k6-fix-rerun`)。計測直後は 4,391 本だったが、数え直すと 4,686 リクエストに対して 4,686 本、期待どおりの形が 4,682 本だった
- 生データは `results/mac/vtfix/gap-3.46.0/`、`gap-local-base/`、`gap-local-vtfix/`、`k6-fix-rerun/`(数え直しは `recount/`)。
  `matrix.sh` の集計を直すまで、k6 の結果は後から数え直した値を使う

### B-2g. 並列と直列を同じプロセスで同時に流しても、修正版で混入は起きない(実測、2026-12-11、macOS)

作業ログ(2026-12-10)6-2 のテストリスト #8。OBI PR #2261 が避けたかった `java_tasks` の汚染(別のリクエストのスパンが混ざる)が、修正で起きるようにならないかを確かめた。

- 1 つの order-api(VT=ON、Spring 既定の executor)に、k6 で並列と直列のリクエストを半々に混ぜて送った。
  リクエストごとの切り替えは `X-Calls: par | seq` ヘッダ(`OrderController`)。`scripts/matrix.sh on:mix:spring-default:agent` で流せる
- 50 VU、20 秒、0.2 秒待ち。未修正版(`local-base`)と修正版(`local-vtfix`)を交互に 2 回ずつ
- 値は計測から 15 分以上たって数え直したもの(`recount/`)。「混入」は `POST /orders` の server スパンが 2 本以上、inventory-api の server スパンが 3 本以上、または order-api の `GET` の client スパンが 3 本以上あるトレース

| イメージ | 回 | リクエスト(並列 / 直列) | トレース | 根が client(断片) | 期待どおりの形 | 混入 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| `local-base` | 1 | 4,850(2,369 / 2,481) | 9,588 | 4,738 | 2,481 | 0 |
| `local-base` | 2 | 4,850(2,462 / 2,388) | 9,772 | 4,920 | 2,388 | **3** |
| `local-vtfix` | 1 | 4,834(2,463 / 2,371) | 4,834 | 0 | **4,834(100%)** | **0** |
| `local-vtfix` | 2 | 4,800(2,381 / 2,419) | 4,800 | 0 | **4,800(100%)** | **0** |

1. **修正版では、並列と直列を混ぜても全件が期待どおりの形になり、混入は 0 本だった。** carrier の載せ替えは 95% 前後のリクエストで起きている(4,579 / 4,834、4,629 / 4,800)
2. 未修正版では、期待どおりの形の数が直列のリクエスト数と一致した。並列のリクエストは従来どおり全件が割れる
3. **未修正版の 2 回目では、並列のリクエストの断片が、同時に動いていた別のリクエストのトレースに付いた。** 混入した 3 本はどれも 11 スパンで、正常な 8 スパンに `GET /stock/*` の client スパンと inventory-api の 2 スパンが余分に付いていた。
   未修正版は「割れる」だけでなく、まれに別のリクエストに付け間違える。原因は調べていない
4. 1 トレースあたり 14 スパンのトレース(修正版で 22 本と 15 本)は、`in queue` / `processing` が両方のアプリに付いた形で、混入ではない(作業ログ 6-6)
5. 集計の `entrypoint_by_calls`(order-api の 2 本の client スパンの時間が重なれば並列と判定)は目安にとどまる。
   修正版の 1 回目は並列 2,455 / 直列 2,379 と判定したが、アプリのログでは 2,463 / 2,371 だった。並列でも 2 本の呼び出しが重ならないことがあるため
6. 確かめたのは Spring 既定の executor(仮想スレッド → 仮想スレッド)だけ。`fixed-pool`(仮想スレッド → プラットフォームスレッドのプール)では混ぜて流していない

生データ: `results/mac/vtfix/mix-base-1/`、`mix-base-2/`、`mix-vtfix-1/`、`mix-vtfix-2/`(数え直しは各 `recount/`)

### B-2. 手順 3 の数字(README 7 記録事項 2)

**B-2c の負荷の表に置き換えた(2026-12-10)。**
`scripts/step3-load.sh`(VT の OFF / ON だけを比べる)は、エージェントの有無と carrier の載せ替えを数えられない。
手順 3 には `LOAD=k6 scripts/matrix.sh` を使う。

当初の予想(README 3 の論文では修正前に下流スパンの 63% が親を失った。Beyla 3.46.0 では修正が入っているので OFF と ON でほぼ差が出ない)は、
並列呼び出しをやめた構成では当たった(B-2c)。並列呼び出しでは単発の時点で外れた(B-2a、B-2b)。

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
tempo.yaml は WSL2 と共通なので、WSL2 でも同じことが起きていると推測される。

**修正(2026-12-10)。** `complete_block_timeout` を 20m にして、`query_backend_after` との隙間をなくした。
修正後は、送ってから約 20 秒で検索に出始め、120 秒たっても出続けた。
あわせて `scripts/analyze-traces.py` に `--settle`(検索件数が落ち着くまで待つ)を足し、
`step1-2-trace.sh` の固定 15 秒の待ちを置き換えた。修正後の `step1-2-trace.sh` は、送った 5 件をすべて数えた。

**検索の上限による取りこぼしも直した。** `analyze-traces.py` は検索 1 回で最大 1000 件しか取れず、
k6 の負荷(約 240 リクエスト/秒)では 4800 件中 1000〜2000 件しか集計していなかった。
時間範囲を 1 秒ずつに区切って検索するように変え、4800 件すべてを数えられるようにした。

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
