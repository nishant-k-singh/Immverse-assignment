# Engineering Decisions (ADRs)

These are the ten main decisions behind the platform. I kept each one short: context, choice, why I picked it, what I rejected, trade-offs, and day-to-day impact.

## ADR-01: Managed EKS vs self-managed Kubernetes
- Context: I need a reliable Kubernetes control plane for `99.9%` shared and `99.95%` dedicated SLOs without spending weeks maintaining it.
- Choice: Amazon EKS (`infrastructure/modules/kubernetes/`). Status: Validated only.
- Why: AWS runs etcd, 3-AZ API server HA, patching, and OIDC/IRSA.
- Rejected: self-managed `kubeadm` or kops on EC2. Too much toil around etcd backups, upgrades, and security patching.
- Trade-offs: about `$73/mo` control-plane fee and AWS coupling in exchange for low maintenance.
- Operational impact: I only own worker nodes, addons, and Kubernetes minor upgrades.

## ADR-02: Managed RDS PostgreSQL vs self-managed PostgreSQL
- Context: I need Multi-AZ failover, PITR backups, KMS encryption, and strict EU residency.
- Choice: Amazon RDS PostgreSQL Multi-AZ (`infrastructure/modules/data/`). Status: Validated only.
- Why: synchronous standby, automated backups, 5-min PITR, and `manage_master_user_password = true` come out of the box.
- Rejected: Postgres StatefulSet on EBS for production (manual failover, WAL archiving, backup checks, and upgrade risk). I still used an in-cluster StatefulSet on local `kind` only so I could test for free.
- Trade-offs: higher monthly cost and less superuser access for lower on-call risk.
- Operational impact: I still need PgBouncer for connection limits and regular restore tests.

## ADR-03: Managed ElastiCache Redis vs self-managed Redis
- Context: Redis backs a queue of `20,000 jobs/hr` and needs automatic failover and TLS in transit.
- Choice: Amazon ElastiCache Redis Multi-AZ replication group (`infrastructure/modules/data/`). Status: Validated only.
- Why: automatic primary failover, TLS, KMS encryption, and daily snapshots without babysitting Sentinel or Cluster quorums.
- Rejected: self-managed Redis StatefulSet on Kubernetes (split-brain and patching overhead).
- Trade-offs: managed monthly cost vs simpler operations.
- Operational impact: Redis list `BRPOP` still drops an in-flight job on a hard kill (`OOMKilled`), so the app team should use reliable queues or idempotent retries.

## ADR-04: Canary releases for the API (Argo Rollouts)
- Context: the API needs `p95 < 400 ms` and tight availability targets.
- Choice: Argo Rollouts canary (`5 -> 20 -> 50 -> 100%`) gated by Prometheus `AnalysisTemplate` (`error-rate <= 2%`, `p95 < 0.4 s`). Status: Run locally (`ingress-nginx`) / Validated only (AWS ALB).
- Why: bad code hits only 5% of users and rolls back automatically (`evidence/02-bad-release-rollback-v3.txt`).
- Rejected: blue/green (doubles peak compute cost near the budget ceiling) and standard RollingUpdate (no weighted split or metric gate).
- Trade-offs: deploys take 2-4 minutes longer and add a controller CRD plus weighted Ingress. On local `kind` I also hit `ingress-nginx` restarts (`RESTARTS: 3`) from default `timeout=1s` probes (`evidence/01-02-failure-diagnosis-rootcause.txt`), which I fixed in `platform/local/ingress-nginx-values.yaml`.
- Operational impact: Argo CD needs `ignoreDifferences` for `Service.spec.selector` and `Rollout.spec.replicas`.

## ADR-05: Surge-first rolling updates for the worker
- Context: workers consume Redis jobs (no HTTP traffic) that can run up to 60 s.
- Choice: Kubernetes `RollingUpdate` (`maxSurge: 1`, `maxUnavailable: 0`) with `terminationGracePeriodSeconds: 90`. Status: Run locally.
- Why: a new worker starts before an old one gets `SIGTERM`, and 90 s gives active 60 s jobs room to finish (`evidence/03b-keda-and-sigterm-drain.txt` proved a 12 s job finished cleanly).
- Rejected: HTTP canary routing (does not apply to queue workers) and `Recreate` (drops throughput during deploys).
- Trade-offs: briefly runs one extra worker pod during rollouts.
- Operational impact: if max job runtime grows past 60 s, `terminationGracePeriodSeconds` has to grow with it.

## ADR-06: GitOps pull (Argo CD) vs pipeline push
- Context: I want auditable promotions, drift reconciliation, and consistent multi-tenant rollouts across `dev`, `staging`, `prod`, and dedicated tenants.
- Choice: GitOps pull with Argo CD (`platform/argocd/applications.yaml`, `docs/gitops-rollout-note.md`). Status: Validated only.
- Why: Git stays the single source of truth, CI does not need cluster admin access, and Argo CD self-heals drift while ignoring HPA/Rollout fields via `ignoreDifferences`.
- Rejected: pipeline push (`helm upgrade` straight from GitHub Actions). It exposes cluster credentials to CI and hit Helm v4 Server-Side Apply field-ownership conflicts locally.
- Trade-offs: Argo CD adds controller CPU and RAM. On my 4-CPU laptop VM, its 5 pods pushed CPU to `500.09%` with API TLS timeouts (`evidence/b6-argocd-status.txt`), so I kept only the CRD dry-run locally and removed it.
- Operational impact: normal rollbacks revert a Git digest commit. Emergency stops use `kubectl argo rollouts abort`.

