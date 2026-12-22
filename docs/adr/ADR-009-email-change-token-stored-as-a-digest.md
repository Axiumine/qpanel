# ADR-009 — Email-change tokens stored as SHA-256 digests

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D9 · **Supersedes:** — · **Superseded by:** [031](./ADR-031-sessions-follow-the-credentials.md), the stored value only; [075](./ADR-075-the-pending-email-change-is-kept-in-postgresql.md), where it is kept

## Context

Changing the admin's email sends a link with a token to the new address. The blueprint stored its reset
tokens in plaintext, so a Redis read was enough to confirm someone else's change.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Plaintext token in Redis | Simple | Anyone who can read the keyspace can confirm the change |
| SHA-256 of the token in Redis | A keyspace read yields nothing usable; the token is 32 random bytes, so a fast hash is enough | None worth noting |

## Decision

`requestEmailChange(newEmail, currentPassword)` checks the password, generates 32 random bytes, and stores
`<REDIS_KEY>email-change:<sha256(token)>` = new email with a 24-hour TTL. Mails go through SocketLabs: the
link to the new address, a notice to the old one. `confirmEmailChange(token)` hashes the token, looks it up,
updates the row, deletes the key, ends every session and writes an audit event.

## Consequences

- **Easier:** Redis contents alone cannot take over the account.
- **Harder:** a lost mail means asking again; the token cannot be shown twice.
- **Revisit when:** never expected.

## Compliance

No Redis value or key holds a raw email-change, setup or session token; a test proves the stored key is the
digest.
