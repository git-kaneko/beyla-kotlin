package com.example.inventoryapi

import org.slf4j.LoggerFactory
import org.springframework.http.HttpStatus
import org.springframework.http.ResponseEntity
import org.springframework.web.bind.annotation.GetMapping
import org.springframework.web.bind.annotation.PathVariable
import org.springframework.web.bind.annotation.RequestParam
import org.springframework.web.bind.annotation.RestController
import org.springframework.web.server.ResponseStatusException

@RestController
class InventoryController(private val repository: InventoryRepository) {

    private val log = LoggerFactory.getLogger(javaClass)

    @GetMapping("/stock/{sku}")
    fun stock(@PathVariable sku: String): StockResponse {
        logThread("stock", sku)
        return repository.findStock(sku)
            ?: throw ResponseStatusException(HttpStatus.NOT_FOUND, "unknown sku: $sku")
    }

    @GetMapping("/price/{sku}")
    fun price(@PathVariable sku: String): PriceResponse {
        logThread("price", sku)
        return repository.findPrice(sku)
            ?: throw ResponseStatusException(HttpStatus.NOT_FOUND, "unknown sku: $sku")
    }

    /**
     * README 6 手順 4 用。遅延とエラーを意図的に返して RED の Errors / Duration を動かす。
     * Thread.sleep は仮想スレッドでは unmount 点になるので、
     * 「待っている間に carrier が入れ替わる」状況を作るのにも使える。
     */
    @GetMapping("/chaos")
    fun chaos(
        @RequestParam(defaultValue = "0") delayMs: Long,
        @RequestParam(defaultValue = "200") status: Int,
    ): ResponseEntity<Map<String, Any>> {
        logThread("chaos", "delayMs=$delayMs status=$status")
        if (delayMs > 0) Thread.sleep(delayMs)
        return ResponseEntity.status(status).body(
            mapOf("delayMs" to delayMs, "status" to status, "thread" to Thread.currentThread().toString()),
        )
    }

    /**
     * 手動確認用。compose の healthcheck には使わない。
     * healthcheck で HTTP を叩くと、その分だけ Beyla のスパンが増えて
     * README 6 手順 3 の「親を失ったスパンの割合」が汚れるため。
     */
    @GetMapping("/healthz")
    fun healthz(): Map<String, Any> = mapOf(
        "status" to "UP",
        "virtualThreads" to Thread.currentThread().isVirtual,
    )

    /** 仮想スレッドが実際に有効かを目視で確かめるための出力。 */
    private fun logThread(op: String, detail: String) {
        val t = Thread.currentThread()
        log.info("op={} detail={} thread={} virtual={}", op, detail, t.name.ifEmpty { "<unnamed>" }, t.isVirtual)
    }
}
