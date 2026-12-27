#!/usr/bin/env bash
#
# Proves `./scripts/hooks-drift-check.sh` in every direction, against a workspace this file builds —
# because a check that has only ever been run on a tree where every hook already agrees is
# indistinguishable from one that prints "no drift" unconditionally.
#
#   ./scripts/hooks-drift-check-selftest.sh
#
# ⚠️ **Nothing here touches this workspace.** The fixture is a `mktemp -d` tree: a root and the seven
# submodules, each a throwaway `git init` repo with its three hooks `git add`ed at mode 100755, the
# check is pointed at it with HOOKS_DRIFT_CHECK_ROOT, and the tree is removed on exit. The hook files are
# small stand-ins: the check reads the five rule lines of `pre-commit` and compares the others byte for
# byte, so a stand-in exercises exactly what a real hook would.

set -uo pipefail

# A hook runs this with the calling repository's GIT_DIR exported (always so from a linked worktree), and a
# git call here about another repository would read that one's index instead. Every repository here is
# named by its folder, so the inherited git environment is cleared first.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

CHECK="$(cd "$(dirname "$0")" && pwd)/hooks-drift-check.sh"
FIXTURES=$(mktemp -d) && trap 'rm -rf "$FIXTURES"' EXIT

FAILED=0
PASSED=0

pass() {
	printf '  ✓ %s\n' "$1"
	PASSED=$((PASSED + 1))
}

fail() {
	printf '  ✗ %s\n' "$1"
	FAILED=1
}

SERVICES=(
	BEs/qpanel-public-authorization
	BEs/qpanel-admin-authenticated-authorization
	BEs/qpanel-admin-authenticated-resource
	BEs/qpanel-authenticated-logout
)
OTHERS=(BEs/qpanel-common BEs/qpanel-db-setup qpanel-admin)
SUBS=("${SERVICES[@]}" "${OTHERS[@]}")
RULE_NAMES=(SECRET_PATH SECRET_VALUE YARNRC_CREDENTIAL PLACEHOLDER SKIP_PATH)

# One stand-in hook text per kind. The rule lines are what the check reads out of `pre-commit`.
write_hooks() {
	local dir="$1"
	mkdir -p "$dir/.githooks"
	printf '#!/usr/bin/env bash\n# commit-msg stand-in\nexit 0\n' > "$dir/.githooks/commit-msg"
	{
		printf '#!/usr/bin/env bash\n# pre-commit stand-in\n'
		printf "SECRET_PATH='(^|/)\\\\.env\$'\n"
		printf "SECRET_PATH+='|(^|/)secrets/'\n"
		printf "YARNRC_CREDENTIAL='^npmAuthToken:'\n"
		printf "SKIP_PATH='^semgrep/vendor/(refresh\\\\.sh|secrets\\\\.yml|typescript\\\\.yml)\$'\n"
		printf "SECRET_VALUE='npm_[A-Za-z0-9]{36}'\n"
		printf "SECRET_VALUE+='|-----BEGIN [A-Z ]*PRIVATE KEY-----'\n"
		printf "PLACEHOLDER='^KEY=test'\n"
		printf 'exit 0\n'
	} > "$dir/.githooks/pre-commit"
	printf '#!/usr/bin/env bash\n# pre-push stand-in\nexit 0\n' > "$dir/.githooks/pre-push"
	chmod +x "$dir/.githooks/"*
	printf '#!/usr/bin/env bash\n# env-file stand-in\n' > "$dir/.githooks/env-file.sh"
	printf '#!/usr/bin/env bash\n# docs-only stand-in\n' > "$dir/.githooks/docs-only.sh"
	mkdir -p "$dir/.github/tools"
	printf '# secret reader stand-in\n' > "$dir/.github/tools/read-infisical-secret.py"
	printf '# tested-tree stand-in\n' > "$dir/.github/tools/tested-tree.sh"
	printf '# tag-pinned stand-in\n' > "$dir/.githooks/tag-pinned.sh"
	mkdir -p "$dir/.github/workflows"
	printf '# pinned workflow stand-in\n' > "$dir/.github/workflows/pinned.yml"
}

