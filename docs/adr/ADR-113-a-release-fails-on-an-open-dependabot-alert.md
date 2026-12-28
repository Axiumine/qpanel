# ADR-113 — A release fails on an open high or critical Dependabot alert

**Status:** accepted · **Date:** 2026-12-28 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner asked that every new release be checked by semgrep, trivy and the Dependabot alerts. semgrep and trivy already
run in the `gates` job of a `v*` tag. trivy reads the lock file without the development dependencies, and no job read the
alerts GitHub raises on each repository, which cover them.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. A step of the `gates` job reads the repository's open alerts with the built-in token | The release answers for the alerts themselves; no new secret | An alert with no fixed version stops a release until it is dismissed |
| B. trivy with `--include-dev-deps` | One flag | Not the alerts the owner named; an alert dismissed on GitHub would still fail |
| C. Leave the alerts to be read by a person | No change | A release can ship with an open alert |

## Decision

Option A, in the `gates.yml` of the seven package repositories. The token gets `vulnerability-alerts: read`, and
`release.yml` of the two libraries grants it to the call. On a `v*` tag one open HIGH or CRITICAL alert fails the job, the
severities trivy stops on. A pull request of the repository makes the same call and only lists the alerts, so a token that
cannot read them shows before a tag does. A fork's pull request and Dependabot's skip the step.

## Consequences

- **Easier:** a release cannot ship over a known HIGH or CRITICAL alert, development dependencies included.
- **Harder:** an alert with no fix must be dismissed on GitHub, with its reason, before the tag.
- **Revisit when:** the owner wants lower severities to stop a release too.

## Compliance

Each package repository's `gates.yml` has the step "open Dependabot alerts". A violation: the step removed, its severities
narrowed, or the permission dropped from `gates.yml` or `release.yml`.
