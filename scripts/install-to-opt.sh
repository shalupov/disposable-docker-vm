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

TARGET_DIR="/opt/docker-machine"
VM_NAME="tc-host"
SERVICE_NAME="docker-machine-vm.service"
UNIT_DIR="/etc/systemd/system"
FORCE="false"
ENABLE="false"
START="false"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Install this project under /opt and install a systemd unit to manage VM lifecycle.

Options:
  --target-dir <path>     Install directory (default: /opt/docker-machine)
  --unit-dir <path>       systemd unit directory (default: /etc/systemd/system)
  --service-name <name>   Unit filename (default: docker-machine-vm.service)
  --vm-name <name>        VM name for ExecStart/ExecStop (default: tc-host)
  --force                 Replace existing install and unit file
  --enable                Enable systemd unit after install
  --start                 Start unit after install (implies daemon-reload)
  -h, --help              Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target-dir)
      TARGET_DIR="$2"
      shift 2
      ;;
    --unit-dir)
      UNIT_DIR="$2"
      shift 2
      ;;
    --service-name)
      SERVICE_NAME="$2"
      shift 2
      ;;
    --vm-name)
      VM_NAME="$2"
      shift 2
      ;;
    --force)
      FORCE="true"
      shift
      ;;
    --enable)
      ENABLE="true"
      shift
      ;;
    --start)
      START="true"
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

[[ -n "${TARGET_DIR}" ]] || fail "--target-dir cannot be empty"
[[ -n "${UNIT_DIR}" ]] || fail "--unit-dir cannot be empty"
[[ -n "${SERVICE_NAME}" ]] || fail "--service-name cannot be empty"
[[ -n "${VM_NAME}" ]] || fail "--vm-name cannot be empty"

require_cmds install cp mkdir rm sed mktemp

is_opt_target="false"
if [[ "${TARGET_DIR}" == "/opt" || "${TARGET_DIR}" == /opt/* ]]; then
  is_opt_target="true"
  require_cmds chown
fi

if [[ ! -f "${REPO_ROOT}/systemd/docker-machine-vm.service.tpl" ]]; then
  fail "Missing unit template: ${REPO_ROOT}/systemd/docker-machine-vm.service.tpl"
fi

if [[ "${UNIT_DIR}" == "/etc/systemd/system" || "${ENABLE}" == "true" || "${START}" == "true" ]]; then
  require_cmds systemctl
fi

UNIT_PATH="${UNIT_DIR}/${SERVICE_NAME}"
ROOT_CMD=()

needs_root="false"
if [[ ${EUID} -ne 0 ]]; then
  if [[ "${UNIT_DIR}" == "/etc/systemd/system" || "${ENABLE}" == "true" || "${START}" == "true" ]]; then
    needs_root="true"
  fi
  if [[ "${is_opt_target}" == "true" ]]; then
    needs_root="true"
  fi
fi

if [[ "${needs_root}" == "true" ]]; then
  if command -v sudo >/dev/null 2>&1; then
    ROOT_CMD=(sudo)
  else
    fail "Root privileges are required for this install target. Re-run as root or install sudo."
  fi
fi

service_active="false"
if [[ "${UNIT_DIR}" == "/etc/systemd/system" ]]; then
  if systemctl is-active --quiet "${SERVICE_NAME}" 2>/dev/null; then
    service_active="true"
  fi
fi

if [[ -e "${TARGET_DIR}" && "${FORCE}" != "true" ]]; then
  fail "Target directory ${TARGET_DIR} already exists. Use --force to replace it."
fi

if [[ -e "${UNIT_PATH}" && "${FORCE}" != "true" ]]; then
  fail "Unit file ${UNIT_PATH} already exists. Use --force to replace it."
fi

if [[ "${service_active}" == "true" ]]; then
  log "Stopping active service ${SERVICE_NAME} before reinstall."
  "${ROOT_CMD[@]}" systemctl stop "${SERVICE_NAME}"
fi

if [[ -e "${TARGET_DIR}" ]]; then
  log "Removing existing install at ${TARGET_DIR}."
  "${ROOT_CMD[@]}" rm -rf "${TARGET_DIR}"
fi

log "Installing project files to ${TARGET_DIR}."
"${ROOT_CMD[@]}" mkdir -p "${TARGET_DIR}" "${TARGET_DIR}/scripts" "${TARGET_DIR}/systemd" "${TARGET_DIR}/cache/images" "${TARGET_DIR}/state"
"${ROOT_CMD[@]}" cp -a "${REPO_ROOT}/scripts/." "${TARGET_DIR}/scripts/"
"${ROOT_CMD[@]}" cp -a "${REPO_ROOT}/systemd/." "${TARGET_DIR}/systemd/"

for f in README.md DESIGN.md AGENTS.md .gitignore; do
  if [[ -f "${REPO_ROOT}/${f}" ]]; then
    "${ROOT_CMD[@]}" install -m 0644 "${REPO_ROOT}/${f}" "${TARGET_DIR}/${f}"
  fi
done

if [[ "${is_opt_target}" == "true" ]]; then
  log "Enforcing root ownership for ${TARGET_DIR}."
  "${ROOT_CMD[@]}" chown -R root:root "${TARGET_DIR}"
fi

log "Installing systemd unit to ${UNIT_PATH}."
"${ROOT_CMD[@]}" mkdir -p "${UNIT_DIR}"
rendered_unit="$(mktemp)"
trap 'rm -f "${rendered_unit}"' EXIT
sed \
  -e "s|__TARGET_DIR__|${TARGET_DIR}|g" \
  -e "s|__VM_NAME__|${VM_NAME}|g" \
  "${REPO_ROOT}/systemd/docker-machine-vm.service.tpl" > "${rendered_unit}"
"${ROOT_CMD[@]}" install -m 0644 "${rendered_unit}" "${UNIT_PATH}"

if [[ "${UNIT_DIR}" == "/etc/systemd/system" || "${ENABLE}" == "true" || "${START}" == "true" ]]; then
  log "Reloading systemd daemon."
  "${ROOT_CMD[@]}" systemctl daemon-reload
fi

if [[ "${ENABLE}" == "true" ]]; then
  log "Enabling ${SERVICE_NAME}."
  "${ROOT_CMD[@]}" systemctl enable "${SERVICE_NAME}"
fi

if [[ "${START}" == "true" ]]; then
  log "Starting ${SERVICE_NAME}."
  "${ROOT_CMD[@]}" systemctl start "${SERVICE_NAME}"
fi

log "Install complete."
log "Installed VM service: ${SERVICE_NAME}"
log "Start manually: sudo systemctl start ${SERVICE_NAME}"
log "Stop (destroys VM): sudo systemctl stop ${SERVICE_NAME}"
