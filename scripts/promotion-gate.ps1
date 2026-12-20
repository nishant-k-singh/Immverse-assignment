# Metric-based Promotion Gate Script (runs in CI/CD after dev and staging soak windows).
# Queries Prometheus for 5xx error rate and p95 latency for a namespace/tenant.
# Exits 0 on PASS, exits 1 on threshold breach or missing Prometheus connectivity.

param(
    [string]$PrometheusUrl = "http://localhost:9090",
    [string]$Namespace = "app-local",
    [string]$Tenant = "shared",
    [string]$Window = "5m",
    [double]$MaxErrorRate = 0.02,
    [double]$MaxP95Seconds = 0.4,
    [int]$Samples = 1,
    [int]$IntervalSeconds = 10
)

$ErrorActionPreference = "Stop"

function Invoke-PromQuery([string]$query) {
    $encoded = [uri]::EscapeDataString($query)
    $url = "$PrometheusUrl/api/v1/query?query=$encoded"
    $resp = Invoke-RestMethod -Uri $url -TimeoutSec 10
    if ($resp.status -ne "success") {
        throw "Prometheus query failed: $($resp | ConvertTo-Json -Compress)"
    }
    if ($resp.data.result.Count -eq 0) {
        return $null
    }
    return [double]$resp.data.result[0].value[1]
}

$errQuery = "(sum(rate(http_requests_total{namespace=`"$Namespace`",platform_io_tenant=`"$Tenant`",status=~`"5..`"}[$Window])) or vector(0)) / clamp_min(sum(rate(http_requests_total{namespace=`"$Namespace`",platform_io_tenant=`"$Tenant`"}[$Window])), 0.001)"
$p95Query = "histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{namespace=`"$Namespace`",platform_io_tenant=`"$Tenant`"}[$Window])))"

Write-Host "Promotion gate: ns=$Namespace tenant=$Tenant window=$Window maxErr=$MaxErrorRate maxP95=${MaxP95Seconds}s samples=$Samples"
$failed = $false

for ($i = 1; $i -le $Samples; $i++) {
    $errVal = Invoke-PromQuery $errQuery
    $p95Val = Invoke-PromQuery $p95Query

    $errStr = if ($null -eq $errVal) { "no-data" } else { "{0:N4}" -f $errVal }
    $p95Str = if ($null -eq $p95Val) { "no-data" } else { "{0:N4}s" -f $p95Val }

    if ($null -eq $errVal -or $null -eq $p95Val) {
        Write-Host "  Sample $i/$Samples : ERROR (missing metric data: err=$errStr p95=$p95Str)"
        $failed = $true
    } elseif ($errVal -gt $MaxErrorRate -or $p95Val -ge $MaxP95Seconds) {
        Write-Host "  Sample $i/$Samples : FAIL (err=$errStr > $MaxErrorRate OR p95=$p95Str >= ${MaxP95Seconds}s)"
        $failed = $true
    } else {
        Write-Host "  Sample $i/$Samples : PASS (err=$errStr <= $MaxErrorRate, p95=$p95Str < ${MaxP95Seconds}s)"
    }

    if ($i -lt $Samples) { Start-Sleep -Seconds $IntervalSeconds }
}

if ($failed) {
    Write-Host "RESULT: GATE FAILED — blocking promotion to next environment."
    exit 1
}

Write-Host "RESULT: GATE PASSED — safe to promote immutable digest."
exit 0
