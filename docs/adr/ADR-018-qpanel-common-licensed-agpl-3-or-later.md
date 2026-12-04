# ADR-018 — `qpanel-common` is licensed AGPL-3.0-or-later

**Status:** accepted · **Date:** 2026-11-27 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

`@thedoctorweb_agency/qpanel-common` shipped with `"license": "UNLICENSED"` and no `LICENSE` file, as a
placeholder while the license was an open question (its `CHANGELOG.md` said so). The package is private on
npmjs (ADR-013), but the license of the code is a separate matter from who may download it. The services that
consume it already depend on `@axiumine/koa-utils`, which is AGPL-3.0-or-later. A license also has to be
decided before the first release (0.1.0), because the tarball carries it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `UNLICENSED` (all rights reserved) | Nothing to explain | A recipient of the code has no stated rights; every tool that audits licenses reports it |
| A permissive license (MIT, Apache-2.0) | Fewest conditions on a consumer | A modified copy can be run as a network service with no obligation to share the changes; unlike `@axiumine/koa-utils` |
| AGPL-3.0-or-later | The same license as `@axiumine/koa-utils`; the network clause (section 13) covers a modified copy run as a service | The strongest conditions of the three on whoever receives the code |

## Decision

`qpanel-common` is licensed **AGPL-3.0-or-later**: `package.json` carries `"license": "AGPL-3.0-or-later"`,
the repo has a `LICENSE` file with the unmodified text of the GNU Affero General Public License version 3
(npm puts it in the tarball whatever `files` says), and the README says so. The package stays private
(`"access": "restricted"`, ADR-013): the license states what a recipient of the code may do, not who may fetch it.

## Consequences

- **Easier:** a stated license that matches `@axiumine/koa-utils`; license audits stop reporting
  `UNLICENSED`; the Qodana license rule keys on `AGPL-3.0-or-later` instead of `PROPRIETARY-LICENSE`.
- **Harder:** a recipient who modifies the package and lets users interact with it over a network has to offer
  them the corresponding source (section 13). Today there is no such recipient: qPanel is run by its owner,
  on the LAN (ADR-020).
- **Not decided here:** the license of the other repos (the four services, the SPA, `qpanel-db-setup`, the
  root). They stay private and unlicensed until a decision of their own.
- **Revisit when:** the package becomes public, another party is given the code, or the owner licenses the
  other repos.

## Compliance

`package.json` `license` is `AGPL-3.0-or-later`; `LICENSE` exists and starts with "GNU AFFERO GENERAL PUBLIC
LICENSE Version 3"; the contract suite (`test/contract/exports.test.mts`) fails on either; `qodana.yaml`'s
`licenseRules` keys on the same identifier, so its license audit judges the dependencies against it.

## Notes

- 2026-12-03: the package is public, as `@axiumine/qpanel-common` (ADR-045). The licence is unchanged.
