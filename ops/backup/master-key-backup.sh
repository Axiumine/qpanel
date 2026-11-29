#!/usr/bin/env bash
# master-key-backup.sh <dev|test|staging|prod> — the master key ring, encrypted for a recipient of its own.
#
#   age -r <master-key recipient>…  <  $QPANEL_MASTER_KEY_PATH  >  qpanel_<env>-master-key-<UTC timestamp>.json.age
#
# ⚠️ The dumps and the key ring are two backups on purpose (ADR-007, ADR-024): a dump without the key reveals nothing,
# and the key without a dump opens nothing. So this script refuses a recipient that also encrypts the dumps, and a
# destination folder that is, or sits inside, the dumps' folder. Read MASTER-KEY.md for where the copies go.
#
# Run it on the host that holds the key file, after `master-key add-version` and again after every `retire`: a ring
# is a snapshot, and a dump made under a version that a later ring no longer holds is a dump nobody can open.
# Old key-ring backups are never pruned: a dump keeps needing the ring that wrapped it.
#
# Settings (environment, or the settings file read as KEY=VALUE lines, mode 600, never executed):
#   QPANEL_MASTER_KEY_PATH         the key file (mode 600, not a link), the one the services read
#   MASTER_KEY_BACKUP_DIR          absolute path, NOT the dumps' folder
#   MASTER_KEY_AGE_RECIPIENTS      age1… public keys of the key ring's own custodian(s), separated by spaces or commas
#   MASTER_KEY_AGE_RECIPIENTS_FILE a file of age1… public keys, one per line
#   BACKUP_AGE_RECIPIENTS, BACKUP_AGE_RECIPIENTS_FILE   the dumps' recipients, one of the two required: only compared,
#                                  never encrypted to, so that a key ring is never readable by the dumps' custodian
#   BACKUP_DIR                     optional, the dumps' folder when this host can see it: only compared, to refuse an overlap
# The settings file is QPANEL_MASTER_KEY_BACKUP_ENV_FILE, default ~/.config/qpanel/master-key-backup-<env>.env. It is not
# the file of backup.sh: the key ring and the dumps are configured apart, as they are stored.
#
# Exit codes: 0 done · 1 usage or a missing setting · 2 refused by a rule · 4 age failed · 5 the result failed its checks
set -uo pipefail

PROG=master-key-backup
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

# A ring of one key is about a hundred bytes and the age header about two hundred more.
MIN_BYTES=200

[ "$#" -eq 1 ] || die "$EX_USAGE" 'usage: master-key-backup.sh <dev|test|staging|prod>'
ENV_NAME="$1"
valid_env "$ENV_NAME" || die "$EX_USAGE" 'the environment must be dev, test, staging or prod'

need_tools age node stat date realpath sed head tr wc sync

umask 077

load_env_file "${QPANEL_MASTER_KEY_BACKUP_ENV_FILE:-${HOME:-/nonexistent}/.config/qpanel/master-key-backup-$ENV_NAME.env}" \
	QPANEL_MASTER_KEY_PATH MASTER_KEY_BACKUP_DIR MASTER_KEY_AGE_RECIPIENTS MASTER_KEY_AGE_RECIPIENTS_FILE \
	BACKUP_DIR BACKUP_AGE_RECIPIENTS BACKUP_AGE_RECIPIENTS_FILE

: "${QPANEL_MASTER_KEY_PATH:=}" "${MASTER_KEY_BACKUP_DIR:=}" "${MASTER_KEY_AGE_RECIPIENTS:=}" "${MASTER_KEY_AGE_RECIPIENTS_FILE:=}"
: "${BACKUP_DIR:=}" "${BACKUP_AGE_RECIPIENTS:=}" "${BACKUP_AGE_RECIPIENTS_FILE:=}"

