# ADR-096 — The tests run once, on the pull request

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** [068](./ADR-068-heavy-checks-run-at-a-release-tag.md), in part (coverage on `main` and on a `v*` tag); [094](./ADR-094-full-coverage-of-every-handwritten-file-before-a-tag.md), in part (which run the coverage of a tag is read from); amends [057](./ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md) (where the Qodana job gets the coverage report) · **Superseded by:** —

## Context

The same tests ran up to three times on one tree: on the pull request, on the push to `main`, and on the `v*` tag, the one
`release.yml` calls included. Since 2026-12-26 the rulesets of all eight repositories merge a branch only when it is up to date
with `main`, so the tree that lands on `main` is the tree of the head that the pull request tested. That holds for a merge commit,
the way a pull request reaches `main` since commits must be signed, as it did for the rebase merges before it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Test the pull request, `main` and the tag | nothing to prove at a tag | one tree is tested three times, and a release waits for it |
| Test the pull request only, and trust the tag | one run | a tag of any commit releases code nobody tested |
| Test the pull request only; a tag proves that its tree was tested | one run; an untested tag fails | a script reads GitHub's API; the coverage report has to be kept |

## Decision

The third option (owner, 2026-12-26).

| When | Tests | Other checks |
|---|---|---|
| pull request | coverage 100%; `qpanel-common`'s exports contract; `qpanel-db-setup`'s assertions on its two bootstrap scripts; in the root, the self-tests and the nginx suite | semgrep, trivy, lint, types, CodeQL |
| push to `main` | none | semgrep, trivy, lint, types, CodeQL (the root's `gates.yml` no longer runs on it) |
| `v*` tag | mutation testing (100) | the guard below, semgrep, trivy, lint, types, Qodana |

The guard is `.github/tools/tested-tree.sh`, identical in the root and the seven package repositories. The job that holds the
gates runs it on a tag (`gates`, or `checks` in `qpanel-admin`), and so does `release.yml`, before anything is built or
published. It fails unless:

1. the tree of the tagged commit is the tree of the head of a pull request merged into `main`, and `gates.yml` passed on that head;
2. a successful pull request run of `gates.yml` still has the coverage report of that head, or of a commit below it that differs
   from it in documentation only, since such a run skips the tests (ADR-085).

It names that run, and the `qodana` job downloads the report from it. A pull request run keeps the report for 90 days, the most a
public repository allows. A tag still starts the datastores, which mutation testing uses, and runs no coverage step before it.

ADR-094 stands: 100% coverage of every handwritten file before a tag, now read from the pull request run of the same tree.

## Consequences

- **Easier:** a merge to `main` and a release wait for no test that has already passed.
- **Harder:** only a tree that a merged pull request had on its head can be tagged. A tag more than 90 days after the last tested
  pull request fails: merge a change that is not documentation only, and tag that. A tag the guard refuses costs a version number,
  since a `v*` tag cannot be moved. A commit merged before this decision has no report. A package that declares `test:unit` and no
  `test:cov` keeps no report and cannot be tagged.
- **Revisit when:** a ruleset stops requiring an up-to-date branch (the merged tree is then not the tested one), or a merge queue
  is used.

## Compliance

In every `gates.yml` a test step runs for `pull_request` alone, and mutation testing for `refs/tags/v` alone.
`scripts/tested-tree-selftest.sh` proves the guard, and `scripts/hooks-drift-check.sh` refuses a copy that differs from the
root's. A violation looks like a test step that runs on `main` or on a tag, or a `build` job of `release.yml` that does not need
the gates.