## ADR-07: Shared namespace + dedicated data stacks for multi-tenancy
- Context: the platform must support a `99.9%` shared tier and `99.95%` dedicated tenants, with new tenants live in under 30 minutes.
- Choice: one Helm chart and one Terraform tenant module. Shared uses namespace isolation (`ResourceQuota`, `NetworkPolicy`). Dedicated gets its own RDS, ElastiCache, Secrets Manager secret, and namespace on AWS. Status: Run locally (`beta-eu` reused local DB/Redis) / Validated only (AWS module).
- Why: keeps shared unit cost low while isolating data and noisy neighbors for dedicated tenants.
- Rejected: a separate EKS cluster per small tenant (wastes control-plane and addon cost, slower onboarding) and one shared RDS for all tenants (weak isolation for a dedicated tier).
- Trade-offs: the local `beta-eu` demo reused `app-local` Postgres and Redis to fit laptop RAM. I documented that explicitly.
- Operational impact: fleet rollouts run Ring 0 (`shared`), then Ring 1 (`beta-eu`), then Ring 2+ (Design only), halting on failure (`scripts/fleet-rollout.ps1`).

## ADR-08: Lean Terraform layout (4 AWS modules + 1 environment)
- Context: I want cloud-agnostic IaC I can actually defend in 60 minutes.
- Choice: 4 AWS modules (`networking`, `kubernetes`, `data`, `identity-secrets`), 1 `tenant` policy module, 1 AWS environment (`eu-central-1`), and separate `platform` and `app` roots taking only `kubeconfig_path`. State uses S3 native locking (`use_lockfile = true`). Status: Validated only (`evidence/b1-terraform-validate.txt`).
- Why: avoids copying VPC and EKS stacks three times for `dev`, `staging`, and `prod`, and drops the legacy DynamoDB lock table.
- Rejected: three separate AWS VPC/EKS environments (3x cost and drift surface) and tiny one-resource wrapper modules.
- Trade-offs: `dev`, `staging`, and `prod` share one cluster failure domain right now. Splitting `prod` into its own AWS account is in `docs/roadmap-90-days.md`.
- Operational impact: `fmt`, `init -backend=false`, and `validate` passed on all 10 roots (`exit=0`).

## ADR-09: Queue-based worker scaling (KEDA)
- Context: worker demand tracks queued jobs (`20,000 jobs/hr`, 60 s worst case), not CPU.
- Choice: KEDA `ScaledObject` watching Redis `LLEN jobs` (`listLength: "4"`, `min: 4 / max: 84` prod, `1 / 8` local). Status: Run locally.
- Why: scales directly from backlog depth. Local burst scaled `1 -> 4 -> 8` and completed `32/32` jobs with 0 lost (`evidence/03b-keda-and-sigterm-drain.txt`).
- Rejected: CPU-based HPA (bad signal for I/O-bound 60 s jobs).
- Trade-offs: adds KEDA operator and needs FQDN Redis addresses across namespaces (`redis.<ns>.svc.cluster.local:6379`, which bit me once during setup).
- Operational impact: paired with `RedisOldestJobAgeHigh` alert so stuck jobs show up even when depth looks small.

## ADR-10: Expand/contract DB migrations + PgBouncer compatibility
- Context: the black-box app runs migrations on startup, some are non-backward-compatible, and I cannot edit the app.
- Choice: split breaking DDL across releases (`expand -> backfill -> validate -> switch -> contract`), block destructive SQL in CI (`scripts/check-migration-compat.ps1`), and take a pre-deploy backup (`scripts/pre-deploy-backup.ps1`). Run PgBouncer in `transaction` mode. Status: Run locally (`evidence/06-migrations-*.txt`).
- Why: old and new pods share one database during a canary. Dropping a column with old pods alive caused `78/151` (`51.65%`) HTTP 500s and broke app rollback. With `transaction` pooling, `psycopg3` also hit `prepared statement "_pg3_0" already exists`, so I disabled client prepared statements (`prepare_threshold=None`) and added a 4-connection pool in `tests/stub/app.py`.
- Rejected: automatic schema rollbacks (lossy for dropped columns), downtime windows on every deploy, direct app -> RDS (exhausts `max_connections` on 15x burst), and RDS Proxy (higher monthly cost).
- Trade-offs: breaking schema changes take more than one PR, and I must verify prepared-statement handling on the real app before turning on PgBouncer `transaction` mode.
- Operational impact: if a contract migration fails, recover by forward-fix or restore from the pre-deploy backup, never blind app undo (`monitoring/runbooks/failed-migration.md`).
