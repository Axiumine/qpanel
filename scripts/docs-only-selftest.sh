#!/usr/bin/env bash
#
# Proves `.githooks/docs-only.sh` (ADR-085) in both directions: it accepts a documentation-only change and refuses every
# other one. A rule that decides which gates to skip and has only ever said yes is indistinguishable from no gate.
#
#   ./scripts/docs-only-selftest.sh
#
# ⚠️ **Nothing here touches this workspace, GitHub or a datastore.** The repositories are throwaway `git init` ones under
# `mktemp -d`, removed on exit; the CI decision runs against a stand-in `curl` that answers from a file, with node (which
# the real job has too) reading the answer.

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

RULE="$(cd "$(dirname "$0")/.." && pwd)/.githooks/docs-only.sh"
FIXTURES=$(mktemp -d) && trap 'rm -rf "$FIXTURES"' EXIT

# shellcheck source=../.githooks/docs-only.sh
. "$RULE"

FAILED=0
PASSED=0
ZERO=0000000000000000000000000000000000000000
UNKNOWN=1234567890123456789012345678901234567890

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
	if "$@"; then pass "$what"; else fail "$what (refused, wanted accepted)"; fi
}

# The same for a command that has to fail.
refuses() {
	local what="$1"
	shift
	if "$@"; then fail "$what (accepted, wanted refused)"; else pass "$what"; fi
}

# ---------------------------------------------------------------------------
# One repository, with a base commit every case branches from.
# ---------------------------------------------------------------------------
REPO="$FIXTURES/repo"
git init -q -b main "$REPO"
cd "$REPO" || exit 1
mkdir -p src docs/adr
printf 'readme\n' > README.md
printf 'rules\n' > CLAUDE.md
printf 'guide\n' > docs/guide.md
printf 'old\n' > docs/adr/ADR-001.md
printf 'code\n' > src/main.mts
printf 'note\n' > src/note.md
printf 'script\n' > run.md
chmod +x run.md
ln -s README.md link.md
git add -A
git commit -q -m base
BASE=$(git rev-parse HEAD)

# Starts over from the base commit.
reset() {
	git checkout -q -f --detach "$BASE"
	git clean -q -f -d -x
}

# Commits everything in the working tree and prints the new sha.
commit() {
	git add -A
	git commit -q --allow-empty -m change
	git rev-parse HEAD
}

printf '\ndocs-only, what is documentation\n\n'

reset
printf 'more\n' >> README.md
H=$(commit)
README_HEAD=$H
accepts 'a changed root README.md' qpanel_docs_only "$BASE" "$H"

reset
printf 'more\n' >> CLAUDE.md
accepts 'a changed root CLAUDE.md' qpanel_docs_only "$BASE" "$(commit)"

reset
printf 'new\n' > CHANGES.md
accepts 'a new root *.md' qpanel_docs_only "$BASE" "$(commit)"

reset
mkdir -p docs/a/b
printf 'new\n' > docs/a/b/deep.md
accepts 'a new docs/**/*.md, several folders down' qpanel_docs_only "$BASE" "$(commit)"

reset
mkdir -p nginx ops/deploy semgrep .githooks .github .agents/skills/x src-docs docsx a/src
for file in nginx/README.md ops/deploy/README.md semgrep/README.md .githooks/notes.md .github/pull_request_template.md \
	.agents/skills/x/SKILL.md src-docs/a.md docsx/a.md a/src/b.md; do
	printf 'new\n' > "$file"
done
accepts 'new *.md in folders no gate reads' qpanel_docs_only "$BASE" "$(commit)"

reset
printf 'more\n' >> docs/guide.md
printf 'new\n' > 'docs/with space é.md'
printf 'new\n' > "docs/new"$'\n'"line.md"
accepts 'several documents at once, with a space, a non-ASCII letter and a newline in their names' qpanel_docs_only "$BASE" "$(commit)"

reset
printf 'new\n' > docs/README.md
accepts 'a new README.md that is not the root one' qpanel_docs_only "$BASE" "$(commit)"

