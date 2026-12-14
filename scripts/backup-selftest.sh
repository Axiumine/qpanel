#!/usr/bin/env bash
# backup-selftest.sh — ops/backup/backup.sh and master-key-backup.sh still do what they promise.
#
# No database, no network, no real key: pg_dump and age are shims on PATH (backup-test-lib.sh), the master key rings are
# made-up bytes. Every refusal is exercised, because a refusal that stopped firing looks exactly like a good run.
#
# shellcheck disable=SC2329  # the checks' helpers are run by name, through `check` and `refute`
set -uo pipefail

TEST_NAME='backup-selftest'
# shellcheck source=backup-test-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/backup-test-lib.sh"

# Nothing a run prints may hold the password in either spelling, the URL it came in, or the dumped data. A message may
# show the shape of a URL (`postgresql://user:password@host…`); `://qpanel_` is the start of one that was given.
quiet_about_secrets() {
	! output_has 'SENTINEL' && ! output_has '://qpanel_' && ! output_has "$PLAINTEXT_MARKER" && ! output_has "$FAKE_PRIVATE_KEY"
}

# Every backup, partial or finished, of the fixture's backup folder.
dumps() {
	find "$BACKUP_DIR" -maxdepth 1 -name '*.dump.age*' -printf '%f\n' 2> /dev/null | LC_ALL=C sort
}

no_dump_left() {
	[ -z "$(dumps)" ]
}

pg_dump_not_run() {
	[ ! -e "$FIX/log/pg_dump.log" ]
}

mode_of() {
	stat -c %a "$1"
}

log_has() {
	grep -qxF -- "$2" "$FIX/log/$1"
}

sandbox_lacks() {
	! grep -rqF -- "$1" "$FIX"
}

# expect_refusal <label> <exit code> <script> <args…>: the run ends with that code, says nothing secret, writes no dump.
expect_refusal() {
	local label="$1" code="$2"
	shift 2
	run "$@"
	check "$label: exit $code (got $RC)" equals "$RC" "$code"
	check "$label: no secret in the output" quiet_about_secrets
}

check 'backup.sh is executable' test -x "$OPS/backup.sh"
check 'master-key-backup.sh is executable' test -x "$OPS/master-key-backup.sh"

echo 'backup.sh — a good run'
make_fixture
standard_settings dev
run backup.sh dev
DUMP="$BACKUP_DIR/$(backup_name dev 20261128 031500)"
check "exit 0 (got $RC)" equals "$RC" 0
check 'the file is named qpanel_<env>-<UTC timestamp>.dump.age, and its signature is beside it' equals "$(dumps)" \
	"$(printf '%s\n%s' "$(backup_name dev 20261128 031500)" "$(backup_name dev 20261128 031500).sig")"
check 'the signature is mode 600' equals "$(mode_of "$DUMP.sig")" 600
allowed_signers_file "$FIX/allowed" dev
allowed_signers_file "$FIX/allowed-prod" prod
cat "$FIX/allowed-prod" >> "$FIX/allowed"
check 'the signature is by the fixture signer, for this environment' verify_signature_of "$FIX/allowed" dev "$DUMP"
refute 'and not valid for another environment, though the signer is listed for it' verify_signature_of "$FIX/allowed" prod "$DUMP"
allowed_signers_file "$FIX/stranger-allowed" dev "$FIX/stranger.key"
refute 'and not valid for a signer the list does not hold' verify_signature_of "$FIX/stranger-allowed" dev "$DUMP"
printf 'x' >> "$DUMP"
refute 'and not valid once one byte is added to the dump' verify_signature_of "$FIX/allowed" dev "$DUMP"
check 'the file is mode 600' equals "$(mode_of "$DUMP")" 600
check 'the folder it created is mode 700' equals "$(mode_of "$BACKUP_DIR")" 700
check 'it opens with the age header' equals "$(head -n 1 "$DUMP")" 'age-encryption.org/v1'
check 'the report names the file and the recipients count' output_has "ok qpanel_dev-20261128T031500Z.dump.age"
check 'the report counts two recipients, and says it signed' output_has '2 recipient(s), signed'
check 'no secret in the output' quiet_about_secrets
check 'pg_dump gets the custom format, no --file and no password argument' \
	log_has pg_dump.log 'argv: --format=custom --no-password --lock-wait-timeout=60s'
