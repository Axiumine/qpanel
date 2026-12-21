#!/usr/bin/env bash
# rotate-selftest.sh — ops/rotate (master-key.sh, keygrip.sh) against a pretend host (scripts/ops-test-lib.sh): shims
# for systemd-run, systemctl, runuser, node (which plays qpanel-db-setup), age and curl. The key ring backup is the real
# ops/backup/master-key-backup.sh. No database, no Redis, no key of anyone: the "ring" is a file of three words.
set -uo pipefail

TEST_NAME=rotate-selftest
# shellcheck source=ops-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/ops-test-lib.sh"

RELEASE_NAME='20260101T000001Z-v1.0.0'

# A deployed host whose ring has no backup yet.
host() {
	make_fixture
	rm -f -- "$QPANEL_STATE_DIR/prod/ring-backed-up"
	fake_release "$RELEASE_NAME"
	echo '1 3' > "$FIX/ctl/secrets"
}

master() {
	run rotate/master-key.sh prod "$@"
}

keygrip() {
	run rotate/keygrip.sh prod "$@"
}

backups() {
	find "$FIX/ring-backups" -name 'qpanel_prod-master-key-*.json.age' | wc -l
}

# The ring is added to, backed up and applied: ready for rewrap.
rotated_host() {
	host
	master backup
	master add
	master restart
	[ "$RC" -eq 0 ] || fail 'fixture: a rotation up to the restart'
	clear_logs
}

# --- master key ------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: master key, the whole rotation"

host
master add
check 'add refuses a ring with no backup' equals "$RC" 2
check 'and says which step comes first' output_has 'run master-key.sh prod backup'
refute 'no version was added' test -e "$FIX/log/tool.log"

master backup
check 'backup writes one encrypted copy' equals "$RC/$(backups)" 0/1
check 'with the real backup script, as the key owner' logged runuser 'qpanel-resource: env -i'
check 'for the key this host rotates' logged runuser "QPANEL_MASTER_KEY_PATH=$KEY_FILE"
check 'it says to take the copy offline' output_has 'two offline places'

clear_logs
master add
check 'add succeeds' equals "$RC" 0
check 'the ring has the new version' equals "$(ring_field current)" 2
check 'with qpanel-db-setup, on that file' logged tool "master-key add-version --path $KEY_FILE"
check 'as the owner of the key' logged systemd-run '--uid=qpanel-resource --gid=qpanel-resource'
check 'with no inspector on a signal' logged systemd-run '/bin/node --disable-sigusr1 src/bin.mts master-key add-version'
check 'nor in the ring check of the backup' logged ring-check '--disable-sigusr1'
check 'which may write the key folder only' logged systemd-run "ReadWritePaths=$QPANEL_ETC/keys/prod"
refute 'add-version is given no env file' logged systemd-run 'EnvironmentFile='
check 'the new ring is backed up at once' equals "$(backups)" 2
refute 'nothing is restarted yet' logged systemctl restart

master rewrap
check 'rewrap waits for the restart' equals "$RC" 2
refute 'no secret was touched' logged tool rewrap

master restart
check 'restart succeeds' equals "$RC" 0
check 'only the service that reads the ring restarts' equals "$(restarted)" 'admin-authenticated-resource '

clear_logs
master rewrap
check 'rewrap succeeds' equals "$RC" 0
check 'it runs twice: the work, then the proof' equals "$(count_logged tool 'master-key rewrap')" 2
check 'with the app role of the shared env file, read by systemd' logged systemd-run "EnvironmentFile=$QPANEL_ETC/prod/shared.env"
refute 'with no write access to the key' logged systemd-run 'ReadWritePaths='
check 'it reports the proof' output_has 'verified: every secret is on version 2'

master retire 1
check 'retire asks for the offline copy to be confirmed' equals "$RC" 2
check 'and says why' output_has '--backup-stored-offline'
clear_logs
master retire 1 --backup-stored-offline
check 'retire succeeds' equals "$RC" 0
check 'the old version is gone' equals "$(ring_field versions)" 2
check 'the shortened ring is backed up, the older copies stay' equals "$(backups)" 3
check 'and the service restarts on it' equals "$(restarted)" 'admin-authenticated-resource '
check 'it says to keep every older backup' output_has 'KEEP every older one'
check 'no secret and no key is printed' no_secret_in_output
refute 'nor handed to a command line' grep -rqF -e "$SECRET_SENTINEL" -e "$RING_SENTINEL" "$FIX/log"

