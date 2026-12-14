#!/usr/bin/env bash
# shellcheck disable=SC2034  # a sourced file: its callers use these variables
# backup-test-lib.sh — what scripts/backup-selftest.sh and scripts/restore-drill-selftest.sh share. Sourced, never run
# (it is not named *-selftest.sh, so the pre-push hook does not run it either).
#
# ⚠️ Nothing here touches a database, a key of anyone or a real backup. A fixture is a `mktemp -d` tree with a `bin/`
# of shims for pg_dump, pg_restore, psql and age put first on PATH (ssh-keygen is the real one: a signature is checked, not pretended), and a HOME, a TMPDIR and a backup folder of its
# own. The shims write what they saw to $FIX/log, and the tests read it:
#
#   pg_dump    its arguments, the PG* variables it was handed, whether its standard output is a pipe, its umask;
#              it prints a plaintext that carries a unique marker, then pauses, so the marker is "in flight";
#   age        its arguments, whether its standard input is a pipe or a file, its umask; while the marker is in flight
#              it lists every file of the sandbox that holds the marker (there must be none); it "encrypts" into the
#              age header plus base64, so the marker is not in the result;
#   pg_restore and psql   a fake database in $FIX/db, for the drill.
#
# The fixtures use made-up words as passwords and recipients of the right shape. The private-key-shaped text is built
# at run time from two halves, so that no file of this repository holds a string a secret scanner would stop at.

: "${TEST_NAME:?set TEST_NAME before sourcing}"

FAILED=0
PASSED=0
SKIPPED=0

pass() {
	printf '  ✓ %s\n' "$1"
	PASSED=$((PASSED + 1))
}

fail() {
	printf '  ✗ %s\n' "$1"
	FAILED=1
}

# A check this machine cannot make. It is said, and counted, so that it never passes for a pass.
skip() {
	printf '  - skipped: %s\n' "$1"
	SKIPPED=$((SKIPPED + 1))
}

# check <label> <command…>: passes when the command succeeds.
check() {
	local label="$1"
	shift
	if "$@"; then pass "$label"; else fail "$label"; fi
}

# refute <label> <command…>: passes when the command fails.
refute() {
	local label="$1"
	shift
	if "$@"; then fail "$label"; else pass "$label"; fi
}

equals() {
	[ "$1" = "$2" ]
}

finish() {
	printf '%s: %d passed' "$TEST_NAME" "$PASSED"
	[ "$SKIPPED" -eq 0 ] || printf ', %d skipped' "$SKIPPED"
	if [ "$FAILED" -ne 0 ]; then
		printf ', FAILED\n'
		exit 1
	fi
	printf '\n'
	exit 0
}

# A hook runs a self-test with the calling repository's GIT_DIR exported; none of these tests calls git, but a
# future one would read the wrong repository without this.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

OPS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../ops/backup" && pwd)"

# Public-key-shaped recipients: `age1` and 58 characters of the bech32 alphabet. Not keys of anyone.
RECIPIENT_A="age1$(printf 'q%.0s' {1..58})"
RECIPIENT_B="age1$(printf 'p%.0s' {1..58})"
RECIPIENT_KEYRING="age1$(printf 'z%.0s' {1..58})"
# Built from two halves: the text of a private age key, which nothing in the repository spells out.
FAKE_PRIVATE_KEY="AGE-SECRET-""KEY-1FAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKEFAKE"

# Made-up, and holding a % escape of each kind the URL parser must decode: / @ and a backslash.
PASSWORD_ENCODED='Sup3r%2FSENTINEL%40pw%5Cx'
PASSWORD_PLAIN='Sup3r/SENTINEL@pw\x'

PLAINTEXT_MARKER='PLAINTEXT-MARKER-4f1d9c27'

# Every fixture of a run is removed at its end. A fixture makes its own TMPDIR, so the next one starts from the caller's.
BASE_TMPDIR="${TMPDIR:-/tmp}"
BASE_PATH="$PATH"
FIXTURES=()

