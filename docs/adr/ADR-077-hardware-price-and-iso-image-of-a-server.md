# ADR-077 — A server says what it is made of, what it costs and which ISO image it runs

**Status:** accepted · **Date:** 2026-12-23 · **Deciders:** owner; Claude for the shape, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** [090](./ADR-090-a-servers-monthly-price-has-a-currency.md), the currency of a server's monthly price only

## Context

The owner asked on 2026-12-23 for optional fields of a server: CPU count, RAM in GB, any number of disks (size in GB and HDD,
SATA or NVMe), a monthly price, a renewal every 1, 2, 4, 6, 12, 24, 36 or 48 months, and an ISO image (a name and an image)
taken from a list kept in the settings.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Disks as rows of their own (`server_disk`) | The database checks each size and technology; a disk can gain a field later | A second statement to read them, a transaction to write them |
| B. Disks as a JSON column or two arrays of `server` | One statement | The database checks little, and two arrays can drift apart |

## Decision

- Option A. `server` gains `cpu_count`, `ram_gb`, `monthly_price_cents`, `renewal_months` and `id_iso_image`, all nullable.
- The price is what **a month** costs, in euro cents (EUR is the only currency, ADR-019). The renewal period is kept beside it
  and does not change its meaning. This is unlike the price of a domain or a service, which is the amount of each invoice.
- The ISO images are a table, `iso_image`: a name, unique ignoring case, and an optional picture under the rules of a
  registrar's icon. "Image" is that picture: no `.iso` file is uploaded or stored. An image a server names cannot be deleted.
- The list is a section of the SPA's Settings page.

## Consequences

- **Easier:** a server's machine and cost are read on its page.
- **Harder:** nothing sums the servers' prices: the statistics do not count them.
- **Revisit when:** the price of the servers belongs in the statistics, or a renewal needs a date and a reminder.

## Compliance

The check constraints of migration `server-hardware-and-iso-images` and the tests of `qpanel-db-setup`.
