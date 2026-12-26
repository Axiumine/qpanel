#!/usr/bin/env bash
# deploy.sh <staging|prod> <tag> --commit <sha> [--migrate | --skip-migrations | --prepare] — one release of the root repo
# onto this host (ADR-025). Read ops/deploy/README.md first.
#
#   1. preflight.sh; one deploy or rotation at a time
#   2. a fresh, anonymous clone of the tag over HTTPS, submodules included, into /opt/qpanel/releases/<UTC stamp>-<tag>;
#      the tag has to point at the commit given with --commit, or nothing is built (S-31)
#   3. `yarn install --immutable` in the four services, qpanel-db-setup and the SPA, then the two builds
#   4. with --migrate only: `migrate status` and `migrate up`, as the migrator, before anything is switched.
#      Migration files skipped with --skip-migrations stay on record, and later deploys ask about them again
#   5. /opt/qpanel/current moves to the release; the units are restarted one at a time, each proved by /health
#   6. the SPA's build is published for nginx in one rename; old releases are pruned
#
# Anything that fails after step 5 starts puts the previous release back and restarts what was restarted. A rollback
# never reverts a migration.
#
#   --commit <sha>      the full commit (40 hex digits) the tag is expected to name, read by the operator on another machine
#                       (`git ls-remote <repo> 'refs/tags/<tag>^{}'`). A tag that was moved, or a repo that was taken over, is
#                       then refused before anything is installed or run: a tag name alone is not a release
#   --migrate           apply the pending migrations. Without it the migrator's env file is not opened.
#   --skip-migrations   the release has migration files that are not applied, and this run is not to apply them
#   --prepare           stop after step 3, switching nothing: the first deploy, before the keys exist
#
# From the caller's environment, both optional: VITE_SENTRY_DSN and VITE_SENTRY_ENVIRONMENT. Of everything run as the
# deploy user, only the SPA's build receives them (README, "Error reports of the SPA"). That build is also given
# VITE_APP_VERSION, the tag being deployed, which the SPA shows beside its name (README, "The version the SPA shows").
#
# Exit codes: 0 done · 1 usage · 2 refused · 3 checkout, install or build failed · 4 migration failed ·
# 5 a service did not come back healthy, the previous release is back · 6 the rollback failed too · 9 busy
set -uo pipefail

PROG=deploy
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

usage() {
	die "$EX_USAGE" 'usage: deploy.sh <staging|prod> <tag v<major>.<minor>.<patch>> --commit <40-digit sha> [--migrate | --skip-migrations | --prepare]'
}

[ "$#" -ge 2 ] || usage
ENV_NAME="$1"
TAG="$2"
shift 2
valid_env "$ENV_NAME" || die "$EX_USAGE" 'the environment must be staging or prod'
# A release tag only: never a branch, which would deploy something else tomorrow under the same name.
[[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ ]] || usage

MIGRATE=0
SKIP_MIGRATIONS=0
PREPARE=0
EXPECTED_COMMIT=''
while [ "$#" -gt 0 ]; do
	case "$1" in
	--commit)
		[ "$#" -ge 2 ] || usage
		EXPECTED_COMMIT="$2"
		shift
		;;
	--migrate) MIGRATE=1 ;;
	--skip-migrations) SKIP_MIGRATIONS=1 ;;
	--prepare) PREPARE=1 ;;
	*) usage ;;
	esac
	shift
