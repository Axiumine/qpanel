# Environments and datastores

How qPanel itself is hosted per environment, and the PostgreSQL and Redis rules a change must keep. Moved from the root `CLAUDE.md`; read it before you connect to a datastore, add a setting or touch a role or an ACL user. Why: ADR-002, ADR-005, ADR-015, ADR-016, ADR-020.

**No Docker for development or production.** qPanel uses the PostgreSQL and Redis servers the owner has
already deployed. There are two exceptions:
- **CI** (`ci-and-hooks.md`): throwaway PostgreSQL and Redis run as Docker containers, inside CI jobs on the
  self-hosted runners.
- **The Qodana job** of a release runs its `jetbrains/qodana-js` image in CI, on the runner, never on a workstation (ADR-057).

Every other local tool runs as a native binary: semgrep and trivy included.

- **Environments of qPanel itself** (owner, 2026-11-26): `dev` and `test` on the developer's machine (the app while it is
  developed, the integration tests), `staging` (a release, checked before production), `prod`. Every
  database, role and Redis user ends with its environment (`_dev`, `_test`, `_staging`, `_prod`), and no
  two environments share a role, a password or a key. Each machine has its own `.env.shared`; the
  templates carry the dev and test values and list staging's and production's per key.
- **PostgreSQL** — the shared server (port 5432, host in the `DATABASE_*` URLs), password auth (SCRAM), **no TLS** (`sslmode=disable`, owner decision). One database
  `qpanel_<env>` per environment (`qpanel_dev`, `qpanel_test`, `qpanel_staging`, `qpanel_prod`), each with a
  `qpanel` schema, and three roles per environment, created by `BEs/qpanel-db-setup/sql/bootstrap.sql -v env=<env>`:
  `qpanel_<env>_migrator` owns every object and is used only by `qpanel-db-setup` (`DATABASE_MIGRATOR_URL`, and
  `_TEST` for `qpanel_test`); `qpanel_<env>_app` has data access only — no DDL — and is what the services use
  (`DATABASE_URL`, `DATABASE_URL_TEST`); `qpanel_<env>_backup` can only read and is what `ops/backup` dumps with
  (`DATABASE_BACKUP_URL`, in the backup host's settings file only, ADR-030). Never let a service connect as a
  migrator: the audit log is append-only only because the app role owns nothing. Guide:
  `BEs/qpanel-db-setup/docs/postgres.md`.
- **Redis** — a **cluster**, shared with other projects. Each environment is one ACL user, `qpanel_dev`
  (the developer's machine: app and tests), `qpanel_staging`, `qpanel_prod`, limited to keys and channels `<user>:*`, created
  on every node by `BEs/qpanel-db-setup/redis/bootstrap-acl.sh <env>` (ACLs are per node). Connect through
  `@axiumine/koa-utils`' Redis client, whose names are fixed: `REDIS_IS_CLUSTER=1`, three root nodes
  `REDIS_DB1..3_HOST` / `_PORT`, `REDIS_USERNAME`, `REDIS_PASSWORD`, and `REDIS_KEY` = the user plus a colon
  (`qpanel_dev:`; concatenated as is, so the trailing colon is required). Never put one environment's keys
  under another's prefix. A cluster has only database 0, and a multi-key command, transaction or Lua script
  fails with `CROSSSLOT` unless all its keys share a hash tag: keys that move together are written
  `<REDIS_KEY>{<group>}:<rest>` (e.g. `qpanel_prod:{family:<id>}:refresh`). Integration tests add `test:` to the
  prefix (`qpanel_dev:test:`). Guide: `BEs/qpanel-db-setup/docs/redis.md`.
  **Session signing keys** (ADR-053), two more values of the environment's shared layer: `SESSION_SIGNING_KEY` (base64 of 32 random bytes,
  `openssl rand -base64 32`, a secret) is held only by `qpanel-public-authorization` and `qpanel-admin-authenticated-authorization`, the two
  services that write a session; `SESSION_VERIFY_KEY` (its public key, plain text, from `qpanel-db-setup session-key public`) is held by
  the two that only read one, and by the `admin reset-password` command. The two are never reused across environments.
  **A new `KEYGRIP_KEK`** is handed to `qpanel-db-setup keygrip rewrap` as `KEYGRIP_KEK_NEW`, for that one run: on a service host in
  `/etc/qpanel/<env>/keygrip-new.env`, removed afterwards ([`ops/rotate`](../ops/rotate/README.md#a-new-kek)).
  **The domain expiry reminder** (ADR-064) reads no variable of its own: the database URL and the mail settings of the resource
  service (`SOCKETLABS_*`, `EMAIL_FROM`, `APP_DOMAIN`), and `DSN` and `PLATFORM_NAME` when set.

