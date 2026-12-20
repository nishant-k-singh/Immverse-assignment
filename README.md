# Cloud-Agnostic, Automated, Zero-Downtime Deployment Platform

Implementation of **Senior DevOps Assignment – Cloud-Agnostic, Automated, Zero-Downtime Deployment Platform**, scoped so every file, command, and trade-off can be explained in a 60-minute review.

> **Black-box boundary:** `applications/platform-app/` contains only deployment templates (no fabricated app code). A synthetic Python test double lives strictly under `tests/stub/` for local `kind` verification.

## Architecture Overview

Three separated layers isolate provider-specific resources from portable Kubernetes and application templates (`eu-central-1` AWS primary + local `kind` target). `dev`, `staging`, and `prod` are **pipeline promotion stages** (three namespaces + Helm values files on one cluster), not three duplicate VPC/EKS stacks.

- Full architecture diagram, top 5 risks, and startup-migration flow: [docs/architecture.md](docs/architecture.md)
- All 10 Engineering Decisions (ADRs): [docs/decisions.md](docs/decisions.md)
- Portability matrix (what is NOT portable): [docs/portability.md](docs/portability.md)
- Zero-downtime DB migration guide: [docs/migrations.md](docs/migrations.md)
- Capacity maths & sensitivity table: [docs/capacity-planning.md](docs/capacity-planning.md)
- Cost estimate (`$9k` / `$16k` budgets): [docs/cost-estimate.md](docs/cost-estimate.md)
- 90-day roadmap: [docs/roadmap-90-days.md](docs/roadmap-90-days.md)
- Proposed second-cloud US failover change request (1 page): [docs/change-request-us-regional-failover.md](docs/change-request-us-regional-failover.md)
- Raw evidence index: [docs/evidence.md](docs/evidence.md)
- Full PDF traceability table: [docs/requirement-mapping.md](docs/requirement-mapping.md)

## Requirement Status Table (Honest Labels)

Labels: **Run locally**, **Validated only**, **Written only**, **Design only**.

| Area | Path(s) | Status | Key Result / Limit |
| --- | --- | --- | --- |
| Local `kind` cluster + addons (`metrics-server`, `argo-rollouts`, `keda`, `kube-prometheus-stack`, `ingress-nginx`) | `infrastructure/local/`, `platform/local/` | **Run locally** | Single-node `kind` in 3.83 GiB / 4-CPU Docker VM |
| Helm chart (`Rollout`, `AnalysisTemplate`, HPA, PDB, KEDA, `ServiceMonitor`, `ExternalSecret`, `NetworkPolicy`) | `applications/platform-app/` | **Run locally** (`local`) / **Validated only** (`dev`/`staging`/`prod`) | `helm lint` passes on all 4 values files |
| Single-pod capacity benchmark | `evidence/capacity-measurement-clean.txt`, `docs/capacity-planning.md` | **Run locally** | Stub ceiling: **`60 RPS/pod`** (`p95 = 76.55 ms`, `0%` errors). Re-measure with real image |
| Healthy `v1 → v2` canary under load (`5→20→50→100%`) | `evidence/01-deploy-under-load-v2.txt` | **Run locally** | **`3,800/3,800` (`0.00%` failed)**, `p95 = 21.16 ms`, 3/3 `AnalysisRun`s OK |
| `BAD_RELEASE` auto-abort at `5%` & rollback | `evidence/02-bad-release-rollback-v3.txt` | **Run locally** | **`22/2,001` (`1.09%` total; ~`4.4%` in 5% window)**, 0 timeouts, aborted → `0%` |
| Scaled 15x API load test (`4 → 60 RPS`) | `evidence/03a-scaled-15x-load-r4.txt` | **Run locally** | **`5,999/5,999` (`0.00%` failed)**, `p95 = 16.09 ms`, HPA `2→4→2` *(8→120 saturated VM)* |
| KEDA queue burst + worker `SIGTERM` drain | `evidence/03b-keda-and-sigterm-drain.txt`, `evidence/03b-keda-scaledown-check.txt` | **Run locally** | Scaled `1→8→1`, **`32/32` jobs (0 lost)**; 12 s job finished on `SIGTERM` |
| API `SIGTERM` delete + PDB eviction block | `evidence/05a-api-sigterm-under-load.txt`, `evidence/05b-pdb-eviction-block-v2.txt` | **Run locally** | **`901/901` (`0.00%` failed)**; Eviction #2 blocked (`429 TooManyRequests`) |
| DB backup & disposable restore (`pg_dump`) | `evidence/04-backup-restore.txt` | **Run locally** | Restore `0.70–0.89 s` (12 KB stub), **`34/34`** & **`3/3`** rows matched |
| Startup DB migrations (expand/contract, breaking, rollback, SQL gate) | `docs/migrations.md`, `evidence/06-migrations-*.txt` | **Run locally** | Expand: `201/201` (`0%`); Breaking: `78/151` (`51.65%` 500s); Safe seq: `101/101` (`0%`); Expand RB `200`, Contract RB `500` → forward-fix/restore OK; SQL gate blocks `v3_contract` |
| AWS Terraform (4 modules + 1 `eu-central-1` env + S3 native-lock bootstrap + portable `platform`/`app` layers) | `infrastructure/`, `evidence/b1-terraform-validate.txt` | **Validated only** | 10/10 passed `fmt -check`, `init -backend=false`, `validate`. **No AWS apply** |
| EU residency guard (`eu-*` on compute/DB/Redis/backups/logs/replicas) | `infrastructure/modules/tenant/`, `evidence/b3-eu-residency-policy.txt` | **Run locally** | `acme-eu`: PASS (`exit=0`); `invalid-eu-leak` (`us-east-1`): FAIL (`exit=1`) |
| Tenant onboarding (`beta-eu`) + per-tenant PromQL | `scripts/provision-tenant.ps1`, `monitoring/tenant-queries.promql`, `evidence/b3-tenant-onboarding-v2.txt` | **Run locally** | **`52.1 s`** (< 30 min); **reused local DB/Redis** (AWS isolates RDS/ElastiCache) |
| Fleet rollout halt-on-failure | `scripts/fleet-rollout.ps1`, `evidence/b4-fleet-rollout-halt-v2.txt` | **Run locally** (Rings 0–1) / **Design only** (Rings 2–3) | Ring 0 PASS → Ring 1 fault → **`[HALT]`** → rollback `1/1 Running` |
| Metric promotion gate script | `scripts/promotion-gate.ps1`, `evidence/b5-promotion-gate-v2.txt` | **Run locally** | Healthy: `exit=0` (`err=0.0000`, `p95=4.8 ms`); strict `0.001s`: `exit=1` |
| CI/CD & Drift workflows (`actionlint`, `trivy`, `syft`) | `.github/workflows/*.yml`, `evidence/c2-*.txt` | **Validated only** (`actionlint` OK) / **Run locally** (`trivy`, `syft`) | `actionlint 1.7.12` `exit=0`; `trivy 0.77.0` `0` CVEs; `syft 1.58.0` `108` pkgs. **Workflows & Cosign not run on GitHub** |
| Argo CD GitOps `Application` manifests (`ignoreDifferences`) | `platform/argocd/applications.yaml`, `evidence/b6-argocd-status.txt` | **Validated only** | CRD dry-run OK; uninstalled locally after 5 pods drove 4-CPU VM to `500.09%` |
| SLO alerts (10 rules) & 8 runbooks | `monitoring/alerts/slo-alerts.yaml`, `monitoring/runbooks/*.md`, `evidence/c1-alerts-validation.txt` | **Run locally** (alerts loaded) / **Written only** (runbooks) | 4 rule groups active in Prometheus (`99.9%` / `99.95%` burn rates, `p95 > 400 ms`, queue, migration, DB, Redis) |
| Cost estimate & US second-cloud CR | `docs/cost-estimate.md`, `docs/change-request-us-regional-failover.md` | **Design only** | `~$4,923/mo` steady, `~$10,753/mo` peak est.; US GCP CR marked **Proposed** (isolated from EU) |

