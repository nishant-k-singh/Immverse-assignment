# Change Request Addendum: Second Dedicated Stack (Different Cloud, US-West Primary / US-East Failover)

**Status:** **PROPOSED** (`Design only` — not implemented, not provisioned, not tested)

## 1. Objective & Strict EU Data Separation
Add a **dedicated US tenant stack** on a **second cloud provider (Google Cloud Platform — GKE)** with **US-West (`us-west1`) primary** and **US-East (`us-east4`) disaster recovery failover**.
> **Non-negotiable residency boundary:** **EU tenant data (`eu-central-1` / `eu-west-1`) is NEVER replicated to, backed up to, logged in, or failed over into either US region.** The GCP US stack uses its own VPC, IAM, KMS keys, database, Redis, bucket, and Argo CD instance with zero cross-control-plane sharing with EU.

## 2. Reused vs. Provider-Specific Components

| Layer | Reused Unchanged | Replaced for GCP (Layer 1 Only) |
| --- | --- | --- |
| **Application & Platform** | `applications/platform-app/` Helm chart, Argo Rollouts, KEDA, Prometheus rules, `ci.yml` digest promotion logic, `scripts/fleet-rollout.ps1` | Swap `ClusterSecretStore` provider (`aws` → `gcp`), swap Ingress (`alb` → `gce` / Gateway API), swap registry push step (ECR → Artifact Registry) |
| **Terraform Layer 1** | `infrastructure/platform/`, `infrastructure/app/`, `infrastructure/modules/tenant/` (set `data_residency: us`) | New `gcp-networking`, `gcp-gke`, `gcp-data`, `gcp-iam-secrets` modules |

## 3. Target Topology & Component Mapping

- **Networking:** Dedicated GCP VPC per region (`us-west1`, `us-east4`), private GKE nodes, Private Service Access for managed DB/Redis, Cloud NAT, Global HTTPS Load Balancer + Cloud Armor (DNS/anycast front door for failover).
- **Kubernetes:** Regional GKE Standard clusters (3 zones each) in `us-west1` (active, `150→2,250 RPS`) and `us-east4` (warm standby: minimal baseline pods, autoscaling ready on promotion).
- **Database:** Cloud SQL for PostgreSQL **Enterprise Plus (HA)** in `us-west1` with **asynchronous cross-region read replica** in `us-east4` (target RPO `< 1 min`; promotes to primary on regional loss).
- **Redis:** Memorystore for Redis HA in `us-west1` + separate Memorystore instance in `us-east4` (queue state rebuilt / drained on failover; Redis is not synchronously replicated across continents).
- **Secrets & KMS:** GCP Secret Manager + regional Cloud KMS keys (`us-west1` / `us-east4`) synced via External Secrets Operator + Workload Identity.

## 4. Failover, Traffic Switching & Recovery

1. **Declare regional outage:** confirm `us-west1` failure via synthetic checks (not a single pod/zone issue).
2. **Promote DB:** promote `us-east4` Cloud SQL cross-region replica to standalone primary (verify lag/PITR timestamp).
3. **Scale standby:** raise `us-east4` GKE HPA/KEDA replicas to handle full active load; verify `/readyz` against promoted primary.
4. **Switch traffic:** update Cloud DNS / Global Load Balancer backend priority from `us-west1` → `us-east4` (low TTL `60s`, target cutover `< 5 min`; **target RTO `<= 15–30 min`, RPO `<= 1 min`**).
5. **Failback:** rebuild `us-west1` as a new replica of `us-east4`, verify catch-up lag = 0, then execute a planned reverse cutover.

## 5. Risks & Cost Impact (Estimate Only)
- **Biggest risk:** asynchronous DB replica lag causing minor data loss (RPO `<= 1 min`) and unverified warm-standby scale-up. Mitigate with quarterly failover drills.
- **Estimated delta:** adding a warm-standby US GCP dedicated stack roughly adds **`~$2,800–$4,200/mo`** (budgeted separately from the EU AWS baseline).
