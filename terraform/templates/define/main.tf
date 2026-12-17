# This is the workspace template itself — run by Coder's own provisioner
# on every build, never by you directly. Registered with the control
# plane via ../register (`task template`).


terraform {
  required_version = ">= 1.5.0"

  required_providers {
    coder = {
      source  = "coder/coder"
      version = "2.20.0"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# Set via versions[].tf_vars, not a coder_parameter — platform config, not a
# user-facing choice. The team VPC/subnet this instance launches into.
variable "vpc_id" {
  type = string
}

variable "subnet_id" {
  type = string
}

# No key pair on the instance (below), so AWS's own password-retrieval
# mechanism (aws ec2 get-password-data) can't decrypt anything — set a known
# local Administrator password directly instead, for RDP.
variable "windows_admin_password" {
  type      = string
  sensitive = true
}

# SSM Session Manager access — coder-demo-eks's
# terraform/cluster/team-provisioner/windows_instance_profile.tf.
variable "instance_profile_name" {
  type = string
}

# ── Workspace parameters ───────────────────────────────────────────────────────

data "coder_workspace" "me" {}
data "coder_workspace_owner" "me" {}

data "coder_parameter" "repo_url" {
  name         = "repo_url"
  display_name = "Git Repository"
  description  = "Repository to clone and run via Docker, inside WSL2, on the Windows workspace"
  default      = "https://github.com/patelajk2319-coder/api-python"
  type         = "string"
  mutable      = true
}

data "coder_parameter" "instance_size" {
  name         = "instance_size"
  display_name = "Workspace Size"
  description  = "App runs directly on Windows (no WSL2/Docker) - these tiers just scale with repo/workload size"
  default      = "small"
  type         = "string"
  mutable      = false

  option {
    name  = "Small  (2 vCPU / 8 GB)"
    value = "small"
  }
  option {
    name  = "Medium (4 vCPU / 16 GB)"
    value = "medium"
  }
  option {
    name  = "Large  (8 vCPU / 32 GB)"
    value = "large"
  }
}

locals {
  instance_types = {
    small  = "t3.medium"
    medium = "t3.large"
    large  = "t3.xlarge"
  }
  instance_type = local.instance_types[data.coder_parameter.instance_size.value]

  # Only the directory name — resolved under C:\ in the startup script, not
  # composed into a path here (same reasoning as the macOS template: nothing
  # here can know the instance's actual filesystem layout).
  repo_name = basename(trimsuffix(data.coder_parameter.repo_url.value, ".git"))
}

# ── AMI ──────────────────────────────────────────────────────────────────────
# AWS's own SSM-published pointer, not a name-filtered aws_ami lookup — always
# current, always Amazon-owned (satisfies the provisioner IAM policy's
# ec2:Owner=amazon condition). 2022 specifically: WSL2 needs the
# virtualization-based architecture Server 2019 doesn't reliably support.

data "aws_ssm_parameter" "windows_ami" {
  name = "/aws/service/ami-windows-latest/Windows_Server-2022-English-Full-Base"
}

# ── Security group ────────────────────────────────────────────────────────────
# Coarser than the Linux templates' domain-allowlisted Squid proxy — no
# equivalent proxy here yet, this is port/CIDR-level only. Flagged as a
# known gap, not claimed as equivalent.

resource "aws_security_group" "workspace" {
  name_prefix = "coder-ws-${lower(data.coder_workspace_owner.me.name)}-${lower(data.coder_workspace.me.name)}-"
  description = "Coder Windows workspace - ${data.coder_workspace.me.name}"
  vpc_id      = var.vpc_id

  egress {
    description = "HTTPS (Windows Update, WSL2 kernel/rootfs, Docker Hub, git, Coder agent)"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    description = "HTTP (some package mirrors only, no plain-HTTP app traffic expected)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    description = "DNS"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    project = "coder-team-demo"
    Name    = "coder-ws-${lower(data.coder_workspace_owner.me.name)}-${lower(data.coder_workspace.me.name)}"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# ── Coder agent ────────────────────────────────────────────────────────────────

resource "coder_agent" "main" {
  os   = "windows"
  arch = "amd64"

  env = {
    GIT_AUTHOR_NAME     = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_AUTHOR_EMAIL    = data.coder_workspace_owner.me.email
    GIT_COMMITTER_NAME  = coalesce(data.coder_workspace_owner.me.full_name, data.coder_workspace_owner.me.name)
    GIT_COMMITTER_EMAIL = data.coder_workspace_owner.me.email
  }

  # Blocking: the dashboard shouldn't show "ready" until the repo's actually
  # cloned, dependencies installed, and the app started — not just once the
  # agent connects.
  startup_script_behavior = "blocking"

  # Runs the app directly on Windows — no containers, no WSL2. WSL2's
  # "Virtual Machine Platform" needs nested virtualization, which AWS only
  # exposes on bare-metal (*.metal) instance types; regular EC2 instances
  # (t3.*, etc.) can never satisfy it, confirmed live ("Please enable the
  # Virtual Machine Platform... ensure virtualization is enabled in the
  # BIOS" even with the feature already on). Not worth the bare-metal cost
  # for a Python app that has no actual OS dependency on Linux.
  startup_script = <<-EOT
    $ErrorActionPreference = "Stop"
    $ProgressPreference = "SilentlyContinue"
    $repoDir = "C:\${local.repo_name}"

    function Install-IfMissing($command, $label, $url, $installerArgs) {
      if (Get-Command $command -ErrorAction SilentlyContinue) { return }
      Write-Output "[bootstrap] Installing $label..."
      $installer = "$env:TEMP\$label-installer.exe"
      Invoke-WebRequest -Uri $url -OutFile $installer
      Start-Process $installer -ArgumentList $installerArgs -Wait
      $env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
      if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "$label install did not put '$command' on PATH"
      }
    }

    Install-IfMissing git "git" "https://github.com/git-for-windows/git/releases/download/v2.47.1.windows.1/Git-2.47.1-64-bit.exe" "/VERYSILENT /NORESTART"
    Install-IfMissing python "python" "https://www.python.org/ftp/python/3.13.1/python-3.13.1-amd64.exe" "/quiet InstallAllUsers=1 PrependPath=1"
    Install-IfMissing code "vscode" "https://code.visualstudio.com/sha/download?build=stable&os=win32-x64" "/VERYSILENT /NORESTART /MERGETASKS=!runcode,addtopath"

    Write-Output "[bootstrap] Cloning ${data.coder_parameter.repo_url.value}..."
    if (Test-Path "$repoDir\.git") {
      git -C $repoDir pull --ff-only
    } else {
      git clone --depth=1 ${data.coder_parameter.repo_url.value} $repoDir
    }
    if ($LASTEXITCODE -ne 0) { throw "git clone/pull failed (exit $LASTEXITCODE)" }

    Write-Output "[bootstrap] Installing Python dependencies..."
    pip install --quiet -r "$repoDir\requirements.txt"
    if ($LASTEXITCODE -ne 0) { throw "pip install failed (exit $LASTEXITCODE)" }

    Write-Output "[bootstrap] Starting the app..."
    Start-Process powershell -WindowStyle Hidden -ArgumentList "-Command", "cd '$repoDir'; uvicorn main:app --host 0.0.0.0 --port 8000 *> C:\app.log"

    Write-Output "[bootstrap] Done — app running at http://localhost:8000 on this instance."
  EOT

  metadata {
    display_name = "App status"
    key          = "app_status"
    script       = "powershell -Command \"if (Get-NetTCPConnection -LocalPort 8000 -State Listen -ErrorAction SilentlyContinue) { 'running' } else { 'stopped' }\""
    interval     = 30
    timeout      = 5
  }

  metadata {
    display_name = "Free disk (C:)"
    key          = "disk"
    script       = "powershell -Command \"[math]::Round((Get-PSDrive C).Free / 1GB)\""
    interval     = 600
    timeout      = 5
  }
}

# ── EC2 instance ───────────────────────────────────────────────────────────────
# Persists across stop/start (see aws_ec2_instance_state below) — unlike the
# Linux templates' kubernetes_pod, this is NOT gated by start_count. Destroying
# it (and re-cloning/re-installing) only happens on workspace delete, not on
# every stop/start.

resource "aws_instance" "workspace" {
  ami                    = data.aws_ssm_parameter.windows_ami.value
  instance_type          = local.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.workspace.id]
  iam_instance_profile   = var.instance_profile_name

  root_block_device {
    volume_size = 60 # Windows + Python + a cloned repo — well under the default 30GB, sized up for headroom.
    volume_type = "gp3"
  }

  tags = {
    project                     = "coder-team-demo"
    Name                        = "coder-ws-${lower(data.coder_workspace_owner.me.name)}-${lower(data.coder_workspace.me.name)}"
    "coder.com/workspace-id"    = data.coder_workspace.me.id
    "coder.com/workspace-owner" = data.coder_workspace_owner.me.name
  }

  user_data = <<-EOT
    <powershell>
    net user Administrator "${var.windows_admin_password}"
    $env:CODER_AGENT_TOKEN = "${coder_agent.main.token}"
    ${coder_agent.main.init_script}
    </powershell>
    <persist>true</persist>
  EOT

  # AMI updates shouldn't force a replace of an existing, already-bootstrapped
  # instance — only new workspaces pick up a newer AMI.
  lifecycle {
    ignore_changes = [ami]
  }
}

resource "aws_ec2_instance_state" "workspace" {
  instance_id = aws_instance.workspace.id
  state       = data.coder_workspace.me.transition == "start" ? "running" : "stopped"
}
