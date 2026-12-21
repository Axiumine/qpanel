#!/usr/bin/env bash
# master-key.sh <staging|prod> <step> — the master key ring's life on a service host (ADR-007, ADR-025). Read
# ops/rotate/README.md first. `status` reads the ring's versions and how many secrets use each, and changes nothing.
# A rotation is these steps, in this order; each refuses to run before the one it needs:
#
#   backup                           back up the ring as it is now (ops/backup/master-key-backup.sh)
#   add                              add a key version, make it current, back up the new ring
#   restart                          restart the resource service, the one that reads the ring, and prove it healthy
#   rewrap                           re-wrap every secret under the new version, then run it again to verify
#   retire <v> --backup-stored-offline
#                                    drop an old version nothing uses, back up the shortened ring, restart
#
#   mint                             the first deploy only: create the ring and back it up
#
# The key operations are qpanel-db-setup's `master-key` commands, run as the key's owner. This script never reads,
# copies or prints the key file: it looks at its inode, size and time to know whether the ring changed since a step.
#
# Exit codes: 0 done · 1 usage · 2 refused · 5 the service did not come back healthy · 7 a command or the backup
# failed · 9 busy
set -uo pipefail

PROG=master-key
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

BACKUP_SCRIPT="$(dirname "$HERE")/backup/master-key-backup.sh"
SERVICE=qpanel-admin-authenticated-resource
# The backup's file name holds the second: two backups of one second collide.
QPANEL_BACKUP_GAP_SECONDS="${QPANEL_BACKUP_GAP_SECONDS:-1}"

usage() {
	die "$EX_USAGE" 'usage: master-key.sh <staging|prod> status|mint|backup|add|restart|rewrap|retire <version> --backup-stored-offline'
}

[ "$#" -ge 2 ] || usage
ENV_NAME="$1"
STEP="$2"
shift 2
VERSION=''
case "$STEP" in
status | mint | backup | add | restart | rewrap)
	[ "$#" -eq 0 ] || usage
	;;
retire)
	[ "$#" -ge 1 ] || usage
	VERSION="$1"
	shift
	[[ "$VERSION" =~ ^[1-9][0-9]*$ ]] || die "$EX_USAGE" 'the key version is a positive whole number'
	if [ "$#" -ne 1 ] || [ "$1" != --backup-stored-offline ]; then
		die "$EX_REFUSED" 'retire needs --backup-stored-offline: copy the latest ring backup to its offline places first'
	fi
	;;
*) usage ;;
esac

rotation_setup
KEY="$(key_file)"

require_ring() {
	local reason
	reason=$(file_problem "$KEY" "$QPANEL_KEY_USER") || die "$EX_REFUSED" "$KEY $reason"
}

require_backed_up() {
	ring_backed_up \
		|| die "$EX_REFUSED" "the ring as it is now has no backup: run master-key.sh $ENV_NAME backup"
}

require_applied() {
	marked ring-applied "$(ring_signature)" \
		|| die "$EX_REFUSED" "$SERVICE was not restarted on the ring as it is now: run master-key.sh $ENV_NAME restart"
}

# The backup of ops/backup, as the key's owner. The key path is handed over so that the ring backed up is the ring this
# script rotates, whatever the settings file says.
back_up() {
	local before reason settings
	require_ring
	settings="$(ring_backup_settings)"
	reason=$(file_problem "$settings" "$QPANEL_KEY_USER") || die "$EX_REFUSED" "$settings $reason"
	sleep "$QPANEL_BACKUP_GAP_SECONDS"
	before="$(ring_signature)"
	(cd / && exec runuser -u "$QPANEL_KEY_USER" -- env -i HOME=/nonexistent PATH="$QPANEL_BUILD_PATH" LANG=C.UTF-8 \
		QPANEL_MASTER_KEY_PATH="$KEY" QPANEL_MASTER_KEY_BACKUP_ENV_FILE="$settings" "$BACKUP_SCRIPT" "$ENV_NAME") \
		|| return 1
	[ "$(ring_signature)" = "$before" ] || return 1
	mark ring-backed-up "$before"
}

# key_tool <env file or ''> <writable folder or ''> <master-key arguments…>
key_tool() {
	local env_file="$1" writable="$2"
	shift 2
	run_db_tool "$RELEASE" "$QPANEL_KEY_USER" "$env_file" "$writable" master-key "$@"
}

