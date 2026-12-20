# Cloud-Agnostic, Zero-Downtime Deployment Platform

I built this repo for the Senior DevOps Assignment. I kept it small enough that I can walk through every file, command, and trade-off in a 60-minute review.

The target app is a black box, so `applications/platform-app/` holds only the Helm chart. No app source code lives there. The Python stub under `tests/stub/` exists only so I could run real tests on local `kind`.

## How it fits together

I split the platform into three layers so provider resources stay separate from Kubernetes addons and the app chart:

- Layer 1 (`infrastructure/modules/`, `infrastructure/environments/aws/`): AWS `eu-central-1` VPC, EKS, RDS PostgreSQL, ElastiCache Redis, ECR, KMS, IAM/IRSA, and Secrets Manager.
- Layer 2 (`infrastructure/platform/`, `platform/local/`): Argo Rollouts, KEDA, Prometheus, and optional External Secrets Operator. It takes only a `kubeconfig_path`.
- Layer 3 (`infrastructure/app/`, `applications/platform-app/`): the black-box Helm chart.

I did not create three separate AWS VPC/EKS stacks for `dev`, `staging`, and `prod`. Those are promotion stages (three namespaces and three Helm values files) on one AWS cluster in `eu-central-1`.

Docs to start with:

- [docs/architecture.md](docs/architecture.md): diagram, top 5 risks, startup migration flow, problems I hit.
- [docs/decisions.md](docs/decisions.md): 10 ADRs with rejected options and trade-offs.
- [docs/portability.md](docs/portability.md): what is and is not portable.
- [docs/migrations.md](docs/migrations.md): expand/contract sequence and tooling vs process controls.
- [docs/capacity-planning.md](docs/capacity-planning.md): stub benchmark vs production sizing and sensitivity table.
- [docs/cost-estimate.md](docs/cost-estimate.md): steady-state and peak estimates against the $9k and $16k budgets.
- [docs/roadmap-90-days.md](docs/roadmap-90-days.md): next 90 days of work.
- [docs/change-request-us-regional-failover.md](docs/change-request-us-regional-failover.md): 1-page proposed US failover addendum on GCP.
- [docs/evidence.md](docs/evidence.md): index of all raw logs in `evidence/`.
- [docs/requirement-mapping.md](docs/requirement-mapping.md): every PDF requirement mapped to files and status.
- [docs/gitops-rollout-note.md](docs/gitops-rollout-note.md): why local runs used `kubectl argo rollouts set image`.

## Status table

Status labels: `Run locally`, `Validated only`, `Written only`, `Design only`.

