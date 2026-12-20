# Architecture Overview — Cloud-Agnostic, Zero-Downtime Deployment Platform

## 1. System Architecture

Three separated layers isolate AWS-specific resources (Layer 1) from portable Kubernetes platform addons (Layer 2) and the black-box application chart (Layer 3). `dev`, `staging`, and `prod` are **promotion stages** (three namespaces + Helm values files on one AWS cluster in `eu-central-1`), not three duplicate VPC/EKS stacks.

```mermaid
flowchart TB
  Users["External Traffic (HTTPS)"] --> LB["AWS ALB (weighted target groups) / Local: ingress-nginx"]

  subgraph CICD["CI/CD & GitOps (Written only — not run on GitHub)"]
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

## 2. Implementation Honesty Summary

- **Run locally (`kind`, 4 CPUs / 3.83 GiB Docker VM):** Helm chart (`local`), `ingress-nginx` canary (`5→20→50→100%`), Prometheus `AnalysisRun` abort & rollback, scaled 15x HPA test (`4→60 RPS`), KEDA Redis burst (`1→8` workers) + `SIGTERM` drain, `pg_dump` restore test, API `SIGTERM` delete, PDB eviction block, EU residency guard, `beta-eu` tenant onboarding (`52.1 s`), fleet halt-on-failure, promotion-gate script, and all startup-migration demos (`evidence/06-migrations-*.txt`).
- **Local simplifications (NOT prod):** Python test stub (`tests/stub/`), `beta-eu` sharing local Postgres/Redis (on AWS, dedicated tenants get separate RDS/ElastiCache), `RATE=4→60 RPS` laptop scaling.
- **Validated only:** 4 Terraform provider modules + `environments/aws` + `bootstrap` + `platform` + `app` (`fmt`, `init -backend=false`, `validate` passed; **no AWS apply**), Argo CD `applications.yaml` (CRD dry-run passed; uninstalled locally after 5 pods pegged 4 CPUs to `500.09%`).
- **Written only / Design only:** `.github/workflows/ci.yml`, `.github/workflows/terraform-drift.yml`, Fleet Rings 2–3, and the 1-page US failover change request.

## 3. Key Decisions (Summary — Full 10 ADRs in `docs/decisions.md`)

| Decision | Chosen | Rejected | Main Trade-off |
| --- | --- | --- | --- |
| Kubernetes & Data | Managed **EKS + RDS + ElastiCache** | Self-managed EC2 K8s / Postgres / Redis | Higher baseline cost vs lower ops burden & built-in Multi-AZ/PITR |
| API Deployment | **Argo Rollouts Canary** (`5→20→50→100%`) | Blue/green (2x peak compute), Rolling (no metric gate) | Slightly longer deploy (~2–4 min) vs strict blast-radius containment |
| Worker Deployment | **Surge-first Rolling** (`maxUnavailable: 0`, grace `90s`) | Canary traffic split (no HTTP ingress), Recreate (drops throughput) | Temporary extra worker pod during update vs zero dropped 60 s jobs |
| Delivery Model | **GitOps Pull (Argo CD)** + `ignoreDifferences` | Pipeline push (`helm upgrade` from CI) | Extra controller to run vs auditable Git state & self-healing |
| DB Connection Pooling | **PgBouncer (`transaction` mode)** | Direct app→RDS (hits `max_connections`), RDS Proxy (higher cost) | Requires disabling client prepared statements (`prepare_threshold=None`) |
| DB Migrations | **Expand-and-contract + CI SQL gate + pre-deploy backup** | Run breaking DDL in automated canary | Multi-release discipline required vs zero downtime & safe rollbacks |

## 4. Top 5 Risks and Mitigations

| # | Risk | Impact | Mitigation |
| --- | --- | --- | --- |
| 1 | **Non-backward-compatible startup migration** | Breaks running old pods (`51.65%` HTTP 500s proven in `evidence/06-migrations-breaking-contract.txt`); app rollback fails | CI SQL compatibility gate (`scripts/check-migration-compat.ps1`), mandatory pre-deploy backup (`scripts/pre-deploy-backup.ps1`), expand → backfill → validate → switch → contract sequence, runbook `failed-migration.md` |
| 2 | **DB `max_connections` exhaustion on 15x burst** | API/workers fail `/readyz`, latency spikes | PgBouncer multiplexing (`536–826` client conns → `40–60` backends); client `prepare_threshold=None` check; `PostgresConnectionsHigh` alert |
| 3 | **Cold EKS node provisioning slows 15x in < 5 min** | Pod scheduling waits 60–90 s during burst | Keep 3 warm Multi-AZ baseline nodes + `scaleUp` stabilization `0s` + Karpenter/warm headroom option (see `docs/roadmap-90-days.md`) |
| 4 | **EU tenant data leaves EU region** | Regulatory/contract breach | Terraform `eu-*` precondition on compute, DB, Redis, backups, logs, and replicas (proven failing on `us-east-1` in `evidence/b3-eu-residency-policy.txt`); no cross-region copy to US |
| 5 | **Redis list job loss on hard crash (`OOMKilled`)** | `BRPOP` removes job before completion; hard kill drops job | `terminationGracePeriodSeconds: 90` (> 60 s job), generous memory limits, document black-box need for reliable queue/idempotency |

## 5. Portability, Multi-Tenancy, and Zero-Downtime Strategy

- **Portability:** Layer 2 (`infrastructure/platform/`) and Layer 3 (`applications/platform-app/`) run unchanged on `kind` and EKS; only Layer 1 Terraform modules, Ingress annotations (ALB vs `ingress-nginx`), ESO secret store, and `gp3` StorageClass change per cloud (`docs/portability.md`).
- **Multi-tenancy:** Shared stack (`app-prod`, `99.9%` SLO, budget `43.2 min/mo`) uses **namespace isolation** (`ResourceQuota`, `NetworkPolicy`, `platform_io_tenant` metric labels). Dedicated stacks (`99.95%` SLO, budget `21.6 min/mo`) use **full data-plane isolation** (dedicated RDS, ElastiCache, Secrets Manager, IAM). New tenants onboard from one YAML file via `scripts/provision-tenant.ps1` (`52.1 s` locally; `< 30 min` on AWS with RDS provisioning).
- **Zero downtime:** `startupProbe` (60 s for boot migrations), `/readyz` gating traffic, `/healthz` liveness decoupled from DB, `preStop` sleep + `terminationGracePeriodSeconds` (`45s` API / `90s` worker), PDBs (verified blocking eviction with `429`), and canary auto-abort (verified tripping at `5%` in `evidence/02-bad-release-rollback-v3.txt`).

## 6. Startup-Migration Problem & Expand/Contract Evidence

Because the black-box application runs migrations on boot and cannot be rewritten, old and new pods share one PostgreSQL schema during canaries. Local tests on `stub-app:mig` proved both failure and safe path:
- **Expand during canary (`evidence/06-migrations-expand-canary.txt`):** `v1` + `v2` (nullable `full_name`) served **`201/201` (`0.00%` failed, `p95 = 25.98 ms`)**; rollback `v2 → v1` returned **`200 OK`** (`evidence/06-migrations-expand-rollback-proof.txt`).
- **Breaking contract during canary (`evidence/06-migrations-breaking-contract.txt`):** dropping `customer_name` while `v1` ran caused **`78/151` (`51.65%` HTTP 500s)**; rollback `v3 → v1` still failed with `column "customer_name" does not exist` (`evidence/06-migrations-rollback.txt`).
- **Safe sequence (`evidence/06-migrations-safe-sequence.txt`):** Expand → Backfill (`UPDATE 3`) → Validate (`0` NULLs) → Switch app (`v3` reads `full_name` only) → Contract → **`101/101` (`0.00%` failed)**. Full guide: `docs/migrations.md`.

## 7. Capacity, EU Residency & Budget

- **Measured stub ceiling (local):** `60 RPS/pod` (`p95 = 76.55 ms`, `0%` errors) → `49` API pods for `2,250 RPS` (+30% headroom). **Prod assumption:** `150 RPS/pod` (`20` pods, `maxReplicas: 24`) — must re-measure with real image.
- **Workers:** `20,000 jobs/hr × 60 s = 334` concurrent jobs → **`84` workers** at 4 jobs/pod (`KEDA maxReplicaCount: 84`).
- **EU residency:** All EU compute, RDS, ElastiCache, backups, KMS keys, ECR, and CloudWatch logs stay in `eu-central-1` (optional EU DR in `eu-west-1`). US failover stack (`docs/change-request-us-regional-failover.md`) is strictly isolated.
- **Budget:** Estimated **`~$4,923/mo` normal** (vs `$9,000` budget) and **`~$10,753/mo` peak** (vs `$16,000` budget) including 2 dedicated EU tenants — see `docs/cost-estimate.md`.
