#!/usr/bin/env bash
# restore-drill.sh [--allow-no-secrets] <qpanel_<env>-<timestamp>.dump.age> — proves that a backup can be restored.
#
# A backup nobody has restored is a hope. This restores one dump into a SCRATCH database and checks, in this order:
#   0. the dump's signature (<dump>.sig, made by backup.sh) is by a signer you list for that environment (S-08): `age` only keeps
#      a dump secret, anyone with the public recipient can make one, and nothing is decrypted or restored before this;
#   1. the scratch database's name says it is a scratch (never one of the four qpanel_<env>), the dump opens with the
#      identity you supply, `pg_restore --list` reads its table of contents, and that list holds only what a qPanel dump holds
#      (no event trigger, rule, policy, language, server, function outside the qpanel schema…);
#   2. the scratch database is empty;
#   3. what each table must hold is counted from the dump's own data, not from the database it will be restored into;
#   4. the whole dump restores (one transaction, stop at the first error);
#   5. every table has the rows the dump holds;
#   6. the backed-up master key ring decrypts a `secret` row of every key version and purpose, which is what shows
#      that the dump and the key ring are a pair (key-ring-check.mjs, which needs nothing but Node).
#
# ⚠️ The decrypted dump is read three times through a pipe and is never written to disk by this script. What it writes,
# in a private temporary folder, is table names, counts, and `secret` rows still encrypted. It prints names and
# numbers: never a row, a key, a password or a decrypted value. The scratch database receives all of the data, client
# data in clear and the secrets still encrypted: drop it when you are done.
#
# Settings (environment, or the settings file read as KEY=VALUE lines, mode 600, never executed):
#   DRILL_DATABASE_URL      postgresql://<role>:<password>@host:5432/qpanel_restore_drill?sslmode=disable
#                           a role that owns that EMPTY database (it creates the schema and the citext extension)
#   DRILL_ALLOWED_SIGNERS   an OpenSSH `allowed_signers` file: one line per backup host, principal and namespace
#                           qpanel-backup-<env>, kept where the backup host cannot write it (README, "Signing")
#   DRILL_IDENTITY_FILE     the age identity file that opens the dumps (the custodian's private key, supplied by you)
#   DRILL_KEY_RING_BACKUP   the qpanel_<env>-master-key-<timestamp>.json.age file made by master-key-backup.sh
#   DRILL_KEY_IDENTITY_FILE the age identity file that opens it (a different one)
# The settings file is QPANEL_DRILL_ENV_FILE, default ~/.config/qpanel/restore-drill.env.
# --allow-no-secrets: a dump with no `secret` row passes with the key ring checked for its shape only.
#
# Exit codes: 0 proven · 1 usage or a missing setting · 2 refused by a rule (no signature, a foreign entry) · 3 age, pg_restore or psql failed
#             5 a check failed (rows differ, a secret did not decrypt)
set -uo pipefail

PROG=restore-drill
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

ALLOW_NO_SECRETS=0
if [ "${1:-}" = '--allow-no-secrets' ]; then
	ALLOW_NO_SECRETS=1
	shift
fi
[ "$#" -eq 1 ] || die "$EX_USAGE" 'usage: restore-drill.sh [--allow-no-secrets] <dump.dump.age>'
DUMP="$1"

need_tools age ssh-keygen env pg_restore psql node awk cat sed grep stat mktemp head tr wc sort

umask 077

load_env_file "${QPANEL_DRILL_ENV_FILE:-${HOME:-/nonexistent}/.config/qpanel/restore-drill.env}" \
	DRILL_DATABASE_URL DRILL_ALLOWED_SIGNERS DRILL_IDENTITY_FILE DRILL_KEY_RING_BACKUP DRILL_KEY_IDENTITY_FILE

