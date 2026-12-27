# qPanel

Single-admin back office for a web agency: clients, domains, subdomains, services, datacenters, database instances and every
credential needed to reach them, across four environments (`development`, `testing`, `staging`, `production`). Status
(2026-11-29): built and on `main`, nothing deployed to a server yet.

**This directory is the parent workspace of independent git repos, tracked as submodules: work from here.** The parent pins one
commit per sub-repo and nothing more. Layout, stack and rules are copied from the reference project, the blueprint
(`fullstack-marketplace-blueprint`); when this file is silent, do what the blueprint does and say so.

| Repo | Kind | Port | Concern |
|---|---|---|---|
| `BEs/qpanel-common` | npm lib | — | DB types, encryption, session and rate-limit helpers, connection-string builders |
| `BEs/qpanel-db-setup` | migrations, public npm package | — | PostgreSQL schema, migrations, seed, maintenance CLIs |
| `BEs/qpanel-public-authorization` | Koa + GraphQL | 4141 | first-run setup, login, email-change confirmation |
| `BEs/qpanel-admin-authenticated-authorization` | Koa + GraphQL | 4142 | refresh token lifecycle only |
| `BEs/qpanel-admin-authenticated-resource` | Koa + GraphQL | 4143 | every domain query and mutation, secret reveal, stats |
| `BEs/qpanel-authenticated-logout` | Koa + GraphQL | 4144 | logout |
| `qpanel-admin` | React SPA | 3141 | the only frontend |
| `nginx/` | folder of this repo | 443 | edge: TLS, `Secure` cookie rewrite, rate limits |

A new domain query or mutation goes in `qpanel-admin-authenticated-resource`. Remotes are public GitHub repos of `Axiumine` (ADR-044): never commit a LAN host name or address, use a placeholder.

Stack: Node 26.13.1 (`.nvmrc`), Yarn 4.18.1 (`node-modules` linker), ESM `.mts`; Koa 3, Apollo Server 6, graphql 17,
`@axiumine/koa-utils` ^12; PostgreSQL via `pg` + Kysely, Redis cluster; React 19, Vite 8, TypeScript 6, TanStack, urql, Tailwind 4;
Vitest 5, Stryker 10, ESLint 10 + Prettier.

## Always

- **Never commit or push on `main`: it changes only through a merged pull request** (ADR-058; the ruleset refuses a direct push). Branch
  (`git switch -c <type>/<slug>`) in a worktree, commit, `git push -u origin <branch>` (the pre-push hook runs its light gates), `gh pr create`, wait
  for the required checks (`docs/ci-and-hooks.md`), `gh pr merge --merge --delete-branch`, then `git pull --ff-only` in the main checkout.
  ⚠️ Every commit on `main` is signed (owner, 2026-12-26): GitHub cannot sign a rebase merge and refuses it, so never `--rebase`,
  `--squash` or `--no-gpg-sign`. Dependabot's pull requests
  run CI with no approval (ADR-073), merge only when the owner asks and are not chased.
- **One logical change = N+1 commits**: one per affected sub-repo, plus one in the parent bumping the pointers. Land dependencies
  first, say which repos you touched. ⚠️ `git submodule update` leaves a detached HEAD: `git submodule foreach 'git switch main'` first.
- ⚠️ **`qpanel-common` reaches a consumer only by being published** (public npm package `@axiumine/qpanel-common`, ADR-045). Never `yarn link`, `file:`, `portal:`,
  `cp` or `rsync` a build into a consumer's `node_modules`. No npm token on GitHub, ever.
- **Never lower a coverage or mutation threshold and never remove a gate.** Target: 100% coverage on all four metrics, mutation
  score 100. No hook runs a test (ADR-068):
  run `yarn test:cov` before a push. Never start `yarn test:mutation` or `stryker` by hand: CI runs it on a `v*` tag.
  CI runs every other test once, on the pull request (ADR-096): not again on `main` or on a tag, so never add a test run there.
- ⚠️ **No tag in any repo until the commit to be tagged has 100% coverage**, read from the pull request run with the same tree
  (ADR-096; the tag run checks that there is one), with no baseline and no handwritten file excluded: only generated code,
  `.d.ts` and CSS stay in `coverage-exempt.txt` (owner, 2026-12-26, ADR-094).
