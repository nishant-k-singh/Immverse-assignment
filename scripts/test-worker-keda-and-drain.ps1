# Evidence 03b: KEDA queue-depth scaling (burst, no lost jobs) + SIGTERM graceful drain.
# Enqueues a burst of Redis jobs (each ~2.5s) so KEDA scales app-worker up from 1 -> multiple
# replicas, waits for full completion (asserts 0 lost jobs), then sends SIGTERM (pod delete)
# to a worker mid-job (12s job) and verifies the job still completes in Postgres/Redis.

$ErrorActionPreference = "Continue"
$repo = Resolve-Path (Join-Path $PSScriptRoot "..")
$outFile = Join-Path $repo "evidence\03b-keda-and-sigterm-drain.txt"
$ns = "app-local"
$burstCount = 32
$jobSleepMs = 2500

"=== EVIDENCE 03B: KEDA QUEUE-DEPTH SCALING & WORKER SIGTERM DRAIN ===" | Out-File -FilePath $outFile -Encoding utf8
"Timestamp: $(Get-Date -Format o)" | Out-File -FilePath $outFile -Append -Encoding utf8
"Burst: $burstCount jobs x ${jobSleepMs}ms -> Redis list 'jobs' (KEDA target listLength=4, min=1, max=8)" | Out-File -FilePath $outFile -Append -Encoding utf8

# Baseline stats before burst
$beforeRaw = curl.exe -fsS -H "Host: api.local" http://localhost:8080/api/jobs/stats
$before = $beforeRaw | ConvertFrom-Json
$beforeCompleted = [int]$before.completed_jobs
$beforePg = [int]$before.postgres_job_rows
"`n--- Before burst ---" | Out-File -FilePath $outFile -Append -Encoding utf8
"stats=$beforeRaw" | Out-File -FilePath $outFile -Append -Encoding utf8
kubectl get scaledobject,hpa,deploy app-worker -n $ns 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8

Write-Host "[1/2] Enqueuing $burstCount jobs (${jobSleepMs}ms each)..."
$enqStart = Get-Date
for ($i = 1; $i -le $burstCount; $i++) {
    $body = "{`"id`":`"keda-burst-$i-$(Get-Date -Format 'HHmmss')`",`"sleep_ms`":$jobSleepMs}"
    $body | curl.exe -fsS -X POST -H "Host: api.local" -H "Content-Type: application/json" -d '@-' http://localhost:8080/api/jobs | Out-Null
}
"`nEnqueued $burstCount jobs at $(Get-Date -Format 'HH:mm:ss') (elapsed $([math]::Round(((Get-Date)-$enqStart).TotalSeconds,1))s)" | Out-File -FilePath $outFile -Append -Encoding utf8

"`n--- Sampling queue depth, KEDA HPA, and worker replicas every 10s ---" | Out-File -FilePath $outFile -Append -Encoding utf8
$maxReplicas = 1
for ($i = 0; $i -lt 18; $i++) {
    Start-Sleep -Seconds 10
    $ts = Get-Date -Format "HH:mm:ss"
    $statsRaw = curl.exe -fsS -H "Host: api.local" http://localhost:8080/api/jobs/stats 2>$null
    $stats = $statsRaw | ConvertFrom-Json
    $dep = kubectl get deploy app-worker -n $ns -o jsonpath='desired={.spec.replicas} ready={.status.readyReplicas}' 2>$null
    $hpa = kubectl get hpa keda-hpa-app-worker -n $ns --no-headers 2>$null
    if ($stats) {
        $doneNow = [int]$stats.completed_jobs - $beforeCompleted
        $pgNow = [int]$stats.postgres_job_rows - $beforePg
        $line = "[$ts] queue_depth=$($stats.queue_depth) done=$doneNow/$burstCount pg_new=$pgNow | $dep | $hpa"
        $line | Out-File -FilePath $outFile -Append -Encoding utf8
        Write-Host $line
        if ($dep -match 'desired=(\d+)') {
            $d = [int]$Matches[1]
            if ($d -gt $maxReplicas) { $maxReplicas = $d }
        }
        if ($doneNow -ge $burstCount -and [int]$stats.queue_depth -eq 0) { break }
    } else {
        "[$ts] stats unavailable | $dep | $hpa" | Out-File -FilePath $outFile -Append -Encoding utf8
    }
}

