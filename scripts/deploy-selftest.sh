#!/usr/bin/env bash
# deploy-selftest.sh — ops/deploy (preflight.sh, deploy.sh, the systemd units) against a pretend host: shims for git,
# yarn, node, systemctl, systemd-run, runuser and curl in a `mktemp -d` tree (scripts/ops-test-lib.sh). No real host is
# changed, nothing is fetched, no database and no key is touched.
#
# The single-quoted setups are expanded by `eval`, after the fixture they name exists, and the helpers they call are
# reached the same way.
# shellcheck disable=SC2016,SC2329,SC2012
set -uo pipefail

TEST_NAME=deploy-selftest
# shellcheck source=ops-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/ops-test-lib.sh"

V1='20260101T000001Z-v1.0.0'
V2='20260102T000002Z-v1.1.0'
V3='20260103T000003Z-v1.2.0'
V4='20260104T000004Z-v1.3.0'
V5='20260105T000005Z-v1.4.0'

COMMIT=1111111111111111111111111111111111111111

# deploy <release name> <args…>: a deploy whose release gets that name. The commit the tag is expected to name is given unless
# the test gives its own (`--commit`), because every deploy has to (S-31).
deploy() {
	local name="$1"
	shift
	case " $* " in
	*' --commit '*) QPANEL_RELEASE_STAMP="${name%%-*}" run deploy/deploy.sh "$@" ;;
	*) QPANEL_RELEASE_STAMP="${name%%-*}" run deploy/deploy.sh "$@" --commit "$COMMIT" ;;
	esac
}

first_deploy() {
	deploy "$V1" prod v1.0.0 --migrate
	[ "$RC" -eq 0 ] || fail 'fixture: the first deploy'
	clear_logs
	rm -f "$FIX/ctl"/restarted.*
}

current() {
	basename "$(readlink -f "$QPANEL_ROOT/current" 2> /dev/null)"
}

published() {
	readlink "$QPANEL_WEB_ROOT/dist" 2> /dev/null
}

# --- preflight ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: preflight"

make_fixture
run deploy/preflight.sh prod --migrate
check 'a ready host passes' equals "$RC" 0
check 'and says so' output_has 'checks passed for prod'
check 'no value of an env file is printed' no_secret_in_output
refute 'preflight changes no unit' logged systemctl 'restart'

# preflight_fails <label> <text expected> <setup command…>
preflight_fails() {
	local label="$1" text="$2"
	shift 2
	make_fixture
	"$@"
	# shellcheck disable=SC2086  # no option, or one word
	run deploy/preflight.sh prod ${PREFLIGHT_OPTIONS:-}
	if [ "$RC" -eq 2 ] && output_has "$text" && no_secret_in_output; then pass; else fail "$label (exit $RC)"; fi
}

shared() { printf '%s' "$HOST/etc/qpanel/prod/shared.env"; }
service_env() { printf '%s' "$HOST/etc/qpanel/prod/$1.env"; }
edit() { sed -i "$1" "$2"; }

preflight_fails 'a missing env file' 'shared.env is missing' eval 'rm "$(shared)"'
preflight_fails 'an env file others can read' 'grants permissions' eval 'chmod 644 "$(shared)"'
preflight_fails 'an env file of another owner' 'is owned by qpanel-resource, not by root' eval 'order "$(shared) qpanel-resource" owner'
preflight_fails 'an env file that is a link' 'is a symbolic link' eval 'mv "$(shared)" "$(shared).real"; ln -s "$(shared).real" "$(shared)"'
preflight_fails 'a missing variable' 'does not set KEYGRIP_KEK' eval 'edit "s/^KEYGRIP_KEK=.*/KEYGRIP_KEK=/" "$(shared)"'
preflight_fails 'no signing key for the sessions' 'does not set SESSION_SIGNING_KEY' eval 'edit "s/^SESSION_SIGNING_KEY=.*/SESSION_SIGNING_KEY=/" "$(shared)"'
preflight_fails 'no public key for the services that read the sessions' 'does not set SESSION_VERIFY_KEY' eval 'edit "s/^SESSION_VERIFY_KEY=.*/SESSION_VERIFY_KEY=/" "$(shared)"'
preflight_fails 'the prefix of another environment' 'must set REDIS_KEY=qpanel_prod:' eval 'edit "s/^REDIS_KEY=.*/REDIS_KEY=qpanel_dev:/" "$(shared)"'
preflight_fails 'a database role of another environment' 'a URL of the role qpanel_prod_app' eval 'edit "s/qpanel_prod_app/qpanel_dev_app/" "$(shared)"'
preflight_fails 'a migrator in the shared file' 'no service may hold it' eval 'echo "DATABASE_MIGRATOR_URL=x$SECRET_SENTINEL" >> "$(shared)"'
preflight_fails 'a backup URL in the shared file' 'sets DATABASE_BACKUP_URL: no service may hold it' \
	eval 'echo "DATABASE_BACKUP_URL=x$SECRET_SENTINEL" >> "$(shared)"'
preflight_fails 'a backup URL in a service file' 'sets DATABASE_BACKUP_URL: no service may hold it' \
	eval 'echo "DATABASE_BACKUP_URL=x$SECRET_SENTINEL" >> "$(service_env qpanel-authenticated-logout)"'
preflight_fails 'a migrator in a service file' 'sets DATABASE_MIGRATOR_URL: no service may hold it' \
	eval 'echo "DATABASE_MIGRATOR_URL=x$SECRET_SENTINEL" >> "$(service_env qpanel-authenticated-logout)"'
