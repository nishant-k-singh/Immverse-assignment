terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
}

variable "name_prefix" {
  type = string
}

variable "kms_key_arn" {
  description = "In-region KMS key ARN created in the environment root (avoids circular dependency with EKS)."
  type        = string
}

variable "ecr_repository_name" {
  type    = string
  default = "platform/blackbox-app"
}

variable "oidc_provider_arn" {
  description = "EKS OIDC provider ARN for External Secrets Operator IRSA."
  type        = string
}

variable "oidc_issuer_url" {
  description = "EKS OIDC issuer URL (https://...)."
  type        = string
}

variable "github_repo" {
  description = "GitHub repository (owner/repo) allowed to assume CI/CD role via OIDC."
  type        = string
}

variable "create_github_oidc_provider" {
  type    = bool
  default = true
}

# Immutable container registry; promote by sha256 digest only.
resource "aws_ecr_repository" "app" {
  name                 = var.ecr_repository_name
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = var.kms_key_arn
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep last 30 images for fast rollback"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 30
      }
      action = { type = "expire" }
    }]
  })
}

# App secret containers (values populated out-of-band / via rotation, never hardcoded in Git).
resource "aws_secretsmanager_secret" "app" {
  for_each   = toset(["dev", "staging", "prod"])
  name       = "platform/${each.value}/app"
  kms_key_id = var.kms_key_arn
}

# IRSA role allowing External Secrets Operator to read only platform/* secrets.
locals {
  eks_oidc_sub = replace(var.oidc_issuer_url, "https://", "")
}

data "aws_iam_policy_document" "eso_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.eks_oidc_sub}:sub"
      values   = ["system:serviceaccount:external-secrets:external-secrets"]
    }
  }
}

resource "aws_iam_role" "eso" {
  name               = "${var.name_prefix}-eso-role"
  assume_role_policy = data.aws_iam_policy_document.eso_assume.json
}

data "aws_iam_policy_document" "eso_read_secrets" {
  statement {
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret",
    ]
    resources = [for s in aws_secretsmanager_secret.app : s.arn]
  }
  statement {
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "eso_read" {
  name   = "read-platform-secrets"
  role   = aws_iam_role.eso.id
  policy = data.aws_iam_policy_document.eso_read_secrets.json
}

# GitHub Actions OIDC (no static AWS access keys stored in GitHub Secrets).
resource "aws_iam_openid_connect_provider" "github" {
  count           = var.create_github_oidc_provider ? 1 : 0
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

locals {
  github_oidc_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : ""
}

data "aws_iam_policy_document" "ci_assume" {
  count = var.create_github_oidc_provider ? 1 : 0
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:*"]
    }
  }
}

resource "aws_iam_role" "ci_ecr_push" {
  count              = var.create_github_oidc_provider ? 1 : 0
  name               = "${var.name_prefix}-ci-ecr-role"
  assume_role_policy = data.aws_iam_policy_document.ci_assume[0].json
}

data "aws_iam_policy_document" "ci_ecr_policy" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:DescribeImages",
    ]
    resources = [aws_ecr_repository.app.arn]
  }
}

resource "aws_iam_role_policy" "ci_ecr" {
  count  = var.create_github_oidc_provider ? 1 : 0
  name   = "push-ecr"
  role   = aws_iam_role.ci_ecr_push[0].id
  policy = data.aws_iam_policy_document.ci_ecr_policy.json
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "eso_role_arn" {
  value = aws_iam_role.eso.arn
}

output "ci_ecr_role_arn" {
  value = var.create_github_oidc_provider ? aws_iam_role.ci_ecr_push[0].arn : null
}

output "secret_arns" {
  value = { for k, s in aws_secretsmanager_secret.app : k => s.arn }
}
