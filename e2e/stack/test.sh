#!/usr/bin/env bash
# Runs the specs in the pinned Playwright container, on the stack of up.sh. The specs go in and the results and
# baselines come out with `docker cp`, so nothing in the checkout is ever written by another user.
#
#   e2e/stack/test.sh            compare with the committed baselines; a missing one is written and fails its test
#   e2e/stack/test.sh update     rewrite every baseline
#
# Needs `yarn install` in e2e/. What comes out is in $E2E_WORK/out.

set -euo pipefail
# shellcheck source=common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

args=(test)
if [ "${1:-}" = update ]; then args+=(--update-snapshots=all); fi

docker create --name "$E2E_ID-browser" --label "$LABEL" --network "container:$E2E_ID-edge" --init --shm-size=1g \
  --env-file "$E2E_WORK/env/playwright.env" -w /e2e "$PLAYWRIGHT_IMAGE" \
  node node_modules/@playwright/test/cli.js "${args[@]}" > /dev/null
docker cp "$ROOT/e2e/." "$E2E_ID-browser:/e2e"

status=0
docker start --attach "$E2E_ID-browser" || status=$?

# Either may be missing: no test failed, or none got as far as a screenshot.
docker cp "$E2E_ID-browser:/e2e/test-results" "$E2E_WORK/out/test-results" 2> /dev/null || true
docker cp "$E2E_ID-browser:/e2e/snapshots" "$E2E_WORK/out/snapshots" 2> /dev/null || true

exit "$status"
