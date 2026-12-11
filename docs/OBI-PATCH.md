# OBI に当てたパッチの詳細: 仮想スレッドからの受け渡しを追跡する

作成 2026-12-11。対象は [`../patches/obi-vt-executor-handoff.patch`](../patches/obi-vt-executor-handoff.patch)。

[`OBI-ISSUE-DRAFT.md`](OBI-ISSUE-DRAFT.md) の 4 節「案 A」を実装したもの。
現象と原因は ISSUE-DRAFT の 2・3 節、計測結果は同 8 節にある。
このドキュメントは、パッチが何をどう変えたかをハンクごとに説明する。

> このパッチは Claude Code が書いた。OBI に出す場合は ISSUE-DRAFT 冒頭の AI 利用ポリシーの注意に従う。

---

## 1. 要約

- **何を直したか**: リクエストを処理している仮想スレッドから executor に処理を渡すと、渡した先の client スパンが親のトレースから切れる。これを繋がるようにした
- **原因**: OBI の Java エージェントは、仮想スレッド上で行われた submit / `run()` をまるごと追跡対象から外していた(`loomTaskOrVirtualThread()`)。親子関係が eBPF に一度も届かない
- **直し方**: 仮想スレッド上でも追跡する。ただし親子の ID には carrier(仮想スレッドを載せている OS スレッド)の tid ではなく、仮想スレッドの合成 ID(`0x80000000 | 仮想スレッド ID`)を使う。Loom 内部のタスクだけは今までどおり外す
- **結果**: VT=ON + 並列の 3 パターンが curl で 0/30 → 30/30、k6 で 0% → 4,801/4,801。既存の構成(VT=OFF、VT=ON + 直列)は変わらない(8 節)

| 項目 | 値 |
| --- | --- |
| 当てる先 | OBI `965f451769eb7b5073fde784ff65108318d891e7`(Beyla v3.46.0 の `.obi-src`) |
| 規模 | 7 ファイル、+113 / -38(うち新規テスト 64 行) |
| 作業ツリー | `~/workspace/obi-vt/beyla/.obi-src`、ブランチ `vt-executor-handoff`(未コミット)。2026-12-11 に `git diff` がパッチと一致することを確認 |

以下、OBI のファイルは `.obi-src/` からの相対パスで書く。行番号はパッチを当てたあとのもの。

---

## 2. 前提: 元の仕組みと、どこで切れていたか

### 2-1. executor をまたぐ親子の記録(platform スレッドでの動き)

| 段階 | どこで | 何をする |
| --- | --- | --- |
| ① submit | エージェント `JavaExecutorInst` の各 advice | `SSLStorage.trackTask(渡し元の tid, task)` で「タスク → 渡し元」を覚える |
| ② run 開始 | エージェント `RunnableInst` / `CallableInst` / `JavaForkJoinTaskInst` | 覚えていた渡し元の tid を `ioctl(THREAD, 親の tid)` で eBPF に送る |
| ③ ioctl 受信 | eBPF `bpf/generictracer/java_tls.c:290-325`(`k_ioctl_java_threads`) | 子 = 今の OS スレッドとして `java_tasks[子] = 親` を書く。さらに親のサーバートレースを探して `traces_ctx_v1`(`obi_ctx__set`)に入れる |
| ④ client スパン作成 | eBPF `bpf/common/trace_parent.h:264-293`(`find_parent_java_trace`) | `server_traces` に自分のトレースがなければ、`java_tasks` を最大 3 段さかのぼって親のサーバートレースを探す |

### 2-2. 仮想スレッドの対応として既にあったもの(PR #2261)

- `VirtualThread.mount()` / `unmount()` の exit で、`java_vt_threads[carrier の tid] = 仮想スレッド ID` を書く / 消す
  (`pkg/internal/java/agent/.../instrumentations/VirtualThreadInst.java`)
- eBPF は `java_vt_translate_tid()` で、carrier の tid を `0x80000000 | (仮想スレッド ID の下位 31 ビット)` に読み替える
  (`bpf/maps/java_vt_threads.h:42-49`)。`trace_key_from_pid_tid()` がこれを通すので、
  仮想スレッドで処理されたリクエストの `server_traces` は合成 ID をキーにしている(`bpf/common/trace_parent.h:81-86`)

つまり「サーバートレースは合成 ID で引ける」状態は既にあった。

### 2-3. 切れていた箇所

