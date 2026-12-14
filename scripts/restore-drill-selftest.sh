#!/usr/bin/env bash
# restore-drill-selftest.sh — ops/backup/restore-drill.sh proves what it says, and key-ring-check.mjs reads the stored
# format of a secret.
#
# No database, no network, no key of anyone: age, pg_restore and psql are shims on PATH (backup-test-lib.sh). Node is
# the real one. A drill that passes when it should fail is worse than no drill, so every check it makes is broken once.
# Where `age` and `age-keygen` are installed, a last part encrypts and decrypts with them, under throwaway identities,
# through the three scripts; elsewhere that part is skipped and says so. pg_dump, pg_restore and psql stay shims.
#
# shellcheck disable=SC2329  # the checks' helpers are run by name, through `check` and `refute`
set -uo pipefail

TEST_NAME='restore-drill-selftest'
# shellcheck source=backup-test-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/backup-test-lib.sh"

command -v node > /dev/null 2>&1 || {
	echo "$TEST_NAME: node is required" >&2
	exit 1
}

# ── the known answer ────────────────────────────────────────────────────────────────────────────────────────────
# The vectors of qpanel-common's `test/secretCipher.test.mts`, computed outside the code that reads them (ADR-007):
# key version n is thirty-two bytes of n.
ID='0b8f2f3e-6f1d-4c1e-9a53-2d4f6a7b8c9d'
OTHER_ID='7c9e6679-7425-40de-944b-e07fc1f90ae7'
PURPOSE='db_account.password'
SECRET_TEXT='correct horse battery staple'
IV='a1a1a1a1a1a1a1a1a1a1a1a1'
CIPHERTEXT='2816c39ffa9fa756f778d214c9795a7ccccab1d0989c5e385319ecf99243c54b5e31fafb3bd04ecd6e'
TAG='b609240939c494b5fb03e7f26c556e46'
WRAPPED_V1='b1b1b1b1b1b1b1b1b1b1b1b170dc6c7b3dc57994f1b54332dd9e5d94bdb0c1fb8bb0f9eb07ca916f4db80c5edaa018502aa8590bdee0ef8c49f629da'
WRAPPED_V2='b2b2b2b2b2b2b2b2b2b2b2b2da3e715f17112383a9c313a2b2aff27c65703d87b1ea0c104a7973def0935c5e0eee9fb1567d583deaf8a14d0d85abb5'

key_of() {
	head -c 32 /dev/zero | tr '\0' "\\$1" | base64
}
KEY_1="$(key_of 001)"
KEY_2="$(key_of 002)"
KEY_3="$(key_of 003)"

ring_json() {
	printf '{ "current": 2, "keys": { "1": "%s", "2": "%s" } }\n' "$1" "$2"
}

row() {
	printf '%s %s %s %s %s %s %s\n' "$@"
}

good_rows() {
	row "$ID" "$PURPOSE" 1 "$IV" "$CIPHERTEXT" "$TAG" "$WRAPPED_V1"
	row "$ID" "$PURPOSE" 2 "$IV" "$CIPHERTEXT" "$TAG" "$WRAPPED_V2"
}

# Flips the last hex digit.
flipped() {
	local last="${1: -1}"
	printf '%s%s' "${1%?}" "$([ "$last" = '0' ] && echo 1 || echo 0)"
}

quiet_about_secrets() {
	! output_has "$SECRET_TEXT" && ! output_has "$KEY_1" && ! output_has "$KEY_2" && ! output_has "$KEY_3" &&
		! output_has 'SENTINEL' && ! output_has '://qpanel' && ! output_has "$PLAINTEXT_MARKER"
}

# check_ring <ring text> <args…>: runs key-ring-check.mjs; the status in $RC.
check_ring() {
	local ring="$1"
	shift
	printf '%s' "$ring" | node "$OPS/key-ring-check.mjs" "$@" > "$FIX/out" 2> "$FIX/err"
	RC=$?
}

