# ADR-038 — Datacenters hold servers, services name their address, and a subdomain is made in one step

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

A service was a name and an optional port (ADR-012): nothing said where it ran, so nothing stopped two services from
claiming one address. The domain itself could not carry services, because a subdomain needed a label. Adding a subdomain
asked only its label, environment and notes; its services and databases came afterwards. The owner asked for servers in
each datacenter, a server and an IP or `localhost` on a service with IP and port unique per server, `@` as a subdomain
name, and every setting of a new subdomain in one step.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A server table in a datacenter; a service names a server and an address; uniqueness in the database | One place says what listens where, and the database refuses a clash | A new table and migration |
| Free text for server and address on the service | No new table | Nothing to pick from, and no reliable uniqueness |
| One-step form that calls the existing operations one after another | No new operation | A refusal half way leaves a half-made subdomain |
| One operation that takes the whole subdomain, in one transaction | All or nothing | A larger input; a refusal names a code, not the entry |

## Decision

A server table, uniqueness in the database, and one transaction.

- A server belongs to one datacenter and has a name, unique there ignoring case, and notes. A datacenter with servers and
  a server with services cannot be deleted.
- A service may name a server and a host: `localhost`, an IPv4 or an IPv6 address, kept in canonical form. A host needs a
  server. Both stay optional, so services recorded before stay valid.
- Server, host and port are unique together when all three are set; `localhost` counts as `127.0.0.1`.
- The web app asks for the IP or `localhost` when a service has both a server and a port, so that the clash can be
  checked; the services and the database accept a record without it.
- The subdomain label `@` is the domain itself, one per domain: its full name is the domain's.
- `createSubdomain` takes services, existing database users to link, and new users or databases, in one transaction. The
  web app checks beforehand what it can, since an error does not say which entry failed.
- MongoDB connection outputs leave out the port when it is 27017.

## Consequences

- **Easier:** a clash of address and port is refused where it is stored, and a subdomain arrives complete.
- **Harder:** `0.0.0.0` (or `::`) and a specific address with the same port are both accepted: the database compares
  addresses, not what they listen on. One request cannot put two new users on one new database.
- **Revisit when:** database instance nodes should point at a server, or wildcard addresses must clash.

## Compliance

The migration holds the constraints and the unique index, and its tests prove each refusal. The resource service's tests
cover that a refused `createSubdomain` leaves nothing behind. A violation looks like a service with a host and no server,
two services on one server, host and port, or a subdomain left half made.
