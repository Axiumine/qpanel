#!/usr/bin/env bash
#
# Proves `.githooks/env-file.sh` (ADR-029): a linked worktree with no env file of its own reads the one of its
# repository's main working tree, nothing else changes, and no line of a file is ever printed.
#
#   ./scripts/env-fallback-selftest.sh
#
# ⚠️ **Nothing here touches this workspace, and no real env file is read.** The fixtures are a `mktemp -d` tree: a
# plain repository, a superproject with a submodule, a linked worktree of each, and env files made up by this script
# whose values carry a marker. The marker must not appear in anything the cases print. The tree is removed on exit.

set -uo pipefail

# A hook runs this with the calling repository's GIT_DIR exported (always so from a linked worktree), and a
# git call here about another repository would read that one's index instead. Every repository here is
# named by its folder, so the inherited git environment is cleared first.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

# The fixtures are judged by this file's own git settings, never by the developer's.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=selftest GIT_AUTHOR_EMAIL=selftest@example.invalid
export GIT_COMMITTER_NAME=selftest GIT_COMMITTER_EMAIL=selftest@example.invalid

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HELPER="$ROOT/.githooks/env-file.sh"
FIXTURES="$(cd "$(mktemp -d)" && pwd -P)" && trap 'rm -rf "$FIXTURES"' EXIT
# Everything any case prints, searched for the marker at the end.
PRINTED="$FIXTURES/printed.log"
MARKER='made-up-marker-never-printed'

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

die() {
	echo "env-fallback-selftest: the fixture could not be built: $1" >&2
	exit 1
}

# $1 = the file to make.
fake_env() {
	printf 'QODANA_TOKEN=%s-token\nREDIS_KEY=%s-key\n' "$MARKER" "$MARKER" > "$1"
}

# A repository on a branch of its own (the real pre-commit refuses `main`) with one commit.
new_repo() {
	git init -q -b main "$1" || die "git init $1"
	git -C "$1" commit -q --allow-empty -m first || die "first commit in $1"
}

# $1 = file name, $2 = working tree, $3… = a prefix to run bash under. Prints what qpanel_env_file prints, run the
# way the strictest caller runs it (qodana.sh and pre-push: `set -euo pipefail`).
resolve() {
	local name="$1" tree="$2" out
	shift 2
	out="$("$@" bash -c 'set -euo pipefail; . "$1"; qpanel_env_file "$2" "$3"' _ "$HELPER" "$name" "$tree" 2>&1)"
	printf '%s\n' "$out" >> "$PRINTED"
	printf '%s' "$out"
}

# The command-line form, which test/support calls.
borrowed() {
	local out
	out="$("$@" 2>&1)"
	printf '%s\n' "$out" >> "$PRINTED"
	printf '%s' "$out"
}

# $1 = what the case proves, $2 = expected, $3 = actual.
expect() {
	if [ "$2" = "$3" ]; then
		pass "$1"
	else
		fail "$1 (wanted '$2', got '$3')"
	fi
}

printf '\nenv-file fallback, a plain repository, a submodule and their linked worktrees\n\n'

[ -f "$HELPER" ] || die ".githooks/env-file.sh is missing"

# ---------------------------------------------------------------------------------------------------
# A plain repository
# ---------------------------------------------------------------------------------------------------
PLAIN="$FIXTURES/plain"
PLAIN_WT="$FIXTURES/plain-worktrees/topic"
new_repo "$PLAIN"
git -C "$PLAIN" worktree add -q "$PLAIN_WT" -b topic || die 'worktree of the plain repository'

expect 'no file anywhere: a worktree keeps its own path' "$PLAIN_WT/.env" "$(resolve .env "$PLAIN_WT")"
expect 'no file anywhere: the command line prints nothing' '' "$(borrowed bash "$HELPER" "$PLAIN_WT")"

