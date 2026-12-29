# ADR-079 — Dependabot's jobs run on CI runners outside the LAN

**Status:** accepted · **Date:** 2026-12-23 · **Deciders:** owner · **Plan:** — · **Supersedes:** where the jobs of a Dependabot pull request run, in [ADR-073](./ADR-073-dependabot-pull-requests-run-without-approval.md) · **Superseded by:** [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md)

## Context

A Dependabot pull request runs without approval (ADR-073), so the code of a new release ran on a runner that reaches the LAN and
the runner host's services (ADR-061).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. The same runners as every other job | Nothing to set up | A release nobody has read runs beside the LAN |
| B. Skip the jobs of a Dependabot pull request | Nothing of it runs | It merges unchecked |
| C. GitHub-hosted runners | Outside the LAN at no cost | Against the rule of ADR-014 |
| D. The owner's runners outside the LAN, label `dependabot-ci` | Every gate runs, and none of it reaches the LAN | One more host to keep |

## Decision

D (owner, 2026-12-23). Every job that a Dependabot pull request starts runs on `runs-on: dependabot-ci`: never skipped, never
on a GitHub-hosted runner, never on another of the owner's runners. The one exception is PR-Agent, which does not review a
Dependabot pull request. Dependabot's own update jobs stay on GitHub's runners. Every other job runs where it did, and a pull
request from a fork is looked at first, as before.

## Consequences

- **Easier:** what a new release runs in CI cannot reach the LAN.
- **Harder:** those runners have to carry every tool the gates need.
- **Revisit when:** a gate needs something that only the LAN has.

## Compliance

In every workflow that a pull request starts, each `runs-on` chooses `dependabot-ci` for `dependabot[bot]`, `pr-agent.yml`
excepted, which skips it. This replaces the `grep` of ADR-073's compliance section; the approval stays as that record says.
A violation is a job of a Dependabot pull request on any other label.
