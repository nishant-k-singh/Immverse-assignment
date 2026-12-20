# Single AWS environment (eu-central-1, Frankfurt).
# dev / staging / prod are pipeline promotion stages (Helm values files in three
# namespaces on this cluster), NOT three separate VPC/EKS stacks.
#
# NOTE: Written and validated only. Do NOT run `terraform apply` against AWS.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # Uncomment after running scripts/bootstrap-state.sh once.
  # backend "s3" {
  #   bucket       = "REPLACE_WITH_STATE_BUCKET"
  #   key          = "aws/eu-central-1/terraform.tfstate"
  #   region       = "eu-central-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

variable "aws_region" {
  description = "Primary AWS region (restricted to EU for EU tenant residency)."
  type        = string
  default     = "eu-central-1"
  validation {
    condition     = startswith(var.aws_region, "eu-")
    error_message = "Primary AWS environment hosts EU tenants and must stay in an eu-* region."
  }
}

variable "name_prefix" {
  type    = string
  default = "platform-eu"
}

variable "github_repo" {
  description = "GitHub repository (owner/repo) allowed to assume CI/CD OIDC role."
  type        = string
  default     = "example-org/cloud-agnostic-deployment-platform"
}

variable "dedicated_tenant_files" {
  description = "List of dedicated tenant YAML files under tenants/dedicated/."
  type        = list(string)
  default = [
    "../../../tenants/dedicated/acme-eu.yaml",
  ]
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project       = "cloud-agnostic-platform"
      Environment   = "aws-eu"
      ManagedBy     = "terraform"
      DataResidency = "eu"
    }
  }
}

# Shared EU-resident KMS key (encrypts EKS Secrets, RDS, Redis, ECR, Secrets Manager, Logs).
resource "aws_kms_key" "platform" {
  description             = "${var.name_prefix} encryption key (EU-resident)"
  deletion_window_in_days = 14
  enable_key_rotation     = true
}

module "networking" {
  source             = "../../modules/networking"
  name_prefix        = var.name_prefix
  cluster_name       = "${var.name_prefix}-eks"
  vpc_cidr           = "10.20.0.0/16"
  azs                = ["${var.aws_region}a", "${var.aws_region}b", "${var.aws_region}c"]
  single_nat_gateway = false
}

module "kubernetes" {
  source             = "../../modules/kubernetes"
  cluster_name       = "${var.name_prefix}-eks"
  private_subnet_ids = module.networking.private_app_subnet_ids
  kms_key_arn        = aws_kms_key.platform.arn
  min_nodes          = 3
  desired_nodes      = 3
  max_nodes          = 18
}

module "data" {
  source                   = "../../modules/data"
  name_prefix              = var.name_prefix
  vpc_id                   = module.networking.vpc_id
  data_subnet_ids          = module.networking.private_data_subnet_ids
  allowed_cidr_blocks      = [module.networking.vpc_cidr]
  kms_key_arn              = aws_kms_key.platform.arn
  multi_az                 = true
  db_instance_class        = "db.m6g.large"
  redis_node_type          = "cache.r7g.large"
  redis_num_cache_clusters = 2
}

module "identity_secrets" {
  source            = "../../modules/identity-secrets"
  name_prefix       = var.name_prefix
  kms_key_arn       = aws_kms_key.platform.arn
  oidc_provider_arn = module.kubernetes.oidc_provider_arn
  oidc_issuer_url   = module.kubernetes.oidc_issuer_url
  github_repo       = var.github_repo
}

# One tenant module instantiation per tenants/dedicated/<name>.yaml file.
module "dedicated_tenants" {
  for_each           = toset(var.dedicated_tenant_files)
  source             = "../../modules/tenant"
  tenant_config_path = "${path.module}/${each.value}"
}

output "cluster_name" {
  value = module.kubernetes.cluster_name
}

output "cluster_endpoint" {
  value = module.kubernetes.cluster_endpoint
}

output "ecr_repository_url" {
  value = module.identity_secrets.ecr_repository_url
}

output "eso_role_arn" {
  value = module.identity_secrets.eso_role_arn
}

output "ci_ecr_role_arn" {
  value = module.identity_secrets.ci_ecr_role_arn
}

output "postgres_endpoint" {
  value = module.data.postgres_endpoint
}

output "redis_primary_endpoint" {
  value = module.data.redis_primary_endpoint
}

output "tenants" {
  value = { for k, m in module.dedicated_tenants : k => m.tenant_summary }
}
