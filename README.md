# docker-machine

Disposable Ubuntu 24.04 KVM VM with Docker Engine exposed to local host as:

- `DOCKER_HOST=tcp://169.254.250.2:2375`

This is designed for local Testcontainers workflows.

## Prerequisites

Required host commands (checked by scripts, hard-fail if missing):

- `qemu-system-x86_64`
- `qemu-img`
- `cloud-localds`
- `curl`
- `sha256sum`
- `docker`
- `ssh`
- `ssh-keygen`
- `nc`
- `ip`
- plus standard coreutils (`awk`, `grep`, `sed`, `date`, `tail`, `rm`)

System requirements:

- Linux host with KVM support (`/dev/kvm`)
- Current user has read/write access to `/dev/kvm`
- Root privileges (or `sudo`) to create/manage the TAP interface
- Internet access for first image download and guest package installation

## Quick Start

Start VM and wait until Docker is reachable:

```bash
scripts/start-vm.sh
```

Expected output includes:

```bash
DOCKER_HOST=tcp://169.254.250.2:2375
VM_IP=169.254.250.2
```

Verify remote Docker access from local Docker CLI:

```bash
scripts/verify-remote-docker.sh
```

Check current status:

```bash
scripts/status-vm.sh
```

Destroy VM and clean runtime state:

```bash
scripts/destroy-vm.sh
```

## Network Contract

The Docker endpoint is fixed to VM IP `169.254.250.2:2375`.

Host/guest networking is fixed to a host-only TAP segment:

- host interface: `dm-tap-docker-m` (Linux interface names max at 15 chars)
- host address: `169.254.250.1/30`
- guest address: `169.254.250.2/30`

Container published ports are reachable from the host via `169.254.250.2:<port>`.

## Testcontainers Usage

Use the fixed endpoint in your test environment:

```bash
export DOCKER_HOST=tcp://169.254.250.2:2375
export TESTCONTAINERS_HOST_OVERRIDE=169.254.250.2
```

Then run your tests normally.

## Install Under /opt + systemd

Install this project into `/opt/docker-machine` and install a unit that:

- creates/starts VM on `systemctl start`
- destroys VM on `systemctl stop`

```bash
scripts/install-to-opt.sh --enable
```

Service name is `docker-machine-vm.service` by default.
Unit source files in repo:

- `systemd/docker-machine-vm.service` (default `/opt/docker-machine` + `tc-host`)
- `systemd/docker-machine-vm.service.tpl` (installer-rendered template)

Common commands:

```bash
sudo systemctl start docker-machine-vm.service
sudo systemctl status docker-machine-vm.service
sudo systemctl stop docker-machine-vm.service
```

Stop action runs destroy script, so stopping the service removes VM runtime state.

Security contract for `/opt` installs:

- installer enforces `root:root` ownership recursively under target dir
- avoids retaining source-repo user ownership on copied files

Installer options:

```bash
scripts/install-to-opt.sh --help
```

## Script Options

Start options:

```bash
scripts/start-vm.sh --help
```

Includes options for VM name/resources, timeout, and `--reuse`.

Destroy options:

```bash
scripts/destroy-vm.sh --help
```

Includes `--purge-cache` to remove downloaded base image cache.

## Security Warning

Docker API on TCP without TLS is insecure by design.

Safety boundary in this project:

- Docker daemon binds to dedicated host-only VM link address (`169.254.250.2`)
- no Docker API bind on host loopback or external interfaces
- intended for local disposable test environments only

Do not expose this endpoint to untrusted networks.

## Troubleshooting

Tap permission error:

- Run scripts as root or ensure `sudo` is available for TAP setup.

KVM access error:

- Ensure `/dev/kvm` exists and your user is in `kvm` group.

Provisioning timeout:

- Check serial log in `state/<vm-name>/serial.log`.
- Retry with higher timeout: `scripts/start-vm.sh --timeout-sec 1200`
