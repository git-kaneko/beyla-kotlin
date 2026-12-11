# OBI への issue 候補: 仮想スレッドから別スレッドに渡した処理がトレースから切れる

状態: **下書き。まだ出していない。** 作成 2026-12-10、8 節を 2026-12-11 に追記。

宛先: [open-telemetry/opentelemetry-ebpf-instrumentation](https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation)(OBI。Beyla はこのディストリビューション)

1〜6 が日本語の解説と根拠、7 が英語の下書き、8 が手元で案 A を当てて確かめた結果。

> **投稿前の注意(OBI の AI 利用ポリシー)**
> OBI は、生成 AI が主に書いた文章を issue / PR / Slack などに投稿することを禁じている
> ([`AI-POLICY.md`](https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/AI-POLICY.md) 3 節)。
> 生成 AI を使って準備した場合は、その使い方と人によるレビューの内容を申告する必要がある(同 5 節)。
> 7 の英語の下書きと `patches/` のパッチは Claude Code が書いたものなので、そのまま貼らない。
> 内容を自分で確かめ、自分の言葉で書き直したうえで、AI を使ったことを申告する。

---

## 1. 要約

Spring Boot で `spring.threads.virtual.enabled=true` にし、リクエストを処理している仮想スレッドから
executor に処理を渡して下流を呼ぶと、下流の client スパンが親のトレースから切れて別のトレースになる。