preflight_fails 'a master key path elsewhere' 'must set QPANEL_MASTER_KEY_PATH=' eval 'edit "s|^QPANEL_MASTER_KEY_PATH=.*|QPANEL_MASTER_KEY_PATH=/tmp/k|" "$(shared)"'
preflight_fails 'a test database on a server' 'belongs on a developer PC only' eval 'echo "DATABASE_URL_TEST=$SECRET_SENTINEL" >> "$(shared)"'
preflight_fails 'a wrong port' 'must set PORT=4143' eval 'edit "s/^PORT=.*/PORT=4999/" "$(service_env $RESOURCE)"'
preflight_fails 'no TRUST_PROXY behind nginx' 'must set TRUST_PROXY=1' eval 'edit "/^TRUST_PROXY/d" "$(service_env qpanel-public-authorization)"'
preflight_fails 'NODE_ENV of development' 'sets NODE_ENV' eval 'echo NODE_ENV=development >> "$(service_env qpanel-authenticated-logout)"'
preflight_fails 'a key file the group can read' 'master-key.json grants permissions' eval 'chmod 640 "$KEY_FILE"'
preflight_fails 'a key file of root' 'is owned by root, not by qpanel-resource' eval 'order "$KEY_FILE root" owner'
preflight_fails 'no key file' 'master-key.json is missing' eval 'rm "$KEY_FILE"'
preflight_fails 'a key folder others can write to' 'is writable by its group' eval 'chmod 770 "$HOST/etc/qpanel/keys/prod"'
# Only the resource service may read the key folder (ADR-066).
preflight_fails 'a key folder others can list' 'grants permissions to its group or to others (mode 755)' eval 'chmod 755 "$HOST/etc/qpanel/keys/prod"'
preflight_fails 'a key folder of another service' 'is owned by qpanel-public, not by qpanel-resource' \
	eval 'order "$HOST/etc/qpanel/keys/prod qpanel-public" owner'
preflight_fails 'a ring that was never backed up' 'master-key.json as it is now has no backup' \
	eval 'rm "$QPANEL_STATE_DIR/prod/ring-backed-up"'
preflight_fails 'a ring changed since its backup' 'run ops/rotate/master-key.sh prod backup' eval 'fake_ring 2 "1, 2"'
preflight_fails 'no ring backup settings' 'master-key-backup.env is missing' eval 'rm "$HOST/etc/qpanel/keys/prod/master-key-backup.env"'
preflight_fails 'a Node others can write to' 'bin/node must be owned by root' eval 'order "$QPANEL_NODE_DIR/bin/node 775" mode'
preflight_fails 'a Node folder of the deploy user' 'must be owned by root' eval 'order "$QPANEL_NODE_DIR qpanel-deploy" owner'
preflight_fails 'a Node folder that is a link' 'and not a link' eval 'mv "$QPANEL_NODE_DIR" "$HOST/node-real"; ln -s "$HOST/node-real" "$QPANEL_NODE_DIR"'
check 'a Node that is not safe is not run' output_has 'was not run'
preflight_fails 'an old Node' "is '26.12.0'" eval 'order v26.12.0 node-version'
preflight_fails 'Node 27' "is '27.0.0'" eval 'order v27.0.0 node-version'
preflight_fails 'an old nginx' "nginx is '1.24.0'" eval 'order 1.24.0 nginx-version'
for user in qpanel-public qpanel-refresh qpanel-resource qpanel-logout qpanel-reminders; do
	preflight_fails "no user $user" "the service user $user is missing or is root" eval "order $user no-user"
done
preflight_fails 'a service that runs as the deploy user' 'qpanel-logout must not be the deploy user' eval 'order "qpanel-logout 991" uid-of'
preflight_fails 'two services that are one user' 'qpanel-logout and qpanel-public are one user' eval 'order "qpanel-logout 981" uid-of'
preflight_fails 'a service user that is root' 'qpanel-refresh is missing or is root' eval 'order "qpanel-refresh 0" uid-of'
preflight_fails 'scripts that others can write to' 'writable by root only' eval 'order "$OPS_REAL/deploy/deploy.sh 775" mode'
preflight_fails 'scripts of another owner' 'owned by root' eval 'order "$OPS_REAL qpanel-deploy" owner'
preflight_fails 'a releases folder of root' 'is owned by root' eval 'order "$QPANEL_ROOT/releases root" owner'
preflight_fails 'a real folder where the SPA link goes' 'is not a symbolic link' eval 'mkdir "$QPANEL_WEB_ROOT/dist"'
# The deploy user holds no credential (S-09): a login, an .npmrc or an npm token there is the defect.
preflight_fails 'a gh login left on the deploy user' 'hosts.yml exists' \
	eval 'mkdir -p "$HOST/home/.config/gh"; secret_file "$HOST/home/.config/gh/hosts.yml" "token $SECRET_SENTINEL"'
preflight_fails 'an .npmrc on the deploy user' '.npmrc exists' eval 'secret_file "$HOST/home/.npmrc" "//registry.example.test/:_authToken=$SECRET_SENTINEL"'
preflight_fails 'an npm token in the yarn config' 'sets an npm credential' eval 'echo "npmAuthToken: $SECRET_SENTINEL" >> "$HOST/home/.yarnrc.yml"'
preflight_fails 'an npm ident in the yarn config' 'sets an npm credential' eval 'echo "  npmAuthIdent: $SECRET_SENTINEL" >> "$HOST/home/.yarnrc.yml"'
preflight_fails 'a yarn config others can read' '.yarnrc.yml grants permissions' eval 'chmod 644 "$HOST/home/.yarnrc.yml"'
make_fixture
rm "$HOST/home/.yarnrc.yml"
run deploy/preflight.sh prod
check 'no yarn config at all is fine: the packages are public' equals "$RC" 0
make_fixture
rm -rf "$HOST/home/.config"
run deploy/preflight.sh prod
check 'no gh login is fine: the clone is anonymous' equals "$RC" 0

# What a service is allowed to listen on (S-07): the loopback, behind nginx, and nothing else.
preflight_fails 'HOST set to every interface' 'sets HOST to something else than the loopback' eval 'echo HOST=0.0.0.0 >> "$(service_env $RESOURCE)"'
preflight_fails 'HOST set to a LAN address' 'sets HOST to something else than the loopback' eval 'echo HOST=192.0.2.9 >> "$(service_env qpanel-public-authorization)"'
for loopback in 127.0.0.1 ::1 localhost; do
	make_fixture
	echo "HOST=$loopback" >> "$(service_env "$RESOURCE")"
	run deploy/preflight.sh prod
	check "HOST=$loopback is accepted" equals "$RC" 0
