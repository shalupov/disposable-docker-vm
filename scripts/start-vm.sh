#!/usr/bin/env bash
set -euo pipefail

SCRIPT_SOURCE="${BASH_SOURCE[0]}"
SCRIPT_DIR="${SCRIPT_SOURCE%/*}"
if [[ "${SCRIPT_DIR}" == "${SCRIPT_SOURCE}" ]]; then
  SCRIPT_DIR="."
fi
SCRIPT_DIR="$(cd "${SCRIPT_DIR}" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

require_cmds qemu-system-x86_64 qemu-img cloud-localds curl sha256sum docker ssh ssh-keygen nc ip awk grep sed date tail
require_kvm_access
ensure_repo_dirs
IP_BIN="$(command -v ip)"

VM_NAME="${DEFAULT_VM_NAME}"
CPUS="2"
MEMORY_MB="4096"
DISK_GB="30"
TIMEOUT_SEC="900"
REUSE="false"

DOCKER_HOST_ENDPOINT="${DEFAULT_DOCKER_HOST}"
VM_IP="${DEFAULT_VM_IP}"
VM_CIDR="${DEFAULT_VM_CIDR}"
TAP_IFACE="${DEFAULT_HOST_TAP_IFACE}"
HOST_TAP_CIDR="${DEFAULT_HOST_TAP_CIDR}"

INTERNET_MAC="52:54:00:aa:10:01"
HOSTONLY_MAC="52:54:00:aa:10:02"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  --name <name>         VM name (default: ${DEFAULT_VM_NAME})
  --cpus <count>        vCPU count (default: 2)
  --memory-mb <mb>      RAM in MB (default: 4096)
  --disk-gb <gb>        Disk size in GB (default: 30)
  --timeout-sec <sec>   Start timeout (default: 900)
  --reuse               Reuse existing running VM if healthy
  -h, --help            Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name)
      VM_NAME="$2"
      shift 2
      ;;
    --cpus)
      CPUS="$2"
      shift 2
      ;;
    --memory-mb)
      MEMORY_MB="$2"
      shift 2
      ;;
    --disk-gb)
      DISK_GB="$2"
      shift 2
      ;;
    --timeout-sec)
      TIMEOUT_SEC="$2"
      shift 2
      ;;
    --reuse)
      REUSE="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "Unknown argument: $1"
      ;;
  esac
done

[[ "${CPUS}" =~ ^[0-9]+$ ]] || fail "--cpus must be a positive integer"
[[ "${MEMORY_MB}" =~ ^[0-9]+$ ]] || fail "--memory-mb must be a positive integer"
[[ "${DISK_GB}" =~ ^[0-9]+$ ]] || fail "--disk-gb must be a positive integer"
[[ "${TIMEOUT_SEC}" =~ ^[0-9]+$ ]] || fail "--timeout-sec must be a positive integer"

VM_DIR="$(vm_dir "${VM_NAME}")"
STATE_FILE="$(state_file "${VM_NAME}")"
PID_FILE="$(pid_file "${VM_NAME}")"
BASE_IMAGE_URL="https://cloud-images.ubuntu.com/noble/current"
BASE_IMAGE_NAME="noble-server-cloudimg-amd64.img"
BASE_IMAGE_PATH="${CACHE_ROOT}/${BASE_IMAGE_NAME}"
SHA256SUMS_PATH="${CACHE_ROOT}/SHA256SUMS"
OVERLAY_PATH="${VM_DIR}/disk.qcow2"
SEED_IMAGE_PATH="${VM_DIR}/seed.iso"
USER_DATA_PATH="${VM_DIR}/user-data"
META_DATA_PATH="${VM_DIR}/meta-data"
NETWORK_CONFIG_PATH="${VM_DIR}/network-config"
SERIAL_LOG_PATH="${VM_DIR}/serial.log"
SSH_KEY_PATH="${VM_DIR}/id_ed25519"
SSH_PUB_KEY_PATH="${SSH_KEY_PATH}.pub"
KNOWN_HOSTS_PATH="${VM_DIR}/known_hosts"