remove_fixtures() {
	local dir
	for dir in "${FIXTURES[@]}"; do
		rm -rf -- "$dir"
	done
}

# make_fixture: creates $FIX and exports the variables every shim and script reads.
make_fixture() {
	FIX="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
	FIXTURES+=("$FIX")
	mkdir -p "$FIX/bin" "$FIX/home" "$FIX/tmp" "$FIX/log" "$FIX/db"
	# The signing key of this fixture's backup host, and a second one that no list holds: both made here, thrown away with it.
	ssh-keygen -q -t ed25519 -N '' -C fixture -f "$FIX/signing.key" > /dev/null 2>&1 || {
		echo "$TEST_NAME: ssh-keygen could not make a throwaway key" >&2
		exit 1
	}
	ssh-keygen -q -t ed25519 -N '' -C stranger -f "$FIX/stranger.key" > /dev/null 2>&1
	export FIX
	export HOME="$FIX/home" TMPDIR="$FIX/tmp"
	export SHIM_LOG_DIR="$FIX/log" FAKE_SANDBOX="$FIX" FAKE_DB="$FIX/db"
	export PLAINTEXT_MARKER FAKE_EXPECTED_PASSWORD="$PASSWORD_PLAIN"
	write_shims
	PATH="$FIX/bin:$BASE_PATH"
	export PATH
	BACKUP_DIR="$FIX/backups"
	export BACKUP_DIR
	# Nothing of the caller's environment may reach a script: every setting a test needs is set by the test.
	unset DATABASE_MIGRATOR_URL DATABASE_BACKUP_URL BACKUP_AGE_RECIPIENTS BACKUP_AGE_RECIPIENTS_FILE BACKUP_KEEP_DAILY \
		BACKUP_KEEP_WEEKLY QPANEL_BACKUP_ENV_FILEQPANEL_BACKUP_TIMESTAMP QPANEL_MASTER_KEY_PATH MASTER_KEY_BACKUP_DIR MASTER_KEY_AGE_RECIPIENTS \
		MASTER_KEY_AGE_RECIPIENTS_FILE QPANEL_MASTER_KEY_BACKUP_ENV_FILE QPANEL_DRILL_ENV_FILE DRILL_DATABASE_URL \
		DRILL_IDENTITY_FILE DRILL_KEY_RING_BACKUP PGHOST PGHOSTADDR PGPORT PGUSER PGPASSWORD PGDATABASE PGSSLMODE PGSERVICE \
		DRILL_KEY_IDENTITY_FILE FAKE_PG_DUMP_FAIL FAKE_PG_DUMP_LATE_FAIL FAKE_AGE_FAIL FAKE_AGE_SHORT FAKE_AGE_NO_HEADER \
		PGSERVICEFILE PGPASSFILE PGOPTIONS PGCLUSTER FAKE_AGE_DROP_RECIPIENT FAKE_RESTORE_FAIL FAKE_RESTORE_DROP \
		FAKE_DB_PREEXISTING FAKE_LIST_STOPS_EARLY FAKE_DATA_MISSING FAKE_PG_DUMP_SLEEP FAKE_TOC_EXTRA BACKUP_SIGNING_KEY \
		DRILL_ALLOWED_SIGNERS
	trap remove_fixtures EXIT
}

# The URL of the backup role for $1 (default dev), with the sentinel password.
backup_url() {
	local env="${1:-dev}"
	printf 'postgresql://qpanel_%s_backup:%s@db.example.test:5432/qpanel_%s?sslmode=disable' "$env" "$PASSWORD_ENCODED" "$env"
}

# run <script> <args…>: runs a script of ops/backup with the output in $FIX/out and $FIX/err; the status in $RC.
run() {
	local script="$1"
	shift
	"$OPS/$script" "$@" > "$FIX/out" 2> "$FIX/err"
	RC=$?
}

# Whether any output of the last run holds the text.
output_has() {
	grep -qF -- "$1" "$FIX/out" "$FIX/err"
}

