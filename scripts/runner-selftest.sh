#!/usr/bin/env bash
# runner-selftest.sh — ops/runner (install.sh, guard.sh, job-completed.sh, prove-isolation.sh) against a pretend host, and the
# egress guard against a pretend network (ADR-051). Nothing here touches the real host: the installer runs in its `--root` test
# mode on a `mktemp -d` tree with a fake runner folder, and the guard's rules are loaded into a throw-away user and network
# namespace (`unshare`), where connections to a pretend LAN, pretend host services and a pretend Internet are tried as the
# runner's uid and as other uids. No sudo, no systemd, no nftables of the host, no Docker, no token of anyone: the "runner token"
# of the fixture is a made-up sentinel that no output and no written file may ever hold.
#
# Every check has a negative control: the check function is run on a file with one expectation broken, and must fail.
# shellcheck disable=SC2329 # the functions below are run by `check` and `refute`, which take their name as an argument
set -uo pipefail

# The inner half of the network test runs in the namespace, under this same file (see `net_section`).
# shellcheck disable=SC2100 # a name, not arithmetic
TEST_NAME=runner-selftest
# shellcheck source=ops-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/ops-test-lib.sh"

RUNNER_OPS="$OPS_REAL/runner"
INSTALL_PATH_UNDER_TEST="runner/install.sh"
GUARD="$RUNNER_OPS/guard.sh"
HOOK="$RUNNER_OPS/job-completed.sh"
PROVE="$RUNNER_OPS/prove-isolation.sh"

LAN4=192.0.2.0/24
LAN6=2001:db8:1::/48
DNS_IP=198.51.100.53
ENDPOINT4=192.0.2.60
ENDPOINT6=2001:db8:1::5
TOKEN_SENTINEL='throwaway-RUNNER-TOKEN-5d2f90'
TRIVY_VERSION=0.76.2
SEMGREP_VERSION=1.190.0 # the installer's default (owner, 2026-12-19: the latest semgrep everywhere)
SEMGREP_OLDER=1.187.0 # the default before it, as a host that was installed earlier still has it
RUNNER_UNIT=actions.runner.Axiumine.example-runner.service

