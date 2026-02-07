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

require_cmds rm date ip
ensure_repo_dirs
IP_BIN="$(command -v ip)"

VM_NAME="${DEFAULT_VM_NAME}"
PURGE_CACHE="false"
TAP_IFACE="${DEFAULT_HOST_TAP_IFACE}"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  --name <name>    VM name (default: ${DEFAULT_VM_NAME})
  --purge-cache    Remove cached Ubuntu cloud image
  -h, --help       Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name)
      VM_NAME="$2"
      shift 2
      ;;
    --purge-cache)
      PURGE_CACHE="true"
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

VM_DIR="$(vm_dir "${VM_NAME}")"
STATE_FILE="$(state_file "${VM_NAME}")"
PID_FILE="$(pid_file "${VM_NAME}")"

if [[ -f "${STATE_FILE}" ]]; then
  # shellcheck disable=SC1090
  source "${STATE_FILE}"
  TAP_IFACE="${HOST_TAP_IFACE:-${TAP_IFACE}}"
fi

if [[ -f "${PID_FILE}" ]]; then
  pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
  if [[ -n "${pid}" ]] && kill -0 "${pid}" >/dev/null 2>&1; then
    log "Stopping VM '${VM_NAME}' (PID ${pid})."
    kill "${pid}" >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do
      if ! kill -0 "${pid}" >/dev/null 2>&1; then
        break
      fi
      sleep 1
    done
    if kill -0 "${pid}" >/dev/null 2>&1; then
      log "VM process still running; forcing kill -9 on PID ${pid}."
      kill -9 "${pid}" >/dev/null 2>&1 || true
    fi
  fi
fi

if [[ -d "${VM_DIR}" ]]; then
  log "Removing VM state directory ${VM_DIR}."
  rm -rf "${VM_DIR}"
fi

if "${IP_BIN}" link show dev "${TAP_IFACE}" >/dev/null 2>&1; then
  log "Removing tap interface ${TAP_IFACE}."
  run_with_sudo "${IP_BIN}" link set "${TAP_IFACE}" down || true
  run_with_sudo "${IP_BIN}" tuntap del dev "${TAP_IFACE}" mode tap || true
fi

if [[ "${PURGE_CACHE}" == "true" ]]; then
  log "Purging cached Ubuntu cloud image data from ${CACHE_ROOT}."
  rm -rf "${CACHE_ROOT}"
fi

log "Destroy complete for VM '${VM_NAME}'."
