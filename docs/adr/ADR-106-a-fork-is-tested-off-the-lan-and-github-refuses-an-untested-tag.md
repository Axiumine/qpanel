# ADR-106 — A fork is tested on a GitHub-hosted runner, and GitHub refuses an untested version tag

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** ADR-097 and ADR-104 in part · **Superseded by:** [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md) in part (the runner labels)

## Context

[ADR-104](./ADR-104-the-full-app-test-is-required-and-enforced-at-the-tag.md) left two holes. The check `e2e` passed for a
fork's pull request without running a test, and the tag rule lived in a hook, which `git push --no-verify` or a tag made
through GitHub's API goes past. The owner asked (2026-12-27) to close both.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Test a fork on the `qpanel-e2e` runner after an approval | no hosted runner | a stranger's code with Docker on a runner of the owner's |
| Fail `e2e` for a fork | nothing of it runs | somebody has to copy the branch into the repository |
| Test a fork on `ubuntu-24.04` | runs by itself, off the LAN, as `codeql.yml` already does for a fork | one more GitHub-hosted job; four cores, so slower |
| Tags made only by a workflow | one way in | needs a GitHub App and its key as a secret, or tags that start no release run |
| A tag ruleset that requires a check on the commit | refuses every way of tagging, no secret | each commit needs the check before its tag |

## Decision

- The jobs of `e2e.yml` run on `ubuntu-24.04` for a pull request from a fork. It already waits for a maintainer's approval,
  as every run of an outside contributor does.
- A ruleset `v* tags: only on a tested commit`, with no bypass, in the parent, the four services and the web app requires the
  check `pinned` of GitHub Actions on a tagged commit. `.github/workflows/pinned.yml`, the same file in all six, makes it on
  the commit it is given, after reading the parent's `main` with the hook's own rule. `pre-push` starts it and waits.

## Consequences

- **Easier:** a fork's change to a pin, the edge or the tests is tested like any other; an untested tag is refused by GitHub.
- **Harder:** a tag pushed without the hook is refused until `pinned.yml` is started by hand; a tag waits for a short run.
- **Revisit when:** tags are made by a release workflow.

## Compliance

The ruleset is on the six repositories and `bypass_actors` is empty. A collaborator who changes `pinned.yml` on a branch, or
the ruleset, on purpose, goes past it: that is a violation of ADR-098 that nothing prevents. Dependabot still passes `e2e`
without a test (it bumps the parent's actions alone). `qpanel-common` and `qpanel-db-setup` have no such ruleset.
