# Runbook: Redis Queue Backlog (`RedisQueueBacklogHigh`, `RedisOldestJobAgeHigh`, `RedisMemoryHigh`)

## Symptoms
- Queue depth > 500 or oldest job age > 5 minutes.
- Redis memory utilization > 80%.
- Background jobs appear stuck or delayed to tenants.

## Immediate Checks
```bash
kubectl get scaledobject,hpa,deploy -n <namespace>
kubectl describe scaledobject app-worker -n <namespace>
kubectl exec -n <namespace> <redis-pod-or-cli> -- redis-cli LLEN jobs
kubectl exec -n <namespace> <redis-pod-or-cli> -- redis-cli INFO memory | head -n 15
```

## Investigation
1. Confirm KEDA `ScaledObject` shows `READY=True` and `ACTIVE=True` (cross-namespace DNS bug previously blocked KEDA when using short `redis:6379`).
2. Check if worker deployment hit `maxReplicaCount` (`84` in prod, `8` locally) or pods are `Pending` due to node exhaustion.
3. Inspect worker logs for poison-pill jobs, Redis timeouts, or DB connection errors.

## Remediation
1. If KEDA is healthy and workers are capped: temporarily raise `worker.keda.maxReplicaCount` (watch DB connection pool budget via PgBouncer).
2. If workers are `CrashLoopBackOff`: check `monitoring/runbooks/worker-failure.md`.
3. If Redis memory > 80%: pause non-critical enqueues, scale ElastiCache node type vertically, and verify evicted keys (`evicted_keys` in `INFO stats`) are `0`.

## Verification
- `LLEN jobs` trends downward steadily to baseline.
- Oldest job age `< 60 s` and Redis memory `< 70%`.
- Confirm zero lost jobs by comparing enqueue vs completion counters.
