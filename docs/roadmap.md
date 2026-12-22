# Roadmap

What the maintainer intends for qPanel until the end of 2027. It is a statement of intent, not a promise of dates.

## Intended

- First deployment straight to the production server, with no staging server (ADR-025, ADR-074). Nothing has run on a server yet.
- Keep every dependency, Node and the database clients current, without lowering a gate.
- Fix every security problem as soon as it is known, before any other work. The times in [`SECURITY.md`](../SECURITY.md) are
  the latest, not the aim.
- Keep backups proven: the restore drill each quarter, once deployed.
- Improve the back office from its use: clients, domains, services, servers, databases and their credentials.

## Not intended

- More than one admin, roles or permissions: qPanel has exactly one admin.
- Running it on the public internet, or as a hosted service for other people (ADR-020).
- Docker for development or production.
- TOTP two-factor login (refused by the owner, 2026-12-14).
- Maintenance branches for older versions: only the latest state is supported.
- Translations of the interface: it is in English.