done
preflight_fails 'a listener on 0.0.0.0' 'something listens on 0.0.0.0:4143' eval 'order 0.0.0.0:4143 listeners'
preflight_fails 'a listener on the IPv4 wildcard of ss' 'something listens on *:4141' eval 'order "*:4141" listeners'
preflight_fails 'a listener on the IPv6 wildcard' 'something listens on [::]:4142' eval 'order "[::]:4142" listeners'
preflight_fails 'a listener on a LAN address' 'something listens on 192.0.2.9:4144' eval 'order 192.0.2.9:4144 listeners'
preflight_fails 'one bad listener among good ones' 'something listens on 0.0.0.0:4142' \
	eval 'order 127.0.0.1:4141 listeners; order 0.0.0.0:4142 listeners; order "[::1]:4143" listeners'
preflight_fails 'a listing that cannot be read' 'listening sockets cannot be read' eval ': > "$FIX/ctl/ss-fails"'
make_fixture
order 127.0.0.1:4141 listeners
order "[::1]:4142" listeners
order 127.0.0.2:4143 listeners
order 0.0.0.0:9999 listeners
run deploy/preflight.sh prod
check 'loopback listeners, and a listener on another port, are fine' equals "$RC" 0

# The scripts root hands to Node are root's too (S-40).
preflight_fails 'a Node script of the backup folder that others can write to' 'writable by root only' \
	eval 'order "$OPS_REAL/backup/key-ring-check.mjs 775" mode'
preflight_fails 'no certificate' 'qpanel.crt is missing' eval 'rm "$HOST/certs/qpanel.crt"'
preflight_fails 'a TLS key others can read' 'qpanel.key grants permissions' eval 'chmod 644 "$HOST/certs/qpanel.key"'
preflight_fails 'a unit that is not installed' 'is not installed' eval 'rm "$HOST/units/$RESOURCE@.service"'
preflight_fails 'a reminder timer that is not installed' 'qpanel-domain-reminders@.timer is not installed' \
	eval 'rm "$HOST/units/qpanel-domain-reminders@.timer"'
make_fixture
run deploy/preflight.sh prod
check 'a host with no mail settings passes, and is told what that means' equals "$RC" 0
check 'the reminder would fail' output_has 'qpanel-domain-reminders@prod would fail every day'
printf 'EMAIL_FROM=panel@example.test\nAPP_DOMAIN=panel.example.test\n' >> "$(service_env "$RESOURCE")"
run deploy/preflight.sh prod
refute 'with mail settings it says nothing' output_has 'would fail every day'
PREFLIGHT_OPTIONS=--migrate preflight_fails 'no migrator file with --migrate' 'migrator.env is missing' eval 'rm "$HOST/etc/qpanel/prod/migrator.env"'
PREFLIGHT_OPTIONS=--migrate preflight_fails 'an app role in the migrator file' 'the role qpanel_prod_migrator' \
	eval 'edit "s/qpanel_prod_migrator/qpanel_prod_app/" "$HOST/etc/qpanel/prod/migrator.env"'

# Infisical (ADR-040): the secrets may come from there, and only the secrets.
migrator() { printf '%s' "$HOST/etc/qpanel/prod/migrator.env"; }

# with_infisical <file>: the five settings.
with_infisical() {
	{
		printf '%s=%s\n' INFISICAL_URL https://vault.example.test INFISICAL_CLIENT_ID identity
		printf '%s=%s\n' INFISICAL_CLIENT_SECRET "$SECRET_SENTINEL" INFISICAL_PROJECT_ID project
		printf '%s=%s\n' INFISICAL_ENVIRONMENT prod
	} >> "$1"
}

secrets_in_infisical() {
	with_infisical "$(shared)"
	with_infisical "$(migrator)"
	edit '/^REDIS_PASSWORD=/d; /^KEYGRIP_KEK=/d; /^DATABASE_URL=/d' "$(shared)"
	edit '/^DATABASE_MIGRATOR_URL=/d' "$(migrator)"
}

make_fixture
secrets_in_infisical
run deploy/preflight.sh prod --migrate
check 'a host whose secrets are in Infisical passes' equals "$RC" 0
check 'and no secret is printed' no_secret_in_output

preflight_fails 'an Infisical with a setting missing' 'does not set INFISICAL_CLIENT_SECRET' \
	eval 'secrets_in_infisical; edit "/^INFISICAL_CLIENT_SECRET=/d" "$(shared)"'
preflight_fails 'a setting without the address' 'does not set INFISICAL_URL' \
	eval 'echo INFISICAL_CLIENT_ID=identity >> "$(shared)"'
preflight_fails 'the Infisical environment of another host' 'must set INFISICAL_ENVIRONMENT=prod' \
	eval 'secrets_in_infisical; edit "s/^INFISICAL_ENVIRONMENT=.*/INFISICAL_ENVIRONMENT=dev/" "$(shared)"'
preflight_fails 'a database role of another environment beside Infisical' 'a URL of the role qpanel_prod_app' \
	eval 'with_infisical "$(shared)"; edit "s/qpanel_prod_app/qpanel_dev_app/" "$(shared)"'
preflight_fails 'no Redis name beside Infisical' 'does not set REDIS_DB1_HOST' \
	eval 'secrets_in_infisical; edit "/^REDIS_DB1_HOST=/d" "$(shared)"'
PREFLIGHT_OPTIONS=--migrate preflight_fails 'a migrator file with neither a URL nor Infisical' 'the role qpanel_prod_migrator' \
	eval 'edit "/^DATABASE_MIGRATOR_URL=/d" "$(migrator)"'
PREFLIGHT_OPTIONS=--migrate preflight_fails 'a migrator Infisical with a setting missing' 'does not set INFISICAL_PROJECT_ID' \
	eval 'secrets_in_infisical; edit "/^INFISICAL_PROJECT_ID=/d" "$(migrator)"'

make_fixture
rm "$HOST/etc/qpanel/prod/migrator.env" "$KEY_FILE" "$QPANEL_STATE_DIR/prod/ring-backed-up"
run deploy/preflight.sh prod --prepare
check 'before the first deploy neither the key nor the migrator file is asked for' equals "$RC" 0

make_fixture
order 1001 uid
run deploy/preflight.sh prod
check 'preflight refuses a user who is not root' equals "$RC" 2
run deploy/preflight.sh dev
check 'preflight knows staging and prod only' equals "$RC" 1

# --- first deploy --------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: first deploy"

