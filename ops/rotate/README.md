# Rotating the keys

Two sets of keys can be rotated on a service host laid out as [`ops/deploy/`](../deploy/README.md) says.

| Keys | Where | Protect | Script |
|---|---|---|---|
| Master key ring (ADR-007) | `/etc/qpanel/keys/<env>/master-key.json` | every stored secret | `master-key.sh` |
| Keygrip cookie keys (ADR-006) | Redis, wrapped by `KEYGRIP_KEK` | the refresh cookie's signature | `keygrip.sh` |

The key operations are `qpanel-db-setup`'s `master-key` and `keygrip` commands
([its README](../../BEs/qpanel-db-setup/README.md#master-key-and-keygrip)), taken from the running release and run in a
transient systemd unit as `qpanel-resource`, the key folder's owner; systemd hands them the env file. The scripts add the order, the backups, the restarts
and the checks. They never read or print a key or an env value.

⚠️ **No rotation has run against a real environment** ([what was never run](#never-run-for-real)). Rehearse on
`staging` first.

Run them as root from `/opt/qpanel-ops`. One deploy or rotation at a time (exit 9 otherwise).

## Master key

### The order

```bash
cd /opt/qpanel-ops
sudo ops/rotate/master-key.sh prod backup      # 1. the ring as it is, backed up
sudo ops/rotate/master-key.sh prod add         # 2. a new version, current; the new ring backed up
sudo ops/rotate/master-key.sh prod restart     # 3. the resource service loads it
sudo ops/rotate/master-key.sh prod rewrap      # 4. every secret re-wrapped, then verified
# 5. later, once the latest ring backup is in its two offline places:
sudo ops/rotate/master-key.sh prod retire 1 --backup-stored-offline
```

**Copy each new backup from `/var/backups/qpanel-keyring` to its two offline places** after steps 1, 2 and 5
([`MASTER-KEY.md`](../backup/MASTER-KEY.md)). The scripts cannot see an offline copy: `--backup-stored-offline` is the
operator's word.

Why this order:

- A version is **backed up before anything is written under it**.
- The services are **restarted before the re-wrap**: a service with the old ring cannot open a secret on the new version.
  Only `qpanel-admin-authenticated-resource` reads the ring; it is unavailable for the seconds of its restart.
- A version is **retired last**, when the database says no secret uses it.

Each step refuses to run before the one it needs. The script remembers, in `/var/lib/qpanel-ops/<env>/`, the inode, time
and size of the ring it backed up and of the ring the service was restarted on. A ring changed by hand (a restore) has
to be backed up and applied again. [`deploy.sh`](../deploy/README.md#a-deploy) reads the first of the two and refuses to
deploy a ring that has no backup.

### When a step fails

| Step | What failed | State | Do |
|---|---|---|---|
| `backup` | the backup (7) | nothing changed | fix the settings, `age` or the folder; run it again |
| `add` | no backup, or the service is down (2) | nothing changed | do what it says first |
| `add` | `add-version` (7) | the file is whole and unchanged | fix the cause; run it again |
| `add` | **the backup after it** (7) | the ring holds a version that exists in one place only | **do not restart anything**; fix the backup, run `backup`, go on with `restart`. Do it at once: a crash or a reboot loads the new ring anyway. A deploy is refused until then |
| `restart` | the service is not healthy (5) | the new ring is on disk and backed up | `journalctl -u qpanel-admin-authenticated-resource@prod`; fix; run `restart` again |
| `rewrap` | a secret was skipped, or the run broke off (7) | whole batches are committed; every version is still in the ring, so every secret still opens | fix the cause; run `rewrap` again (it is resumable). **Retire nothing** |
| `rewrap` | the verification (7) | as above | something still writes under an old version, or a row cannot be re-wrapped; **retire nothing** |
| `retire` | the command refuses (7) | unchanged: secrets still use the version, or it is the current one | run `rewrap` |
| `retire` | the backup after it (7) | the version is gone from the file; the service still holds the longer ring | run `backup`, then `restart` |

⚠️ **Never go back to an older ring file once the service has run on the new one.** Secrets written since are wrapped
under the new version and would be lost. Keep the new version in the ring and repair forward. If the file itself is lost
or damaged, restore the newest backup ([`MASTER-KEY.md`](../backup/MASTER-KEY.md#restoring-the-key)), then run `backup`
and `restart`.

### Retiring a version

- The version to retire is one that `rewrap` lists under `versions` and not as current. `rewrap` is the command that
  prints the list ([gaps](#gaps)).
- **Keep every older ring backup.** A dump made before the re-wrap holds wraps under the old version, and only a ring
  that has it opens them.

### If the key may have leaked

⚠️ **A rotation does not protect what was already exposed.** A re-wrap changes the wrap of each data key, not the data
key or the encrypted value. Whoever had the old ring and a copy of the database can read those values, and can go on
reading the same values in later copies. Rotate, and then **change every stored password and key at its source** and save
the new value in qPanel.

## Cookie keys

```bash
cd /opt/qpanel-ops
sudo ops/rotate/keygrip.sh prod rotate        # a new signing key; the old ones still verify
sudo ops/rotate/keygrip.sh prod retire k1     # drop one old key (a suspected leak: rotate first)
sudo ops/rotate/keygrip.sh prod restart       # finish the restarts after a failure
```

`seed` creates the set and belongs to the first deploy only.

A service reads the set when it starts, so `rotate` and `retire` restart the three that use it, one at a time:

| Order | Service | Uses the keys to | Why here |
|---|---|---|---|
| 1 | `qpanel-authenticated-logout` | verify | learns the new key before anything signs with it |
| 2 | `qpanel-admin-authenticated-authorization` | verify and sign | now signs with it; logout already knows it |
| 3 | `qpanel-public-authorization` | sign new logins | everything that verifies knows the new key |

The resource service does not read them and stays up. Each of the three is unavailable for the seconds of its restart.

| Effect | `rotate` | `retire <id>` |
|---|---|---|
| Logged-in browsers | stay logged in | a browser whose cookie that key signed cannot refresh, and logs in again |
| Old keys | those demoted more than 30 days ago are dropped; two keys always stay | the named one is dropped; the signing key is refused |
| Limit | five keys; with none old enough to drop, the command refuses | an unknown id is refused |

A signature alone opens no session: the cookie's token must also exist in Redis. After a leak, also use **Sign out
everywhere** in the SPA.

### When a step fails

| What failed | State | Do |
|---|---|---|
| a service is down before the change (2) | nothing changed | repair it first |
| the command (7) | refused: nothing changed. A broken connection may have written | run `restart`, which is right in both cases, then decide |
| a service does not come back (5) | the output names the services on the new set | fix that service, run `restart`. **Do not change the keys again first**: the script refuses, because a second change would leave services two sets apart |

A reboot in the middle is harmless: every service reads the current set as it starts. Run `restart` afterwards, to clear
the pending mark.

The public service prints `Keygrip key set version N` as it starts
(`journalctl -u qpanel-public-authorization@prod`): compare it with the version the command printed.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | done |
| 1 | wrong arguments or a missing tool |
| 2 | refused before anything changed |
| 5 | a service did not come back healthy |
| 7 | a key command, or the key ring backup, failed |
| 9 | another deploy or rotation is running |

## Gaps

No command exists for these. The scripts invent none.

| Missing | What there is instead |
|---|---|
| a read-only status of the master key ring (versions, secrets per version) | `rewrap` prints them, and it writes |
| a list of the Keygrip keys and their ids | ids are `k1`, then one higher at each rotation; `rotate` and `retire` print the set's version and fingerprint only |
| undoing a Keygrip rotation | rotate again; the signing key cannot be retired |
| rotating `KEYGRIP_KEK` | nothing: neither a re-wrap under a new KEK nor a removal of the stored set |
| asking a running service which ring or key set it holds | a restart and `/health`; the public service logs its set's version |
| a Keygrip rotation without restarts | a todo (owner, 2026-11-27) |

How often to rotate is not decided; both procedures work at any time.

## Tests

`scripts/rotate-selftest.sh` runs in the root repo's `pre-push` hook and in CI, against a pretend host with stand-ins for
systemd, the user switch, `qpanel-db-setup` and `age`; the key ring backup it runs is the real one, on a made-up file.
No database, no Redis, no key.

## Never run for real

- Neither script against a real host, ring, database or Redis. The commands' output that `rewrap`'s verification reads
  is copied from `qpanel-db-setup`'s source, not observed here: a changed message makes the verification fail, never
  pass.
- The transient units that run the commands.
- A restore of the ring followed by `backup` and `restart`.
