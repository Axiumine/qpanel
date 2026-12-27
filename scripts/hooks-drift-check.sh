#!/usr/bin/env bash
#
# The hooks of every repo of this workspace, compared with the root's. Read-only: it never writes, never
# arms anything and never sets `core.hooksPath` — `./scripts/bootstrap.sh` does that.
#
#   ./scripts/hooks-drift-check.sh
#
# Every repo carries its own copy of its hooks, on purpose: a repo cannot be changed from under itself
# by an edit to a sibling. The price of copies is that they drift, and a rule that exists in one repo's
# hook is a rule that exists in one repo. This is the check that refuses that. For the root and every
# submodule that is checked out:
#
#   1. `.githooks/commit-msg`, `pre-commit` and `pre-push` all exist.
#   2. `.githooks/commit-msg` is byte-identical to the root's.
#   3. The secret-guard rule lines of `.githooks/pre-commit` — SECRET_PATH, SECRET_VALUE,
#      YARNRC_CREDENTIAL, PLACEHOLDER and SKIP_PATH — are identical to the root's. The root is the
#      reference: `history-scan.sh` reads its list out of the root's hook, so a rule that is only in a
#      sub-repo would be guarded at commit time there and never scanned for in history.
#   4. The four services' `pre-commit` and `pre-push` are identical to each other. They are one template
#      with no per-service text, so any difference is drift and not a feature.
#   5. Every hook file is executable. Git skips a non-executable hook with only a hint, so the gate
#      disappears without failing. The mode checked is the one in the git index (100755) when the file is
#      indexed, and the working-tree bit when it is not indexed yet (a new file not yet `git add`ed).
#   6. `.githooks/env-file.sh` (which env file a working tree reads, ADR-029) exists and is byte-identical
#      to the root's. The hooks source it, so it needs no executable bit.
#   7. `.githooks/docs-only.sh` (which changes are documentation only, so skip the gates, ADR-085) exists and is
#      byte-identical to the root's. The package hooks source it and their gates.yml runs it.
#   8. `.github/tools/read-infisical-secret.py` (the reader of the Qodana job of a release, ADR-057) exists in
#      every package repo and is byte-identical to qpanel-common's, the reference. The root has no package and no copy.
#   9. `.github/tools/tested-tree.sh` (what a tag runs instead of the tests, ADR-096) exists in every package repo and is
#      byte-identical to the root's, which ./scripts/tested-tree-selftest.sh proves.
#  10. `.githooks/tag-pinned.sh` (no version tag on a commit the full-app test has not seen, ADR-104) exists in the four
#      services and the web app and is byte-identical to the root's, which ./scripts/tag-pinned-selftest.sh proves.
#      qpanel-common and qpanel-db-setup are tagged before the parent's pull request and carry none. The same holds for
#      `.github/workflows/pinned.yml`, which makes the check the tag ruleset requires (ADR-106).
#
# A submodule listed in `.gitmodules` that is not checked out is skipped with a note: there is nothing to
# compare, and `./scripts/bootstrap.sh` is what checks it out.
#
# HOOKS_DRIFT_CHECK_ROOT points the check at another tree. Its self-test uses it to plant drift in a
# throwaway one; the default is the workspace this script lives in.
#
# Exit 0 = no drift. Exit 1 = drift, each one named. Exit 2 = the check could not run (no `.gitmodules`,
# no root hook, no env-file or documentation-only rule, no tested-tree or tag guard, or no rule lines in the root's hook to compare
# against) — a check that cannot measure is not a pass.
set -uo pipefail

# A hook runs this with the calling repository's GIT_DIR exported (always so from a linked worktree), and a
# git call here about another repository would read that one's index instead. Every repository here is
# named by its folder, so the inherited git environment is cleared first.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

ROOT="${HOOKS_DRIFT_CHECK_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

HOOKS=(commit-msg pre-commit pre-push)
RULE_NAMES=(SECRET_PATH SECRET_VALUE YARNRC_CREDENTIAL PLACEHOLDER SKIP_PATH)
RULE_PATTERN='^(SECRET_PATH|SECRET_VALUE|YARNRC_CREDENTIAL|PLACEHOLDER|SKIP_PATH)\+?='
SERVICES=(
	BEs/qpanel-public-authorization
	BEs/qpanel-admin-authenticated-authorization
	BEs/qpanel-admin-authenticated-resource
	BEs/qpanel-authenticated-logout
)

FAILED=0
CHECKS=0
NFAIL=0
UNINDEXED=0

pass() {
	printf '  ✓ %s\n' "$1"
	CHECKS=$((CHECKS + 1))
}

fail() {
	printf '  ✗ %s\n' "$1"
	FAILED=1
	NFAIL=$((NFAIL + 1))
	CHECKS=$((CHECKS + 1))
}

note() { printf '  · %s\n' "$1"; }

cannot_run() {
	echo "hooks-drift-check: $1" >&2
	exit 2
}

# The rule lines of a pre-commit hook, in file order.
rule_lines() { grep -E "$RULE_PATTERN" "$1"; }

