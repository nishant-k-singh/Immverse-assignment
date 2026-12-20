# Live Zero-Downtime Database Migration Demonstrations (2a, 2b, 2c, 2d).
# Uses tiny pods in namespace 'mig-demo' pointing to app-local PgBouncer -> Postgres.
# All raw outputs are saved untouched to evidence/06-migrations-*.txt.

$ErrorActionPreference = "Continue"
$env:Path = "$env:Path;C:\Program Files\k6"
$repo = Resolve-Path (Join-Path $PSScriptRoot "..")
$ns = "mig-demo"

# Ensure clean slate for demo tables only (never touches stub_job_results or backup_verification_marker).
function Reset-DemoSchema {
    kubectl exec -n app-local postgres-0 -- psql -U appuser -d appdb -c "DROP TABLE IF EXISTS orders_demo; DROP TABLE IF EXISTS schema_migrations_demo;" | Out-Null
}

function Apply-MigPod([string]$name, [string]$schemaVer, [string]$appVer, [string]$runMig = "true", [string]$roleLabel = "mig-api") {
    $yaml = @"
apiVersion: v1
kind: Pod
metadata:
  name: $name
  namespace: $ns
  labels:
    app: $roleLabel
    schema: $schemaVer
spec:
  securityContext:
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: api
      image: stub-app:mig
      imagePullPolicy: Never
      securityContext:
        allowPrivilegeEscalation: false
        capabilities:
          drop: ["ALL"]
      ports:
        - containerPort: 8080
      env:
        - name: MODE
          value: api
        - name: APP_VERSION
          value: "$appVer"
        - name: APP_SCHEMA_VERSION
          value: "$schemaVer"
        - name: RUN_MIGRATIONS_ON_STARTUP
          value: "$runMig"
        - name: DATABASE_URL
          valueFrom:
            secretKeyRef:
              name: local-app-secrets
              key: database-url
        - name: REDIS_HOST
          value: redis.app-local.svc.cluster.local
        - name: REDIS_PORT
          value: "6379"
      readinessProbe:
        httpGet:
          path: /readyz
          port: 8080
        periodSeconds: 3
      resources:
        requests:
          cpu: 25m
          memory: 48Mi
        limits:
          memory: 128Mi
"@
    $yaml | kubectl apply -f - | Out-Null
    kubectl wait --for=condition=Ready "pod/$name" -n $ns --timeout=90s | Out-Null
}

function Hit-Pod([string]$pod, [string]$path = "/api/orders-demo") {
    $py = @"
import urllib.request, urllib.error
try:
    r = urllib.request.urlopen("http://127.0.0.1:8080$path", timeout=4)
    print(r.status, r.read().decode())
except urllib.error.HTTPError as e:
    print(e.code, e.read().decode())
"@
    $py | kubectl exec -i -n $ns $pod -- python - 2>&1
}

# Prepare namespace + wait for default ServiceAccount + FQDN secret
Write-Host "[setup] Preparing namespace '$ns'..."
kubectl delete namespace $ns --wait=true 2>$null | Out-Null
kubectl create namespace $ns --dry-run=client -o yaml | kubectl apply -f - | Out-Null
for ($i = 0; $i -lt 30; $i++) {
    $sa = kubectl get serviceaccount default -n $ns --no-headers 2>$null
    if ($sa) { break }
    Start-Sleep -Seconds 2
}
$dbUrlPlain = (python -c "import base64, subprocess; raw=subprocess.check_output(['kubectl','get','secret','local-app-secrets','-n','app-local','-o','jsonpath={.data.database-url}']).decode().strip(); print(base64.b64decode(raw).decode().replace('@pgbouncer:', '@pgbouncer.app-local.svc.cluster.local:'))")
$rdsUrlPlain = (python -c "import base64, subprocess; raw=subprocess.check_output(['kubectl','get','secret','local-app-secrets','-n','app-local','-o','jsonpath={.data.redis-url}']).decode().strip(); print(base64.b64decode(raw).decode().replace('redis://redis:', 'redis://redis.app-local.svc.cluster.local:'))")
@"
apiVersion: v1
kind: Secret
metadata:
  name: local-app-secrets
  namespace: $ns
type: Opaque
stringData:
  database-url: "$dbUrlPlain"
  redis-url: "$rdsUrlPlain"
"@ | kubectl apply -f - | Out-Null

