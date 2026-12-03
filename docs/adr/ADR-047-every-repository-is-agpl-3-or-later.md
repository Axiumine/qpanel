# ADR-047 — Every repository is licensed AGPL-3.0-or-later

**Status:** accepted · **Date:** 2026-12-03 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

ADR-018 licensed `qpanel-common` and left the other repositories undecided, to be settled when they stopped being private.
`qpanel-db-setup` declared AGPL-3.0-or-later too. ADR-044 made all eight public, so six of them were public code that nobody had
the right to use: the root, the four services and the SPA. The Best Practices badge requires a FLOSS license (ADR-046).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| AGPL-3.0-or-later | One license for the whole project, the one of `qpanel-common`, `qpanel-db-setup` and `@axiumine/koa-utils` | The strongest conditions on whoever receives the code |
| GPL-3.0-or-later | The blueprint's license | A modified copy run as a service owes no source |
| MIT | Fewest conditions | Weaker than the libraries the services are built on |

## Decision

**AGPL-3.0-or-later** (owner, 2026-12-03) for all eight repositories.

## Consequences

- **Easier:** one license to state; anyone may use, change and pass on qPanel under it.
- **Harder:** whoever runs a modified qPanel for users over a network owes them the source (section 13). A contribution is accepted
  under the same license.
- **Revisit when:** another license is asked for; changing it then needs every contributor's agreement.

## Compliance

Each repository has a `LICENSE` with the unmodified text of the GNU AGPL version 3 and says AGPL-3.0-or-later in its README;
each `package.json` carries `"license": "AGPL-3.0-or-later"`, and its `qodana.yaml` keys `licenseRules` on the same identifier.
