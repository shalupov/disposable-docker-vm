# Design: Disposable Docker Hosts on KVM for Testcontainers

## Goal
Provide disposable Ubuntu 24.04 LTS VMs that run Docker Engine and are reachable from the local host Docker CLI via a fixed no-TLS endpoint:

- `tcp://169.254.250.2:2375`

The workflow is optimized for local Testcontainers integration tests, not multi-tenant or remote production usage.

## Key Decisions

1. VM runtime uses direct `qemu-system-x86_64` with KVM acceleration.
2. Base image is auto-downloaded Ubuntu 24.04 cloud image (`noble`) and checksum-verified.
3. Docker is installed inside the guest from Docker CE apt repository.
4. Docker TCP exposure is guest `169.254.250.2:2375` on a dedicated host-only TAP link.
5. Host-only link uses fixed addressing:
   - host TAP interface `dm-tap-docker-m` at `169.254.250.1/30` (15-char Linux iface limit)
   - guest interface at `169.254.250.2/30`
6. Guest uses a second QEMU user-mode NIC only for outbound package installation/provisioning egress.
7. SSH access is key-only for a dedicated `tcuser` user.
8. Every script hard-fails early when required commands are missing.

## Why Fixed VM IP
A fixed guest endpoint keeps Testcontainers and local tooling deterministic:

- no port discovery,
- no runtime env file lookups,
- stable Docker endpoint and host override value.

Tradeoff: single default VM address per host workflow.

## Security Posture
No TLS on Docker API is intentionally insecure. Mitigations:

- Docker API binds only to the host-only guest IP `169.254.250.2`,
- dedicated /30 segment limits exposure to host + VM,
- clear warning and docs emphasizing local-only use,
- disposable lifecycle to reduce persistence of risk.

## Provisioning Flow

1. Validate required commands (`qemu`, `cloud-localds`, `docker`, `ssh`, `ip`, etc.).
2. Validate `/dev/kvm` access.
3. Create/reset TAP interface and assign host IP (`169.254.250.1/30`).
4. Download/verify Ubuntu cloud image.
5. Create per-VM qcow2 overlay.
6. Generate cloud-init seed ISO with:
   - SSH key auth,
   - static host-only guest IP `169.254.250.2/30`,
   - Docker CE install,
   - daemon configured for `169.254.250.2:2375`.
7. Boot QEMU in daemon mode with two NICs:
   - user-mode NIC for outbound internet,
   - TAP NIC for host<->guest traffic.
8. Wait for:
   - SSH up on `169.254.250.2:22`,
   - cloud-init complete,
   - `docker -H tcp://169.254.250.2:2375 version` success.

## Installation and Service Lifecycle

- Installer script: `scripts/install-to-opt.sh`
- Default install path: `/opt/docker-machine`
- Default service: `docker-machine-vm.service`
- `/opt` installs enforce recursive `root:root` ownership
- Unit model:
  - `ExecStart`: `start-vm.sh --name tc-host`
  - `ExecStop`: `destroy-vm.sh --name tc-host`
  - `Type=oneshot` + `RemainAfterExit=yes`

This makes service lifecycle match disposable-host intent:

- start service => provision and wait for ready Docker endpoint.
- stop service => destroy VM and clean runtime state.

## Failure Modes and Handling

- Missing host dependency: fail immediately with missing command list.
- Missing root capability for TAP operations: fail with clear remediation.
- Cloud image checksum mismatch: re-download once; fail if mismatch persists.
- Cloud-init timeout: fail with serial log tail for debugging.
- Stale state: startup cleans stale non-running VM state automatically.

## Non-Goals

- TLS-secured daemon exposure.
- Non-local exposure of Docker API.
- Multi-host orchestration.
- Hardened production container host baseline.
