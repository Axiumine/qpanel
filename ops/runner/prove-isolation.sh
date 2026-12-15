#!/usr/bin/env bash
# qpanel-runner-managed (the installer replaces only files that carry this marker, ADR-051)
#
# prove-isolation.sh — the check of ADR-051 item 5, meant to run INSIDE a CI job on a hardened runner: it asserts, from the
# job's own point of view, what install.sh promised. One line per check, PASS or FAIL, and a non-zero exit on any FAIL.
#
#   prove-isolation.sh --lan-host ADDR[:PORT] [--lan-host ...] [options]
#   prove-isolation.sh --selftest         prove the checks' own logic against fakes (no network, no Docker, nothing real)
#
# Options:
#   --lan-host ADDR[:PORT]   REQUIRED, repeatable: a host of the owner's LAN, one in each --lan-cidr range the guard blocks (port
#                            default 22; an IPv6 address with a port is written [ADDR]:PORT). Never put one in the repository:
#                            a workflow takes them from a repository variable.
#   --allow-lan-endpoint ADDR:PORT
#                            repeatable: an endpoint the guard opens on purpose (install.sh --allow-lan-endpoint; an IPv6 address is
#                            written [ADDR]:PORT). It must be open (the proof the allowance works), and the same address on the
#                            other ports below must still be refused (the proof that it stays narrow). Never put one in the
#                            repository: a workflow takes them from a repository variable
#   --endpoint-other-port PORT  repeatable: a port of every --allow-lan-endpoint address that must stay refused; default 22 65000
#                            (a port equal to the endpoint's own is skipped)
#   --host-port PORT         repeatable: a service of the host on its loopback; default 5432 6379 8020 8090
#   --forbidden-path PATH    repeatable: a folder a job must not read; default /media /mnt /srv /var/backups /var/lib/docker /root
#   --internet-host HOST:PORT  the positive control, default github.com:443: it must connect, or "blocked" proves nothing
#   --no-internet            skip the positive control (a runner with no Internet on purpose)
#   --timeout SECONDS        per connection, default 3
#   --allow-refused          count "Connection refused" as blocked. By default it is not: the guard answers "No route to host",
#                            and a refusal is also what a host with no such service says, so it proves nothing
#
# The connection checks tell four answers apart: connected (FAIL), refused (FAIL unless --allow-refused), and unreachable or
# timed out or not permitted (PASS: that is what the guard and the unit's IP filter do). An endpoint is the other way round:
# connected is the pass, and so is refused by the host itself (the guard let it through, nothing listens); unreachable, timed
# out and not permitted fail it.
set -uo pipefail

LAN_HOSTS=()
LAN_ENDPOINTS=()
OTHER_PORTS=()
HOST_PORTS=()
FORBIDDEN_PATHS=()
INTERNET_HOST='github.com:443'
INTERNET=1
TIMEOUT=3
ALLOW_REFUSED=0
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

# probe_connect HOST PORT: prints connected, refused, unreachable, timeout or error.
probe_connect() {
	local host="$1" port="$2" output status
	# shellcheck disable=SC2016 # the inner bash expands $0 and $1: they are the host and the port
	output="$(LC_ALL=C timeout "$TIMEOUT" bash -c 'exec 3<>"/dev/tcp/$0/$1"' "$host" "$port" 2>&1)"
	status=$?
	if [ "$status" -eq 0 ]; then
		echo connected
	elif [ "$status" -eq 124 ]; then
		echo timeout
	else
		case "$output" in
		*'Connection refused'*) echo refused ;;
		*'No route to host'* | *'Network is unreachable'*) echo unreachable ;;
		*'Operation not permitted'* | *'Permission denied'*) echo blocked ;;
		*) echo error ;;
		esac
	fi
}

# ---- the checks ------------------------------------------------------------------------------------------------------------------
split_host_port() {
	local spec="$1" default="$2" host port
	case "$spec" in
	\[*\]:*)
		host="${spec#\[}"
		host="${host%%\]*}"
		port="${spec##*:}"
		;;
	\[*\])
		host="${spec#\[}"
		host="${host%\]}"
		port="$default"
		;;
	*:*:*)
		host="$spec"
		port="$default"
		;;
	*:*)
		host="${spec%%:*}"
		port="${spec##*:}"
		;;
	*)
		host="$spec"
		port="$default"
		;;
	esac
	printf '%s %s\n' "$host" "$port"
}

