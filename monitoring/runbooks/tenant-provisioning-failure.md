# Runbook: Tenant Provisioning Failure

## Symptoms
- `scripts/provision-tenant.ps1` exits non-zero or exceeds the 30-minute SLA.
- Common causes: Terraform EU residency precondition rejection, missing secret/FQDN mismatch, Helm deploy timeout, or Prometheus missing `platform_io_tenant` series.

## Immediate Checks
```bash
# 1. Re-run EU residency policy check directly
terraform -chdir=tests/terraform/eu-residency plan -var="tenant_config_path=tenants/dedicated/<name>.yaml"
# 2. Check namespace, secrets, pods, and Helm status
helm status app-<tenant> -n tenant-<tenant>
kubectl get pods,events -n tenant-<tenant> --sort-by='.lastTimestamp'
```

## Investigation
1. **EU residency violation:** confirm ALL 6 region keys (`compute`, `database`, `redis`, `backups`, `logs`, `replica`) start with `eu-` when `data_residency: eu`. Do NOT bypass the precondition.
2. **Pod stuck `0/1` / `/readyz` 503:** verify DB/Redis secret uses full cluster DNS (`@pgbouncer.<ns>.svc.cluster.local:`) or the tenant's dedicated RDS/ElastiCache endpoint (caught during `beta-eu` onboarding).
3. **Missing Prometheus label:** verify `ServiceMonitor` exists in `tenant-<tenant>` and carries `podTargetLabels: [platform.io/tenant]`.

## Remediation
1. Fix the tenant YAML (`tenants/dedicated/<name>.yaml`) via reviewed PR — never patch manually in cluster.
2. If partially created and unrecoverable, uninstall cleanly (`helm uninstall app-<tenant> -n tenant-<tenant>` and remove empty namespace) before re-running.

## Verification
- `terraform plan` returns `compliant = true` (`exit=0`).
- `/readyz` returns `200 OK`, pods `1/1 Running`, and Prometheus returns metrics under `platform_io_tenant="<tenant>"`.