- ⚠️ **No product tag without a green full-app test** (`e2e`) on the parent pull request that pins the commits to be tagged.
  Release order: tag `qpanel-common` and `qpanel-db-setup`, merge the parent pull request with `e2e` green, tag the services and
  the web app, tag the parent (ADR-098). `e2e` is a required check of the parent's `main`, and `pre-push` refuses a `v*` tag on a
  commit that `main` has never had (ADR-104). GitHub refuses a `v*` tag on a commit with no check `pinned`, however it is made:
  `pre-push` asks `pinned.yml` for it (ADR-106).
- **Never echo or commit a secret-bearing file** (`.env`, `.env.shared`, `.npmrc`, `.yarnrc.yml`, `*.pem`, the master key file).
  You may read and edit them to set this machine up (owner, 2026-12-17); no value goes into output, a log, a commit or an outside
  service. Templates: `env.example` (per repo), `env.shared.example`, `envrc`. To show what is set, print key names only:
  `grep -oE '^[A-Za-z_0-9]+' .env`.
- ⚠️ **Every stored password, API key or connection secret lives in the `secret` table.** No query returns plaintext except
  `revealSecret(id)` (rate-limited, audited). Plaintext never reaches a log, Sentry, an error message, a GraphQL error or the urql
  cache; the SPA keeps a revealed value in component state only.
- **Infisical is optional** (ADR-040): every program runs from its env file alone. A new variable a program reads goes in the list
  of its `src/infisical.mts` as well, or Infisical cannot give it.
- **Services connect to PostgreSQL as the `_app` role only**, never as a migrator or a superuser. Redis is a cluster: one command,
  one key, keys from the keyspace helpers.
- **No Docker for development or production**: qPanel uses the PostgreSQL and Redis servers already deployed. Exceptions: CI service
  containers, and Qodana's image in the release job (ADR-057).
- **Migrations are immutable**: never edit an applied one, add a new one.
- **CI runs only on the owner's self-hosted runners** (`runs-on: [self-hosted, Linux, X64]`); two exceptions on `ubuntu-24.04`:
  `publish` of `release.yml` (ADR-027) and `analysis` of `scorecard.yml` (ADR-046). Never give a self-hosted runner a GitHub label.
  Off that list too: `analyze` of `codeql.yml` runs on the org runners labelled `codeql` (ADR-081), and on `ubuntu-24.04` for a
  pull request from a fork, as `approval` of `gates.yml` does (ADR-083), and as `e2e.yml` does for a fork (ADR-106).
- ⚠️ **Everything is English**: identifiers, columns, GraphQL fields, UI text, routes, comments, fixtures. Italian terms get an English
  name plus a comment (`pec`, `sdiCode`, `taxCode`, `vatNumber`); it is `registrar`.
- ⚠️ **Exactly one admin, no `role` field anywhere.** The `admin` table is a singleton.
- Two spaces, no semicolons, single quotes, `printWidth` 129, `trailingComma` none; shell scripts and hooks are tab-indented.
- Commits: `<type>(<scope>): <subject>`, types `feat|fix|chore|docs|refactor|ci`; AI commits start with 🤖; never a
  `Co-Authored-By` trailer (the hook rejects it).
- A new decision gets an ADR in `docs/adr/` from its template; never rewrite an accepted one, supersede it.

## Read before you

| You are about to | Read |
|---|---|
| work in one repo | that repo's `CLAUDE.md`, then its `docs/traps.md` section for the task |
| run the app, set it up, see the commands | `README.md` |
| connect to PostgreSQL or Redis, add a setting, touch a role or an ACL user | `docs/environments.md` |
| touch a git hook, `gates.yml`, a runner, Dependabot, or push a documentation-only change | `docs/ci-and-hooks.md` |
| install or bump a package, change a registry setting, release `qpanel-common` or `qpanel-db-setup` | `docs/packages-and-releases.md` |
| store, encrypt, reveal or log a secret; touch a token, cookie or session | `docs/secrets-and-auth-rules.md`, then `docs/security.md` |
| understand services, datastores, backups, configuration | `docs/architecture.md` |
| find a table, enum or Redis key | `docs/data-model.md` |
| learn why something was decided | `docs/adr/README.md` |
| anything this file does not cover | the blueprint's `CLAUDE.md`, `REPO.md` and `docs/` |