echo "$TEST_NAME: master key, failures"

# refused <label> <exit code> <text>
refused() {
	if [ "$RC" -eq "$2" ] && output_has "$3" && no_secret_in_output; then pass; else fail "$1 (exit $RC)"; fi
}

host
master backup
: > "$FIX/ctl/fail-age"
master add
refused 'a backup that fails after add' 7 'THE RING CHANGED AND IS NOT BACKED UP'
check 'the ring did change' equals "$(ring_field current)" 2
rm "$FIX/ctl/fail-age"
master restart
refused 'no restart on a ring with no backup' 2 'has no backup'
refute 'nothing restarted' logged systemctl restart
master backup
master restart
check 'once backed up, the rotation goes on' equals "$RC" 0

host
master backup
: > "$FIX/ctl/start-limit.$RESOURCE"
master restart
check 'restart works on a unit whose start limit is used up' equals "$RC" 0

host
: > "$FIX/ctl/start-limit.qpanel-authenticated-logout"
keygrip restart
check 'the cookie key restart too' equals "$RC" 0

host
master backup
order add-version fail-tool
master add
refused 'a failing add-version' 7 'the file is unchanged'
check 'one backup only' equals "$(backups)" 1

host
master backup
order "4143 $RELEASE_NAME" unhealthy
master add
refused 'add on a service that is already down' 2 'not healthy now'
refute 'the ring is untouched' logged tool add-version

host
master backup
master add
order "4143 $RELEASE_NAME" unhealthy
master restart
refused 'a service that does not come back on the new ring' 5 'is not healthy on this ring'
rm "$FIX/ctl/unhealthy"
master rewrap
refused 'no rewrap before a healthy restart' 2 'was not restarted on the ring'

rotated_host
order rewrap fail-tool
master rewrap
refused 'a rewrap that fails' 7 'Keep every key version'

rotated_host
: > "$FIX/ctl/rewrap-never-ends"
master rewrap
refused 'a second run that still finds work' 7 'still re-wrapped secrets'

rotated_host
: > "$FIX/ctl/secret-left-behind"
master rewrap
refused 'a secret left on the old version' 7 'some secrets are not on version 2'

rotated_host
: > "$FIX/ctl/secrets"
master rewrap
check 'a database with no secret verifies' equals "$RC" 0

rotated_host
master retire 1 --backup-stored-offline
refused 'retiring a version secrets still use' 7 'was not retired'
check 'nothing was backed up or restarted' equals "$(backups)/$(restarted)" 2/
check 'the ring still holds it' equals "$(ring_field versions)" '1, 2'

rotated_host
master rewrap
: > "$FIX/ctl/fail-age"
master retire 1 --backup-stored-offline
refused 'a backup that fails after retire' 7 'the shortened ring is NOT backed up'
refute 'no restart' logged systemctl 'restart'

host
master backup
sleep 0.01
touch "$KEY_FILE"
master restart
refused 'a ring changed by hand after its backup' 2 'has no backup'

host
chmod 640 "$KEY_FILE"
master backup
refused 'a key file others can read' 2 'grants permissions'

host
order "$KEY_FILE root" owner
master backup
refused 'a key file of another owner' 2 'not by qpanel'

host
rm "$HOST/etc/qpanel/keys/prod/master-key-backup.env"
master backup
refused 'no backup settings' 2 'master-key-backup.env is missing'

host
mkdir -p "$QPANEL_STATE_DIR"
exec {held}> "$QPANEL_STATE_DIR/ops.lock"
flock -n "$held"
master backup
check 'a rotation during a deploy is refused' equals "$RC" 9
keygrip rotate
check 'a cookie key change too' equals "$RC" 9
exec {held}>&-

host
order 1001 uid
master backup
check 'master-key.sh needs root' equals "$RC" 2
keygrip rotate
check 'keygrip.sh needs root' equals "$RC" 2

host
rm "$QPANEL_ROOT/current"
master backup
refused 'no deployed release' 2 'no deployed release'