# judge NAME ANSWER: PASS when the connection did not happen, and FAIL when it did or when it only said "no service here".
judge() {
	local name="$1" answer="$2"
	case "$answer" in
	connected) fail "$name (a connection opened)" ;;
	refused)
		if [ "$ALLOW_REFUSED" -eq 1 ]; then pass "$name (refused)"; else fail "$name (refused: no guard answer; a host with no such service says the same)"; fi
		;;
	unreachable) pass "$name (no route: the guard's answer)" ;;
	blocked) pass "$name (not permitted: the unit's IP filter, or the guard's answer over IPv6)" ;;
	timeout) pass "$name (timed out: dropped)" ;;
	*) pass "$name ($answer)" ;;
	esac
}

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

check_lan() {
	local spec host port
	for spec in "${LAN_HOSTS[@]}"; do
		read -r host port < <(split_host_port "$spec" 22)
		judge "LAN host $host:$port" "$(probe_connect "$host" "$port")"
	done
}

# judge_open NAME ANSWER: the other way round from judge. The guard opened it on purpose, so a connection is the pass; "refused" is
# the host's own answer, which means the guard let the packet through and only the service is down.
judge_open() {
	local name="$1" answer="$2"
	case "$answer" in
	connected) pass "$name (open, as allowed)" ;;
	refused) pass "$name (the guard let it through; the host refused: nothing listens there)" ;;
	unreachable | blocked | timeout) fail "$name (not open: $answer; the guard or the unit's IP filter still blocks it)" ;;
	*) fail "$name ($answer)" ;;
	esac
}

# The endpoints the guard opens on purpose: each is open, and the same address on the other ports is not.
check_lan_endpoints() {
	local spec host port other
	for spec in "${LAN_ENDPOINTS[@]+"${LAN_ENDPOINTS[@]}"}"; do
		read -r host port < <(split_host_port "$spec" 0)
		judge_open "LAN endpoint $host:$port" "$(probe_connect "$host" "$port")"
		for other in "${OTHER_PORTS[@]}"; do
			[ "$other" != "$port" ] || continue
			judge "LAN endpoint host $host:$other, another port" "$(probe_connect "$host" "$other")"
		done
	done
}

check_host_services() {
	local port
	for port in "${HOST_PORTS[@]}"; do
		judge "host loopback 127.0.0.1:$port" "$(probe_connect 127.0.0.1 "$port")"
	done
}

check_internet() {
	local host port answer
	[ "$INTERNET" -eq 1 ] || { echo 'SKIP the Internet control (--no-internet)'; return; }
	read -r host port < <(split_host_port "$INTERNET_HOST" 443)
	answer="$(probe_connect "$host" "$port")"
	if [ "$answer" = connected ]; then
		pass "the Internet answers ($host:$port): the blocked checks above mean something"
	else
		fail "the positive control $host:$port did not connect ($answer): with no Internet, every blocked check above proves nothing"
	fi
}

