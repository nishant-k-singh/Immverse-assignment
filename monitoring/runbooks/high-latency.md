# Runbook: High API Latency (`ApiHighP95Latency`)

## Symptoms
- Prometheus alert `ApiHighP95Latency` fires (`p95 > 0.4 s` for 3 min).
- Users report slow responses; Argo Rollouts canary AnalysisRuns may abort if latency crosses `400 ms` on new pods.

## Immediate Checks
```bash
# Check pods, HPA scaling status, and CPU/RAM
kubectl get hpa,rollout,pods -n <namespace>
kubectl top pod -n <namespace>
# Confirm whether slowdown is isolated to canary pods or all pods
curl -s "http://<prometheus>:9090/api/v1/query?query=histogram_quantile(0.95,sum%20by%20(le,rollouts_pod_template_hash)(rate(http_request_duration_seconds_bucket[2m])))"
```

## Investigation
1. If **only canary pods** are slow: check recent release diff, DB query plans, or missing indexes.
2. If **all pods** are slow: check HPA max-replica ceiling (`cpu` vs `maxReplicas`), node scheduling pressure (`Pending` pods), PgBouncer queue wait (`SHOW POOLS;`), or RDS CPU/IOPS.
3. Verify external latency isn't an ingress reload/CPU bottleneck (locally, `ingress-nginx` restarts caused probe timeouts under 4-CPU saturation; see `evidence/01-02-failure-diagnosis-rootcause.txt`).

## Remediation
1. **Canary isolated:** abort rollout (`kubectl argo rollouts abort app-api -n <namespace>`).
2. **Traffic spike at HPA max:** raise `api.hpa.maxReplicas` temporarily and ensure nodes have headroom.
3. **Database slowness:** check long-running queries in `pg_stat_activity`, terminate stuck queries if safe, or scale RDS read/instance class.

## Verification
- `p95` stays `< 0.4 s` for 10 consecutive minutes.
- Error rate `< 0.1%` (shared) / `< 0.05%` (dedicated).
