# ADR-008 — One admin row, and a one-time setup token for first run

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D8 · **Supersedes:** — · **Superseded by:** —

## Context

qPanel has exactly one user. A first-run form ("no admin yet: create one") is convenient, but whoever reaches
the URL first would own the vault.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Seed the admin from a CLI | No web setup surface | The password passes through a shell or a file |
| First-run form only | Simple | The first visitor claims the instance |
| First-run form plus a setup token printed at boot | The password is typed only in the SPA; claiming needs access to the server's log | One more value to copy |

## Decision

- The `admin` table holds at most one row: `id smallint PRIMARY KEY CHECK (id = 1)`. No `role` field
  anywhere, no user management.
- While the table is empty, `qpanel-public-authorization` generates a 32-byte setup token at boot, stores its
  SHA-256 in Redis, and prints the token once to its own log.
- `setupAdmin(email, password, setupToken)` checks the token, inserts the row in a transaction (a second
  insert fails on the constraint), deletes the token and logs in.

## Consequences

- **Easier:** no second account can exist, even through a bug.
- **Harder:** a forgotten password is a lockout; a server-side reset CLI is in the todos.
- **Revisit when:** a second person needs access. That would be a new ADR, not a `role` column.

## Compliance

The migration carries the `CHECK`; a test proves that a second insert fails; no GraphQL field accepts a role.
