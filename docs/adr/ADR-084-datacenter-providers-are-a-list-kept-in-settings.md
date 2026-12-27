# ADR-084 — Datacenter providers are a list kept in Settings

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** ADR-103 in part (its "no SVG")

## Context

A datacenter's `provider` was free text, so the same company could be written several ways, and there was nowhere to keep the
account the agency has with it. The owner asked for providers kept in Settings, each with a name, a website, a user name and a
password, only the name mandatory, and for a datacenter's provider to be one of them. The owner then asked for a logo upload for
each provider, and for a colour, chosen with a colour picker, that paints its datacenters' points on the map.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the free text and add an account table beside it, matched by name | No change to `datacenter` | The match breaks on a typo or a rename |
| A `datacenter_provider` table that `datacenter` references by foreign key | One spelling, one account, a delete that cannot orphan a datacenter | A migration that turns the texts into rows; every reader of `provider` changes |

## Decision

The second.

- `datacenter_provider`: `name` (`citext`, unique), and optionally `website_url` (`http` or `https`, the rule of a
  registrar's), `username` and `id_secret`. The password is a `secret` row (purpose `datacenter_provider.password`, ADR-007),
  never answered by a query and shown only by `revealSecret`; it is deleted with its provider.
- `datacenter.provider` gives way to `id_datacenter_provider`, optional as the text was. A provider a datacenter names cannot
  be deleted (restrict).
- The migration `datacenter-providers` makes a provider of every text a datacenter had (blanks trimmed, spellings that differ
  only in case as one), so nothing is lost.
- A provider has an optional **logo**, stored as a registrar's icon is (`logo_mime`, `logo_bytes`: PNG, JPEG or WebP of at
  most 128 KB, no SVG; the web app cuts one that is not square) and shown beside its name, and an optional **colour**
  (`color`, `#rrggbb` in lower case, checked by the table).
- On the map a datacenter's point takes its provider's colour; with no provider or no colour it keeps the map's own.
  Datacenters on the very same coordinates hide one another, so each of their points shows every colour of that spot in equal
  slices, a datacenter with no colour counting as the map's own.
- The web app keeps the list at `/settings/datacenter-providers`; the datacenter form offers it as a select, with no free text.

## Consequences

- **Easier:** one place for a provider's site and account; lists and the map name a provider one way.
- **Harder:** a datacenter's provider has to be added in Settings before it can be chosen. Reverting the migration keeps the
  names and loses the websites, user names and passwords.
- **Revisit when:** a provider needs more than one account, or services other than datacenters name a provider.

## Compliance

`datacenter` has no text column for a provider. No GraphQL type answers a provider's password.

## Notes

- 2026-12-26: `qpanel-common` 0.24.0 and `qpanel-db-setup` 0.18.0 carry the purpose, the types and the migration
  `datacenter-providers`; 0.25.0 and 0.19.1 the logo and the colour (`datacenter-provider-logo-color`; 0.19.0 was never published).
