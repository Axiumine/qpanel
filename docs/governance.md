# Governance

qPanel is a small project with one maintainer and a named successor. This says who decides what, how, and who carries on.

## Roles

| Role | Who | Does |
|---|---|---|
| Maintainer (owner of the project) | [`giovannimanzoni`](https://github.com/giovannimanzoni) | sets the direction, accepts or declines changes, releases, handles security and conduct reports, keeps the CI runners and the repository settings |
| Successor | [`vivi7`](https://github.com/vivi7) | takes over when the maintainer cannot or will not continue ([Continuity](#continuity)) |
| Organization owners | `giovannimanzoni` and `vivi7` | administer the `Axiumine` GitHub organization and its repositories |
| Contributor | anybody with a GitHub account | opens issues and pull requests ([`CONTRIBUTING.md`](../CONTRIBUTING.md)) |

## Tasks

- Review and merge pull requests, once the required checks pass (ADR-058).
- Triage issues, and answer security reports within the targets of [`SECURITY.md`](../SECURITY.md).
- Release the two libraries from a tag ([`packages-and-releases.md`](./packages-and-releases.md)) and the application from a tag of the root
  repository ([`ops/deploy/README.md`](../ops/deploy/README.md)).
- Keep the dependencies current and the gates in force.

## Decisions

The maintainer decides. A change larger than a small fix is agreed in an issue before the work, and a decision that shapes the software is
written as a record in [`adr/`](./adr/README.md): context, options, what was chosen and why. An accepted record is not rewritten: a later one
supersedes or amends it. Development uses AI coding agents under the maintainer's direction: their commits start with 🤖, and each record
says who decided.

## Continuity

The successor is `vivi7` (decided by the maintainer, 2026-12-28). The account is already an owner of the `Axiumine`
organization and a maintainer of the npm packages `@axiumine/qpanel-common` and `@axiumine/qpanel-db-setup`, so issues,
pull requests, repository settings and releases are open to it with nothing more to hand over. The libraries are published by
npm trusted publishing, which is tied to the repository and its workflow, not to a person. Release tags and commits are
signed with the successor's own key, added to its GitHub account.

Some of what the workflows use runs on the maintainer's own machines and accounts. If that is gone, an organization owner
replaces it, in this order:

| Depends on the maintainer | Replace it by |
|---|---|
| `runner4`, the self-hosted CI server the jobs run on | registering a runner of your own with the label `runner4`, hardened with [`ops/runner`](../ops/runner/README.md) |
| the required reviewer of the `pr-approval` environment | naming yourself, in the settings of each repository |
| the model key of the required check `pr-agent / Review` | your own key, or removing the check from the ruleset `main: merge only with green CI` |
| the Qodana licence and the Infisical server that holds its token | your own licence and token, or removing the `qodana` job and the `mutation` job's need of it from `gates.yml` |

The servers a deployment runs on, their databases and their keys belong to whoever runs that deployment, not to the project.

## Changing this

By a pull request, like any other change.