check 'pg_dump writes into a pipe' log_has pg_dump.log 'stdout_is_pipe=yes'
check 'pg_dump runs with umask 077' log_has pg_dump.log 'umask=0077'
check 'pg_dump gets the connection from the URL, as PG* variables' \
	log_has pg_dump.log 'PGHOST=db.example.test PGPORT=5432 PGUSER=qpanel_dev_backup PGDATABASE=qpanel_dev PGSSLMODE=disable'
check 'pg_dump gets the decoded password in its environment' log_has pg_dump.log 'pgpassword_matches=yes'
check 'age encrypts to every recipient, into a .partial file' \
	log_has age.log "argv: --encrypt -r $RECIPIENT_A -r $RECIPIENT_B -o $DUMP.partial"
check 'age reads from a pipe' log_has age.log 'stdin_is_pipe=yes stdin_is_file=no'
check 'age runs with umask 077' log_has age.log 'umask=0077'
check 'age is not given the database password or URL' log_has age-env.log 'mode=encrypt database_secret_in_environment=no'
check 'the sample was taken while the encrypted file was open' log_has age.log 'out_exists_while_in_flight=yes'
check 'no file held the plaintext while it was in flight' log_has age.log 'files_with_plaintext=0'
check 'no file holds the plaintext afterwards' sandbox_lacks "$PLAINTEXT_MARKER"
check 'no file holds the password' sandbox_lacks 'SENTINEL'
check 'the private work folder is removed' equals "$(find "$FIX/tmp" -mindepth 1 | wc -l)" 0

echo 'backup.sh — the URL alone decides where it connects'
make_fixture
standard_settings prod
export DATABASE_BACKUP_URL="postgres://qpanel_prod_backup:$PASSWORD_ENCODED@[::1]:6543/qpanel_prod"
export PGHOSTADDR=10.9.9.9 PGSERVICE=elsewhere PGOPTIONS='-c search_path=x' PGPORT=1 PGSSLMODE=require
run backup.sh prod
check "exit 0 (got $RC)" equals "$RC" 0
check 'an IPv6 host and a port are taken from the URL, and an inherited sslmode is dropped' \
	log_has pg_dump.log 'PGHOST=::1 PGPORT=6543 PGUSER=qpanel_prod_backup PGDATABASE=qpanel_prod PGSSLMODE='
check 'an inherited PGHOSTADDR, PGSERVICE or PGOPTIONS is dropped' log_has pg_dump.log 'PGHOSTADDR= PGSERVICE= PGOPTIONS='

echo 'backup.sh — recipients'
make_fixture
standard_settings dev
unset BACKUP_AGE_RECIPIENTS
expect_refusal 'no recipient' 2 backup.sh dev
check 'no recipient: pg_dump is never started' pg_dump_not_run
check 'no recipient: nothing is written, not even the folder' test ! -e "$BACKUP_DIR"
check 'no recipient: the message says so' output_has 'no age recipient is set'
export BACKUP_AGE_RECIPIENTS="$RECIPIENT_A $FAKE_PRIVATE_KEY"
expect_refusal 'a private key among the recipients' 2 backup.sh dev
check 'a private key: it says to remove it from the host' output_has 'remove it from this host'
check 'a private key: pg_dump is never started' pg_dump_not_run
export BACKUP_AGE_RECIPIENTS='age1tooshort'
expect_refusal 'a malformed recipient' 2 backup.sh dev
export BACKUP_AGE_RECIPIENTS='*'
expect_refusal 'a glob is not expanded into recipients' 2 backup.sh dev
unset BACKUP_AGE_RECIPIENTS
export BACKUP_AGE_RECIPIENTS_FILE="$FIX/missing-recipients"
expect_refusal 'a recipients file that does not exist' 2 backup.sh dev
printf '%s\n' "$RECIPIENT_A" > "$FIX/real-recipients"
ln -s "$FIX/real-recipients" "$FIX/linked-recipients"
export BACKUP_AGE_RECIPIENTS_FILE="$FIX/linked-recipients"
expect_refusal 'a recipients file that is a link' 2 backup.sh dev
printf '# the custodians\n\n  %s  \n%s\n%s' "$RECIPIENT_A" "$RECIPIENT_B" "$RECIPIENT_A" > "$FIX/recipients"
export BACKUP_AGE_RECIPIENTS_FILE="$FIX/recipients" BACKUP_AGE_RECIPIENTS="$RECIPIENT_B,$RECIPIENT_KEYRING"
run backup.sh dev
check "a recipients file plus the list: exit 0 (got $RC)" equals "$RC" 0
check 'comments are skipped and each recipient is used once' output_has '3 recipient(s)'

