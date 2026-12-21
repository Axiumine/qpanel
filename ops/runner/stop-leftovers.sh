#!/usr/bin/env bash
# qpanel-runner-managed (the installer replaces only files that carry this marker, ADR-051)
#
# stop-leftovers.sh — run by the job-completed hook of a self-hosted runner: stops what the job left running in the cgroup of the
# runner service. The runner kills the processes it tracks; one that detached from it, or a tool that ignored the cancellation of a
# job (a CodeQL analysis), survives, keeps its memory, and the next job starts in a service already at its memory limit: its worker
# is then too slow to read the job and is killed (seen on 2026-12-21 on a runner outside this repository).
#
# ⚠️ It kills, so it is scoped twice:
#   - only processes of the cgroup of a `actions.runner.*.service` unit, the one it runs in; anywhere else it does nothing. Never "all
#     processes of the user": the rootless Docker daemon of the hardened runner is that user's too, in another cgroup;
#   - never the runner itself (Listener, Worker, PluginHost, the service wrapper), this script, its parents or its own children.
# It prints the name of each process it stops, never a command line: a public repository's logs are public.
# It always ends with status 0: a job must not turn red because a leftover could not be stopped.
set -uo pipefail

# Overridable for the self-test only.
proc="${QPANEL_LEFTOVER_PROC:-/proc}"
cgroup_root="${QPANEL_LEFTOVER_CGROUP_ROOT:-/sys/fs/cgroup}"
self_cgroup="${QPANEL_LEFTOVER_SELF_CGROUP:-/proc/self/cgroup}"
grace="${QPANEL_LEFTOVER_GRACE:-5}"

path="$(awk -F: '$1 == "0" { print $3; exit }' "$self_cgroup" 2> /dev/null)"
case "$path" in
*/actions.runner.*.service | */actions.runner.*.service/*) ;;
*)
	echo 'stop-leftovers: not inside a runner service, nothing is stopped'
	exit 0
	;;
esac
unit="${path%%.service*}.service"
dir="$cgroup_root$unit"
[ -r "$dir/cgroup.procs" ] || {
	echo 'stop-leftovers: the processes of the service cannot be read, nothing is stopped'
	exit 0
}

parent_of() { awk '/^PPid:/ { print $2 }' "$proc/$1/status" 2> /dev/null; }

# This script and its parents, the runner's worker among them.
declare -A keep=()
pid=$$
while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
	keep["$pid"]=1
	pid="$(parent_of "$pid")"
done

is_runner() {
	local line
	line="$(tr '\0' ' ' < "$proc/$1/cmdline" 2> /dev/null)" || return 1
	case "${line%% *}" in
	Runner.Listener | */Runner.Listener | Runner.Worker | */Runner.Worker | Runner.PluginHost | */Runner.PluginHost) return 0 ;;
	esac
	case "$line" in
	*runsvc.sh* | *bin/RunnerService.js*) return 0 ;;
	esac
	return 1
}

# The processes of the unit, those of a sub-group of it included.
mapfile -t pids < <(cat "$dir/cgroup.procs" "$dir"/*/cgroup.procs 2> /dev/null)
victims=()
for pid in "${pids[@]}"; do
	[[ "$pid" =~ ^[0-9]+$ ]] || continue
	[ "$pid" -gt 1 ] || continue
	[ -z "${keep[$pid]:-}" ] || continue
	[ -d "$proc/$pid" ] || continue
	[ "$(parent_of "$pid")" != "$$" ] || continue
	! is_runner "$pid" || continue
	victims+=("$pid")
done

if [ "${#victims[@]}" -eq 0 ]; then
	echo 'stop-leftovers: nothing left running'
	exit 0
fi

for pid in "${victims[@]}"; do
	echo "stop-leftovers: stopping $(cat "$proc/$pid/comm" 2> /dev/null || echo '?') (pid $pid)"
done
kill -TERM "${victims[@]}" 2> /dev/null
for _ in $(seq 1 "$grace"); do
	left=0
	for pid in "${victims[@]}"; do ! kill -0 "$pid" 2> /dev/null || left=1; done
	[ "$left" = 1 ] || break
	sleep 1
done
for pid in "${victims[@]}"; do
	! kill -0 "$pid" 2> /dev/null || kill -KILL "$pid" 2> /dev/null
done
echo "stop-leftovers: ${#victims[@]} process(es) stopped"
exit 0
