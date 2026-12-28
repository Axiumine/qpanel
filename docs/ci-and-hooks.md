# CI, hooks and gates

What runs where, and how a change reaches `main`. Moved from the root `CLAUDE.md`; read it before you touch a hook, `gates.yml`, a runner setting, Dependabot or a documentation-only change. Why: ADR-011, ADR-014, ADR-029, ADR-058, ADR-061, ADR-068, ADR-079, ADR-080, ADR-081, ADR-082, ADR-085, ADR-096, ADR-101.

- **`main` changes only through a merged pull request** (ADR-058), in all eight repositories: branch `<type>/<slug>` in a worktree, push
  (the pre-push hook runs its light gates), `gh pr create`, wait for the required checks, `gh pr merge --merge --delete-branch`, then
  `git pull --ff-only` in the main checkout. The ruleset refuses a direct push and asks for no approval.
- **Signed commits** (owner, 2026-12-26): the default branch of every repository takes signed commits only, with no bypass. Sign
  each commit (`commit.gpgsign`, never `--no-gpg-sign`) and merge with a merge commit: GitHub cannot sign a rebase merge.
- **Required checks** (2026-12-22): the ruleset `main: merge only with green CI` refuses a merge until `gates`,
  `Analyze JavaScript and TypeScript`, `CodeQL` and `pr-agent / Review` are green on the head commit; in `qpanel-admin` also `checks`,
  in the root also `e2e` (ADR-104), which passes without a test when nothing the full-app test runs changed.
  The branch must be up to date with `main` (2026-12-26, ADR-096): when GitHub refuses the merge, update the branch and let CI run
  again. ⚠️ Each new commit starts `pr-agent` again, so fix what a reviewer found before the push. When its model times out the check fails: run the job again; there is no way around it.
- ⚠️ **CI runs only on the owner's self-hosted runners, never on GitHub-hosted ones** (owner,
  2026-11-25). Every job declares `runs-on: [self-hosted, Linux, X64]` — never `ubuntu-latest` or any
  other GitHub-hosted image.
  **A Dependabot pull request** (owner, 2026-12-23, ADR-079): every job it starts runs on `runs-on: dependabot-ci`, the owner's
  runners outside the LAN, and on no other; only `pr-agent` skips it. Its host is described in the runner project, not here.
  **Two exceptions**, both on `ubuntu-24.04`. (1) Owner, 2026-11-28, ADR-027: the job `publish` of `release.yml` in
  `qpanel-common` and `qpanel-db-setup`, because npm trusted publishing accepts no self-hosted runner. It checks out
  nothing, installs nothing and holds no secret. With it, the job `build` of the same file (ADR-052): the published tarball is built
  on a VM that exists for that job alone, with no `id-token`, no secret and no dependency script. (2) Owner, 2026-12-03, ADR-046: the job `analysis` of `scorecard.yml`
  in all eight repositories, because `api.scorecard.dev` accepts no other runner. It reads public code, has no `run:`
  step and no secret of the owner's. Any other GitHub-hosted job needs a new decision. ⚠️ Never give a self-hosted
  runner a GitHub-hosted label: it would take these jobs.
  **`analyze` of `codeql.yml`** runs on `[codeql]` (ADR-081), and **`approval` of `gates.yml`** on `[self-hosted, Linux, X64]`
  like the other jobs (ADR-083), in all eight repositories. For a pull request from a fork both run on `ubuntu-24.04` instead
  (`github.event.pull_request.head.repo.fork`), to keep a fork's code off the owner's runners. So do the jobs of the root's
  `e2e.yml` (ADR-106). The expression cannot stop a
  pull request that edits `runs-on` itself: that is stopped by the approval of fork workflows and by the organisation's
  runner-group settings.
- **Runners never use the LAN** (owner, 2026-11-25): no proxy, no LAN database. A rule for the workflows of qPanel only: nothing
  on a runner enforces it (ADR-061). They install straight
  from npmjs, with no token: `@axiumine/qpanel-common` and `@axiumine/qpanel-db-setup` are public (ADR-045, ADR-048). A runner host
  that still has a read-only `@thedoctorweb_agency` token in its home Yarn config can drop it.
