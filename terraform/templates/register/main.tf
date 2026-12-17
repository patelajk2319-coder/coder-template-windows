# Registers the template at ../define with the coderd API — defines no
# workspace resources itself. Run by you, manually, via `task template`.

data "coderd_organization" "default" {
  is_default = true
}

locals {
  governance_description = "owner: ${var.template_owner} | cost-centre: ${var.template_cost_centre} | team: ${var.template_team} | env: ${var.template_env}"

  provisioner_tags = [{
    name  = split("=", var.provisioner_tag)[0]
    value = split("=", var.provisioner_tag)[1]
  }]

  tf_vars = [
    { name = "vpc_id", value = var.vpc_id },
    { name = "subnet_id", value = var.subnet_id },
    { name = "windows_admin_password", value = var.windows_admin_password },
    { name = "instance_profile_name", value = var.instance_profile_name },
  ]
}

resource "coderd_template" "windows_workspace" {
  name            = "windows-workspace"
  display_name    = "Windows Workspace"
  description     = local.governance_description
  organization_id = data.coderd_organization.default.id

  versions = [{
    directory        = "${path.module}/../define"
    name             = "v${var.template_version}"
    active           = true
    provisioner_tags = local.provisioner_tags
    tf_vars          = local.tf_vars
  }]
}
