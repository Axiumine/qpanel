# Architecture

> **Status (2026-11-27):** target design. The repos, hooks and CI exist; no service code yet. Each section
> says which phase builds it. Decisions are in [`adr/`](./adr/README.md).

## Services: tier × concern

One tier, `admin`, plus the public surface needed to set it up and log in (ADR-004).

| Repo | Kind | Port | Concern |
|---|---|---|---|
| `BEs/qpanel-common` | npm library | — | DB types, encryption, session and rate-limit helpers, connection-string builders |
| `BEs/qpanel-db-setup` | migrations | — | PostgreSQL bootstrap, schema, migrations, seed, maintenance CLIs, Redis ACL script |
| `BEs/qpanel-public-authorization` | Koa + GraphQL | 4141 | first-run setup, login, email-change confirmation |
| `BEs/qpanel-admin-authenticated-authorization` | Koa + GraphQL | 4142 | refresh token lifecycle only |
| `BEs/qpanel-admin-authenticated-resource` | Koa + GraphQL | 4143 | every domain query and mutation, `revealSecret`, statistics |
| `BEs/qpanel-authenticated-logout` | Koa + GraphQL | 4144 | logout |
| `qpanel-admin` | React SPA | 3141 | the only frontend |
| `nginx/` (root folder) | config | 443 | TLS, `Secure` cookie rewrite, rate limits, CSP (Phase 11) |

```
browser ── HTTPS ──► nginx :443 ─┬─► qpanel-admin (static build; Vite :3141 in dev)
                                 ├─► public-authorization :4141 ───────────────┐
                                 ├─► admin-authenticated-authorization :4142 ──┼──► PostgreSQL
                                 ├─► admin-authenticated-resource :4143 ───────┤
                                 └─► authenticated-logout :4144 ───────────────┴──► Redis (cluster)
```

Phase 11 writes the nginx config and fixes the paths of each service. nginx serves the LAN only: qPanel is never
exposed to the internet (ADR-020).

## Hosting (ADR-020)

qPanel runs on a PC or a server of the owner's LAN, in every environment, and is never exposed to the internet: no
port forwarding, no public DNS name, no public proxy or tunnel. Outbound traffic (mail through SocketLabs, the npm
registry) is still allowed, and the resource service sends a server's port knock to its stored SSH host when asked (ADR-071). The resource service also searches
places on `nominatim.openstreetmap.org`, and the admin's browser loads the datacenter map's tiles from `tile.openstreetmap.org` (ADR-078).

## Running it (ADR-025)

`prod` runs on one LAN host, without Docker and with no staging host before it (ADR-074): a systemd unit per service (each with a system user of its
own, sandboxed: ADR-066), a daily timer for the domain expiry reminder (ADR-064), nginx in front, env files under `/etc/qpanel/<env>/`. A release is a tag of this repo, built beside the running one by
the user `qpanel-deploy` and switched by a link; root runs [`ops/deploy/`](../ops/deploy/README.md) and
[`ops/rotate/`](../ops/rotate/README.md) from a checkout of its own. Neither has run on a real host yet.

## Datastores (ADR-002, ADR-005, ADR-015, ADR-016)

The owner's servers, shared with other projects. Hosts and addresses belong to each environment's settings, not to this file:

- **PostgreSQL 19**, a Patroni cluster (synchronous replication; clients connect to one name, `<postgres-host>:5432`, which
  follows the leader) or a plain single server. With Patroni, `pg_hba` lives in Patroni's DCS config
  (`patronictl edit-config`), never in a hand-edited file; on a plain server it is the file `pg_hba.conf`. SCRAM
  passwords, `sslmode=disable`.