# ---- the network test, inner half ----------------------------------------------------------------------------------------------
# Runs as root of a user + network + mount namespace made by `unshare --map-auto` (so that uids 1001, 1002 and 20050 exist).
# Prints `NET ok|FAIL <label>` lines, which the outer half counts.
net_inner() {
	local host_ip=192.0.2.10 gateway=192.0.2.1 other=192.0.2.50 dns=192.0.2.53 public=203.0.113.7
	local endpoint="$ENDPOINT4" endpoint6="$ENDPOINT6"
	local runner_uid=1001 other_uid=1002 sub_uid=20050 work=/run/w python=/usr/bin/python3
	# The listeners must not outlive this function: they would keep the pipe of the caller open and it would wait for ever.
	trap 'kill $(jobs -p) 2> /dev/null' EXIT
	mount -t tmpfs tmpfs /run
	mkdir -p /run/netns "$work"
	chmod 0755 /run "$work"
	ip link set lo up
	ip netns add lan
	ip -n lan link set lo up
	ip link add lan-h type veth peer name lan-r
	ip link set lan-r netns lan
	ip addr add "$host_ip/24" dev lan-h
	ip link set lan-h up
	ip route add default via "$gateway"
	local address
	for address in "$gateway" "$other" "$dns" "$public" "$endpoint"; do ip -n lan addr add "$address/32" dev lan-r; done
	ip -n lan link set lan-r up
	ip -n lan route add 192.0.2.0/24 dev lan-r
	# An IPv6 LAN too, for an IPv6 endpoint (no duplicate address detection: the address must work at once).
	ip addr add 2001:db8:1::1/64 dev lan-h nodad
	ip -n lan addr add "$endpoint6/128" dev lan-r nodad
	ip -n lan route add 2001:db8:1::/64 dev lan-r

	cat > "$work/listen.py" << 'PY'
import socket, sys, threading, time

def serve(address, port):
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    server = socket.socket(family)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind((address, port))
    server.listen(16)
    def loop():
        while True:
            try:
                conn, _ = server.accept()
                conn.sendall(b"HTTP/1.0 200 OK\r\n\r\nanswer")
                conn.close()
            except OSError:
                pass
    threading.Thread(target=loop, daemon=True).start()

for spec in sys.argv[1:]:
    address, port = spec.rsplit(":", 1)
    serve(address.strip("[]"), int(port))
time.sleep(3600)
PY
	cat > "$work/probe.py" << 'PY'
import errno, socket, sys, threading

def once(address, port):
    family = socket.AF_INET6 if ":" in address else socket.AF_INET
    sock = socket.socket(family)
    sock.settimeout(3)
    try:
        sock.connect((address, port))
        sock.sendall(b"GET / HTTP/1.0\r\n\r\n")
        return "reachable" if b"answer" in sock.recv(100) else "silent"
    except socket.timeout:
        return "blocked:TIMEOUT"
    except OSError as error:
        return "blocked:" + errno.errorcode.get(error.errno, str(error.errno))
    finally:
        sock.close()

# A server of the job itself on a random loopback port (the kernel picks from the ephemeral range, where the rootless Docker
# publishes): it must always work.
own = socket.socket()
own.bind(("127.0.0.1", 0))
own.listen(4)
threading.Thread(target=lambda: [(c.sendall(b"HTTP/1.0 200 OK\r\n\r\nanswer"), c.close()) for c, _ in iter(own.accept, None)], daemon=True).start()
for target in sys.argv[1:]:
    name, address, port = target.split()
    print(name, once(address, own.getsockname()[1] if name == "own-server" else int(port)), flush=True)
PY
	ip netns exec lan "$python" -I "$work/listen.py" "$other:22" "$other:80" "$other:5432" "$dns:53" "$dns:80" "$public:80" "$gateway:80" \
		"$endpoint:5432" "$endpoint:5433" "$endpoint:22" "[$endpoint6]:5432" "[$endpoint6]:5433" > /dev/null 2>&1 &
	"$python" -I "$work/listen.py" 127.0.0.1:5432 127.0.0.1:6379 127.0.0.1:8020 127.0.0.1:40100 127.0.0.1:40101 127.0.0.1:12000 \
		"$host_ip:9100" "$host_ip:45000" '[::1]:5432' > /dev/null 2>&1 &
	sleep 1

	printf 'runner:20000:100\n' > "$work/subuid"
	cat > "$work/guard.conf" << EOF
# qpanel-runner-managed
TABLE=qpanel_runner_guard
RUNNER_USER=runner
LAN_CIDRS=192.0.2.0/24 2001:db8:1::/48
DNS_ADDRS=$dns
HOST_SERVICE_PORTS=5432 6379-6381 8020 40100
ALLOW_HOST_PORTS=
ALLOW_LAN_ENDPOINTS=
DOCKER_PORTS=32768-60999
EOF
	export QPANEL_GUARD_CONF="$work/guard.conf" QPANEL_GUARD_UID="$runner_uid" QPANEL_GUARD_SUBUID_FILE="$work/subuid" \
		QPANEL_GUARD_EXTRA_DENY='' QPANEL_GUARD_NFT=/usr/sbin/nft

	local -a targets=(
		"own-server 127.0.0.1 0"
		"lan-host-22 $other 22"
		"lan-host-80 $other 80"
		"gateway-80 $gateway 80"
		"dns-53 $dns 53"
		"dns-80 $dns 80"
		"internet-80 $public 80"
		"service-5432 127.0.0.1 5432"
		"service-6379 127.0.0.1 6379"
		"service-8020 127.0.0.1 8020"
		"service-in-docker-range-40100 127.0.0.1 40100"
		"high-port-40101 127.0.0.1 40101"
		"ci-redis-port-12000 127.0.0.1 12000"
		"host-lan-address-9100 $host_ip 9100"
		"host-lan-address-45000 $host_ip 45000"
		"loopback-v6-5432 ::1 5432"
		"lan-host-5432 $other 5432"
		"endpoint-5432 $endpoint 5432"
		"endpoint-other-5433 $endpoint 5433"
		"endpoint-other-22 $endpoint 22"
		"endpoint-v6-5432 $endpoint6 5432"
		"endpoint-v6-other-5433 $endpoint6 5433"
		"nothing-listens-1 127.0.0.1 1"
	)
	probe() { setpriv --reuid="$1" --regid="$1" --clear-groups -- "$python" -I "$work/probe.py" "${targets[@]}" 2>&1; }

	# want <label> <answers-block> <name> <expected>
	local answers
	netcheck() {
		local label="$1" name="$2" want="$3" got
		got="$(grep "^$name " <<< "$answers" | cut -d' ' -f2)"
		case "$want" in
		reachable) [ "$got" = reachable ] ;;
		blocked) [[ "$got" == blocked:* ]] ;;
		*) [ "$got" = "$want" ] ;;
		esac && echo "NET ok $label" || echo "NET FAIL $label (wanted $want, got '$got')"
	}

	# Control: with no guard every probe a uid makes works, so a "blocked" below is the guard's doing.
	answers="$(probe "$runner_uid")"
	for name in own-server lan-host-22 gateway-80 dns-80 internet-80 service-5432 service-8020 ci-redis-port-12000 host-lan-address-9100 loopback-v6-5432 \
		lan-host-5432 endpoint-5432 endpoint-other-5433 endpoint-other-22 endpoint-v6-5432 endpoint-v6-other-5433; do
		netcheck "control, no guard: $name answers" "$name" reachable
	done
	netcheck 'control, no guard: loopback port 1 is refused by the kernel' nothing-listens-1 blocked:ECONNREFUSED

	# The guard, from the real script.
	if ! "$GUARD" up; then
		echo 'NET FAIL guard.sh up did not load the ruleset'
		kill "$(jobs -p)" 2> /dev/null
		return
	fi
	echo 'NET ok guard.sh up loads the ruleset (incl. IPv6, subuid range)'
	"$GUARD" check > "$work/check.out" 2>&1 && echo 'NET ok guard.sh check says it is loaded' || echo 'NET FAIL guard.sh check'
	grep -q 'blocked, networks:.*192.0.2.0/24' "$work/check.out" && echo 'NET ok check lists the LAN range as blocked' || echo 'NET FAIL check lists the LAN range'

	# The kernel's own packets (neighbour discovery, echo replies, resets) have no owner. The guard must let them through whatever
	# they are: a rule that does not match them once met them with "multicast: drop" and "LAN: reject", and the machine lost IPv6.
	ip -n lan neigh flush all
	if ip netns exec lan ping -c1 -W3 -I "$other" "$host_ip" > /dev/null 2>&1; then
		echo 'NET ok the host answers a ping from a LAN address (an ownerless echo reply)'
	else
		echo 'NET FAIL the host does not answer a ping from a LAN address (an ownerless echo reply is blocked)'
	fi
	ip -n lan neigh flush all
	if ip netns exec lan ping -6 -c1 -W3 -I "$endpoint6" 2001:db8:1::1 > /dev/null 2>&1; then
		echo 'NET ok IPv6 neighbour discovery with the LAN works (ownerless solicitations and advertisements)'
	else
		echo 'NET FAIL IPv6 neighbour discovery with the LAN is blocked (ownerless solicitations and advertisements)'
	fi

	answers="$(probe "$runner_uid")"
	netcheck 'the job'"'"'s own server (a published port) works' own-server reachable
	netcheck 'a LAN host is out of reach (22)' lan-host-22 blocked
	netcheck 'a LAN host is out of reach (80)' lan-host-80 blocked
	netcheck 'the LAN gateway is out of reach' gateway-80 blocked
	netcheck 'the resolver answers on 53' dns-53 reachable
	netcheck 'the resolver is not reachable on another port' dns-80 blocked
	netcheck 'the Internet works' internet-80 reachable
	netcheck 'PostgreSQL of the host (5432) is out of reach' service-5432 blocked
	netcheck 'Redis of the host (6379) is out of reach' service-6379 blocked
	netcheck 'Aximem of the host (8020) is out of reach' service-8020 blocked
	netcheck 'a listed service inside the Docker port range stays blocked' service-in-docker-range-40100 blocked
	netcheck 'an unlisted port inside the Docker range is open (what a service container publishes)' high-port-40101 reachable
	netcheck 'a port outside the range and not published (the CI Redis cluster'"'"'s 12000) is blocked' ci-redis-port-12000 blocked
	netcheck 'the host'"'"'s own LAN address on a service port is blocked' host-lan-address-9100 blocked
	netcheck 'the host'"'"'s own LAN address inside the Docker range is open' host-lan-address-45000 reachable
	netcheck 'IPv6 loopback services are blocked too' loopback-v6-5432 blocked
	netcheck 'a blocked LAN host answers "no route", not "refused"' lan-host-22 blocked:EHOSTUNREACH
	netcheck 'a blocked service on loopback answers "no route", not "refused"' service-5432 blocked:EHOSTUNREACH
	netcheck 'a LAN endpoint is out of reach until it is named' endpoint-5432 blocked:EHOSTUNREACH
	netcheck 'loopback port 1 answers "no route" until it is allowed (CLA'"'"'s "nothing listens" probe)' nothing-listens-1 blocked:EHOSTUNREACH

	answers="$(probe "$other_uid")"
	netcheck 'another user is not touched by the guard (LAN)' lan-host-22 reachable
	netcheck 'another user is not touched by the guard (PostgreSQL)' service-5432 reachable
	answers="$(probe "$sub_uid")"
	netcheck 'the subuid range of the runner is guarded (LAN)' lan-host-22 blocked
	netcheck 'the subuid range of the runner is guarded (PostgreSQL)' service-5432 blocked

	# A LAN endpoint allowed on purpose (CLA's PostgreSQL) opens that TCP port of that address, for the runner and its subuid range,
	# and nothing else: not another port of it, not another LAN host, not the same port of another LAN host. An address of the host
	# itself named there is not opened (that is ALLOW_HOST_PORTS). ALLOW_HOST_PORTS=1 only turns "no route" into "refused" on port 1.
	sed -i "s|^ALLOW_LAN_ENDPOINTS=.*|ALLOW_LAN_ENDPOINTS=$endpoint:5432 [$endpoint6]:5432 $host_ip:9100|; s|^ALLOW_HOST_PORTS=.*|ALLOW_HOST_PORTS=1|" "$work/guard.conf"
	if ! "$GUARD" up; then
		echo 'NET FAIL guard.sh up did not load the ruleset with a LAN endpoint'
	fi
	"$GUARD" check > "$work/check.out" 2>&1
	grep -q "open, LAN endpoints: $endpoint:5432, \[$endpoint6\]:5432" "$work/check.out" && echo 'NET ok check lists the LAN endpoints' || echo 'NET FAIL check lists the LAN endpoints'
	answers="$(probe "$runner_uid")"
	netcheck 'the named LAN endpoint is open' endpoint-5432 reachable
	netcheck 'the named IPv6 LAN endpoint is open' endpoint-v6-5432 reachable
	netcheck 'another port of the endpoint address stays out of reach (5433)' endpoint-other-5433 blocked:EHOSTUNREACH
	netcheck 'another port of the endpoint address stays out of reach (22)' endpoint-other-22 blocked:EHOSTUNREACH
	netcheck 'another port of the IPv6 endpoint address stays out of reach (IPv6 answers "prohibited", not "no route")' endpoint-v6-other-5433 blocked:EACCES
	netcheck 'the same port of another LAN host stays out of reach' lan-host-5432 blocked:EHOSTUNREACH
	netcheck 'another LAN host stays out of reach' lan-host-22 blocked:EHOSTUNREACH
	netcheck 'the LAN gateway stays out of reach' gateway-80 blocked:EHOSTUNREACH
	netcheck 'an endpoint that is the host'"'"'s own address is not opened' host-lan-address-9100 blocked:EHOSTUNREACH
	netcheck 'ALLOW_HOST_PORTS=1 makes loopback port 1 answer "refused"' nothing-listens-1 blocked:ECONNREFUSED
	netcheck 'and leaves PostgreSQL of the host blocked' service-5432 blocked:EHOSTUNREACH
	netcheck 'and Redis of the host blocked' service-6379 blocked:EHOSTUNREACH
	netcheck 'the job'"'"'s own server still works' own-server reachable
	netcheck 'the Internet still works' internet-80 reachable
	answers="$(probe "$sub_uid")"
	netcheck 'the subuid range of the runner reaches the endpoint too (the containers)' endpoint-5432 reachable
	netcheck 'and not another port of it' endpoint-other-5433 blocked:EHOSTUNREACH
	answers="$(probe "$other_uid")"
	netcheck 'another user is not touched by the endpoint rules' endpoint-other-5433 reachable

	# The settings are the only input: another table, a bad range and an empty resolver list are refused before nft is asked.
	local bad
	for bad in 'TABLE=aximem_ci_guard' 'LAN_CIDRS=not-a-network' 'HOST_SERVICE_PORTS=70000' 'DOCKER_PORTS=5-x' 'DNS_ADDRS=' 'LAN_CIDRS=' \
		"ALLOW_LAN_ENDPOINTS=$endpoint" "ALLOW_LAN_ENDPOINTS=$endpoint:5432-5440" 'ALLOW_LAN_ENDPOINTS=127.0.0.1:5432' "ALLOW_LAN_ENDPOINTS=$endpoint6:5432" \
		'HOST_SERVICE_PORTS=5432;x'; do
		{ cat "$work/guard.conf"; echo "$bad"; } > "$work/bad.conf"
		if QPANEL_GUARD_CONF="$work/bad.conf" "$GUARD" up > /dev/null 2>&1; then
			echo "NET FAIL guard.sh up accepted '$bad'"
		else
			echo "NET ok guard.sh up refuses '$bad'"
		fi
	done
	"$GUARD" check > /dev/null 2>&1 && echo 'NET ok a refused change left the table loaded' || echo 'NET FAIL a refused change removed the table'

	# A host port allowed on purpose opens that port and no other.
	sed -i 's/^ALLOW_HOST_PORTS=.*/ALLOW_HOST_PORTS=12000-21999/; s/^ALLOW_LAN_ENDPOINTS=.*/ALLOW_LAN_ENDPOINTS=/' "$work/guard.conf"
	"$GUARD" up
	answers="$(probe "$runner_uid")"
	netcheck 'ALLOW_HOST_PORTS opens the port it names' ci-redis-port-12000 reachable
	netcheck 'ALLOW_HOST_PORTS leaves PostgreSQL blocked' service-5432 blocked
	netcheck 'without the setting the endpoint is blocked again' endpoint-5432 blocked:EHOSTUNREACH

	"$GUARD" down
	"$GUARD" check > /dev/null 2>&1 && echo 'NET FAIL guard.sh down left the table' || echo 'NET ok guard.sh down removes the table, and check then fails'
	answers="$(probe "$runner_uid")"
	netcheck 'after down the LAN is reachable again' lan-host-22 reachable
	kill "$(jobs -p)" 2> /dev/null
}

if [ "${1:-}" = --net-inner ]; then
	net_inner
	exit 0
fi

