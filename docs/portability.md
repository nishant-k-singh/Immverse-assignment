# Portability Matrix: Cloud-Agnostic vs Provider-Specific

This platform separates infrastructure into three layers so moving from **AWS EKS** to **local `kind`** (or another cloud such as GCP GKE / Azure AKS) changes only Layer 1.

## Layer Comparison

| Layer | Repository Path | Portable? | AWS Primary (`eu-central-1`) | Local Target (`kind`) | Second Cloud (e.g., GCP/Azure) |
| --- | --- | --- | --- | --- | --- |
| **Layer 1: Provider Infrastructure** | `infrastructure/modules/{networking,kubernetes,data,identity-secrets}`, `infrastructure/environments/aws/` | **No (provider-specific)** | VPC, NAT, EKS, RDS PostgreSQL, ElastiCache Redis, ECR, KMS, IAM/IRSA, Secrets Manager, S3 state | `kind-config.yaml` (Docker container node) + in-cluster Postgres/PgBouncer/Redis/Secret | Swap 4 modules for VPC/GKE/Cloud SQL/Memorystore/Artifact Registry/Workload Identity |
| **Layer 2: Platform Addons** | `infrastructure/platform/`, `platform/local/` | **Yes (mostly)** | Argo Rollouts, KEDA, Prometheus/Grafana, External Secrets Operator, Argo CD (`helm_release` via `kubeconfig`) | Same addons via `kubeconfig`, lean values (no Grafana/Alertmanager/node-exporter; `ingress-nginx` instead of ALB) | Same Helm releases; swap only `ClusterSecretStore` provider and Ingress controller |
| **Layer 3: Application Chart** | `applications/platform-app/` | **Yes** | `Rollout`, `AnalysisTemplate`, `HPA`, `PDB`, `ScaledObject`, `ServiceMonitor`, `NetworkPolicy` | **Identical chart**, only `envs/local/values.yaml` changes | **Identical chart**, only `envs/<cloud>/values.yaml` changes |
| **CI/CD & Fleet Rollout** | `.github/workflows/`, `scripts/` | **Yes (except auth/registry)** | GitHub Actions + AWS OIDC + ECR + Cosign + Argo CD digest PR | Local `docker build` + `kind load` | Swap OIDC role/registry push step only |

## Explicitly NOT Portable (Must Be Adapted Per Provider)

1. **Networking & Load Balancing**: VPC/subnet CIDR layout, NAT gateways, security groups, and AWS ALB Ingress annotations (`alb.ingress.kubernetes.io/*`, weighted target groups for Argo Rollouts `trafficRouting.alb`). Local `kind` uses `ingress-nginx` (`trafficRouting.nginx`).
2. **Kubernetes Control Plane & Identity**: EKS managed node groups, IRSA/OIDC IAM trust policies, `aws-auth` / EKS access entries, and `metrics-server` TLS (`--kubelet-insecure-tls` is local-only).
3. **Managed Data Services**: RDS PostgreSQL (`manage_master_user_password`, parameter groups, PITR backups, KMS encryption) and ElastiCache Redis (replication group, TLS, auth tokens). Local `kind` uses in-cluster containers with zero HA.
4. **Secrets & Registry**: AWS Secrets Manager + External Secrets Operator `ClusterSecretStore`, KMS key ARNs, ECR immutable repos + lifecycle policies, and S3 Terraform remote state (`use_lockfile = true`).
5. **Observability Plumbing**: CloudWatch Logs retention/exports and IAM roles for shipping logs/metrics. The Prometheus metric names, `AnalysisTemplate` queries, alerts, and Grafana dashboards themselves **are** portable.
6. **Storage Classes**: `gp3` EBS CSI driver on EKS vs `standard` `local-path-provisioner` on `kind`.
