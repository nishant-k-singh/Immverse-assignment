# 90-Day Platform Roadmap

Realistic sequence from the current validated foundation to a hardened, multi-tenant production platform.

## Days 1–30: First Live AWS Rollout & Supply-Chain Wiring
- Bootstrap the S3 remote state bucket in `eu-central-1` (`scripts/bootstrap-state.sh`) and run `terraform apply` for `infrastructure/environments/aws/`.
- Plug the real black-box image into `.github/workflows/ci.yml`; run live Trivy scan, Syft SBOM, Cosign keyless signing, and `actionlint` in CI.
- Install Argo CD, External Secrets Operator, AWS Load Balancer Controller, Prometheus/Grafana/Alertmanager, and `postgres_exporter`/`redis_exporter` on EKS.
- Benchmark the real black-box API with `tests/load/capacity-ramp.js` on staging EKS nodes; finalize `api.hpa.maxReplicas`, `worker.keda.maxReplicaCount`, and PgBouncer `prepare_threshold` compatibility.
- Execute all 4 core evidence proofs against AWS staging (`2,250 RPS` full scale, ALB canary rollback, RDS PITR restore measuring real RTO).

## Days 31–60: Reliability, Observability & Tenant Automation
- Add **Karpenter** node autoscaling with a warm buffer pool to guarantee 15x node + pod scaling inside 5 minutes without keeping excess peak nodes 24/7.
- Split `prod` into a dedicated AWS account (keeping `dev`/`staging` isolated from production IAM/state blast radius).
- Automate dedicated tenant onboarding via GitHub PR trigger running `infrastructure/modules/tenant` EU residency guard + Terraform apply + Argo CD Application sync (`< 30 min` SLA end-to-end).
- Import Grafana dashboards for SLO burn-rate, per-tenant latency/error breakdown, Redis queue age, and PgBouncer pools; route alerts to PagerDuty/Slack.
- Run first scheduled game day: simulate AZ failure, RDS failover, and failed contract migration recovery.

## Days 61–90: Multi-Cloud DR, FinOps & Security Hardening
- Implement the proposed US second-cloud stack (`docs/change-request-us-regional-failover.md`, strictly isolated from EU tenant data) and run a quarterly failover drill.
- Move steady baseline compute to Graviton (`m7g.xlarge`) + 1-year Savings Plans; add VPC endpoints for S3/ECR to cut NAT egress fees (target 20–25% savings).
- Enforce Kyverno/OPA admission policy requiring Cosign-verified signatures and rejecting `:latest` image tags at admission time.
- Add automated quarterly disposable-RDS restore verification job reporting real RTO/RPO metrics to Prometheus.
- Formalize reliable queue handling (dead-letter queue + visibility timeout review) with the application team to eliminate hard-crash job loss risk.
