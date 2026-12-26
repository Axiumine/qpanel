# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- A datacenter's page has a map of its place at the side of its details, which keeps the centre and zoom you leave it at.
- The GEO Region of a datacenter shows the flag of its country.
- A Note button on every signed-in page, with a dot when the page has a note. It opens a popup that floats, drags and resizes,
  written on squared paper, saved or closed without saving. One note per page.
- A server takes an optional renewal date, picked in a calendar. Its page shows the next renewal, worked out from that date and
  the renewal period (ADR-089).
- A server's monthly price has a currency: EUR (the default), USD, GBP or CHF.

## [0.3.0] - 2026-12-26

### Added

- Datacenter providers, kept in Settings: a name (required), and optionally a website, a user, a password, a logo and a map colour.
  The password is stored encrypted and shown only on reveal.
- Each point of the datacenter map takes its provider's colour.

### Changed

- A datacenter's provider is chosen from that list instead of typed. The names already typed become providers.
- Registrars moved from the sidebar into Settings, at `/settings/registrars`. The old `/registrars` addresses no longer work.
- A commit that only adds or edits Markdown runs no CI gate.

### Fixed

- A refused datacenter map query shows its message instead of breaking the page.

[0.3.0]: https://github.com/Axiumine/qPanel/compare/v0.2.0...v0.3.0
