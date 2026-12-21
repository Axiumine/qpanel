#!/usr/bin/env bash
# qpanel-runner-managed (the installer replaces only files that carry this marker, ADR-051)
#
# job-completed.sh — ACTIONS_RUNNER_HOOK_JOB_COMPLETED of the hardened qPanel CI runner. Installed by install.sh as
# /usr/local/libexec/qpanel-runner/job-completed.sh, root's and read-only for the runner; the unit sets the variable, so a job
# cannot unset it for the next one.
#
# It first stops what the job left running in the runner service (stop-leftovers.sh, beside it), then empties the work folder after every job: the checkout, the downloaded actions (`_actions`) and the tool cache (`_tool`),
# which a later job would otherwise run. `_temp` stays because the runner is still writing there; it empties it itself when the
# next job starts. Nothing else is touched: not the runner's own folders, not the caches under the home.
#
# ⚠️ It deletes, so it checks everything first, and refuses (a failed hook shows in the job) when anything is unexpected:
#   - QPANEL_RUNNER_DIR and QPANEL_RUNNER_WORK are absolute, hold no `..`, and the work folder is `<dir>/<one name>`;
#   - `<dir>/.runner` exists, which only the folder of a configured runner has;
#   - the work folder is a real directory (not a link) owned by whoever runs this.
# An entry that cannot be removed (a file a container created under a mapped uid of the rootless Docker) is reported and the
# hook ends normally: it is stale, not a danger, and a red job for it would only hide real failures.
set -euo pipefail

# A leftover may hold files of the work folder open, and its memory would starve the next job: stopped first, and never a reason to fail.
"${BASH_SOURCE[0]%/*}/stop-leftovers.sh" || echo 'job-completed.sh: the leftovers could not be stopped' >&2

dir="${QPANEL_RUNNER_DIR:-}"
work="${QPANEL_RUNNER_WORK:-}"

refuse() {
	echo "job-completed.sh: $* - the work folder is left as it is" >&2
	exit 1
}

case "$dir" in
/*) ;;
*) refuse 'QPANEL_RUNNER_DIR is not an absolute path' ;;
esac
case "$work" in
/*) ;;
*) refuse 'QPANEL_RUNNER_WORK is not an absolute path' ;;
esac
case "$dir/$work" in
*/../* | */.. | */./* | */.) refuse 'a path holds a dot segment' ;;
*) ;;
esac
case "$work" in
"$dir"/*) ;;
*) refuse 'the work folder is not inside the runner folder' ;;
esac

name="${work#"$dir"/}"
case "$name" in
'' | */* | . | .. | *[!A-Za-z0-9._-]*) refuse 'the work folder is not one plain name below the runner folder' ;;
*) ;;
esac
# At least /a/b/c: never a top-level folder.
[ "$(awk -F/ '{ print NF - 1 }' <<< "$dir")" -ge 3 ] || refuse 'the runner folder is too close to the root'
[ -f "$dir/.runner" ] || refuse "$dir/.runner is missing: this is not the folder of a configured runner"

if [ ! -e "$work" ] && [ ! -L "$work" ]; then
	echo 'work folder: nothing to clean'
	exit 0
fi
[ -d "$work" ] && [ ! -L "$work" ] || refuse 'the work folder is not a plain directory'
[ "$(stat -c %u -- "$work")" = "$(id -u)" ] || refuse 'the work folder is not owned by the user that runs the hook'

removed=0
left=0
for entry in "$work"/* "$work"/.[!.]* "$work"/..?*; do
	[ -e "$entry" ] || [ -L "$entry" ] || continue
	[ "${entry##*/}" != _temp ] || continue
	if rm -rf -- "${entry:?}" 2> /dev/null; then
		removed=$((removed + 1))
	else
		left=$((left + 1))
		echo "job-completed.sh: could not remove ${entry##*/}" >&2
	fi
done
echo "work folder cleaned: $removed removed, $left left"
