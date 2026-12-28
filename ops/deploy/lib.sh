#!/usr/bin/env bash
# lib.sh — what deploy.sh, preflight.sh and the scripts of ../rotate share. Sourced, never run (ADR-025).
#
# shellcheck disable=SC2034  # a sourced file: its callers use these variables
#
# ⚠️ Nothing here prints, or hands to another process on a command line, a value of an env file or of a key file. The env
# files reach a program through systemd (`EnvironmentFile=`), which reads them as root; the checks below ask `grep -q`
# whether a line is there and say its name only.

# A hook, a cron job or another repository's shell may export these, and every git command here would then act on that
# repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

# Exit codes, the same in every script.
EX_USAGE=1     # wrong arguments or a missing tool
EX_REFUSED=2   # a rule refused the run before anything was changed
EX_BUILD=3     # the checkout, the install or the build failed
EX_MIGRATE=4   # the migrations failed
EX_UNHEALTHY=5 # a service did not come back healthy
EX_ROLLBACK=6  # the rollback itself failed: somebody has to look now
EX_TOOL=7      # a qpanel-db-setup command or the key ring backup failed
EX_REMOVE=8    # an uninstall stopped part way: fix the cause and run it again
EX_BUSY=9      # another deploy or rotation is running

# The host's layout (ops/deploy/README.md). Every value can be set from the environment, which is what the self-tests do;
# `sudo` resets the environment, so an override is always deliberate.
#
# ⚠️ QPANEL_ROOT and QPANEL_WEB_ROOT belong to the deploy user. Root writes and removes nothing in them and runs nothing
# from them: whatever has to change there is done as the deploy user, and Node lives in a folder of root's.
QPANEL_ROOT="${QPANEL_ROOT:-/opt/qpanel}"
QPANEL_WEB_ROOT="${QPANEL_WEB_ROOT:-/srv/qpanel-admin}"
QPANEL_ETC="${QPANEL_ETC:-/etc/qpanel}"
QPANEL_STATE_DIR="${QPANEL_STATE_DIR:-/var/lib/qpanel-ops}"
QPANEL_UNIT_DIR="${QPANEL_UNIT_DIR:-/etc/systemd/system}"
QPANEL_CERT_DIR="${QPANEL_CERT_DIR:-/etc/nginx/certs}"
QPANEL_NODE_DIR="${QPANEL_NODE_DIR:-/opt/qpanel-node}"
QPANEL_BUILD_PATH="${QPANEL_BUILD_PATH:-$QPANEL_NODE_DIR/bin:/usr/local/bin:/usr/bin:/bin}"
QPANEL_DEPLOY_USER="${QPANEL_DEPLOY_USER:-qpanel-deploy}"
QPANEL_DEPLOY_HOME="${QPANEL_DEPLOY_HOME:-/var/lib/qpanel-deploy}"
QPANEL_REPO_URL="${QPANEL_REPO_URL:-https://github.com/Axiumine/qpanel.git}"
QPANEL_YARN_VERSION="${QPANEL_YARN_VERSION:-4.18.1}"
QPANEL_HEALTH_ATTEMPTS="${QPANEL_HEALTH_ATTEMPTS:-30}"
QPANEL_HEALTH_DELAY="${QPANEL_HEALTH_DELAY:-1}"
QPANEL_SETTLE_SECONDS="${QPANEL_SETTLE_SECONDS:-5}"
QPANEL_KEEP_RELEASES="${QPANEL_KEEP_RELEASES:-5}"

# The four services, in the order a deploy restarts them. A service's folder, unit, env file and name are the same word.
SERVICES=(
	qpanel-public-authorization
	qpanel-admin-authenticated-authorization
	qpanel-admin-authenticated-resource
	qpanel-authenticated-logout
)

# The daily domain expiry reminder (ADR-064): a oneshot unit and its timer, running the resource service's code.
REMINDERS=qpanel-domain-reminders

# The unit files a host installs from ops/deploy/systemd.
UNIT_FILES=("${SERVICES[@]/%/@.service}" "$REMINDERS@.service" "$REMINDERS@.timer")

# One system user per unit (ADR-066): none can signal, stop or read another. These are the units' `User=`, and the deploy
# self-test holds the two together. Linux caps a user name at 32 characters, so they are short.
service_user() {
	case "$1" in
	qpanel-public-authorization) echo qpanel-public ;;
	qpanel-admin-authenticated-authorization) echo qpanel-refresh ;;
	qpanel-admin-authenticated-resource) echo qpanel-resource ;;
	qpanel-authenticated-logout) echo qpanel-logout ;;
	"$REMINDERS") echo qpanel-reminders ;;
	*) return 1 ;;
	esac
}

# The key folder is the resource service's alone, so the key commands, which write the ring, run as its user.
QPANEL_KEY_USER="$(service_user qpanel-admin-authenticated-resource)"

# What a release installs: the services, the migration and key tool, the SPA. qpanel-common is not here: the others
# install it from the registry.
PACKAGES=("${SERVICES[@]/#/BEs/}" BEs/qpanel-db-setup qpanel-admin)

