# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

One migration: two values added to `qpanel.db_engine`.

### Added

- Neo4j and Qdrant instances, with their accounts (a named API key on Qdrant), databases or collections, connection outputs and
  statistics (ADR-117).

## [0.5.1] - 2026-12-30

No migration and no unit change. `ops/deploy/` changed: update the operations checkout.

### Added

- `ops/deploy/uninstall.sh` removes the units and the releases from a host and keeps the env files, the keys and the data.

### Security

- The web app's and the services' build tooling is on `tar` 8.1.9 or later.

### Fixed

- `qpanel-db-setup`'s `sql/bootstrap.sql` keeps the password of a role that has one, when a rerun passes a password.
- A registrar icon whose file name does not match its bytes, such as a JPEG named `.png`, now saves.
- The deploy preflight refuses an `APP_DOMAIN` that is not an `http` or `https` URL: with mail set, the resource service does not
  start on one.

## [0.5.0] - 2026-12-28

### Added

- A server's page lists its system users, each with a name and an optional password, shell (`/bin/bash`, `/bin/sh`) and note
  (ADR-110).
- LAN websites (such as `app.example.lan`), added from the Domains page and listed there in a table of their own: a name, an
  optional client and notes, with subdomains, services and databases like any domain. They have no registrar, expiry or price, and
  stay out of the domain list and its export, the expiry reminders and every expiry and money figure (ADR-111).

### Changed

- Node 26.15.1, a security release, and PostgreSQL 19 in CI.

### Removed

- The account password, shell and note of an SSH user, added in 0.4.0: they are a system user's now (ADR-110). Updating a
  database refuses while an SSH user still holds one of them.

### Fixed

- The edit page of an instance no longer lets a save through before its server's missing IP address is known.

## [0.4.0] - 2026-12-27

### Added

- On an instance's page, each node's datacenter and server open their pages.
- A registrar's icon, a datacenter provider's logo and an ISO image's picture may be SVG files.
- A server's creation date can be set in its form.
- A datacenter provider's map colour can be pasted as a hex value.
- The datacenter list shows the country's flag before the GEO Region.
- An SSH user of a server takes an optional account password, shell (`/bin/bash`, `/bin/sh`) and note (ADR-109).

### Changed

- Dependencies updated: `@sentry/node`, `kysely`, `@hookform/resolvers` and the development toolchain, with the property tests
  on fast-check 5.
- Every checkbox is now a switch.
- A MongoDB connection string of an instance without TLS says `tls=false`, where it left the option out.
- On a server's page, the hardware is on one row, in a card as wide as the page, and a monthly price is no longer followed by
  "Renewal: Every month".

### Fixed

- A user of a MongoDB application database has an authentication database: the form asks for it, the list shows it and the
  connection strings use it. Before, only a management account had one.
- A datacenter provider's edit page shows the stored password.

## [0.3.0] - 2026-12-27

### Added

- Datacenter providers, kept in Settings: a name (required), and optionally a website, a user, a password, a logo and a map colour.
  The password is stored encrypted and shown only on reveal.
- Each point of the datacenter map takes its provider's colour.
- The web app shows the installed version, such as `v1.2.3`, beside the qPanel name. A deploy builds it in from the release tag.
- A datacenter's page lists the database instances that run in it.
- In the instances table, each datacenter's name opens its page.
- A datacenter's page has a map of its place at the side of its details, which keeps the centre and zoom you leave it at.
- The GEO Region of a datacenter shows the flag of its country.
- A Note button on every signed-in page, with a dot when the page has a note. It opens a popup that floats, drags and resizes,
  written on squared paper, saved or closed without saving. One note per page.
- A server takes an optional renewal date, picked in a calendar. Its page shows the next renewal, worked out from that date and
  the renewal period (ADR-089).
- A server's monthly price has a currency: EUR (the default), USD, GBP or CHF.
- A server's public IPv6 takes a prefix length, such as `2001:db8::/64` (ADR-091).
- GPU models are kept in Settings; a server takes several of them, with how many of each (ADR-092).
- A server is edited from its own page too.
- The servers table of a datacenter shows the ISO image, the CPUs, the RAM and the disks.
- Every column of every table sorts and filters (ADR-093).
- Icons on the server page's hardware and address lists.
- Each public IP address of a server takes an optional reverse DNS name, shown after the address (ADR-095). qPanel records it; it
  does not set the PTR record.
- A server's disks can be in RAID groups, hardware or software, at RAID 0, 1, 5, 6, 10, 50 or 60, several per server.

### Changed

- A datacenter's provider is chosen from that list instead of typed. The names already typed become providers.
- Registrars moved from the sidebar into Settings, at `/settings/registrars`. The old `/registrars` addresses no longer work.
- A commit that only adds or edits Markdown runs no CI gate.
- A datacenter's page names its GEO Region without its coordinates.

### Fixed

- A refused datacenter map query shows its message instead of breaking the page.
- The browser console no longer warns of an unrecognised `interest-cohort` feature: nginx does not send it in `Permissions-Policy`.
- A press on a marker of a map that is partly out of view opens its popup instead of scrolling the page, and an open popup
  stays when the page draws the markers again.
- The emergency steps of the deploy's rollback name the four units, so stopped and failed ones are restarted too; a failed
  rollback names them in its message.

[0.3.0]: https://github.com/Axiumine/qPanel/compare/v0.2.0...v0.3.0
[0.4.0]: https://github.com/Axiumine/qPanel/compare/v0.3.0...v0.4.0
[0.5.0]: https://github.com/Axiumine/qPanel/compare/v0.4.0...v0.5.0
[0.5.1]: https://github.com/Axiumine/qPanel/compare/v0.5.0...v0.5.1
