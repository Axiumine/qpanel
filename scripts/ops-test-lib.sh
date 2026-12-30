#!/usr/bin/env bash
# shellcheck disable=SC2034  # a sourced file: its callers use these variables
# ops-test-lib.sh — what the deploy self-tests (through scripts/deploy-test-lib.sh) and scripts/rotate-selftest.sh share.
# Sourced, never run (it is not named *-selftest.sh, so Gate 1 does not run it either).
#
# ⚠️ Nothing here touches the host, a database, the network or a key of anyone. A fixture is a `mktemp -d` tree that
# plays the host (opt/, srv/, etc/, home/) with a `bin/` of shims put first on PATH: git, yarn, node (which also plays
# qpanel-db-setup), systemctl, systemd-run, runuser, curl, id, stat, nginx, ss, age and date. The shims find their
# fixture from their own path (the scripts clear the environment before they change user), write what they saw to
# $FIX/log and take their orders from files of $FIX/ctl. The "key ring" is a file of three words.

: "${TEST_NAME:?set TEST_NAME before sourcing}"

# A hook runs a self-test with the calling repository's GIT_DIR exported.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

# Fixture folders must not be group writable: the scripts refuse them, as they should.
umask 022

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
OPS_REAL="$REPO/ops"

FAILED=0
PASSED=0
SKIPPED=0

pass() {
	PASSED=$((PASSED + 1))
}

fail() {
	printf '  ✗ %s\n' "$1"
	FAILED=1
	if [ -n "${FIX:-}" ] && [ -f "$FIX/out" ]; then
		sed 's/^/      | /' "$FIX/out" | tail -n 15
	fi
}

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

# Made up; no output of a script may ever hold it.
SECRET_SENTINEL='throwaway-SENTINEL-7c1e44'
RING_SENTINEL='FAKE-RING-SENTINEL'

SERVICE_NAMES=(qpanel-public-authorization qpanel-admin-authenticated-authorization qpanel-admin-authenticated-resource
	qpanel-authenticated-logout)
RESOURCE=qpanel-admin-authenticated-resource

BASE_TMPDIR="${TMPDIR:-/tmp}"
BASE_PATH="$PATH"
FIXTURES=()

remove_fixtures() {
	local dir
	for dir in "${FIXTURES[@]}"; do
		rm -rf -- "$dir"
	done
}
trap remove_fixtures EXIT

