# ADR-046 — OpenSSF Scorecard publishes from a GitHub-hosted runner

**Status:** accepted · **Date:** 2026-12-03 · **Deciders:** owner · **Plan:** — · **Supersedes:** ADR-014 and ADR-027, for the Scorecard job only · **Superseded by:** —

## Context

qPanel is public (ADR-044) and the owner wants the two OpenSSF signals shown for it: Scorecard, served by `api.scorecard.dev`,
and the Best Practices badge of `bestpractices.dev`. `scorecard.yml` ran on the self-hosted runners (ADR-014) and every publish
was refused with `scorecard job should have exactly 1 'Ubuntu' virtual environment`, as a warning on a green run. The API
accepts a result only when the job's `runs-on` is a single GitHub-hosted Ubuntu label. It reads the label, not the machine: one of
the owner's runners is an Ubuntu Server virtual machine, and that changes nothing.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Run the Scorecard job on `ubuntu-24.04` | Published result and badge; the way `koa-utils` does it | A second kind of job leaves the owner's machines |
| B. Stay self-hosted, publish off (the blueprint's way) | No GitHub-hosted job beyond the npm publish | No result on `api.scorecard.dev`, no badge |
| C. Give a self-hosted runner the label `ubuntu-24.04` | Looks like A and stays at home | Fakes the guarantee the API asks for; that runner could take the npm `publish` jobs, which trusted publishing then refuses |

## Decision

**A** (owner, 2026-12-03). The job `analysis` of `scorecard.yml`, in all eight repositories, runs on `ubuntu-24.04` with
`publish_results: true` and `fail_on_publish_error: true`. It checks out public code, runs approved actions only, has no `run:`
step and reads no secret of the owner's. Everything else stays on the self-hosted runners.

In the same decision the owner approved two repository settings, applied to all eight:

- a ruleset `main-protection` on the default branch that refuses deletion and non-fast-forward pushes, with no bypass. The git
  flow (ADR-017) pushes fast-forwards and is unaffected. It asks for no pull request, review or status check;
- private vulnerability reporting, which each `SECURITY.md` names as the way to report.

## Consequences

- **Easier:** the score is public and refreshed on every push to `main` and weekly; a refused publish now fails the run.
- **Harder:** rewriting the history of `main` (ADR-044's "revisit") needs the ruleset removed first. Low scores that no file can
  change stay low: `Code-Review` and `Contributors` need other people, `Maintained` is 0 while a repository is younger than 90 days.
- **Revisit when:** `api.scorecard.dev` accepts self-hosted runners.

## Compliance

`git grep -n 'runs-on' .github/` in each repository shows `[self-hosted, Linux, X64]` everywhere except the `analysis` job of
`scorecard.yml` and the `publish` job of `release.yml`, both `ubuntu-24.04`. No self-hosted runner carries a GitHub-hosted label.
`gh api repos/Axiumine/<repo>/rules/branches/main` lists `deletion` and `non_fast_forward`;
`gh api repos/Axiumine/<repo>/private-vulnerability-reporting` answers `enabled: true`. A new repository gets all of this.
