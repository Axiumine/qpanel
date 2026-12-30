# Deploying qPanel

The four services and the SPA on **one Linux host of the LAN** (ADR-020), without Docker: systemd units, nginx in front
([`nginx/README.md`](../../nginx/README.md)), PostgreSQL and Redis on the owner's servers. The decisions are in
[ADR-025](../../docs/adr/ADR-025-one-host-deploys-with-systemd.md).

Releases up to v0.4.0 have been installed on one production host with these scripts. Part of what they describe has still never
run there: see [Never run for real](#never-run-for-real).

| File | What it does |
|---|---|
| `preflight.sh <env>` | checks versions, users, folders, env and key files; changes nothing, prints no content |
| `deploy.sh <env> <tag> --commit <sha>` | builds a tagged release beside the running one (refusing a tag that names another commit than `<sha>`), switches to it, rolls back if it is not healthy |
| `systemd/*@.service` | one unit per service; the instance name is the environment (`…@prod`) |
| `systemd/qpanel-domain-reminders@.service`, `.timer` | once a day, mails the admin the domains about to expire ([below](#domain-expiry-reminders)) |
| `uninstall.sh <env> [--yes]` | removes the units and the releases; keeps the env files, the keys and the data ([below](#uninstall)) |
| `lib.sh` | shared by these and by [`../rotate/`](../rotate/README.md) |

`<env>` is `prod`; the scripts also accept `staging`, which has no server (ADR-074). One host runs one environment: ports, folders and the SPA's root are not per environment.

## The host

| Path | Owner, mode | Holds |
|---|---|---|
| `/opt/qpanel-ops` | root | a checkout of this repo: **the only place root runs scripts from** |
| `/opt/qpanel-node` | root | Node 26 and corepack |
| `/opt/qpanel` | `qpanel-deploy` 755 | `releases/<UTC stamp>-<tag>/`, and `current`, a link to the running one |
| `/srv/qpanel-admin` | `qpanel-deploy` 755 | `releases/<name>/`, and `dist`, the link nginx serves |
| `/var/lib/qpanel-deploy` | `qpanel-deploy` 700 | at most a `.yarnrc.yml` with registry settings; **no credential** (S-09) |
| `/etc/qpanel/<env>` | root 700 | `shared.env`, one file per service, `migrator.env`; each root 600 |
| `/etc/qpanel/keys/<env>` | `qpanel-resource` 700 | `master-key.json` and `master-key-backup.env`, each `qpanel-resource` 600 |
| `/var/lib/qpanel-ops` | root | the lock, and what a rotation remembers between two steps |
| `/var/backups/qpanel-keyring` | `qpanel-resource` 700 | encrypted key ring backups, until they are taken offline |

| User | Is | May |
|---|---|---|
| `qpanel-public` | the public authorization service | read the release |
| `qpanel-refresh` | the admin authenticated authorization service | read the release |
| `qpanel-resource` | the admin authenticated resource service, and the key commands | read the release, read the key ring |
| `qpanel-logout` | the logout service | read the release |
| `qpanel-reminders` | the daily domain expiry reminder | read the release |
| `qpanel-deploy` | git, Yarn, the builds, the migrations | write `/opt/qpanel` and `/srv/qpanel-admin` |
| root | `preflight.sh`, `deploy.sh`, the rotation scripts | restart units, change user |

- Build scripts and dependencies run as `qpanel-deploy`, never as root, so root never runs a file that user can change:
  not the ops scripts, not Node.
- A service cannot write its own code.
- **Each unit has a system user of its own** ([ADR-066](../../docs/adr/ADR-066-one-system-user-per-service.md)): no
  service can signal, stop or read another, and only the resource service's user may read the key folder. The units keep a
  user namespace of their own (`PrivateUsers=yes`) and Node keeps `--disable-sigusr1` as a second wall: the key commands run
  as the resource service's user, and no signal may open an inspector in one. Do not remove either setting.
- ⚠️ Whoever controls `qpanel-deploy` controls the code the services run, and with it, at the next restart, the key.
  Care for that account and its tokens as for the key.
- Env files are read by **systemd**, as root, and handed to the process. No script reads a value, and the units remove
  from each service what it does not read (`UnsetEnvironment=`): the master key path from all but the resource service,
  `KEYGRIP_KEK` from the resource service, `SESSION_SIGNING_KEY` from the resource and logout services (the two that only read a session
  and hold the public `SESSION_VERIFY_KEY`: ADR-053), the database URL from logout, the migrator URL and the backup role's URL
  (`DATABASE_BACKUP_URL`, ADR-030) from every one. The preflight refuses an env file of a service that sets either of the two.

## Other folders

The table above is the default layout. A host that keeps qPanel elsewhere (a web server that holds all its sites under one
folder, for example) changes three things: what the scripts are told, the units and nginx.

| Variable | Default | Holds | Change with it |
|---|---|---|---|
| `QPANEL_ROOT` | `/opt/qpanel` | `releases/`, `current` | the units' `WorkingDirectory`, by a drop-in |
| `QPANEL_WEB_ROOT` | `/srv/qpanel-admin` | `releases/`, `dist` | `root` in the nginx vhost: `<that folder>/dist` |
| `QPANEL_CERT_DIR` | `/etc/nginx/certs` | `qpanel.crt`, `qpanel.key` | the two paths in `nginx/snippets/tls-certificate.conf` |

The folders have the owners and modes of the table above, and the certificate's key is root's, mode 600.

⚠️ Keep the first two out of `/home`, `/root`, `/run/user`, `/tmp` and `/var/tmp`: the units hide these from a service
(`ProtectHome`, `PrivateTmp`).

**The scripts** read the variables from their environment (`lib.sh` lists the others), and `sudo` drops the caller's. A run
without them works on the default folders, so keep them in one place: a wrapper of root's, `/usr/local/sbin/qpanel-ops`,
mode 755:

```sh
#!/bin/sh
# qpanel-ops <script under ops/> <arguments…>: runs an ops script with the folders of this host.
set -eu
script=$1
shift
case $script in
deploy/deploy.sh | deploy/preflight.sh | deploy/uninstall.sh | rotate/master-key.sh | rotate/keygrip.sh) ;;
*)
	echo "qpanel-ops: unknown script: $script" >&2
	exit 64
	;;
esac
export QPANEL_ROOT='/var/www/<site>/app' QPANEL_WEB_ROOT='/var/www/<site>/web' QPANEL_CERT_DIR='<certificate folder>'
# Only if root's PATH does not find the nginx that serves the site (preflight runs `nginx -v`):
# export PATH="<folder of nginx>:$PATH"
exec "/opt/qpanel-ops/ops/$script" "$@"
```

```bash
sudo qpanel-ops deploy/deploy.sh prod v1.1.0 --commit <sha>
sudo QPANEL_RELEASE='/var/www/<site>/app/releases/<name>' qpanel-ops rotate/master-key.sh prod mint
```

**The units** name `/opt/qpanel`. Do not edit them: `preflight.sh` and `deploy.sh` compare them with the repo's. Give each
service unit, the reminder's included, a drop-in (the timer needs none). It stays when a changed unit is installed again:

```bash
root='/var/www/<site>/app'    # QPANEL_ROOT
for unit in qpanel-public-authorization qpanel-admin-authenticated-authorization \
	qpanel-admin-authenticated-resource qpanel-authenticated-logout qpanel-domain-reminders; do
	code=$unit
	[ "$unit" != qpanel-domain-reminders ] || code=qpanel-admin-authenticated-resource    # it runs that service's code
	sudo install -d -m 755 "/etc/systemd/system/$unit@.service.d"
	printf '[Service]\nWorkingDirectory=%s/current/BEs/%s\n' "$root" "$code" |
		sudo tee "/etc/systemd/system/$unit@.service.d/10-folders.conf" > /dev/null
done
sudo systemctl daemon-reload
```

In the rest of this file, read your folders for `/opt/qpanel` and `/srv/qpanel-admin`, and `sudo qpanel-ops deploy/…` or
`sudo qpanel-ops rotate/…` for `sudo ops/…`.

## First deploy

Run on the service host. The examples say `prod` and `v1.0.0`. A release is a **tag of this repo** (`v<major>.<minor>.<patch>`),
which pins every submodule; create and push it before the first step.

### 1. Packages and Node

```bash
sudo apt install git curl age nginx util-linux gnupg iproute2
curl -fsSLO https://nodejs.org/dist/v26.15.1/node-v26.15.1-linux-x64.tar.xz
curl -fsSLO https://nodejs.org/dist/v26.15.1/SHASUMS256.txt
curl -fsSLO https://nodejs.org/dist/v26.15.1/SHASUMS256.txt.sig
```

⚠️ **The checksum list comes from the origin of the tarball, so it proves nothing by itself** (S-32): whoever can replace one can replace
the other. Verify the list's signature first, against Node's release keys taken from **another origin**: the `nodejs/release-keys`
repository on GitHub (its `gpg-only-active-keys/` folder), whose fingerprints are also printed in the README of `nodejs/node`. Compare the
fingerprint of the key that signed with that README before you trust it, then:

```bash
gpg --no-default-keyring --keyring ./node-release-keys.kbx --verify SHASUMS256.txt.sig SHASUMS256.txt   # "Good signature", a fingerprint you checked
sha256sum -c --ignore-missing SHASUMS256.txt
sudo install -d -m 755 /opt/qpanel-node
sudo tar -xJf node-v26.15.1-linux-x64.tar.xz -C /opt/qpanel-node --strip-components=1 --no-same-owner --no-same-permissions
```

Node 26 ships no corepack. It is installed as root, so it is **pinned**, built without install scripts, and checked against the integrity
npm published for that version (read it from your own PC with `npm view corepack@0.37.0 dist.integrity`; today it is
`sha512-UUwGVbTx7z3torUdJiXulXyhbU5T1KCpXamE5ol0COoO17+brpf26jy5ehZvG0Lo4tj2KRI1/c7oQkhYGWrTiw==`). Raise the version on purpose, here and in
this line, never with a floating tag:

```bash
sudo env PATH=/opt/qpanel-node/bin:/usr/bin:/bin npm view corepack@0.37.0 dist.integrity    # the line above, or stop
sudo env PATH=/opt/qpanel-node/bin:/usr/bin:/bin npm install -g --ignore-scripts corepack@0.37.0
sudo env PATH=/opt/qpanel-node/bin:/usr/bin:/bin corepack enable
```

nginx must be 1.25.1 or later. The first deploy lets corepack download Yarn 4.18.1, so the host needs outbound HTTPS.

### 2. Users and folders

```bash
for user in qpanel-public qpanel-refresh qpanel-resource qpanel-logout qpanel-reminders; do
	sudo useradd --system --user-group --home-dir /nonexistent --shell /usr/sbin/nologin "$user"
done
sudo useradd --system --create-home --home-dir /var/lib/qpanel-deploy --shell /usr/sbin/nologin qpanel-deploy
sudo chmod 700 /var/lib/qpanel-deploy
sudo install -d -o qpanel-deploy -g qpanel-deploy -m 755 /opt/qpanel /opt/qpanel/releases /srv/qpanel-admin /srv/qpanel-admin/releases
sudo install -d -m 755 /etc/qpanel /etc/qpanel/keys
sudo install -d -m 700 /etc/qpanel/prod
sudo install -d -o qpanel-resource -g qpanel-resource -m 700 /etc/qpanel/keys/prod /var/backups/qpanel-keyring
```

### 3. Credentials of the deploy user (the owner's)

| What | How |
|---|---|
| nothing for GitHub: the repos are public, so the clone is anonymous (S-09) | no `gh` login, no token. `gh auth login --insecure-storage` leaves a read-write token in clear in the deploy user's home, and that user runs the dependency install scripts of every release |
| nothing for npm: `@axiumine/qpanel-common` and `@axiumine/qpanel-db-setup` are public (ADR-045, ADR-048) | no `.npmrc`. The Yarn config file may exist, owned by `qpanel-deploy`, mode 600, with registry settings only (if the host installs through the LAN proxy) |

`preflight.sh` **refuses** a `~/.config/gh/hosts.yml` or an `.npmrc` in the deploy user's home, and an `npmAuthToken` or `npmAuthIdent` in its
`.yarnrc.yml`; it names the setting and never prints a value. Remove an old login with `sudo -u qpanel-deploy rm -f ~qpanel-deploy/.config/gh/hosts.yml`.
Were the repos private again, the deploy would need a read-only fine-grained token, and this table, the check and ADR-044 would change together.

### 4. The operations checkout

Root clones it, anonymously: the deploy user runs build code, so nothing root runs passes through it. The repo is public, and
`--branch` takes a tag, so check the commit the tag names (below) before you run anything from the checkout.

```bash
sudo -H git -c credential.helper= \
	clone --depth 1 --branch v1.0.0 https://github.com/Axiumine/qpanel.git /opt/qpanel-ops
```

### 5. The units

```bash
sudo install -m 644 /opt/qpanel-ops/ops/deploy/systemd/*.{service,timer} /etc/systemd/system/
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
| `shared.env` | `REDIS_IS_CLUSTER=1`, `REDIS_DB1_HOST`, `REDIS_DB1_PORT`, `REDIS_DB2_*`, `REDIS_DB3_*`, `REDIS_USERNAME=qpanel_prod`, `REDIS_PASSWORD`, `REDIS_KEY=qpanel_prod:`, `KEYGRIP_KEK`, `SESSION_SIGNING_KEY` (`openssl rand -base64 32`), `SESSION_VERIFY_KEY` (`qpanel-db-setup session-key public`), `DATABASE_URL` (role `qpanel_prod_app`), `QPANEL_MASTER_KEY_PATH=/etc/qpanel/keys/prod/master-key.json` |
| `qpanel-public-authorization.env` | `PORT=4141`, `TRUST_PROXY=1` |
| `qpanel-admin-authenticated-authorization.env` | `PORT=4142`, `TRUST_PROXY=1`, optional `DSN` |
| `qpanel-admin-authenticated-resource.env` | `PORT=4143`, `TRUST_PROXY=1`, optional mail: `SOCKETLABS_SERVER_ID`, `SOCKETLABS_SERVER_APIKEY`, `EMAIL_FROM` (all three or none), `APP_DOMAIN` (a URL, see below), `PLATFORM_NAME` |
| `qpanel-authenticated-logout.env` | `PORT=4144` |
| `migrator.env` | `DATABASE_MIGRATOR_URL` (role `qpanel_prod_migrator`); only a deploy with `--migrate` reads it |

`APP_DOMAIN` is the address of the SPA as a whole `http` or `https` URL, scheme included (`https://panel.example.test`, not
`panel.example.test`): the links in the mails are built on it, and with mail set the resource service does not start on anything else.
The preflight refuses such a value in any env file that sets it.

Every service listens on `127.0.0.1` unless `HOST` says otherwise (S-07): leave it out. The preflight refuses a `HOST` that is not the loopback, and
it reads the listening sockets (`ss`): a port of a service that something listens on at another address than the loopback is a failed check,
because a LAN host that reached it would skip nginx's LAN rule, its rate limits and its TLS, and would choose the address written to the audit rows.

What each variable means is in the services' `README.md` and `env.example`. `NODE_ENV` is set by the units, and no
`*_TEST` URL belongs on a server.

#### Secrets in Infisical (optional, ADR-040)

A host may keep `REDIS_PASSWORD`, `KEYGRIP_KEK`, `DATABASE_URL`, `DATABASE_MIGRATOR_URL` and the mail key in the owner's
Infisical instead. The files keep every other line of the table: preflight asks for them as before, and a secret they
still set wins over Infisical's and is checked as before.

In Infisical: a project, an environment with the slug `prod`, the folder `/shared`, and one folder per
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
sudo install -o qpanel-resource -g qpanel-resource -m 600 /dev/null /etc/qpanel/keys/prod/master-key-backup.env
sudoedit /etc/qpanel/keys/prod/master-key-backup.env
```

with `MASTER_KEY_BACKUP_DIR=/var/backups/qpanel-keyring`, `MASTER_KEY_AGE_RECIPIENTS` and `BACKUP_AGE_RECIPIENTS`
([`ops/backup/README.md`](../backup/README.md#keys): two identities, both kept off this host).

### 8. nginx and the firewall

Install the edge and its certificate as [`nginx/README.md`](../../nginx/README.md) says. `/srv/qpanel-admin/dist` is made
by the deploy: do not create it. The services listen on `127.0.0.1` (S-07); a **host firewall** that closes 4141 to 4144
to the network is the second line. A firewall that also filters **outbound** traffic has to let TCP and UDP through from the host to
the knock ports of the SSH servers, or sending a knock from the panel does nothing (ADR-071). The units need no change for it.

### 9. The release, the keys, the start

```bash
cd /opt/qpanel-ops
sudo ops/deploy/deploy.sh prod v1.0.0 --commit <sha> --prepare   # clone, install, build; switches nothing; prints the folder
release=/opt/qpanel/releases/<the folder it printed>
sudo QPANEL_RELEASE="$release" ops/rotate/master-key.sh prod mint     # creates the ring and backs it up
sudo QPANEL_RELEASE="$release" ops/rotate/keygrip.sh prod seed        # creates the cookie keys in Redis
sudo ops/deploy/deploy.sh prod v1.0.0 --commit <sha> --migrate   # a second build, the schema, the switch
```

**Take the key ring backup to its two offline places now** ([`MASTER-KEY.md`](../backup/MASTER-KEY.md)). Losing the ring
loses every stored secret.

Then read the one-time setup token and create the admin in the browser:

```bash
sudo journalctl -u qpanel-public-authorization@prod -n 30
```

It is printed once at every start while there is no admin; only the last one works. The journal holds it: set up the
admin straight away, after which the token is worthless.

Finally set up the nightly dumps ([`ops/backup/README.md`](../backup/README.md#nightly-dumps)) and, if the resource service
sends mail, the [expiry reminders](#domain-expiry-reminders).

## Domain expiry reminders

`qpanel-domain-reminders@<env>.timer` runs the resource service's `src/cli/domainReminders.mts` once a day
([ADR-064](../../docs/adr/ADR-064-domain-expiry-reminders.md)): one message to the admin's address listing the domains that
expire within 30, 7 or 1 days and were not reported yet for that threshold. It reads `shared.env` and the resource service's
env file, so the mail settings are written once; it gets no key and no Redis password. It needs `SOCKETLABS_SERVER_ID`,
`SOCKETLABS_SERVER_APIKEY`, `EMAIL_FROM`, `APP_DOMAIN`, the migration of `domain_reminder` and outbound HTTPS to SocketLabs.

```bash
sudo systemctl enable --now qpanel-domain-reminders@prod.timer
sudo systemctl start qpanel-domain-reminders@prod.service   # one run by hand: it sends what is due
journalctl -u qpanel-domain-reminders@prod -n 20
```

A run ends 0 when there was nothing to send or the mail was accepted, 1 when it was not (nothing is recorded, so the next
run tries again) and 2 when the run could not be done. A failed run leaves the unit failed: `systemctl --failed` names it.

## A deploy

```bash
cd /opt/qpanel-ops
sudo ops/deploy/deploy.sh prod v1.1.0 --commit <sha>                     # no new migration
sudo ops/deploy/deploy.sh prod v1.1.0 --commit <sha> --migrate           # apply the new migrations first
sudo ops/deploy/deploy.sh prod v1.1.0 --commit <sha> --skip-migrations   # a new migration file that is not to be applied now
```

**`--commit <sha>` is required** (S-31). A tag is a name, and a name can be moved, or the repo taken over. Read the commit the tag is meant to
name **on another machine than the host**, ideally one you tagged from, and give it in full (40 lower-case hex digits):

```bash
git ls-remote https://github.com/Axiumine/qpanel.git 'refs/tags/v1.1.0^{}'     # the commit of the tag, from your own PC
git -C ~/qpanel rev-parse v1.1.0^{commit}                                      # or the one you made it on
```

A tag that names anything else is refused after the clone and before anything is installed or run; the release folder is removed.

| Step | On failure |
|---|---|
| preflight, the lock | nothing changed (exit 2 or 9); a master key ring with no backup as it is now is refused here |
| clone the tag, check it is the tag, install, build | nothing switched, the new folder is removed (3, or 2) |
| with `--migrate`: `migrate status`, `migrate up` | nothing switched; the pending migrations run in one transaction (4) |
| move `current`, restart the four units one at a time, each proved by `/health` | the previous release is put back and what was restarted is restarted again (5) |
| publish the SPA: a copy, then one rename of `dist` | the same rollback (5) |
| warnings and pruning: the newest 5 releases stay, plus the running one and the one it replaced | a warning only |

- ⚠️ **Every database needs the `qpanel-db-setup` migrations up to 0.13.0 before the new services start on it**: the resource service
  selects `service.url`, `version` and `repository_url`. Deploy such a release with `--migrate`, never `--skip-migrations`, and run
  `migrate up` on a development or testing database too.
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
| 2 | refused before anything was switched (preflight, not a tag, a tag that names another commit than `--commit`, migrations not decided) |
| 3 | checkout, install or build failed |
| 4 | migration failed |
| 5 | a service did not come back healthy, or the SPA could not be published; the previous state is back |
| 6 | **the rollback failed too**: look at the units and at `/opt/qpanel/current` now |
| 9 | another deploy or rotation is running |

### The version the SPA shows

The SPA shows the installed release, such as `v1.1.0`, beside the qPanel name. Nothing is to be set: the deploy builds it with
`VITE_APP_VERSION=<tag>`, the tag given to `deploy.sh`, whatever the caller's environment says.

- A deploy is only ever of a tag (a commit with no tag is refused: tag it first), so a deployed SPA has a version.
- Going back to an earlier tag shows that tag. A release from before this one shows none.
- The scripts that run are the operations checkout's: the version shows from the first deploy after
  [that checkout is updated](#updating-the-scripts).
- A build made by hand shows no version unless `VITE_APP_VERSION` is a release tag.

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
sudo ops/deploy/deploy.sh prod v1.0.0 --commit <sha>
```

⚠️ **Migrations are never reverted**, by a rollback or by anything here. The older code then runs on the newer schema,
which is safe only when the migration was additive. If it was not, fix forward with a new release. Restoring the dump
made before the migration loses everything written since
([`ops/backup/README.md`](../backup/README.md#recovering-an-environment)). `migrate down` is not a production tool.

A rollback also leaves keys alone. A release older than a key rotation reads the current ring and key set.

⚠️ **Name the four units, never a pattern** such as `qpanel-*`: `systemctl` matches a pattern against the units it has
loaded only, so a stopped unit, or a failed one after `reset-failed`, is skipped without a word, and a `restart` can start
nothing.

If a rollback failed (exit 6), look at the units:

```bash
systemctl status qpanel-public-authorization@prod qpanel-admin-authenticated-authorization@prod \
	qpanel-admin-authenticated-resource@prod qpanel-authenticated-logout@prod
```

Read `journalctl -u <unit>`, then point the link at a release that worked and restart:

```bash
sudo -u qpanel-deploy ln -sfn /opt/qpanel/releases/<name> /opt/qpanel/current
# A unit that kept failing is refused a start until it is reset. "Unit … not loaded" here means it had nothing to reset.
sudo systemctl reset-failed qpanel-public-authorization@prod qpanel-admin-authenticated-authorization@prod \
	qpanel-admin-authenticated-resource@prod qpanel-authenticated-logout@prod
sudo systemctl restart qpanel-public-authorization@prod qpanel-admin-authenticated-authorization@prod \
	qpanel-admin-authenticated-resource@prod qpanel-authenticated-logout@prod
```

The SPA's link, `/srv/qpanel-admin/dist`, points at `releases/<name>` in the same way.

## Uninstall

```bash
cd /opt/qpanel-ops
sudo ops/deploy/uninstall.sh prod         # says what it would remove, changes nothing
sudo ops/deploy/uninstall.sh prod --yes
```

It stops and disables the units, removes their files and drop-ins, and removes the releases of the services and of the SPA.
It can be run again after a failure. It keeps everything that holds data or that other sites may use. Remove those by hand,
in this order, only when the panel will not come back:

1. ⚠️ **Data.** `/etc/qpanel` holds the env files and the master key ring, `/var/backups/qpanel-keyring` its backups. Without
   the ring no stored secret, in the database or in a dump, can be read again. Then the database, its roles and the Redis
   user on their servers ([`postgres.md`](../../BEs/qpanel-db-setup/docs/postgres.md),
   [`redis.md`](../../BEs/qpanel-db-setup/docs/redis.md)).
2. **The edge**, when this host's nginx serves qPanel: `sudo rm /etc/nginx/sites-enabled/qpanel.conf`, restore
   `/etc/nginx/nginx.conf.dist` if the edge replaced `nginx.conf`, then `sudo nginx -t && sudo systemctl reload nginx`.
3. **The host**: `userdel` for the six users of [the host](#the-host), then `/opt/qpanel`, `/srv/qpanel-admin`,
   `/var/lib/qpanel-ops`, `/opt/qpanel-node`, `/opt/qpanel-ops` and, if you wrote it, `/usr/local/sbin/qpanel-ops`. The
   nightly dumps are removed as [`ops/backup/README.md`](../backup/README.md) set them up.

## Updating the scripts

Root runs `ops/` from `/opt/qpanel-ops`, not from the release, so a release cannot change what root runs. When a deploy
says that `ops/` or a unit differs, read the change, then:

```bash
cd /opt/qpanel-ops
sudo -H git -c credential.helper= fetch --depth 1 origin tag v1.1.0
sudo git diff HEAD v1.1.0 -- ops
sudo git checkout --detach v1.1.0
sudo install -m 644 ops/deploy/systemd/*.{service,timer} /etc/systemd/system/    # if a unit changed
sudo systemctl daemon-reload                                            # then restart the units that changed
```

## Day to day

```bash
systemctl status qpanel-public-authorization@prod qpanel-admin-authenticated-authorization@prod \
	qpanel-admin-authenticated-resource@prod qpanel-authenticated-logout@prod
journalctl -u qpanel-admin-authenticated-resource@prod -f
sudo /opt/qpanel-ops/ops/deploy/preflight.sh prod
readlink /opt/qpanel/current
```

A unit that fails five times in five minutes stays down: fix the cause, `systemctl reset-failed <unit>`, start it. The
deploy and rotation scripts reset it themselves before each restart they make.

Node is upgraded by replacing `/opt/qpanel-node` (same steps as the first install, in an empty folder) and restarting the
units.

## Tests

Three self-tests run in the root repo's CI, at the same time: `scripts/deploy-preflight-selftest.sh`,
`scripts/deploy-selftest.sh` and `scripts/deploy-rollback-selftest.sh`. Between them they run `preflight.sh`, `deploy.sh`
and `uninstall.sh` against a pretend host in a temporary folder, with stand-ins for git, Yarn, Node, systemd, curl and the
user switch: no network, no database, no real unit, no key. The preflight one also checks the units' text, and, where the
submodules are checked out, their start commands and ports.

## Never run for real

On the one production host these have run for real: the first install, updates with `--migrate` up to v0.4.0, the four units as
system units and, checked on 2026-12-28, that a service cannot read or signal another one or list the key folder, the Node
binary against Node's signed checksums, the 429 on repeated requests to the login endpoint and the tunnel of the SPA's error
reports.

These have not run there, or no run of them is recorded:

- a rollback to an earlier release, and both key rotations;
- a restore drill of a production dump ([`ops/backup/README.md`](../backup/README.md));
- `uninstall.sh`;
- the reminder unit and its timer, and any mail: the host has no mail settings yet.

There is no staging server (ADR-074), so the first run of each of these is its rehearsal: take a backup first.
