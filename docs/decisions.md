# Architecture Decision Records (ADRs)

Ten core engineering decisions for the platform. Every decision documents context, selection, rationale, rejected alternatives, trade-offs, and operational impact.

---

### ADR-01: Managed EKS vs. Self-Managed Kubernetes
- **Context:** Need a production Kubernetes control plane supporting 99.9% (shared) / 99.95% (dedicated) SLOs with a small DevOps team (8–10h assignment scope).
- **Choice:** Amazon EKS (`infrastructure/modules/kubernetes/`).
- **Reason:** AWS manages etcd, API server HA across 3 AZs, patching, and OIDC/IRSA integration.
- **Rejected alternatives:** Self-managed `kubeadm`/kops on EC2 (heavy etcd backup/upgrade/security toil).
- **Trade-offs:** ~$73/mo control plane fee + AWS coupling vs. near-zero control-plane maintenance.
- **Operational impact:** Team owns worker nodes, addons, and K8s minor upgrades only.

### ADR-02: Managed RDS PostgreSQL vs. Self-Managed PostgreSQL
- **Context:** Stateful relational DB with PITR, encryption, Multi-AZ failover, and EU residency.
- **Choice:** Amazon RDS PostgreSQL Multi-AZ (`infrastructure/modules/data/`).
- **Reason:** Built-in synchronous standby, automated backups, 5-min PITR, KMS encryption, and `manage_master_user_password = true`.
- **Rejected alternatives:** Postgres StatefulSet on EBS (manual failover, WAL archiving, backup validation, and upgrade risk). Local `kind` still uses an in-cluster StatefulSet for zero-cost testing only.
- **Trade-offs:** Higher monthly cost and less superuser control vs. reliable recovery and lower on-call burden.
- **Operational impact:** Still requires PgBouncer for `max_connections` protection and quarterly restore tests.

### ADR-03: Managed ElastiCache Redis vs. Self-Managed Redis
- **Context:** Queue backing 20,000 jobs/hr with automatic failover and in-transit TLS.
- **Choice:** Amazon ElastiCache Redis replication group Multi-AZ (`infrastructure/modules/data/`).
- **Reason:** Automated primary failover, TLS, KMS encryption, and daily snapshots without maintaining Sentinel/Cluster quorums.
- **Rejected alternatives:** Self-managed Redis StatefulSet on K8s (split-brain and patching risk).
- **Trade-offs:** Monthly managed cost vs. simpler operations.
- **Operational impact:** Redis list `BRPOP` semantics still mean hard pod kills can lose an in-flight job unless the black-box app implements reliable queues or idempotent retries.

### ADR-04: API Deployment Strategy — Canary (Argo Rollouts)
- **Context:** API has strict p95 < 400 ms and 99.9%/99.95% availability targets.
- **Choice:** Argo Rollouts **Canary** (`5% → 20% → 50% → 100%`) gated by Prometheus `AnalysisTemplate` (`error-rate <= 2%`, `p95 < 0.4 s`).
- **Reason:** Limits blast radius of bad releases to 5% of traffic and rolls back automatically (`evidence/02-bad-release-rollback-v3.txt`).
- **Rejected alternatives:** Blue/green (doubles peak compute cost — risky near budget ceiling), standard RollingUpdate (no automated Prometheus metric gate or weighted traffic split).
- **Trade-offs:** Deploys take ~2–4 minutes longer and require controller CRDs + weighted Ingress (`ingress-nginx` locally / ALB target groups on AWS).
- **Operational impact:** Engineers rely on `AnalysisRun` status and `ignoreDifferences` in Argo CD.

### ADR-05: Worker Deployment Strategy — Surge-First Rolling
- **Context:** Workers pull jobs from Redis (no HTTP ingress) with up to 60 s runtime per job.
- **Choice:** Kubernetes `RollingUpdate` (`maxSurge: 1`, `maxUnavailable: 0`) + `terminationGracePeriodSeconds: 90`.
- **Reason:** New worker comes online before old worker receives `SIGTERM`, and the 90 s grace window lets active 60 s jobs finish cleanly (`evidence/03b-keda-and-sigterm-drain.txt`).
- **Rejected alternatives:** HTTP canary routing (not applicable to queue consumers), `Recreate` (causes throughput gap during deploys).
- **Trade-offs:** Brief +1 worker pod during updates vs. zero dropped jobs and continuous queue draining.
- **Operational impact:** Any increase in max job duration requires raising `terminationGracePeriodSeconds` accordingly.