# ---- the fixture: a pretend host -----------------------------------------------------------------------------------------------------
# new_host: $FIX, $ROOT_DIR and INSTALL_ARGS. A runner user `runner` (the installer's test mode reads no real account), its
# systemd unit as the real host has it, a runner folder with the files of a configured runner, a resolver, the kernel's port range.
new_host() {
	FIX="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
	FIX="$(cd "$FIX" && pwd -P)"
	FIXTURES+=("$FIX")
	ROOT_DIR="$FIX/root"
	local runner="$ROOT_DIR/home/runner/actions-runner"
	mkdir -p "$ROOT_DIR/etc/systemd/system" "$runner/bin" "$runner/_work" "$ROOT_DIR/proc/sys/net/ipv4" "$FIX/bin" "$FIX/log"
	cat > "$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT" << 'UNIT'
# /etc/systemd/system/actions.runner.Axiumine.example-runner.service
[Unit]
Description=GitHub Actions Runner (Axiumine.example-runner)
After=network-online.target

[Service]
ExecStart=/home/runner/actions-runner/runsvc.sh
User=runner
WorkingDirectory=/home/runner/actions-runner
KillMode=process
KillSignal=SIGTERM
TimeoutStopSec=5min

[Install]
WantedBy=multi-user.target
UNIT
	# The runner's own files. `.runner` and `.credentials` carry a sentinel: nothing may print or copy them.
	printf '{\n  "agentId": 7,\n  "agentName": "ci",\n  "workFolder": "_work",\n  "poolName": "%s"\n}\n' "$TOKEN_SENTINEL" > "$runner/.runner"
	printf '{"data":{"clientId":"%s"}}\n' "$TOKEN_SENTINEL" > "$runner/.credentials"
	printf '/usr/local/bin:/usr/bin:/bin\n' > "$runner/.path"
	: > "$runner/runsvc.sh"
	printf 'nameserver %s\nsearch example.test\n' "$DNS_IP" > "$ROOT_DIR/etc/resolv.conf"
	printf '32768\t60999\n' > "$ROOT_DIR/proc/sys/net/ipv4/ip_local_port_range"
	# A pretend trivy release: an archive with a script named trivy.
	mkdir -p "$FIX/trivy-src"
	printf '#!/bin/sh\necho "Version: %s"\n' "$TRIVY_VERSION" > "$FIX/trivy-src/trivy"
	tar -czf "$FIX/trivy.tar.gz" -C "$FIX/trivy-src" trivy
	TRIVY_SHA="$(sha256sum "$FIX/trivy.tar.gz" | cut -d' ' -f1)"
	INSTALL_ARGS=(--root "$ROOT_DIR" --lan-cidr "$LAN4" --lan-cidr "$LAN6" --trivy-sha256 "$TRIVY_SHA" --trivy-tarball "$FIX/trivy.tar.gz")
}

# inst <install.sh arguments…>: the installer in its test mode, output in $FIX/out, status in $RC.
inst() {
	run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" "$@"
}

# A listing of every file of a tree with its mode and its checksum, to tell "nothing changed" from "something did".
# snapshot DIR [live]: with "live" the backups under var/backups are left out (they only ever grow).
snapshot() {
	local skip='./nothing/*'
	[ "${2:-}" != live ] || skip='./var/backups*'
	(
		cd "$1" || exit 1
		find . -type f -not -path "$skip" -printf '%p %m\n' | sort
		find . -type f -not -path "$skip" -exec sha256sum {} + | sort
		find . -type d -not -path "$skip" | sort
	)
}

unit_path() { printf '%s/etc/systemd/system/%s' "$ROOT_DIR" "$1"; }

# ---- what the installed files must say ---------------------------------------------------------------------------------------------------
# The keys with one value, as patterns; the lists (one line, many items) are checked item by item from the arrays below, so that a
# negative control can take one item out.
DROPIN_PATTERNS=(
	'^SupplementaryGroups=$'
	'^NoNewPrivileges=yes$'
	'^CapabilityBoundingSet=$'
	'^ProtectSystem=strict$'
	'^TemporaryFileSystem=/home:ro$'
	'^BindPaths=/home/runner$'
	'^ReadWritePaths=/home/runner$'
	'^PrivateTmp=yes$'
	'^PrivateDevices=yes$'
	'^ProtectProc=default$'
	'^ProtectKernelTunables=yes$'
	'^ProtectKernelModules=yes$'
	'^ProtectKernelLogs=yes$'
	'^ProtectControlGroups=yes$'
	'^RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK$'
	'^RestrictSUIDSGID=yes$'
	'^Requires=qpanel-runner-guard\.service$'
	'^After=qpanel-runner-guard\.service$'
	'^Wants=user@1003\.service$'
	'^ExecStartPre=\+/usr/local/libexec/qpanel-runner/guard\.sh preflight$'
	'^Environment=PATH=/home/runner/\.local/bin:/usr/local/sbin'
	'^Environment=DOCKER_HOST=unix:///run/user/1003/docker\.sock$'
	'^Environment=ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/usr/local/libexec/qpanel-runner/job-completed\.sh$'
	'^Environment=QPANEL_RUNNER_DIR=/home/runner/actions-runner$'
	'^Environment=QPANEL_RUNNER_WORK=/home/runner/actions-runner/_work$'
	'^IPAddressAllow=localhost$'
	'^IPAddressAllow=198\.51\.100\.53$'
)
# Key, then the items that must be in its list.
READ_ONLY_ITEMS=(-/home/runner/.local/bin -/home/runner/.local/pipx -/home/runner/actions-runner/bin -/home/runner/actions-runner/externals
	-/home/runner/actions-runner/.credentials -/home/runner/actions-runner/.path -/home/runner/actions-runner/.runner)
INACCESSIBLE_ITEMS=(-/media -/mnt -/srv -/var/backups -/var/lib/docker -/root -/run/docker.sock -/run/user/1003/bus -/run/user/1003/systemd)
DENY_ITEMS=(192.0.2.0/24 2001:db8:1::/48 192.168.0.0/16 10.0.0.0/8 169.254.0.0/16)
LIST_KEYS=(ReadOnlyPaths InaccessiblePaths IPAddressDeny)

list_items() {
	case "$1" in
	ReadOnlyPaths) printf '%s\n' "${READ_ONLY_ITEMS[@]}" ;;
	InaccessiblePaths) printf '%s\n' "${INACCESSIBLE_ITEMS[@]}" ;;
	IPAddressDeny) printf '%s\n' "${DENY_ITEMS[@]}" ;;
	*) return 1 ;;
	esac
}

# without_item FILE KEY ITEM: a copy of the file with one item taken out of one list.
without_item() {
	local file="$1" key="$2" item="$3" line word
	local -a words kept
	while IFS= read -r line; do
		if [[ "$line" == "$key="* ]]; then
			# shellcheck disable=SC2206 # the items of a unit's list are separated by blanks
			words=(${line#"$key="})
			kept=()
			for word in "${words[@]}"; do [ "$word" = "$item" ] || kept+=("$word"); done
			printf '%s=%s\n' "$key" "${kept[*]}"
		else
			printf '%s\n' "$line"
		fi
	done < "$file"
}

# Runs a check without its explanation on stderr: the explanation of a negative control is the point, not news.
quiet() { "$@" 2> /dev/null; }

# drop_in_ok FILE: every hardening key of the drop-in is there, nothing is left of the template, and loopback is not denied.
drop_in_ok() {
	local file="$1" pattern key item
	[ -s "$file" ] || return 1
	for pattern in "${DROPIN_PATTERNS[@]}"; do
		grep -qE -- "$pattern" "$file" || { echo "    drop-in lacks: $pattern" >&2; return 1; }
	done
	for key in "${LIST_KEYS[@]}"; do
		while read -r item; do
			grep -E "^$key=" "$file" | sed 's/^[^=]*=//' | tr ' ' '\n' | grep -qxF -- "$item" ||
				{ echo "    drop-in lacks $item in $key" >&2; return 1; }
		done < <(list_items "$key")
	done
	! grep -qE '@[A-Z_]+@' "$file" && ! grep -qE '^IPAddressDeny=.*127\.' "$file" && ! grep -qE '^IPAddressAllow=[[:space:]]*$' "$file"
}

# guard_conf_ok FILE: the settings the guard reads, and no address that was not given to the installer.
guard_conf_ok() {
	local file="$1" token
	grep -qx '# qpanel-runner-managed.*' "$file" || grep -q '^# qpanel-runner-managed' "$file" || return 1
	grep -qx 'TABLE=qpanel_runner_guard' "$file" || return 1
	grep -qx "LAN_CIDRS=$LAN4 $LAN6" "$file" || return 1
	grep -qx "DNS_ADDRS=$DNS_IP" "$file" || return 1
	grep -qx 'DOCKER_PORTS=32768-60999' "$file" || return 1
	grep -q '^ALLOW_LAN_ENDPOINTS=' "$file" || return 1
	grep -qE '^HOST_SERVICE_PORTS=.*\b5432\b.*\b6379-6381\b.*\b8020\b.*\b8090\b' "$file" || return 1
	while read -r token; do
		case "$token" in
		"$LAN4" | "$DNS_IP" | "$LAN6") ;;
		"$ENDPOINT4") [ "${ENDPOINTS_GIVEN:-0}" -eq 1 ] || { echo "    an endpoint nobody gave: $token" >&2; return 1; } ;;
		*) echo "    unexpected address in the settings: $token" >&2; return 1 ;;
		esac
	done < <(grep -v '^#' "$file" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]+)?|[0-9a-f]{1,4}:[0-9a-f:]+/[0-9]+' | sort -u)
}

sentinel_in_output() { grep -qF -- "$TOKEN_SENTINEL" "$FIX/out"; }

# No file the installer reads or writes holds the token sentinel of the fixture, outside the two fixture files that own it.
no_sentinel_written() {
	local hits
	hits="$(grep -rlF -- "$TOKEN_SENTINEL" "$ROOT_DIR" 2> /dev/null | grep -v -e '/actions-runner/\.runner$' -e '/actions-runner/\.credentials$' || true)"
	[ -z "$hits" ]
}

# ---- 1. lint: the scripts, the marker, the tabs, no real address --------------------------------------------------------------------------
echo "$TEST_NAME: the files"

SOURCES=("$RUNNER_OPS/install.sh" "$GUARD" "$HOOK" "$PROVE")
for f in "${SOURCES[@]}" "$RUNNER_OPS/systemd/qpanel-runner-guard.service" "$RUNNER_OPS/systemd/qpanel-runner-docker.service" \
	"$RUNNER_OPS/systemd/10-hardening.conf.in"; do
	check "$(basename "$f") exists and carries the marker the installer looks for" grep -q 'qpanel-runner-managed' "$f"
done
for f in "${SOURCES[@]}"; do
	check "$(basename "$f") parses (bash -n)" bash -n "$f"
	check "$(basename "$f") is executable" test -x "$f"
	refute "$(basename "$f") has no space-indented line (shell is tab-indented)" grep -qE '^ +[^ #]' "$f"
done
if command -v shellcheck > /dev/null 2>&1; then
	for f in "${SOURCES[@]}"; do check "$(basename "$f") passes shellcheck" shellcheck -x "$f"; done
else
	skip 'shellcheck is not installed'
fi

