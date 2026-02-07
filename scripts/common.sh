#!/usr/bin/env bash

SCRIPT_SOURCE="${BASH_SOURCE[0]}"
SCRIPT_DIR="${SCRIPT_SOURCE%/*}"
if [[ "${SCRIPT_DIR}" == "${SCRIPT_SOURCE}" ]]; then
  SCRIPT_DIR="."
fi
SCRIPT_DIR="$(cd "${SCRIPT_DIR}" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
STATE_ROOT="${REPO_ROOT}/state"
CACHE_ROOT="${REPO_ROOT}/cache/images"
DEFAULT_VM_NAME="tc-host"
DEFAULT_VM_IP="169.254.250.2"
DEFAULT_VM_CIDR="${DEFAULT_VM_IP}/30"
DEFAULT_DOCKER_HOST="tcp://${DEFAULT_VM_IP}:2375"
DEFAULT_HOST_TAP_IFACE="dm-tap-docker-m"
DEFAULT_HOST_TAP_IP="169.254.250.1"
DEFAULT_HOST_TAP_CIDR="${DEFAULT_HOST_TAP_IP}/30"

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

require_cmds() {
  local missing=()
  local cmd
  for cmd in "$@"; do
    if ! command -v "${cmd}" >/dev/null 2>&1; then
      missing+=("${cmd}")
    fi
  done
  if [[ ${#missing[@]} -gt 0 ]]; then
    fail "Missing required command(s): ${missing[*]}. Install them and retry."
  fi
}

require_kvm_access() {
  if [[ ! -e /dev/kvm ]]; then
    fail "/dev/kvm not found. KVM acceleration is required for this workflow."
  fi
  if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    fail "No read/write access to /dev/kvm. Add this user to the kvm group and re-login."
  fi
}

ensure_repo_dirs() {
  mkdir -p "${STATE_ROOT}" "${CACHE_ROOT}"
}

vm_dir() {
  printf '%s/%s\n' "${STATE_ROOT}" "$1"
}

state_file() {
  printf '%s/state.env\n' "$(vm_dir "$1")"
}

pid_file() {
  printf '%s/qemu.pid\n' "$(vm_dir "$1")"
}

port_in_use() {
  local port="$1"
  ss -H -ltn "sport = :${port}" | grep -q .
}

wait_for_condition() {
  local timeout_sec="$1"
  local description="$2"
  local interval_sec="$3"
  shift 3

  local start
  start=$(date +%s)

  while true; do
    if "$@"; then
      return 0
    fi

    local now elapsed
    now=$(date +%s)
    elapsed=$((now - start))
    if (( elapsed >= timeout_sec )); then
      return 1
    fi
    sleep "${interval_sec}"
  done
}

run_with_sudo() {
  if [[ ${EUID} -eq 0 ]]; then
    "$@"
    return
  fi
  if command -v sudo >/dev/null 2>&1; then
    if sudo -n "$@"; then
      return
    fi
    fail "This operation requires passwordless sudo or root privileges for host networking setup."
    return
  fi
  fail "This operation requires root privileges for host networking setup. Re-run with sudo or install sudo."
}

load_state() {
  local vm_name="$1"
  local file
  file="$(state_file "${vm_name}")"
  if [[ ! -f "${file}" ]]; then
    fail "State file not found for VM '${vm_name}' (${file})."
  fi
  # shellcheck disable=SC1090
  source "${file}"
}
