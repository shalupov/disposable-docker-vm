# Design: Disposable Docker Hosts on KVM for Testcontainers

## Goal
Provide disposable Ubuntu 24.04 LTS VMs that run Docker Engine and are reachable from the local host Docker CLI via a fixed no-TLS endpoint:

- `tcp://127.0.0.1:2375`

The workflow is optimized for local Testcontainers integration tests, not multi-tenant or remote production usage.

## Key Decisions

1. VM runtime uses direct `qemu-system-x86_64` with KVM acceleration.
2. Base image is auto-downloaded Ubuntu 24.04 cloud image (`noble`) and checksum-verified.
3. Docker is installed inside the guest from Docker CE apt repository.
4. Docker TCP exposure is guest `0.0.0.0:2375`, forwarded to host `127.0.0.1:2375`.
5. Host port is fixed to `2375`; startup fails if it cannot be bound.
6. SSH access is key-only for a dedicated `tcuser` user.
7. Every script hard-fails early when required commands are missing.

## Why Fixed Port 2375
The explicit fixed endpoint keeps Testcontainers and local tooling simple and deterministic:

- no port discovery,
- no dynamic environment handoff,
- easy reuse in shell/CI configs.

Tradeoff: no concurrent hosts on the same machine unless one is destroyed first.

## Security Posture
No TLS on Docker API is intentionally insecure. Mitigations:

- host bind restricted to loopback (`127.0.0.1`) in implementation,
- clear warning and docs emphasizing local-only use,
- disposable lifecycle to reduce persistence of risk.

## Provisioning Flow

1. Validate required commands (`qemu`, `cloud-localds`, `docker`, `ssh`, etc.).
2. Validate `/dev/kvm` access.
3. Check host port availability (`2375` and selected SSH forward port).
4. Download/verify Ubuntu cloud image.
5. Create per-VM qcow2 overlay.
6. Generate cloud-init seed ISO with:
   - SSH key auth,
   - Docker CE install,
   - daemon configured for `2375`.
7. Boot QEMU in daemon mode.
8. Wait for:
   - SSH up,
   - cloud-init complete,
   - `docker -H tcp://127.0.0.1:2375 version` success.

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
- Port conflict on `2375`: fail immediately with clear remediation.
- Cloud image checksum mismatch: re-download once; fail if mismatch persists.
- Cloud-init timeout: fail with serial log tail for debugging.
- Stale state: startup cleans stale non-running VM state automatically.

## Non-Goals

- TLS-secured daemon exposure.
- Non-loopback exposure by default.
- Multi-host orchestration.
- Hardened production container host baseline.