echo 'backup.sh — settings it refuses'
make_fixture
standard_settings dev
expect_refusal 'no argument' 1 backup.sh
expect_refusal 'two arguments' 1 backup.sh dev prod
expect_refusal 'an unknown environment' 1 backup.sh production
DATABASE_BACKUP_URL="$(backup_url prod)"
expect_refusal "another environment's URL" 2 backup.sh dev
export DATABASE_BACKUP_URL="postgresql://qpanel_dev_app:$PASSWORD_ENCODED@db.example.test/qpanel_dev"
expect_refusal 'the app role' 2 backup.sh dev
export DATABASE_BACKUP_URL="postgresql://qpanel_dev_migrator:$PASSWORD_ENCODED@db.example.test/qpanel_dev"
expect_refusal 'the migrator role' 2 backup.sh dev
check 'the migrator role: the message names the role it wants' output_has 'is not the qpanel_dev_backup role'
export DATABASE_BACKUP_URL="postgresql://qpanel_dev_backup:$PASSWORD_ENCODED@db.example.test/qpanel_prod"
expect_refusal "another environment's database" 2 backup.sh dev
export DATABASE_BACKUP_URL='postgresql://qpanel_dev_backup@db.example.test/qpanel_dev'
expect_refusal 'a URL with no password' 2 backup.sh dev
DATABASE_BACKUP_URL="$(backup_url dev)&host=elsewhere"
expect_refusal 'a query parameter other than sslmode' 2 backup.sh dev
export DATABASE_BACKUP_URL="mysql://qpanel_dev_backup:$PASSWORD_ENCODED@db.example.test/qpanel_dev"
expect_refusal 'a URL of another kind' 2 backup.sh dev
BAD_PASSWORD='SENTINEL%zz'
export DATABASE_BACKUP_URL="postgresql://qpanel_dev_backup:$BAD_PASSWORD@db.example.test/qpanel_dev"
expect_refusal 'a malformed escape' 2 backup.sh dev
BAD_PASSWORD='SENTINEL%0A'
export DATABASE_BACKUP_URL="postgresql://qpanel_dev_backup:$BAD_PASSWORD@db.example.test/qpanel_dev"
expect_refusal 'a newline in the password' 2 backup.sh dev
unset DATABASE_BACKUP_URL
expect_refusal 'no URL' 1 backup.sh dev
export DATABASE_MIGRATOR_URL="postgresql://qpanel_dev_migrator:$PASSWORD_ENCODED@db.example.test/qpanel_dev"
expect_refusal 'only a migrator URL in the environment' 1 backup.sh dev
check 'only a migrator URL: it is not read' output_has 'DATABASE_BACKUP_URL is not set'
unset DATABASE_MIGRATOR_URL
standard_settings dev
BACKUP_DIR='' expect_refusal 'no folder' 1 backup.sh dev
BACKUP_DIR='backups' expect_refusal 'a relative folder' 2 backup.sh dev
mkdir "$FIX/real-dir"
ln -s "$FIX/real-dir" "$FIX/linked-dir"
BACKUP_DIR="$FIX/linked-dir" expect_refusal 'a folder that is a link' 2 backup.sh dev
# The signing key (S-08): a dump nobody signed cannot be told from a planted one, so no key means no backup.
unset BACKUP_SIGNING_KEY
expect_refusal 'no signing key' 1 backup.sh dev
check 'no signing key: it says so' output_has 'BACKUP_SIGNING_KEY is not set'
check 'no signing key: pg_dump is never started' pg_dump_not_run
export BACKUP_SIGNING_KEY="$FIX/missing.key"
expect_refusal 'a signing key that is not there' 2 backup.sh dev
ln -s "$FIX/signing.key" "$FIX/linked.key"
export BACKUP_SIGNING_KEY="$FIX/linked.key"
expect_refusal 'a signing key that is a link' 2 backup.sh dev
cp "$FIX/signing.key" "$FIX/open.key"
chmod 644 "$FIX/open.key"
export BACKUP_SIGNING_KEY="$FIX/open.key"
expect_refusal 'a signing key others can read' 2 backup.sh dev
check 'a readable signing key: it says to chmod it' output_has 'chmod 600'
check 'none of these started pg_dump' pg_dump_not_run
export BACKUP_SIGNING_KEY="$FIX/signing.key"
BACKUP_KEEP_DAILY=0 expect_refusal 'keeping no day' 2 backup.sh dev
BACKUP_KEEP_WEEKLY=all expect_refusal 'a retention that is not a number' 2 backup.sh dev
QPANEL_BACKUP_TIMESTAMP='../../etc' expect_refusal 'a timestamp of another shape' 1 backup.sh dev
check 'none of these started pg_dump' pg_dump_not_run