reset
printf 'one\n' >> README.md
commit > /dev/null
printf 'two\n' >> docs/guide.md
accepts 'a range of two documentation commits' qpanel_docs_only "$BASE" "$(commit)"

printf '\ndocs-only, what is not\n\n'

# $1 = what the case proves, $2 = the shell that makes the change. The change has to be there: a case whose setup
# failed would otherwise be refused as an empty difference, and prove nothing.
refuses_change() {
	local head
	reset
	eval "$2"
	head=$(commit)
	if git diff --quiet "$BASE" "$head" --; then
		fail "$1 (the case made no change)"
		return
	fi
	refuses "$1" qpanel_docs_only "$BASE" "$head"
}

refuses_change 'a deleted document' 'rm docs/guide.md'
refuses_change 'code renamed to a document' 'mv src/main.mts docs/main.md'
refuses_change 'a document renamed' 'mv docs/guide.md docs/renamed.md'
refuses_change 'a new symbolic link named *.md' 'ln -s ../src/main.mts docs/new-link.md'
refuses_change 'a document replaced by a symbolic link' 'ln -sf src/main.mts README.md'
refuses_change 'a symbolic link replaced by a document' 'rm link.md; printf "text\n" > link.md'
refuses_change 'a symbolic link pointed elsewhere' 'ln -sfn src/main.mts link.md'
refuses_change 'a document made executable' 'chmod +x README.md'
refuses_change 'a new executable *.md' 'printf "x\n" > docs/new.md; chmod +x docs/new.md'
refuses_change 'an executable *.md made plain' 'chmod -x run.md'
refuses_change 'an executable *.md changed' 'printf "more\n" >> run.md'
refuses_change 'code alone' 'printf "more\n" >> src/main.mts'
refuses_change 'a document and code' 'printf "more\n" >> README.md; printf "more\n" >> src/main.mts'
refuses_change 'a document and a new file after it in the listing' 'printf "more\n" >> CLAUDE.md; printf "x\n" > zzz.txt'
refuses_change 'a *.md under src/' 'printf "more\n" >> src/note.md'
refuses_change 'a new *.md under src/, several folders down' 'mkdir -p src/docs; printf "x\n" > src/docs/a.md'
refuses_change 'a *.md under test/' 'mkdir -p test; printf "x\n" > test/fixture.md'
refuses_change 'a *.md under migrations/' 'mkdir -p migrations; printf "x\n" > migrations/README.md'
refuses_change 'a *.md under sql/' 'mkdir -p sql; printf "x\n" > sql/notes.md'
refuses_change 'a *.md under redis/' 'mkdir -p redis; printf "x\n" > redis/notes.md'
refuses_change 'a new root README*.md' 'printf "x\n" > README.it.md'
refuses_change 'a new root readme in another case' 'printf "x\n" > Readme-two.md'
refuses_change 'a new root LICENSE*.md' 'printf "x\n" > LICENSE.md'
refuses_change 'a new root LICENCE*.md' 'printf "x\n" > licence-notes.md'
refuses_change 'a new README.md and a document' 'printf "x\n" > README.de.md; printf "more\n" >> CLAUDE.md'
refuses_change 'a file under docs/ that is not *.md' 'printf "x\n" > docs/diagram.svg'
refuses_change 'a *.md.sh under docs/' 'printf "x\n" > docs/a.md.sh'
refuses_change 'an upper-case .MD' 'printf "x\n" > NOTES.MD'
reset
refuses 'an empty commit' qpanel_docs_only "$BASE" "$(commit)"

