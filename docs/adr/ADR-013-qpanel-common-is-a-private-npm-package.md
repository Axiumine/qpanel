# ADR-013 — `qpanel-common` is a private npmjs package, published by staged approval

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D13 · **Supersedes:** — · **Superseded by:** ADR-021 (who approves a release), then ADR-027 (how a release is published), then ADR-045 (the package's name and visibility)

## Context

Five repos consume `qpanel-common` (four services and the SPA). The blueprint publishes its common package
to npm (its ADR-037 and ADR-047). npm removes direct publishing with granular tokens in January 2027, and
trusted publishing (OIDC) does not support self-hosted runners. The owner forbids npm tokens on GitHub.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `file:`, `portal:`, `yarn link` or a copied build | No registry | Consumers build against whatever is on disk; CI cannot reproduce it |
| GitHub Packages | Same host as the code | Needs a token in CI, which the owner forbids |
| Private npmjs package, staged publish with 2FA approval | Versioned releases; installs work on any machine with a read-only token | A release is a deliberate step: bump, changelog, tag, stage, approve |

## Decision

- Package `@thedoctorweb_agency/qpanel-common`, private on npmjs, `publishConfig` pinned to
  `{ "access": "restricted", "registry": "https://registry.npmjs.org/" }`.
- Release: bump, changelog, tag, `yarn upload` (= `npm stage publish --registry=https://registry.npmjs.org/`),
  then the owner approves with `npm stage approve <id> --otp <code>` or on npmjs.com. Then each consumer's
  range moves.
- Yarn 4.18.1, `nodeLinker: node-modules`. Each repo commits a `.yarnrc.yml` with exactly three settings
  (`nodeLinker`, `enableScripts: false`, `enableTelemetry: false`), never a registry or a credential.
- Developer machines install through the LAN Verdaccio proxy, set machine-wide in the home Yarn config. The
  proxy's uplink holds a read-only token; the owner's publish token lives only in the owner's home npm config.
- No npm token on GitHub: no Actions secret, no Dependabot secret.

## Consequences

- **Easier:** consumers pin real versions; CI installs the same bytes.
- **Harder:** every change to `qpanel-common` is a release before a consumer can use it.
- **Revisit when:** npm adds trusted publishing for self-hosted runners.

## Compliance

No `file:`, `portal:` or `link:` range for `qpanel-common` in any `package.json`; no `npmRegistryServer` or
`npmAuthToken` in any committed `.yarnrc.yml`; Dependabot ignores the package in every consumer.
