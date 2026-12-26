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

⚠️ **No rotation has run against a real environment** ([what was never run](#never-run-for-real)). Rehearse
both on the production host before it holds real credentials (ADR-074).

Run them as root from `/opt/qpanel-ops`. One deploy or rotation at a time (exit 9 otherwise). A host that keeps qPanel in other
folders runs them through its wrapper ([other folders](../deploy/README.md#other-folders)).

## Master key

### The order

```bash
cd /opt/qpanel-ops
sudo ops/rotate/master-key.sh prod status      # versions and secrets per version; changes nothing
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
| `add`, `retire` | the command names a lock file (`master-key.json.lock`) (7) | another command is changing the ring, or one was killed | when no `master-key` command is running, delete the lock file and run it again |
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
sudo ops/rotate/keygrip.sh prod status        # the set's version and fingerprint, and what each service holds
sudo ops/rotate/keygrip.sh prod rotate        # a new signing key; the old ones still verify
sudo ops/rotate/keygrip.sh prod retire k1     # drop one old key (a suspected leak: rotate first)
sudo ops/rotate/keygrip.sh prod undo          # the previous key signs again; the newer one still verifies
sudo ops/rotate/keygrip.sh prod rewrap        # wrap the set under a new KEK (below)
sudo ops/rotate/keygrip.sh prod restart       # restart the three services that read the set, one at a time
```

`seed` creates the set and belongs to the first deploy only.

A running service watches the set ([ADR-065](../../docs/adr/ADR-065-services-reload-the-keygrip-keys-while-running.md)): it reads it
every 10 seconds, signs with a new key 60 seconds after that key was made, and writes down the version it holds. So `rotate`, `retire`
and `undo` restart nothing. Each is refused while a service is down or not on the current version, and ends when all three are on the
new one (exit 5 if one does not get there in a minute: `restart`, then `status`).

| Effect | `rotate` | `retire <id>` | `undo` |
|---|---|---|---|
| Logged-in browsers | stay logged in | a browser whose cookie that key signed cannot refresh, and logs in again | stay logged in |
| Old keys | those demoted more than 30 days ago are dropped; two keys always stay | the named one is dropped; the signing key is refused | the newer key stays for verification |

A signature alone opens no session: the cookie's token must also exist in Redis. After a leak, also use **Sign out
everywhere** in the SPA.

### A new KEK

`KEYGRIP_KEK` comes from the environment, so this is the one change that needs restarts. Do nothing else with the keys until
`status` shows every service on the current version again.

```bash
sudo install -m 600 /dev/null /etc/qpanel/prod/keygrip-new.env
sudoedit /etc/qpanel/prod/keygrip-new.env       # KEYGRIP_KEK_NEW=<openssl rand -base64 32>
sudo ops/rotate/keygrip.sh prod rewrap
sudoedit /etc/qpanel/prod/shared.env            # KEYGRIP_KEK=<the new value>; with Infisical, change it there
sudo ops/rotate/keygrip.sh prod restart
sudo ops/rotate/keygrip.sh prod status
sudo rm /etc/qpanel/prod/keygrip-new.env
```

Between `rewrap` and `restart`, running services keep the keys they have and report a failed read at every poll; a service
that starts with the old KEK does not start. `status` reads the set with the KEK of `shared.env`, so it fails until that
line is changed.

### When a step fails

| What failed | State | Do |
|---|---|---|
| a service is down or behind before the change (2) | nothing changed | repair it, or `restart` |
| the command (7) | refused: nothing changed. A broken connection may have written | `status`, then decide |
| a service is not on the new set, or `status` cannot be read after the change (5) | **the change is written**: do not repeat it | `status`; `restart` for a service it names |

## Exit codes

| Code | Meaning |
|---|---|
| 0 | done |
| 1 | wrong arguments or a missing tool |
| 2 | refused before anything changed |
| 5 | a service did not come back healthy, or the new key set is written and not proven on every service |
| 7 | a key command, or the key ring backup, failed |
| 9 | another deploy or rotation is running |

## Gaps

No command exists for these. The scripts invent none.

| Missing | What there is instead |
|---|---|
| a list of the Keygrip keys and their ids | ids are `k1`, then one higher at each rotation; `rotate`, `retire` and `undo` print the set's version and fingerprint only |
| asking the resource service which master key ring it holds | a restart and `/health` |

`sudo ops/rotate/master-key.sh prod status` prints the ring's versions and how many secrets use each, and changes nothing.

How often to rotate is not decided; the procedures work at any time.

## Tests

`scripts/rotate-selftest.sh` runs in the root repo's CI, against a pretend host with stand-ins for
systemd, the user switch, `qpanel-db-setup` and `age`; the key ring backup it runs is the real one, on a made-up file.
No database, no Redis, no key.

## Never run for real

- Neither script against a real host, ring, database or Redis. The commands' output that `rewrap`'s verification reads
  is copied from `qpanel-db-setup`'s source, not observed here: a changed message makes the verification fail, never
  pass.
- The transient units that run the commands.
- A restore of the ring followed by `backup` and `restart`.
