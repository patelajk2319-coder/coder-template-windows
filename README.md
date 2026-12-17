# coder-template-windows

Coder template for Windows development — EC2 Windows Server 2022, real
stop/start lifecycle, the app runs directly on Windows (no containers).
**Verified end-to-end** against a real instance, including RDP — see
"How the bootstrap works" below.

## What this is

Unlike `coder-template-macos`, this is a normal Coder-managed workspace —
Windows carries none of Apple's hardware restriction, so Coder provisions
real EC2 compute directly (`aws_instance` + `coder_agent`), not an external
agent. Full start/stop/restart works, same as the Docker/Podman templates,
just on EC2 instead of Kubernetes.

Stop/start is real, not destroy/recreate: the instance persists via
`aws_ec2_instance_state` toggling its running/stopped state, so the clone +
dependency install only happens once, at workspace creation — not on every
stop/start.

## How the bootstrap works

The app runs natively on Windows, not in a container. This was originally
a WSL2 + Docker design (enable WSL2 features, reboot, import an Ubuntu
rootfs, `docker build`/`docker run` inside it) but that's fundamentally
incompatible with regular EC2 instances: WSL2's "Virtual Machine Platform"
needs nested virtualization, which AWS only exposes on bare-metal (`*.metal`)
instance types — confirmed live ("Please enable the Virtual Machine
Platform... ensure virtualization is enabled in the BIOS" even with the
Windows feature already on, on a `t3.xlarge`). Not worth the bare-metal cost
for an app with no real OS dependency on Linux, so `startup_script` instead:

1. Installs git, Python, and VS Code if missing (silent installers,
   downloaded directly — no winget/Microsoft Store, which aren't reliably
   available on this AMI).
2. Clones (or pulls) the repo to `C:\<repo-name>`.
3. `pip install`s its `requirements.txt`.
4. Starts `uvicorn main:app --host 0.0.0.0 --port 8000` in a detached process.

VS Code is ready to use the moment you RDP in — open it from the Start menu,
or `code C:\<repo-name>` from a terminal.

No reboot needed, so there's no multi-stage resume logic — the whole thing
runs start-to-finish in one `startup_script` pass. `coder port-forward
<workspace> --tcp 8000:8000` reaches the app directly (same mechanism as
RDP/`coder ssh` — the agent's own outbound tunnel, no inbound security-group
rule needed).

### Connecting via RDP

```bash
coder port-forward <workspace> --tcp 3389:3389
```

Then any RDP client (e.g. `brew install --cask windows-app`), PC name
`localhost:3389`, user `Administrator`, password from `WINDOWS_ADMIN_PASSWORD`
in `.env`.

## Prerequisites

- A reachable Coder URL, admin credentials, a `coderd` API token
- `coder-demo-eks`'s team provisioner has the EC2 IAM permissions this
  needs (`terraform/cluster/team-provisioner/ec2_irsa.tf`) — `PROVISIONER_TAG`
  must route here, no other provisioner has this role
- A VPC/subnet in the team region (`eu-west-2`) with NAT egress — this repo
  takes them as plain variables, not a remote-state read (see `.env.example`)

```bash
brew install terraform coder go-task shellcheck
```

## Quick Start

```bash
git clone https://github.com/patelajk2319-coder/coder-template-windows.git
cd coder-template-windows
cp .env.example .env   # fill in values — each one is commented
task up                 # validate, then push the template
task workspace NAME=my-windows-box
```

## Known gaps

- **Network isolation is coarser than the Linux templates'.** No
  domain-allowlisted Squid-equivalent here yet — the security group is
  port/CIDR-level only (443/80/53 egress, open destination). A real gap
  versus the Linux templates' posture, not claimed as equivalent.
- **Cost**: Windows Server licensing is baked into the EC2 hourly rate —
  meaningfully pricier per hour than the Linux templates' compute.
- **No containers.** This template intentionally doesn't run the app in
  Docker — see "How the bootstrap works" for why WSL2/Docker doesn't work on
  regular (non-bare-metal) EC2 instances. Fine for a Python app; would need
  rethinking for anything that genuinely requires Linux or container
  isolation.

## Commands

| Task | Description |
|---|---|
| `task up` | Validate, then push the template |
| `task template` | Push the template (bump `VERSION` first for a new revision) |
| `task workspace NAME=...` | Create a workspace |
| `task validate` | `terraform fmt`/`validate` + `shellcheck` |
| `task release` | Tag and push the current `VERSION` as a git release |
