# ADR-026 — A mutation score counts only kills made by tests

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** —

## Context

The services that read PostgreSQL run their integration tests during the mutation gate, against one `qpanel_test`
database and one app role. That role may hold 40 connections (`CONNECTION LIMIT`) and its statements are cancelled
after 15 s (`statement_timeout`), both set by `qpanel-db-setup`'s `sql/bootstrap.sql`.

Stryker records a mutant as killed when any covering test fails, whatever the reason. `qpanel-public-authorization`
ran one worker per core (28 on the development machine): workers were refused connections, or cancelled while they
waited for the lock that guards the one-row `admin` table, and each such failure was counted as a kill. A commit
scored 100 locally and 99.79 in CI, where the database belongs to the job: a line no test looked at had been hidden.
On one local run 174 of 483 detections had an infrastructure reason. All 174 were applied again by hand: 173 fail for
a real reason, one hangs, none survives. The score had still proven nothing about them.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Trust the CI run only | No change | The local gate lies; a survivor is found after the push; CI can run out of connections too |
| Raise the app role's connection limit | More workers, faster gate | Needs a superuser on every database; moves the ceiling; still detects nothing |
| Bound the workers by the connection arithmetic | No false kill from this cause | A slower gate; a number to keep right |
| Fail the gate on an infrastructure reason | Detects the causes nobody foresaw | Reads the JSON report; a failure masked as a server error stays invisible |

## Decision

Both of the last two, in every repo whose tests use PostgreSQL:

1. **Workers** = the floor of (the role's limit minus a spare) divided by the most connections one worker can hold,
   never more than the cores allow. The spare is larger on a workstation, where other repos' suites share the database.
   For the public and resource services this gives 3 workers locally and 4 on CI; for the refresh service, whose tests
   take no lock, 4 and 5.
2. **A connection that waits for a lock between test files** (the `admin` table's lock, and any other such lock), and
   only such a connection, runs with `statement_timeout = 0`. Its wait is bounded by the lock's own timer, the hooks
   around it are given longer than that timer, and the check of point 3 knows the timer's message.
3. **`yarn test:mutation` ends with `scripts/mutation-infra-check.mjs`**, which reads Stryker's JSON report and fails on
   a killed or errored mutant whose reason shows the infrastructure (connections refused or exhausted, statement or lock
   timeouts, a server starting or stopping), and on a report that is missing, empty or without reasons. It prints counts
   and locations only.
4. **The resource service's pool is capped at 5 connections**, in production too: the three services that use
   PostgreSQL share one role of 40. Its integration test files run one at a time.

## Consequences

- A local score and a CI score mean the same thing again.
- The gate is slower where the suite is large.
- Two blind spots remain: a database failure that reaches a test as a generic server error, and a mutant counted as
  detected because it timed out.
- A suite of another repo that still uses the old settings can exhaust the role beside a gate; the check then fails
  loudly, and the gate is run again.
- Changing the number of workers means doing the arithmetic again, never trying whether the score still reads 100.

## Compliance

`stryker.config.mjs` of each repo states the arithmetic; the check and its unit tests live in the repo's `scripts/` and
`test/unit/`. `pre-push` and CI run `yarn test:mutation`, so neither can skip it.

## Notes

`qpanel-db-setup` already runs one worker. `qpanel-authenticated-logout`, `qpanel-common` and `qpanel-admin` do not use
PostgreSQL in their tests.

- 2026-12-19, CI: the database of a CI job belongs to the job, so `gates.yml` of the three repositories that use PostgreSQL
  (resource, public, refresh) raises the server's `max_connections` and the app role's limit to the connections a worker holds
  times the cores of the runner, plus 8 spare, and hands the figure to `stryker.config.mjs` in `MUTATION_ROLE_CONNECTION_LIMIT`.
  One worker for every core: 16 minutes in resource instead of 43, 3 min 53 s in public, 1 min 57 s in refresh, with the
  infrastructure check clean. The option "raise the app role's connection limit" of the table above is accepted for CI.
- 2026-12-20, workstation: the Patroni server allows 5000 connections (`max_connections`, three nodes of 4 cores and 16 GB, shared
  with other projects' databases), so the 40 of `sql/bootstrap.sql` was a production figure copied to the test role. The owner ran
  `ALTER ROLE qpanel_test_app CONNECTION LIMIT 400`: a ceiling above the 240 connections of 28 workers, small enough to keep one
  runaway suite from taking a tenth of the server. The production role stays at 40. The workers are bounded by the CPU of the
  primary, not by connections, so `.env.shared` sets `MUTATION_ROLE_CONNECTION_LIMIT=112` (12 workers in public and resource,
  16 in refresh); raise it only after looking at the CPU of the primary during a run. The figure is in the script
  itself since qpanel-db-setup's change of 2026-12-20: `sql/bootstrap.sql` sets the app role's limit at every run, 400 for `env=test` and
  40 for the others, so a rerun of the bootstrap brings the role back to it and no `ALTER ROLE` by hand is needed again. CI proves it:
  it drifts the role to 7 before the second bootstrap run and asserts it is back to 400.
- 2026-12-26: `qpanel-db-setup` no longer runs one worker on CI (owner). Its tests reset the database they run against, so
  the arithmetic of point 1 does not apply: on a tag `gates.yml` makes one copy of `qpanel_test` for each of 4 workers, plus 2
  spares, and `yarn test:mutation` ends with the check of point 3. Elsewhere it still runs one worker.
