#!/usr/bin/env bash
# Runs every test of the specs on a fresh install of its own: the first one alone, then, if it passed, the others many
# installs at once (ADR-104): an install that does not work fails once and not on every core. Two installs share nothing but the
# checkout and the images: each has its own containers, database, Redis, services and browser, and no network, so no
# port can clash and no test can see what another made.
#
#   e2e/stack/run.sh           compare with the committed baselines; a missing one is written and fails its test
#   e2e/stack/run.sh update    rewrite every baseline
#
# How many run at once: E2E_PARALLEL, or one per core, and never more than the free memory holds: E2E_STACK_MB (1600;
# an install peaked at 1393 MB on 2026-12-26) for each, over E2E_MEM_RESERVE_MB (8192) left to the host. An install is
# not started while less than that is free, so the host does not swap for them. The job log says what one took.
# Never more than the kernel keys of the user hold either (/proc/sys/kernel/keys/maxkeys, 200 by default): each container
# takes one, and past that limit a container does not start (`unable to create session key: disk quota exceeded`). An
# install has 8 containers at once, and 16 keys are left to everything else of the user.
#
# Needs what up.sh needs, and `yarn install` in e2e/. What comes out is in $E2E_WORK/out: snapshots/ of all of them, and
# for each install that failed <name>/logs and <name>/test-results. $E2E_WORK/secrets.txt is what scrub.py takes out of
# them.

set -uo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=common.sh
. "$here/common.sh"

run=$E2E_ID
base=$E2E_WORK
mode=${1:-}
committed=$ROOT/e2e/snapshots

mkdir -p "$base/out/snapshots" "$base/logs" "$base/status" "$base/results"
: > "$base/secrets.txt"

# Once, before the installs all ask for them at the same time.
for image in "$NODE_IMAGE" "$NGINX_IMAGE" "$POSTGRES_IMAGE" "$REDIS_IMAGE" "$PLAYWRIGHT_IMAGE"; do
  docker image inspect "$image" > /dev/null 2>&1 || docker pull -q "$image" || exit 1
done

# One install per test: `<spec file>:<line>`, as Playwright lists them. A test added to a spec needs nothing here.
mapfile -t units < <(docker run --rm "${LABELS[@]}" --network none -v "$ROOT/e2e:/e2e:ro" -w /e2e "$PLAYWRIGHT_IMAGE" \
  node node_modules/@playwright/test/cli.js test --list --project=app --no-deps |
  sed -n 's/^ *\[app\] › \([^:]*\.spec\.ts\):\([0-9]*\):[0-9]* › .*$/\1:\2/p' | sort -u)
if [ "${#units[@]}" -eq 0 ]; then
  echo 'no test was listed' >&2
  exit 1
fi

# clients.spec.ts:12 -> clients-12, a name for containers and folders.
name_of() { local file=${1%%:*}; echo "${file%.spec.ts}-${1##*:}"; }

available_mb() { awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo; }
swap_used_mb() { awk '/^SwapTotal:/ { t = $2 } /^SwapFree:/ { f = $2 } END { print int((t - f) / 1024) }' /proc/meminfo; }

