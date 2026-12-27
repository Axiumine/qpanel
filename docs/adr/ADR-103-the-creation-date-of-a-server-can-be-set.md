# ADR-103 — The creation date of a server can be set

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

`server.created_at` is when the row was written. Servers often exist long before they are entered in qPanel, and the owner asked
to set the date.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A second column beside `created_at` | Keeps when the row was entered | Two dates to show, sort and filter; a migration and two releases |
| Let `created_at` be set | No migration; list, sort and filter already use it | When the row was entered is no longer kept |

## Decision

The second. `createServer` and `updateServer` take an optional `createdOn` (`YYYY-MM-DD`, a date that exists). `created_at` moves
to that UTC day and keeps its time of day, so a form that sends the day back unchanged changes nothing. Left out or `null`, it
is not written: a new server is created now. No date is refused for being in the future.

## Consequences

- **Easier:** servers carry their real age, in the one column every list already reads.
- **Harder:** `created_at` of `server` is no longer the time of entry, unlike the other tables.
- **Revisit when:** the time of entry is needed, or a future date turns out to be a mistake worth refusing.

## Compliance

`onDay` in the resource service's `src/modules/server/resolvers.mts` is the one place that writes `server.created_at`.
