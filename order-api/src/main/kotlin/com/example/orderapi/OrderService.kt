package com.example.orderapi

import org.slf4j.LoggerFactory
import org.springframework.beans.factory.annotation.Qualifier
import org.springframework.core.task.AsyncTaskExecutor
import org.springframework.stereotype.Service
import java.time.OffsetDateTime
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException

@Service
class OrderService(
    private val inventory: InventoryClient,
    private val repository: OrderRepository,
    private val props: AppProperties,
    /**
     * Spring Boot が用意するタスク実行用の Executor。
     * spring.threads.virtual.enabled=true のときは仮想スレッドの
     * SimpleAsyncTaskExecutor、false のときは ThreadPoolTaskExecutor になる。
     * つまりこの 1 本の切り替えで、並列呼び出し側のスレッドモデルも一緒に変わる。
     */
    @param:Qualifier("applicationTaskExecutor") applicationTaskExecutor: AsyncTaskExecutor,
) {
    private val log = LoggerFactory.getLogger(javaClass)
    private val executor = fetchExecutor(props, applicationTaskExecutor)

    fun create(request: CreateOrderRequest, parallel: Boolean = props.parallelCalls): OrderResponse {
        logThread("POST /orders", request.sku)
        val carriers = mutableListOf(currentCarrier())

        val (stock, price) =
            if (parallel) {
                fetchInParallel(request.sku)
            } else {
                val stock = inventory.stock(request.sku)
                carriers += currentCarrier()
                stock to inventory.price(request.sku)
            }
        carriers += currentCarrier()

        require(stock.quantity >= request.quantity) {
            "not enough stock for ${request.sku}: have ${stock.quantity}, want ${request.quantity}"
        }

        val order = OrderResponse(
            id = UUID.randomUUID(),
            sku = request.sku,
            quantity = request.quantity,
            currency = price.currency,
            unitAmount = price.amount,
            totalAmount = price.amount * request.quantity,
            createdAt = OffsetDateTime.now(),
        )
        repository.insert(order)
        carriers += currentCarrier()
        logCarriers(carriers, parallel)
        return order
    }

    fun get(id: UUID): OrderResponse? {
        logThread("GET /orders/{id}", id.toString())
        return repository.findById(id)
    }

    /** README 5 の設計どおり /stock と /price を並列に呼ぶ。 */
    private fun fetchInParallel(sku: String): Pair<StockResponse, PriceResponse> {
        val stockFuture = executor.submitCompletable<StockResponse> { inventory.stock(sku) }
        val priceFuture = executor.submitCompletable<PriceResponse> { inventory.price(sku) }
        return try {
            CompletableFuture.allOf(stockFuture, priceFuture).join()
            stockFuture.join() to priceFuture.join()
        } catch (e: CompletionException) {
            throw e.cause ?: e
        }
    }

    private fun currentCarrier(): String = Thread.currentThread().toString().substringAfter('@', "-")

    private fun logCarriers(carriers: List<String>, parallel: Boolean) {
        log.info(
            "carrier virtual={} calls={} switched={} path={}",
            Thread.currentThread().isVirtual,
            if (parallel) "par" else "seq",
            carriers.distinct().size > 1,
            carriers.joinToString(">"),
        )
    }

    private fun logThread(op: String, detail: String) {
        val t = Thread.currentThread()
        log.info("op={} detail={} thread={} virtual={}", op, detail, t.name.ifEmpty { "<unnamed>" }, t.isVirtual)
    }
}
