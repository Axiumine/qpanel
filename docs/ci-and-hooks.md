# CI, hooks and gates

What runs where, and how a change reaches `main`. Moved from the root `CLAUDE.md`; read it before you touch a hook, `gates.yml`, a runner setting, Dependabot or a documentation-only change. Why: ADR-011, ADR-014, ADR-029, ADR-032.


- ⚠️ **CI runs only on the owner's self-hosted runners, never on GitHub-hosted ones** (owner,
  2026-11-25). Every job declares `runs-on: [self-hosted, Linux, X64]` — never `ubuntu-latest` or any
  other GitHub-hosted image.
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
  - Every runner carries the `dependabot` label.
  - Every repo's Dependabot runner setting is `labeled` / `dependabot` (2026-11-27). A new repo needs the
    same, through `gh api -X PUT repos/Axiumine/<repo>/dependabot/runner-settings` with
    `{"runner_type":"labeled","runner_labels":["dependabot"]}`.

  To merge one of its pull requests: fetch it, let the local hooks run, then `git merge --ff-only` and
  push `main`. If `main` has moved, comment `@dependabot rebase` first.
- **Fork pull requests** (owner, 2026-11-27): the org requires approval for all external contributors,
  which now takes effect: all eight repos are public (ADR-044). Check one with
  `gh api repos/Axiumine/<repo>/actions/permissions/fork-pr-contributor-approval`.
- **Publishing never goes through the proxy**: `qpanel-common`'s `package.json` pins
  `"publishConfig": { "access": "restricted", "registry": "https://registry.npmjs.org/" }`.