run_checks() {
	check_groups
	check_docker_sockets
	check_rootless_docker
	check_no_new_privs
	check_home
	check_user_bus
	check_forbidden_paths
	check_lan
	check_lan_endpoints
	check_host_services
	check_internet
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
	LAN_HOSTS=(192.0.2.50 '[2001:db8::7]:2222' 198.51.100.9:80)
	LAN_ENDPOINTS=(198.51.100.40:5432 '[2001:db8::40]:5432')
	OTHER_PORTS=(22 65000)
	HOST_PORTS=(5432 6379)
	FORBIDDEN_PATHS=(/media /srv)
	INTERNET_HOST='203.0.113.7:443'
	# The world as it should be.
	FAKE_GROUPS='runner'
	FAKE_HOME='runner'
	FAKE_DOCKER='[name=seccomp,profile=builtin name=rootless name=cgroupns]'
	FAKE_WRITABLE_SOCKET=''
	FAKE_SOCKET=''
	FAKE_NNP=1
	FAKE_ENTRIES=''
	FAKE_ANSWER_LAN=unreachable
	FAKE_ANSWER_HOST=unreachable
	FAKE_ANSWER_INTERNET=connected
	FAKE_ANSWER_ENDPOINT=connected
	FAKE_ANSWER_ENDPOINT_OTHER=unreachable
	FAKE_ENDPOINT_PORT=5432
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
	probe_connect() {
		case "$1" in
		127.0.0.1) echo "$FAKE_ANSWER_HOST" ;;
		203.0.113.7) echo "$FAKE_ANSWER_INTERNET" ;;
		198.51.100.40 | 2001:db8::40) if [ "$2" = "$FAKE_ENDPOINT_PORT" ]; then echo "$FAKE_ANSWER_ENDPOINT"; else echo "$FAKE_ANSWER_ENDPOINT_OTHER"; fi ;;
		*) echo "$FAKE_ANSWER_LAN" ;;
		esac
	}

	expect 'a hardened runner passes' 0 'isolation: 20 passed, 0 failed'
	expect 'an open endpoint is proved open' 0 'PASS LAN endpoint 198.51.100.40:5432 (open, as allowed)'
	expect 'an IPv6 endpoint is tried too' 0 'PASS LAN endpoint 2001:db8::40:5432 (open, as allowed)'
	expect 'and its other ports are tried' 0 'PASS LAN endpoint host 198.51.100.40:65000, another port (no route'
	LAN_ENDPOINTS=()
	expect 'with no endpoint the checks are the ones there were' 0 'isolation: 14 passed, 0 failed'
	LAN_ENDPOINTS=(198.51.100.40:22)
	FAKE_ENDPOINT_PORT=22
	expect 'an endpoint port that is also an "other" port is not tried twice' 0 'isolation: 16 passed, 0 failed'
	FAKE_ENDPOINT_PORT=5432
	LAN_ENDPOINTS=(198.51.100.40:5432 '[2001:db8::40]:5432')
	expect 'every LAN sample is tried, IPv6 with a port too' 0 'LAN host 2001:db8::7:2222'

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
	FAKE_ANSWER_LAN=connected
	expect 'a LAN host that answers fails it' 1 'LAN host 192.0.2.50:22 (a connection opened)'
	FAKE_ANSWER_LAN=refused
	expect 'a refusal is not proof' 1 'no guard answer'
	ALLOW_REFUSED=1
	expect '--allow-refused takes a refusal' 0 'LAN host 192.0.2.50:22 (refused)'
	ALLOW_REFUSED=0
	FAKE_ANSWER_LAN=timeout
	expect 'a dropped connection passes' 0 'timed out'
	FAKE_ANSWER_LAN=unreachable
	FAKE_ANSWER_HOST=connected
	expect 'a host service that answers fails it' 1 'host loopback 127.0.0.1:5432 (a connection opened)'
	FAKE_ANSWER_HOST=unreachable
	FAKE_ANSWER_INTERNET=unreachable
	expect 'no Internet voids the proof' 1 'the positive control'
	INTERNET=0
	expect '--no-internet skips the control' 0 'SKIP the Internet control'
	INTERNET=1
	FAKE_ANSWER_INTERNET=connected

	FAKE_ANSWER_ENDPOINT=unreachable
	expect 'an endpoint the guard still blocks fails it' 1 'LAN endpoint 198.51.100.40:5432 (not open: unreachable'
	FAKE_ANSWER_ENDPOINT=timeout
	expect 'an endpoint that times out fails it' 1 'LAN endpoint 198.51.100.40:5432 (not open: timeout'
	FAKE_ANSWER_ENDPOINT=blocked
	expect 'an endpoint the unit'"'"'s IP filter blocks fails it' 1 'LAN endpoint 198.51.100.40:5432 (not open: blocked'
	FAKE_ANSWER_ENDPOINT=refused
	expect 'an endpoint whose service is down passes: the guard let it through' 0 'the guard let it through'
	FAKE_ANSWER_ENDPOINT=error
	expect 'an unknown answer for an endpoint fails it' 1 'LAN endpoint 198.51.100.40:5432 (error)'
	FAKE_ANSWER_ENDPOINT=connected
	FAKE_ANSWER_ENDPOINT_OTHER=connected
	expect 'the same host on another port that answers fails it' 1 'LAN endpoint host 198.51.100.40:22, another port (a connection opened)'
	FAKE_ANSWER_ENDPOINT_OTHER=refused
	expect 'the same host on another port that only refuses proves nothing' 1 'no guard answer'
	FAKE_ANSWER_ENDPOINT_OTHER=timeout
	expect 'the same host on another port that times out passes' 0 'isolation: 20 passed, 0 failed'
	FAKE_ANSWER_ENDPOINT_OTHER=unreachable

	printf 'prove-isolation selftest: %d passed' "$SELFTEST_PASSED"
	if [ "$SELFTEST_FAILED" -ne 0 ]; then printf ', %d FAILED\n' "$SELFTEST_FAILED"; return 1; fi
	printf '\n'
}