[ -n "$QPANEL_MASTER_KEY_PATH" ] || die "$EX_USAGE" 'QPANEL_MASTER_KEY_PATH is not set'
[ -n "$MASTER_KEY_BACKUP_DIR" ] || die "$EX_USAGE" 'MASTER_KEY_BACKUP_DIR is not set'
[[ "$MASTER_KEY_BACKUP_DIR" == /* ]] || die "$EX_REFUSED" 'MASTER_KEY_BACKUP_DIR must be an absolute path'

collect_recipients "$MASTER_KEY_AGE_RECIPIENTS" "$MASTER_KEY_AGE_RECIPIENTS_FILE"
KEY_RECIPIENTS=("${RECIPIENT_LIST[@]}")

# The key ring must not be readable by whoever can read the dumps. Without the dumps' recipients that cannot be
# checked, so the run is refused rather than trusted.
[ -n "$BACKUP_AGE_RECIPIENTS$BACKUP_AGE_RECIPIENTS_FILE" ] \
	|| die "$EX_REFUSED" 'set BACKUP_AGE_RECIPIENTS or BACKUP_AGE_RECIPIENTS_FILE (the dumps public keys), so that the key ring can be checked against them'
collect_recipients "$BACKUP_AGE_RECIPIENTS" "$BACKUP_AGE_RECIPIENTS_FILE"
for key_recipient in "${KEY_RECIPIENTS[@]}"; do
	for dump_recipient in "${RECIPIENT_LIST[@]}"; do
		[ "$key_recipient" != "$dump_recipient" ] || die "$EX_REFUSED" 'a recipient of the key ring also encrypts the dumps; the key ring needs its own'
	done
done
if [ -n "$BACKUP_DIR" ]; then
	key_dir="$(realpath -m -- "$MASTER_KEY_BACKUP_DIR")"
	dump_dir="$(realpath -m -- "$BACKUP_DIR")"
	if [[ "$key_dir/" == "$dump_dir/"* || "$dump_dir/" == "$key_dir/"* ]]; then
		die "$EX_REFUSED" 'MASTER_KEY_BACKUP_DIR is, or is inside or around, BACKUP_DIR; the key ring never sits with the dumps'
	fi
fi

# The checks of qpanel-common's readMasterKeyRing: a regular file, not a link, nothing for group or others.
[ -e "$QPANEL_MASTER_KEY_PATH" ] || die "$EX_USAGE" 'the master key file does not exist'
[ -f "$QPANEL_MASTER_KEY_PATH" ] && [ ! -L "$QPANEL_MASTER_KEY_PATH" ] || die "$EX_REFUSED" 'the master key file must be a regular file, not a link'
key_mode=$(stat -c %a "$QPANEL_MASTER_KEY_PATH") || die "$EX_USAGE" 'the master key file cannot be inspected'
[ $((8#$key_mode & 8#077)) -eq 0 ] || die "$EX_REFUSED" 'the master key file grants permissions to its group or to others'

# A backup of a file the services could not read is a backup of nothing. The answer names the key versions the ring
# holds (no key), and goes in the report so that each copy can be labelled with them.
# `--disable-sigusr1`: on a service host the services run as the same user, and a signal from one of them would
# otherwise open an inspector in this process while it holds the ring.
ring_summary=$(node --disable-sigusr1 "$HERE/key-ring-check.mjs" ring < "$QPANEL_MASTER_KEY_PATH" 2> /dev/null) \
	|| die "$EX_REFUSED" 'the master key file is not a valid key ring'

TIMESTAMP="${QPANEL_BACKUP_TIMESTAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
valid_timestamp "$TIMESTAMP" || die "$EX_USAGE" 'QPANEL_BACKUP_TIMESTAMP is not YYYYMMDDTHHMMSSZ'

if [ ! -d "$MASTER_KEY_BACKUP_DIR" ]; then
	mkdir -p "$MASTER_KEY_BACKUP_DIR" || die "$EX_USAGE" 'MASTER_KEY_BACKUP_DIR cannot be created'
fi
[ -d "$MASTER_KEY_BACKUP_DIR" ] && [ -w "$MASTER_KEY_BACKUP_DIR" ] && [ ! -L "$MASTER_KEY_BACKUP_DIR" ] \
	|| die "$EX_REFUSED" 'MASTER_KEY_BACKUP_DIR must be a writable directory, not a link'

FINAL="$MASTER_KEY_BACKUP_DIR/qpanel_${ENV_NAME}-master-key-$TIMESTAMP.json.age"
PARTIAL="$FINAL.partial"
[ ! -e "$FINAL" ] || die "$EX_REFUSED" 'a key ring backup of that second already exists; nothing was overwritten'

cleanup() {
	[ -n "${PARTIAL:-}" ] && rm -f -- "$PARTIAL"
}
trap cleanup EXIT

AGE_ARGS=(--encrypt)
for recipient in "${KEY_RECIPIENTS[@]}"; do
	AGE_ARGS+=(-r "$recipient")
done
AGE_ARGS+=(-o "$PARTIAL")

# The key file is the standard input: it is never copied, and nothing is written but the encrypted file.
age_messages="$(age "${AGE_ARGS[@]}" < "$QPANEL_MASTER_KEY_PATH" 2>&1)" || {
	[ -n "$age_messages" ] && printf '%s\n' "$age_messages" | scrub >&2
	die "$EX_ENCRYPT" 'age failed; nothing was kept'
}

verify_age_file "$PARTIAL" "${#KEY_RECIPIENTS[@]}" "$MIN_BYTES" \
	|| die "$EX_VERIFY" "the result is not an age file for every recipient, at least $MIN_BYTES bytes, mode 600; nothing was kept"

sync -- "$PARTIAL" || die "$EX_VERIFY" 'the file could not be flushed to disk; nothing was kept'
mv -- "$PARTIAL" "$FINAL" || die "$EX_VERIFY" 'the file could not be moved into place'
PARTIAL=''
sync -- "$MASTER_KEY_BACKUP_DIR" || die "$EX_VERIFY" 'the backup folder could not be flushed to disk'

say "ok ${FINAL##*/} $(stat -c %s "$FINAL") bytes, ${#KEY_RECIPIENTS[@]} recipient(s), $ring_summary"
