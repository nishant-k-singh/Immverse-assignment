# Cloud-agnostic Application Layer (Layer 3).
# Takes ONLY a kubeconfig path, Helm values file, namespace, and immutable image digest.
# Runs unchanged against local `kind` or Amazon EKS.

terraform {
  required_version = ">= 1.10"
  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.16"
    }
  }
}

variable "kubeconfig_path" {
  type = string
}

variable "kubeconfig_context" {
  type    = string
  default = null
}

variable "release_name" {
  type    = string
  default = "app"
}

variable "namespace" {
  type = string
}

variable "values_file" {
  description = "Path to envs/{local,dev,staging,prod}/values.yaml or tenant override."
  type        = string
}

variable "image_digest" {
  description = "Immutable sha256:... image digest promoted from CI (never 'latest')."
  type        = string
  default     = ""
  validation {
    condition     = var.image_digest == "" || startswith(var.image_digest, "sha256:")
    error_message = "image_digest must be empty (local stub tag only) or start with 'sha256:'."
  }
}

variable "tenant_name" {
  type    = string
  default = "shared"
}

provider "helm" {
  kubernetes {
    config_path    = var.kubeconfig_path
    config_context = var.kubeconfig_context
  }
}

resource "helm_release" "app" {
  name             = var.release_name
  chart            = "${path.module}/../../applications/platform-app"
  namespace        = var.namespace
  create_namespace = true
  values           = [file(var.values_file)]

  set {
    name  = "tenant"
    value = var.tenant_name
  }

  dynamic "set" {
    for_each = var.image_digest != "" ? [var.image_digest] : []
    content {
      name  = "image.digest"
      value = set.value
    }
  }
}
