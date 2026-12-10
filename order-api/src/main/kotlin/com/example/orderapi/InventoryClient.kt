package com.example.orderapi

import org.springframework.http.HttpStatus
import org.springframework.stereotype.Component
import org.springframework.web.client.RestClient
import org.springframework.web.client.RestClientResponseException
import org.springframework.web.server.ResponseStatusException

@Component
class InventoryClient(private val inventoryRestClient: RestClient) {

    fun stock(sku: String): StockResponse = call { 
        inventoryRestClient.get().uri("/stock/{sku}", sku).retrieve().body(StockResponse::class.java)!!
    }

    fun price(sku: String): PriceResponse = call {
        inventoryRestClient.get().uri("/price/{sku}", sku).retrieve().body(PriceResponse::class.java)!!
    }

    /**
     * inventory 側のエラーを order 側のステータスに写す。
     * 404 はそのまま 404、それ以外の失敗は 502 にする。
     * README 6 手順 4 で Grafana の Errors を動かすときに、
     * order / inventory の両方でエラー率が立つようにしておく。
     */
    private fun <T> call(block: () -> T): T =
        try {
            block()
        } catch (e: RestClientResponseException) {
            val status = HttpStatus.resolve(e.statusCode.value())
            if (status == HttpStatus.NOT_FOUND) {
                throw ResponseStatusException(HttpStatus.NOT_FOUND, "inventory: not found")
            }
            throw ResponseStatusException(HttpStatus.BAD_GATEWAY, "inventory: ${e.statusCode}")
        }
}
