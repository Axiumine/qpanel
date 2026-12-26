# ADR-085 — A change to Markdown that no gate reads runs no gate

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** [032](./ADR-032-documentation-only-changes-skip-the-slow-gates.md), and [011](./ADR-011-blueprint-quality-gates.md) for documentation-only changes · **Superseded by:** —

## Context

[ADR-032](./ADR-032-documentation-only-changes-skip-the-slow-gates.md) let only a push to `main` skip only the slow gates,
and only for a root `*.md` or a `docs/**/*.md`. A pull request that fixed one sentence of a `README.md` still ran every
gate and CodeQL. The owner asked (2026-12-26) that adding or editing Markdown runs no CI when no test is required.

What each gate reads decides what is safe. semgrep is given the code files by name, trivy scans for vulnerable
dependencies (`--scanners vuln`), ESLint and Prettier ignore `*.md`, and no test opens one. Two things look at Markdown
files by name: `coverage-audit.mjs` refuses a file under `src/` or `migrations/` that no coverage glob matches, and
`qpanel-db-setup`'s package test lists the tarball, into which npm puts `sql/`, `redis/` and every root `README*` and
`LICENSE*`.

The ruleset requires the checks `gates`, `Analyze JavaScript and TypeScript`, `CodeQL`, `pr-agent / Review` and, in
`qpanel-admin`, `checks`. A skipped change has to report them all.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `paths-ignore` or `[skip ci]` | Two lines | No check is reported: the pull request can never merge |
| Job-level `if` behind a job that reads the difference | The datastore containers do not start | A skipped job counts as passed, so a failed decision has to be handled in every `if`; no `CodeQL` check |
| Skip inside the jobs, step by step | The job runs and reports; a decision that fails skips nothing | The containers still start |

## Decision

The third option. The rule is [`.githooks/docs-only.sh`](../../.githooks/docs-only.sh), byte-identical in the eight
repositories (`./scripts/hooks-drift-check.sh`).

- **Documentation** is a `*.md` in any folder, added or modified as a plain file, **except** under `src/`, `test/`,
  `migrations/`, `sql/` or `redis/` of a repository, and except a **new** root `README*`, `LICENSE*` or `LICENCE*`.
  Everything else of ADR-032 holds: a deletion, a rename, a link, a submodule, a change of mode, a mixed change, an
  unknown commit or an error from git runs every gate.
- **What is skipped:** every gate step of `gates.yml` (the root's self-tests and nginx suite included), and the analysis of
  `codeql.yml`. The jobs still run, so their checks are reported.
- **The unit is the commit** (owner, 2026-12-26: "commits with only md files"): commits that only change documentation
  skip, on a pull request too. What is compared is always everything since a **verified** commit, never the last push.
- **A pull request** is compared with the commit GitHub merged it into: the first parent of the merge commit the job
  checks out, whose second parent has to be the pull request's head. When the whole pull request is more than
  documentation, it is compared with the newest commit of its branch that passed **the same workflow**: code under the
  documentation that never passed stays in the difference. For CodeQL that commit's `CodeQL` check has to have passed
  too, since a run succeeds with alerts and the empty upload would take them out of the pull request. A fork has only
  the first comparison.
- **A push to `main`** is compared with the head of the latest successful run of the same workflow on `main`.
  A tag, a release, a schedule and every other event run everything.
- **The `CodeQL` check** is made by GitHub from uploaded results. A documentation-only pull request uploads a SARIF file
  with no result. A push to `main` uploads nothing: an empty result there would close every open alert. A pull request
  from a fork runs the full analysis.
- **`pre-push`** follows the same rule: it runs lint alone for a documentation-only push of a package repository.
- Unchanged: the `pr-agent` review, the hooks' secret guard, Scorecard.

## Consequences

- **Easier:** a documentation pull request is mergeable as soon as the review is done.
- **Harder:** for such a pull request the green `CodeQL` check means "no code to analyse", not an analysis.
- **Harder:** an advisory published since the last run is not found by a documentation change; the next code change finds
  it, and Dependabot's security updates do not depend on the gates.
- **Harder:** the `services:` containers still start for a documentation run.
- **Harder:** a documentation pull request is not compared with a verified run. On a broken `main` it goes green, and the
  push that follows the merge runs every gate, since it compares with the latest successful run.
- **Harder:** a documentation commit on a pull request is not tested against what reached `main` since the commit that
  passed. The ruleset does not ask a branch to be up to date either, and the push that follows the merge tests the result.
- **Left open:** as with the workflow itself, the script that decides comes from the commit being gated.
- **Revisit when:** a test, a build or a published artefact starts to read a Markdown file: add its path to the rule in
  the same change.

## Compliance

`./scripts/docs-only-selftest.sh` (run by the root's CI) proves the rule: what it accepts, every refusal, the ref lines
of a push, and the CI decision for a pull request and for a push to `main`, against a stand-in API. A violation looks
like: a gate step skipped for a change that holds anything but documentation; a `paths-ignore`; the base of a push taken
from `github.event.before`; a copy of the script that differs from the root's.
