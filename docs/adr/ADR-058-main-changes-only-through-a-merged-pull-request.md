# ADR-058 — `main` changes only through a merged pull request

**Status:** accepted · **Date:** 2026-12-18 · **Deciders:** owner · **Plan:** — · **Supersedes:** [ADR-017](./ADR-017-branch-ff-merge-push-no-own-pull-requests.md) · **Superseded by:** [ADR-073](./ADR-073-dependabot-pull-requests-run-without-approval.md) in part (Dependabot's approval)

## Context

ADR-017 (2026-11-25) had `main` move by a local fast-forward merge and a direct push, with no pull requests of our own, because
the repositories were private on a plan without branch protection. The eight repositories are public since ADR-044 and already
carry a `main-protection` ruleset (no deletion, no force push). The owner decided on 2026-12-18 that no one pushes to `main`
directly, in any repository of the project: `main` changes only through a merged pull request.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Keep ADR-017 | One step less | Anyone with write access, or a leaked token, can move `main` with no trace of a review step |
| B. Add the `pull_request` rule to `main-protection`, no bypass, no required approval | A direct push is refused by GitHub itself; every change has a PR with its checks | A PR per repository per change; the checks run twice (the pre-push hook on the branch, the CI on the PR) |
| C. B with required approvals or required status checks | A second gate | One developer: an approval is the author's own, a required check stops every merge while the single runner is down or queued |

## Decision

Option B, in all eight repositories.

- The ruleset `main-protection` of each repository gains the rule `pull_request`: zero required approvals, no bypass actor.
  `deletion` and `non_fast_forward` stay. A push to `main` is refused (GH013); a tag is untouched (its own ruleset).
- The flow of a change, in a worktree (the rule of the workspace): branch `<type>/<slug>`, commits (ADR-017's commit rules stay:
  `<type>(<scope>): <subject>`, a 🤖 for the commits the assistant makes, no co-author trailer), `git push -u origin <branch>` (the
  pre-push hook runs its gates on the branch), `gh pr create`, wait for the `gates` check, `gh pr merge --rebase --delete-branch`,
  then `git pull --ff-only` in the main checkout. History stays linear.
- One logical change is still N+1 changes: a pull request per touched sub-repository, dependencies first, then the root's PR that
  bumps the pointers to the heads of `main` after the merges (a rebase merge gives the commits new SHAs).
- The `approval` job of `gates.yml` (ADR-051: the owner's approval before an outsider's job reaches a runner) waits only for a pull
  request from a fork and for Dependabot's. A pull request from a branch of the repository itself is by someone with write access,
  that is, the owner or the assistant; it needs no click.
- Dependabot's pull requests are not chased (owner, 2026-12-18): they merge only when the owner asks.

## Consequences

- **Easier:** `main` cannot move by accident or by a stolen credential that only pushes; every change has a PR page and its checks.
- **Harder:** two runs of the gates per change (hook, then CI) and one more step per repository; the single runner queues them.
- **Revisit when:** a second developer joins (then required approvals), or the runner is no longer a single queue (then required
  status checks).

## Compliance

`gh api repos/Axiumine/<repo>/rulesets/<id>` lists `pull_request` among the rules of `main-protection` in all eight repositories.
`git push origin main` is rejected with GH013. `gates.yml` has no `approval` wait for a same-repository, non-Dependabot pull request.

## Notes

Dated, newest last.
- 2026-12-22: a second ruleset, `main: merge only with green CI`, requires `gates`, CodeQL and `pr-agent / Review` before a merge
  ([`ci-and-hooks.md`](../ci-and-hooks.md)). This record's "no required check" no longer holds.
- 2026-12-26: the owner requires signed commits on the default branch of every repository. GitHub cannot sign a rebase merge, so a
  pull request merges with `gh pr merge --merge --delete-branch`: the history of `main` is no longer linear.
