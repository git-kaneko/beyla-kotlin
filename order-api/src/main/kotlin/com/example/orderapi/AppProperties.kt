package com.example.orderapi

import org.springframework.boot.context.properties.ConfigurationProperties

@ConfigurationProperties(prefix = "app")
data class AppProperties(
    /** inventory-api のベース URL。 */
    val inventoryBaseUrl: String = "http://localhost:8081",

    /**
     * README 5 の設計どおり /stock と /price を並列に呼ぶかどうか。
     *
     * true  = TaskExecutor にオフロードして並列に呼ぶ(README の設計)。
     * false = 同じリクエストスレッドで直列に呼ぶ。
     *
     * 分けてあるのは、並列にすると「スレッドをまたぐ」要因が 2 つ混ざるため:
     *   (a) 仮想スレッドが carrier を載せ替える(今回の検証対象)
     *   (b) リクエストスレッドから executor スレッドへ処理を渡す(executor の有無で発生)
     * (b) は仮想スレッド OFF でも起きるので、まず false で (a) だけを見て、
     * そのあと true にして (a)+(b) を見ると切り分けやすい。
     */
    val parallelCalls: Boolean = true,

    /** HTTP クライアントのタイムアウトとコネクションプール。 */
    val connectTimeoutMs: Long = 2000,
    val readTimeoutMs: Long = 10000,
    val maxConnections: Int = 200,

    /** /orders の並列呼び出しに使うワーカー数(仮想スレッド OFF のときのみ効く)。 */
    val workerPoolSize: Int = 64,

    val executorMode: ExecutorMode = ExecutorMode.SPRING_DEFAULT,
)

enum class ExecutorMode {
    SPRING_DEFAULT,
    JDK_VT_PER_TASK,
    PLATFORM_PER_TASK,
    FIXED_POOL,
}
