# ADR-116 — The next renewal of a server is counted from the day it was bought

**Status:** accepted · **Date:** 2026-12-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** [ADR-089](./ADR-089-a-server-keeps-one-renewal-date.md) · **Superseded by:** —

## Context

A server asked for two days, when it was created ([ADR-103](./ADR-103-the-creation-date-of-a-server-can-be-set.md)) and a day it
renews ([ADR-089](./ADR-089-a-server-keeps-one-renewal-date.md)), and showed both that renewal date and the next renewal. The
owner asked to show the next renewal only, and to work it out from the day the server was bought and how often it renews.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A new column for the day of purchase | `created_at` keeps one meaning | A third date to enter; a migration and two releases |
| `created_at` is the day of purchase | Already settable, listed, sorted and filtered | A server with no day entered counts from the day it was added to qPanel |

## Decision

The second. The interface calls `created_at` of a server its purchase date; the API keeps `createdOn` and `createdAt`.
`Server.nextRenewalOn` is the first day, today (UTC) or later, that is a whole number of `renewal_months`, at least one, after
that day. Each is counted from the day of purchase: a month with no such day gives its last day, and the next long month gives the
original day again. It is null until `renewal_months` is known. `renewalDate` leaves the API and the form. The column
`server.renewal_date` stays, unused, so nothing entered is deleted.

## Consequences

- **Easier:** one day to enter.
- **Harder:** a contract whose renewal day is not the day of purchase cannot be written.
- **Revisit when:** such a contract appears; or a later migration drops the unused column.

## Compliance

`nextRenewal` in the resource service's `src/input/date.mts` is the one place that works it out; its tests cover the day of
purchase, month ends and 29 February.
