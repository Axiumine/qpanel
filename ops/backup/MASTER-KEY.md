# Backing up the master key

The master key ring is the file at `QPANEL_MASTER_KEY_PATH`: JSON, one 32-byte key per version, and the version that
wraps new secrets (ADR-007). **If it is lost, every stored secret is lost**: no dump, no support and no reset brings
them back. If it leaks together with a dump, every stored secret is disclosed. So it has a backup of its own
([ADR-024](../../docs/adr/ADR-024-encrypted-backups-and-a-restore-drill.md)).

## Rules

1. The backup is encrypted to the **key ring's own recipient**, never to one that also encrypts the dumps.
2. It is kept **offline, in two places** that one accident cannot reach together, and **never with the dumps**: not in
   the same folder, disk, bucket or medium.
3. The identity that opens it is kept **apart from both copies**. Whoever holds a copy and its identity holds the key.
4. No unencrypted copy is made, anywhere. The key never goes into git, an env file, a mail, a chat, a ticket or a
   screenshot.
5. One ring per environment. `dev`, `staging` and `prod` never share a key.

## When

| After | Why |
|---|---|
| `master-key mint` | the first ring |
| `master-key add-version`, before `rewrap` | from the restart of the services on, secrets are written under the new version |
| `master-key retire` | the ring changed again |
| a change of the key ring's recipient | the old copies open with the old identity only |

A ring is a snapshot. A dump needs a ring that holds every version its rows were wrapped with, so **keep the older
backups**, at least until the oldest dump you may restore is gone (qpanel-db-setup says the same of the file it
retires). The script never prunes them.

## How

On the host that holds the key file, as the user that owns it, with the settings of
[`README.md`](./README.md#master-key-backupsh):

```bash
ops/backup/master-key-backup.sh prod
```

It checks that the file is a ring the services would accept, writes
`qpanel_prod-master-key-<UTC timestamp>.json.age` (mode 600) and reports the key versions in it. Copy that file to
both offline places, label each copy with the environment, the timestamp and the versions, then remove it from the
host. Do not leave it where the dumps are collected.

## Custody

| What | Opens | Kept |
|---|---|---|
| Dumps | with the dumps' identity | backup host, plus an offsite copy |
| Key ring backups | with the key ring's identity | two offline places (for example two encrypted USB sticks, in two buildings) |
| Dumps' identity | the dumps | offline, owner's custody, not on the backup host |
| Key ring's identity | the key ring backups | offline, owner's custody, apart from the key ring copies and from the dumps' identity |

An identity file can itself be protected with a passphrase (`age -p -o qpanel-keyring.identity.age
qpanel-keyring.identity`, then delete the plain file): `age -i` accepts it and asks. Write down who can reach each
item, so that recovery does not depend on one person's memory.

## Proving it

The quarterly [restore drill](./README.md#restore-drill-every-quarter) takes a key ring backup from an offline place,
opens it with its identity and decrypts secrets of a restored dump. Until a drill has passed, treat the backup as
untested.

A copy can be checked alone, without a database; this prints the versions and writes no plaintext file:

```bash
age --decrypt -i qpanel-keyring.identity qpanel_prod-master-key-<timestamp>.json.age |
	node ops/backup/key-ring-check.mjs ring
```

## Restoring the key

Take the newest backup. On the service host, as the user of the services, into a file that does not exist yet:

```bash
umask 077
set -o noclobber
age --decrypt -i qpanel-keyring.identity qpanel_prod-master-key-<timestamp>.json.age > "$QPANEL_MASTER_KEY_PATH"
node --disable-sigusr1 ops/backup/key-ring-check.mjs ring < "$QPANEL_MASTER_KEY_PATH"
```

The file must be mode 600 and a regular file, or the services refuse to start. Remove the identity from the host
afterwards.
