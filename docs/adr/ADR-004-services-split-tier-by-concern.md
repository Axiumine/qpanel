# ADR-004 — Services split by tier and concern, fixed ports

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner (blueprint pattern) · **Plan:** D4 · **Supersedes:** — · **Superseded by:** —

## Context

The blueprint splits its backend on **tier** (who calls) × **concern** (what it does): a public service for
everything before login, an authorization service per tier for the token lifecycle, a resource service per
tier for domain data, and one logout service for all tiers. qPanel has one tier, `admin`, plus the public
surface needed to set it up and log in.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| One service | One process, one env file | Login, refresh and secret reveal share one crash domain and one rate-limit budget; departs from the blueprint's auth code layout |
| Blueprint split, four services | Auth code ports file by file; the unauthenticated surface (setup, login) is a separate process from the one that decrypts secrets | Four env files and four ports |

## Decision

| Service | Port | Concern |
|---|---|---|
| `qpanel-public-authorization` | 4141 | first-run setup, login, email-change confirmation |
| `qpanel-admin-authenticated-authorization` | 4142 | refresh token lifecycle only |
| `qpanel-admin-authenticated-resource` | 4143 | every domain query and mutation, `revealSecret`, statistics |
| `qpanel-authenticated-logout` | 4144 | logout |
| `qpanel-admin` (SPA) | 3141 | the only frontend |

**authorization** means the token lifecycle only; **resource** means domain GraphQL. A new domain query or
mutation goes in `qpanel-admin-authenticated-resource`.

## Consequences

- **Easier:** the blueprint's services port with their structure; the process that can decrypt secrets is
  never the one that serves the unauthenticated login form.
- **Harder:** every shared env key (Redis, `KEYGRIP_KEK`) must be the same in four env files; the root
  `.env.shared` exists for that.
- **Revisit when:** the blueprint's note on a further deployable applies: an env-file mistake is refused at
  boot for every shared key, or an operation gets an automated caller.

## Compliance

A resolver for domain data in any service other than `qpanel-admin-authenticated-resource` is a violation.
