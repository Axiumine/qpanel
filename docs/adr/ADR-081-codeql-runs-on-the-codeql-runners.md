# ADR-081 — CodeQL runs on the runners labelled `codeql`

**Status:** accepted · **Date:** 2026-12-24 · **Deciders:** owner · **Plan:** — · **Supersedes:** ADR-060 in part · **Superseded by:** [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md)

## Context

ADR-060 sent CodeQL to the org runner `app1` with `runs-on: [app1, codeql]`. On 2026-12-23 the owner had the labels `app1` and
`codeql` removed from every runner, said `codeql` must not be tied to `app1`, and had `codeql` added to the `runner1` machines.
No runner answered `[app1, codeql]` any more, so the required CodeQL check stayed queued and no pull request could be merged.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `runs-on: [codeql]` | Follows the owner's labels; the check runs again | CodeQL no longer has `app1`'s memory |
| Put `app1` back on a runner | No workflow change | Against the owner's order |
| Drop the required check | Nothing to run | Removes a gate |

## Decision

`analyze` of `codeql.yml` asks `[codeql]`. A pull request from a fork still runs it on `ubuntu-24.04`.

## Consequences

- **Easier:** which machines run CodeQL is one label.
- **Harder:** the other repositories still ask `[app1, codeql]`: each changes its `codeql.yml` before its next pull request.
- **Revisit when:** the `codeql` runners are too few or too small for the scan.

## Compliance

`grep runs-on .github/workflows/codeql.yml` names `codeql` and not `app1`.

## Notes

2026-12-24: the other seven repositories ask `[codeql]` too. A Dependabot pull request runs `analyze` on `dependabot-ci`
(ADR-079); the `runner1` machines carry both labels.
