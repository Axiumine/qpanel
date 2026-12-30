#!/usr/bin/env bash
# deploy-selftest.sh — ops/deploy/deploy.sh when it goes through: the first deploy, the SPA's build settings, the next deploys,
# skipped migrations and pruning, against a pretend host: shims for git, yarn, node, systemctl, systemd-run, runuser and
# curl in a `mktemp -d` tree (scripts/ops-test-lib.sh). No real host is changed, nothing is fetched, no database and no key
# is touched.
#
# The single-quoted setups are expanded by `eval`, after the fixture they name exists, and the helpers they call are
# reached the same way.
# shellcheck disable=SC2016,SC2329,SC2012
set -uo pipefail

TEST_NAME=deploy-selftest
# shellcheck source=deploy-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/deploy-test-lib.sh"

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

finish