# No address of the owner's network: only the documentation ranges and the well-known private ranges the guard blocks by name.
scan_addresses() {
	local file="$1" token
	while read -r token; do
		case "$token" in
		192.0.2.* | 198.51.100.* | 203.0.113.* | 0.0.0.0 | 0.0.0.0/0 | 0.0.0.0/8 | 10.0.0.0/8 | 100.64.0.0/10 | 169.254.0.0/16 | 172.16.0.0/12 | \
			192.0.0.0/24 | 192.168.0.0/16 | 198.18.0.0/15 | 224.0.0.0/3 | 10.0.0.0 | 100.64.0.0 | 169.254.0.0 | 172.16.0.0 | 192.0.0.0 | 192.168.0.0 | \
			198.18.0.0 | 224.0.0.0 | 224.0.0.1 | 300.1.1.1 | 999.1.1.1 | 999.1.1.1/24 | 127.0.0.* | 10.0.2.2 | 10.0.2.3) ;;
		*) echo "    $file: $token" >&2; return 1 ;;
		esac
	done < <(grep -oE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}(/[0-9]+)?' "$file" | sort -u)
	! grep -nE '(^|[^0-9a-fA-F:])[23][0-9a-f]{3}:[0-9a-f:]+' "$file" | grep -v '2001:db8' | grep -q .
	! grep -niE '\.[l]an\b|gio\.[l]an' "$file"
}
tree_clean() {
	local file
	for file in "$RUNNER_OPS"/* "$RUNNER_OPS"/systemd/* "$REPO/scripts/runner-selftest.sh"; do
		[ -f "$file" ] || continue
		scan_addresses "$file" || return 1
	done
}
check 'no address of a real network, no LAN host name, in ops/runner or in this test' tree_clean
printf 'x 10.%s.30.40 y\n' 20 > "$BASE_TMPDIR/.runner-selftest-addr.$$"
refute 'negative control: a stray LAN address is found' quiet scan_addresses "$BASE_TMPDIR/.runner-selftest-addr.$$"
rm -f -- "$BASE_TMPDIR/.runner-selftest-addr.$$"

# ---- 2. refusals: nothing is written ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: refusals"
new_host
before="$(snapshot "$ROOT_DIR")"

run "$INSTALL_PATH_UNDER_TEST" install --root "$ROOT_DIR" --trivy-sha256 "$TRIVY_SHA" --trivy-tarball "$FIX/trivy.tar.gz"
check '--lan-cidr missing is refused (status 2)' equals "$RC" 2
check 'and the message says what it is for' output_has '--lan-cidr is required'

run "$INSTALL_PATH_UNDER_TEST" install --root "$ROOT_DIR" --lan-cidr "$LAN4" --trivy-tarball "$FIX/trivy.tar.gz"
check 'trivy without --trivy-sha256 is refused (status 2)' equals "$RC" 2
check 'and the message says where to read the checksum' output_has 'trivy_0.76.2_checksums.txt'
refute 'and no archive was unpacked' test -e "$ROOT_DIR/home/runner/.local/bin/trivy"

run "$INSTALL_PATH_UNDER_TEST" install --root "$ROOT_DIR" --lan-cidr "$LAN4" --trivy-sha256 "$TRIVY_SHA" --trivy-tarball "$FIX/trivy.tar.gz" \
	--unit actions.runner.Axiumine.aximem-ci-runner.service
check 'the unit of the Aximem runner is refused (status 2)' equals "$RC" 2
check 'and the message says it has its own guard' output_has 'Aximem runner'
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --unit aximem-ci-runner.service
check 'a unit that is not a GitHub runner service is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --unit 'actions.runner.x;y.service'
check 'a unit name with a shell character is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --runner-user aximem-ci
check 'the user of the Aximem runner is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --runner-user root
check 'root is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install --root "$ROOT_DIR" --lan-cidr 0.0.0.0/0 --trivy-sha256 "$TRIVY_SHA" --trivy-tarball "$FIX/trivy.tar.gz"
check 'a --lan-cidr that covers everything is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --allow-host-port 70000
check 'a port out of range is refused' equals "$RC" 2
for bad in "$ENDPOINT4" "$ENDPOINT4:0" "$ENDPOINT4:70000" "$ENDPOINT4:5432-5440" "$ENDPOINT4:05432" "$ENDPOINT4:" ':5432' 'abc:5432' '127.0.0.1:5432' '0.0.0.0:80' \
	'224.0.0.1:80' '999.1.1.1:80' '192.0.2.060:80' '[::1]:5432' '[ff02::1]:80' "$ENDPOINT6:5432" "[$ENDPOINT6/64]:5432" "$ENDPOINT4:5432;reboot" "$ENDPOINT4:5432 $ENDPOINT4:22"; do
	run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --allow-lan-endpoint "$bad"
	check "a --allow-lan-endpoint '$bad' is refused (status 2)" equals "$RC" 2
done
check 'and the message names the flag and says nothing was changed' output_has '--allow-lan-endpoint'
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --hide-path '/srv/../etc'
check 'a --hide-path with .. is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --trivy-sha256 nothex
check 'a malformed checksum is refused' equals "$RC" 2

# A unit that runs as somebody else is not this installer's to harden.
sed 's/^User=runner$/User=somebody/' "$(unit_path "$RUNNER_UNIT")" > "$(unit_path actions.runner.Axiumine.other.service)"
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --unit actions.runner.Axiumine.other.service
check 'a unit that runs as another user is refused' equals "$RC" 2
rm -f -- "$(unit_path actions.runner.Axiumine.other.service)"

# With no --unit it hardens the one runner unit the host has, and asks when it has two or none; the Aximem runner's is never a candidate.
sed 's/^User=runner$/User=runner/' "$(unit_path "$RUNNER_UNIT")" > "$(unit_path actions.runner.Axiumine.second-runner.service)"
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'two runner units and no --unit is refused (status 2)' equals "$RC" 2
check 'and the refusal says to pass --unit' output_has '--unit is needed'
rm -f -- "$(unit_path actions.runner.Axiumine.second-runner.service)"
printf '[Service]\nUser=aximem-ci\n' > "$(unit_path actions.runner.Axiumine.aximem-ci.service)"
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'the Aximem runner unit is no candidate: the one other unit is found' equals "$RC" 0
check 'and it is the qPanel runner unit' output_has "unit:        $RUNNER_UNIT"
rm -f -- "$(unit_path actions.runner.Axiumine.aximem-ci.service)"
mv -- "$(unit_path "$RUNNER_UNIT")" "$FIX/unit.moved"
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'no runner unit and no --unit is refused (status 2)' equals "$RC" 2
mv -- "$FIX/unit.moved" "$(unit_path "$RUNNER_UNIT")"

# A file at one of its paths that is not its own is never replaced.
mkdir -p "$ROOT_DIR/etc/systemd/system"
printf '[Unit]\nDescription=somebody else\n' > "$(unit_path qpanel-runner-guard.service)"
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}"
check 'a foreign qpanel-runner-guard.service is refused (status 2)' equals "$RC" 2
check 'and left as it was' grep -q 'somebody else' "$(unit_path qpanel-runner-guard.service)"
rm -f -- "$(unit_path qpanel-runner-guard.service)"
mkdir -p "$(unit_path "$RUNNER_UNIT.d")"
printf '[Service]\nNice=3\n' > "$(unit_path "$RUNNER_UNIT.d")/10-hardening.conf"
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}"
check 'a foreign 10-hardening.conf is refused (status 2)' equals "$RC" 2
check 'and left as it was' grep -q '^Nice=3' "$(unit_path "$RUNNER_UNIT.d")/10-hardening.conf"
rm -rf -- "${ROOT_DIR:?}/etc/systemd/system/$RUNNER_UNIT.d"
check 'after all the refusals the tree is as it was' equals "$(snapshot "$ROOT_DIR")" "$before"

# ---- 3. a dry run changes nothing ----------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: dry run"
new_host
before="$(snapshot "$ROOT_DIR")"
inst --dry-run
check 'a dry run succeeds' equals "$RC" 0
check 'and says it would write the drop-in' output_has 'would write /etc/systemd/system/actions.runner.Axiumine.example-runner.service.d/10-hardening.conf'
check 'and says it would run the system commands' output_has 'would run: systemctl enable --now qpanel-runner-guard.service'
check 'and loads the settings of this run into the table (enable --now does nothing for an active unit)' output_has 'would run: /usr/local/libexec/qpanel-runner/guard.sh up'
check 'and the rootless step' output_has 'would run: gpasswd -d runner docker'
check 'and the tree is exactly as it was' equals "$(snapshot "$ROOT_DIR")" "$before"
refute 'and no manifest or backup was made' test -e "$ROOT_DIR/var/backups"

# ---- 4. the install, and what it writes --------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: install"
new_host
cp -p "$ROOT_DIR/home/runner/actions-runner/.path" "$FIX/path.original"
cp -p "$(unit_path "$RUNNER_UNIT")" "$FIX/unit.original"
before="$(snapshot "$ROOT_DIR")"
inst
check 'the install succeeds' equals "$RC" 0
for f in guard.sh job-completed.sh stop-leftovers.sh; do
	check "$f is installed, root's and executable" test -x "$ROOT_DIR/usr/local/libexec/qpanel-runner/$f"
	check "$f is a copy of the source" cmp -s "$RUNNER_OPS/$f" "$ROOT_DIR/usr/local/libexec/qpanel-runner/$f"
done
DROPIN="$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
check 'the drop-in has every hardening key, concrete values and no template left' drop_in_ok "$DROPIN"
check 'the vendor unit is not touched' cmp -s "$FIX/unit.original" "$(unit_path "$RUNNER_UNIT")"
check 'the guard unit is installed as it is' cmp -s "$RUNNER_OPS/systemd/qpanel-runner-guard.service" "$(unit_path qpanel-runner-guard.service)"
check 'the user unit for rootless Docker is installed as it is' cmp -s "$RUNNER_OPS/systemd/qpanel-runner-docker.service" \
	"$ROOT_DIR/etc/systemd/user/qpanel-runner-docker.service"
check 'the guard settings are the ones given, and no other address' guard_conf_ok "$ROOT_DIR/etc/qpanel-runner/guard.conf"
check 'the guard settings are mode 644 and the drop-in 644' equals "$(stat -c '%a' "$ROOT_DIR/etc/qpanel-runner/guard.conf" "$DROPIN" | tr '\n' ' ')" '644 644 '
check 'the settings name the resolver of the host' grep -qx "DNS_ADDRS=$DNS_IP" "$ROOT_DIR/etc/qpanel-runner/guard.conf"
check 'the PATH file of the runner starts with its tool folder' equals "$(cat "$ROOT_DIR/home/runner/actions-runner/.path")" \
	'/home/runner/.local/bin:/usr/local/bin:/usr/bin:/bin'
check 'trivy is installed from the archive whose checksum was given' test -x "$ROOT_DIR/home/runner/.local/bin/trivy"
check 'and the tool state says which versions' grep -qx "trivy $TRIVY_VERSION" "$ROOT_DIR/home/runner/.local/bin/.qpanel-runner-tools"
check 'semgrep is pinned (pipx would run)' output_has "pipx install semgrep==$SEMGREP_VERSION"
check 'the work folder named by .runner is the one the hook gets' grep -qx 'Environment=QPANEL_RUNNER_WORK=/home/runner/actions-runner/_work' "$DROPIN"
check 'the manifest has the run' grep -q '^run ' "$ROOT_DIR/var/backups/qpanel-runner/manifest"
check 'the original PATH file was backed up' grep -q '^replaced /home/runner/actions-runner/\.path ' "$ROOT_DIR/var/backups/qpanel-runner/manifest"
refute 'the token sentinel is in no output' sentinel_in_output
check 'and in no file the installer wrote or backed up' no_sentinel_written
check 'the runner'"'"'s own files are untouched but .path' equals "$(cat "$ROOT_DIR/home/runner/actions-runner/.credentials")" "{\"data\":{\"clientId\":\"$TOKEN_SENTINEL\"}}"

# Negative controls: the checks above fail when one expectation is broken.
for pattern in "${DROPIN_PATTERNS[@]}"; do
	grep -vE -- "$pattern" "$DROPIN" > "$FIX/broken.conf"
	refute "negative control: a drop-in without /$pattern/ fails the check" quiet drop_in_ok "$FIX/broken.conf"
done
for key in "${LIST_KEYS[@]}"; do
	while read -r item; do
		without_item "$DROPIN" "$key" "$item" > "$FIX/broken.conf"
		refute "negative control: $key without $item fails the check" quiet drop_in_ok "$FIX/broken.conf"
	done < <(list_items "$key")
done
sed 's/^IPAddressDeny=\(.*\)$/IPAddressDeny=\1 127.0.0.0\/8/' "$DROPIN" > "$FIX/broken.conf"
refute 'negative control: a drop-in that denies loopback fails the check' quiet drop_in_ok "$FIX/broken.conf"
{ cat "$DROPIN"; echo 'Environment=X=@UNIT@'; } > "$FIX/broken.conf"
refute 'negative control: a template placeholder left in the drop-in fails the check' quiet drop_in_ok "$FIX/broken.conf"
cp "$ROOT_DIR/etc/qpanel-runner/guard.conf" "$FIX/conf.good"
sed 's/^DNS_ADDRS=.*/DNS_ADDRS=203.0.113.99/' "$FIX/conf.good" > "$FIX/broken.conf"
refute 'negative control: settings with an address nobody gave fail the check' quiet guard_conf_ok "$FIX/broken.conf"
sed "s|^LAN_CIDRS=.*|LAN_CIDRS=$LAN4|" "$FIX/conf.good" > "$FIX/broken.conf"
refute 'negative control: settings that lost a LAN range fail the check' quiet guard_conf_ok "$FIX/broken.conf"
mkdir -p "$FIX/leak/home/runner"
printf '%s\n' "$TOKEN_SENTINEL" > "$FIX/leak/home/runner/copy"
leak_check() { ROOT_DIR="$FIX/leak" no_sentinel_written; }
refute 'negative control: a copied token is found by the sentinel check' leak_check
cp "$FIX/out" "$FIX/out.install"
printf 'x %s\n' "$TOKEN_SENTINEL" > "$FIX/out"
check 'negative control: a token in the output is found' sentinel_in_output
cp "$FIX/out.install" "$FIX/out"

# systemd's own parser accepts every key of the drop-in and of the units. It knows nothing of the host, so a program that is not
# there and a user that does not exist are expected; an unknown key, a bad value or a misplaced section are not.
analyze_units() {
	local dir="$FIX/analyze" unit="$RUNNER_UNIT" extra="${1:-}"
	rm -rf -- "${dir:?}"
	mkdir -p "$dir/$unit.d"
	cp "$(unit_path "$unit")" "$(unit_path qpanel-runner-guard.service)" "$dir/"
	cp "$DROPIN" "$dir/$unit.d/"
	[ -z "$extra" ] || printf '%s\n' "$extra" >> "$dir/$unit.d/10-hardening.conf"
	cp "$ROOT_DIR/etc/systemd/user/qpanel-runner-docker.service" "$dir/"
	{
		(cd "$dir" && LC_ALL=C systemd-analyze verify --man=no "$dir/$unit" "$dir/qpanel-runner-guard.service" 2>&1)
		# The user manager needs a runtime directory. A CI job has no login session, so it gets a private one of its own.
		(cd "$dir" && mkdir -m 700 run && XDG_RUNTIME_DIR="$dir/run" LC_ALL=C systemd-analyze --user verify --man=no "$dir/qpanel-runner-docker.service" 2>&1)
	} | drop_host_noise || true
}
# What systemd-analyze says about the units of the machine it runs on (a CI host has its own, and their keys age with its systemd),
# a warning about a file of ours has our directory in front of it and stays.
drop_host_noise() {
	grep -v -e 'is not executable' -e 'No such file' -e 'Permission denied' -e '^/usr/lib/systemd/' -e '^/lib/systemd/' -e '^/etc/systemd/'
}
# Says what systemd-analyze printed when it printed anything: a CI job cannot be asked afterwards.
analyze_is_silent() {
	local said
	said="$(analyze_units)"
	[ -z "$said" ] && return 0
	printf '%s\n' "$said" | head -n 8 | sed 's/^/      systemd-analyze: /'
	return 1
}
check 'a warning about a unit of the host is not ours, one about a file of ours is' equals \
	"$(printf '%s\n' '/usr/lib/systemd/system/xfs_scrub_all.service:26: Support for option CPUAccounting= has been removed' \
		'/etc/systemd/system/other.service:3: Unknown key' "$FIX/analyze/x.conf:4: Unknown key 'Nope' in section 'Service'" | drop_host_noise)" \
	"$FIX/analyze/x.conf:4: Unknown key 'Nope' in section 'Service'"
if command -v systemd-analyze > /dev/null 2>&1; then
	check 'systemd-analyze accepts every key of the drop-in and of the three units' analyze_is_silent
	check 'negative control: systemd-analyze names a key it does not know' grep -q 'Unknown key' <<< "$(analyze_units '[Service]
NoNewPrivilegez=yes')"
else
	skip 'systemd-analyze is not installed'
fi

# ---- 5. idempotent, and a change is backed up and rolled back --------------------------------------------------------------------------------
echo "$TEST_NAME: idempotence and rollback"
after_first="$(snapshot "$ROOT_DIR")"
live_after_first="$(snapshot "$ROOT_DIR" live)"
inst
check 'the second run succeeds' equals "$RC" 0
check 'and changes nothing at all (files, modes, contents)' equals "$(snapshot "$ROOT_DIR")" "$after_first"
refute 'and wrote no file' output_has '  wrote '
check 'and says so' output_has 'unchanged  /etc/systemd/system/actions.runner.Axiumine.example-runner.service.d/10-hardening.conf'
printf 'x\n' >> "$ROOT_DIR/etc/qpanel-runner/guard.conf"
refute 'negative control: the snapshot sees a changed file' equals "$(snapshot "$ROOT_DIR")" "$after_first"
cp "$FIX/conf.good" "$ROOT_DIR/etc/qpanel-runner/guard.conf"

inst --allow-host-port 12000-21999
check 'an option change rewrites the settings' grep -qx 'ALLOW_HOST_PORTS=12000-21999' "$ROOT_DIR/etc/qpanel-runner/guard.conf"
check 'and keeps the old ones in the backup' grep -q '^replaced /etc/qpanel-runner/guard.conf ' "$ROOT_DIR/var/backups/qpanel-runner/manifest"
check 'a second run section is in the manifest' equals "$(grep -c '^run ' "$ROOT_DIR/var/backups/qpanel-runner/manifest")" 2

run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR"
check 'rollback of the last run succeeds' equals "$RC" 0
check 'and restores the previous settings' cmp -s "$FIX/conf.good" "$ROOT_DIR/etc/qpanel-runner/guard.conf"
refute 'rollback does not undo the first run' test ! -e "$DROPIN"
check 'the tree (leaving the backups out) is the one after the first run again' equals "$(snapshot "$ROOT_DIR" live)" "$live_after_first"

run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR" --all
check 'rollback --all succeeds' equals "$RC" 0
check 'it removes the drop-in' test ! -e "$DROPIN"
check 'the guard unit' test ! -e "$(unit_path qpanel-runner-guard.service)"
check 'the user unit' test ! -e "$ROOT_DIR/etc/systemd/user/qpanel-runner-docker.service"
check 'the settings and the hooks' test ! -e "$ROOT_DIR/etc/qpanel-runner/guard.conf" -a ! -e "$ROOT_DIR/usr/local/libexec/qpanel-runner/guard.sh"
check 'it puts the PATH file back as it was' cmp -s "$FIX/path.original" "$ROOT_DIR/home/runner/actions-runner/.path"
check 'the vendor unit is still as it was' cmp -s "$FIX/unit.original" "$(unit_path "$RUNNER_UNIT")"
check 'trivy and semgrep stay (a rollback keeps the tools)' test -x "$ROOT_DIR/home/runner/.local/bin/trivy"
rollback_leftovers() {
	(
		cd "$ROOT_DIR" || exit 1
		find . -type f -not -path './var/backups/*' -not -path './home/runner/.local/*' | sort
	)
}
original_files="$(cd "$ROOT_DIR" && sort <<< "$(printf '%s\n' ./etc/systemd/system/"$RUNNER_UNIT" ./etc/resolv.conf ./proc/sys/net/ipv4/ip_local_port_range \
	./home/runner/actions-runner/.runner ./home/runner/actions-runner/.credentials ./home/runner/actions-runner/.path ./home/runner/actions-runner/runsvc.sh)")"
check 'no file of the installer is left (outside the backups and the tools)' equals "$(rollback_leftovers)" "$original_files"
inst
check 'an install after a rollback works again' equals "$RC" 0
check 'with the same drop-in' drop_in_ok "$DROPIN"

run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'status in the test mode succeeds' equals "$RC" 0
check 'and lists what is installed' output_has "installed:   /etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
check 'and trivy' output_has 'tool:        trivy present'

# A wrong checksum is never unpacked.
new_host
inst --trivy-sha256 "$(printf '0%.0s' {1..64})"
check 'a wrong --trivy-sha256 fails the install' test "$RC" -ne 0
check 'and names the checksum it found' output_has 'is not unpacked'
refute 'and nothing was unpacked' test -e "$ROOT_DIR/home/runner/.local/bin/trivy"
# The same flag with the uppercase form of the right one is accepted (hex is hex).
new_host
inst --trivy-sha256 "${TRIVY_SHA^^}"
check 'an upper case checksum that matches is accepted' equals "$RC" 0

# ---- 5a. semgrep: the tool state decides, so a moved pin upgrades an installed one ---------------------------------------------------------
# In the test mode pipx is only announced and the state file is what the installer remembers of the real run: a host that has
# `semgrep <older>` in it is upgraded by the next install (pipx --force), one that has the pinned version is left alone.
echo "$TEST_NAME: semgrep version"
new_host
TOOL_STATE="$ROOT_DIR/home/runner/.local/bin/.qpanel-runner-tools"
mkdir -p "$(dirname "$TOOL_STATE")"
printf 'semgrep %s\ntrivy %s\n' "$SEMGREP_OLDER" "$TRIVY_VERSION" > "$TOOL_STATE"
inst
check 'a host with the older semgrep installs the pinned one' equals "$RC" 0
check 'pipx is told the pinned version' output_has "pipx install semgrep==$SEMGREP_VERSION"
refute 'the older semgrep is not called unchanged' output_has "unchanged  semgrep $SEMGREP_OLDER"
printf 'semgrep %s\ntrivy %s\n' "$SEMGREP_VERSION" "$TRIVY_VERSION" > "$TOOL_STATE"
inst
check 'a host that has the pinned semgrep is left alone' output_has "unchanged  semgrep $SEMGREP_VERSION"
refute 'and pipx is not run' output_has 'pipx install semgrep'
inst --semgrep-version "$SEMGREP_OLDER"
check 'another pin than the recorded one is installed too, a downgrade included (the pin is exact)' output_has "pipx install semgrep==$SEMGREP_OLDER"

# ---- 5b. a LAN endpoint allowed on purpose ---------------------------------------------------------------------------------------------------
echo "$TEST_NAME: LAN endpoints"
new_host
before="$(snapshot "$ROOT_DIR")"
inst --dry-run --allow-lan-endpoint "$ENDPOINT4:5432" --allow-lan-endpoint "[$ENDPOINT6]:5432" --allow-host-port 1
check 'a dry run with endpoints succeeds' equals "$RC" 0
check 'and says which endpoints it would open' output_has "LAN endpoints open: $ENDPOINT4:5432 [$ENDPOINT6]:5432"
check 'and changes nothing' equals "$(snapshot "$ROOT_DIR")" "$before"
inst --allow-lan-endpoint "$ENDPOINT4:5432" --allow-lan-endpoint "[$ENDPOINT6]:5432" --allow-host-port 1
check 'the install with LAN endpoints and a host port succeeds' equals "$RC" 0
DROPIN="$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
CONF_EP="$ROOT_DIR/etc/qpanel-runner/guard.conf"
check 'the settings name the endpoints, as given' grep -qx "ALLOW_LAN_ENDPOINTS=$ENDPOINT4:5432 \[$ENDPOINT6\]:5432" "$CONF_EP"
check 'and the host port' grep -qx 'ALLOW_HOST_PORTS=1' "$CONF_EP"
check 'the LAN ranges are still blocked in the settings' grep -qx "LAN_CIDRS=$LAN4 $LAN6" "$CONF_EP"
endpoint_conf_ok() { ENDPOINTS_GIVEN=1 guard_conf_ok "$1"; }
check 'the settings hold no address that was not given (the endpoint included)' endpoint_conf_ok "$CONF_EP"
refute 'negative control: the same settings fail when no endpoint was given' quiet guard_conf_ok "$CONF_EP"
check 'the drop-in allows the two addresses, and by address only (no port)' grep -qx "IPAddressAllow=$ENDPOINT4 $ENDPOINT6" "$DROPIN"
check 'the drop-in has every hardening key, the LAN still denied, no empty IPAddressAllow=' drop_in_ok "$DROPIN"
check 'the drop-in has the resolver and loopback allows and the endpoints: three lines' equals "$(grep -c '^IPAddressAllow=' "$DROPIN")" 3
# allow_order_ok FILE: loopback, the resolver, the endpoints, then the deny list, in that order and one line each.
allow_order_ok() {
	local keys
	keys="$(grep -E '^IPAddressAllow=|^IPAddressDeny=' "$1" | sed -E 's/^(IPAddress(Allow|Deny)=[^ ]*).*/\1/' | tr '\n' ' ')"
	[ "$keys" = "IPAddressAllow=localhost IPAddressAllow=$DNS_IP IPAddressAllow=$ENDPOINT4 IPAddressDeny=0.0.0.0/8 " ]
}
check 'the endpoint line comes after loopback and the resolver and before the deny list' allow_order_ok "$DROPIN"
sed "/^IPAddressAllow=$ENDPOINT4 /d" "$DROPIN" > "$FIX/broken.conf"
refute 'negative control: a drop-in with no endpoint line fails the order check' quiet allow_order_ok "$FIX/broken.conf"
check 'the LAN ranges are still in the drop-in deny list' grep -qE "^IPAddressDeny=.*$LAN4" "$DROPIN"
sed "/^IPAddressAllow=$ENDPOINT4 /d" "$DROPIN" > "$FIX/broken.conf"
refute 'negative control: the endpoint check sees a drop-in without the endpoint line' quiet grep -qx "IPAddressAllow=$ENDPOINT4 $ENDPOINT6" "$FIX/broken.conf"
{ cat "$DROPIN"; echo 'IPAddressAllow='; } > "$FIX/broken.conf"
refute 'negative control: an empty IPAddressAllow= (it resets the list) fails the drop-in check' quiet drop_in_ok "$FIX/broken.conf"
# dropin_addresses_known FILE: the only addresses of the drop-in's settings are the given ones and the blocked ranges.
dropin_addresses_known() {
	local address
	while read -r address; do
		case "$address" in
		"$ENDPOINT4" | "$DNS_IP" | 192.0.2.0 | 0.0.0.0 | 10.0.0.0 | 100.64.0.0 | 169.254.0.0 | 172.16.0.0 | 192.0.0.0 | 192.168.0.0 | 198.18.0.0 | 224.0.0.0) ;;
		*) echo "    unexpected address in the drop-in: $address" >&2; return 1 ;;
		esac
	done < <(grep -v '^#' "$1" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | sort -u)
}
check 'the drop-in holds no address but the ones given and the blocked ranges' dropin_addresses_known "$DROPIN"
sed "s/^IPAddressAllow=$ENDPOINT4 /IPAddressAllow=203.0.113.99 /" "$DROPIN" > "$FIX/broken.conf"
refute 'negative control: an address nobody gave fails that check' quiet dropin_addresses_known "$FIX/broken.conf"
if command -v systemd-analyze > /dev/null 2>&1; then
	check 'systemd-analyze accepts the drop-in with endpoints' analyze_is_silent