if [[ -f "${STATE_FILE}" && -f "${PID_FILE}" ]]; then
  old_pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
  if [[ -n "${old_pid}" ]] && kill -0 "${old_pid}" >/dev/null 2>&1; then
    if [[ "${REUSE}" == "true" ]]; then
      log "VM '${VM_NAME}' already running with PID ${old_pid}; verifying Docker endpoint."
      if docker -H "${DOCKER_HOST_ENDPOINT}" version >/dev/null 2>&1; then
        echo "DOCKER_HOST=${DOCKER_HOST_ENDPOINT}"
        echo "VM_NAME=${VM_NAME}"
        echo "SSH=ssh -i ${SSH_KEY_PATH} tcuser@${VM_IP}"
        exit 0
      fi
      fail "VM appears running but Docker endpoint ${DOCKER_HOST_ENDPOINT} is not healthy."
    fi
    fail "VM '${VM_NAME}' is already running (PID ${old_pid}). Use scripts/destroy-vm.sh first or rerun with --reuse."
  fi
  log "Found stale state for '${VM_NAME}', cleaning ${VM_DIR}."
  rm -rf "${VM_DIR}"
fi

configure_tap_interface() {
  if "${IP_BIN}" link show dev "${TAP_IFACE}" >/dev/null 2>&1; then
    log "Resetting existing tap interface ${TAP_IFACE}."
    run_with_sudo "${IP_BIN}" link set "${TAP_IFACE}" down || true
    run_with_sudo "${IP_BIN}" tuntap del dev "${TAP_IFACE}" mode tap || true
  fi

  log "Creating host-only tap interface ${TAP_IFACE} (${HOST_TAP_CIDR})."
  run_with_sudo "${IP_BIN}" tuntap add dev "${TAP_IFACE}" mode tap user "$(id -un)"
  run_with_sudo "${IP_BIN}" addr flush dev "${TAP_IFACE}"
  run_with_sudo "${IP_BIN}" addr add "${HOST_TAP_CIDR}" dev "${TAP_IFACE}"
  run_with_sudo "${IP_BIN}" link set "${TAP_IFACE}" up
}

configure_tap_interface

mkdir -p "${VM_DIR}"

if [[ ! -f "${SSH_KEY_PATH}" ]]; then
  log "Generating SSH keypair at ${SSH_KEY_PATH}."
  ssh-keygen -q -t ed25519 -N "" -f "${SSH_KEY_PATH}" -C "${VM_NAME}@docker-machine"
fi

log "Refreshing checksum metadata for Ubuntu 24.04 cloud image."
curl -fsSL "${BASE_IMAGE_URL}/SHA256SUMS" -o "${SHA256SUMS_PATH}.tmp"
mv "${SHA256SUMS_PATH}.tmp" "${SHA256SUMS_PATH}"

expected_sha="$(awk '$2=="*noble-server-cloudimg-amd64.img" || $2=="noble-server-cloudimg-amd64.img" {print $1; exit}' "${SHA256SUMS_PATH}")"
[[ -n "${expected_sha}" ]] || fail "Failed to extract checksum for ${BASE_IMAGE_NAME} from ${SHA256SUMS_PATH}."

need_download="false"
if [[ ! -f "${BASE_IMAGE_PATH}" ]]; then
  need_download="true"
else
  current_sha="$(sha256sum "${BASE_IMAGE_PATH}" | awk '{print $1}')"
  if [[ "${current_sha}" != "${expected_sha}" ]]; then
    log "Cached base image checksum mismatch; re-downloading ${BASE_IMAGE_NAME}."
    need_download="true"
  fi
fi