restart_and_remember() {
	restart_service "$SERVICE" || die "$EX_UNHEALTHY" \
		"$SERVICE is not healthy on this ring (journalctl -u $(unit_of "$SERVICE")); fix it and run master-key.sh $ENV_NAME restart"
	mark ring-applied "$(ring_signature)"
}

case "$STEP" in
status)
	require_ring
	key_tool "$SHARED_ENV" '' status --path "$KEY" \
		|| die "$EX_TOOL" 'master-key status failed (its message is above): a secret may be on a version the ring lacks'
	;;
mint)
	if [ -e "$KEY" ] || [ -L "$KEY" ]; then die "$EX_REFUSED" "$KEY exists: a ring is minted once"; fi
	key_tool '' "$(key_dir)" mint --path "$KEY" || die "$EX_TOOL" 'master-key mint failed; nothing was created'
	back_up || die "$EX_TOOL" "the ring was minted and is NOT backed up: fix the backup and run master-key.sh $ENV_NAME backup"
	say 'minted and backed up. Copy the backup to its two offline places (ops/backup/MASTER-KEY.md).'
	;;
backup)
	back_up || die "$EX_TOOL" 'the key ring backup failed'
	say 'backed up. Copy it to its two offline places (ops/backup/MASTER-KEY.md).'
	;;
add)
	require_ring
	require_backed_up
	healthy "$(service_port "$SERVICE")" || die "$EX_REFUSED" "$SERVICE is not healthy now; repair it before a rotation"
	key_tool '' "$(key_dir)" add-version --path "$KEY" || die "$EX_TOOL" 'master-key add-version failed; the file is unchanged'
	back_up || die "$EX_TOOL" "THE RING CHANGED AND IS NOT BACKED UP. Do not restart $SERVICE: secrets written under the \
new version would exist nowhere else. Fix the backup and run master-key.sh $ENV_NAME backup"
	say "added and backed up. Copy the backup offline, then: master-key.sh $ENV_NAME restart"
	;;
restart)
	require_ring
	require_backed_up
	restart_and_remember
	say "next: master-key.sh $ENV_NAME rewrap"
	;;
rewrap)
	require_ring
	require_backed_up
	require_applied
	healthy "$(service_port "$SERVICE")" || die "$EX_REFUSED" "$SERVICE is not healthy; no secret was re-wrapped"
	if ! output=$(key_tool "$SHARED_ENV" '' rewrap --path "$KEY"); then
		printf '%s\n' "$output"
		die "$EX_TOOL" 'rewrap did not finish. Keep every key version; the command is safe to run again once the cause is fixed'
	fi
	printf '%s\n' "$output"
	say 'verifying: a second run must find nothing to do and every secret on the current version'
	output=$(key_tool "$SHARED_ENV" '' rewrap --path "$KEY") || die "$EX_TOOL" 'the verification run failed; retire nothing'
	printf '%s\n' "$output"
	current=$(sed -n 's/^Master key ring: current version \([0-9][0-9]*\), versions .*\.$/\1/p' <<< "$output")
	[ -n "$current" ] || die "$EX_TOOL" 'the output of rewrap is not the expected one; retire nothing'
	grep -qxF -- "Re-wrapped 0 secret(s) to key version $current." <<< "$output" \
		|| die "$EX_TOOL" 'the second run still re-wrapped secrets: is a service writing under an old version? Retire nothing'
	grep -qxE "Secrets by key version: (none|$current: [0-9]+)\." <<< "$output" \
		|| die "$EX_TOOL" "some secrets are not on version $current; retire nothing"
	healthy "$(service_port "$SERVICE")" || die "$EX_UNHEALTHY" "$SERVICE stopped answering"
	say "verified: every secret is on version $current. To drop an older one, once the latest ring backup is stored offline:"
	say "  master-key.sh $ENV_NAME retire <version> --backup-stored-offline"
	;;
retire)
	require_ring
	require_backed_up
	require_applied
	key_tool "$SHARED_ENV" "$(key_dir)" retire "$VERSION" --path "$KEY" \
		|| die "$EX_TOOL" "version $VERSION was not retired; the file is unchanged"
	back_up || die "$EX_TOOL" "version $VERSION is retired and the shortened ring is NOT backed up: run \
master-key.sh $ENV_NAME backup, then master-key.sh $ENV_NAME restart"
	restart_and_remember
	say "retired $VERSION. Copy the new backup offline and KEEP every older one: older dumps open only with them."
	;;
esac