# The commit the tag is expected to name (S-31): given, 40 digits, and the one the tag names, or nothing runs.
make_fixture
deploy "$V1" prod v1.0.0 --commit "$COMMIT"
check 'the tag names the expected commit: the deploy gets as far as the migrations rule' equals "$RC" 2
make_fixture
run deploy/deploy.sh prod v1.0.0 --migrate
check 'without --commit nothing is deployed' equals "$RC" 1
check 'and the usage says why' output_has '--commit <sha> is required'
refute 'no preflight ran, nothing was cloned' logged git clone
for bad_commit in 1111111 "${COMMIT//1/A}" "${COMMIT}0" 'main' ''; do
	make_fixture
	run deploy/deploy.sh prod v1.0.0 --commit "$bad_commit" --migrate
	check "--commit '$bad_commit' is refused as a usage error" equals "$RC" 1
	refute "and nothing was cloned for it" logged git clone
done
make_fixture
run deploy/deploy.sh prod v1.0.0 --migrate --commit
check '--commit with no value is a usage error' equals "$RC" 1
make_fixture
printf '%s\n' 2222222222222222222222222222222222222222 > "$FIX/ctl/tag-commit"
deploy "$V1" prod v1.0.0 --migrate
check 'a tag that names another commit is refused' equals "$RC" 2
check 'and the refusal says so' output_has 'names a commit other than the one given with --commit'
refute 'nothing was installed' logged yarn install
refute 'nothing was restarted' logged systemctl restart
refute 'the release is not kept' test -e "$QPANEL_ROOT/releases/$V1"

make_fixture
deploy "$V1" prod v1.0.0
check 'a release with migrations needs --migrate or --skip-migrations' equals "$RC" 2
check 'the refusal names the files' output_has '20260101000000-first.mts'
refute 'nothing is left of the refused release' test -e "$QPANEL_ROOT/releases/$V1"
check 'removed by the deploy user, not by root' logged runuser "rm -rf -- $V1"
refute 'nothing was installed' logged yarn install
refute 'nothing was restarted' logged systemctl restart

make_fixture
rm "$KEY_FILE"
deploy "$V1" prod v1.0.0 --prepare
check '--prepare builds a release' equals "$RC" 0
check 'the release is kept' test -f "$QPANEL_ROOT/releases/$V1/qpanel-admin/dist/index.html"
refute '--prepare switches nothing' test -e "$QPANEL_ROOT/current"
refute '--prepare publishes nothing' test -e "$QPANEL_WEB_ROOT/dist"
refute '--prepare restarts nothing' logged systemctl restart
refute '--prepare runs no migration' test -e "$FIX/log/systemd-run.log"

make_fixture
export LEAK_CANARY=leaked
GIT_DIR="$FIX/not-a-repository" GIT_WORK_TREE="$FIX" deploy "$V1" prod v1.0.0 --migrate
unset LEAK_CANARY
check 'the first deploy succeeds' equals "$RC" 0
check 'current points at the release' equals "$(current)" "$V1"
check 'the four services restart one at a time, in order' equals "$(restarted)" \
	'public-authorization admin-authenticated-authorization admin-authenticated-resource authenticated-logout '
check 'each is asked on its health port' equals "$(cut -d: -f3 "$FIX/log/curl.log" | cut -d/ -f1 | uniq | tr '\n' ' ')" '4141 4142 4143 4144 '
check 'the SPA link points at the published copy' equals "$(published)" "releases/$V1"
check 'the SPA is served from it' test -f "$QPANEL_WEB_ROOT/dist/index.html"
check 'the migrations: status, then up' equals "$(grep -c . "$FIX/log/tool.log")/$(head -n 1 "$FIX/log/tool.log")/$(tail -n 1 "$FIX/log/tool.log")" \
	'2/migrate status/migrate up'
check 'as the deploy user' logged systemd-run '--uid=qpanel-deploy'
check 'with no inspector on a signal' logged systemd-run '/bin/node --disable-sigusr1 src/bin.mts migrate up'
check 'with the migrator env file, read by systemd' logged systemd-run "EnvironmentFile=$QPANEL_ETC/prod/migrator.env"
refute 'and no other env file' logged systemd-run 'shared.env'
check 'all six packages are installed immutably' equals "$(count_logged yarn ' install')" 6
check 'two are built' equals "$(grep ' build' "$FIX/log/yarn.log" | tr '\n' ' ')" 'qpanel-public-authorization build qpanel-admin build '
check 'the tag is cloned over HTTPS, submodules included' logged git \
	'clone --quiet --depth 1 --branch v1.0.0 --recurse-submodules --shallow-submodules -- https://github.example.test/qpanel.git'
check 'with no credential helper: the clone is anonymous' logged git '-c credential.helper= clone --quiet'
refute 'and gh is not the helper' logged git 'gh auth git-credential'
refute 'GIT_DIR does not reach git' logged git "GIT_DIR=$FIX"
check 'git runs with the deploy user home and no prompt' logged git \
	"env: HOME=$QPANEL_DEPLOY_HOME GIT_DIR=unset GIT_TERMINAL_PROMPT=0 leaked=no"
refute 'every change of user is to the deploy user' grep -qv -e '^qpanel-deploy: ' "$FIX/log/runuser.log"
refute 'no git call sees the environment of root' logged git 'leaked=leaked'
check 'git, yarn and the copy run as the deploy user' logged runuser 'qpanel-deploy: env -i'
check 'no secret is printed' no_secret_in_output
refute 'nor handed to a command line' grep -rqF "$SECRET_SENTINEL" "$FIX/log"
check 'no half-made link is left' equals "$(find "$QPANEL_ROOT" "$QPANEL_WEB_ROOT" -maxdepth 1 -name '.*.new' | wc -l)" 0

# --- the SPA's build settings: its version and its error reporting -------------------------------------------------------
echo "$TEST_NAME: the SPA's build settings"

# Both made up.
REPORT_URL='https://madeUpKey@collector.example.test/4411'
FILED_AS='filed-as-4411'

# The yarn calls (version, installs, builds) that were given either setting, one per line.
given() {
	grep -v 'dsn=unset environment=unset ' "$FIX/log/yarn-env.log"
}