## Repository Structure

```text
.
├── .github/workflows/       # ci.yml (build once, scan, SBOM, sign, digest promo), terraform-drift.yml
├── applications/platform-app/ # Black-box Helm chart + envs/{local,dev,staging,prod,local/tenant}/values.yaml
├── docs/                    # architecture, decisions, capacity-planning, cost-estimate, portability,
│                            # migrations, gitops-rollout-note, roadmap-90-days, evidence, requirement-mapping, CR
├── evidence/                # Raw unedited outputs from all local runs (incl. earlier attempts)
├── infrastructure/
│   ├── bootstrap/           # One-time S3 remote state bucket (native use_lockfile = true)
│   ├── modules/             # 4 AWS modules (networking, kubernetes, data, identity-secrets) + tenant EU guard
│   ├── environments/aws/    # Single AWS environment (eu-central-1)
│   ├── local/               # kind-config.yaml
│   ├── platform/            # Portable Layer 2 (kubeconfig only)
│   └── app/                 # Portable Layer 3 (kubeconfig + digest only)
├── monitoring/              # alerts/slo-alerts.yaml, tenant-queries.promql, 8 runbooks/
├── platform/                # argocd/applications.yaml + local/ lean addon values
├── scripts/                 # setup-kind, bootstrap-state, provision-tenant, fleet-rollout,
│                            # promotion-gate, pre-deploy-backup, check-migration-compat, test-*
├── tenants/                 # shared/shared.yaml + dedicated/{acme-eu,beta-eu}.yaml
└── tests/                   # stub/ (Python test double + v1/v2/v3 SQL), load/ (k6), terraform/eu-residency/
```

## Prerequisites

- Local: Docker Desktop (`>= 4 GB` VM RAM recommended), `kind`, `kubectl`, `helm`, `k6`, `kubectl argo rollouts` plugin, `terraform >= 1.10`, `python 3`.
- Optional local validators (installed and run in Phase C): `actionlint`, `trivy`, `syft`.
- AWS (if applying): AWS CLI + credentials with IAM permissions to run `bootstrap-state.sh` and `environments/aws`.

