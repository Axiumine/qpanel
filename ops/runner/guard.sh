#!/usr/bin/env bash
# qpanel-runner-managed (the installer replaces only files that carry this marker, ADR-051)
#
# guard.sh — the egress guard of the hardened qPanel CI runner: the nft table `inet qpanel_runner_guard`, keyed on the uid of
# the runner user (`meta skuid`). Installed by install.sh as /usr/local/libexec/qpanel-runner/guard.sh and loaded by the
# oneshot unit qpanel-runner-guard.service, which the runner unit `Requires=`: no table, no runner.
#
#   guard.sh render      print the nft script (needs neither root nor nft)
#   guard.sh deny-list   the networks the guard blocks that do not change (static ranges and LAN_CIDRS), one per line
#   guard.sh allow-addrs the addresses of ALLOW_LAN_ENDPOINTS, one per line (install.sh copies them into IPAddressAllow=)
#   guard.sh verify      render it and let `nft -c` check it, changing nothing
#   guard.sh up          load it, replacing the table when it is already loaded
#   guard.sh down        remove the table
#   guard.sh check       exit 0 only when the table is loaded; print what it blocks (also: --check)
#   guard.sh preflight   `check`, and the runner user is in no group that is root on the host (ExecStartPre of the runner)
#
# Why the uid: a job runs as the runner user, and so does everything it starts, the rootless Docker daemon and its
# slirp4netns included: a container's traffic leaves the host through a socket of that user. Rules on the uid therefore cover
# the job, its containers and anything it forks. The subuid range of the user is covered too (a process that got into a user
# namespace with a mapped range would keep that uid on the host's network).
#
# What the runner user may reach, in the order the rules read:
#   1. replies on connections that are already open;
#   2. the DNS resolver(s) of the host, port 53 only (whatever range they are in);
#   3. on the host's own addresses (loopback included): the ports of ALLOW_HOST_PORTS, then nothing on the ports of
#      HOST_SERVICE_PORTS (PostgreSQL, Redis, Aximem, Axiworker, ...), then the TCP ports of DOCKER_PORTS (what the runner's own
#      rootless Docker publishes: a service container's random port), then nothing at all;
#   4. the TCP endpoints of ALLOW_LAN_ENDPOINTS, each one address and one port, and nothing else of that address (an address of the
#      host itself never gets here: rule 3 refuses it first);
#   5. nothing in a private, link-local, shared, reserved or multicast range, in a LAN_CIDRS range, or in a network the host is
#      attached to;
#   6. everything else: the Internet.
# A refused connection ends at once with "No route to host" (ICMP administratively prohibited), which tells it from a service
# that is merely not there ("Connection refused"). ops/runner/prove-isolation.sh relies on that difference.
#
# Settings: NAME=value lines of /etc/qpanel-runner/guard.conf, read here and never sourced (a list is separated by spaces):
#   TABLE               must be qpanel_runner_guard: the guard never touches a table that is not its own
#   RUNNER_USER         the user the runner runs as
#   LAN_CIDRS           IPv4 and IPv6 networks of the owner's LAN, given to install.sh with --lan-cidr (never in the repository)
#   DNS_ADDRS           the resolvers of the host
#   HOST_SERVICE_PORTS  ports, or ranges of ports (`6379-6381`), that are never reachable on the host's own addresses
#   ALLOW_HOST_PORTS    ports of the host a job may reach after all (--allow-host-port); default none
#   ALLOW_LAN_ENDPOINTS TCP endpoints of the LAN a job may reach after all (--allow-lan-endpoint): `ipv4:port` or `[ipv6]:port`,
#                       one port each, never a range and never an address of the host itself (that is ALLOW_HOST_PORTS); default
#                       none. Like LAN_CIDRS they are the owner's addresses and never live in the repository
#   DOCKER_PORTS        the range the rootless Docker publishes from (the kernel's ephemeral range)
# For the tests: QPANEL_GUARD_CONF (another file), QPANEL_GUARD_UID (the uid, instead of looking the user up),
# QPANEL_GUARD_SUBUID_FILE, QPANEL_GUARD_EXTRA_DENY (networks separated by spaces, instead of what `ip route` shows) and
# QPANEL_GUARD_NFT (the nft binary). A unit starts with a clean environment and `sudo` resets it, so none of them is ever
# set by accident.
set -euo pipefail

