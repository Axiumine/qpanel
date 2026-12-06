# ADR-048 — `qpanel-db-setup` is the public package `@axiumine/qpanel-db-setup`

**Status:** accepted · **Date:** 2026-12-06 · **Deciders:** owner (visibility: "make it public"), Claude (scope, by the precedent of ADR-045) · **Plan:** — · **Supersedes:** ADR-022 (the package's name and visibility) · **Superseded by:** —

## Context

ADR-022 published `qpanel-db-setup` as the private `@thedoctorweb_agency/qpanel-db-setup`, so a service's CI builds the real schema from
an installed package. ADR-045 made `qpanel-common` public and left this one private, with "Revisit when `qpanel-db-setup` is made public
too; then no token is left anywhere". Since ADR-044 the repository is public, so the private package hides nothing, yet it keeps a
read-only npm token on every runner host, on the deploy user and in the proxy's uplink, and it makes the Dependabot npm jobs of the three
services that depend on it fail with `dependency_not_found` (Dependabot has no npm token by design).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the private package | Nothing changes | A token for code that is public anyway; Dependabot keeps failing |
| Make `@thedoctorweb_agency/qpanel-db-setup` public | No rename in the services | Stays under another scope than the project, `koa-utils` and `qpanel-common` |
| Publish `@axiumine/qpanel-db-setup`, public | One scope with the project; no token anywhere; provenance on each release | Three services rename their dev dependency; a new package needs one publish by hand |

## Decision

The third, as ADR-045 did for `qpanel-common`. `publishConfig` is `{ "access": "public", "registry": "https://registry.npmjs.org/" }`.
Releases stay as ADR-027 has them: a pushed tag `v<version>`, trusted publishing, no token.

npm configures a trusted publisher only for a package that already exists. So, once, a `0.9.0-rc.0` is staged by hand (`yarn upload`,
`npm stage publish`) and approved by the owner with 2FA; the owner then names `Axiumine/qpanel-db-setup`'s `release.yml` as the trusted
publisher, and `0.9.0` is the first release by tag. Only then do `qpanel-public-authorization`,
`qpanel-admin-authenticated-authorization` and `qpanel-admin-authenticated-resource` move their dev dependency to
`@axiumine/qpanel-db-setup` `^0.9.0`. The old private versions stay on npmjs and are not used.

## Consequences

- **Easier:** no npm token is left anywhere: the runner hosts (`npmScopes.thedoctorweb_agency`), the deploy user's Yarn config and the
  proxy's uplink can drop theirs. Dependabot's npm jobs work in the three services. A release carries a provenance statement.
- **Harder:** whatever the tarball holds is readable by anyone, for good: no real host name, address or secret in `src/`, `sql/`,
  `redis/`, the README or the changelog (ADR-044's rule). 0.8.0 already names no host.
- **Follow-up:** `ops/deploy/preflight.sh` still requires the deploy user's Yarn config file; drop that check with the token.
- **Revisit when:** a package of the project is made private again.

## Compliance

`package.json` of `qpanel-db-setup` names `@axiumine/qpanel-db-setup` with `"access": "public"`, and its tarball contract test fails
otherwise. Once the services have moved, no `package.json`, workflow or document names `@thedoctorweb_agency/qpanel-db-setup`
(an old CHANGELOG entry or ADR may).
