# ADR-059 — The services stay on `@sentry/node` 10

**Status:** accepted · **Date:** 2026-12-19 · **Deciders:** owner · **Plan:** Phase 22 · **Supersedes:** — · **Superseded by:** —

## Context

Dependabot proposes `@sentry/node` 11 in the four services (public-authorization, admin-authenticated-authorization,
admin-authenticated-resource, authenticated-logout). Version 11 adds `@sentry/bundler-plugins` to the runtime tree, and that
package depends on `sentry` 0.50.0, the Sentry command-line tool, which carries the licence **FSL-1.1-Apache-2.0**: the
Functional Source License. It is source-available, not an open-source licence by the OSI definition, it forbids a use that
competes with Sentry, and it becomes Apache-2.0 two years after each release. With it come `oxc-parser` and its native
bindings for nineteen platforms, `glob`, `dotenv` and `magic-string`. Every other Sentry package of version 11 is MIT.

qPanel is AGPL-3.0-or-later, its repositories are public (ADR-044, ADR-047), and the services only report errors (ADR-028:
no tracing, no text, no user). Two technical blocks stand besides the licence: `@axiumine/qpanel-common`'s Sentry options are
shaped for version 10, and `@axiumine/koa-utils` declares a peer range that stops at 10.

The admin web (`@sentry/react` 11) is not affected: its tree holds no FSL package.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Stay on `@sentry/node` 10.x, ignore the major | MIT only; a smaller runtime tree in a credential vault; no work | Version 10 stops getting fixes some day |
| B. Accept FSL and move to 11 | Current major | A non-OSI licence in the runtime tree of every service; a `qpanel-common` release, a koa-utils release and an entry in `qodana.yaml`'s licence list first |
| C. Decide later, leave the pull requests parked | No decision | Four open pull requests and a held choice |

## Decision

Option A (owner, 2026-12-19).

- The four services stay on `@sentry/node` 10.x. The four Dependabot pull requests are closed with
  `@dependabot ignore this major version`, which Dependabot keeps in its own state.
- The licence audit of `qodana.yaml` does not list FSL-1.1-Apache-2.0, and none is added.
- The admin web stays on `@sentry/react` 11: its tree is MIT.

## Consequences

- **Easier:** no CLI and no native parser in the runtime of a service that holds credentials; one licence family.
- **Harder:** the services follow Sentry's 10.x line only; a security fix that lands on 11 alone needs this ADR reopened.
- **Revisit when:** Sentry drops the `sentry` package from the runtime tree of `@sentry/node`, or version 10 stops receiving
  fixes, or the owner accepts the licence.

## Compliance

`yarn why sentry` finds nothing in the four services. No `package.json` of a service names `@sentry/node` at 11 or more.

## Notes

Dated, newest last.

- 2026-12-22: the owner confirmed the decision for the services, and it now covers the web app too: `@sentry/react` goes back to 10. What this
  record says about the admin web staying on 11 no longer holds.
