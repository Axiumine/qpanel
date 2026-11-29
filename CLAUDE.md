# qPanel

Single-admin back office for a web agency. It keeps the agency's clients, their domains, subdomains and
services, the datacenters the agency runs in, the database instances there, and every credential needed
to reach them, across four environments: `development`, `testing`, `staging`, `production`.

**This directory is the parent workspace of several independent git repos, tracked as submodules — work
from here, not from inside one repo.** The parent pins one commit per sub-repo and nothing more. The
layout, stack and rules are copied from the reference project
`/media/nvme/websites/fullstack-marketplace-blueprint` ("the blueprint"); when this file is silent, do
what the blueprint does and say so.

> **Status (2026-11-29): the application is built and on `main`; nothing has been deployed to a server yet.** The
> first deploy, key rotation and restore drill on a real host are still to be done.

## Shape

One tier (`admin`) plus the public surface needed to set it up and log in. Services are split on
**tier** (who) × **concern** (what), exactly as in the blueprint.

| Repo | Kind | Port | Concern |
|---|---|---|---|
| `BEs/qpanel-common` | npm lib | — | DB types, encryption, session/rate-limit helpers, connection-string builders |
| `BEs/qpanel-db-setup` | migrations, private npm package (ADR-022) | — | PostgreSQL schema, migrations, seed, maintenance CLIs; the services' CI installs it to build `qpanel_test` |
| `BEs/qpanel-public-authorization` | Koa + GraphQL | 4141 | first-run setup, login, email-change confirmation |
| `BEs/qpanel-admin-authenticated-authorization` | Koa + GraphQL | 4142 | refresh token lifecycle only |
| `BEs/qpanel-admin-authenticated-resource` | Koa + GraphQL | 4143 | all domain queries/mutations, secret reveal, stats |
| `BEs/qpanel-authenticated-logout` | Koa + GraphQL | 4144 | logout |
| `qpanel-admin` | React SPA | 3141 | the only frontend |
| `nginx/` | folder in the root repo, not a submodule | 443 | edge: TLS, `Secure` cookie rewrite, rate limits |

Remotes: `git@github.com:Axiumine/<repo>.git`, all private; `.gitmodules` uses relative URLs
(`../qpanel-common.git`) with `branch = main`.

**authorization** = token lifecycle only. **resource** = domain GraphQL. A new domain query or mutation
goes in `qpanel-admin-authenticated-resource`.

**No Docker for development or production.** qPanel uses the PostgreSQL and Redis servers the owner has
already deployed. There are two exceptions:
- **CI** (§CI): throwaway PostgreSQL and Redis run as Docker containers, inside CI jobs on the
  self-hosted runners.
- **The Qodana gate** of the local hooks runs its `jetbrains/qodana-js` image (owner, 2026-11-27).

Every other local tool runs as a native binary: semgrep and trivy included.

- **Environments of qPanel itself** (owner, 2026-11-26): `dev` and `test` on this PC (the app while it is
  developed, the integration tests), `staging` (a release, checked before production), `prod`. Every
  database, role and Redis user ends with its environment (`_dev`, `_test`, `_staging`, `_prod`), and no
  two environments share a role, a password or a key. Each machine has its own `.env.shared`; the
  templates are filled with this PC's values and list staging's and production's per key.
