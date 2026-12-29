# ADR-083 — The approval job runs on the self-hosted runners

**Status:** accepted · **Date:** 2026-12-24 · **Deciders:** owner · **Plan:** — · **Supersedes:** where the approval job runs, in [ADR-060](./ADR-060-cheap-ci-jobs-run-on-the-app1-org-runner.md) · **Superseded by:** [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md) in part (the runner labels)

## Context

ADR-060 sent the job `approval` of `gates.yml` to the label `app1`, and the owner took that label off the runners. No runner
answered it, so the job would stay queued.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. A label of its own | A pool apart from the gates | A label to keep on some runner for an `echo` |
| B. `[self-hosted, Linux, X64]`, as the other jobs | Any of the runners takes it | It queues behind the gates |

## Decision

B (owner, 2026-12-24). `approval` runs on `[self-hosted, Linux, X64]` in all eight repositories. A pull request from a fork
still runs it on `ubuntu-24.04`, and the fork check comes first in the expression. CodeQL is not part of this record (ADR-081).

## Consequences

- **Easier:** no label to keep for one `echo`.
- **Harder:** the job waits while the self-hosted runners are busy.
- **Revisit when:** that wait holds up the approval of a fork's pull request.

## Compliance

No workflow names `app1` as a runner label. A violation is an `approval` job on any other label, or a fork's pull request on a
self-hosted runner.