# The yarn calls that were given a version, one per line.
versioned() {
	grep -v ' version=unset ' "$FIX/log/yarn-env.log"
}

make_fixture
VITE_APP_VERSION=v9.9.9 VITE_GRAPHQL_ENDPOINT_LOGOUT=/not-passed deploy "$V1" prod v1.0.0 --migrate
check 'a deploy with neither setting succeeds' equals "$RC" 0
check 'every yarn call is recorded, and none sees another VITE_ variable' equals \
	"$(count_logged yarn-env ' others=0')/$(grep -c . "$FIX/log/yarn-env.log")" '9/9'
check 'the SPA build, and it alone, is given the tag as its version, whatever the caller set' equals "$(versioned)" \
	'qpanel-admin build dsn=unset environment=unset version=v1.0.0 others=0'
refute 'no yarn call is given either one' given
check 'only that command names a setting, the version' equals \
	"$(count_logged runuser 'VITE_')/$(count_logged runuser 'VITE_APP_VERSION=v1.0.0 yarn build')" '1/1'

make_fixture
VITE_SENTRY_DSN="$REPORT_URL" VITE_SENTRY_ENVIRONMENT="$FILED_AS" VITE_GRAPHQL_ENDPOINT_LOGOUT=/not-passed \
	deploy "$V1" prod v1.0.0 --migrate
check 'a deploy with both settings succeeds' equals "$RC" 0
check 'the SPA build, and it alone, is given them' equals "$(given)" \
	"qpanel-admin build dsn=$REPORT_URL environment=$FILED_AS version=v1.0.0 others=0"
refute 'the DSN is not printed' output_has 'madeUpKey'
refute 'nor the environment' output_has "$FILED_AS"
check 'it is still built as the deploy user' logged runuser "VITE_SENTRY_ENVIRONMENT=$FILED_AS yarn build"
check 'only that command names them' equals "$(count_logged runuser 'VITE_')" 1

make_fixture
VITE_SENTRY_DSN="$REPORT_URL" deploy "$V1" prod v1.0.0 --prepare
check '--prepare hands on the one that is set, alone' equals "$(given)" \
	"qpanel-admin build dsn=$REPORT_URL environment=unset version=v1.0.0 others=0"

make_fixture
VITE_SENTRY_DSN='' VITE_SENTRY_ENVIRONMENT='' deploy "$V1" prod v1.0.0 --prepare
check 'empty settings are as no settings' equals "$RC" 0
refute 'nothing is handed on' given
refute 'not even an empty one' logged runuser 'VITE_SENTRY'

# --- the next deploy -----------------------------------------------------------------------------------------------------
echo "$TEST_NAME: next deploys"

make_fixture
first_deploy
deploy "$V2" prod v1.1.0
check 'a release with no new migration needs no flag' equals "$RC" 0
check 'current moves' equals "$(current)" "$V2"
check 'the SPA moves' equals "$(published)" "releases/$V2"
refute 'without --migrate the migrator is never used' test -e "$FIX/log/systemd-run.log"
check 'the previous release is kept' test -d "$QPANEL_ROOT/releases/$V1"

make_fixture
first_deploy
order 20260103000000-third.mts migrations
deploy "$V2" prod v1.1.0
check 'a new migration stops a deploy with no flag' equals "$RC" 2
check 'current stays' equals "$(current)" "$V1"
check 'only the new file is named' output_has '1 migration file(s)'
deploy "$V2" prod v1.1.0 --skip-migrations
check '--skip-migrations deploys it' equals "$RC" 0
refute 'and applies nothing' test -e "$FIX/log/systemd-run.log"

make_fixture
first_deploy
: > "$FIX/ctl/ops-differ"
echo '# changed' >> "$HOST/units/$RESOURCE@.service"
deploy "$V2" prod v1.1.0
check 'changed scripts and units are reported, not installed' equals "$RC" 0
check 'the scripts' output_has 'update the operations checkout'
check 'the unit' output_has "$RESOURCE@.service of v1.1.0 differs from the installed unit"

make_fixture
first_deploy
echo '# changed' >> "$HOST/units/qpanel-domain-reminders@.timer"
order qpanel-domain-reminders disabled
deploy "$V2" prod v1.1.0
check 'a changed timer and a timer not enabled are only notes' equals "$RC" 0
check 'the timer file' output_has 'qpanel-domain-reminders@.timer of v1.1.0 differs from the installed unit'
check 'the timer not enabled' output_has 'qpanel-domain-reminders@prod.timer is not enabled'

# --- migrations that were skipped stay on record until they are applied ------------------------------------------------
echo "$TEST_NAME: skipped migrations"

THIRD=20260103000000-third.mts

make_fixture
first_deploy
order "$THIRD" migrations
deploy "$V2" prod v1.1.0 --skip-migrations
check 'a deploy that skips a migration' equals "$RC" 0
deploy "$V3" prod v1.2.0
check 'the next deploy with no flag is refused' equals "$RC" 2
check 'the skipped file is named' output_has "$THIRD"
check 'as one that was skipped' output_has 'skipped by an earlier deploy'
check 'current stays' equals "$(current)" "$V2"
deploy "$V3" prod v1.2.0 --skip-migrations
check 'skipping it again deploys' equals "$RC" 0
check 'and says it is not applied' output_has 'skipping 1 migration file(s)'
deploy "$V4" prod v1.3.0
check 'and it is still reported' equals "$RC" 2
order 'migrate up' fail-tool
deploy "$V4" prod v1.3.0 --migrate
check 'a migration that fails' equals "$RC" 4
rm "$FIX/ctl/fail-tool"
deploy "$V4" prod v1.3.0
check 'leaves it on record' equals "$RC" 2
deploy "$V4" prod v1.3.0 --migrate
check 'applying it' equals "$RC" 0
deploy "$V5" prod v1.4.0
check 'ends the reports' equals "$RC" 0

make_fixture
first_deploy
order "$THIRD" migrations
deploy "$V2" prod v1.1.0 --skip-migrations
sed -i "/$THIRD/d" "$FIX/ctl/migrations"
deploy "$V3" prod v1.0.1
check 'an older release without the file needs no flag' equals "$RC" 0
deploy "$V4" prod v1.0.2 --migrate
check 'applying its migrations' equals "$RC" 0
order "$THIRD" migrations
deploy "$V5" prod v1.4.0
check 'does not apply the one it lacks' equals "$RC" 2