echo 'backup.sh — the settings file'
make_fixture
export QPANEL_BACKUP_TIMESTAMP='20261128T031500Z'
unset BACKUP_DIR
mkdir -p "$HOME/.config/qpanel"
SETTINGS="$HOME/.config/qpanel/backup-dev.env"
printf '# settings\n\nDATABASE_BACKUP_URL="%s"\nBACKUP_AGE_RECIPIENTS=%s\n  BACKUP_DIR=%s\nBACKUP_SIGNING_KEY=%s\n' \
	"$(backup_url dev)" "'$RECIPIENT_A $RECIPIENT_B'" "$FIX/from-file" "$FIX/signing.key" > "$SETTINGS"
chmod 600 "$SETTINGS"
run backup.sh dev
check "the default file is read: exit 0 (got $RC)" equals "$RC" 0
check 'it writes where the file says' test -f "$FIX/from-file/$(backup_name dev 20261128 031500)"
check 'the settings file: no secret in the output' quiet_about_secrets
BACKUP_DIR="$FIX/from-environment" run backup.sh dev
check 'a value already in the environment wins over the file' test -f "$FIX/from-environment/$(backup_name dev 20261128 031500)"
export QPANEL_BACKUP_TIMESTAMP='20261129T031500Z'
chmod 640 "$SETTINGS"
expect_refusal 'a settings file its group can read' 2 backup.sh dev
chmod 600 "$SETTINGS"
printf 'PATH=/tmp/SENTINEL\n' >> "$SETTINGS"
expect_refusal 'a key the script does not read' 2 backup.sh dev
check 'a key the script does not read: it is named' output_has 'sets PATH'
printf 'DATABASE_MIGRATOR_URL=postgresql://qpanel_dev_migrator:%s@db.example.test/qpanel_dev\n' "$PASSWORD_ENCODED" > "$SETTINGS"
expect_refusal 'a settings file that holds a migrator URL' 2 backup.sh dev
check 'a settings file that holds a migrator URL: the key is named' output_has 'sets DATABASE_MIGRATOR_URL'
printf 'export DATABASE_BACKUP_URL=%s\n' "$(backup_url dev)" > "$SETTINGS"
expect_refusal 'a line that is not KEY=VALUE' 2 backup.sh dev
# shellcheck disable=SC2016  # the point: a `$(…)` that must reach the file as text and never run
printf 'BACKUP_DIR=$(touch %s/executed)\nDATABASE_BACKUP_URL=%s\nBACKUP_AGE_RECIPIENTS=%s\n' \
	"$FIX" "$(backup_url dev)" "$RECIPIENT_A" > "$SETTINGS"
expect_refusal 'a command in a value' 2 backup.sh dev
check 'a command in a value is never run' test ! -e "$FIX/executed"