同じ PR で、Loom が unpark のたびに投げ直す内部タスク(`runContinuation`)が `java_tasks` を汚すのを防ぐため、
`ThreadInfo.loomTaskOrVirtualThread(task)` が入った。中身は「今のスレッドが仮想スレッド **または** タスクが Loom 内部のクラス」。
これが submit / run の advice の先頭にあり、true なら何もしない。

その結果、仮想スレッドが関わる受け渡しは ①② のどちらかが必ず飛ばされる。

| 渡し元 → 渡し先 | ① submit | ② run | 結果 |
| --- | --- | --- | --- |
| platform → platform | 記録 | 送る | 繋がる |
| **virtual → platform プール** | **飛ばす**(渡し元が仮想スレッド) | 親が分からないので送らない | 切れる |
| **virtual → virtual** | **飛ばす** | **飛ばす**(渡し先が仮想スレッド) | 切れる |

さらに `ThreadInfo.sendTaskParentThreadContext()` も仮想スレッド上では何も送らない(`ThreadInfo.java:42-51`)。

---

## 3. 方針

除外の目的は「Loom 内部のタスクで carrier の tid をキーにしたエントリが書かれること」を防ぐことだった。
それなら、次の 2 つを満たせば、ユーザーのタスクを外す必要はない。

1. Loom 内部のタスクは今までどおり外す(`loomTask(task)`)
2. 仮想スレッドが関わるエントリは、carrier の tid ではなく仮想スレッドの合成 ID をキーにする。
   carrier の tid には何も書かないので、carrier で次に動く処理に影響しない

ID の作り方は eBPF 側の `java_vt_translate_tid()` に揃える。
Java 側(渡し元)で作る合成 ID と、eBPF 側(渡し先の子・サーバートレースのキー)で作る合成 ID が同じ値になるので、
`java_tasks` の親子と `server_traces` のキーが噛み合う。

---

## 4. 変更の詳細

### 4-1. `ThreadInfo.java`: 合成 ID を返す `taskThreadId()` と、除外判定の `skipTask()`

ファイル: `pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/ebpf/ThreadInfo.java`

**追加: `taskThreadId()`(L23-30)**

```java
private static final long VT_TID_FLAG = 0x80000000L;

public static long taskThreadId() {
  if (onVirtualThread()) {
    return VT_TID_FLAG | (Thread.currentThread().getId() & (VT_TID_FLAG - 1));
  }
  return currentTid();
}
```

- 仮想スレッド上: `0x80000000 | (Thread.getId() の下位 31 ビット)`。eBPF の
  `JAVA_VT_TID_FLAG | ((u32)vt_id & ~JAVA_VT_TID_FLAG)`(`bpf/maps/java_vt_threads.h:45`)と同じ値になる。
  `Thread.getId()` は mount 時に eBPF に送っている値(`ThreadInfo.onVirtualThreadMount()`)と同じなので、両者は一致する
- platform スレッド上: 従来の `currentTid()`(OS の tid)。**platform スレッドの動きは変わらない**
- 既存の `currentTid()` は仮想スレッド上では carrier の `gettid()` を返す(L15-21)。carrier は載せ替えで変わるので、親の ID として記録すると別のスレッドを指してしまう。これを使い続けなかったのはそのため
- `Thread.threadId()` ではなく `getId()` を使っているのは、エージェントが Java 8 互換でコンパイルされるため(既存の `onVirtualThreadMount()` と同じ理由)
- 戻り値が `long` なのは、`0x80000000` が `int` では負になるため。受け取る `SSLStorage.trackTask(long, Object)` も `sendParentThreadContext(long)` も `long` を取るので、型の変更は呼び出し側に及ばない

**置き換え: `loomTaskOrVirtualThread()` → `skipTask()`(L69-71)**

```java
-  public static boolean loomTaskOrVirtualThread(Object task) {
-    return onVirtualThread() || loomTask(task);
+  public static boolean skipTask(Object task) {
+    return loomTask(task);
   }
```

`onVirtualThread()` の条件を外し、Loom 内部のクラス(`java.lang.VirtualThread` で始まるクラス名)だけを外すようにした。
名前を変えたのは、中身が「仮想スレッドかどうか」ではなくなったため。旧名の呼び出し元はすべて書き換えたので、旧名は残していない。

### 4-2. advice の書き換え(4 ファイル、11 か所)

どの advice にも同じ 3 種類の置き換えを当てた。