make_fixture
deploy "$V1" prod v1.0.0 --skip-migrations
check 'a first deploy that skips every migration' equals "$RC" 0
deploy "$V2" prod v1.1.0
check 'is remembered too' equals "$RC" 2
check 'each file' output_has '2 migration file(s)'

make_fixture
first_deploy
order "$THIRD" migrations
order "4141 $V2" unhealthy
deploy "$V2" prod v1.1.0 --skip-migrations
rm "$FIX/ctl/unhealthy"
deploy "$V3" prod v1.2.0
check 'after a skipping deploy that was rolled back, it is still asked about' equals "$RC" 2

# --- a master key ring with no backup is not loaded ----------------------------------------------------------------------
echo "$TEST_NAME: the ring's backup"

make_fixture
first_deploy
run rotate/master-key.sh prod backup
: > "$FIX/ctl/fail-age"
run rotate/master-key.sh prod add
check 'fixture: a new key version whose backup failed' equals "$RC/$(ring_field current)" 7/2
clear_logs
deploy "$V2" prod v1.1.0
check 'a deploy then is refused' equals "$RC" 2
check 'and says why' output_has 'has no backup'
refute 'nothing is fetched' logged git clone
refute 'the resource service is not restarted' logged systemctl restart
rm "$FIX/ctl/fail-age"
run rotate/master-key.sh prod backup
deploy "$V2" prod v1.1.0
check 'once the ring is backed up, the deploy goes through' equals "$RC" 0

# unchanged <label> <exit code>: the deploy failed and the running release was never touched.
unchanged() {
	if [ "$RC" -eq "$2" ] && [ "$(current)" = "$V1" ] && [ "$(published)" = "releases/$V1" ] \
		&& [ ! -e "$QPANEL_ROOT/releases/$V2" ] && ! logged systemctl restart; then
		pass
	else
		fail "$1 (exit $RC)"
	fi
}

for case in 'fail-clone 3' 'not-a-tag 2'; do
	make_fixture
	first_deploy
	: > "$FIX/ctl/${case% *}"
	deploy "$V2" prod v1.1.0
	unchanged "${case% *}" "${case#* }"
done

make_fixture
first_deploy
order BEs/qpanel-authenticated-logout missing-package
deploy "$V2" prod v1.1.0
unchanged 'a submodule that was not checked out' 3

make_fixture
first_deploy
order 3.6.4 yarn-version
deploy "$V2" prod v1.1.0
unchanged 'another yarn' 3

for case in 'qpanel-authenticated-logout install' 'qpanel-public-authorization build' 'qpanel-admin build'; do
	make_fixture
	first_deploy
	order "$case" fail-yarn
	deploy "$V2" prod v1.1.0
	unchanged "a failing $case" 3
done

make_fixture
first_deploy
order qpanel-admin empty-build
deploy "$V2" prod v1.1.0
unchanged 'a build with no index.html' 3

for step in status up; do
	make_fixture
	first_deploy
	order "migrate $step" fail-tool
	deploy "$V2" prod v1.1.0 --migrate
	unchanged "a failing migrate $step" 4
done

make_fixture
first_deploy
rm "$(shared)"
deploy "$V2" prod v1.1.0
unchanged 'a failing preflight' 2
refute 'and nothing is fetched' logged git clone

for arguments in 'prod main' 'prod v1' 'prod v1.1.0;id' 'dev v1.1.0' 'prod v1.1.0 --force'; do
	make_fixture
	# shellcheck disable=SC2086
	deploy "$V2" $arguments
	if [ "$RC" -eq 1 ] && ! logged git clone; then pass; else fail "refused arguments: $arguments"; fi
done
make_fixture
deploy "$V2" prod v1.1.0 --migrate --skip-migrations
check 'contradicting options are refused' equals "$RC" 1
QPANEL_REPO_URL='git@github.com:Axiumine/qpanel.git' deploy "$V2" prod v1.1.0
check 'an SSH repository URL is refused' equals "$RC" 2
order 1001 uid
deploy "$V2" prod v1.1.0
check 'a deploy needs root' equals "$RC" 2
refute 'none of these cloned' logged git clone

make_fixture
mkdir -p "$QPANEL_STATE_DIR"
exec {held}> "$QPANEL_STATE_DIR/ops.lock"
flock -n "$held"
deploy "$V2" prod v1.1.0
check 'a second deploy at the same time is refused' equals "$RC" 9
exec {held}>&-

# --- rollback --------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: rollback"

# rolled_back <label>: exit 5, the previous release runs again and the SPA never moved.
rolled_back() {
	if [ "$RC" -eq 5 ] && [ "$(current)" = "$V1" ] && [ "$(published)" = "releases/$V1" ]; then
		pass
	else
		fail "$1 (exit $RC, current $(current))"
	fi
}

make_fixture
first_deploy
order "4143 $V2" unhealthy
deploy "$V2" prod v1.1.0
rolled_back 'an unhealthy service'
check 'the services after it were never restarted onto the new release' equals "$(restarted)" \
	'public-authorization admin-authenticated-authorization admin-authenticated-resource public-authorization admin-authenticated-authorization admin-authenticated-resource '
check 'the restarts of the rollback run the old release' equals "$(grep -c "current=$V1" "$FIX/log/systemctl.log")" 3
check 'it says so' output_has 'the previous state is back'
check 'the failed release is kept for a look' test -d "$QPANEL_ROOT/releases/$V2"
refute 'no word about migrations' output_has 'the migrations were applied'

make_fixture
first_deploy
order "qpanel-public-authorization $V2" fail-restart
deploy "$V2" prod v1.1.0
rolled_back 'a restart that fails'

