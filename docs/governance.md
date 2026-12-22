# Governance

qPanel is a small project with one maintainer. This says who decides what, and how.

## Roles

| Role | Who | Does |
|---|---|---|
| Maintainer (owner of the project) | [`giovannimanzoni`](https://github.com/giovannimanzoni) | sets the direction, accepts or declines changes, releases, handles security and conduct reports, keeps the CI runners and the repository settings |
| Organization owners | two accounts of the `Axiumine` GitHub organization | administer the organization and its repositories |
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

## Changing this

By a pull request, like any other change.
