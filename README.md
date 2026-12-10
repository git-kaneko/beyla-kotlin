# Kotlin + Spring Boot で Grafana Beyla を試す: 調査メモと検証設計

作成日: 2026-12-05

目的: Kotlin(Spring Boot MVC)のアプリを Grafana Beyla で計測し、仮想スレッドの ON / OFF でトレースがどう変わるかを docker-compose 上で試して記事にする。

凡例: 「推測」と書いた箇所は、ドキュメントで裏付けを取れていない。実装時に確認が必要。

---

## 1. 🎯 結論

- Kotlin/JVM で Beyla は使える見込み。公式の対応言語に Kotlin の名前はないが、JVM 上で動くため Java と同じ扱いになると推測される [1]
- Spring Boot MVC は 1 リクエスト = 1 スレッドなので、相性がよい
- 仮想スレッドではトレースの親子関係が壊れる問題があり、2026 年に修正が入った。Beyla のバージョン次第で結果が変わる [3]
- RED メトリクスは、アプリ内部のスレッドモデルに関係なく取りやすいと推測される
- Grafana OSS で使える。Grafana Cloud は必須ではない

---

## 2. 🐝 Beyla の基礎

### 仕組み

- eBPF でプロセスの外から計測する。アプリのコードや設定は変更しない [1]
- 対応言語は Go、C/C++、Rust、Python、Ruby、Java、Node.js、.NET など [1]
- HTTP/gRPC の RED メトリクスとトレーススパンに加え、SQL・Redis・Kafka・MongoDB などのクライアント呼び出しも取れる [1]
- 出力は OpenTelemetry 形式と Prometheus 形式
- Beyla は OpenTelemetry eBPF Instrumentation(OBI)の Grafana Labs 版ディストリビューション

### JVM での動作

- JIT が生成したコードは無名メモリ領域に置かれ、eBPF の uprobe を付けられない [2]
- そのため Beyla は Java 向けの小さなエージェントを動的に注入する [2]
- エージェントの役割: コンテキスト伝播、TLS 通信のキャプチャ、JVM メトリクス [2]
- 動的注入の対象: OpenJDK HotSpot 系と OpenJ9、Java 8 以上 [2]
- 対象プロセスのファイルシステムが書き込み可能である必要がある [2]

### RED メトリクス

| 指標 | 内容 |
| --- | --- |
| Rate | 1 秒あたりのリクエスト数 |
| Errors | 失敗したリクエストの数(または割合) |
| Duration | リクエストの処理時間(p50 / p95 / p99 などの分布) |

リクエストを受けるサービスの健全性を見る指標。リソース側を見る USE(Utilization / Saturation / Errors)と対になる。

### Grafana OSS での構成

| 種類 | 経路 |
| --- | --- |
| メトリクス | Beyla → Prometheus(または Mimir)→ Grafana |
| トレース | Beyla → Tempo → Grafana |
| ログ(Beyla の対象外) | Loki → Grafana |

Grafana Cloud の出来合いの画面は OSS には無いと推測される。ダッシュボードは自作か、公開されているものをインポートする。

---

## 3. 🧵 仮想スレッドの問題

### 何が起きるか

- 仮想スレッドは carrier(OS スレッド)から外れ、別の carrier に載り直すことがある
- OBI の Java エージェントは、トレースコンテキストをカーネルスレッド ID で管理していた [3]
- 2026 年 11 月の arXiv 論文が引く OBI の事例では、仮想スレッド有効時に下流スパンの 63% が親リクエストを失い、ログ行の 19% に別リクエストの trace ID が付いた [3]

### 対処状況