- **Redis**, a cluster (port 6379 unless set otherwise), ACLs per node (saved to each node's aclfile). Services
  connect through `@axiumine/koa-utils`' client: `REDIS_IS_CLUSTER=1`, three root nodes `REDIS_DB1..3_HOST` / `_PORT`,
  `REDIS_USERNAME`, `REDIS_PASSWORD`, `REDIS_KEY`.

| Environment | Where | PostgreSQL database / roles | Redis user and prefix |
|---|---|---|---|
| `dev` | developer PC | `qpanel_dev` / `qpanel_dev_migrator`, `qpanel_dev_app`, `qpanel_dev_backup` | `qpanel_dev`, `qpanel_dev:` |
| `test` | developer PC (integration tests) | `qpanel_test` / `qpanel_test_migrator`, `qpanel_test_app`, `qpanel_test_backup` | `qpanel_dev`, `qpanel_dev:test:` |
| `prod` | to be decided (plan §8 question 5) | `qpanel_prod` / … | `qpanel_prod`, `qpanel_prod:` |

Services connect as `qpanel_<env>_app` (data access, no DDL). Only `qpanel-db-setup` connects as
`qpanel_<env>_migrator`. The nightly dump connects as `qpanel_<env>_backup`, which can only read (ADR-030). Setup
guides: `BEs/qpanel-db-setup/docs/postgres.md` and `redis.md`.

## Backups (ADR-024, ADR-030)

| What | How | Kept |
|---|---|---|
| `qpanel_<env>` | nightly `pg_dump` into `age` (`ops/backup/backup.sh`, example systemd timer) | 14 daily and 8 weekly, plus an offsite copy |
| Master key ring | after each change (`master-key-backup.sh`), for a recipient of its own | offline, two places, never pruned |
| Proof of both | quarterly `restore-drill.sh` into a scratch database | the owner's drill log |

Redis is not backed up (ephemeral state, ADR-002). Procedures: [`ops/backup/README.md`](../ops/backup/README.md).

## Auth model (ADR-006, ADR-008, ADR-009)

Phase 3 builds it; it is the blueprint's, with one admin.

- Opaque tokens in Redis, each session hash signed with Ed25519 (ADR-053). Access token in SPA memory, `Authorization: Bearer access:<uuid>`, 30–90 minutes.
- Refresh token in a signed httpOnly `SameSite=Strict` cookie (Keygrip keys wrapped by `KEYGRIP_KEK`),
  one-shot rotation with a 10-second grace window; session cap 1 day, 30 with "remember me", which the cookie's
  `Max-Age` follows (login, setup and each rotation).
- The services that read the cookie keys poll them and take a change in without a restart (ADR-065).
- No CSRF tokens: `SameSite=Strict`, Apollo `csrfPrevention`, POST-only GraphQL.
- First run: setup token printed once at boot, then `setupAdmin`.
- Status codes the SPA acts on, as in the blueprint: 498 refreshes, 401 / 412 / 499 end the session.

## Configuration

| File | Committed template | Holds |
|---|---|---|
| root `.env.shared` | `env.shared.example` | values every service shares: Redis, `KEYGRIP_KEK`, `QPANEL_MASTER_KEY_PATH`, `DATABASE_URL`, `DATABASE_URL_TEST` |
| root `.envrc` | `envrc` | direnv: loads `.env.shared`, then the repo's `.env` |
| each repo's `.env` | `env.example` | that repo's own keys; migrator URLs only in `qpanel-db-setup` |

None of these files is ever committed, read aloud or printed: key names only. A service host uses none of them: its
values are in `/etc/qpanel/<env>/`, read by systemd ([`ops/deploy/README.md`](../ops/deploy/README.md#7-env-files-the-owners)).

Optionally, a service or a `qpanel-db-setup` command takes the variables it reads and that those files leave unset from the
owner's Infisical, once, as it starts: the files then hold the five `INFISICAL_*` settings, and the master key stays a file
([ADR-040](adr/ADR-040-service-secrets-may-come-from-infisical.md)). The tests and the hooks no longer read it
([ADR-057](adr/ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md)); the release's Qodana job reads
`QODANA_TOKEN` from it with its GitHub OIDC token.

## Code layout per service

Phase 3 fixes it, following the blueprint's resolver layout (`docs/architecture.md` §Resolver layout there).

## CI and gates (ADR-011, ADR-014)

`.githooks/` in every repo and `.github/workflows/gates.yml` run the same gates; CI runs only on `runner4`, the
owner's dedicated CI server (ADR-114), with PostgreSQL and a three-master Redis cluster in Docker containers each job starts and removes (ADR-099).