# $1 = "unindexed" leaves the hooks out of the git index; anything else `git add`s them.
build() {
	rm -rf "${FIXTURES:?}"/* "${FIXTURES:?}"/.gitmodules
	local repo
	for repo in . "${SUBS[@]}"; do
		mkdir -p "$FIXTURES/$repo"
		write_hooks "$FIXTURES/$repo"
		git -C "$FIXTURES/$repo" init -q
		[ "${1:-}" = unindexed ] || git -C "$FIXTURES/$repo" add .githooks
	done
	{
		for repo in "${SUBS[@]}"; do
			printf '[submodule "%s"]\n\tpath = %s\n\turl = ../%s.git\n' "${repo##*/}" "$repo" "${repo##*/}"
		done
	} > "$FIXTURES/.gitmodules"
}

run() {
	HOOKS_DRIFT_CHECK_ROOT="$FIXTURES" "$CHECK" > "$FIXTURES/out.txt" 2>&1
	printf '%d' "$?"
}

# $1 = expected exit status, $2 = text the output must hold, $3 = what the case proves.
expect() {
	local want="$1" text="$2" what="$3" status
	status=$(run)
	if [ "$status" = "$want" ] && grep -qF -- "$text" "$FIXTURES/out.txt"; then
		pass "$what"
	else
		fail "$what (exit $status, wanted $want, and the output to hold: $text)"
		sed 's/^/        /' "$FIXTURES/out.txt"
	fi
}

printf '\nhooks-drift-check, every direction\n\n'

# 1. Eight repos that agree.
build
expect 0 'no drift' 'a workspace whose hooks agree passes'

# 2. The same workspace with its hooks not indexed yet — the state of a tree whose hooks are written and
#    not yet committed. The working-tree bit stands in for the index mode, and the output says so.
build unindexed
expect 0 'are not in a git index yet' 'hooks not yet in the index pass on their working-tree bit, and say so'

# 3. commit-msg, edited in one repo.
build
printf '# drift\n' >> "$FIXTURES/BEs/qpanel-common/.githooks/commit-msg"
expect 1 'BEs/qpanel-common — .githooks/commit-msg differs' 'a commit-msg that is not the root'"'"'s fails'

# 4. Each rule line, changed in a repo that is not a service. One case per name, so a name the check
#    forgot to read cannot pass.
for name in "${RULE_NAMES[@]}"; do
	build
	sed -i "0,/^$name/ s/^\\($name+\\?='\\)/\\1x/" "$FIXTURES/BEs/qpanel-db-setup/.githooks/pre-commit"
	expect 1 "BEs/qpanel-db-setup — $name differs" "a changed $name line fails, and is named"
done

# 5. A rule line deleted outright.
build
sed -i '/^SKIP_PATH/d' "$FIXTURES/qpanel-admin/.githooks/pre-commit"
expect 1 'qpanel-admin — SKIP_PATH differs' 'a rule line deleted from a repo fails'

# 6. A rule line appended twice, then the file reordered: same lines, different order.
build
{
	grep -v '^SKIP_PATH' "$FIXTURES/BEs/qpanel-common/.githooks/pre-commit" | head -n 2
	grep '^SKIP_PATH' "$FIXTURES/BEs/qpanel-common/.githooks/pre-commit"
	grep -v '^SKIP_PATH' "$FIXTURES/BEs/qpanel-common/.githooks/pre-commit" | tail -n +3
} > "$FIXTURES/BEs/qpanel-common/.githooks/pre-commit.new"
mv "$FIXTURES/BEs/qpanel-common/.githooks/pre-commit.new" "$FIXTURES/BEs/qpanel-common/.githooks/pre-commit"
chmod +x "$FIXTURES/BEs/qpanel-common/.githooks/pre-commit"
git -C "$FIXTURES/BEs/qpanel-common" add .githooks
expect 1 'not in the root'"'"'s order' 'the same rule lines in another order fail'

# 7. A service whose pre-commit differs from its siblings.
build
printf '# drift\n' >> "$FIXTURES/BEs/qpanel-authenticated-logout/.githooks/pre-commit"
expect 1 'BEs/qpanel-authenticated-logout — .githooks/pre-commit differs from' 'a service pre-commit that differs from its siblings fails'

# 8. The same for pre-push — the file the rule lines do not cover.
build
printf '# drift\n' >> "$FIXTURES/BEs/qpanel-admin-authenticated-resource/.githooks/pre-push"
expect 1 'BEs/qpanel-admin-authenticated-resource — .githooks/pre-push differs from' 'a service pre-push that differs from its siblings fails'

# 9. Non-service repos MAY differ from each other: the lib and the SPA have their own gates. This is the
#    case that says the service rule is not a rule about every repo.
build
printf '# the lib has a contract gate the others do not\n' >> "$FIXTURES/BEs/qpanel-common/.githooks/pre-push"
printf '# the SPA has codegen the others do not\n' >> "$FIXTURES/qpanel-admin/.githooks/pre-push"
expect 0 'no drift' 'a pre-push that differs outside the four services is not drift'

