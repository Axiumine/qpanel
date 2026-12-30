#!/usr/bin/env bash
# preflight.sh <staging|prod> [--migrate] [--prepare] — is this host ready for a deploy? (ADR-025)
#
# Checks versions, users, folders, and that every file a deploy or a service needs exists with a safe owner and mode.
# It changes nothing and it never prints the content of a file: an env file is asked, with `grep -q`, whether a line is
# there, and the report names the variable. A key file or a certificate is looked at by its metadata only.
#
#   --migrate   also check the migrator's env file, which only a deploy with --migrate reads
#   --prepare   the first deploy, before the master key exists: the key file is not required
#
# deploy.sh runs it first. Exit codes: 0 ready · 1 usage · 2 at least one check failed
set -uo pipefail

PROG=preflight
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

MIN_NODE=26.15.1
MIN_NGINX=1.25.1

[ "$#" -ge 1 ] || die "$EX_USAGE" 'usage: preflight.sh <staging|prod> [--migrate] [--prepare]'
ENV_NAME="$1"
shift
valid_env "$ENV_NAME" || die "$EX_USAGE" 'the environment must be staging or prod'
MIGRATE=0
PREPARE=0
while [ "$#" -gt 0 ]; do
	case "$1" in
	--migrate) MIGRATE=1 ;;
	--prepare) PREPARE=1 ;;
	*) die "$EX_USAGE" "unknown option: $1" ;;
	esac
	shift
done

require_root
need_tools stat grep sort sed head cmp

PASSED=0
FAILED=0

ok() {
	PASSED=$((PASSED + 1))
}

bad() {
	FAILED=$((FAILED + 1))
	warn "FAIL: $*"
}

# at_least <minimum> <version>
at_least() {
	[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]
}

# --- tools and versions ----------------------------------------------------------------------------------------------
for tool in git curl age systemctl systemd-run runuser flock nginx ss; do
	if command -v "$tool" > /dev/null 2>&1; then ok; else bad "required tool not found: $tool"; fi
done

