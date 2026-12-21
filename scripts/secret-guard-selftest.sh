#!/usr/bin/env bash
#
# Proves the secret guard of `.githooks/pre-commit`: what it refuses, by path and by value, whatever the file is
# called and however git or grep would like to print it, and what it still lets through.
#
#   ./scripts/secret-guard-selftest.sh
#
# The root's hook is the one run: `./scripts/hooks-drift-check.sh` is what holds the other seven repos to its rule
# lines. `history-scan.sh` reads the same rules, so it is run over a made-up history too.
#
# ⚠️ **Nothing here touches this workspace, and every "secret" is made up.** The fixtures are repositories under
# `mktemp -d`, removed on exit. Each value is assembled at run time from repeated letters: no line of this file has
# the shape the guard looks for, or it could not be committed.

set -uo pipefail

# A hook runs this with the calling repository's GIT_DIR exported (always so from a linked worktree), and a
# git call here about another repository would read that one's index instead. Every repository here is
# named by its folder, so the inherited git environment is cleared first.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

# The fixtures are judged by this file's own git settings, never by the developer's.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=selftest GIT_AUTHOR_EMAIL=selftest@example.invalid
export GIT_COMMITTER_NAME=selftest GIT_COMMITTER_EMAIL=selftest@example.invalid
# A UTF-8 locale, which is where grep treats a file with an invalid byte as binary.
export LC_ALL=C.UTF-8

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="$(cd "$(mktemp -d)" && pwd -P)" && trap 'rm -rf "$FIXTURES"' EXIT
# Without a configuration git still reads an ignore file of the user's: the fixtures have a home folder of their own.
export HOME="$FIXTURES/home"
unset XDG_CONFIG_HOME
HOOKS="$FIXTURES/hooks"
LOG="$FIXTURES/last.log"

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
	echo "secret-guard-selftest: the fixture could not be built: $1" >&2
	exit 1
}

# $1 = a letter, $2 = how many of it.
run_of() {
	local out
	printf -v out '%*s' "$2" ''
	printf '%s' "${out// /$1}"
}

NPM_VALUE="npm_$(run_of A 36)"
KEY_VALUE="$(run_of Q 43)="
AGE_VALUE="AGE-SECRET-KEY-1$(run_of Q 58)"
AGE_PQ_VALUE="AGE-SECRET-KEY-PQ-1$(run_of Q 58)"
# The shape Infisical generates a client secret in: 64 hex characters.
INFISICAL_VALUE="$(run_of a 64)"

mkdir -p "$HOOKS" || die 'the hooks folder'
cp "$ROOT/.githooks/pre-commit" "$ROOT/.githooks/env-file.sh" "$HOOKS/" || die 'the hooks'

REPOS=0

# Sets REPO to a new repository on a branch of its own (the hook refuses `main`).
new_repo() {
	REPOS=$((REPOS + 1))
	REPO="$FIXTURES/repo-$REPOS"
	git init -q -b topic "$REPO" || die "git init $REPO"
}

# $1 = a path in REPO, $2… = its lines.
put() {
	local file="$REPO/$1"
	shift
	mkdir -p "$(dirname "$file")" || die "mkdir for $file"
	printf '%s\n' "$@" > "$file" || die "write $file"
}

# Stages everything (`-f`: an ignored name is what somebody forces in) and commits through the hook, as git runs it.
# Prints the exit status.
commit_status() {
	git -C "$REPO" add -A -f || die 'git add'
	git -C "$REPO" -c core.hooksPath="$HOOKS" commit -q -m next > "$LOG" 2>&1
	printf '%d' $?
}

# A commit that went past the guard, as a history that predates a rule.
commit_unguarded() {
	git -C "$REPO" add -A -f || die 'git add'
	git -C "$REPO" -c core.hooksPath=/dev/null commit -q -m before || die 'unguarded commit'
}

# No made-up value may reach the output: a hook that prints what it found prints the secret.
quiet_about_values() {
	local value
	for value in "$NPM_VALUE" "$KEY_VALUE" "$AGE_VALUE" "$AGE_PQ_VALUE" "$INFISICAL_VALUE"; do
		if grep -aqF -- "$value" "$LOG"; then
			fail "$1: a value was printed"
			return 1
		fi
	done
}

