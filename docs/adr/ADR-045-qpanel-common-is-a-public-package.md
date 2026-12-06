# ADR-045 — `qpanel-common` is the public package `@axiumine/qpanel-common`

**Status:** accepted · **Date:** 2026-12-03 · **Deciders:** owner · **Plan:** — · **Supersedes:** ADR-013 (the package's name and visibility) · **Superseded by:** —

## Context

ADR-013 published `qpanel-common` as the private `@thedoctorweb_agency/qpanel-common`, so every machine that installs it needs a
read-only npm token: the LAN proxy's uplink, each runner host, the deploy user. Since ADR-044 the source is public, so the private
package hid nothing. `@axiumine` is the scope of the owner's other public package, `@axiumine/koa-utils`, and ADR-018 had already
licensed this one AGPL-3.0-or-later, with "the package becomes public" as the condition to look at it again.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the private package | Nothing changes | A token for code that is public anyway |
| Make `@thedoctorweb_agency/qpanel-common` public | No rename in the consumers | Stays under another scope than the project and `koa-utils` |
| Publish `@axiumine/qpanel-common`, public | One scope with the project; no token; provenance on each release | Every consumer renames its imports; a new package needs one publish by hand |

## Decision

The third (owner, 2026-12-03). `publishConfig` is `{ "access": "public", "registry": "https://registry.npmjs.org/" }`. Releases
stay as ADR-027 has them: a pushed tag `v<version>`, trusted publishing, no token.

npm configures a trusted publisher only for a package that already exists. So, once, `0.11.0-rc.0` was staged by hand
(`npm stage publish`) and approved by the owner with 2FA; the owner then named `Axiumine/qpanel-common`'s `release.yml` as the
trusted publisher, and `0.11.0` is the first release by tag.

`qpanel-db-setup` stays the private `@thedoctorweb_agency/qpanel-db-setup` (ADR-022). The old private versions of `qpanel-common`
stay on npmjs and are not used.

## Consequences

- **Easier:** `qpanel-common`, the SPA and the logout service install without any npm token. A release carries a provenance statement.
- **Unchanged:** the runner hosts, the LAN proxy and the deploy user keep their read-only token, for `qpanel-db-setup`. A consumer's
  range still moves by hand, so Dependabot keeps ignoring the package.
- **Harder:** whatever the tarball holds is readable by anyone, for good: no real host name, address or secret in `src/`, the README
  or the changelog (ADR-044's rule).
- **Revisit when:** `qpanel-db-setup` is made public too; then no token is left anywhere.

## Compliance

`package.json` of `qpanel-common` names `@axiumine/qpanel-common` with `"access": "public"`, and its contract suite fails otherwise.
No `package.json` and no import of a source file names `@thedoctorweb_agency/qpanel-common`.

## Notes

- 2026-12-06: the "Revisit when" condition is met: ADR-048 makes `qpanel-db-setup` public too.