fi
after_endpoints="$(snapshot "$ROOT_DIR")"
inst --allow-lan-endpoint "$ENDPOINT4:5432" --allow-lan-endpoint "[$ENDPOINT6]:5432" --allow-host-port 1
check 'a second run with the same endpoints succeeds and changes nothing' equals "$RC:$(snapshot "$ROOT_DIR")" "0:$after_endpoints"
inst --allow-host-port 1
check 'a run without the endpoints closes them again (settings)' grep -qx 'ALLOW_LAN_ENDPOINTS=' "$CONF_EP"
check 'and the drop-in is the one without an endpoint line' equals "$(grep -c '^IPAddressAllow=' "$DROPIN")" 2
check 'and still passes the drop-in check' drop_in_ok "$DROPIN"
# The second endpoint on the same address is one IPAddressAllow= item.
inst --allow-lan-endpoint "$ENDPOINT4:5432" --allow-lan-endpoint "$ENDPOINT4:6000"
check 'two endpoints on one address allow that address once' grep -qx "IPAddressAllow=$ENDPOINT4" "$DROPIN"

# ---- 6. the guard script ----------------------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: guard.sh"
new_host
G="$FIX/guard"
mkdir -p "$G"
cat > "$G/guard.conf" << EOF
# qpanel-runner-managed
TABLE=qpanel_runner_guard
RUNNER_USER=runner
LAN_CIDRS=$LAN4 $LAN6
DNS_ADDRS=$DNS_IP
HOST_SERVICE_PORTS=5432 6379-6381
ALLOW_HOST_PORTS=
ALLOW_LAN_ENDPOINTS=
DOCKER_PORTS=32768-60999
EOF
printf 'runner:296608:65536\n' > "$G/subuid"
# A fake nft that logs what it was asked and says what the test wants it to say.
cat > "$FIX/bin/nft" << 'NFT'
#!/usr/bin/env bash
echo "nft $*" >> "$FIX_LOG"
if [ "${1:-}" = list ]; then
	[ -e "$FIX_LOADED" ] || exit 1
	echo '	chain output {'
	echo '		type filter hook output priority filter; policy accept;'
	exit 0