echo 'backup.sh — failures keep nothing'
make_fixture
standard_settings dev
FAKE_PG_DUMP_FAIL=1 expect_refusal 'pg_dump fails' 3 backup.sh dev
check 'pg_dump fails: nothing is kept' no_dump_left
check "pg_dump fails: its message is forwarded with the password masked" output_has 'password was ***'
FAKE_PG_DUMP_LATE_FAIL=1 expect_refusal 'pg_dump fails after writing' 3 backup.sh dev
check 'pg_dump fails after writing: nothing is kept' no_dump_left
FAKE_AGE_FAIL=1 expect_refusal 'age fails (and pg_dump dies of the broken pipe)' 4 backup.sh dev
check 'age fails: nothing is kept' no_dump_left
check 'age fails: its message is forwarded' output_has 'age: error: boom'
FAKE_AGE_SHORT=1 expect_refusal 'a result too small' 5 backup.sh dev
check 'a result too small: nothing is kept' no_dump_left
FAKE_AGE_NO_HEADER=1 expect_refusal 'a result with no age header' 5 backup.sh dev
check 'a result with no age header: nothing is kept' no_dump_left
FAKE_AGE_DROP_RECIPIENT=1 expect_refusal 'a recipient missing from the header' 5 backup.sh dev
check 'a recipient missing from the header: nothing is kept' no_dump_left

echo 'backup.sh — an interrupted run keeps nothing'
make_fixture
standard_settings dev
FAKE_PG_DUMP_SLEEP=20 setsid "$OPS/backup.sh" dev > "$FIX/out" 2> "$FIX/err" &
for _ in {1..100}; do
	[ -s "$FIX/log/age.log" ] && grep -q 'files_with_plaintext' "$FIX/log/age.log" && break
	sleep 0.1
done
check 'the run is in the middle of the dump' test -n "$(dumps)"
# What systemd and a terminal do: the whole process group.
kill -TERM -- "-$!" 2> /dev/null
wait "$!" 2> /dev/null
check 'terminated: no partial file and no backup remain' no_dump_left
check 'terminated: the private work folder is removed' equals "$(find "$FIX/tmp" -mindepth 1 | wc -l)" 0

echo 'backup.sh — never overwrite, one run at a time, leftovers'
make_fixture
standard_settings dev
mkdir -p "$BACKUP_DIR"
DUMP="$BACKUP_DIR/$(backup_name dev 20261128 031500)"
echo 'keep me' > "$DUMP"
expect_refusal 'a file of the same second' 2 backup.sh dev
check 'a file of the same second is left as it was' equals "$(cat "$DUMP")" 'keep me'
check 'a file of the same second: pg_dump is never started' pg_dump_not_run
rm -f -- "$DUMP"
exec 8> "$BACKUP_DIR/.lock-dev"
flock -n 8
expect_refusal 'another run holds the lock' 9 backup.sh dev
check 'another run holds the lock: pg_dump is never started' pg_dump_not_run
exec 8>&-
: > "$BACKUP_DIR/$(backup_name dev 20261101 000000).partial"
: > "$BACKUP_DIR/$(backup_name prod 20261101 000000).partial"
run backup.sh dev
check "once the lock is free: exit 0 (got $RC)" equals "$RC" 0
check "a dead run's partial file of this environment is removed, another environment's is not" equals "$(dumps)" \
	"$(printf '%s\n%s\n%s' "$(backup_name dev 20261128 031500)" "$(backup_name dev 20261128 031500).sig" "$(backup_name prod 20261101 000000).partial")"

echo 'backup.sh — a signature that cannot be made'
make_fixture
standard_settings dev
printf 'not a key\n' > "$FIX/garbage.key"
chmod 600 "$FIX/garbage.key"
export BACKUP_SIGNING_KEY="$FIX/garbage.key"
run backup.sh dev
check "a key that cannot sign: exit 5 (got $RC)" equals "$RC" 5
check 'it says the dump could not be signed' output_has 'could not be signed'
check 'nothing is kept: no dump, no partial, no signature' equals "$(dumps)" ''
check 'no secret in the output' quiet_about_secrets