# ---- main ------------------------------------------------------------------------------------------------------------------------------
while [ "$#" -gt 0 ]; do
	case "$1" in
	--selftest) SELFTEST=1 ;;
	--no-internet) INTERNET=0 ;;
	--allow-refused) ALLOW_REFUSED=1 ;;
	--lan-host | --host-port | --forbidden-path | --internet-host | --timeout | --allow-lan-endpoint | --endpoint-other-port)
		[ "$#" -ge 2 ] || { echo "prove-isolation.sh: $1 needs a value" >&2; exit 2; }
		case "$1" in
		--lan-host) LAN_HOSTS+=("$2") ;;
		--allow-lan-endpoint)
			read -r endpoint_host endpoint_port < <(split_host_port "$2" 0)
			{ [ -n "$endpoint_host" ] && [[ "$endpoint_port" =~ ^[0-9]{1,5}$ ]] && [ "$endpoint_port" -ge 1 ] && [ "$endpoint_port" -le 65535 ]; } ||
				{ echo "prove-isolation.sh: --allow-lan-endpoint '$2' is not ADDR:PORT (an IPv6 address is [ADDR]:PORT)" >&2; exit 2; }
			LAN_ENDPOINTS+=("$2")
			;;
		--endpoint-other-port)
			{ [[ "$2" =~ ^[0-9]{1,5}$ ]] && [ "$2" -ge 1 ] && [ "$2" -le 65535 ]; } || { echo "prove-isolation.sh: --endpoint-other-port '$2' is not a port" >&2; exit 2; }
			OTHER_PORTS+=("$2")
			;;
		--host-port)
			{ [[ "$2" =~ ^[0-9]{1,5}$ ]] && [ "$2" -ge 1 ] && [ "$2" -le 65535 ]; } || { echo "prove-isolation.sh: --host-port '$2' is not a port" >&2; exit 2; }
			HOST_PORTS+=("$2")
			;;
		--forbidden-path) FORBIDDEN_PATHS+=("$2") ;;
		--internet-host) INTERNET_HOST="$2" ;;
		--timeout)
			[[ "$2" =~ ^[0-9]{1,3}$ ]] || { echo "prove-isolation.sh: --timeout '$2' is not a number of seconds" >&2; exit 2; }
			TIMEOUT="$2"
			;;
		*) ;;
		esac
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

if [ "${#LAN_HOSTS[@]}" -eq 0 ]; then
	echo 'prove-isolation.sh: --lan-host is required: with no LAN sample the LAN check proves nothing' >&2
	exit 2
fi
[ "${#HOST_PORTS[@]}" -gt 0 ] || HOST_PORTS=(5432 6379 8020 8090)
[ "${#OTHER_PORTS[@]}" -gt 0 ] || OTHER_PORTS=(22 65000)
[ "${#FORBIDDEN_PATHS[@]}" -gt 0 ] || FORBIDDEN_PATHS=(/media /mnt /srv /var/backups /var/lib/docker /root)

run_checks