fi
case " $* " in *' -f - '*) cat > /dev/null ;; *) ;; esac
NFT
chmod 755 "$FIX/bin/nft"
cat > "$FIX/bin/id" << 'ID'
#!/usr/bin/env bash
if [ "$1" = -nG ]; then cat "$FIX_GROUPS"; exit 0; fi
exec /usr/bin/id "$@"
ID
chmod 755 "$FIX/bin/id"
echo runner > "$G/groups"
guard() {
	FIX_LOG="$G/nft.log" FIX_LOADED="$G/loaded" FIX_GROUPS="$G/groups" PATH="$FIX/bin:$PATH" QPANEL_GUARD_CONF="${CONF_UNDER_TEST:-$G/guard.conf}" \
		QPANEL_GUARD_UID=1003 QPANEL_GUARD_SUBUID_FILE="$G/subuid" QPANEL_GUARD_EXTRA_DENY='' QPANEL_GUARD_NFT="$FIX/bin/nft" "$GUARD" "$@" \
		> "$FIX/out" 2>&1
	RC=$?
}
guard render
check 'render works with neither root nor nft' equals "$RC" 0
check 'it keys every rule on the uid of the runner and its subuid range' output_has 'meta skuid { 1003, 296608-362143 } jump runner_egress'
# A packet with no socket (neighbour discovery, MLD, ICMP errors) has no uid: `skuid !=` does not match it any more than `skuid` does.
# The guard therefore jumps on a match and never accepts on a mismatch.
no_uid_mismatch() { ! grep -Eq 'skuid[[:space:]]*!=' "$FIX/out"; }
check 'no rule matches on another uid, which a packet with no socket never does' no_uid_mismatch
cp "$FIX/out" "$FIX/out.keep"
printf '\t\tmeta skuid != { 1003 } accept\n' >> "$FIX/out"
refute 'negative control: a ruleset with a uid mismatch fails that check' quiet no_uid_mismatch
cp "$FIX/out.keep" "$FIX/out"
check 'it names the LAN range' output_has "$LAN4"
check 'and the IPv6 one' output_has "$LAN6"
check 'it answers "administratively prohibited"' output_has 'reject with icmp type admin-prohibited'
only_own_table() { ! grep -E '^(delete )?table inet ' "$FIX/out" | grep -vq 'table inet qpanel_runner_guard'; }
check 'it names one table, the guard'"'"'s own, and no other' only_own_table
refute 'the table of another runner is not named' output_has aximem
render_addresses_known() {
	local address
	while read -r address; do
		case "$address" in
		192.0.2.* | 198.51.100.53 | 0.0.0.0 | 10.0.0.0 | 100.64.0.0 | 169.254.0.0 | 172.16.0.0 | 192.0.0.0 | 192.168.0.0 | 198.18.0.0 | 224.0.0.0) ;;
		*) return 1 ;;
		esac
	done < <(grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$FIX/out" | sort -u)
}
check 'render holds no address that is not in the settings or a blocked range' render_addresses_known

