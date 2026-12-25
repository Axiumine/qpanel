# ADR-060 — The CodeQL and approval jobs run on the `app1` org runner, a fork's pull request on a GitHub-hosted one

**Status:** accepted · **Date:** 2026-12-19 · **Deciders:** owner (the `app1` runner); Claude for the routing, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** for CodeQL [ADR-081](./ADR-081-codeql-runs-on-the-codeql-runners.md), for the approval job [ADR-082](./ADR-082-the-approval-job-runs-on-the-self-hosted-runners.md)

Amends [ADR-014](./ADR-014-ci-on-self-hosted-runners-only.md) (every job declares `[self-hosted, Linux, X64]`) and [ADR-051](./ADR-051-public-repositories-run-only-on-hardened-runners.md).

## Context

Every job of the eight repositories that is not on a GitHub-hosted image declares `runs-on: [self-hosted, Linux, X64]`, so all of them share the
runners of ADR-014 and ADR-051, which carry Docker and one job at a time. The organisation now has one more runner, `app1`, in a runner group
of the same name. It carries the labels `app1`, `android-build` and `codeql` and **none** of `self-hosted`, `Linux` and `X64`, so a job
reaches it only by naming one of them. It runs as a user that is not root, has no `sudo`, is not in the `docker` group (no Docker, Podman,
Compose, service container or job container) and has no GPU. It has `git`, `curl`, `jq`, `unzip`, `zip`, `python3`, `make`, `gcc`, `gh`, a JDK 21
and the Android SDK; Node and Yarn come from the job's own setup actions.

All eight repositories are public (ADR-044), so a job that runs the code of a pull request from a fork must never land on `app1`.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Move nothing | Nothing to change | The runners of ADR-014 stay the only ones; `app1` is unused |
| Move every job | One runner list | `gates` needs Docker (service containers, the Redis cluster, the nginx image), mutation testing (up to 720 minutes) and `qodana` needs its container: none runs on `app1` |
| Move the jobs that need none of that, and send a fork's pull request to a GitHub-hosted runner | Takes the CodeQL load off the shared runners; fork code stays off `app1` | An expression in `runs-on`; a pull request can edit it |
| Move them, and leave a fork's pull request on `app1` | Simpler `runs-on` | A stranger's code runs on `app1` |

## Decision

The third option. In all eight repositories:

- `analyze` of `codeql.yml`: `runs-on: ${{ github.event.pull_request.head.repo.fork && fromJSON('["ubuntu-24.04"]') || fromJSON('["app1","codeql"]') }}`
- `approval` of `gates.yml` (an `echo` behind the environment `pr-approval`): the same expression with `fromJSON('["app1"]')`.

A job left alone: `gates` and `qodana` of `gates.yml` (Docker, mutation testing, Qodana), `pr-agent` (a reusable workflow of the organisation's
`.github`), `analysis` of `scorecard.yml`, and `build` and `publish` of `release.yml` (already GitHub-hosted, ADR-046, ADR-052). No workflow of these
repositories triggers on `pull_request_target` or `workflow_run`. Nothing else about a job changes: not its permissions, name, needs or timeout.

## Consequences

- **Easier:** the CodeQL analysis and the approval step no longer queue behind a long gates run on the shared runners.
- **Harder:** two runner lists to keep in the documents and in the workflow headers. A job that starts to need a tool `app1` lacks (the list
  above) must go back to `[self-hosted, Linux, X64]`.
- **Not closed by the expression:** a fork's pull request runs the workflow file of the pull request, so its author can write `runs-on: [app1]`.
  What stands in the way is the approval of fork workflows (`all_external_contributors`, ADR-051 item 3), a reviewer reading the workflow
  changes, and the repository access of the runner group `app1`, an organisation setting.
- **Revisit when:** `app1` gets Docker (then `gates` can be examined), or the runner group is opened to more repositories.

## Compliance

`grep -rn 'runs-on' .github/workflows` shows `${{ github.event.pull_request.head.repo.fork && … }}` for `analyze` and `approval`, and
`[self-hosted, Linux, X64]` for `gates` and `qodana`. `gh api orgs/Axiumine/actions/runner-groups` shows the group `app1` and the repositories it serves.
