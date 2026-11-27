# ADR-012 — A service is a name, an optional port and notes

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D12 · **Supersedes:** — · **Superseded by:** —

## Context

A subdomain runs services (an API, a websocket server, a worker). The panel could model URLs, versions,
repositories, health checks and credentials per service, but the owner needs only to know what runs where.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Rich service model | Covers future needs | Fields nobody fills; more forms and validation |
| Name, optional port, notes | Matches today's need | A later field needs a migration |

## Decision

`service` has `id_subdomain`, `name` (unique per subdomain), `port` (`NULL` or 1–65535) and `notes`. Nothing
else for now.

## Consequences

- **Easier:** a small form and a small table.
- **Harder:** more fields mean a new migration; that is cheap and expected.
- **Revisit when:** the owner asks for URL, version or repository fields (listed in the todos), or for
  service credentials other than databases.

## Compliance

The `service` migration matches this list; a credential stored on a service row is a violation of ADR-007.

## Notes

- 2026-11-27: ADR-019 adds three optional billing columns to `service` (price, invoice frequency, payment
  terms; all or none). The decision stands: a service is still a small thing.
