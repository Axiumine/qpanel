# Backups

Encrypted PostgreSQL dumps, a separate backup of the master key ring, and a drill that proves both restore
([ADR-024](../../docs/adr/ADR-024-encrypted-backups-and-a-restore-drill.md), the dump's role
[ADR-030](../../docs/adr/ADR-030-dumps-are-made-by-a-read-only-backup-role.md)). Nothing here installs itself: the host,
the schedule, the keys and the copies are set up by the owner.

| File | What it does | Runs on |
|---|---|---|
| `backup.sh <env>` | one encrypted dump of `qpanel_<env>`, then retention | the backup host, every night |
| `master-key-backup.sh <env>` | the master key ring, encrypted for a custodian of its own ([`MASTER-KEY.md`](./MASTER-KEY.md)) | the host that holds the key file, after each change of the ring |
| `restore-drill.sh <dump>` | restores a dump into a scratch database and proves the key ring opens its secrets | the custodian's machine, every quarter |
| `key-ring-check.mjs` | reads the stored format of a secret with Node alone | called by the two scripts above |
| `lib.sh` | shared checks | sourced |
| `systemd/` | example service and timer for `backup.sh` | the backup host |

⚠️ **A dump without the key ring reveals no secret, and the key ring without a dump opens nothing.** Both are needed to
recover, and they are kept apart: another recipient, another place.

## Requirements

