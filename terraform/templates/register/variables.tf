variable "coder_url" {
  description = "URL Terraform can reach the Coder API at (its port-forward — CODER_URL in .env)"
  type        = string
}

variable "coder_api_token" {
  description = "Long-lived Coder API token for the coderd Terraform provider — see README Prerequisites"
  type        = string
  sensitive   = true
}

variable "template_version" {
  description = "Version string from this repo's VERSION file — becomes the pushed template version's name"
  type        = string
}

variable "template_owner" {
  description = "Governance metadata: owner"
  type        = string
}

variable "template_cost_centre" {
  description = "Governance metadata: cost centre"
  type        = string
}

variable "template_team" {
  description = "Governance metadata: team"
  type        = string
}

variable "template_env" {
  description = "Governance metadata: environment"
  type        = string
}

variable "provisioner_tag" {
  description = "Single key=value provisioner tag routing builds to the team's external provisioner (e.g. team=demo) — required here, unlike the Linux templates, since this provisioner is the only one with the EC2 IAM permissions this template needs"
  type        = string
}

# Not a remote-state read into coder-demo-eks — this repo stays independent.
# Get these with: terraform -chdir=../coder-demo-eks/terraform/cluster/team output
variable "vpc_id" {
  description = "Team VPC ID to launch the workspace instance into"
  type        = string
}

variable "subnet_id" {
  description = "Team VPC private subnet ID to launch the workspace instance into"
  type        = string
}

variable "windows_admin_password" {
  description = "Local Administrator password set on each workspace instance (no key pair, so AWS's own password-retrieval can't decrypt anything) — for RDP"
  type        = string
  sensitive   = true
}

variable "instance_profile_name" {
  description = "SSM Session Manager instance profile — coder-demo-eks's terraform/cluster/team-provisioner, output windows_workspace_instance_profile_name"
  type        = string
}
