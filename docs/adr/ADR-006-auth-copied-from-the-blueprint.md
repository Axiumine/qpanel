# ADR-006 — Authentication copied from the blueprint

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D6 · **Supersedes:** — · **Superseded by:** —

## Context

The blueprint's auth has been through several audits (its ADR-003, ADR-021, ADR-033, ADR-034 and its
token-handling report). qPanel has one admin and no other user, but it guards every credential the agency
holds, so its session model must be at least as strong.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| JWT | No session lookup | Revocation needs a blocklist; logout is not immediate |
| Third-party identity provider | Offloads login | An external dependency for one user; the vault would trust a service outside the LAN |
| The blueprint's opaque Redis sessions | Audited; immediate revocation; ported code | Redis becomes a hard dependency of every authenticated request |

## Decision

The blueprint's model, unchanged in substance:

- Opaque tokens in Redis, not JWT. The access token lives in SPA memory only and is sent as
  `Authorization: Bearer access:<uuid>`, TTL 30–90 minutes.
- The refresh token is a signed httpOnly `SameSite=Strict` cookie (Keygrip, its keys wrapped by `KEYGRIP_KEK`),
  rotated on every use with a 10-second grace window. Session cap: 1 day, 30 days with "remember me".
- No CSRF tokens: `SameSite=Strict`, Apollo `csrfPrevention` and POST-only GraphQL.
- Logout deletes the session in Redis and clears the cookie.

## Consequences

- **Easier:** the auth code ports from the blueprint; logout and "end all sessions" are a delete.
- **Harder:** a Redis outage is a login outage.
- **Revisit when:** the blueprint supersedes one of the ADRs above; check its ADR index before Phase 3.

## Compliance

No JWT library in any `package.json`; the access token never reaches `localStorage`, `sessionStorage` or a
cookie.
