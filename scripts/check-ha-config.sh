#!/usr/bin/env bash
#
# Check a Home Assistant config directory and fail when Home Assistant would
# refuse any part of it. This is the check behind the required `check-config`
# job (.github/workflows/ha-config-check.yml).
#
# Runs `check_config --fail-on-warnings` in the home-assistant image for the
# version in .ha-version, with the directory mounted read-only. The exit code
# of plain check_config is not enough (lentago/epigaea#614). It is 1 only for
# config that stops Home Assistant starting. It is 0 when:
#   - an automation, a script or a template entity fails validation. Home
#     Assistant drops that item, logs one error for it and loads the rest.
#   - YAML for most other integrations fails its schema (a scene, a light
#     group, a sensor platform). check_config lists it under "Incorrect
#     config", as a warning.
# --fail-on-warnings makes the second kind exit 1. Nothing makes the first
# kind exit 1, so this script also fails on any ERROR or CRITICAL log line in
# the output. A config that loads whole prints none. WARNING lines do not
# fail the check: Home Assistant logs deprecations there and still loads the
# config.
#
# Usage: check-ha-config.sh [<config-dir>]
#   <config-dir>  directory holding configuration.yaml (default: the repo
#                 root). It needs a secrets.yaml; CI copies secrets.fake.yaml
#                 to it first.
#   HA_VERSION    image tag (default: the repo's .ha-version)
#   DOCKER        docker binary (default: docker)
#
# Exit: 0 Home Assistant accepts the whole config; 1 it refuses some or all of
#       it; 2 usage error; 3 the check could not run (no configuration.yaml,
#       no docker, or the image could not be pulled or started).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly REPO_ROOT

# Print the error-level log lines in the check_config output on stdin.
#
# check_config logs in Python's default format, LEVEL:logger:message, from the
# first column. Its own report is coloured and indents the config it echoes
# back, so colour codes are removed and only the first column is matched.
error_log_lines() {
  sed $'s/\x1b\\[[0-9;]*m//g' | grep -E '^(ERROR|CRITICAL):[^:[:space:]]+:' || true
}

# Print one GitHub Actions error annotation. Does nothing outside Actions.
annotate() {
  local message="$1"
  if [[ "${GITHUB_ACTIONS:-}" != "true" ]]; then
    return
  fi
  message="${message//%/%25}"
  message="${message//$'\r'/%0D}"
  echo "::error title=Home Assistant config check::${message}"
}

main() {
  if (($# > 1)); then
    echo "Usage: check-ha-config.sh [<config-dir>]" >&2
    return 2
  fi

  local config_dir="${1:-${REPO_ROOT}}"
  local docker="${DOCKER:-docker}"
  if [[ ! -f "${config_dir}/configuration.yaml" ]]; then
    echo "check-ha-config: no configuration.yaml in ${config_dir}" >&2
    return 3
  fi
  config_dir="$(cd "${config_dir}" && pwd)"

  local version image
  version="${HA_VERSION:-$(< "${REPO_ROOT}/.ha-version")}"
  image="ghcr.io/home-assistant/home-assistant:${version}"

  if ! command -v "${docker}" > /dev/null; then
    echo "check-ha-config: ${docker} not found" >&2
    return 3
  fi
  if ! "${docker}" image inspect "${image}" > /dev/null 2>&1 &&
    ! "${docker}" pull --quiet "${image}" > /dev/null; then
    echo "check-ha-config: could not pull ${image}" >&2
    return 3
  fi

  echo "check-ha-config: checking ${config_dir} with Home Assistant ${version}"
  local output status=0
  output="$("${docker}" run --rm --entrypoint "" \
    --mount "type=bind,source=${config_dir},target=/config,readonly" \
    "${image}" \
    python -m homeassistant --config /config --script check_config \
    --fail-on-warnings 2>&1)" || status=$?
  printf '%s\n' "${output}"

  # check_config exits 0 or 1. docker reports its own failures as 125 and up.
  if ((status >= 125)); then
    echo "check-ha-config: could not run check_config in ${image} (docker exit ${status})" >&2
    return 3
  fi

  local errors
  errors="$(error_log_lines <<< "${output}")"
  if ((status == 0)) && [[ -z "${errors}" ]]; then
    echo "check-ha-config: Home Assistant accepts this config"
    return 0
  fi

  echo
  if ((status != 0)); then
    echo "check-ha-config: check_config exited ${status}. It lists the failed or incorrect config above."
    annotate "check_config exited ${status}: failed or incorrect config, listed in the job log"
  fi
  if [[ -n "${errors}" ]]; then
    echo "check-ha-config: Home Assistant logged these errors while checking the config."
    echo "An automation, script or template entity named in one is not loaded:"
    local line
    while IFS= read -r line; do
      echo "  ${line}"
      annotate "${line}"
    done <<< "${errors}"
  fi
  return 1
}

# Only self-execute when run directly, not when sourced by the bats suite.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
