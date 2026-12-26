# ADR-019 — EUR only, and a price, payment terms and invoice frequency on domains and services

**Status:** accepted · **Date:** 2026-11-27 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** [090](./ADR-090-a-servers-monthly-price-has-a-currency.md), the currency of a server's monthly price only

## Context

The first schema priced a domain with `annual_fee_cents` and a `currency char(3)` that defaulted to `EUR`,
and a service had no price at all (ADR-012). The agency invoices in euro only, and it invoices more than
domains: a service on a subdomain can be billed too, and not always once a year. The panel therefore needs, for every priced item, how much each invoice is, how often it is issued
and how long the client has to pay. The IBAN is the agency's collection detail and stays on `client`.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep `currency`, add the new columns | Ready for a second currency | A column that is always `EUR`, a format check, a currency to show and to sum, for a need nobody has |
| EUR only, no currency column; the price is the amount of each invoice | One unit everywhere, sums are plain; nothing to display or convert | A second currency needs a migration and a new ADR |
| A price per year on every item, derived per invoice | One yearly number to sum | A monthly item at EUR 10 would be stored as 120, which is not what is invoiced |

## Decision

- **EUR is the only currency.** `domain.currency` and its check are dropped; every amount is an integer in
  euro cents.
- **The price is the amount of each invoice.** EUR 10 invoiced monthly is `1000` and `monthly`, which is 10 a
  month; a domain is typically EUR 15 invoiced annually, `1500` and `annual`.
- Three columns on both tables, with the same meaning:
  `price_cents integer CHECK (>= 0)`, `invoice_frequency qpanel.invoice_frequency`
  (`monthly`, `quarterly`, `semiannual`, `annual`, `one_off`) and
  `payment_terms_days integer CHECK (0..365)`.
- **A domain's price is required**, as before (`annual_fee_cents` is renamed `price_cents`, its data kept);
  its frequency defaults to `annual` and its terms to 30 days, both `NOT NULL`.
- **A service's price is optional.** Its three columns are nullable, with one check that they are all null or
  all set (`service_billing_all_or_none`): a price without a frequency, or a frequency without a price, says
  nothing a report could use.
- **Statistics:** "yearly fees" is the sum of `price_cents` times the invoices per year: `monthly` 12,
  `quarterly` 4, `semiannual` 2, `annual` 1. A `one_off` item is counted once (x1), and an item with no price
  is left out.
- The IBAN stays on `client`; no item has a payee or an IBAN of its own. Whether a price includes VAT is not
  modeled: it is the amount the owner enters.

Migration `20261127001800-billing-fields` in `qpanel-db-setup` does it; `qpanel-common`'s `Database` type
mirrors it (`InvoiceFrequency`, `INVOICE_FREQUENCIES`, `priceCents`, `invoiceFrequency`, `paymentTermsDays`).
ADR-012 stands: a service is still a small thing, with three optional billing columns added.

## Consequences

- **Easier:** revenue per client, per frequency and per year from plain integers; no currency to carry through
  the API, the SPA and the statistics.
- **Harder:** the SPA edits a service's three billing fields as a group; a second currency, discounts, VAT
  handling or a payee per item need a migration of their own, and a new ADR that supersedes this one.
- **Revisit when:** the agency invoices in a currency other than EUR, needs amounts with and without VAT, or
  needs a different IBAN per item.

## Compliance

The schema snapshot of `qpanel-db-setup` (`test/__snapshots__/schema.txt`) has no `currency` column and has
the three billing columns and the three checks; `docs/data-model.md` says the same; no GraphQL type or SPA
form has a currency field.
