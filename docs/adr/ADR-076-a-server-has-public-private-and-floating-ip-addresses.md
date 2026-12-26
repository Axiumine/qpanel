# ADR-076 — A server has public, private and floating IP addresses

**Status:** accepted · **Date:** 2026-12-23 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** ADR-091 in part (one host per entry, for `public_ipv6`)

## Context

A server (ADR-038) had a name and notes: its addresses could only be written in the notes, or be read off a service or an
SSH endpoint. The owner asked for several IPv4 and several IPv6 addresses per server, public ones and private ones apart,
and one more list of floating addresses of either family. All of them are optional.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Five `inet[]` columns on `server` | The lists are saved and read with the server: no join, no second operation; order is kept | A rule about one entry needs a trick in a `CHECK`; an entry has no label of its own |
| A child table, a row per address | A constraint per column, room for a label | A transaction to replace a list, a join or a second query to show it |

## Decision

Five `inet[]` columns: `public_ipv4`, `public_ipv6`, `private_ipv4`, `private_ipv6` and `floating_ips`.

- Each list is empty by default and holds 32 addresses at most, in the order given.
- An entry is one host, with no netmask and no zone id. A list named after a family takes only that family;
  `floating_ips` takes both.
- The services refuse the same address twice in one list and store the canonical form.
- Nothing is unique between servers or between lists, and no range is checked: which list an address belongs to is the
  admin's to say. Servers share a public address behind a NAT, a floating address moves between them, and private ranges
  repeat between datacenters.
- A patch that names a list replaces the whole list.

## Consequences

- **Easier:** the addresses of a server are written and read in one place.
- **Harder:** nothing links these addresses to the host a service listens on or the host SSH answers on.
- **Revisit when:** an address needs a label or a netmask, or a service or an SSH endpoint should pick one of them.

## Compliance

The migration `server-ip-addresses` holds the constraints and its tests prove each refusal. The resource service's and the
web app's tests cover the reading of each list. A violation looks like an address kept in a server's notes because no list
takes it, or a list that holds a network or another family.
