# ADR-082 — A database node runs on a server and listens on a list of addresses

**Status:** accepted · **Date:** 2026-12-24 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

A node of a database instance named its datacenter and a host typed by hand, with one port. The servers of a datacenter and
their addresses (ADR-038, ADR-076) were not linked to it. The owner asked for the host of a node to be chosen among the
servers of its datacenter, with an optional IP and port on the same row when they differ from the default, and several of
them.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A child table of addresses, each part optional | A constraint per column; a default follows the server | One more statement to read a page of instances |
| Copy the server's address into `host` when saving | Nothing to resolve on a read | A change of the server's address does not reach the node |
| One row of `db_instance_node` per address | No new table | A node counts twice, and a connection string names it twice |

## Decision

`db_instance_node` names its server (`id_server`, restrict) and `db_instance_node_address` holds what it listens on, in
order: an optional host and an optional port.

- A missing host is the server's address: its first private IPv4, public IPv4, private IPv6, public IPv6 or floating one.
- A missing port is the engine's, and 26379 for a Redis node with the role `sentinel`.
- Both defaults are resolved on read, by qpanel-common (`connection/defaults`), for the service and the web app alike.
- A connection string uses the first address of each node. The others are kept and shown.
- A node with no address listens on the defaults alone. A server with no address needs a host in every entry.
- A node is in its server's datacenter. The API takes `idServer` and no datacenter.
- The nodes written before keep their host and port as their first address and name no server until they are saved again.

## Consequences

- **Easier:** an address is written once, on the server.
- **Harder:** a server that a node runs on cannot be deleted. A database that runs on no server of the agency needs a server
  entry all the same.
- **Revisit when:** a connection string has to name a node by another address than its first.

## Compliance

The migration `db-instance-node-server` holds the constraints and its tests prove each refusal. The tests of qpanel-common,
of the resource service and of the web app cover the defaults. A violation looks like a node with a host typed where a
server's address would do.