| 置き換え | 前 | 後 | 理由 |
| --- | --- | --- | --- |
| (a) 除外判定 | `loomTaskOrVirtualThread(task)` | `skipTask(task)` | 仮想スレッド上のユーザーのタスクも追跡する |
| (b) 自分の ID | `currentTid()` | `taskThreadId()` | 仮想スレッド上では carrier の tid ではなく合成 ID を使う |
| (c) 親の通知 | `sendTaskParentThreadContext(parentId)` | `sendParentThreadContext(parentId)` | 前者は仮想スレッド上で何もしない。後者は無条件に ioctl を送る |

(b) は「記録する側」(submit 時の `trackTask`)と「比べる側」(run 時の `parentId != threadId`)の両方に当てた。
片方だけ替えると、同じ仮想スレッドの中で submit と run が起きたとき(例: `ForkJoinTask.fork()` してすぐ自分で実行)に
合成 ID と carrier の tid を比べることになり、自分自身を親として送ってしまうため。
なお、自分自身を親とする ioctl は eBPF 側でも `parent.tid == child.tid` で弾かれる(`java_tls.c:303-306`)。

| ファイル | advice(計装するメソッド) | 段階 | 当てた置き換え |
| --- | --- | --- | --- |
| `JavaExecutorInst.java` | `SetExecuteRunnableStateAdvice`(`execute(Runnable)`、`addTask(Runnable)`) | ① + ② | (a)(b)(c)。L112 / L119 / L135 |
| | `SetJavaForkJoinStateAdvice`(`execute` / `submit` / `invoke(ForkJoinTask)`) | ① | (a)(b)。L167 / L177 |
| | `SetSubmitRunnableStateAdvice`(`submit(Runnable)`、`schedule(Runnable)`) | ① | (a)(b)。L195 / L202 |
| | `SetCallableStateAdvice`(`submit(Callable)`、`schedule(Callable)`) | ① + ② | enter で (a)(b)(c)、exit で返した `Future` の追跡にも (a)(b)。L223 / L226 / L238 / L257-258 |
| | `SetCallableStateForCallableCollectionAdvice`(`invokeAll` / `invokeAny`) | ① | (b) と、下の 4-3。L291 |
| `RunnableInst.java` | `RunnableAdvice`(`Runnable.run()`) | ② | (a)(b)(c)。L39 / L45 / L56 |
| `CallableInst.java` | `CallableAdvice`(`Callable.call()`) | ② | (a)(b)(c)。L48 / L54 / L65 |
| `JavaForkJoinTaskInst.java` | `ForkAdvice`(`ForkJoinTask.fork()`) | ① | (a)(b)。L53 / L56 |
| | `ForkJoinTaskAdvice`(`exec()` / `doExec()`) | ② | (a)(b)(c)。L78 / L83 / L96 |

`JavaExecutorInst` のパスはすべて `pkg/internal/java/agent/src/main/java/io/opentelemetry/obi/java/instrumentations/` の下。

### 4-3. `invokeAll` / `invokeAny` の仮想スレッド判定を外した

`SetCallableStateForCallableCollectionAdvice.submitEnter`(`JavaExecutorInst.java:278-295`)だけは
`loomTaskOrVirtualThread` ではなく `onVirtualThread()` を直接見ていた。

```java
-      if (tasks == null || ThreadInfo.onVirtualThread()) {
+      if (tasks == null) {
```

ここで受け取るのはユーザーが渡した `Callable` の集まりで、Loom 内部のタスクは来ない。そのため `skipTask` に置き換えず、判定ごと外した。

### 4-4. 古くなったコメントを直した(3 か所)

どれも「仮想スレッド上では除外する」という前提で書かれていたもの。

| 場所 | 前 | 後 |
| --- | --- | --- |
| `JavaExecutorInst.java:107-111` | "Skip Loom internals and submissions made from virtual threads entirely." | "Skip Loom internals; user tasks submitted from a virtual thread are tracked under the VT's logical id (ThreadInfo.taskThreadId)." |
| `JavaExecutorInst.java:194` | 仮想スレッドの判定が timed-park のタイムアウト用ラムダも拾う、という 3 行 | "see SetExecuteRunnableStateAdvice, same reasoning" だけにした |
| `RunnableInst.java:36-38` | 仮想スレッドでは親として Tomcat の Poller が記録され `java_tasks` が汚れる、という説明 | 仮想スレッドでは eBPF 側が親子を合成 ID で記録するので、carrier で次に動く処理を汚さない、という説明 |