done
[[ "$EXPECTED_COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "$EX_USAGE" '--commit <sha> is required: the full commit, 40 lower-case hex digits, that the tag names (see the header of this script)'
[ $((MIGRATE + SKIP_MIGRATIONS + PREPARE)) -le 1 ] || die "$EX_USAGE" '--migrate, --skip-migrations and --prepare exclude each other'
[[ "$QPANEL_REPO_URL" == https://* ]] || die "$EX_REFUSED" 'QPANEL_REPO_URL must be an https:// URL: GitHub is reached over HTTPS only'
[[ "$QPANEL_KEEP_RELEASES" =~ ^[1-9][0-9]*$ ]] || die "$EX_USAGE" 'QPANEL_KEEP_RELEASES must be a positive number'

require_root
need_tools runuser git curl systemctl flock readlink cmp diff date cat grep sort mv rm

# Releases are read by the service user and by nginx.
umask 022
take_lock

preflight_options=()
[ "$MIGRATE" -eq 0 ] || preflight_options+=(--migrate)
[ "$PREPARE" -eq 0 ] || preflight_options+=(--prepare)
"$HERE/preflight.sh" "$ENV_NAME" "${preflight_options[@]}" || die "$EX_REFUSED" 'preflight failed; nothing was changed'

STAMP="${QPANEL_RELEASE_STAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
NAME="$STAMP-$TAG"
RELEASES="$QPANEL_ROOT/releases"
RELEASE="$RELEASES/$NAME"
SPA_RELEASES="$QPANEL_WEB_ROOT/releases"
[ ! -e "$RELEASE" ] || die "$EX_REFUSED" "$RELEASE exists already"

# The state the exit trap reads.
KEEP_RELEASE=0
SWITCHED=0
COMPLETE=0
MIGRATED=0
PREVIOUS=''
RESTARTED=()

# Puts the previous release back and restarts every unit that was restarted onto the new one.
# shellcheck disable=SC2329  # reached through the EXIT trap
roll_back() {
	local service failed=0
	if [ -z "$PREVIOUS" ]; then
		warn 'no previous release to go back to: stopping what was started'
		for service in "${RESTARTED[@]}"; do
			systemctl stop "$(unit_of "$service")" || failed=1
		done
		run_as_deploy "$QPANEL_ROOT" rm -f -- current || failed=1
		return "$failed"
	fi
	warn "rolling back to ${PREVIOUS##*/}"
	if ! swap_link "$QPANEL_ROOT" current "$PREVIOUS"; then
		warn "the link $QPANEL_ROOT/current could not be put back: point it at $PREVIOUS by hand"
		return 1
	fi
	for service in "${RESTARTED[@]}"; do
		restart_service "$service" || failed=1
	done
	return "$failed"
}

# shellcheck disable=SC2329  # reached through the EXIT trap
finish() {
	local status=$?
	trap - EXIT
	trap '' INT TERM HUP
	if [ "$SWITCHED" -eq 1 ] && [ "$COMPLETE" -eq 0 ]; then
		if roll_back; then
			warn "$TAG was not deployed; the previous state is back. $RELEASE is kept for a look."
			[ "$status" -ne 0 ] || status="$EX_UNHEALTHY"
		else
			# Each unit by name: a pattern skips the ones systemd has not loaded, so a stopped one would not show.
			local -a units=("${SERVICES[@]/%/@$ENV_NAME}")
			warn "THE ROLLBACK FAILED. Check every unit: systemctl status ${units[*]}; link: $QPANEL_ROOT/current"
			status="$EX_ROLLBACK"
		fi
		if [ "$MIGRATED" -eq 1 ]; then
			warn 'the migrations were applied and stay applied: the old code now runs on the new schema (README, "Rollback")'
		fi
	elif [ "$COMPLETE" -eq 0 ] && [ "$KEEP_RELEASE" -eq 0 ] && [ -d "$RELEASE" ]; then
		if run_as_deploy "$RELEASES" rm -rf -- "${NAME:?}"; then
			warn "nothing was switched; $NAME was removed"
		else
			warn "nothing was switched; remove $RELEASE by hand"
		fi
	fi
	exit "$status"
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

# --- checkout --------------------------------------------------------------------------------------------------------
say "cloning $TAG into $RELEASE"
# Anonymous: the repos are public, and the deploy user holds no credential (S-09). Submodules saved as git@github.com: are read
# over HTTPS too, and no credential helper is asked.
run_as_deploy "$RELEASES" git \
	-c url.https://github.com/.insteadOf=git@github.com: \
	-c credential.helper= \
	clone --quiet --depth 1 --branch "$TAG" --recurse-submodules --shallow-submodules -- "$QPANEL_REPO_URL" "$RELEASE" \
	|| die "$EX_BUILD" 'git clone failed'

tag_commit=$(run_as_deploy "$RELEASE" git rev-parse --verify --quiet "refs/tags/$TAG^{commit}") || tag_commit=''
head_commit=$(run_as_deploy "$RELEASE" git rev-parse --verify --quiet HEAD) || head_commit=''
[ -n "$tag_commit" ] && [ "$tag_commit" = "$head_commit" ] \
	|| die "$EX_REFUSED" "$TAG is not a tag of the repository, or the checkout is not at it"
# S-31: the operator read the commit somewhere else; a tag that now names another one is refused before any code runs.
[ "$tag_commit" = "$EXPECTED_COMMIT" ] || die "$EX_REFUSED" "$TAG names a commit other than the one given with --commit; nothing was installed or built"
for package in "${PACKAGES[@]}"; do
	[ -f "$RELEASE/$package/package.json" ] || die "$EX_BUILD" "$package has no package.json: was every submodule checked out?"
done

# Root runs ops/ from a checkout of its own, so a release that changes those scripts does not change what runs now.
if [ -d "$RELEASE/ops" ] && ! diff -rq "$RELEASE/ops" "$(dirname "$HERE")" > /dev/null 2>&1; then
	warn "note: ops/ of $TAG differs from the scripts running now; update the operations checkout (README, \"Updating the scripts\")"
fi
for unit_file in "${UNIT_FILES[@]}"; do
	unit="ops/deploy/systemd/$unit_file"
	[ ! -f "$RELEASE/$unit" ] || cmp -s "$RELEASE/$unit" "$QPANEL_UNIT_DIR/$unit_file" \
		|| warn "note: $unit of $TAG differs from the installed unit; install it and run systemctl daemon-reload"
done

# --- migrations: nothing is applied unless asked, and no release with unapplied ones is deployed in silence ----------
# The files an earlier deploy was told to skip, one name per line, in a folder of root's. The comparison with the
# running release cannot see them again, because that release holds them: they stay here until a `migrate up` of a
# release that has them succeeds.
SKIPPED_RECORD="$QPANEL_STATE_DIR/$ENV_NAME/skipped-migrations"
RELEASE_MIGRATIONS="$RELEASE/BEs/qpanel-db-setup/migrations"

was_skipped() {
	[ -f "$SKIPPED_RECORD" ] && grep -qxF -- "$1" "$SKIPPED_RECORD"
}

# record_skipped <name…>: adds them to the record.
record_skipped() {
	(umask 077 && mkdir -p -- "${SKIPPED_RECORD%/*}") || return 1
	{ { [ ! -f "$SKIPPED_RECORD" ] || cat -- "$SKIPPED_RECORD"; } && printf '%s\n' "$@"; } | sort -u > "$SKIPPED_RECORD.new" \
		|| return 1
	mv -- "$SKIPPED_RECORD.new" "$SKIPPED_RECORD"
}

# Everything this release holds has been applied. A name it does not hold has not.
forget_applied() {
	local name
	local -a left=()
	[ -f "$SKIPPED_RECORD" ] || return 0
	while IFS= read -r name; do
		[ -e "$RELEASE_MIGRATIONS/$name" ] || left+=("$name")
	done < "$SKIPPED_RECORD"
	if [ "${#left[@]}" -eq 0 ]; then
		rm -f -- "$SKIPPED_RECORD"
	else
		printf '%s\n' "${left[@]}" > "$SKIPPED_RECORD.new" && mv -- "$SKIPPED_RECORD.new" "$SKIPPED_RECORD"
	fi
}

CURRENT_LINK="$QPANEL_ROOT/current"
if [ -L "$CURRENT_LINK" ]; then
	PREVIOUS=$(readlink -f -- "$CURRENT_LINK") || PREVIOUS=''
	[ -d "$PREVIOUS" ] || die "$EX_REFUSED" "$CURRENT_LINK points nowhere; fix it by hand"
fi

shopt -s nullglob
# The files of this release that no deploy has applied: new to this host, or skipped before.
pending=()
listed=()
for file in "$RELEASE_MIGRATIONS"/*.mts; do
	name="${file##*/}"
	if was_skipped "$name"; then
		listed+=("$name (skipped by an earlier deploy)")
	elif [ -z "$PREVIOUS" ] || [ ! -e "$PREVIOUS/BEs/qpanel-db-setup/migrations/$name" ]; then
		listed+=("$name")
	else
		continue
	fi
	pending+=("$name")
done
if [ -n "$PREVIOUS" ]; then
	for file in "$PREVIOUS"/BEs/qpanel-db-setup/migrations/*.mts; do
		[ -e "$RELEASE/BEs/qpanel-db-setup/migrations/${file##*/}" ] \
			|| warn "note: the running release has the migration ${file##*/} and $TAG has not: an older schema is expected"
	done
fi
shopt -u nullglob

if [ "${#pending[@]}" -gt 0 ] && [ $((MIGRATE + SKIP_MIGRATIONS + PREPARE)) -eq 0 ]; then
	printf '  %s\n' "${listed[@]}" >&2
	die "$EX_REFUSED" "$TAG has ${#pending[@]} migration file(s) that no deploy has applied: say --migrate or --skip-migrations"
fi

# --- install and build, as the deploy user ----------------------------------------------------------------------------
yarn_version=$(run_as_deploy "$RELEASE/BEs/qpanel-db-setup" yarn --version) || yarn_version=''
[ "$yarn_version" = "$QPANEL_YARN_VERSION" ] || die "$EX_BUILD" "yarn is '$yarn_version', $QPANEL_YARN_VERSION is needed"

for package in "${PACKAGES[@]}"; do
	say "yarn install --immutable in $package"
	run_as_deploy "$RELEASE/$package" yarn install --immutable || die "$EX_BUILD" "yarn install failed in $package"
done
# The SPA is told which release it is when it is built: the tag, which the checks above hold to the commit that is built.
# Its error reporting is set then too. Vite compiles all of them into the bundle, so none is a secret. Of the error
# reporting's two, only what the caller set is handed on, and neither is printed.
spa_settings=("VITE_APP_VERSION=$TAG")
for name in VITE_SENTRY_DSN VITE_SENTRY_ENVIRONMENT; do
	[ -z "${!name:-}" ] || spa_settings+=("$name=${!name}")
done
for package in BEs/qpanel-public-authorization qpanel-admin; do
	say "yarn build in $package"
	settings=()
	[ "$package" != qpanel-admin ] || settings=("${spa_settings[@]}")
	# `run_as_deploy` runs `env -i`, which reads a leading NAME=value as part of the environment it builds.
	run_as_deploy "$RELEASE/$package" "${settings[@]}" yarn build || die "$EX_BUILD" "yarn build failed in $package"
done
[ -f "$RELEASE/BEs/qpanel-public-authorization/dist/index.mjs" ] || die "$EX_BUILD" 'the public service build has no dist/index.mjs'
[ -f "$RELEASE/qpanel-admin/dist/index.html" ] || die "$EX_BUILD" 'the SPA build has no dist/index.html'

if [ "$PREPARE" -eq 1 ]; then
	KEEP_RELEASE=1
	COMPLETE=1
	say "prepared $RELEASE; nothing was switched, restarted or migrated"
	exit 0
fi

# --- migrations ------------------------------------------------------------------------------------------------------
if [ "$MIGRATE" -eq 1 ]; then
	migrator="$(env_dir)/migrator.env"
	say 'migrations: status, then up'
	run_db_tool "$RELEASE" "$QPANEL_DEPLOY_USER" "$migrator" '' migrate status || die "$EX_MIGRATE" 'migrate status failed'
	run_db_tool "$RELEASE" "$QPANEL_DEPLOY_USER" "$migrator" '' migrate up \
		|| die "$EX_MIGRATE" 'migrate up failed (the pending migrations run in one transaction); the running release is untouched'
	MIGRATED=1
	forget_applied || warn "$SKIPPED_RECORD could not be updated: the next deploy may ask about applied migrations again"
elif [ "${#pending[@]}" -gt 0 ]; then
	# Recorded before the switch: no release that skipped a file ever runs without the record.
	record_skipped "${pending[@]}" || die "$EX_REFUSED" "$SKIPPED_RECORD cannot be written; nothing was switched"
	warn "skipping ${#pending[@]} migration file(s), as asked; each later deploy asks again until --migrate applies them"
fi

# --- switch and restart ----------------------------------------------------------------------------------------------
KEEP_RELEASE=1
SWITCHED=1
swap_link "$QPANEL_ROOT" current "$RELEASE" || die "$EX_UNHEALTHY" "$CURRENT_LINK could not be moved"
for service in "${SERVICES[@]}"; do
	RESTARTED+=("$service")
	restart_service "$service" || die "$EX_UNHEALTHY" "$service did not come back healthy"
done

# --- the SPA ---------------------------------------------------------------------------------------------------------
# A copy beside the others, then one rename of the link nginx serves.
run_as_deploy "$RELEASE/qpanel-admin" cp -R -- dist "$SPA_RELEASES/$NAME" || die "$EX_UNHEALTHY" 'the SPA could not be copied'
[ -f "$SPA_RELEASES/$NAME/index.html" ] || die "$EX_UNHEALTHY" 'the published SPA has no index.html'
swap_link "$QPANEL_WEB_ROOT" dist "releases/$NAME" || die "$EX_UNHEALTHY" 'the SPA could not be published'
COMPLETE=1
say "$TAG is deployed: $RELEASE"

for service in "${SERVICES[@]}"; do
	systemctl is-enabled --quiet "$(unit_of "$service")" \
		|| warn "note: $(unit_of "$service") is not enabled, so it would not start at boot (systemctl enable)"
done
systemctl is-enabled --quiet "$REMINDERS@$ENV_NAME.timer" \
	|| warn "note: $REMINDERS@$ENV_NAME.timer is not enabled, so no expiry reminder is sent (systemctl enable --now)"

# --- pruning ---------------------------------------------------------------------------------------------------------
# The newest QPANEL_KEEP_RELEASES stay, and so do the release running now and the one it replaced. Only names this
# script makes are touched.
prune_releases() {
	local dir="$1" name kept=0
	local -a names=()
	while IFS= read -r name; do
		[[ "$name" =~ ^[0-9]{8}T[0-9]{6}Z-v ]] && [ -d "$dir/$name" ] && [ ! -L "$dir/$name" ] && names+=("$name")
	done < <(ls -1r -- "$dir")
	for name in "${names[@]}"; do
		kept=$((kept + 1))
		[ "$kept" -gt "$QPANEL_KEEP_RELEASES" ] || continue
		[ "$name" != "$NAME" ] && [ "$name" != "${PREVIOUS##*/}" ] || continue
		if run_as_deploy "$dir" rm -rf -- "${name:?}"; then
			say "pruned $dir/$name"
		else
			warn "could not prune $dir/$name"
		fi
	done
}
prune_releases "$RELEASES"
prune_releases "$SPA_RELEASES"
exit 0