fake_env "$PLAIN/.env"
expect 'plain: the main working tree reads its own file' "$PLAIN/.env" "$(resolve .env "$PLAIN")"
expect 'plain: the main working tree borrows nothing' '' "$(borrowed bash "$HELPER" "$PLAIN")"
expect 'plain: a worktree without a file reads the main one' "$PLAIN/.env" "$(resolve .env "$PLAIN_WT")"
expect 'plain: the command line prints the borrowed path' "$PLAIN/.env" "$(borrowed bash "$HELPER" "$PLAIN_WT")"
expect 'plain: with no tree named, the current folder'"'"'s one is used' "$PLAIN/.env" \
	"$(borrowed bash -c 'cd "$1" && . "$2" && qpanel_env_file .env' _ "$PLAIN_WT" "$HELPER")"
# A hook exports GIT_DIR; here it names another repository altogether.
expect 'plain: an exported GIT_DIR does not decide the answer' "$PLAIN/.env" \
	"$(resolve .env "$PLAIN_WT" env "GIT_DIR=$FIXTURES/nowhere" "GIT_WORK_TREE=$FIXTURES")"
expect 'plain: a name the main tree lacks stays the worktree'"'"'s' "$PLAIN_WT/.env.shared" "$(resolve .env.shared "$PLAIN_WT")"
fake_env "$PLAIN/.env.shared"
expect 'plain: another env file name is borrowed the same way' "$PLAIN/.env.shared" "$(resolve .env.shared "$PLAIN_WT")"
rm -f "$PLAIN/.env.shared"

fake_env "$PLAIN_WT/.env"
expect 'plain: a worktree with a file of its own reads it' "$PLAIN_WT/.env" "$(resolve .env "$PLAIN_WT")"
expect 'plain: a worktree with a file of its own borrows nothing' '' "$(borrowed bash "$HELPER" "$PLAIN_WT")"
: > "$PLAIN_WT/.env"
expect 'plain: an empty file of its own is still its own' "$PLAIN_WT/.env" "$(resolve .env "$PLAIN_WT")"
rm -f "$PLAIN_WT/.env"
ln -s "$FIXTURES/nowhere" "$PLAIN_WT/.env"
expect 'plain: a broken link of its own is still its own' "$PLAIN_WT/.env" "$(resolve .env "$PLAIN_WT")"
rm -f "$PLAIN_WT/.env"

# ---------------------------------------------------------------------------------------------------
# A submodule: its git directory lives in the superproject, and core.worktree names the checkout
# ---------------------------------------------------------------------------------------------------
new_repo "$FIXTURES/library"
SUPER="$FIXTURES/super"
new_repo "$SUPER"
git -C "$SUPER" -c protocol.file.allow=always submodule --quiet add "$FIXTURES/library" parts/library 2> /dev/null ||
	die 'git submodule add'
SUB="$SUPER/parts/library"
SUB_WT="$SUPER/parts/library-worktrees/topic"
git -C "$SUB" worktree add -q "$SUB_WT" -b topic || die 'worktree of the submodule'

# The superproject's own file is a decoy: the submodule is another repository.
fake_env "$SUPER/.env"
expect 'submodule: the superproject'"'"'s file is never borrowed' "$SUB_WT/.env" "$(resolve .env "$SUB_WT")"
fake_env "$SUB/.env"
expect 'submodule: its main checkout reads its own file' "$SUB/.env" "$(resolve .env "$SUB")"
expect 'submodule: its main checkout borrows nothing' '' "$(borrowed bash "$HELPER" "$SUB")"
expect 'submodule: its worktree reads the checkout'"'"'s file' "$SUB/.env" "$(resolve .env "$SUB_WT")"
expect 'submodule: the command line prints the borrowed path' "$SUB/.env" "$(borrowed bash "$HELPER" "$SUB_WT")"
SUB_GIT_DIR="$(git -C "$SUB_WT" rev-parse --absolute-git-dir)"
expect 'submodule: the same under the GIT_DIR a hook exports' "$SUB/.env" \
	"$(resolve .env "$SUB_WT" env "GIT_DIR=$SUB_GIT_DIR")"
fake_env "$SUB_WT/.env"
expect 'submodule: a worktree with a file of its own reads it' "$SUB_WT/.env" "$(resolve .env "$SUB_WT")"
rm -f "$SUB_WT/.env"

