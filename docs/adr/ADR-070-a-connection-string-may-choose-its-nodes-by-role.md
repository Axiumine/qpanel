# ADR-070 — A connection string may choose its nodes by role

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner (every open todo, wave 2 of the delivery); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

Amends ADR-034: its order stays the default.

## Context

ADR-034 gives an output for a single server the first node, whatever its role, because the admin orders the nodes. A replica listed first,
or a witness, then makes an output that cannot write or cannot connect to data.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the order | Predictable, nothing to build | The admin reorders nodes to get a usable string |
| Always order by role | The string writes | A saved role can be out of date, and every existing output changes |
| Ask per output, the order by default | Nothing changes unless asked | One more control on the connection panel |

## Decision

The third option. The input of the connection builders takes `nodeChoice`: `first` (default) or `by_role`. `by_role` puts the node that
takes writes first (`primary` or `master`), then a `router`, `proxy` or `mongos`, then the others as listed, an unknown role keeping its
place; a `witness`, `arbiter`, `arbitrator` or `sentinel` is left out, except in a Redis Sentinel topology, where the Sentinels are what a
client asks. An instance with no node that holds data throws. The web app keeps the choice in component state; nothing is stored.

## Consequences

- **Easier:** a string that writes without reordering the nodes.
- **Harder:** after a failover a saved role is wrong, and `by_role` then names the old primary.
- **Revisit when:** roles are read from the servers instead of typed.

## Compliance

`qpanel-common`'s tests cover both choices for every engine and that the default output did not change.