### ADR-06: GitOps Pull (Argo CD) vs. Pipeline Push
- **Context:** Need auditable promotions, drift reconciliation, and safe multi-tenant rollouts across `dev`, `staging`, `prod`, and dedicated tenants.
- **Choice:** **GitOps Pull** via Argo CD (`platform/argocd/applications.yaml`, `docs/gitops-rollout-note.md`).
- **Reason:** Git is the single source of truth; CI never needs cluster admin kubeconfigs; Argo CD self-heals manual drift and handles HPA/Rollout ownership via `ignoreDifferences`.
- **Rejected alternatives:** Pipeline push (`helm upgrade` directly from GitHub Actions — requires exposing EKS API/credentials to CI and suffered Helm v4 SSA ownership conflicts locally).
- **Trade-offs:** Adds Argo CD controller CPU/RAM (exceeded 4-CPU laptop VM when combined with full local stack; **Validated only** locally).
- **Operational impact:** Rollbacks happen by reverting a Git digest commit (or `argo rollouts abort` during incident response).

### ADR-07: Tenant Isolation — Shared Namespace + Dedicated Data Stacks
- **Context:** Must support 99.9% shared environment and 99.95% dedicated tenants with < 30 min onboarding.
- **Choice:** One Helm chart + one Terraform tenant module: **shared** uses namespace + `ResourceQuota` + `NetworkPolicy`; **dedicated** gets isolated RDS, ElastiCache, Secrets Manager, and namespace (optionally dedicated VPC/cluster for strict enterprise compliance).
- **Reason:** Balances unit economics for shared tenants with noisy-neighbor/data protection for dedicated 99.95% tenants.
- **Rejected alternatives:** Full separate EKS cluster per small tenant (wastes control-plane/addon cost and slows onboarding), shared RDS for all tenants (fails strict data-isolation expectation).
- **Trade-offs:** Local `kind` demo (`beta-eu`) reused shared local DB/Redis to fit laptop RAM — documented explicitly as local-only.
- **Operational impact:** Fleet rollouts run Ring 0 (`shared`) → Ring 1 (`beta-eu` canary) → Ring 2+ (remaining dedicated) with halt-on-failure (`scripts/fleet-rollout.ps1`).

### ADR-08: Lean Terraform Structure (4 Provider Modules + 1 AWS Env)
- **Context:** Keep IaC cloud-agnostic, DRY, and explainable in a 60-minute review.
- **Choice:** 4 AWS modules (`networking`, `kubernetes`, `data`, `identity-secrets`) + `tenant` policy module + **1** AWS environment (`eu-central-1`) + separate `platform` and `app` layers taking only `kubeconfig_path` + S3 native locking (`use_lockfile = true`).
- **Reason:** Eliminates duplicating full VPC/EKS stacks for `dev`/`staging`/`prod` (which are Helm value stages/namespaces instead) and drops the legacy DynamoDB lock table.
- **Rejected alternatives:** 3 separate AWS VPC/EKS environments (3x cost and drift surface), micro-modules wrapping single resources (unnecessary abstraction).
- **Trade-offs:** `dev`/`staging`/`prod` share control-plane failure domain on the single AWS cluster (noted in `docs/roadmap-90-days.md` to split prod into its own AWS account later).
- **Operational impact:** Fast `fmt`/`validate` across 10 roots (`evidence/b1-terraform-validate.txt`).

### ADR-09: Queue-Based Worker Scaling (KEDA on Redis List Length)
- **Context:** Worker load depends on queued jobs (`20,000 jobs/hr`, 60 s worst case), not CPU.
- **Choice:** KEDA `ScaledObject` watching Redis `LLEN jobs` (`listLength: "4"`, `min: 4 / max: 84` in prod; `1 / 8` locally).
- **Reason:** Scales directly on backlog instead of waiting for CPU spikes (proven `1 → 4 → 8` with `0` lost jobs in `evidence/03b-keda-and-sigterm-drain.txt`).
- **Rejected alternatives:** Standard CPU HPA (poor proxy for I/O-bound 60 s jobs).
- **Trade-offs:** Requires KEDA operator + FQDN Redis address across namespaces (`redis.<ns>.svc.cluster.local:6379`).
- **Operational impact:** Pair with `RedisOldestJobAgeHigh` alert so slow poison jobs don't hide behind low queue depth.

### ADR-10: Expand-and-Contract DB Migrations with CI Gate
- **Context:** Black-box app runs migrations on boot; some are not backward-compatible; cannot rewrite app code.
- **Choice:** Split breaking changes across separate releases (`Expand → Backfill → Validate → Switch → Contract`), enforce static SQL gate (`scripts/check-migration-compat.ps1`), and take mandatory pre-deploy backups (`scripts/pre-deploy-backup.ps1`).
- **Reason:** Old and new pods share one database during canaries; dropping a column immediately breaks old pods (`51.65%` HTTP 500s proven in `evidence/06-migrations-breaking-contract.txt`) and makes app rollback impossible.
- **Rejected alternatives:** Automated rollback of database schema (unsafe/lossy for dropped columns), full downtime maintenance windows for every release (violates zero-downtime goal).
- **Trade-offs:** Requires disciplined PR review and multi-step releases for destructive DDL.
- **Operational impact:** Failed contract rollouts recover via **forward-fix** or **restore from pre-deploy backup**, never blind app undo (`monitoring/runbooks/failed-migration.md`).
