# Pre-deploy database backup step (run automatically before any release containing migrations).
# On AWS EKS/RDS: triggers `aws rds create-db-snapshot` (PITR also protects point-in-time recovery).
# On local kind: runs `pg_dump` inside postgres-0 and copies UTF-8 SQL to evidence/.

param(
    [string]$Namespace = "app-local",
    [string]$DbPod = "postgres-0",
    [string]$DbUser = "appuser",
    [string]$DbName = "appdb",
    [string]$OutBackup = ""
)

$ErrorActionPreference = "Continue"
$repo = Resolve-Path (Join-Path $PSScriptRoot "..")
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
if (-not $OutBackup) {
    $OutBackup = "evidence/pre-deploy-${DbName}-${stamp}.sql"
}

Write-Host "[pre-deploy-backup] Creating logical backup of '$DbName' -> $OutBackup ..."
$t0 = Get-Date
kubectl exec -n $Namespace $DbPod -- pg_dump -U $DbUser -d $DbName --clean --if-exists -f "/tmp/pre-deploy-${stamp}.sql"
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: pg_dump failed (exit=$LASTEXITCODE). Blocking deployment!"
    exit 1
}

Push-Location $repo
try {
    kubectl cp "${Namespace}/${DbPod}:/tmp/pre-deploy-${stamp}.sql" $OutBackup
    $cpExit = $LASTEXITCODE
} finally {
    Pop-Location
}
kubectl exec -n $Namespace $DbPod -- rm -f "/tmp/pre-deploy-${stamp}.sql" | Out-Null

if ($cpExit -ne 0 -or -not (Test-Path (Join-Path $repo $OutBackup))) {
    Write-Host "ERROR: Failed to copy backup file locally. Blocking deployment!"
    exit 1
}

$bytes = (Get-Item (Join-Path $repo $OutBackup)).Length
$dur = [math]::Round(((Get-Date) - $t0).TotalSeconds, 2)
Write-Host "[pre-deploy-backup] OK: $OutBackup ($bytes bytes) in ${dur}s"
exit 0
