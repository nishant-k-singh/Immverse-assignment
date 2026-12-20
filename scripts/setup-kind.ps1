# Phase A Step 1: Create local kind cluster and install core platform addons.
# Installs: metrics-server (HPA), Prometheus (canary gates/alerts), Argo Rollouts, KEDA.
# Requires: Docker Desktop running, kind, kubectl, helm.

$ErrorActionPreference = "Stop"

$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$ClusterName = "platform"

Write-Host "[1/6] Checking Docker daemon..."
docker info --format "Docker {{.ServerVersion}} ready" | Out-Host
if ($LASTEXITCODE -ne 0) {
    throw "Docker is not running. Start Docker Desktop and re-run this script."
}

Write-Host "[2/6] Ensuring kind cluster '$ClusterName' exists..."
$existing = kind get clusters
if ($existing -notcontains $ClusterName) {
    kind create cluster --config (Join-Path $RepoRoot "infrastructure\local\kind-config.yaml")
} else {
    Write-Host "Cluster '$ClusterName' already exists; skipping creation."
}
kubectl cluster-info --context "kind-$ClusterName" | Out-Host

Write-Host "[3/6] Adding/updating Helm repositories..."
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/ --force-update | Out-Host
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update | Out-Host
helm repo add argo https://argoproj.github.io/argo-helm --force-update | Out-Host
helm repo add kedacore https://kedacore.github.io/charts --force-update | Out-Host
helm repo update | Out-Host

Write-Host "[4/6] Installing metrics-server (required for HPA)..."
helm upgrade --install metrics-server metrics-server/metrics-server `
    --namespace kube-system `
    --values (Join-Path $RepoRoot "platform\local\metrics-server-values.yaml") `
    --wait --timeout 5m | Out-Host

Write-Host "[5/6] Installing Prometheus (kube-prometheus-stack, lean local values)..."
helm upgrade --install prometheus prometheus-community/kube-prometheus-stack `
    --namespace monitoring --create-namespace `
    --values (Join-Path $RepoRoot "platform\local\prometheus-values.yaml") `
    --wait --timeout 7m | Out-Host

Write-Host "[6/6] Installing Argo Rollouts and KEDA..."
helm upgrade --install argo-rollouts argo/argo-rollouts `
    --namespace argo-rollouts --create-namespace `
    --set dashboard.enabled=false `
    --wait --timeout 5m | Out-Host

helm upgrade --install keda kedacore/keda `
    --namespace keda --create-namespace `
    --wait --timeout 5m | Out-Host

Write-Host "`n--- Verification ---"
kubectl get nodes -o wide | Out-Host
kubectl get pods -n kube-system -l app.kubernetes.io/name=metrics-server | Out-Host
kubectl get pods -n monitoring | Out-Host
kubectl get pods -n argo-rollouts | Out-Host
kubectl get pods -n keda | Out-Host
Write-Host "`nPrometheus UI: http://localhost:9090"
Write-Host "API NodePort reserved: http://localhost:8080 (NodePort 30080)"
