"""
Synthetic test stub for local kind verification ONLY.
NOT the real black-box application. Placed under tests/stub/ so applications/
contains only deployment manifests (Helm chart) with no fabricated app code.

Modes:
  MODE=api    -> HTTP server on :8080 (/healthz, /readyz, /metrics, /api/jobs, /api/jobs/stats)
  MODE=worker -> Consumes JSON jobs from Redis list (BRPOP) with SIGTERM drain.
"""

from __future__ import annotations

import json
import os
import queue
import random
import signal
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Optional
from urllib.parse import urlparse

import redis

try:
    import psycopg
except Exception:  # pragma: no cover
    psycopg = None


MODE = os.getenv("MODE", "api").strip().lower()
PORT = int(os.getenv("PORT", "8080"))
METRICS_PORT = int(os.getenv("METRICS_PORT", "8081"))
VERSION = os.getenv("APP_VERSION", "stub-v1")
BAD_RELEASE = os.getenv("BAD_RELEASE", "false").strip().lower() in ("1", "true", "yes")
ERROR_RATE = float(os.getenv("ERROR_RATE", "1.0" if BAD_RELEASE else "0.0"))
INJECT_LATENCY_MS = int(os.getenv("INJECT_LATENCY_MS", "0"))
QUEUE_NAME = os.getenv("QUEUE_NAME", "jobs")
REDIS_HOST = os.getenv("REDIS_HOST", "redis")
REDIS_PORT = int(os.getenv("REDIS_PORT", "6379"))
REDIS_URL = os.getenv("REDIS_URL", "")
DATABASE_URL = os.getenv("DATABASE_URL", "")
DEFAULT_JOB_MS = int(os.getenv("DEFAULT_JOB_MS", "500"))
MAX_JOB_SECONDS = int(os.getenv("MAX_JOB_SECONDS", "60"))
APP_SCHEMA_VERSION = os.getenv("APP_SCHEMA_VERSION", "").strip().lower()  # "", "v1", "v2", "v3"
MIGRATIONS_DIR = os.getenv("MIGRATIONS_DIR", "/app/migrations")
RUN_MIGRATIONS_ON_STARTUP = os.getenv("RUN_MIGRATIONS_ON_STARTUP", "false").strip().lower() in ("1", "true", "yes")

HISTOGRAM_BUCKETS = [0.005, 0.01, 0.025, 0.05, 0.1, 0.2, 0.4, 0.75, 1.0, 2.5, 5.0]

stop_event = threading.Event()
lock = threading.Lock()

# API metrics
req_counts: dict[tuple[str, str, str], int] = {}
hist_buckets = [0] * (len(HISTOGRAM_BUCKETS) + 1)  # last slot is +Inf
hist_sum = 0.0
hist_count = 0
in_flight = 0

# Worker metrics
jobs_processed = 0
jobs_failed = 0
worker_active_job = 0


def log(msg: str) -> None:
    print(f"[{MODE}:{VERSION}] {msg}", flush=True)


def make_redis_client() -> redis.Redis:
    if REDIS_URL:
        return redis.Redis.from_url(REDIS_URL, decode_responses=True, socket_timeout=5)
    return redis.Redis(host=REDIS_HOST, port=REDIS_PORT, decode_responses=True, socket_timeout=5)


# Small per-pod persistent DB connection pool so HTTP requests reuse authenticated
# PgBouncer sessions instead of paying SCRAM-SHA-256 handshake CPU on every request.
_db_pool: "queue.Queue" = queue.Queue(maxsize=4)


def check_postgres() -> bool:
    if not DATABASE_URL or psycopg is None:
        return True
    conn = None
    try:
        try:
            conn = _db_pool.get_nowait()
            if conn.closed:
                conn = None
        except queue.Empty:
            conn = None
        if conn is None:
            # prepare_threshold=None disables client-side prepared statements, which
            # collide across multiplexed backends under PgBouncer transaction pooling.
            conn = psycopg.connect(DATABASE_URL, connect_timeout=2, autocommit=True, prepare_threshold=None)
        with conn.cursor() as cur:
            cur.execute("SELECT 1")
        try:
            _db_pool.put_nowait(conn)
        except queue.Full:
            conn.close()
        return True
    except Exception as exc:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass
        log(f"postgres check failed: {exc}")
        return False