# 10. A hook that is not executable in the working tree: git would skip it with a hint.
build
chmod -x "$FIXTURES/BEs/qpanel-public-authorization/.githooks/pre-push"
expect 1 'BEs/qpanel-public-authorization — .githooks/pre-push is not executable in the working tree' 'a non-executable hook file fails'

# 11. A hook recorded as 100644 in the index, working tree still executable: the commit would carry
#     the wrong mode to every clone.
build
git -C "$FIXTURES/qpanel-admin" update-index --chmod=-x .githooks/pre-commit
expect 1 'qpanel-admin — .githooks/pre-commit is mode 100644 in the git index, not 100755' 'a hook indexed as 100644 fails'

# 12. The root's own hook, not executable.
build
chmod -x "$FIXTURES/.githooks/pre-push"
expect 1 '. (root) — .githooks/pre-push is not executable' 'the root'"'"'s own hook is checked too'

# 13. A hook that is not there at all.
build
rm -f "$FIXTURES/BEs/qpanel-db-setup/.githooks/pre-push"
git -C "$FIXTURES/BEs/qpanel-db-setup" rm -q --cached .githooks/pre-push 2> /dev/null
expect 1 'BEs/qpanel-db-setup — .githooks/pre-push is missing' 'a missing hook fails'

# 14. A repo with no hooks at all, the state a freshly created submodule is in.
build
rm -rf "$FIXTURES/BEs/qpanel-common/.githooks"
expect 1 'BEs/qpanel-common — .githooks/commit-msg is missing' 'a repo with no .githooks fails'

# 15. A submodule that is listed and not checked out is skipped, not red — and said so.
build
rm -rf "$FIXTURES/BEs/qpanel-authenticated-logout"
expect 0 'BEs/qpanel-authenticated-logout — listed in .gitmodules but not checked out; skipped' 'a submodule that is not checked out is skipped, with a note'

# 16. The reference itself broken. With no SECRET_VALUE in the root there is nothing to compare the
#     others with, and a check that compares against nothing must not report agreement.
build
sed -i '/^SECRET_VALUE/d' "$FIXTURES/.githooks/pre-commit"
expect 2 'the root'"'"'s .githooks/pre-commit has no SECRET_VALUE line' 'a root with no SECRET_VALUE line exits 2 rather than reporting agreement'

# 17. No .gitmodules: no list of repos, so no measurement.
build
rm -f "$FIXTURES/.gitmodules"
expect 2 '.gitmodules is missing' 'a missing .gitmodules exits 2 rather than checking only the root'

# 18. No root commit-msg.
build
rm -f "$FIXTURES/.githooks/commit-msg"
expect 2 'the root has no .githooks/commit-msg' 'a root with no commit-msg exits 2'

# 19. The env-file rule, edited in one repo: that repo would read another file than the rest.
build
printf '# drift\n' >> "$FIXTURES/qpanel-admin/.githooks/env-file.sh"
expect 1 'qpanel-admin — .githooks/env-file.sh differs' 'an env-file rule that is not the root'"'"'s fails'

# 20. The same rule missing from a repo, whose hooks would then not even start.
build
rm -f "$FIXTURES/BEs/qpanel-common/.githooks/env-file.sh"
expect 1 'BEs/qpanel-common — .githooks/env-file.sh differs' 'a repo without the env-file rule fails'

# 21. No rule at the root: nothing to compare with.
build
rm -f "$FIXTURES/.githooks/env-file.sh"
expect 2 'the root has no .githooks/env-file.sh' 'a root with no env-file rule exits 2'

# 22. The documentation-only rule, edited in one repo: that repo would skip gates the others run.
build
printf '# drift\n' >> "$FIXTURES/BEs/qpanel-authenticated-logout/.githooks/docs-only.sh"
expect 1 'BEs/qpanel-authenticated-logout — .githooks/docs-only.sh differs' 'a documentation-only rule that is not the root'"'"'s fails'

# 23. The same rule missing from a repo.
build
rm -f "$FIXTURES/BEs/qpanel-db-setup/.githooks/docs-only.sh"
expect 1 'BEs/qpanel-db-setup — .githooks/docs-only.sh differs' 'a repo without the documentation-only rule fails'