echo 'backup.sh — retention, 14 days and 8 weeks, by name'
make_fixture
standard_settings dev
mkdir -p "$BACKUP_DIR"
for i in {1..100}; do
	: > "$BACKUP_DIR/$(backup_name dev "$(date -u -d "2026-11-28 -$i days" +%Y%m%d)" 031500)"
done
: > "$BACKUP_DIR/$(backup_name dev 20261127 010000)"
OTHERS=(
	"$(backup_name prod 20200101 000000)"
	"qpanel_dev-20200101.dump.age"
	"$(backup_name dev 20200101 000000).bak"
	"qpanel_dev-master-key-20200101T000000Z.json.age"
	"copy-of-$(backup_name dev 20200101 000000)"
)
for name in "${OTHERS[@]}"; do : > "$BACKUP_DIR/$name"; done
# A pruned dump takes its signature with it; the signature of a dump that stays stays.
: > "$BACKUP_DIR/$(backup_name dev 20261127 010000).sig"
: > "$BACKUP_DIR/$(backup_name dev 20261120 031500).sig"
echo 'target' > "$FIX/link-target"
ln -s "$FIX/link-target" "$BACKUP_DIR/$(backup_name dev 20200102 000000)"
run backup.sh dev
check "exit 0 (got $RC)" equals "$RC" 0
# 2026-11-28 is a Saturday: 14 days back to the 15th, then the Sundays of the five older weeks of the eight.
EXPECTED="$(
	for day in 28 27 26 25 24 23 22 21 20 19 18 17 16 15 08 01; do backup_name dev "202611$day" 031500 && echo; done
	for day in 25 18 11; do backup_name dev "202610$day" 031500 && echo; done
)"
KEPT="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'qpanel_dev-????????T??????Z.dump.age' -printf '%f\n' | LC_ALL=C sort)"
check 'exactly the newest of 14 days and of 8 ISO weeks are kept' equals "$KEPT" "$(LC_ALL=C sort <<< "$EXPECTED")"
for name in "${OTHERS[@]}"; do
	check "untouched: $name" test -e "$BACKUP_DIR/$name"
done
check 'a link with a backup name is neither followed nor removed' test -L "$BACKUP_DIR/$(backup_name dev 20200102 000000)"
check 'what it pruned is reported' output_has "pruned $(backup_name dev 20261127 010000)"
check 'a pruned dump leaves no signature behind' test ! -e "$BACKUP_DIR/$(backup_name dev 20261127 010000).sig"
check 'the signature of a dump that is kept is kept' test -e "$BACKUP_DIR/$(backup_name dev 20261120 031500).sig"
export QPANEL_BACKUP_TIMESTAMP='20261128T041500Z' BACKUP_KEEP_DAILY=1 BACKUP_KEEP_WEEKLY=1
run backup.sh dev
KEPT="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name 'qpanel_dev-????????T??????Z.dump.age' -printf '%f\n')"
check 'keeping one day and one week leaves the newest only' equals "$KEPT" "$(backup_name dev 20261128 041500)"

echo 'backup.sh — retention fails after a good backup'
make_fixture
standard_settings dev
mkdir -p "$BACKUP_DIR"
STUCK="$(backup_name dev 20200101 000000)"
: > "$BACKUP_DIR/$STUCK"
cat > "$FIX/bin/rm" <<-SHIM
	#!/usr/bin/env bash
	case "\$*" in *$STUCK*) exit 1 ;; esac
	exec $(command -v rm) "\$@"
SHIM
chmod +x "$FIX/bin/rm"
BACKUP_KEEP_DAILY=1 BACKUP_KEEP_WEEKLY=1 expect_refusal 'a file that cannot be pruned' 6 backup.sh dev
check 'a file that cannot be pruned: the new backup is there' test -f "$BACKUP_DIR/$(backup_name dev 20261128 031500)"

# ── master-key-backup.sh ────────────────────────────────────────────────────────────────────────────────────────

# A made-up key: thirty-two letters k. Not a key of anything.
MADE_UP_KEY="$(printf 'k%.0s' {1..32} | base64)"
KEY_NAME='qpanel_dev-master-key-20261128T031500Z.json.age'

