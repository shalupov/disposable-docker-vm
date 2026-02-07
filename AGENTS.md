# AGENTS.md

## Repository Intent
This repository exists to provide disposable local Docker hosts (Ubuntu 24.04 KVM VMs) for Testcontainers workflows.

## Non-Negotiable Contracts

1. Local Docker endpoint is fixed to `tcp://169.254.250.2:2375`.
2. Host-only TAP network is fixed to:
   - interface `dm-tap-docker-m`
   - host `169.254.250.1/30`
   - guest `169.254.250.2/30`
3. Scripts must perform preflight dependency checks and hard-fail with clear missing-command errors.
4. Startup success means local Docker CLI can actually talk to remote daemon (`docker -H tcp://169.254.250.2:2375 version`), not only VM boot success.
5. Do not silently weaken security controls around Docker TCP exposure.

## Coding Expectations

- Use bash with `set -euo pipefail`.
- Keep logic idempotent where possible (`destroy` should be safe to rerun).
- Keep runtime state under `state/` and image cache under `cache/images/`.
- Any behavioral change must update `README.md` and `DESIGN.md`.
- Do not silently weaken security controls around Docker TCP exposure.

## Validation Sequence for Changes
Run these in order when updating scripts:

1. `scripts/start-vm.sh`
2. `scripts/verify-remote-docker.sh`
3. `scripts/status-vm.sh`
4. `scripts/destroy-vm.sh`

If any step fails, capture output and fix before considering work complete.
