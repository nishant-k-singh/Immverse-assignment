# Architecture Overview

I designed this platform in three layers so cloud-specific resources stay isolated from Kubernetes addons and the app chart. `dev`, `staging`, and `prod` are promotion stages (three namespaces and three Helm values files) on one AWS cluster in `eu-central-1`, not three duplicate VPC and EKS stacks.

## 1. System diagram

```mermaid
flowchart TB
  Users["External Traffic (HTTPS)"] --> LB["AWS ALB (weighted target groups) / Local: ingress-nginx"]

  subgraph CICD["CI/CD and GitOps (Written only, not run on GitHub)"]
    CI["ci.yml: Build Once -> Trivy -> Syft SBOM -> Cosign -> Push"]
    ECR["Amazon ECR (immutable sha256 digests)"]
    Git["Git Repo (envs/{dev,staging,prod}/values.yaml)"]
    Drift["terraform-drift.yml (daily plan -detailed-exitcode)"]
    CI --> ECR
    CI -->|"Digest update PR/commit"| Git
  end

  subgraph L1["Layer 1: Provider Infrastructure (AWS eu-central-1, Validated only)"]
    VPC["VPC (3 AZs: Public / Private App / Isolated Data)"]
    EKS["EKS (m6i.xlarge, 3-18 nodes, IRSA OIDC)"]
    RDS["RDS PostgreSQL Multi-AZ (PITR, EU only)"]
    Redis["ElastiCache Redis Multi-AZ (TLS, EU only)"]
    SM["Secrets Manager + KMS (EU only)"]
  end

  subgraph L2["Layer 2: Platform (Portable via kubeconfig)"]
    ArgoCD["Argo CD (Pull GitOps, ignoreDifferences)"]
    Rollouts["Argo Rollouts (Canary 5->20->50->100%)"]
    Scale["HPA (API) + KEDA (Redis queue)"]
    Prom["Prometheus + SLO Alerts + Runbooks"]
    ESO["External Secrets Operator"]
  end

  subgraph L3["Layer 3: Application (Black-Box Helm Chart)"]
    Shared["Shared (app-prod, 99.9% SLO, namespace + NetworkPolicy)"]
    Ded["Dedicated EU Tenants (99.95% SLO, isolated RDS/Redis on AWS)"]
    PgB["PgBouncer Pooler (transaction mode)"]
  end

  LB --> Shared
  LB --> Ded
  Git --> ArgoCD
  ArgoCD --> Shared
  ArgoCD --> Ded
  ECR -->|"Pull @sha256"| Shared
  ECR -->|"Pull @sha256"| Ded
  SM --> ESO --> Shared
  ESO --> Ded
  Shared --> PgB --> RDS
  Ded --> PgB
  Shared --> Redis
  Ded --> Redis
  Rollouts --> Shared
  Rollouts --> Ded
  Scale --> Shared
  Scale --> Ded
  Shared --> Prom
  Ded --> Prom
  Prom -->|"AnalysisRun gate"| Rollouts
  Drift -.->|"Read-only plan"| L1
```

## 2. What actually ran vs what did not

- Run locally (`kind`, 4 CPUs / 3.83 GiB Docker VM): Helm chart (`local`), `ingress-nginx` canary (`5 -> 20 -> 50 -> 100%`), Prometheus `AnalysisRun` abort and rollback, scaled 15x HPA test (`4 -> 60 RPS`), KEDA Redis burst (`1 -> 8` workers) and `SIGTERM` drain, `pg_dump` restore test, API `SIGTERM` delete, PDB eviction block, EU residency guard, `beta-eu` tenant onboarding (`52.1 s`), fleet halt-on-failure, promotion-gate script, and the startup-migration demos (`evidence/06-migrations-*.txt`). I also ran `trivy 0.77.0` (`0` CVEs) and `syft 1.58.0` (`108` packages) locally against `stub-app:v1`.
- Local shortcuts that are not production: I tested with a Python stub (`tests/stub/`), `beta-eu` reused local Postgres and Redis (on AWS dedicated tenants get their own RDS and ElastiCache), and the 15x test ran at `4 -> 60 RPS` instead of `150 -> 2,250 RPS`.
- Validated only: 4 Terraform provider modules plus `environments/aws`, `bootstrap`, `platform`, `app`, and the tenant harness passed `fmt -check`, `init -backend=false`, and `validate` (10/10, no AWS apply). `.github/workflows/ci.yml` and `.github/workflows/terraform-drift.yml` passed `actionlint 1.7.12` (`exit=0`, `evidence/c2-actionlint.txt`), where I also updated `aquasecurity/trivy-action` from `0.28.0` to `v0.36.0`. Argo CD `applications.yaml` passed CRD dry-run, then I uninstalled it because its 5 pods pushed the 4-CPU VM to `CPU=500.09%`.
- Written only / Design only: live GitHub Actions execution and Cosign signing, Fleet Rings 2-3, the 8 runbooks, the cost estimate, and the 1-page US failover change request.

