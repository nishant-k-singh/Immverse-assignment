# Monthly Cost Estimate (Estimates Only — NOT AWS Billing)

Region: **AWS `eu-central-1` (Frankfurt)**, On-Demand pricing (conservative — no Savings Plans/Reserved Instance discounts applied yet). Budget limits from PDF: **USD 9,000/month normal**, **USD 16,000/month peak**.

> All unit rates below are approximate public AWS list estimates for planning and comparison only, **not** live invoices or AWS Pricing Calculator exports.

## 1. Shared Platform + 2 Dedicated EU Tenants (Itemized Estimate)

| Category | Resource & Quantity (Steady State → Peak) | Est. Unit Cost / Mo | Steady State / Mo | Peak (Held 24/7) / Mo |
| --- | --- | ---: | ---: | ---: |
| **EKS Control Plane** | 1 cluster (`eu-central-1`) | `$73` | `$73` | `$73` |
| **EKS Compute (Shared)** | `m6i.xlarge` (4 vCPU, 16 GiB): 3 nodes normal → 12 nodes peak (covers ~20–49 API pods + ~84 workers) | `$175` | `$525` | `$2,100` |
| **EKS Compute (2 Dedicated Tenants)** | `m6i.xlarge`: 2 nodes/tenant normal (4) → 4 nodes/tenant peak (8) | `$175` | `$700` | `$1,400` |
| **Load Balancing (ALB)** | 1 shared + 2 dedicated ALBs + LCU usage | `$25–$120` | `$120` | `$450` |
| **RDS PostgreSQL (Shared)** | `db.m6g.large` Multi-AZ (200 GB gp3) → scaled `db.m6g.xlarge` Multi-AZ at peak | `$340 / $680` | `$380` | `$760` |
| **RDS PostgreSQL (2 Dedicated)** | 2 × `db.m6g.large` Multi-AZ (200 GB gp3 each) → `db.m6g.xlarge` peak | `$380 / $760` | `$760` | `$1,520` |
| **ElastiCache Redis (Shared + 2 Dedicated)** | 3 × replication group (`cache.r7g.large` × 2 nodes Multi-AZ) | `~$350/group` | `$1,050` | `$1,050` |
| **Networking (NAT + Transfer)** | 3 NAT gateways (1/AZ) + inter-AZ / egress transfer (normal → 15x burst) | `~$45/NAT` + GB | `$350` | `$1,350` |
| **ECR + KMS + Secrets Manager** | ECR storage/scanning, 1 EU KMS key, secrets, S3 TF state | — | `$65` | `$100` |
| **Observability (Prometheus + CloudWatch)** | Managed/self-hosted Prometheus EBS + CloudWatch EKS/RDS logs (30d retention, EU only) | — | `$650` | `$1,400` |
| **Backups & Snapshots** | RDS automated PITR (14–30d) + pre-migration snapshots + Redis snapshots (EU only) | `~$0.095/GB` | `$250` | `$550` |
| **Total Estimated Monthly Cost** | **Shared + 2 Dedicated EU Tenants** | — | **`~$4,923/mo`** | **`~$10,753/mo`** |
| **PDF Budget Ceiling** | | — | **`$9,000/mo`** | **`$16,000/mo`** |
| **Remaining Headroom** | | — | **`~$4,077` (45%)** | **`~$5,247` (33%)** |

*(Note: Even if the real app matches the unoptimized `60 RPS/pod` Python stub and needs 49 peak API pods, adding ~3–4 extra `m6i.xlarge` nodes adds `~$700/mo` — still comfortably inside `$16,000/mo`.)*

## 2. Biggest Cost Drivers

1. **Managed Multi-AZ Databases & Redis (`~$2,190/mo` steady, `~$3,330/mo` peak):** RDS + ElastiCache for shared + 2 dedicated tenants represent ~45% of baseline spend.
2. **EKS Burst Compute (`$1,225/mo` steady → `$3,500/mo` peak if held 24/7):** Driven primarily by up to 84 workers (`20,000 jobs/hr × 60 s`) plus API headroom.
3. **Observability & Data Transfer (`~$1,000/mo` steady → `$2,750/mo` peak):** CloudWatch ingestion and cross-AZ/NAT egress scale sharply with 15x traffic.

## 3. Concrete Optimization Levers (No Reliability Loss)

- **1-Year Compute Savings Plan / Graviton (`m7g.xlarge`):** ~20–30% lower EKS node cost for steady baseline nodes.
- **Scale workers cleanly down to baseline (`minReplicaCount: 4`):** Actual peak usually runs a few hours/day, not 730 hrs/month — cutting burst compute spend dramatically.
- **VPC Gateway/Interface Endpoints:** Add S3 and ECR VPC endpoints so container pulls and backups avoid NAT gateway per-GB fees.
- **Log filtering & shorter retention for `dev`/`staging`:** Drop noisy health-check access logs from CloudWatch ingestion and retain `dev` logs 7 days vs 30 days in `prod`.
- **Dedicated-tenant pricing note:** Each additional dedicated EU tenant adds roughly **`~$1,100–$1,600/mo`** (dedicated Multi-AZ RDS + Redis + baseline nodes + ALB). Price dedicated tiers accordingly.
