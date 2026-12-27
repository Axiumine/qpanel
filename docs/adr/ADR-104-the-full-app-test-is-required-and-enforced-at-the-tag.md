# ADR-104 — The full-app test is required to merge, and a hook enforces it at the tag

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** ADR-097 and ADR-098 in part · **Superseded by:** ADR-106 in part

## Context

The full-app test ([ADR-097](./ADR-097-the-whole-app-is-tested-end-to-end-on-the-parent-pull-request.md)) was not a required
check, and whether a tag had passed it was left to whoever tagged
([ADR-098](./ADR-098-no-tag-without-a-green-full-app-test.md)). The owner asked (2026-12-27) for a hook or a required check
instead of a task somebody has to remember, and for the first test to run alone, before the others.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Require the heavy job itself | one job | a skipped required check passes, a failed job before it skips it, and a run by hand would report under its name |
| A last job `e2e` that always runs and judges the others | fails closed, one stable name | one more short job on every pull request |
| Check the tag in CI, on the tag | no hook to arm | the version is spent when it fails |
| Check the tag in `pre-push` | stops before the tag leaves | `--no-verify` and a tag made through the API pass it |

## Decision

- `e2e.yml` starts on every pull request to `main`. `scope` asks whether anything the tests run changed, `full app` runs the
  tests when it did (or when `scope` could not say), and `e2e`, never skipped, is the required check of the ruleset
  `main: merge only with green CI`. A run by hand reports as `e2e by hand`.
- A `pre-push` hook (`.githooks/tag-pinned.sh`) in the parent, the four services and the web app refuses a `v*` tag on a
  commit the parent's `main` has never had, read from its first parents. `qpanel-common` and `qpanel-db-setup` are tagged
  first and carry none.
- `stack/run.sh` runs the first test alone and starts the others only when it passed.

## Consequences

- **Easier:** nothing to remember: the merge waits for the test, and an untested tag does not leave the machine. An install
  that does not work fails once.
- **Harder:** every pull request of the parent runs two short jobs more; a green run takes one test longer.
- **Revisit when:** tags are made somewhere a hook does not run, or the parent gains a release workflow.

## Compliance

`e2e` is in the ruleset's required checks. A fork or Dependabot never runs the tests, and `e2e` passes for them: whoever
merges one that moves a pin looks first. A hook skipped with `--no-verify`, or a tag made through GitHub's API, is a
violation of ADR-098 that nothing catches.