write_ring() {
	printf '{ "current": 1, "keys": { "1": "%s" } }\n' "$1" > "$QPANEL_MASTER_KEY_PATH"
	chmod 600 "$QPANEL_MASTER_KEY_PATH"
}

key_settings() {
	export QPANEL_MASTER_KEY_PATH="$FIX/master.key" MASTER_KEY_BACKUP_DIR="$FIX/keyrings"
	export MASTER_KEY_AGE_RECIPIENTS="$RECIPIENT_KEYRING" BACKUP_AGE_RECIPIENTS="$RECIPIENT_A $RECIPIENT_B"
	export QPANEL_BACKUP_TIMESTAMP='20261128T031500Z'
	write_ring "$MADE_UP_KEY"
}

quiet_about_the_key() {
	! output_has "$MADE_UP_KEY" && ! output_has 'kkkkkkkk'
}

no_key_backup_left() {
	[ -z "$(find "$FIX" -name '*-master-key-*.json.age*' -newer "$QPANEL_MASTER_KEY_PATH" 2> /dev/null)" ] && [ ! -e "$MASTER_KEY_BACKUP_DIR/$KEY_NAME" ]
}

echo 'master-key-backup.sh — a good run'
make_fixture
key_settings
mkdir -p "$MASTER_KEY_BACKUP_DIR"
chmod 700 "$MASTER_KEY_BACKUP_DIR"
OLD="$MASTER_KEY_BACKUP_DIR/qpanel_dev-master-key-20200101T000000Z.json.age"
: > "$OLD"
run master-key-backup.sh dev
check "exit 0 (got $RC)" equals "$RC" 0
check 'the file is named qpanel_<env>-master-key-<UTC timestamp>.json.age' test -f "$MASTER_KEY_BACKUP_DIR/$KEY_NAME"
check 'the file is mode 600' equals "$(mode_of "$MASTER_KEY_BACKUP_DIR/$KEY_NAME")" 600
check "it is encrypted to the key ring's recipient only" \
	log_has age.log "argv: --encrypt -r $RECIPIENT_KEYRING -o $MASTER_KEY_BACKUP_DIR/$KEY_NAME.partial"
check 'age reads the key file itself' log_has age.log 'stdin_is_pipe=no stdin_is_file=yes'
check 'age runs with umask 077' log_has age.log 'umask=0077'
check 'the report names the versions the ring holds' output_has 'versions 1, current 1'
check 'no key in the output' quiet_about_the_key
check 'the key file is the only file that holds the key' equals "$(grep -rlF -- "$MADE_UP_KEY" "$FIX")" "$QPANEL_MASTER_KEY_PATH"
check 'older key ring backups are never pruned' test -e "$OLD"
expect_refusal 'a key ring backup of the same second' 2 master-key-backup.sh dev

echo 'master-key-backup.sh — the key ring stays apart from the dumps'
make_fixture
key_settings
unset BACKUP_AGE_RECIPIENTS
expect_refusal "the dumps' recipients unknown" 2 master-key-backup.sh dev
export BACKUP_AGE_RECIPIENTS="$RECIPIENT_A $RECIPIENT_KEYRING"
expect_refusal 'a recipient that also opens the dumps' 2 master-key-backup.sh dev
printf '%s\n' "$RECIPIENT_KEYRING" > "$FIX/dump-recipients"
unset BACKUP_AGE_RECIPIENTS
BACKUP_AGE_RECIPIENTS_FILE="$FIX/dump-recipients" expect_refusal 'the same, from the recipients file' 2 master-key-backup.sh dev
export BACKUP_AGE_RECIPIENTS="$RECIPIENT_A"
MASTER_KEY_BACKUP_DIR="$BACKUP_DIR" expect_refusal "the dumps' folder" 2 master-key-backup.sh dev
MASTER_KEY_BACKUP_DIR="$BACKUP_DIR/keys" expect_refusal "a folder inside the dumps'" 2 master-key-backup.sh dev
MASTER_KEY_BACKUP_DIR="$FIX" expect_refusal "a folder around the dumps'" 2 master-key-backup.sh dev
mkdir -p "$BACKUP_DIR"
ln -s "$BACKUP_DIR" "$FIX/way-in"
MASTER_KEY_BACKUP_DIR="$FIX/way-in/keys" expect_refusal "the dumps' folder through a link" 2 master-key-backup.sh dev
MASTER_KEY_BACKUP_DIR='keyrings' expect_refusal 'a relative folder' 2 master-key-backup.sh dev
MASTER_KEY_AGE_RECIPIENTS='' expect_refusal 'no recipient' 2 master-key-backup.sh dev
MASTER_KEY_AGE_RECIPIENTS="$FAKE_PRIVATE_KEY" expect_refusal 'a private key as recipient' 2 master-key-backup.sh dev
check 'none of these started age' test ! -e "$FIX/log/age.log"
check 'none of these wrote a key ring backup' no_key_backup_left