cores=$(nproc)
stack_mb=${E2E_STACK_MB:-1600}
reserve_mb=${E2E_MEM_RESERVE_MB:-8192}
free_mb=$(available_mb)
fits=$(((free_mb - reserve_mb) / stack_mb))
max_keys=$(cat /proc/sys/kernel/keys/maxkeys 2> /dev/null || echo 200)
fits_keys=$(((max_keys - 16) / 8))
parallel=${E2E_PARALLEL:-$cores}
if [ "$parallel" -gt "$fits" ]; then parallel=$fits; fi
if [ "$parallel" -gt "$fits_keys" ]; then parallel=$fits_keys; fi
if [ "$parallel" -gt "${#units[@]}" ]; then parallel=${#units[@]}; fi
if [ "$parallel" -lt 1 ]; then parallel=1; fi
swap_before=$(swap_used_mb)
echo "${#units[@]} tests, the first alone, then $parallel installs at once ($cores cores; $free_mb MB free holds $fits installs of $stack_mb MB; $max_keys kernel keys hold $fits_keys)"

# The memory of the installs while they run: one line a sample, "<biggest install> <all of them> <host's free>", in MB.
sample() {
  while :; do
    ids=$(docker ps -q --filter "label=qpanel-e2e-run=$run")
    if [ -n "$ids" ]; then
      # shellcheck disable=SC2086 # one id a word
      docker stats --no-stream --format '{{.Name}} {{.MemUsage}}' $ids 2> /dev/null |
        awk -v run="$run-" -v free="$(available_mb)" '
          index($1, run) == 1 {
            mb = $2 + 0
            if ($2 ~ /GiB/) mb *= 1024; else if ($2 ~ /KiB/) mb /= 1024; else if ($2 !~ /MiB/) mb /= 1048576
            name = substr($1, length(run) + 1); sub(/-[a-z]+$/, "", name)
            one[name] += mb; all += mb
          }
          END { for (n in one) if (one[n] > big) big = one[n]; printf "%d %d %d\n", big, all, free }' >> "$base/memory.txt"
    fi
    sleep 5
  done
}
: > "$base/memory.txt"
sample &
sampler=$!

# run_one <unit>: one test, from a fresh install to its removal.
run_one() {
  local unit=$1 name status=0 started=$SECONDS
  name=$(name_of "$unit")
  export E2E_RUN=$run E2E_ID=$run-$name E2E_WORK=$base/stacks/$name

  { "$here/up.sh" && "$here/test.sh" "$mode" "$unit"; } || status=$?
  # Before anything of this install can be uploaded: the secrets it made.
  cat "$E2E_WORK/secrets.txt" >> "$base/secrets.txt"
  if [ "$status" -ne 0 ]; then "$here/logs.sh"; fi
  if [ -d "$E2E_WORK/out" ]; then mv "$E2E_WORK/out" "$base/results/$name"; fi
  "$here/down.sh"

  echo "$status" > "$base/status/$name"
  echo "$unit: exit $status after $((SECONDS - started)) s"
}

pids=()
running() {
  local pid count=0
  for pid in ${pids[@]+"${pids[@]}"}; do
    if kill -0 "$pid" 2> /dev/null; then count=$((count + 1)); fi
  done
  echo "$count"
}
# The first test alone: it sets an install up and signs in, as every other one does before its own steps.
run_one "${units[0]}" > "$base/logs/$(name_of "${units[0]}").log" 2>&1 &
wait "$!"
rest=("${units[@]:1}")
if [ "$(cat "$base/status/$(name_of "${units[0]}")" 2> /dev/null || echo 1)" != 0 ]; then
  echo "the first test failed: the other ${#rest[@]} were not started" >&2
  units=("${units[0]}")
  rest=()
fi

for unit in ${rest[@]+"${rest[@]}"}; do
  # A free place, and memory for one more: an install grows after it starts, so the count alone is not enough.
  while [ "$(running)" -ge "$parallel" ] || { [ "$(running)" -gt 0 ] && [ "$(available_mb)" -lt $((reserve_mb + stack_mb)) ]; }; do
    sleep 1
  done
  run_one "$unit" > "$base/logs/$(name_of "$unit").log" 2>&1 &
  pids+=($!)
done
if [ "${#pids[@]}" -gt 0 ]; then wait "${pids[@]}"; fi
kill "$sampler"

# One at a time from here: every install has its own picture of the first-run setup. An update takes what was drawn; a
# comparison starts from the committed pictures and takes what differs, which is what was missing.
if [ "$mode" != update ] && [ -d "$committed" ]; then cp -r "$committed/." "$base/out/snapshots/"; fi
merge_snapshots() {
  local from=$1 file
  while IFS= read -r -d '' file; do
    file=${file#"$from/"}
    if [ "$mode" != update ] && cmp -s "$from/$file" "$committed/$file"; then continue; fi
    if [ "$mode" = update ] && [ -f "$base/out/snapshots/$file" ] && ! cmp -s "$from/$file" "$base/out/snapshots/$file"; then
      echo "::warning::two installs drew $file differently"
    fi
    mkdir -p "$(dirname -- "$base/out/snapshots/$file")"
    cp "$from/$file" "$base/out/snapshots/$file"
  done < <(find "$from" -type f -name '*.png' -print0)
}

failed=()
for unit in "${units[@]}"; do
  name=$(name_of "$unit")
  status=$(cat "$base/status/$name" 2> /dev/null || echo 1)
  # Its own lines first: they mask its secrets in the job log before anything else of it shows.
  echo "::group::$unit (exit $status)"
  cat "$base/logs/$name.log"
  echo '::endgroup::'

  if [ -d "$base/results/$name/snapshots" ]; then merge_snapshots "$base/results/$name/snapshots"; fi
  if [ "$status" != 0 ]; then
    failed+=("$unit")
    mkdir -p "$base/out/$name"
    for kind in logs test-results; do
      if [ -d "$base/results/$name/$kind" ]; then mv "$base/results/$name/$kind" "$base/out/$name/$kind"; fi
    done
  fi
done

awk -v at="$parallel" -v before="$swap_before" -v after="$(swap_used_mb)" '
  $1 > one { one = $1 } $2 > all { all = $2 } NR == 1 || $3 < free { free = $3 }
  END {
    printf "memory: an install peaked at %d MB, %d at once at %d MB, the host never had less than %d MB free; ", one, at, all, free
    printf "swap in use %d MB before and %d MB after\n", before, after
  }' "$base/memory.txt"

if [ "${#failed[@]}" -gt 0 ]; then
  echo "failed (${#failed[@]} of ${#units[@]}): ${failed[*]}" >&2
  exit 1
fi
echo "all ${#units[@]} tests passed"