- **PostgreSQL** — `postgres.gio.lan:5432`, password auth (SCRAM), **no TLS** (`sslmode=disable`, owner decision). One database
  `qpanel_<env>` per environment (`qpanel_dev`, `qpanel_test`, `qpanel_staging`, `qpanel_prod`), each with a
  `qpanel` schema, and three roles per environment, created by `BEs/qpanel-db-setup/sql/bootstrap.sql -v env=<env>`:
  `qpanel_<env>_migrator` owns every object and is used only by `qpanel-db-setup` (`DATABASE_MIGRATOR_URL`, and
  `_TEST` for `qpanel_test`); `qpanel_<env>_app` has data access only — no DDL — and is what the services use
  (`DATABASE_URL`, `DATABASE_URL_TEST`); `qpanel_<env>_backup` can only read and is what `ops/backup` dumps with
  (`DATABASE_BACKUP_URL`, in the backup host's settings file only, ADR-030). Never let a service connect as a
  migrator: the audit log is append-only only because the app role owns nothing. Guide:
  `BEs/qpanel-db-setup/docs/postgres.md`.
- **Redis** — a **cluster**, shared with other projects. Each environment is one ACL user, `qpanel_dev`
  (this PC: app and tests), `qpanel_staging`, `qpanel_prod`, limited to keys and channels `<user>:*`, created
  on every node by `BEs/qpanel-db-setup/redis/bootstrap-acl.sh <env>` (ACLs are per node). Connect through
  `@axiumine/koa-utils`' Redis client, whose names are fixed: `REDIS_IS_CLUSTER=1`, three root nodes
  `REDIS_DB1..3_HOST` / `_PORT`, `REDIS_USERNAME`, `REDIS_PASSWORD`, and `REDIS_KEY` = the user plus a colon
  (`qpanel_dev:`; concatenated as is, so the trailing colon is required). Never put one environment's keys
  under another's prefix. A cluster has only database 0, and a multi-key command, transaction or Lua script
  fails with `CROSSSLOT` unless all its keys share a hash tag: keys that move together are written
  `<REDIS_KEY>{<group>}:<rest>` (e.g. `qpanel_prod:{family:<id>}:refresh`). Integration tests add `test:` to the
  prefix (`qpanel_dev:test:`). Guide: `BEs/qpanel-db-setup/docs/redis.md`.

## Stack

- Node **26.13.1** (`.nvmrc`), Yarn **4.18.1**, `nodeLinker: node-modules`, ESM (`"type": "module"`, `.mts`).
- Backend: Koa 3, Apollo Server 5 (`@as-integrations/koa`), graphql 16, `@axiumine/koa-utils` ^9.3
  (tokens, cookies, error handler, SocketLabs mail), `@node-rs/bcrypt` (14 rounds), `redis` 6.
- App database: **PostgreSQL** via `pg` + Kysely (snake_case in SQL, camelCase in TS through
  `CamelCasePlugin`). **Redis** holds sessions, rate-limit counters and one-shot tokens.
- Frontend: React 19, Vite 8, TypeScript 6 strict, TanStack Router (code route tree) + TanStack Table,
  urql + `@urql/exchange-auth`, GraphQL Codegen `client-preset`, Tailwind 4 + Radix, react-hook-form + zod.
- Tests: Vitest 5 (`unit` + `integration` projects), Stryker 10. Lint: ESLint 10 flat config + Prettier.

## Rules that apply to every task

- **Never commit on `main` directly.** Branch first — `git switch -c <type>/<slug>` — commit there, then
  merge into `main` locally (`git merge --ff-only`), push `main` and delete the branch. **No pull
  requests of our own** (owner, 2026-11-25). This holds in every repo. Pull requests from Dependabot,
  or from outside contributors if a repo goes public, are approved by the owner (2026-11-27).
- **One logical change = N+1 commits**: one per affected sub-repo, plus one in the parent bumping the
  submodule pointers. Land dependencies first; say which repos you touched.
- ⚠️ **`git submodule update` leaves sub-repos on a detached HEAD.** Run
  `git submodule foreach 'git switch main'` before editing anything.
- ⚠️ **`qpanel-common` reaches a consumer only by being published** — as the **private** npmjs.org
  package `@thedoctorweb_agency/qpanel-common`. Bump, changelog, tag, publish, then move each consumer's range.
  Registry and credentials: §Package registry below. Never `yarn link`, `file:`, `portal:`, `cp` or `rsync` a build into
  a consumer's `node_modules`.
- **Never lower a coverage or mutation threshold and never remove a gate.** Target is 100% on all four
  coverage metrics and mutation score 100, as in the blueprint. A commit that needs a lower threshold
  needs a test. Never start `yarn test:mutation` by hand — its callers are `pre-push` and CI.
- **Never read, echo or commit a secret-bearing file** (`.env`, `.env.shared`, `.npmrc`, `.yarnrc.yml`,
  `*.pem`, the master key file). `env.example` (one per repo, for `.env`), `env.shared.example` and
  `envrc` (root, for `.env.shared` and `.envrc`) are the committed templates. Print key
  names only: `grep -oE '^[A-Za-z_0-9]+' .env`.
- **Migrations are immutable** — never edit an applied one, add a new one.
- **Indentation is two spaces**, no semicolons, single quotes, `printWidth` 129, `trailingComma` none.
  Shell scripts and git hooks stay tab-indented (`<<-` heredocs).
- ⚠️ **Everything is English, with no exception** — identifiers, table and column names, GraphQL
  fields, UI text, routes, comments, fixtures, migrations. The owner writes in Italian; the product
  does not. Italian domain terms get an English name plus a comment: `pec` (Italian certified email),
  `sdiCode` (Italian e-invoicing recipient code), `taxCode` (codice fiscale), `vatNumber` (partita IVA).
  It is `registrar`, not "registar".
- ⚠️ **There is exactly one admin, and no `role` field anywhere.** The `admin` table is a singleton
  (one row, enforced by a constraint). No user management, no second account, no roles.
- Commit messages: `<type>(<scope>): <subject>`, types `feat|fix|chore|docs|refactor|ci`. The ported
  `commit-msg` hook rejects `Co-Authored-By` trailers; AI-made commits start with 🤖.

## Package registry (Yarn 4)

- **Each repo commits a `.yarnrc.yml` with exactly three settings**: `nodeLinker: node-modules`,
  `enableScripts: false`, `enableTelemetry: false`. ⚠️ **No `npmRegistryServer` and no credential in
  it** — a project-level registry would override every developer's own mirror. Each `.gitignore` carries
  `.yarn/`, `.pnp.*` and `!.yarnrc.yml`.
- **On developer machines, installs go through the LAN proxy `http://yarnproxy.gio.lan:4873` (Verdaccio)**, set machine-wide
  in `~/.yarnrc.yml` (`npmRegistryServer` + `unsafeHttpWhitelist`), never in a repo. A Yarn 4 lockfile
  records no registry URL, so the proxy never reaches git.
- **npm credentials live only in the owner's home rc files** (`~/.yarnrc.yml`, `~/.npmrc`; owner-managed —
  never read, print or create them) and in the proxy's own config — never in a repo, `env.example` template or `.env`:
  - the **proxy** holds a read-only npm token for its npmjs uplink, so it can fetch `@thedoctorweb_agency/qpanel-*`;
  - no publish token is needed on any machine (releases: next bullet). **Yarn 4 never reads any
    `.npmrc`**, and no repo ever has one.
