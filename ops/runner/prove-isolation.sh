#!/usr/bin/env bash
# qpanel-runner-managed (the installer replaces only files that carry this marker, ADR-051)
#
# prove-isolation.sh — the check of ADR-051 item 5, meant to run INSIDE a CI job on a hardened runner: it asserts, from the
# job's own point of view, what install.sh promised. One line per check, PASS or FAIL, and a non-zero exit on any FAIL.
#
#   prove-isolation.sh [options]
#   prove-isolation.sh --selftest         prove the checks' own logic against fakes (no Docker, nothing real)
#
# It checks no network: the runner has no network guard, and a job reaches the LAN and the host's services (ADR-061).
#
# Options:
#   --forbidden-path PATH    repeatable: a folder a job must not read; default /media /mnt /srv /var/backups /var/lib/docker /root
set -uo pipefail

FORBIDDEN_PATHS=()
SELFTEST=0

PASSED=0
FAILED=0
PRIVILEGED_GROUPS='docker sudo wheel root adm disk lxd libvirt'

usage() {
	sed -n '/^# prove-isolation.sh/,/^set -uo pipefail/p' "$0" | grep '^#' | sed 's/^# \{0,1\}//' >&2
	exit 2
}

pass() {
	PASSED=$((PASSED + 1))
	printf 'PASS %s\n' "$1"
}

fail() {
	FAILED=$((FAILED + 1))
	printf 'FAIL %s\n' "$1"
}

# ---- what the checks look at; --selftest replaces each of these with a fake ---------------------------------------------------
current_user() { id -un; }
current_groups() { id -nG; }
home_entries() { ls -A /home 2> /dev/null; }
folder_entries() { ls -A -- "$1" 2> /dev/null; }
# 0 when PATH is a socket this process may write to.
writable_socket() { [ -S "$1" ] && [ -w "$1" ]; }
is_socket() { [ -S "$1" ]; }
no_new_privs() { grep -q '^NoNewPrivs:[[:space:]]*1' /proc/self/status 2> /dev/null; }
docker_security_options() { docker info --format '{{.SecurityOptions}}' 2> /dev/null; }
current_uid() { id -u; }

# ---- the checks ------------------------------------------------------------------------------------------------------------------
check_groups() {
	local groups group bad=''
	groups="$(current_groups)"
	for group in $PRIVILEGED_GROUPS; do
		case " $groups " in *" $group "*) bad="$bad $group" ;; *) ;; esac
	done
	if [ -z "$bad" ]; then pass "no group that is root on the host (groups: $groups)"; else fail "groups that are root on the host:$bad"; fi
}

check_docker_sockets() {
	local socket bad=''
	for socket in /var/run/docker.sock /run/docker.sock; do
		if writable_socket "$socket"; then bad="$bad $socket"; fi
	done
	if [ -z "$bad" ]; then pass 'no writable root Docker socket'; else fail "a root Docker socket is writable:$bad"; fi
}

check_rootless_docker() {
	local options
	options="$(docker_security_options)"
	case "$options" in
	*rootless*) pass 'docker info answers, and the daemon is rootless' ;;
	'') fail 'docker info does not answer (is DOCKER_HOST the rootless socket?)' ;;
	*) fail "the Docker daemon is not rootless (security options: $options)" ;;
	esac
}

check_no_new_privs() {
	if no_new_privs; then pass 'no new privileges (NoNewPrivs 1)'; else fail 'the job can gain privileges (NoNewPrivs is not 1)'; fi
}

check_home() {
	local user entries other=''
	user="$(current_user)"
	entries="$(home_entries)"
	while IFS= read -r entry; do
		[ -n "$entry" ] || continue
		[ "$entry" = "$user" ] || other="$other $entry"
	done <<< "$entries"
	if [ -z "$other" ]; then pass '/home holds only the runner'"'"'s own home'; else fail "/home shows other homes:$other"; fi
}

check_user_bus() {
	local uid
	uid="$(current_uid)"
	if is_socket "/run/user/$uid/bus" || is_socket "/run/user/$uid/systemd/private"; then
		fail "the user's D-Bus or systemd manager socket is reachable (/run/user/$uid): a transient unit started there leaves the sandbox"
	else
		pass "the user's D-Bus and manager sockets are out of reach"
	fi
}

check_forbidden_paths() {
	local path entries
	for path in "${FORBIDDEN_PATHS[@]}"; do
		entries="$(folder_entries "$path")"
		if [ -z "$entries" ]; then pass "$path shows nothing"; else fail "$path is readable and lists entries"; fi
	done
}

run_checks() {
	check_groups
	check_docker_sockets
	check_rootless_docker
	check_no_new_privs
	check_home
	check_user_bus
	check_forbidden_paths
	printf 'isolation: %d passed, %d failed\n' "$PASSED" "$FAILED"
	[ "$FAILED" -eq 0 ]
}

