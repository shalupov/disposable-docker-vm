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

require_cmds docker nc date
ensure_repo_dirs

VM_NAME="${DEFAULT_VM_NAME}"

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

healthy=0
partial=0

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

if nc -z 127.0.0.1 "${SSH_PORT}" >/dev/null 2>&1; then
  echo "ssh: reachable (127.0.0.1:${SSH_PORT})"
else
  echo "ssh: unreachable (127.0.0.1:${SSH_PORT})"
  partial=1
fi

if docker -H "${DOCKER_HOST}" version >/dev/null 2>&1; then
  echo "docker: reachable (${DOCKER_HOST})"
  healthy=1
else
  echo "docker: unreachable (${DOCKER_HOST})"
  partial=1
fi

if (( healthy == 1 && partial == 0 )); then
  echo "status: healthy"
  exit 0
fi

echo "status: degraded"
exit 1
