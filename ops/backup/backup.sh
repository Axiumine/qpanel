#!/usr/bin/env bash
# backup.sh <dev|test|staging|prod> — one encrypted dump of qpanel_<env>.
#
#   pg_dump --format=custom  |  age -r <recipient>…  >  qpanel_<env>-<UTC timestamp>.dump.age   (+ .dump.age.sig, S-08)
#
# ⚠️ The plaintext exists only in the pipe between the two programs: pg_dump writes to its standard output (never
# --file) and age reads its standard input, so no plaintext file is ever created, and no private key is on this host:
# age is given public recipients only, and a private key among them is refused. The dump cannot be opened here; the
# restore drill (restore-drill.sh) is what proves it can be opened at all.
#
# The dump is made as the environment's BACKUP role (ADR-030): it reads every table and sequence, Kysely's two included,
# and can change nothing, so this host holds no password that can. Neither the migrator nor the app role is accepted.
# The URL comes from the environment or from the settings file below, is parsed here, and reaches pg_dump as PG*
# variables, so it is on no command line and in no message.
#
# Settings (environment, or the settings file, which is read as KEY=VALUE lines and never executed):
#   DATABASE_BACKUP_URL        postgresql://qpanel_<env>_backup:<password>@host:5432/qpanel_<env>?sslmode=disable
#   BACKUP_DIR                 absolute path, owned by this user, on another disk or host than the database
#   BACKUP_SIGNING_KEY         the OpenSSH private key (ed25519, no passphrase, mode 600) that signs each dump (S-08); the public
#                              half goes, as one line of `allowed_signers`, to the host that restores (README, "Signing")
#   BACKUP_AGE_RECIPIENTS      one or more age1… public keys, separated by spaces or commas
#   BACKUP_AGE_RECIPIENTS_FILE a file of age1… public keys, one per line (added to the list above)
#   BACKUP_KEEP_DAILY          days kept (default 14)
#   BACKUP_KEEP_WEEKLY         weeks kept (default 8)
# The settings file is QPANEL_BACKUP_ENV_FILE, default ~/.config/qpanel/backup-<env>.env, and must be mode 600.
#
# Exit codes: 0 done · 1 usage or a missing setting · 2 refused by a rule · 3 pg_dump failed · 4 age failed
#             5 the result failed its checks · 6 backup done but the retention step failed · 9 another run holds the lock
set -uo pipefail

PROG=backup
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

# A dump of an empty database is several kilobytes; anything under this is an error, not a backup.
MIN_BYTES=1024

[ "$#" -eq 1 ] || die "$EX_USAGE" 'usage: backup.sh <dev|test|staging|prod>'
ENV_NAME="$1"
valid_env "$ENV_NAME" || die "$EX_USAGE" 'the environment must be dev, test, staging or prod'

need_tools pg_dump age ssh-keygen env flock stat date mktemp sed head tr wc sort sync

umask 077

load_env_file "${QPANEL_BACKUP_ENV_FILE:-${HOME:-/nonexistent}/.config/qpanel/backup-$ENV_NAME.env}" \
	DATABASE_BACKUP_URL BACKUP_DIR BACKUP_SIGNING_KEY BACKUP_AGE_RECIPIENTS BACKUP_AGE_RECIPIENTS_FILE BACKUP_KEEP_DAILY BACKUP_KEEP_WEEKLY

: "${DATABASE_BACKUP_URL:=}" "${BACKUP_DIR:=}" "${BACKUP_SIGNING_KEY:=}" "${BACKUP_AGE_RECIPIENTS:=}" "${BACKUP_AGE_RECIPIENTS_FILE:=}"
: "${BACKUP_KEEP_DAILY:=14}" "${BACKUP_KEEP_WEEKLY:=8}"