| Area | Path(s) | Status | Result or limit |
| --- | --- | --- | --- |
| Local `kind` cluster + addons (`metrics-server`, `argo-rollouts`, `keda`, `kube-prometheus-stack`, `ingress-nginx`) | `infrastructure/local/`, `platform/local/` | Run locally | Single-node `kind` in a 3.83 GiB / 4-CPU Docker VM |
| Helm chart (`Rollout`, `AnalysisTemplate`, HPA, PDB, KEDA, `ServiceMonitor`, `ExternalSecret`, `NetworkPolicy`) | `applications/platform-app/` | Run locally (`local`) / Validated only (`dev`, `staging`, `prod`) | `helm lint` passes on all 4 values files |
| Single-pod capacity benchmark | `evidence/capacity-measurement-clean.txt`, `docs/capacity-planning.md` | Run locally | Stub ceiling: 60 RPS/pod (`p95 = 76.55 ms`, `0.00%` errors). Re-measure with real image |
| Healthy `v1 -> v2` canary under load (`5 -> 20 -> 50 -> 100%`) | `evidence/01-deploy-under-load-v2.txt` | Run locally | `3,800/3,800` (`0.00%` failed), `p95 = 21.16 ms`, 3/3 `AnalysisRun`s passed |
| `BAD_RELEASE` auto-abort at 5% and rollback | `evidence/02-bad-release-rollback-v3.txt` | Run locally | `22/2,001` (`1.09%` total; about `4.4%` in the 5% window), 0 timeouts, aborted back to `0%` |
| Scaled 15x API load test (`4 -> 60 RPS`) | `evidence/03a-scaled-15x-load-r4.txt` | Run locally | `5,999/5,999` (`0.00%` failed), `p95 = 16.09 ms`, HPA `2 -> 4 -> 2` (`8 -> 120` saturated the VM) |
| KEDA queue burst + worker `SIGTERM` drain | `evidence/03b-keda-and-sigterm-drain.txt`, `evidence/03b-keda-scaledown-check.txt` | Run locally | Scaled `1 -> 8 -> 1`, `32/32` jobs (0 lost); 12 s job finished on `SIGTERM` |
| API `SIGTERM` delete + PDB eviction block | `evidence/05a-api-sigterm-under-load.txt`, `evidence/05b-pdb-eviction-block-v2.txt` | Run locally | `901/901` (`0.00%` failed); Eviction #2 blocked (`429 TooManyRequests`) |
| DB backup and disposable restore (`pg_dump`) | `evidence/04-backup-restore.txt` | Run locally | Restore `0.70-0.89 s` (12 KB stub), `34/34` and `3/3` rows matched |
| Startup DB migrations (expand/contract, breaking, rollback, SQL gate) | `docs/migrations.md`, `evidence/06-migrations-*.txt` | Run locally | Expand: `201/201` (`0%`); breaking: `78/151` (`51.65%` 500s); safe seq: `101/101` (`0%`); expand rollback `200`, contract rollback `500` then forward-fix/restore OK; SQL gate blocks `v3_contract` |
| AWS Terraform (4 modules + 1 `eu-central-1` env + S3 native-lock bootstrap + portable `platform`/`app` layers) | `infrastructure/`, `evidence/b1-terraform-validate.txt` | Validated only | 10/10 passed `fmt -check`, `init -backend=false`, `validate`. No AWS apply |
| EU residency guard (`eu-*` on compute, DB, Redis, backups, logs, replicas) | `infrastructure/modules/tenant/`, `evidence/b3-eu-residency-policy.txt` | Run locally | `acme-eu`: PASS (`exit=0`); `invalid-eu-leak` (`us-east-1`): FAIL (`exit=1`) |
| Tenant onboarding (`beta-eu`) + per-tenant PromQL | `scripts/provision-tenant.ps1`, `monitoring/tenant-queries.promql`, `evidence/b3-tenant-onboarding-v2.txt` | Run locally | `52.1 s` (< 30 min); reused local DB/Redis (AWS isolates RDS/ElastiCache) |
| Fleet rollout halt-on-failure | `scripts/fleet-rollout.ps1`, `evidence/b4-fleet-rollout-halt-v2.txt` | Run locally (Rings 0-1) / Design only (Rings 2-3) | Ring 0 PASS -> Ring 1 fault -> `[HALT]` -> rollback `1/1 Running` |
| Metric promotion gate script | `scripts/promotion-gate.ps1`, `evidence/b5-promotion-gate-v2.txt` | Run locally | Healthy: `exit=0` (`err=0.0000`, `p95=4.8 ms`); strict `0.001s`: `exit=1` |
| CI/CD and drift workflows (`actionlint`, `trivy`, `syft`) | `.github/workflows/*.yml`, `evidence/c2-*.txt` | Validated only (`actionlint` OK) / Run locally (`trivy`, `syft`) | `actionlint 1.7.12` `exit=0`; `trivy 0.77.0` `0` CVEs; `syft 1.58.0` `108` pkgs. Workflows and Cosign not run on GitHub |
| Argo CD GitOps `Application` manifests (`ignoreDifferences`) | `platform/argocd/applications.yaml`, `evidence/b6-argocd-status.txt` | Validated only | CRD dry-run OK; uninstalled locally after 5 pods drove 4-CPU VM to `500.09%` |
| SLO alerts (10 rules) and 8 runbooks | `monitoring/alerts/slo-alerts.yaml`, `monitoring/runbooks/*.md`, `evidence/c1-alerts-validation.txt` | Run locally (alerts loaded) / Written only (runbooks) | 4 rule groups active in Prometheus (`99.9%` / `99.95%` burn rates, `p95 > 400 ms`, queue, migration, DB, Redis) |
| Cost estimate and US second-cloud CR | `docs/cost-estimate.md`, `docs/change-request-us-regional-failover.md` | Design only | About `$4,923/mo` steady, `$10,753/mo` peak est.; US GCP CR marked Proposed (isolated from EU) |

## Real problems I hit and how I fixed them

