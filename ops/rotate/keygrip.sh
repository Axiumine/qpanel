#!/usr/bin/env bash
# keygrip.sh <staging|prod> <seed|status|rotate|retire <id>|undo|rewrap|restart> — the cookie-signing keys (ADR-006,
# ADR-065). Read ops/rotate/README.md first.
#
#   seed          the first deploy only: create the key set in Redis
#   status        the set's version and fingerprint, and the version each service holds
#   rotate        a new signing key; the old ones still verify
#   retire <id>   drop one key that no longer signs (a suspected leak: rotate first)
#   undo          the previous key signs again; the newer one still verifies
#   rewrap        wrap the set under a new KEK, read from /etc/qpanel/<env>/keygrip-new.env (KEYGRIP_KEK_NEW)
#   restart       restart the three services that read the set, one at a time
#
# The key operations are qpanel-db-setup's `keygrip` commands. A running service watches the set and takes a change in by
# itself (ADR-065), so rotate, retire and undo restart nothing: they wait until `keygrip status` shows every service on the
# new version. A change is refused while a service is down or behind. Only a new KEK, which comes from the environment,
# needs restarts: the verifiers first, the signer of new logins last.
#
# Exit codes: 0 done · 1 usage · 2 refused · 5 a service is not healthy, or the change is written and not proven on every
# service · 7 the command failed · 9 busy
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

# The services poll every 10 seconds and write what they hold: twelve looks, five seconds apart, cover several polls.
QPANEL_RELOAD_ATTEMPTS="${QPANEL_RELOAD_ATTEMPTS:-12}"
QPANEL_RELOAD_DELAY="${QPANEL_RELOAD_DELAY:-5}"

usage() {
	die "$EX_USAGE" 'usage: keygrip.sh <staging|prod> seed|status|rotate|retire <id>|undo|rewrap|restart'
}

[ "$#" -ge 2 ] || usage
ENV_NAME="$1"
STEP="$2"
shift 2
ID=''
case "$STEP" in
seed | status | rotate | undo | rewrap | restart)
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
	run_db_tool "$RELEASE" "$QPANEL_KEY_USER" "$SHARED_ENV" '' keygrip "$@"
}

# behind <output of keygrip status>: prints the services that read the set and are not proven on its version: each needs a
# holder line, and none of its instances may name another one. Fails when the output is not the expected one.
behind() {
	local version service held
	version=$(sed -n 's/^Key set: version \([0-9][0-9]*\), .*$/\1/p' <<< "$1")
	[ -n "$version" ] || return 1
	for service in "${ORDER[@]}"; do
		held=$(sed -n "s/^  $service (instance [^)]*): version \([0-9][0-9]*\), .*\$/\1/p" <<< "$1" | sort -u)
		[ "$held" = "$version" ] || printf '%s ' "$service"
	done
}

# wait_reloaded <what to say first>: waits until every service that reads the set is on the version stored now. A status
# that fails is asked again: it says nothing about the set, which may have been written just before.
wait_reloaded() {
	local attempt output='' late='' told=''
	for ((attempt = 1; attempt <= QPANEL_RELOAD_ATTEMPTS; attempt++)); do
		if output=$(keygrip_tool status) && late=$(behind "$output"); then
			told=1
			[ -n "$late" ] || return 0
		else
			told=''
		fi
		[ "$attempt" -eq "$QPANEL_RELOAD_ATTEMPTS" ] || sleep "$QPANEL_RELOAD_DELAY"
	done
	printf '%s\n' "$output"
	[ -n "$told" ] \
		|| die "$EX_UNHEALTHY" "$1 keygrip status could not be read, so nothing shows which set the services hold: run keygrip.sh $ENV_NAME status"
	die "$EX_UNHEALTHY" "$1 Not on the new key set: ${late% }. Run keygrip.sh $ENV_NAME restart, then keygrip.sh $ENV_NAME status"
}

# A change of the set: not while a service is down, and not while one is still behind the last change.
change_keys() {
	local service output late
	for service in "${ORDER[@]}"; do
		if ! systemctl is-active --quiet "$(unit_of "$service")" || ! healthy "$(service_port "$service")"; then
			die "$EX_REFUSED" "$service is not healthy now; repair it before changing the keys"
		fi
	done
	output=$(keygrip_tool status) || die "$EX_TOOL" 'keygrip status failed (its message is above); no key was changed'
	late=$(behind "$output") || die "$EX_TOOL" 'the output of keygrip status is not the expected one; no key was changed'
	[ -z "$late" ] \
		|| die "$EX_REFUSED" "not on the current key set: ${late% }. Run keygrip.sh $ENV_NAME restart before changing it"
	keygrip_tool "$@" || die "$EX_TOOL" "keygrip $1 failed (its message is above). If it was refused, nothing changed. \
Look at keygrip.sh $ENV_NAME status before trying again"
	wait_reloaded 'THE CHANGE IS WRITTEN, do not repeat it.'
}

case "$STEP" in
seed)
	keygrip_tool seed || die "$EX_TOOL" 'keygrip seed failed'
	say 'seeded. The services read it when they start.'
	;;
status)
	keygrip_tool status || die "$EX_TOOL" 'keygrip status failed (its message is above)'
	;;
rotate)
	change_keys rotate
	say 'rotated, and every service that signs or verifies the cookie holds the new set.'
	;;
retire)
	change_keys retire "$ID"
	say "retired $ID, and every service that signs or verifies the cookie holds the new set."
	;;
undo)
	change_keys undo
	say "undone: the previous key signs again. Retire the newer one, once it must not verify, with keygrip.sh $ENV_NAME retire <id>."
	;;
rewrap)
	new_env="$(env_dir)/keygrip-new.env"
	reason=$(file_problem "$new_env" root) || die "$EX_REFUSED" "$new_env $reason"
	grep -qE '^KEYGRIP_KEK_NEW=.' "$new_env" || die "$EX_REFUSED" "$new_env does not set KEYGRIP_KEK_NEW"
	DB_TOOL_EXTRA_ENV_FILE="$new_env" keygrip_tool rewrap \
		|| die "$EX_TOOL" 'keygrip rewrap failed (its message is above). If it was refused, nothing changed'
	say "re-wrapped. NOW, with no other change in between: set KEYGRIP_KEK to the new value (shared.env, or Infisical), run \
keygrip.sh $ENV_NAME restart, then keygrip.sh $ENV_NAME status, and remove $new_env. A service that starts with the old KEK \
does not start."
	;;
restart)
	# A service that restarts with a KEYGRIP_KEK that does not open the set stays down: prove that it does, first.
	keygrip_tool status > /dev/null \
		|| die "$EX_REFUSED" 'keygrip status failed (its message is above), so a service might not start: nothing was restarted. \
Check KEYGRIP_KEK and Redis'
	for service in "${ORDER[@]}"; do
		restart_service "$service" || die "$EX_UNHEALTHY" "fix $service and run keygrip.sh $ENV_NAME restart again; do not change the keys before that"
	done
	wait_reloaded 'Every service was restarted.'
	say 'every service that signs or verifies the cookie was restarted, is healthy and holds the current set.'
	;;
esac