- ⚠️ **Releases are published from a tag with npm trusted publishing (ADR-027, owner, 2026-11-28)**: bump, changelog,
  merge, push `main`, then push the tag `v<version>`. `release.yml` in that repo runs the gates, packs on a self-hosted
  runner and publishes from one GitHub-hosted job with the workflow's identity: no token, no one-time code. Never
  `npm publish` or `npm stage publish` by hand.
- ⚠️ **No npm token on GitHub, ever** — no Actions secret, no Dependabot secret (owner, 2026-11-25).

## CI

- ⚠️ **CI runs only on the owner's self-hosted runners, never on GitHub-hosted ones** (owner,
  2026-11-25). Every job declares `runs-on: [self-hosted, Linux, X64]` — never `ubuntu-latest` or any
  other GitHub-hosted image. Org runners today: `app1-gio-home-github-ci` and `Hetzner-github-ci`.
  **One exception** (owner, 2026-11-28, ADR-027): the job `publish` of `release.yml` in `qpanel-common` and
  `qpanel-db-setup` runs on `ubuntu-24.04`, because npm trusted publishing accepts no self-hosted runner. It checks out
  nothing, installs nothing and holds no secret. Any other GitHub-hosted job needs a new decision.
- **Runners never use the LAN** (owner, 2026-11-25): no proxy, no LAN database. They install straight
  from npmjs. The read-only npm token (granular, read-only, `@thedoctorweb_agency`) lives **on each
  runner host**, in the runner user's home Yarn config (`npmScopes.thedoctorweb_agency`) — not on GitHub.
- **Test databases in CI are Docker service containers** (`services:` with PostgreSQL and Redis images
  pinned by digest), started per job and thrown away. Redis runs there **as a cluster** too, so a missing
  hash tag fails in CI with `CROSSSLOT` instead of in production. CI runs `sql/bootstrap.sql` with
  `-v env=test -v migrator_password=… -v app_password=…` (throwaway values; `-v backup_password=…` too only where
  the job dumps the database, as db-setup's does). Runner hosts need Docker, Node 26.13.1, corepack, semgrep and trivy.
- The gates run twice: in the local `pre-commit` / `pre-push` hooks (`.githooks/` in every repo) and in
  `.github/workflows/gates.yml`. Ported from the blueprint on 2026-11-27.
  - ⚠️ **Arm the hooks with `./scripts/bootstrap.sh`** after every clone. `core.hooksPath` is local git
    config, and an unarmed repo runs no hook at all.
  - Until a repo has a `package.json`, its hooks and `gates.yml` run only the secret guard and skip the
    package gates with a notice. The day `package.json` lands, every gate it declares is mandatory.
  - **A linked worktree needs no env file of its own** (ADR-029, owner 2026-11-28): when it has none, the
    hooks, `qodana.sh` and the tests read the one of that repo's **main** working tree. The rule is
    `.githooks/env-file.sh`, identical in all 8 repos; it works out a path, and nothing is copied, linked or
    printed. A file in the worktree wins. A service, the db-setup CLI or Vite run by hand are not covered.
  - `qpanel-db-setup`'s `gates.yml` proves `sql/bootstrap.sql`, twice, against PostgreSQL 18.7 (the servers'
    version), then runs every migration and the integration tests on it, and proves `redis/bootstrap-acl.sh`
    against a 3-master Redis 8.10.3 cluster. Locally its integration tests use the real `qpanel_test` database
    and start from a hard reset of schema `qpanel` (mutants can leave it in any state).
  - The root's pre-push runs the `scripts/*-selftest.sh` self-tests. `./scripts/hooks-drift-check.sh`
    checks the real tree when you run it: run it after changing any hook. `commit-msg` and the
    secret-guard rule lines and `env-file.sh` must stay byte-identical in all 8 repos, and the four
    services share one pair of hooks.