echo 'key-ring-check.mjs — the stored format'
make_fixture
RING="$(ring_json "$KEY_1" "$KEY_2")"
check_ring "$RING" ring
check "a valid ring: exit 0 (got $RC)" equals "$RC" 0
check 'it names the versions and the current one' output_has 'key ring ok: versions 1,2, current 2'
check 'a valid ring: nothing secret printed' quiet_about_secrets
good_rows > "$FIX/rows"
check_ring "$RING" secrets "$FIX/rows"
check "the known answer decrypts: exit 0 (got $RC)" equals "$RC" 0
check 'it counts the secrets and their key versions' output_has 'decryption ok: 2 secret(s), key versions 1,2'
check 'the known answer: the plaintext is never printed' quiet_about_secrets
check_ring "$(ring_json "$KEY_3" "$KEY_2")" secrets "$FIX/rows"
check "a ring with another key: exit 1 (got $RC)" equals "$RC" 1
check 'it says which row, by id and key version' output_has "row $ID (key version 1) did not decrypt"
check 'it counts the failures' output_has '1 of 2 secret(s) did not decrypt'
check 'a ring with another key: nothing secret printed' quiet_about_secrets
check_ring "{ \"current\": 2, \"keys\": { \"2\": \"$KEY_2\" } }" secrets "$FIX/rows"
check "a key version the ring no longer holds: exit 1 (got $RC)" equals "$RC" 1

broken_row() {
	local label="$1"
	shift
	row "$@" > "$FIX/rows"
	check_ring "$RING" secrets "$FIX/rows"
	check "$label: exit 1 (got $RC)" equals "$RC" 1
	check "$label: nothing secret printed" quiet_about_secrets
}
broken_row 'a changed ciphertext' "$ID" "$PURPOSE" 2 "$IV" "$(flipped "$CIPHERTEXT")" "$TAG" "$WRAPPED_V2"
broken_row 'a changed IV' "$ID" "$PURPOSE" 2 "$(flipped "$IV")" "$CIPHERTEXT" "$TAG" "$WRAPPED_V2"
broken_row 'a changed tag' "$ID" "$PURPOSE" 2 "$IV" "$CIPHERTEXT" "$(flipped "$TAG")" "$WRAPPED_V2"
broken_row 'a short tag' "$ID" "$PURPOSE" 2 "$IV" "$CIPHERTEXT" "${TAG:0:16}" "$WRAPPED_V2"
broken_row 'a changed data key' "$ID" "$PURPOSE" 2 "$IV" "$CIPHERTEXT" "$TAG" "$(flipped "$WRAPPED_V2")"
broken_row "another row's id" "$OTHER_ID" "$PURPOSE" 2 "$IV" "$CIPHERTEXT" "$TAG" "$WRAPPED_V2"
broken_row 'another purpose' "$ID" 'app_database_user.password' 2 "$IV" "$CIPHERTEXT" "$TAG" "$WRAPPED_V2"
broken_row 'another key version' "$ID" "$PURPOSE" 1 "$IV" "$CIPHERTEXT" "$TAG" "$WRAPPED_V2"
broken_row 'a row id that is no UUID' 'x' "$PURPOSE" 2 "$IV" "$CIPHERTEXT" "$TAG" "$WRAPPED_V2"
broken_row 'a purpose of another shape' "$ID" 'password' 2 "$IV" "$CIPHERTEXT" "$TAG" "$WRAPPED_V2"
broken_row 'a field that is not hex' "$ID" "$PURPOSE" 2 "$IV" 'zz' "$TAG" "$WRAPPED_V2"
printf '%s\n' "$ID $PURPOSE 2" > "$FIX/rows"
check_ring "$RING" secrets "$FIX/rows"
check "a row with missing fields: exit 1 (got $RC)" equals "$RC" 1
: > "$FIX/rows"
check_ring "$RING" secrets "$FIX/rows"
check "no row at all proves nothing: exit 1 (got $RC)" equals "$RC" 1

bad_ring() {
	check_ring "$2" ring
	check "$1: exit 1 (got $RC)" equals "$RC" 1
	check "$1: nothing of it is printed" quiet_about_secrets
}
bad_ring 'a ring that is not JSON' "{ \"current\": 1, \"keys\": { \"1\": \"$KEY_1\" "
bad_ring 'a ring that is a list' "[\"$KEY_1\"]"
bad_ring 'a ring with no current version' "{ \"keys\": { \"1\": \"$KEY_1\" } }"
bad_ring 'a current version without a key' "{ \"current\": 2, \"keys\": { \"1\": \"$KEY_1\" } }"
bad_ring 'a version that is not a number' "{ \"current\": 1, \"keys\": { \"1\": \"$KEY_1\", \"01\": \"$KEY_2\" } }"
bad_ring 'a key that is not canonical base64' "{ \"current\": 1, \"keys\": { \"1\": \"${KEY_1%=}\" } }"
bad_ring 'a short key' '{ "current": 1, "keys": { "1": "AQEB" } }'
check_ring "$RING"
check "no command: exit 1 (got $RC)" equals "$RC" 1
check_ring "$RING" secrets
check "secrets without a rows file: exit 1 (got $RC)" equals "$RC" 1

