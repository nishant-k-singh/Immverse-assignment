-- Migration v3 (CONTRACT): BREAKING / non-backward-compatible change!
-- Backfills remaining NULLs, enforces NOT NULL, and DROPS `customer_name`.
-- Any running v1 pod querying `customer_name` immediately fails with HTTP 500.
-- Safe ONLY after all v1 pods are gone and all active traffic uses `full_name`.
UPDATE orders_demo SET full_name = customer_name WHERE full_name IS NULL;
ALTER TABLE orders_demo ALTER COLUMN full_name SET NOT NULL;
ALTER TABLE orders_demo DROP COLUMN IF EXISTS customer_name;
