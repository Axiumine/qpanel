#!/usr/bin/env bash
#
# Proves `.githooks/tag-pinned.sh` (ADR-104, ADR-106) in both directions: it lets through the tag of a commit the parent's main
# has had and refuses every other one, and it lets a tag out only once GitHub has the check `pinned` on its commit.
#
#   ./scripts/tag-pinned-selftest.sh
#
# ⚠️ **Nothing here touches this workspace, GitHub or a datastore.** The repositories are throwaway `git init` ones under
# `mktemp -d`, removed on exit; GitHub is a stand-in `gh`.

# The cases are run through `accepts` and `refuses`, which shellcheck does not follow.
# shellcheck disable=SC2329

set -uo pipefail

# A hook runs this with the calling repository's GIT_DIR exported (always so from a linked worktree), and a
# git call here about another repository would read that one's index instead.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
# The fixtures answer to no setting of whoever runs this.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid

# shellcheck source=../.githooks/tag-pinned.sh
. "$(cd "$(dirname "$0")/.." && pwd)/.githooks/tag-pinned.sh"
FIXTURES=$(mktemp -d) && trap 'rm -rf "$FIXTURES"' EXIT

FAILED=0
PASSED=0
ZERO=0000000000000000000000000000000000000000
ADMIN=https://github.com/Axiumine/qpanel-admin.git
LOGOUT=git@github.com:Axiumine/qpanel-authenticated-logout.git
ROOT_URL=https://github.com/Axiumine/qpanel

pass() {
	PASSED=$((PASSED + 1))
	printf '  ✓ %s\n' "$1"
}

fail() {
	FAILED=1
	printf '  ✗ %s\n' "$1"
}

# $1 = what the case proves, then the command that has to succeed.
accepts() {
	local what="$1"
	shift
	if "$@" > "$FIXTURES/said" 2>&1; then pass "$what"; else
		fail "$what (refused, wanted accepted)"
		sed 's/^/        /' "$FIXTURES/said"
	fi
}

# The same for a command that has to fail.
refuses() {
	local what="$1"
	shift
	if "$@" > "$FIXTURES/said" 2>&1; then fail "$what (accepted, wanted refused)"; else pass "$what"; fi
}

# The line git gives pre-push for a new ref: $1 = the ref, $2 = its sha.
line() { printf '%s %s %s %s' "$1" "$2" "$1" "$ZERO"; }

# ---------------------------------------------------------------------------
# A sub-repo with four commits, and a parent whose main pinned the first, then merged a branch that pinned the second on the
# way to the third. The fourth is pinned nowhere.
# ---------------------------------------------------------------------------
git init -q -b main "$FIXTURES/sub"
cd "$FIXTURES/sub" || exit 1
for commit in earlier inside now never; do git commit -q --allow-empty -m "$commit"; done
NEVER=$(git rev-parse HEAD)
NOW=$(git rev-parse HEAD~1)
INSIDE=$(git rev-parse HEAD~2)
EARLIER=$(git rev-parse HEAD~3)
git tag -a -m annotated v9.9.9 "$NOW"
ANNOTATED=$(git rev-parse v9.9.9)

git init -q -b main "$FIXTURES/parent"
# $1 = the path, $2 = the commit it is pinned to.
pin() {
	git -C "$FIXTURES/parent" update-index --add --cacheinfo "160000,$2,$1"
	git -C "$FIXTURES/parent" commit -q -m "pin $1"
}
pin qpanel-admin "$EARLIER"
pin BEs/qpanel-authenticated-logout "$EARLIER"
git -C "$FIXTURES/parent" switch -q -c branch
pin qpanel-admin "$INSIDE"
BRANCH_ONLY=$(git -C "$FIXTURES/parent" rev-parse HEAD)
pin qpanel-admin "$NOW"
git -C "$FIXTURES/parent" switch -q main
git -C "$FIXTURES/parent" merge -q --no-ff -m merge branch
MERGED=$(git -C "$FIXTURES/parent" rev-parse HEAD)
export QPANEL_PARENT_URL="$FIXTURES/parent"

printf '\ntag-pinned, every direction\n\n'

