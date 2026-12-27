# ADR-101 — On a release tag Qodana runs before mutation testing

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner · **Plan:** — · **Supersedes:** [057](./ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md), in part (Qodana runs after every gate of a tag, mutation testing among them); amends [067](./ADR-067-the-web-app-mutates-in-parts-in-ci.md) (what the `mutation` jobs of `qpanel-admin` wait for) and [096](./ADR-096-the-tests-run-once-on-the-pull-request.md) (mutation testing is no longer a step of the job that holds the gates) · **Superseded by:** —

## Context

On a `v*` tag of a package repository the gates ran, mutation testing among them, and Qodana came after them (ADR-057). Qodana
takes about 3 minutes and mutation testing about an hour or more. A Qodana finding therefore showed up only when the long run was
over, and a release that fails costs a version number, since a `v*` tag cannot be moved. Qodana reads the coverage report of the
pull request run that the tested-tree guard names (ADR-096): it needs nothing that mutation testing makes.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Keep Qodana after mutation testing | nothing to change | a Qodana finding is known about an hour or more late |
| B. Run Qodana beside mutation testing | a finding is known early | mutation testing still holds the runners after Qodana failed |
| C. Run Qodana first, and mutation testing only if it passed | a finding stops the release within minutes | a tag sets the runner up for mutation testing a second time |

## Decision

Option C (owner, 2026-12-27).

| Repository | Order of the jobs on a `v*` tag |
|---|---|
| the four services, `qpanel-common`, `qpanel-db-setup` | `gates` (tested-tree guard, semgrep, trivy, lint, types), then `qodana`, then `mutation` |
| `qpanel-admin` | `checks`, then `qodana`, then `mutation` in its parts; `gates` reads how they ended |

- In the six packages of the first row, mutation testing is a job `mutation` of its own. The steps that set the runner up are
  those of `gates`, taken by YAML alias, so each datastore keeps one text. `gates` starts no datastore on a tag.
- It fails closed. `mutation` runs on every tag and its first step fails unless `gates` and `qodana` succeeded: a job skipped by
  its `if` would not fail the run. Where the workflow reads which gates a package declares, a last step fails when the declared
  mutation run did not succeed. In `qpanel-admin` the job `gates` fails on a tag unless `qodana` succeeded.
- `release.yml` of `qpanel-common` and `qpanel-db-setup` calls `gates.yml`, so `build` and `publish` need all three jobs.
- `id-token: write` stays on the `qodana` job alone.
- A pull request and a push to `main` run what they ran, and the names of the required checks do not change.

## Consequences

- **Easier:** a Qodana finding stops a release after minutes.
- **Harder:** in the six packages a tag installs the dependencies and starts the datastores for `mutation` after `gates` installed
  them once, and a fault of the tag-only jobs shows up only at a tag.
- **Revisit when:** Qodana takes about as long as mutation testing, or comes to need something that mutation testing makes.

## Compliance

In every package `gates.yml`, the job `mutation` names `qodana` in its `needs`, and no `yarn test:mutation` step sits in `gates`
or `checks`. A violation is a tag run in which mutation testing starts before `qodana` succeeded, or one that passes with `qodana`
skipped.

## Notes

- 2026-12-27: merged before any tag ran the new order.