2 つ目について: parking 中の仮想スレッドがタイムアウト用に投げるラムダは、仮想スレッド上から submit される。
`onVirtualThread()` の判定を外したので、これが `java.lang.VirtualThread` で始まるクラスでなければ追跡対象になる。
追跡されても、キーは合成 ID なので carrier の tid は汚さない、と考えている(推測。ラムダのクラス名は確かめていない)。

新しいコメントは足していない。

### 4-5. `java_tls.c`: 子のキーを合成 ID に読み替える

ファイル: `bpf/generictracer/java_tls.c`、`k_ioctl_java_threads` の case(L290-325)。

```c
         pid_key_t child = {0};
         task_tid(&child);
         pid_key_t parent = child;
         const u32 parent_tid = tid_from_pid_tgid(parent_id);
         parent.tid = parent_tid;
+        const u8 child_is_vt = java_vt_translate_tid(&child);

         if (parent.tid == child.tid) { ... return 0; }

         bpf_map_update_elem(&java_tasks, &child, &parent, BPF_ANY);

         trace_key_t t_key = {.p_key = parent, .extra_id = extra_runtime_id_with_task_id(parent_id)};
         tp_info_pid_t *server_tp = find_parent_java_trace(&t_key, NULL);

-        if (server_tp && server_tp->valid) {
-            obi_ctx__set(id, &server_tp->tp);
-        } else {
-            obi_ctx__del(id);
+        if (!child_is_vt) {
+            if (server_tp && server_tp->valid) {
+                obi_ctx__set(id, &server_tp->tp);
+            } else {
+                obi_ctx__del(id);
+            }
         }
```

**子のキーの読み替え(+1 行)**

- `task_tid(&child)` で取れるのは今の OS スレッド、つまり仮想スレッド上なら carrier の tid
- `run()` / `call()` が始まった時点で子の仮想スレッドは mount 済みなので、`java_vt_threads[carrier]` が引ける。
  `java_vt_translate_tid()` が `child.tid` を合成 ID に書き換え、1 を返す
- これで `java_tasks` のキーが carrier の tid ではなく仮想スレッドの合成 ID になる。#2261 が避けたかった「carrier の tid に古い親が残る」ことは起きない
- platform スレッドでは `java_vt_threads` に何もないので、読み替えは起きず、従来どおり

親の側(`parent`)は読み替えない。エージェントが `taskThreadId()` で、渡し元が仮想スレッドなら最初から合成 ID を送ってくるため。
`tid_from_pid_tgid(parent_id)` は下位 32 ビットを取り出すだけなので、合成 ID(`0x80000000 | …`)はそのまま `parent.tid` に入る。

**`obi_ctx__set` / `obi_ctx__del` を仮想スレッドのとき飛ばす(+2 行、インデント変更)**

`obi_ctx__set(id, …)` の `id` は `bpf_get_current_pid_tgid()`、つまり carrier の pid_tgid。
仮想スレッドのときにここへ書くと、仮想スレッドが unmount したあと、同じ carrier で次に動く処理がこのトレースを引き継いでしまう。
`java_vt_mounted()` のコメント(`bpf/maps/java_vt_threads.h:51-55`)が、同じ理由で仮想スレッドのリクエストを `traces_ctx_v1` から外している。それに合わせた。

`obi_ctx__del` も飛ばしたのは、carrier の pid_tgid に別の処理のコンテキストが入っていた場合に、それを消さないため。

仮想スレッドの子は `traces_ctx_v1` を使わなくても、client スパンを作るときに
`trace_key_from_pid_tid()` → 合成 ID → `find_parent_java_trace()` → `java_tasks` の順で親を見つけられる。

**`extra_runtime_id_with_task_id(parent_id)` への影響(ISSUE-DRAFT 4 節で「読んでいない」としていた点)**

`bpf/common/runtime.h:11-15` を読んだ。`active_unix_socks` マップを `parent_id` の 64 ビット値で引き、なければ 0 を返すだけ。
エージェントが送る `parent_id` は修正前から pid_tgid ではなく tid(上位 32 ビットが 0)なので、修正前後とも通常は 0 になると読める。
合成 ID になっても、この関数の結果は変わらないと考えている(ソースを読んだうえでの推測。実行時の値は見ていない)。

### 4-6. `ThreadInfoTest.java`(新規、64 行)

ファイル: `pkg/internal/java/agent/src/test/java/io/opentelemetry/obi/java/ebpf/ThreadInfoTest.java`