## Quick Start (Local `kind`)

```powershell
# 1. Create single-node kind cluster and install metrics-server, Prometheus, Argo Rollouts, KEDA
.\scripts\setup-kind.ps1

# 2. Install lean ingress-nginx (NodePort 30080 -> localhost:8080)
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx --namespace ingress-nginx --create-namespace `
  --values platform\local\ingress-nginx-values.yaml --wait

# 3. Build stub test double & load into kind, then deploy chart
docker build -t stub-app:v1 tests\stub
kind load docker-image stub-app:v1 --name platform
helm upgrade --install app applications\platform-app --namespace app-local --create-namespace `
  --values applications\platform-app\envs\local\values.yaml

# 4. Verify endpoints & alerts
curl.exe -fsS -H "Host: api.local" http://localhost:8080/readyz
kubectl apply -f monitoring\alerts\slo-alerts.yaml
```

## AWS Provisioning (Not Applied — Validated Only)

1. Bootstrap remote state: `./scripts/bootstrap-state.sh <unique-eu-bucket> eu-central-1` (no console steps).
2. Uncomment backend block in `infrastructure/environments/aws/main.tf` and run `terraform init -migrate-state && terraform plan`.
3. Apply Layer 2 (`infrastructure/platform/`) and Layer 3 (`infrastructure/app/`) using only the EKS `kubeconfig`.

## Application Deployment, CI/CD & Autoscaling

- **Pipeline (`.github/workflows/ci.yml`):** validates Helm → builds once → scans (Trivy) → generates SBOM (Syft) → signs (Cosign) → pushes to ECR via GitHub OIDC → promotes the **exact `sha256:` digest** through `dev → staging → prod` with GitHub Environment approval and `scripts/promotion-gate.ps1`.
- **GitOps:** Argo CD watches `envs/{dev,staging,prod}/values.yaml` with `ignoreDifferences` on `Rollout.spec.replicas` and `Service.spec.selector` (see [docs/gitops-rollout-note.md](docs/gitops-rollout-note.md)).
- **Autoscaling:** API uses `HorizontalPodAutoscaler` (`min 4 / max 24` prod, `2 / 6` local); workers use KEDA on Redis queue depth (`min 4 / max 84` prod, `1 / 8` local). See [docs/capacity-planning.md](docs/capacity-planning.md).

## Multi-Tenancy & Monitoring

- Add one YAML under `tenants/dedicated/<name>.yaml` and run `.\scripts\provision-tenant.ps1 -TenantFile tenants\dedicated\<name>.yaml` (runs EU residency guard first, then deploys Helm chart and checks Prometheus `platform_io_tenant` label).
- SLO burn-rate alerts (`99.9%` shared = `43.2 min/mo`, `99.95%` dedicated = `21.6 min/mo`), per-tenant PromQL (`monitoring/tenant-queries.promql`), and 8 runbooks live under `monitoring/`.

## Testing & Verification Commands

```powershell
.\scripts\test-worker-keda-and-drain.ps1   # KEDA burst + SIGTERM 12s job drain
.\scripts\test-backup-restore.ps1          # pg_dump, TRUNCATE, restore & row-count check
.\scripts\check-migration-compat.ps1 -MigrationsPath tests\stub\migrations\v3_contract
.\scripts\promotion-gate.ps1 -Namespace app-local -Tenant shared -MaxErrorRate 0.02 -MaxP95Seconds 0.4
terraform -chdir=tests\terraform\eu-residency plan -var="tenant_config_path=tenants/dedicated/acme-eu.yaml"
actionlint .github\workflows\ci.yml .github\workflows\terraform-drift.yml
```

## Known Limitations (Honest Summary)

1. **Test stub, not the real black-box app:** local RPS (`60 RPS/pod`) and restore times (`0.70–0.89 s`) reflect a tiny Python stub and 12 KB DB; re-benchmark on staging EKS with the real image.
2. **Laptop resource limits (`5.95 GB` host RAM / `3.83 GiB` / `4 CPU` Docker VM):** scaled 15x test ran at `4 → 60 RPS` (not `150 → 2,250 RPS`); `8 → 120 RPS` saturated the VM; Argo CD (5 extra pods) drove CPU to `500.09%` and was uninstalled after CRD dry-run validation.
3. **Shared local DB for `beta-eu`:** the local onboarding demo reused `app-local` Postgres/PgBouncer/Redis to fit RAM; AWS provisions dedicated Multi-AZ RDS and ElastiCache per dedicated tenant.
4. **Unrun cloud/external pieces:** AWS `terraform apply`, live GitHub Actions runs, Cosign keyless signing, Fleet Rings 2–3, and the proposed GCP US failover change request.
5. **Single AWS cluster for `dev`/`staging`/`prod`:** intentionally consolidated to stay lean; `docs/roadmap-90-days.md` plans moving `prod` into a separate AWS account.
6. **Black-box startup migrations & Redis `BRPOP`:** cannot rewrite app code; breaking DDL requires expand/contract discipline (`docs/migrations.md`), and hard-killed workers (`OOMKilled`) risk losing an in-flight job unless the app adds reliable queue acks/retries.