CONF="${QPANEL_GUARD_CONF:-/etc/qpanel-runner/guard.conf}"
NFT="${QPANEL_GUARD_NFT:-/usr/sbin/nft}"
SUBUID_FILE="${QPANEL_GUARD_SUBUID_FILE:-/etc/subuid}"
TABLE=qpanel_runner_guard

# Never routable on the Internet, or not meant to be reached from a job. 224.0.0.0/3 is multicast and the reserved class E.
# Loopback and the host's own addresses are the `fib daddr type local` rules.
STATIC4='0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.168.0.0/16 198.18.0.0/15 224.0.0.0/3'
STATIC6='fc00::/7 fe80::/10 ff00::/8'

# Groups that are root on the host, one way or another.
PRIVILEGED_GROUPS='docker sudo wheel root adm disk lxd libvirt'

die() {
	echo "guard.sh: $*" >&2
	exit 1
}

# The value of NAME in the settings file: the last `NAME=value` line. The characters allowed hold no shell and no nft syntax
# (the brackets only write an IPv6 endpoint): the file is root's, but a typo must not become a rule.
conf_value() {
	local name="$1" default="${2-}" line value
	value="$default"
	if [ -r "$CONF" ]; then
		while IFS= read -r line || [ -n "$line" ]; do
			case "$line" in
			"$name="*) value="${line#"$name"=}" ;;
			*) ;;
			esac
		done < "$CONF"
	fi
	case "$value" in
	*[!A-Za-z0-9._:/\ \[\]-]*) die "$CONF: $name has a character that is not allowed" ;;
	*) ;;
	esac
	printf '%s' "$value"
}

ipv4_ok() {
	[[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
	local octet
	for octet in "${BASH_REMATCH[@]:1}"; do
		[ "$octet" -le 255 ] || return 1
	done
}

# An IPv6 address or network, by shape only: hex digits and colons, at least two colons. `nft -c` is the real parser.
ipv6_ok() {
	local address="${1%/*}" bits=128
	[ "$address" = "$1" ] || bits="${1#*/}"
	[[ "$address" =~ ^[0-9A-Fa-f:]{2,39}$ ]] || return 1
	[[ "$address" == *:*:* ]] || return 1
	[[ "$address" != *:::* ]] || return 1
	[[ "$bits" =~ ^[0-9]{1,3}$ ]] && [ "$bits" -le 128 ]
}

cidr4_ok() {
	local address="${1%/*}" bits="${1#*/}"
	[ "$address" != "$1" ] || return 1
	ipv4_ok "$address" || return 1
	[[ "$bits" =~ ^[0-9]{1,2}$ ]] && [ "$bits" -le 32 ]
}

cidr6_ok() {
	[[ "$1" == */* ]] && ipv6_ok "$1"
}

# parse_endpoint SPEC: one `ipv4:port` or `[ipv6]:port` of ALLOW_LAN_ENDPOINTS. Sets ENDPOINT_FAMILY (4 or 6), ENDPOINT_ADDR and
# ENDPOINT_PORT, or dies. The address must be a unicast address that is not loopback: the host's own services are not a LAN
# endpoint (ALLOW_HOST_PORTS), and nft would drop a multicast one anyway, which would hide a typo. Leading zeros are refused
# (an octal reading is a reading nobody meant).
parse_endpoint() {
	local spec="$1" address port first
	case "$spec" in
	\[*\]:*)
		address="${spec#\[}"
		address="${address%%\]*}"
		port="${spec##*\]:}"
		ipv6_ok "$address" && [[ "$address" != */* ]] || die "$CONF: ALLOW_LAN_ENDPOINTS: not an IPv6 address: $spec"
		case "${address,,}" in
		:: | ::1 | ff*) die "$CONF: ALLOW_LAN_ENDPOINTS: $spec is not a unicast LAN address (a service of this host is ALLOW_HOST_PORTS)" ;;
		*) ;;
		esac
		ENDPOINT_FAMILY=6
		;;
	*:*:*) die "$CONF: ALLOW_LAN_ENDPOINTS: an IPv6 endpoint is written [ADDRESS]:PORT: $spec" ;;
	*:*)
		address="${spec%%:*}"
		port="${spec##*:}"
		ipv4_ok "$address" && [[ ! "$address" =~ (^|\.)0[0-9] ]] || die "$CONF: ALLOW_LAN_ENDPOINTS: not an IPv4 address: $spec"
		first="${address%%.*}"
		if [ "$first" -eq 0 ] || [ "$first" -eq 127 ] || [ "$first" -ge 224 ]; then
			die "$CONF: ALLOW_LAN_ENDPOINTS: $spec is not a unicast LAN address (a service of this host is ALLOW_HOST_PORTS)"
		fi
		ENDPOINT_FAMILY=4
		;;
	*) die "$CONF: ALLOW_LAN_ENDPOINTS: not an endpoint (IPV4:PORT or [IPV6]:PORT): $spec" ;;
	esac
	[[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] || die "$CONF: ALLOW_LAN_ENDPOINTS: not one TCP port (1-65535, no range): $spec"
	ENDPOINT_ADDR="$address"
	ENDPOINT_PORT="$port"
}

