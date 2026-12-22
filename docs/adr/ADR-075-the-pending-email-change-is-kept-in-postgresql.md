# ADR-075 — The pending email change is kept in PostgreSQL

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner ("fix now security problems"); Claude for the design, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** where [ADR-009](./ADR-009-email-change-token-stored-as-a-digest.md) and [ADR-031](./ADR-031-sessions-follow-the-credentials.md) keep a pending email change · **Superseded by:** —

## Context

A pending email change was a Redis record that nothing signed. Whoever could write to Redis could invent one, or alter one,
then open the public confirmation link, move the admin's address and lock the admin out of the login. ADR-050 and ADR-053 seal
or sign sessions, not this record. The constraints: the resource service must stay unable to sign a session, the public service
must not get the master key, and no service gets a key it does not need.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. A MAC or signature over the Redis record | No migration | A new key in two services; a writer can still delete a record, or put back a spent one until it expires |
| B. The pending change in PostgreSQL | A Redis writer has no part in it; no new key | A migration, and a table that both services write |

## Decision

Option B.

- Table `qpanel.email_change`: at most one row (the primary key is the admin's id, a foreign key with cascade). It holds the
  SHA-256 of the token, the old and the new address, the `password_changed_at` and `updated_at` of the `admin` row at the
  request, and the expiry, set by the database's clock (24 hours).
- The resource service writes it. A new request replaces the one before, so only the newest link works (before, every link stayed
  valid until the row changed).
- The public service reads and locks the pending row, checks it, locks the `admin` row, updates it and writes the audit event in
  one transaction. Lock order: the pending row, then `admin`.
- The used row is **not** deleted in that transaction. It is deleted, by digest, after every session has ended: if ending them
  fails, opening the same link again finishes the change (ADR-031).

## Consequences

- **Easier:** Redis contents, read or written, cannot move the address. One table to look at for what is pending.
- **Harder:** the migration (`qpanel-db-setup` 0.13.0) runs before the services that use it. Links pending at the upgrade stop
  working.
- **Revisit when:** there is more than one admin.

## Compliance

`qpanel-db-setup`'s schema tests cover every rule of the table. A test of the public service writes a record of the old shape to
Redis and shows that its link is refused.
