# Capacity Planning and Measured Benchmarks

All numbers distinguish **Measured on local `kind`** (Python test stub inside a 4-CPU, 3.83 GiB Docker Desktop VM) from **Design assumptions** for the black-box production application on AWS EKS. Re-run the single-pod ramp against the real black-box image in staging before finalizing production `maxReplicas`.

## 1. Local Single-Pod Measurement (`Run locally`)

Source: [capacity-measurement-clean.txt](../evidence/capacity-measurement-clean.txt) (HPA pinned to 1 API pod, traffic via `ingress-nginx` to `GET /` with persistent 4-conn DB pool → PgBouncer → PostgreSQL, 15s tiers).

| Target RPS (1 pod) | Actual RPS | Failed % | p95 Latency | Pod CPU | Pod Memory | Docker VM CPU | Result |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 30 | 30.1 | 0.00% | 87.30 ms | 3m | 36 MiB | 74.6% | Pass |
| **60** | **60.0** | **0.00%** | **76.55 ms** | **140m** | **36 MiB** | **49.7%** | **Clean ceiling** |
| 100 | 86.0 | 4.18% | 1.66 s | 121m | 36 MiB | 61.9% | Fail (p95 & errors) |
| 140 | 111.5 | 0.22% | 1.55 s | 598m | 46 MiB | 109.5% | Fail (p95 > 400 ms) |
| 180 | 88.6 | 93.50% | 2.00 s | 598m | 46 MiB | 476.6% | Saturated |

Earlier unoptimized runs are preserved unedited for transparency:
- `evidence/capacity-measurement-unpooled.txt`: without client DB pooling, every request paid a fresh SCRAM-SHA-256 handshake to PgBouncer, saturating the VM at ~83 RPS (`92.11%` errors).
- `evidence/capacity-measurement.txt`: with DB pooling enabled, Python's default `request_queue_size=5` starved `/healthz` above ~60 RPS, causing a kubelet liveness restart (fixed by raising `request_queue_size=128`).
- `evidence/capacity-measurement-tiers.txt`: transitional run while the restarted pod was warming up at `10–30 RPS`; `60 RPS` passed once ready (`p95 = 51.68 ms`, `0.00%` errors).

## 2. API Replica Calculations (Baseline 150 RPS → Peak 2,250 RPS, 15x)

Formula: `raw_pods = ceil(peak_rps / rps_per_pod)`, `target_pods = ceil(raw_pods * 1.30)` (30% headroom for AZ loss, rolling surge, and traffic spikes).

| Basis | RPS / Pod | Raw Pods @ 150 RPS | Raw Pods @ 2,250 RPS | With 30% Headroom @ 2,250 RPS | Status |
| --- | ---: | ---: | ---: | ---: | --- |
| Earlier design assumption | 150 | 1 | 15 | **20 pods** (`maxReplicas: 24` in `envs/prod/values.yaml`) | Assumption (re-measure with real image) |
| **Measured stub ceiling (this laptop)** | **60** | **3** | **38** | **49 pods** | **Measured for Python stub on this laptop only** |

**Why the gap?** Our test stub uses Python's stdlib `ThreadingHTTPServer` (single process, GIL-bound, synchronous DB ping per request). A compiled or multi-worker production API (Go/Node/Gunicorn+uvicorn) typically sustains 150–400+ RPS/pod, which is why `envs/prod/values.yaml` keeps `minReplicas: 4, maxReplicas: 24` as the current design assumption. **Action before prod launch:** re-run `tests/load/capacity-ramp.js` against the real black-box image on staging EKS nodes and update `api.hpa.maxReplicas` accordingly.

### Sensitivity Table: API Throughput vs. Compute Cost (`eu-central-1` Estimates)

Assumptions for rough compute sensitivity (estimates only, NOT AWS billing):
- Worker node: `m6i.xlarge` (4 vCPU, 16 GiB RAM, `~$175/month` on-demand in `eu-central-1` Frankfurt; ~12 API pods/node after DaemonSets/system reserves at `250m` CPU / `256Mi` RAM requests, with 25%–30% scheduling buffer).
- Non-compute baseline + peak managed services (EKS control plane, Multi-AZ RDS, Multi-AZ ElastiCache, ALB, NAT, ECR, Secrets Manager, CloudWatch/Prometheus storage): roughly **`~$3,200/mo` normal** and **`~$4,800/mo` peak** (itemized in Phase C `docs/cost-estimate.md`).
- Peak burst compute is billed only during peak hours in practice; table shows **worst-case 24/7 peak fleet cost** as a conservative upper bound against the **USD 9,000 normal / USD 16,000 peak** budgets.

| Assumed Real App Throughput | Peak API Pods (+30% Headroom) | Peak API Nodes (`m6i.xlarge`) | Monthly API Compute (if held 24/7 at peak) | Total Est. w/ Non-API Services (Normal / 24/7 Peak) | Fits Budget? (`$9k` / `$16k`) |
| ---: | ---: | ---: | ---: | ---: | --- |
| **60 RPS/pod** *(measured stub, laptop)* | 49 pods | ~5 nodes (+1 AZ headroom = 6) | `~$1,050/mo` | `~$3,550` / `~$5,850` *(+ ~7–9 worker nodes at 84 workers ≈ `+$1,575` → `~$7,425`)* | **Yes** (comfortably under both) |
| **100 RPS/pod** | 30 pods | ~3 nodes (+1 AZ headroom = 4) | `~$700/mo` | `~$3,550` / `~$7,075` (incl. peak workers) | **Yes** |
| **150 RPS/pod** *(current prod assumption)* | 20 pods | ~2 nodes (+1 AZ headroom = 3) | `~$525/mo` | `~$3,550` / `~$6,900` (incl. peak workers) | **Yes** |