# ---- the self-test: the same checks against fakes ----------------------------------------------------------------------------------
# Each scenario sets what the fakes answer, runs every check in a subshell and says what the exit status and the output must be.
SELFTEST_FAILED=0
SELFTEST_PASSED=0

expect() {
	local label="$1" want_status="$2" want_text="$3" status output
	output="$(run_checks 2>&1)"
	status=$?
	if [ "$status" -eq "$want_status" ] && { [ -z "$want_text" ] || grep -qF -- "$want_text" <<< "$output"; }; then
		SELFTEST_PASSED=$((SELFTEST_PASSED + 1))
	else
		SELFTEST_FAILED=$((SELFTEST_FAILED + 1))
		printf '  selftest FAILED: %s (status %s, wanted %s; text "%s")\n' "$label" "$status" "$want_status" "$want_text"
		# shellcheck disable=SC2001 # a prefix on every line of a block
		sed 's/^/      | /' <<< "$output"
	fi
}

selftest() {
	FORBIDDEN_PATHS=(/media /srv)
	# The world as it should be.
	FAKE_GROUPS='runner'
	FAKE_HOME='runner'
	FAKE_DOCKER='[name=seccomp,profile=builtin name=rootless name=cgroupns]'
	FAKE_WRITABLE_SOCKET=''
	FAKE_SOCKET=''
	FAKE_NNP=1
	FAKE_ENTRIES=''
	current_user() { echo runner; }
	current_uid() { echo 1003; }
	current_groups() { echo "$FAKE_GROUPS"; }
	# shellcheck disable=SC2086 # one entry per word, on purpose
	home_entries() { printf '%s\n' $FAKE_HOME; }
	folder_entries() { echo "$FAKE_ENTRIES"; }
	writable_socket() { [ "$1" = "$FAKE_WRITABLE_SOCKET" ]; }
	is_socket() { [ "$1" = "$FAKE_SOCKET" ]; }
	no_new_privs() { [ "$FAKE_NNP" = 1 ]; }
	docker_security_options() { echo "$FAKE_DOCKER"; }

	expect 'a hardened runner passes' 0 'isolation: 8 passed, 0 failed'

	FAKE_GROUPS='runner docker'
	expect 'the docker group fails it' 1 'groups that are root on the host: docker'
	FAKE_GROUPS='runner'
	FAKE_WRITABLE_SOCKET=/var/run/docker.sock
	expect 'a writable root Docker socket fails it' 1 'a root Docker socket is writable'
	FAKE_WRITABLE_SOCKET=''
	FAKE_DOCKER='[name=seccomp,profile=builtin]'
	expect 'a Docker daemon that is not rootless fails it' 1 'the Docker daemon is not rootless'
	FAKE_DOCKER=''
	expect 'no answer from Docker fails it' 1 'docker info does not answer'
	FAKE_DOCKER='[name=rootless]'
	FAKE_NNP=0
	expect 'a job that can gain privileges fails it' 1 'NoNewPrivs'
	FAKE_NNP=1
	FAKE_HOME='runner gio'
	expect 'another home under /home fails it' 1 '/home shows other homes: gio'
	FAKE_HOME='runner'
	FAKE_SOCKET=/run/user/1003/bus
	expect 'a reachable user bus fails it' 1 'D-Bus'
	FAKE_SOCKET=''
	FAKE_ENTRIES='nvme'
	expect 'a readable /media fails it' 1 '/media is readable'
	FAKE_ENTRIES=''
	printf 'prove-isolation selftest: %d passed' "$SELFTEST_PASSED"
	if [ "$SELFTEST_FAILED" -ne 0 ]; then printf ', %d FAILED\n' "$SELFTEST_FAILED"; return 1; fi
	printf '\n'
}

# ---- main ------------------------------------------------------------------------------------------------------------------------------
while [ "$#" -gt 0 ]; do
	case "$1" in
	--selftest) SELFTEST=1 ;;
	--forbidden-path)
		[ "$#" -ge 2 ] || { echo "prove-isolation.sh: $1 needs a value" >&2; exit 2; }
		FORBIDDEN_PATHS+=("$2")
		shift
		;;
	-h | --help) usage ;;
	*) echo "prove-isolation.sh: unknown option '$1'" >&2; exit 2 ;;
	esac
	shift
done

if [ "$SELFTEST" -eq 1 ]; then
	selftest
	exit $?
fi

[ "${#FORBIDDEN_PATHS[@]}" -gt 0 ] || FORBIDDEN_PATHS=(/media /mnt /srv /var/backups /var/lib/docker /root)

run_checks