# Refused by the guard, and by nothing else: a commit that fails for another reason proves nothing.
refused() {
	if [ "$(commit_status)" -eq 0 ]; then
		fail "refused: $1 (the commit passed)"
	elif ! grep -aq '^pre-commit: aborted\. Secrets belong' "$LOG"; then
		fail "refused: $1 (the commit failed, but not on the guard)"
		sed 's/^/        /' "$LOG" | cut -c1-120
	else
		quiet_about_values "$1" && pass "refused: $1"
	fi
}

accepted() {
	if [ "$(commit_status)" -eq 0 ]; then
		pass "accepted: $1"
	else
		fail "accepted: $1 (the commit was refused)"
		sed 's/^/        /' "$LOG"
	fi
}

# $1 = what it proves, $2 = the path, $3… = its lines (a harmless one when there is none).
refuses_file() {
	local name="$1" path="$2"
	shift 2
	[ "$#" -gt 0 ] || set -- 'nothing secret'
	new_repo
	put "$path" "$@"
	refused "$name"
}

accepts_file() {
	local name="$1" path="$2"
	shift 2
	[ "$#" -gt 0 ] || set -- 'nothing secret'
	new_repo
	put "$path" "$@"
	accepted "$name"
}

printf '\nsecret guard: refused by path\n\n'

refuses_file '.env' '.env' 'PORT=1'
refuses_file 'a .pem file' 'certs/server.pem'
refuses_file 'a file under secrets/' 'secrets/notes.txt'
refuses_file 'the master key ring, by its real name' 'master-key.json' '{}'
refuses_file 'a copy of the master key ring under a prefix' 'restore/prod-master-key.json' '{}'
refuses_file 'a master key ring spelled with an underscore' 'master_key.prod.json' '{}'
refuses_file 'an age identity file' 'keys/dumps.identity'

printf '\nsecret guard: refused by value\n\n'

refuses_file 'an npm token' 'notes.txt' "$NPM_VALUE"
refuses_file 'a master key ring under another name' 'ring.txt' '{' '  "current": 1,' '  "keys": {' "    \"1\": \"$KEY_VALUE\"" '  }' '}'
refuses_file 'a master key ring on one line' 'ring.txt' "{\"current\":2,\"keys\":{\"2\":\"$KEY_VALUE\"}}"
refuses_file 'an age secret key' 'notes.txt' "$AGE_VALUE"
refuses_file 'a post-quantum age secret key' 'notes.txt' "# restore with $AGE_PQ_VALUE"
refuses_file 'an Infisical client secret on a dotenv line' 'notes.txt' "INFISICAL_CLIENT_SECRET=$INFISICAL_VALUE"
refuses_file 'an Infisical client secret in double quotes on a dotenv line' 'notes.txt' "INFISICAL_CLIENT_SECRET=\"$INFISICAL_VALUE\""
refuses_file 'an Infisical client secret exported by a script' 'run.sh' "export INFISICAL_CLIENT_SECRET=$INFISICAL_VALUE"
refuses_file 'an Infisical client secret as a quoted literal' 'config.mts' "const INFISICAL_CLIENT_SECRET = '$INFISICAL_VALUE'"
refuses_file 'an Infisical client secret in JSON' 'config.json' "{ $(printf '"%s": "%s"' INFISICAL_CLIENT_SECRET "$INFISICAL_VALUE") }"
refuses_file 'an Infisical client secret unquoted in YAML' 'ci.yml' "  INFISICAL_CLIENT_SECRET: $INFISICAL_VALUE"

printf '\nsecret guard: a path git would quote\n\n'