[ -n "$DATABASE_BACKUP_URL" ] || die "$EX_USAGE" 'DATABASE_BACKUP_URL is not set'
[ -n "$BACKUP_DIR" ] || die "$EX_USAGE" 'BACKUP_DIR is not set'
[[ "$BACKUP_DIR" == /* ]] || die "$EX_REFUSED" 'BACKUP_DIR must be an absolute path'
[ -n "$BACKUP_SIGNING_KEY" ] || die "$EX_USAGE" 'BACKUP_SIGNING_KEY is not set: a dump nobody signed cannot be told from a planted one'
[ -f "$BACKUP_SIGNING_KEY" ] && [ ! -L "$BACKUP_SIGNING_KEY" ] && [ -r "$BACKUP_SIGNING_KEY" ] \
	|| die "$EX_REFUSED" 'BACKUP_SIGNING_KEY must be a readable regular file, not a link'
[ $((8#$(stat -c %a "$BACKUP_SIGNING_KEY") & 8#077)) -eq 0 ] \
	|| die "$EX_REFUSED" 'BACKUP_SIGNING_KEY grants permissions to its group or to others; chmod 600 it'
[[ "$BACKUP_KEEP_DAILY" =~ ^[1-9][0-9]{0,3}$ ]] || die "$EX_REFUSED" 'BACKUP_KEEP_DAILY must be a positive integer'
[[ "$BACKUP_KEEP_WEEKLY" =~ ^[1-9][0-9]{0,3}$ ]] || die "$EX_REFUSED" 'BACKUP_KEEP_WEEKLY must be a positive integer'

# The recipients are checked before anything touches the database.
collect_recipients "$BACKUP_AGE_RECIPIENTS" "$BACKUP_AGE_RECIPIENTS_FILE"

parse_database_url "$DATABASE_BACKUP_URL" 'DATABASE_BACKUP_URL'
# Parsed into PG* variables above: no later program needs the URL.
unset DATABASE_BACKUP_URL
# One environment's backup never reads another's: the names end with the environment (ADR-015).
[ "$URL_USER" = "qpanel_${ENV_NAME}_backup" ] || die "$EX_REFUSED" "DATABASE_BACKUP_URL is not the qpanel_${ENV_NAME}_backup role"
[ "$URL_DATABASE" = "qpanel_${ENV_NAME}" ] || die "$EX_REFUSED" "DATABASE_BACKUP_URL is not the qpanel_${ENV_NAME} database"

TIMESTAMP="${QPANEL_BACKUP_TIMESTAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
valid_timestamp "$TIMESTAMP" || die "$EX_USAGE" 'QPANEL_BACKUP_TIMESTAMP is not YYYYMMDDTHHMMSSZ'

PREFIX="qpanel_${ENV_NAME}"
FINAL="$BACKUP_DIR/$PREFIX-$TIMESTAMP.dump.age"
PARTIAL="$FINAL.partial"

# The umask above makes a directory created here mode 700.
if [ ! -d "$BACKUP_DIR" ]; then
	mkdir -p "$BACKUP_DIR" || die "$EX_USAGE" 'BACKUP_DIR cannot be created'
fi
[ -d "$BACKUP_DIR" ] && [ -w "$BACKUP_DIR" ] && [ ! -L "$BACKUP_DIR" ] || die "$EX_REFUSED" 'BACKUP_DIR must be a writable directory, not a link'
[ ! -e "$FINAL" ] || die "$EX_REFUSED" 'a backup of that second already exists; nothing was overwritten'

# One run per environment at a time, so a stale ".partial" below is always a dead run's, never a live one's.
exec 9> "$BACKUP_DIR/.lock-$ENV_NAME"
flock -n 9 || die "$EX_BUSY" 'another backup of this environment is running'

WORK="$(mktemp -d)" || die "$EX_USAGE" 'a private work directory cannot be created'
cleanup() {
	rm -rf -- "$WORK"
	[ -n "${PARTIAL:-}" ] && rm -f -- "$PARTIAL" "$PARTIAL.sig"
}
trap cleanup EXIT

rm -f -- "$BACKUP_DIR/$PREFIX"-*.dump.age.partial "$BACKUP_DIR/$PREFIX"-*.dump.age.partial.sig

AGE_ARGS=(--encrypt)
for recipient in "${RECIPIENT_LIST[@]}"; do
	AGE_ARGS+=(-r "$recipient")
done
AGE_ARGS+=(-o "$PARTIAL")

# age is not given the database password.
pg_dump --format=custom --no-password --lock-wait-timeout=60s 2> "$WORK/pg_dump.err" \
	| env -u PGPASSWORD age "${AGE_ARGS[@]}" 2> "$WORK/age.err"
status=("${PIPESTATUS[@]}")

# age first: when it dies, pg_dump dies of the broken pipe, and that is not the cause.
if [ "${status[1]}" -ne 0 ]; then
	forward_messages "$WORK/age.err"
	die "$EX_ENCRYPT" "age failed (exit ${status[1]}); nothing was kept"
fi
if [ "${status[0]}" -ne 0 ]; then
	forward_messages "$WORK/pg_dump.err"
	die "$EX_DUMP" "pg_dump failed (exit ${status[0]}); nothing was kept"
fi

verify_age_file "$PARTIAL" "${#RECIPIENT_LIST[@]}" "$MIN_BYTES" \
	|| die "$EX_VERIFY" "the result is not an age file for every recipient, at least $MIN_BYTES bytes, mode 600; nothing was kept"

# The signature is of the content, made before the file gets its name: the name is not in it (the namespace binds the environment).
rm -f -- "$PARTIAL.sig"
sign_file "$BACKUP_SIGNING_KEY" "$ENV_NAME" "$PARTIAL" || die "$EX_VERIFY" 'the dump could not be signed with BACKUP_SIGNING_KEY; nothing was kept'

sync -- "$PARTIAL" "$PARTIAL.sig" || die "$EX_VERIFY" 'the files could not be flushed to disk; nothing was kept'
mv -- "$PARTIAL.sig" "$FINAL.sig" || die "$EX_VERIFY" 'the signature could not be moved into place'
mv -- "$PARTIAL" "$FINAL" || die "$EX_VERIFY" 'the file could not be moved into place'
PARTIAL=''
# The new name has to reach the disk too.
sync -- "$BACKUP_DIR" || die "$EX_VERIFY" 'the backup folder could not be flushed to disk'

say "ok ${FINAL##*/} $(stat -c %s "$FINAL") bytes, ${#RECIPIENT_LIST[@]} recipient(s), signed"

prune_by_name "$BACKUP_DIR" "$PREFIX" '.dump.age' "$BACKUP_KEEP_DAILY" "$BACKUP_KEEP_WEEKLY" \
	|| die "$EX_PRUNE" 'the backup is done, but a file could not be pruned'