# 24. No rule at the root: nothing to compare with.
build
rm -f "$FIXTURES/.githooks/docs-only.sh"
expect 2 'the root has no .githooks/docs-only.sh' 'a root with no documentation-only rule exits 2'

# 25. The Infisical secret reader, edited in one package repo: that release job would read its token by another rule.
build
printf '# drift\n' >> "$FIXTURES/qpanel-admin/.github/tools/read-infisical-secret.py"
expect 1 'qpanel-admin — .github/tools/read-infisical-secret.py differs from BEs/qpanel-common' 'a secret reader that is not qpanel-common'"'"'s fails'

# 26. Missing from a repo.
build
rm -f "$FIXTURES/BEs/qpanel-db-setup/.github/tools/read-infisical-secret.py"
expect 1 'BEs/qpanel-db-setup — .github/tools/read-infisical-secret.py is missing' 'a package repo without the secret reader fails'

# 27. Missing from qpanel-common itself, the reference.
build
rm -f "$FIXTURES/BEs/qpanel-common/.github/tools/read-infisical-secret.py"
expect 1 'BEs/qpanel-common — .github/tools/read-infisical-secret.py is missing' 'a qpanel-common without the secret reader fails'

# 28. The root is no package: it needs no copy.
build
rm -f "$FIXTURES/.github/tools/read-infisical-secret.py"
expect 0 'no drift' 'a root with no secret reader is not drift'

# 29. The tested-tree guard, edited in one package repo: its tags would be judged by another rule.
build
printf '# drift\n' >> "$FIXTURES/BEs/qpanel-common/.github/tools/tested-tree.sh"
expect 1 'BEs/qpanel-common — .github/tools/tested-tree.sh differs' 'a tested-tree guard that is not the root'"'"'s fails'

# 30. Missing from a package repo.
build
rm -f "$FIXTURES/qpanel-admin/.github/tools/tested-tree.sh"
expect 1 'qpanel-admin — .github/tools/tested-tree.sh differs' 'a package repo without the tested-tree guard fails'

# 31. No guard at the root: nothing to compare with.
build
rm -f "$FIXTURES/.github/tools/tested-tree.sh"
expect 2 'the root has no .github/tools/tested-tree.sh' 'a root with no tested-tree guard exits 2'

# 32. The tag guard, edited in the web app: its tags would be judged by another rule.
build
printf '# drift\n' >> "$FIXTURES/qpanel-admin/.githooks/tag-pinned.sh"
expect 1 'qpanel-admin — .githooks/tag-pinned.sh differs' 'a tag guard that is not the root'"'"'s fails'

# 33. Missing from a service.
build
rm -f "$FIXTURES/BEs/qpanel-authenticated-logout/.githooks/tag-pinned.sh"
expect 1 'BEs/qpanel-authenticated-logout — .githooks/tag-pinned.sh differs' 'a service without the tag guard fails'

# 34. The two packages are tagged first and need none.
build
rm -f "$FIXTURES/BEs/qpanel-common/.githooks/tag-pinned.sh" "$FIXTURES/BEs/qpanel-db-setup/.githooks/tag-pinned.sh"
expect 0 'no drift' 'a package with no tag guard is not drift'

# 35. No tag guard at the root: nothing to compare with.
build
rm -f "$FIXTURES/.githooks/tag-pinned.sh"
expect 2 'the root has no .githooks/tag-pinned.sh' 'a root with no tag guard exits 2'

# 36. The workflow that marks a commit, edited in one repo: it would mark by another rule.
build
printf '# drift\n' >> "$FIXTURES/BEs/qpanel-authenticated-logout/.github/workflows/pinned.yml"
expect 1 'BEs/qpanel-authenticated-logout — .github/workflows/pinned.yml differs' 'a pinned.yml that is not the root'"'"'s fails'

# 37. No such workflow at the root: nothing to compare with.
build
rm -f "$FIXTURES/.github/workflows/pinned.yml"
expect 2 'the root has no .github/workflows/pinned.yml' 'a root with no pinned.yml exits 2'

printf '\n'
if [ "$FAILED" -eq 0 ]; then
	printf '%d cases, all green: the check fires on a drifted commit-msg, env-file, documentation-only rule, Infisical secret reader, tested-tree or tag guard, on the five\n' "$PASSED"
	printf 'rule lines, on a service that leaves the template, on a hook that is not executable, and refuses to call a tree it\n'
	printf 'cannot measure agreement.\n\n'
	exit 0
fi

printf 'The check does not behave as documented. Fix it before trusting a green run of it.\n\n'
exit 1