- PgBouncer prepared-statement bug: under `transaction` pooling, `psycopg3` failed with `prepared statement "_pg3_0" already exists` and caused timeouts. I added `prepare_threshold=None`, a 4-connection pool per pod, and raised `ThreadingHTTPServer.request_queue_size` from `5` to `128` in `tests/stub/app.py`.
- `ingress-nginx` restarts: Evidence 1 (`0.31%` failed) and Evidence 2 (`20.88%` then `10.77%` failed) had timeouts that were not app errors. Checking `evidence/01-02-failure-diagnosis-rootcause.txt` showed `ingress-nginx-controller` had 3 restarts from kubelet `10254/healthz` probe timeouts (`timeout=1s`). I tuned `platform/local/ingress-nginx-values.yaml` (`worker-processes: "2"`, `worker-shutdown-timeout: "30s"`, `proxy-next-upstream` with 3 tries, higher CPU/memory requests, and `timeoutSeconds: 5` probes). After that, controller restarts stayed at 0 and Evidence 1 v2 hit `3,800/3,800` (`0.00%` failed).
- Laptop CPU saturation: my host has `5.95 GB` RAM, so the Docker VM only has `3.83 GiB` and 4 CPUs. Running `8 -> 120 RPS` hit `CPU=354.34%` and `84.96%` failed (`evidence/03a-scaled-15x-load.txt`), so I kept that log and re-ran at `4 -> 60 RPS` (`0.00%` failed, `evidence/03a-scaled-15x-load-r4.txt`). Installing lean Argo CD (5 pods) also pushed the VM to `CPU=500.09%` with API TLS timeouts (`evidence/b6-argocd-status.txt`), so I ran the CRD dry-run check and removed it.
- Trivy action tag change: in `.github/workflows/ci.yml`, I changed `aquasecurity/trivy-action` from `0.28.0` to `v0.36.0` and re-checked both workflow files with `actionlint 1.7.12` (`exit=0`, `evidence/c2-actionlint.txt`). I have not run the workflow on GitHub yet.
- Smaller local bugs I fixed along the way: `USER app` failed `runAsNonRoot: true` until changed to `USER 1000:1000` in `tests/stub/Dockerfile`; KEDA needed `redis.<ns>.svc.cluster.local:6379` across namespaces; `promotion-gate.ps1` needed `or vector(0)` so zero 5xx errors returned `0.0000` instead of an empty vector.

## Repo layout

```text
.
├── .github/workflows/         # ci.yml (build once, scan, SBOM, sign, digest promo), terraform-drift.yml
├── applications/platform-app/ # Black-box Helm chart + envs/{local,dev,staging,prod,local/tenant}/values.yaml
├── docs/                      # architecture, decisions, capacity-planning, cost-estimate, portability,
│                              # migrations, gitops-rollout-note, roadmap-90-days, evidence, requirement-mapping, CR
├── evidence/                  # Raw unedited outputs from all local runs (including earlier attempts)
├── infrastructure/
│   ├── bootstrap/             # One-time S3 remote state bucket (native use_lockfile = true)
│   ├── modules/               # 4 AWS modules (networking, kubernetes, data, identity-secrets) + tenant EU guard
│   ├── environments/aws/      # Single AWS environment (eu-central-1)
│   ├── local/                 # kind-config.yaml
│   ├── platform/              # Portable Layer 2 (kubeconfig only)
│   └── app/                   # Portable Layer 3 (kubeconfig + digest only)
├── monitoring/                # alerts/slo-alerts.yaml, tenant-queries.promql, 8 runbooks/
├── platform/                  # argocd/applications.yaml + local/ lean addon values
├── scripts/                   # setup-kind, bootstrap-state, provision-tenant, fleet-rollout,
│                              # promotion-gate, pre-deploy-backup, check-migration-compat, test-*
├── tenants/                   # shared/shared.yaml + dedicated/{acme-eu,beta-eu}.yaml
└── tests/                     # stub/ (Python test double + v1/v2/v3 SQL), load/ (k6), terraform/eu-residency/
```

## Prerequisites

- Local: Docker Desktop (`>= 4 GB` VM RAM recommended), `kind`, `kubectl`, `helm`, `k6`, `kubectl argo rollouts` plugin, `terraform >= 1.10`, `python 3`.
- Local validators I installed and ran: `actionlint`, `trivy`, `syft`.
- AWS (if applying): AWS CLI and IAM credentials to run `bootstrap-state.sh` and `environments/aws`.

## Quick start (local `kind`)

```powershell
# 1. Create single-node kind cluster and install metrics-server, Prometheus, Argo Rollouts, KEDA
.\scripts\setup-kind.ps1

# 2. Install lean ingress-nginx (NodePort 30080 -> localhost:8080)
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx --namespace ingress-nginx --create-namespace `
  --values platform\local\ingress-nginx-values.yaml --wait