| Tool | `backup.sh` | `master-key-backup.sh` | `restore-drill.sh` |
|---|---|---|---|
| bash, coreutils | yes | yes | yes |
| [`age`](https://age-encryption.org) 1.x (Debian package `age`) | yes | yes | yes |
| `ssh-keygen` (OpenSSH 8.1 or later, for `-Y sign` and `-Y verify`) | yes | | yes |
| `postgresql-client-18` or later (`pg_dump`, `pg_restore`, `psql`) | yes | | yes |
| `flock` (util-linux) | yes | | |
| Node 26 | | yes | yes |

`pg_dump` refuses a server newer than itself. With several client versions installed, put
`/usr/lib/postgresql/18/bin` first on `PATH` (the example unit does).

## Keys

Make **two** age identities on a machine that is neither a service host nor the backup host:

```bash
umask 077
age-keygen -o qpanel-dumps.identity      # opens the dumps
age-keygen -o qpanel-keyring.identity    # opens the key ring backups
age-keygen -y qpanel-dumps.identity      # the public recipient (age1…) of the first
age-keygen -y qpanel-keyring.identity    # and of the second
```

Only the `age1…` public recipients go to the hosts. The identity files are private keys: they stay offline, apart
from the backups they open ([`MASTER-KEY.md`](./MASTER-KEY.md), custody). The scripts refuse a private key where a
recipient belongs. Name two or more recipients, separated by spaces, if one lost identity must not lose the backups.

## Settings

Each script reads the environment, and then a settings file of `KEY=VALUE` lines. The file is read, never executed;
it must be mode 600; a key the script does not know is refused; a value already in the environment wins.

### `backup.sh`

File: `QPANEL_BACKUP_ENV_FILE`, default `~/.config/qpanel/backup-<env>.env`.

| Key | Value |
|---|---|
| `DATABASE_BACKUP_URL` | the `qpanel_<env>_backup` URL of `qpanel_<env>`; `sslmode` is the only query parameter accepted |
| `BACKUP_DIR` | absolute path of the dumps' folder, on a disk or host other than the database's |
| `BACKUP_SIGNING_KEY` | the OpenSSH private key that signs each dump ([Signing](#signing-the-dumps)); mode 600, no passphrase |
| `BACKUP_AGE_RECIPIENTS` | the dumps' public recipients |
| `BACKUP_AGE_RECIPIENTS_FILE` | a file of recipients, one per line, `#` comments; added to the list above |
| `BACKUP_KEEP_DAILY` | days kept, default 14 |
| `BACKUP_KEEP_WEEKLY` | weeks kept, default 8 |

```
DATABASE_BACKUP_URL=postgresql://qpanel_prod_backup:<password>@postgres.example.internal:5432/qpanel_prod?sslmode=disable
BACKUP_DIR=/var/backups/qpanel
BACKUP_AGE_RECIPIENTS=age1…
```

The dump is made by a role of its own, `qpanel_<env>_backup`: it reads every table and sequence of the `qpanel`
schema and can change nothing. `sql/bootstrap.sql` of qpanel-db-setup makes it; on an environment made before the role
existed, run the script again and it asks for that password only. The script refuses a URL of any other role. The URL
reaches `pg_dump` as `PG*` variables, never on a command line. The password still reads all the data, client data in
clear: give the backup host and its settings file that care. The host the dumps run on must be admitted by `pg_hba`
([PostgreSQL guide](../../BEs/qpanel-db-setup/docs/postgres.md#3-allow-the-roles-in-pg_hba)).

### `master-key-backup.sh`

File: `QPANEL_MASTER_KEY_BACKUP_ENV_FILE`, default `~/.config/qpanel/master-key-backup-<env>.env`.

| Key | Value |
|---|---|
| `QPANEL_MASTER_KEY_PATH` | the key file the services read (mode 600, not a link) |
| `MASTER_KEY_BACKUP_DIR` | absolute path for the encrypted ring; never the dumps' folder |
| `MASTER_KEY_AGE_RECIPIENTS`, `MASTER_KEY_AGE_RECIPIENTS_FILE` | the key ring's public recipients |
| `BACKUP_AGE_RECIPIENTS`, `BACKUP_AGE_RECIPIENTS_FILE` | the **dumps'** recipients, required: a shared recipient is refused |
| `BACKUP_DIR` | optional: the dumps' folder, if this host sees it, so that an overlap is refused |

### `restore-drill.sh`

File: `QPANEL_DRILL_ENV_FILE`, default `~/.config/qpanel/restore-drill.env`.

| Key | Value |
|---|---|
| `DRILL_DATABASE_URL` | the scratch database, with the role that owns it |
| `DRILL_ALLOWED_SIGNERS` | the `allowed_signers` file of the restoring side ([Signing](#signing-the-dumps)) |
| `DRILL_IDENTITY_FILE` | the identity that opens the dumps (mode 600) |
| `DRILL_KEY_RING_BACKUP` | the `qpanel_<env>-master-key-….json.age` file to prove |
| `DRILL_KEY_IDENTITY_FILE` | the identity that opens it (mode 600) |

## Nightly dumps

The file is `qpanel_<env>-<UTC timestamp>.dump.age`, mode 600: `pg_dump --format=custom` piped straight into `age`.
No plaintext file is made, and the host cannot open what it wrote. A run writes `….partial`, checks the age header,
the recipients and the size, flushes it, and only then gives it its name. An existing file is never overwritten.

**Retention** runs after a good backup and reads names only: the newest file of each of the 14 most recent days that
have one, and the newest of each of the 8 most recent ISO weeks. Other files are not touched. Days without a backup
use up nothing, so a stopped timer never empties the folder.

**Offsite copy.** A backup on one disk is lost with that disk. Copy the folder to a second machine or medium (it holds
ciphertext only), with a tool that does not delete there what was pruned here without your say.

**Schedule**, with the example units (as root, after reading them: paths and user are assumptions):

```bash
useradd --system --home-dir /nonexistent --shell /usr/sbin/nologin qpanel-backup
install -d -o qpanel-backup -g qpanel-backup -m 700 /var/backups/qpanel
install -d -m 755 /etc/qpanel
install -o qpanel-backup -g qpanel-backup -m 600 /dev/null /etc/qpanel/backup-prod.env   # then fill it in
cp ops/backup/systemd/qpanel-backup@.service ops/backup/systemd/qpanel-backup@.timer /etc/systemd/system/
systemctl daemon-reload
systemctl start qpanel-backup@prod.service && journalctl -u qpanel-backup@prod.service -n 20   # one run, by hand
systemctl enable --now qpanel-backup@prod.timer
```

A failed night shows only in the journal and in `systemctl --failed` until an alert is set up (`OnFailure=` in the
service).

## Exit codes

| Code | Meaning |
|---|---|
| 0 | done (the drill: proven) |
| 1 | wrong arguments, a missing setting or tool |
| 2 | refused by a rule: recipient, role, database name, file mode, existing file, non-empty scratch database |
| 3 | `pg_dump`, `pg_restore`, `psql`, or the drill's decryption failed |
| 4 | `age` could not encrypt |
| 5 | a check failed: the result file, the row counts, or the secrets |
| 6 | the backup is good, a file could not be pruned |
| 9 | another backup of that environment is running |

Messages name a setting, a rule or a file. They never hold a password, a URL, a key or a row. Messages forwarded from
the tools have the password and the URL masked.

## Signing the dumps

`age` gives confidentiality and nothing else: whoever holds a **public** recipient (the host that dumps holds them all, and so would
anyone who reads its settings) can write a dump of their own, and a restore would run it (S-08). So every dump is signed on the
backup host (`<dump>.sig`, an OpenSSH signature made by `ssh-keygen -Y sign`), and the side that restores checks the signature against a
list it keeps apart, **before it decrypts, lists or restores anything**.

One key per backup host, made once, with no passphrase (the unit has nobody to type it), mode 600, readable by the backup user only:

```bash
ssh-keygen -t ed25519 -N '' -C 'qpanel backup <host>' -f ~/.config/qpanel/backup-signing.key
```

`BACKUP_SIGNING_KEY` names it. The **public** half goes to the restoring side, in a file the backup host cannot write, as one line per
environment it signs for, principal and namespace both `qpanel-backup-<env>` (this is `DRILL_ALLOWED_SIGNERS`):

```
qpanel-backup-prod namespaces="qpanel-backup-prod" ssh-ed25519 AAAA…
```

- **What it proves:** the dump was written by a holder of that key, for that environment, and not changed since. A planted or modified
  dump, or a staging dump passed off as prod, is refused with exit 2 and nothing is opened.
- **What it does not:** a signer's key on a compromised backup host signs whatever that host dumps. The key is a *backup host's* key:
  keep the list of signers where an attacker of that host cannot write (the custodian's machine), and re-key if the host is rebuilt.
- **Key custody (the owner's):** the private key lives on the backup host only; the allowed-signers file lives with the identities that
  open the dumps. Nothing here needs the dumps' private age key on the backup host.
- The drill refuses, as a second line, a dump whose table of contents holds an entry no qPanel dump has (an event trigger, a rule, a policy,
  a language, a server, a function, trigger or type outside the `qpanel` schema, an extension but `citext`…): `pg_restore --list` shows it.
- `pg_restore` messages are forwarded as its own lines only: the `DETAIL`, `CONTEXT` and `Command was` lines quote the row, and the drill
  never prints a row (S-33).

## Restore drill, every quarter

A backup nobody has restored is not known to work. Once a quarter, and after a change of PostgreSQL major version, of
the identities or of the master key:

1. Use a machine with the two identity files: preferably the custodian's own, with a local PostgreSQL 18, so that the
   restored client data never reaches the shared server. `pg_restore` must not be older than the `pg_dump` used.
2. Create an empty scratch database and a role that owns it, as `postgres`:

   ```sql
   CREATE ROLE qpanel_restore_drill LOGIN;
   \password qpanel_restore_drill
   CREATE DATABASE qpanel_restore_drill OWNER qpanel_restore_drill TEMPLATE template0;
   ```

   Another name works if it contains `restore`, `drill` or `scratch` and does not end like an environment.
3. Take the newest dump **from the offsite copy** and a key ring backup from one of the offline places: that proves
   the copies, not only the originals.
4. Fill in the settings file and run `ops/backup/restore-drill.sh <dump>`. It prints each table's row count, the key
   versions of the ring, and `decryption ok`. It ends with `ok: …` and exit 0, or says which check failed. Row
   counts are compared with the dump's own data. `--allow-no-secrets` accepts a database that stores no secret yet,
   and then proves nothing about the key.
5. Drop the scratch database and the role, remove the settings file and the identity copies from the machine, and
   write the date and the result down where the owner keeps the drill log.

```sql
DROP DATABASE qpanel_restore_drill WITH (FORCE);
DROP ROLE qpanel_restore_drill;
```

## Recovering an environment

⚠️ **Not the drill's command.** The drill restores without owners and privileges, so that any scratch role can run it.
A recovery must keep them: they are what makes `audit_event` append-only.

0. **Run the drill on this very dump first** ([Restore drill](#restore-drill-every-quarter)). It needs no superuser: it verifies the
   signature, refuses a table of contents with foreign entries, restores into a scratch database as an ordinary role, and checks the rows
   and the key ring. A dump the drill refuses is not recovered from. Only then does a superuser touch the shared server.
1. Create the roles and the database: `sql/bootstrap.sql -v env=<env>`
   ([qpanel-db-setup, PostgreSQL guide](../../BEs/qpanel-db-setup/docs/postgres.md)). Restore into a database that
   holds nothing else. All three roles must exist: the dump grants privileges to the app role and the backup role.
2. As `postgres`, in that new database only, remove what bootstrap put in the schema; the dump brings it back as it
   was. Restoring over it instead would leave the app role with the default privileges, `UPDATE` and `DELETE` on
   `audit_event` among them.

   ```sql
   DROP SCHEMA qpanel CASCADE;
   ```

3. Restore as a superuser, with owners and privileges, because only a superuser can give the objects back to their owners (the drill in step 0
   is the unprivileged restore that has already read this very dump) (here `<superuser connection>` is a libpq connection string
   naming the new database; `age` and `pg_restore` ask for what they need on the terminal):

   ```bash
   age --decrypt -i qpanel-dumps.identity qpanel_prod-<timestamp>.dump.age |
   	pg_restore --dbname='<superuser connection>' --single-transaction --exit-on-error
   ```

4. Check the privileges. The expected row is `f, f, t, t, f`:

   ```sql
   SELECT has_table_privilege('qpanel_prod_app', 'qpanel.audit_event', 'UPDATE')      AS audit_update,
          has_table_privilege('qpanel_prod_app', 'qpanel.audit_event', 'DELETE')      AS audit_delete,
          has_table_privilege('qpanel_prod_app', 'qpanel.audit_event', 'INSERT')      AS audit_insert,
          has_table_privilege('qpanel_prod_app', 'qpanel.client', 'UPDATE')           AS client_update,
          has_table_privilege('qpanel_prod_app', 'qpanel.kysely_migration', 'SELECT') AS bookkeeping_read;
   ```

5. Put the master key file back ([`MASTER-KEY.md`](./MASTER-KEY.md), restoring the key), then run
   `yarn migrate:status` in `qpanel-db-setup`.
6. Redis is not backed up. If it was lost too, seed the cookie keys again (`yarn keygrip seed`) and log in again.

## What these backups do not hold

| Item | Where its copy belongs |
|---|---|
| `.env.shared` (`KEYGRIP_KEK`, Redis password) and each repo's env file | the owner's password manager |
| Database role passwords | the owner's password manager; `bootstrap.sql` sets new ones on a new server |
| Redis: sessions, rate-limit counters, cookie keys | nowhere: ephemeral (ADR-002) |
| The nginx certificate and CA | with the owner's CA files (`nginx/README.md`) |

## Tests

`scripts/backup-selftest.sh` and `scripts/restore-drill-selftest.sh` run in the root repo's CI.
They replace `pg_dump`, `pg_restore`, `psql` and `age` with stand-ins: no database, no network, no key of anyone. `ssh-keygen` is the
real one: a signature is made and checked, with a throwaway key per fixture. Where
`age` and `age-keygen` are on `PATH`, the drill's self-test also encrypts and decrypts with them, under throwaway
identities; elsewhere it prints that this part was skipped.

⚠️ **The real end-to-end restore drill has never run.** Production is dumped every night, but no dump of a PostgreSQL server
has been restored or recovered with these scripts. The tests prove the scripts' own rules, not that `pg_dump`, `pg_restore`, `psql` or a
server behave as assumed; the first [drill](#restore-drill-every-quarter) is what shows that
([ADR-024](../../docs/adr/ADR-024-encrypted-backups-and-a-restore-drill.md), notes).