reset
refuses 'no difference at all' qpanel_docs_only "$BASE" "$BASE"
refuses 'an unknown base' qpanel_docs_only "$UNKNOWN" "$README_HEAD"
refuses 'an unknown head' qpanel_docs_only "$BASE" "$UNKNOWN"
refuses 'the all-zero base' qpanel_docs_only "$ZERO" "$README_HEAD"
refuses 'the all-zero head' qpanel_docs_only "$BASE" "$ZERO"
refuses 'a short sha' qpanel_docs_only "${BASE:0:12}" "$README_HEAD"
refuses 'a branch name' qpanel_docs_only main "$README_HEAD"
refuses 'an option in place of a sha' qpanel_docs_only --all "$README_HEAD"
refuses 'no argument' qpanel_docs_only
refuses 'a tree in place of a commit' qpanel_docs_only "$(git rev-parse "$BASE^{tree}")" "$README_HEAD"
git tag -a -m tag annotated "$BASE"
refuses 'a tag object in place of a commit' qpanel_docs_only "$(git rev-parse annotated)" "$README_HEAD"
refuses 'a base that comes after the head' qpanel_docs_only "$README_HEAD" "$BASE"

reset
printf 'other\n' >> docs/guide.md
SIDE=$(commit)
refuses 'a base that is not an ancestor of the head' qpanel_docs_only "$README_HEAD" "$SIDE"

# No setting must narrow the listing, and a replacement object must not stand in for a commit.
reset
git update-index --add --cacheinfo "160000,$BASE,docs/module.md"
git commit -q -m submodule
ADDED=$(git rev-parse HEAD)
refuses 'a new submodule named *.md' qpanel_docs_only "$BASE" "$ADDED"
printf 'more\n' >> README.md
git add README.md
git update-index --cacheinfo "160000,$README_HEAD,docs/module.md"
git commit -q -m bump
H=$(git rev-parse HEAD)
printf '[submodule "docs/module.md"]\n\tpath = docs/module.md\n\turl = ./x\n\tignore = all\n' > .gitmodules
git config diff.ignoreSubmodules all
refuses 'a moved submodule that .gitmodules and diff.ignoreSubmodules say to ignore' qpanel_docs_only "$ADDED" "$H"
git config --unset diff.ignoreSubmodules

reset
printf 'more\n' >> README.md
printf 'more\n' >> src/main.mts
H=$(commit)
git config diff.relative true
cd docs || exit 1
refuses 'code outside the current folder, with diff.relative=true set' qpanel_docs_only "$BASE" "$H"
cd "$REPO" || exit 1
git config --unset diff.relative
git replace "$H" "$README_HEAD"
refuses 'a code change hidden behind a replacement object' qpanel_docs_only "$BASE" "$H"
git replace -d "$H" > /dev/null

# git that fails half-way: it lists one document and then dies.
mkdir -p "$FIXTURES/broken"
REAL_GIT=$(command -v git)
cat > "$FIXTURES/broken/git" <<-STUB
	#!/usr/bin/env bash
	case " \$* " in
		*' diff-tree '*)
			printf ':100644 100644 %s %s M\0README.md\0' "$BASE" "$BASE"
			exit 128
			;;
	esac
	exec "$REAL_GIT" "\$@"
STUB
chmod +x "$FIXTURES/broken/git"
broken_git() { PATH="$FIXTURES/broken:$PATH" qpanel_docs_only "$BASE" "$README_HEAD"; }
refuses 'a git that fails while listing the difference' broken_git

outside() { (cd "$FIXTURES" && GIT_CEILING_DIRECTORIES="$FIXTURES" qpanel_docs_only "$BASE" "$README_HEAD"); }
refuses 'a folder that is no repository' outside

# ---------------------------------------------------------------------------
# The ref lines of a push.
# ---------------------------------------------------------------------------
printf '\ndocs-only, the ref lines of a pre-push hook\n\n'

reset
printf 'more\n' >> src/main.mts
CODE_HEAD=$(commit)

# $1 = the text git would write on stdin.
push() { qpanel_push_docs_only < <(printf '%s' "$1"); }

DOC_LINE="refs/heads/main $README_HEAD refs/heads/main $BASE"
CODE_LINE="refs/heads/main $CODE_HEAD refs/heads/main $BASE"

