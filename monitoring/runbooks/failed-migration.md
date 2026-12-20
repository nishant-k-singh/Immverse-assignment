# Runbook: Failed Database Migration

## Symptoms
- Argo Rollouts canary aborted or pods stuck in `CrashLoopBackOff` / `startupProbe` failures during deployment.
- Prometheus alert `ApiHigh5xxRate` fires on old (`vN`) or new (`vN+1`) pods with PostgreSQL errors such as `column "<col>" does not exist`, `lock timeout`, or `relation already exists`.
- Application logs show `startup migration failed: ...`.

## Immediate Checks
```bash
# 1. Stop rollout traffic progression immediately
kubectl argo rollouts abort app-api -n <namespace>

# 2. Check migration state and pod logs
kubectl logs -n <namespace> -l app.kubernetes.io/component=api --tail=50
kubectl exec -n <namespace> postgres-0 -- psql -U appuser -d appdb \
  -c "SELECT filename, applied_by, applied_at FROM schema_migrations_demo ORDER BY applied_at DESC LIMIT 10;"

# 3. Check for blocking locks or long-running queries in PostgreSQL
kubectl exec -n <namespace> postgres-0 -- psql -U appuser -d appdb \
  -c "SELECT pid, state, query_start, query FROM pg_stat_activity WHERE state != 'idle';"
```

## Decision Tree (Do NOT Assume App Rollback Always Works)
1. **Migration failed before modifying schema** (e.g., syntax error, lock timeout, rolled-back transaction):
   - Safe to undo app rollout (`kubectl argo rollouts undo app-api -n <namespace>`).
2. **Expand migration succeeded** (added nullable column/table, old columns untouched):
   - App rollback (`vN+1 -> vN`) **is safe** because `vN` ignores the new nullable column.
3. **Contract migration succeeded** (dropped/renamed column, added `NOT NULL` without default):
   - App rollback to `vN` **will fail** with HTTP 500s (`column does not exist`).
   - **Option A — Forward-fix (preferred if data is intact):** patch and roll forward to `vN+2` (or re-deploy `vN+1` with bug fixed).
   - **Option B — Restore from pre-deploy snapshot/backup (last resort, causes write loss since backup time):** spin up a restored RDS instance from the pre-deploy snapshot (or PITR) / local `pg_dump`, verify row counts, repoint app connection string, and deploy `vN`.

## Verification
- Confirm `/readyz` returns `200 OK` and all pods are `1/1 Running` with `0` new restarts.
- Confirm Prometheus 5xx error rate returns below `0.1%` and `p95 < 400 ms` for at least 10 minutes.
- Record root cause, actual downtime/data loss window, and add a check to `scripts/check-migration-compat.ps1` if a new destructive SQL pattern slipped through.
