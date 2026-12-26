# ADR-095 — A server's public address may have a reverse DNS name

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

A server's public addresses are two lists of `inet` (ADR-076, ADR-086). The owner wants to record, for each public address, the
reverse DNS name set for it at the hosting provider, when there is one.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A table of names keyed by server and address | Typed columns, one name per address held by a unique key; the address lists and their readers stay as they are | A list is no target for a foreign key: a trigger has to drop a name with its address |
| A JSON object on `server`, address to name | No join, no new table | Keys are free text, so two spellings of an address are two keys; nothing checks a name |
| A table of addresses in place of the lists | A name is a column of its address | Rewrites every reader of the lists, for one optional value |

## Decision

- `server_reverse_dns` holds one row per named address: `id_server`, `address` (`inet`), `name`.
- Only the public lists take names. Private and floating addresses take none.
- A name is a domain name, kept as its A-labels with no final dot. It is not unique.
- The service writes a name only for an address the server holds; a trigger of the database drops it when the address leaves its
  list.
- qPanel only records the name: it neither asks the DNS nor sets the PTR record.

## Consequences

- **Easier:** the name a provider was given is read beside its address.
- **Harder:** an edited address loses its name, which is typed again for the new one.
- **Revisit when:** floating addresses need names, or qPanel checks or sets PTR records.

## Compliance

The migration `server-reverse-dns` holds the unique key, the length of a name and the trigger, and its tests prove each; the
service's and the web app's tests cover the reading of a name and the refusal of an address that is not held.
