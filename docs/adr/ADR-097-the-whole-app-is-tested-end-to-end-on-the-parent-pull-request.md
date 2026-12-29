# ADR-097 — The whole app is tested end to end on the parent's pull request

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** ADR-104 and ADR-106 in part; [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md) in part (the runner label)

## Context

Each service and the web app have gates of their own, each against its own datastores and, for the web app, against no
service at all. Nothing showed that the commits the parent pins work together, behind the edge the parent configures,
from a fresh install. The owner wants that shown before any tag (2026-12-26), and no test run twice for one change, as
for the other tests ([ADR-096](./ADR-096-the-tests-run-once-on-the-pull-request.md)).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A: on the parent's pull request only, when what it tests changes | one run per change, before the merge and so before the tag; needs no tag to have been made | a change is tested together only once it reaches the parent |
| B: also on every push to `main` and on tags | a second look at what was merged | the same commits tested two and three times |
| C: a workflow in each sub-repo | finds a break in the sub-repo's own pull request | needs the other repositories at some commit, which only the parent says; run eight times over |

## Decision

A (owner, 2026-12-26). `.github/workflows/e2e.yml` runs on a pull request to `main` that moves a submodule pointer or
changes `e2e/`, `nginx/`, `.nvmrc` or the workflow, and by hand only to rewrite the screenshot baselines. It runs on the
self-hosted runner labelled `qpanel-e2e`, never for a fork and never for Dependabot.

The install is built from nothing in containers that share one network namespace with no network: the parent's nginx
configuration as it is, with a certificate of the run; PostgreSQL and a Redis cluster set up by `qpanel-db-setup` as a
deploy sets them up, for the environment `prod`; keys and passwords made for the run; the four services as their systemd
units start them. Playwright drives it from its own image, and compares each screen with a baseline committed in
`e2e/snapshots/`, made on the runner. See [`e2e/README.md`](../../e2e/README.md).

This extends the CI exception to "no Docker" (ADR-005) from the datastores to nginx, Node and the browser.

## Consequences

- **Easier:** a pinned set of commits that does not work together is found before it is merged; a change of the look is
  seen as pictures.
- **Harder:** an intended change of the look needs its baselines rewritten on the runner before the parent's pull request
  is green. The check is not a required one: it does not report when no path it watches changed.
- **Revisit when:** a run becomes too slow for a pull request, or a second runner can take the label.

## Compliance

`e2e.yml` keeps its two triggers (no `push`, no tag) and its `if` on forks. A merge of a parent pull request with a red
`e2e` check is a violation.

## Notes
