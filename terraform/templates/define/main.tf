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
  description  = "Windows + WSL2 + Docker need more baseline RAM than the Linux templates' tiers"
  default      = "medium"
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
    small  = "t3.large"
    medium = "t3.xlarge"
    large  = "t3.2xlarge"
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

  # Blocking: the dashboard shouldn't show "ready" until WSL2 + Docker + the
  # repo build have actually finished, not just once the agent connects.
  startup_script_behavior = "blocking"

  # Staged, resumable across the reboot WSL2 enablement requires — see
  # README "How the bootstrap works". Entirely unverified against a real
  # instance as of writing; flagging that honestly rather than claiming
  # this works.
  startup_script = <<-EOT
    $ErrorActionPreference = "Stop"
    # Without this, Invoke-WebRequest's progress-bar rendering makes large
    # downloads extremely slow (a well-known PowerShell quirk, not a guess —
    # hit this live: the 355MB rootfs sat at 0 bytes for minutes without it).
    $ProgressPreference = "SilentlyContinue"
    $marker = "C:\coder-bootstrap-stage.txt"
    $repoDir = "C:\${local.repo_name}"
    $distro = "Ubuntu"

    function Get-Stage {
      if (Test-Path $marker) { return (Get-Content $marker).Trim() } else { return "0" }
    }

    if ((Get-Stage) -eq "0") {
      Write-Output "[stage 0] Enabling WSL2 (requires a reboot)..."
      dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart
      dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart
      Set-Content -Path $marker -Value "1"
      Write-Output "[stage 0] Rebooting — startup_script resumes at stage 1 once the agent reconnects."
      Restart-Computer -Force
      exit 0
    }

    if ((Get-Stage) -eq "1") {
      Write-Output "[stage 1] Updating WSL2 kernel, importing $distro, installing Docker inside it..."
      wsl --update
      wsl --set-default-version 2

      $existing = wsl -l -q
      if (-not ($existing -match $distro)) {
        # Canonical moved WSL image publishing off cloud-images.ubuntu.com —
        # cdimages.ubuntu.com/ubuntu-wsl/<codename>/daily-live/current/ is the
        # real location now. ".wsl" is just a renamed gzipped tar (Microsoft's
        # own docs: https://learn.microsoft.com/windows/wsl/build-custom-distro)
        # — wsl --import reads it the same as a .tar.gz, extension doesn't matter.
        $rootfsUrl = "https://cdimages.ubuntu.com/ubuntu-wsl/noble/daily-live/current/noble-wsl-amd64.wsl"
        Invoke-WebRequest -Uri $rootfsUrl -OutFile "$env:TEMP\ubuntu-rootfs.tar.gz"
        New-Item -ItemType Directory -Force -Path "C:\WSL\$distro" | Out-Null
        wsl --import $distro "C:\WSL\$distro" "$env:TEMP\ubuntu-rootfs.tar.gz" --version 2
      }

      wsl -d $distro -u root -- bash -c "command -v docker || curl -fsSL https://get.docker.com | sh"
      wsl -d $distro -u root -- bash -c "service docker status >/dev/null 2>&1 || service docker start"

      Set-Content -Path $marker -Value "2"
    }

    if ((Get-Stage) -eq "2") {
      Write-Output "[stage 2] Cloning repo and building via Docker inside WSL2..."

      # WSL2's default NAT networking forwards a port a process inside it
      # listens on to localhost on the Windows host automatically — no
      # netsh portproxy rule needed for `coder port-forward` to reach it.
      $wslRepoDir = "/root/${local.repo_name}"
      $cloneCmd = "if [ ! -d $wslRepoDir/.git ]; then rm -rf $wslRepoDir; git clone --depth=1 ${data.coder_parameter.repo_url.value} $wslRepoDir; else git -C $wslRepoDir pull --ff-only || echo '[warn] local changes, skipped pull'; fi"
      wsl -d $distro -u root -- bash -c "$cloneCmd"
      wsl -d $distro -u root -- bash -c "cd $wslRepoDir && docker build -t api-python:latest . && (docker rm -f api-python-demo 2>/dev/null || true) && docker run -d --name api-python-demo -p 8000:8000 api-python:latest"

      Set-Content -Path $marker -Value "done"
      Write-Output "[stage 2] Done — app running at http://localhost:8000/docs on this instance."
    }
  EOT

  metadata {
    display_name = "Bootstrap stage"
    key          = "bootstrap_stage"
    script       = "powershell -Command \"if (Test-Path C:\\coder-bootstrap-stage.txt) { Get-Content C:\\coder-bootstrap-stage.txt } else { 'not started' }\""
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
# it (and re-doing the whole WSL2/Docker bootstrap) only happens on workspace
# delete, not on every stop/start.

resource "aws_instance" "workspace" {
  ami                    = data.aws_ssm_parameter.windows_ami.value
  instance_type          = local.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.workspace.id]
  iam_instance_profile   = var.instance_profile_name

  root_block_device {
    volume_size = 150   # Windows + WSL2 + Docker images — the Linux templates'
    volume_type = "gp3" # lesson (10Gi was too tight) sized up front, not hit again.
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