accepts 'a commit main pins now' qpanel_pinned_check "$ADMIN" "$(line refs/tags/v1.0.0 "$NOW")"
accepts 'a commit main pinned before' qpanel_pinned_check "$ADMIN" "$(line refs/tags/v1.0.0 "$EARLIER")"
accepts 'an annotated tag of such a commit' qpanel_pinned_check "$ADMIN" "$(line refs/tags/v1.0.0 "$ANNOTATED")"
accepts 'a service under BEs/, by an ssh address' qpanel_pinned_check "$LOGOUT" "$(line refs/tags/v1.0.0 "$EARLIER")"
refuses 'a commit pinned only inside a pull request' qpanel_pinned_check "$ADMIN" "$(line refs/tags/v1.0.0 "$INSIDE")"
refuses 'a commit pinned nowhere' qpanel_pinned_check "$ADMIN" "$(line refs/tags/v1.0.0 "$NEVER")"
refuses 'a commit pinned for another repository' qpanel_pinned_check "$LOGOUT" "$(line refs/tags/v1.0.0 "$NOW")"
refuses 'one bad tag among good ones' qpanel_pinned_check "$ADMIN" \
	"$(line refs/tags/v1.0.0 "$NOW")"$'\n'"$(line refs/tags/v1.0.1 "$NEVER")"

cd "$FIXTURES/parent" || exit 1
accepts 'the parent, on a commit of its main' qpanel_pinned_check "$ROOT_URL" "$(line refs/tags/v1.0.0 "$MERGED")"
refuses 'the parent, on a commit of a branch' qpanel_pinned_check "$ROOT_URL" "$(line refs/tags/v1.0.0 "$BRANCH_ONLY")"
cd "$FIXTURES/sub" || exit 1

# Nothing below may read the parent: there is none at this address.
export QPANEL_PARENT_URL="$FIXTURES/absent"
accepts 'a branch push reads no parent' qpanel_pinned_check "$ADMIN" "$(line refs/heads/feat/x "$NEVER")"
accepts 'a tag that is no version reads no parent' qpanel_pinned_check "$ADMIN" "$(line refs/tags/nightly "$NEVER")"
accepts 'a deleted tag reads no parent' qpanel_pinned_check "$ADMIN" "(delete) $ZERO refs/tags/v1.0.0 $NOW"
accepts 'an empty push reads no parent' qpanel_pinned_check "$ADMIN" ''
refuses 'a parent that cannot be read blocks the tag' qpanel_pinned_check "$ADMIN" "$(line refs/tags/v1.0.0 "$NOW")"

# ---------------------------------------------------------------------------
# The check GitHub asks of a tagged commit: a stand-in gh that records its calls.
# ---------------------------------------------------------------------------
export QPANEL_PARENT_URL="$FIXTURES/parent" QPANEL_PINNED_TRIES=2 QPANEL_PINNED_WAIT=0
mkdir -p "$FIXTURES/bin"
cat > "$FIXTURES/bin/gh" <<-'STUB'
	#!/usr/bin/env bash
	printf '%s\n' "$*" >> "$GH_CALLS"
	case "$1" in
		workflow)
			[ "$GH_SAYS" != no-dispatch ] || exit 1
			[ "$GH_SAYS" = never ] || touch "$GH_MARK"
			;;
		api)
			if [ "$GH_SAYS" = there ] || [ -f "$GH_MARK" ]; then echo 1; else echo 0; fi
			;;
	esac
STUB
chmod +x "$FIXTURES/bin/gh"
export PATH="$FIXTURES/bin:$PATH" GH_CALLS="$FIXTURES/calls" GH_MARK="$FIXTURES/mark" GH_SAYS=there

# $1 = what GitHub does, then the command. The calls of this case alone are kept.
github() {
	export GH_SAYS="$1"
	shift
	rm -f "${GH_MARK:?}" "${GH_CALLS:?}"
	"$@"
}
# $1 = how often pinned.yml was started in the last case.
started() { [ "$(grep -c '^workflow run pinned.yml' "$GH_CALLS" 2> /dev/null || true)" = "$1" ]; }

good="$(line refs/tags/v1.0.0 "$NOW")"
accepts 'a commit that has the check' github there qpanel_tag_pinned "$ADMIN" "$good"
accepts 'and nothing is started for it' started 0
accepts 'a commit whose check arrives' github arrives qpanel_tag_pinned "$ADMIN" "$good"
accepts 'after pinned.yml was started once' started 1
refuses 'a check that never arrives' github never qpanel_tag_pinned "$ADMIN" "$good"
refuses 'pinned.yml that cannot be started' github no-dispatch qpanel_tag_pinned "$ADMIN" "$good"
refuses 'a commit the parent never pinned' github there qpanel_tag_pinned "$ADMIN" "$(line refs/tags/v1.0.0 "$NEVER")"
accepts 'and GitHub is not asked about it' test ! -s "$GH_CALLS"

printf '\n'
if [ "$FAILED" -eq 0 ]; then
	printf '%d cases, all green: a version tag goes out only on a commit the parent main has had.\n\n' "$PASSED"
	exit 0
fi

printf 'The guard does not behave as documented. Fix it before trusting a tag it let through.\n\n'
exit 1
