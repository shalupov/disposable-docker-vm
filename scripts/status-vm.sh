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

require_cmds docker nc ip grep
ensure_repo_dirs
IP_BIN="$(command -v ip)"

VM_NAME="${DEFAULT_VM_NAME}"
DOCKER_HOST_ENDPOINT="${DEFAULT_DOCKER_HOST}"
VM_IP="${DEFAULT_VM_IP}"
TAP_IFACE="${DEFAULT_HOST_TAP_IFACE}"
HOST_TAP_CIDR="${DEFAULT_HOST_TAP_CIDR}"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [--name <name>]
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name)
      VM_NAME="$2"
      shift 2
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

STATE_FILE="$(state_file "${VM_NAME}")"
PID_FILE="$(pid_file "${VM_NAME}")"

if [[ ! -f "${STATE_FILE}" ]]; then
  echo "state: missing"
  echo "vm: ${VM_NAME}"
  exit 2
fi

# shellcheck disable=SC1090
source "${STATE_FILE}"
DOCKER_HOST_ENDPOINT="${DOCKER_HOST:-${DOCKER_HOST_ENDPOINT}}"

healthy=0
partial=0

echo "vm: ${VM_NAME}"
echo "vm-ip: ${VM_IP}"
echo "docker-host: ${DOCKER_HOST_ENDPOINT}"

if [[ -f "${PID_FILE}" ]]; then
  pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
  if [[ -n "${pid}" ]] && kill -0 "${pid}" >/dev/null 2>&1; then
    echo "qemu: running (pid=${pid})"
  else
    echo "qemu: not-running"
    partial=1
  fi
else
  echo "qemu: pid-file-missing"
  partial=1
fi

if "${IP_BIN}" link show dev "${TAP_IFACE}" >/dev/null 2>&1; then
  echo "tap: present (${TAP_IFACE})"
  if "${IP_BIN}" -4 addr show dev "${TAP_IFACE}" | grep -q "inet ${HOST_TAP_CIDR}"; then
    echo "tap-ip: configured (${HOST_TAP_CIDR})"
  else
    echo "tap-ip: missing (${HOST_TAP_CIDR})"
    partial=1
  fi
else
  echo "tap: missing (${TAP_IFACE})"
  partial=1
fi

if nc -z "${VM_IP}" 22 >/dev/null 2>&1; then
  echo "ssh: reachable (${VM_IP}:22)"
else
  echo "ssh: unreachable (${VM_IP}:22)"
  partial=1
fi

if docker -H "${DOCKER_HOST_ENDPOINT}" version >/dev/null 2>&1; then
  echo "docker: reachable (${DOCKER_HOST_ENDPOINT})"
  healthy=1
else
  echo "docker: unreachable (${DOCKER_HOST_ENDPOINT})"
  partial=1
fi

if (( healthy == 1 && partial == 0 )); then
  echo "status: healthy"
  exit 0
fi

echo "status: degraded"
exit 1