accepts 'one branch, documentation' push "$DOC_LINE"$'\n'
accepts 'two branches, documentation' push "$DOC_LINE"$'\n'"refs/heads/b $README_HEAD refs/heads/b $BASE"$'\n'
accepts 'a last line with no newline' push "$DOC_LINE"
accepts 'a local ref that is HEAD, onto a branch' push "HEAD $README_HEAD refs/heads/main $BASE"$'\n'
refuses 'no line at all' push ''
refuses 'a blank line' push $'\n'
refuses 'a documentation line and then a code line' push "$DOC_LINE"$'\n'"$CODE_LINE"$'\n'
refuses 'a code line and then a documentation line' push "$CODE_LINE"$'\n'"$DOC_LINE"$'\n'
refuses 'a code line with no newline after a documentation line' push "$DOC_LINE"$'\n'"$CODE_LINE"
refuses 'a tag' push "refs/tags/v1 $README_HEAD refs/tags/v1 $BASE"$'\n'
refuses 'a documentation branch and a tag' push "$DOC_LINE"$'\n'"refs/tags/v1 $README_HEAD refs/tags/v1 $ZERO"$'\n'
refuses 'a new branch' push "refs/heads/new $README_HEAD refs/heads/new $ZERO"$'\n'
refuses 'a deleted branch' push "(delete) $ZERO refs/heads/main $README_HEAD"$'\n'
refuses 'a ref that is no branch' push "refs/heads/main $README_HEAD refs/notes/commits $BASE"$'\n'
refuses 'a ref that is only refs/heads/' push "refs/heads/main $README_HEAD refs/heads/ $BASE"$'\n'
refuses 'a forced push over commits the head lacks' push "refs/heads/main $README_HEAD refs/heads/main $SIDE"$'\n'
refuses 'a remote commit this clone has not got' push "refs/heads/main $README_HEAD refs/heads/main $UNKNOWN"$'\n'
refuses 'a line of three fields' push "refs/heads/main $README_HEAD refs/heads/main"$'\n'
refuses 'a line of five fields' push "$DOC_LINE extra"$'\n'

# ---------------------------------------------------------------------------
# The decision of a workflow: `bash .githooks/docs-only.sh ci <file>`, with a stand-in curl.
# ---------------------------------------------------------------------------
printf '\ndocs-only, the decision of the CI job: a push to main\n\n'

mkdir -p "$FIXTURES/bin"
cat > "$FIXTURES/bin/curl" <<-'STUB'
	#!/usr/bin/env bash
	# Records its arguments and its stdin, then answers as the case says: the check runs of a commit, or the runs of a workflow.
	printf '%s\n' "$@" >> "$CURL_ARGS"
	cat > "$CURL_STDIN"
	[ "$CURL_EXIT" = 0 ] || exit "$CURL_EXIT"
	case " $* " in
		*/check-runs*) cat "$CURL_CHECKS" ;;
		*) cat "$CURL_ANSWER" ;;
	esac
STUB
chmod +x "$FIXTURES/bin/curl"

export CURL_ARGS="$FIXTURES/curl-args" CURL_STDIN="$FIXTURES/curl-stdin" CURL_ANSWER="$FIXTURES/curl-answer" CURL_CHECKS="$FIXTURES/curl-checks"
TOKEN=a-made-up-token-for-the-self-test

# $1 = head_sha, $2 = conclusion, $3 = event, $4 = head_branch.
answer() {
	printf '{"total_count":1,"workflow_runs":[{"head_sha":"%s","conclusion":"%s","event":"%s","head_branch":"%s"}]}\n' \
		"$1" "${2:-success}" "${3:-push}" "${4:-main}" > "$CURL_ANSWER"
}

# $1 = the head under test; the rest are NAME=value pairs that replace the job's environment.
decide() {
	local head="$1"
	shift
	rm -f "$CURL_ARGS" "$CURL_STDIN"
	env PATH="$FIXTURES/bin:$PATH" CURL_EXIT=0 GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main GITHUB_SHA="$head" \
		GITHUB_TOKEN="$TOKEN" GITHUB_API_URL=https://api.invalid GITHUB_REPOSITORY=owner/repo PR_HEAD_SHA= PR_HEAD_REF= PR_HEAD_REPO= WORKFLOW=gates.yml "$@" \
		bash -c 'exec bash "$1" ci "$WORKFLOW"' _ "$RULE" > "$FIXTURES/ci-out" 2>&1
}