# A release that ends at start uses up the unit's start limit: without a reset the previous release could not start.
make_fixture
first_deploy
order "qpanel-public-authorization $V2" crash-loop
order "4141 $V2" unhealthy
deploy "$V2" prod v1.1.0
rolled_back 'a new release that crash-loops'
check 'the previous release starts again' output_has 'qpanel-public-authorization@prod.service healthy'
one_start='reset-failed qpanel-public-authorization@prod.service restart qpanel-public-authorization@prod.service '
check 'the start limit is cleared before each start, the rollback'"'"'s too' equals \
	"$(grep -e '^restart ' -e '^reset-failed ' "$FIX/log/systemctl.log" | cut -d' ' -f1,2 | tr '\n' ' ')" "$one_start$one_start"

make_fixture
first_deploy
order "qpanel-authenticated-logout $V2" inactive
deploy "$V2" prod v1.1.0
rolled_back 'a service that answers and then stops'
check 'it says which' output_has 'answered and then stopped'

make_fixture
first_deploy
: > "$QPANEL_WEB_ROOT/releases/$V2"
deploy "$V2" prod v1.1.0
rolled_back 'an SPA that cannot be published'
check 'all four go back' equals "$(grep -c "current=$V1" "$FIX/log/systemctl.log")" 4

make_fixture
first_deploy
order "4141 $V2" unhealthy
deploy "$V2" prod v1.1.0 --migrate
rolled_back 'a rollback after a migration'
check 'the migrations are said to stay' output_has 'the migrations were applied and stay applied'
refute 'no migration is reverted' logged tool 'migrate down'

make_fixture
first_deploy
order '4141 Z-v1' unhealthy
deploy "$V2" prod v1.1.0
check 'a rollback that fails too is its own exit code' equals "$RC" 6
check 'and is said loudly' output_has 'THE ROLLBACK FAILED'
check 'with each unit by name, so that a stopped one shows too' output_has \
	'systemctl status qpanel-public-authorization@prod qpanel-admin-authenticated-authorization@prod qpanel-admin-authenticated-resource@prod qpanel-authenticated-logout@prod;'
check 'current is the old release all the same' equals "$(current)" "$V1"

make_fixture
order "4142 $V1" unhealthy
deploy "$V1" prod v1.0.0 --migrate
check 'a first deploy that fails exits 5' equals "$RC" 5
refute 'it leaves no current release' test -e "$QPANEL_ROOT/current"
refute 'and publishes no SPA' test -e "$QPANEL_WEB_ROOT/dist"
check 'and stops what it started' equals "$(sed -n 's/^stop qpanel-\(.*\)@prod\.service$/\1/p' "$FIX/log/systemctl.log" | tr '\n' ' ')" \
	'public-authorization admin-authenticated-authorization '

# --- pruning ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: pruning"

make_fixture
first_deploy
for n in 2 3 4; do
	QPANEL_KEEP_RELEASES=2 deploy "2026010${n}T000000Z-v1.0.$n" prod "v1.0.$n"
done
mkdir "$QPANEL_ROOT/releases/keep-me"
QPANEL_KEEP_RELEASES=2 deploy 20260105T000000Z-v1.0.5 prod v1.0.5
check 'the newest releases stay, other names are not touched' equals "$(ls "$QPANEL_ROOT/releases" | tr '\n' ' ')" \
	'20260104T000000Z-v1.0.4 20260105T000000Z-v1.0.5 keep-me '
check 'old releases are removed by the deploy user' logged runuser 'rm -rf -- 20260103T000000Z-v1.0.3'
refute 'nothing is written by root in the deploy folders' test -e "$QPANEL_ROOT/.ops.lock"
check 'the same for the SPA copies' equals "$(ls "$QPANEL_WEB_ROOT/releases" | tr '\n' ' ')" \
	'20260104T000000Z-v1.0.4 20260105T000000Z-v1.0.5 '

make_fixture
first_deploy
# The release running now is older than the others by name, and is what a failed deploy would go back to.
mkdir "$QPANEL_ROOT/releases/20270101T000000Z-v9.0.0" "$QPANEL_ROOT/releases/20270102T000000Z-v9.0.1"
QPANEL_KEEP_RELEASES=1 deploy "$V2" prod v1.1.0
check 'the release just replaced is never pruned' test -d "$QPANEL_ROOT/releases/$V1"
check 'nor the one just deployed' test -d "$QPANEL_ROOT/releases/$V2"

# --- the units ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: systemd units"

# shellcheck disable=SC2034  # read by the sourced file
PROG="$TEST_NAME" ENV_NAME=prod
# shellcheck source=../ops/deploy/lib.sh
. "$OPS_REAL/deploy/lib.sh"

has_line() {
	grep -qxF -- "$2" "$1"
}

check 'the units are the four services and the reminder' equals "$(cd "$OPS_REAL/deploy/systemd" && ls | LC_ALL=C sort | tr '\n' ' ')" \
	"$(printf '%s\n' "${UNIT_FILES[@]}" | LC_ALL=C sort | tr '\n' ' ')"
check 'each unit has a user of its own' equals "$(cat "$OPS_REAL"/deploy/systemd/*.service | grep -c '^User=')" \
	"$(cat "$OPS_REAL"/deploy/systemd/*.service | grep '^User=' | sort -u | grep -c .)"
