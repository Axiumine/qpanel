# ADR-112 — Infisical is reached by OIDC only, so no program has a machine identity of its own

**Status:** accepted · **Date:** 2026-12-28 · **Deciders:** owner · **Plan:** — · **Supersedes:** [ADR-040](./ADR-040-service-secrets-may-come-from-infisical.md) in part (the Universal Auth machine identity) · **Superseded by:** —

## Context

ADR-040 lets a program take its secrets from Infisical as it boots, logging in with a Universal Auth machine identity: a
client id and a client secret kept on each machine. Those identities were never made. The release's Qodana job logs in
with its GitHub OIDC token and stores no secret (ADR-057). On 2026-12-28 the owner decided that Infisical is reached by
OIDC, with no Universal Auth identity.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Make the Universal Auth identities of ADR-040 | The programs can read Infisical as they are written | A long-lived client secret on every machine |
| B. OIDC only | No Infisical secret on any machine | OIDC needs a token issuer: a GitHub job has one, the PC and the hosts do not |
| C. Teach the programs an OIDC login | The programs could read Infisical without Universal Auth | It needs a token issuer on each machine, and none is set up |

## Decision

Option B. No Universal Auth identity is made for qPanel. The programs on the developer's PC and on a host run from their
env files, with the five `INFISICAL_*` settings empty. CI keeps its OIDC login.

## Consequences

- **Easier:** no Infisical client secret to keep or rotate.
- **Harder:** a service's secrets are set and rotated in its env files. The Universal Auth code of `qpanel-common` stays,
  unused: it is off while the five settings are empty.
- **Revisit when:** a machine gets an OIDC token issuer, or the owner wants the programs to read Infisical.

## Compliance

No env file of a machine sets `INFISICAL_CLIENT_ID` or `INFISICAL_CLIENT_SECRET`, and the Infisical project has no
Universal Auth identity.