# 3. Build stub image, load into kind, and deploy chart
docker build -t stub-app:v1 tests\stub
kind load docker-image stub-app:v1 --name platform
helm upgrade --install app applications\platform-app --namespace app-local --create-namespace `
  --values applications\platform-app\envs\local\values.yaml

# 4. Check readiness and load alerts
curl.exe -fsS -H "Host: api.local" http://localhost:8080/readyz
kubectl apply -f monitoring\alerts\slo-alerts.yaml
```

## AWS provisioning (Validated only, not applied)

1. Run `./scripts/bootstrap-state.sh <unique-eu-bucket> eu-central-1` to create the encrypted S3 state bucket with native locking. No console steps.
2. Uncomment the backend block in `infrastructure/environments/aws/main.tf` and run `terraform init -migrate-state && terraform plan`.
3. Apply Layer 2 (`infrastructure/platform/`) and Layer 3 (`infrastructure/app/`) with only the EKS `kubeconfig`.

## CI/CD, GitOps, autoscaling, tenants, and monitoring

- CI/CD (`.github/workflows/ci.yml`): lints Helm, builds once, scans with Trivy (`v0.36.0`), builds an SPDX SBOM with Syft, signs with Cosign, pushes to ECR via GitHub OIDC, and promotes the same `sha256:` digest through `dev -> staging -> prod`. Prod requires a GitHub Environment approval. Each stage runs `scripts/promotion-gate.ps1`.
- GitOps: Argo CD watches `envs/{dev,staging,prod}/values.yaml` with `ignoreDifferences` on `Rollout.spec.replicas` and `Service.spec.selector` ([docs/gitops-rollout-note.md](docs/gitops-rollout-note.md)).
- Autoscaling: API uses HPA (`min 4 / max 24` prod, `2 / 6` local). Workers use KEDA on Redis queue depth (`min 4 / max 84` prod, `1 / 8` local). See [docs/capacity-planning.md](docs/capacity-planning.md).
- Tenants: add one file under `tenants/dedicated/<name>.yaml` and run `.\scripts\provision-tenant.ps1 -TenantFile tenants\dedicated\<name>.yaml`. It runs the EU residency precondition first, deploys the Helm chart, and checks `platform_io_tenant` in Prometheus.
- Monitoring: 10 Prometheus alerts cover `99.9%` shared (`43.2 min/mo` budget), `99.95%` dedicated (`21.6 min/mo` budget), `p95 > 400 ms`, queue depth/age, worker failures, canary aborts, migration failures, Postgres connections, and Redis memory. Queries are in `monitoring/tenant-queries.promql` and the 8 runbooks are in `monitoring/runbooks/`.

## Test commands

```powershell
.\scripts\test-worker-keda-and-drain.ps1   # KEDA burst + SIGTERM 12s job drain
.\scripts\test-backup-restore.ps1          # pg_dump, TRUNCATE, restore and row-count check
.\scripts\check-migration-compat.ps1 -MigrationsPath tests\stub\migrations\v3_contract
.\scripts\promotion-gate.ps1 -Namespace app-local -Tenant shared -MaxErrorRate 0.02 -MaxP95Seconds 0.4
terraform -chdir=tests\terraform\eu-residency plan -var="tenant_config_path=tenants/dedicated/acme-eu.yaml"
actionlint .github\workflows\ci.yml .github\workflows\terraform-drift.yml
```

## Known limits

1. The local tests ran against my Python stub (`60 RPS/pod`) and a 12 KB database (`0.70-0.89 s` restore). Re-measure on staging EKS with the real image.
2. My laptop has `5.95 GB` RAM, so Docker Desktop ran at `3.83 GiB` and 4 CPUs. The scaled 15x test ran at `4 -> 60 RPS` (not `150 -> 2,250 RPS`), `8 -> 120 RPS` saturated the VM, and Argo CD was removed after its 5 pods hit `500.09%` CPU.
3. On `kind`, `beta-eu` reused the shared `app-local` Postgres/PgBouncer/Redis to save RAM. On AWS, each dedicated tenant gets its own RDS and ElastiCache.
4. Not run against live external systems: AWS `terraform apply`, GitHub Actions executions, Cosign keyless signing, Fleet Rings 2-3, and the proposed GCP US failover change request.
5. `dev`, `staging`, and `prod` share one AWS cluster by choice to keep the assignment lean. Moving `prod` to a separate AWS account is on [docs/roadmap-90-days.md](docs/roadmap-90-days.md).
6. I cannot change the black-box app's startup migrations or Redis `BRPOP` behavior. Breaking DDL needs expand/contract releases ([docs/migrations.md](docs/migrations.md)), and an `OOMKilled` worker can drop an in-flight job unless the app adds acks and retries.
