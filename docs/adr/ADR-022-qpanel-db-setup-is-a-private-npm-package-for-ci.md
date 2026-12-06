# ADR-022 — `qpanel-db-setup` is a private npm package, so CI builds the real schema

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** Claude, under the owner's standing instruction to decide defaults · **Plan:** D13, D14 · **Supersedes:** — · **Superseded by:** ADR-048 (the package's name and visibility)

## Context

The services' integration tests need the `qpanel` schema in a throwaway PostgreSQL 18.7 container in CI. The schema
is `sql/bootstrap.sql` plus the migrations of `qpanel-db-setup`, a private repo. A CI job checks out one repo only, and
the runners hold no GitHub credential for another repo; they do hold a read-only npm token for the `@thedoctorweb_agency`
scope (ADR-013, ADR-014). Phase 3 therefore faked the schema in two different ways: the refresh service rebuilds two
tables by hand (`ci/schema.sql`), and public-authorization runs unit tests only in CI, with a separate Stryker config
that leaves out the datastore-bound files. Phase 6 adds a dozen tables, which no hand copy will keep up with, and the
two workarounds already weaken CI compared to the local hooks.

## Options considered

1. **Hand copies of the schema in each service.** Already drifting risk with two tables; unworkable with twenty.
2. **A GitHub deploy key or token on each runner** to clone `qpanel-db-setup`. One more credential per runner host, made
   and rotated by the owner, for one repo.
3. **Unit tests only in CI.** CI stops proving what the local gates prove.
4. **Publish `qpanel-db-setup` as a private package** `@thedoctorweb_agency/qpanel-db-setup`, released like
   `qpanel-common` (staged, approved by the release bot of ADR-021). The runners already fetch that scope.

## Decision

Option 4. The package ships compiled JavaScript (Node does not strip types under `node_modules`), `sql/bootstrap.sql`
and a `qpanel-db-setup` bin with the migration commands. A service lists it as a dev dependency; its `gates.yml` runs
`bootstrap.sql` with throwaway passwords as the container's superuser, then `migrate up` as the test migrator, then the
full integration suite, coverage and mutation, as the local hooks do. Licence `AGPL-3.0-or-later`, as `qpanel-common`
(ADR-018). The hand-copied `ci/schema.sql` and the unit-only CI mutation config go once a service uses the package.

## Consequences

- CI builds the schema from the same files production does, so a migration that breaks a service fails that service's CI.
- A schema change reaches a service's CI only after a release of the package and a range bump, like `qpanel-common`.
- One more package to release; with the release bot this costs no owner step.
- `qpanel-db-setup` stays the only place that runs DDL, and the services still connect as the app role only.