[ -f "$ROOT/.gitmodules" ] || cannot_run "$ROOT/.gitmodules is missing — there is no list of repos to check."

ROOT_COMMIT_MSG="$ROOT/.githooks/commit-msg"
ROOT_PRE_COMMIT="$ROOT/.githooks/pre-commit"

[ -f "$ROOT_COMMIT_MSG" ] || cannot_run "the root has no .githooks/commit-msg — nothing to compare the others with."
[ -f "$ROOT_PRE_COMMIT" ] || cannot_run 'the root has no .githooks/pre-commit — nothing to compare the others with.'
ROOT_ENV_RULE="$ROOT/.githooks/env-file.sh"
[ -f "$ROOT_ENV_RULE" ] || cannot_run 'the root has no .githooks/env-file.sh — nothing to compare the others with.'
ROOT_DOCS_RULE="$ROOT/.githooks/docs-only.sh"
[ -f "$ROOT_DOCS_RULE" ] || cannot_run 'the root has no .githooks/docs-only.sh — nothing to compare the others with.'
ROOT_TESTED_TREE="$ROOT/.github/tools/tested-tree.sh"
[ -f "$ROOT_TESTED_TREE" ] || cannot_run 'the root has no .github/tools/tested-tree.sh — nothing to compare the others with.'
ROOT_TAG_PINNED="$ROOT/.githooks/tag-pinned.sh"
[ -f "$ROOT_TAG_PINNED" ] || cannot_run 'the root has no .githooks/tag-pinned.sh — nothing to compare the others with.'
ROOT_PINNED_YML="$ROOT/.github/workflows/pinned.yml"
[ -f "$ROOT_PINNED_YML" ] || cannot_run 'the root has no .github/workflows/pinned.yml — nothing to compare the others with.'

for name in "${RULE_NAMES[@]}"; do
	grep -Eq "^${name}\\+?=" "$ROOT_PRE_COMMIT" ||
		cannot_run "the root's .githooks/pre-commit has no $name line — the reference list is incomplete, and every repo would be compared against less than the whole."
done

ROOT_RULES="$(rule_lines "$ROOT_PRE_COMMIT")"

# The repos to check: the root, then every submodule `.gitmodules` lists that is checked out.
REPOS=('.')
if ! submodule_paths="$(git config -f "$ROOT/.gitmodules" --get-regexp '^submodule\..*\.path$')"; then
	cannot_run "$ROOT/.gitmodules lists no submodule."
fi

while IFS= read -r line; do
	path="${line#* }"
	[ -n "$path" ] || continue
	if [ -e "$ROOT/$path/.git" ]; then
		REPOS+=("$path")
	else
		note "$path — listed in .gitmodules but not checked out; skipped"
	fi
done <<< "$submodule_paths"

echo
echo "hooks-drift-check: ${#REPOS[@]} repos, compared with the root"
echo

# ---------------------------------------------------------------------------------------------------
# 1. every hook exists, 2. commit-msg, 3. the secret-guard rule lines, 6. the env-file rule, 7. the documentation-only rule
# ---------------------------------------------------------------------------------------------------
for repo in "${REPOS[@]}"; do
	dir="$ROOT/$repo"
	label="$repo"
	[ "$repo" = '.' ] && label='. (root)'

	missing=0
	for hook in "${HOOKS[@]}"; do
		if [ ! -f "$dir/.githooks/$hook" ]; then
			fail "$label — .githooks/$hook is missing"
			missing=1
		fi
	done
	[ "$missing" -eq 0 ] || continue

	[ "$repo" = '.' ] && continue

	if cmp -s "$ROOT_COMMIT_MSG" "$dir/.githooks/commit-msg"; then
		pass "$label — commit-msg is byte-identical to the root's"
	else
		fail "$label — .githooks/commit-msg differs from the root's"
	fi

	if cmp -s "$ROOT_ENV_RULE" "$dir/.githooks/env-file.sh"; then
		pass "$label — env-file.sh is byte-identical to the root's"
	else
		fail "$label — .githooks/env-file.sh differs from the root's (or is missing)"
	fi

	if cmp -s "$ROOT_DOCS_RULE" "$dir/.githooks/docs-only.sh"; then
		pass "$label — docs-only.sh is byte-identical to the root's"
	else
		fail "$label — .githooks/docs-only.sh differs from the root's (or is missing)"
	fi

	if [ "$ROOT_RULES" = "$(rule_lines "$dir/.githooks/pre-commit")" ]; then
		pass "$label — the secret-guard rule lines match the root's"
	else
		# Name the rule, not its value: a rule line is a regex, and two near-identical ones are
		# unreadable side by side.
		before="$NFAIL"
		for name in "${RULE_NAMES[@]}"; do
			mine="$(grep -E "^${name}\\+?=" "$dir/.githooks/pre-commit" || true)"
			theirs="$(grep -E "^${name}\\+?=" "$ROOT_PRE_COMMIT" || true)"
			[ "$mine" = "$theirs" ] || fail "$label — $name differs from the root's (or is missing)"
		done
		[ "$NFAIL" -gt "$before" ] || fail "$label — the secret-guard rule lines are the root's, but not in the root's order"
	fi
