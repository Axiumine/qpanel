# ADR-007 — Envelope encryption in the application for every stored secret

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D7 · **Supersedes:** — · **Superseded by:** —

## Context

qPanel is a credential vault: database passwords for every client's instances and application users. The
blueprint encrypts PII with MongoDB CSFLE, which PostgreSQL does not have. The database is shared with
other projects (ADR-005) and travels without TLS (ADR-016), so neither the database server nor the network
may ever see a secret in clear.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `pgcrypto` | Encryption in SQL | The key travels inside SQL text: in the query log, in `pg_stat_activity`, on the wire |
| Disk or tablespace encryption | Transparent | Protects a stolen disk only; any role that can `SELECT` reads the secret |
| A vault service (HashiCorp Vault, a cloud KMS) | Key never on the app host | A second critical service to run for one admin; the owner's servers run none |
| Envelope encryption in the application | The database stores ciphertext only; keys never leave the service process; rotation by re-wrapping data keys | The master key file must be backed up; losing it loses every secret |

## Decision

Every stored password, API key or connection secret lives in the `secret` table and nowhere else, encrypted
in the application:

- AES-256-GCM per value, with a random 96-bit IV and a fresh 256-bit data key per secret.
- The data key is wrapped by the master key (KEK), read from the file at `QPANEL_MASTER_KEY_PATH`.
- The AAD binds the ciphertext to its row id and purpose, so a ciphertext copied into another row fails to
  decrypt.
- Each row stores `key_version`; a rotation CLI re-wraps every data key under a new KEK without touching the
  ciphertext.
- Never `pgcrypto`.

## Consequences

- **Easier:** a dump, a replica or a sniffed connection holds no usable secret.
- **Harder:** the master key needs its own backup, kept apart from the database backups (Phase 11). Search
  and sort on secret values are impossible, by design.
- **Revisit when:** a KMS is available to the production host.

## Compliance

`grep -ri pgcrypto` finds nothing in any repo; no column other than those of `secret` stores a credential;
the unit tests prove that a swapped ciphertext or a wrong AAD fails.