refuses_file 'a value in a file with a non-ASCII name' 'note/credenzialità.txt' "$NPM_VALUE"
refuses_file 'a .pem file with a non-ASCII name' 'proprietà.pem'
refuses_file 'a value in a file with a double quote in its name' 'a"b.txt' "$NPM_VALUE"
refuses_file 'a .key file with a backslash in its name' 'a\b.key'
refuses_file 'a value in a file with a tab in its name' $'a\tb.txt' "$NPM_VALUE"
refuses_file 'a value in a file with a newline in its name' $'a\nb.txt' "$NPM_VALUE"
refuses_file 'a newline cannot make a name look vendored' $'a\nsemgrep/vendor/b.txt' "$NPM_VALUE"
refuses_file 'a value in a file whose name reads as a pathspec' ':note.txt' "$NPM_VALUE"
refuses_file 'a value in a file whose name reads as a pattern' 'a[1]*.txt' "$NPM_VALUE"
refuses_file 'a registry credential in a .yarnrc.yml under a non-ASCII folder' 'città/.yarnrc.yml' 'npmAuthToken: made-up'
refuses_file 'a registry credential in a .yarnrc.yml under a folder that reads as a stage number' '1:x/.yarnrc.yml' \
	'npmAuthToken: made-up'

printf '\nsecret guard: what would make the scan read nothing\n\n'

new_repo
ln -s elsewhere "$REPO/notes.txt"
commit_unguarded
rm "$REPO/notes.txt"
put notes.txt "$NPM_VALUE"
refused 'a value in a regular file that replaces a link'

new_repo
{
	printf '%s\n' "$NPM_VALUE"
	seq 1 200000
} > "$REPO/big.txt"
refused 'a value at the top of a large file'

new_repo
printf 'caf\xe9 %s\n' "$NPM_VALUE" > "$REPO/latin1.txt"
refused 'a value on a line with a byte that is not UTF-8'

# A NUL past the first 8000 bytes: git still shows the file as text.
new_repo
{
	seq 1 3000
	printf '\0 %s\n' "$NPM_VALUE"
} > "$REPO/late-nul.txt"
refused 'a value on a line with a NUL byte far into a file'

new_repo
git -C "$REPO" config color.diff always
put notes.txt "$NPM_VALUE"
refused 'a value while diffs are configured to be coloured'

new_repo
git -C "$REPO" config diff.external true
put notes.txt "$NPM_VALUE"
refused 'a value while an external diff program is configured'

# A git that fails one call. Run directly: git puts its own folder first on a hook's PATH.
SHIM="$FIXTURES/shim"
mkdir -p "$SHIM" || die 'the shim folder'
REAL_GIT="$(command -v git)"
cat > "$SHIM/git" <<- SHIM_END
	#!/usr/bin/env bash
	for arg in "\$@"; do
		[ "\$arg" = "\$FAIL_ON" ] && exit 128
	done
	exec "$REAL_GIT" "\$@"
SHIM_END
chmod +x "$SHIM/git" || die 'the shim'

for failing in --name-only -U0; do
	new_repo
	put notes.txt 'nothing secret'
	git -C "$REPO" add -A -f || die 'git add'
	if (cd "$REPO" && FAIL_ON="$failing" PATH="$SHIM:$PATH" bash "$HOOKS/pre-commit") > "$LOG" 2>&1; then
		fail "refused: a failing git diff $failing (the hook passed)"
	else
		pass "refused: a failing git diff $failing"
	fi
done

printf '\nsecret guard: what still passes\n\n'

accepts_file 'an ordinary file' 'notes.txt'
accepts_file 'an ordinary file with a non-ASCII name' 'città/perché.txt'
accepts_file 'a placeholder template' 'env.example' 'DATABASE_URL=postgres://qpanel_dev_app:<password>@postgres.example:5432/qpanel_dev' \
	'REDIS_PASSWORD='
accepts_file 'an Infisical client secret left empty in the template' 'env.shared.example' 'INFISICAL_CLIENT_SECRET='
accepts_file 'an Infisical client secret referred to or described' 'ci.yml' 'INFISICAL_CLIENT_SECRET: ${{ secrets.INFISICAL_CLIENT_SECRET }}' \
	'export INFISICAL_CLIENT_SECRET="$IDENTITY_PASSWORD_FILE_CONTENT"' '# set INFISICAL_CLIENT_SECRET=<the client secret of the identity>'