| 項目 | 状況 |
| --- | --- |
| トレース相関 | 修正済み。`VirtualThread.mount()` / `unmount()` をフックし、遷移のたびに eBPF 側へ通知する方式 [3] |
| ログへの trace ID 付与 | 別 issue(#2284)で追跡中。完了したかは未確認 [4] |
| 第三者の評価 | Elastic の記事は、OBI が仮想スレッドについて制限事項を文書化しているとしている [5] |

### Grafana 公式の位置づけ

Beyla のドキュメント [10] は、Java のトレースを次の 2 つに分けている。

| 区分 | 対象 | 書いてあること |
| --- | --- | --- |
| 制限付きでサポート | standard servlet or thread-pool models | Beyla でも動くが SDK の方が堅牢。非同期フレームワークは本番前に検証すること |
| 非推奨 | reactive or thread-switching frameworks | 正しいトレースに付かない単独のスパンが出ることがある。トレースには SDK を使うこと |

このページには仮想スレッド、Kotlin、コルーチン、Spring の記述がない。今回の構成に当てはめると次のようになる(独自の判断)。

| 構成 | 区分 |
| --- | --- |
| Spring MVC + 仮想スレッド OFF | 制限付き(servlet モデル) |
| `/orders` の並列呼び出し(executor への受け渡し) | 制限付き(thread-pool モデル) |
| Spring MVC + 仮想スレッド ON | **どちらとも読める。** carrier が変わる点では thread-switching に近いが、OBI には専用の対応が入っている |
| Ktor などのコルーチン | 非推奨にほぼ当たる(下の「その他の注意」) |

この検証の問いは「公式が何も書いていない仮想スレッド ON で、トレースは実際に繋がるか」になる。ドキュメントが言う「単独のスパン」は、手順 3 で数える「親を失ったスパン」と同じもの。

### 未確認

- 上記の修正がどの Beyla リリースに入ったか

### 使い分けの目安

1. メトリクス中心 → 仮想スレッドでも Beyla で問題ない見込み
2. トレースの正確さが重要 → 最新の Beyla で実際に検証する。不安なら OpenTelemetry Java agent。公式 [10] も Java のトレースは SDK を優先としている
3. ログと trace ID の相関が必須 → 現時点では Java agent 側

### その他の注意(Kotlin 固有)

- コルーチン(Ktor、WebFlux + coroutines)でトレースが正しく繋がるかは、公式ドキュメントに記載を見つけられなかった
- Kotlin Fest 2026 の発表 [11] が素の OBI v1.0.0 + Ktor で試しており、1 リクエストのトレースが 2 本に分かれた。コルーチンは中断のたびに OS スレッドを移るため、スレッド ID による相関が成り立たない
  - 発表では、コルーチンの再開/中断を仮想スレッドの mount/unmount に見せかける Java agent を自作し、1 本に繋げている(PoC。Netty / Ktor の内部クラス名に依存)
  - スライドを見る限り、発表は仮想スレッドの対応を前提として借りているだけで、仮想スレッド ON 時の実測はしていない。この検証はその前提を確かめる位置づけになる
- Kotlin/Native は明記なし

---

## 4. 🧪 検証アプリの選定

| 候補 | 評価 |
| --- | --- |
| TODO アプリ単体 | スパンが「HTTP 受信 → SQL」の 2 段で終わり、サービス間の親子関係を確認できない |
| Spring PetClinic Microservices [9] | 作らずに済むが、Java 製・計測が組み込み済み・ベースイメージが Java 17・Gateway がリアクティブ。改造箇所が多い |
| OpenTelemetry Demo | 多言語・十数サービス。手元の検証には過剰 |
| **自作の 2 サービス構成(採用)** | 本番想定と同じ条件で試せる。仮想スレッドを切り替えて直接比較できる。小さいので切り分けやすい |

実行環境は docker-compose に決定。試して記事にするのが目的で、k8s の運用面(Helm、DaemonSet、メタデータ付与)は対象外。

---

## 5. 🧱 検証アプリの設計

### 前提: macOS + Docker Desktop は公式に明記がない

Beyla の要件は「Docker ホストが要件を満たす Linux カーネルであること」で、公式の Docker 手順は Docker Desktop に触れていない [6]。Docker Desktop の中身は Linux VM なので動く可能性はあるが、未確認。アプリを書く前に手順 0 で確認する。動かない場合は Lima や OrbStack などの Linux VM に切り替える。

### 構成

1. `order-api`(8080): 注文の受付
2. `inventory-api`(8081): 在庫・価格の参照
3. PostgreSQL
4. Beyla → Tempo(トレース)/ Prometheus(メトリクス)→ Grafana

```
client → order-api ─┬→ inventory-api /stock ─→ PostgreSQL
                    ├→ inventory-api /price ─→ PostgreSQL
                    └→ PostgreSQL (INSERT)
```

### エンドポイント

| サービス | エンドポイント | 内容 |
| --- | --- | --- |
| order-api | `POST /orders` | inventory の `/stock/{sku}` と `/price/{sku}` を並列に呼び、結果を INSERT |
| order-api | `GET /orders/{id}` | SELECT のみ(単純な比較用) |
| inventory-api | `GET /stock/{sku}` | SELECT |
| inventory-api | `GET /price/{sku}` | SELECT |
| inventory-api | `GET /chaos?delayMs=&status=` | 遅延とエラーを意図的に返す |

### アプリ側の決めごと

1. JDK 21 以上、HotSpot 系(Temurin など)
2. HTTP は RestClient、DB は JDBC(リアクティブ系は使わない)
3. OpenTelemetry / Micrometer Tracing の依存は入れない(Beyla のスパンと重複させない)
4. 仮想スレッドは環境変数 `SPRING_THREADS_VIRTUAL_ENABLED` で切り替える
5. コンテナのルート FS は書き込み可のままにする(Java エージェント注入のため)

### Beyla の設定

```yaml
beyla:
  image: grafana/beyla:<バージョン固定>
  privileged: true
  pid: host
  environment:
    BEYLA_OPEN_PORT: "8080,8081"
    BEYLA_BPF_CONTEXT_PROPAGATION: "all"
    BEYLA_PROMETHEUS_PORT: "8999"
    OTEL_EXPORTER_OTLP_ENDPOINT: "http://tempo:4318"
```

- `privileged: true` は公式例の方法 [6]
- 公式例の `pid: "service:<名前>"` は対象コンテナ 1 つと PID 名前空間を共有する方式 [6]。対象が 2 つあるので `pid: host` にした(独自の判断)
- `BEYLA_OPEN_PORT` に書くのはコンテナ内のポートで、ホスト公開ポートではない [6]
- ネットワークレベルのコンテキスト伝播は既定で無効、HTTP ヘッダ経由はカーネル 5.17 以降が必要 [8](公式ではなく解説記事の記述)
- カーネルは 5.8 より新しいことが必要 [7]

---

## 6. ✅ 検証手順

| 手順 | 内容 | 確認すること |
| --- | --- | --- |
| 0 | Beyla + 適当な HTTP コンテナだけで起動 | `BEYLA_TRACE_PRINTER` でスパンが標準出力に出るか [6] |
| 1 | 仮想スレッド OFF で `POST /orders` | Tempo で order → inventory ×2 → SQL が 1 トレースに繋がるか |
| 2 | 仮想スレッド ON で同じ操作 | 手順 1 と同じ形になるか |
| 3 | 負荷をかける(k6 や hey で同時 50 以上) | 親を失ったスパンの割合を OFF / ON で比較 |
| 4 | `/chaos` を叩く | Grafana で Errors と Duration が動くか |

手順 3 について: 単発リクエストでは carrier の載せ替えが起きにくく、差が出ないと推測される。

---

## 7. 📝 記事化のために記録すること

1. バージョン: Beyla のイメージタグ(`latest` は避ける)、JDK、Spring Boot、Docker Desktop、VM のカーネル(`docker run --rm alpine uname -r`)
2. 手順 3 の数字: 親を失ったスパンの件数と割合(OFF / ON)
3. 手順 0 の結果: macOS + Docker Desktop で動いたかどうか
4. Beyla の起動ログ: Java エージェントの注入に成功したかの判断材料になると推測される

---

## 8. ❓ 未確認事項

1. macOS + Docker Desktop で Beyla が動くか
2. `BEYLA_OPEN_PORT` のカンマ区切り指定(記憶ベース)
3. サービス名の付け方。両方とも `java` プロセスなので区別されない可能性がある。Beyla の discovery 設定でポートごとに名前を付ける必要があると推測される
4. 仮想スレッド修正が入った Beyla のバージョン
5. 仮想スレッドでのログ enrichment(issue #2284)の現状
6. コルーチン使用時のトレース伝播(素の OBI では途切れることを [11] が実測済み。この検証では扱わない)

---

## 参考

- [1] Why use Grafana Beyla: https://grafana.com/docs/beyla/latest/introduction/why-beyla/
- [2] Configure Beyla language specific agents: https://grafana.com/docs/beyla/latest/configure/language-agents/
- [3] Towards Runtime-Aware Observability for Java Virtual Threads (arXiv 2611.14999): https://arxiv.org/html/2611.14999
- [4] Virtual-thread-aware log enrichment for Java, OBI issue #2284: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/issues/2284
- [5] OpenTelemetry Java auto-instrumentation: 4 options (Elastic): https://www.elastic.co/observability-labs/blog/opentelemetry-java-auto-instrumentation
- [6] Run Beyla in a Docker container: https://grafana.com/docs/beyla/latest/setup/docker/
- [7] What is Grafana Beyla?: https://grafana.com/oss/beyla-ebpf/
- [8] Grafana Beyla: eBPF auto-instrumentation for HTTP and gRPC, no code (DEV Community、非公式): https://dev.to/spanobserver/grafana-beyla-ebpf-auto-instrumentation-for-http-and-grpc-no-code-2n7g
- [9] spring-petclinic-microservices: https://github.com/spring-petclinic/spring-petclinic-microservices
- [10] Beyla and OpenTelemetry SDKs: https://grafana.com/docs/beyla/latest/introduction/beyla-and-opentelemetry-sdks/
- [11] Kotlin Fest 2026「eBPF tracing for Kotlin」(早坂 彪流): https://speakerdeck.com/takehaya/kotlin-fest-2026-ebpf-tracing-for-kotlin

---

## 9. 🔧 実装

この設計を動かすものを同じリポジトリに入れてある。

### 実測の結論(2026-12-06)

カーネル 6.18 の WSL2 + Beyla 3.46.0 で、各構成 30 リクエストを流した結果。

| 構成 | 期待どおりの形のトレース |
| --- | ---: |
| 仮想スレッド OFF + 直列 | 33/33 (100%) |
| 仮想スレッド OFF + 並列 | 29/32 (90.6%、端数を除けば実質 100%) |
| 仮想スレッド ON + 直列 | 33/33 (100%) |
| **仮想スレッド ON + 並列** | **0/99 (0%)** |

上の「3. 🧵 仮想スレッドの問題」への答えとしては、

- 仮想スレッド**そのもの**は問題ない。リクエストスレッドが仮想スレッドでも直列なら 100% 繋がる。
  `VirtualThread.mount()` / `unmount()` の載せ替え問題は 3.46.0 では直っている。
  負荷をかけて 98% のリクエストで carrier が変わっても 99.9% 繋がり、Java エージェントを切ると 20% に落ちた(2026-12-10、FINDINGS B-2c)
- 壊れるのは**仮想スレッドから**別のスレッドに処理を渡したとき。`POST /orders` が 3 つのトレースに割れる。
  渡し先がプラットフォームスレッドのプールでも、JDK 標準の `newVirtualThreadPerTaskExecutor()` でも切れる(2026-12-10、FINDINGS B-2b)
- 仮想スレッド OFF なら、`ThreadPoolTaskExecutor` でもスレッドを毎回作る `SimpleAsyncTaskExecutor` でも繋がる

つまり「6. 検証手順」の手順 3 を待たずに、単発リクエストの時点で差が出た。
「単発では carrier の載せ替えが起きにくく差が出ない」という予想は、
executor をまたぐケースには当てはまらなかった。

詳細と生データ: [`docs/FINDINGS.md`](docs/FINDINGS.md) B-2a / `results/vt-matrix.md`


| 場所 | 中身 |
| --- | --- |
| [`docs/2026-12-10-status.md`](docs/2026-12-10-status.md) | **作業状況のまとめと引き継ぎ用メモ。再開するときはここから読む** |
| [`docs/RUNBOOK.md`](docs/RUNBOOK.md) | 実行手順。見出しの番号が上の「6. 検証手順」と対応している |
| [`docs/FINDINGS.md`](docs/FINDINGS.md) | 「8. 未確認事項」のうちドキュメントで裏が取れた分(A 節)と、実機で確かめた分(B 節)。手順 3 の負荷試験の欄はまだ空 |
| [`docs/2026-12-06-worklog.md`](docs/2026-12-06-worklog.md) | 実装した日の作業ログ。設計から変えた点とその理由、つまずいた点、2×2 の計測。末尾に 2026-12-10 時点の残作業 |
| [`docs/site/index.html`](docs/site/index.html) | 記事として読める形にまとめた HTML ページ |
| `results/` | 計測の生データ。`vt-matrix.md` が 2×2 の結果 |
| `compose.yaml` | 5 の構成そのまま。order-api / inventory-api / PostgreSQL / Beyla / Tempo / Prometheus / Grafana |
| `order-api/`, `inventory-api/` | Kotlin + Spring Boot MVC。5 の「アプリ側の決めごと」に従っている |
| `docker/beyla/beyla-config.yml` | Beyla の設定。ポートごとのサービス名付けを含む |
| `scripts/` | 手順 0〜4 をそれぞれ実行するスクリプトと、トレース集計 |
| `load/orders.js` | 手順 3 の k6 スクリプト |

最短の流れ:

```bash
cp .env.example .env
scripts/check-host.sh          # 手順 0 の前半: カーネルと伝播方式の判定
scripts/step0-smoke.sh         # 手順 0: Beyla 単体でスパンが出るか
docker compose up -d --build
scripts/step1-2-trace.sh       # 手順 1 / 2: OFF と ON でトレースの形を見る
scripts/step3-load.sh          # 手順 3: 負荷をかけて親を失ったスパンを数える
scripts/step4-chaos.sh         # 手順 4: Errors と Duration を動かす
```

### 上の設計から変えたところ

1. **`BEYLA_OPEN_PORT` を環境変数ではなく設定ファイルの `discovery.instrument` にした。**
   未確認事項 3(サービス名の付け方)の対処。ポートごとにエントリを分けて
   `name: order-api` / `name: inventory-api` を付けないと、両方 `java` になる。

2. **`CONTEXT_PROPAGATION` を `.env` で切り替えられるようにした。**
   HTTP ヘッダ注入はカーネル 5.17 以上が要る(A-4 で公式にも確認)。
   5.17 未満のホストでは `tcp` に落とす。両端とも Beyla で計測しているので
   TCP オプション経由でも分散トレースは成立する。

3. **`/orders` の並列呼び出しを `app.parallel-calls` で切れるようにした。**
   並列にすると「仮想スレッドの載せ替え」と「executor へのスレッド受け渡し」の
   2 要因が混ざる。後者は仮想スレッド OFF でも起きるので、
   切り分け用に直列モードを用意した。

4. **HTTP クライアントに Apache HttpClient 5(classic)を選んだ。**
   Beyla の Java エージェントはトレースコンテキストをスレッドに紐付ける。
   JDK の HttpClient は内部スレッドで I/O するので相性が悪い。

5. **healthcheck で HTTP を叩かない。**
   叩くとその分スパンが増えて、手順 3 の「親を失ったスパンの割合」が汚れる。
   TCP が開いたかだけを見ている。
