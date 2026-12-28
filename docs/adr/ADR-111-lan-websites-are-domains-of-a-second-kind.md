# ADR-111 — LAN websites are domains of a second kind

**Status:** accepted · **Date:** 2026-12-28 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner keeps websites that are served only on their own network (`app.example.lan`) and asked for them on the Domains page,
in a table apart from the public domains (2026-12-28). A `domain` row requires a registrar, a client, an expiry date, a price and
billing terms, none of which such a website has. It does have subdomains, services and databases, like any domain.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A: a second kind of `domain` (`kind` = `public` \| `lan`) | the tree, the detail page, subdomains, services, database links, names and uniqueness stay as they are | six columns become nullable; every reader of `domain` has to say which kind it wants |
| B: a table of its own | public rows keep `NOT NULL` | `subdomain` needs a second parent, and every query, page and statistic over the tree exists twice |
| C: a public domain with placeholder values (no code) | nothing to build | false expiry dates and prices in reminders, the export and the money totals |

## Decision

**A.** `domain.kind` is `public` (every existing row) or `lan`. Two CHECK constraints hold each kind's shape: a public domain has
every column it had to have, and a LAN website has no registrar, expiry date, price, invoice frequency, payment terms or auto
renewal. Its client is optional. The kind is chosen at creation and never changes.

The domain service keeps the two apart: `createLanDomain` and `updateLanDomain` beside the public mutations, each refusing the
other's rows, and `domains(kind:)` answering `PUBLIC` unless `LAN` is asked, so nothing that did not ask ever holds a website.

What each reader of `domain` does with a LAN website:

| Reader | LAN websites |
|---|---|
| Domains list, its search, filters and CSV export; expiry filter | left out; they have a table of their own, sorted and filtered by name and client |
| Dashboard domain count, expiry windows, money totals, revenue per registrar, top clients | left out |
| Client statistics: domains, next expiry, revenue | left out |
| Client statistics and dashboard: subdomains, services, databases, engine client counts | counted: they are real |
| Client page | listed apart, under their own heading |
| Deleting a client | refused while it holds one, as with a domain |
| Detail page and tree | the same, without registrar, expiry and billing |
| A service of one | takes no price (`BAD_USER_INPUT`, no switch in the form) |
| Expiry reminder mail | never: no date to reach |
| Database pages (the subdomains that use a database), server pages | shown like any subdomain |

A LAN website's name follows the rules of a domain's (at least two labels) and is unique across both kinds.

## Consequences

- **Easier:** everything that hangs from a domain works for a LAN website with no change.
- **Harder:** a new reader of `domain` has to decide which kinds it reads; the columns are nullable in TypeScript and GraphQL.
- **Revisit when:** a single-label name (`nas`) is wanted, a website must change kind, or LAN services must be invoiced.

## Compliance

A new query over `domain` names the kind it wants, or says why both are right. A LAN website that shows up in the public list, an
export, an expiry figure, a reminder or a money total is a bug.

## Notes
