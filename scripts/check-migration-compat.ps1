# Migration Compatibility Gate (CI/CD static check).
# Scans SQL migration files for destructive/non-backward-compatible statements that
# break older pods sharing the database during canary or rolling updates.
# Exits 0 if backward-compatible (expand), exits 1 if breaking (contract) unless -AllowContract is passed.

param(
    [Parameter(Mandatory = $true)]
    [string]$MigrationsPath,
    [switch]$AllowContract
)

$ErrorActionPreference = "Stop"

$patterns = @(
    @{ Name = "DROP COLUMN";       Regex = '\bDROP\s+COLUMN\b' },
    @{ Name = "RENAME COLUMN";     Regex = '\bRENAME\s+COLUMN\b' },
    @{ Name = "DROP TABLE";        Regex = '\bDROP\s+TABLE\b' },
    @{ Name = "ALTER COLUMN TYPE"; Regex = '\bALTER\s+COLUMN\s+\S+\s+(SET\s+DATA\s+)?TYPE\b' },
    @{ Name = "SET NOT NULL";      Regex = '\bSET\s+NOT\s+NULL\b' }
)

$files = Get-ChildItem -Path $MigrationsPath -Filter "*.sql" -Recurse
if ($files.Count -eq 0) {
    Write-Host "No .sql files found under $MigrationsPath"
    exit 0
}

$findings = @()
foreach ($f in $files) {
    $lines = Get-Content $f.FullName
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($line.TrimStart().StartsWith("--")) { continue }
        foreach ($p in $patterns) {
            if ($line -match $p.Regex) {
                $findings += "$($f.Name):$($i+1) [$($p.Name)] $($line.Trim())"
            }
        }
    }
}

if ($findings.Count -eq 0) {
    Write-Host "PASS: $($files.Count) migration file(s) scanned under '$MigrationsPath' — backward-compatible (expand-safe)."
    exit 0
}

Write-Host "DETECTED $($findings.Count) NON-BACKWARD-COMPATIBLE (CONTRACT) STATEMENT(S) in '$MigrationsPath':"
foreach ($hit in $findings) { Write-Host "  - $hit" }

if ($AllowContract) {
    Write-Host "OVERRIDE: -AllowContract specified. Ensure: (1) pre-deploy backup taken, (2) zero old pods running, (3) forward-fix/restore plan approved."
    exit 0
}

Write-Host "BLOCKED: Automated canary deployment cannot safely mix old and new pods against this schema change."
Write-Host "Split into expand -> backfill -> validate -> switch app -> contract, or pass -AllowContract after verifying no old pods remain."
exit 1
