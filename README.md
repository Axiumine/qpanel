# qPanel

Back office for a web agency. One admin keeps, in one place:

- the agency's **clients**: company data, certified email (PEC), billing data, contact person, notes;
- their **domains** (registrar, expiry date, holder, yearly fee), **subdomains**, and the **services**
  running on each subdomain;
- the **datacenters** the agency runs in and the **database instances** there (MongoDB, Redis,
  PostgreSQL, MySQL), with server parameters and the management accounts of each one;
- the **application databases** each subdomain uses, with their credentials and every connection-string
  format ready to copy, for `development`, `testing`, `staging` and `production`;
- **statistics**: global, per client and per database engine.

> **Status (2026-11-25): repos created, no code yet.** This README describes the target.

## Features

| Area | What it does |
|---|---|
| First run | No admin yet → setup form: email, password and the one-time setup token printed by the server |
| Session | Login, "remember me", logout, silent token refresh |
| Account | Change password; change email with a confirmation link sent through SocketLabs |
| Registrars | Name, icon, website |
| Clients | Legal and trading name, VAT number, tax code, address, PEC, SDI code, billing data, contact name and phone; timestamped notes |
| Client page | Every domain the client holds, with its subdomains, services and databases |
| Domains | Name, registrar, expiry date, holder (a client), yearly fee; expiry warnings |
| Subdomains | Optional, per domain, each tagged with an environment |
| Services | Optional, per subdomain: name, optional port, notes |
| Datacenters | Name, provider, region, notes |
| Database instances | Per datacenter, any number of the same engine; standalone or multi-node (replica set, cluster), nodes may span datacenters |
| Management accounts | Per instance: username, password, engine-specific roles (e.g. `root`, `userAdminAnyDatabase`, `SUPERUSER`) |
| Application databases | Per subdomain: instance, database name, user, password, roles, environment |
| Connection helpers | Every way to write the connection data, plus the script that creates the database and its user |
| Statistics | Totals, expiring domains, yearly fees, instances and databases per engine and environment |

### Connection helpers

| Engine | Formats generated |
|---|---|
| MongoDB | `mongodb://` URI (multi-host, `replicaSet`, `authSource`, `tls`), `mongodb+srv://`, `mongosh` URI and flag forms, Node driver, Mongoose, Compass, env vars, `createUser` script |
| PostgreSQL | `postgresql://` URI, keyword/value DSN, `psql` command, `PG*` env vars, JDBC, `pg` config, `CREATE ROLE` / `CREATE DATABASE` / `GRANT` script |
| MySQL | `mysql://` URI, `mysql` CLI, JDBC, `mysql2` config, env vars, `CREATE DATABASE` / `CREATE USER` / `GRANT` script |
| Redis | `redis://` and `rediss://` URIs with user and db index, `redis-cli` command, Sentinel form, node-redis and ioredis config, `ACL SETUSER` script |

Passwords are percent-encoded inside URIs and stay masked until revealed.

## Architecture

The layout and stack follow the reference project `fullstack-marketplace-blueprint`: several git repos
tracked as submodules of this parent, backend services split on tier × concern, one shared npm library,
one migrations repo, one SPA. All repos are private, in the `Axiumine` GitHub org.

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

No Docker in development or production (CI test databases are the one exception): qPanel runs against
PostgreSQL and Redis servers that are already deployed. It needs its own
PostgreSQL database and role, and in Redis its own logical database or ACL user (keys prefixed `qpanel:`).

### Stack

| Layer | Choice |
|---|---|
| Runtime | Node 26.13.1, Yarn 4.18.1 (`node-modules` linker), ESM, TypeScript 6 strict |
| Backend | Koa 3, Apollo Server 5, graphql 16, `@axiumine/koa-utils` 9 |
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
  that is written to the audit log.
- **Audit log**: logins, failed logins, reveals and every change, append-only.
- **Sessions**: opaque tokens in Redis; refresh token in an httpOnly, `SameSite=Strict`, `Secure` cookie;
  access token in memory only.
- **First run** requires the setup token printed by the server, so the first visitor cannot claim the
  instance.
- **Backups** must include the master key, stored separately from the database dump; without it the
  secrets are lost for good.

## Getting started

Available once the scaffolding phase is done.

```bash
git clone --recurse-submodules git@github.com:Axiumine/qpanel.git qPanel
cd qPanel
git submodule foreach 'git switch main'
cp envrc .envrc && direnv allow             # then fill .env.shared (DATABASE_URL, REDIS_*, ...)
# once, as PostgreSQL superuser: roles, databases, schema, privileges
psql "host=postgres.gio.lan port=5432 dbname=postgres user=postgres sslmode=require" -f BEs/qpanel-db-setup/sql/bootstrap.sql
# once: ACL user qpanel on every Redis Cluster node (masters and replicas)
BEs/qpanel-db-setup/redis/bootstrap-acl.sh <admin-user> <host:port> [<host:port> ...]
(cd BEs/qpanel-db-setup && yarn install && yarn key:mint && yarn migrate:up)   # key:mint writes the master key file
# each service and qpanel-admin: yarn install && yarn dev
```

Open `http://127.0.0.1:3141`, paste the setup token from the `qpanel-public-authorization` log, and
choose the admin email and password.

## Package registry

`@thedoctorweb_agency/qpanel-common` is a private npmjs package. Installs on the LAN go through the Verdaccio proxy
`http://yarnproxy.gio.lan:4873`; publishing goes straight to npmjs. No registry URL or token is ever
committed.

| Where | What it holds |
|---|---|
| repo `.yarnrc.yml` | `nodeLinker: node-modules`, `enableScripts: false`, `enableTelemetry: false` — nothing else |
| `~/.yarnrc.yml` (each machine) | `npmRegistryServer: "http://yarnproxy.gio.lan:4873"`, `unsafeHttpWhitelist: [yarnproxy.gio.lan]` |
| `~/.npmrc` (publishing machine) | `//registry.npmjs.org/:_authToken=<publish token>`, read by `npm stage publish` only; each release is then approved with 2FA (Yarn 4 ignores `.npmrc`) |
| Verdaccio config | npmjs uplink with a read-only npm token, so the proxy can fetch the private package |

No npm token is stored on GitHub. CI runs only on self-hosted runners on the owner's servers. They do not use
the LAN: they install straight from npmjs with a read-only token kept on the runner host, and start their test
PostgreSQL and Redis as Docker service containers. The same quality gates also run in the local git hooks.

## Environment keys

Names only. Values live in `.env` / `.env.shared`, never in git.

| Key | Used by |
|---|---|
| `QPANEL_MASTER_KEY_PATH` | resource service, db-setup |
| `KEYGRIP_KEK` | authorization services, logout |
| `DATABASE_URL`, `DATABASE_URL_TEST` | services (role `qpanel_app`) |
| `DATABASE_MIGRATOR_URL`, `DATABASE_MIGRATOR_URL_TEST` | db-setup only (role `qpanel_migrator`) |
| `REDIS_CLUSTER_NODES`, `REDIS_USERNAME`, `REDIS_PASSWORD` | all services (Redis Cluster, ACL user `qpanel`) |
| `SOCKETLABS_SERVER_ID`, `SOCKETLABS_SERVER_APIKEY`, `EMAIL_FROM`, `PLATFORM_NAME`, `APP_DOMAIN` | mail |
| `VITE_GRAPHQL_ENDPOINT_*` | SPA |

## License

To be decided. Note that `@axiumine/koa-utils` is AGPL-3.0-or-later.
