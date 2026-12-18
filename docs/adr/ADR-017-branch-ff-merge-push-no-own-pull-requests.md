# ADR-017 — Branch, fast-forward merge, push: no pull requests of our own

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** [ADR-058](./ADR-058-main-changes-only-through-a-merged-pull-request.md)

## Context

One person develops qPanel, with Claude. The org's free plan gives no branch protection on private repos, so a
pull request would add a step without adding a gate; the local hooks are the gate (ADR-011).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Pull request per change | A review page | No required checks on the free plan; a self-approved PR proves nothing |
| Commit on `main` | Fastest | A failed hook leaves `main` dirty mid-change |
| Branch, then fast-forward `main` locally | Work happens off `main`; `main` only moves to commits that passed the hooks | None for one developer |

## Decision

- Never commit on `main` directly. `git switch -c <type>/<slug>`, commit there, then
  `git merge --ff-only` into `main` locally, push `main`, delete the branch. In every repo.
- One logical change is N+1 commits: one per touched sub-repo, then one in the root bumping the pointers.
  Dependencies land first.
- Commit messages: `<type>(<scope>): <subject>`, types `feat|fix|chore|docs|refactor|ci`. AI-made commits
  start with 🤖. The `commit-msg` hook rejects `Co-Authored-By` trailers.
- Pull requests from Dependabot, and from outside contributors if a repo goes public, are approved by the
  owner (2026-11-27). To take one: fetch it, let the local hooks run, `git merge --ff-only`, push `main`.

## Consequences

- **Easier:** history is linear; `main` matches what the hooks passed.
- **Harder:** no review record on GitHub for our own changes.
- **Revisit when:** a second developer joins, or the org gets branch protection.

## Compliance

`git log --merges main` is empty in every repo; no open pull request is ours.
