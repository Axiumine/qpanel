# ADR-030 — Dumps are made by a read-only backup role

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** owner (backups must not need the migrator password); the rest Claude, under the owner's standing instruction to decide defaults · **Plan:** — (Phase 11) · **Supersedes:** [024](./ADR-024-encrypted-backups-and-a-restore-drill.md), the dump's role only · **Superseded by:** —

## Context

ADR-024 made the nightly dump as `qpanel_<env>_migrator`, the one role besides the app role that existed and could read
every table. It put on the backup host the password of a role that owns every object: whoever holds it can change or
drop the schema, and rewrite `audit_event`. A dump only needs to read. ADR-024 named a read-only role as the reason to
revisit that choice.

The database is on a cluster shared with other projects (ADR-005), and every role belongs to one environment (ADR-015).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| **A new role** `qpanel_<env>_backup`, `SELECT` granted on the schema, now and by default | Reads one database, writes nothing | One more role and password per environment; `bootstrap.sql` runs again on existing ones |
| A member of `pg_read_all_data` | One grant, nothing to keep up to date | The predefined role reads every database of the cluster, other projects' included |
| The app role | Already there | Can change rows, and cannot read Kysely's two tables |
| The migrator (ADR-024) | Already there | A role that can change the schema has its password on the backup host |

## Decision

The first.

- **Made by** `sql/bootstrap.sql` of qpanel-db-setup, for every environment: `LOGIN`, no superuser, no role or database
  creation, no replication, no row-security bypass, at most 3 connections, a member of no role.
- **May** connect to its own database, use the `qpanel` schema, and `SELECT` every table and sequence in it: those that
  exist when the script runs, and by default privileges those the migrator creates later. Nothing else: no write, no
  DDL, no temporary table, no function grant. `default_transaction_read_only` is on besides.
- **Password:** asked at the hidden prompt like the other two. `-v backup_password=…` for a run with no terminal, and
  optional there: a run that passes `migrator_password` or `app_password` is not asked for it and leaves the role
  without one. A service's CI that predates the role keeps working.
- **Used by** `ops/backup/backup.sh` alone, through `DATABASE_BACKUP_URL` in its settings file. It accepts no other
  role. The restore drill and a recovery are unchanged.
- **The migrator** is used only by `qpanel-db-setup` again. This replaces ADR-024's "The first of each pair, and the
  migrator", its `pg_dump … as qpanel_<env>_migrator` and its "Migrator role" bullet.

## Consequences

- **Easier:** a stolen backup settings file cannot change anything in the database.
- **Harder:** the password still reads every row, client data in clear and the secrets as ciphertext. An existing
  environment needs one more run of `bootstrap.sql` and one more password before its next dump. A new schema would need
  its own grants in `bootstrap.sql`, and a migration that revoked `SELECT` from the role would stop the dumps.
- **Revisit when:** the schema gains row-level security or large objects, which this role could not dump, or the
  backups become cluster-wide.

## Compliance

`qpanel-db-setup`'s CI runs `bootstrap.sql` on a throwaway PostgreSQL 18.7: the role's attributes, every refused
change, the run without `backup_password`, and a `pg_dump` as the role of a database migrated before the role existed,
with the data of every table. The root's `scripts/backup-selftest.sh` shows that `backup.sh` accepts this role's URL
and refuses the migrator's and the app's. `scripts/deploy-selftest.sh` shows that `ops/deploy/preflight.sh` refuses a
service's env file that sets `DATABASE_BACKUP_URL`, and that every unit removes it (`UnsetEnvironment=`), as for the
migrator's. A violation looks like: a migrator password on a backup host; a grant to the backup role beyond `CONNECT`,
`USAGE` and `SELECT`; a service that holds `DATABASE_BACKUP_URL`.

## Notes

- 2026-11-29 — ⚠️ **Proven by CI steps only, and not yet by a run of them.** The new SQL of `bootstrap.sql` and the CI
  steps that check it have run on no PostgreSQL: not on the owner's servers, and not on a local one, which the owner's
  rule against local datastores excludes. db-setup's first CI run with this change is the first proof.
- 2026-11-29 — The role exists on no server until `bootstrap.sql` is run there again, and the first real dump and restore
  drill have still not happened (ADR-024, notes).
- 2026-11-29 — First proof: db-setup's CI run 46233026817 (`398b252`) passed on PostgreSQL 18.7, with both bootstrap
  runs, the privilege assertions, the run without `backup_password` and the dump made as the backup role.