- 渡し先が仮想スレッドでも、プラットフォームスレッドのプールでも切れる
- リクエストスレッドがプラットフォームスレッドなら、どの executor でも繋がる
- 原因は OBI の Java エージェントが「仮想スレッド上で行われた submit / run」を意図的に追跡対象から外していること。
  この除外は仮想スレッド対応(#2261)のときに、Loom 内部のタスクによるマップ汚染を避けるために入った

---

## 2. 現象(実測)

### 2-1. executor ごとの比較(macOS + Docker Desktop、2026-12-10)

出典: [`../results/mac/matrix/summary.md`](../results/mac/matrix/summary.md)。`scripts/matrix.sh` で計測。
各セル 30 リクエストを curl で 1 件ずつ直列に送った(同時に処理中のリクエストは常に 1 件)。

| リクエストスレッド | 呼び出し | 渡し先の Executor | 期待どおりの形 / リクエスト | 根が client のトレース |
| --- | --- | --- | ---: | ---: |
| platform | 直列 | なし | 30/30 | 0/30 |
| platform | 並列 | `ThreadPoolTaskExecutor`(Spring 既定) | 30/30 | 0/30 |
| platform | 並列 | `SimpleAsyncTaskExecutor`(タスクごとに新しい platform スレッド) | 29/30 | 0/30 |
| **virtual** | 直列 | なし | 30/30 | 0/30 |
| **virtual** | 並列 | `SimpleAsyncTaskExecutor`(Spring 既定。タスクごとに新しい仮想スレッド) | **0/30** | 60/90 |
| **virtual** | 並列 | `Executors.newVirtualThreadPerTaskExecutor()` | **0/30** | 60/90 |
| **virtual** | 並列 | `ThreadPoolTaskExecutor`(固定の platform プール) | **0/30** | 58/90 |

- 「期待どおりの形」は 1 リクエスト = 1 トレース = 10 スパン
  (order server / in queue / processing / client ×2 / inventory server ×2 / SQL ×3)
- 切れたときは 1 リクエストが 3 本に割れる。`POST /orders`(4 スパン)と、
  `GET /stock/*` と `GET /price/*` の client スパンを根にした 3 スパンずつのトレース
- 割れた断片はどれも「根が 1 つで、親を失ったスパンもない」形なので、orphan 数では検出できない。
  根が client スパンかどうか(`client_rooted_traces`)で数えた

**決め手は最後の行。** 渡し先が普通の platform スレッドのプールでも、渡し元が仮想スレッドなら切れる。
「渡し先が仮想スレッドだから」ではなく「渡し元が仮想スレッドだから」切れている。

### 2-2. WSL2 でも同じ(2026-12-06)

出典: [`../results/vt-matrix.md`](../results/vt-matrix.md)。カーネル 6.18.58.1-microsoft-standard-WSL2。
virtual + 並列(Spring 既定)が 0/99、それ以外の 3 構成は 100%(端数を除く)。

### 2-3. 陰性対照: Java エージェントなし

出典: [`../results/mac/control/summary.md`](../results/mac/control/summary.md)。`JAVAAGENT=false`。

| リクエストスレッド | 呼び出し | 期待どおりの形 / リクエスト | 備考 |
| --- | --- | ---: | --- |
| platform | 並列 | 29/30 | エージェントなしでも繋がる |
| virtual | 直列 | 30/30 | |
| virtual | 並列 | 0/30 | 断片に分かれるだけでなく、13〜28 スパンのトレースが出る。別リクエストのスパンが混ざっていると推測される |

platform + 並列がエージェントなしでも繋がる理由は調べていない。
直列に 1 件ずつ送っているので、同時に処理中のリクエストが 1 件しかなく、
エージェント以外の経路で親が見つかっている可能性がある(推測)。
issue では本題から外れるので、エージェントあり(2-1)の結果を主に使う。

### 2-4. 環境

| 項目 | 値 |
| --- | --- |
| Beyla | `grafana/beyla:3.46.0` |
| 同梱の OBI | `965f451769eb7b5073fde784ff65108318d891e7`(2026-11-30。Beyla v3.46.0 の `.obi-src` サブモジュール) |
| JDK | 21.0.13.1 |
| Spring Boot | 4.1.3(Tomcat、Spring MVC) |
| HTTP クライアント | Apache HttpClient 5 classic(呼び出しスレッド上で I/O する) |
| カーネル | 7.0.14-linuxkit(macOS + Docker Desktop)/ 6.18.58.1-microsoft-standard-WSL2 |
| `context_propagation` | `all` |

出典: [`../results/mac/versions.md`](../results/mac/versions.md)、[`../docker/beyla/beyla-config.yml`](../docker/beyla/beyla-config.yml)

---

## 3. 原因(OBI のソース)

読んだのは Beyla 3.46.0 が固定している OBI `965f4517`。
関係するファイルは 2026-12-10 時点の main(`1327e4a1`)と同じだった
(`java_tls.c` だけ include が 2 行違う)。以下のリンクは `965f4517` に固定してある。

### 3-1. 本来の仕組み: executor をまたぐ親子の記録

1. submit / execute のとき、エージェントが「タスク → 渡し元のスレッド ID」を記録する
   ([`JavaExecutorInst.java`][exec])
2. 渡し先で `Runnable.run()` / `Callable.call()` が始まると、ioctl で親のスレッド ID を eBPF に送る
   ([`RunnableInst.java`][runnable]、[`ThreadInfo.sendTaskParentThreadContext`][threadinfo-L37])
3. eBPF は `java_tasks[子] = 親` を記録する([`java_tls.c` L290-322][ioctl])
4. client スパンを作るとき、`find_parent_java_trace` が `java_tasks` を最大 3 段さかのぼって
   サーバーのトレースを探す([`trace_parent.h` L264-292][find-parent])

### 3-2. 仮想スレッドが除外されている箇所

| 場所 | 内容 |
| --- | --- |
| [`JavaExecutorInst.java` L107-113][exec-skip] | submit / execute の advice の先頭で `ThreadInfo.loomTaskOrVirtualThread(task)` が true なら何もしない。コメントは "Skip Loom internals and submissions made from virtual threads entirely." |
| [`RunnableInst.java` L36-41][runnable-skip] | `run()` の advice も同じ判定で抜ける。コメントは、仮想スレッドでは親として Tomcat の Poller などの振り分け役が記録され、`java_tasks` が汚れるため、としている |
| [`ThreadInfo.java` L37-42][threadinfo-L37] | `sendTaskParentThreadContext` は仮想スレッド上なら送らない |
| [`ThreadInfo.java` L47-62][threadinfo-L47] | `loomTaskOrVirtualThread()` = 今のスレッドが `java.lang.VirtualThread`、または タスクが Loom 内部のクラス |

これで 2-1 の結果がすべて説明できる。

- 渡し元が仮想スレッド → submit の記録が飛ばされる → 渡し先がどのスレッドでも親が分からない
- 渡し先が仮想スレッド → `run()` での通知も飛ばされる
- 直列 → スレッドをまたがないので `java_tasks` が要らない。サーバーのトレースは仮想スレッドの論理 ID で引ける(3-3)

### 3-3. 仮想スレッドの対応として今あるもの

PR #2261 で入った([`VirtualThreadInst.java`][vt-inst])。

- `VirtualThread.mount()` / `unmount()` の exit で、OS スレッド(carrier)→ 仮想スレッド ID を
  `java_vt_threads` マップに書く / 消す
- eBPF でスレッド ID を引くときに `java_vt_translate_tid()` で読み替え、
  `0x80000000 | 仮想スレッド ID` の合成 ID をキーにする([`java_vt_threads.h` L42-50][vt-translate]、[`trace_parent.h` L81-86][trace-key])

つまり、識別子を仮想スレッド単位にする仕組みはもうある。executor をまたぐ経路だけがそれを使っていない。

### 3-4. 除外が入った経緯

- issue [#2242](https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/issues/2242)(closed):
  仮想スレッドが carrier を移ると、同じスレッドでの同期呼び出しでも client スパンが切れる。
  再現は 1 スレッド内の同期呼び出しだけで、executor は扱っていない
- PR [#2261](https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/pull/2261)(merged、2026-06-10):
  その修正。説明文の 2 点目に「スレッドプールの計装が仮想スレッド下で `java_tasks` を汚す。
  Loom は unpark のたびに per-VT の runContinuation を platform スレッドから executor に投げ直すので、
  古い submitter の tid が carrier の tid に書かれる」とある。
  `loomTaskOrVirtualThread()` はこの PR で入った(コミット `b8945aed5f`)

除外したかったのは Loom 内部のタスクで、ユーザーのタスクまで落ちているのは副作用と読める(推測)。

### 3-5. 重複の確認

2026-12-10 に OBI の issue と PR を次の語で検索し、該当なし。
"virtual thread executor" / "virtual thread ExecutorService" / "SimpleAsyncTaskExecutor" /
"newVirtualThreadPerTaskExecutor" / "java_tasks virtual" / "virtual threads async"

---

## 4. 直し方の案

どちらも試していない。ソースを読んだうえでの推測。

### 案 A: executor の経路で合成 ID を使う(変更が小さい)

1. **エージェント(渡し元)**: 仮想スレッド上の submit でも記録する。ただし親の ID として carrier の tid
   (`ThreadInfo.currentTid()` は仮想スレッド上では carrier の `gettid()` を返す)ではなく、
   `0x80000000 | (Thread.getId() & 0x7fffffff)` の合成 ID を記録する
2. **エージェント(渡し先)**: 仮想スレッド上の `run()` / `call()` でも ioctl を送る
3. **eBPF の ioctl ハンドラ**: 子の ID を `task_tid()` で取ったあと `java_vt_translate_tid(&child)` を通す。
   `run()` の時点で子の仮想スレッドはマウント済みなので、読み替えは成立するはず
4. **eBPF の ioctl ハンドラ末尾の `obi_ctx__set(id, ...)`**: carrier の `pid_tgid` をキーに書くので、
   仮想スレッドのときは飛ばす(`java_vt_threads.h` L50-54 のコメントが同じ理由で
   仮想スレッドを `traces_ctx_v1` から外している)
5. **`loomTask(task)` による除外は残す**。#2261 が避けたかった runContinuation の投げ直しはこれで防げる

#2261 が懸念した汚染は「carrier の tid をキーにした `java_tasks` のエントリ」が原因だった。
案 A では子のキーが仮想スレッドの合成 ID になり、carrier の tid には書かない。
そのため懸念は大きく減ると考えている。
Tomcat の Poller が親として記録される件も、リクエストを処理する仮想スレッド自身が
`server_traces` を持っていれば、`find_parent_java_trace` は親をさかのぼる前にそれを返すので、問題にならない見込み。

気になる点:

- ioctl の親の値は `tid_from_pid_tgid(parent_id)` で下位 32 ビットを取り出す。
  合成 ID を入れても tid として扱える形になるが、
  同じ値から作る `extra_runtime_id_with_task_id(parent_id)` がどう振る舞うかは読んでいない
- 仮想スレッドは使い捨てなので、`java_tasks`(LRU、`MAX_CONCURRENT_REQUESTS` 件)の入れ替わりが増える

### 案 B: 仮想スレッドの生成をフックする(Go と同じやり方)

Go では `runtime.newproc1` に uprobe を掛け、`ongoing_goroutines[子] = 親` を記録して最大 6 段さかのぼる
([`go_runtime.c`][go-runtime]、[`go_goroutine.h`][go-goroutine])。
同じことを仮想スレッドでやる。

1. エージェントで仮想スレッドの開始処理(生成する側のスレッドで呼ばれるメソッド)を計装し、
   「親の ID・子の仮想スレッド ID」を新しい ioctl で送る
2. eBPF は `java_tasks[子の合成 ID] = 親`(親が仮想スレッドなら合成 ID)を記録する

仮想スレッドは基本的に処理ごとに作るので、生成をフックすれば
`SimpleAsyncTaskExecutor`・`newVirtualThreadPerTaskExecutor()`・`Thread.ofVirtual().start()`・
`StructuredTaskScope` のどれでもまとめて拾える。executor の種類に依存しない。

弱い点:

- 仮想スレッド → platform プール(2-1 の最後の行)は拾えない。案 A が別に要る
- 開始処理のメソッド名は JDK の内部実装。`mount` / `unmount` については
  「JDK 21〜25 で変わっていない」とソースのコメントにあるが、開始処理は確認していない(出典未確認)

### 提案の仕方

issue ではまず案 A を出し、案 B は「executor を経由しない生成も拾うなら」という補足にする。
案 A だけで 2-1 の 3 つの失敗ケースすべてに効くはずなので。

---

## 5. 出す前にやること

1. **最小の再現を用意する。** このリポジトリには PostgreSQL・Tempo・Grafana などが入っていて大きい。
   #2242 の作者は OBI の `hack/vthread-repro/` に置ける形(アプリ + 下流 nginx + OBI のテキスト出力)で出していた。
   同じ形で「仮想スレッド上で `ThreadPoolExecutor` に submit → 下流を呼ぶ」だけのアプリを作る
2. **OBI の main で再現するか確かめる。** 関係ファイルは同じだと確認したが、実行はしていない
3. **素の Linux ホストで 1 回流す。** 今の結果は linuxkit(macOS)と WSL2 だけ
4. **並列の負荷(k6)でも測る。** 直列 curl では、virtual + 直列で carrier が変わったリクエストが 0/30 だった。
   2-1 の「直列なら繋がる」は、載せ替えが起きない条件での結果にすぎない
5. **(できれば)案 A を手元で当てて効くか確かめる。** PR まで出すかどうかはそのあと決める

---

## 6. 未確認のこと

- エージェントのデバッグ出力(`SSLStorage.bootDebugOn()`)で submit が飛ばされている様子を直接見ていない。
  有効にする方法も確認していない
- 2-3 で、エージェントなしでも platform + 並列が繋がる理由
- 案 A の `extra_runtime_id_with_task_id()` まわり
- 案 B で計装する JDK の内部メソッド

---

## 7. issue の下書き(英語)

OBI の Bug Report テンプレート(`.github/ISSUE_TEMPLATE/bug_report.yaml`)の項目に合わせてある。
`TODO` は 5 の作業が終わってから埋める。

**Title:** Java: trace context is lost when work is handed off from a virtual thread to an executor (`loomTaskOrVirtualThread` skips user tasks)

**Component:** OBI (eBPF instrumentation)

**How was this bug found?:** Observed in a running system, then confirmed by code inspection

**What happened?**

````markdown
When a Java service handles a request on a virtual thread (JDK 21, Spring Boot with
`spring.threads.virtual.enabled=true`, Tomcat) and hands work off to an executor that makes the
downstream HTTP calls, the client spans are not attached to the server trace. Each handed-off call
becomes its own trace rooted at the client span, so one request is split into 3 traces.

This happens regardless of the target executor, including a plain platform-thread
`ThreadPoolExecutor`. It does not happen when the request thread is a platform thread, and it does
not happen when the calls are made directly on the request's virtual thread.

30 requests per row, sent sequentially (one in flight at a time). "Well-formed" = one trace per
request containing the server span, both client spans, both downstream server spans and their SQL
spans.

| request thread | downstream calls | executor | well-formed traces |
|---|---|---|---|
| platform | sequential, same thread | - | 30/30 |
| platform | parallel | `ThreadPoolTaskExecutor` (platform pool) | 30/30 |
| platform | parallel | `SimpleAsyncTaskExecutor` (new platform thread per task) | 29/30 |
| virtual | sequential, same thread | - | 30/30 |
| virtual | parallel | `SimpleAsyncTaskExecutor` (new virtual thread per task, Spring Boot default with virtual threads) | **0/30** |
| virtual | parallel | `Executors.newVirtualThreadPerTaskExecutor()` | **0/30** |
| virtual | parallel | `ThreadPoolTaskExecutor` (platform pool) | **0/30** |

The last row is the key one: the target threads are ordinary platform threads, and the trace still
breaks because the *submitting* thread is virtual.

Note that the fragments look clean (single root, no orphan spans), so counting orphan spans does not
reveal the problem; we counted traces whose root is a client span.
````

**What did you expect to happen?**

````markdown
The same result as with platform request threads: the client spans of handed-off work are children
of the request's server span, as they already are for platform threads through the `java_tasks`
parent chain.
````

**Steps to reproduce**

````markdown
TODO: link a minimal repro (app + downstream + OBI text printer), in the style of the one attached
to #2242.

Shape of the app:

```kotlin
// spring.threads.virtual.enabled=true, Tomcat, Apache HttpClient 5 classic
@PostMapping("/orders")
fun create(): Order {
    val stock = executor.submit(Callable { http.get("http://downstream/stock") })
    val price = executor.submit(Callable { http.get("http://downstream/price") })
    return Order(stock.get(), price.get())
}
```

`executor` can be any of the three in the table; all of them break.
````

**Relevant code**(テンプレートでは Additional context に入れる)

````markdown
In the OBI commit pinned by Beyla v3.46.0 (965f451769eb7b5073fde784ff65108318d891e7; the same code
is on main as of 1327e4a1):

- `JavaExecutorInst.java` L107-113: every submit/execute advice returns early when
  `ThreadInfo.loomTaskOrVirtualThread(task)` is true ("Skip Loom internals and submissions made from
  virtual threads entirely").
- `RunnableInst.java` L36-41: `run()` on a virtual thread is skipped as well.
- `ThreadInfo.java` L37-42: `sendTaskParentThreadContext` is a no-op on a virtual thread.

These checks came in with #2261, to stop Loom's own `runContinuation` re-submissions from writing
stale submitter tids onto carrier tids in `java_tasks`. They also drop user tasks submitted from, or
run on, a virtual thread, which is why the hand-off is never recorded.
````

**Possible fix**(Additional context の続き)

````markdown
The VT-aware pieces needed seem to exist already (`java_vt_threads`, `java_vt_translate_tid`, the
`JAVA_VT_TID_FLAG` synthetic tid used by `trace_key_from_pid_tid`). A possible approach, not yet
tried:

1. Keep skipping Loom-internal tasks (`loomTask(task)`), but stop skipping based on
   `onVirtualThread()` alone.
2. When the submitter is a virtual thread, record the parent as the synthetic VT id
   (`JAVA_VT_TID_FLAG | (Thread.getId() & 0x7fffffff)`) instead of the carrier tid.
3. When a task runs on a virtual thread, still send the parent ioctl, and in the
   `k_ioctl_java_threads` handler pass the child key through `java_vt_translate_tid()` so the
   `java_tasks` entry is keyed by the VT, not the carrier. Skip `obi_ctx__set(id, ...)` in that
   case, since it is keyed by the carrier's pid_tgid.

Since no entry is keyed by a carrier tid anymore, this should avoid the poisoning #2261 was guarding
against. An alternative that also covers `Thread.ofVirtual().start()` / `StructuredTaskScope` would be
to hook virtual thread creation, similar to the `runtime.newproc1` uprobe in the Go tracer.

Happy to test a patch or send a PR if the direction sounds right.
````

**Version:** Beyla 3.46.0 (OBI 965f451769eb7b5073fde784ff65108318d891e7)

**Kernel version:** 7.0.14-linuxkit / 6.18.58.1-microsoft-standard-WSL2(TODO: 素の Linux の結果を足す)

**OS / Distribution:** macOS + Docker Desktop / Windows + WSL2(TODO: 同上)

**Deployment:** Docker Compose

**OBI configuration:** `docker/beyla/beyla-config.yml` の `discovery` / `ebpf.context_propagation: all` / `otel_traces_export` を抜粋して貼る

---

## 8. 手元で案 A を当てて確かめた結果(2026-12-11、macOS)

**案 A で、仮想スレッドから渡した処理も繋がるようになった。** 試したのは案 A だけで、案 B は試していない。

### 8-1. やったこと

1. Beyla v3.46.0 をソースから取得し、同梱の OBI(`965f4517`)に案 A を当てた。
   パッチは [`../patches/obi-vt-executor-handoff.patch`](../patches/obi-vt-executor-handoff.patch)
2. Beyla 公式の `Dockerfile` のまま、未修正版(`grafana/beyla:local-base`)と修正版(`grafana/beyla:local-vtfix`)をビルドした。
   作業場所は `~/workspace/obi-vt/beyla`(リポジトリの外)。`.obi-src` のブランチ `vt-executor-handoff` に変更がある
3. `BEYLA_VERSION=local-base` / `local-vtfix` を付けて `scripts/matrix.sh` を回した。
   結果は `results/mac/vtfix/{base,fix,k6-base,k6-fix}/`

### 8-2. パッチの中身

| 場所 | 変更 |
| --- | --- |
| `ThreadInfo.java` | `taskThreadId()` を追加。仮想スレッド上では `0x80000000 \| (Thread.getId() の下位 31 ビット)`、それ以外は従来の `currentTid()`。`loomTaskOrVirtualThread()` を `skipTask()`(= `loomTask()` だけ)に置き換えた |
| `JavaExecutorInst` / `RunnableInst` / `CallableInst` / `JavaForkJoinTaskInst` | 除外の判定を `skipTask()` に、スレッド ID を `taskThreadId()` に替えた。親の通知は仮想スレッド上でも送る(`sendParentThreadContext`)。古くなったコメント 3 か所を直した |
| `java_tls.c`(`k_ioctl_java_threads`) | 子のキーを `java_vt_translate_tid()` で仮想スレッドの合成 ID に読み替える。読み替えたときは `obi_ctx__set` / `obi_ctx__del` を飛ばす |
| `ThreadInfoTest.java`(新規) | 下の U1 / U2 |

`JdkHttpClientTask` が使う `sendTaskParentThreadContext` には手を入れていない。

ハンクごとの変更理由とケース別の流れは [`OBI-PATCH.md`](OBI-PATCH.md) にまとめた。

### 8-3. ユニットテスト(OBI の Java エージェント、JUnit、JDK 21)

| # | 内容 | 結果 |
| --- | --- | --- |
| U1 | 仮想スレッド上の `taskThreadId()` が合成 ID になる | 未実装でコンパイルエラー → 仮実装で期待値違いの失敗を確認 → 実装して成功 |
| U2 | 仮想スレッド上でもユーザーのタスクは除外しない | 従来の判定のままで失敗を確認(`expected: false but was: true`)→ 実装して成功 |
| U2 | Loom 内部のオブジェクト(`java.lang.VirtualThread`)は除外する | 成功 |
| 全体 | エージェントの既存テスト | 修正前 164 件すべて成功、修正後 167 件すべて成功 |

実行は `docker run gradle:9.9.1-jdk21-noble gradle :agent:test -x buildNativeLib-amd64 -x buildNativeLib-aarch64 -x spotlessJava -x spotlessCheck`。
eBPF 側の変更には手元で回せるユニットテストがないので、E2E で確かめた。

### 8-4. E2E(curl で 30 件を直列に送る)

| # | 構成 | 未修正(自前ビルド) | 修正版 |
| --- | --- | ---: | ---: |
| 1 | VT=OFF + 直列 | — | 30/30 |
| 2 | VT=OFF + 並列(`ThreadPoolTaskExecutor`) | — | 30/30 |
| 3 | VT=ON + 直列 | — | 30/30 |
| 4 | VT=ON + 並列(`fixed-pool` = platform プール) | **0/30** | **30/30** |
| 5 | VT=ON + 並列(Spring 既定 = タスクごとに仮想スレッド) | **0/30** | **30/30**(carrier の載せ替え 28/30) |
| 6 | VT=ON + 並列(`newVirtualThreadPerTaskExecutor`) | **0/30** | **30/30**(carrier の載せ替え 26/30) |
| 7 | VT=OFF + 並列(`platform-per-task`) | — | 30/30 |

- 未修正の自前ビルドは公式イメージ(B-2b)と同じ壊れ方をしたので、ビルド手順の違いで結果が変わっていることはない
- #6 は 1 回目の計測で、記録されたリクエストが 0 件になった(トレース 1 本)。
  単独で動かすと 201 が返ったので、計測し直して 30/30 を得た。1 回目の原因は、アプリのログがコンテナの入れ替えで消えたため分からない

### 8-5. 負荷(k6、50 VU、20 秒)

`LOAD=k6` で、`VT=ON` の並列と直列を未修正版と修正版で測った。1 リクエストごとに 0.2 秒待つ。

`matrix.sh` の集計は、Tempo の検索に出揃う前に終わって数え漏らしていた(例: 修正版の並列で 4,367 本。実際は 4,801 本)。
下の表は、計測から 15 分以上たってから同じ時間窓を `scripts/analyze-traces.py --start --end` で数え直した値(`results/mac/vtfix/k6-*/recount/`)。

| 構成 | ビルド | トレース | 根が client (断片) | 期待どおりの形 | 別リクエストの混入 |
| --- | --- | ---: | ---: | ---: | ---: |
| VT=ON + 並列 | 未修正 | 13,589 | 9,053 (66.6%) | **0 (0%)** | 0 |
| VT=ON + 並列 | **修正版** | 4,801 | 0 | **4,801 (100%)** | 0 |
| VT=ON + 直列 | 未修正 | 3,776 | 0 | 3,776 (100%) | 0 |
| VT=ON + 直列 | 修正版 | 4,750 | 0 | 4,748 (99.96%) | 1 |

- 修正版の並列では、リクエスト数(アプリのログで 4,801 件)とトレース数がぴったり一致した。carrier の載せ替えは 97.5% のリクエストで起きている
- 「別リクエストの混入」は、`POST /orders` の server スパンが 2 本以上、または inventory-api の server スパンが 3 本以上あるトレースの数。
  修正版の直列で 1 本あった(inventory-api の `GET /stock/{sku}` が 2 本入り、order-api の `GET /price/*` が欠けている)。
  同じ計測で 6 スパンのトレースも 1 本あり、同じ 2 リクエストの間でスパンが入れ替わったと推測される
- この 1 本が修正のせいかは判断できない。公式イメージでも、同じ条件(VT=ON + 直列 + k6)で 4,800 件中 4 件が期待どおりの形にならなかった
  (FINDINGS B-2c)。数件の差なので、繰り返して測らないと比べられない
- 12・14 スパンのトレースは、`in queue` / `processing` のスパンが order-api と inventory-api の両方に付いたもので、混入ではない。
  負荷時に多い 8 スパンの形は、この 2 本が付いていない形(FINDINGS B-2c の「未確認」で、欠けている 2 本はこれだった)

### 8-6. 分かったことと残り

1. **案 A で、仮想スレッドからの受け渡しの 3 パターンすべてが繋がる。** 渡し先が仮想スレッドでも platform プールでも同じ
2. **#2261 が心配していた汚染は、この計測では見えない。** 並列で 4,801 本に混入 0。直列の 1 本は、未修正版でも起きる程度の頻度
3. 残り:
   - 直列 + k6 の混入が修正で増えるかを、複数回測って比べる
   - 素の Linux ホストと、OBI の main で確かめる
   - OBI の統合テスト(`internal/test/integration/java_vthreads_test.go`)と同じ形で、executor をまたぐケースのテストを書く。PR を出すならこれが要る
   - コメントの扱い。古くなった既存のコメントは直したが、新しいコメントは足していない。OBI に出すなら、OBI の書き方に合わせて足すか決める

## 出典

[exec]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/instrumentations/JavaExecutorInst.java
[exec-skip]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/instrumentations/JavaExecutorInst.java#L107-L113
[runnable]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/instrumentations/RunnableInst.java
[runnable-skip]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/instrumentations/RunnableInst.java#L36-L41
[threadinfo-L37]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/ebpf/ThreadInfo.java#L37-L42
[threadinfo-L47]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/ebpf/ThreadInfo.java#L47-L62
[vt-inst]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/instrumentations/VirtualThreadInst.java
[ioctl]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/bpf/generictracer/java_tls.c#L290-L322
[vt-translate]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/bpf/maps/java_vt_threads.h#L42-L50
[trace-key]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/bpf/common/trace_parent.h#L81-L86
[find-parent]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/965f451769eb7b5073fde784ff65108318d891e7/bpf/common/trace_parent.h#L264-L292
[go-runtime]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/1327e4a1a3746d46d9c69d2e71b3f9d73f1d5291/bpf/gotracer/go_runtime.c
[go-goroutine]: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/blob/1327e4a1a3746d46d9c69d2e71b3f9d73f1d5291/bpf/common/go_goroutine.h

- OBI issue #2242: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/issues/2242
- OBI PR #2261: https://github.com/open-telemetry/opentelemetry-ebpf-instrumentation/pull/2261
- Beyla v3.46.0 の `.gitmodules` と `.obi-src`(`gh api repos/grafana/beyla/contents?ref=v3.46.0` で確認)
