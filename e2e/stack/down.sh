#!/usr/bin/env bash
# Removes everything of one run: containers and their volumes, the master key's volume, the work folder.

set -euo pipefail
# shellcheck source=common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

docker ps -aq --filter "label=$LABEL" | xargs -r docker rm -f -v > /dev/null
docker volume rm -f "$SECRETS_VOLUME" > /dev/null
rm -rf "${E2E_WORK:?}"