# A backup file name for a day and time, as `backup.sh` writes it.
backup_name() {
	printf 'qpanel_%s-%sT%sZ.dump.age' "$1" "$2" "$3"
}

# Sets the recipients and the URL of a normal run for $1.
standard_settings() {
	local env="${1:-dev}"
	export DATABASE_BACKUP_URL
	DATABASE_BACKUP_URL="$(backup_url "$env")"
	export BACKUP_AGE_RECIPIENTS="$RECIPIENT_A $RECIPIENT_B"
	export BACKUP_SIGNING_KEY="$FIX/signing.key"
	export QPANEL_BACKUP_TIMESTAMP='20261128T031500Z'
}

# allowed_signers_file <file> <environment> [key]: the one line a restore host holds for that environment, from a public key (the
# fixture's by default).
allowed_signers_file() {
	local key="${3:-$FIX/signing.key}"
	printf 'qpanel-backup-%s namespaces="qpanel-backup-%s" %s\n' "$2" "$2" "$(cut -d' ' -f1,2 "$key.pub")" > "$1"
}

# verify_signature_of <allowed signers> <environment> <file>: `ssh-keygen -Y verify` as a test writes it, apart from the library's own.
verify_signature_of() {
	ssh-keygen -Y verify -f "$1" -I "qpanel-backup-$2" -n "qpanel-backup-$2" -s "$3.sig" < "$3" > /dev/null 2>&1
}

# sign_dump <file> <environment> [private key]: <file>.sig as backup.sh makes it.
sign_dump() {
	local key="${3:-$FIX/signing.key}"
	rm -f -- "$1.sig"
	ssh-keygen -Y sign -q -f "$key" -n "qpanel-backup-$2" "$1" < /dev/null > /dev/null 2>&1
}

