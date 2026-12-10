package com.example.inventoryapi

import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository

/**
 * README 5 「アプリ側の決めごと」2: DB は JDBC(ブロッキング)。
 * リアクティブ系を使わないのは、1 リクエスト = 1 スレッドという前提を崩さないため。
 * 仮想スレッド ON のときは、この JDBC 呼び出しが unmount 点になる。
 */
@Repository
class InventoryRepository(private val jdbc: JdbcClient) {

    fun findStock(sku: String): StockResponse? =
        jdbc.sql("SELECT sku, quantity FROM stock WHERE sku = ?")
            .param(sku)
            .query { rs, _ -> StockResponse(rs.getString("sku"), rs.getInt("quantity")) }
            .optional()
            .orElse(null)

    fun findPrice(sku: String): PriceResponse? =
        jdbc.sql("SELECT sku, currency, amount FROM price WHERE sku = ?")
            .param(sku)
            .query { rs, _ ->
                PriceResponse(rs.getString("sku"), rs.getString("currency"), rs.getLong("amount"))
            }
            .optional()
            .orElse(null)
}
