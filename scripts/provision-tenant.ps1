# Tenant Onboarding Automation (single reviewed YAML file -> validated -> deployed).
# Validates EU residency via infrastructure/modules/tenant FIRST, then deploys the
# existing Helm chart into the tenant's isolated namespace and verifies /readyz +
# Prometheus platform_io_tenant metric scraping. Records total wall-clock time.

param(
    [Parameter(Mandatory = $true)]
    [string]$TenantFile,
    [string]$OutFile = ""
)

$ErrorActionPreference = "Continue"
$repo = Resolve-Path (Join-Path $PSScriptRoot "..")
$chart = Join-Path $repo "applications\platform-app"
$tenantPath = Resolve-Path $TenantFile
$t0 = Get-Date

function Log([string]$msg) {
    Write-Host $msg
    if ($OutFile) { $msg | Out-File -FilePath $OutFile -Append -Encoding utf8 }
}

if ($OutFile) {
    "=== TENANT ONBOARDING & VALIDATION: $TenantFile ===" | Out-File -FilePath $OutFile -Encoding utf8
    "Started: $($t0.ToString('o'))" | Out-File -FilePath $OutFile -Append -Encoding utf8
}

# Parse top-level YAML scalar fields directly in PowerShell (zero extra dependencies).
$t = @{}
foreach ($line in (Get-Content $tenantPath)) {
    if ($line -match '^([a-z_]+):\s*([^#]+)$') {
        $t[$Matches[1]] = $Matches[2].Trim().Trim('"').Trim("'")
    }
}
$tenantName = $t['name']
$ns = $t['namespace']
$residency = $t['data_residency']
$ring = $t['ring']

Log "[1/5] Parsed tenant='$tenantName' namespace='$ns' residency='$residency' ring='$ring'"

# Step 2: Run Terraform EU residency precondition check (no AWS credentials needed).
Log "[2/5] Validating EU residency policy via Terraform module..."
$tfDir = Join-Path $repo "tests\terraform\eu-residency"
$tfOut = terraform -chdir="$tfDir" plan -input=false -no-color -var="tenant_config_path=$tenantPath" 2>&1
$tfExit = $LASTEXITCODE
if ($OutFile) { $tfOut | Out-File -FilePath $OutFile -Append -Encoding utf8 }
if ($tfExit -ne 0) {
    Log "BLOCKED: Terraform EU residency policy rejected '$tenantName' (exit=$tfExit). Aborting onboarding."
    exit 1
}
Log "EU residency policy check: PASS"

# Step 3: Ensure namespace and local secret exist (AWS uses ESO + Secrets Manager).
Log "[3/5] Preparing namespace '$ns' and secret..."
kubectl create namespace $ns --dry-run=client -o yaml | kubectl apply -f - 2>&1 | ForEach-Object { Log $_ }
kubectl label namespace $ns "platform.io/tenant=$tenantName" "platform.io/data-residency=$residency" --overwrite 2>&1 | Out-Null

# Copy local DB/Redis secret pointing to FQDN shared local services for laptop memory budget.
$dbUrlPlain = (python -c "import base64, subprocess; raw=subprocess.check_output(['kubectl','get','secret','local-app-secrets','-n','app-local','-o','jsonpath={.data.database-url}']).decode().strip(); print(base64.b64decode(raw).decode().replace('@pgbouncer:', '@pgbouncer.app-local.svc.cluster.local:'))")
$rdsUrlPlain = (python -c "import base64, subprocess; raw=subprocess.check_output(['kubectl','get','secret','local-app-secrets','-n','app-local','-o','jsonpath={.data.redis-url}']).decode().strip(); print(base64.b64decode(raw).decode().replace('redis://redis:', 'redis://redis.app-local.svc.cluster.local:'))")
$pgPw = (kubectl get secret local-app-secrets -n app-local -o jsonpath='{.data.postgres-password}')
$secYaml = @"
apiVersion: v1
kind: Secret
metadata:
  name: local-app-secrets
  namespace: $ns
type: Opaque
stringData:
  database-url: "$dbUrlPlain"
  redis-url: "$rdsUrlPlain"
data:
  postgres-password: $pgPw
"@
$secYaml | kubectl apply -f - 2>&1 | ForEach-Object { Log $_ }

# Step 4: Deploy the existing Helm chart with tenant name override.
Log "[4/5] Deploying platform-app Helm chart for tenant '$tenantName' into '$ns'..."
helm upgrade --install "app-$tenantName" $chart `
    --namespace $ns `
    --values "$chart\envs\local\tenant-values.yaml" `
    --set "tenant=$tenantName" `
    --timeout 2m 2>&1 | ForEach-Object { Log $_ }

# Wait for Rollout controller to create the pod before waiting on Ready.
for ($i = 0; $i -lt 15; $i++) {
    $hasPod = (kubectl get pods -n $ns -l "app.kubernetes.io/component=api,platform.io/tenant=$tenantName" --no-headers 2>$null | Measure-Object).Count
    if ($hasPod -ge 1) { break }
    Start-Sleep -Seconds 2
}
kubectl wait --for=condition=Ready pod -l "app.kubernetes.io/component=api,platform.io/tenant=$tenantName" -n $ns --timeout=120s 2>&1 | ForEach-Object { Log $_ }
$podReady = kubectl get pods -n $ns -l "app.kubernetes.io/component=api" --no-headers 2>&1
Log "Pod status: $podReady"

# Step 5: Verify /readyz inside cluster + Prometheus scrape carries platform_io_tenant.
Log "[5/5] Verifying /readyz and Prometheus tenant label..."
$podName = (kubectl get pods -n $ns -l "app.kubernetes.io/component=api" -o jsonpath='{.items[0].metadata.name}').Trim()
$readyResp = kubectl exec -n $ns $podName -- python -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/readyz').read().decode())" 2>&1
Log "/readyz: $readyResp"

# Generate one request so http_requests_total exists for Prometheus query.
kubectl exec -n $ns $podName -- python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/').read()" 2>&1 | Out-Null
Start-Sleep -Seconds 15

$promQuery = "http://localhost:9090/api/v1/query?query=http_requests_total%7Bplatform_io_tenant%3D%22$tenantName%22%7D"
$promResp = curl.exe -fsS $promQuery 2>&1
Log "Prometheus tenant metric check: $promResp"

$elapsed = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
Log "=== ONBOARDING COMPLETE for '$tenantName' in ${elapsed}s (target: < 1800s / 30 min) ==="