- **Hardened runners** (owner, 2026-12-14, ADR-051): a job of a public repository must not read the owner's other projects or become
  root, and no dedicated CI machine is bought. `ops/runner/install.sh` (run by the owner with `sudo`, once per runner host) hardens
  the existing runner in place: rootless Docker so that `runner` leaves the `docker` group, a systemd drop-in (no new privilege,
  read-only file system, only `/home/runner` visible, `/media` and the other data of the host inaccessible, no start while the user
  is in a root-equivalent group), semgrep and trivy on the runner's `PATH`, and the work folder emptied after each job.
  Install, verify, roll back and the open points: [`ops/runner/README.md`](../ops/runner/README.md). The check
  from inside a job is `ops/runner/prove-isolation.sh`; the installer's self-test is `scripts/runner-selftest.sh`, one of the
  `scripts/*-selftest.sh` `gates.yml` runs. Until the owner has run the installer the runners are as they were.
- ⚠️ **The runners have no network guard** (owner, 2026-12-21, ADR-061): a job, one of a public repository included once approved,
  reaches the LAN and the host's own services (not a Dependabot pull request's: ADR-079). Running the installer again removes the guard from a host
  that still has it, without restarting a runner.
- **Test databases in CI are Docker containers a step of the job starts** (`docker run`, PostgreSQL and Redis images
  pinned by digest), and removes at the end. A start whose host port does not bind is tried again: a rootless dockerd does
  not see the ports the runner host holds, so no `services:` entry here (ADR-099). Redis runs there **as a cluster** too, so a missing
  hash tag fails in CI with `CROSSSLOT` instead of in production. CI runs `sql/bootstrap.sql` with
  `-v env=test -v migrator_password=… -v app_password=…` (throwaway values; `-v backup_password=…` too only where
  the job dumps the database, as db-setup's does). Runner hosts need Docker, Node 26.15.1, corepack, semgrep and trivy.
- The gates were ported from the blueprint on 2026-11-27. Since 2026-12-22 the local hooks (`.githooks/` in every repo) are light and
  CI (`.github/workflows/gates.yml`) does the heavy work (ADR-068, ADR-080):

| When | What runs |
|---|---|
| `pre-commit` | secret guard, lint and format of the staged files |
| `pre-push` | lint, types; in the root, that every shell file parses. A `v*` tag of the product (root, services, web app) also has to be on a commit the root's `main` has had (ADR-104); GitHub itself refuses it on a commit with no check `pinned`, which the hook asks `pinned.yml` for (ADR-106) |
| pull request | semgrep, trivy, the open Dependabot alerts (listed, not blocking), lint, types, the tests with 100% coverage and `qpanel-common`'s exports contract; in the root, the self-tests and the nginx suite |
| push to `main` | semgrep, trivy, lint, types; no test. The root's `gates.yml` does not run on it |
| `v*` tag | the guard of a tested tree, semgrep, trivy, no open HIGH or CRITICAL Dependabot alert (ADR-113), lint, types; then Qodana; then mutation testing (100), only if Qodana passed |
| in the root, a pull request that moves a submodule pointer or changes `e2e/` or `nginx/` | the whole app end to end, with screenshots ([`e2e/`](../e2e/README.md), ADR-097), the first test alone and then the others; required to merge (ADR-104); a fork's on `ubuntu-24.04` (ADR-106); never on `main` or a tag |

  ⚠️ No hook runs a test or a scan: run `yarn test:cov` yourself before a push. A repository without a `v*` tag never runs mutation testing.
  - ⚠️ **Arm the hooks with `./scripts/bootstrap.sh`** after every clone. `core.hooksPath` is local git
    config, and an unarmed repo runs no hook at all.
  - Until a repo has a `package.json`, its hooks and `gates.yml` run only the secret guard and skip the
    package gates with a notice. The day `package.json` lands, every gate it declares is mandatory.
  - **A linked worktree needs no env file of its own** (ADR-029, owner 2026-11-28): when it has none, the
    hooks and the tests read the one of that repo's **main** working tree. The rule is
    `.githooks/env-file.sh`, identical in all 8 repos; it works out a path, and nothing is copied, linked or
    printed. A file in the worktree wins. A service, the db-setup CLI or Vite run by hand are not covered.
  - `qpanel-db-setup`'s `gates.yml` proves `sql/bootstrap.sql`, twice, against PostgreSQL 19.0 (the servers'
    version), then runs every migration and the integration tests on it, and proves `redis/bootstrap-acl.sh`
    against a 3-master Redis 8.10.3 cluster. Locally its integration tests use the real `qpanel_test` database
    and start from a hard reset of schema `qpanel` (mutants can leave it in any state).
  - The root's CI runs the `scripts/*-selftest.sh` self-tests and, on a pull request, `node --test` over `test/` with 100%
    coverage of the root's own JavaScript under `ops/` and `scripts/` (ADR-094). `./scripts/hooks-drift-check.sh`
    checks the real tree when you run it: run it after changing any hook. `commit-msg` and the
    secret-guard rule lines and `env-file.sh` must stay byte-identical in all 8 repos, and the four
    services share one pair of hooks.
