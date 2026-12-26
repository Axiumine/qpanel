#!/usr/bin/env bash
# Removes everything of one install, or of a whole run when E2E_ID is the run's: containers and their volumes, the master
# key's volume, the work folder.

set -euo pipefail
# shellcheck source=common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

for label in "$LABEL" "qpanel-e2e-run=$E2E_ID"; do
  docker ps -aq --filter "label=$label" | xargs -r docker rm -f -v > /dev/null
  docker volume ls -q --filter "label=$label" | xargs -r docker volume rm -f > /dev/null
done
docker volume rm -f "$SECRETS_VOLUME" > /dev/null
rm -rf "${E2E_WORK:?}"
