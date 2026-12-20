# Runbook: Database Connection Exhaustion (`PostgresConnectionsHigh`)

## Symptoms
- PostgreSQL connections > 80% of `max_connections`.
- API or worker logs show `remaining connection slots are reserved`, `too many clients already`, or PgBouncer client wait timeouts.
- Readiness probe `/readyz` returns `503`.

## Immediate Checks
```bash
# Check active connections by state/application
kubectl exec -n <namespace> postgres-0 -- psql -U appuser -d appdb -c \
  "SELECT state, application_name, COUNT(*) FROM pg_stat_activity GROUP BY 1,2 ORDER BY 3 DESC;"
# Check PgBouncer pool stats (prod/local where admin console is enabled)
kubectl logs -n <namespace> -l app.kubernetes.io/name=pgbouncer --tail=30
```

## Investigation
1. Check whether API/worker pods bypassed PgBouncer and connected directly to PostgreSQL port `5432`.
2. Check for `idle in transaction` sessions holding connections open indefinitely.
3. Check for `prepared statement already exists` errors under PgBouncer `transaction` pooling (clients must set `prepare_threshold=None`, as caught in `evidence/01-deploy-under-load-attempt1.txt`).

## Remediation
1. Ensure `DATABASE_URL` points to PgBouncer (`:6432`) and never raw RDS (`:5432`).
2. Terminate stale `idle in transaction` backends older than 5 min (after confirming no migration is active).
3. Cap pod concurrency or temporarily reduce `worker.keda.maxReplicaCount` while increasing PgBouncer `DEFAULT_POOL_SIZE` (keeping total backends safely below RDS `max_connections`).

## Verification
- Backend connections remain `< 60%` of `max_connections`.
- `/readyz` returns `200 OK` across all pods with zero pool timeout errors.
