# ADR-117 — qPanel keeps Neo4j and Qdrant instances; a Qdrant account is an API key

**Status:** accepted · **Date:** 2026-12-31 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner asked qPanel to handle Qdrant and Neo4j instances. ADR-034 set the rules per engine and asks to be revisited when an
engine is added. Qdrant has no users: it is reached with an API key or a signed token, and it keeps collections, not databases.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Two more `db_engine` values on the existing tables; a Qdrant account stores the key's name in `username` and the key as its secret | One migration of enum values; reveal, audit and statistics unchanged | `username` means something else on Qdrant |
| A table of API keys for Qdrant | The column names read by themselves | A second secret path, its own operations and screens |

## Decision

The first option.

| Engine | Topologies (node roles offered) | Default port | Database |
|---|---|---|---|
| Neo4j | `standalone` (none) · `cluster` (primary, secondary) | 7687 | a Neo4j database, stored lower case, never `system*` |
| Qdrant | `standalone` (none) · `cluster`: Distributed cluster (none) | 6333 | a collection |

- Neither engine has `auth_database`, `host_pattern`, `replica_set_name` or `srv_host`.
- Connection outputs never write a Qdrant key's name, and no URL carries a password or a key.
- Role catalogues: Neo4j's built-in roles; `read_only`, `read_write` and `manage` for a Qdrant key. Free entries stay allowed.

## Consequences

- **Easier:** both engines use the screens, the reveal and the statistics the other engines have.
- **Harder:** every place keyed by engine must name all six: a fallback would treat a new engine as another one.
- **Harder:** `CREATE DATABASE` and role grants in the Neo4j script need the Enterprise Edition.
- **Revisit when:** Qdrant keys need their token's per-collection access stored, or an engine is added.

## Compliance

The tests of the three packages that read the engine cover both values. A violation looks like a Qdrant form that asks for a user
name, or a connection URL that carries a key.

## Notes