## 3. Core decisions (summary)

Full notes for all 10 ADRs are in [docs/decisions.md](decisions.md).

| Decision | Choice | Rejected | Main trade-off |
| --- | --- | --- | --- |
| Kubernetes and data | Managed EKS + RDS + ElastiCache | Self-managed EC2 K8s / Postgres / Redis | Higher baseline cost, far less etcd and failover toil |
| API deployment | Argo Rollouts canary (`5 -> 20 -> 50 -> 100%`) | Blue/green (2x peak compute), Rolling (no metric gate) | Deploy takes about 2-4 min longer, limits blast radius to 5% |
| Worker deployment | Surge-first rolling (`maxUnavailable: 0`, grace `90s`) | Canary traffic split (no HTTP), Recreate (stops queue) | One extra pod briefly, no dropped 60 s jobs |
| Delivery model | GitOps pull (Argo CD) with `ignoreDifferences` | Pipeline push (`helm upgrade` from CI) | Extra controller to run, auditable Git state |
| DB connection pooling | PgBouncer (`transaction` mode) | Direct app -> RDS (`max_connections`), RDS Proxy (higher cost) | Clients must disable prepared statements (`prepare_threshold=None`) |
| DB migrations | Expand/contract + CI SQL gate + pre-deploy backup | Breaking DDL inside an automated canary | Multi-release discipline, avoids unrecoverable mid-canary outages |

## 4. Top 5 risks

| # | Risk | Impact | Mitigation |
| --- | --- | --- | --- |
| 1 | Non-backward-compatible startup migration | Breaks old pods (`51.65%` HTTP 500s in `evidence/06-migrations-breaking-contract.txt`) and app rollback fails | CI SQL check (`scripts/check-migration-compat.ps1`), pre-deploy backup (`scripts/pre-deploy-backup.ps1`), expand -> backfill -> validate -> switch -> contract, runbook `monitoring/runbooks/failed-migration.md` |
| 2 | DB `max_connections` exhaustion at 15x peak | API and workers fail `/readyz`, latency spikes | PgBouncer pools `536-826` client conns down to `40-60` backends; confirm `prepare_threshold=None` on real app; `PostgresConnectionsHigh` alert |
| 3 | Cold EKS node startup slows 15x under 5 min | Pods stay `Pending` 60-90 s during burst | 3 warm Multi-AZ nodes, HPA `scaleUp` stabilization `0s`, Karpenter planned in `docs/roadmap-90-days.md` |
| 4 | EU tenant data leaves the EU | Compliance or contract breach | Terraform `eu-*` precondition on compute, DB, Redis, backups, logs, and replicas (fails on `us-east-1` in `evidence/b3-eu-residency-policy.txt`); no cross-region copy to US |
| 5 | Redis list job loss on hard crash (`OOMKilled`) | `BRPOP` pops a job before it finishes, so `SIGKILL` drops it | `terminationGracePeriodSeconds: 90` (> 60 s job), memory headroom, ask app team for reliable queues or idempotent retries |

## 5. Problems I hit during local testing

