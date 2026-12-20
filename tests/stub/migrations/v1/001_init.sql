-- Migration v1: Initial schema for zero-downtime migration demo.
CREATE TABLE IF NOT EXISTS orders_demo (
    id SERIAL PRIMARY KEY,
    customer_name TEXT NOT NULL,
    amount_cents INTEGER NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO orders_demo (customer_name, amount_cents)
SELECT v.name, v.amount
FROM (VALUES ('Alice', 1500), ('Bob', 2900), ('Carol', 4200)) AS v(name, amount)
WHERE NOT EXISTS (SELECT 1 FROM orders_demo LIMIT 1);
