# Beyla で仮想スレッドの Spring Boot を計測したら、executor に渡したところでトレースが 3 つに割れた

この記事は Grafana Advent Calendar 2026 の 1 日分です。

Grafana Beyla で、Java 21 の仮想スレッドを有効にした Kotlin + Spring Boot のアプリを計測しました。
仮想スレッドでトレースが切れる問題は、2026 年 6 月の OBI v0.10.0 で直っています。
実際に確かめると、直っていない経路が 1 つ残っていました。
この記事では、その経路を切り分けた手順、OBI のソースから分かった原因、手元で直した結果、Grafana で気づく方法を書きます。

eBPF と分散トレーシングの基本は知っている前提で書きます。環境構築の話はしません。

## 0. 結論

1. **仮想スレッドから executor に処理を渡すと、渡した先の下流呼び出しがトレースから外れます。** 1 リクエストが 3 本のトレースに割れ、割れる割合は 100% でした
2. **切れる条件は「渡し元が仮想スレッドであること」です。** 渡し先が仮想スレッドでもプラットフォームスレッドのプールでも切れます。渡し元がプラットフォームスレッドなら、どの executor でも繋がります
3. **carrier の載せ替え（v0.10.0 で直った問題）への対処は効いています。** 負荷をかけてリクエストの 98% で載せ替えが起きた状態で、Java エージェントありなら 99.9% が繋がり、なしだと 20.3% まで落ちました
4. **原因は OBI の Java エージェントの除外処理です。** v0.10.0 の修正のときに Loom 内部のタスクを除外する判定が入り、ユーザーのタスクも一緒に除外されていました。手元でこの判定を直すと、壊れていた 3 パターンがすべて繋がりました
5. **断片はきれいなトレースに見えるので、親を失ったスパン（orphan）の数では気づけません。** 気づくには、TraceQL で「根が入口のスパンではないトレース」を探します

## 1. 前提: 仮想スレッドの何が問題だったか

Beyla は JVM のプロセスを見つけると、Java エージェント（OBI の Java エージェント）を動的に注入します。
HTTP や SQL のスパン自体は eBPF で取りますが、スレッドをまたいだ親子関係はこのエージェントが eBPF に知らせています。

eBPF の側はトレースのコンテキストをカーネルのスレッド ID で管理していました。
仮想スレッドは、ブロックした時点で OS スレッド（carrier）から外れ、再開するときには別の carrier に載ることがあります。
そのため、載せ替えのあとはコンテキストを引けなくなります。
arXiv の論文 [1] は、OBI で仮想スレッドを有効にすると下流スパンの 63% が親リクエストを失った事例を引いています。

この問題は issue #2242 [2] として報告され、PR #2261 [3] で直りました。
`VirtualThread.mount()` / `unmount()` を計装し、載せ替えのたびに「いまこの carrier に載っている仮想スレッド」を eBPF のマップ（`java_vt_threads`）に書きます。
eBPF はスレッド ID を引くときにこのマップで読み替え、`0x80000000 | 仮想スレッド ID` の合成 ID をキーにします。
この PR は OBI v0.10.0 [4] に入りました。

今回使った Beyla 3.46.0 は、OBI の `965f4517`（2026-11-30）を同梱しているので、この修正が入っています。
確かめたかったのは、**この修正で Spring Boot の普通の書き方が本当に繋がるか**です。

## 2. 検証したアプリ

```
client → order-api ─┬→ inventory-api GET /stock/{sku} → PostgreSQL
                    ├→ inventory-api GET /price/{sku} → PostgreSQL
                    └→ PostgreSQL INSERT
```

Kotlin + Spring Boot 4.1.3（Spring MVC、Tomcat）+ JDK 21 のアプリを 2 つ用意しました。
OpenTelemetry の依存は入れていません。計測は Beyla だけです。

`POST /orders` を受けた order-api は、inventory-api の `/stock` と `/price` を呼び、注文を INSERT します。
切り替えられるのは次の 3 つです。

| 切り替え | 中身 |
| --- | --- |
| 仮想スレッド（VT） | `spring.threads.virtual.enabled`。ON にすると Tomcat のリクエストスレッドと `applicationTaskExecutor` がまとめて仮想スレッドになる |
| 並列呼び出し | ON なら `/stock` と `/price` を executor に渡して並列に呼ぶ。OFF ならリクエストスレッドの上で順に呼ぶ |
| executor の種類 | 並列呼び出しに使う executor。既定は Spring の `applicationTaskExecutor` |

並列呼び出しの部分は、どこにでもあるコードです。