if [[ "${need_download}" == "true" ]]; then
  log "Downloading Ubuntu 24.04 image ${BASE_IMAGE_NAME}."
  curl -fL --progress-bar "${BASE_IMAGE_URL}/${BASE_IMAGE_NAME}" -o "${BASE_IMAGE_PATH}.tmp"
  mv "${BASE_IMAGE_PATH}.tmp" "${BASE_IMAGE_PATH}"
fi

final_sha="$(sha256sum "${BASE_IMAGE_PATH}" | awk '{print $1}')"
[[ "${final_sha}" == "${expected_sha}" ]] || fail "Checksum verification failed for ${BASE_IMAGE_PATH}."

log "Creating overlay disk ${OVERLAY_PATH} (${DISK_GB}G)."
qemu-img create -f qcow2 -F qcow2 -b "${BASE_IMAGE_PATH}" "${OVERLAY_PATH}" "${DISK_GB}G" >/dev/null

ssh_pub_key="$(cat "${SSH_PUB_KEY_PATH}")"
cat > "${USER_DATA_PATH}" <<CLOUDCFG
#cloud-config
users:
  - name: tcuser
    gecos: Testcontainers User
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - ${ssh_pub_key}
ssh_pwauth: false
disable_root: true
write_files:
  - path: /etc/systemd/system/docker.service.d/override.conf
    owner: root:root
    permissions: '0644'
    content: |
      [Service]
      ExecStart=
      ExecStart=/usr/bin/dockerd
  - path: /etc/docker/daemon.json
    owner: root:root
    permissions: '0644'
    content: |
      {
        "hosts": ["unix:///var/run/docker.sock", "tcp://${VM_IP}:2375"],
        "log-driver": "json-file",
        "log-opts": {
          "max-size": "10m",
          "max-file": "3"
        }
      }
runcmd:
  - [bash, -lc, 'set -euo pipefail; apt-get update']
  - [bash, -lc, 'set -euo pipefail; apt-get install -y ca-certificates curl gnupg']
  - [bash, -lc, 'set -euo pipefail; install -m 0755 -d /etc/apt/keyrings']
  - [bash, -lc, 'set -euo pipefail; curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg']
  - [bash, -lc, 'set -euo pipefail; chmod a+r /etc/apt/keyrings/docker.gpg']
  - [bash, -lc, 'set -euo pipefail; echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu noble stable" > /etc/apt/sources.list.d/docker.list']
  - [bash, -lc, 'set -euo pipefail; apt-get update']
  - [bash, -lc, 'set -euo pipefail; apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin']
  - [bash, -lc, 'set -euo pipefail; systemctl daemon-reload']
  - [bash, -lc, 'set -euo pipefail; systemctl enable --now docker']
  - [bash, -lc, 'set -euo pipefail; usermod -aG docker tcuser']
final_message: "Cloud-init provisioning complete"
CLOUDCFG

cat > "${META_DATA_PATH}" <<METADATA
instance-id: ${VM_NAME}
local-hostname: ${VM_NAME}
METADATA

cat > "${NETWORK_CONFIG_PATH}" <<NETCFG
version: 2
ethernets:
  wan0:
    match:
      macaddress: "${INTERNET_MAC}"
    set-name: wan0
    dhcp4: true
    dhcp6: false
  host0:
    match:
      macaddress: "${HOSTONLY_MAC}"
    set-name: host0
    dhcp4: false
    dhcp6: false
    addresses:
      - ${VM_CIDR}
NETCFG

log "Generating cloud-init seed ISO ${SEED_IMAGE_PATH}."
cloud-localds --network-config="${NETWORK_CONFIG_PATH}" "${SEED_IMAGE_PATH}" "${USER_DATA_PATH}" "${META_DATA_PATH}"