for service in "${SERVICES[@]}"; do
	unit="$OPS_REAL/deploy/systemd/$service@.service"
	for line in "User=$(service_user "$service")" "Group=$(service_user "$service")" NoNewPrivileges=yes ProtectSystem=strict ProtectHome=yes PrivateTmp=yes \
		PrivateDevices=yes CapabilityBoundingSet= UMask=0077 'SystemCallFilter=@system-service' Restart=on-failure \
		'Environment=NODE_ENV=production' "WorkingDirectory=/opt/qpanel/current/BEs/$service" \
		'EnvironmentFile=/etc/qpanel/%i/shared.env' "EnvironmentFile=/etc/qpanel/%i/$service.env" PrivateUsers=yes; do
		check "$service: $line" has_line "$unit" "$line"
	done
	refute "$service: no W^X, which kills Node" grep -qE '^MemoryDenyWriteExecute=' "$unit"
	# The second wall behind the separate users (ADR-066): SIGUSR1 opens Node's inspector to whoever may signal the process.
	check "$service: no sibling can open an inspector in it" grep -qE '^ExecStart=/opt/qpanel-node/bin/node --disable-sigusr1 ' "$unit"
	check "$service: no value is written in the unit" equals "$(grep -c '^Environment=' "$unit")" 1
	check "$service: the migrator URL never reaches it" grep -qE '^UnsetEnvironment=.*DATABASE_MIGRATOR_URL' "$unit"
	check "$service: the backup role's URL never reaches it" grep -qE '^UnsetEnvironment=.*DATABASE_BACKUP_URL' "$unit"
	# S-01, ADR-053: the key that signs a session reaches the two services that write one, and not the two that only read.
	case "$service" in
	"$RESOURCE" | qpanel-authenticated-logout)
		check "$service: the signing key of the sessions never reaches it" grep -qE '^UnsetEnvironment=.*SESSION_SIGNING_KEY' "$unit"
		;;
	*)
		refute "$service: the signing key of the sessions reaches it, it writes sessions" grep -qE '^UnsetEnvironment=.*SESSION_SIGNING_KEY' "$unit"
		;;
	esac
	if [ "$service" = "$RESOURCE" ]; then
		check "$service: sees the key and not the env files" has_line "$unit" 'InaccessiblePaths=-/etc/qpanel/%i'
	else
		check "$service: sees nothing of /etc/qpanel" has_line "$unit" 'InaccessiblePaths=-/etc/qpanel'
		check "$service: is not told where the key is" grep -qE '^UnsetEnvironment=.*QPANEL_MASTER_KEY_PATH' "$unit"
	fi

	# Against the repository of the service, when it is checked out (CI checks out the root alone).
	package="$REPO/BEs/$service/package.json"
	if [ ! -f "$package" ]; then
		skip "$service is not checked out: its start command and port are not compared"
		continue
	fi
	start=$(sed -n 's/^ *"start": "node \(.*\)",$/\1/p' "$package")
	check "$service: the unit runs the package's start command" has_line "$unit" \
		"ExecStart=/opt/qpanel-node/bin/node --disable-sigusr1 $start"
	declared=$(sed -n 's/^PORT=\([0-9]*\)$/\1/p' "$REPO/BEs/$service/env.example")
	[ -z "$declared" ] || check "$service: the port of its template" equals "$(service_port "$service")" "$declared"
done

unit="$OPS_REAL/deploy/systemd/$REMINDERS@.service"
for line in Type=oneshot "User=$(service_user "$REMINDERS")" "Group=$(service_user "$REMINDERS")" NoNewPrivileges=yes \
	ProtectSystem=strict ProtectHome=yes PrivateTmp=yes PrivateDevices=yes CapabilityBoundingSet= UMask=0077 PrivateUsers=yes \
	'SystemCallFilter=@system-service' 'Environment=NODE_ENV=production' 'InaccessiblePaths=-/etc/qpanel' \
	"WorkingDirectory=/opt/qpanel/current/BEs/$RESOURCE" \
	'ExecStart=/opt/qpanel-node/bin/node --disable-sigusr1 src/cli/domainReminders.mts'; do
	check "reminder: $line" has_line "$unit" "$line"
done
for name in QPANEL_MASTER_KEY_PATH KEYGRIP_KEK SESSION_SIGNING_KEY REDIS_PASSWORD DATABASE_MIGRATOR_URL DATABASE_BACKUP_URL; do
	check "reminder: $name never reaches it" grep -qE "^UnsetEnvironment=(.* )?$name( |\$)" "$unit"
done
timer="$OPS_REAL/deploy/systemd/$REMINDERS@.timer"
check 'reminder: every day' grep -qE '^OnCalendar=\*-\*-\* ' "$timer"
check 'reminder: a missed run is made up' has_line "$timer" 'Persistent=true'

# --- uninstall ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: uninstall"

make_fixture
first_deploy
mkdir -p "$HOST/units/qpanel-authenticated-logout@.service.d"
run deploy/uninstall.sh prod
check 'without --yes it ends well' equals "$RC" 0
check 'and says that nothing changed' output_has 'nothing was changed'
check 'the units stay' test -f "$HOST/units/qpanel-authenticated-logout@.service"
check 'the release stays' test -d "$QPANEL_ROOT/releases/$V1"
refute 'no unit is touched' logged systemctl 'disable'

run deploy/uninstall.sh prod --yes
check 'uninstall ends well' equals "$RC" 0
for service in "${SERVICE_NAMES[@]}"; do
	check "$service is stopped and disabled" logged systemctl "disable $service@prod.service"
done
check 'the reminder timer too' logged systemctl 'disable qpanel-domain-reminders@prod.timer'
check 'systemd reads the units again' logged systemctl 'daemon-reload'
check 'no unit file or drop-in is left' equals "$(ls -A "$HOST/units")" ''
refute 'the releases are gone' test -e "$QPANEL_ROOT/releases"
refute 'and the current link' test -L "$QPANEL_ROOT/current"
refute 'the SPA releases are gone' test -e "$QPANEL_WEB_ROOT/releases"
refute 'and its link' test -L "$QPANEL_WEB_ROOT/dist"
check 'the key ring stays' test -f "$KEY_FILE"
check 'the env files stay' test -f "$QPANEL_ETC/prod/shared.env"
check 'the releases go as the deploy user' logged runuser 'rm -rf -- releases current'
check 'no value of an env file is printed' no_secret_in_output

run deploy/uninstall.sh prod --yes
check 'a second run ends well' equals "$RC" 0

make_fixture
first_deploy
echo qpanel-authenticated-logout > "$FIX/ctl/fail-disable"
run deploy/uninstall.sh prod --yes
check 'a unit that does not stop ends the run' equals "$RC" 8
check 'and the release stays' test -d "$QPANEL_ROOT/releases/$V1"
check 'and its unit file' test -f "$HOST/units/qpanel-authenticated-logout@.service"

make_fixture
run deploy/uninstall.sh dev --yes
check 'an environment with no host is refused' equals "$RC" 1
run deploy/uninstall.sh prod --force
check 'an unknown option is refused' equals "$RC" 1
QPANEL_ROOT=opt/qpanel run deploy/uninstall.sh prod --yes
check 'a relative folder is refused' equals "$RC" 2
echo 1000 > "$FIX/ctl/uid"
run deploy/uninstall.sh prod --yes
check 'only root runs it' equals "$RC" 2
refute 'and nothing was touched' logged systemctl 'disable'

finish
