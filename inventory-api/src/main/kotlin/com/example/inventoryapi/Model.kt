package com.example.inventoryapi

data class StockResponse(val sku: String, val quantity: Int)

data class PriceResponse(val sku: String, val currency: String, val amount: Long)
