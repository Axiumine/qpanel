#!/usr/bin/env bash
# lib.sh — what master-key.sh and keygrip.sh share, on top of ../deploy/lib.sh. Sourced, never run (ADR-025).
#
# shellcheck disable=SC2034  # a sourced file: its callers use these variables

# shellcheck source=../deploy/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/../deploy/lib.sh"

# Checks and the lock every step takes: root, the environment, the release whose qpanel-db-setup runs, its env file.
# QPANEL_RELEASE names a prepared release before the first deploy; afterwards it is the running one.
rotation_setup() {
	local reason
	valid_env "$ENV_NAME" || die "$EX_USAGE" 'the environment must be staging or prod'
	require_root
	need_tools runuser systemd-run systemctl curl flock stat readlink sed grep
	take_lock
	RELEASE=$(readlink -f -- "${QPANEL_RELEASE:-$QPANEL_ROOT/current}") || RELEASE=''
	[ -n "$RELEASE" ] && [ -f "$RELEASE/BEs/qpanel-db-setup/src/bin.mts" ] \
		|| die "$EX_REFUSED" 'there is no deployed release with qpanel-db-setup (before the first deploy: set QPANEL_RELEASE)'
	SHARED_ENV="$(env_dir)/shared.env"
	reason=$(file_problem "$SHARED_ENV" root) || die "$EX_REFUSED" "$SHARED_ENV $reason"
	STATE="$QPANEL_STATE_DIR/$ENV_NAME"
	(umask 077 && mkdir -p -- "$STATE") || die "$EX_REFUSED" "$STATE cannot be created"
}

# Small facts that must survive between two steps of a rotation. No secret goes here.
mark() {
	printf '%s\n' "$2" > "$STATE/$1" || die "$EX_REFUSED" "$STATE/$1 cannot be written"
}

marked() {
	[ -f "$STATE/$1" ] && [ "$(cat -- "$STATE/$1")" = "$2" ]
}

unmark() {
	rm -f -- "$STATE/$1"
}
