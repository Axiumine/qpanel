#!/usr/bin/env bash
# lib.sh — what backup.sh, master-key-backup.sh and restore-drill.sh share. Sourced, never run.
#
# shellcheck disable=SC2034  # a sourced file: its callers use the exit codes and URL_* variables
#
# ⚠️ Nothing here prints a connection URL, a password, a recipient list or a key. A message names a variable or a
# rule, never a value. `scrub` is the net under the programs whose own messages we forward.

LIB_AGE_MAGIC='age-encryption.org/v1'

# Exit codes, the same in every script. A monitor can tell a missing recipient from a failed dump.
EX_USAGE=1     # wrong arguments or a missing setting
EX_REFUSED=2   # a rule refused the run before anything was done
EX_DUMP=3      # pg_dump / pg_restore failed
EX_ENCRYPT=4   # age failed
EX_VERIFY=5    # the result did not pass its checks
EX_PRUNE=6     # the backup is good, the retention step failed
EX_BUSY=9      # another run holds the lock

SCRUB_VALUES=()

say() {
	printf '%s: %s\n' "$PROG" "$*"
}

die() {
	local code="$1"
	shift
	printf '%s: %s\n' "$PROG" "$*" >&2
	exit "$code"
}

need_tools() {
	local tool
	for tool in "$@"; do
		command -v "$tool" > /dev/null 2>&1 || die "$EX_USAGE" "required tool not found: $tool"
	done
}

# Forwards stdin with every registered secret replaced by ***.
scrub() {
	local line value
	while IFS= read -r line || [ -n "$line" ]; do
		for value in "${SCRUB_VALUES[@]}"; do
			[ -n "$value" ] && line="${line//"$value"/***}"
		done
		printf '%s\n' "$line"
	done
}

# Forwards a file of a tool's own messages, scrubbed, to stderr.
forward_messages() {
	[ -s "$1" ] && scrub < "$1" >&2
	return 0
}

