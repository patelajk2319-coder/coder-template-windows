# coder-template-windows

Coder template for Windows development — EC2 Windows Server 2022, real
stop/start lifecycle, Docker via WSL2. **Not yet verified against a real
instance** — see "What's unverified" below before relying on this.

## What this is

Unlike `coder-template-macos`, this is a normal Coder-managed workspace —
Windows carries none of Apple's hardware restriction, so Coder provisions
real EC2 compute directly (`aws_instance` + `coder_agent`), not an external
agent. Full start/stop/restart works, same as the Docker/Podman templates,
just on EC2 instead of Kubernetes.

Stop/start is real, not destroy/recreate: the instance persists via
`aws_ec2_instance_state` toggling its running/stopped state, so the WSL2 +
Docker bootstrap (slow, see below) only happens once, at workspace creation
— not on every stop/start.

## How the bootstrap works

WSL2 needs a reboot after enabling its Windows features — the agent process
started by EC2's own init script doesn't survive a reboot (confirmed from
`coder/coder`'s actual `bootstrap_windows.ps1`: it runs the agent as a plain
process, not a service). So EC2 `user_data` carries `<persist>true</persist>`,
which makes EC2Launch re-run the whole user_data — including re-launching the
agent — after every boot, not just the first.

`startup_script` (which the agent runs once it connects) is staged, tracked
by `C:\coder-bootstrap-stage.txt`:

1. **Stage 0**: enable the WSL2 + VirtualMachinePlatform Windows features, reboot.
2. **Stage 1** (post-reboot): `wsl --update`, import an Ubuntu rootfs, install
   Docker inside it via `get.docker.com`.
3. **Stage 2**: clone the repo and `docker build`/`docker run` — all inside
   WSL2, not on the Windows side. WSL2's default NAT networking forwards a
   port a process inside it listens on to `localhost` on the Windows host
   automatically, so `coder port-forward <workspace> --tcp 8000:8000` reaches
   it with no extra `netsh portproxy` rule needed.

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

## What's unverified

Built and `terraform validate`d, not yet run against a real instance — real
EC2 Windows + a WSL2 bootstrap cycle costs real money and real wall-clock
time (likely 15+ minutes per attempt, probably several attempts), so this
wasn't launched speculatively. Specifically unverified:

- The staged reboot-resume sequence actually working end to end
- The Ubuntu WSL rootfs URL / `--import` flow in practice
- Docker inside WSL2 actually starting reliably on a fresh import
- WSL2 localhost-forwarding making `coder port-forward --tcp 8000:8000` work
  in practice, not just per WSL2's documented default behavior
- `aws_ec2_instance_state`'s stop/start actually preserving the bootstrapped
  state across a stop/start cycle

## Known gaps

- **Network isolation is coarser than the Linux templates'.** No
  domain-allowlisted Squid-equivalent here yet — the security group is
  port/CIDR-level only (443/80/53 egress, open destination). A real gap
  versus the Linux templates' posture, not claimed as equivalent.
- **Cost**: Windows Server licensing is baked into the EC2 hourly rate —
  meaningfully pricier per hour than the Linux templates' compute, on top of
  which this defaults to `t3.xlarge` (Windows + WSL2 + Docker need more
  baseline RAM than the Linux tiers).

## Commands

| Task | Description |
|---|---|
| `task up` | Validate, then push the template |
| `task template` | Push the template (bump `VERSION` first for a new revision) |
| `task workspace NAME=...` | Create a workspace |
| `task validate` | `terraform fmt`/`validate` + `shellcheck` |
| `task release` | Tag and push the current `VERSION` as a git release |