answer "$BASE"
accepts 'documentation since the latest successful run' decide "$README_HEAD"
accepts 'it says so, naming the run' grep -qF "documentation only since $BASE" "$FIXTURES/ci-out"
accepts 'it asks for the successful push runs of gates.yml on main' \
	grep -qxF 'https://api.invalid/repos/owner/repo/actions/workflows/gates.yml/runs?branch=main&event=push&status=success&per_page=1' "$CURL_ARGS"
accepts 'the token reaches curl on stdin' grep -qxF "Authorization: Bearer $TOKEN" "$CURL_STDIN"
refuses 'and never as an argument' grep -qF "$TOKEN" "$CURL_ARGS"
refuses 'nor in what the step prints' grep -qF "$TOKEN" "$FIXTURES/ci-out"

# A code push whose run failed, then a documentation push on top: the base stays the last verified commit.
git checkout -q -f --detach "$CODE_HEAD"
printf 'more\n' >> README.md
ON_CODE=$(commit)
answer "$BASE"
refuses 'a documentation push on top of an unverified code push' decide "$ON_CODE"
answer "$CODE_HEAD"
accepts 'the same push once the code commit has a successful run' decide "$ON_CODE"

answer "$BASE"
accepts 'codeql.yml asks for its own runs' decide "$README_HEAD" WORKFLOW=codeql.yml
accepts 'by its file name' \
	grep -qxF 'https://api.invalid/repos/owner/repo/actions/workflows/codeql.yml/runs?branch=main&event=push&status=success&per_page=1' "$CURL_ARGS"
refuses 'a schedule' decide "$README_HEAD" GITHUB_EVENT_NAME=schedule
refuses 'a schedule asks nothing' test -e "$CURL_ARGS"
refuses 'a manual run' decide "$README_HEAD" GITHUB_EVENT_NAME=workflow_dispatch
refuses 'a tag, as in a release that calls the workflow' decide "$README_HEAD" GITHUB_REF=refs/tags/v1.0.0
refuses 'a tag asks nothing' test -e "$CURL_ARGS"
refuses 'another branch' decide "$README_HEAD" GITHUB_REF=refs/heads/other
refuses 'no token' decide "$README_HEAD" GITHUB_TOKEN=
refuses 'no API address' decide "$README_HEAD" GITHUB_API_URL=
refuses 'no repository name' decide "$README_HEAD" GITHUB_REPOSITORY=
refuses 'no head' decide ''
refuses 'a request that fails' decide "$README_HEAD" CURL_EXIT=22
accepts 'a failed read is said' grep -qF 'no successful run on main could be read' "$FIXTURES/ci-out"
printf 'not json\n' > "$CURL_ANSWER"
refuses 'an answer that is not JSON' decide "$README_HEAD"
printf '{"message":"Resource not accessible by integration"}\n' > "$CURL_ANSWER"
refuses 'an answer with no list of runs' decide "$README_HEAD"
printf '{"total_count":0,"workflow_runs":[]}\n' > "$CURL_ANSWER"
refuses 'no successful run yet' decide "$README_HEAD"
answer "$BASE" failure
refuses 'a run that did not succeed' decide "$README_HEAD"
answer "$BASE" success pull_request
refuses 'a run of a pull request' decide "$README_HEAD"
answer "$BASE" success push other
refuses 'a run of another branch' decide "$README_HEAD"
answer 'main'
refuses 'a run whose head is no sha' decide "$README_HEAD"
answer "$UNKNOWN"
refuses 'a run whose commit is not in the clone (shallow, or rewritten)' decide "$README_HEAD"
answer "$SIDE"
refuses 'a run that is not an ancestor of the head' decide "$README_HEAD"
answer "$README_HEAD"
refuses 'a run of the head itself (a re-run)' decide "$README_HEAD"

