# ADR-068 — Heavy checks run at a release tag; the git hooks stay light

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner · **Plan:** — · **Supersedes:** [011](./ADR-011-blueprint-quality-gates.md), in part (what runs in the hooks, and mutation testing on every change) · **Superseded by:** what the hooks run, [ADR-080](./ADR-080-the-git-hooks-run-only-fast-checks.md); coverage on `main` and on a tag, [ADR-096](./ADR-096-the-tests-run-once-on-the-pull-request.md)

## Context

The hooks of every repository ran the whole gate before a push: tests with coverage and mutation testing, which takes from minutes to
hours. A push failed on a loaded machine for timeouts, and the same gates ran again in CI.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| The hooks run everything, CI runs it again | Nothing unchecked leaves the machine | Every push pays twice, and fails on the machine's load |
| Hooks light; CI runs everything on every pull request | One place, on the runners | Mutation testing still holds a merge for hours |
| Hooks light; coverage on every pull request; mutation and Qodana on a `v*` tag | A push and a merge take minutes | A surviving mutant is found at the release |

## Decision

The third option (owner, 2026-12-22).

| When | What runs |
|---|---|
| `pre-commit` | secret guard, lint and format of what is staged |
| `pre-push` | semgrep, trivy, lint, types (and the exports contract of `qpanel-common`); in the root repository, that every shell file parses |
| pull request and `main`, in CI | the same, plus the tests with 100% coverage; in the root repository, the self-tests and the nginx suite |
| a `v*` tag, in CI | all of that, plus mutation testing at a score of 100 and Qodana |

No threshold changes and no suite is removed: they move. Whoever pushes runs the tests with coverage themselves first.

## Consequences

- **Easier:** a push and a merge take minutes.
- **Harder:** `main` can hold a surviving mutant until a release, and a release that finds one costs a version number, since a `v*` tag
  cannot be moved. ⚠️ A repository that pushes no `v*` tag never runs mutation testing: today the four services and the web app have none,
  so theirs does not run until one is pushed.
- **Revisit when:** mutants pile up between releases, or the services get releases of their own.

## Compliance

No hook runs `yarn test`, `test:cov` or `test:mutation`. In every `gates.yml` the mutation step or job is conditional on
`refs/tags/v`, and coverage is not. A violation looks like a threshold below 100, or a suite that neither a hook nor CI runs.