# Fills the arrays ENDPOINTS4 and ENDPOINTS6 (each item `address port`) and ENDPOINT_SPECS (each endpoint as it is written) from
# ALLOW_LAN_ENDPOINTS. The value is read on its own line: a `die` in a process substitution would not stop the script, and a
# setting with a bad character must not read as empty.
collect_endpoints() {
	local raw item
	ENDPOINTS4=() ENDPOINTS6=() ENDPOINT_SPECS=()
	raw="$(conf_value ALLOW_LAN_ENDPOINTS)"
	while IFS= read -r item; do
		[ -n "$item" ] || continue
		parse_endpoint "$item"
		ENDPOINT_SPECS+=("$item")
		if [ "$ENDPOINT_FAMILY" -eq 4 ]; then ENDPOINTS4+=("$ENDPOINT_ADDR $ENDPOINT_PORT"); else ENDPOINTS6+=("$ENDPOINT_ADDR $ENDPOINT_PORT"); fi
	done < <(split_words "$raw")
}

# A port, or a range of ports: 5432, 6379-6381.
port_item_ok() {
	local first="${1%-*}" last="${1#*-}"
	[[ "$first" =~ ^[0-9]{1,5}$ ]] && [[ "$last" =~ ^[0-9]{1,5}$ ]] || return 1
	[ "$first" -ge 1 ] && [ "$last" -le 65535 ] && [ "$first" -le "$last" ]
}

join_elements() {
	local first=1 item
	for item in "$@"; do
		if [ "$first" -eq 1 ]; then first=0; else printf ', '; fi
		printf '%s' "$item"
	done
}

split_words() {
	# shellcheck disable=SC2206 # splitting on blanks is the point: the values were checked above
	local -a words=($1)
	printf '%s\n' "${words[@]+"${words[@]}"}"
}

runner_uid() {
	local user="$1"
	if [ -n "${QPANEL_GUARD_UID:-}" ]; then
		printf '%s' "$QPANEL_GUARD_UID"
		return
	fi
	id -u -- "$user" 2> /dev/null || die "the user $user does not exist"
}

# The uids of the runner user: its own, and its range of /etc/subuid, as nft elements.
uid_elements() {
	local user="$1" uid="$2" name first count
	printf '%s' "$uid"
	if [ -r "$SUBUID_FILE" ]; then
		while IFS=: read -r name first count; do
			[ "$name" = "$user" ] || continue
			[[ "$first" =~ ^[0-9]+$ ]] && [[ "$count" =~ ^[0-9]+$ ]] && [ "$count" -ge 1 ] || continue
			printf ', %s-%s' "$first" "$((first + count - 1))"
		done < "$SUBUID_FILE"
	fi
}

