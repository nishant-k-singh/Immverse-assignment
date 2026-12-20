# Reusable Tenant Module with EU Data Residency Enforcement.
# Reads a tenant YAML definition (tenants/dedicated/<name>.yaml) and validates
# that compute, database, Redis, backups, logs, and replicas ALL stay in eu-*
# regions whenever data_residency == "eu".

terraform {
  required_version = ">= 1.10"
}

variable "tenant_config_path" {
  description = "Path to tenants/dedicated/<name>.yaml."
  type        = string
}

locals {
  tenant = yamldecode(file(var.tenant_config_path))

  is_eu = lower(local.tenant.data_residency) == "eu"

  all_regions = [
    local.tenant.regions.compute,
    local.tenant.regions.database,
    local.tenant.regions.redis,
    local.tenant.regions.backups,
    local.tenant.regions.logs,
    try(local.tenant.regions.replica, local.tenant.regions.database),
  ]

  non_eu_regions = [
    for r in local.all_regions : r
    if !startswith(r, "eu-")
  ]
}

# terraform_data lets us test and enforce policy directly during `terraform plan`
# and `terraform validate` without creating cloud resources.
resource "terraform_data" "eu_residency_guard" {
  input = {
    tenant         = local.tenant.name
    data_residency = local.tenant.data_residency
    regions        = local.tenant.regions
  }

  lifecycle {
    precondition {
      condition     = !local.is_eu || length(local.non_eu_regions) == 0
      error_message = "EU residency violation for tenant '${local.tenant.name}': non-EU regions detected: ${join(", ", local.non_eu_regions)}. All compute, database, Redis, backup, log, and replica regions MUST start with 'eu-'."
    }
    precondition {
      condition     = contains(["shared", "dedicated"], local.tenant.tier)
      error_message = "Tenant '${local.tenant.name}' tier must be 'shared' or 'dedicated'."
    }
  }
}

output "tenant_summary" {
  value = {
    name           = local.tenant.name
    tier           = local.tenant.tier
    ring           = local.tenant.ring
    data_residency = local.tenant.data_residency
    namespace      = local.tenant.namespace
    slo_target     = local.tenant.slo_target
    regions        = local.tenant.regions
    compliant      = !local.is_eu || length(local.non_eu_regions) == 0
  }
  depends_on = [terraform_data.eu_residency_guard]
}
