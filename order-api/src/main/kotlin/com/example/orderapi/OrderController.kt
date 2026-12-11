package com.example.orderapi

import org.springframework.http.HttpStatus
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestHeader
import org.springframework.web.bind.annotation.ResponseStatus
import org.springframework.web.bind.annotation.RestController
import org.springframework.web.server.ResponseStatusException
import java.util.UUID

@RestController
class OrderController(private val service: OrderService, private val props: AppProperties) {

    /**
     * README 5 のエンドポイント表:
     * inventory の /stock/{sku} と /price/{sku} を並列に呼び、結果を INSERT。
     * 1 トレースに order(server) → inventory ×2(client+server) → SQL が並ぶはず。
     */
    @PostMapping("/orders")
    @ResponseStatus(HttpStatus.CREATED)
    fun create(
        @RequestBody request: CreateOrderRequest,
        @RequestHeader("X-Calls", required = false) calls: String?,
    ): OrderResponse =
        try {
            val parallel = when (calls) {
                "par" -> true
                "seq" -> false
                else -> props.parallelCalls
            }
            service.create(request, parallel)
        } catch (e: IllegalArgumentException) {
            throw ResponseStatusException(HttpStatus.CONFLICT, e.message)
        }

    /** README 5 のエンドポイント表: SELECT のみの単純な比較用。 */
    @GetMapping("/orders/{id}")
    fun get(@PathVariable id: UUID): OrderResponse =
        service.get(id) ?: throw ResponseStatusException(HttpStatus.NOT_FOUND, "unknown order: $id")

    /**
     * 手動確認用。compose の healthcheck には使わない。
     * healthcheck で HTTP を叩くと、その分だけ Beyla のスパンが増えて
     * README 6 手順 3 の「親を失ったスパンの割合」が汚れるため。
     */
    @GetMapping("/healthz")
    fun healthz(): Map<String, Any> = mapOf(
        "status" to "UP",
        "virtualThreads" to Thread.currentThread().isVirtual,
        "parallelCalls" to props.parallelCalls,
    )
}
