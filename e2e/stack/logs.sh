#!/usr/bin/env bash
# Puts the log of every container of the stack, and nginx's own two files, in $E2E_WORK/out/logs. They are not for
# upload until scrub.py has been over them.

set -euo pipefail
# shellcheck source=common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

mkdir -p "$E2E_WORK/out/logs"
for name in edge pg redis mail public refresh resource logout; do
  docker logs "$E2E_ID-$name" > "$E2E_WORK/out/logs/$name.log" 2>&1 || true
done
for file in qpanel.access.log qpanel.error.log; do
  docker cp "$E2E_ID-edge:/var/log/nginx/$file" "$E2E_WORK/out/logs/$file" 2> /dev/null || true
done
