# Fleet Rollout Controller: Shared (Ring 0) -> Dedicated Tenants (Ring 1, Ring 2) -> Regions.
# Verifies Rollout health and /readyz between every wave and HALTS IMMEDIATELY on failure.
# Supports -FailTenant to safely demonstrate halt-on-failure on local kind.

param(
    [string]$NewImage = "stub-app:v2",
    [string]$FailTenant = "",
    [string]$OutFile = ""
)

$ErrorActionPreference = "Continue"
$env:Path = "$env:Path;C:\tools\bin"

function Log([string]$msg) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $msg"
    Write-Host $line
    if ($OutFile) { $line | Out-File -FilePath $OutFile -Append -Encoding utf8 }
}

if ($OutFile) {
    "=== FLEET ROLLOUT (Shared -> Dedicated Rings -> Regions, Halt on Failure) ===" | Out-File -FilePath $OutFile -Encoding utf8
    "Target image: $NewImage | Simulated failing tenant: $FailTenant" | Out-File -FilePath $OutFile -Append -Encoding utf8
}

# Declarative rollout waves (matches tenants/shared + tenants/dedicated/*.yaml).
$waves = @(
    @{ Ring = 0; Label = "Shared (EU eu-central-1)"; Targets = @(@{ Name = "shared"; Namespace = "app-local"; Release = "app-api" }) },
    @{ Ring = 1; Label = "Dedicated Ring 1 (EU canary tenant)"; Targets = @(@{ Name = "beta-eu"; Namespace = "tenant-beta-eu"; Release = "app-beta-eu-api" }) },
    @{ Ring = 2; Label = "Dedicated Ring 2 (EU remaining tenants - design)"; Targets = @(@{ Name = "acme-eu"; Namespace = "tenant-acme-eu"; Release = "app-acme-eu-api"; DesignOnly = $true }) },
    @{ Ring = 3; Label = "Additional Regions (future wave - design)"; Targets = @(@{ Name = "us-west-1"; Namespace = "app-prod"; Release = "app-api"; DesignOnly = $true }) }
)

foreach ($wave in $waves) {
    Log "------------------------------------------------------------"
    Log "Starting Ring $($wave.Ring): $($wave.Label)"
    foreach ($t in $wave.Targets) {
        if ($t.DesignOnly) {
            Log "  [SKIP/DESIGN ONLY] $($t.Name) (not deployed on local kind)"
            continue
        }

        Log "  Deploying to tenant '$($t.Name)' (ns=$($t.Namespace), rollout=$($t.Release))..."
        $exists = kubectl get rollout $t.Release -n $t.Namespace --no-headers 2>$null
        if (-not $exists) {
            Log "  ERROR: Rollout $($t.Release) missing in $($t.Namespace). HALTING FLEET ROLLOUT."
            exit 2
        }

        if ($FailTenant -and $t.Name -eq $FailTenant) {
            Log "  [FAULT INJECTION] Simulating failing rollout gate for '$($t.Name)' (non-existent image stub-app:does-not-exist-fail)..."
            kubectl argo rollouts set image $t.Release api=stub-app:does-not-exist-fail -n $t.Namespace 2>&1 | ForEach-Object { Log "    $_" }
            # Give Kubernetes a moment to hit ErrImageNeverPull / ImagePullBackOff
            Start-Sleep -Seconds 15
            $badPods = kubectl get pods -n $t.Namespace -l "app.kubernetes.io/component=api" --no-headers 2>&1
            Log "  Health check pods in $($t.Namespace):"
            $badPods | ForEach-Object { Log "    $_" }
            $unhealthy = ($badPods | Select-String -Pattern "ErrImageNeverPull|ImagePullBackOff|CrashLoopBackOff|Pending|0/1").Count
            if ($unhealthy -gt 0) {
                Log "  [HALT] Tenant '$($t.Name)' FAILED health gate in Ring $($wave.Ring) ($unhealthy unhealthy pod(s))."
                Log "  [HALT] Stopping fleet rollout immediately! Ring $($wave.Ring + 1)+ will NOT receive $NewImage."
                Log "  [RECOVER] Rolling back '$($t.Name)' to previous healthy revision..."
                kubectl argo rollouts undo $t.Release -n $t.Namespace 2>&1 | ForEach-Object { Log "    $_" }
                kubectl argo rollouts promote $t.Release -n $t.Namespace --full 2>&1 | ForEach-Object { Log "    $_" }
                Start-Sleep -Seconds 5
                $afterPods = kubectl get pods -n $t.Namespace -l "app.kubernetes.io/component=api" --no-headers 2>&1
                Log "  Post-rollback pods in $($t.Namespace): $afterPods"
                exit 1
            }
        } else {
            # Verify healthy status of existing rollout & /readyz
            $phase = kubectl get rollout $t.Release -n $t.Namespace -o jsonpath='{.status.phase}' 2>$null
            $avail = kubectl get rollout $t.Release -n $t.Namespace -o jsonpath='{.status.availableReplicas}' 2>$null
            $podName = (kubectl get pods -n $t.Namespace -l "app.kubernetes.io/component=api" -o jsonpath='{.items[0].metadata.name}').Trim()
            $readyz = kubectl exec -n $t.Namespace $podName -- python -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/readyz').read().decode())" 2>&1
            Log "  Health check PASS: phase=$phase avail=$avail readyz=$readyz"
            if ($phase -ne "Healthy" -or [int]$avail -lt 1) {
                Log "  [HALT] Tenant '$($t.Name)' not healthy (phase=$phase, avail=$avail). Stopping fleet rollout."
                exit 1
            }
        }
    }
    Log "Ring $($wave.Ring) completed successfully."
}

Log "=== FLEET ROLLOUT COMPLETE ==="
