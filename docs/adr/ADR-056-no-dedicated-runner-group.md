# ADR-056 — No dedicated runner group: public repositories' jobs run on the Default group

**Status:** accepted · **Date:** 2026-12-17 · **Deciders:** owner · **Plan:** Phase 19 · **Supersedes:** [ADR-051](./ADR-051-public-repositories-run-only-on-hardened-runners.md) in part (item 2, the runner group) · **Superseded by:** —

## Context

ADR-051 item 2 asked for a runner group `public-ci` holding only the hardened runners, with `Default` closed to public
repositories, so that a `runs-on` edited in a pull request could not reach a runner that is not hardened. The owner decided on
2026-12-17 that there is to be no special runner group.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| The group `public-ci`, `Default` closed to public repositories (ADR-051) | A pull request cannot pick an unhardened runner | The owner does not want a special group |
| Close `Default` to public repositories without a new group | No group to keep | Every qPanel repository is public: they would have no runner |
| Keep `Default` as it is | Nothing to set up | A job can name any runner of the organisation |

## Decision

No runner group is created and `Default` keeps serving public repositories. The rest of ADR-051 stands: the runners are
hardened in place, and a pull request from outside the team waits for an Axiumine developer.

## Consequences

- **Easier:** no organisation setting to change and no group to keep in step.
- **Harder:** an organisation runner that is not hardened stays within reach of a public repository's `runs-on`. What stands
  between a stranger and it is the approval of fork pull requests (`all_external_contributors`) and of the `pr-approval`
  environment: whoever approves must read the workflow changes. Hardening each runner with `ops/runner/install.sh` closes it.

## Compliance

`gh api orgs/Axiumine/actions/runner-groups` shows the group `Default` alone.