```kotlin
private fun fetchInParallel(sku: String): Pair<StockResponse, PriceResponse> {
    val stockFuture = executor.submitCompletable<StockResponse> { inventory.stock(sku) }
    val priceFuture = executor.submitCompletable<PriceResponse> { inventory.price(sku) }
    CompletableFuture.allOf(stockFuture, priceFuture).join()
    return stockFuture.join() to priceFuture.join()
}
```

正しく繋がると、1 リクエストが 1 本のトレース（10 スパン）になります。

![正常なトレース。POST /orders の下に GET /stock/* と GET /price/* が並び、その下に inventory-api と SQL のスパンが続く](screenshots/tempo-trace-normal.png)

以降の表の「期待どおりの形」は、根が order-api の `POST /orders` で、inventory-api の server スパンを 2 本含むトレースの数です。
トレースは Tempo の API から取って、スクリプトで数えました。

## 3. 壊れるのは 1 か所だけ

仮想スレッドと並列呼び出しの 2×2 を、各 30 リクエストで測りました（curl で 1 件ずつ送る）。

| リクエストスレッド | 呼び出し | 期待どおりの形 |
| --- | --- | ---: |
| プラットフォーム | 直列 | 30/30 |
| プラットフォーム | 並列（`ThreadPoolTaskExecutor`） | 30/30 |
| 仮想 | 直列 | 30/30 |
| 仮想 | 並列（`SimpleAsyncTaskExecutor`） | **0/30** |

壊れたのは、仮想スレッド ON かつ並列呼び出しの 1 セルだけです。
このセルでは、1 リクエストが毎回 3 本のトレースに割れました。

```
正常（1 トレース / 10 スパン）          VT=ON + 並列（3 トレースに分裂）
─────────────────────────────         ──────────────────────────────
POST /orders (server)                 POST /orders (server)   ← 4 スパン
├─ in queue                           ├─ in queue
└─ processing                         └─ processing
   ├─ GET /stock/* (client)              └─ INSERT orders
   │  └─ inventory GET /stock/{sku}
   │     └─ SELECT stock               GET /stock/* (client)   ← 3 スパン、別のトレース
   ├─ GET /price/* (client)            └─ inventory GET /stock/{sku}
   │  └─ inventory GET /price/{sku}       └─ SELECT stock
   │     └─ SELECT price
   └─ INSERT orders                    GET /price/* (client)   ← 3 スパン、別のトレース
                                       └─ inventory GET /price/{sku}
                                          └─ SELECT price
```

Grafana で見ると、入口のトレースからは下流の呼び出しが丸ごと消えています。

![割れたトレースの入口側。POST /orders の下に INSERT orders しかない](screenshots/tempo-trace-split-orders.png)

消えた呼び出しは、`GET /stock/*` の client スパンを根にした別のトレースになっています。

![別トレースになった GET /stock/*。client スパンが根になっている](screenshots/tempo-trace-split-stock.png)

検索結果に並べると、3 リクエストが 9 本のトレースになっているのが分かります。開始時刻が 3 本ずつそろっています。

![3 リクエストが 9 本のトレースに割れた一覧](screenshots/tempo-search-split.png)

計測は macOS + Docker Desktop（カーネル 7.0.14-linuxkit）で行いました。
WSL2（カーネル 6.18.58.1）でも同じ 2×2 を測り、同じセルだけが割れました（99 トレースのうち期待どおりの形は 0 本）。

### orphan の数では気づけない

4 セルとも、親を失ったスパン（orphan）は 0 件でした。
割れた断片はどれも「根が 1 つで、迷子のスパンもないトレース」だからです。
そこで「根が client スパンのトレース」を数えることにしました。
client スパンは本来かならず server スパンの子になるので、根が client なら割れた断片です。

## 4. どこで切れるのか

### 4-1. executor を差し替える

2×2 では、VT を切り替えるとスレッドの種類と一緒に executor の実装も変わります
（Spring Boot は VT=ON で `SimpleAsyncTaskExecutor`、OFF で `ThreadPoolTaskExecutor` を用意します）。
これでは「仮想スレッドだから切れる」のか「`SimpleAsyncTaskExecutor` だから切れる」のかが分かりません。
そこで、並列呼び出しに使う executor だけを差し替えて測りました。

| リクエストスレッド | 並列呼び出しの executor | 渡し先のスレッド | 期待どおりの形 |
| --- | --- | --- | ---: |
| プラットフォーム | `ThreadPoolTaskExecutor`（Spring 既定） | プラットフォーム（プール） | 30/30 |
| プラットフォーム | `SimpleAsyncTaskExecutor` | プラットフォーム（タスクごとに作る） | 30/30 |
| 仮想 | `SimpleAsyncTaskExecutor`（Spring 既定） | 仮想（タスクごとに作る） | **0/30** |
| 仮想 | `Executors.newVirtualThreadPerTaskExecutor()` | 仮想（タスクごとに作る） | **0/30** |
| 仮想 | `ThreadPoolTaskExecutor` | プラットフォーム（プール） | **0/30** |

決め手は最後の行です。
渡し先が普通のプラットフォームスレッドのプールでも、リクエストスレッドが仮想スレッドなら切れました。
JDK 標準の `newVirtualThreadPerTaskExecutor()` でも切れるので、「Spring の executor を差し替えれば直る」わけでもありません。

**切れる条件は「渡し元が仮想スレッドであること」です。**

### 4-2. そもそも載せ替えへの対処は効いているのか

3 章の「仮想スレッド + 直列なら 30/30」を見て、v0.10.0 の修正が効いていると判断したくなります。
ところが、order-api の処理中に carrier の名前を 4 回記録してみると、curl で 1 件ずつ送った直列のリクエストでは、**載せ替えが 1 件も起きていませんでした**。
実際、Java エージェントを切っても（`BEYLA_JAVAAGENT_ENABLED=false` [5]）30/30 でした。
載せ替えが起きていないので、対処が効いているかをこの試験では判定できません。

そこで k6 で負荷をかけて（50 VU、20 秒、1 リクエストごとに 0.2 秒待つ）、直列の構成で測り直しました。

| 構成 | Java エージェント | リクエスト | carrier が変わった | 根が client（断片） | 期待どおりの形 |
| --- | --- | ---: | ---: | ---: | ---: |
| VT=OFF + 直列 | ON | 4,850 | 0 | 0 | 4,848（99.96%） |
| VT=OFF + 直列 | OFF | 4,800 | 0 | 0 | 4,800（100%） |
| VT=ON + 直列 | ON | 4,800 | 4,709（98.1%） | 0 | **4,796（99.9%）** |
| VT=ON + 直列 | **OFF** | 4,765 | 4,611（96.8%） | 8,035 | **967（20.3%）** |

負荷をかけると、ほぼすべてのリクエストで載せ替えが起きます。
それでも Java エージェントありなら 99.9% が繋がり、切ると 20.3% まで落ちます。
エージェントなしの断片には 90 スパンまで入ったトレースもあり、同じ carrier を使った別リクエストのコンテキストを拾っていると推測しています。

**v0.10.0 の載せ替えへの対処は効いています。** 壊れているのは、executor をまたぐ経路だけです。

なお、負荷時の正常なトレースは 10 スパンではなく 8 スパンのものがほとんどでした。
欠けているのは `in queue` / `processing` のスパンで、VT やエージェントの有無によりません。

## 5. 原因: 仮想スレッド上の submit が除外されている

OBI のドキュメント [6] は、Java では `Executor` / `Runnable` / `Callable` / `ForkJoinTask` を通した受け渡しを追跡すると書いています。
読んだのは Beyla 3.46.0 が同梱する OBI `965f4517` のソースです。

### executor をまたぐ親子の記録

1. submit / execute のとき、エージェントが「タスク → 渡し元のスレッド ID」を覚える（`JavaExecutorInst`）
2. 渡し先で `run()` / `call()` が始まると、エージェントが ioctl で親のスレッド ID を eBPF に送る（`RunnableInst`、`CallableInst`）
3. eBPF の ioctl ハンドラが `java_tasks[子] = 親` を記録する（`bpf/generictracer/java_tls.c`）
4. client スパンを作るとき、`find_parent_java_trace` が `java_tasks` をさかのぼって server スパンのトレースを探す（`bpf/common/trace_parent.h`）

### 除外している箇所

1 と 2 の入口に、次の判定があります。`JavaExecutorInst` の submit / execute の advice の先頭です（コメントは原文のまま）。

```java
// Skip Loom internals and submissions made from virtual threads entirely.
if (ThreadInfo.loomTaskOrVirtualThread(task)) {
  return;
}
```

判定の中身は `ThreadInfo` にあります。

```java
public static boolean loomTaskOrVirtualThread(Object task) {
  return onVirtualThread() || loomTask(task);
}
```

**今のスレッドが仮想スレッドなら、submit も `run()` も記録しません。**
これで 4 章の結果がすべて説明できます。

- 渡し元が仮想スレッド → submit が記録されない → 渡し先がどのスレッドでも親が分からない
- 渡し元がプラットフォームスレッド → 記録される → 繋がる
- 直列 → スレッドをまたがないので `java_tasks` を使わない。server スパンのトレースは仮想スレッドの合成 ID で引ける

### なぜ除外したのか

この判定は PR #2261（載せ替えへの対処）で入りました。PR の説明に理由があります [3]。
Loom は仮想スレッドを再開するたびに、内部の `runContinuation` を executor に投げ直します。
これをエージェントが通常のタスクとして記録すると、古い渡し元のスレッド ID が carrier のスレッド ID に書かれ、`java_tasks` が汚れます。

避けたかったのは Loom 内部のタスクで、ユーザーのタスクまで除外されたのは副作用だと私は読んでいます。
仮想スレッドの合成 ID の仕組みはもうあり、executor をまたぐ経路だけがそれを使っていない状態です。

## 6. 直してみた

方針は「Loom 内部のタスクだけを除外し、仮想スレッドのユーザーのタスクは合成 ID で記録する」です。
Beyla v3.46.0 をソースから取り、同梱の OBI に次の変更を当ててイメージをビルドしました。

| 場所 | 変更 |
| --- | --- |
| `ThreadInfo.java` | `taskThreadId()` を追加。仮想スレッド上では `0x80000000 \| 仮想スレッド ID`、それ以外は従来どおり carrier のスレッド ID を返す。除外の判定を `loomTask()` だけにする |
| `JavaExecutorInst` / `RunnableInst` / `CallableInst` / `JavaForkJoinTaskInst` | スレッド ID を `taskThreadId()` に替え、仮想スレッド上でも親を eBPF に送る |
| `java_tls.c`（ioctl ハンドラ） | 子のキーを `java_vt_translate_tid()` で合成 ID に読み替える。読み替えたときは、carrier のスレッド ID をキーにするコンテキストの書き込み（`obi_ctx__set` / `obi_ctx__del`）を飛ばす |

```java
public static long taskThreadId() {
  if (onVirtualThread()) {
    return VT_TID_FLAG | (Thread.currentThread().getId() & (VT_TID_FLAG - 1));
  }
  return currentTid();
}

public static boolean skipTask(Object task) {
  return loomTask(task);
}
```

```c
const u8 child_is_vt = java_vt_translate_tid(&child);

if (!child_is_vt) {
    if (server_tp && server_tp->valid) {
        obi_ctx__set(id, &server_tp->tp);
    } else {
        obi_ctx__del(id);
    }
}
```

`java_tasks` には carrier のスレッド ID をキーにしたエントリを書かないので、#2261 が避けたかった汚染は起きないはずです。
プラットフォームスレッドでは、変更前と同じ値で同じ処理をします。
OBI の Java エージェントの既存テストは、変更後もすべて通りました。

### 結果

curl で 30 件ずつ。未修正版も同じ手順で自前ビルドし、公式イメージと同じ壊れ方をすることを確かめてから比べました。

| 構成 | 未修正 | 修正版 |
| --- | ---: | ---: |
| VT=ON + 並列（`SimpleAsyncTaskExecutor`、Spring 既定） | 0/30 | **30/30** |
| VT=ON + 並列（`newVirtualThreadPerTaskExecutor()`） | 0/30 | **30/30** |
| VT=ON + 並列（`ThreadPoolTaskExecutor`） | 0/30 | **30/30** |

修正版で、VT=OFF の 3 構成と VT=ON + 直列も 30/30 のままでした。

k6 の負荷（50 VU、20 秒）でも測りました。

| 構成 | ビルド | リクエスト | トレース | 根が client（断片） | 期待どおりの形 |
| --- | --- | ---: | ---: | ---: | ---: |
| VT=ON + 並列 | 未修正 | 4,800 | 13,589 | 9,053 | **0（0%）** |
| VT=ON + 並列 | 修正版 | 4,801 | 4,801 | 0 | **4,801（100%）** |

修正版では、リクエスト数とトレース数がぴったり一致しました。carrier の載せ替えは 97.5% のリクエストで起きています。
別のリクエストのスパンが混ざったトレース（`POST /orders` の server スパンが 2 本以上あるものなど）は 0 本でした。
もう 1 回測り直しても、4,686 リクエストに対して 4,686 トレース、期待どおりの形が 4,682 本でした。

ただし、確かめたのは macOS（linuxkit）の 1 台だけです。
素の Linux や、OBI の main では試していません。
VT=ON + 直列の負荷では、修正版で 4,750 本中 1 本に別リクエストのスパンが混ざりました。
公式イメージでも同じ条件で 4,800 件中 4 件が期待どおりの形にならなかったので、数件の差は繰り返して測らないと比べられません。

## 7. Grafana で気づくには

### TraceQL で断片を探す

3 章のとおり、断片は orphan を数えても見つかりません。
「根が入口のスパンではない order-api のトレース」を探すと見つかります。

```traceql
{ trace:rootService = "order-api" && trace:rootName != "POST /orders" }
```

`trace:rootService` と `trace:rootName` は、Tempo のドキュメント [7] の intrinsic の表に載っています。

![TraceQL で断片だけを抜き出した一覧。根が GET /stock/* と GET /price/* のトレースが並ぶ](screenshots/tempo-traceql-fragments.png)

壊れている時間帯（未修正、k6 の負荷）の 1 秒間で数えると、このクエリは 490 件を返しました。
同じ 1 秒間で、根が `POST /orders` のトレースは 246 件でした。
1 リクエストが 3 本に割れるので、断片と入口がほぼ 2:1 になります。
修正版の 10 秒間では 0 件でした。

入口のスパン名をアプリごとに書くのが面倒なら、次のクエリでも同じ 490 件を数えられました。

```traceql
{ span:kind = client && nestedSetParent < 0 }
```

`nestedSetParent < 0` で根のスパンを選んでいます。
ただし `nestedSetParent` は上のドキュメントの表に載っていないので、将来も使えるとは限りません。
`{ span:parentID = "" && span:kind = client }` では根を選べず、0 件でした。

### 今できること

この記事の計測で繋がった構成は、次の 2 つです。

1. 仮想スレッドを使わない（`spring.threads.virtual.enabled=false`）
2. 仮想スレッドを使うなら、下流の呼び出しを executor に渡さずリクエストスレッドの上で行う

ログとの相関にも別の制約があります。
OBI のドキュメント [6] には、仮想スレッドで処理されたリクエストではログへの trace ID の付与（log enrichment）をしないと書かれています。
対応は issue #2284 [8] で追跡されていて、2026-12-11 時点で open です。

## 8. おわりに

「仮想スレッドの問題は v0.10.0 で直った」は、carrier の載せ替えについては本当でした。
ただし、仮想スレッドから executor に処理を渡す経路は対象から外れていて、Spring Boot で `spring.threads.virtual.enabled=true` にして並列呼び出しを書くと、トレースは 100% 割れます。

今回いちばん効いたのは、次の 2 つの確かめ方でした。

1. **陰性対照を置く。** Java エージェントを切った結果と比べるまで、「直列なら繋がる」が載せ替えへの対処の効果なのか、載せ替えが起きていないだけなのかを区別できなかった
2. **orphan ではなく根を見る。** 割れたトレースはきれいな形をしているので、根のスパンの種類を見ないと気づけない

### バージョン

| 項目 | 値 |
| --- | --- |
| Beyla | 3.46.0（同梱の OBI は `965f451769eb7b5073fde784ff65108318d891e7`） |
| JDK | 21 |
| Spring Boot / Kotlin | 4.1.3 / 2.3.21 |
| Tempo / Grafana | 2.10.10 / 13.2.7 |
| k6 | 1.8.3 |
| カーネル | 7.0.14-linuxkit（macOS + Docker Desktop）、6.18.58.1-microsoft-standard-WSL2 |
| Beyla の設定 | `ebpf.context_propagation: all` |

## 参考

- [1] Towards Runtime-Aware Observability for Java Virtual Threads (arXiv 2611.14999): https://arxiv.org/html/2611.14999
- [2] Java in-process trace context keyed on kernel thread id breaks under JDK 21 virtual threads (OBI issue #2242): https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/issues/2242
- [3] fix(2242): correlate Java traces across virtual thread mounts (OBI PR #2261): https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/pull/2261
- [4] OBI v0.10.0 リリースノート: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/releases/tag/v0.10.0
- [5] Configure Beyla language specific agents: https://grafana.com/docs/beyla/latest/configure/language-agents/
- [6] Trace context association in OBI: https://opentelemetry.io/docs/zero-code/obi/context-propagation/
- [7] Construct a TraceQL query (Grafana Tempo): https://grafana.com/docs/tempo/latest/traceql/construct-traceql-queries/
- [8] Virtual-thread-aware log enrichment for Java (OBI issue #2284): https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/issues/2284
- OBI のソースは `965f4517` の `JavaExecutorInst.java`、`RunnableInst.java`、`ThreadInfo.java`、`bpf/generictracer/java_tls.c`、`bpf/common/trace_parent.h` を読んだ
