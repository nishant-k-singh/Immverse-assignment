# Remote state bootstrap (run ONCE per AWS account before `environments/aws`).
# Creates an encrypted, versioned S3 bucket in eu-central-1.
# Terraform >= 1.10 uses native S3 lock files (`use_lockfile = true`), so no
# separate DynamoDB table is needed.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
}

variable "aws_region" {
  description = "Region for remote state bucket (must be EU for EU tenant state)."
  type        = string
  default     = "eu-central-1"
  validation {
    condition     = startswith(var.aws_region, "eu-")
    error_message = "State bucket must reside in an EU AWS region (eu-*)."
  }
}

variable "state_bucket_name" {
  description = "Globally unique S3 bucket name for Terraform state."
  type        = string
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project       = "cloud-agnostic-platform"
      ManagedBy     = "terraform-bootstrap"
      DataResidency = "eu"
    }
  }
}

resource "aws_s3_bucket" "tfstate" {
  bucket = var.state_bucket_name
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "state_bucket_name" {
  value = aws_s3_bucket.tfstate.id
}

output "backend_config_snippet" {
  value = <<-EOT
    terraform {
      backend "s3" {
        bucket       = "${aws_s3_bucket.tfstate.id}"
        key          = "aws/eu-central-1/terraform.tfstate"
        region       = "${var.aws_region}"
        encrypt      = true
        use_lockfile = true
      }
    }
  EOT
}