printf '\ndocs-only, the decision of the CI job: a pull request\n\n'

# $1 = the message, then the parents: a commit with the tree of the last parent, as GitHub's merge of a pull request whose
# head already holds the base.
merge_of() {
	local message="$1" parent args=() tree=''
	shift
	for parent in "$@"; do
		args+=(-p "$parent")
		tree="$parent"
	done
	git commit-tree "$tree^{tree}" "${args[@]}" -m "$message"
}

# $1 = the merge commit, $2 = the head of the pull request; the rest as for decide.
decide_pr() {
	local merge="$1" head="$2"
	shift 2
	decide "$merge" GITHUB_EVENT_NAME=pull_request GITHUB_REF=refs/pull/1/merge PR_HEAD_SHA="$head" "$@"
}

PR_DOCS=$(merge_of docs "$BASE" "$README_HEAD")
accepts 'a pull request that changes documentation only' decide_pr "$PR_DOCS" "$README_HEAD"
accepts 'it says so, naming the commit it is merged into' grep -qF "documentation only since $BASE" "$FIXTURES/ci-out"
refuses 'and asks the API nothing' test -e "$CURL_ARGS"
accepts 'it needs no token' decide_pr "$PR_DOCS" "$README_HEAD" GITHUB_TOKEN=
refuses 'a pull request that changes code' decide_pr "$(merge_of code "$BASE" "$CODE_HEAD")" "$CODE_HEAD"

# A documentation commit on top of code in the same pull request: skipped only once the code under it has passed.
PR_BOTH=$(merge_of both "$BASE" "$ON_CODE")

# Each argument is one run, newest first: <head>[:<conclusion>[:<event>[:<branch>[:<repository>]]]].
runs() {
	local run sha conclusion event branch repository list=''
	for run in "$@"; do
		IFS=: read -r sha conclusion event branch repository <<< "$run"
		list+="${list:+,}{\"head_sha\":\"$sha\",\"conclusion\":\"${conclusion:-success}\",\"event\":\"${event:-pull_request}\","
		list+="\"head_branch\":\"${branch:-feat/x}\",\"head_repository\":{\"full_name\":\"${repository:-owner/repo}\"}}"
	done
	printf '{"workflow_runs":[%s]}\n' "$list" > "$CURL_ANSWER"
}

# $1 = the conclusion of the check, $2 = the id of the app that made it.
checks() {
	printf '{"check_runs":[{"name":"CodeQL","conclusion":"%s","app":{"id":%s}}]}\n' "$1" "${2:-57789}" > "$CURL_CHECKS"
}

# The same pull request as the branch feat/x of this repository; the arguments replace its environment.
later() { decide_pr "$PR_BOTH" "$ON_CODE" PR_HEAD_REF=feat/x PR_HEAD_REPO=owner/repo "$@"; }

runs "$CODE_HEAD"
accepts 'documentation on top of a commit of the branch that passed' later
accepts 'it says so, naming that commit' grep -qF "documentation only since $CODE_HEAD" "$FIXTURES/ci-out"
accepts 'it asks for the runs of this branch' grep -qxF 'branch=feat/x' "$CURL_ARGS"
accepts 'the successful ones of pull requests' grep -qxF 'event=pull_request&status=success&per_page=50' "$CURL_ARGS"
accepts 'of the workflow that asks' grep -qxF 'https://api.invalid/repos/owner/repo/actions/workflows/gates.yml/runs' "$CURL_ARGS"
refuses 'and for no check' grep -qF 'check-runs' "$CURL_ARGS"
runs "$SIDE" "$CODE_HEAD"
accepts 'a run of a commit that is not under the head is passed over' later
runs
refuses 'no commit of the branch has passed' later
runs "$BASE"
refuses 'only a commit under the code has passed: the code is unverified' later
runs "$SIDE"
refuses 'only a commit that is not under the head has passed' later
runs "$ON_CODE"
refuses 'only the head itself has passed (a re-run)' later
for run in failure cancelled success:push success:pull_request:other success:pull_request:feat/x:fork/repo; do
	runs "$CODE_HEAD:$run"
	refuses "a run that is $run" later