- PgBouncer prepared statements: `psycopg3` threw `prepared statement "_pg3_0" already exists` under `transaction` pooling. I set `prepare_threshold=None`, added a 4-connection pool per pod, and raised `request_queue_size` from `5` to `128` in `tests/stub/app.py`.
- `ingress-nginx` restarts: early canary runs had `0.31%` and `10.77%-20.88%` timeouts that turned out to be the controller restarting (`RESTARTS: 3`) on kubelet `10254/healthz` probe timeouts (`timeout=1s`) under load (`evidence/01-02-failure-diagnosis-rootcause.txt`). Tuning `platform/local/ingress-nginx-values.yaml` (`worker-processes: "2"`, `worker-shutdown-timeout: "30s"`, `proxy-next-upstream` tries `3`, higher requests, `timeoutSeconds: 5` probes) brought restarts to `0` and Evidence 1 v2 to `0.00%` failed.
- Laptop CPU saturation: `8 -> 120 RPS` hit `CPU=354.34%` and `84.96%` failed (`evidence/03a-scaled-15x-load.txt`), so I lowered the test to `4 -> 60 RPS` (`0.00%` failed, `evidence/03a-scaled-15x-load-r4.txt`). Adding 5 Argo CD pods also hit `CPU=500.09%` with API TLS timeouts (`evidence/b6-argocd-status.txt`), so I kept only the CRD dry-run.
- Trivy tag update: I changed `aquasecurity/trivy-action` from `0.28.0` to `v0.36.0` in `.github/workflows/ci.yml` and re-ran `actionlint 1.7.12` (`exit=0`, `evidence/c2-actionlint.txt`).

## 6. Portability, tenancy, and zero downtime

- Portability: Layer 2 (`infrastructure/platform/`) and Layer 3 (`applications/platform-app/`) run unchanged on `kind` and EKS. Only Layer 1 Terraform, Ingress annotations (ALB vs `ingress-nginx`), ESO secret store config, and `gp3` StorageClass change per cloud ([docs/portability.md](portability.md)).
- Multi-tenancy: shared (`app-prod`, `99.9%` SLO, `43.2 min/mo` error budget) uses namespace isolation (`ResourceQuota`, `NetworkPolicy`, `platform_io_tenant` label). Dedicated (`99.95%` SLO, `21.6 min/mo` budget) isolates RDS, ElastiCache, Secrets Manager, and IAM on AWS. One YAML file plus `scripts/provision-tenant.ps1` onboarded `beta-eu` in `52.1 s` locally (under 30 min target on AWS including RDS creation).
- Zero downtime: `startupProbe` (60 s for boot migrations), `/readyz` traffic gating, `/healthz` decoupled from DB, `preStop` sleep, `terminationGracePeriodSeconds` (`45s` API / `90s` worker), PDBs (Eviction #2 blocked with `429`), and canary auto-abort at 5% (`evidence/02-bad-release-rollback-v3.txt`).

## 7. Startup-migration constraint and evidence

The black-box app runs migrations on startup and cannot be rewritten. During a canary, old and new pods share one PostgreSQL database. I tested all four cases with `stub-app:mig`:

- Expand during canary (`evidence/06-migrations-expand-canary.txt`): `v1` and `v2` (nullable `full_name`) served `201/201` (`0.00%` failed, `p95 = 25.98 ms`). Rolling back `v2 -> v1` returned `200 OK` (`evidence/06-migrations-expand-rollback-proof.txt`).
- Breaking contract during canary (`evidence/06-migrations-breaking-contract.txt`): dropping `customer_name` while `v1` stayed up caused `78/151` (`51.65%` HTTP 500s). Rolling back `v3 -> v1` still threw `column "customer_name" does not exist` (`evidence/06-migrations-rollback.txt`).
- Safe multi-release sequence (`evidence/06-migrations-safe-sequence.txt`): expand, backfill (`UPDATE 3`), validate (`0` NULLs), switch app (`v3` reads `full_name` only), then contract. Post-contract load test returned `101/101` (`0.00%` failed). See [docs/migrations.md](migrations.md).

## 8. Capacity, EU residency, and budget

- API capacity: my Python stub hit `60 RPS/pod` locally (`p95 = 76.55 ms`, `0%` errors), which means `49` pods at `2,250 RPS` (+30% headroom). My production assumption stays `150 RPS/pod` (`20` pods, `maxReplicas: 24`) until I benchmark the real image ([docs/capacity-planning.md](capacity-planning.md)).
- Workers: `20,000 jobs/hr x 60 s = 334` concurrent slots, so `84` workers at 4 jobs/pod (`KEDA maxReplicaCount: 84`).
- EU residency: all EU compute, RDS, ElastiCache, backups, KMS keys, ECR, and CloudWatch logs stay in `eu-central-1` (optional EU DR in `eu-west-1`). The proposed GCP US failover stack ([docs/change-request-us-regional-failover.md](change-request-us-regional-failover.md)) is completely separate.
- Budget: roughly `$4,923/mo` steady (vs `$9,000` budget) and `$10,753/mo` peak (vs `$16,000` budget) including 2 dedicated EU tenants. These are estimates only ([docs/cost-estimate.md](cost-estimate.md)).