# root_only <path>: owned by root and writable by root alone.
root_only() {
	owner_and_mode "$1" && [ "$FOUND_OWNER" = root ] && [ $((8#$FOUND_MODE & 8#022)) -eq 0 ]
}

# This script runs Node as root, and the services run it with the master key: it is looked at before it is run.
node="$QPANEL_NODE_DIR/bin/node"
node_safe=1
for path in "$QPANEL_NODE_DIR" "$QPANEL_NODE_DIR/bin" "$node"; do
	[ -e "$path" ] || continue
	if [ ! -L "$path" ] && root_only "$path"; then
		ok
	else
		node_safe=0
		bad "$path must be owned by root, writable by root only and not a link"
	fi
done
if [ "$node_safe" -eq 0 ]; then
	warn "note: $node was not run, so its version was not checked"
elif [ -x "$node" ]; then
	version=$("$node" --version 2> /dev/null)
	version="${version#v}"
	if [[ "$version" == 26.* ]] && at_least "$MIN_NODE" "$version"; then
		ok
	else
		bad "Node at $node is '$version'; qPanel needs 26.x, $MIN_NODE or later"
	fi
else
	bad "no Node at $node"
fi

if PATH="$QPANEL_BUILD_PATH" command -v yarn > /dev/null 2>&1; then ok; else bad 'no yarn on the build PATH (corepack enable)'; fi

if command -v nginx > /dev/null 2>&1; then
	version=$(nginx -v 2>&1 | sed -n 's|.*nginx/\([0-9][0-9.]*\).*|\1|p')
	if [ -n "$version" ] && at_least "$MIN_NGINX" "$version"; then
		ok
	else
		bad "nginx is '$version'; $MIN_NGINX or later is needed (nginx/README.md)"
	fi
fi

# --- users -----------------------------------------------------------------------------------------------------------
deploy_uid=$(id -u "$QPANEL_DEPLOY_USER" 2> /dev/null) || deploy_uid=''
if [ -n "$deploy_uid" ] && [ "$deploy_uid" != 0 ]; then ok; else bad "the deploy user $QPANEL_DEPLOY_USER is missing or is root"; fi
# Each unit has a user of its own (ADR-066): two names that are one user would let a service signal or read the other.
declare -A user_of_uid=()
for service in "${SERVICES[@]}" "$REMINDERS"; do
	user=$(service_user "$service")
	uid=$(id -u "$user" 2> /dev/null) || uid=''
	if [ -z "$uid" ] || [ "$uid" = 0 ]; then
		bad "the service user $user is missing or is root"
		continue
	fi
	ok
	if [ "$uid" = "$deploy_uid" ]; then bad "the service user $user must not be the deploy user, which owns the code"; fi
	if [ -n "${user_of_uid[$uid]:-}" ]; then
		bad "$user and ${user_of_uid[$uid]} are one user: each service needs its own"
	else
		user_of_uid[$uid]=$user
	fi
done

# --- these scripts ---------------------------------------------------------------------------------------------------
# Root runs them: whoever can write to them is root.
ops="$(dirname "$HERE")"
# Every file root runs or hands to Node: `key-ring-check.mjs` is one (S-40), so the list is by folder and not by extension.
for path in "$(dirname "$ops")" "$ops" "$ops"/deploy "$ops"/rotate "$ops"/backup "$ops"/deploy/*.sh "$ops"/rotate/*.sh "$ops"/backup/*.sh "$ops"/backup/*.mjs; do
	[ -e "$path" ] || continue
	if root_only "$path"; then
		ok
	else
		bad "$path must be owned by root and writable by root only: root runs these scripts"
	fi
done

# --- folders ---------------------------------------------------------------------------------------------------------
for dir in "$QPANEL_ROOT" "$QPANEL_ROOT/releases" "$QPANEL_WEB_ROOT" "$QPANEL_WEB_ROOT/releases"; do
	if reason=$(dir_problem "$dir" "$QPANEL_DEPLOY_USER"); then ok; else bad "$dir $reason"; fi
done
for link in "$QPANEL_ROOT/current" "$QPANEL_WEB_ROOT/dist"; do
	if [ -e "$link" ] && [ ! -L "$link" ]; then
		bad "$link is not a symbolic link; move it away, a deploy makes it one (ops/deploy/README.md)"
	else
		ok
	fi
done

# --- the deploy user holds no credential ---------------------------------------------------------------------------------
# It runs the dependency install scripts of the release, so anything it can read is read by them (S-09). The repos and the
# packages are public: the clone is anonymous and Yarn needs no token. A `gh` login, an `.npmrc` or an npm token in
# `.yarnrc.yml` is therefore a defect, not a requirement; `.yarnrc.yml` may still carry registry settings. Only metadata is
# looked at, and `grep -q` asks whether a setting is there: the report names it, never a value.
for file in "$QPANEL_DEPLOY_HOME/.config/gh/hosts.yml" "$QPANEL_DEPLOY_HOME/.npmrc"; do
	if [ -e "$file" ] || [ -L "$file" ]; then bad "$file exists: the deploy user needs no credential, remove it (ops/deploy/README.md)"; else ok; fi
done
yarnrc="$QPANEL_DEPLOY_HOME/.yarnrc.yml"
if [ -e "$yarnrc" ] || [ -L "$yarnrc" ]; then
	if reason=$(file_problem "$yarnrc" "$QPANEL_DEPLOY_USER"); then ok; else bad "$yarnrc $reason"; fi
	if grep -qE '^[[:space:]]*(npmAuthToken|npmAuthIdent)[[:space:]]*:' "$yarnrc" 2> /dev/null; then
		bad "$yarnrc sets an npm credential: the packages are public, remove it"
	else
		ok
	fi
fi

# --- env files -------------------------------------------------------------------------------------------------------
# env_defines <file> <name>: a line sets the name to something.
env_defines() {
	grep -qE "^$2=[\"']?[^\"'[:space:]]" "$1"
}

# env_is <file> <name> <value>: a line sets the name to exactly the value, quoted or not.
env_is() {
	grep -qxF -e "$2=$3" -e "$2=\"$3\"" -e "$2='$3'" "$1"
}

expect_defined() {
	local file="$1" name
	shift
	for name in "$@"; do
		if env_defines "$file" "$name"; then ok; else bad "$file does not set $name"; fi
	done
}

expect_value() {
	if env_is "$1" "$2" "$3"; then ok; else bad "$1 must set $2=$3"; fi
}

expect_role() {
	if grep -qE "^$2=[\"']?postgres(ql)?://$3:" "$1"; then ok; else bad "$1 must set $2 to a URL of the role $3"; fi
}

# Infisical (ADR-040): a file that sets any of its settings takes secrets from there, and they may be left out of it.
INFISICAL_SETTINGS=(INFISICAL_URL INFISICAL_CLIENT_ID INFISICAL_CLIENT_SECRET INFISICAL_PROJECT_ID INFISICAL_ENVIRONMENT)

uses_infisical() {
	local name
	for name in "${INFISICAL_SETTINGS[@]}"; do
		if env_defines "$1" "$name"; then return 0; fi
	done
	return 1
}

# expect_infisical <file>: all five settings, because a program given only some of them refuses to start, and the
# environment of this host, so that a server never reads another environment's secrets.
expect_infisical() {
	uses_infisical "$1" || return 0
	expect_defined "$1" "${INFISICAL_SETTINGS[@]}"
	expect_value "$1" INFISICAL_ENVIRONMENT "$ENV_NAME"
}

# held_here <file> <name>: the file is where the secret has to be, or sets it all the same: then it is checked.
held_here() {
	env_defines "$1" "$2" || ! uses_infisical "$1"
}

# checked_env_file <file>: its metadata is right, so it may be asked about its lines.
checked_env_file() {
	local reason name
	if ! reason=$(file_problem "$1" root); then
		bad "$1 $reason"
		return 1
	fi
	ok
	if grep -qE '^NODE_ENV=' "$1" && ! env_is "$1" NODE_ENV production; then
		bad "$1 sets NODE_ENV to something else than production (the units set it; remove the line)"
	fi
	for name in DATABASE_URL_TEST DATABASE_MIGRATOR_URL_TEST; do
		if env_defines "$1" "$name"; then bad "$1 sets $name, which belongs on a developer PC only"; fi
	done
	return 0
}

# no_tool_urls <file>: the connection URLs of the migrator and of the backup role are for tools; no service may hold one.
no_tool_urls() {
	local name
	for name in DATABASE_MIGRATOR_URL DATABASE_BACKUP_URL; do
		if env_defines "$1" "$name"; then bad "$1 sets $name: no service may hold it"; fi
	done
}

# expect_app_domain <file>: the links of the mails are built on APP_DOMAIN, and with mail set the resource service does not
# start on a value that is not an http(s) URL. A file that does not set it is not asked.
expect_app_domain() {
	env_defines "$1" APP_DOMAIN || return 0
	if grep -qE "^APP_DOMAIN=[\"']?https?://[^\"'[:space:]/]" "$1"; then
		ok
	else
		bad "$1 must set APP_DOMAIN to an http(s) URL, such as https://panel.example.test"
	fi
}

shared="$(env_dir)/shared.env"
if checked_env_file "$shared"; then
	expect_value "$shared" REDIS_IS_CLUSTER 1
	expect_value "$shared" REDIS_USERNAME "qpanel_$ENV_NAME"
	expect_value "$shared" REDIS_KEY "qpanel_$ENV_NAME:"
	expect_value "$shared" QPANEL_MASTER_KEY_PATH "$(key_file)"
	expect_defined "$shared" REDIS_DB1_HOST REDIS_DB1_PORT REDIS_DB2_HOST REDIS_DB2_PORT REDIS_DB3_HOST REDIS_DB3_PORT
	expect_infisical "$shared"
	for name in REDIS_PASSWORD KEYGRIP_KEK SESSION_SIGNING_KEY; do
		if held_here "$shared" "$name"; then expect_defined "$shared" "$name"; fi
	done
	# The public key is no secret and never comes from Infisical: the two services that only read a session cannot start without it.
	expect_defined "$shared" SESSION_VERIFY_KEY
	if held_here "$shared" DATABASE_URL; then expect_role "$shared" DATABASE_URL "qpanel_${ENV_NAME}_app"; fi
	no_tool_urls "$shared"
	expect_app_domain "$shared"
fi

for service in "${SERVICES[@]}"; do
	file="$(env_dir)/$service.env"
	checked_env_file "$file" || continue
	expect_value "$file" PORT "$(service_port "$service")"
	# The services listen on loopback by default (`HOST`, S-07); nginx is the only way in. A setting is a way to undo that.
	for host_setting in HOST; do
		if env_defines "$file" "$host_setting"; then
			if env_is "$file" "$host_setting" 127.0.0.1 || env_is "$file" "$host_setting" ::1 || env_is "$file" "$host_setting" localhost; then
				ok
			else
				bad "$file sets $host_setting to something else than the loopback: a service reachable from the LAN skips nginx (S-07)"
			fi
		fi
	done
	# The logout service reads no client address; the three others must take it from nginx.
	[ "$service" = qpanel-authenticated-logout ] || expect_value "$file" TRUST_PROXY 1
	no_tool_urls "$file"
	expect_app_domain "$file"
done

if [ "$MIGRATE" -eq 1 ]; then
	migrator="$(env_dir)/migrator.env"
	if checked_env_file "$migrator"; then
		expect_infisical "$migrator"
		if held_here "$migrator" DATABASE_MIGRATOR_URL; then
			expect_role "$migrator" DATABASE_MIGRATOR_URL "qpanel_${ENV_NAME}_migrator"
		fi
	fi
fi

# --- the master key ring and its backup settings ----------------------------------------------------------------------
if [ "$PREPARE" -eq 0 ]; then
	if reason=$(file_problem "$(key_file)" "$QPANEL_KEY_USER"); then
		ok
		# A deploy restarts the resource service, which loads the ring as it is. A key version that exists in this file
		# only would then wrap new secrets: losing the host would lose them.
		if ring_backed_up; then
			ok
		else
			bad "$(key_file) as it is now has no backup: run ops/rotate/master-key.sh $ENV_NAME backup (ops/rotate/README.md)"
		fi
	else
		bad "$(key_file) $reason"
	fi
fi
# Only the resource service may read the key folder (ADR-066).
if reason=$(private_dir_problem "$(key_dir)" "$QPANEL_KEY_USER"); then ok; else bad "$(key_dir) $reason"; fi
if reason=$(file_problem "$(ring_backup_settings)" "$QPANEL_KEY_USER"); then ok; else bad "$(ring_backup_settings) $reason"; fi

# --- the edge and the units -------------------------------------------------------------------------------------------
if [ -f "$QPANEL_CERT_DIR/qpanel.crt" ]; then ok; else bad "$QPANEL_CERT_DIR/qpanel.crt is missing (nginx/README.md)"; fi
if reason=$(file_problem "$QPANEL_CERT_DIR/qpanel.key" root); then ok; else bad "$QPANEL_CERT_DIR/qpanel.key $reason"; fi

for unit_file in "${UNIT_FILES[@]}"; do
	installed="$QPANEL_UNIT_DIR/$unit_file"
	if [ ! -f "$installed" ]; then
		bad "$installed is not installed (ops/deploy/README.md)"
		continue
	fi
	ok
	cmp -s "$installed" "$HERE/systemd/$unit_file" || warn "note: $installed differs from ops/deploy/systemd/$unit_file"
done

# The reminder mails the admin, with the resource service's mail settings. Mail is optional for the service, not for it.
resource_env="$(env_dir)/qpanel-admin-authenticated-resource.env"
if [ -f "$resource_env" ] && ! { env_defines "$resource_env" EMAIL_FROM && env_defines "$resource_env" APP_DOMAIN; }; then
	warn "note: no mail settings in $resource_env: $REMINDERS@$ENV_NAME would fail every day (ops/deploy/README.md)"
fi

# --- what listens now (S-07) -----------------------------------------------------------------------------------------------
# A service of the release that is running listens on the loopback and nowhere else; a LAN host that reached a port directly
# would skip nginx's LAN rule, its rate limits and its TLS, and would choose the address written to the audit rows.
for service in "${SERVICES[@]}"; do
	port=$(service_port "$service")
	if ! listeners=$(listening_addresses "$port"); then
		bad "the listening sockets cannot be read (ss failed)"
		break
	fi
	while IFS= read -r address; do
		[ -n "$address" ] || continue
		if is_loopback_address "$address"; then ok; else bad "something listens on $address:$port ($service): only 127.0.0.1 may, behind nginx"; fi
	done <<< "$listeners"
done

if [ "$FAILED" -ne 0 ]; then
	die "$EX_REFUSED" "$FAILED check(s) failed, $PASSED passed"
fi
say "ok: $PASSED checks passed for $ENV_NAME"
