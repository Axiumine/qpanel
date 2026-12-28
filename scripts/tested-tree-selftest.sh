#!/usr/bin/env bash
#
# Proves `.github/tools/tested-tree.sh` (ADR-096) in both directions: it accepts the tag of a tree a pull request tested
# and refuses every other one. It is all that stands between an untested tag and a release.
#
#   ./scripts/tested-tree-selftest.sh
#
# ⚠️ **Nothing here touches this workspace, GitHub or a datastore.** The repositories are throwaway `git init` ones under
# `mktemp -d`, removed on exit; GitHub is a stand-in `curl` that answers from files, and node (which the real job has
# too) reads the answers.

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

GUARD="$(cd "$(dirname "$0")/.." && pwd)/.github/tools/tested-tree.sh"
FIXTURES=$(mktemp -d) && trap 'rm -rf "$FIXTURES"' EXIT

FAILED=0
PASSED=0
TOKEN=a-made-up-token-for-the-self-test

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
	if "$@"; then pass "$what"; else
		fail "$what (refused, wanted accepted)"
		sed 's/^/        /' "$FIXTURES/said" 2> /dev/null
	fi
}

# The same for a command that has to fail.
refuses() {
	local what="$1"
	shift
	if "$@"; then fail "$what (accepted, wanted refused)"; else pass "$what"; fi
}

# ---------------------------------------------------------------------------
# GitHub: a bare repository that holds the heads of the pull requests, and a curl that answers from files.
# ---------------------------------------------------------------------------
ORIGIN="$FIXTURES/origin.git"
git init -q --bare -b main "$ORIGIN"
git init -q -b main "$FIXTURES/repo"
cd "$FIXTURES/repo" || exit 1
git remote add origin "$ORIGIN"

mkdir -p "$FIXTURES/bin" "$FIXTURES/answers"
cat > "$FIXTURES/bin/curl" <<-'STUB'
	#!/usr/bin/env bash
	# Records its arguments and its stdin, then answers by the address, which is the last of them.
	printf '%s\n' "$@" >> "$CURL_ARGS"
	cat >> "$CURL_STDIN"
	[ "$CURL_EXIT" = 0 ] || exit "$CURL_EXIT"
	address="${*: -1}"
	case "$address" in
		*/pulls\?*) cat "$ANSWERS/pulls" ;;
		*/artifacts\?*)
			id="${address#*/actions/runs/}"
			id="${id%%/*}"
			if [ -e "$ANSWERS/artifacts-$id" ]; then cat "$ANSWERS/artifacts-$id"; else echo '{"artifacts":[]}'; fi
			;;
		*'&page=1' | *'&head_sha='*) cat "$ANSWERS/runs" ;;
		*) echo '{"workflow_runs":[]}' ;;
	esac
STUB
chmod +x "$FIXTURES/bin/curl"
export CURL_ARGS="$FIXTURES/curl-args" CURL_STDIN="$FIXTURES/curl-stdin" ANSWERS="$FIXTURES/answers"

commit() {
	git add -A && git commit -q -m "$1" && git rev-parse HEAD
}

# $1 = file, $2 = text to add, $3 = message. Prints the new commit.
change() {
	mkdir -p "$(dirname "$1")"
	printf '%s\n' "$2" >> "$1"
	commit "$3"
}

# $1 = a head, $2 = its base. A new commit with the head's tree: main may hold one, the guard goes by trees and not by shas.
rebased() {
	git commit-tree "$1^{tree}" -p "$2" -m rebased
}

# $1 = number, $2 = head, $3 = merged_at as JSON, $4 = base branch. The pull request of the tagged commit.
pull() {
	git push -q -f origin "$2:refs/pull/$1/head"
	printf '[{"number":%s,"merged_at":%s,"base":{"ref":"%s"},"head":{"sha":"%s"}}]\n' \
		"$1" "${3:-\"2026-01-01T00:00:00Z\"}" "${4:-main}" "$2" > "$ANSWERS/pulls"
}

