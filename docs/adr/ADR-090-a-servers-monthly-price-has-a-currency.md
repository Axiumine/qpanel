# ADR-090 — A server's monthly price has a currency

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner; Claude for the list of currencies and the shape, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** ADR-019 and ADR-077 in part (the currency of a server's monthly price) · **Superseded by:** —

## Context

The owner asked on 2026-12-26 to set the currency of a server's monthly price, euro by default. A hosting provider does not
always bill in euro, while ADR-019 made euro the only currency and ADR-077 stored a server's price in euro cents.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. An enum column with a short list of currencies with two decimals | The database checks it; cents stay right | A new currency needs a migration |
| B. Any ISO 4217 code as text | No migration for a new currency | Currencies with no or three decimals would break the meaning of cents |

## Decision

- Option A. `server.monthly_price_currency` is a `qpanel.currency` enum: `eur`, `usd`, `gbp`, `chf`; `NOT NULL`, default `eur`.
- `monthly_price_cents` keeps its name and is in hundredths of that currency.
- Only a server's monthly price has a currency. Domains, services and every statistic stay euro (ADR-019).
- No amount is converted.

## Consequences

- **Easier:** a price is written down as the provider bills it.
- **Harder:** a future sum of server prices has to group them by currency.
- **Revisit when:** a provider bills in a currency not listed, or server prices enter the statistics.

## Compliance

The schema snapshot of `qpanel-db-setup` has the column and the enum; the tests of the resource service and of the SPA.
