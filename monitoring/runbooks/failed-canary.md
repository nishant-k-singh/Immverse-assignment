# Runbook: Failed Canary Rollout (`CanaryRolloutAborted`, `SharedSloFastBurn`, `DedicatedSloFastBurn`)

## Symptoms
- Argo Rollouts `app-api` shows `phase=Degraded`, `abort=true`, canary weight reset to `0%`.
- `AnalysisRun` failed `error-rate` (> 2%) or `p95-latency-seconds` (>= 0.4 s).

## Immediate Checks
```bash
kubectl argo rollouts get rollout app-api -n <namespace> --no-color
kubectl get analysisrun -n <namespace> --sort-by='.metadata.creationTimestamp'
kubectl describe analysisrun <latest-failed-ar> -n <namespace> | tail -n 35
kubectl get ingress app-api-app-api-canary -n <namespace> -o jsonpath='{.metadata.annotations.nginx\.ingress\.kubernetes\.io/canary-weight}'
```

## Investigation
1. Verify canary weight is **`0`** (100% traffic on stable pods) — auto-abort should have already done this.
2. Check whether `error-rate` failed due to application bug (`500`s) or a breaking startup DB migration (see `monitoring/runbooks/failed-migration.md`).
3. Check logs of the aborted canary ReplicaSet (`kubectl logs -n <namespace> -l rollouts-pod-template-hash=<bad-hash> --tail=50`).

## Remediation
1. If schema was untouched or only **expanded**: undo cleanly (`kubectl argo rollouts undo app-api -n <namespace>`) and promote stable revision.
2. Freeze fleet rollout so subsequent dedicated rings do not receive the bad digest.
3. Revert the digest bump commit in Git so Argo CD does not re-trigger the failing rollout.

## Verification
- `rollout/app-api` is `Healthy`, `canary-weight=0`.
- Error rate `< 0.1%` (shared) / `< 0.05%` (dedicated) and `p95 < 400 ms`.
