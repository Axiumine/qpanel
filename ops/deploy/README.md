# Deploying qPanel

The four services and the SPA on **one Linux host of the LAN** (ADR-020), without Docker: systemd units, nginx in front
([`nginx/README.md`](../../nginx/README.md)), PostgreSQL and Redis on the owner's servers. The decisions are in
[ADR-025](../../docs/adr/ADR-025-one-host-deploys-with-systemd.md).

⚠️ **No real deploy has run yet.** The scripts are proven against stand-ins only ([Tests](#tests), and
[what was never run](#never-run-for-real)). Read the first deploy as a procedure to follow and check, not as a record of one.

| File | What it does |
|---|---|
| `preflight.sh <env>` | checks versions, users, folders, env and key files; changes nothing, prints no content |
| `deploy.sh <env> <tag>` | builds a tagged release beside the running one, switches to it, rolls back if it is not healthy |
| `systemd/*@.service` | one unit per service; the instance name is the environment (`…@prod`) |
| `lib.sh` | shared by these and by [`../rotate/`](../rotate/README.md) |

`<env>` is `staging` or `prod`. One host runs one environment: ports, folders and the SPA's root are not per environment.

## The host

| Path | Owner, mode | Holds |
|---|---|---|
| `/opt/qpanel-ops` | root | a checkout of this repo: **the only place root runs scripts from** |
| `/opt/qpanel-node` | root | Node 26 and corepack |
| `/opt/qpanel` | `qpanel-deploy` 755 | `releases/<UTC stamp>-<tag>/`, and `current`, a link to the running one |
| `/srv/qpanel-admin` | `qpanel-deploy` 755 | `releases/<name>/`, and `dist`, the link nginx serves |
| `/var/lib/qpanel-deploy` | `qpanel-deploy` 700 | its `gh` login and `.yarnrc.yml` |
| `/etc/qpanel/<env>` | root 700 | `shared.env`, one file per service, `migrator.env`; each root 600 |
| `/etc/qpanel/keys/<env>` | `qpanel` 700 | `master-key.json` and `master-key-backup.env`, each `qpanel` 600 |
| `/var/lib/qpanel-ops` | root | the lock, and what a rotation remembers between two steps |
| `/var/backups/qpanel-keyring` | `qpanel` 700 | encrypted key ring backups, until they are taken offline |

| User | Is | May |
|---|---|---|
| `qpanel` | the four services, and the key commands | read the release, read the key ring |
| `qpanel-deploy` | git, Yarn, the builds, the migrations | write `/opt/qpanel` and `/srv/qpanel-admin` |
| root | `preflight.sh`, `deploy.sh`, the rotation scripts | restart units, change user |

- Build scripts and dependencies run as `qpanel-deploy`, never as root, so root never runs a file that user can change:
  not the ops scripts, not Node.
- A service cannot write its own code.
- The four services share the user `qpanel`, so each unit has a user namespace of its own (`PrivateUsers=yes`): without
  it a service could read a sibling's environment, memory and key folder through `/proc`, whatever its unit hides. Signals
  still cross, so Node runs with `--disable-sigusr1`: no signal opens an inspector in a service or in a key command. One
  service can still stop another. Do not remove either setting.
- ⚠️ Whoever controls `qpanel-deploy` controls the code the services run, and with it, at the next restart, the key.
  Care for that account and its tokens as for the key.
- Env files are read by **systemd**, as root, and handed to the process. No script reads a value, and the units remove
  from each service what it does not read (`UnsetEnvironment=`): the master key path from all but the resource service,
  `KEYGRIP_KEK` from the resource service, the database URL from logout, the migrator URL and the backup role's URL
  (`DATABASE_BACKUP_URL`, ADR-030) from every one. The preflight refuses an env file of a service that sets either of the two.

## First deploy

Run on the service host. The examples say `prod` and `v1.0.0`. A release is a **tag of this repo** (`v<major>.<minor>.<patch>`),
which pins every submodule; create and push it before the first step.

### 1. Packages and Node

```bash
sudo apt install git gh curl age nginx util-linux
curl -fsSLO https://nodejs.org/dist/v26.13.1/node-v26.13.1-linux-x64.tar.xz
curl -fsSLO https://nodejs.org/dist/v26.13.1/SHASUMS256.txt
sha256sum -c --ignore-missing SHASUMS256.txt
sudo install -d -m 755 /opt/qpanel-node
sudo tar -xJf node-v26.13.1-linux-x64.tar.xz -C /opt/qpanel-node --strip-components=1 --no-same-owner --no-same-permissions
sudo env PATH=/opt/qpanel-node/bin:/usr/bin:/bin npm install -g corepack
sudo env PATH=/opt/qpanel-node/bin:/usr/bin:/bin corepack enable
```

nginx must be 1.25.1 or later. The first deploy lets corepack download Yarn 4.18.1, so the host needs outbound HTTPS.

### 2. Users and folders

```bash
sudo useradd --system --home-dir /nonexistent --shell /usr/sbin/nologin qpanel
sudo useradd --system --create-home --home-dir /var/lib/qpanel-deploy --shell /usr/sbin/nologin qpanel-deploy
sudo chmod 700 /var/lib/qpanel-deploy
sudo install -d -o qpanel-deploy -g qpanel-deploy -m 755 /opt/qpanel /opt/qpanel/releases /srv/qpanel-admin /srv/qpanel-admin/releases
sudo install -d -m 755 /etc/qpanel /etc/qpanel/keys
sudo install -d -m 700 /etc/qpanel/prod
sudo install -d -o qpanel -g qpanel -m 700 /etc/qpanel/keys/prod /var/backups/qpanel-keyring
```

### 3. Credentials of the deploy user (the owner's)

| What | How |
|---|---|
| a `gh` login (the repos are public, so the token needs no scope to read them) | `sudo -u qpanel-deploy -H gh auth login --insecure-storage`. `preflight.sh` still wants its `hosts.yml`, and the login lifts GitHub's anonymous rate limit. Were the repos private again, the token would need read access to this repo and its submodules |
| nothing for npm: `@axiumine/qpanel-common` and `@axiumine/qpanel-db-setup` are public (ADR-045, ADR-048) | the deploy user's Yarn config file, owned by `qpanel-deploy`, mode 600, may still hold the old read-only `@thedoctorweb_agency` token (and, if the host installs through the LAN proxy, its registry settings); drop the token, and `preflight.sh`'s check of that file, when convenient |

Never the publish token. `preflight.sh` checks that both files exist and are private; nothing reads them but `gh` and Yarn.

### 4. The operations checkout

Root clones it with a login of **root's own**: the deploy user runs build code, so nothing root runs passes through it.
The repo is public, so the clone itself needs no login; the login is for the rate limit, and for the day the repo is private again.

```bash
sudo -H gh auth login --insecure-storage
sudo -H git -c credential.helper= -c 'credential.helper=!gh auth git-credential' \
	clone --depth 1 --branch v1.0.0 https://github.com/Axiumine/qpanel.git /opt/qpanel-ops
```

### 5. The units

```bash
sudo install -m 644 /opt/qpanel-ops/ops/deploy/systemd/*.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable qpanel-public-authorization@prod qpanel-admin-authenticated-authorization@prod \
	qpanel-admin-authenticated-resource@prod qpanel-authenticated-logout@prod
```

### 6. Database and Redis

Create the environment's database, roles and Redis user:
[`postgres.md`](../../BEs/qpanel-db-setup/docs/postgres.md), [`redis.md`](../../BEs/qpanel-db-setup/docs/redis.md).
Passwords and keys are the environment's own, shared with no other environment.

### 7. Env files (the owner's)

Create them empty and private, then fill them in:

```bash
for file in shared qpanel-public-authorization qpanel-admin-authenticated-authorization \
	qpanel-admin-authenticated-resource qpanel-authenticated-logout migrator; do
	sudo install -m 600 /dev/null "/etc/qpanel/prod/$file.env"
done
sudoedit /etc/qpanel/prod/shared.env
```

They are systemd `EnvironmentFile=` files: `NAME=value` lines, `#` comments, no `export`, no `$` expansion.

| File | Names |
|---|---|
| `shared.env` | `REDIS_IS_CLUSTER=1`, `REDIS_DB1_HOST`, `REDIS_DB1_PORT`, `REDIS_DB2_*`, `REDIS_DB3_*`, `REDIS_USERNAME=qpanel_prod`, `REDIS_PASSWORD`, `REDIS_KEY=qpanel_prod:`, `KEYGRIP_KEK`, `DATABASE_URL` (role `qpanel_prod_app`), `QPANEL_MASTER_KEY_PATH=/etc/qpanel/keys/prod/master-key.json` |
| `qpanel-public-authorization.env` | `PORT=4141`, `TRUST_PROXY=1` |
| `qpanel-admin-authenticated-authorization.env` | `PORT=4142`, `TRUST_PROXY=1`, optional `DSN` |
| `qpanel-admin-authenticated-resource.env` | `PORT=4143`, `TRUST_PROXY=1`, optional mail: `SOCKETLABS_SERVER_ID`, `SOCKETLABS_SERVER_APIKEY`, `EMAIL_FROM` (all three or none), `APP_DOMAIN`, `PLATFORM_NAME` |
| `qpanel-authenticated-logout.env` | `PORT=4144` |
| `migrator.env` | `DATABASE_MIGRATOR_URL` (role `qpanel_prod_migrator`); only a deploy with `--migrate` reads it |

What each variable means is in the services' `README.md` and `env.example`. `NODE_ENV` is set by the units, and no
`*_TEST` URL belongs on a server.

#### Secrets in Infisical (optional, ADR-040)

A host may keep `REDIS_PASSWORD`, `KEYGRIP_KEK`, `DATABASE_URL`, `DATABASE_MIGRATOR_URL` and the mail key in the owner's
Infisical instead. The files keep every other line of the table: preflight asks for them as before, and a secret they
still set wins over Infisical's and is checked as before.

In Infisical: a project, an environment with the slug `staging` or `prod`, the folder `/shared`, and one folder per
service for what only it reads (`/qpanel-admin-authenticated-resource`: the mail key). A machine identity with Universal
Auth that may read that project's secrets. The migrator's URL goes in the folder `/` of **a second project** with an
identity of its own: the services' identity must not be able to read it.

| File | Added |
|---|---|
| `shared.env` | `INFISICAL_URL`, `INFISICAL_CLIENT_ID`, `INFISICAL_CLIENT_SECRET`, `INFISICAL_PROJECT_ID`, `INFISICAL_ENVIRONMENT=prod`, `NODE_EXTRA_CA_CERTS` |
| `migrator.env` | the same names, of the second project, and `INFISICAL_SECRET_PATHS=/` |

Preflight refuses a file that sets some of the five and not all, or another environment. A service's own file may set its
own `INFISICAL_CLIENT_ID` and `INFISICAL_CLIENT_SECRET`, to give it an identity that reads only its folders.

- **The certificate** of an instance Node does not trust goes where the services can read it, for example
  `/usr/local/share/ca-certificates/infisical.crt`, mode 644: the units hide `/etc/qpanel` and every home folder.
  `NODE_EXTRA_CA_CERTS` names it.
- ⚠️ **A service does not start, or restart, while Infisical is unreachable.** Its journal says why, without a value.
- The master key stays the file of `QPANEL_MASTER_KEY_PATH`. Never put it in Infisical.
- ⚠️ Whoever administers the Infisical host reads every secret kept there. Do not keep production's there until that host
  is as closed as this one.

The key ring's backup settings go in `/etc/qpanel/keys/prod/master-key-backup.env`:

```bash
sudo install -o qpanel -g qpanel -m 600 /dev/null /etc/qpanel/keys/prod/master-key-backup.env
sudoedit /etc/qpanel/keys/prod/master-key-backup.env
```

with `MASTER_KEY_BACKUP_DIR=/var/backups/qpanel-keyring`, `MASTER_KEY_AGE_RECIPIENTS` and `BACKUP_AGE_RECIPIENTS`
([`ops/backup/README.md`](../backup/README.md#keys): two identities, both kept off this host).

### 8. nginx and the firewall

Install the edge and its certificate as [`nginx/README.md`](../../nginx/README.md) says. `/srv/qpanel-admin/dist` is made
by the deploy: do not create it. ⚠️ The three authenticated services listen on every interface: a **host firewall** must
close 4141 to 4144 to the network.

### 9. The release, the keys, the start

```bash
cd /opt/qpanel-ops
sudo ops/deploy/deploy.sh prod v1.0.0 --prepare          # clone, install, build; switches nothing; prints the folder
release=/opt/qpanel/releases/<the folder it printed>
sudo QPANEL_RELEASE="$release" ops/rotate/master-key.sh prod mint     # creates the ring and backs it up
sudo QPANEL_RELEASE="$release" ops/rotate/keygrip.sh prod seed        # creates the cookie keys in Redis
sudo ops/deploy/deploy.sh prod v1.0.0 --migrate          # a second build, the schema, the switch
```

**Take the key ring backup to its two offline places now** ([`MASTER-KEY.md`](../backup/MASTER-KEY.md)). Losing the ring
loses every stored secret.

Then read the one-time setup token and create the admin in the browser:

```bash
sudo journalctl -u qpanel-public-authorization@prod -n 30
```

It is printed once at every start while there is no admin; only the last one works. The journal holds it: set up the
admin straight away, after which the token is worthless.

Finally set up the nightly dumps ([`ops/backup/README.md`](../backup/README.md#nightly-dumps)).

## A deploy

```bash
cd /opt/qpanel-ops
sudo ops/deploy/deploy.sh prod v1.1.0                     # no new migration
sudo ops/deploy/deploy.sh prod v1.1.0 --migrate           # apply the new migrations first
sudo ops/deploy/deploy.sh prod v1.1.0 --skip-migrations   # a new migration file that is not to be applied now
```

| Step | On failure |
|---|---|
| preflight, the lock | nothing changed (exit 2 or 9); a master key ring with no backup as it is now is refused here |
| clone the tag, check it is the tag, install, build | nothing switched, the new folder is removed (3, or 2) |
| with `--migrate`: `migrate status`, `migrate up` | nothing switched; the pending migrations run in one transaction (4) |
| move `current`, restart the four units one at a time, each proved by `/health` | the previous release is put back and what was restarted is restarted again (5) |
| publish the SPA: a copy, then one rename of `dist` | the same rollback (5) |
| warnings and pruning: the newest 5 releases stay, plus the running one and the one it replaced | a warning only |

- A release with migration files that no deploy has applied is **refused** without `--migrate` or `--skip-migrations`:
  files the running release lacks, and files an earlier deploy skipped. The skipped ones are listed in
  `/var/lib/qpanel-ops/<env>/skipped-migrations` until a deploy with `--migrate` of a release that has them succeeds in
  applying them (it does so too when they were applied by hand).
- A deploy restarts the resource service, which loads the master key ring as it is, so it is **refused** while the ring
  has no backup: run [`master-key.sh <env> backup`](../rotate/README.md#when-a-step-fails) first.
- The services restart one at a time, one instance each: every service is unavailable for the seconds of its restart.
- A unit is healthy when `/health` answers 200 and, five seconds later, it is still active and still answering. The
  public and logout services answer `/health` without asking a datastore: after a deploy, **log in once**.
- A release's `ops/` and units are compared with the installed ones and a difference is reported, never installed.
- Take a database dump before a deploy with `--migrate` (`ops/backup/backup.sh prod`, on the backup host).

| Exit | Meaning |
|---|---|
| 0 | deployed, or prepared |
| 1 | wrong arguments or a missing tool |
| 2 | refused before anything was switched (preflight, not a tag, migrations not decided) |
| 3 | checkout, install or build failed |
| 4 | migration failed |
| 5 | a service did not come back healthy, or the SPA could not be published; the previous state is back |
| 6 | **the rollback failed too**: look at the units and at `/opt/qpanel/current` now |
| 9 | another deploy or rotation is running |

### Error reports of the SPA

Optional. The SPA reports errors only when it was **built** with a Sentry DSN, and a deploy builds a fresh clone in an
empty environment. Name both settings on the command line, on **every** deploy, one back to an earlier tag included:

```bash
sudo VITE_SENTRY_DSN='https://<key>@<host>/<project id>' VITE_SENTRY_ENVIRONMENT=prod ops/deploy/deploy.sh prod v1.1.0
```

- Of everything the deploy runs as `qpanel-deploy`, only the SPA's build receives them, and the deploy prints neither.
  Neither is a secret: both are compiled into the bundle every browser downloads.
- Without `VITE_SENTRY_DSN` the SPA is built as before and reports nothing.
- Set `VITE_SENTRY_ENVIRONMENT` too: without it a report is filed under `development`.
- Reports reach Sentry only once the edge's tunnel is configured
  ([`nginx/README.md`](../../nginx/README.md#error-reports-the-sentry-tunnel)).

## Rollback

A failed deploy rolls itself back. To go back to an earlier tag after a good one, deploy that tag:

```bash
sudo ops/deploy/deploy.sh prod v1.0.0
```

⚠️ **Migrations are never reverted**, by a rollback or by anything here. The older code then runs on the newer schema,
which is safe only when the migration was additive. If it was not, fix forward with a new release. Restoring the dump
made before the migration loses everything written since
([`ops/backup/README.md`](../backup/README.md#recovering-an-environment)). `migrate down` is not a production tool.

A rollback also leaves keys alone. A release older than a key rotation reads the current ring and key set.

If a rollback failed (exit 6): `systemctl status 'qpanel-*@prod'`, `journalctl -u <unit>`, then point the link at a
release that worked and restart:

```bash
sudo -u qpanel-deploy ln -sfn /opt/qpanel/releases/<name> /opt/qpanel/current
sudo systemctl reset-failed 'qpanel-*@prod.service'    # a unit that kept failing is refused a start until then
sudo systemctl restart 'qpanel-*@prod.service'
```

The SPA's link, `/srv/qpanel-admin/dist`, points at `releases/<name>` in the same way.

## Updating the scripts

Root runs `ops/` from `/opt/qpanel-ops`, not from the release, so a release cannot change what root runs. When a deploy
says that `ops/` or a unit differs, read the change, then:

```bash
cd /opt/qpanel-ops
sudo -H git -c credential.helper= -c 'credential.helper=!gh auth git-credential' fetch --depth 1 origin tag v1.1.0
sudo git diff HEAD v1.1.0 -- ops
sudo git checkout --detach v1.1.0
sudo install -m 644 ops/deploy/systemd/*.service /etc/systemd/system/    # if a unit changed
sudo systemctl daemon-reload                                            # then restart the units that changed
```

## Day to day

```bash
systemctl status 'qpanel-*@prod'
journalctl -u qpanel-admin-authenticated-resource@prod -f
sudo /opt/qpanel-ops/ops/deploy/preflight.sh prod
readlink /opt/qpanel/current
```

A unit that fails five times in five minutes stays down: fix the cause, `systemctl reset-failed <unit>`, start it. The
deploy and rotation scripts reset it themselves before each restart they make.

Node is upgraded by replacing `/opt/qpanel-node` (same steps as the first install, in an empty folder) and restarting the
units.

## Tests

`scripts/deploy-selftest.sh` runs in the root repo's `pre-push` hook and in CI. It runs `preflight.sh` and `deploy.sh`
against a pretend host in a temporary folder, with stand-ins for git, Yarn, Node, systemd, curl and the user switch: no
network, no database, no real unit, no key. It also checks the units' text, and, where the submodules are checked out,
their start commands and ports.

## Never run for real

- No deploy, no first install, no rollback on a real host.
- The units were checked with `systemd-analyze verify` and `systemd-analyze security --offline`, and most of their
  restrictions, `PrivateUsers=yes` among them, with Node 26 in a transient **user** unit. They have never run as system
  units: if a service cannot start, the journal names the restriction.
- That one service cannot read another's `/proc` entries was proven with `unshare -U` and user units only. On the first
  host, check it: as `qpanel`, from inside one running unit, the resource service's `/proc/<pid>/environ` must be refused.
- `systemd-run` with an `EnvironmentFile=` for the migrations and the key commands, `corepack` as the deploy user, the
  credential helper under `runuser`, and `qpanel-db-setup` against a staging or production datastore.

Do the first install as `staging`, on a host of its own, before `prod`.
