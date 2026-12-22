# ADR-011 — The blueprint's quality gates, in hooks and in CI

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D11 · **Supersedes:** — · **Superseded by:** [032](./ADR-032-documentation-only-changes-skip-the-slow-gates.md), for documentation-only changes, and [057](./ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md), for Qodana (a release gate in CI, not a local one)

## Context

The blueprint holds every package at 100% on four coverage metrics and a mutation score of 100, plus lint,
types, semgrep, trivy, Qodana and OpenSSF Scorecard. qPanel decrypts the agency's credentials, so an
untested branch is a risk, not a style issue. The org is on GitHub's free plan: no required checks on private
repos, so the local hooks are the only gate before `main`.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Lighter gates (coverage floor, no mutation) | Faster commits | Untested code paths in the encryption and auth code |
| The blueprint's gates, ported | Proven hooks and workflows; every line of the vault is tested | Slower pushes; mutation testing on every push |

## Decision

The blueprint's gates, ported on 2026-11-27, run twice: in each repo's `.githooks/` (`pre-commit`,
`pre-push`, `commit-msg`) and in `.github/workflows/gates.yml` on the self-hosted runners (ADR-014).

- 100% statements, branches, functions and lines; Stryker mutation score 100. Never lowered, never removed:
  a change that needs a lower threshold needs a test.
- ESLint, TypeScript strict, Prettier, semgrep and trivy (native binaries), Qodana (`jetbrains/qodana-js`
  image, the one local Docker use; `SKIP_QODANA=1` skips it), the secret guard and the commit-message check.
- Until a repo has a `package.json`, its gates run only the secret guard. From the day it lands, every gate
  it declares is mandatory.
- `./scripts/bootstrap.sh` arms the hooks after every clone.

## Consequences

- **Easier:** `main` stays green without branch protection.
- **Harder:** every change carries its tests; pushes take minutes.
- **Revisit when:** the org gets branch protection on private repos, which would let CI gate merges as well.

## Compliance

`./scripts/hooks-drift-check.sh` proves the hooks match across the eight repos; a threshold below 100 in any
config is a violation.

## Notes

- 2026-11-27 (owner): CodeQL and Scorecard workflows are ported, but every job is skipped while a repo is
  private (`if: !github.event.repository.private`), because the free plan refuses code scanning there. There
  is no Scorecard floor in `pre-push`: it would need Docker and a public repo.
- 2026-12-22: [ADR-068](./ADR-068-heavy-checks-run-at-a-release-tag.md) moves the tests out of the hooks and mutation testing to the `v*` tags.
