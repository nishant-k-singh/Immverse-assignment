# Standalone local test harness for infrastructure/modules/tenant EU residency guard.
# Needs NO AWS credentials — runs pure Terraform precondition checks.

variable "tenant_config_path" {
  type = string
}

module "tenant" {
  source             = "../../../infrastructure/modules/tenant"
  tenant_config_path = var.tenant_config_path
}

output "tenant_summary" {
  value = module.tenant.tenant_summary
}
