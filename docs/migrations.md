# Zero-Downtime Database Migrations (Startup-Migration Constraint)

> **Key constraint:** The real application is a **black box** that runs database migrations on **startup**, and some migrations are **not backward-compatible**. We **cannot rewrite** the application to stop running migrations on boot or change its migration library. All safety comes from **release sequencing, CI checks, backups, and operational controls**.

## Why Canary + Non-Backward-Compatible Migrations Conflict

During an Argo Rollouts canary (`5% → 20% → 50% → 100%`), **old pods (`vN`) and new pods (`vN+1`) share the exact same PostgreSQL database**:

- If `vN+1` runs an **expand** migration (adds nullable `full_name`), `vN` keeps reading `customer_name` safely → **zero errors**, and rollback `vN+1 → vN` **works**.
- If `vN+1` runs a **contract** migration (drops `customer_name`), `vN` immediately fails with **`column "customer_name" does not exist` (HTTP 500)** — AND automatic rollback to `vN` **cannot fix it**, because the column is already gone!

## Required Expand-and-Contract Release Sequence

Split every breaking schema change across separate releases:

1. **Pre-deploy backup (automated control):** take an RDS snapshot / `pg_dump` before any migration (`scripts/pre-deploy-backup.ps1`).
2. **Release A — Expand:** add new nullable column (`v2_expand/002_expand_add_full_name.sql`). Deploy app `v2` (writes both columns, reads `COALESCE(full_name, customer_name)`). Safe for canary and rollback.
3. **Backfill (out-of-band batch):** populate `full_name = customer_name WHERE full_name IS NULL` in small batches so table locks stay short.
4. **Validate:** confirm `SELECT COUNT(*) FROM orders_demo WHERE full_name IS NULL` equals **`0`**.
5. **Release B — Switch readers/writers:** deploy app `v3` reading/writing only `full_name` (still leaving `customer_name` untouched until 100% of old `v1`/`v2` pods are gone).
6. **Release C — Contract:** only after zero old pods remain, run `v3_contract/003_contract_drop_customer_name.sql` (`SET NOT NULL`, `DROP COLUMN customer_name`). Do **not** run automatic canary rollback across this boundary; recover via **forward-fix** or **restore from pre-deploy backup**.

## Tooling Enforcement vs. Process Controls

| Control | Enforced By | What It Prevents | Status |
| --- | --- | --- | --- |
| Static SQL scan for `DROP COLUMN`, `RENAME COLUMN`, `DROP TABLE`, `ALTER TYPE`, `SET NOT NULL` | **Tooling** (`scripts/check-migration-compat.ps1`, CI gate) | Blocks accidental breaking SQL from entering an automated canary | **Run locally** |
| Pre-deploy backup (`pg_dump` locally / RDS snapshot on AWS) | **Tooling** (`scripts/pre-deploy-backup.ps1`) | Ensures a clean restore point exists before DDL runs | **Run locally** |
| `startupProbe` generous timeout (`60s`) | **Tooling** (`api-rollout.yaml`) | Stops kubelet from killing a pod mid-migration | **Run locally** |
| Postgres advisory lock during boot migrations | **App assumption / Demo stub** (`pg_advisory_lock(424242)`) | Prevents concurrent pod startups from racing on DDL | **Run locally (stub)** / **Process check (black-box app)** |
| Splitting PRs across Expand → Backfill → Validate → Contract | **Process** (PR review + release checklist) | Ensures old pods never see dropped columns | **Documented only** |
| Forward-fix vs. backup-restore decision on contract failure | **Process** (`monitoring/runbooks/failed-migration.md`) | Avoids blind rollback loops that worsen outages | **Run locally (demo)** |

## Live Evidence Collected (Test Stub on Local `kind`)

All raw, unedited logs are saved under `evidence/`:
- `evidence/06-migrations-expand-canary.txt` (**Run locally**): `v1` + `v2_expand` sharing one DB under `10 RPS` `k6` load — **`201/201` (`0.00%` failed, `p95 = 25.98 ms`)**.
- `evidence/06-migrations-breaking-contract.txt` (**Run locally**): `v3_contract` dropping `customer_name` while `v1` still runs — **`78/151` (`51.65%` HTTP 500s: `column "customer_name" does not exist`)**.
- `evidence/06-migrations-safe-sequence.txt` (**Run locally**): full Expand → Backfill → Validate (`0` NULLs) → Switch app → Contract sequence — **`101/101` (`0.00%` failed, `p95 = 27.02 ms`)**.
- `evidence/06-migrations-rollback.txt` (**Run locally**): `v3 → v1` rollback after contract (**fails** with HTTP 500), **forward-fix** (`v3` → `200 OK`), and **restore from pre-contract `pg_dump`** into disposable DB (`customer_name` returns intact).
- `evidence/06-migrations-expand-rollback-proof.txt` (**Run locally**): clean `v2 → v1` rollback after expand (**works** with `200 OK` while nullable `full_name` remains). *(Earlier combined Part 2 race kept unedited in `evidence/06-migrations-rollback.txt`.)*
- `evidence/06-migrations-controls.txt` (**Run locally**): `check-migration-compat.ps1` passing `v1`/`v2_expand` (`exit=0`) and blocking `v3_contract` (`exit=1`).
