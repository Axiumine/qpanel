# qPanel

<p align="center">
  <img src="docs/images/logo.svg" alt="qPanel logo" width="160" height="160">
</p>

[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/Axiumine/qpanel/badge)](https://scorecard.dev/viewer/?uri=github.com/Axiumine/qpanel)
[![OpenSSF Best Practices](https://www.bestpractices.dev/projects/17444/badge)](https://www.bestpractices.dev/projects/17444)

Back office for a web agency. One admin keeps, in one place:

- the agency's **clients**: company data, certified email (PEC), billing data, contact person, notes;
- their **domains** (registrar, expiry date, holder, price, invoice frequency and payment terms), **subdomains**, and
  the **services** running on each subdomain, optionally priced the same way;
- the **datacenters** the agency runs in and the **database instances** there (MongoDB, Redis,
  PostgreSQL, MySQL, Neo4j, Qdrant), with server parameters and the management accounts of each one;
- the **servers** of each datacenter, with how each is reached over **SSH**: address, port knocking, jump host, and its
  users with their passwords, keys and ready-to-copy commands;
- the **application databases** each subdomain uses, with their credentials and every connection-string
  format ready to copy, for `development`, `testing`, `staging` and `production`;
- **statistics**: global, per client and per database engine.

> **Status (2026-11-29): the application is built and on `main`; nothing has been deployed to a server yet.** The
> first deploy, key rotation and restore drill on a real host are still to be done.

## Features

| Area | What it does |
|---|---|
| First run | No admin yet → setup form: email, password and the one-time setup token printed by the server |
| Session | Login, "remember me", logout, silent token refresh |
| Account | Change password; change email with a confirmation link sent through SocketLabs |
| Registrars | Name, icon, website |
| Clients | Legal and trading name, VAT number, tax code, address, PEC, SDI code, billing data, contact name and phone; timestamped notes |
| Client page | Every domain the client holds, with its subdomains, services and databases |
| Domains | Name, registrar, expiry date, holder (a client), price in EUR with invoice frequency and payment terms; expiry warnings |
| Subdomains | Optional, per domain, each tagged with an environment; `@` is the domain itself. Added with its services and database users in one step |
| Services | Optional, per subdomain: name, optional server and address (IP or `localhost`), optional port, optional price (with invoice frequency and payment terms), notes. Server, address and port are unique together |
| Datacenters | Name, provider (from the list in Settings), region, notes, and their servers |
| Datacenter providers | Kept in Settings: name, and optionally website, user name, password, logo and map colour |
| SSH access | Per server: host and port, port knocking with ordered ports, jump host; any number of users, each with ordered ways to log in (public key, password, one-time code), every way with its own password, one-time secret and note, and keys (key file, security key or passkey, certificate); the knock, `ssh` and `~/.ssh/config` commands ready to copy |
| Database instances | Per datacenter, any number of the same engine; standalone or multi-node (replica set, cluster), nodes may span datacenters; each serves one or more environments |
| Management accounts | Per instance: username, password, engine-specific roles (e.g. `root`, `userAdminAnyDatabase`, `SUPERUSER`); a Qdrant account is a named API key |
| Application databases | Per subdomain: instance, database name, user, password, roles, environment; each subdomain shows its databases, and each database the subdomains that use it |
| Connection helpers | Every way to write the connection data, plus the script that creates the database and its user |
| Statistics | Totals, expiring domains, yearly fees (price × invoices per year, a one-off counted once), instances per engine, databases and their users per engine and environment (an instance that serves several is counted as shared) |

### Connection helpers

| Engine | Formats generated |
|---|---|
| MongoDB | `mongodb://` URI (multi-host, `replicaSet`, `authSource`, `tls`), `mongodb+srv://`, `mongosh` URI and flag forms, Node driver, Mongoose, Compass, env vars, `createUser` script |
| PostgreSQL | `postgresql://` URI, keyword/value DSN, `psql` command, `PG*` env vars, JDBC, `pg` config, `CREATE ROLE` / `CREATE DATABASE` / `GRANT` script |
| MySQL | `mysql://` URI, `mysql` CLI, JDBC, `mysql2` config, env vars, `CREATE DATABASE` / `CREATE USER` / `GRANT` script |
| Redis | `redis://` and `rediss://` URIs with user and db index, `redis-cli` command, Sentinel form, node-redis and ioredis config, `ACL SETUSER` script |
| Neo4j | `neo4j://` and `neo4j+s://` URIs, `cypher-shell` command, Node driver, env vars, Cypher database, user and role script |
| Qdrant | REST URL, `curl` with the `api-key` header, `@qdrant/js-client-rest` config, env vars, collection script |

Passwords are percent-encoded inside URIs and stay masked until revealed. Copy puts the real password on the clipboard
while the screen stays masked (ADR-035). A MongoDB instance with an SRV host shows the connections without it too.

## Architecture

The layout and stack follow the reference project `fullstack-marketplace-blueprint`: several git repos
tracked as submodules of this parent, backend services split on tier × concern, one shared npm library,
one migrations repo, one SPA. All repos are public, in the `Axiumine` GitHub org ([ADR-044](./docs/adr/ADR-044-the-eight-repositories-are-public.md)).

```
browser ──> nginx (443) ─────────┬─> /public-authorization                 4141  setup, login, confirm email
                                 ├─> /admin-authenticated-authorization    4142  refresh
                                 ├─> /admin-authenticated-resource         4143  domain GraphQL, reveal, stats
                                 ├─> /logout                               4144  logout
                                 └─> qpanel-admin SPA (static; dev 3141)
services ──> PostgreSQL (app data, encrypted secrets)   Redis (sessions, rate limits, one-shot tokens)
```

| Repo | Purpose |
|---|---|
| `BEs/qpanel-common` | Shared lib: Kysely DB types, envelope encryption, session and rate-limit helpers, connection-string builders |
| `BEs/qpanel-db-setup` | PostgreSQL migrations, seed, master-key rotation and recovery CLIs |
| `BEs/qpanel-public-authorization` | Setup, login, email-change confirmation |
| `BEs/qpanel-admin-authenticated-authorization` | Refresh token lifecycle |
| `BEs/qpanel-admin-authenticated-resource` | All domain queries and mutations |
| `BEs/qpanel-authenticated-logout` | Logout |
| `qpanel-admin` | React SPA |
| `nginx/` | Edge configuration — a folder of this root repo, not a submodule |

qPanel runs on a PC or a server of the LAN and is never exposed to the internet (ADR-020); amounts are in EUR
only (ADR-019).

No Docker in development or production (CI test databases are the one exception): qPanel runs against
PostgreSQL and Redis servers that are already deployed. Each environment (`dev` and
`test` on the development PC, `prod`) has its own PostgreSQL database and roles (`qpanel_dev`,
`qpanel_test`, `qpanel_prod`), and in the Redis Cluster an ACL user limited to its own
keys (`qpanel_dev`, which the tests share, `qpanel_prod`). Guides: `BEs/qpanel-db-setup/docs/postgres.md` and `redis.md`.

### Stack

| Layer | Choice |
|---|---|
| Runtime | Node 26.15.1, Yarn 4.18.1 (`node-modules` linker), ESM, TypeScript 6 strict |
| Backend | Koa 3, Apollo Server 6, graphql 17, `@axiumine/koa-utils` ^12 |
| Data | PostgreSQL + `pg` + Kysely; Redis 7 via `redis` 6 |
| Mail | SocketLabs through `@axiumine/koa-utils` |
| Frontend | React 19, Vite 8, TanStack Router and Table, urql, GraphQL Codegen, Tailwind 4, Radix, react-hook-form, zod |
| Quality | Vitest 5, Stryker 10, ESLint 10, Prettier, semgrep, trivy, Qodana, OpenSSF Scorecard |

## Security model

qPanel stores production root passwords, so the bar is higher than for an ordinary back office.

- **Encryption at rest**: every secret is encrypted in the application with AES-256-GCM and a per-secret
  data key, wrapped by a master key kept in a file outside the database (`QPANEL_MASTER_KEY_PATH`).
  A database dump alone reveals nothing. The master key can be rotated.
- **Reveal on demand**: lists never carry plaintext. Revealing a secret is a separate, rate-limited call
  that is written to the audit log. Copying a password is such a call.
- **Audit log**: logins, failed logins, reveals and every change, append-only.
- **Sessions**: opaque tokens in Redis; refresh token in an httpOnly, `SameSite=Strict`, `Secure` cookie;
  access token in memory only.
- **First run** requires the setup token printed by the server, so the first visitor cannot claim the
  instance.
- **Backups** ([`ops/backup/`](./ops/backup/README.md)): nightly encrypted dumps, and the master key backed up
  separately, for another recipient; without the key the secrets are lost for good. A quarterly restore drill
  proves that the two work together.

## Getting started

### Clone

qPanel is this parent repo plus seven submodules (the table above), so clone it with `--recurse-submodules`:

```bash
git clone --recurse-submodules https://github.com/Axiumine/qpanel.git qPanel
cd qPanel
./scripts/bootstrap.sh    # puts every submodule on `main` and arms the git hooks in all 8 repos
```

Cloned without the flag, or after a pull that moved a submodule's pointer, fetch the pinned commits with:

```bash
git submodule update --init --recursive
```

- **The protocol follows the parent.** `.gitmodules` holds relative URLs (`../qpanel-common.git`), so every submodule is fetched
  the way you cloned the parent: over HTTPS above, over SSH if you clone `git@github.com:Axiumine/qpanel.git`.
- **A submodule starts on a detached HEAD**, at the commit the parent pins. `bootstrap.sh` switches it to `main`; do that
  before you commit anything in a submodule, or the commit is reachable from nothing.
- **`core.hooksPath` is local git config**, so a fresh clone has every gate off until `bootstrap.sh` has run.
- **`yarn install` in a service or in `qpanel-admin`** needs `@axiumine/qpanel-common` (public), and a service with
  tests against the schema also `@axiumine/qpanel-db-setup` (public too): see [Package registry](#package-registry).

### Set up

```bash
cp env.shared.example .env.shared             # your values: Redis password, KEYGRIP_KEK, master key path, DATABASE_URL(_TEST)
cp envrc .envrc && direnv allow               # loads .env.shared into every shell under the root
git submodule foreach 'cp -n env.example .env'   # then fill each repo's own keys
# once per environment, as PostgreSQL superuser: roles, database, schema, privileges (dev and test here)
psql "host=<postgres-host> port=5432 dbname=postgres user=postgres sslmode=disable" -v env=dev -f BEs/qpanel-db-setup/sql/bootstrap.sql
psql "host=<postgres-host> port=5432 dbname=postgres user=postgres sslmode=disable" -v env=test -f BEs/qpanel-db-setup/sql/bootstrap.sql
# once per environment: its ACL user on every Redis Cluster node (qpanel_dev here)
BEs/qpanel-db-setup/redis/bootstrap-acl.sh dev <admin-user> <host:port> [<host:port> ...]
(cd BEs/qpanel-db-setup && yarn install && yarn master-key mint --path <master key file> && yarn migrate:up)   # mint writes a new ring, version 1
# each service and qpanel-admin: yarn install && yarn dev
```

Open `http://127.0.0.1:3141`, paste the setup token from the `qpanel-public-authorization` log, and
choose the admin email and password.

## Package registry

`@axiumine/qpanel-common` and `@axiumine/qpanel-db-setup` are public npmjs packages
([ADR-045](./docs/adr/ADR-045-qpanel-common-is-a-public-package.md), [ADR-048](./docs/adr/ADR-048-qpanel-db-setup-is-a-public-package.md)). Installs on the LAN go through a Verdaccio proxy
(`http://<proxy-host>:4873`). A release is published straight to npmjs by pushing its tag `v<version>`:
`release.yml` publishes with npm trusted publishing, no token and no one-time code
([ADR-027](./docs/adr/ADR-027-releases-by-trusted-publishing.md)). No registry URL or token is ever committed.

| Where | What it holds |
|---|---|
| repo `.yarnrc.yml` | `nodeLinker: node-modules`, `enableScripts: false`, `enableTelemetry: false` — nothing else |
| `~/.yarnrc.yml` (each machine) | `npmRegistryServer: "http://<proxy-host>:4873"`, `unsafeHttpWhitelist: [<proxy-host>]` |
| Verdaccio config | npmjs uplink, no token: both packages are public |

No npm token is stored on GitHub. CI runs on `runner4`, the owner's dedicated CI server (ADR-114). On GitHub-hosted runners
instead: the two jobs of a release that build and publish a package, the OpenSSF Scorecard job, and some jobs of a pull request
from a fork. `runner4` does not reach
the LAN: jobs install straight from npmjs, with no token, and start their test
PostgreSQL and Redis in Docker containers of their own. The local git hooks run the light ones: tests run in CI once, on the pull request
([ADR-096](./docs/adr/ADR-096-the-tests-run-once-on-the-pull-request.md)), mutation testing on a `v*`
tag ([ADR-068](./docs/adr/ADR-068-heavy-checks-run-at-a-release-tag.md)).

A change that only adds or edits Markdown runs no gate and no CodeQL analysis, on a pull request and on `main`, in all
eight repositories; the required checks still report. A `*.md` that a gate reads (under `src/`, `test/`, `migrations/`,
`sql/` or `redis/`, or a new root `README*` or `LICENSE*`) runs everything, as does anything in doubt
([ADR-085](./docs/adr/ADR-085-markdown-only-changes-run-no-gate.md)).

## Environment keys

Names only. Values live in gitignored files, never in git. Two layers:

- `.env.shared` at the root, from the committed `env.shared.example`, loaded into every shell by direnv
  (`envrc`). It holds only the keys whose value is the same in every repo that reads them.
- `.env` in each repo, from that repo's committed `env.example`. It holds the repo's own keys and lists
  the shared ones commented out, for processes direnv does not reach (systemd, IDE).

A linked git worktree needs no copy of a repo's `.env`: when it has none, the hooks and the tests
read the one of that repo's main working tree ([ADR-029](./docs/adr/ADR-029-a-worktree-reads-the-main-trees-env-file.md)).

A service may read its variables from the owner's Infisical at boot (ADR-040); the tests and the hooks do not. Qodana runs
once per release, in CI, and `QODANA_TOKEN` lives in Infisical only, read by that job with its GitHub OIDC token
([ADR-057](./docs/adr/ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md)).

The Redis names are fixed by `@axiumine/koa-utils`, whose session middleware opens its own client.

| Key | Layer | Used by |
|---|---|---|
| `REDIS_IS_CLUSTER`, `REDIS_DB1..3_HOST`, `REDIS_DB1..3_PORT`, `REDIS_USERNAME`, `REDIS_PASSWORD`, `REDIS_KEY` | shared | all services, db-setup (Redis Cluster, ACL user `qpanel_<env>`, prefix `qpanel_<env>:`) |
| `KEYGRIP_KEK` | shared | public-authorization, admin-authenticated-authorization, logout, db-setup |
| `QPANEL_MASTER_KEY_PATH` | shared | resource service, db-setup |
| `DATABASE_URL`, `DATABASE_URL_TEST` | shared | public-authorization, resource service (role `qpanel_<env>_app`; `_TEST`: `qpanel_test_app`, a developer's machine only) |
| `DATABASE_MIGRATOR_URL`, `DATABASE_MIGRATOR_URL_TEST` | db-setup `.env` only | migrations (role `qpanel_<env>_migrator`; `_TEST`: `qpanel_test_migrator`, a developer's machine only) |
| `DATABASE_BACKUP_URL` | the backup host's settings file only | [`ops/backup/backup.sh`](./ops/backup/README.md) (role `qpanel_<env>_backup`, read-only) |
| `SOCKETLABS_SERVER_ID`, `SOCKETLABS_SERVER_APIKEY`, `EMAIL_FROM`, `PLATFORM_NAME`, `APP_DOMAIN` | resource `.env` | email change mail |
| `PORT`, `NODE_ENV`, `DSN` | each repo | port, mode, Sentry |
| `QODANA_TOKEN` | Infisical only, folder `/<repo name>` | the release's Qodana job (ADR-057) |
| `SEED_DEMO` | db-setup `.env` | demo data |
| `VITE_GRAPHQL_ENDPOINT_*`, `VITE_SENTRY_*` | SPA `.env` | SPA (public: compiled into the bundle) |
| `VITE_APP_VERSION` | no file: [`deploy.sh`](./ops/deploy/README.md#the-version-the-spa-shows) sets it to the tag | SPA (public: the version beside its name) |

## Contributing and support

Questions, bug reports and enhancement requests go to the [issue tracker](https://github.com/Axiumine/qpanel/issues).
How to propose a change, and what a change must meet, is in [`CONTRIBUTING.md`](./CONTRIBUTING.md). Who decides:
[`docs/governance.md`](./docs/governance.md). What is planned: [`docs/roadmap.md`](./docs/roadmap.md). The
[code of conduct](./CODE_OF_CONDUCT.md) applies.

## Security

Report a vulnerability in private, as [`SECURITY.md`](./SECURITY.md) says. How qPanel protects what it stores:
[`docs/security.md`](./docs/security.md), and why those claims are believed: [`docs/assurance-case.md`](./docs/assurance-case.md).

## License

All eight repositories are AGPL-3.0-or-later ([ADR-047](./docs/adr/ADR-047-every-repository-is-agpl-3-or-later.md)), as is
`@axiumine/koa-utils`, which the services use. The full text is in [`LICENSE`](./LICENSE).