- **The tests run once, on the pull request** (owner, 2026-12-26, ADR-096): not on `main`, not on a `v*` tag, not in `release.yml`.
  On a tag `.github/tools/tested-tree.sh` (identical in the root and the seven package repositories) fails the run unless the tagged
  commit's tree is the head of a pull request merged into `main` on which `gates.yml` passed, and a pull request run still has the
  coverage report of that code; Qodana reads that report. The report is kept 90 days, so ⚠️ tag within 90 days of the last pull
  request that was not documentation only, and tag only what a pull request left on `main`: a `v*` tag cannot be moved.
  ⚠️ A shell script never has node read a pipe with `readFileSync(0, 'utf8')`: up to node 26.13 short reads overflow a heap
  buffer and node segfaults (nodejs/node#66341). Read the bytes, `readFileSync(0).toString()`.
- **On a `v*` tag Qodana runs before mutation testing** (owner, 2026-12-27, ADR-101): Qodana takes about 3 minutes, mutation
  testing about an hour or more. In the services, `qpanel-common` and `qpanel-db-setup` the jobs are `gates`, `qodana`, `mutation`.
  `mutation` takes the set-up steps of `gates` by YAML alias, so **change such a step in `gates`**, where its text is. It runs on
  every tag and fails unless `gates` and `qodana` passed: never give it an `if` that skips it, a skipped job fails no run.
- **Documentation-only changes run no gate** (ADR-085): `*.md` in any folder, added or edited. `gates.yml` runs no gate
  step and `codeql.yml` no analysis, on a pull request and on a push to `main`, in all eight repositories; the jobs still
  run, so the required checks are reported (a pull request uploads an empty result for `CodeQL`). A package's `pre-push`
  runs lint alone. The unit is the commit: documentation commits on top of a pull request's commit that passed skip too.
  Not documentation: a `*.md` under `src/`, `test/`, `migrations/`, `sql/` or `redis/`, a **new** root
  `README*` or `LICENSE*`, and anything deleted, renamed or mixed with another file. A tag, a release, a schedule and any
  doubt skip nothing. ⚠️ A test or gate that starts to read a `*.md` adds its path to `.githooks/docs-only.sh`, which
  stays byte-identical in all 8 repos.
- **CodeQL and OpenSSF Scorecard** (`codeql.yml`, `scorecard.yml`) run on all eight repositories, which are public
  (ADR-044). Their jobs still carry `if: !github.event.repository.private`, since GitHub's free plan refuses code scanning on a
  private repository. There is no Scorecard floor (owner, 2026-11-27).
- **Scorecard publishes** to `api.scorecard.dev` on every push to `main` and weekly (ADR-046), and a refused publish
  fails the run. The API checks the shape of the workflow: no `env`, `defaults`, `container`, `services` or `run:` in
  that job, and only the actions it approves. Its `Fuzzing` check sees fast-check only in `*.ts` / `*.tsx` files, so the
  property tests of a package are `test/property/*.property.test.ts`, kept out of the mutation run.
- **The web app mutates in parts** (ADR-067): `qpanel-admin`'s `gates.yml` has the jobs `checks` (every gate but mutation), `qodana`
  (a `v*` tag only), `mutation` (one job per part of `src/` named in `scripts/mutation-shards.mjs`, each at 100, on a `v*` tag only,
  after `qodana` passed) and `gates`, which reads their results and stays the required check.
- **Only listed actions run** (S-40, set by the owner's delivery of 2026-12-22 on all eight): GitHub's own actions,
  `ossf/scorecard-action` and `Axiumine`'s, each pinned by a full commit SHA, and Dependabot security updates are on. **A new
  third-party action must be added to that list first** (Settings › Actions › General), or the workflow that uses it does not start.
- **Repository settings** (ADR-046, ADR-058), on all eight: the ruleset `main-protection` (a pull request with no required
  approval, no deletion, no non-fast-forward push, no bypass), the organisation's ruleset `default branch: signed commits`, and
  private vulnerability reporting.
- **OpenSSF Best Practices** (`bestpractices.dev`): the project is registered on the root repository, and
  `.bestpractices.json` there proposes its answers. Change an answer in that file when the fact behind it changes.
- **Dependabot is on** (owner, 2026-11-27). It covers GitHub Actions and the public npm packages, the
  owner merges its pull requests, and every consumer ignores `@axiumine/qpanel-common` (its range moves by hand). Its own update
  jobs run on GitHub's runners (every repository's Dependabot runner setting read `standard` on 2026-12-21); the jobs of its
  pull request run on the `dependabot-ci` runners (ADR-079), with no approval (owner, 2026-12-22, ADR-073).

  To merge one of its pull requests (only when the owner asks, ADR-058): look at its branch as below, wait for its required checks, then
  `gh pr merge --merge`. If `main` has moved, comment `@dependabot rebase` first.
- **Dependabot waits a week** (S-10): every update entry of the eight `dependabot.yml` has a `cooldown` (7 days, 10 for a minor and 7 for a patch
  of the npm packages; no longer wait for a major since 2026-12-22, when the owner dropped it), so a release that was published and pulled within days never becomes a pull request. A security
  update is not delayed. **Look at a bot's branch without secrets before you run it**: its install scripts and its toolchain run on your
  machine under your hooks, so check it out in a folder of its own and run it in throwaway containers that mount no home: install with
  no dependency script, then run the tests with no network at all. Only then `git fetch` it into the repository the hooks run in. These two commands have not been run yet.

      docker run --rm -v "$PWD:/w" -w /w node:26.15.1 sh -c 'npm i -g corepack && corepack yarn install --immutable --mode=skip-build'
      docker run --rm -v "$PWD:/w" -w /w --network none node:26.15.1 npm run test:unit
- **A pull request from a fork waits for an Axiumine developer** (owner, 2026-12-14, ADR-051, narrowed by ADR-058 and ADR-073): for
  it, `gates.yml` starts with the job `approval`, which sits in the environment `pr-approval`, and `gates`
  needs it, so no job reaches a runner before a reviewer of that environment approves. A pull request from a branch of the repository
  itself, Dependabot's included, skips it, as do a push to `main` and a tag. The reviewers are a setting of the repository,
  made by the owner (`gh api -X PUT repos/Axiumine/<repo>/environments/pr-approval` with the reviewers' ids). A new push to a pull request cancels the older run of the same pull request (`concurrency`); a push to `main` never
  cancels another.
- **Fork pull requests** (owner, 2026-11-27): the org requires approval for all external contributors,
  which now takes effect: all eight repos are public (ADR-044). Check one with
  `gh api repos/Axiumine/<repo>/actions/permissions/fork-pr-contributor-approval`.
- **Publishing never goes through the proxy**: `qpanel-common`'s `package.json` pins
  `"publishConfig": { "access": "public", "registry": "https://registry.npmjs.org/" }` (the package is public: ADR-045, ADR-048).