done
runs "$CODE_HEAD"
refuses 'a pull request from a fork' later PR_HEAD_REPO=fork/repo
refuses 'a fork asks nothing' test -e "$CURL_ARGS"
refuses 'no branch name' later PR_HEAD_REF=
refuses 'no token for a later commit' later GITHUB_TOKEN=
refuses 'a list of runs that cannot be read' later CURL_EXIT=22

checks success
accepts 'for CodeQL, a commit whose CodeQL check passed' later WORKFLOW=codeql.yml
accepts 'the check of that commit is asked' \
	grep -qxF "https://api.invalid/repos/owner/repo/commits/$CODE_HEAD/check-runs?check_name=CodeQL&filter=latest&per_page=100" "$CURL_ARGS"
for conclusion in failure neutral cancelled; do
	checks "$conclusion"
	refuses "for CodeQL, a check that is $conclusion" later WORKFLOW=codeql.yml
done
checks success 15368
refuses 'for CodeQL, a check of another app' later WORKFLOW=codeql.yml
printf '{"check_runs":[]}\n' > "$CURL_CHECKS"
refuses 'for CodeQL, no check at all' later WORKFLOW=codeql.yml

# The base branch moved on since the pull request left it: what it brought is not the pull request's.
git checkout -q -f --detach "$CODE_HEAD"
git merge -q --no-ff -m merged "$README_HEAD"
MOVED=$(git rev-parse HEAD)
accepts 'a documentation pull request merged into a base that has new code' decide_pr "$MOVED" "$README_HEAD"

refuses 'a head that is not the second parent' decide_pr "$PR_DOCS" "$CODE_HEAD"
refuses 'the parents the other way round' decide_pr "$(merge_of swapped "$README_HEAD" "$BASE")" "$README_HEAD"
refuses 'no head of the pull request' decide_pr "$PR_DOCS" ''
refuses 'a head of the pull request that is no sha' decide_pr "$PR_DOCS" main
refuses 'a checkout that is no merge commit' decide_pr "$README_HEAD" "$README_HEAD"
refuses 'a merge of three' decide_pr "$(merge_of three "$BASE" "$README_HEAD" "$SIDE")" "$README_HEAD"
refuses 'a merge commit that is not in the clone' decide_pr "$UNKNOWN" "$README_HEAD"
refuses 'pull_request_target' decide_pr "$PR_DOCS" "$README_HEAD" GITHUB_EVENT_NAME=pull_request_target

printf '\ndocs-only, the command line\n\n'

# $1... = the arguments; succeeds when the script exits 2 and says how to call it.
usage() {
	bash "$RULE" "$@" > "$FIXTURES/ci-out" 2>&1
	[ "$?" = 2 ] && grep -qF 'usage: docs-only.sh ci <workflow file name>' "$FIXTURES/ci-out"
}

accepts 'no command' usage
accepts 'no workflow' usage ci
accepts 'a workflow that is a path' usage ci ../gates.yml
accepts 'a workflow that adds to the address' usage ci 'gates.yml/runs?x=.yml'

# nodejs/node#66341 crashes on an unlucky split of the pipe, which no case here can force, so the source is checked instead.
refuses 'no node program reads its stdin with an encoding' grep -qE '^[^#]*readFileSync\(0, ' "$RULE"

printf '\n'
if [ "$FAILED" -eq 0 ]; then
	printf '%d cases, all green: Markdown nothing reads is accepted, and a deletion, a rename, a link, a mode change, code, an\n' "$PASSED"
	printf 'unknown or unrelated base, a tag, a schedule, a new or deleted branch and an unreadable run each keep every gate.\n\n'
	exit 0
fi

printf 'The documentation-only rule does not behave as documented. It decides which gates are skipped: fix it first.\n\n'
exit 1