| テスト | 確かめること |
| --- | --- |
| `taskThreadIdOnVirtualThreadIsSyntheticVirtualThreadId` | 仮想スレッド上の `taskThreadId()` が `0x80000000L \| (getId() & 0x7fffffffL)` になる |
| `userTaskOnVirtualThreadIsTracked` | 仮想スレッド上でも、ユーザーのタスク(普通のラムダ)は `skipTask` が false |
| `loomInternalTaskIsSkipped` | Loom 内部のオブジェクト(`java.lang.VirtualThread` のインスタンス)は `skipTask` が true |

- テストのソースも Java 8 互換でコンパイルされるので、`Thread.startVirtualThread` はリフレクションで呼ぶ。JDK 21 未満では `assumeTrue(false)` でスキップする
- TDD で書いた。U1 は未実装のコンパイルエラー → `return 0L` の仮実装で `expected: <2147483679> but was: <0>` → 実装して成功。
  U2 は `skipTask` を旧判定のまま仮実装して `expected: <false> but was: <true>` → 実装して成功
  (経緯は [`2026-12-10-worklog.md`](2026-12-10-worklog.md) 6-3 節)
- eBPF 側(4-5)はユニットテストを手元で回せないので、E2E(8 節)で確かめた

---

## 5. 修正後の流れ(ケース別)

例: リクエストを処理する仮想スレッド VT1(ID 31)が、2 つの `Callable` を executor に渡す。

### 5-1. virtual → platform プール(`fixed-pool`)

1. VT1 上の `submit(Callable)`: `skipTask` は false → `trackTask(0x8000001F, task)`
2. プールのスレッド P(tid 812)で `call()`: `parentId = 0x8000001F`、`taskThreadId() = 812` → `ioctl(THREAD, 0x8000001F)`
3. eBPF: 子 = 812(P は platform なので読み替えなし)→ `java_tasks[812] = 0x8000001F`。`child_is_vt = 0` なので従来どおり `obi_ctx__set`
4. P で client スパン: `server_traces[812]` はない → `java_tasks[812] = 0x8000001F` → `server_traces[0x8000001F]` に VT1 のサーバートレースがある → 繋がる

### 5-2. virtual → virtual(Spring 既定の `SimpleAsyncTaskExecutor`、`newVirtualThreadPerTaskExecutor`)

1. VT1 上の `submit`: 5-1 と同じく `trackTask(0x8000001F, task)`
2. 子の仮想スレッド VT2(ID 40)が carrier C(tid 900)に載って `call()`: `taskThreadId() = 0x80000028` → `ioctl(THREAD, 0x8000001F)`
3. eBPF: 子 = 900 → `java_vt_threads[900] = 40` で読み替えて `0x80000028` → `java_tasks[0x80000028] = 0x8000001F`。`child_is_vt = 1` なので `traces_ctx_v1` には触らない
4. VT2 が別の carrier に載り換えてから client スパンを作っても、`trace_key_from_pid_tid()` が合成 ID `0x80000028` を返すので、同じ `java_tasks` のエントリから VT1 に辿れる

carrier の載せ替えは curl で 26〜28/30、k6 で 97.5% のリクエストで起きていたが、それでも繋がった(8 節)。

### 5-3. platform → platform、platform → virtual

渡し元が platform なら `taskThreadId()` は従来の `currentTid()` を返すので、記録する値は修正前と同じ。
渡し先が platform なら eBPF の読み替えも起きない。platform → platform の動作は変わらない。

platform → virtual(platform スレッドのリクエストから仮想スレッドの executor に渡す)は、
修正前は ② が飛ばされていたが、修正後は送られる。今回の計測の構成には含まれていない(未確認)。

---

## 6. 変えていないもの

| もの | 理由 |
| --- | --- |
| `loomTask(task)` による除外 | #2261 が防ぎたかった `runContinuation` の投げ直しはこれで外れる。残さないと、platform スレッドから投げ直される Loom 内部のタスクが carrier の tid に古い親を書く |
| `ThreadInfo.sendTaskParentThreadContext()` | 定義は残した。呼び出し元は `JdkHttpClientTask.run()`(`instrumentations/data/JdkHttpClientTask.java:25`)だけになった。JDK の `HttpClient` の経路は今回の検証アプリ(Apache HttpClient 5 classic)で通らないので、触らなかった |
| `VirtualThreadInst`(mount / unmount のフック) | そのまま使う。4-5 の読み替えは、これが書く `java_vt_threads` に依存している |
| `find_parent_java_trace` などの探索側 | キーが合成 ID になっても、マップを引く処理は同じなので変更不要 |
| 新しいコードコメント | 足していない。OBI に出すなら、OBI の書き方に合わせて足すかを決める |