refute 'with no endpoint the rules name none' output_has 'LAN endpoint allowed on purpose'
guard allow-addrs
check 'allow-addrs with no endpoint prints nothing' equals "$RC:$(cat "$FIX/out")" '0:'

guard deny-list
check 'deny-list gives the static ranges and the LAN ranges for the unit' output_has "$LAN4"
refute 'and not loopback' output_has '127.'

sed "s|^ALLOW_LAN_ENDPOINTS=.*|ALLOW_LAN_ENDPOINTS=$ENDPOINT4:5432 [$ENDPOINT6]:5433 $ENDPOINT4:6000|" "$G/guard.conf" > "$G/ep.conf"
CONF_UNDER_TEST="$G/ep.conf"
guard render
check 'render with endpoints works' equals "$RC" 0
check 'it opens one TCP port of one IPv4 address' output_has "ip daddr $ENDPOINT4 tcp dport 5432 counter accept"
check 'and another port of it, as a rule of its own' output_has "ip daddr $ENDPOINT4 tcp dport 6000 counter accept"
check 'and one TCP port of one IPv6 address' output_has "ip6 daddr $ENDPOINT6 tcp dport 5433 counter accept"
refute 'it never opens the address as a whole' output_has "ip daddr $ENDPOINT4 counter accept"
endpoint_rule_order() {
	local own endpoint deny4 deny6 multicast
	own="$(grep -n 'this host and its loopback' "$FIX/out" | tail -n 1 | cut -d: -f1)"
	multicast="$(grep -n 'broadcast and multicast' "$FIX/out" | cut -d: -f1)"
	endpoint="$(grep -n 'LAN endpoint allowed on purpose' "$FIX/out" | cut -d: -f1 | paste -sd' ')"
	deny4="$(grep -n '@deny4' "$FIX/out" | cut -d: -f1)"
	deny6="$(grep -n '@deny6' "$FIX/out" | cut -d: -f1)"
	local line
	for line in $endpoint; do
		[ "$line" -gt "$own" ] && [ "$line" -gt "$multicast" ] && [ "$line" -lt "$deny4" ] && [ "$line" -lt "$deny6" ] || return 1
	done
	[ -n "$endpoint" ]
}
check 'the endpoint rules come after the host and multicast refusals and before the LAN refusal' endpoint_rule_order
sed '/LAN endpoint allowed on purpose/d' "$FIX/out" > "$FIX/out.broken"
cp "$FIX/out" "$FIX/out.keep"
cp "$FIX/out.broken" "$FIX/out"
refute 'negative control: a ruleset with no endpoint rule fails the order check' quiet endpoint_rule_order
cp "$FIX/out.keep" "$FIX/out"
render_ep_addresses_known() { render_addresses_known; }
check 'the rules hold no address that is not in the settings or a blocked range' render_ep_addresses_known
guard allow-addrs
check 'allow-addrs prints each address once, whatever the number of ports' equals "$(cat "$FIX/out")" "$ENDPOINT4
$ENDPOINT6"
: > "$G/loaded"
guard check
check 'check lists the endpoints as they were written' output_has "open, LAN endpoints: $ENDPOINT4:5432, [$ENDPOINT6]:5433, $ENDPOINT4:6000"
rm -f -- "$G/loaded"
unset CONF_UNDER_TEST

guard up
check 'up checks the ruleset, then loads it' equals "$(grep -c '^nft -c -f -' "$G/nft.log"):$(grep -c '^nft -f -' "$G/nft.log")" 1:1
: > "$G/nft.log"
sed 's/^TABLE=.*/TABLE=aximem_ci_guard/' "$G/guard.conf" > "$G/other.conf"
FIX_LOG="$G/nft.log" QPANEL_GUARD_CONF="$G/other.conf" QPANEL_GUARD_UID=1003 QPANEL_GUARD_NFT="$FIX/bin/nft" "$GUARD" up > "$FIX/out" 2>&1
check 'a settings file naming another table is refused' test "$?" -ne 0
check 'the message says the guard touches no other table' output_has 'touches no other'
refute 'and nft was never called' test -s "$G/nft.log"
FIX_LOG="$G/nft.log" QPANEL_GUARD_CONF="$G/other.conf" QPANEL_GUARD_UID=1003 QPANEL_GUARD_NFT="$FIX/bin/nft" "$GUARD" down > "$FIX/out" 2>&1
check 'down removes only the guard'"'"'s own table' equals "$(grep -c 'delete table inet qpanel_runner_guard' "$G/nft.log")" 1
check 'and no other' equals "$(grep -c 'delete table' "$G/nft.log")" 1
: > "$G/nft.log"
guard check
check 'check fails when the table is not loaded' test "$RC" -ne 0
check 'and says the runner would have no guard' output_has 'would have no egress guard'
: > "$G/loaded"
guard check
check 'check passes when it is loaded' equals "$RC" 0
check 'and lists what is blocked' output_has "blocked, networks:   "
check 'the list names the LAN range' output_has "$LAN4"
guard --check
check '--check is the same' equals "$RC" 0
guard preflight
check 'preflight passes with the table loaded and no privileged group' equals "$RC" 0
echo 'runner docker' > "$G/groups"
guard preflight
check 'preflight refuses the runner while it is in the docker group' test "$RC" -ne 0
check 'and says which group' output_has 'in the group docker'
echo 'runner' > "$G/groups"
rm -f -- "$G/loaded"
guard preflight
check 'preflight refuses a runner with no table' test "$RC" -ne 0
: > "$G/nft.log"
for bad in 'LAN_CIDRS=not-a-network' 'LAN_CIDRS=999.1.1.1/24' 'LAN_CIDRS=' 'HOST_SERVICE_PORTS=70000' 'HOST_SERVICE_PORTS=9-1' 'DOCKER_PORTS=abc' 'DNS_ADDRS=' \
	'DNS_ADDRS=300.1.1.1' 'RUNNER_USER=Root;rm' 'LAN_CIDRS=192.0.2.0/24;reboot' 'HOST_SERVICE_PORTS=5432;x' 'ALLOW_HOST_PORTS=1;x' 'DOCKER_PORTS=32768-60999;x' \
	"ALLOW_LAN_ENDPOINTS=$ENDPOINT4" "ALLOW_LAN_ENDPOINTS=$ENDPOINT4:0" "ALLOW_LAN_ENDPOINTS=$ENDPOINT4:70000" "ALLOW_LAN_ENDPOINTS=$ENDPOINT4:5432-5440" \
	"ALLOW_LAN_ENDPOINTS=$ENDPOINT4:05432" 'ALLOW_LAN_ENDPOINTS=127.0.0.1:5432' 'ALLOW_LAN_ENDPOINTS=0.0.0.0:80' 'ALLOW_LAN_ENDPOINTS=224.0.0.1:80' \
	'ALLOW_LAN_ENDPOINTS=999.1.1.1:80' 'ALLOW_LAN_ENDPOINTS=192.0.2.060:80' 'ALLOW_LAN_ENDPOINTS=[::1]:5432' 'ALLOW_LAN_ENDPOINTS=[::]:5432' \
	'ALLOW_LAN_ENDPOINTS=[ff02::1]:80' "ALLOW_LAN_ENDPOINTS=$ENDPOINT6:5432" "ALLOW_LAN_ENDPOINTS=[$ENDPOINT6/64]:5432" "ALLOW_LAN_ENDPOINTS=$ENDPOINT4:5432;reboot" \
	'ALLOW_LAN_ENDPOINTS=abc:80'; do
	{ cat "$G/guard.conf"; echo "$bad"; } > "$G/bad.conf"
	FIX_LOG="$G/nft.log" QPANEL_GUARD_CONF="$G/bad.conf" QPANEL_GUARD_UID=1003 QPANEL_GUARD_NFT="$FIX/bin/nft" "$GUARD" render > "$FIX/out" 2>&1
	check "render refuses the setting '$bad'" test "$?" -ne 0