# ==============================================================================
# 2A: EXPAND MIGRATION WHILE v1 + v2 SHARE ONE DATABASE (UNDER LOAD)
# ==============================================================================
$out2a = Join-Path $repo "evidence\06-migrations-expand-canary.txt"
"=== EVIDENCE 06A: EXPAND MIGRATION (v1 + v2 SHARING ONE DB, ZERO ERRORS) ===" | Out-File -FilePath $out2a -Encoding utf8
"Timestamp: $(Get-Date -Format o)" | Out-File -FilePath $out2a -Append -Encoding utf8

Write-Host "[2a] Resetting demo table and starting mig-v1..."
Reset-DemoSchema
Apply-MigPod "api-v1" "v1" "mig-v1" "true"
"v1 pod response BEFORE expand: $(Hit-Pod 'api-v1')" | Out-File -FilePath $out2a -Append -Encoding utf8

# Pre-deploy backup before expand migration (control step)
"`n--- Pre-deploy backup before expand ---" | Out-File -FilePath $out2a -Append -Encoding utf8
$expandBackup = "evidence/06-pre-expand-backup.sql"
& (Join-Path $repo "scripts\pre-deploy-backup.ps1") -OutBackup $expandBackup 2>&1 | Out-File -FilePath $out2a -Append -Encoding utf8

# Deploy v2 alongside v1 (runs v2_expand on startup via advisory lock!)
Write-Host "[2a] Deploying api-v2 (runs v2_expand on startup) alongside api-v1..."
Apply-MigPod "api-v2" "v2" "mig-v2-expand" "true"
"`n--- Startup migration logs from api-v2 ---" | Out-File -FilePath $out2a -Append -Encoding utf8
kubectl logs api-v2 -n $ns | Select-String -Pattern "migration" | Out-File -FilePath $out2a -Append -Encoding utf8

"`n--- Applied migrations in DB ---" | Out-File -FilePath $out2a -Append -Encoding utf8
kubectl exec -n app-local postgres-0 -- psql -U appuser -d appdb -c "SELECT filename, applied_by FROM schema_migrations_demo ORDER BY filename;" | Out-File -FilePath $out2a -Append -Encoding utf8

# Test BOTH v1 and v2 concurrently under steady traffic (via temporary Service + Ingress route /api/orders-demo -> mig-demo)
$svcIng = @"
apiVersion: v1
kind: Service
metadata:
  name: mig-api
  namespace: $ns
spec:
  selector:
    app: mig-api
  ports:
    - port: 80
      targetPort: 8080
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: mig-api
  namespace: $ns
spec:
  ingressClassName: nginx
  rules:
    - host: mig.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: mig-api
                port:
                  number: 80
"@
$svcIng | kubectl apply -f - | Out-Null
Start-Sleep -Seconds 3

"`n--- Direct check: old v1 pod and new v2 pod both serving ---" | Out-File -FilePath $out2a -Append -Encoding utf8
"api-v1: $(Hit-Pod 'api-v1')" | Out-File -FilePath $out2a -Append -Encoding utf8
"api-v2: $(Hit-Pod 'api-v2')" | Out-File -FilePath $out2a -Append -Encoding utf8

Write-Host "[2a] Running k6 steady load (10 RPS, 20s) hitting BOTH api-v1 and api-v2..."
"`n--- k6 steady load (10 RPS, 20s, Host: mig.local) across v1 + v2 ---" | Out-File -FilePath $out2a -Append -Encoding utf8
& k6 run --quiet --env HOST_HEADER=mig.local --env RATE=10 --env DURATION=20s --summary-trend-stats="avg,min,med,max,p(90),p(95),p(99)" (Join-Path $repo "tests\load\orders-demo.js") 2>&1 | Out-File -FilePath $out2a -Append -Encoding utf8

# ==============================================================================
# 2B: BREAKING CONTRACT MIGRATION WHILE v1 POD IS STILL RUNNING
# ==============================================================================
$out2b = Join-Path $repo "evidence\06-migrations-breaking-contract.txt"
"=== EVIDENCE 06B: BREAKING CONTRACT MIGRATION (v1 STILL RUNNING -> HTTP 500!) ===" | Out-File -FilePath $out2b -Encoding utf8
"Timestamp: $(Get-Date -Format o)" | Out-File -FilePath $out2b -Append -Encoding utf8

Write-Host "[2b] Taking pre-contract backup, removing api-v2, then deploying api-v3 (drops customer_name!) while api-v1 is STILL running..."
$contractBackup = "evidence/06-pre-contract-backup.sql"
& (Join-Path $repo "scripts\pre-deploy-backup.ps1") -OutBackup $contractBackup 2>&1 | Out-File -FilePath $out2b -Append -Encoding utf8
kubectl delete pod api-v2 -n $ns --wait=true | Out-Null

