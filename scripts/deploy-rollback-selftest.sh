#!/usr/bin/env bash
# deploy-rollback-selftest.sh — ops/deploy when a deploy is refused or rolled back, and ops/deploy/uninstall.sh, against a pretend host
# (scripts/ops-test-lib.sh). No real host is changed, nothing is fetched, no database and no key is touched.
#
# The single-quoted setups are expanded by `eval`, after the fixture they name exists, and the helpers they call are
# reached the same way.
# shellcheck disable=SC2016,SC2329,SC2012
set -uo pipefail

TEST_NAME=deploy-rollback-selftest
# shellcheck source=deploy-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/deploy-test-lib.sh"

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
