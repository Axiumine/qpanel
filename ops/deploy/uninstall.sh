#!/usr/bin/env bash
# uninstall.sh <staging|prod> [--yes] — removes the application from a host (ops/deploy/README.md, "Uninstall").
#
# Without --yes it says what it would remove and changes nothing.
#
# Removed: the units, stopped and disabled, with their files and drop-ins; in QPANEL_ROOT the releases and the `current`
# link; in QPANEL_WEB_ROOT the releases and the `dist` link.
#
# ⚠️ Kept, always: QPANEL_ETC (env files and the master key ring), the ring's backups, the database, Redis, the system
# users, Node, nginx and the operations checkout. Without the ring no stored secret can be read again, so removing what
# holds data is a person's decision: the README lists the commands.
set -uo pipefail

PROG=uninstall
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

usage() {
	die "$EX_USAGE" 'usage: uninstall.sh <staging|prod> [--yes]'
}

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
ENV_NAME="$1"
valid_env "$ENV_NAME" || die "$EX_USAGE" 'the environment must be staging or prod'
CONFIRMED=0
if [ "$#" -eq 2 ]; then
	[ "$2" = --yes ] || usage
	CONFIRMED=1
fi

require_root
need_tools runuser systemctl flock rm

# A folder given by the environment is checked before anything is removed from it.
for folder in "$QPANEL_ROOT" "$QPANEL_WEB_ROOT" "$QPANEL_UNIT_DIR"; do
	[[ "$folder" == /?* ]] || die "$EX_REFUSED" "'$folder' is not an absolute folder; nothing was changed"
done

# The units to stop: the timer first, so that it starts no reminder while the rest is going.
UNITS=("$REMINDERS@$ENV_NAME.timer" "$REMINDERS@$ENV_NAME.service")
for service in "${SERVICES[@]}"; do
	UNITS+=("$(unit_of "$service")")
done

if [ "$CONFIRMED" -eq 0 ]; then
	for unit in "${UNITS[@]}"; do
		say "would stop and disable $unit"
	done
	for file in "${UNIT_FILES[@]}"; do
		say "would remove $QPANEL_UNIT_DIR/$file and its drop-ins"
	done
	say "would remove $QPANEL_ROOT/releases and $QPANEL_ROOT/current"
	say "would remove $QPANEL_WEB_ROOT/releases and $QPANEL_WEB_ROOT/dist"
	say "would keep $QPANEL_ETC, the key ring backups, the database and Redis"
	say 'nothing was changed; add --yes to remove'
	exit 0
fi

take_lock

# Nothing is removed under a service that is still running: a unit that does not stop ends the run here. A unit whose
# file is gone (a run that was interrupted) is not asked about.
for unit in "${UNITS[@]}"; do
	[ -e "$QPANEL_UNIT_DIR/${unit%@*}@.${unit##*.}" ] || continue
	case "$unit" in
	"$REMINDERS@$ENV_NAME.service") systemctl stop "$unit" ;;
	*) systemctl disable --now "$unit" ;;
	esac || die "$EX_REMOVE" "$unit did not stop; its files and the releases are still there"
	say "$unit stopped"
done

for file in "${UNIT_FILES[@]}"; do
	rm -rf -- "${QPANEL_UNIT_DIR:?}/${file:?}" "${QPANEL_UNIT_DIR:?}/${file:?}.d" \
		|| die "$EX_REMOVE" "$QPANEL_UNIT_DIR/$file could not be removed"
done
systemctl daemon-reload || die "$EX_REMOVE" 'systemctl daemon-reload failed'
say 'units removed'

# The two folders belong to the deploy user: what is in them is removed as that user, never as root (lib.sh).
if [ -d "$QPANEL_ROOT" ]; then
	run_as_deploy "$QPANEL_ROOT" rm -rf -- releases current .current.new \
		|| die "$EX_REMOVE" "the releases in $QPANEL_ROOT could not be removed"
	say "releases removed from $QPANEL_ROOT"
fi
if [ -d "$QPANEL_WEB_ROOT" ]; then
	run_as_deploy "$QPANEL_WEB_ROOT" rm -rf -- releases dist .dist.new \
		|| die "$EX_REMOVE" "the releases in $QPANEL_WEB_ROOT could not be removed"
	say "releases removed from $QPANEL_WEB_ROOT"
fi

say "qPanel removed; kept: $QPANEL_ETC, the key ring backups, the database and Redis (ops/deploy/README.md, \"Uninstall\")"