service_port() {
	case "$1" in
	qpanel-public-authorization) echo 4141 ;;
	qpanel-admin-authenticated-authorization) echo 4142 ;;
	qpanel-admin-authenticated-resource) echo 4143 ;;
	qpanel-authenticated-logout) echo 4144 ;;
	*) return 1 ;;
	esac
}

# Whether an address, as `ss` writes it, is the host's own loopback: 127.0.0.1 (the whole 127/8) or ::1.
is_loopback_address() {
	case "$1" in
	127.* | '[::1]') return 0 ;;
	*) return 1 ;;
	esac
}

# listening_addresses <port>: the local address of every TCP listener on the port, one per line, without the port. Fails
# when `ss` does, so that "nothing listens" is never taken for "ss did not answer". Nothing it prints is a secret.
listening_addresses() {
	local out
	out=$(ss -H -ltn "sport = :$1" 2> /dev/null) || return 1
	awk -v port="$1" '{ address = $4; sub(":" port "$", "", address); print address }' <<< "$out"
}

say() {
	printf '%s: %s\n' "$PROG" "$*"
}

warn() {
	printf '%s: %s\n' "$PROG" "$*" >&2
}

die() {
	local code="$1"
	shift
	warn "$*"
	exit "$code"
}

need_tools() {
	local tool
	for tool in "$@"; do
		command -v "$tool" > /dev/null 2>&1 || die "$EX_USAGE" "required tool not found: $tool"
	done
}

require_root() {
	[ "$(id -u)" = 0 ] || die "$EX_REFUSED" 'run this as root (sudo): it restarts units and changes user'
}

# The environments a host runs. `dev` and `test` are the developer PC's, which has no deploy.
valid_env() {
	[[ "$1" =~ ^(staging|prod)$ ]]
}

unit_of() {
	printf '%s@%s.service' "$1" "$ENV_NAME"
}

env_dir() {
	printf '%s/%s' "$QPANEL_ETC" "$ENV_NAME"
}

key_dir() {
	printf '%s/keys/%s' "$QPANEL_ETC" "$ENV_NAME"
}

key_file() {
	printf '%s/master-key.json' "$(key_dir)"
}

ring_backup_settings() {
	printf '%s/master-key-backup.env' "$(key_dir)"
}

# The inode, time and size of the master key ring: what tells one state of it from another without reading it.
ring_signature() {
	stat -c '%i %.9Y %s' -- "$(key_file)"
}

# Whether the ring as it is now is the one last backed up: ../rotate/master-key.sh leaves the mark.
ring_backed_up() {
	local mark="$QPANEL_STATE_DIR/$ENV_NAME/ring-backed-up" signature
	signature=$(ring_signature) || return 1
	[ -f "$mark" ] && [ "$(cat -- "$mark")" = "$signature" ]
}

# One deploy or rotation at a time: both restart services, and `master-key add-version` assumes a single operator. The
# lock file is in a folder of root's: opened by root in a folder somebody else can write to, it could be a link.
take_lock() {
	mkdir -p -- "$QPANEL_STATE_DIR" || die "$EX_REFUSED" "$QPANEL_STATE_DIR cannot be created"
	exec {LOCK_FD}>> "$QPANEL_STATE_DIR/ops.lock" || die "$EX_REFUSED" 'the lock file cannot be opened'
	flock -n "$LOCK_FD" || die "$EX_BUSY" 'another deploy or rotation is running'
}

# owner_and_mode <path>: sets FOUND_OWNER and FOUND_MODE.
owner_and_mode() {
	local found
	found=$(stat -c '%U %a' -- "$1") || return 1
	FOUND_OWNER="${found% *}"
	FOUND_MODE="${found##* }"
}