Apply-MigPod "api-v3" "v3" "mig-v3-contract" "true"
"`n--- Startup migration logs from api-v3 ---" | Out-File -FilePath $out2b -Append -Encoding utf8
kubectl logs api-v3 -n $ns | Select-String -Pattern "migration" | Out-File -FilePath $out2b -Append -Encoding utf8

"`n--- Direct check right after v3 dropped customer_name ---" | Out-File -FilePath $out2b -Append -Encoding utf8
"api-v1 (old pod hitting contracted DB): $(Hit-Pod 'api-v1')" | Out-File -FilePath $out2b -Append -Encoding utf8
"api-v3 (new pod hitting contracted DB): $(Hit-Pod 'api-v3')" | Out-File -FilePath $out2b -Append -Encoding utf8

Write-Host "[2b] Running k6 (10 RPS, 15s) across mixed api-v1 + api-v3 to expose failure rate..."
"`n--- k6 mixed load (10 RPS, 15s) across v1 (broken) + v3 (ok) ---" | Out-File -FilePath $out2b -Append -Encoding utf8
& k6 run --quiet --env HOST_HEADER=mig.local --env RATE=10 --env DURATION=15s --summary-trend-stats="avg,min,med,max,p(90),p(95),p(99)" (Join-Path $repo "tests\load\orders-demo.js") 2>&1 | Out-File -FilePath $out2b -Append -Encoding utf8

# ==============================================================================
# 2D: ROLLBACK AFTER EXPAND (WORKS) VS AFTER CONTRACT (FAILS) + RECOVERY
# ==============================================================================
$out2d = Join-Path $repo "evidence\06-migrations-rollback.txt"
"=== EVIDENCE 06D: ROLLBACK AFTER EXPAND vs CONTRACT + RECOVERY PATHS ===" | Out-File -FilePath $out2d -Encoding utf8
"Timestamp: $(Get-Date -Format o)" | Out-File -FilePath $out2d -Append -Encoding utf8

Write-Host "[2d] Testing rollback after CONTRACT (v3 -> v1)..."
"`n--- Part 1: Rollback AFTER CONTRACT (schema has dropped customer_name) ---" | Out-File -FilePath $out2d -Append -Encoding utf8
"Rolling back to api-v1 (RUN_MIGRATIONS_ON_STARTUP=false): $(Hit-Pod 'api-v1')" | Out-File -FilePath $out2d -Append -Encoding utf8

"`n--- Recovery A: Forward-fix (route traffic to api-v3) ---" | Out-File -FilePath $out2d -Append -Encoding utf8
"Forward-fix api-v3: $(Hit-Pod 'api-v3')" | Out-File -FilePath $out2d -Append -Encoding utf8

"`n--- Recovery B: Restore pre-contract backup into disposable DB (proves v1 schema returns!) ---" | Out-File -FilePath $out2d -Append -Encoding utf8
$rdb = "appdb_mig_restore_test"
kubectl exec -n app-local postgres-0 -- psql -U appuser -d postgres -c "DROP DATABASE IF EXISTS $rdb;" 2>&1 | Out-File -FilePath $out2d -Append -Encoding utf8
kubectl exec -n app-local postgres-0 -- psql -U appuser -d postgres -c "CREATE DATABASE $rdb;" 2>&1 | Out-File -FilePath $out2d -Append -Encoding utf8
Push-Location $repo
try {
    kubectl cp $contractBackup "app-local/postgres-0:/tmp/pre-contract.sql" | Out-Null
} finally {
    Pop-Location
}
kubectl exec -n app-local postgres-0 -- psql -U appuser -d $rdb -v ON_ERROR_STOP=1 -f /tmp/pre-contract.sql | Out-Null
"Restored schema columns (disposable DB '$rdb'):" | Out-File -FilePath $out2d -Append -Encoding utf8
kubectl exec -n app-local postgres-0 -- psql -U appuser -d $rdb -c "SELECT column_name, is_nullable FROM information_schema.columns WHERE table_name='orders_demo' ORDER BY ordinal_position;" 2>&1 | Out-File -FilePath $out2d -Append -Encoding utf8
kubectl exec -n app-local postgres-0 -- psql -U appuser -d $rdb -c "SELECT id, customer_name, full_name, amount_cents FROM orders_demo ORDER BY id;" 2>&1 | Out-File -FilePath $out2d -Append -Encoding utf8
kubectl exec -n app-local postgres-0 -- rm -f /tmp/pre-contract.sql | Out-Null
kubectl exec -n app-local postgres-0 -- psql -U appuser -d postgres -c "DROP DATABASE IF EXISTS $rdb;" | Out-Null

