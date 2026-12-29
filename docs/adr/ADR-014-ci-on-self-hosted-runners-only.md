# ADR-014 — CI runs only on the owner's self-hosted runners

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D14 · **Supersedes:** — · **Superseded by:** ADR-027 (one publish job runs on a GitHub-hosted runner); ADR-099 (PostgreSQL is no longer a `services:` container); [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md) in part (which runners)

## Context

The blueprint's workflows use `ubuntu-latest`. The owner runs org runners (one on the home LAN, one on a rented server) and does not want code or tokens on GitHub-hosted machines. Installing
`qpanel-common` needs a read-only npm token, which must not be a GitHub secret (ADR-013).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| GitHub-hosted runners | No maintenance | The npm token would have to be a GitHub secret; the owner refuses it |
| Self-hosted runners, LAN access | Can reach the LAN proxy and databases | CI would depend on, and could damage, the shared servers |
| Self-hosted runners, no LAN access | Token stays on the runner host; CI is self-contained | Runner hosts need Docker, Node 26.13.1, corepack, semgrep and trivy |

## Decision

- Every job declares `runs-on: [self-hosted, Linux, X64]`. Never a GitHub-hosted image.
- Runners never use the LAN: no proxy, no LAN database. They install from npmjs with a read-only granular
  token kept in the runner user's home Yarn config (`npmScopes.thedoctorweb_agency`).
- Test databases are Docker service containers, pinned by digest and thrown away per job. Redis runs as a
  three-master cluster there too, so a missing hash tag fails in CI with `CROSSSLOT`.
- Dependabot runs on the same runners: both carry the `dependabot` label, and each repo's Dependabot runner
  setting is `labeled` / `dependabot`.
- Fork pull requests need the owner's approval before their workflows run (org setting).

## Consequences

- **Easier:** no secret on GitHub; CI is reproducible without the LAN.
- **Harder:** the owner maintains two runner hosts; a public repo's fork PRs would run on them after approval.
- **Revisit when:** a runner host is lost, or a repo goes public.

## Compliance

`grep -r 'runs-on' .github/` shows only `[self-hosted, Linux, X64]`; no `secrets.` reference to an npm token.

## Notes

- 2026-12-14: the runners' host names are removed from this public file (S-41); what each runner reaches is Phase 19 of the fix plan (ADR-051).