# make_fixture: a host that passes preflight, with no release deployed yet. Sets $FIX, $HOST and every QPANEL_*.
make_fixture() {
	local service
	FIX="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
	FIX="$(cd "$FIX" && pwd -P)"
	FIXTURES+=("$FIX")
	HOST="$FIX/host"
	mkdir -p "$FIX/bin" "$FIX/ctl" "$FIX/log" "$FIX/ring-backups" "$HOST/opt/qpanel/releases" \
		"$HOST/srv/qpanel-admin/releases" "$HOST/etc/qpanel/prod" "$HOST/etc/qpanel/keys/prod" "$HOST/units" "$HOST/certs" \
		"$HOST/home" "$HOST/node/bin"
	printf '%s\n' "$OPS_REAL" > "$FIX/ctl/ops-real"
	chmod 700 "$HOST/etc/qpanel/keys/prod"

	export QPANEL_ROOT="$HOST/opt/qpanel" QPANEL_WEB_ROOT="$HOST/srv/qpanel-admin" QPANEL_ETC="$HOST/etc/qpanel" \
		QPANEL_STATE_DIR="$HOST/state" QPANEL_UNIT_DIR="$HOST/units" QPANEL_CERT_DIR="$HOST/certs" \
		QPANEL_NODE_DIR="$HOST/node" QPANEL_BUILD_PATH="$HOST/node/bin:$FIX/bin:/usr/bin:/bin" \
		QPANEL_DEPLOY_HOME="$HOST/home" QPANEL_REPO_URL='https://github.example.test/qpanel.git' \
		QPANEL_HEALTH_ATTEMPTS=2 QPANEL_HEALTH_DELAY=0 QPANEL_SETTLE_SECONDS=0 QPANEL_BACKUP_GAP_SECONDS=0
	unset QPANEL_DEPLOY_USER QPANEL_RELEASE QPANEL_RELEASE_STAMP QPANEL_KEEP_RELEASES QPANEL_YARN_VERSION \
		VITE_SENTRY_DSN VITE_SENTRY_ENVIRONMENT VITE_APP_VERSION

	write_shims
	PATH="$FIX/bin:$BASE_PATH"
	export PATH

	KEY_FILE="$HOST/etc/qpanel/keys/prod/master-key.json"
	write_env_files
	# The deploy user holds no credential (S-09): a `.yarnrc.yml` may carry the registry and nothing else.
	secret_file "$HOST/home/.yarnrc.yml" 'npmRegistryServer: "https://registry.example.test"'
	secret_file "$HOST/etc/qpanel/keys/prod/master-key-backup.env" "MASTER_KEY_BACKUP_DIR=$FIX/ring-backups
MASTER_KEY_AGE_RECIPIENTS=age1$(printf 'z%.0s' {1..58})
BACKUP_AGE_RECIPIENTS=age1$(printf 'q%.0s' {1..58})"
	fake_ring 1 '1'
	mark_ring_backed_up
	printf 'certificate\n' > "$HOST/certs/qpanel.crt"
	secret_file "$HOST/certs/qpanel.key" 'not a key'
	cp "$OPS_REAL"/deploy/systemd/* "$HOST/units/"
	printf '20260101000000-first.mts\n20260102000000-second.mts\n' > "$FIX/ctl/migrations"
}

# secret_file <path> <content>
secret_file() {
	printf '%s\n' "$2" > "$1"
	chmod 600 "$1"
}

# The fake ring: `fake_ring <current> <versions>`.
fake_ring() {
	secret_file "$KEY_FILE" "$RING_SENTINEL
current $1
versions $2"
}

# What ops/rotate/master-key.sh leaves after a backup of the ring as it is now.
mark_ring_backed_up() {
	mkdir -p "$QPANEL_STATE_DIR/prod"
	/usr/bin/stat -c '%i %.9Y %s' -- "$KEY_FILE" > "$QPANEL_STATE_DIR/prod/ring-backed-up"
}

ring_field() {
	sed -n "s/^$1 //p" "$KEY_FILE"
}

write_env_files() {
	local env="$HOST/etc/qpanel/prod" service port n
	{
		echo 'REDIS_IS_CLUSTER=1'
		for n in 1 2 3; do
			echo "REDIS_DB${n}_HOST=redis$n.example.test"
			echo "REDIS_DB${n}_PORT=6379"
		done
		echo 'REDIS_USERNAME=qpanel_prod'
		printf '%s=%s\n' REDIS_PASSWORD "$SECRET_SENTINEL" KEYGRIP_KEK "$SECRET_SENTINEL" SESSION_SIGNING_KEY "$SECRET_SENTINEL"
		echo 'SESSION_VERIFY_KEY=a-public-key-of-no-importance'
		echo 'REDIS_KEY=qpanel_prod:'
		printf '%s=postgresql://%s:%s@db.example.test:5432/qpanel_prod\n' DATABASE_URL qpanel_prod_app "$SECRET_SENTINEL"
		echo "QPANEL_MASTER_KEY_PATH=$KEY_FILE"
	} > "$env/shared.env"
	port=4141
	for service in "${SERVICE_NAMES[@]}"; do
		printf 'PORT=%s\n' "$port" > "$env/$service.env"
		[ "$service" = qpanel-authenticated-logout ] || echo 'TRUST_PROXY=1' >> "$env/$service.env"
		port=$((port + 1))
	done
	printf '%s=postgresql://%s:%s@db.example.test:5432/qpanel_prod\n' DATABASE_MIGRATOR_URL qpanel_prod_migrator "$SECRET_SENTINEL" \
		> "$env/migrator.env"
	chmod 600 "$env"/*.env
}

# fake_release <name>: a deployed release, for the rotation tests, and `current` pointing at it.
fake_release() {
	local dir="$QPANEL_ROOT/releases/$1"
	mkdir -p "$dir/BEs/qpanel-db-setup/src"
	: > "$dir/BEs/qpanel-db-setup/src/bin.mts"
	ln -sfn "$dir" "$QPANEL_ROOT/current"
}

# run <script under ops/> <args…>: output (both streams) in $FIX/out, status in $RC.
run() {
	local script="$1"
	shift
	"$OPS_REAL/$script" "$@" > "$FIX/out" 2>&1
	RC=$?
}

output_has() {
	grep -qF -- "$1" "$FIX/out"
}

# logged <log> <text>
logged() {
	grep -qF -- "$2" "$FIX/log/$1.log" 2> /dev/null
}

# The lines of a log that hold a text.
count_logged() {
	grep -cF -- "$2" "$FIX/log/$1.log" 2> /dev/null || true
}

clear_logs() {
	rm -f -- "$FIX/log"/*.log
}

order() {
	printf '%s\n' "$1" >> "$FIX/ctl/$2"
}

# The services restarted, in order, as one line.
restarted() {
	sed -n 's/^restart qpanel-\(.*\)@prod\.service .*/\1/p' "$FIX/log/systemctl.log" 2> /dev/null | tr '\n' ' '
}