# Loads KEY=VALUE lines of a file into variables, without executing anything: only the keys listed after the path
# are accepted, a value already exported wins (the workspace rule: a file never overrides the environment), and a
# file readable by group or others is refused, because it holds a database URL.
load_env_file() {
	local file="$1" line key value mode
	shift
	local allowed=("$@")
	[ -e "$file" ] || return 0
	[ -f "$file" ] && [ ! -L "$file" ] || die "$EX_REFUSED" 'the env file must be a regular file, not a link'
	mode=$(stat -c %a "$file") || die "$EX_USAGE" 'the env file cannot be inspected'
	if [ $((8#$mode & 8#077)) -ne 0 ]; then
		die "$EX_REFUSED" 'the env file grants permissions to its group or to others; chmod 600 it'
	fi
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line#"${line%%[![:space:]]*}"}"
		[ -z "$line" ] && continue
		[ "${line:0:1}" = '#' ] && continue
		if [[ ! "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
			die "$EX_REFUSED" 'the env file has a line that is not KEY=VALUE'
		fi
		key="${BASH_REMATCH[1]}"
		value="${BASH_REMATCH[2]}"
		if [[ "$value" =~ ^\"(.*)\"$ ]] || [[ "$value" =~ ^\'(.*)\'$ ]]; then
			value="${BASH_REMATCH[1]}"
		fi
		# shellcheck disable=SC2076
		if [[ ! " ${allowed[*]} " =~ " $key " ]]; then
			die "$EX_REFUSED" "the env file sets $key, which this script does not read"
		fi
		[ -n "${!key:-}" ] && continue
		printf -v "$key" '%s' "$value"
		export "${key?}"
	done < "$file"
}

# %XX to a byte. Refuses a malformed escape and every control character (a NUL, a newline, a CR) in the result.
percent_decode() {
	local text="$1" out
	if [[ "$text" =~ %($|[^0-9A-Fa-f]|[0-9A-Fa-f]($|[^0-9A-Fa-f])) ]] || [[ "$text" == *%00* ]]; then
		return 1
	fi
	text="${text//\\/\\\\}"
	out=$(printf '%b' "${text//%/\\x}"; printf x) || return 1
	out="${out%x}"
	[[ "$out" =~ [[:cntrl:]] ]] && return 1
	printf '%s' "$out"
}

# Exports PGHOST, PGPORT, PGUSER, PGPASSWORD, PGDATABASE (and PGSSLMODE) for the URL, so no tool is given the
# password on its command line (`ps` shows arguments, not the environment). Sets URL_USER and URL_DATABASE.
# The only query parameter accepted is sslmode: a parameter that is silently ignored is a setting that is not obeyed.
# The URL alone decides where the tools connect: a PG* variable of the caller that could redirect them is dropped.
parse_database_url() {
	local url="$1" what="$2" user password encoded_password host port database query mode=''
	local pattern='^postgres(ql)?://([^:@/?#]+):([^@/?#]*)@(\[[0-9A-Fa-f:.]+\]|[^:/?#@]+)(:([0-9]{1,5}))?/([^?#]+)(\?([^#]*))?$'
	if [[ ! "$url" =~ $pattern ]]; then
		die "$EX_REFUSED" "$what is not a postgresql://user:password@host[:port]/database URL"
	fi
	user="${BASH_REMATCH[2]}"
	password="${BASH_REMATCH[3]}"
	encoded_password="$password"
	host="${BASH_REMATCH[4]}"
	port="${BASH_REMATCH[6]}"
	database="${BASH_REMATCH[7]}"
	query="${BASH_REMATCH[9]}"
	unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGPASSFILE PGOPTIONS PGSSLMODE PGCLUSTER
	user=$(percent_decode "$user") || die "$EX_REFUSED" "$what has a malformed user"
	password=$(percent_decode "$password") || die "$EX_REFUSED" "$what has a malformed password"
	database=$(percent_decode "$database") || die "$EX_REFUSED" "$what has a malformed database name"
	[ -n "$password" ] || die "$EX_REFUSED" "$what has no password"
	host="${host#\[}"
	host="${host%\]}"
	if [ -n "$query" ]; then
		if [[ "$query" =~ ^sslmode=(disable|allow|prefer|require|verify-ca|verify-full)$ ]]; then
			mode="${BASH_REMATCH[1]}"
		else
			die "$EX_REFUSED" "$what has a query parameter other than sslmode"
		fi
	fi
	URL_USER="$user"
	URL_DATABASE="$database"
	SCRUB_VALUES+=("$url" "$password" "$encoded_password")
	export PGHOST="$host" PGPORT="${port:-5432}" PGUSER="$user" PGPASSWORD="$password" PGDATABASE="$database"
	[ -n "$mode" ] && export PGSSLMODE="$mode"
	return 0
}

# Reads public recipients from RECIPIENTS (separated by spaces, commas or newlines) and from the file named by
# RECIPIENTS_FILE (one per line, `#` comments), into the array RECIPIENT_LIST. Only `age1…` public keys pass: a
# private key (AGE-SECRET-KEY-…) means the secret half sits on a host that must never hold it, and the run is refused
# without echoing it.
collect_recipients() {
	local inline="$1" file="$2" token line
	local -a tokens=()
	RECIPIENT_LIST=()
	# Split without globbing: a `*` in the setting is a bad recipient, not a list of file names.
	read -r -d '' -a tokens <<< "${inline//,/ }"
	for token in "${tokens[@]}"; do
		add_recipient "$token"
	done
	if [ -n "$file" ]; then
		[ -f "$file" ] && [ ! -L "$file" ] || die "$EX_REFUSED" 'the recipients file must be a regular file, not a link'
		while IFS= read -r line || [ -n "$line" ]; do
			line="${line#"${line%%[![:space:]]*}"}"
			line="${line%"${line##*[![:space:]]}"}"
			[ -z "$line" ] && continue
			[ "${line:0:1}" = '#' ] && continue
			add_recipient "$line"
		done < "$file"
	fi
	[ "${#RECIPIENT_LIST[@]}" -gt 0 ] || die "$EX_REFUSED" 'no age recipient is set: nothing would encrypt this, so nothing is written'
}

add_recipient() {
	local token="$1" known
	if [[ "$token" == AGE-SECRET-KEY-* ]]; then
		die "$EX_REFUSED" 'a private age key was given where a public recipient belongs; remove it from this host'
	fi
	[[ "$token" =~ ^age1[a-z0-9]{58}$ ]] || die "$EX_REFUSED" 'a recipient is not an age1… public key'
	for known in "${RECIPIENT_LIST[@]}"; do
		[ "$known" = "$token" ] && return 0
	done
	RECIPIENT_LIST+=("$token")
}

# Checks an age file: it opens with the age header, it lists at least $2 recipient stanzas, it has at least $3
# bytes, and it is not readable by group or others. The recipients' stanzas are counted in the header only (it is
# ASCII and ends at the `---` line), so the binary payload is never read.
verify_age_file() {
	local file="$1" recipients="$2" min_bytes="$3" size mode stanzas
	[ -f "$file" ] && [ ! -L "$file" ] || return 1
	size=$(stat -c %s "$file") || return 1
	[ "$size" -ge "$min_bytes" ] || return 1
	mode=$(stat -c %a "$file") || return 1
	[ $((8#$mode & 8#077)) -eq 0 ] || return 1
	[ "$(LC_ALL=C head -n 1 "$file" 2> /dev/null | tr -d '\0')" = "$LIB_AGE_MAGIC" ] || return 1
	stanzas=$(LC_ALL=C sed -n -e '/^---/q' -e '/^-> /p' "$file" 2> /dev/null | wc -l) || return 1
	[ "$stanzas" -ge "$recipients" ] || return 1
}

# True for the four environment names.
valid_env() {
	[[ "$1" =~ ^(dev|test|staging|prod)$ ]]
}

valid_timestamp() {
	[[ "$1" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]
}

# Removes the files `qpanel_<env>-<UTC timestamp><suffix>` that the policy no longer keeps. A name is all it reads:
# the newest file of each of the KEEP_DAILY most recent days, and the newest of each of the KEEP_WEEKLY most recent
# ISO weeks, are kept (the two sets overlap, by design); every other matching file goes. A file whose name does not
# match exactly is never touched.
prune_by_name() {
	local dir="$1" prefix="$2" suffix="$3" keep_daily="$4" keep_weekly="$5"
	local file name stamp day week days=0 weeks=0 last_day='' last_week='' failed=0
	local -a files=()
	local -A keep=()
	while IFS= read -r file; do
		name="${file##*/}"
		[[ "$name" =~ ^${prefix}-([0-9]{8})T([0-9]{6})Z${suffix//./\\.}$ ]] || continue
		[ -f "$file" ] && [ ! -L "$file" ] || continue
		files+=("$file")
	done < <(LC_ALL=C printf '%s\n' "$dir"/*  | LC_ALL=C sort -r)
	for file in "${files[@]}"; do
		name="${file##*/}"
		stamp="${name#"${prefix}-"}"
		day="${stamp:0:8}"
		week=$(date -u -d "${day:0:4}-${day:4:2}-${day:6:2}" +%G-%V) || return 1
		if [ "$day" != "$last_day" ]; then
			last_day="$day"
			if [ "$days" -lt "$keep_daily" ]; then
				days=$((days + 1))
				keep["$file"]=1
			fi
		fi
		if [ "$week" != "$last_week" ]; then
			last_week="$week"
			if [ "$weeks" -lt "$keep_weekly" ]; then
				weeks=$((weeks + 1))
				keep["$file"]=1
			fi
		fi
	done
	for file in "${files[@]}"; do
		[ -n "${keep[$file]:-}" ] && continue
		if rm -f -- "$file"; then
			say "pruned ${file##*/}"
		else
			failed=1
		fi
	done
	return "$failed"
}