done
refute 'a bad setting never reached nft' test -s "$G/nft.log"

# ---- 7. the hook that empties the work folder ---------------------------------------------------------------------------------------------------
echo "$TEST_NAME: job-completed.sh"
# ⚠️ On CI this selftest runs inside a runner service: the hook would take that service for its own and stop the job's processes. Every
# run of the hook here reads a cgroup that is not a runner's, and the section of stop-leftovers.sh gives it a pretend one.
NOT_A_RUNNER="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
FIXTURES+=("$NOT_A_RUNNER")
printf '0::/user.slice/user-1000.slice/session-1.scope\n' > "$NOT_A_RUNNER/self.cgroup"
export QPANEL_LEFTOVER_SELF_CGROUP="$NOT_A_RUNNER/self.cgroup"
hook_host() {
	FIX="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
	FIX="$(cd "$FIX" && pwd -P)"
	FIXTURES+=("$FIX")
	HK="$FIX/hk/home/runner/actions-runner"
	mkdir -p "$HK/_work/repo/repo" "$HK/_work/_temp" "$HK/_work/_actions/x/y" "$HK/_work/_tool/node" "$HK/_work/.hidden" "$FIX/outside" "$HK/_diag"
	: > "$HK/.runner"
	: > "$HK/_work/repo/repo/file"
	: > "$HK/_work/_temp/keep-me"
	: > "$HK/_work/_actions/x/y/action.yml"
	: > "$HK/_work/..odd"
	: > "$HK/_diag/log"
	: > "$FIX/outside/precious"
	ln -s "$FIX/outside" "$HK/_work/link-to-outside"
}
# hook DIR WORK: the hook with those two variables; @HK@ and @OUT@ in them mean the fixture's runner folder and a folder beside it.
hook() {
	local dir="${1//@HK@/$HK}" work="${2//@HK@/$HK}"
	dir="${dir//@OUT@/$FIX/outside}"
	work="${work//@OUT@/$FIX/outside}"
	QPANEL_RUNNER_DIR="$dir" QPANEL_RUNNER_WORK="$work" "$HOOK" > "$FIX/out" 2>&1
	RC=$?
}
work_is_clean() { [ "$(find "$HK/_work" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tr '\n' ' ')" = '_temp ' ]; }
hook_host
hook @HK@ @HK@/_work
check 'the hook succeeds' equals "$RC" 0
check 'the checkout, the actions, the tool cache, hidden files and a link are gone, and only _temp is left' work_is_clean
check 'the runner'"'"'s _temp stays (it is still using it)' test -e "$HK/_work/_temp/keep-me"
check 'the target of a link is not followed' test -e "$FIX/outside/precious"
check 'the runner'"'"'s own folders are not touched' test -e "$HK/_diag/log" -a -e "$HK/.runner"
hook @HK@ @HK@/_work
check 'a second run, with nothing left, succeeds' equals "$RC" 0
: > "$HK/_work/straggler"
refute 'negative control: the leftover check sees a file that was not removed' work_is_clean

refuse_hook() {
	local label="$1"
	hook_host
	hook "$2" "$3"
	check "refused: $label" test "$RC" -ne 0
	check "and nothing was deleted: $label" test -e "$HK/_work/repo/repo/file" -a -e "$HK/_work/_actions/x/y/action.yml"
}
refuse_hook 'a relative runner folder' 'home/runner/actions-runner' @HK@/_work
refuse_hook 'a relative work folder' @HK@ '_work'
refuse_hook 'a work folder outside the runner folder' @HK@ @OUT@
refuse_hook 'a work folder that is the runner folder' @HK@ @HK@
refuse_hook 'a dot dot segment' @HK@ @HK@/_work/../_work
refuse_hook 'a work folder two levels down' @HK@ @HK@/_work/repo
refuse_hook 'the root' / /
refuse_hook 'a runner folder too close to the root' /tmp /tmp/_work
refuse_hook 'a name with a space' @HK@ '@HK@/_wo rk'
hook_host
rm -f -- "$HK/.runner"
hook @HK@ @HK@/_work
check 'refused: a folder with no .runner file' test "$RC" -ne 0
check 'and nothing was deleted: a folder with no .runner file' test -e "$HK/_work/repo/repo/file"
hook_host
rm -rf -- "${HK:?}/_work"
ln -s "$FIX/outside" "$HK/_work"
hook @HK@ @HK@/_work
check 'refused: a work folder that is a link' test "$RC" -ne 0
check 'and its target is untouched' test -e "$FIX/outside/precious"
hook_host
QPANEL_RUNNER_DIR='' QPANEL_RUNNER_WORK='' "$HOOK" > "$FIX/out" 2>&1
check 'refused: no variables at all' test "$?" -ne 0

# ---- 8. the script that stops what a job left running ----------------------------------------------------------------------------------------
echo "$TEST_NAME: stop-leftovers.sh"
STOP="$RUNNER_OPS/stop-leftovers.sh"
LEFT="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
FIXTURES+=("$LEFT")
UNIT_CG=system.slice/actions.runner.Axiumine.example-runner.service
mkdir -p "$LEFT/cg/$UNIT_CG/sub"
printf '0::/%s\n' "$UNIT_CG" > "$LEFT/runner.cgroup"
# Real processes, so that they can be stopped: a job's leftover, one that ignores SIGTERM, one in a sub-group, and the runner's own.
sleep 300 &
leftover=$!
bash -c 'trap "" TERM; exec sleep 301' &
stubborn=$!
sleep 302 &
nested=$!
bash -c 'exec -a /opt/runner/bin/Runner.Listener sleep 303' &
listener=$!
bash -c 'exec -a /opt/runner/bin/Runner.Worker sleep 304' &
worker=$!
bash -c 'exec -a runsvc.sh sleep 305' &
wrapper=$!
sleep 1
printf '%s\n' "$leftover" "$stubborn" "$listener" "$worker" "$wrapper" > "$LEFT/cg/$UNIT_CG/cgroup.procs"
printf '%s\n' "$nested" > "$LEFT/cg/$UNIT_CG/sub/cgroup.procs"
alive() { kill -0 "$1" 2> /dev/null && ! grep -q '^State:.*Z' "/proc/$1/status" 2> /dev/null; }
gone() { ! alive "$1"; }
stop_run() {
	QPANEL_LEFTOVER_CGROUP_ROOT="$LEFT/cg" QPANEL_LEFTOVER_SELF_CGROUP="$1" QPANEL_LEFTOVER_GRACE=2 bash "$STOP" > "$LEFT/out" 2>&1
	RC=$?
}
# Outside a runner service: the listed processes are left alone.
stop_run "$NOT_A_RUNNER/self.cgroup"
check 'outside a runner service it ends with status 0' equals "$RC" 0
check 'outside a runner service nothing is stopped' alive "$leftover"
# Inside one.
stop_run "$LEFT/runner.cgroup"
check 'it ends with status 0' equals "$RC" 0
check 'it stops a process the job left' gone "$leftover"
check 'it kills one that ignores SIGTERM' gone "$stubborn"
check 'it stops one in a sub-group of the unit' gone "$nested"
check 'it keeps the runner'"'"'s listener' alive "$listener"
check 'it keeps the runner'"'"'s worker' alive "$worker"
check 'it keeps the service wrapper' alive "$wrapper"
check 'it keeps the shell that runs it and this one' alive "$$"
check 'it says how many it stopped' grep -q '^stop-leftovers: 3 process(es) stopped$' "$LEFT/out"
check 'it prints names, never a command line' grep -q '^stop-leftovers: stopping sleep (pid ' "$LEFT/out"
refute 'no argument of a stopped process is printed' grep -qE 'sleep 30[0-9]' "$LEFT/out"
stop_run "$LEFT/runner.cgroup"
check 'a second run finds nothing left' grep -q '^stop-leftovers: nothing left running$' "$LEFT/out"
kill "$listener" "$worker" "$wrapper" 2> /dev/null
wait 2> /dev/null

# ---- 9. prove-isolation.sh -------------------------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: prove-isolation.sh"
run runner/prove-isolation.sh --selftest
check 'its own selftest passes (fakes: a hardened runner passes, each broken promise fails)' equals "$RC" 0
check 'and reports how many' output_has 'prove-isolation selftest: '
run runner/prove-isolation.sh
check 'with no --lan-host it refuses to run (status 2)' equals "$RC" 2
run runner/prove-isolation.sh --lan-host 192.0.2.50 --host-port 70000
check 'a bad port is refused (status 2)' equals "$RC" 2

# ---- 10. the guard against a pretend network ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: the egress guard on a pretend network"
net_section() {
	if ! command -v unshare > /dev/null 2>&1 || ! command -v ip > /dev/null 2>&1 || ! command -v setpriv > /dev/null 2>&1 \
		|| [ ! -x /usr/sbin/nft ] || [ ! -x /usr/bin/python3 ]; then
		skip 'the network test needs unshare, ip, setpriv, /usr/sbin/nft and /usr/bin/python3'
		return
	fi
	if ! unshare --user --map-root-user --map-auto --net --mount -- true > /dev/null 2>&1; then
		skip 'the network test needs user namespaces with a subuid range (unshare --map-auto)'
		return
	fi
	local out line
	out="$(RUNNER_SELFTEST_INNER=1 unshare --user --map-root-user --map-auto --net --mount -- "$0" --net-inner 2>&1)"
	while IFS= read -r line; do
		case "$line" in
		'NET ok '*) pass ;;
		'NET FAIL '*) fail "${line#NET FAIL }" ;;
		*) ;;
		esac
	done <<< "$out"
	if ! grep -q '^NET ok' <<< "$out"; then
		fail 'the network test produced no result'
		printf '%s\n' "$out" | sed 's/^/      | /' | tail -n 20
	fi
	# The checks are real: the inner half reports its own failures, and a run that fails to load the ruleset says so.
	if grep -q '^NET FAIL' <<< "$out"; then printf '%s\n' "$out" | grep '^NET FAIL' | sed 's/^/      | /'; fi
}
net_section

finish