- **Documentation-only changes skip the slow gates** (ADR-032): a root `*.md` or a `docs/**/*.md`, added or
  edited. A package's `pre-push` and `gates.yml` then run semgrep, trivy and lint only; CI judges since the latest
  successful run on `main`; any doubt runs every gate. `.githooks/docs-only.sh` stays byte-identical in all 8 repos.
- **CodeQL and OpenSSF Scorecard** (`codeql.yml`, `scorecard.yml`) skip every job while a repo is
  private (`if: !github.event.repository.private`). The org is on GitHub's free plan, which refuses code
  scanning on private repos. There is no Scorecard floor in pre-push (owner, 2026-11-27).
- **Dependabot is on** (owner, 2026-11-27). It covers GitHub Actions and the public npm packages, the
  owner approves its pull requests, and every consumer ignores `@thedoctorweb_agency/qpanel-common`. Its jobs run on the
  self-hosted runners too:
  - Both runners carry the `dependabot` label.
  - Every repo's Dependabot runner setting is `labeled` / `dependabot` (2026-11-27). A new repo needs the
    same, through `gh api -X PUT repos/Axiumine/<repo>/dependabot/runner-settings` with
    `{"runner_type":"labeled","runner_labels":["dependabot"]}`.

  To merge one of its pull requests: fetch it, let the local hooks run, then `git merge --ff-only` and
  push `main`. If `main` has moved, comment `@dependabot rebase` first.
- **Fork pull requests** (owner, 2026-11-27): the org requires approval for all external contributors,
  which takes effect on public repos. Private repos do not run fork pull request workflows at all.
- **Publishing never goes through the proxy**: `qpanel-common`'s `package.json` pins
  `"publishConfig": { "access": "restricted", "registry": "https://registry.npmjs.org/" }`.

## Secrets: the product is a credential vault

Every stored password, API key or connection secret lives in the `secret` table and nowhere else.

- **Envelope encryption in the application**: AES-256-GCM per value, random 96-bit IV, a fresh data key
  per secret wrapped by the master key (KEK) read from the file at `QPANEL_MASTER_KEY_PATH`. AAD binds
  the ciphertext to its row id and purpose, so ciphertexts cannot be swapped between rows. Each row
  stores `key_version`, so the KEK can be rotated with a re-wrap script. Never use `pgcrypto`: the key
  would travel inside SQL.
- **No query returns plaintext except `revealSecret(id)`**, which is rate-limited and writes an
  `audit_event`. List and detail queries return `hasSecret` / masked values only.
- Plaintext never goes to logs, Sentry, error messages, GraphQL errors or the urql cache; the SPA keeps
  a revealed value in component state only and drops it on unmount.
- Losing the master key destroys every secret. Its backup procedure is part of the production phase.

## Auth model (copied from the blueprint)

- Opaque tokens in Redis, not JWT. Access token in memory only, sent as `Authorization: Bearer access:<uuid>`,
  TTL 30–90 min. Refresh token in a signed httpOnly `SameSite=Strict` cookie (Keygrip, keys wrapped by
  `KEYGRIP_KEK`), one-shot rotation with a 10 s grace window; session cap 1 day, 30 with "remember me".
- No CSRF tokens: SameSite=Strict + Apollo `csrfPrevention` + POST-only GraphQL.
- First run: while the `admin` table is empty, the SPA shows a setup form (email + password). Setup also
  requires the one-time setup token the server prints at boot, so whoever reaches the URL first cannot
  claim the instance.
- Email change: current password → mail via SocketLabs (`@axiumine/koa-utils`) to the new address and a
  notice to the old one → token stored as SHA-256 in Redis, 24 h TTL → confirm → all sessions end.

## Where to read next

| Topic | File |
|---|---|
| what qPanel does, how to run it | [`README.md`](./README.md) |
| services, datastores, environments, auth | [`docs/architecture.md`](./docs/architecture.md) |
| tables, enums, Redis keys | [`docs/data-model.md`](./docs/data-model.md) |
| secret handling, threat model, transport | [`docs/security.md`](./docs/security.md) |
| why each decision was made | [`docs/adr/`](./docs/adr/README.md) |
| anything this file does not cover | the blueprint's `CLAUDE.md`, `REPO.md` and `docs/` |
| traps of one specific repo | that repo's own `CLAUDE.md` (created with the repo) |

Record each new decision as an ADR in [`docs/adr/`](./docs/adr/README.md), from its template, the way the
blueprint does; never rewrite an accepted one, supersede it.
