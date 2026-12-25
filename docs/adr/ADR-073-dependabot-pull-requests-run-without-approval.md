# ADR-073 — Dependabot's pull requests run without approval

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner · **Plan:** — · **Supersedes:** the approval of Dependabot's pull requests in [ADR-051](./ADR-051-public-repositories-run-only-on-hardened-runners.md) (item 3) and [ADR-058](./ADR-058-main-changes-only-through-a-merged-pull-request.md) · **Superseded by:** where its jobs run, [ADR-079](./ADR-079-dependabot-jobs-run-on-ci-runners-outside-the-lan.md)

## Context

ADR-051 and ADR-058 held every Dependabot pull request in the environment `pr-approval` until a reviewer approved it. With
eight repositories the runs piled up unstarted (21 on 2026-12-22), and the owner does not want to start each one by hand.
Every `dependabot.yml` entry already waits before it proposes a release (`cooldown`, S-10).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Keep the approval | No code from a new release runs on a runner unread | Every Dependabot run waits for a click |
| B. No approval for Dependabot; the wait of 7 days stays | Checks run at once | A new release's code runs on a self-hosted runner unread |
| C. A wait timer on the environment instead of a reviewer | No click | The pull request has no result for days, on top of the wait before it was opened |

## Decision

Option B, in all eight repositories.

- The job `approval` of `gates.yml` runs only for a pull request from a fork.
- The wait is the `cooldown` of `dependabot.yml`: 7 days before a new release becomes a pull request (10 for a minor of an
  npm package).
- Merging is unchanged: a Dependabot pull request merges only when the owner asks (ADR-058).

## Consequences

- **Easier:** a Dependabot pull request has its checks without anyone's action.
- **Harder:** the install scripts and the toolchain of a proposed release, and a proposed Action, run on a self-hosted
  runner before anyone reads them. That runner has Docker and no network guard (ADR-061). The wait lowers the risk and does
  not remove it, and a security update does not wait at all.
- **Revisit when:** a poisoned release reaches a runner, or the runners can reach something a job must not.

## Compliance

`grep -rn 'dependabot\[bot\]' .github/workflows` finds nothing in any of the eight repositories, and every update entry of
the eight `dependabot.yml` has a `cooldown` of at least 7 days.

## Notes

Dated, newest last.
