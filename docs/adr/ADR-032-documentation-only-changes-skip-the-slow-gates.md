# ADR-032 — A documentation-only change skips the gates that type, test and build

**Status:** accepted · **Date:** 2026-11-29 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** [011](./ADR-011-blueprint-quality-gates.md), for documentation-only changes · **Superseded by:** [085](./ADR-085-markdown-only-changes-run-no-gate.md)

## Context

Every push ran every gate, in the hook and again in CI. A one-line change to a service's `CLAUDE.md` took about
45 minutes on the workstation and about 50 in CI, nearly all of it coverage and mutation testing, which read nothing
that had changed. The owner asked that documentation-only changes do not wait for them. What must not follow: a code
change that goes through with fewer gates, because it was mistaken for documentation or hidden under it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `paths-ignore` in the workflow, nothing in the hooks | Two lines | No run at all: no secret scan, no lint; looks only at one push; nothing local |
| Compare a push with the commit it replaces (`github.event.before`) | No API call | A documentation push on top of a failed or cancelled code push passes `main` as green with the code never verified |
| One rule, fail closed; in CI, compare with the head of the latest successful run on `main` | Unverified commits stay in the comparison; one script, proven by a self-test | Needs `actions: read`, the full history and an API call |

## Decision

The third option. The rule is [`.githooks/docs-only.sh`](../../.githooks/docs-only.sh), byte-identical in the eight
repositories (`./scripts/hooks-drift-check.sh`).

- **Documentation** is a root-level `*.md` or a `docs/**/*.md`. A change between two commits is documentation only when
  the base is an ancestor of the head, the difference is not empty, and every entry is such a path, added or modified,
  a plain file (mode 100644) before and after. A deletion, a rename, a symbolic link, a submodule, a change of mode, an
  unknown commit or an error from git: every gate. The difference is read with `git diff-tree`, ignoring no submodule,
  so that no git setting or `.gitmodules` entry can leave an entry out.
- **`pre-push`**, package repositories: only when git hands the hook at least one ref line and every line moves an
  existing branch by documentation only. A tag, a new or deleted branch, a forced push or a run by hand: every gate.
  semgrep, trivy and lint/format run; types, coverage, mutation, the exports contract and Qodana do not.
- **CI**, the packages' `gates.yml`: only for a push to `main`. The base is the head of the latest **successful** push
  run of `gates.yml` on `main`, asked of the GitHub API with the job's own token (`actions: read`). SAST, advisories
  and lint run; the datastore steps, types, coverage and mutation are skipped. A pull request, a tag, a release that
  calls the workflow, or a request that fails: every step. A workflow that calls `gates.yml` grants `actions: read` to
  that job.
- The root repository has no slow gate and skips nothing. `pre-commit` already ran no source gate for documentation.

## Consequences

- **Easier:** a documentation push takes minutes, and its CI run is still a real one: it becomes the base of the next.
- **Harder:** the rule trusts that nothing which types, tests or builds reads documentation. True when decided: no test
  reads a `*.md`. One list comes close: `qpanel-db-setup`'s package test names the files of the tarball, and npm packs
  every root `README*` and `LICENSE*`, so a **new** root file of those names there passes as documentation and fails
  that test at the next code change.
- **Harder:** the workflow still starts its `services:` containers for a documentation run.
- **Left open:** the script that decides comes from the commit being gated, as the workflow itself does. A change to it
  is not documentation, so it runs every gate, but it is judged by its own new text.
- **Revisit when:** a test, a build or a published artefact starts to depend on documentation: narrow the rule then.

## Compliance

`./scripts/docs-only-selftest.sh` (run by the root's `pre-push` and CI) proves the rule: what it accepts, every
refusal, the ref lines of a push and the CI decision against a stand-in API. A violation looks like: a slow step
skipped for a change that holds anything but documentation; the base taken from `github.event.before`; a copy of the
script that differs from the root's.