# file_problem <path> <owner>: succeeds when the path is a regular file (not a link) of that owner with nothing for its
# group or for others. Otherwise prints the reason and fails. Reads metadata only.
file_problem() {
	local path="$1" owner="$2"
	if [ -L "$path" ]; then
		echo 'is a symbolic link'
		return 1
	fi
	if [ ! -e "$path" ]; then
		echo 'is missing'
		return 1
	fi
	if [ ! -f "$path" ]; then
		echo 'is not a regular file'
		return 1
	fi
	if ! owner_and_mode "$path"; then
		echo 'cannot be inspected'
		return 1
	fi
	if [ "$FOUND_OWNER" != "$owner" ]; then
		echo "is owned by $FOUND_OWNER, not by $owner"
		return 1
	fi
	if [ $((8#$FOUND_MODE & 8#077)) -ne 0 ]; then
		echo "grants permissions to its group or to others (mode $FOUND_MODE)"
		return 1
	fi
}

# dir_problem <path> <owner>: a folder (not a link) of that owner which nobody else can write to.
dir_problem() {
	local path="$1" owner="$2"
	if [ -L "$path" ] || [ ! -d "$path" ]; then
		echo 'is missing or is not a folder'
		return 1
	fi
	if ! owner_and_mode "$path"; then
		echo 'cannot be inspected'
		return 1
	fi
	if [ "$FOUND_OWNER" != "$owner" ]; then
		echo "is owned by $FOUND_OWNER, not by $owner"
		return 1
	fi
	if [ $((8#$FOUND_MODE & 8#022)) -ne 0 ]; then
		echo "is writable by its group or by others (mode $FOUND_MODE)"
		return 1
	fi
}

# private_dir_problem <path> <owner>: a folder as dir_problem wants it, with nothing for its group or for others either.
private_dir_problem() {
	dir_problem "$1" "$2" || return 1
	if [ $((8#$FOUND_MODE & 8#077)) -ne 0 ]; then
		echo "grants permissions to its group or to others (mode $FOUND_MODE)"
		return 1
	fi
}

# Whether `GET /health` on the loopback port answers 200.
healthy() {
	local code
	code=$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 5 "http://127.0.0.1:$1/health" 2> /dev/null)
	[ "$code" = 200 ]
}

wait_healthy() {
	local attempt
	for ((attempt = 1; attempt <= QPANEL_HEALTH_ATTEMPTS; attempt++)); do
		healthy "$1" && return 0
		[ "$attempt" -eq "$QPANEL_HEALTH_ATTEMPTS" ] || sleep "$QPANEL_HEALTH_DELAY"
	done
	return 1
}

# Restarts one service and proves it stays up: `/health` answers 200, and a moment later the unit is still active and
# still answers (two services answer /health without asking a datastore, and one that crashes after its first answer is
# restarted by systemd).
restart_service() {
	local service="$1" unit port
	unit=$(unit_of "$service")
	port=$(service_port "$service") || return 1
	# A unit that ended again and again has used up its start limit, and systemd would refuse this start too: the one
	# of a rollback, or of an operator who fixed the cause. This also clears a failed state; it fails for a unit that
	# is not loaded, which the restart then reports.
	systemctl reset-failed "$unit" 2> /dev/null || true
	if ! systemctl restart "$unit"; then
		warn "systemctl restart $unit failed"
		return 1
	fi
	if ! wait_healthy "$port"; then
		warn "$unit did not answer 200 on 127.0.0.1:$port/health (journalctl -u $unit)"
		return 1
	fi
	sleep "$QPANEL_SETTLE_SECONDS"
	if ! systemctl is-active --quiet "$unit" || ! healthy "$port"; then
		warn "$unit answered and then stopped (journalctl -u $unit)"
		return 1
	fi
	say "$unit healthy"
}

# run_as_deploy <folder> <command…>: runs as the deploy user, in that folder, with an environment that holds nothing of
# the caller's. Git, Yarn and the builds never run as root.
run_as_deploy() {
	local dir="$1"
	shift
	(cd "$dir" && exec runuser -u "$QPANEL_DEPLOY_USER" -- env -i \
		HOME="$QPANEL_DEPLOY_HOME" USER="$QPANEL_DEPLOY_USER" LOGNAME="$QPANEL_DEPLOY_USER" PATH="$QPANEL_BUILD_PATH" \
		LANG=C.UTF-8 GIT_TERMINAL_PROMPT=0 COREPACK_ENABLE_DOWNLOAD_PROMPT=0 "$@")
}

# run_db_tool <release> <user> <env file or ''> <writable folder or ''> <qpanel-db-setup arguments…>
#
# Runs the release's qpanel-db-setup in a transient unit: systemd reads the env file as root and hands its values to the
# process of an unprivileged user, so no value passes through this shell, a command line or a file of ours.
run_db_tool() {
	local release="$1" user="$2" env_file="$3" writable="$4"
	shift 4
	local -a command=(
		systemd-run --quiet --wait --collect --pipe --uid="$user" --gid="$user"
		--working-directory="$release/BEs/qpanel-db-setup"
		-p UMask=0077 -p NoNewPrivileges=yes -p ProtectSystem=strict -p ProtectHome=yes -p PrivateTmp=yes
	)
	[ -z "$env_file" ] || command+=(-p "EnvironmentFile=$env_file")
	# A second env file, for the one command that takes two secrets from two places (`keygrip rewrap`).
	[ -z "${DB_TOOL_EXTRA_ENV_FILE:-}" ] || command+=(-p "EnvironmentFile=$DB_TOOL_EXTRA_ENV_FILE")
	[ -z "$writable" ] || command+=(-p "ReadWritePaths=$writable")
	# `--disable-sigusr1`: the resource service runs as the same user as the key commands, and a signal from it would
	# otherwise open an inspector in this process.
	"${command[@]}" -- "$QPANEL_NODE_DIR/bin/node" --disable-sigusr1 src/bin.mts "$@"
}

# swap_link <folder> <link name> <target>: points the link at the target in one rename, so that a reader sees the old
# target or the new one and never nothing.
swap_link() {
	local dir="$1" name="$2" target="$3" temporary
	temporary=".$name.new"
	run_as_deploy "$dir" rm -f -- "$temporary" || return 1
	run_as_deploy "$dir" ln -s -- "$target" "$temporary" || return 1
	run_as_deploy "$dir" mv -T -- "$temporary" "$name"
}
