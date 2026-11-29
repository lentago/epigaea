#!/usr/bin/env bash
# Run the Play Room lights simulation.
#
# Loads packages/playroom_lights.yaml and packages/playroom_scenes.yaml into a
# throwaway Home Assistant container with four simulated bulbs and runs the
# scenarios in config/custom_components/playroom_sim/scenarios.py. The
# container has no network and the config is a temp copy, so nothing on the
# house and nothing in the repo is touched. Described in tests/README.md.
#
# Usage: tests/playroom_sim/run.sh
#   PLAYROOM_SIM_ONLY=<a,b>      run only the scenario groups whose name contains one of these
#   PLAYROOM_SIM_PACKAGES=<dir>  take the two package files from another directory
#   HA_VERSION=<version>         image tag (default: the repo's .ha-version)
#
# Exit: 0 every scenario passed; 1 a scenario failed; 3 could not run (no
# docker, or a package file is missing).
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
sim_dir="${repo_root}/tests/playroom_sim"
packages_dir="${PLAYROOM_SIM_PACKAGES:-${repo_root}/packages}"
version="${HA_VERSION:-$(cat "${repo_root}/.ha-version")}"

if ! command -v docker > /dev/null; then
  echo "playroom_sim: docker not found" >&2
  exit 3
fi
for package in playroom_lights.yaml playroom_scenes.yaml; do
  if [[ ! -f "${packages_dir}/${package}" ]]; then
    echo "playroom_sim: ${packages_dir}/${package} not found" >&2
    exit 3
  fi
done

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
cp -r "${sim_dir}/config/." "${work}/"
mkdir -p "${work}/packages"
cp "${packages_dir}/playroom_lights.yaml" "${packages_dir}/playroom_scenes.yaml" "${work}/packages/"

# Runs as the calling user so the temp copy stays removable. The scenario lines
# go to stdout. Home Assistant's own log is kept aside and shown only when the
# run fails: with no network its startup logs errors that mean nothing here.
status=0
docker run --rm --network none \
  --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e PLAYROOM_SIM_ONLY="${PLAYROOM_SIM_ONLY:-}" \
  --entrypoint "" -v "${work}:/config" \
  "ghcr.io/home-assistant/home-assistant:${version}" \
  python3 -m homeassistant --config /config 2> "${work}/home-assistant.err" || status=$?
if ((status != 0)); then
  echo "playroom_sim: failed (exit ${status}); the end of Home Assistant's log:" >&2
  tail -n 40 "${work}/home-assistant.err" >&2
fi
exit "${status}"
