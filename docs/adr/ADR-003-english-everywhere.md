# ADR-003 — English everywhere, UI included

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D3 · **Supersedes:** — · **Superseded by:** —

## Context

The owner writes in Italian, and the agency's clients are mostly Italian, so the domain carries Italian
concepts: certified email (PEC), the e-invoicing recipient code (codice SDI), the tax code (codice fiscale),
the VAT number (partita IVA). The blueprint is English-only (its ADR-013).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Italian UI, English code | The owner reads the UI in their language | Two vocabularies to keep in sync; Italian terms leak into identifiers |
| English everywhere | One vocabulary from the database column to the button label; tools, linters and search work without translation | Italian concepts need an English name and a comment |

## Decision

Everything is English: identifiers, table and column names, GraphQL fields, UI text, routes, comments,
fixtures, migrations, commit messages. An Italian domain term gets an English name plus a comment on first
use: `pec` (Italian certified email), `sdiCode` (Italian e-invoicing recipient code), `taxCode` (codice
fiscale), `vatNumber` (partita IVA). It is `registrar`, not "registar".

## Consequences

- **Easier:** names match from SQL to the SPA; no i18n layer.
- **Harder:** the owner reads an English UI.
- **Revisit when:** someone other than the owner, who does not read English, must use the panel.

## Compliance

Review: any Italian word in code, SQL, GraphQL or UI text outside a comment is a violation.
