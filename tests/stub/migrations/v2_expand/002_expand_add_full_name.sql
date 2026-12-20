-- Migration v2 (EXPAND): Backward-compatible additive change.
-- Adds nullable column `full_name` without touching `customer_name`.
-- Old (v1) and new (v2) pods can safely share the database at the same time.
ALTER TABLE orders_demo
    ADD COLUMN IF NOT EXISTS full_name TEXT;
