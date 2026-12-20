#!/usr/bin/env bash
# One-time remote state bootstrap for AWS eu-central-1 (no AWS Console steps).
# Usage: ./scripts/bootstrap-state.sh <globally-unique-bucket-name> [eu-central-1]
set -euo pipefail

BUCKET="${1:?Usage: $0 <state-bucket-name> [aws-region]}"
REGION="${2:-eu-central-1}"

if [[ ! "$REGION" =~ ^eu- ]]; then
  echo "ERROR: Region '$REGION' is not an EU region (must start with eu-)." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

echo "[1/2] Initializing and validating bootstrap Terraform..."
terraform -chdir="$REPO_ROOT/infrastructure/bootstrap" init
terraform -chdir="$REPO_ROOT/infrastructure/bootstrap" validate

echo "[2/2] Planning S3 state bucket '$BUCKET' in '$REGION' (apply manually when ready)..."
terraform -chdir="$REPO_ROOT/infrastructure/bootstrap" plan \
  -var="state_bucket_name=$BUCKET" \
  -var="aws_region=$REGION"

echo ""
echo "To create the bucket (NOT run automatically), execute:"
echo "  terraform -chdir=infrastructure/bootstrap apply -var='state_bucket_name=$BUCKET' -var='aws_region=$REGION'"
echo "Then copy the printed backend snippet into infrastructure/environments/aws/main.tf and run terraform init -migrate-state."
