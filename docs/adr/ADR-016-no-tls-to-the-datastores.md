# ADR-016 — No TLS between the services and the datastores

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

PostgreSQL and Redis run on the owner's LAN without TLS. Turning it on means certificates on three hosts for
two engines, and Patroni and the Redis cluster bus to reconfigure.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| TLS to PostgreSQL and Redis | Nothing readable on the wire | Certificates and rotation on every node; cluster reconfiguration |
| No TLS, on a trusted LAN | Nothing to run | Anyone on the LAN can read the traffic |

## Decision

No TLS: `sslmode=disable` in every PostgreSQL URL, and no `REDIS_TLS`. The risk is accepted because:

- PostgreSQL authenticates with SCRAM (the passwords are stored as SCRAM verifiers, so a `md5` line in
  `pg_hba` still runs SCRAM), and no password crosses the wire.
- Every stored credential is ciphertext before it reaches the database (ADR-007), so the wire carries no
  secret in clear.
- Session tokens are stored in Redis as digests, as in the blueprint, so a sniffed key is not a token.

What does cross the wire in clear: client data (names, addresses, emails, VAT numbers), domain data, and the
Redis ACL password at `AUTH`. A host on the LAN that can sniff traffic could take that Redis password and
read or delete qPanel's Redis keys (sessions, counters), within that user's `<user>:*` limit.

## Consequences

- **Easier:** no certificates to run.
- **Harder:** the LAN is part of the trust boundary.
- **Revisit when:** any datastore or service leaves this LAN (for example production on another network or
  across datacenters), or the LAN admits hosts the owner does not control. Then TLS is required, not optional.

## Compliance

Every `DATABASE_*URL` ends with `sslmode=disable` today; when this ADR is superseded, they must say
`verify-full`.

## Notes

- 2026-11-27: ADR-020 makes the LAN-only condition a rule for the services and the edge too, so the revisit
  condition above has not occurred.
- 2026-12-14: the impact above is understated: a host with the Redis password can also **write** a key, and a session written by hand
  would have been taken for the admin's. ADR-050 seals every session with a key that is not in Redis. This ADR's decision (no TLS) stands.