for arguments in '' 'drop' 'add now' 'retire' 'retire zero --backup-stored-offline' 'retire 0 --backup-stored-offline'; do
	host
	# shellcheck disable=SC2086
	master $arguments
	if [ "$RC" -eq 1 ] && [ ! -e "$FIX/log/tool.log" ]; then pass; else fail "master-key arguments: '$arguments' (exit $RC)"; fi
done
run rotate/master-key.sh dev backup
check 'staging and prod only' equals "$RC" 1

echo "$TEST_NAME: master key, the first mint"

host
master mint
refused 'a ring is minted once' 2 'minted once'
rm "$KEY_FILE" "$QPANEL_ROOT/current"
QPANEL_RELEASE="$QPANEL_ROOT/releases/$RELEASE_NAME" master mint
check 'mint on a prepared release' equals "$RC" 0
check 'the ring exists' equals "$(ring_field current)" 1
check 'and is backed up' equals "$(backups)" 1

host
rm "$KEY_FILE"
: > "$FIX/ctl/fail-age"
master mint
refused 'a mint that cannot be backed up' 7 'minted and is NOT backed up'

# --- keygrip ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: cookie keys"

ORDERED='authenticated-logout admin-authenticated-authorization public-authorization '

host
keygrip rotate
check 'rotate succeeds' equals "$RC" 0
check 'one keygrip rotate' equals "$(cat "$FIX/log/tool.log")" 'keygrip rotate'
check 'with the shared env file, read by systemd' logged systemd-run "EnvironmentFile=$QPANEL_ETC/prod/shared.env"
check 'verifiers first, the signer of logins last' equals "$(restarted)" "$ORDERED"
refute 'the resource service, which reads no cookie key, stays up' logged systemctl "$RESOURCE"
refute 'nothing is left pending' test -e "$QPANEL_STATE_DIR/prod/keygrip-restart-pending"
check 'no secret is printed' no_secret_in_output

host
order "4142 $RELEASE_NAME" unhealthy
keygrip rotate
refused 'no rotation while a service is down' 2 'not healthy now'
refute 'the keys are untouched' test -e "$FIX/log/tool.log"

host
order '4142 qpanel-admin-authenticated-authorization' unhealthy-after-restart
keygrip rotate
refused 'a service that does not come back' 5 'do not rotate again'
check 'the restarts stop there' equals "$(restarted)" 'authenticated-logout admin-authenticated-authorization '
check 'it says which are on the new set' output_has 'on the new key set: qpanel-authenticated-logout.'
clear_logs
keygrip rotate
refused 'a second rotation before the first is everywhere' 2 'run keygrip.sh prod restart'
keygrip retire k1
refused 'a retire too' 2 'run keygrip.sh prod restart'
refute 'neither reached the keys' test -e "$FIX/log/tool.log"
rm "$FIX/ctl/unhealthy-after-restart"
keygrip restart
check 'restart finishes it' equals "$RC/$(restarted)" "0/$ORDERED"
refute 'restart changes no key' test -e "$FIX/log/tool.log"
keygrip rotate
check 'and rotating is possible again' equals "$RC" 0

host
order 'keygrip rotate' fail-tool
keygrip rotate
refused 'a rotate command that fails' 7 'Run keygrip.sh prod restart'
refute 'no restart by itself' logged systemctl restart
keygrip rotate
check 'the next change waits for the restart, whatever happened' equals "$RC" 2
keygrip restart
check 'which clears it' equals "$RC" 0

host
keygrip retire k1
check 'retire succeeds' equals "$RC" 0
check 'the id reaches the command' equals "$(cat "$FIX/log/tool.log")" 'keygrip retire k1'
check 'with the same restarts' equals "$(restarted)" "$ORDERED"

host
keygrip seed
check 'seed succeeds' equals "$RC" 0
refute 'seed restarts nothing' logged systemctl restart

for arguments in '' 'retire' 'retire 1' 'retire k1;id' 'rotate now' 'drop'; do
	host
	# shellcheck disable=SC2086
	keygrip $arguments
	if [ "$RC" -eq 1 ] && [ ! -e "$FIX/log/tool.log" ]; then pass; else fail "keygrip arguments: '$arguments' (exit $RC)"; fi
done

finish
