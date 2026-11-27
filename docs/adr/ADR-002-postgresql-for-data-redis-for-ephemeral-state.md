# ADR-002 — PostgreSQL for the application data, Redis for ephemeral state

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D2 · **Supersedes:** — · **Superseded by:** —

## Context

The blueprint keeps its data in MongoDB and its sessions in Redis. qPanel's data is relational by nature:
clients own domains, domains hold subdomains, subdomains link to application databases, which live on
instances whose nodes sit in datacenters. Deletes must be refused or cascaded by rule (a client with domains
is archived, an instance with databases cannot go). The owner already runs PostgreSQL and Redis.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| MongoDB, as the blueprint | Blueprint code and `@axiumine/koa-utils` auth mutations reused as they are | Relations and delete rules live in application code; no foreign keys; CSFLE does not fit an app-side envelope scheme (ADR-007) |
| PostgreSQL + Redis | Foreign keys, `CHECK`s and unique constraints enforce the model; aggregates for statistics are plain SQL; a singleton `admin` row is a constraint | The blueprint's Mongo-backed code must be rewritten; `koa-utils`' auth mutations cannot be used as they are (Phase 3 maps what can) |
| PostgreSQL only (sessions in a table) | One datastore | No native TTL; session churn on the primary store; the blueprint's Redis session model would need rewriting too |

## Decision

PostgreSQL holds every piece of application data, through `pg` and Kysely (snake_case in SQL, camelCase in
TypeScript via `CamelCasePlugin`). Redis holds sessions, rate-limit counters and one-shot tokens (setup
token, email-change token), all with a TTL.

## Consequences

- **Easier:** the data model of [`docs/data-model.md`](../data-model.md) is enforced by the database; statistics
  are SQL aggregates; migrations are ordinary SQL files.
- **Harder:** two datastores to reach from every service; Redis is a cluster (ADR-005), so multi-key commands
  need hash tags.
- **Revisit when:** never for the data store; the Redis side only if sessions need to survive a full Redis loss.

## Compliance

No service writes application data to Redis without a TTL; no table stores a session or a one-shot token.