log "Starting VM '${VM_NAME}' with Docker endpoint ${DOCKER_HOST_ENDPOINT}."
qemu-system-x86_64 \
  -enable-kvm \
  -machine q35,accel=kvm \
  -cpu host \
  -smp "${CPUS}" \
  -m "${MEMORY_MB}" \
  -name "${VM_NAME}" \
  -daemonize \
  -pidfile "${PID_FILE}" \
  -drive if=virtio,format=qcow2,file="${OVERLAY_PATH}" \
  -drive if=virtio,media=cdrom,readonly=on,file="${SEED_IMAGE_PATH}" \
  -netdev user,id=wan0 \
  -device virtio-net-pci,netdev=wan0,mac="${INTERNET_MAC}" \
  -netdev tap,id=host0,ifname="${TAP_IFACE}",script=no,downscript=no \
  -device virtio-net-pci,netdev=host0,mac="${HOSTONLY_MAC}" \
  -display none \
  -serial file:"${SERIAL_LOG_PATH}"

if [[ ! -f "${PID_FILE}" ]]; then
  fail "QEMU did not create pid file at ${PID_FILE}."
fi

vm_pid="$(cat "${PID_FILE}")"
if ! kill -0 "${vm_pid}" >/dev/null 2>&1; then
  fail "QEMU process ${vm_pid} is not running after startup."
fi

cat > "${STATE_FILE}" <<STATE
VM_NAME=${VM_NAME}
VM_PID=${vm_pid}
VM_IP=${VM_IP}
VM_CIDR=${VM_CIDR}
HOST_TAP_IFACE=${TAP_IFACE}
HOST_TAP_CIDR=${HOST_TAP_CIDR}
DOCKER_HOST=${DOCKER_HOST_ENDPOINT}
SSH_USER=tcuser
SSH_KEY_PATH=${SSH_KEY_PATH}
KNOWN_HOSTS_PATH=${KNOWN_HOSTS_PATH}
SERIAL_LOG_PATH=${SERIAL_LOG_PATH}
OVERLAY_PATH=${OVERLAY_PATH}
SEED_IMAGE_PATH=${SEED_IMAGE_PATH}
BASE_IMAGE_PATH=${BASE_IMAGE_PATH}
STATE

ssh_ready() {
  nc -z "${VM_IP}" 22 >/dev/null 2>&1
}

cloud_init_ready() {
  ssh \
    -i "${SSH_KEY_PATH}" \
    -o BatchMode=yes \
    -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile="${KNOWN_HOSTS_PATH}" \
    -o ConnectTimeout=5 \
    "tcuser@${VM_IP}" \
    'test -f /var/lib/cloud/instance/boot-finished' >/dev/null 2>&1
}

docker_ready() {
  docker -H "${DOCKER_HOST_ENDPOINT}" version >/dev/null 2>&1
}

log "Waiting for SSH to become reachable on ${VM_IP}:22."
if ! wait_for_condition "${TIMEOUT_SEC}" "ssh readiness" 2 ssh_ready; then
  tail -n 100 "${SERIAL_LOG_PATH}" >&2 || true
  fail "Timed out waiting for SSH on ${VM_IP}:22."
fi

log "Waiting for cloud-init to finish provisioning inside the VM."
if ! wait_for_condition "${TIMEOUT_SEC}" "cloud-init boot-finished" 5 cloud_init_ready; then
  tail -n 120 "${SERIAL_LOG_PATH}" >&2 || true
  fail "Timed out waiting for cloud-init completion."
fi

log "Waiting for Docker endpoint ${DOCKER_HOST_ENDPOINT} to be accessible from local Docker CLI."
if ! wait_for_condition "${TIMEOUT_SEC}" "docker api readiness" 3 docker_ready; then
  tail -n 120 "${SERIAL_LOG_PATH}" >&2 || true
  fail "Timed out waiting for Docker API at ${DOCKER_HOST_ENDPOINT}."
fi

echo "DOCKER_HOST=${DOCKER_HOST_ENDPOINT}"
echo "VM_NAME=${VM_NAME}"
echo "VM_IP=${VM_IP}"
echo "SSH=ssh -i ${SSH_KEY_PATH} tcuser@${VM_IP}"