write_shims() {
	cat > "$FIX/bin/pg_dump" <<-'SHIM'
		#!/usr/bin/env bash
		{
			echo "argv: $*"
			echo "PGHOST=${PGHOST:-} PGPORT=${PGPORT:-} PGUSER=${PGUSER:-} PGDATABASE=${PGDATABASE:-} PGSSLMODE=${PGSSLMODE:-}"
			echo "PGHOSTADDR=${PGHOSTADDR:-} PGSERVICE=${PGSERVICE:-} PGOPTIONS=${PGOPTIONS:-}"
			echo "pgpassword_matches=$([ "${PGPASSWORD:-}" = "$FAKE_EXPECTED_PASSWORD" ] && echo yes || echo no)"
			echo "stdout_is_pipe=$([ -p /dev/stdout ] && echo yes || echo no)"
			echo "umask=$(umask)"
		} >> "$SHIM_LOG_DIR/pg_dump.log"
		if [ -n "${FAKE_PG_DUMP_FAIL:-}" ]; then
			echo "pg_dump: error: connection failed: password authentication failed (password was ${PGPASSWORD:-})" >&2
			exit 1
		fi
		printf 'PGDMP-FAKE %s\n' "$PLAINTEXT_MARKER"
		sleep "${FAKE_PG_DUMP_SLEEP:-0.4}"
		head -c 4096 /dev/zero | tr '\0' 'x'
		printf '\nEND\n'
		[ -n "${FAKE_PG_DUMP_LATE_FAIL:-}" ] && exit 1
		exit 0
	SHIM
	cat > "$FIX/bin/age" <<-'SHIM'
		#!/usr/bin/env bash
		# A stand-in for age: the real header's first line, one stanza per recipient, then base64 of the payload.
		mode=encrypt
		recipients=()
		identity=''
		out=''
		input=''
		while [ $# -gt 0 ]; do
			case "$1" in
			--encrypt) ;;
			-d | --decrypt) mode=decrypt ;;
			-r) recipients+=("$2"); shift ;;
			-i) identity="$2"; shift ;;
			-o) out="$2"; shift ;;
			*) input="$1" ;;
			esac
			shift
		done
		secrets=no
		if [ -n "${PGPASSWORD:-}${DATABASE_BACKUP_URL:-}${DRILL_DATABASE_URL:-}" ]; then secrets=yes; fi
		echo "mode=$mode database_secret_in_environment=$secrets" >> "$SHIM_LOG_DIR/age-env.log"
		if [ "$mode" = encrypt ]; then
			args=''
			for r in "${recipients[@]}"; do args+=" -r $r"; done
			{
				echo "argv: --encrypt$args -o ${out:-<stdout>}"
				echo "stdin_is_pipe=$([ -p /dev/stdin ] && echo yes || echo no) stdin_is_file=$([ -f /dev/stdin ] && echo yes || echo no)"
				echo "umask=$(umask)"
			} >> "$SHIM_LOG_DIR/age.log"
			if [ -n "${FAKE_AGE_FAIL:-}" ]; then
				echo "age: error: boom" >&2
				exit 1
			fi
			[ -n "$out" ] || exit 1
			if [ -z "${FAKE_AGE_NO_HEADER:-}" ]; then
				{
					echo 'age-encryption.org/v1'
					for r in "${recipients[@]}"; do
						echo "-> X25519 $r"
						[ -n "${FAKE_AGE_DROP_RECIPIENT:-}" ] && break
					done
					echo '--- fakemacfakemacfakemacfakemacfakemacfakemacfake'
				} > "$out"
			else
				: > "$out"
			fi
			# Sample the sandbox while the first plaintext line is in flight: no file may hold it.
			IFS= read -r first
			sleep 0.15
			{
				echo "files_with_plaintext=$(grep -rlF -- "$PLAINTEXT_MARKER" "$FAKE_SANDBOX" 2> /dev/null | wc -l)"
				echo "out_exists_while_in_flight=$([ -e "$out" ] && echo yes || echo no)"
			} >> "$SHIM_LOG_DIR/age.log"
			if [ -n "${FAKE_AGE_SHORT:-}" ]; then
				cat > /dev/null
				exit 0
			fi
			{ printf '%s\n' "$first"; cat; } | base64 -w0 >> "$out"
			exit 0
		fi
		# decrypt: the file's recipient stanzas must include the public key the identity file names.
		[ -f "$input" ] && [ -f "$identity" ] || { echo "age: error: no such file" >&2; exit 1; }
		wanted=$(sed -n 's/^# public key: //p' "$identity")
		if ! sed -n -e '/^---/q' -e 's/^-> X25519 //p' "$input" | grep -qxF -- "$wanted"; then
			echo "age: error: no identity matched any of the file's recipients" >&2
			exit 1
		fi
		sed '1,/^---/d' "$input" | base64 -d
	SHIM
	cat > "$FIX/bin/pg_restore" <<-'SHIM'
		#!/usr/bin/env bash
		# The fake dump is text: PGDMP-FAKE, then one `TABLE <schema> <table> <rows>` line per table.
		{
			echo "argv: $*"
			echo "pgpassword_matches=$([ "${PGPASSWORD:-}" = "$FAKE_EXPECTED_PASSWORD" ] && echo yes || echo no)"
			echo "stdin_is_pipe=$([ -p /dev/stdin ] && echo yes || echo no)"
		} >> "$SHIM_LOG_DIR/pg_restore.log"
		tables=()
		if [ -n "${FAKE_LIST_STOPS_EARLY:-}" ] && [[ " $* " == *" --list "* ]]; then
			# As the real one may: reads the table of contents at the head of the archive and leaves the rest unread.
			while IFS= read -r line; do
				[ "$line" = ENDTOC ] && break
				read -r kind schema table rows <<< "$line"
				[ "$kind" = TABLE ] && tables+=("$schema $table $rows")
			done
		else
			plain=$(cat)
			while read -r kind schema table rows; do
				[ "$kind" = TABLE ] && tables+=("$schema $table $rows")
			done <<< "$plain"
		fi
		# While the decrypted dump is with us, no file of the sandbox may hold it.
		echo "files_with_plaintext=$(grep -rlF -- "$PLAINTEXT_MARKER" "$FAKE_SANDBOX" 2> /dev/null | wc -l)" >> "$SHIM_LOG_DIR/pg_restore.log"
		case " $* " in
		*" --list "*)
			echo '; Archive created at fake'
			n=100
			for t in "${tables[@]}"; do
				read -r schema table rows <<< "$t"
				n=$((n + 1))
				echo "$n; 0 $n TABLE DATA $schema $table qpanel_dev_migrator"
			done
			# What a crafted dump adds: lines of the table of contents, as the test dictates them.
			[ -z "${FAKE_TOC_EXTRA:-}" ] || printf '%s\n' "$FAKE_TOC_EXTRA"
			;;
		*" --data-only "*)
			for t in "${tables[@]}"; do
				read -r schema table rows <<< "$t"
				[ "$table" = "${FAKE_DATA_MISSING:-}" ] && continue
				echo "COPY $schema.$table (id, note) FROM stdin;"
				# A data row may start with any text, "COPY " too.
				for ((i = 1; i <= rows; i++)); do printf 'COPY of row %s\tsome text\n' "$i"; done
				printf '\\.\n\n'
			done
			;;
		*)
			if [ "${FAKE_RESTORE_FAIL:-}" = copy ]; then
				# What the real one prints for a failed COPY: its own line, then the row, which is data of the dump.
				{
					echo 'pg_restore: error: COPY failed for table "client": ERROR:  duplicate key value violates unique constraint "client_pkey"'
					echo 'DETAIL:  Key (id)=(ROW-DATA-MARKER-4a7c) already exists.'
					echo 'CONTEXT:  COPY client, line 3: "3	ROW-DATA-MARKER-4a7c	Mario Rossi	secret-ish"'
					echo 'pg_restore: error: could not execute query: ERROR:  invalid input'
					echo 'Command was: INSERT INTO client VALUES (3, '"'"'ROW-DATA-MARKER-4a7c'"'"');'
					echo 'ROW-DATA-MARKER-4a7c on a line of its own'
				} >&2
				exit 1
			fi
			if [ -n "${FAKE_RESTORE_FAIL:-}" ]; then
				echo "pg_restore: error: could not execute query (password ${PGPASSWORD:-})" >&2
				exit 1
			fi
			: > "$FAKE_DB/state"
			for t in "${tables[@]}"; do
				read -r schema table rows <<< "$t"
				[ "$table" = "${FAKE_RESTORE_DROP:-}" ] && rows=$((rows - 1))
				echo "$schema.$table $rows" >> "$FAKE_DB/state"
			done
			;;
		esac
	SHIM
	cat > "$FIX/bin/psql" <<-'SHIM'
		#!/usr/bin/env bash
		sql=$(cat)
		{
			echo "argv: $*"
			echo "pgpassword_matches=$([ "${PGPASSWORD:-}" = "$FAKE_EXPECTED_PASSWORD" ] && echo yes || echo no) PGDATABASE=${PGDATABASE:-}"
		} >> "$SHIM_LOG_DIR/psql.log"
		case "$sql" in
		*pg_class*)
			if [ -n "${FAKE_DB_PREEXISTING:-}" ]; then echo 3; elif [ -s "$FAKE_DB/state" ]; then wc -l < "$FAKE_DB/state"; else echo 0; fi
			;;
		*'FROM qpanel.secret'*)
			cat "$FAKE_DB/secret-rows" 2> /dev/null
			;;
		*'SELECT count(*) FROM "'*)
			key=$(sed -n 's/^SELECT count(\*) FROM "\([^"]*\)"\."\([^"]*\)";.*/\1.\2/p' <<< "$sql")
			awk -v key="$key" '$1 == key { found = 1; print $2 } END { if (!found) print 0 }' "$FAKE_DB/state"
			;;
		*)
			echo "psql shim: unexpected SQL" >&2
			exit 1
			;;
		esac
	SHIM
	chmod +x "$FIX/bin/pg_dump" "$FIX/bin/age" "$FIX/bin/pg_restore" "$FIX/bin/psql"
}
