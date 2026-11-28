#!/usr/bin/env bash
# keygrip.sh <staging|prod> <seed|rotate|retire <id>|restart> — the cookie-signing keys (ADR-006, ADR-025). Read
# ops/rotate/README.md first.
#
#   seed          the first deploy only: create the key set in Redis
#   rotate        a new signing key, then the three services that read the set, restarted one at a time
#   retire <id>   drop one key that no longer signs (a suspected leak: rotate first), then the same restarts
#   restart       finish the restarts after a failure
#
# The key operations are qpanel-db-setup's `keygrip` commands. A service reads the set when it starts, so the order of
# the restarts matters: the verifiers first, the signer of new logins last, and at every moment each cookie a restarted
# service signs can be read by every service that verifies.
#
# Exit codes: 0 done · 1 usage · 2 refused · 5 a service did not come back healthy · 7 the command failed · 9 busy
set -uo pipefail

PROG=keygrip
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

# Logout only verifies; the refresh service verifies and signs; public-authorization only signs.
ORDER=(
	qpanel-authenticated-logout
	qpanel-admin-authenticated-authorization
	qpanel-public-authorization
)

usage() {
	die "$EX_USAGE" 'usage: keygrip.sh <staging|prod> seed|rotate|retire <id>|restart'
}

[ "$#" -ge 2 ] || usage
ENV_NAME="$1"
STEP="$2"
shift 2
ID=''
case "$STEP" in
seed | rotate | restart)
	[ "$#" -eq 0 ] || usage
	;;
retire)
	[ "$#" -eq 1 ] || usage
	ID="$1"
	[[ "$ID" =~ ^k[1-9][0-9]*$ ]] || die "$EX_USAGE" 'a key id looks like k1'
	;;
*) usage ;;
esac

rotation_setup

keygrip_tool() {
	run_db_tool "$RELEASE" "$QPANEL_RUN_USER" "$SHARED_ENV" '' keygrip "$@"
}

restart_readers() {
	local service
	local -a done_services=()
	for service in "${ORDER[@]}"; do
		if ! restart_service "$service"; then
			warn "on the new key set: ${done_services[*]:-none}. Not proven on it: $service and the services after it"
			die "$EX_UNHEALTHY" "fix $service and run keygrip.sh $ENV_NAME restart; do not rotate again before that"
		fi
		done_services+=("$service")
	done
	unmark keygrip-restart-pending
}

# A change of the set: not while an earlier one is only half applied, and not while a service is already down.
change_keys() {
	local service
	[ ! -e "$STATE/keygrip-restart-pending" ] \
		|| die "$EX_REFUSED" "an earlier change is not on every service yet: run keygrip.sh $ENV_NAME restart"
	for service in "${ORDER[@]}"; do
		if ! systemctl is-active --quiet "$(unit_of "$service")" || ! healthy "$(service_port "$service")"; then
			die "$EX_REFUSED" "$service is not healthy now; repair it before changing the keys"
		fi
	done
	# Marked before the command: if it fails half-way it may have written, and a restart is right either way.
	mark keygrip-restart-pending "$*"
	keygrip_tool "$@" || die "$EX_TOOL" "keygrip $1 failed (its message is above). If it was refused, nothing changed. \
Run keygrip.sh $ENV_NAME restart before trying again: it is safe either way"
	restart_readers
}

case "$STEP" in
seed)
	keygrip_tool seed || die "$EX_TOOL" 'keygrip seed failed'
	say 'seeded. The services read it when they start.'
	;;
rotate)
	change_keys rotate
	say 'rotated, and every service that signs or verifies the cookie runs the new set.'
	;;
retire)
	change_keys retire "$ID"
	say "retired $ID, and every service that signs or verifies the cookie runs the new set."
	;;
restart)
	restart_readers
	say 'every service that signs or verifies the cookie was restarted and is healthy.'
	;;
esac
