# Runbook: Backup and Restore (Shared vs. Dedicated, EU-Only)

## Backup Design, Retention, RPO & RTO

| Tier | Backup Mechanism | Retention | RPO | Target RTO | Storage Region |
| --- | --- | --- | --- | --- | --- |
| **Shared (99.9%)** | RDS automated snapshots + WAL/PITR (5-min granularity) | 14 days | **<= 5 min** | **<= 30 min** | **EU only (`eu-central-1`)** — cross-region copy disabled |
| **Dedicated (99.95%)** | Per-tenant RDS automated snapshots + PITR + pre-migration manual snapshot | 30 days (recommended prod override) | **<= 5 min** | **<= 15 min** | **EU only (`eu-central-1` / optional `eu-west-1` replica for EU tenants)** |
| **Redis Queue** | ElastiCache daily snapshot (`snapshot_retention_limit = 7`) + Multi-AZ failover | 7 days | Best-effort (in-memory queue) | **< 2 min** (AZ failover) | **Same EU region only** |
| **Local `kind` (tested)** | `pg_dump` (`scripts/test-backup-restore.ps1`) | Per run (`evidence/`) | Manual snapshot | **Measured: `0.70–0.89 s`** (12 KB stub DB) | Local disk only |

> Real production RTO scales with database size (hundreds of GB takes 10–30+ min on RDS). Measure restore time quarterly on staging snapshots.

## Symptoms Requiring Restore
- Accidental `DROP`/`TRUNCATE`, corrupted data, or failed irreversible contract migration where forward-fix is not possible.

## Immediate Checks
```bash
# Identify latest clean snapshot or pre-deploy backup
aws rds describe-db-snapshots --db-instance-identifier platform-eu-postgres --region eu-central-1
# Local kind equivalent:
ls -la evidence/*backup*.sql
```

## Remediation (Always Restore Into a NEW / Disposable Database First)
1. **AWS RDS:** restore snapshot / PITR to a **new** instance (`aws rds restore-db-instance-to-point-in-time`) in the same EU region and isolated data subnets.
2. **Local `kind`:** run `scripts/test-backup-restore.ps1` (creates disposable `appdb_restore_test`, restores SQL with `ON_ERROR_STOP=1`).
3. Verify schema columns and row counts against expectations **before** switching traffic.
4. Update Secrets Manager `database_url` (or rotate connection string), restart/roll API and workers, and keep the damaged instance read-only for postmortem forensics.

## Verification
- Exact row counts match pre-incident expectations (verified locally: `34/34` `stub_job_results` and `3/3` marker rows in `evidence/04-backup-restore.txt`).
- `/readyz` returns `200 OK` and Prometheus shows normal error rate and latency.
- Drop disposable test database after verification.
