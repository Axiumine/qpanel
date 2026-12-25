# ADR-080 — The git hooks run only fast checks

**Status:** accepted · **Date:** 2026-12-23 · **Deciders:** owner · **Plan:** — · **Supersedes:** what the hooks run, in [ADR-068](./ADR-068-heavy-checks-run-at-a-release-tag.md) · **Superseded by:** —

## Context

After ADR-068 the hooks ran no test, but `pre-push` still ran semgrep, trivy and `qpanel-common`'s exports contract, and
`pre-commit` linted the whole tree. CI runs the scans on every pull request anyway.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Keep them | A finding shows before the push | A push pays for checks CI repeats |
| B. Hooks run only fast checks, CI runs the rest | A commit and a push take about a minute at most | A finding shows on the pull request |

## Decision

B (owner, 2026-12-23).

| When | What runs |
|---|---|
| `pre-commit` | branch guard, secret guard, lint and format of the staged files |
| `commit-msg` | the message rules |
| `pre-push` | lint and format of the tree, types; in the root repository, that every shell file parses |
| pull request and `main`, in CI | semgrep, trivy, lint, types, the tests with 100% coverage, the exports contract of `qpanel-common`; in the root repository, the self-tests and the nginx suite |
| a `v*` tag, in CI | all of that, plus mutation testing at a score of 100 and Qodana |

No gate is removed and no threshold changes: the scans and the exports contract were added to or already in `gates.yml`.

## Consequences

- **Easier:** a commit and a push are fast, and need no semgrep or trivy on the workstation.
- **Harder:** a SAST finding or a dependency advisory shows only on the pull request.
- **Revisit when:** a check that CI has is found to be missing there.

## Compliance

No hook runs a test, semgrep or trivy. Every package repository's `gates.yml` runs both scans on a pull request. A violation is
a check that neither a hook nor CI runs.