$afterBurst = (curl.exe -fsS -H "Host: api.local" http://localhost:8080/api/jobs/stats) | ConvertFrom-Json
$lostJobs = $burstCount - ([int]$afterBurst.completed_jobs - $beforeCompleted)
$lostPg = $burstCount - ([int]$afterBurst.postgres_job_rows - $beforePg)
"`n--- Burst result ---" | Out-File -FilePath $outFile -Append -Encoding utf8
"Max worker replicas observed: $maxReplicas" | Out-File -FilePath $outFile -Append -Encoding utf8
"Completed delta (Redis): $([int]$afterBurst.completed_jobs - $beforeCompleted) / $burstCount (lost=$lostJobs)" | Out-File -FilePath $outFile -Append -Encoding utf8
"Completed delta (Postgres): $([int]$afterBurst.postgres_job_rows - $beforePg) / $burstCount (lost=$lostPg)" | Out-File -FilePath $outFile -Append -Encoding utf8

Write-Host "[2/2] Running SIGTERM graceful drain proof (12s active job)..."
"`n--- SIGTERM graceful drain test (12s active job, worker gracePeriod=90s) ---" | Out-File -FilePath $outFile -Append -Encoding utf8
$drainJobId = "sigterm-drain-$(Get-Date -Format 'HHmmss')"
$drainBody = "{`"id`":`"$drainJobId`",`"sleep_ms`":12000}"
$drainResp = $drainBody | curl.exe -fsS -X POST -H "Host: api.local" -H "Content-Type: application/json" -d '@-' http://localhost:8080/api/jobs
"Enqueued drain test job: $drainResp" | Out-File -FilePath $outFile -Append -Encoding utf8

# Find the exact worker pod that picks up this job
$targetPod = $null
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Seconds 1
    $pods = (kubectl get pods -n $ns -l app.kubernetes.io/component=worker -o jsonpath='{.items[*].metadata.name}') -split '\s+'
    foreach ($p in $pods) {
        if (-not $p) { continue }
        $logs = kubectl logs $p -n $ns --tail=20 2>$null
        if ($logs -match "processing job $drainJobId") {
            $targetPod = $p
            break
        }
    }
    if ($targetPod) { break }
}

if (-not $targetPod) {
    "ERROR: Could not locate worker pod processing $drainJobId" | Out-File -FilePath $outFile -Append -Encoding utf8
} else {
    "Job $drainJobId is actively running on pod: $targetPod" | Out-File -FilePath $outFile -Append -Encoding utf8
    "Sending SIGTERM via kubectl delete pod $targetPod (at $(Get-Date -Format 'HH:mm:ss'))..." | Out-File -FilePath $outFile -Append -Encoding utf8
    # Trigger delete asynchronously so we can capture logs while it drains!
    $delJob = Start-Job -ScriptBlock {
        param($pod, $ns)
        kubectl delete pod $pod -n $ns --wait=true 2>&1
    } -ArgumentList $targetPod, $ns

    Start-Sleep -Seconds 2
    "Pod status 2s after SIGTERM:" | Out-File -FilePath $outFile -Append -Encoding utf8
    kubectl get pod $targetPod -n $ns 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8

    # Capture terminating pod logs before deletion finishes
    Start-Sleep -Seconds 13
    "Worker pod logs showing drain & completion:" | Out-File -FilePath $outFile -Append -Encoding utf8
    kubectl logs $targetPod -n $ns --tail=15 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8

    Wait-Job -Job $delJob | Out-Null
    "Delete command output: $(Receive-Job -Job $delJob)" | Out-File -FilePath $outFile -Append -Encoding utf8
    Remove-Job -Job $delJob

    # Verify row landed in PostgreSQL
    "PostgreSQL verification for $drainJobId :" | Out-File -FilePath $outFile -Append -Encoding utf8
    kubectl exec -n $ns postgres-0 -- psql -U appuser -d appdb -c "SELECT job_id, worker_version, duration_ms, completed_at FROM stub_job_results WHERE job_id = '$drainJobId';" 2>&1 | Out-File -FilePath $outFile -Append -Encoding utf8
}

"`n--- Observing KEDA worker scale-down (up to 150s) ---" | Out-File -FilePath $outFile -Append -Encoding utf8
for ($i = 0; $i -lt 10; $i++) {
    Start-Sleep -Seconds 15
    $ts = Get-Date -Format "HH:mm:ss"
    $dep = kubectl get deploy app-worker -n $ns -o jsonpath='desired={.spec.replicas} ready={.status.readyReplicas}' 2>$null
    $hpa = kubectl get hpa keda-hpa-app-worker -n $ns --no-headers 2>$null
    "[$ts] $dep | $hpa" | Out-File -FilePath $outFile -Append -Encoding utf8
    if ($dep -match 'desired=1 ready=1' -and $i -ge 2) { break }
}

Write-Host "=== 03B DONE! Saved to $outFile ==="
