#!/usr/bin/env bash
# qpanel-runner-managed (the installer replaces only files that carry this marker, ADR-051)
#
# install.sh — hardens the EXISTING GitHub Actions runner of this host in place, so that a job of a public repository cannot
# read the owner's other projects, become root, or reach the LAN and the host's own services (ADR-051, S-02, S-03).
# Run it as root from a checkout of the repository; it copies its helper files from beside itself. What it does, what it
# changes and how to undo it: ops/runner/README.md.
#
#   install.sh install  [options]   install or update; safe to run again, and it changes nothing the second time
#   install.sh rollback [--all]     undo the last install (--all: every install recorded in the manifest)
#   install.sh status               what is installed and running
#
# Options of install (the first two are not optional):
#   --lan-cidr CIDR           REQUIRED, repeatable. A network of the owner's LAN, IPv4 or IPv6 (the private ranges are blocked
#                             anyway: this is for a LAN that is not in them). It is never written in the repository.
#   --trivy-sha256 HEX        REQUIRED while trivy is not installed at the pinned version: the SHA-256 of the release archive,
#                             from the release's checksums file. The installer fails without it and with a wrong one.
#   --dry-run                 print everything it would do, change nothing, and check only what can be checked without root
#   --root DIR                test mode: write only under DIR (a copy of the host's folders) and skip everything that needs the
#                             real system (systemctl, nft, gpasswd, docker, the downloads)
#   --runner-user USER        the user the runner runs as, default runner
#   --unit NAME               the runner's systemd unit (actions.runner.<org>.<name>.service); default: the one such unit the host has
#   --allow-host-port PORT    repeatable, PORT or A-B: a port of the host's own addresses a job may reach; default none
#   --allow-lan-endpoint ADDR:PORT
#                             repeatable: one TCP endpoint of the owner's LAN a job may reach, `IPV4:PORT` or `[IPV6]:PORT`, one
#                             port each (never a range, never an address of this host). The guard opens that port of that address
#                             and nothing else of it, and the drop-in's IPAddressAllow= names the address. Default none. Like
#                             --lan-cidr it is the owner's address and never written in the repository (README, "A LAN endpoint")
#   --host-service-port PORT  repeatable: a port that is never reachable on the host, added to the built-in list
#   --hide-path PATH          repeatable: another folder the unit hides from the runner (an absolute path)
#   --dns IP                  repeatable: the resolvers a job may use; default the nameservers of the host
#   --semgrep-version V       default 1.190.0 (pipx install semgrep==V into ~/.local of the runner user)
#   --trivy-version V         default 0.76.2
#   --trivy-tarball FILE      use this archive instead of downloading it (its SHA-256 is still checked)
#   --skip-tools              do not install semgrep and trivy
#   --writable-runner         leave the runner's own programs writable, so that it can update itself (see the README)
#   --no-restart              write and enable everything, but do not restart the runner (it picks the drop-in up at its next start)
set -euo pipefail
umask 022

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

EX_USAGE=1   # wrong arguments, a missing tool or an unmet precondition
EX_REFUSED=2 # a rule refused the run before anything was changed
EX_FAILED=3  # a step failed half way: read the output, then `rollback` if in doubt

LIBEXEC=/usr/local/libexec/qpanel-runner
CONF_DIR=/etc/qpanel-runner
UNIT_DIR=/etc/systemd/system
USER_UNIT_DIR=/etc/systemd/user
BACKUP_ROOT=/var/backups/qpanel-runner
GUARD_UNIT=qpanel-runner-guard.service
DOCKER_UNIT=qpanel-runner-docker.service
MARKER=qpanel-runner-managed
DROPIN=10-hardening.conf
DOCKER_GROUP=docker

# The ports of the host's own services that no job may reach, even inside the range the runner's Docker publishes from:
# PostgreSQL, Redis (nodes and cluster bus), Aximem, its metrics, Axiworker, the four qPanel services, the web app, Ollama.
HOST_SERVICE_PORTS_DEFAULT='5432 6379-6381 16379-16381 8020 8090 8091 4141-4144 3141 11434'

COMMAND=''
DRY_RUN=0
ROOT=''
RUNNER_USER=runner
UNIT=''
LAN_CIDRS=()
ALLOW_PORTS=()
ALLOW_ENDPOINTS=()
EXTRA_SERVICE_PORTS=()
HIDE_PATHS=()
DNS_ADDRS=()
SEMGREP_VERSION=1.190.0
TRIVY_VERSION=0.76.2
TRIVY_SHA256=''
TRIVY_TARBALL=''
SKIP_TOOLS=0
WRITABLE_RUNNER=0
RESTART=1
ALL=0

PROBLEMS=()
BACKUP_DIR=''
RUN_STAMP="$(date -u +%Y%m%dT%H%M%SZ)-$$"
TEMP_ITEMS=()
INSTALLED_TOOLS=()

# Filled by resolve_context.
RUNNER_HOME=''
RUNNER_UID=''
RUNNER_DIR=''
WORK=''
UNIT_FILE=''
DOCKER_PORTS=''

die() {
	echo "install.sh: $*" >&2
	exit "$EX_USAGE"
}

# A rule refused the run: nothing has been changed.
refuse() {
	echo "install.sh: refused: $*" >&2
	exit "$EX_REFUSED"
}

say() { printf '%s\n' "$*"; }
# The path of a file of the host, under --root in the test mode.
p() { printf '%s%s' "$ROOT" "$1"; }
mock() { [ -n "$ROOT" ]; }
# True when this machine may be changed: not a dry run and not the test mode.
real() { [ "$DRY_RUN" -eq 0 ] && ! mock; }
problem() { PROBLEMS+=("$*"); }

cleanup() {
	local item
	for item in "${TEMP_ITEMS[@]+"${TEMP_ITEMS[@]}"}"; do
		[ -n "$item" ] && rm -rf -- "${item:?}"
	done
}
trap cleanup EXIT

# A command that changes the machine: run on the real one, printed otherwise.
sys() {
	if real; then
		"$@"
	else
		say "  would run: $*"
	fi
}

# A command as the runner user, with a clean environment.
run_as() {
	runuser -u "$RUNNER_USER" -- env -i HOME="$RUNNER_HOME" PATH=/usr/bin:/bin LANG=C.UTF-8 "$@"
}