echo 'master-key-backup.sh — the key file'
make_fixture
key_settings
chmod 640 "$QPANEL_MASTER_KEY_PATH"
expect_refusal 'a key file its group can read' 2 master-key-backup.sh dev
chmod 600 "$QPANEL_MASTER_KEY_PATH"
ln -s "$QPANEL_MASTER_KEY_PATH" "$FIX/linked.key"
QPANEL_MASTER_KEY_PATH="$FIX/linked.key" expect_refusal 'a key file that is a link' 2 master-key-backup.sh dev
QPANEL_MASTER_KEY_PATH="$FIX/absent.key" expect_refusal 'a key file that does not exist' 1 master-key-backup.sh dev
write_ring "${MADE_UP_KEY:0:20}"
expect_refusal 'a key of the wrong length' 2 master-key-backup.sh dev
check 'a key of the wrong length: nothing of it is printed' quiet_about_the_key
printf '{ "current": 1, "keys": { "1": "%s" ' "$MADE_UP_KEY" > "$QPANEL_MASTER_KEY_PATH"
expect_refusal 'a ring that is not JSON' 2 master-key-backup.sh dev
check 'a ring that is not JSON: nothing of it is printed' quiet_about_the_key
check 'none of these started age' test ! -e "$FIX/log/age.log"

echo 'master-key-backup.sh — failures keep nothing, and the settings file'
make_fixture
key_settings
FAKE_AGE_FAIL=1 expect_refusal 'age fails' 4 master-key-backup.sh dev
check 'age fails: nothing is kept' equals "$(find "$MASTER_KEY_BACKUP_DIR" -type f | wc -l)" 0
FAKE_AGE_NO_HEADER=1 expect_refusal 'a result with no age header' 5 master-key-backup.sh dev
check 'a result with no age header: nothing is kept' equals "$(find "$MASTER_KEY_BACKUP_DIR" -type f | wc -l)" 0
check 'the folder it created is mode 700' equals "$(mode_of "$MASTER_KEY_BACKUP_DIR")" 700
mkdir -p "$HOME/.config/qpanel"
printf 'QPANEL_MASTER_KEY_PATH=%s\nMASTER_KEY_BACKUP_DIR=%s\nMASTER_KEY_AGE_RECIPIENTS=%s\nBACKUP_AGE_RECIPIENTS=%s\n' \
	"$QPANEL_MASTER_KEY_PATH" "$FIX/from-file" "$RECIPIENT_KEYRING" "$RECIPIENT_A" > "$HOME/.config/qpanel/master-key-backup-dev.env"
chmod 600 "$HOME/.config/qpanel/master-key-backup-dev.env"
unset QPANEL_MASTER_KEY_PATH MASTER_KEY_BACKUP_DIR MASTER_KEY_AGE_RECIPIENTS BACKUP_AGE_RECIPIENTS BACKUP_DIR
# backup.sh's own file sits beside it and is not this script's business.
printf 'DATABASE_BACKUP_URL=%s\n' "$(backup_url dev)" > "$HOME/.config/qpanel/backup-dev.env"
chmod 600 "$HOME/.config/qpanel/backup-dev.env"
run master-key-backup.sh dev
check "its own settings file is read: exit 0 (got $RC)" equals "$RC" 0
check 'it writes where its file says' test -f "$FIX/from-file/$KEY_NAME"

finish
