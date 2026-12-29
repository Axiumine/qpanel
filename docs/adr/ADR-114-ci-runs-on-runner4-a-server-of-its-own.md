# ADR-114 — CI runs on `runner4`, a server of its own

**Status:** accepted · **Date:** 2026-12-29 · **Deciders:** owner (the server, and that CI runs only on it); Claude for the exceptions kept, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** [ADR-079](./ADR-079-dependabot-jobs-run-on-ci-runners-outside-the-lan.md) and [ADR-081](./ADR-081-codeql-runs-on-the-codeql-runners.md); in part [ADR-014](./ADR-014-ci-on-self-hosted-runners-only.md), [ADR-083](./ADR-083-the-approval-job-runs-on-the-self-hosted-runners.md), [ADR-097](./ADR-097-the-whole-app-is-tested-end-to-end-on-the-parent-pull-request.md) and [ADR-106](./ADR-106-a-fork-is-tested-off-the-lan-and-github-refuses-an-untested-tag.md) (the runner labels), [ADR-051](./ADR-051-public-repositories-run-only-on-hardened-runners.md) (no dedicated CI machine) and [ADR-061](./ADR-061-the-runner-has-no-network-guard.md) (the network guard, for CI) · **Superseded by:** —

## Context

The jobs of the eight repositories asked for four different sets of runner labels (`[self-hosted, Linux, X64]`, `codeql`,
`dependabot-ci`, `qpanel-e2e`), on hosts that also did other work and, except the Dependabot ones, could reach the LAN
(ADR-061). The owner now has a server for CI alone, `runner4`: four runners with one job each, each runner user with a rootless
Docker of its own, no `sudo`, and no access to private addresses. On 2026-12-29 the owner ordered that the CI of qPanel run on
it only.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the labels | Nothing to change | Against the owner's order; a job can still reach the LAN from the shared hosts |
| Every job on `runner4`, with no exception | One `runs-on` value | A package could not be published (npm trusted publishing takes no self-hosted runner), Scorecard could not publish its result, and the code of a fork would reach the server with no need |
| Every job on `runner4`, except where a GitHub-hosted runner is required or already keeps a fork's code away | One label; every protection of today stays | The exceptions have to be listed |

## Decision

The third option. In all eight repositories every job declares `runs-on: runner4`, a Dependabot pull request's included, with
these exceptions, all on `ubuntu-24.04`:

- `publish` of `release.yml` (ADR-027) and its `build` (ADR-052), in `qpanel-common` and `qpanel-db-setup`;
- `analysis` of `scorecard.yml` (ADR-046), in all eight;
- for a pull request from a fork only, what already ran there: `analyze` of `codeql.yml`, `approval` of `gates.yml`, and the
  three jobs of the root's `e2e.yml` (ADR-083, ADR-106).

The reusable PR-Agent review is code review, not CI, and keeps the runners its own workflow names.

`run.sh` of the full-app test now caps the installs it runs at once by the kernel keys of the runner's user, not only by
memory: a server with many cores would otherwise start more containers than one user may.

## Consequences

- **Easier:** one label; no job of qPanel reaches the LAN, not only Dependabot's; no job shares a host with the owner's other
  projects.
- **Harder:** one server: with `runner4` down nothing is tested, and at most four jobs run at once. A mutation run on a tag
  starts one Stryker worker per thread (`stryker.config.mjs`, written for a runner that is the job's alone) while three other
  jobs may share the server: compare the mutants that timed out, where load shows first, before trusting a score.
- **Not changed:** the `gates` job of a fork's pull request runs on the owner's server after the approval, as it did on the
  earlier runners (ADR-051, ADR-073).
- **Revisit when:** `runner4` is lost or its queue gets long.

## Compliance

`grep -rn 'runs-on' .github/workflows` shows `runner4` everywhere but the jobs listed above, which show `ubuntu-24.04` or the
expression `${{ github.event.pull_request.head.repo.fork && 'ubuntu-24.04' || 'runner4' }}`.