no_secret_in_output() {
	! grep -qF -e "$SECRET_SENTINEL" -e "$RING_SENTINEL" "$FIX/out"
}

# shim <name> [folder]: writes an executable from stdin. Every shim starts with the fixture it belongs to.
shim() {
	local path="${2:-$FIX/bin}/$1"
	{
		echo '#!/usr/bin/env bash'
		echo "FIX='$FIX'"
		# shellcheck disable=SC2016  # the shim expands them, not this function
		echo 'ordered() { [ -f "$FIX/ctl/$1" ] && grep -qxF -- "$2" "$FIX/ctl/$1"; }'
		cat
	} > "$path"
	chmod 755 "$path"
}

write_shims() {
	shim id <<-'SHIM'
		if [ "$#" -eq 1 ] && [ "$1" = -u ]; then
			cat "$FIX/ctl/uid" 2> /dev/null || echo 0
			exit 0
		fi
		if [ "$#" -eq 2 ] && [ "$1" = -u ]; then
			ordered no-user "$2" && exit 1
			# `ctl/uid-of` holds `<user> <uid>` lines that win over the table: two names can be made one user.
			if [ -f "$FIX/ctl/uid-of" ]; then
				while read -r user uid; do [ "$user" = "$2" ] && { echo "$uid"; exit 0; }; done < "$FIX/ctl/uid-of"
			fi
			case "$2" in
			qpanel-public) echo 981 ;;
			qpanel-refresh) echo 982 ;;
			qpanel-resource) echo 983 ;;
			qpanel-logout) echo 984 ;;
			qpanel-reminders) echo 985 ;;
			qpanel-deploy) echo 991 ;;
			*) exit 1 ;;
			esac
			exit 0
		fi
		exec /usr/bin/id "$@"
	SHIM
	# Who owns what on the pretend host. `$FIX/ctl/owner` holds `<path> <owner>` lines and `$FIX/ctl/mode` `<path> <mode>`
	# lines that win over the rules. Only the `'%U %a'` question of ops/deploy/lib.sh is answered here, with builtins:
	# preflight asks it some fifty times.
	shim stat <<-'SHIM'
		if [ "$#" -eq 4 ] && [ "$1" = -c ] && [ "$2" = '%U %a' ]; then
			path="$4"
			ops=$(< "$FIX/ctl/ops-real")
			owner=''
			mode=''
			if [ -f "$FIX/ctl/owner" ]; then
				while read -r p v; do [ "$p" = "$path" ] && owner="$v"; done < "$FIX/ctl/owner"
			fi
			if [ -f "$FIX/ctl/mode" ]; then
				while read -r p v; do [ "$p" = "$path" ] && mode="$v"; done < "$FIX/ctl/mode"
			fi
			if [ -z "$owner" ]; then
				case "$path" in
				"$FIX/host/etc/qpanel/keys/"*) owner=qpanel-resource ;;
				"$FIX/host/opt/"* | "$FIX/host/srv/"* | "$FIX/host/home/"*) owner=qpanel-deploy ;;
				*) owner=root ;;
				esac
			fi
			if [ -z "$mode" ]; then
				# The checkout's own modes depend on the umask of whoever cloned it.
				case "$path" in
				"$ops" | "$ops"/* | "${ops%/ops}") mode=755 ;;
				*) mode=$(/usr/bin/stat -c %a -- "$path") || exit 1 ;;
				esac
			fi
			echo "$owner $mode"
			exit 0
		fi
		exec /usr/bin/stat "$@"
	SHIM
	shim runuser <<-'SHIM'
		[ "$1" = -u ] && [ "$3" = -- ] || { echo 'runuser shim: unexpected arguments' >&2; exit 99; }
		user="$2"
		shift 3
		echo "$user: $*" >> "$FIX/log/runuser.log"
		exec "$@"
	SHIM
	shim git <<-'SHIM'
		{
			echo "argv: $*"
			echo "env: HOME=$HOME GIT_DIR=${GIT_DIR-unset} GIT_TERMINAL_PROMPT=${GIT_TERMINAL_PROMPT-unset} leaked=${LEAK_CANARY-no}"
		} >> "$FIX/log/git.log"
		args=("$@")
		while [ "${1:-}" = -c ]; do shift 2; done
		case "${1:-}" in
		clone)
			destination="${args[-1]}"
			if [ -e "$FIX/ctl/fail-clone" ]; then
				mkdir -p "$destination/partial"
				exit 128
			fi
			ops=$(cat "$FIX/ctl/ops-real")
			for package in BEs/qpanel-public-authorization BEs/qpanel-admin-authenticated-authorization \
				BEs/qpanel-admin-authenticated-resource BEs/qpanel-authenticated-logout BEs/qpanel-db-setup qpanel-admin; do
				ordered missing-package "$package" && continue
				mkdir -p "$destination/$package"
				echo '{}' > "$destination/$package/package.json"
			done
			mkdir -p "$destination/BEs/qpanel-db-setup/src" "$destination/BEs/qpanel-db-setup/migrations"
			: > "$destination/BEs/qpanel-db-setup/src/bin.mts"
			while IFS= read -r migration; do : > "$destination/BEs/qpanel-db-setup/migrations/$migration"; done < "$FIX/ctl/migrations"
			cp -R "$ops" "$destination/ops"
			[ ! -e "$FIX/ctl/ops-differ" ] || echo changed >> "$destination/ops/deploy/lib.sh"
			;;
		rev-parse)
			case "${args[-1]}" in
			refs/tags/*) [ ! -e "$FIX/ctl/not-a-tag" ] || exit 1; cat "$FIX/ctl/tag-commit" 2> /dev/null || echo 1111111111111111111111111111111111111111 ;;
			HEAD) cat "$FIX/ctl/tag-commit" 2> /dev/null || echo 1111111111111111111111111111111111111111 ;;
			esac
			;;
		*) exit 1 ;;
		esac
	SHIM
	shim yarn "$HOST/node/bin" <<-'SHIM'
		package="${PWD##*/}"
		# Which of the SPA's build-time settings this call was given, and how many other VITE_ variables it saw.
		echo "$package ${1#--} dsn=${VITE_SENTRY_DSN-unset} environment=${VITE_SENTRY_ENVIRONMENT-unset}" \
			"version=${VITE_APP_VERSION-unset} others=$(compgen -e VITE_ |
				grep -cv -e '^VITE_SENTRY_DSN$' -e '^VITE_SENTRY_ENVIRONMENT$' -e '^VITE_APP_VERSION$')" >> "$FIX/log/yarn-env.log"
		case "$*" in
		--version) cat "$FIX/ctl/yarn-version" 2> /dev/null || echo 4.18.1 ;;
		'install --immutable')
			echo "$package install" >> "$FIX/log/yarn.log"
			ordered fail-yarn "$package install" && exit 1
			exit 0
			;;
		build)
			echo "$package build" >> "$FIX/log/yarn.log"
			ordered fail-yarn "$package build" && exit 1
			ordered empty-build "$package" && exit 0
			mkdir -p dist
			if [ "$package" = qpanel-admin ]; then echo "spa of $PWD" > dist/index.html; else echo built > dist/index.mjs; fi
			;;
		*) exit 1 ;;
		esac
	SHIM
	# Node: its version, the key ring check of ops/backup, and a pretend qpanel-db-setup with the real tool's messages.
	shim node "$HOST/node/bin" <<-'SHIM'
		case "$*" in
		--version) cat "$FIX/ctl/node-version" 2> /dev/null || echo v26.15.1; exit 0 ;;
		*key-ring-check.mjs*) echo "$*" >> "$FIX/log/ring-check.log"; cat > /dev/null; echo 'key versions in the ring: fake'; exit 0 ;;
		esac
		[ "$1" != --disable-sigusr1 ] || shift
		[ "$1" = src/bin.mts ] || exit 99
		shift
		echo "$*" >> "$FIX/log/tool.log"
		key="$FIX/host/etc/qpanel/keys/prod/master-key.json"
		sentinel=FAKE-RING-SENTINEL
		field() { sed -n "s/^$1 //p" "$key"; }
		write_ring() {
			printf '%s\ncurrent %s\nversions %s\n' "$sentinel" "$1" "$2" > "$key.tmp"
			chmod 600 "$key.tmp"
			mv "$key.tmp" "$key"
		}
		case "$1 ${2:-}" in
		'migrate status') ordered fail-tool 'migrate status' && exit 1; echo 'pending: fake' ;;
		'migrate up') ordered fail-tool 'migrate up' && { echo 'migration failed' >&2; exit 1; }; echo 'applied: fake' ;;
		'master-key mint') ordered fail-tool mint && exit 1; write_ring 1 1; echo 'Minted version 1' ;;
		'master-key add-version')
			ordered fail-tool add-version && exit 1
			next=$(($(field current) + 1))
			write_ring "$next" "$(field versions), $next"
			echo "Added master key version $next and made it current."
			;;
		'master-key rewrap')
			ordered fail-tool rewrap && { echo '1 secret(s) could not be re-wrapped' >&2; exit 1; }
			current=$(field current)
			echo "Master key ring: current version $current, versions $(field versions)."
			moved=$(awk -v c="$current" '$1 != c { n += $2 } END { print n + 0 }' "$FIX/ctl/secrets" 2> /dev/null || echo 0)
			total=$(awk '{ n += $2 } END { print n + 0 }' "$FIX/ctl/secrets" 2> /dev/null || echo 0)
			[ ! -e "$FIX/ctl/rewrap-never-ends" ] || moved=1
			echo "Re-wrapped $moved secret(s) to key version $current."
			if [ -e "$FIX/ctl/secret-left-behind" ]; then
				# Nothing more to re-wrap, yet the count still names an old version.
				echo "$current $total" > "$FIX/ctl/secrets"
				echo "Secrets by key version: 1: 1, $current: $total."
			elif [ "$total" -eq 0 ]; then
				echo 'Secrets by key version: none.'
			else
				echo "$current $total" > "$FIX/ctl/secrets"
				echo "Secrets by key version: $current: $total."
			fi
			;;
		'master-key retire')
			version="$3"
			if awk -v v="$version" '$1 == v && $2 > 0 { found = 1 } END { exit !found }' "$FIX/ctl/secrets" 2> /dev/null; then
				echo "secret(s) still use key version $version" >&2
				exit 1
			fi
			[ "$version" != "$(field current)" ] || { echo 'the current one' >&2; exit 1; }
			write_ring "$(field current)" "$(field versions | tr -d ' ' | tr ',' '\n' | grep -vx "$version" | paste -sd, | sed 's/,/, /g')"
			echo "Retired master key version $version."
			;;
		'keygrip status')
			ordered fail-tool 'keygrip status' && { echo 'KeygripError' >&2; exit 1; }
			# After a change: `lost-status` fails every status, `flaky-status` the first one only.
			if [ -e "$FIX/ctl/keygrip-changed" ]; then
				[ -e "$FIX/ctl/lost-status" ] && { echo 'KeygripError' >&2; exit 1; }
				if [ -e "$FIX/ctl/flaky-status" ]; then
					rm "$FIX/ctl/flaky-status"
					echo 'KeygripError' >&2
					exit 1
				fi
			fi
			version=$(cat "$FIX/ctl/keygrip-version" 2> /dev/null || echo 1)
			echo 'Target: Redis namespace qpanel_prod:'
			echo "Key set: version $version, fingerprint 0123456789ab, 2 key(s)."
			echo "Holders: some of 3 on version $version."
			# `stale-holder` names a service that does not take a change in until it is restarted; `silent-holder` one that
			# reports nothing.
			for name in qpanel-authenticated-logout qpanel-admin-authenticated-authorization qpanel-public-authorization; do
				ordered silent-holder "$name" && continue
				held="$version"
				if ordered stale-holder "$name" && [ -e "$FIX/ctl/keygrip-changed" ] && [ ! -e "$FIX/ctl/restarted.$name" ]; then
					held=$((version - 1))
				fi
				echo "  $name (instance 0123): version $held, seen 2026-01-01T00:00:00.000Z"
			done
			;;
		'keygrip rewrap')
			ordered fail-tool 'keygrip rewrap' && { echo 'KeygripError' >&2; exit 1; }
			echo 'Wrapped the key set under the new KEK: version 2, fingerprint 0123456789ab.'
			;;
		'master-key status')
			ordered fail-tool 'master-key status' && exit 1
			echo "Master key ring: current version $(field current), versions $(field versions)."
			;;
		'keygrip rotate' | 'keygrip retire' | 'keygrip undo')
			ordered fail-tool "keygrip $2" && { echo 'KeygripError' >&2; exit 1; }
			echo $(($(cat "$FIX/ctl/keygrip-version" 2> /dev/null || echo 1) + 1)) > "$FIX/ctl/keygrip-version"
			: > "$FIX/ctl/keygrip-changed"
			echo 'Rotated the key set: version 2, fingerprint 0123456789ab.'
			;;
		'keygrip seed')
			ordered fail-tool "keygrip $2" && { echo 'KeygripError' >&2; exit 1; }
			echo 'Rotated the key set: version 2, fingerprint 0123456789ab.'
			;;
		*) exit 99 ;;
		esac
	SHIM
	# A transient unit: remembers its properties, then runs the command in its working directory.
	shim systemd-run <<-'SHIM'
		echo "$*" >> "$FIX/log/systemd-run.log"
		directory=''
		while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
			case "$1" in
			--working-directory=*) directory="${1#*=}" ;;
			esac
			shift
		done
		shift
		cd "$directory" || exit 98
		exec "$@"
	SHIM
	shim systemctl <<-'SHIM'
		current=$(readlink -f "$FIX/host/opt/qpanel/current" 2> /dev/null)
		unit="${*: -1}"
		service="${unit%@*}"
		case "$1" in
		restart)
			echo "restart $unit current=${current##*/}" >> "$FIX/log/systemctl.log"
			: > "$FIX/ctl/restarted.$service"
			# systemd refuses a start by hand while the unit's start limit is used up.
			if [ -e "$FIX/ctl/start-limit.$service" ]; then
				echo "Job for $unit failed: start request repeated too quickly." >&2
				exit 1
			fi
			# `crash-loop` holds `<service> <part of the release name>` lines: the start is accepted, the process ends at
			# once, and systemd's own retries use up the limit.
			while read -r name release; do
				[ "$name" = "$service" ] && [[ "$current" == *"$release"* ]] && : > "$FIX/ctl/start-limit.$service"
			done < <(cat "$FIX/ctl/crash-loop" 2> /dev/null)
			# `fail-restart` holds `<service> <part of the release name>` lines.
			while read -r name release; do
				[ "$name" = "$service" ] && [[ "$current" == *"$release"* ]] && exit 1
			done < <(cat "$FIX/ctl/fail-restart" 2> /dev/null)
			;;
		reset-failed)
			echo "reset-failed $unit" >> "$FIX/log/systemctl.log"
			rm -f -- "$FIX/ctl/start-limit.$service"
			;;
		stop) echo "stop $unit" >> "$FIX/log/systemctl.log" ;;
		disable)
			ordered fail-disable "$service" && exit 1
			echo "disable $unit" >> "$FIX/log/systemctl.log"
			;;
		daemon-reload) echo daemon-reload >> "$FIX/log/systemctl.log" ;;
		is-active)
			while read -r name release; do
				[ "$name" = "$service" ] && [[ "$current" == *"$release"* ]] && exit 3
			done < <(cat "$FIX/ctl/inactive" 2> /dev/null)
			;;
		is-enabled) ordered disabled "$service" && exit 1 ;;
		*) exit 99 ;;
		esac
		exit 0
	SHIM
	shim curl <<-'SHIM'
		url="${*: -1}"
		echo "$url" >> "$FIX/log/curl.log"
		port=$(sed -n 's|^http://127\.0\.0\.1:\([0-9]*\)/health$|\1|p' <<< "$url")
		[ -n "$port" ] || exit 99
		current=$(readlink -f "$FIX/host/opt/qpanel/current" 2> /dev/null)
		# `unhealthy` holds `<port> <part of the release name>` lines.
		while read -r bad release; do
			[ "$bad" = "$port" ] && [[ "$current" == *"$release"* ]] && { printf 503; exit 0; }
		done < <(cat "$FIX/ctl/unhealthy" 2> /dev/null)
		# `unhealthy-after-restart` holds `<port> <service>` lines: healthy until that service is restarted.
		while read -r bad service; do
			[ "$bad" = "$port" ] && [ -e "$FIX/ctl/restarted.$service" ] && { printf 000; exit 7; }
		done < <(cat "$FIX/ctl/unhealthy-after-restart" 2> /dev/null)
		printf 200
	SHIM
	shim nginx <<-'SHIM'
		[ "$*" = -v ] || exit 99
		echo "nginx version: nginx/$(cat "$FIX/ctl/nginx-version" 2> /dev/null || echo 1.26.3)" >&2
	SHIM
	# `ss -H -ltn "sport = :<port>"`: the listeners of `ctl/listeners` (`<address>:<port>` lines, `*` and `[::]` as ss writes them),
	# none by default, and a failure when `ctl/ss-fails` exists.
	shim ss <<-'SHIM'
		[ ! -e "$FIX/ctl/ss-fails" ] || exit 1
		port="${*: -1}"
		port="${port#sport = :}"
		while read -r listener; do
			[ "${listener##*:}" = "$port" ] && printf 'LISTEN 0 511 %s 0.0.0.0:*\n' "$listener"
		done < <(cat "$FIX/ctl/listeners" 2> /dev/null)
		exit 0
	SHIM
	shim age <<-'SHIM'
		out=''
		recipients=()
		while [ "$#" -gt 0 ]; do
			case "$1" in
			-r) recipients+=("$2"); shift ;;
			-o) out="$2"; shift ;;
			esac
			shift
		done
		cat > /dev/null
		echo "encrypt to ${#recipients[@]}" >> "$FIX/log/age.log"
		[ ! -e "$FIX/ctl/fail-age" ] || exit 1
		{
			echo 'age-encryption.org/v1'
			for recipient in "${recipients[@]}"; do echo "-> X25519 $recipient"; done
			echo '--- fake'
			printf 'f%.0s' {1..300}
		} > "$out"
	SHIM
	# A new second each time a time stamp is asked for, so that two backups of one test run never share a name.
	shim date <<-'SHIM'
		if [ "$*" = '-u +%Y%m%dT%H%M%SZ' ]; then
			n=$(($(cat "$FIX/ctl/clock" 2> /dev/null || echo 0) + 1))
			echo "$n" > "$FIX/ctl/clock"
			printf '20261128T%06dZ\n' "$n"
			exit 0
		fi
		exec /usr/bin/date "$@"
	SHIM
}
