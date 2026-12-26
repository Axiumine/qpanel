# ADR-091 — A server's public IPv6 may carry a prefix length

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** ADR-076 in part (one host per entry, for `public_ipv6`) · **Superseded by:** —

## Context

ADR-076 made every entry of a server's address lists one host. A hosting provider gives a server a whole IPv6 network, written
as `2001:db8:c015:3025::/64`, and the owner wants to record it as given.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A prefix length in `public_ipv6` alone | What was asked; no new column | One list takes what the others refuse |
| A prefix length in every list | One rule | Nobody asked; an IPv4 or private entry with a netmask is usually a mistake |
| A column of its own for networks | Hosts and networks stay apart | One more list to fill, for one value per server |

## Decision

- An entry of `public_ipv6` is an address, or an address with a prefix length from 1 to 128; a /128 is the address alone.
- The other lists keep one host per entry.
- A network is not a server's default address: `defaultServerAddress` (qpanel-common) passes over it, as nothing connects to
  a prefix.

## Consequences

- **Easier:** the network a provider gave is written where the addresses are.
- **Harder:** a server with only a prefix has no default address, so a database node on it needs a host of its own.
- **Revisit when:** another list needs a prefix, or the host within the network has to be derived from it.

## Compliance

The migration `server-public-ipv6-prefix` holds the constraint and its tests prove each refusal; the service's and the web app's
tests cover the reading of an entry. A violation looks like a connection string whose host ends in `/64`.
