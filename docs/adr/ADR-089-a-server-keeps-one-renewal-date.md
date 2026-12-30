# ADR-089 — A server keeps one renewal date, and the next renewal is worked out from it

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** [ADR-116](./ADR-116-the-next-renewal-is-counted-from-the-day-of-purchase.md)

## Context

A server says how often it is renewed (`renewal_months`, [ADR-077](./ADR-077-hardware-price-and-iso-image-of-a-server.md)) but not
when. The owner asked for an optional date, picked in a calendar, handled correctly for monthly, annual and other periods. A month
has 28 to 31 days, and 29 February is in leap years only.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Store the next renewal date and move it forward when it passes | Read as it is | Something has to write it; a 31st moved through February stays a 28th |
| Store one date the server renews and compute the next one when read | Nothing to run; no drift; a past or a coming date both work | Computed on every read |

## Decision

The second. `server.renewal_date` is optional and holds the day given. `Server.nextRenewalOn` is the first day, today (UTC) or
later, that is that date or a whole number of periods after it. Each is counted from the stored date, not from the renewal before:
a month with no such day gives its last day, and the next long month gives the original day again. It is null until both the date
and the period are known.

## Consequences

- **Easier:** one value to enter, never updated by a job.
- **Harder:** sorting or filtering by next renewal in SQL needs the same rule written there.
- **Revisit when:** renewals send reminders, or a list sorts by next renewal.

## Compliance

`nextRenewal` in the resource service's `src/input/date.mts` is the one place that works it out; its tests cover month ends and
29 February.
