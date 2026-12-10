-- 検証用の最小スキーマ。
-- inventory-api が読む 2 テーブルと、order-api が書く 1 テーブル。

CREATE TABLE stock (
    sku      TEXT PRIMARY KEY,
    quantity INT NOT NULL
);

CREATE TABLE price (
    sku      TEXT PRIMARY KEY,
    currency TEXT NOT NULL,
    amount   BIGINT NOT NULL
);

CREATE TABLE orders (
    id           UUID PRIMARY KEY,
    sku          TEXT NOT NULL,
    quantity     INT NOT NULL,
    currency     TEXT NOT NULL,
    unit_amount  BIGINT NOT NULL,
    total_amount BIGINT NOT NULL,
    created_at   TIMESTAMPTZ NOT NULL
);

CREATE INDEX orders_created_at_idx ON orders (created_at);

-- 負荷テストで在庫切れにならないように多めに積んでおく。
INSERT INTO stock (sku, quantity) VALUES
    ('SKU-001', 1000000),
    ('SKU-002', 1000000),
    ('SKU-003', 1000000);

INSERT INTO price (sku, currency, amount) VALUES
    ('SKU-001', 'JPY', 1200),
    ('SKU-002', 'JPY',  980),
    ('SKU-003', 'JPY', 25000);