# ── the drill ───────────────────────────────────────────────────────────────────────────────────────────────────

# encrypt <recipient> <file>: standard input into a fake age file, through a pipe, so that no plaintext file exists.
encrypt() {
	cat | "$FIX/bin/age" --encrypt -r "$1" -o "$2"
}

# A fake dump: a table of contents of four tables, then more than a pipe buffer of data.
fake_dump() {
	printf 'PGDMP-FAKE %s\n' "$PLAINTEXT_MARKER"
	printf 'TABLE qpanel %s %s\n' admin 1 secret 2 client 0 audit_event 5
	echo ENDTOC
	head -c 400000 /dev/zero | tr '\0' 'x' | fold -w 100
	echo
}

drill_fixture() {
	make_fixture
	printf '# public key: %s\nmade-up identity\n' "$RECIPIENT_A" > "$FIX/dump.identity"
	printf '# public key: %s\nmade-up identity\n' "$RECIPIENT_KEYRING" > "$FIX/key.identity"
	chmod 600 "$FIX/dump.identity" "$FIX/key.identity"
	DUMP="$FIX/$(backup_name prod 20261128 031500)"
	fake_dump | encrypt "$RECIPIENT_A" "$DUMP"
	sign_dump "$DUMP" prod
	allowed_signers_file "$FIX/allowed_signers" prod
	ring_json "$KEY_1" "$KEY_2" | encrypt "$RECIPIENT_KEYRING" "$FIX/keyring.age"
	good_rows > "$FIX/db/secret-rows"
	rm -f -- "$FIX/log"/*
	export DRILL_DATABASE_URL="postgresql://drill:$PASSWORD_ENCODED@db.example.test:5432/qpanel_restore_drill?sslmode=disable"
	export DRILL_ALLOWED_SIGNERS="$FIX/allowed_signers"
	export DRILL_IDENTITY_FILE="$FIX/dump.identity" DRILL_KEY_RING_BACKUP="$FIX/keyring.age" DRILL_KEY_IDENTITY_FILE="$FIX/key.identity"
}

drill() {
	run restore-drill.sh "$@"
}

restored() {
	grep -q -- '--dbname=' "$FIX/log/pg_restore.log" 2> /dev/null
}

not_restored() {
	! restored
}

database_not_touched() {
	[ ! -e "$FIX/log/psql.log" ] && not_restored
}

# expect <label> <exit code> <args of the drill…>
expect() {
	local label="$1" code="$2"
	shift 2
	drill "$@"
	check "$label: exit $code (got $RC)" equals "$RC" "$code"
	check "$label: no secret in the output" quiet_about_secrets
}

check 'restore-drill.sh is executable' test -x "$OPS/restore-drill.sh"

echo 'restore-drill.sh — a good drill'
drill_fixture
expect 'a good dump and its key ring' 0 "$DUMP"
for line in 'qpanel.admin: 1 rows' 'qpanel.secret: 2 rows' 'qpanel.client: 0 rows' 'qpanel.audit_event: 5 rows' \
	'key ring ok: versions 1,2, current 2' 'decryption ok: 2 secret(s), key versions 1,2' 'ok: 4 tables, 8 rows match the dump'; do
	check "reported: $line" output_has "$line"
done
check 'one transaction, stopping at the first error, into the scratch database, with no password argument' grep -qxF \
	'argv: --dbname=qpanel_restore_drill --no-password --no-owner --no-privileges --single-transaction --exit-on-error' "$FIX/log/pg_restore.log"
check 'pg_restore reads a pipe every time' equals "$(grep -c '^stdin_is_pipe=yes$' "$FIX/log/pg_restore.log")" 3
check 'no file held the decrypted dump at any point' equals "$(grep '^files_with_plaintext=' "$FIX/log/pg_restore.log" | sort -u)" 'files_with_plaintext=0'
check 'no file holds the decrypted dump afterwards' equals "$(grep -rlF -- "$PLAINTEXT_MARKER" "$FIX" | wc -l)" 0
check 'psql gets the password in its environment' grep -qxF 'pgpassword_matches=yes PGDATABASE=qpanel_restore_drill' "$FIX/log/psql.log"
refute 'psql gets no password in its arguments' grep -qF 'SENTINEL' "$FIX/log/psql.log"
check 'age is never given the database password or URL' equals "$(sort -u "$FIX/log/age-env.log")" \
	'mode=decrypt database_secret_in_environment=no'
check 'the private work folder is removed' equals "$(find "$FIX/tmp" -mindepth 1 | wc -l)" 0
check 'it says to drop the scratch database' output_has 'Drop the scratch database now'

echo 'restore-drill.sh — who made the dump (S-08)'
nothing_opened() {
	[ ! -e "$FIX/log/age-env.log" ] && [ ! -e "$FIX/log/pg_restore.log" ] && [ ! -e "$FIX/log/psql.log" ]
}
drill_fixture
rm -f -- "$DUMP.sig"
expect 'a dump with no signature' 2 "$DUMP"
check 'it says there is none' output_has 'has no signature beside it'
check 'nothing was decrypted, read or restored' nothing_opened
drill_fixture
printf 'x' >> "$DUMP"
expect 'a dump changed after it was signed' 2 "$DUMP"
check 'it says no signer vouches for it' output_has 'no signer of DRILL_ALLOWED_SIGNERS signed this dump for prod'
check 'nothing was decrypted, read or restored' nothing_opened
drill_fixture
sign_dump "$DUMP" prod "$FIX/stranger.key"
expect 'a dump signed by a key the list does not hold' 2 "$DUMP"
check 'nothing was decrypted, read or restored' nothing_opened
drill_fixture
sign_dump "$DUMP" staging
expect 'a staging signature on a prod dump' 2 "$DUMP"
check 'nothing was decrypted, read or restored' nothing_opened
drill_fixture
allowed_signers_file "$FIX/allowed_signers" staging
expect 'a list that holds the signer for another environment only' 2 "$DUMP"
check 'nothing was decrypted, read or restored' nothing_opened
drill_fixture
ln -s "$DUMP.sig" "$FIX/linked.sig"
mv "$DUMP.sig" "$DUMP.real"
ln -s "$DUMP.real" "$DUMP.sig"
expect 'a signature that is a link' 2 "$DUMP"
drill_fixture
unset DRILL_ALLOWED_SIGNERS
expect 'no list of signers' 1 "$DUMP"
check 'it says which setting' output_has 'DRILL_ALLOWED_SIGNERS is not set'
check 'nothing was decrypted, read or restored' nothing_opened
drill_fixture
DRILL_ALLOWED_SIGNERS="$FIX/nope" expect 'a list that is not there' 2 "$DUMP"
drill_fixture
mv "$DUMP" "$FIX/qpanel_prod-latest.dump.age"
mv "$DUMP.sig" "$FIX/qpanel_prod-latest.dump.age.sig"
expect 'a dump whose name does not say its environment and time' 2 "$FIX/qpanel_prod-latest.dump.age"
check 'it says so' output_has 'is not named qpanel_<env>-<timestamp>.dump.age'

echo 'restore-drill.sh — what a qPanel dump holds (S-08)'
for ok_entry in \
	'400; 1255 1 FUNCTION qpanel audit_secret_change() qpanel_prod_migrator' \
	'401; 2620 1 TRIGGER qpanel secret secret_audit_created qpanel_prod_migrator' \
	'402; 1247 1 TYPE qpanel environment qpanel_prod_migrator' \
	'403; 2615 1 SCHEMA - qpanel qpanel_prod_migrator' \
	'404; 3079 1 EXTENSION - citext ' \
	'405; 0 0 COMMENT - EXTENSION citext ' \
	'406; 0 0 ACL qpanel TABLE audit_event qpanel_prod_migrator' \
	'407; 0 0 DEFAULT ACL - DEFAULT PRIVILEGES FOR TABLES qpanel_prod_migrator' \
	'408; 0 0 ENCODING - ENCODING ' \
	'409; 0 0 SEARCHPATH - SEARCHPATH ' \
	'410; 2606 1 FK CONSTRAINT qpanel domain domain_client_fk qpanel_prod_migrator' \
	'411; 1259 1 SEQUENCE OWNED BY qpanel audit_event_id_seq qpanel_prod_migrator' \
	'412; 2606 1 INDEX qpanel domain_name_idx qpanel_prod_migrator'; do
	drill_fixture
	FAKE_TOC_EXTRA="$ok_entry" expect "an entry a qPanel dump holds (${ok_entry#*; * * })" 0 "$DUMP"
done
for foreign in \
	'500; 0 0 EVENT TRIGGER - log_ddl postgres' \
	'501; 1255 1 FUNCTION public run_anything() postgres' \
	'502; 2620 1 TRIGGER public t x postgres' \
	'503; 0 0 RULE qpanel secret r1 postgres' \
	'504; 0 0 POLICY qpanel secret p1 postgres' \
	'505; 0 0 SERVER - remote postgres' \
	'506; 0 0 FOREIGN DATA WRAPPER - fdw postgres' \
	'507; 0 0 PUBLICATION - pub postgres' \
	'508; 0 0 SUBSCRIPTION - sub postgres' \
	'509; 0 0 PROCEDURAL LANGUAGE - plperlu postgres' \
	'510; 0 0 CAST pg_catalog CAST (a AS b) postgres' \
	'511; 0 0 OPERATOR qpanel + postgres' \
	'512; 0 0 AGGREGATE qpanel agg postgres' \
	'513; 0 0 PROCEDURE qpanel proc() postgres' \
	'514; 0 0 SCHEMA - evil postgres' \
	'515; 0 0 EXTENSION - plpython3u postgres' \
	'516; 0 0 TYPE public sneaky postgres' \
	'not a toc line at all'; do
	drill_fixture
	FAKE_TOC_EXTRA="$foreign" expect "an entry no qPanel dump holds (${foreign:0:40})" 2 "$DUMP"
	check 'it says the dump holds entries it never holds' output_has 'holds entries a qPanel dump never holds'
	check 'nothing was restored' not_restored
done
drill_fixture
FAKE_TOC_EXTRA=$'500; 0 0 EVENT TRIGGER - x postgres\n501; 0 0 SERVER - y postgres' expect 'two foreign entries' 2 "$DUMP"
check 'both kinds are named, once each' output_has '(EVENT,SERVER)'

echo 'restore-drill.sh — the settings file, and a pg_restore that stops reading early'
drill_fixture
mkdir -p "$HOME/.config/qpanel"
printf 'DRILL_DATABASE_URL=%s\nDRILL_IDENTITY_FILE=%s\nDRILL_KEY_RING_BACKUP=%s\nDRILL_KEY_IDENTITY_FILE=%s\n' \
	"'$DRILL_DATABASE_URL'" "$DRILL_IDENTITY_FILE" "$DRILL_KEY_RING_BACKUP" "$DRILL_KEY_IDENTITY_FILE" > "$HOME/.config/qpanel/restore-drill.env"
chmod 600 "$HOME/.config/qpanel/restore-drill.env"
unset DRILL_DATABASE_URL DRILL_IDENTITY_FILE DRILL_KEY_RING_BACKUP DRILL_KEY_IDENTITY_FILE
expect 'settings from the default file' 0 "$DUMP"
# An empty scratch database again.
rm -f -- "$FIX/db/state"
FAKE_LIST_STOPS_EARLY=1 expect 'the list step leaves most of the dump unread (age must not get a broken pipe)' 0 "$DUMP"

echo 'restore-drill.sh — a restore that is not the dump'
drill_fixture
FAKE_RESTORE_DROP=audit_event expect 'a table with a row missing' 5 "$DUMP"
check 'the table and both counts are named' output_has 'qpanel.audit_event: MISMATCH, the dump holds 5 rows and the restored table 4'
drill_fixture
FAKE_DATA_MISSING=client expect 'a table whose data cannot be counted' 5 "$DUMP"
check 'it fails closed' output_has 'the rows of qpanel.client could not be counted from the dump'
drill_fixture
FAKE_RESTORE_FAIL=1 expect 'a restore that fails' 3 "$DUMP"
check 'its message is forwarded with the password masked' output_has '(password ***)'

# S-33: pg_restore quotes the failing row after its own line; the row is data of the dump and goes nowhere.
drill_fixture
FAKE_RESTORE_FAIL=copy expect 'a restore that fails on a COPY' 3 "$DUMP"
check 'its own line is forwarded' output_has 'pg_restore: error: COPY failed for table "client"'
refute 'the row quoted in CONTEXT is not' output_has 'ROW-DATA-MARKER'
refute 'the name in that row is not' output_has 'Mario Rossi'
refute 'the key in DETAIL is not' output_has 'already exists.'
refute 'the statement after "Command was" is not forwarded' output_has 'INSERT INTO client'
check 'the second line of pg_restore is' output_has 'pg_restore: error: could not execute query: ERROR:  invalid input'
drill_fixture
printf 'PGDMP-FAKE %s\n' "$PLAINTEXT_MARKER" | encrypt "$RECIPIENT_A" "$DUMP"
sign_dump "$DUMP" prod
expect 'a dump with no table data' 5 "$DUMP"
drill_fixture
printf 'PGDMP-FAKE x\nTABLE qpanel Odd 1\n' | encrypt "$RECIPIENT_A" "$DUMP"
sign_dump "$DUMP" prod
expect 'a table whose name is not a plain identifier' 5 "$DUMP"

echo 'restore-drill.sh — the scratch database'
drill_fixture
FAKE_DB_PREEXISTING=1 expect 'a database that is not empty' 2 "$DUMP"
check 'a database that is not empty: nothing is restored into it' not_restored
for name in qpanel_dev qpanel_test qpanel_staging qpanel_prod restore_prod qpanel_copy 'Restore'; do
	drill_fixture
	DRILL_DATABASE_URL="postgresql://drill:$PASSWORD_ENCODED@db.example.test/$name" expect "the database $name" 2 "$DUMP"
	check "the database $name is never touched" database_not_touched
done
for name in qpanel_restore_drill scratch_1; do
	drill_fixture
	DRILL_DATABASE_URL="postgresql://drill:$PASSWORD_ENCODED@db.example.test/$name" expect "the database $name" 0 "$DUMP"
done

echo 'restore-drill.sh — the files and identities'
drill_fixture
expect 'no argument' 1
DRILL_DATABASE_URL='' expect 'no database URL' 1 "$DUMP"
DRILL_IDENTITY_FILE='' expect 'no identity' 1 "$DUMP"
DRILL_KEY_RING_BACKUP='' expect 'no key ring backup' 1 "$DUMP"
DRILL_KEY_IDENTITY_FILE='' expect 'no key ring identity' 1 "$DUMP"
expect 'a dump that does not exist' 2 "$FIX/absent.dump.age"
echo 'plain' > "$FIX/plain.dump.age"
expect 'a dump that is not an age file' 2 "$FIX/plain.dump.age"
DRILL_KEY_RING_BACKUP="$FIX/plain.dump.age" expect 'a key ring backup that is not an age file' 2 "$DUMP"
chmod 644 "$FIX/dump.identity"
expect 'an identity others can read' 2 "$DUMP"
chmod 600 "$FIX/dump.identity"
ln -s "$FIX/key.identity" "$FIX/linked.identity"
DRILL_KEY_IDENTITY_FILE="$FIX/linked.identity" expect 'an identity that is a link' 2 "$DUMP"
DRILL_IDENTITY_FILE="$FIX/key.identity" expect 'an identity that does not open the dump' 3 "$DUMP"
check 'an identity that does not open the dump: the database is never touched' database_not_touched
DRILL_KEY_IDENTITY_FILE="$FIX/dump.identity" expect 'an identity that does not open the key ring' 3 "$DUMP"

echo 'restore-drill.sh — the key ring and the secrets'
drill_fixture
ring_json "$KEY_3" "$KEY_2" | encrypt "$RECIPIENT_KEYRING" "$FIX/keyring.age"
expect 'a key ring that is not the pair of the dump' 5 "$DUMP"
check 'it says they are not a pair' output_has 'they are not a pair'
echo 'not a ring' | encrypt "$RECIPIENT_KEYRING" "$FIX/keyring.age"
rm -f -- "$FIX/db/state"
expect 'a key ring backup that holds no ring' 5 "$DUMP"
drill_fixture
: > "$FIX/db/secret-rows"
expect 'a dump with no secret' 5 "$DUMP"
drill_fixture
: > "$FIX/db/secret-rows"
expect 'a dump with no secret, accepted on request' 0 --allow-no-secrets "$DUMP"
check 'it says what was not proven' output_has 'no secret to decrypt'

# ── the real age ────────────────────────────────────────────────────────────────────────────────────────────────

REAL_AGE="$(PATH="$BASE_PATH" command -v age || true)"
REAL_KEYGEN="$(PATH="$BASE_PATH" command -v age-keygen || true)"

# opens <identity> <file>: whether the real age decrypts the file with it.
opens() {
	"$REAL_AGE" --decrypt -i "$1" "$2" > /dev/null 2>&1
}

real_age_round_trip() {
	make_fixture
	# Without the shim, `age` is the real one, for the scripts too.
	rm -f -- "$FIX/bin/age"
	(umask 077 && "$REAL_KEYGEN" -o "$FIX/dumps.identity" 2> /dev/null && "$REAL_KEYGEN" -o "$FIX/keyring.identity" 2> /dev/null)
	local dumps_recipient keyring_recipient dump ring_backup
	dumps_recipient="$("$REAL_KEYGEN" -y "$FIX/dumps.identity")"
	keyring_recipient="$("$REAL_KEYGEN" -y "$FIX/keyring.identity")"
	# A pg_dump whose output the shim pg_restore can read.
	{
		echo '#!/usr/bin/env bash'
		declare -f fake_dump
		echo fake_dump
	} > "$FIX/bin/pg_dump"

	standard_settings dev
	export BACKUP_AGE_RECIPIENTS="$dumps_recipient"
	run backup.sh dev
	check "backup.sh: exit 0 (got $RC)" equals "$RC" 0
	dump="$BACKUP_DIR/$(backup_name dev 20261128 031500)"
	check 'the dump decrypts to exactly what pg_dump wrote' equals \
		"$("$REAL_AGE" --decrypt -i "$FIX/dumps.identity" "$dump" | sha256sum)" "$(fake_dump | sha256sum)"
	refute 'the key ring identity does not open the dump' opens "$FIX/keyring.identity" "$dump"

	export QPANEL_MASTER_KEY_PATH="$FIX/master.key" MASTER_KEY_BACKUP_DIR="$FIX/keyrings"
	export MASTER_KEY_AGE_RECIPIENTS="$keyring_recipient"
	(umask 077 && ring_json "$KEY_1" "$KEY_2" > "$QPANEL_MASTER_KEY_PATH")
	run master-key-backup.sh dev
	check "master-key-backup.sh: exit 0 (got $RC)" equals "$RC" 0
	ring_backup="$MASTER_KEY_BACKUP_DIR/qpanel_dev-master-key-20261128T031500Z.json.age"
	check 'the key ring decrypts to the key file, byte for byte' cmp -s \
		<("$REAL_AGE" --decrypt -i "$FIX/keyring.identity" "$ring_backup") "$QPANEL_MASTER_KEY_PATH"
	refute 'the dumps identity does not open the key ring' opens "$FIX/dumps.identity" "$ring_backup"

	good_rows > "$FIX/db/secret-rows"
	# The signature backup.sh made, checked against the key it signed with: the whole chain with nothing pretended.
	allowed_signers_file "$FIX/allowed_signers" dev
	export DRILL_ALLOWED_SIGNERS="$FIX/allowed_signers"
	export DRILL_DATABASE_URL="postgresql://drill:$PASSWORD_ENCODED@db.example.test/qpanel_restore_drill"
	export DRILL_IDENTITY_FILE="$FIX/dumps.identity" DRILL_KEY_RING_BACKUP="$ring_backup"
	export DRILL_KEY_IDENTITY_FILE="$FIX/keyring.identity"
	expect 'the drill over the files the real age wrote' 0 "$dump"
	rm -f -- "$FIX/db/state"
	FAKE_LIST_STOPS_EARLY=1 expect 'the real age, and a list step that stops early' 0 "$dump"
	check 'no file holds the decrypted dump' equals "$(grep -rlF -- "$PLAINTEXT_MARKER" "$FIX" | wc -l)" 0
}

echo 'the three scripts with the real age'
if [ -n "$REAL_AGE" ] && [ -n "$REAL_KEYGEN" ]; then
	real_age_round_trip
else
	skip 'encrypt and decrypt with the real age (age and age-keygen are not both on PATH)'
fi

finish