done

# ---------------------------------------------------------------------------------------------------
# 4. the services are one template
# ---------------------------------------------------------------------------------------------------
for hook in pre-commit pre-push; do
	reference=''
	for service in "${SERVICES[@]}"; do
		file="$ROOT/$service/.githooks/$hook"
		[ -f "$file" ] || continue
		if [ -z "$reference" ]; then
			reference="$service"
			continue
		fi
		if cmp -s "$ROOT/$reference/.githooks/$hook" "$file"; then
			pass "$service — $hook is identical to $reference's"
		else
			fail "$service — .githooks/$hook differs from $reference's; the four services share one text"
		fi
	done
done

# ---------------------------------------------------------------------------------------------------
# 8. the package repos share one Infisical secret reader, and qpanel-common's is the reference
# ---------------------------------------------------------------------------------------------------
PACKAGES=()
[ -e "$ROOT/BEs/qpanel-common/.git" ] && PACKAGES+=(BEs/qpanel-common)
for repo in "${REPOS[@]}"; do
	case "$repo" in
		. | BEs/qpanel-common) ;;
		*) PACKAGES+=("$repo") ;;
	esac
done

for file in .github/tools/read-infisical-secret.py; do
	reference=''
	for repo in "${PACKAGES[@]}"; do
		if [ ! -f "$ROOT/$repo/$file" ]; then
			fail "$repo — $file is missing"
		elif [ -z "$reference" ]; then
			reference="$repo"
		elif cmp -s "$ROOT/$reference/$file" "$ROOT/$repo/$file"; then
			pass "$repo — ${file##*/} is byte-identical to $reference's"
		else
			fail "$repo — $file differs from $reference's"
		fi
	done
done

# ---------------------------------------------------------------------------------------------------
# 9. what a tag runs instead of the tests is the root's text
# ---------------------------------------------------------------------------------------------------
for repo in "${PACKAGES[@]}"; do
	if cmp -s "$ROOT_TESTED_TREE" "$ROOT/$repo/.github/tools/tested-tree.sh"; then
		pass "$repo — tested-tree.sh is byte-identical to the root's"
	else
		fail "$repo — .github/tools/tested-tree.sh differs from the root's (or is missing)"
	fi
done

# ---------------------------------------------------------------------------------------------------
# 10. the tag guard of the product repos is the root's text
# ---------------------------------------------------------------------------------------------------
for repo in "${REPOS[@]}"; do
	case "$repo" in
		. | BEs/qpanel-common | BEs/qpanel-db-setup) continue ;;
	esac
	if cmp -s "$ROOT_TAG_PINNED" "$ROOT/$repo/.githooks/tag-pinned.sh"; then
		pass "$repo — tag-pinned.sh is byte-identical to the root's"
	else
		fail "$repo — .githooks/tag-pinned.sh differs from the root's (or is missing)"
	fi
	if cmp -s "$ROOT_PINNED_YML" "$ROOT/$repo/.github/workflows/pinned.yml"; then
		pass "$repo — pinned.yml is byte-identical to the root's"
	else
		fail "$repo — .github/workflows/pinned.yml differs from the root's (or is missing)"
	fi
done

# ---------------------------------------------------------------------------------------------------
# 5. executable: the index mode when indexed, the working-tree bit otherwise
# ---------------------------------------------------------------------------------------------------
for repo in "${REPOS[@]}"; do
	dir="$ROOT/$repo"
	label="$repo"
	[ "$repo" = '.' ] && label='. (root)'

	bad=0
	for hook in "${HOOKS[@]}"; do
		[ -f "$dir/.githooks/$hook" ] || continue

		if [ ! -x "$dir/.githooks/$hook" ]; then
			fail "$label — .githooks/$hook is not executable in the working tree"
			bad=1
		fi

		mode="$(git -C "$dir" ls-files -s -- ".githooks/$hook" 2> /dev/null | awk '{ print $1 }')"
		if [ -z "$mode" ]; then
			UNINDEXED=$((UNINDEXED + 1))
		elif [ "$mode" != '100755' ]; then
			fail "$label — .githooks/$hook is mode $mode in the git index, not 100755"
			bad=1
		fi
	done
	[ "$bad" -eq 0 ] && pass "$label — every hook file is executable"
done

[ "$UNINDEXED" -eq 0 ] || note "$UNINDEXED hook file(s) are not in a git index yet: only their working-tree bit was checked, and \`git add\` records it as 100755"

echo

if [ "$FAILED" -eq 0 ]; then
	echo "hooks-drift-check: $CHECKS checks, no drift."
else
	echo 'hooks-drift-check: DRIFT — the hooks above no longer agree with the root. Copy the root'"'"'s text back over' >&2
	echo '                   the repo that differs (or, when the root is the stale one, update the root first' >&2
	echo '                   and then every repo), never edit one repo'"'"'s guard on its own. For the secret reader the text to' >&2
	echo '                   copy is qpanel-common'"'"'s.' >&2
fi

exit "$FAILED"