*Takeaway:* Even at the conservative 60 RPS/pod stub throughput **held at 15x peak 24/7**, compute stays well inside the USD 16,000 peak ceiling — leaving headroom for dedicated EU tenant stacks, Multi-AZ RDS upgrades, and managed observability. Exact itemized steady-state and peak tables (including dedicated tenants) will be detailed in `docs/cost-estimate.md` (Phase C).

**Meeting the 5-minute 15x target:**
- API HPA (`autoscaling/v2`): `scaleUp.stabilizationWindowSeconds: 0`, scaling `+100%` or `+4 pods` every `30s` (whichever is larger). Going `4 → 8 → 16 → 24` takes ~90 seconds once nodes exist; going `4 → 8 → 16 → 32 → 50` takes ~2 minutes.
- Measured locally (`evidence/03a-scaled-15x-load-r4.txt`, scaled `4 → 60 RPS`): HPA scaled `2 → 4` pods in **~17 seconds** after CPU hit `116%/65%`, with **`0.00%` error rate** and **`p95 = 16.09 ms`**.
- **Bottleneck warning:** On AWS EKS, cold EC2 node provisioning takes 60–90 s. Keeping warm headroom (e.g., 1–2 extra nodes or Karpenter fast-launch pool) ensures the full 15x burst completes well inside the 5-minute budget.

## 3. Worker Replica Calculations (20,000 jobs/hour, up to 60 s/job)

Using Little's Law: `L = λ × W`

- Arrival rate: `λ = 20,000 jobs / 3,600 s = 5.56 jobs/s`
- Worst-case service time: `W = 60 s`
- Required concurrent job slots: `L = 5.56 × 60 = 333.3 ≈ 334 concurrent jobs`

| Worker Concurrency Assumption | Raw Workers @ Peak | With ~20% Burst Headroom | KEDA `maxReplicaCount` |
| ---: | ---: | ---: | ---: |
| 1 job/pod (sequential stub) | 334 pods | 400 pods | Too expensive for small pods |
| **4 jobs/pod (design target)** | **83.3 → 84 pods** | **~100 pods** | **`84`** in `envs/prod/values.yaml` (bump to `100` if backlog spikes) |

- Queue trigger (KEDA): `listLength: "4"` (adds 1 worker per 4 queued jobs).
- Measured locally (`evidence/03b-keda-and-sigterm-drain.txt`): 32 jobs × 2.5 s scaled `app-worker` from **`1 → 4 → 8` pods**, completing **32/32 jobs (0 lost)** in ~32 seconds.
- **Drain safety:** `terminationGracePeriodSeconds: 90` (> 60 s max job time + 30 s buffer) and `maxUnavailable: 0` prevent killing in-flight jobs during rollouts or scale-down. Verified locally with a 12 s active job surviving `SIGTERM` and writing to PostgreSQL.

## 4. Database Connections and PgBouncer Pooling

Without a pooler, horizontal scaling quickly exhausts PostgreSQL `max_connections`:

| Component | Without PgBouncer (Peak) | With PgBouncer (`transaction` mode) |
| --- | ---: | ---: |
| API pods (assumption: 20 pods × 10 conns) | 200 | 200 client conns |
| API pods (measured stub: 49 pods × 10 conns) | 490 | 490 client conns |
| Worker pods (84 pods × 4 conns) | 336 | 336 client conns |
| **Total DB connections** | **536–826 (exceeds default RDS `db.m6g.large` limit ~640!)** | **Multiplexed to ~40–60 backend connections** |

- PgBouncer runs in `transaction` pooling mode (`max_client_conn = 1000`, `default_pool_size = 40` per DB in prod).
- **Important app constraint caught live:** clients using transaction-pooled PgBouncer MUST disable client-side prepared statements (we hit `prepared statement "_pg3_0" already exists` in `psycopg3` during Evidence Run 1 and fixed it with `prepare_threshold=None`). Check this setting for the real black-box app before enabling PgBouncer transaction mode; otherwise use `session` mode or RDS Proxy.

## 5. Redis Capacity (Queue + Basic State)

- Peak enqueue/dequeue rate: `5.56 jobs/s` (~11–20 Redis ops/s with `RPUSH`/`BRPOP` + stats). Even at 10x burst, Redis handles > 50,000 ops/s on a single small node (`cache.t4g.medium` / `cache.r6g.large`).
- Memory estimate: assuming 4 KB/job payload and 100,000 queued jobs during an outage ≈ `400 MB` (+ overhead/AOF buffer ≈ `< 2 GB`). A Multi-AZ replication group with `cache.r7g.large` (13 GB) or `cache.t4g.medium` (3 GB) provides ample headroom.
- Durability caveat: Redis lists (`RPUSH`/`BRPOP`) do not provide native ACK/visibility timeouts; if a worker pod is OOMKilled mid-job (not graceful `SIGTERM`), that job is lost unless the black-box app uses reliable queues (`LMOVE` processing list) or idempotent retries.
