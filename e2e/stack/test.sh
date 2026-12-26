#!/usr/bin/env bash
# Runs one test, after the first-run setup it depends on, in the pinned Playwright container, on the stack of up.sh.
# The specs go in and the results and baselines come out with `docker cp`, so nothing in the checkout is ever written by
# another user.
#
#   e2e/stack/test.sh '' clients.spec.ts:12        compare with the committed baselines; a missing one is written and
#                                                   fails its test
#   e2e/stack/test.sh update clients.spec.ts:12    rewrite the baselines that test takes
#
# Needs `yarn install` in e2e/. What comes out is in $E2E_WORK/out.

set -euo pipefail
# shellcheck source=common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

unit=${2:?a spec file and the line of a test in it}
args=(test "tests/$unit")
from=$ROOT/e2e
if [ "${1:-}" = update ]; then
  args+=(--update-snapshots=all)
  # Without the committed baselines: what comes out is then only what this run drew.
  from=$E2E_WORK/e2e
  mkdir -p "$from"
  cp -r "$ROOT/e2e/." "$from"
  rm -rf "${from:?}/snapshots"
fi

docker create --name "$E2E_ID-browser" "${LABELS[@]}" --network "container:$E2E_ID-edge" --init --shm-size=1g \
  --env-file "$E2E_WORK/env/playwright.env" -w /e2e "$PLAYWRIGHT_IMAGE" \
  node node_modules/@playwright/test/cli.js "${args[@]}" > /dev/null
docker cp "$from/." "$E2E_ID-browser:/e2e"

status=0
docker start --attach "$E2E_ID-browser" || status=$?

# Either may be missing: no test failed, or none got as far as a screenshot. Only this file's baselines and the setup's.
docker cp "$E2E_ID-browser:/e2e/test-results" "$E2E_WORK/out/test-results" 2> /dev/null || true
mkdir -p "$E2E_WORK/out/snapshots"
for folder in first-run.setup.ts "${unit%%:*}"; do
  docker cp "$E2E_ID-browser:/e2e/snapshots/$folder" "$E2E_WORK/out/snapshots/$folder" 2> /dev/null || true
done

exit "$status"
