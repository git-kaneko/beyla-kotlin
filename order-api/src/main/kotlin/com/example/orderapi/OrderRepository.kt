package com.example.orderapi

import org.springframework.jdbc.core.simple.JdbcClient
import org.springframework.stereotype.Repository
import java.time.OffsetDateTime
import java.util.UUID

@Repository
class OrderRepository(private val jdbc: JdbcClient) {

    fun insert(order: OrderResponse) {
        jdbc.sql(
            """
            INSERT INTO orders (id, sku, quantity, currency, unit_amount, total_amount, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """.trimIndent(),
        )
            .params(
                order.id,
                order.sku,
                order.quantity,
                order.currency,
                order.unitAmount,
                order.totalAmount,
                order.createdAt,
            )
            .update()
    }

    fun findById(id: UUID): OrderResponse? =
        jdbc.sql(
            """
            SELECT id, sku, quantity, currency, unit_amount, total_amount, created_at
            FROM orders WHERE id = ?
            """.trimIndent(),
        )
            .param(id)
            .query { rs, _ ->
                OrderResponse(
                    id = rs.getObject("id", UUID::class.java),
                    sku = rs.getString("sku"),
                    quantity = rs.getInt("quantity"),
                    currency = rs.getString("currency"),
                    unitAmount = rs.getLong("unit_amount"),
                    totalAmount = rs.getLong("total_amount"),
                    createdAt = rs.getObject("created_at", OffsetDateTime::class.java),
                )
            }
            .optional()
            .orElse(null)
}
