# ADR-005 — The owner's existing PostgreSQL and Redis servers, no Docker

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D5 · **Supersedes:** — · **Superseded by:** —

## Context

The owner already runs PostgreSQL and Redis on the LAN, on hosts db1, db2 and db3 (192.0.2.201–203):

- PostgreSQL is a Patroni cluster (`postgres_cluster`, PostgreSQL 18, synchronous replication), and
  `postgres.example.internal` follows the leader through etcd and DNS. `pg_hba` lives in Patroni's DCS config.
- Redis is a cluster of three masters on port 6379, shared with other projects, with ACLs per node.

The blueprint runs its datastores in Docker for development.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Docker containers per developer machine | Isolated, disposable | A second set of servers to run; development would not see the cluster's behaviour (`CROSSSLOT`, failover) |
| The owner's servers | Development runs against the topology production will use; no container runtime on the PC | Shared servers: isolation must come from names, roles and ACLs (ADR-015) |

## Decision

Development and production use the owner's servers. Nothing runs in Docker on a developer machine or in
production, with two exceptions: CI's throwaway PostgreSQL and Redis containers (ADR-014), and the Qodana
gate's `jetbrains/qodana-js` image in the local hooks (owner, 2026-11-27; ADR-011).

- PostgreSQL: `postgres.example.internal:5432`, password auth with SCRAM verifiers, no TLS (ADR-016). Roles,
  databases and schema come from `BEs/qpanel-db-setup/sql/bootstrap.sql -v env=<env>`.
- Redis: the cluster, reached through `@axiumine/koa-utils`' client with `REDIS_IS_CLUSTER=1` and three root
  nodes. ACL users come from `BEs/qpanel-db-setup/redis/bootstrap-acl.sh <env>`, run against every node.
- Multi-key commands, transactions and Lua scripts use hash tags: `<REDIS_KEY>{<group>}:<rest>`.

## Consequences

- **Easier:** no container runtime to maintain; failover and `CROSSSLOT` show up during development.
- **Harder:** a server outage stops development; every name must carry its environment so that shared
  servers stay safe (ADR-015).
- **Revisit when:** qPanel's production moves off this LAN.

## Compliance

No `docker` call in any hook except the Qodana gate; no `docker-compose` file in any repo.

## Notes

- 2026-11-26: the names this ADR first used (`qpanel`, `qpanel_test`, `qpanel_migrator`, `qpanel_app`, Redis
  user `qpanel`) were replaced by per-environment names; see ADR-015. The old objects were dropped on
  2026-11-27.
- 2026-11-27: the servers run PostgreSQL 18 (18.7), all three nodes on the Debian 13 PGDG build since the
  same day. `qpanel-db-setup`'s CI moved from 16.16 to 18.7 with the first migrations, which use `uuidv7()`
  (new in PostgreSQL 18).
- 2026-12-28: the cluster reports 19.0. The CI images of the four services and of `qpanel-db-setup` and the
  end-to-end stack moved from 18.7 to 19.0, and `pg_dump` and `pg_restore` of the backup hosts must be 19 too.
