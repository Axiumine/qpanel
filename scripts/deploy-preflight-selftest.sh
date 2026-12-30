#!/usr/bin/env bash
# deploy-preflight-selftest.sh — ops/deploy/preflight.sh and the text of the systemd units, against a pretend host
# (scripts/ops-test-lib.sh). No real host is changed, nothing is fetched, no database and no key is touched.
#
# The single-quoted setups are expanded by `eval`, after the fixture they name exists, and the helpers they call are
# reached the same way.
# shellcheck disable=SC2016,SC2329,SC2012
set -uo pipefail

TEST_NAME=deploy-preflight-selftest
# shellcheck source=deploy-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/deploy-test-lib.sh"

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
printf 'EMAIL_FROM=panel@example.test\nAPP_DOMAIN=https://panel.example.test\n' >> "$(service_env "$RESOURCE")"
run deploy/preflight.sh prod
check 'with mail settings it passes' equals "$RC" 0
refute 'with mail settings it says nothing' output_has 'would fail every day'

# APP_DOMAIN is an http(s) URL, or the resource service does not start once mail is set.
preflight_fails 'an APP_DOMAIN without a scheme' 'must set APP_DOMAIN to an http(s) URL' \
	eval 'echo APP_DOMAIN=panel.example.test >> "$(service_env $RESOURCE)"'
preflight_fails 'an APP_DOMAIN of another scheme' 'must set APP_DOMAIN to an http(s) URL' \
	eval 'echo APP_DOMAIN=ftp://panel.example.test >> "$(service_env $RESOURCE)"'
preflight_fails 'an APP_DOMAIN with a scheme and no host' 'must set APP_DOMAIN to an http(s) URL' \
	eval 'echo APP_DOMAIN=https:// >> "$(service_env $RESOURCE)"'
preflight_fails 'an APP_DOMAIN without a scheme in the shared file' 'must set APP_DOMAIN to an http(s) URL' \
	eval 'echo APP_DOMAIN=panel.example.test >> "$(shared)"'
for url in 'http://127.0.0.1:3141' '"https://panel.example.test"' "'https://panel.example.test/'"; do
	make_fixture
	echo "APP_DOMAIN=$url" >> "$(service_env "$RESOURCE")"
	run deploy/preflight.sh prod
	check "APP_DOMAIN=$url is accepted" equals "$RC" 0
done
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

finish