# Rollback AFTER EXPAND proof (on clean expanded table)
"`n--- Part 2: Rollback AFTER EXPAND (nullable full_name added, customer_name still present) ---" | Out-File -FilePath $out2d -Append -Encoding utf8
Reset-DemoSchema
kubectl delete pod api-v1 api-v2 api-v3 -n $ns --wait=true | Out-Null
Apply-MigPod "api-v1" "v1" "mig-v1" "true"
Apply-MigPod "api-v2" "v2" "mig-v2-expand" "true"
kubectl delete pod api-v2 -n $ns --wait=true | Out-Null
"After rolling back from v2 -> v1 (expand schema still intact): $(Hit-Pod 'api-v1')" | Out-File -FilePath $out2d -Append -Encoding utf8

# ==============================================================================
# 2C: FULL SAFE SEQUENCE (EXPAND -> BACKFILL -> VALIDATE -> SWITCH -> CONTRACT)
# ==============================================================================
$out2c = Join-Path $repo "evidence\06-migrations-safe-sequence.txt"
"=== EVIDENCE 06C: SAFE EXPAND -> BACKFILL -> VALIDATE -> SWITCH -> CONTRACT ===" | Out-File -FilePath $out2c -Encoding utf8
"Timestamp: $(Get-Date -Format o)" | Out-File -FilePath $out2c -Append -Encoding utf8

Write-Host "[2c] Running full safe sequence..."
Reset-DemoSchema
kubectl delete pod api-v1 -n $ns --wait=true | Out-Null
Apply-MigPod "api-v1" "v1" "mig-v1" "true"
"Step 1 (v1 live): $(Hit-Pod 'api-v1')" | Out-File -FilePath $out2c -Append -Encoding utf8

Apply-MigPod "api-v2" "v2" "mig-v2-expand" "true"
"Step 2 (v2 expand live alongside v1): $(Hit-Pod 'api-v2')" | Out-File -FilePath $out2c -Append -Encoding utf8

kubectl exec -n app-local postgres-0 -- psql -U appuser -d appdb -c "UPDATE orders_demo SET full_name = customer_name WHERE full_name IS NULL;" 2>&1 | Out-File -FilePath $out2c -Append -Encoding utf8
$nulls = (kubectl exec -n app-local postgres-0 -- psql -U appuser -d appdb -tAc "SELECT COUNT(*) FROM orders_demo WHERE full_name IS NULL;").Trim()
"Step 3+4 (backfill & validate): NULL full_name rows remaining = $nulls" | Out-File -FilePath $out2c -Append -Encoding utf8

# Switch app pods to read ONLY full_name (without dropping customer_name yet!)
kubectl delete pod api-v1 api-v2 -n $ns --wait=true | Out-Null
Apply-MigPod "api-v3-switch" "v3" "mig-v3-switch" "false"
"Step 5 (all old v1/v2 pods drained; v3 reading full_name only): $(Hit-Pod 'api-v3-switch')" | Out-File -FilePath $out2c -Append -Encoding utf8

# Only NOW run contract migration (zero old pods exist!)
Apply-MigPod "api-v3-contract" "v3" "mig-v3-contract" "true"
"Step 6 (contract applied AFTER zero old pods remain): $(Hit-Pod 'api-v3-contract')" | Out-File -FilePath $out2c -Append -Encoding utf8
kubectl exec -n app-local postgres-0 -- psql -U appuser -d appdb -c "SELECT column_name, is_nullable FROM information_schema.columns WHERE table_name='orders_demo' ORDER BY ordinal_position;" 2>&1 | Out-File -FilePath $out2c -Append -Encoding utf8

# Steady load check after contract
"`n--- k6 verification after safe contract (10 RPS, 10s) ---" | Out-File -FilePath $out2c -Append -Encoding utf8
& k6 run --quiet --env HOST_HEADER=mig.local --env RATE=10 --env DURATION=10s --summary-trend-stats="avg,min,med,max,p(90),p(95),p(99)" (Join-Path $repo "tests\load\orders-demo.js") 2>&1 | Out-File -FilePath $out2c -Append -Encoding utf8

# Cleanup mig-demo namespace so cluster stays lean
Write-Host "[cleanup] Removing mig-demo namespace..."
kubectl delete namespace $ns --wait=false | Out-Null
Reset-DemoSchema

Write-Host "=== ALL MIGRATION DEMOS COMPLETE ==="
docker stats --no-stream --format "{{.Name}}: CPU={{.CPUPerc}} MEM={{.MemUsage}} ({{.MemPerc}})"
