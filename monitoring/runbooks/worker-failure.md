# Runbook: Worker Failure (`WorkerJobFailuresHigh`)

## Symptoms
- `worker_jobs_failed_total` rate rises above `0.1/s` for 3 minutes.
- Worker pods show restarts, `OOMKilled`, or repeated `job failed:` log lines.

## Immediate Checks
```bash
kubectl get pods -n <namespace> -l app.kubernetes.io/component=worker
kubectl describe pod -n <namespace> -l app.kubernetes.io/component=worker | tail -n 30
kubectl logs -n <namespace> -l app.kubernetes.io/component=worker --tail=50
```

## Investigation
1. Check `Last State: OOMKilled` → worker memory limit too low for job payload.
2. Check connectivity to Redis (`6379`) and PgBouncer (`6432`) / RDS (`5432`).
3. Determine whether failures started right after a rollout (check image version and schema compatibility).
4. Note: Redis list `BRPOP` provides **no automatic visibility-timeout retry** if a pod is hard-killed (`SIGKILL`/`OOMKilled`). Check `terminationGracePeriodSeconds: 90` (> 60 s max job time).

## Remediation
1. **Bad worker release:** `kubectl rollout undo deployment/app-worker -n <namespace>`.
2. **OOMKilled:** increase worker memory request/limit and redeploy.
3. **Downstream DB/Redis outage:** restore connectivity; pause scale-down so queue drains cleanly once upstream recovers.

## Verification
- `worker_jobs_failed_total` flattens to `0` increase over 10 minutes.
- All worker pods `1/1 Running` with `0` new restarts and queue draining normally.