# The networks this host is attached to (a LAN, the Docker bridges): a job must reach none of them, whatever their addresses.
attached_networks() {
	if [ -n "${QPANEL_GUARD_EXTRA_DENY+set}" ]; then
		split_words "$QPANEL_GUARD_EXTRA_DENY"
		return
	fi
	command -v ip > /dev/null 2>&1 || return 0
	local prefix
	{
		ip -4 route show scope link 2> /dev/null || true
		ip -6 route show 2> /dev/null || true
	} | while read -r prefix _; do
		case "$prefix" in
		default | fe80::/*) ;;
		*/*) printf '%s\n' "$prefix" ;;
		*) ;;
		esac
	done
}

# Fills the arrays DENY4, DENY6, DNS4, DNS6 from the settings.
collect_networks() {
	local item
	DENY4=() DENY6=() DNS4=() DNS6=()
	# shellcheck disable=SC2086 # STATIC4 and STATIC6 are lists
	for item in $STATIC4; do DENY4+=("$item"); done
	# shellcheck disable=SC2086
	for item in $STATIC6; do DENY6+=("$item"); done
	while IFS= read -r item; do
		[ -n "$item" ] || continue
		if cidr4_ok "$item"; then DENY4+=("$item"); elif cidr6_ok "$item"; then DENY6+=("$item"); else die "$CONF: LAN_CIDRS: not a network: $item"; fi
	done < <(split_words "$(conf_value LAN_CIDRS)")
	while IFS= read -r item; do
		[ -n "$item" ] || continue
		if cidr4_ok "$item"; then DENY4+=("$item"); elif cidr6_ok "$item"; then DENY6+=("$item"); else die "not an IP network: $item"; fi
	done < <(attached_networks)
	while IFS= read -r item; do
		[ -n "$item" ] || continue
		if ipv4_ok "$item"; then DNS4+=("$item"); elif ipv6_ok "$item" && [[ "$item" != */* ]]; then DNS6+=("$item"); else die "$CONF: DNS_ADDRS: not an address: $item"; fi
	done < <(split_words "$(conf_value DNS_ADDRS)")
}

# Ports from a settings name, checked: one `a, b-c` list for nft, empty when the setting is.
port_list() {
	local name="$1" default="${2-}" raw item list=()
	# On its own line, and with the `exit`: a `die` inside the process substitution below would not stop the script, and port_list
	# runs in a command substitution, where `set -e` does not reach. A setting with a character that is not allowed would read as an
	# empty list (HOST_SERVICE_PORTS would then block nothing).
	raw="$(conf_value "$name" "$default")" || exit 1
	while IFS= read -r item; do
		[ -n "$item" ] || continue
		port_item_ok "$item" || die "$CONF: $name: not a port or a range of ports: $item"
		list+=("$item")
	done < <(split_words "$raw")
	[ "${#list[@]}" -eq 0 ] || join_elements "${list[@]}"
}

# set_text NAME TYPE ELEMENT...: a named interval set; no `elements` line when it is empty (nft refuses an empty one).
set_text() {
	local name="$1" type="$2"
	shift 2
	printf '\tset %s {\n\t\ttype %s\n\t\tflags interval\n\t\tauto-merge\n' "$name" "$type"
	if [ "$#" -gt 0 ]; then printf '\t\telements = { %s }\n' "$(join_elements "$@")"; fi
	printf '\t}\n'
}

# reject_rules MATCH COMMENT: the same refusal for IPv4 and for IPv6.
reject_rules() {
	printf '\t\t%s meta nfproto ipv4 counter reject with icmp type admin-prohibited comment "%s"\n' "$1" "$2"
	printf '\t\t%s meta nfproto ipv6 counter reject with icmpv6 type admin-prohibited comment "%s"\n' "$1" "$2"
}

render() {
	local table user uid uids host_ports allow_ports docker_ports item address port
	table="$(conf_value TABLE "$TABLE")"
	[ "$table" = "$TABLE" ] || die "$CONF: TABLE is '$table': this guard owns the table $TABLE and touches no other"
	user="$(conf_value RUNNER_USER runner)"
	[[ "$user" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "$CONF: RUNNER_USER is not a user name"
	uid="$(runner_uid "$user")"
	[[ "$uid" =~ ^[0-9]+$ ]] && [ "$uid" -gt 0 ] || die "the runner uid must be a positive number, got '$uid'"
	uids="$(uid_elements "$user" "$uid")"
	host_ports="$(port_list HOST_SERVICE_PORTS)"
	allow_ports="$(port_list ALLOW_HOST_PORTS)"
	docker_ports="$(port_list DOCKER_PORTS)"
	collect_networks
	collect_endpoints
	[ "${#DNS4[@]}" -gt 0 ] || [ "${#DNS6[@]}" -gt 0 ] || die "$CONF: DNS_ADDRS names no resolver: a job could not resolve a name"
	[ -n "$(conf_value LAN_CIDRS)" ] || die "$CONF: LAN_CIDRS is empty: the guard needs the owner's LAN ranges"

	printf 'table inet %s {}\n' "$table"
	printf 'delete table inet %s\n' "$table"
	printf 'table inet %s {\n' "$table"
	set_text deny4 ipv4_addr "${DENY4[@]}"
	set_text deny6 ipv6_addr "${DENY6[@]}"
	set_text dns4 ipv4_addr "${DNS4[@]+"${DNS4[@]}"}"
	set_text dns6 ipv6_addr "${DNS6[@]+"${DNS6[@]}"}"
	# Only a packet that carries the runner's uid enters the rules; every other one falls to the chain's `accept`. That includes the
	# packets of the kernel itself (neighbour discovery, echo replies, resets), which have no owner. A first rule that read "whoever is
	# not the runner: accept" never matched an ownerless packet, which then met "multicast: drop" and "LAN: reject": the machine lost
	# IPv6 neighbour discovery and with it every IPv6 address of the LAN (2026-12-17).
	printf '\tchain output {\n'
	printf '\t\ttype filter hook output priority 0; policy accept;\n'
	printf '\t\tmeta skuid { %s } jump runner_egress comment "only the runner is held to the rules of runner_egress"\n' "$uids"
	printf '\t}\n'
	printf '\tchain runner_egress {\n'
	printf '\t\tct state established,related accept comment "replies on open connections"\n'
	printf '\t\tip daddr @dns4 meta l4proto { tcp, udp } th dport 53 counter accept comment "DNS"\n'
	printf '\t\tip6 daddr @dns6 meta l4proto { tcp, udp } th dport 53 counter accept comment "DNS"\n'
	if [ -n "$allow_ports" ]; then
		printf '\t\tfib daddr type local meta l4proto { tcp, udp } th dport { %s } counter accept comment "host ports allowed on purpose"\n' "$allow_ports"
	fi
	if [ -n "$host_ports" ]; then
		reject_rules "fib daddr type local meta l4proto { tcp, udp } th dport { $host_ports }" "services of this host"
	fi
	if [ -n "$docker_ports" ]; then
		printf '\t\tfib daddr type local meta l4proto tcp th dport { %s } counter accept comment "ports published by the rootless Docker of the runner"\n' "$docker_ports"
	fi
	reject_rules "fib daddr type local" "this host and its loopback"
	printf '\t\tfib daddr type { broadcast, multicast, anycast } counter drop comment "broadcast and multicast"\n'
	# Before the LAN is refused, after this host is: one address, one TCP port, whatever range the address is in.
	for item in "${ENDPOINTS4[@]+"${ENDPOINTS4[@]}"}"; do
		read -r address port <<< "$item"
		printf '\t\tip daddr %s tcp dport %s counter accept comment "LAN endpoint allowed on purpose"\n' "$address" "$port"
	done
	for item in "${ENDPOINTS6[@]+"${ENDPOINTS6[@]}"}"; do
		read -r address port <<< "$item"
		printf '\t\tip6 daddr %s tcp dport %s counter accept comment "LAN endpoint allowed on purpose"\n' "$address" "$port"
	done
	printf '\t\tip daddr @deny4 meta nfproto ipv4 counter reject with icmp type admin-prohibited comment "LAN, private, link-local, reserved"\n'
	printf '\t\tip6 daddr @deny6 meta nfproto ipv6 counter reject with icmpv6 type admin-prohibited comment "LAN, private, link-local"\n'
	printf '\t\tcounter accept comment "the Internet"\n'
	printf '\t}\n}\n'
}

# What the guard blocks, for a person to read: `check` prints it, the README quotes it.
describe() {
	local user uid item
	user="$(conf_value RUNNER_USER runner)"
	uid="$(runner_uid "$user")"
	collect_networks
	printf 'egress guard of %s (uid %s, with its subuid range), table inet %s\n' "$user" "$uid" "$TABLE"
	printf '  blocked, networks:   %s\n' "$(join_elements "${DENY4[@]}" "${DENY6[@]}")"
	printf '  blocked, this host:  every address of it, except the ports below\n'
	printf '  blocked, ports:      %s (on the host'"'"'s own addresses, whatever the range)\n' "$(port_list HOST_SERVICE_PORTS)"
	printf '  open, host ports:    %s (the runner'"'"'s rootless Docker, TCP)\n' "$(port_list DOCKER_PORTS)"
	item="$(port_list ALLOW_HOST_PORTS)"
	printf '  open, on purpose:    %s\n' "${item:-none}"
	collect_endpoints
	item="$(join_elements "${ENDPOINT_SPECS[@]+"${ENDPOINT_SPECS[@]}"}")"
	printf '  open, LAN endpoints: %s (TCP, that port of that address only)\n' "${item:-none}"
	printf '  open, DNS:           %s (port 53)\n' "$(join_elements "${DNS4[@]+"${DNS4[@]}"}" "${DNS6[@]+"${DNS6[@]}"}")"
	printf '  open:                the rest of the Internet\n'
}

# The networks that never change: the static ranges and the LAN_CIDRS (not what `ip route` shows, which does). install.sh
# copies them into IPAddressDeny= of the runner's drop-in, so that the two layers cannot drift apart.
deny_list() {
	local saved="${QPANEL_GUARD_EXTRA_DENY-unset}"
	QPANEL_GUARD_EXTRA_DENY=''
	collect_networks
	if [ "$saved" = unset ]; then unset QPANEL_GUARD_EXTRA_DENY; else QPANEL_GUARD_EXTRA_DENY="$saved"; fi
	printf '%s\n' "${DENY4[@]}" "${DENY6[@]}"
}

# The addresses of ALLOW_LAN_ENDPOINTS, one per line: install.sh puts them in IPAddressAllow= of the runner's drop-in, which beats
# its IPAddressDeny= (an address, not a port: the port is the table's job).
allow_addrs() {
	local item address port
	collect_endpoints
	for item in "${ENDPOINTS4[@]+"${ENDPOINTS4[@]}"}" "${ENDPOINTS6[@]+"${ENDPOINTS6[@]}"}"; do
		read -r address port <<< "$item"
		printf '%s\n' "$address"
	done | awk '!seen[$0]++'
}

table_loaded() {
	local listing
	# Not `nft … | grep -q`: grep leaves at its first match, nft gets SIGPIPE, and `pipefail` calls that a failure.
	listing="$("$NFT" list chain inet "$TABLE" output 2> /dev/null)" || return 1
	[[ "$listing" == *'hook output'* ]]
}

# The runner user must be in no group that is root on the host: the guard keeps a job off the LAN, not off the Docker socket.
check_groups() {
	local user groups group
	user="$(conf_value RUNNER_USER runner)"
	groups="$(id -nG -- "$user" 2> /dev/null)" || die "the user $user does not exist"
	for group in $PRIVILEGED_GROUPS; do
		case " $groups " in
		*" $group "*) die "the user $user is in the group $group, which is root on this host: take it out (gpasswd -d $user $group), the runner does not start with it" ;;
		*) ;;
		esac
	done
}

case "${1:-}" in
render)
	render
	;;
deny-list)
	deny_list
	;;
allow-addrs)
	allow_addrs
	;;
verify)
	render | "$NFT" -c -f -
	;;
up)
	render > /dev/null # a bad setting must fail before the old table is touched
	render | "$NFT" -c -f -
	render | "$NFT" -f -
	;;
down)
	"$NFT" delete table inet "$TABLE" 2> /dev/null || true
	;;
check | --check)
	table_loaded || die "the table inet $TABLE is not loaded: the runner would have no egress guard"
	describe
	;;
preflight)
	table_loaded || die "the table inet $TABLE is not loaded: the runner would have no egress guard"
	check_groups
	;;
*)
	die "usage: guard.sh render|deny-list|allow-addrs|verify|up|down|check|preflight"
	;;
esac