# $@ = "<run id>:<head>". The successful pull request runs.
ran() {
	local entry list=''
	for entry in "$@"; do
		list+="${list:+,}{\"id\":${entry%%:*},\"event\":\"pull_request\",\"conclusion\":\"success\",\"head_sha\":\"${entry#*:}\",\"head_commit\":{\"tree_id\":\"$(git rev-parse "${entry#*:}^{tree}")\"}}"
	done
	printf '{"workflow_runs":[%s]}\n' "$list" > "$ANSWERS/runs"
}

# $1 = a run id, $2 = expired (false when empty).
report() {
	printf '{"artifacts":[{"name":"coverage-lcov","expired":%s}]}\n' "${2:-false}" > "$ANSWERS/artifacts-$1"
}

forget() {
	rm -f "${ANSWERS:?}"/*
}

# $1 = the commit a tag names; the rest are NAME=value pairs that replace the job's environment.
guard() {
	local tagged="$1"
	shift
	git checkout -q -f --detach "$tagged"
	rm -f "$CURL_ARGS" "$CURL_STDIN"
	: > "$FIXTURES/output"
	env PATH="$FIXTURES/bin:$PATH" CURL_EXIT=0 GITHUB_TOKEN="$TOKEN" GITHUB_API_URL=https://api.invalid \
		GITHUB_REPOSITORY=owner/repo GITHUB_OUTPUT="$FIXTURES/output" "$@" bash "$GUARD" > "$FIXTURES/said" 2>&1
}

# $1 = the run the guard has to name.
named() {
	grep -qxF "coverage_run=$1" "$FIXTURES/output"
}

printf 'readme\n' > README.md
BASE=$(change src/main.mts code base)
TESTED=$(change src/main.mts more 'a change under test')
MERGED=$(rebased "$TESTED" "$BASE")

printf '\ntested-tree, a tag of a tested tree\n\n'

forget
pull 7 "$TESTED"
ran "11:$TESTED"
report 11
accepts 'a commit of main with the tree of the head' guard "$MERGED"
accepts 'it names the run that has the coverage report' named 11
accepts 'it asks for the pull requests of the tagged commit' \
	grep -qxF "https://api.invalid/repos/owner/repo/commits/$MERGED/pulls?per_page=100" "$CURL_ARGS"
accepts 'the token reaches curl on stdin' grep -qxF "Authorization: Bearer $TOKEN" "$CURL_STDIN"
refuses 'and never as an argument' grep -qF "$TOKEN" "$CURL_ARGS"
refuses 'nor in what it prints' grep -qF "$TOKEN" "$FIXTURES/said"

# How a pull request reaches main: a merge commit of the base and the head (the repositories require signed commits).
accepts 'the merge commit of the pull request' guard "$(git commit-tree "$TESTED^{tree}" -p "$BASE" -p "$TESTED" -m merged)"
accepts 'it names the same run' named 11

printf '\ntested-tree, every other tag\n\n'

printf '[]\n' > "$ANSWERS/pulls"
refuses 'a commit of no pull request' guard "$MERGED"
accepts 'it says why' grep -qF 'no pull request merged into main' "$FIXTURES/said"
refuses 'and names no run' named 11

pull 7 "$TESTED" null
refuses 'a pull request that is not merged' guard "$MERGED"
pull 7 "$TESTED" '' develop
refuses 'a pull request merged into another branch' guard "$MERGED"

git checkout -q -f --detach "$MERGED"
EXTRA=$(change src/main.mts unreviewed 'code after the merge')
pull 7 "$TESTED"
refuses 'a tree that is not the head of the pull request' guard "$EXTRA"

printf '{"workflow_runs":[]}\n' > "$ANSWERS/runs"
refuses 'a head on which gates.yml did not pass' guard "$MERGED"

ran "11:$TESTED"
report 11 true
refuses 'a coverage report that expired' guard "$MERGED"
accepts 'it says why' grep -qF 'no pull request run still has the coverage report' "$FIXTURES/said"
rm -f "$ANSWERS/artifacts-11"
refuses 'a run that kept no coverage report' guard "$MERGED"

report 11
refuses 'a request that fails' guard "$MERGED" CURL_EXIT=22
refuses 'no token' guard "$MERGED" GITHUB_TOKEN=
refuses 'no API address' guard "$MERGED" GITHUB_API_URL=
refuses 'no repository name' guard "$MERGED" GITHUB_REPOSITORY=

printf '\ntested-tree, a head whose run skipped the tests\n\n'

forget
git checkout -q -f --detach "$TESTED"
WITH_DOCS=$(change docs/guide.md words 'documentation on top')
DOCS_MERGED=$(rebased "$WITH_DOCS" "$MERGED")
pull 8 "$WITH_DOCS"
ran "12:$WITH_DOCS" "11:$TESTED"
report 11
accepts 'documentation on top of a tested commit' guard "$DOCS_MERGED"
accepts 'it takes the report of the run that tested' named 11

git checkout -q -f --detach "$TESTED"
WITH_CODE=$(change src/main.mts again 'code on top')
CODE_MERGED=$(rebased "$WITH_CODE" "$MERGED")
pull 9 "$WITH_CODE"
ran "13:$WITH_CODE" "11:$TESTED"
refuses 'code on top of a tested commit, with no report of its own' guard "$CODE_MERGED"

# The run below saw another commit with the same tree: main was rebased, so only the tree can tell.
forget
git checkout -q -f --detach "$MERGED"
ON_MAIN=$(change docs/guide.md words 'documentation from main')
pull 10 "$ON_MAIN"
ran "14:$ON_MAIN" "11:$TESTED"
report 11
accepts 'a tested tree found under another sha' guard "$(rebased "$ON_MAIN" "$MERGED")"
accepts 'it names that run' named 11

# nodejs/node#66341 crashes on an unlucky split of the pipe, which no case here can force, so the source is checked instead.
refuses 'no node program reads its stdin with an encoding' grep -qE '^[^#]*readFileSync\(0, ' "$GUARD"

printf '\n'
if [ "$FAILED" -eq 0 ]; then
	printf '%d cases, all green: a tag passes only for a tree a merged pull request tested, and fails closed.\n\n' "$PASSED"
	exit 0
fi

printf 'The guard does not behave as documented. Fix it before trusting a tag it let through.\n\n'
exit 1
