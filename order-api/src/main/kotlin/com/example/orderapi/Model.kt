package com.example.orderapi

import java.time.OffsetDateTime
import java.util.UUID

data class CreateOrderRequest(val sku: String, val quantity: Int = 1)

data class OrderResponse(
    val id: UUID,
    val sku: String,
    val quantity: Int,
    val currency: String,
    val unitAmount: Long,
    val totalAmount: Long,
    val createdAt: OffsetDateTime,
)

data class StockResponse(val sku: String, val quantity: Int)

data class PriceResponse(val sku: String, val currency: String, val amount: Long)