user_ctl() {
	systemctl --user --machine="$RUNNER_USER@.host" "$@"
}

# ---- arguments --------------------------------------------------------------------------------------------------------------
parse_arguments() {
	COMMAND="${1:-}"
	[ -n "$COMMAND" ] || die 'usage: install.sh install|rollback|status [options] (see the top of the file)'
	shift
	while [ "$#" -gt 0 ]; do
		case "$1" in
		--dry-run) DRY_RUN=1 ;;
		--skip-tools) SKIP_TOOLS=1 ;;
		--writable-runner) WRITABLE_RUNNER=1 ;;
		--no-restart) RESTART=0 ;;
		--all) ALL=1 ;;
		--lan-cidr | --allow-host-port | --allow-lan-endpoint | --host-service-port | --hide-path | --dns | --root | --runner-user | --unit | \
			--semgrep-version | --trivy-version | --trivy-sha256 | --trivy-tarball)
			[ "$#" -ge 2 ] || die "$1 needs a value"
			case "$1" in
			--lan-cidr) LAN_CIDRS+=("$2") ;;
			--allow-host-port) ALLOW_PORTS+=("$2") ;;
			--allow-lan-endpoint) ALLOW_ENDPOINTS+=("$2") ;;
			--host-service-port) EXTRA_SERVICE_PORTS+=("$2") ;;
			--hide-path) HIDE_PATHS+=("$2") ;;
			--dns) DNS_ADDRS+=("$2") ;;
			--root) ROOT="${2%/}" ;;
			--runner-user) RUNNER_USER="$2" ;;
			--unit) UNIT="$2" ;;
			--semgrep-version) SEMGREP_VERSION="$2" ;;
			--trivy-version) TRIVY_VERSION="$2" ;;
			--trivy-sha256) TRIVY_SHA256="$2" ;;
			--trivy-tarball) TRIVY_TARBALL="$2" ;;
			*) ;;
			esac
			shift
			;;
		*) die "unknown option '$1'" ;;
		esac
		shift
	done
	if [ -n "$ROOT" ]; then
		case "$ROOT" in
		/*) ;;
		*) die '--root must be an absolute path' ;;
		esac
	fi
}

# The --allow-lan-endpoint values, by the guard's own parser (one place says what an endpoint is): the plain characters here keep a
# newline or a blank out of the settings file, the guard refuses the rest (a range, a loopback or multicast address, no port).
validate_endpoints() {
	local item conf
	[ "${#ALLOW_ENDPOINTS[@]}" -gt 0 ] || return 0
	for item in "${ALLOW_ENDPOINTS[@]}"; do
		[[ "$item" =~ ^[][0-9A-Fa-f:.]+$ ]] || refuse "--allow-lan-endpoint '$item' is not an endpoint (IPV4:PORT or [IPV6]:PORT)"
	done
	conf="$(mktemp)"
	TEMP_ITEMS+=("$conf")
	printf 'ALLOW_LAN_ENDPOINTS=%s\n' "${ALLOW_ENDPOINTS[*]}" > "$conf"
	[ -x "$HERE/guard.sh" ] || die "$HERE/guard.sh is missing or not executable"
	QPANEL_GUARD_CONF="$conf" "$HERE/guard.sh" allow-addrs > /dev/null || refuse '--allow-lan-endpoint: the guard refuses it (see above): nothing was changed'
}

# What the arguments alone can say is wrong, before the host is looked at. A refusal, not a problem: nothing is checked yet.
validate_arguments() {
	local item first last
	[ "${#LAN_CIDRS[@]}" -gt 0 ] ||
		refuse '--lan-cidr is required: the egress guard needs the ranges of the owner'"'"'s LAN, and they are never written in the repository (for example --lan-cidr 192.0.2.0/24)'
	for item in "${LAN_CIDRS[@]}"; do
		[[ "$item" =~ ^[0-9A-Fa-f:.]+/[0-9]{1,3}$ ]] || refuse "--lan-cidr '$item' is not a network (ADDRESS/BITS)"
		[ "${item#*/}" -ne 0 ] || refuse "--lan-cidr '$item' covers everything: it would block the Internet too"
		[[ "$item" != *.*/* ]] || [ "${item#*/}" -ge 8 ] || refuse "--lan-cidr '$item' is wider than a /8"
	done
	for item in "${ALLOW_PORTS[@]+"${ALLOW_PORTS[@]}"}" "${EXTRA_SERVICE_PORTS[@]+"${EXTRA_SERVICE_PORTS[@]}"}"; do
		[[ "$item" =~ ^[0-9]{1,5}(-[0-9]{1,5})?$ ]] || refuse "'$item' is not a port or a range of ports (PORT or A-B)"
		first="${item%-*}"
		last="${item#*-}"
		{ [ "$first" -ge 1 ] && [ "$last" -le 65535 ] && [ "$first" -le "$last" ]; } || refuse "'$item' is not a valid port range"
	done
	validate_endpoints
	for item in "${HIDE_PATHS[@]+"${HIDE_PATHS[@]}"}"; do
		[[ "$item" =~ ^/[A-Za-z0-9._/-]*$ ]] && [[ "$item" != *..* ]] && [ "$item" != / ] || refuse "--hide-path '$item' is not a plain absolute path"
	done
	for item in "${DNS_ADDRS[@]+"${DNS_ADDRS[@]}"}"; do
		[[ "$item" =~ ^[0-9A-Fa-f:.]+$ ]] || refuse "--dns '$item' is not an address"
	done
	[[ "$RUNNER_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] || refuse "--runner-user '$RUNNER_USER' is not a user name"
	case "$RUNNER_USER" in
	root | aximem-ci | aximem*) refuse "--runner-user '$RUNNER_USER': this installer hardens the qPanel runner and no other" ;;
	*) ;;
	esac
	[ -n "$UNIT" ] || discover_unit
	[[ "$UNIT" =~ ^actions\.runner\.[A-Za-z0-9_.-]+\.service$ ]] ||
		refuse "--unit '$UNIT' is not the unit of a GitHub Actions runner (actions.runner.<org>.<name>.service): this installer touches no other unit"
	case "$UNIT" in
	*aximem*) refuse "--unit '$UNIT' belongs to the Aximem runner, which has its own guard: this installer leaves it alone" ;;
	*) ;;
	esac
	[[ "$SEMGREP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "--semgrep-version '$SEMGREP_VERSION' is not a version"
	[[ "$TRIVY_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "--trivy-version '$TRIVY_VERSION' is not a version"
	if [ -n "$TRIVY_SHA256" ]; then
		[[ "$TRIVY_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] || refuse '--trivy-sha256 is not a SHA-256 (64 hexadecimal digits)'
	fi
}

# ---- files, backup and manifest -----------------------------------------------------------------------------------------------
manifest_file() { p "$BACKUP_ROOT/manifest"; }

# Sets BACKUP_DIR and opens this run's section of the manifest. Never call it in a command substitution or a pipeline: the
# variable would be set in a subshell and the run would be announced again at the next call.
ensure_backup_dir() {
	if [ -z "$BACKUP_DIR" ]; then
		BACKUP_DIR="$(p "$BACKUP_ROOT/$RUN_STAMP")"
		mkdir -p "$BACKUP_DIR/files"
		chmod 0700 "$(p "$BACKUP_ROOT")" "$BACKUP_DIR"
		printf 'run %s\n' "$RUN_STAMP" >> "$(manifest_file)"
	fi
}

record() {
	if [ "$DRY_RUN" -eq 0 ]; then
		ensure_backup_dir
		printf '%s\n' "$*" >> "$(manifest_file)"
	fi
}

# claim DESTINATION: a file of ours may be replaced; a file that is not ours is never touched (ADR-051).
claim() {
	local target
	target="$(p "$1")"
	if [ -e "$target" ] && ! grep -q "$MARKER" "$target" 2> /dev/null; then
		refuse "$1 exists and is not a file of this installer (it lacks the marker '$MARKER'): it will not be replaced"
	fi
}

# write_file DESTINATION MODE OWNER [untracked]: the content comes from stdin. A file is backed up and put in the manifest, so
# that `rollback` can undo it; "untracked" leaves that out (the tools, which a rollback keeps).
write_file() {
	local destination="$1" mode="$2" owner="$3" untracked="${4:-}" target temp saved
	target="$(p "$destination")"
	temp="$(mktemp)"
	TEMP_ITEMS+=("$temp")
	cat > "$temp"
	if [ -e "$target" ] && cmp -s "$temp" "$target" && [ "$(stat -c %a "$target")" = "${mode#0}" ]; then
		say "  unchanged  $destination"
		return 0
	fi
	if [ "$DRY_RUN" -eq 1 ]; then
		say "  would write $destination (mode $mode, $owner)"
		return 0
	fi
	mkdir -p "$(dirname "$target")"
	if [ -z "$untracked" ]; then
		ensure_backup_dir
		if [ -e "$target" ]; then
			saved="$BACKUP_DIR/files$destination"
			mkdir -p "$(dirname "$saved")"
			cp -p -- "$target" "$saved"
			record "replaced $destination $saved"
		else
			record "created $destination"
		fi
	fi
	install -m "$mode" "$temp" "$target"
	mock || chown "$owner" "$target"
	say "  wrote      $destination"
}

# make_dir DESTINATION MODE OWNER
make_dir() {
	local destination="$1" mode="$2" owner="$3"
	if [ "$DRY_RUN" -eq 1 ]; then
		[ -d "$(p "$destination")" ] || say "  would make $destination"
		return 0
	fi
	if [ ! -d "$(p "$destination")" ]; then
		mkdir -p "$(p "$destination")"
		ensure_backup_dir
		record "dir $destination"
	fi
	chmod "$mode" "$(p "$destination")"
	mock || chown "$owner" "$(p "$destination")"
}

# ---- reading the host ---------------------------------------------------------------------------------------------------------
need_command() {
	command -v "$1" > /dev/null 2>&1 || [ -x "/usr/sbin/$1" ] || problem "the command '$1' is missing ($2)"
}

# The value of KEY= in a unit file (the last line).
unit_field() {
	sed -n "s/^$1=//p" "$UNIT_FILE" | tail -n 1
}

check_system() {
	local tool
	for tool in sha256sum tar install find bash awk sed grep stat cmp mktemp; do
		need_command "$tool" 'coreutils, tar, findutils, bash, gawk, sed, grep, diffutils'
	done
	mock && return 0
	if [ "$(id -u)" -ne 0 ] && [ "$DRY_RUN" -eq 0 ]; then
		problem "run it as root (sudo $0 ...)"
	fi
	[ -d /run/systemd/system ] || problem 'systemd is not the init system of this machine'
	for tool in systemctl loginctl runuser gpasswd getent id pgrep; do
		need_command "$tool" 'systemd, util-linux, passwd, libc-bin, procps'
	done
	need_command nft 'apt install nftables'
	[ "$SKIP_TOOLS" -eq 1 ] || need_command pipx 'apt install pipx'
	[ "$SKIP_TOOLS" -eq 1 ] || [ -n "$TRIVY_TARBALL" ] || need_command curl 'apt install curl'
	need_command docker 'apt install docker-ce-cli'
	for tool in dockerd-rootless.sh rootlesskit newuidmap newgidmap slirp4netns; do
		need_command "$tool" 'apt install docker-ce-rootless-extras uidmap slirp4netns'
	done
	[ -e /usr/lib/systemd/user/dbus.socket ] || problem 'the user D-Bus socket unit is missing (apt install dbus-user-session)'
	if [ -r /proc/sys/user/max_user_namespaces ] && [ "$(cat /proc/sys/user/max_user_namespaces)" = 0 ]; then
		problem 'user namespaces are disabled (user.max_user_namespaces = 0): rootless Docker cannot start'
	fi
	if [ -r /proc/sys/kernel/unprivileged_userns_clone ] && [ "$(cat /proc/sys/kernel/unprivileged_userns_clone)" = 0 ]; then
		problem 'unprivileged user namespaces are disabled (kernel.unprivileged_userns_clone = 0): rootless Docker cannot start'
	fi
	[ -c /dev/net/tun ] || problem '/dev/net/tun is missing: slirp4netns needs it'
}

# The runner's unit when --unit is not given: the one GitHub Actions runner unit the host has, and none of the Aximem runner's.
# Two or none is a refusal: which one to harden is not for this script to guess.
discover_unit() {
	local found=() name
	if mock; then
		while IFS= read -r name; do found+=("$name"); done < <(find "$(p "$UNIT_DIR")" -maxdepth 1 -name 'actions.runner.*.service' -printf '%f\n' 2> /dev/null | sort)
	else
		while IFS= read -r name; do found+=("$name"); done < <(systemctl list-unit-files --no-legend 'actions.runner.*.service' 2> /dev/null | awk '{print $1}' | sort)
	fi
	local candidates=() item
	for item in "${found[@]+"${found[@]}"}"; do
		case "$item" in *aximem*) ;; *) candidates+=("$item") ;; esac
	done
	[ "${#candidates[@]}" -eq 1 ] || refuse "--unit is needed: the host has ${#candidates[@]} GitHub Actions runner units, and this installer hardens one"
	UNIT="${candidates[0]}"
}

# Works out what the unit, the runner and the user are. A unit that is not a qPanel runner's is refused here.
resolve_context() {
	local user_field exec_field working
	if mock; then
		UNIT_FILE="$(p "$UNIT_DIR/$UNIT")"
		RUNNER_HOME="/home/$RUNNER_USER"
		RUNNER_UID="${QPANEL_INSTALL_FAKE_UID:-1003}"
	else
		UNIT_FILE="$(systemctl show -p FragmentPath --value "$UNIT" 2> /dev/null || true)"
		[ -n "$UNIT_FILE" ] || UNIT_FILE="$UNIT_DIR/$UNIT"
		if getent passwd "$RUNNER_USER" > /dev/null 2>&1; then
			RUNNER_HOME="$(getent passwd "$RUNNER_USER" | cut -d: -f6)"
			RUNNER_UID="$(id -u "$RUNNER_USER")"
			[ "$RUNNER_UID" -ge 1000 ] || refuse "$RUNNER_USER has the uid $RUNNER_UID, which is a system account's: not a runner this installer hardens"
		else
			problem "the user $RUNNER_USER does not exist"
			RUNNER_HOME="/home/$RUNNER_USER"
			RUNNER_UID=0
		fi
	fi
	if [ ! -r "$UNIT_FILE" ]; then
		problem "the unit $UNIT does not exist ($UNIT_FILE): pass --unit"
		return 0
	fi
	user_field="$(unit_field User)"
	exec_field="$(unit_field ExecStart)"
	[ "$user_field" = "$RUNNER_USER" ] || refuse "the unit $UNIT runs as '${user_field:-root}', not as $RUNNER_USER: it is not this installer's to harden"
	case "$exec_field" in
	*/runsvc.sh*) ;;
	*) refuse "the unit $UNIT does not start runsvc.sh: it is not a GitHub Actions runner service" ;;
	esac
	working="$(unit_field WorkingDirectory)"
	[ -n "$working" ] || working="$RUNNER_HOME/actions-runner"
	case "$working" in
	"$RUNNER_HOME"/*) ;;
	*) problem "the runner folder $working is not inside $RUNNER_HOME" ;;
	esac
	case "$working" in
	*..* | *[!A-Za-z0-9._/-]*) problem "the runner folder '$working' is not a plain path" ;;
	*) ;;
	esac
	RUNNER_DIR="${working%/}"
	[ "$(awk -F/ '{ print NF - 1 }' <<< "$RUNNER_DIR")" -ge 3 ] || problem "the runner folder $RUNNER_DIR is too close to the root"
	resolve_work
	resolve_docker_ports
	if mock && [ ! -d "$(p "$RUNNER_DIR")" ]; then problem "$RUNNER_DIR does not exist"; fi
	return 0
}

# The work folder of the runner: `workFolder` of its .runner file, else _work. Nothing else of that file is read or printed.
resolve_work() {
	local file name=''
	file="$(p "$RUNNER_DIR/.runner")"
	if [ -r "$file" ]; then
		name="$(sed -n 's/.*"workFolder"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -n 1)"
	else
		problem "$RUNNER_DIR/.runner does not exist: the folder is not a configured runner's (the hook that empties the work folder needs it)"
	fi
	name="${name:-_work}"
	if [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] && [ "$name" != . ] && [ "$name" != .. ]; then
		WORK="$RUNNER_DIR/$name"
	else
		problem "the work folder named in $RUNNER_DIR/.runner is not a plain name"
		WORK="$RUNNER_DIR/_work"
	fi
}

# The range the rootless Docker publishes random ports from: the kernel's ephemeral range.
resolve_docker_ports() {
	local file low high
	file="$(p /proc/sys/net/ipv4/ip_local_port_range)"
	DOCKER_PORTS='32768-60999'
	if [ -r "$file" ]; then
		read -r low high < "$file" || true
		if [[ "${low:-}" =~ ^[0-9]+$ ]] && [[ "${high:-}" =~ ^[0-9]+$ ]]; then DOCKER_PORTS="$low-$high"; fi
	fi
}

# The resolvers of the host: --dns, else the nameservers of /etc/resolv.conf and of systemd-resolved's own file (the stub at
# 127.0.0.53 is not reachable from a container, so its upstream servers count too).
resolve_dns() {
	local file address seen=' '
	if [ "${#DNS_ADDRS[@]}" -gt 0 ]; then return 0; fi
	for file in /etc/resolv.conf /run/systemd/resolve/resolv.conf; do
		[ -r "$(p "$file")" ] || continue
		while read -r keyword address _; do
			[ "$keyword" = nameserver ] || continue
			[[ "$address" =~ ^[0-9A-Fa-f:.]+$ ]] || continue
			case "$seen" in *" $address "*) continue ;; esac
			seen="$seen$address "
			DNS_ADDRS+=("$address")
		done < "$(p "$file")"
	done
	[ "${#DNS_ADDRS[@]}" -gt 0 ] || problem '/etc/resolv.conf names no nameserver: pass --dns ADDRESS'
	return 0
}

report_problems() {
	if [ "${#PROBLEMS[@]}" -gt 0 ]; then
		echo 'install.sh: the preconditions are not met:' >&2
		printf '  - %s\n' "${PROBLEMS[@]}" >&2
		exit "$EX_USAGE"
	fi
	say 'preconditions: all met'
}

check_sources() {
	local file
	for file in guard.sh job-completed.sh stop-leftovers.sh systemd/qpanel-runner-guard.service systemd/qpanel-runner-docker.service \
		systemd/10-hardening.conf.in; do
		[ -r "$HERE/$file" ] || problem "$HERE/$file is missing: run the installer from a complete checkout"
		grep -q "$MARKER" "$HERE/$file" 2> /dev/null || problem "$HERE/$file lacks the marker '$MARKER'"
	done
	if [ -n "$TRIVY_TARBALL" ] && [ ! -r "$TRIVY_TARBALL" ]; then problem "cannot read $TRIVY_TARBALL"; fi
	return 0
}

# Everything this installer writes as its own, checked before the first change: one file that is not ours refuses the whole run.
check_ownership() {
	local file
	for file in "$LIBEXEC/guard.sh" "$LIBEXEC/job-completed.sh" "$LIBEXEC/stop-leftovers.sh" "$CONF_DIR/guard.conf" "$UNIT_DIR/$GUARD_UNIT" \
		"$UNIT_DIR/$UNIT.d/$DROPIN" "$USER_UNIT_DIR/$DOCKER_UNIT"; do
		claim "$file"
	done
}

# ---- what is written ------------------------------------------------------------------------------------------------------------
service_ports() {
	local item list="$HOST_SERVICE_PORTS_DEFAULT"
	for item in "${EXTRA_SERVICE_PORTS[@]+"${EXTRA_SERVICE_PORTS[@]}"}"; do list="$list $item"; done
	printf '%s' "$list"
}

guard_conf_text() {
	cat << EOF
# $MARKER (the installer replaces only files that carry this marker, ADR-051)
# Settings of guard.sh, written by ops/runner/install.sh. Read by guard.sh, never sourced. Change them by running the installer
# again: a hand edit is kept only until then.
TABLE=qpanel_runner_guard
RUNNER_USER=$RUNNER_USER
LAN_CIDRS=${LAN_CIDRS[*]}
DNS_ADDRS=${DNS_ADDRS[*]}
HOST_SERVICE_PORTS=$(service_ports)
ALLOW_HOST_PORTS=${ALLOW_PORTS[*]-}
ALLOW_LAN_ENDPOINTS=${ALLOW_ENDPOINTS[*]-}
DOCKER_PORTS=$DOCKER_PORTS
EOF
}

# What the unit hides inside the home or the host: the lists of the drop-in, one item per word.
read_only_paths() {
	local item
	for item in .path .env .runner .credentials .credentials_rsaparams runsvc.sh run.sh env.sh config.sh; do
		printf -- '-%s/%s ' "$RUNNER_DIR" "$item"
	done
	if [ "$WRITABLE_RUNNER" -eq 0 ]; then
		printf -- '-%s/bin -%s/externals ' "$RUNNER_DIR" "$RUNNER_DIR"
	fi
	printf -- '-%s/.local/bin -%s/.local/pipx' "$RUNNER_HOME" "$RUNNER_HOME"
}

inaccessible_paths() {
	local item
	for item in /media /mnt /srv /var/backups /var/lib/docker /root /run/docker.sock /run/containerd /etc/qpanel \
		"/run/user/$RUNNER_UID/bus" "/run/user/$RUNNER_UID/systemd" "/run/user/$RUNNER_UID/dockerd-rootless" \
		"/run/user/$RUNNER_UID/containerd-rootless" "${HIDE_PATHS[@]+"${HIDE_PATHS[@]}"}"; do
		printf -- '-%s ' "$item"
	done
}

# The networks of IPAddressDeny=: the guard's own list, so that the two layers say the same (loopback stays open here).
ip_deny_list() {
	local file="$1"
	QPANEL_GUARD_CONF="$file" QPANEL_GUARD_UID="$RUNNER_UID" "$HERE/guard.sh" deny-list | paste -sd' '
}

# The addresses of the LAN endpoints, on one line, for IPAddressAllow=: the guard's own list, like the deny list.
endpoint_addrs() {
	local file="$1"
	QPANEL_GUARD_CONF="$file" QPANEL_GUARD_UID="$RUNNER_UID" "$HERE/guard.sh" allow-addrs | paste -sd' '
}

# render_dropin CONF: the drop-in, from its template; CONF is the settings file the guard will read.
render_dropin() {
	local text addrs
	text="$(< "$HERE/systemd/10-hardening.conf.in")"
	text="${text//@UNIT@/$UNIT}"
	text="${text//@UID@/$RUNNER_UID}"
	text="${text//@HOME@/$RUNNER_HOME}"
	text="${text//@RUNNER_DIR@/$RUNNER_DIR}"
	text="${text//@WORK@/$WORK}"
	text="${text//@LIBEXEC@/$LIBEXEC}"
	text="${text//@READ_ONLY@/$(read_only_paths)}"
	text="${text//@INACCESSIBLE@/$(inaccessible_paths | sed 's/ $//')}"
	text="${text//@DNS_ADDRS@/${DNS_ADDRS[*]}}"
	text="${text//@IP_DENY@/$(ip_deny_list "$1")}"
	# No endpoint, no line: an empty `IPAddressAllow=` would reset the list, localhost and the resolvers with it.
	addrs="$(endpoint_addrs "$1")"
	if [ -n "$addrs" ]; then
		text="${text//@IP_ALLOW_ENDPOINTS@/IPAddressAllow=$addrs}"
	else
		text="${text//$'\n'@IP_ALLOW_ENDPOINTS@/}"
	fi
	printf '%s\n' "$text"
}

# ---- the steps ----------------------------------------------------------------------------------------------------------------------
step_files() {
	local conf_candidate dropin_candidate other
	say 'files:'
	# The settings are checked by the guard's own parser before anything is written: a bad range fails here, not at the boot.
	conf_candidate="$(mktemp)"
	TEMP_ITEMS+=("$conf_candidate")
	guard_conf_text > "$conf_candidate"
	if ! QPANEL_GUARD_CONF="$conf_candidate" QPANEL_GUARD_UID="${RUNNER_UID:-1003}" "$HERE/guard.sh" render > /dev/null; then
		die 'the guard refuses these settings (see above): nothing was written'
	fi
	make_dir "$LIBEXEC" 0755 root:root
	make_dir "$CONF_DIR" 0755 root:root
	write_file "$LIBEXEC/guard.sh" 0755 root:root < "$HERE/guard.sh"
	write_file "$LIBEXEC/job-completed.sh" 0755 root:root < "$HERE/job-completed.sh"
	write_file "$LIBEXEC/stop-leftovers.sh" 0755 root:root < "$HERE/stop-leftovers.sh"
	write_file "$CONF_DIR/guard.conf" 0644 root:root < "$conf_candidate"
	write_file "$UNIT_DIR/$GUARD_UNIT" 0644 root:root < "$HERE/systemd/qpanel-runner-guard.service"
	make_dir "$UNIT_DIR/$UNIT.d" 0755 root:root
	dropin_candidate="$(mktemp)"
	TEMP_ITEMS+=("$dropin_candidate")
	render_dropin "$conf_candidate" > "$dropin_candidate"
	write_file "$UNIT_DIR/$UNIT.d/$DROPIN" 0644 root:root < "$dropin_candidate"
	make_dir "$USER_UNIT_DIR" 0755 root:root
	write_file "$USER_UNIT_DIR/$DOCKER_UNIT" 0644 root:root < "$HERE/systemd/qpanel-runner-docker.service"
	other="$(find "$(p "$UNIT_DIR/$UNIT.d")" -maxdepth 1 -type f ! -name "$DROPIN" -printf '%f ' 2> /dev/null || true)"
	if [ -n "$other" ]; then
		say "  note: other drop-ins of $UNIT: $other- those that sort after $DROPIN can override it"
	fi
}

# Puts the runner's tool folder first in the `.path` file of its folder (the runner takes the PATH of a job from there when it
# exists), so that semgrep and trivy are found.
step_path_file() {
	local file="$RUNNER_DIR/.path" target current first mode newline new
	target="$(p "$file")"
	say 'PATH of the runner:'
	if [ ! -e "$target" ]; then
		say "  skipped    $file does not exist: Environment=PATH in the drop-in applies"
		return 0
	fi
	current="$(< "$target")"
	first="${current%%:*}"
	if [ "$first" = "$RUNNER_HOME/.local/bin" ]; then
		say "  unchanged  $file"
		return 0
	fi
	mode="$(stat -c %a "$target")"
	newline=''
	[ "$(tail -c 1 "$target" | wc -l)" -eq 0 ] || newline=$'\n'
	new="$RUNNER_HOME/.local/bin:$current"
	write_file "$file" "$mode" "$RUNNER_USER:" < <(printf '%s%s' "$new" "$newline")
}

# --- tools of the gates: semgrep and trivy, pinned, in ~/.local/bin of the runner user -------------------------------------------
tools_state_file() { printf '%s/.local/bin/.qpanel-runner-tools' "$RUNNER_HOME"; }

tools_state_has() {
	grep -qxF "$1" "$(p "$(tools_state_file)")" 2> /dev/null
}

tool_present() {
	# In the real system the binary has to be there and to answer; the state file alone is not believed.
	mock || [ -x "$RUNNER_HOME/.local/bin/$1" ]
}

# True when trivy has to be installed (so that its SHA-256 is needed).
trivy_wanted() {
	[ "$SKIP_TOOLS" -eq 0 ] || return 1
	if tools_state_has "trivy $TRIVY_VERSION" && tool_present trivy; then return 1; fi
	return 0
}

check_tools_inputs() {
	[ "$SKIP_TOOLS" -eq 0 ] || return 0
	if trivy_wanted && [ -z "$TRIVY_SHA256" ]; then
		refuse "trivy $TRIVY_VERSION is not installed and --trivy-sha256 is missing: the archive is checked against a SHA-256 you read from the release's checksums file (gh release download v$TRIVY_VERSION --repo aquasecurity/trivy --pattern 'trivy_${TRIVY_VERSION}_checksums.txt' -O - | grep Linux-64bit.tar.gz), and never installed without one"
	fi
}

install_semgrep() {
	if tools_state_has "semgrep $SEMGREP_VERSION" && tool_present semgrep; then
		say "  unchanged  semgrep $SEMGREP_VERSION"
		INSTALLED_TOOLS+=("semgrep $SEMGREP_VERSION")
		return 0
	fi
	if ! real; then
		say "  would run: pipx install semgrep==$SEMGREP_VERSION as $RUNNER_USER (PIPX_HOME=$RUNNER_HOME/.local/pipx, PIPX_BIN_DIR=$RUNNER_HOME/.local/bin)"
		return 0
	fi
	run_as env PIPX_HOME="$RUNNER_HOME/.local/pipx" PIPX_BIN_DIR="$RUNNER_HOME/.local/bin" pipx install --force "semgrep==$SEMGREP_VERSION" > /dev/null ||
		die "pipx could not install semgrep==$SEMGREP_VERSION"
	run_as "$RUNNER_HOME/.local/bin/semgrep" --version 2> /dev/null | grep -qxF "$SEMGREP_VERSION" ||
		die "semgrep answers another version than $SEMGREP_VERSION"
	INSTALLED_TOOLS+=("semgrep $SEMGREP_VERSION")
	say "  installed  semgrep $SEMGREP_VERSION"
}

install_trivy() {
	local tarball workdir actual destination="$RUNNER_HOME/.local/bin/trivy" url
	if ! trivy_wanted; then
		say "  unchanged  trivy $TRIVY_VERSION"
		INSTALLED_TOOLS+=("trivy $TRIVY_VERSION")
		return 0
	fi
	url="https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz"
	if [ "$DRY_RUN" -eq 1 ] || { mock && [ -z "$TRIVY_TARBALL" ]; }; then
		say "  would download $url, check it against $TRIVY_SHA256, and install trivy into $RUNNER_HOME/.local/bin"
		return 0
	fi
	workdir="$(mktemp -d)"
	TEMP_ITEMS+=("$workdir")
	tarball="$TRIVY_TARBALL"
	if [ -z "$tarball" ]; then
		tarball="$workdir/trivy.tar.gz"
		curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --output "$tarball" "$url" || die "could not download $url"
	fi
	actual="$(sha256sum "$tarball" | cut -d' ' -f1)"
	[ "$actual" = "${TRIVY_SHA256,,}" ] || die "the trivy archive has the SHA-256 $actual, not the one given: it is not unpacked"
	tar -xzf "$tarball" -C "$workdir" trivy || die 'the trivy archive holds no file named trivy' 
	install -m 0755 "$workdir/trivy" "$(p "$destination")"
	mock || chown "$RUNNER_USER:" "$destination"
	INSTALLED_TOOLS+=("trivy $TRIVY_VERSION")
	say "  installed  trivy $TRIVY_VERSION (SHA-256 checked)"
}

step_tools() {
	local state
	say 'tools of the gates:'
	if [ "$SKIP_TOOLS" -eq 1 ]; then
		say '  skipped    --skip-tools'
		return 0
	fi
	make_dir "$RUNNER_HOME/.local" 0755 "$RUNNER_USER:"
	make_dir "$RUNNER_HOME/.local/bin" 0755 "$RUNNER_USER:"
	install_semgrep
	install_trivy
	if [ "${#INSTALLED_TOOLS[@]}" -gt 0 ]; then
		state="$(printf '%s\n' "${INSTALLED_TOOLS[@]}")"
		write_file "$(tools_state_file)" 0644 "$RUNNER_USER:" untracked < <(printf '%s\n' "$state")
	fi
}

# --- rootless Docker -----------------------------------------------------------------------------------------------------------------
wait_for() {
	local seconds="$1" i
	shift
	for ((i = 0; i < seconds; i++)); do
		if "$@" > /dev/null 2>&1; then return 0; fi
		sleep 1
	done
	return 1
}

docker_info() {
	run_as DOCKER_HOST="unix:///run/user/$RUNNER_UID/docker.sock" docker info --format '{{.SecurityOptions}}' 2> /dev/null
}

rootless_answers() {
	local options
	options="$(docker_info)" || return 1
	[[ "$options" == *rootless* ]]
}

# user_in_group USER GROUP. Not `id | grep -q`: grep leaves at its first match and `pipefail` would call that a failure.
user_in_group() {
	local groups
	groups="$(id -nG "$1")"
	[[ " $groups " == *" $2 "* ]]
}

step_rootless() {
	local linger_file=/var/lib/systemd/linger/$RUNNER_USER
	say 'rootless Docker:'
	if ! real; then
		say "  would run: loginctl enable-linger $RUNNER_USER, start user@$RUNNER_UID.service"
		say "  would run: dockerd-rootless-setuptool.sh --force --skip-iptables check, as $RUNNER_USER"
		say "  would run: systemctl --user -M $RUNNER_USER@.host daemon-reload; enable --now $DOCKER_UNIT"
		say "  would run: docker info against unix:///run/user/$RUNNER_UID/docker.sock, as $RUNNER_USER (it has to say rootless)"
		return 0
	fi
	if [ ! -e "$linger_file" ]; then
		loginctl enable-linger "$RUNNER_USER"
		record "linger-enabled $RUNNER_USER"
		say "  enabled    linger for $RUNNER_USER"
	else
		say "  unchanged  linger for $RUNNER_USER"
	fi
	systemctl start "user@$RUNNER_UID.service"
	wait_for 30 test -d "/run/user/$RUNNER_UID" || die "/run/user/$RUNNER_UID did not appear: the user manager of $RUNNER_USER did not start"
	# The distro's own prerequisite check; --force because a root Docker is running on this host (it is not this user's).
	run_as XDG_RUNTIME_DIR="/run/user/$RUNNER_UID" dockerd-rootless-setuptool.sh --force --skip-iptables check ||
		die 'dockerd-rootless-setuptool.sh check failed (see above): rootless Docker cannot run for this user'
	user_ctl daemon-reload
	user_ctl enable --now "$DOCKER_UNIT"
	record "user-enabled $RUNNER_USER $DOCKER_UNIT"
	wait_for 60 test -S "/run/user/$RUNNER_UID/docker.sock" ||
		die "the rootless Docker socket did not appear: journalctl --user -M $RUNNER_USER@.host -u $DOCKER_UNIT"
	wait_for 30 rootless_answers || die 'docker info does not answer from the rootless daemon: the group is not touched'
	say "  rootless Docker answers on /run/user/$RUNNER_UID/docker.sock"
}

# The docker group is root on the host: taken away only once the rootless daemon answers.
step_docker_group() {
	say "group $DOCKER_GROUP:"
	if ! real; then
		say "  would run: gpasswd -d $RUNNER_USER $DOCKER_GROUP (only once the rootless daemon answers), then check that id no longer lists it"
		return 0
	fi
	if user_in_group "$RUNNER_USER" "$DOCKER_GROUP"; then
		gpasswd -d "$RUNNER_USER" "$DOCKER_GROUP"
		record "group-removed $RUNNER_USER $DOCKER_GROUP"
	fi
	if user_in_group "$RUNNER_USER" "$DOCKER_GROUP"; then
		die "$RUNNER_USER is still in the group $DOCKER_GROUP"
	fi
	say "  $RUNNER_USER is in no group named $DOCKER_GROUP"
}

step_units() {
	say 'units:'
	sys systemctl daemon-reload
	sys systemctl enable --now "$GUARD_UNIT"
	# `enable --now` starts a unit that is not active and does nothing for one that is (the guard unit is a oneshot that stays
	# active): a changed setting would sit in guard.conf until the next boot. `up` swaps the table in one nft transaction and
	# touches no unit, so the runner, and the job it may be running, are not restarted.
	sys "$LIBEXEC/guard.sh" up
	if real; then
		"$LIBEXEC/guard.sh" check > /dev/null || die 'the guard table is not loaded after starting its unit'
		record "enabled $GUARD_UNIT"
		say '  the egress guard is loaded'
		systemd-analyze verify "$UNIT_DIR/$GUARD_UNIT" "$UNIT" 2>&1 | sed 's/^/  systemd-analyze: /' || true
	fi
}

runner_job_running() {
	pgrep -u "$RUNNER_USER" -f 'Runner\.Worker' > /dev/null 2>&1
}

step_restart() {
	say 'runner:'
	if [ "$RESTART" -eq 0 ]; then
		say "  not restarted (--no-restart): the hardening applies from its next start: systemctl restart $UNIT"
		return 0
	fi
	if ! real; then
		say "  would run: systemctl restart $UNIT (not while a job is running)"
		return 0
	fi
	if runner_job_running; then
		say "  a job is running: NOT restarted. The hardening applies from the next start: systemctl restart $UNIT"
		return 0
	fi
	if systemctl restart "$UNIT" && wait_for 30 systemctl is-active --quiet "$UNIT"; then
		say "  $UNIT restarted and active, under the drop-in"
	else
		echo "install.sh: $UNIT did not come back: journalctl -u $UNIT -n 50; install.sh rollback puts the old setup back" >&2
		exit "$EX_FAILED"
	fi
}

# ---- install ----------------------------------------------------------------------------------------------------------------------------
do_install() {
	validate_arguments
	check_system
	check_sources
	resolve_context
	resolve_dns
	report_problems
	check_ownership
	check_tools_inputs
	say "hardening $UNIT (user $RUNNER_USER, uid $RUNNER_UID, runner folder $RUNNER_DIR, work folder $WORK)"
	say "  LAN ranges blocked: ${LAN_CIDRS[*]}; resolvers kept: ${DNS_ADDRS[*]}; host ports open: ${ALLOW_PORTS[*]:-none}; LAN endpoints open: ${ALLOW_ENDPOINTS[*]:-none}"
	[ "$DRY_RUN" -eq 0 ] || say '  DRY RUN: nothing below is done'
	step_files
	step_path_file
	step_units
	step_tools
	step_rootless
	step_docker_group
	step_restart
	say
	if [ "$DRY_RUN" -eq 1 ]; then
		say "dry run done: nothing was changed. Run it again without --dry-run, then see ops/runner/README.md (\"Verify it\")."
	else
		say "done. Backups and the manifest: $BACKUP_ROOT. Verify: ops/runner/README.md (\"Verify it\"); undo: install.sh rollback."
	fi
}

# ---- rollback and status ----------------------------------------------------------------------------------------------------------------
plain_absolute() {
	case "$1" in
	/*) ;;
	*) return 1 ;;
	esac
	case "$1" in
	*..*) return 1 ;;
	*) ;;
	esac
}

do_rollback() {
	local manifest first_line line action rest path saved user group
	manifest="$(manifest_file)"
	[ -r "$manifest" ] || die "no manifest at $manifest: nothing to roll back"
	first_line="$(grep -n '^run ' "$manifest" | cut -d: -f1 | tail -n 1)"
	[ -n "$first_line" ] || die "the manifest $manifest names no run: nothing to roll back"
	[ "$ALL" -eq 0 ] || first_line=1
	say "rolling back from line $first_line of $manifest"
	while IFS= read -r line; do
		action="${line%% *}"
		rest="${line#* }"
		case "$action" in
		replaced)
			path="${rest%% *}"
			saved="${rest#* }"
			plain_absolute "$path" || die "the manifest holds a path that is not plain: $path"
			plain_absolute "$saved" || die "the manifest holds a path that is not plain: $saved"
			if [ "$DRY_RUN" -eq 1 ]; then say "  would restore $path"; else cp -p -- "$saved" "$(p "$path")" && say "  restored   $path"; fi
			;;
		created)
			plain_absolute "$rest" || die "the manifest holds a path that is not plain: $rest"
			if [ "$DRY_RUN" -eq 1 ]; then say "  would remove $rest"; else rm -f -- "$(p "$rest")" && say "  removed    $rest"; fi
			;;
		dir)
			plain_absolute "$rest" || die "the manifest holds a path that is not plain: $rest"
			if [ "$DRY_RUN" -eq 1 ]; then say "  would remove $rest if empty"; else rmdir -- "$(p "$rest")" 2> /dev/null && say "  removed    $rest" || true; fi
			;;
		group-removed)
			user="${rest%% *}"
			group="${rest#* }"
			sys gpasswd -a "$user" "$group"
			;;
		linger-enabled) sys loginctl disable-linger "$rest" ;;
		enabled) sys systemctl disable --now "$rest" ;;
		user-enabled)
			user="${rest%% *}"
			sys systemctl --user --machine="$user@.host" disable --now "${rest#* }"
			;;
		*) ;;
		esac
	done < <(tail -n +"$first_line" "$manifest" | tac)
	sys systemctl daemon-reload
	if [ "$RESTART" -eq 1 ]; then sys systemctl restart "$UNIT"; fi
	say "kept: the rootless Docker data of $RUNNER_USER (~/.local/share/docker), semgrep and trivy in ~/.local, the backups in $BACKUP_ROOT"
}

do_status() {
	local item
	[ -n "$UNIT" ] || discover_unit
	say "unit:        $UNIT (user $RUNNER_USER)"
	for item in "$UNIT_DIR/$UNIT.d/$DROPIN" "$UNIT_DIR/$GUARD_UNIT" "$USER_UNIT_DIR/$DOCKER_UNIT" "$CONF_DIR/guard.conf" \
		"$LIBEXEC/guard.sh" "$LIBEXEC/job-completed.sh" "$LIBEXEC/stop-leftovers.sh"; do
		if [ -e "$(p "$item")" ]; then say "installed:   $item"; else say "MISSING:     $item"; fi
	done
	if mock; then
		for item in semgrep trivy; do
			if [ -e "$(p "/home/$RUNNER_USER/.local/bin/$item")" ]; then say "tool:        $item present"; else say "tool:        $item not installed"; fi
		done
		return 0
	fi
	RUNNER_HOME="$(getent passwd "$RUNNER_USER" | cut -d: -f6)"
	RUNNER_UID="$(id -u "$RUNNER_USER")"
	say "runner:      $(systemctl is-active "$UNIT" 2> /dev/null || true), $(systemctl is-enabled "$UNIT" 2> /dev/null || true)"
	say "guard unit:  $(systemctl is-active "$GUARD_UNIT" 2> /dev/null || true), $(systemctl is-enabled "$GUARD_UNIT" 2> /dev/null || true)"
	if "$LIBEXEC/guard.sh" check 2> /dev/null; then :; else say 'egress guard: NOT LOADED'; fi
	say "groups:      $(id -nG "$RUNNER_USER")"
	if user_in_group "$RUNNER_USER" "$DOCKER_GROUP"; then say "WARNING:     $RUNNER_USER is still in the group $DOCKER_GROUP"; fi
	say "linger:      $([ -e "/var/lib/systemd/linger/$RUNNER_USER" ] && echo yes || echo no)"
	say "rootless:    $(user_ctl is-active "$DOCKER_UNIT" 2> /dev/null || true); $(docker_info || echo 'docker info: no answer')"
	for item in semgrep trivy; do
		say "tool:        $item $(run_as "$RUNNER_HOME/.local/bin/$item" --version 2> /dev/null | head -n 1 || echo 'not installed')"
	done
}

parse_arguments "$@"
case "$COMMAND" in
install) do_install ;;
rollback) do_rollback ;;
status) do_status ;;
*) die "unknown command '$COMMAND' (install, rollback or status)" ;;
esac
