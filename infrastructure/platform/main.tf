# Cloud-agnostic Platform Layer (Layer 2).
# Takes ONLY a kubeconfig path + small interface variables — NO AWS resources.
# Installs the exact same addons (Prometheus, Argo Rollouts, KEDA, optional ESO)
# on either local `kind` or Amazon EKS unchanged.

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
  description = "Path to kubeconfig for target cluster (kind or EKS)."
  type        = string
}

variable "kubeconfig_context" {
  description = "Optional kubeconfig context name."
  type        = string
  default     = null
}

variable "prometheus_values_file" {
  description = "Values file for kube-prometheus-stack (lean on kind, full on EKS)."
  type        = string
}

variable "enable_external_secrets" {
  description = "Install External Secrets Operator (true on AWS, false on local kind)."
  type        = bool
  default     = false
}

provider "helm" {
  kubernetes {
    config_path    = var.kubeconfig_path
    config_context = var.kubeconfig_context
  }
}

resource "helm_release" "argo_rollouts" {
  name             = "argo-rollouts"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-rollouts"
  namespace        = "argo-rollouts"
  create_namespace = true
  set {
    name  = "dashboard.enabled"
    value = "false"
  }
}

resource "helm_release" "keda" {
  name             = "keda"
  repository       = "https://kedacore.github.io/charts"
  chart            = "keda"
  namespace        = "keda"
  create_namespace = true
}

resource "helm_release" "prometheus" {
  name             = "prometheus"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  namespace        = "monitoring"
  create_namespace = true
  values           = [file(var.prometheus_values_file)]
}

resource "helm_release" "external_secrets" {
  count            = var.enable_external_secrets ? 1 : 0
  name             = "external-secrets"
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  namespace        = "external-secrets"
  create_namespace = true
}
