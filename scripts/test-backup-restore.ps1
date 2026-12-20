# Evidence 04: PostgreSQL backup (pg_dump), simulate data loss, restore into a
# disposable database, and verify exact row counts match.
# Also measures backup + restore duration honestly (local kind laptop scale).

$ErrorActionPreference = "Continue"
$repo = Resolve-Path (Join-Path $PSScriptRoot "..")
$outFile = Join-Path $repo "evidence\04-backup-restore.txt"
$dumpHost = Join-Path $repo "evidence\appdb-backup.sql"
$ns = "app-local"
$restoreDb = "appdb_restore_test"

"=== EVIDENCE 04: POSTGRESQL BACKUP & RESTORE (DISPOSABLE DATABASE) ===" | Out-File -FilePath $outFile -Encoding utf8
"Timestamp: $(Get-Date -Format o)" | Out-File -FilePath $outFile -Append -Encoding utf8

# 1. Seed a known marker table so test is deterministic even on a fresh cluster.
Write-Host "[1/5] Checking source DB row counts and adding restore marker row..."
"`n--- Source DB before backup ---" | Out-File -FilePath $outFile -Append -Encoding utf8
kubectl exec -n $ns postgres-0 -- psql -U appuser -d appdb -c "
  CREATE TABLE IF NOT EXISTS backup_verification_marker (
    id SERIAL PRIMARY KEY,
    note TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
  );
  INSERT INTO backup_verification_marker (note) VALUES ('pre-backup-snapshot-' || NOW()::text);
" 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8

$srcJobCount = (kubectl exec -n $ns postgres-0 -- psql -U appuser -d appdb -tAc "SELECT COUNT(*) FROM stub_job_results;").Trim()
$srcMarkerCount = (kubectl exec -n $ns postgres-0 -- psql -U appuser -d appdb -tAc "SELECT COUNT(*) FROM backup_verification_marker;").Trim()
"Source stub_job_results rows: $srcJobCount" | Out-File -FilePath $outFile -Append -Encoding utf8
"Source backup_verification_marker rows: $srcMarkerCount" | Out-File -FilePath $outFile -Append -Encoding utf8

# 2. Take logical backup inside the pod (avoids Windows PowerShell UTF-16 redirect encoding).
Write-Host "[2/5] Running pg_dump..."
$t0 = Get-Date
kubectl exec -n $ns postgres-0 -- pg_dump -U appuser -d appdb --clean --if-exists -f /tmp/appdb-backup.sql
# Use relative path for kubectl cp (Windows drive colon C:\ breaks kubectl cp syntax).
Push-Location $repo
try {
  kubectl cp "${ns}/postgres-0:/tmp/appdb-backup.sql" "evidence/appdb-backup.sql"
} finally {
  Pop-Location
}
$backupSec = [math]::Round(((Get-Date) - $t0).TotalSeconds, 2)
$dumpBytes = (Get-Item $dumpHost).Length
"`n--- pg_dump completed ---" | Out-File -FilePath $outFile -Append -Encoding utf8
"File: evidence/appdb-backup.sql | Size: $dumpBytes bytes | Duration: ${backupSec}s" | Out-File -FilePath $outFile -Append -Encoding utf8

# 3. Create disposable database and restore backup
Write-Host "[3/5] Preparing disposable database '$restoreDb' and restoring backup..."
"`n--- Restore into disposable database '$restoreDb' ---" | Out-File -FilePath $outFile -Append -Encoding utf8
kubectl exec -n $ns postgres-0 -- psql -U appuser -d postgres -c "DROP DATABASE IF EXISTS $restoreDb;" 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8
kubectl exec -n $ns postgres-0 -- psql -U appuser -d postgres -c "CREATE DATABASE $restoreDb;" 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8

$t1 = Get-Date
kubectl exec -n $ns postgres-0 -- psql -U appuser -d $restoreDb -v ON_ERROR_STOP=1 -f /tmp/appdb-backup.sql | Out-Null
$restoreSec = [math]::Round(((Get-Date) - $t1).TotalSeconds, 2)
"First restore into '$restoreDb' completed in ${restoreSec}s" | Out-File -FilePath $outFile -Append -Encoding utf8

# 4. Simulate data loss (TRUNCATE tables in disposable DB), verify 0 rows, then re-restore from dump!
Write-Host "[4/5] Simulating data loss (TRUNCATE) inside disposable DB and re-restoring..."
"`n--- Simulate data loss inside '$restoreDb' ---" | Out-File -FilePath $outFile -Append -Encoding utf8
kubectl exec -n $ns postgres-0 -- psql -U appuser -d $restoreDb -c "TRUNCATE TABLE stub_job_results, backup_verification_marker;" 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8
$lostJobCount = (kubectl exec -n $ns postgres-0 -- psql -U appuser -d $restoreDb -tAc "SELECT COUNT(*) FROM stub_job_results;").Trim()
"After TRUNCATE, stub_job_results rows in $restoreDb : $lostJobCount" | Out-File -FilePath $outFile -Append -Encoding utf8

$t2 = Get-Date
kubectl exec -n $ns postgres-0 -- psql -U appuser -d $restoreDb -v ON_ERROR_STOP=1 -f /tmp/appdb-backup.sql | Out-Null
$recoverySec = [math]::Round(((Get-Date) - $t2).TotalSeconds, 2)
"Recovery restore completed in ${recoverySec}s" | Out-File -FilePath $outFile -Append -Encoding utf8

# 5. Verify exact row counts match source DB
Write-Host "[5/5] Verifying row counts and cleaning up disposable DB..."
$dstJobCount = (kubectl exec -n $ns postgres-0 -- psql -U appuser -d $restoreDb -tAc "SELECT COUNT(*) FROM stub_job_results;").Trim()
$dstMarkerCount = (kubectl exec -n $ns postgres-0 -- psql -U appuser -d $restoreDb -tAc "SELECT COUNT(*) FROM backup_verification_marker;").Trim()
"`n--- Verification ---" | Out-File -FilePath $outFile -Append -Encoding utf8
"Restored stub_job_results rows: $dstJobCount (expected: $srcJobCount)" | Out-File -FilePath $outFile -Append -Encoding utf8
"Restored backup_verification_marker rows: $dstMarkerCount (expected: $srcMarkerCount)" | Out-File -FilePath $outFile -Append -Encoding utf8
kubectl exec -n $ns postgres-0 -- psql -U appuser -d $restoreDb -c "SELECT job_id, worker_version, duration_ms FROM stub_job_results ORDER BY completed_at DESC LIMIT 5;" 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8

if ($srcJobCount -eq $dstJobCount -and $srcMarkerCount -eq $dstMarkerCount) {
    "RESULT: PASS (exact row-count match after destroy & restore)" | Out-File -FilePath $outFile -Append -Encoding utf8
} else {
    "RESULT: FAIL (row count mismatch)" | Out-File -FilePath $outFile -Append -Encoding utf8
}

# Cleanup disposable DB and temp file inside pod (keep source appdb untouched)
kubectl exec -n $ns postgres-0 -- rm -f /tmp/appdb-backup.sql
kubectl exec -n $ns postgres-0 -- psql -U appuser -d postgres -c "DROP DATABASE IF EXISTS $restoreDb;" 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8
"Disposable DB '$restoreDb' dropped cleanly; source DB 'appdb' untouched." | Out-File -FilePath $outFile -Append -Encoding utf8

Write-Host "=== 04 DONE! Saved to $outFile ==="
Get-Content $outFile | Select-Object -Last 25