---

## 7. 気になる点・未確認のこと

1. **`java_tasks` の入れ替わり。** 仮想スレッドは処理ごとに作るので、合成 ID のエントリが次々に増える。`java_tasks` は `MAX_CONCURRENT_REQUESTS` 件の LRU(`bpf/maps/java_tasks.h`)なので溢れはしないが、高負荷で必要なエントリが追い出されるかは測っていない
2. **合成 ID の衝突。** 下位 31 ビットしか使わないので、1 つの JVM で 2^31 個の仮想スレッドを作ると同じ ID が再び出る。`java_vt_threads.h:39-41` のコメントと同じ制約で、今回のパッチで新しく増えたものではない
3. **platform → virtual の受け渡し**(5-3)は計測していない
4. **timed-park のタイムアウト用ラムダ**(4-4)が追跡されるようになったかもしれない。害はないと考えているが確かめていない
5. **直列 + k6 での混入が 1 件。** 修正版で 4,750 本中 1 本、別リクエストのスパンが混ざったトレースが出た。公式イメージでも同じ条件で 4,800 件中 4 件崩れていた(FINDINGS B-2c)ので、修正のせいかは判断できない。複数回測って比べる必要がある
6. **素の Linux と OBI の main** では試していない。macOS + Docker Desktop(linuxkit 7.0.14)だけ
7. OBI の統合テスト(`internal/test/integration/java_vthreads_test.go`)に、executor をまたぐケースを足していない。PR にするなら要る

---

## 8. 検証結果の要約

詳細は [`OBI-ISSUE-DRAFT.md`](OBI-ISSUE-DRAFT.md) 8 節と、生データ `results/mac/vtfix/`。

**ユニットテスト**: エージェントの既存テストは修正前 164 件、修正後 167 件(4-6 の 3 件を追加)ですべて成功。

**E2E(curl、30 件を直列)**: 期待どおりの形(1 リクエスト = 1 トレース = 10 スパン)になった数

| 構成 | 未修正(自前ビルド) | 修正版 |
| --- | ---: | ---: |
| VT=OFF + 直列 / 並列(platform プール)/ 並列(platform-per-task) | — | 30/30 |
| VT=ON + 直列 | — | 30/30 |
| VT=ON + 並列(`fixed-pool`) | 0/30 | **30/30** |
| VT=ON + 並列(Spring 既定) | 0/30 | **30/30** |
| VT=ON + 並列(`newVirtualThreadPerTaskExecutor`) | 0/30 | **30/30** |

**負荷(k6、50 VU、20 秒)**: 計測から 15 分以上たって数え直した値

| 構成 | 未修正 | 修正版 |
| --- | ---: | ---: |
| VT=ON + 並列 | 0 / 13,589 本(断片 66.6%) | **4,801 / 4,801**(混入 0) |
| VT=ON + 直列 | 3,776 / 3,776 | 4,748 / 4,750(混入 1。7 の 5) |

---

## 9. 再現手順

```sh
# 1. Beyla v3.46.0 と同梱の OBI を取得
git clone --depth 1 --branch v3.46.0 https://github.com/grafana/beyla.git
cd beyla
git submodule update --init --depth 1 .obi-src

# 2. パッチを当てる
cd .obi-src
git switch -c vt-executor-handoff
git apply /path/to/beyla-kotlin/patches/obi-vt-executor-handoff.patch

# 3. エージェントのユニットテスト(.obi-src/pkg/internal/java で)
cd pkg/internal/java
docker run --rm -v "$PWD":/build -v obi-gradle-cache:/home/gradle/.gradle -w /build \
  gradle:9.9.1-jdk21-noble \
  gradle :agent:test -x buildNativeLib-amd64 -x buildNativeLib-aarch64 -x spotlessJava -x spotlessCheck --no-daemon

# 4. Beyla のイメージをビルド(beyla/ の直下で。公式の Dockerfile のまま)
cd ../../../..
docker buildx build --load -t grafana/beyla:local-vtfix .

# 5. このリポジトリで計測
BEYLA_VERSION=local-vtfix scripts/matrix.sh ...
```

`compose.yaml` の Beyla は `image: grafana/beyla:${BEYLA_VERSION}` なので、`BEYLA_VERSION` で切り替わる。
`matrix.sh` の引数は [`RUNBOOK.md`](RUNBOOK.md) を参照。
