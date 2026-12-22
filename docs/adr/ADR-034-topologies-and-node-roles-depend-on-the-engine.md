# ADR-034 — Topologies, node roles and engine-only fields depend on the database engine

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

`db_topology` is one enum for the four engines. The web app showed its values under one set of names, so PostgreSQL
offered a "Replica set", a MongoDB word. Node roles were offered per engine and ignored the topology, the SRV host was
offered for every engine, and the Redis Sentinel master name, which the connection outputs read from
`replica_set_name`, could not be saved. The owner asked that the topology follow the database and that every combination
be checked.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the enum; the service says which values and fields each engine takes; the web app names them per engine | No migration; one stored value can carry each engine's own word | A stored `replica_set` means different things per engine: the name must always be read with the engine |
| New enum values (`replication`, `ha_cluster`, …) | The stored value reads by itself | A migration of data, a release of three packages, and values that no engine shares |

## Decision

The first option.

| Engine | Stored topology: name shown (node roles offered) |
|---|---|
| MongoDB | `standalone`: Standalone (none) · `replica_set`: Replica set (data, arbiter, hidden, delayed) · `sharded`: Sharded cluster (mongos, config, shard, arbiter, hidden, delayed) |
| PostgreSQL | `standalone`: Standalone (none) · `replica_set`: Primary with standbys (primary, standby, proxy) · `cluster`: High-availability cluster (data, witness, proxy) |
| MySQL | `standalone`: Standalone (none) · `replica_set`: Source with replicas (source, replica, router) · `cluster`: Cluster (data, arbitrator, router) |
| Redis | `standalone`: Standalone (none) · `replica_set`: Master with replicas (master, replica) · `sentinel`: Sentinel (data, sentinel) · `cluster`: Redis Cluster (none) |

- The service refuses (`BAD_USER_INPUT`) a topology the engine lacks, a `replica_set_name` anywhere but a MongoDB
  replica set (its name) or Redis Sentinel (the master name), a `srv_host` on any engine but MongoDB, and a database
  other than `0` created or renamed on a Redis Cluster.
- Where a failover changes which node leads, no primary or replica role is offered: a saved role would soon be wrong.
- `node_role` stays free text in the database and the service. The web app offers the list above and keeps a saved value
  that the list lacks.
- Connection outputs name only the `mongos` nodes of a sharded cluster, and only the `sentinel` nodes of a Sentinel
  instance, when at least one node carries that role. An output for a single server names the first node, whatever its
  role: the admin orders the nodes.

## Consequences

- **Easier:** each engine speaks its own words, and a combination that cannot exist cannot be saved.
- **Harder:** a new topology or role is a change in the service's table, the web app's table and this record.
- **Harder:** an instance moved to Redis Cluster keeps databases saved under another index until each is renamed or
  removed: the service checks a database when it is written, not when the topology changes.
- **Revisit when:** an engine is added, or the connection outputs need to pick a node by its role.

## Compliance

The resource service's tests cover each refusal. The web app's tests cover the names and roles of every pair, what is
sent for the hidden fields, and the nodes the outputs name. A violation looks like: an engine's picker offering another
engine's word, or a field saved on an engine that does not read it.

## Notes

- 2026-12-22: [ADR-070](./ADR-070-a-connection-string-may-choose-its-nodes-by-role.md) lets a connection output choose its nodes by role; this order stays the default.
