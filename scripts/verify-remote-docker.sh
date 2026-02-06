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

require_cmds docker awk sed
ensure_repo_dirs

DOCKER_HOST_ENDPOINT="${DEFAULT_DOCKER_HOST}"
RUN_SMOKE="false"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  --docker-host <endpoint>  Docker TCP endpoint (default: ${DEFAULT_DOCKER_HOST})
  --smoke-run               Run a lightweight container smoke check
  -h, --help                Show this help
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --docker-host)
      DOCKER_HOST_ENDPOINT="$2"
      shift 2
      ;;
    --smoke-run)
      RUN_SMOKE="true"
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

log "Verifying Docker endpoint ${DOCKER_HOST_ENDPOINT} via local Docker CLI."
docker -H "${DOCKER_HOST_ENDPOINT}" version
docker -H "${DOCKER_HOST_ENDPOINT}" info --format 'RemoteName={{.Name}} CgroupDriver={{.CgroupDriver}} ServerVersion={{.ServerVersion}}'

if [[ "${RUN_SMOKE}" == "true" ]]; then
  log "Running smoke container on remote daemon."
  docker -H "${DOCKER_HOST_ENDPOINT}" run --rm alpine:3.20 true
fi

log "Verification successful for ${DOCKER_HOST_ENDPOINT}."