accepts_file 'the made-up Infisical value of the test fixtures' 'infisical.test.mts' "  INFISICAL_CLIENT_SECRET: 'made-up identity password'," \
	'  INFISICAL_CLIENT_SECRET: CREDENTIAL,'
accepts_file 'a public age recipient' 'recipients.txt' "age1$(run_of q 58)"
accepts_file 'the vendored semgrep secrets ruleset' 'semgrep/vendor/secrets.yml' "$NPM_VALUE"
accepts_file 'the vendored semgrep typescript ruleset' 'semgrep/vendor/typescript.yml' "$NPM_VALUE"
accepts_file 'the vendored semgrep refresh script' 'semgrep/vendor/refresh.sh' "$NPM_VALUE"
# S-37: only those three files, at the root. A folder skipped whole would let anything put into it carry a token past the hook.
refuses_file 'another file of the vendor folder' 'semgrep/vendor/rules.yml' "$NPM_VALUE"
refuses_file 'a file of a gitleaks folder' 'gitleaks/token.txt' "$NPM_VALUE"
refuses_file 'a file of a trufflehog folder' 'trufflehog/rules.yml' "$NPM_VALUE"
refuses_file 'a vendor folder below the root' 'src/semgrep/vendor/secrets.yml' "$NPM_VALUE"
refuses_file 'a vendored name with a suffix' 'semgrep/vendor/secrets.yml.bak' "$NPM_VALUE"
accepts_file 'JSON with a numbered key and a short value' 'data.json' '{ "1": "one", "2": "dHdv" }'
accepts_file 'a base64 digest under a named key' 'data.json' "{ \"integrity\": \"$KEY_VALUE\" }"
accepts_file 'a source file about the master key' 'src/masterKeyRing.mts' 'export const MASTER_KEY_LENGTH = 32'

new_repo
put server.pem 'old'
commit_unguarded
rm "$REPO/server.pem"
accepted 'the removal of a secret file'

printf '\n.gitignore\n\n'

new_repo
cp "$ROOT/.gitignore" "$REPO/.gitignore" || die 'the .gitignore'
for name in master-key.json backup/prod-master-key.json master_key.json dumps.identity; do
	if git -C "$REPO" check-ignore -q -- "$name"; then
		pass "ignored: $name"
	else
		fail "ignored: $name"
	fi
done

printf '\nhistory-scan reads the same rules\n\n'

# $1 = what it proves, $2 = the status wanted, $3 = the line of the one committed file.
scan() {
	local status
	new_repo
	mkdir -p "$REPO/scripts" "$REPO/.githooks" || die 'the scan tree'
	cp "$ROOT/scripts/history-scan.sh" "$REPO/scripts/" || die 'history-scan.sh'
	put notes.txt "$3"
	commit_unguarded
	# Copied after the commit: the rules are read from the file, and its own lines are not part of the history.
	cp "$ROOT/.githooks/pre-commit" "$REPO/.githooks/" || die 'the hook'
	"$REPO/scripts/history-scan.sh" > "$LOG" 2>&1
	status=$?
	if [ "$status" -eq "$2" ]; then
		pass "$1"
	else
		fail "$1 (exit $status, wanted $2)"
		sed 's/^/        /' "$LOG" | cut -c1-120
	fi
}

scan 'a clean history passes' 0 'nothing secret'
scan 'a committed master key ring is found' 1 "{\"current\":1,\"keys\":{\"1\":\"$KEY_VALUE\"}}"
scan 'a committed age secret key is found' 1 "$AGE_VALUE"
scan 'a committed Infisical client secret is found' 1 "INFISICAL_CLIENT_SECRET=$INFISICAL_VALUE"
scan 'the made-up Infisical value of a test fixture is not' 0 "  INFISICAL_CLIENT_SECRET: 'made-up identity password',"

printf '\n'
if [ "$FAILED" -eq 0 ]; then
	printf '%d cases, all green: the secret guard refuses what it says it refuses, under any file name.\n\n' "$PASSED"
	exit 0
fi

printf 'The secret guard does not behave as documented.\n\n'
exit 1
