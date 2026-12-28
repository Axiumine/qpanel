# Contributing to qPanel

qPanel is eight repositories: this root and seven submodules (see [`README.md`](./README.md#architecture)). Everything is in
English: issues, code, comments and commit messages. The [code of conduct](./CODE_OF_CONDUCT.md) applies, and
[`docs/governance.md`](./docs/governance.md) says who decides.

## Questions, bugs and ideas

Open an issue in the repository concerned, or in [this one](https://github.com/Axiumine/qpanel/issues) when you are not sure.
For a bug, say what you did, what you expected, what happened, and which commit you were on. Never paste a real credential,
connection string or client data: made-up values are enough.

⚠️ A vulnerability is not an issue: report it in private, as [`SECURITY.md`](./SECURITY.md) says.

## Proposing a change

1. Open an issue first for anything larger than a small fix, so that the direction is agreed before the work.
2. Fork the repository concerned, branch from `main`, and open a pull request against `main`.
3. A change that crosses repositories is one pull request in each, named in the issue; the root only moves its pins to them.
4. The maintainer reviews it. CI runs on the maintainer's own machines, so the workflows of an outside contributor wait for
   the maintainer's approval before they start.
5. The maintainer merges it with a merge commit once the required checks pass: bring your branch up to date with `main` when asked.

By contributing you agree that your contribution is licensed AGPL-3.0-or-later, as the repository is.

## What a change must meet

- **Coding standard:** the ESLint and Prettier configuration of the repository (`yarn lint:check`), TypeScript in strict mode
  (`yarn typecheck`). Two spaces, no semicolons, single quotes, lines of at most 129 characters; shell scripts use tabs.
- **Tests:** new behaviour and every bug fix come with automated tests in the same pull request. `yarn test:cov` must stay at
  100% of statements, branches, functions and lines: run it before you push, no hook does. CI runs it on every pull request, and
  mutation testing, at a score of 100, on a `v*` tag (do not start it by hand). Never lower a threshold or remove a gate. Code that handles outside input also gets a property test
  under `test/property/`.
- **Security:** no secret, host name or address of a private network in any file; no value that reveals a secret in a log or an
  error. The rules are in [`docs/secrets-and-auth-rules.md`](./docs/secrets-and-auth-rules.md).
- **Documentation:** update the README of the repository when behaviour, a command or a setting changes. A decision gets a
  record in [`docs/adr/`](./docs/adr/README.md).
- **Commits:** `<type>(<scope>): <subject>`, with type `feat`, `fix`, `chore`, `docs`, `refactor` or `ci`. No
  `Co-Authored-By` trailer: the `commit-msg` hook refuses it.

## Setting up

Follow [Getting started](./README.md#getting-started). `./scripts/bootstrap.sh` arms the git hooks. In a package repository: the secret guard and lint
of the staged files before a commit, then lint and types before a push; semgrep and trivy run on the pull request. In the root repository: the secret guard, and a check that every
shell script parses. Tests and coverage run on the pull request;
[`docs/ci-and-hooks.md`](./docs/ci-and-hooks.md) describes every gate. Some gates need a PostgreSQL server and a Redis
cluster of your own: say in the pull request which ones you could not run.