# `extensions.worktreeConfig` moves core.worktree to the main worktree's own config file.
SUB_COMMON="$(git -C "$SUB" rev-parse --path-format=absolute --git-common-dir)"
configured="$(git config -f "$SUB_COMMON/config" --get core.worktree)" || die 'the submodule has no core.worktree'
git -C "$SUB" config extensions.worktreeConfig true
git config -f "$SUB_COMMON/config.worktree" core.worktree "$configured"
git config -f "$SUB_COMMON/config" --unset core.worktree
expect 'submodule: core.worktree in config.worktree is read too' "$SUB/.env" "$(resolve .env "$SUB_WT")"
# A core.worktree that names some other repository is not believed.
git config -f "$SUB_COMMON/config.worktree" core.worktree "$PLAIN"
expect 'submodule: a core.worktree naming another repository is refused' "$SUB_WT/.env" "$(resolve .env "$SUB_WT")"
git config -f "$SUB_COMMON/config.worktree" core.worktree "$configured"

# ---------------------------------------------------------------------------------------------------
# The real pre-commit, run by git: its env check reads the borrowed file, and says nothing of a value
# ---------------------------------------------------------------------------------------------------
# $1 = the working tree to commit in.
commit_in() {
	local status
	git -C "$1" -c core.hooksPath=.githooks commit -q --allow-empty -m next > "$FIXTURES/commit.log" 2>&1
	status=$?
	cat "$FIXTURES/commit.log" >> "$PRINTED"
	printf '%d' "$status"
}

for tree in "$PLAIN_WT" "$SUB_WT"; do
	label='plain'
	main="$PLAIN"
	if [ "$tree" = "$SUB_WT" ]; then
		label='submodule'
		main="$SUB"
	fi
	mkdir -p "$tree/.githooks"
	cp "$ROOT/.githooks/pre-commit" "$HELPER" "$tree/.githooks/"

	fake_env "$main/.env"
	expect "$label hook: a commit passes on a good borrowed file" 0 "$(commit_in "$tree")"

	# Unquoted whitespace, which the env check refuses by key name.
	printf 'BROKEN_KEY=%s with a space\n' "$MARKER" >> "$main/.env"
	expect "$label hook: a broken borrowed file blocks the commit" 1 "$(commit_in "$tree")"
	if grep -qF -- "$main/.env:3" "$FIXTURES/commit.log" && grep -qF -- 'BROKEN_KEY' "$FIXTURES/commit.log"; then
		pass "$label hook: the file, the line and the key are named"
	else
		fail "$label hook: the file, the line and the key are named"
		sed 's/^/        /' "$FIXTURES/commit.log"
	fi

	fake_env "$tree/.env"
	expect "$label hook: a file of its own is the one checked" 0 "$(commit_in "$tree")"
	rm -f "$tree/.env"
done

# ---------------------------------------------------------------------------------------------------
# Nothing printed
# ---------------------------------------------------------------------------------------------------
if [ ! -s "$PRINTED" ]; then
	fail 'nothing was recorded, so the search for the marker proves nothing'
elif grep -qF -- "$MARKER" "$PRINTED"; then
	fail 'a value of an env file reached the output'
else
	pass 'no value of any env file appears in anything that was printed'
fi

# And the helper made nothing: neither worktree has gained an env file.
if [ -e "$PLAIN_WT/.env" ] || [ -e "$SUB_WT/.env" ] || [ -L "$PLAIN_WT/.env" ] || [ -L "$SUB_WT/.env" ]; then
	fail 'a file was created in a worktree'
else
	pass 'no file or link was created in a worktree'
fi

printf '\n'
if [ "$FAILED" -eq 0 ]; then
	printf '%d cases, all green: a worktree without an env file reads the main working tree'"'"'s, in a plain repository\n' "$PASSED"
	printf 'and in a submodule; everything else keeps its own; no value is printed.\n\n'
	exit 0
fi

printf 'The fallback does not behave as documented (ADR-029).\n\n'
exit 1