def init_postgres_table() -> None:
    if not DATABASE_URL or psycopg is None:
        return
    try:
        with psycopg.connect(DATABASE_URL, connect_timeout=3, autocommit=True) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    CREATE TABLE IF NOT EXISTS stub_job_results (
                        job_id TEXT PRIMARY KEY,
                        worker_version TEXT NOT NULL,
                        duration_ms INTEGER NOT NULL,
                        completed_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                    )
                    """
                )
        log("postgres table stub_job_results ready")
    except Exception as exc:
        log(f"postgres init skipped/failed: {exc}")


def run_startup_migrations() -> None:
    """Mimics the black-box app running versioned SQL migrations on startup.
    Uses a Postgres advisory lock so multiple pods starting together serialize
    instead of racing on DDL."""
    if not RUN_MIGRATIONS_ON_STARTUP or not DATABASE_URL or psycopg is None:
        return
    order = {"v1": ["v1"], "v2": ["v1", "v2_expand"], "v3": ["v1", "v2_expand", "v3_contract"]}
    folders = order.get(APP_SCHEMA_VERSION, [])
    if not folders:
        return
    try:
        with psycopg.connect(DATABASE_URL, connect_timeout=5, autocommit=True, prepare_threshold=None) as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT pg_advisory_lock(424242)")
                try:
                    cur.execute(
                        """
                        CREATE TABLE IF NOT EXISTS schema_migrations_demo (
                            filename TEXT PRIMARY KEY,
                            applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
                            applied_by TEXT NOT NULL
                        )
                        """
                    )
                    for folder in folders:
                        fpath = os.path.join(MIGRATIONS_DIR, folder)
                        if not os.path.isdir(fpath):
                            continue
                        for fname in sorted(os.listdir(fpath)):
                            if not fname.endswith(".sql"):
                                continue
                            mig_key = f"{folder}/{fname}"
                            cur.execute("SELECT 1 FROM schema_migrations_demo WHERE filename = %s", (mig_key,))
                            if cur.fetchone():
                                log(f"migration already applied: {mig_key}")
                                continue
                            sql = open(os.path.join(fpath, fname), encoding="utf-8").read()
                            log(f"applying startup migration: {mig_key}")
                            cur.execute(sql)
                            cur.execute(
                                "INSERT INTO schema_migrations_demo (filename, applied_by) VALUES (%s, %s)",
                                (mig_key, VERSION),
                            )
                            log(f"applied startup migration: {mig_key}")
                finally:
                    cur.execute("SELECT pg_advisory_unlock(424242)")
    except Exception as exc:
        log(f"startup migration failed: {exc}")
        raise


def query_orders_demo() -> dict:
    """Queries orders_demo according to APP_SCHEMA_VERSION using the per-pod pool
    so schema mismatches fail honestly with real Postgres errors (HTTP 500)."""
    if not DATABASE_URL or psycopg is None:
        return {"version": VERSION, "schema": APP_SCHEMA_VERSION or "none", "rows": []}
    conn = None
    try:
        try:
            conn = _db_pool.get_nowait()
            if conn.closed:
                conn = None
        except queue.Empty:
            conn = None
        if conn is None:
            conn = psycopg.connect(DATABASE_URL, connect_timeout=2, autocommit=True, prepare_threshold=None)
        with conn.cursor() as cur:
            if APP_SCHEMA_VERSION == "v1":
                cur.execute("SELECT id, customer_name, amount_cents FROM orders_demo ORDER BY id LIMIT 10")
                rows = [{"id": r[0], "name": r[1], "amount_cents": r[2]} for r in cur.fetchall()]
            elif APP_SCHEMA_VERSION == "v2":
                cur.execute("SELECT id, COALESCE(full_name, customer_name), amount_cents FROM orders_demo ORDER BY id LIMIT 10")
                rows = [{"id": r[0], "name": r[1], "amount_cents": r[2]} for r in cur.fetchall()]
            else:
                cur.execute("SELECT id, full_name, amount_cents FROM orders_demo ORDER BY id LIMIT 10")
                rows = [{"id": r[0], "name": r[1], "amount_cents": r[2]} for r in cur.fetchall()]
        try:
            _db_pool.put_nowait(conn)
        except queue.Full:
            conn.close()
        return {"version": VERSION, "schema": APP_SCHEMA_VERSION or "v3", "count": len(rows), "rows": rows}
    except Exception:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass
        raise


def record_http_metric(method: str, path: str, status: int, duration_s: float) -> None:
    global hist_sum, hist_count
    with lock:
        key = (method, path, str(status))
        req_counts[key] = req_counts.get(key, 0) + 1
        hist_sum += duration_s
        hist_count += 1
        placed = False
        for i, upper in enumerate(HISTOGRAM_BUCKETS):
            if duration_s <= upper:
                hist_buckets[i] += 1
                placed = True
                break
        if not placed:
            hist_buckets[-1] += 1


def format_api_metrics() -> str:
    lines = [
        "# HELP http_requests_total Total HTTP requests handled.",
        "# TYPE http_requests_total counter",
    ]
    with lock:
        for (method, path, status), val in sorted(req_counts.items()):
            lines.append(
                f'http_requests_total{{method="{method}",path="{path}",status="{status}",version="{VERSION}"}} {val}'
            )
        lines.extend(
            [
                "# HELP http_request_duration_seconds HTTP request latency histogram.",
                "# TYPE http_request_duration_seconds histogram",
            ]
        )
        cumulative = 0
        for i, upper in enumerate(HISTOGRAM_BUCKETS):
            cumulative += hist_buckets[i]
            lines.append(f'http_request_duration_seconds_bucket{{le="{upper}",version="{VERSION}"}} {cumulative}')
        cumulative += hist_buckets[-1]
        lines.append(f'http_request_duration_seconds_bucket{{le="+Inf",version="{VERSION}"}} {cumulative}')
        lines.append(f'http_request_duration_seconds_sum{{version="{VERSION}"}} {hist_sum:.6f}')
        lines.append(f'http_request_duration_seconds_count{{version="{VERSION}"}} {hist_count}')
        lines.extend(
            [
                "# HELP api_in_flight_requests Current in-flight HTTP requests.",
                "# TYPE api_in_flight_requests gauge",
                f'api_in_flight_requests{{version="{VERSION}"}} {in_flight}',
                "# HELP api_bad_release Whether BAD_RELEASE fault injection is enabled.",
                "# TYPE api_bad_release gauge",
                f'api_bad_release{{version="{VERSION}"}} {1 if BAD_RELEASE else 0}',
            ]
        )
    return "\n".join(lines) + "\n"


def format_worker_metrics() -> str:
    with lock:
        lines = [
            "# HELP worker_jobs_processed_total Total jobs processed by this worker.",
            "# TYPE worker_jobs_processed_total counter",
            f'worker_jobs_processed_total{{version="{VERSION}"}} {jobs_processed}',
            "# HELP worker_jobs_failed_total Total jobs failed by this worker.",
            "# TYPE worker_jobs_failed_total counter",
            f'worker_jobs_failed_total{{version="{VERSION}"}} {jobs_failed}',
            "# HELP worker_active_job Whether the worker is currently processing a job.",
            "# TYPE worker_active_job gauge",
            f'worker_active_job{{version="{VERSION}"}} {worker_active_job}',
        ]
    return "\n".join(lines) + "\n"


def make_api_handler(rds: Optional[redis.Redis]):
    class ApiHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *args) -> None:  # noqa: A002
            return  # keep logs clean under load

        def _send_json(self, code: int, payload: dict) -> None:
            body = json.dumps(payload).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _send_text(self, code: int, text: str, content_type: str = "text/plain; version=0.0.4") -> None:
            body = text.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _handle(self, method: str) -> None:
            global in_flight
            start = time.monotonic()
            parsed = urlparse(self.path)
            path = parsed.path

            # Probe and scrape endpoints bypass fault injection and request metrics.
            if path == "/healthz":
                self._send_json(200, {"status": "ok", "version": VERSION})
                return
            if path == "/readyz":
                if stop_event.is_set():
                    self._send_json(503, {"status": "draining", "version": VERSION})
                    return
                redis_ok = True
                if rds is not None:
                    try:
                        rds.ping()
                    except Exception:
                        redis_ok = False
                pg_ok = check_postgres()
                if redis_ok and pg_ok:
                    self._send_json(200, {"status": "ready", "version": VERSION, "redis": redis_ok, "postgres": pg_ok})
                else:
                    self._send_json(503, {"status": "not_ready", "redis": redis_ok, "postgres": pg_ok})
                return
            if path == "/metrics":
                self._send_text(200, format_api_metrics())
                return

            with lock:
                in_flight += 1
            status = 200
            try:
                if INJECT_LATENCY_MS > 0:
                    time.sleep(INJECT_LATENCY_MS / 1000.0)

                if BAD_RELEASE or (ERROR_RATE > 0.0 and random.random() < ERROR_RATE):
                    status = 500
                    self._send_json(500, {"error": "injected failure (BAD_RELEASE)", "version": VERSION})
                    return

                if method == "POST" and path == "/api/jobs":
                    length = int(self.headers.get("Content-Length", "0") or "0")
                    raw = self.rfile.read(length) if length > 0 else b"{}"
                    try:
                        body = json.loads(raw.decode("utf-8") or "{}")
                    except json.JSONDecodeError:
                        body = {}
                    job = {
                        "id": body.get("id") or str(uuid.uuid4()),
                        "sleep_ms": min(int(body.get("sleep_ms", DEFAULT_JOB_MS)), MAX_JOB_SECONDS * 1000),
                        "enqueued_at": time.time(),
                        "api_version": VERSION,
                    }
                    if rds is None:
                        status = 503
                        self._send_json(503, {"error": "redis not configured"})
                        return
                    rds.rpush(QUEUE_NAME, json.dumps(job))
                    status = 202
                    self._send_json(202, {"queued": True, "queue": QUEUE_NAME, "job": job})
                    return

                if method == "GET" and path == "/api/jobs/stats":
                    if rds is None:
                        status = 503
                        self._send_json(503, {"error": "redis not configured"})
                        return
                    depth = int(rds.llen(QUEUE_NAME))
                    completed = int(rds.get("jobs:completed") or 0)
                    last_raw = rds.get("jobs:last_completed")
                    last = json.loads(last_raw) if last_raw else None
                    pg_count = None
                    if DATABASE_URL and psycopg is not None:
                        try:
                            with psycopg.connect(DATABASE_URL, connect_timeout=2) as conn:
                                with conn.cursor() as cur:
                                    cur.execute("SELECT COUNT(*) FROM stub_job_results")
                                    pg_count = cur.fetchone()[0]
                        except Exception:
                            pg_count = None
                    self._send_json(
                        200,
                        {
                            "queue": QUEUE_NAME,
                            "queue_depth": depth,
                            "completed_jobs": completed,
                            "postgres_job_rows": pg_count,
                            "last_completed": last,
                        },
                    )
                    return

                if method == "GET" and path == "/api/orders-demo":
                    try:
                        data = query_orders_demo()
                        self._send_json(200, data)
                    except Exception as exc:
                        status = 500
                        log(f"/api/orders-demo error: {exc}")
                        self._send_json(500, {"error": str(exc), "version": VERSION, "schema": APP_SCHEMA_VERSION})
                    return

                if method == "GET" and path in ("/", "/api/status"):
                    # Light DB ping proves API -> PgBouncer -> Postgres path when configured.
                    db_ok = check_postgres() if DATABASE_URL else None
                    self._send_json(
                        200,
                        {"service": "stub-api", "version": VERSION, "bad_release": BAD_RELEASE, "db_ok": db_ok},
                    )
                    return

                status = 404
                self._send_json(404, {"error": "not found", "path": path})
            finally:
                with lock:
                    in_flight -= 1
                record_http_metric(method, path, status, time.monotonic() - start)

        def do_GET(self) -> None:  # noqa: N802
            self._handle("GET")

        def do_POST(self) -> None:  # noqa: N802
            self._handle("POST")

    return ApiHandler


class FastThreadingHTTPServer(ThreadingHTTPServer):
    # Raise default listen backlog from 5 so burst traffic does not starve probes.
    request_queue_size = 128
    daemon_threads = True


def run_api() -> None:
    init_postgres_table()
    run_startup_migrations()
    rds = make_redis_client() if (REDIS_URL or REDIS_HOST) else None
    server = FastThreadingHTTPServer(("0.0.0.0", PORT), make_api_handler(rds))

    def on_signal(signum, _frame):
        log(f"received signal {signum}; marking /readyz=503 and draining...")
        stop_event.set()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    log(f"starting API stub on :{PORT} (BAD_RELEASE={BAD_RELEASE}, ERROR_RATE={ERROR_RATE}, LATENCY={INJECT_LATENCY_MS}ms)")
    try:
        server.serve_forever()
    finally:
        # Wait briefly for any in-flight HTTP threads before exiting.
        deadline = time.monotonic() + 10
        while in_flight > 0 and time.monotonic() < deadline:
            time.sleep(0.1)
        server.server_close()
        log("API stub shut down cleanly")


def start_worker_metrics_server() -> ThreadingHTTPServer:
    class MetricsHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args) -> None:  # noqa: A002
            return

        def do_GET(self) -> None:  # noqa: N802
            if self.path == "/healthz":
                body = b'{"status":"ok"}\n'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
            elif self.path == "/metrics":
                body = format_worker_metrics().encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; version=0.0.4")
            else:
                body = b"not found\n"
                self.send_response(404)
                self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    srv = ThreadingHTTPServer(("0.0.0.0", METRICS_PORT), MetricsHandler)
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def run_worker() -> None:
    global jobs_processed, jobs_failed, worker_active_job
    init_postgres_table()
    rds = make_redis_client()
    metrics_srv = start_worker_metrics_server()

    def on_signal(signum, _frame):
        log(f"received signal {signum}; will finish active job and exit cleanly...")
        stop_event.set()

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    log(f"starting worker stub consuming Redis list '{QUEUE_NAME}' (metrics on :{METRICS_PORT})")
    while not stop_event.is_set():
        try:
            item = rds.brpop(QUEUE_NAME, timeout=1)
        except Exception as exc:
            log(f"redis brpop error: {exc}")
            time.sleep(1)
            continue

        if item is None:
            continue

        _, payload = item
        started = time.monotonic()
        with lock:
            worker_active_job = 1
        try:
            job = json.loads(payload)
            job_id = job.get("id", "unknown")
            sleep_ms = min(int(job.get("sleep_ms", DEFAULT_JOB_MS)), MAX_JOB_SECONDS * 1000)
            log(f"processing job {job_id} ({sleep_ms} ms)")
            # Do NOT interrupt mid-job on SIGTERM; let active job finish (grace period = 90s).
            time.sleep(sleep_ms / 1000.0)
            duration_ms = int((time.monotonic() - started) * 1000)
            result = {
                "id": job_id,
                "worker_version": VERSION,
                "duration_ms": duration_ms,
                "completed_at": time.time(),
            }
            rds.incr("jobs:completed")
            rds.set("jobs:last_completed", json.dumps(result))
            if DATABASE_URL and psycopg is not None:
                with psycopg.connect(DATABASE_URL, connect_timeout=3, autocommit=True) as conn:
                    with conn.cursor() as cur:
                        cur.execute(
                            """
                            INSERT INTO stub_job_results (job_id, worker_version, duration_ms)
                            VALUES (%s, %s, %s)
                            ON CONFLICT (job_id) DO NOTHING
                            """,
                            (job_id, VERSION, duration_ms),
                        )
            with lock:
                jobs_processed += 1
            log(f"completed job {job_id} in {duration_ms} ms")
        except Exception as exc:
            with lock:
                jobs_failed += 1
            log(f"job failed: {exc}")
        finally:
            with lock:
                worker_active_job = 0

    metrics_srv.shutdown()
    metrics_srv.server_close()
    log("worker stub drained and exited cleanly")


if __name__ == "__main__":
    if MODE == "worker":
        run_worker()
    elif MODE == "api":
        run_api()
    else:
        log(f"unknown MODE={MODE!r}; expected 'api' or 'worker'")
        sys.exit(2)