: "${DRILL_DATABASE_URL:=}" "${DRILL_ALLOWED_SIGNERS:=}" "${DRILL_IDENTITY_FILE:=}" "${DRILL_KEY_RING_BACKUP:=}" "${DRILL_KEY_IDENTITY_FILE:=}"
[ -n "$DRILL_DATABASE_URL" ] || die "$EX_USAGE" 'DRILL_DATABASE_URL is not set'
[ -n "$DRILL_ALLOWED_SIGNERS" ] || die "$EX_USAGE" 'DRILL_ALLOWED_SIGNERS is not set: a dump nobody vouches for is not restored'
[ -n "$DRILL_IDENTITY_FILE" ] || die "$EX_USAGE" 'DRILL_IDENTITY_FILE is not set'
[ -n "$DRILL_KEY_RING_BACKUP" ] || die "$EX_USAGE" 'DRILL_KEY_RING_BACKUP is not set'
[ -n "$DRILL_KEY_IDENTITY_FILE" ] || die "$EX_USAGE" 'DRILL_KEY_IDENTITY_FILE is not set'

# The files the drill reads. An identity is a private key: a file others can read is refused, and never opened here.
age_file() {
	local path="$1" what="$2"
	[ -f "$path" ] && [ ! -L "$path" ] || die "$EX_REFUSED" "$what is not a regular file, or is a link"
	[ "$(LC_ALL=C head -n 1 "$path" 2> /dev/null | tr -d '\0')" = "$LIB_AGE_MAGIC" ] || die "$EX_REFUSED" "$what is not an age file"
}
identity_file() {
	local path="$1" what="$2" mode
	[ -f "$path" ] && [ ! -L "$path" ] || die "$EX_REFUSED" "$what is not a regular file, or is a link"
	mode=$(stat -c %a "$path") || die "$EX_USAGE" "$what cannot be inspected"
	[ $((8#$mode & 8#077)) -eq 0 ] || die "$EX_REFUSED" "$what grants permissions to its group or to others; chmod 600 it"
}
age_file "$DUMP" 'the dump'

# 0. Who made it. Before anything is decrypted, parsed or restored: the environment comes from the name, the signature from the file
# beside it, and the signers from a file the backup host does not control.
dump_name="${DUMP##*/}"
[[ "$dump_name" =~ ^qpanel_(dev|test|staging|prod)-[0-9]{8}T[0-9]{6}Z\.dump\.age$ ]] \
	|| die "$EX_REFUSED" 'the dump is not named qpanel_<env>-<timestamp>.dump.age, so its environment is not known'
DUMP_ENV="${BASH_REMATCH[1]}"
[ -f "$DRILL_ALLOWED_SIGNERS" ] && [ ! -L "$DRILL_ALLOWED_SIGNERS" ] || die "$EX_REFUSED" 'DRILL_ALLOWED_SIGNERS is not a regular file, or is a link'
[ -f "$DUMP.sig" ] && [ ! -L "$DUMP.sig" ] || die "$EX_REFUSED" 'the dump has no signature beside it (<dump>.sig); nothing was opened'
verify_signature "$DRILL_ALLOWED_SIGNERS" "$DUMP_ENV" "$DUMP" \
	|| die "$EX_REFUSED" "no signer of DRILL_ALLOWED_SIGNERS signed this dump for $DUMP_ENV, or it was changed since; nothing was opened"
age_file "$DRILL_KEY_RING_BACKUP" 'DRILL_KEY_RING_BACKUP'
identity_file "$DRILL_IDENTITY_FILE" 'DRILL_IDENTITY_FILE'
identity_file "$DRILL_KEY_IDENTITY_FILE" 'DRILL_KEY_IDENTITY_FILE'

parse_database_url "$DRILL_DATABASE_URL" 'DRILL_DATABASE_URL'
# Parsed into PG* variables above: no later program needs the URL.
unset DRILL_DATABASE_URL
# The restore is destructive to whatever database it lands in: it must say, by its name, that it is a scratch.
if [[ "$URL_DATABASE" =~ ^qpanel_(dev|test|staging|prod)$ || "$URL_DATABASE" =~ _(dev|test|staging|prod)$ ]]; then
	die "$EX_REFUSED" 'the drill database carries an environment name; it must be a scratch database of its own'
fi
[[ "$URL_DATABASE" =~ (restore|drill|scratch) ]] || die "$EX_REFUSED" 'the drill database name must contain restore, drill or scratch'
[[ "$URL_DATABASE" =~ ^[a-z][a-z0-9_]{0,62}$ ]] || die "$EX_REFUSED" 'the drill database name must be lower-case letters, digits and underscores'

WORK="$(mktemp -d)" || die "$EX_USAGE" 'a private work directory cannot be created'
trap 'rm -rf -- "$WORK"' EXIT

PSQL=(psql --no-psqlrc --no-password --quiet --tuples-only --no-align --set ON_ERROR_STOP=1)

# Runs one SQL text against the scratch database; its answer on standard output, its messages scrubbed.
sql() {
	"${PSQL[@]}" -F ' ' 2> "$WORK/psql.err" <<< "$1"
	local status=$?
	[ "$status" -eq 0 ] || forward_messages "$WORK/psql.err"
	return "$status"
}

# `age -d -i <identity> <file>`, without the database password. Standard output carries the plaintext: only ever a
# pipe.
decrypt() {
	env -u PGPASSWORD age --decrypt -i "$1" "$2" 2> "$WORK/age.err"
}

# pg_restore may stop reading before the end of its input (`--list` needs the head of the archive only). What it leaves
# is read and thrown away, so that age is not killed by a broken pipe and reported as a failure to decrypt.
restore_from_pipe() {
	pg_restore "$@" 2> "$WORK/pg_restore.err"
	local code=$?
	cat > /dev/null
	return "$code"
}

# ── 1. the dump opens, and its table of contents reads ──────────────────────────────────────────────────────────
decrypt "$DRILL_IDENTITY_FILE" "$DUMP" | restore_from_pipe --list > "$WORK/toc.txt"
status=("${PIPESTATUS[@]}")
if [ "${status[0]}" -ne 0 ]; then
	forward_messages "$WORK/age.err"
	die "$EX_DUMP" 'the dump could not be decrypted with DRILL_IDENTITY_FILE'
fi
if [ "${status[1]}" -ne 0 ]; then
	forward_restore_messages "$WORK/pg_restore.err"
	die "$EX_DUMP" 'pg_restore could not read the dump'
fi

# S-08, the second line after the signature: a table of contents with an entry no qPanel dump has is not restored.
foreign=$(foreign_toc_kinds "$WORK/toc.txt" | tr '\n' ',' | sed 's/,$//')
[ -z "$foreign" ] || die "$EX_REFUSED" "the dump holds entries a qPanel dump never holds ($foreign); nothing was restored"

data_entries=$(grep -c ' TABLE DATA ' "$WORK/toc.txt")
sed -n -E 's/^[0-9]+; [0-9]+ [0-9]+ TABLE DATA ([a-z_][a-z0-9_]*) ([a-z_][a-z0-9_]*) [^ ]+$/\1 \2/p' "$WORK/toc.txt" | LC_ALL=C sort > "$WORK/tables.txt"
tables=$(wc -l < "$WORK/tables.txt")
[ "$tables" -gt 0 ] || die "$EX_VERIFY" 'the dump holds no table data'
[ "$tables" -eq "$data_entries" ] || die "$EX_VERIFY" 'the dump has a table whose name is not a plain identifier'

# ── 2. the scratch database is empty ────────────────────────────────────────────────────────────────────────────
leftovers=$(sql "SELECT (SELECT count(*) FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname !~ '^pg_toast' AND c.relkind IN ('r', 'p', 'v', 'm', 'S', 'f')) + (SELECT count(*) FROM pg_catalog.pg_namespace WHERE nspname = 'qpanel');") \
	|| die "$EX_DUMP" 'the scratch database cannot be queried'
[ "$leftovers" = '0' ] || die "$EX_REFUSED" 'the scratch database is not empty; drop it and create it again before a drill'

# ── 3. what the dump holds, read from the dump ──────────────────────────────────────────────────────────────────
decrypt "$DRILL_IDENTITY_FILE" "$DUMP" \
	| restore_from_pipe --data-only --file=- \
	| awk '
		!inside && /^COPY / { name = $2; gsub(/"/, "", name); rows = 0; inside = 1; next }
		inside && $0 == "\\." { print name, rows; inside = 0; next }
		inside { rows++ }
	' | LC_ALL=C sort > "$WORK/expected.txt"
status=("${PIPESTATUS[@]}")
if [ "${status[0]}" -ne 0 ] || [ "${status[1]}" -ne 0 ] || [ "${status[2]}" -ne 0 ]; then
	forward_messages "$WORK/age.err"
	forward_restore_messages "$WORK/pg_restore.err"
	die "$EX_DUMP" 'the dump could not be read for its row counts'
fi

# ── 4. restore, in one transaction ──────────────────────────────────────────────────────────────────────────────
decrypt "$DRILL_IDENTITY_FILE" "$DUMP" \
	| restore_from_pipe --dbname="$URL_DATABASE" --no-password --no-owner --no-privileges --single-transaction --exit-on-error
status=("${PIPESTATUS[@]}")
if [ "${status[0]}" -ne 0 ] || [ "${status[1]}" -ne 0 ]; then
	forward_messages "$WORK/age.err"
	forward_restore_messages "$WORK/pg_restore.err"
	die "$EX_DUMP" 'the restore failed; the scratch database is left as it is, drop it'
fi

# ── 5. the rows are there ───────────────────────────────────────────────────────────────────────────────────────
total=0
mismatches=0
while read -r schema table; do
	expected=$(awk -v key="$schema.$table" '$1 == key { print $2 }' "$WORK/expected.txt")
	# Every table of the contents list has a data block, empty or not. None found means the dump was not understood.
	[[ "$expected" =~ ^[0-9]+$ ]] || die "$EX_VERIFY" "the rows of $schema.$table could not be counted from the dump"
	actual=$(sql "SELECT count(*) FROM \"$schema\".\"$table\";") || die "$EX_DUMP" "the restored table $schema.$table cannot be counted"
	if [ "$actual" = "$expected" ]; then
		say "  $schema.$table: $actual rows"
	else
		say "  $schema.$table: MISMATCH, the dump holds $expected rows and the restored table $actual" >&2
		mismatches=$((mismatches + 1))
	fi
	[[ "$actual" =~ ^[0-9]+$ ]] && total=$((total + actual))
done < "$WORK/tables.txt"
[ "$mismatches" -eq 0 ] || die "$EX_VERIFY" "$mismatches table(s) differ from the dump"

# ── 6. the key ring opens the secrets ───────────────────────────────────────────────────────────────────────────
decrypt "$DRILL_KEY_IDENTITY_FILE" "$DRILL_KEY_RING_BACKUP" | node "$HERE/key-ring-check.mjs" ring > "$WORK/ring.txt" 2> "$WORK/ring.err"
status=("${PIPESTATUS[@]}")
if [ "${status[0]}" -ne 0 ]; then
	forward_messages "$WORK/age.err"
	die "$EX_DUMP" 'the key ring backup could not be decrypted with DRILL_KEY_IDENTITY_FILE'
fi
if [ "${status[1]}" -ne 0 ]; then
	cat "$WORK/ring.err" >&2
	die "$EX_VERIFY" 'the decrypted key ring backup is not a valid key ring'
fi
say "$(cat "$WORK/ring.txt")"

sql "SELECT DISTINCT ON (key_version, purpose) id, purpose, key_version, encode(iv, 'hex'), encode(ciphertext, 'hex'), encode(auth_tag, 'hex'), encode(wrapped_dek, 'hex') FROM qpanel.secret ORDER BY key_version, purpose, id;" > "$WORK/rows.txt" \
	|| die "$EX_DUMP" 'the restored secret table cannot be read'
if [ ! -s "$WORK/rows.txt" ]; then
	[ "$ALLOW_NO_SECRETS" -eq 1 ] || die "$EX_VERIFY" 'the dump holds no secret, so the pair of dump and key ring is not proven (--allow-no-secrets accepts that)'
	say "ok: $tables tables, $total rows match the dump; no secret to decrypt, the key ring was checked for its shape only"
	exit 0
fi

decrypt "$DRILL_KEY_IDENTITY_FILE" "$DRILL_KEY_RING_BACKUP" | node "$HERE/key-ring-check.mjs" secrets "$WORK/rows.txt" > "$WORK/secrets.txt" 2> "$WORK/secrets.err"
status=("${PIPESTATUS[@]}")
if [ "${status[0]}" -ne 0 ] || [ "${status[1]}" -ne 0 ]; then
	cat "$WORK/secrets.err" >&2
	die "$EX_VERIFY" 'the key ring backup does not decrypt the secrets of this dump: they are not a pair'
fi
say "$(cat "$WORK/secrets.txt")"
say "ok: $tables tables, $total rows match the dump. Drop the scratch database now."
