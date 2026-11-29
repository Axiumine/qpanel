# ADR-024 — Encrypted database dumps, a separate master-key backup, and a restore drill

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** — (Phase 11) · **Supersedes:** — · **Superseded by:** [030](./ADR-030-dumps-are-made-by-a-read-only-backup-role.md), the dump's role only

## Context

qPanel's data is in one PostgreSQL database per environment (ADR-002, ADR-015) on a cluster shared with other projects
(ADR-005). Patroni's replicas survive a lost node, not a deleted row or a dropped database. Every stored secret is
encrypted under a master key that exists as one file on the service host (ADR-007): without it the database's secrets
are gone, and with it and a copy of the database they are all readable. ADR-007 left the backup of both to Phase 11,
kept apart. A dump also holds the client data in clear, and the datastores travel without TLS on the LAN (ADR-016,
ADR-020).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| **Copy.** `pg_dump --format=custom`, every night | One database, one environment; readable by any later PostgreSQL; a restore needs no cluster | Up to a day of changes is lost; slow for a large database, which this is not |
| **Copy.** Base backups with WAL archiving (point-in-time recovery) | Restores to any moment | Cluster-wide, so other projects' data comes with it; Patroni and the archive are the server owner's to run |
| **Encryption.** `age` to public recipients, in a pipe | The backup host cannot open what it writes; small, one binary, no keyring | One more package; a lost identity loses every backup made for it |
| **Encryption.** A symmetric passphrase, or disk encryption of the target | No identity files | The host holds what opens the dumps; disk encryption protects a stolen disk only |
| **Role.** The environment's migrator | Owns every object, so the dump is complete; no new role | A role that can change the schema has its password on the backup host |
| **Role.** The app role | Already deployed | Cannot read Kysely's two tables: an incomplete dump |
| **Role.** A new read-only backup role | Least privilege | A change to `bootstrap.sql` and one more password per environment |
| **Master key.** Its own backup, own recipient, offline, apart | Neither backup alone discloses a secret | Two custodies to keep; the ring must be backed up again after each change |
| **Master key.** In the same archive as the dumps | One thing to keep | Whoever opens one backup reads every secret: envelope encryption undone |
| **Proof.** A restore drill into a scratch database | Shows the dump restores and the ring opens it | Manual: it needs private keys that no host holds |
| **Proof.** Checks on the file only | Automatic | A file with a good header can still be useless |

## Decision

The first of each pair, and the migrator. The scripts are in [`ops/backup/`](../../ops/backup/README.md).

- **Dumps** (`backup.sh <env>`): `pg_dump --format=custom` as `qpanel_<env>_migrator`, piped into `age` with one or
  more public recipients. No plaintext file, no private key on the host, umask 077, `qpanel_<env>-<UTC timestamp>.dump.age`,
  named only after the header, the recipients and the size pass. The URL reaches `pg_dump` as `PG*` variables.
- **Retention:** the newest dump of each of the last 14 days that have one, and of each of the last 8 ISO weeks.
- **Master key** (`master-key-backup.sh <env>`): the ring encrypted to a recipient that must differ from the dumps'
  (checked), written outside the dumps' folder, kept offline in two places, made again after every change of the ring,
  never pruned ([`MASTER-KEY.md`](../../ops/backup/MASTER-KEY.md)).
- **Drill** (`restore-drill.sh`), every quarter: restore into an empty scratch database, compare every table's rows
  with the dump's own data, and decrypt one secret of each key version and purpose with the backed-up ring. It reads
  the stored format with Node alone, so recovery does not depend on the application.
- **Schedule:** nightly, by the example systemd timer, which the owner installs.
- **ADR-015 exception:** the scratch database (default `qpanel_restore_drill`) and its role carry no environment name.
  They exist during a drill only, and the script refuses a database that does carry one.
- **Migrator role:** until now only `qpanel-db-setup` connected as a migrator. The nightly dump is the one other user,
  and it only reads.

## Consequences

- **Easier:** a stolen backup host or offsite copy discloses nothing; each environment is restored alone.
- **Harder:** up to 24 hours of changes can be lost. The backup host holds a migrator password. Two identity files and
  two key-ring copies have to be looked after for as long as the data matters. The drill is a manual hour a quarter.
  `.env.shared` values and role passwords are outside these backups.
- **Revisit when:** a day of lost changes is too much (point-in-time recovery); a read-only backup role is added to
  `bootstrap.sql`; a KMS holds the master key (ADR-007); the dumps outgrow a nightly window.

## Compliance

`scripts/backup-selftest.sh` and `scripts/restore-drill-selftest.sh`, run by the root `pre-push` hook and CI, with
stand-ins for `pg_dump`, `pg_restore`, `psql` and `age`: pipe order, no plaintext file, umask, names, retention,
refusals, exit codes, no secret in any output, and the known answer of the secret format. A violation looks like: a
plaintext dump file; a private age key on the backup host; a key ring beside the dumps or readable by their identity;
a quarter with no drill; a recovery restored with `--no-privileges`.

## Notes

- 2026-11-28 — **Open for the owner**, each with a default in place that the owner corrects:
  - **Recipients and identity custody.** Who holds the two identities, where the two key ring copies go, whether more
    than one recipient each is wanted. No key exists yet.
  - **Destination and offsite copy.** `BACKUP_DIR` (`/var/backups/qpanel` in the example) on a disk or host other than
    the database's, and the second machine or medium it is copied to.
  - **Host and schedule.** Which machine runs the timer, 02:15 UTC or another hour, and how a failed night is announced
    (`OnFailure=` is empty).
  - **The drill database.** `qpanel_restore_drill` on a local PostgreSQL 18 of the custodian, or on the shared server;
    where the drill log is kept.
  - **The first real drill.** ⚠️ The real end-to-end restore drill has never run: no dump of a PostgreSQL server has
    been made, restored or recovered with these scripts, so the backups are unproven. The self-tests use stand-ins for
    `pg_dump`, `pg_restore` and `psql`; encryption and decryption were checked with `age` 1.2.1 under throwaway
    identities. Once the three settings files of [`ops/backup/README.md`](../../ops/backup/README.md#settings) and the
    empty scratch database exist, the owner runs, from the workspace root, for `dev`:

    ```bash
    ops/backup/backup.sh dev
    ops/backup/master-key-backup.sh dev
    ops/backup/restore-drill.sh "<BACKUP_DIR>/qpanel_dev-<UTC timestamp>.dump.age"
    ```

    The first command reports the dump's name; the second reports the file that `DRILL_KEY_RING_BACKUP` must name. The
    drill passes when the third ends with `ok:` and exit 0. With no secret stored yet it needs `--allow-no-secrets` and
    proves nothing about the key, so store one first. Then try the recovery steps once, into a new empty database, on
    PostgreSQL 18.
